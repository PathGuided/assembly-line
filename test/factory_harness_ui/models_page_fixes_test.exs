defmodule FactoryHarnessUi.ModelsPageFixesTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{
    Credentials,
    ModelCatalog,
    ModelFreshness,
    ModelPreferences,
    ModelRecommendations,
    Models,
    UtilityModel,
    Workspaces
  }

  alias FactoryHarnessUiWeb.ThreadLive.ModelComponents

  setup do
    tmp = Path.join(System.tmp_dir!(), "pal_models_fixes_#{System.unique_integer([:positive])}")
    repo = Path.join(tmp, "repo")
    state_dir = Path.join(tmp, "state")
    File.mkdir_p!(repo)
    File.mkdir_p!(state_dir)

    on_exit(fn ->
      ModelRecommendations.reset_to_bundled()
      File.rm_rf(tmp)
    end)

    {:ok, workspace} = Workspaces.create_workspace(%{name: "Models Fixes WS", repo_paths: [repo]})
    {:ok, tmp: tmp, repo: repo, state_dir: state_dir, workspace: workspace}
  end

  describe "Curated ModelRecommendations manifest & periodic pull" do
    test "loads current Dec 2026 defaults from bundled priv/model_recommendations.json" do
      manifest = ModelRecommendations.bundled()
      assert manifest.version == 2
      assert manifest.updated_at >= "2026-12-31"
      assert Models.default_vision_model() == "google/gemini-3.8-flash"

      starters = Models.starter_preferred_models()
      assert "anthropic/claude-opus-5.6" in starters
      assert "openai/gpt-6.3-astra" in starters
      assert "google/gemini-4-neon" in starters
      assert "google/gemini-3.8-flash" in starters
      refute "google/gemini-2.5-flash" in starters
      refute "anthropic/claude-opus-4.7" in starters
      refute "openai/gpt-5.4" in starters
    end

    test "syncs a newer remote manifest atomically, reloads from state_dir, and ignores stale/invalid payloads",
         %{state_dir: state_dir} do
      raw_bundled = File.read!(ModelRecommendations.bundled_path()) |> Jason.decode!()

      newer_payload =
        raw_bundled
        |> Map.put("updated_at", "2027-01-15")
        |> put_in(["role_defaults", "vision"], "google/gemini-4-argon")

      assert {:ok, synced} =
               ModelRecommendations.sync(state_dir, payload: newer_payload)

      assert synced.updated_at == "2027-01-15"
      assert synced.source == :remote_cache
      assert Models.default_vision_model() == "google/gemini-4-argon"
      assert File.exists?(ModelRecommendations.cache_path(state_dir))

      # Reset in-memory and reload from state_dir
      ModelRecommendations.reset_to_bundled()
      assert Models.default_vision_model() == "google/gemini-3.8-flash"

      reloaded = ModelRecommendations.load_from_state_dir(state_dir)
      assert reloaded.updated_at == "2027-01-15"
      assert Models.default_vision_model() == "google/gemini-4-argon"

      for date <- ["2027-01-01", "2025-01-01"] do
        stale = Map.put(raw_bundled, "updated_at", date)
        assert {:ok, kept} = ModelRecommendations.sync(state_dir, payload: stale)
        assert kept.updated_at == "2027-01-15"
        assert ModelRecommendations.load_from_state_dir(state_dir) == kept
      end

      # Invalid payload returns error and leaves current intact
      assert {:error, :invalid_manifest} =
               ModelRecommendations.sync(state_dir, payload: %{"version" => 999})
    end
  end

  # mix test --only decision_routing test/factory_harness_ui/models_page_fixes_test.exs
  describe "Decision model compatibility" do
    @describetag :decision_routing

    test "a legacy chat default still uses chat completions", %{state_dir: state_dir} do
      legacy =
        ModelRecommendations.bundled_path()
        |> File.read!()
        |> Jason.decode!()
        |> Map.put("version", 1)
        |> Map.put("updated_at", "2027-01-01")
        |> Map.delete("recommended_decision_models")
        |> put_in(["role_defaults", "decision"], "tencent/hy4.1-flash")

      assert {:ok, _} = ModelRecommendations.sync(state_dir, payload: legacy)
      assert Models.default_decision_model() == "tencent/hy4.1-flash"
      refute Models.decision_model?(Models.default_decision_model())
    end

    test "each catalog feed retains its last good models independently" do
      chat = %{key: "vendor/chat", capabilities: %{decisions: false}}
      decision = %{key: "vendor/router", capabilities: %{decisions: true}}
      previous = [chat, decision]
      next_chat = %{chat | key: "vendor/new-chat"}
      next_decision = %{decision | key: "vendor/new-router"}

      assert ModelCatalog.merge_openrouter_feeds(previous, {:error, :timeout}, {:ok, [next_decision]}) ==
               [chat, next_decision]

      assert ModelCatalog.merge_openrouter_feeds(previous, {:ok, [next_chat]}, {:ok, []}) ==
               [next_chat, decision]
    end

    test "decision models cannot become chat defaults or summons", %{workspace: workspace} do
      alias FactoryHarnessUi.Toolbox

      key = "vendor/gemini-9-routing"
      model = %{key: key, id: key, capabilities: %{decisions: true}}
      catalog = %{remote: %{openrouter: [model]}}
      preferred = ["liquid/d1.3", key, "google/gemini-3.8-flash"]
      opts = [model_catalog: catalog, preferred_models: preferred, threads: []]

      assert {:ok, _} = Workspaces.set_role_default(workspace, :decision, %{model: "liquid/d1.3"})
      assert {:error, _} = Workspaces.set_role_default(workspace, :conversation, %{model: "liquid/d1.3"})
      assert {:error, _} = FactoryHarnessUi.PlannerSelection.planner_workhorse_value("liquid/d1.3")
      refute Models.harness_supported?("pi:openrouter/" <> key, catalog)
      refute ModelComponents.availability(:conversation, key, catalog).available?
      assert {:ok, "google/gemini-3.8-flash"} = Models.resolve_alias("gemini", preferred, catalog)

      assert [%{id: "google/gemini-3.8-flash"}] = Toolbox.autocomplete_catalog(workspace, opts).models
      meta = %{"entities" => [%{"entity" => "model", "id" => "liquid/d1.3"}]}
      assert Toolbox.parse_composer_directives("hello", meta, workspace, opts).target_model_override == nil
    end

    test "an unscored action choice cannot trigger a proposal", %{workspace: workspace} do
      answers = %{
        "stay_quiet" => %{"noul" => 0.01},
        "propose_action" => %{"noul" => 0.99},
        "run_planner" => %{"noul" => 0.01},
        "action_kind" => %{"type" => "choice", "choice" => "create_spec"}
      }

      assert {:ok, {:reply, _}, _} =
               FactoryHarnessUi.Runtime.DecisionRouter.classify_decisions_answers(
                 answers,
                 "Create a spec for billing",
                 %{repo_mentions: []},
                 workspace
               )
    end
  end

  describe "ModelFreshness accurate upgrades against real OpenRouter catalog traps" do
    test "never recommends older/worse models, :batch/:tee variants, or cross-line downgrades" do
      or_models = [
        remote_entry("mistralai/mistral-5-nano", "Mistral 5 Nano", :workhorse, "mistral"),
        remote_entry("mistralai/mistral-small-2603", "Mistral Small 2603", :workhorse, "mistral"),
        remote_entry("mistralai/mistral-small-2603:batch", "Mistral Small 2603 (batch)", :workhorse, "mistral"),
        remote_entry("deepseek/deepseek-v4.1-flash-1214", "DeepSeek V4.1 Flash 1214", :workhorse, "deepseek"),
        remote_entry("deepseek/deepseek-v4.1-flash-1214:batch", "DeepSeek V4.1 Flash 1214 (batch)", :workhorse, "deepseek"),
        remote_entry("deepseek/deepseek-v4.1-flash-1214:tee", "DeepSeek V4.1 Flash 1214 (TEE)", :workhorse, "deepseek"),
        remote_entry("deepseek/deepseek-r1-0528", "DeepSeek R1 0528", :workhorse, "deepseek"),
        remote_entry("tencent/hy4.1-flash", "Tencent HY4.1 Flash", :workhorse, "hy4"),
        remote_entry("tencent/hy4.1-flash:tee", "Tencent HY4.1 Flash (TEE)", :workhorse, "hy4"),
        remote_entry("meta/muse-ember-1.1", "Meta Muse Ember 1.1", :workhorse, "muse"),
        remote_entry("openai/gpt-6.3-astra", "OpenAI GPT-6.3 Astra", :premium, "gpt"),
        remote_entry("openai/gpt-6.3-astra:batch", "OpenAI GPT-6.3 Astra (batch)", :premium, "gpt"),
        remote_entry("openai/gpt-5.4", "OpenAI GPT-5.4", :premium, "gpt"),
        remote_entry("openai/gpt-oss-120b", "OpenAI GPT-OSS 120B", :workhorse, "gpt"),
        remote_entry("openai/gpt-oss-120b:tee", "OpenAI GPT-OSS 120B (TEE)", :workhorse, "gpt"),
        remote_entry("anthropic/claude-opus-5.6", "Claude Opus 5.6", :premium, "opus"),
        remote_entry("anthropic/claude-opus-5.6:batch", "Claude Opus 5.6 (batch)", :premium, "opus"),
        remote_entry("~anthropic/claude-opus-latest", "Claude Opus Latest", :premium, "opus"),
        remote_entry("anthropic/claude-opus-4.7", "Claude Opus 4.7", :premium, "opus"),
        remote_entry("google/gemini-4-neon", "Gemini 4 Neon", :premium, "gemini"),
        remote_entry("google/gemini-4-neon:batch", "Gemini 4 Neon (batch)", :premium, "gemini"),
        remote_entry("google/gemini-3.8-flash", "Gemini 3.8 Flash", :workhorse, "gemini"),
        remote_entry("google/gemini-3.8-flash:batch", "Gemini 3.8 Flash (batch)", :workhorse, "gemini"),
        remote_entry("google/gemini-2.5-flash", "Gemini 2.5 Flash", :workhorse, "gemini"),
        remote_entry("google/gemini-2.5-pro", "Gemini 2.5 Pro", :premium, "gemini"),
        remote_entry("google/gemini-exp-1206", "Gemini Exp 1206", :workhorse, "gemini")
      ]

      catalog = %{remote: %{openrouter: or_models, opencode_go: []}, registered_providers: %{}}

      # Current recommended models must produce ZERO false upgrade alerts!
      current_models = [
        "mistralai/mistral-5-nano",
        "deepseek/deepseek-v4.1-flash-1214",
        "tencent/hy4.1-flash",
        "meta/muse-ember-1.1",
        "openai/gpt-6.3-astra",
        "anthropic/claude-opus-5.6",
        "google/gemini-4-neon",
        "google/gemini-3.8-flash"
      ]

      assert ModelFreshness.analyze(current_models, [], catalog) == []

      # Outdated models upgrade to exact clean, non-:batch, right-tier successors!
      outdated_models = [
        "anthropic/claude-opus-4.7",
        "openai/gpt-5.4",
        "google/gemini-2.5-flash",
        "google/gemini-2.5-pro"
      ]

      alerts = ModelFreshness.analyze(outdated_models, [], catalog)
      by_old = Map.new(alerts, &{&1.model_key, &1.recommended_key})

      assert by_old["anthropic/claude-opus-4.7"] == "anthropic/claude-opus-5.6"
      assert by_old["openai/gpt-5.4"] == "openai/gpt-6.3-astra"
      assert by_old["google/gemini-2.5-flash"] == "google/gemini-3.8-flash"
      assert by_old["google/gemini-2.5-pro"] == "google/gemini-4-neon"
    end

    test "a partial catalog cannot downgrade a missing model or substitute an excluded variant" do
      for {id, tier} <- [
            {"3.7-flash", :workhorse},
            {"3.9-flash-preview", :workhorse},
            {"4-pro", :premium}
          ] do
        model = remote_entry("google/gemini-" <> id, "Gemini", tier, "gemini")
        catalog = %{remote: %{openrouter: [model], opencode_go: []}, registered_providers: %{}}

        assert [%{status: :unavailable, recommended_key: nil}] =
                 ModelFreshness.analyze(["google/gemini-3.8-flash"], [], catalog)
      end
    end

    test "still detects a brand-new same-line semver release ahead of the manifest while ignoring :batch" do
      or_models = [
        remote_entry("anthropic/claude-opus-5.6", "Claude Opus 5.6", :premium, "opus"),
        remote_entry("anthropic/claude-opus-5.7", "Claude Opus 5.7", :premium, "opus"),
        remote_entry("anthropic/claude-opus-5.7:batch", "Claude Opus 5.7 (batch)", :premium, "opus")
      ]

      catalog = %{remote: %{openrouter: or_models, opencode_go: []}, registered_providers: %{}}

      assert [%{model_key: "anthropic/claude-opus-5.6", recommended_key: "anthropic/claude-opus-5.7"}] =
               ModelFreshness.analyze(["anthropic/claude-opus-5.6"], [], catalog)
    end
  end

  describe "Registered provider discovery, catalog merging, and UtilityModel routing" do
    test "discovers Pi auth.json & models.json providers, merges live + static models in background, and routes via UtilityModel",
         %{tmp: tmp, state_dir: state_dir} do
      auth_path = Path.join(tmp, "auth.json")
      models_path = Path.join(tmp, "models.json")
      creds_file = Path.join(tmp, "creds.json")

      File.write!(
        auth_path,
        Jason.encode!(%{
          "isoquant" => %{"type" => "api_key", "key" => "sk-isoquant-secret-1234"},
          "deepseek" => %{"type" => "api_key", "key" => "sk-deepseek-secret-5678"}
        })
      )

      File.write!(
        models_path,
        Jason.encode!(%{
          "providers" => %{
            "isoquant" => %{
              "name" => "Isoquant",
              "baseUrl" => "https://api.isoquant.ai/v1",
              "api" => "openai-completions",
              "headers" => %{"Isoquant-ZDR" => "required"},
              "models" => [
                %{
                  "id" => "deepseek-v4.1-flash",
                  "name" => "DeepSeek V4.1 Flash (Isoquant)",
                  "reasoning" => true,
                  "input" => ["text", "image"],
                  "contextWindow" => 1_048_576,
                  "cost" => %{"input" => 0.12, "output" => 0.30}
                }
              ]
            },
            # Pin wrapper should be ignored as a separate registered provider
            "openrouter-tencent" => %{
              "baseUrl" => "https://openrouter.ai/api/v1",
              "api" => "openai-completions",
              "models" => [%{"id" => "tencent/hy4.1-flash"}]
            }
          }
        })
      )

      cred_opts = [
        credential_store: {:local_file, creds_file},
        pi_auth_path: auth_path,
        pi_models_path: models_path,
        get_env: fn _ -> nil end
      ]

      discovered = Credentials.discover_registered_providers(cred_opts)
      ids = Enum.map(discovered, & &1.id)
      assert "isoquant" in ids
      assert "deepseek" in ids
      refute "openrouter-tencent" in ids

      iso = Enum.find(discovered, &(&1.id == "isoquant"))
      assert iso.connected == true
      assert iso.has_api_key? == true
      assert iso.headers == [{"Isoquant-ZDR", "required"}]

      # Background refresh in ModelCatalog merges static models.json + live /models source
      name = :"reg_catalog_#{System.unique_integer([:positive])}"

      {:ok, pid} =
        ModelCatalog.start_link(
          name: name,
          state_dir: state_dir,
          auto_refresh: false,
          credentials_opts: cred_opts,
          sources: %{
            "claude" => fn -> :not_installed end,
            "codex" => fn -> :not_installed end,
            "agy" => fn -> :not_installed end,
            "openrouter" => fn -> {:ok, %{"data" => []}} end,
            "opencode_go" => fn -> {:error, :no_key} end,
            "deepseek" => fn ->
              {:ok, %{"data" => [%{"id" => "deepseek-chat"}, %{"id" => "deepseek-reasoner"}]}}
            end,
            "isoquant" => fn ->
              {:ok, %{"data" => [%{"id" => "glm-5.3-flash", "name" => "GLM-5.3 Flash"}]}}
            end
          }
        )

      on_exit(fn -> if Process.alive?(pid), do: Process.exit(pid, :kill) end)

      assert :ok = ModelCatalog.refresh(name)
      snap = ModelCatalog.snapshot(name)

      reg = ModelCatalog.registered_providers(snap)
      assert Map.has_key?(reg, "isoquant")
      assert Map.has_key?(reg, "deepseek")

      all_keys = ModelCatalog.all_remote_models(snap) |> Enum.map(& &1.key)
      assert "isoquant:deepseek-v4.1-flash" in all_keys
      assert "isoquant:glm-5.3-flash" in all_keys
      assert "deepseek:deepseek-chat" in all_keys

      iso_model = ModelCatalog.find_remote_model("isoquant:deepseek-v4.1-flash", snap)
      assert iso_model.capabilities.vision == true
      assert iso_model.context_length == 1_048_576
      assert iso_model.pricing_per_1m.prompt_usd == 0.12

      # Direct registered keys can be starred without leaking into Pi OpenRouter planner
      assert {:ok, "isoquant:deepseek-v4.1-flash"} =
               ModelPreferences.star("isoquant:deepseek-v4.1-flash")

      assert ModelPreferences.planner_value("isoquant:deepseek-v4.1-flash") == nil
      refute Models.harness_supported?("isoquant:deepseek-v4.1-flash")

      # UtilityModel routes OpenAI-compatible registered providers with custom headers
      http_fun = fn url, headers, payload, _req_opts ->
        assert url == "https://api.isoquant.ai/v1/chat/completions"
        assert {"authorization", "Bearer sk-isoquant-secret-1234"} in headers
        assert {"Isoquant-ZDR", "required"} in headers
        assert payload["model"] == "deepseek-v4.1-flash"
        {:ok, 200, %{"choices" => [%{"message" => %{"content" => "routed"}}]}}
      end

      assert {:ok, %{content: "routed", model: "deepseek-v4.1-flash"}} =
               UtilityModel.complete(
                 "isoquant:deepseek-v4.1-flash",
                 "sys",
                 "hi",
                 Keyword.merge(cred_opts, http_fun: http_fun)
               )

      # ModelComponents lists registered provider models and filters by provider chip
      rows = ModelComponents.workspace_models_list(snap, ModelPreferences.list(), [])
      assert Enum.any?(rows, &(&1.key == "isoquant:deepseek-v4.1-flash" and &1.harness_name == "Isoquant"))
      assert Enum.any?(rows, &(&1.key == "deepseek:deepseek-chat" and &1.harness_name == "DeepSeek"))

      iso_rows = ModelComponents.filter_rows(rows, "", "isoquant")
      assert length(iso_rows) == 2
      assert Enum.all?(iso_rows, &(&1.harness_id == "isoquant"))
    end
  end

  test "a provider outage retains its last models, but removing all providers clears them", %{
    state_dir: dir
  } do
    name = :"reg_refresh_#{System.unique_integer([:positive])}"

    providers =
      for id <- ~w(first second),
          do: %{
            id: id,
            name: id,
            connected: true,
            has_api_key?: true,
            static_models: if(id == "first", do: [%{"id" => "local"}], else: []),
            api: "openai-completions",
            base_url: "https://example.test/v1"
          }

    state = start_supervised!({Agent, fn -> :ok end})
    live = {:ok, %{"data" => [%{"id" => "chat"}]}}

    sources = %{
      "registered_providers" => fn ->
        case Agent.get(state, & &1) do
          :removed -> []
          :failed -> {:error, :offline}
          _ -> providers
        end
      end,
      "first" => fn ->
        if Agent.get(state, & &1) == :partial, do: {:error, :offline}, else: live
      end,
      "second" => fn -> live end
    }

    start_supervised!(
      {ModelCatalog, name: name, auto_refresh: false, state_dir: dir, sources: sources}
    )

    for phase <- [:ok, :partial, :failed, :removed] do
      Agent.update(state, fn _ -> phase end)
      assert :ok = ModelCatalog.refresh(name)
      reg = ModelCatalog.registered_providers(ModelCatalog.snapshot(name))

      if phase == :removed do
        assert reg == %{}
      else
        assert Enum.sort(Enum.map(reg["first"].models, & &1.key)) == ["first:chat", "first:local"]
        assert [%{key: "second:chat"}] = reg["second"].models
        offline = put_in(reg, ["first", :has_api_key?], false)
        catalog = %{ModelCatalog.snapshot(name) | registered_providers: offline}
        rows = ModelComponents.workspace_models_list(catalog, [], [])
        assert Enum.any?(rows, &(&1.key == "first:chat" and &1.missing_key?))
      end
    end
  end

  describe "/models scrolling layout, system roles disclosure, and Decision models" do
    test "renders min-h-0 flex scroll chain, dynamic provider filter chips, and Decision chip", %{
      conn: conn,
      workspace: workspace
    } do
      {:ok, view, html} = live(conn, ~p"/models?workspace_id=#{workspace.id}")

      assert html =~ ~r/<main[^>]*min-h-0[^>]*overflow-hidden/
      assert html =~ ~s(id="models-page-scroll")
      assert html =~ "Recommendations #{ModelRecommendations.current().updated_at}"

      catalog_html = view |> element("#models-tab-catalog") |> render_click()
      assert catalog_html =~ "SubQ ("
      assert catalog_html =~ "Decision"

      # Clicking dynamic provider chip and Decision chip updates filter cleanly
      subq_html = render_click(view, "models_filter", %{"filter" => "subq"})
      assert subq_html =~ "SubQ Savant 1.5"

      dec_html = render_click(view, "models_filter", %{"filter" => "decisions"})
      assert dec_html =~ ~s(phx-value-filter="decisions")
    end

    # mix test --only model_picker test/factory_harness_ui/models_page_fixes_test.exs
    @tag :model_picker
    test "the picker rejects incompatible routes and restores defaults without a remote catalog",
         %{conn: conn, workspace: ws} do
      {:ok, view, _} = live(conn, ~p"/models?workspace_id=#{ws.id}")

      for {role, value} <- [
            {"builder", "claude:opus"},
            {"reviewer", "codex"},
            {"planner", "subq/subq-savant-1.5"},
            {"planner", "liquid/d1.3"}
          ] do
        render_click(view, "pick_role_model", %{"role" => role, "model" => value})
      end

      unchanged = Workspaces.get_workspace!(ws.id)
      assert unchanged.default_planner == ws.default_planner
      assert unchanged.default_builder == ws.default_builder
      assert unchanged.default_reviewer == ws.default_reviewer

      view |> element("#models-system-roles-toggle") |> render_click()

      for {role, model} <- [
            {:planner, "claude"},
            {:decision, "liquid/d1.3-ultra"},
            {:vision, "tencent/hy4.1-flash"},
            {:vision, "google/gemini-3.8-flash"}
          ] do
        view |> element("#models-role-change-#{role}") |> render_click()

        view
        |> element("#models-picker-drawer button[phx-value-model='#{model}']")
        |> render_click()

        assert Map.fetch!(Workspaces.get_workspace!(ws.id), :"default_#{role}") == model
      end
    end

    # mix test --only custom_planner test/factory_harness_ui/models_page_fixes_test.exs
    @tag :custom_planner
    test "custom planner IDs keep OpenRouter variants and reject unsupported routes",
         %{conn: conn, workspace: ws} do
      {:ok, view, _} = live(conn, ~p"/models?workspace_id=#{ws.id}&pick=planner")

      for invalid <- ["liquid/d1.3", "pi:openrouter/subq/subq-savant-1.5"] do
        view |> form("#models-planner-custom-form", workhorse_model: invalid) |> render_submit()
        assert Workspaces.get_workspace!(ws.id).default_planner == ws.default_planner
      end

      view
      |> form("#models-planner-custom-form", workhorse_model: "acme/chat:free")
      |> render_submit()

      assert Workspaces.get_workspace!(ws.id).default_planner == "pi:openrouter/acme/chat:free"

      view |> element("#models-role-change-planner") |> render_click()

      view
      |> form("#models-planner-custom-form", workhorse_model: "openrouter/acme/fast")
      |> render_submit()

      assert Workspaces.get_workspace!(ws.id).default_planner == "pi:openrouter/acme/fast"
    end

    # mix test --only model_profile test/factory_harness_ui/models_page_fixes_test.exs
    @tag :model_profile
    test "profiles match every saved setting and a rejected role leaves all defaults intact",
         %{workspace: ws} do
      catalog = put_in(ModelCatalog.default_snapshot(), [:harnesses, "claude", :installed], false)
      presets = ModelComponents.workspace_model_presets(catalog)
      frontier = Enum.find(presets, &(&1.id == "frontier"))
      assert frontier.assignments.planner.model == "codex"

      {:ok, updated} = Workspaces.set_role_defaults(ws, frontier.assignments)
      assert updated.default_reviewer_reasoning == "high"
      assert ModelComponents.matching_preset_id(updated, presets) == "frontier"
      refute ModelComponents.matching_preset_id(%{updated | default_planner: "claude"}, presets)

      refute ModelComponents.matching_preset_id(
               %{updated | default_reviewer_reasoning: "low"},
               presets
             )

      invalid = %{
        builder: %{model: "tencent/hy4.1-flash"},
        reviewer: %{model: "subq/subq-savant-1.5"}
      }

      assert {:error, _} = Workspaces.set_role_defaults(updated, invalid)
      assert Workspaces.get_workspace!(ws.id).default_builder == updated.default_builder
    end

    test "Concept A supports 1-click workspace profiles, compatible picker drawer filtering, and Catalog Assign jump",
         %{conn: conn, workspace: workspace} do
      {:ok, view, html} = live(conn, ~p"/models?workspace_id=#{workspace.id}")
      assert html =~ "Quick workspace profiles"
      assert has_element?(view, "#models-preset-balanced")
      assert has_element?(view, "#models-preset-workhorse")
      assert has_element?(view, "#models-preset-frontier")

      # Apply Workhorse Saver profile
      view |> element("#models-preset-workhorse") |> render_click()
      updated = Workspaces.get_workspace!(workspace.id)
      assert updated.default_builder == "deepseek/deepseek-v4.1-flash-1214"
      assert updated.default_reviewer == "mistralai/mistral-5-nano"

      view |> element("#models-role-reasoning-builder-max") |> render_click()
      assert Workspaces.get_workspace!(workspace.id).default_builder_reasoning == "max"

      # Open Builder compatible picker drawer and filter
      view |> element("#models-role-change-builder") |> render_click()
      assert has_element?(view, "#models-picker-drawer")
      picker_html = render(view)
      assert picker_html =~ "Choose Builder model"
      refute picker_html =~ "liquid/d1.3"

      view |> form("#models-picker-search-form", query: "muse") |> render_change()
      assert has_element?(view, "#models-picker-drawer button[phx-value-model='meta/muse-ember-1.1']")

      view
      |> element("#models-picker-drawer button[phx-value-model='meta/muse-ember-1.1']")
      |> render_click()

      refute has_element?(view, "#models-picker-drawer")
      assert Workspaces.get_workspace!(workspace.id).default_builder == "meta/muse-ember-1.1"

      # Switch to Catalog tab and jump back to picker via Assign…
      view |> element("#models-tab-catalog") |> render_click()
      view |> element("tr[data-model-key='meta/muse-ember-1.1'] button", "Assign…") |> render_click()
      assert has_element?(view, "#models-picker-drawer")
    end

    test "System & background roles disclosure stays open across :clock_tick and defaults to liquid/d1.3",
         %{conn: conn, workspace: workspace} do
      assert Models.default_decision_model() == "liquid/d1.3"
      assert Models.decision_model?("liquid/d1.3")
      refute Models.harness_supported?("liquid/d1.3")

      {:ok, view, html} = live(conn, ~p"/models?workspace_id=#{workspace.id}")
      refute html =~ ~s(id="models-system-roles-panel")

      expanded = view |> element("#models-system-roles-toggle") |> render_click()
      assert expanded =~ ~s(id="models-system-roles-panel")
      assert expanded =~ "liquid/d1.3"
      assert expanded =~ "Decision API"
      refute expanded =~ "Verification &amp; eval scoring"

      # Simulate the 1-second :clock_tick timer firing while expanded
      send(view.pid, :clock_tick)
      after_tick = render(view)
      assert after_tick =~ ~s(id="models-system-roles-panel")

      # Selecting a non-decision chat model for Decision shows a clear caution hint
      {:ok, _} = Workspaces.set_role_default(workspace, :decision, %{model: "tencent/hy4.1-flash"})
      send(view.pid, {:workspace_updated, workspace.id})
      caution_html = render(view)
      assert caution_html =~ "not a dedicated Decision model"
    end

    test "DecisionRouter calibrated thresholds only silence or propose when clearly confident", %{
      workspace: workspace
    } do
      directives = %{
        model_mentions: [],
        person_mentions: [],
        repo_mentions: [],
        skill_directives: [],
        thread_mentions: [],
        target_model_override: nil,
        requires_retrieval_prepass?: false
      }

      # Ambiguous stay_quiet (0.55 < 0.7) safely replies rather than staying silent
      ambiguous = %{
        "stay_quiet" => %{"type" => "noul", "noul" => 0.55},
        "propose_action" => %{"type" => "noul", "noul" => 0.1},
        "run_planner" => %{"type" => "noul", "noul" => 0.1},
        "action_kind" => %{"type" => "choice", "choice" => "none", "confidence" => 0.9}
      }

      assert {:ok, {:reply, _}, _} =
               FactoryHarnessUi.Runtime.DecisionRouter.classify_decisions_answers(
                 ambiguous,
                 "maybe we should check logs",
                 directives,
                 workspace
               )

      # High-confidence plan gate routes to :plan
      plan_answers = %{
        "stay_quiet" => %{"type" => "noul", "noul" => 0.02},
        "propose_action" => %{"type" => "noul", "noul" => 0.1},
        "run_planner" => %{"type" => "noul", "noul" => 0.88},
        "action_kind" => %{"type" => "choice", "choice" => "none", "confidence" => 0.95}
      }

      assert {:ok, {:plan, %{confidence: 0.88}}, _} =
               FactoryHarnessUi.Runtime.DecisionRouter.classify_decisions_answers(
                 plan_answers,
                 "revise the current spec to cover edge cases",
                 directives,
                 workspace
               )

      # Thread-type guard: start_run is proposed in a spec thread, never in #general
      start_run_answers = %{
        "stay_quiet" => %{"type" => "noul", "noul" => 0.05},
        "propose_action" => %{"type" => "noul", "noul" => 0.96},
        "run_planner" => %{"type" => "noul", "noul" => 0.02},
        "action_kind" => %{"type" => "choice", "choice" => "start_run", "confidence" => 0.98},
        "needs_code_search" => %{"type" => "noul", "noul" => 0.04},
        "needs_workspace_docs" => %{"type" => "noul", "noul" => 0.01},
        "needs_thread_history" => %{"type" => "noul", "noul" => 0.1}
      }

      spec_thread = %{slug: "oauth-pkce", thread_type: "spec"}
      general_thread = %{slug: "general", thread_type: "general"}

      assert {:ok, {:propose_action, %{kind: "start_run"}}, _} =
               FactoryHarnessUi.Runtime.DecisionRouter.classify_decisions_answers(
                 start_run_answers,
                 "kick off the build run",
                 directives,
                 workspace,
                 spec_thread
               )

      assert {:ok, {:reply, _}, _} =
               FactoryHarnessUi.Runtime.DecisionRouter.classify_decisions_answers(
                 start_run_answers,
                 "kick off the build run",
                 directives,
                 workspace,
                 general_thread
               )
    end

    test "ConversationRunner honors DecisionRouter context & tool gates and archive_thread proposal executes only on click",
         %{conn: conn, workspace: workspace, tmp: tmp} do
      creds_file = Path.join(tmp, "conv_creds.json")

      cred_opts = [
        credential_store: {:local_file, creds_file},
        pi_auth_path: nil,
        pi_models_path: nil,
        get_env: fn _ -> nil end
      ]

      {:ok, :local_file} = Credentials.put_key(:openrouter, "sk-or-test-9999", cred_opts)

      ws_doc_dir = FactoryHarnessUi.WorkspaceDocs.workspace_dir(workspace)
      on_exit(fn -> File.rm_rf(ws_doc_dir) end)
      {:ok, _} = FactoryHarnessUi.WorkspaceDocs.write_todo(workspace, "# Todo\n\n- [ ] Ship D1.3 routing\n")

      {:ok, thread} =
        FactoryHarnessUi.Threads.create_thread(workspace, %{
          title: "Decision Routing Spec",
          repo_path: hd(workspace.repo_paths),
          thread_type: "spec"
        })

      test_pid = self()

      http_fun = fn _url, _headers, payload, _opts ->
        send(test_pid, {:conv_payload, payload})
        {:ok, 200, %{"choices" => [%{"message" => %{"content" => "Found it in todo.md"}}]}}
      end

      gates = %{enable_tools?: false, include_workspace_docs?: true, include_rag?: false}

      assert {:ok, _msg} =
               FactoryHarnessUi.Runtime.ConversationRunner.run_turn(
                 thread,
                 "What is in our todo.md?",
                 Keyword.merge(cred_opts,
                   workspace: workspace,
                   routing_gates: gates,
                   http_fun: http_fun,
                   auto_compact: false
                 )
               )

      assert_received {:conv_payload, payload}
      refute Map.has_key?(payload, "tools")
      system_msg = hd(payload["messages"])["content"]
      assert system_msg =~ "Ship D1.3 routing"

      # Proposal-only archive_thread card only archives when explicitly accepted
      {:ok, prop} =
        FactoryHarnessUi.Threads.create_message(thread, %{
          role: "system",
          author: "Decision Router",
          kind: "action_proposal",
          body: "Archive channel",
          metadata: %{
            "kind" => "archive_thread",
            "title" => "Archive channel",
            "summary" => "PR merged",
            "proposal_status" => "pending"
          }
        })

      {:ok, view, html} = live(conn, ~p"/workspaces/#{workspace.id}/threads/#{thread.id}")
      assert html =~ "Archive channel"
      assert is_nil(FactoryHarnessUi.Threads.get_thread!(thread.id).archived_at)

      render_click(view, "accept_action_proposal", %{"id" => to_string(prop.id)})
      assert FactoryHarnessUi.Threads.get_thread!(thread.id).archived_at != nil
    end
  end

  defp remote_entry(key, name, tier, family) do
    %{
      key: key,
      id: key,
      provider: :openrouter,
      display_name: name,
      family: family,
      tier: tier,
      context_length: 200_000,
      pricing_per_1m: %{prompt_usd: 1.0, completion_usd: 2.0},
      capabilities: %{vision: true, tools: true, structured_output: true},
      reasoning_levels: ["low", "medium", "high"]
    }
  end
end
