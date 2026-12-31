defmodule FactoryHarnessUi.Wave1ModelsRolesHygieneTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{
    Credentials,
    ModelCatalog,
    ModelFreshness,
    ModelPreferences,
    Models,
    Threads,
    UtilityModel,
    Workspaces
  }

  setup do
    tmp = Path.join(System.tmp_dir!(), "pal_wave1_#{System.unique_integer([:positive])}")
    repo = Path.join(tmp, "repo")
    File.mkdir_p!(repo)
    on_exit(fn -> File.rm_rf(tmp) end)

    {:ok, workspace} = Workspaces.create_workspace(%{name: "Wave1 WS", repo_paths: [repo]})
    {:ok, workspace: workspace, tmp: tmp, repo: repo}
  end

  describe "OpenRouter & OpenCode Go catalog, tiers, aliases, and freshness" do
    test "fetches, normalizes, persists remote OpenRouter & OpenCode Go models and flags freshness",
         %{workspace: workspace, tmp: tmp} do
      state_dir = Path.join(tmp, "catalog_state")
      File.mkdir_p!(state_dir)
      name = :"wave1_catalog_#{System.unique_integer([:positive])}"

      openrouter_payload = %{
        "data" => [
          %{
            "id" => "anthropic/claude-opus-4.7",
            "name" => "Claude Opus 4.7",
            "context_length" => 200_000,
            "pricing" => %{"prompt" => "0.000015", "completion" => "0.000075"},
            "architecture" => %{"input_modalities" => ["text", "image"]},
            "supported_parameters" => ["tools", "reasoning", "response_format"]
          },
          %{
            "id" => "anthropic/claude-opus-4.5",
            "name" => "Claude Opus 4.5",
            "context_length" => 200_000,
            "pricing" => %{"prompt" => "0.000015", "completion" => "0.000075"}
          },
          %{
            "id" => "google/gemini-2.5-flash",
            "name" => "Gemini 2.5 Flash",
            "context_length" => 1_000_000,
            "pricing" => %{"prompt" => "0.00000015", "completion" => "0.0000006"},
            "architecture" => %{"input_modalities" => ["text", "image"]},
            "supported_parameters" => ["tools", "response_format"]
          }
        ]
      }

      opencode_payload = %{
        "data" => [
          %{
            "id" => "hy4-flash",
            "name" => "HY4 Flash (Go)",
            "context_length" => 960_000,
            "pricing" => %{"prompt" => "0.00000012", "completion" => "0.00000012"}
          }
        ]
      }

      {:ok, _pid} =
        ModelCatalog.start_link(
          name: name,
          state_dir: state_dir,
          auto_refresh: false,
          sources: %{
            "claude" => fn -> {:ok, [%{id: "opus", label: "Opus", default: true}]} end,
            "codex" => fn -> :not_installed end,
            "agy" => fn -> :not_installed end,
            "openrouter" => fn -> {:ok, openrouter_payload} end,
            "opencode_go" => fn -> {:ok, opencode_payload} end
          }
        )

      assert :ok = ModelCatalog.refresh(name)
      snap = ModelCatalog.snapshot(name)

      assert length(ModelCatalog.openrouter_models(snap)) == 3
      assert length(ModelCatalog.opencode_go_models(snap)) == 1

      opus = ModelCatalog.find_remote_model("anthropic/claude-opus-4.7", snap)
      assert opus.tier == :premium
      assert opus.capabilities.vision == true
      assert opus.capabilities.tools == true

      flash = ModelCatalog.find_remote_model("google/gemini-2.5-flash", snap)
      assert flash.tier == :workhorse
      assert flash.capabilities.vision == true

      go_model = ModelCatalog.find_remote_model("opencode-go/hy4-flash", snap)
      assert go_model.provider == :opencode_go
      assert go_model.tier == :workhorse

      # Alias resolution prefers latest matching model in preferred list / catalog
      assert {:ok, "anthropic/claude-opus-4.7"} =
               Models.resolve_alias("@opus", ["anthropic/claude-opus-4.5", "anthropic/claude-opus-4.7"], snap)

      assert {:ok, "google/gemini-2.5-flash"} = Models.resolve_alias("@neon", [], snap)

      # Freshness watcher flags both outdated (4.5 -> 4.7) and delisted models
      {:ok, _} = ModelPreferences.star("anthropic/claude-opus-4.5")
      {:ok, _} = ModelPreferences.star("legacy/delisted-model-1")

      alerts = ModelFreshness.analyze(ModelPreferences.list(), [workspace], snap)
      outdated = Enum.find(alerts, &(&1.model_key == "anthropic/claude-opus-4.5"))
      unavailable = Enum.find(alerts, &(&1.model_key == "legacy/delisted-model-1"))

      assert outdated.status == :outdated
      assert outdated.recommended_key == "anthropic/claude-opus-4.7"
      assert unavailable.status == :unavailable

      # Upgrade replaces starred key cleanly
      assert {:ok, %{preferred_updated: true}} =
               ModelFreshness.upgrade_model("anthropic/claude-opus-4.5", "anthropic/claude-opus-4.7")

      prefs = ModelPreferences.list()
      assert "anthropic/claude-opus-4.7" in prefs
      refute "anthropic/claude-opus-4.5" in prefs
    end

    test "routes OpenCode Go completions with x-opencode-session header", %{tmp: tmp} do
      creds_file = Path.join(tmp, "creds.json")
      cred_opts = [credential_store: {:local_file, creds_file}, pi_auth_path: nil, pi_models_path: nil, get_env: fn _ -> nil end]
      {:ok, :local_file} = Credentials.put_key(:opencode_go, "ocg-secret-1234", cred_opts)

      http_fun = fn url, headers, payload, _opts ->
        assert url == "https://opencode.ai/inference/go/openai/v1/chat/completions"
        assert {"x-opencode-session", "ses_thread_42"} in headers
        assert payload["model"] == "hy4-flash"
        {:ok, 200, %{"choices" => [%{"message" => %{"content" => "ready"}}]}}
      end

      assert {:ok, %{content: "ready", model: "hy4-flash"}} =
               UtilityModel.complete(
                 "opencode-go/hy4-flash",
                 "sys",
                 "hi",
                 Keyword.merge(cred_opts, session_id: "ses_thread_42", http_fun: http_fun)
               )
    end
  end

  # mix test --only wave1_regression test/factory_harness_ui/wave1_models_roles_hygiene_test.exs
  describe "model and thread regressions" do
    @describetag :wave1_regression

    test "an unavailable provider never recommends another gateway", %{workspace: ws} do
      go = %{
        key: "opencode-go/alpha",
        provider: :opencode_go,
        family: nil,
        tier: :workhorse,
        display_name: "Alpha"
      }

      router = %{go | key: "vendor/alpha", provider: :openrouter}
      old = "opencode-go/retired"
      remote = %{openrouter: [router], opencode_go: []}

      assert ModelFreshness.analyze([old], [], %{remote: remote}) == []

      assert ModelFreshness.analyze(["vendor/retired"], [], %{
               remote: %{openrouter: [], opencode_go: [go]}
             }) == []

      assert [%{recommended_key: "opencode-go/alpha"}] =
               ModelFreshness.analyze([old], [], %{remote: %{remote | opencode_go: [go]}})

      assert {:ok, _} = Workspaces.set_role_default(ws, :utility, %{model: old})
      assert {:error, _} = ModelFreshness.upgrade_model(old, router.key)
      assert Workspaces.get_workspace!(ws.id).default_utility == old
    end

    test "upgrading an explicit Pi default preserves existing threads and counts changes once",
         %{workspace: ws} do
      old = "vendor/example-1"
      new = "vendor/example-2"
      planner = "pi:openrouter/" <> old
      {:ok, ws} = Workspaces.set_role_default(ws, :planner, %{model: planner})
      {:ok, ws} = Workspaces.set_role_default(ws, :builder, %{model: old})
      {:ok, thread} = Threads.create_thread(ws, %{title: "History"})
      alert = %{model_key: old, recommended_key: new}
      assert {:ok, 1} = ModelFreshness.upgrade_all([alert, alert])

      updated = Workspaces.get_workspace!(ws.id)
      assert updated.default_planner == "pi:openrouter/" <> new
      assert updated.default_builder == new
      assert Threads.get_thread!(thread.id).planner == planner
    end

    test "OpenCode Go stays available for utility but cannot become an OpenRouter harness",
         %{workspace: ws} do
      key = "opencode-go/hy4-flash"
      assert {:ok, ^key} = ModelPreferences.star(key)
      assert ModelPreferences.planner_value(key) == nil
      assert {:error, _} = FactoryHarnessUi.PlannerSelection.workhorse_value(key)

      assert {:error, _} =
               Workspaces.set_role_default(ws, :planner, %{model: "pi:openrouter/" <> key})

      assert {:error, _} = Workspaces.set_role_default(ws, :builder, %{model: key})
      assert {:error, _} = Threads.create_thread(ws, %{reviewer: key})

      assert {:ok, %{default_utility: ^key}} =
               Workspaces.set_role_default(ws, :utility, %{model: key})
    end

    test "Accounts can save and delete the OpenCode Go key", %{conn: conn, tmp: tmp} do
      previous = Application.fetch_env(:factory_harness_ui, :credentials_opts)

      opts = [
        credential_store: {:local_file, Path.join(tmp, "keys.json")},
        pi_auth_path: nil,
        pi_models_path: nil,
        get_env: fn _ -> nil end
      ]

      Application.put_env(:factory_harness_ui, :credentials_opts, opts)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:factory_harness_ui, :credentials_opts, value)
          :error -> Application.delete_env(:factory_harness_ui, :credentials_opts)
        end
      end)

      {:ok, view, _} = live(conn, ~p"/accounts")
      render_async(view)
      view |> element("#credential-row-opencode_go [phx-click=edit_credential]") |> render_click()

      view
      |> form("#credential-form-opencode_go", credential: %{secret: "test-key-1234"})
      |> render_submit()

      assert {:ok, "test-key-1234", :local_file} = Credentials.get_stored_key(:opencode_go, opts)
      render_async(view)

      view
      |> element("#credential-row-opencode_go [phx-click=delete_credential]")
      |> render_click()

      assert :error = Credentials.get_stored_key(:opencode_go, opts)
    end

    test "the last archived channel can be reopened and restored after navigation",
         %{conn: conn, workspace: ws} do
      {:ok, thread} = Threads.create_thread(ws, %{title: "Only channel"})
      {:ok, _} = Threads.archive_thread(thread)
      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}")
      view |> element("#toggle-archived-threads") |> render_click()
      view |> element("#archived-threads-list a") |> render_click()
      assert_patch(view, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
      view |> element("#unarchive-thread-btn") |> render_click()
      assert is_nil(Threads.get_thread!(thread.id).archived_at)
    end

    test "deleted comments stay out of stale search results and new prompt context until undo",
         %{workspace: ws, tmp: tmp} do
      alias FactoryHarnessUi.{Search, Runtime.PlannerRunner}
      {:ok, thread} = Threads.create_thread(ws, %{thread_type: "research"})

      {:ok, msg} =
        Threads.create_message(thread, %{role: "user", author: "You", body: "coriander"})

      {:ok, reply} =
        Threads.create_message(thread, %{role: "planner", author: "Planner", body: "basil"})

      assert {:error, :forbidden} = Threads.soft_delete_message(reply)
      Search.Indexer.run_pass(thread.id)
      assert {:ok, %{results: [_]}} = Search.query(ws.id, "coriander")

      {:ok, deleted} = Threads.soft_delete_message(msg)
      assert {:error, :message_deleted} = Threads.edit_message(msg, "stale")
      assert {:ok, %{results: []}} = Search.query(ws.id, "coriander")
      refute Threads.handoff_conversation(thread) =~ "coriander"
      prompt = PlannerRunner.build_prompt(thread, "continue")
      assert prompt =~ "basil"
      refute prompt =~ "coriander"

      opts = [credential_store: {:local_file, Path.join(tmp, "handoff-keys.json")}]
      {:ok, _} = Credentials.put_key(:opencode_go, "test-key-1234", opts)

      stub = fn _, _, payload, _ ->
        send(self(), {:handoff, payload["messages"]})
        {:ok, 200, %{"choices" => [%{"message" => %{"content" => "Summary"}}]}}
      end

      assert {:ok, _} =
               UtilityModel.synthesize_handoff(
                 thread,
                 opts ++ [model: "opencode-go/alpha", http_fun: stub]
               )

      assert_received {:handoff, messages}
      content = Enum.find(messages, &(&1["role"] == "user"))["content"]
      assert content =~ "basil"
      refute content =~ "coriander"

      {:ok, _} = Threads.restore_message(deleted)
      assert Threads.handoff_conversation(thread) =~ "coriander"
    end
  end

  describe "Universal roles & preferred seeding" do
    test "persists conversation, decision, vision, and judgement role defaults on workspace", %{
      workspace: workspace
    } do
      assert Workspaces.effective_conversation_model(workspace) == Models.default_conversation_model()
      assert Workspaces.effective_decision_model(workspace) == Models.default_decision_model()
      assert Workspaces.effective_vision_model(workspace) == Models.default_vision_model()
      assert Workspaces.effective_judgement_model(workspace) == Models.default_judgement_model()

      {:ok, ws} =
        Workspaces.set_role_default(workspace, :conversation, %{model: "anthropic/claude-opus-4.7"})

      {:ok, ws} = Workspaces.set_role_default(ws, :decision, %{model: "tencent/hy4.1-flash"})
      {:ok, ws} = Workspaces.set_role_default(ws, :vision, %{model: "google/gemini-2.5-flash"})
      {:ok, ws} = Workspaces.set_role_default(ws, :judgement, %{model: "openai/gpt-5.4"})

      assert ws.default_conversation == "anthropic/claude-opus-4.7"
      assert ws.default_decision == "tencent/hy4.1-flash"
      assert ws.default_vision == "google/gemini-2.5-flash"
      assert ws.default_judgement == "openai/gpt-5.4"

      {:ok, seeded} = ModelPreferences.seed_defaults_if_empty()
      assert length(seeded) >= 5
      assert "google/gemini-3.8-flash" in seeded
      assert "anthropic/claude-opus-5.6" in seeded
      assert "openai/gpt-6.3-astra" in seeded
    end
  end

  describe "Soft channel archiving and message edit/soft-delete/undo" do
    test "archives and restores threads and edits/soft-deletes/restores messages via LiveView", %{
      conn: conn,
      workspace: workspace
    } do
      {:ok, thread} = Threads.create_thread(workspace, %{title: "Archive Target"})
      {:ok, msg} = Threads.create_message(thread, %{role: "user", author: "You", kind: "chat", body: "Initial comment"})

      {:ok, view, html} = live(conn, ~p"/workspaces/#{workspace.id}/threads/#{thread.id}")
      assert html =~ "Initial comment"
      assert has_element?(view, "#header-more-btn")

      # Edit message inline
      view |> element("#message-#{msg.id} button", "Edit") |> render_click()
      view
      |> form("#edit-message-form-#{msg.id}", %{"body" => "Edited comment text"})
      |> render_submit()

      edited_html = render(view)
      assert edited_html =~ "Edited comment text"
      assert edited_html =~ "(edited)"

      # Soft-delete message and undo
      view |> element("#message-#{msg.id} button", "Delete") |> render_click()
      assert render(view) =~ "Message deleted."

      view |> element("#message-#{msg.id} button", "Undo") |> render_click()
      assert render(view) =~ "Edited comment text"

      # Archive thread via ⋯ overflow menu -> disappears from active list, appears under Archived toggle
      view |> element("#header-more-btn") |> render_click()
      view |> element("#archive-thread-btn") |> render_click()
      assert Threads.list_threads(workspace.id) == []
      assert length(Threads.list_threads(workspace.id, archived: :archived)) == 1
      assert render(view) =~ "Restore channel"

      # Restore thread
      view |> element("#unarchive-thread-btn") |> render_click()
      assert length(Threads.list_threads(workspace.id)) == 1
      assert Threads.list_threads(workspace.id, archived: :archived) == []
    end

    test "Models page renders universal roles, system roles disclosure, and seed starter action", %{
      conn: conn,
      workspace: workspace
    } do
      {:ok, view, html} = live(conn, ~p"/models?workspace_id=#{workspace.id}")
      assert html =~ "Work role defaults"
      assert html =~ "Conversation"
      assert html =~ "System &amp; background roles"

      expanded = view |> element("#models-system-roles-toggle") |> render_click()
      assert expanded =~ "Decision API"
      assert expanded =~ "Image analysis"
      assert expanded =~ "General / Utility"
      refute expanded =~ "Verification &amp; eval scoring"

      view |> element("button", "Seed starter models") |> render_click()
      assert length(ModelPreferences.list()) >= 5
    end
  end
end
