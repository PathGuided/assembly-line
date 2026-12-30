defmodule FactoryHarnessUi.ModelCatalogTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{ModelCatalog, PlannerSelection, Threads, Workspaces}

  setup do
    tmp =
      Path.join(System.tmp_dir!(), "fh_model_catalog_#{System.unique_integer([:positive])}")

    File.mkdir_p!(tmp)
    name = :"model_catalog_test_#{System.unique_integer([:positive])}"

    on_exit(fn -> File.rm_rf!(tmp) end)

    %{tmp_dir: tmp, catalog_name: name, state_dir: tmp}
  end

  defp start_catalog(%{catalog_name: name, state_dir: state_dir}, opts \\ []) do
    opts =
      Keyword.merge(
        [
          name: name,
          state_dir: state_dir,
          auto_refresh: false,
          pi_installed: true
        ],
        opts
      )

    {:ok, pid} = ModelCatalog.start_link(opts)

    on_exit(fn ->
      if Process.alive?(pid), do: Process.exit(pid, :kill)
    end)

    {pid, name}
  end

  defp fixture(name) do
    Path.expand("../fixtures/model_catalog/#{name}", __DIR__)
    |> File.read!()
  end

  describe "planner selection parsing" do
    test "parses bare values, models, and models containing colons" do
      assert {:ok, %{harness: "claude", model: nil}} = PlannerSelection.parse("claude")
      assert {:ok, %{harness: "claude", model: "opus"}} = PlannerSelection.parse("claude:opus")

      assert {:ok, %{harness: "pi", model: "openrouter/vendor/model:tag"}} =
               PlannerSelection.parse("pi:openrouter/vendor/model:tag")

      assert PlannerSelection.harness("codex:gpt-x") == "codex"
      assert PlannerSelection.model("codex:gpt-x") == "gpt-x"
      assert PlannerSelection.model("agy") == nil
    end

    test "rejects blank, dash-led, control-char, overlong, and sentinel model parts" do
      for value <- [
            "claude:",
            "claude:-opus",
            "claude:op\nus",
            "claude:" <> String.duplicate("a", 201),
            PlannerSelection.other_workhorse_sentinel()
          ] do
        assert {:error, _} = PlannerSelection.validate(value),
               "expected #{inspect(value)} invalid"

        refute PlannerSelection.valid?(value)
      end

      assert PlannerSelection.validate("claude:opus") == :ok
      assert PlannerSelection.validate("claude") == :ok
      assert PlannerSelection.validate("codex:a:b:c") == :ok
    end

    test "edge whitespace and control characters in harness/model are rejected, not trimmed" do
      for value <- [
            "claude:opus\n",
            "claude:opus\r",
            "claude:opus\u0085",
            "claude: opus",
            "claude:opus ",
            "claude:\topus",
            "claude :opus",
            " claude:opus"
          ] do
        assert {:error, _} = PlannerSelection.validate(value),
               "expected #{inspect(value)} invalid"

        assert {:error, _} = PlannerSelection.parse(value),
               "expected #{inspect(value)} unparseable"
      end
    end

    test "claude fetch timeout kills the CLI process", ctx do
      pidfile = Path.join(ctx.tmp_dir, "child_pid")

      script = """
      #!/bin/sh
      echo $$ > #{pidfile}
      exec sleep 30
      """

      executable = Path.join(ctx.tmp_dir, "hanging-claude")
      File.write!(executable, script)
      File.chmod!(executable, 0o755)

      assert {:error, :timeout} =
               ModelCatalog.fetch_claude(executable, %{timeout_ms: 400, cd: ctx.tmp_dir})

      child_pid =
        pidfile |> File.read!() |> String.trim() |> String.to_integer()

      assert eventually_dead(child_pid, 20),
             "timed-out CLI process #{child_pid} was left running"
    end

    test "workhorse_value requires vendor/model and builds the stored pi value" do
      assert {:ok, "pi:openrouter/deepseek/deepseek-v4"} =
               PlannerSelection.workhorse_value("deepseek/deepseek-v4")

      assert {:ok, "pi:openrouter/deepseek/deepseek-v4"} =
               PlannerSelection.workhorse_value("openrouter/deepseek/deepseek-v4")

      assert {:error, _} = PlannerSelection.workhorse_value("novendor")
      assert {:error, _} = PlannerSelection.workhorse_value("/model")
      assert {:error, _} = PlannerSelection.workhorse_value("vendor/-model")
      assert {:error, _} = PlannerSelection.workhorse_value("")
    end
  end

  describe "source parsers against confirmed fixtures" do
    test "claude initialize response yields models and the reported default" do
      assert {:ok, %{models: models, default_model: default_model}} =
               ModelCatalog.parse_claude_models(fixture("claude_initialize.jsonl"))

      ids = Enum.map(models, & &1.id)
      assert ids == ["opus", "fable", "sonnet", "haiku", "claude-opus-5-5"]
      assert Enum.find(models, &(&1.id == "opus")).label == "Opus 5.6"
      assert Enum.find(models, &(&1.id == "opus")).default == true
      assert default_model == %{id: "claude-opus-5-6", label: "Opus 5.6"}
    end

    test "codex model/list response yields models and the flagged default" do
      assert {:ok, %{models: models, default_model: default_model}} =
               ModelCatalog.parse_codex_models(fixture("codex_model_list.jsonl"))

      assert Enum.map(models, & &1.id) == ["gpt-6.3-astra", "gpt-6.2-astra"]
      default_entry = Enum.find(models, &(&1.id == "gpt-6.3-astra"))
      assert default_entry.label == "GPT-6.3-Astra"
      assert default_entry.default == true
      assert default_model == %{id: "gpt-6.3-astra", label: "GPT-6.3-Astra"}
    end

    test "agy models output yields tab-separated models" do
      assert {:ok, %{models: models, default_model: nil}} =
               ModelCatalog.parse_agy_models(fixture("agy_models.txt"))

      assert Enum.map(models, & &1.id) == [
               "gemini-4-neon-high",
               "gemini-4-neon-low",
               "claude-opus-5-5-medium",
               "claude-opus-5-5-high"
             ]

      assert Enum.find(models, &(&1.id == "gemini-4-neon-high")).label == "Gemini Neon (High)"
    end

    test "claude fetch handles a response split across chunks", ctx do
      response =
        ~s|{"type":"control_response","response":{"subtype":"success","request_id":"model-catalog","response":{"models":[{"value":"default","resolvedModel":"claude-opus-5-6","displayName":"Default"},{"value":"opus","resolvedModel":"claude-opus-5-6","displayName":"Opus 5.6"}]}}}|

      {first, rest} = String.split_at(response, 60)

      script = """
      #!/bin/sh
      read _line
      printf '%s\n' '{"type":"system","subtype":"init"}'
      printf '%s' '#{first}'
      sleep 0.2
      printf '%s\n' '#{rest}'
      sleep 5
      """

      executable = Path.join(ctx.tmp_dir, "fake-claude")
      File.write!(executable, script)
      File.chmod!(executable, 0o755)

      assert {:ok, %{models: models, default_model: default_model}} =
               ModelCatalog.fetch_claude(executable, %{timeout_ms: 5_000, cd: ctx.tmp_dir})

      assert [%{id: "opus", label: "Opus 5.6", default: true}] = models
      assert default_model == %{id: "claude-opus-5-6", label: "Opus 5.6"}
    end

    test "codex fetch drives initialize then model/list over app-server", ctx do
      models_json =
        ~s|{"jsonrpc":"2.0","id":2,"result":{"data":[{"id":"gpt-x","model":"gpt-x","displayName":"GPT X","isDefault":true,"hidden":false,"supportedReasoningEfforts":[{"reasoningEffort":"low"},{"reasoningEffort":"medium"},{"reasoningEffort":"high"}]}],"nextCursor":null}}|

      script = """
      #!/bin/sh
      read _init_line
      printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"userAgent":"fake"}}'
      read _initialized_line
      read _list_line
      printf '%s\n' '#{models_json}'
      sleep 5
      """

      executable = Path.join(ctx.tmp_dir, "fake-codex")
      File.write!(executable, script)
      File.chmod!(executable, 0o755)

      assert {:ok, %{models: models, default_model: default_model}} =
               ModelCatalog.fetch_codex(executable, %{timeout_ms: 5_000, cd: ctx.tmp_dir})

      assert [
               %{
                 id: "gpt-x",
                 label: "GPT X",
                 default: true,
                 reasoning_levels: ["low", "medium", "high"]
               }
             ] = models

      assert default_model == %{id: "gpt-x", label: "GPT X"}
    end

    test "codex parse keeps reasoning levels for fixtures", _ctx do
      line = fixture("codex_model_list.jsonl") |> String.split("\n", trim: true) |> hd()

      assert {:ok, %{models: [%{reasoning_levels: ["medium"]} | _]}} =
               ModelCatalog.parse_codex_models(line)
    end

    test "unparseable output is an error, never raw models" do
      assert {:error, _} = ModelCatalog.parse_claude_models("not json")
      assert {:error, _} = ModelCatalog.parse_codex_models("not json")
      assert {:error, _} = ModelCatalog.parse_agy_models("Fetching available models...\n")
    end
  end

  # Polls `kill -0 <pid>` until the process is gone or attempts run out.
  defp eventually_dead(_pid, 0), do: false

  defp eventually_dead(pid, attempts_left) do
    case System.cmd("kill", ["-0", Integer.to_string(pid)], stderr_to_stdout: true) do
      {_output, 0} ->
        Process.sleep(100)
        eventually_dead(pid, attempts_left - 1)

      _ ->
        true
    end
  end

  describe "catalog cache" do
    test "first launch offers Claude aliases and only defaults elsewhere", ctx do
      {_pid, name} = start_catalog(ctx)
      snap = ModelCatalog.snapshot(name)

      assert Enum.map(snap.harnesses["claude"].models, & &1.id) ==
               ["fable", "opus", "sonnet", "haiku"]

      assert snap.harnesses["codex"].models == []
      assert snap.harnesses["agy"].models == []
      assert snap.pi_installed == true
    end

    test "refresh success replaces models, records time, clears error, broadcasts", ctx do
      sources = %{
        claude: fn ->
          {:ok,
           [
             %{id: "opus", label: "Opus 5.6", default: true},
             %{id: "haiku", label: "Haiku 5.5"}
           ]}
        end,
        codex: fn -> {:ok, [%{id: "gpt-x", label: "GPT X", default: true}]} end,
        agy: fn -> {:ok, [%{id: "gemini-x", label: "Gemini X"}]} end
      }

      {_pid, name} = start_catalog(ctx, sources: sources)
      Phoenix.PubSub.subscribe(FactoryHarnessUi.PubSub, ModelCatalog.topic())

      assert :ok = ModelCatalog.refresh(name)
      assert_receive {:model_catalog_updated, %{harnesses: broadcasted}}
      assert Enum.map(broadcasted["claude"].models, & &1.id) == ["opus", "haiku"]

      snap = ModelCatalog.snapshot(name)
      assert snap.harnesses["claude"].default_model == %{id: "opus", label: "Opus 5.6"}
      assert %DateTime{} = snap.harnesses["claude"].refreshed_at
      assert snap.harnesses["claude"].last_error == nil
      assert snap.harnesses["codex"].models |> hd() |> Map.get(:label) == "GPT X"
    end

    test "reasoning levels survive refresh, file save, restart and helper lookup", ctx do
      sources = %{
        claude: fn -> {:ok, [%{id: "opus", label: "Opus", default: true}]} end,
        codex: fn ->
          {:ok,
           [
             %{
               id: "gpt-x",
               label: "GPT X",
               default: true,
               reasoning_levels: ["low", "medium", "high"]
             }
           ]}
        end,
        agy: fn -> {:ok, []} end
      }

      {_pid, name} = start_catalog(ctx, sources: sources)
      assert :ok = ModelCatalog.refresh(name)

      saved = Path.join(ctx.state_dir, "model_catalog.json") |> File.read!() |> Jason.decode!()
      assert saved["version"] == 1

      [model] = get_in(saved, ["harnesses", "codex", "models"])
      assert model["reasoning_levels"] == ["low", "medium", "high"]

      {_pid2, name2} = start_catalog(ctx, name: :"#{ctx.catalog_name}_restart", sources: sources)
      snap = ModelCatalog.snapshot(name2)
      assert [%{reasoning_levels: ["low", "medium", "high"]}] = snap.harnesses["codex"].models

      entry = FactoryHarnessUiWeb.ThreadLive.Helpers.model_catalog_entry(snap, "codex")
      assert [%{reasoning_levels: ["low", "medium", "high"]}] = entry.models
    end

    # mix test test/factory_harness_ui/model_catalog_test.exs --only catalog_recovery
    @tag :catalog_recovery
    test "a worker exit releases waiters and allows another refresh", ctx do
      parent = self()

      source = fn ->
        send(parent, {:fetching, self()})

        receive do
          :finish -> {:ok, [%{id: "opus", label: "Opus"}]}
        end
      end

      sources = %{claude: source, codex: {:error, :missing}, agy: {:error, :missing}}
      {pid, name} = start_catalog(ctx, sources: sources)
      first = Task.async(fn -> ModelCatalog.refresh(name) end)
      assert_receive {:fetching, _}, 1_000
      Process.exit(:sys.get_state(pid).refreshing.pid, :kill)
      assert Task.await(first, 1_000) == {:error, :refresh_failed}

      retry = Task.async(fn -> ModelCatalog.refresh(name) end)
      assert_receive {:fetching, worker}, 1_000
      send(worker, :finish)
      assert Task.await(retry, 1_000) == :ok
      assert [%{id: "opus"}] = ModelCatalog.snapshot(name).harnesses["claude"].models
    end

    test "a hanging source does not delay reads and times out cleanly", ctx do
      sources = %{
        claude: fn ->
          Process.sleep(5_000)
          {:ok, [%{id: "opus", label: "Opus"}]}
        end,
        codex: fn -> {:ok, [%{id: "gpt-x", label: "GPT X"}]} end,
        agy: fn -> {:ok, [%{id: "gemini-x", label: "Gemini X"}]} end
      }

      {_pid, name} = start_catalog(ctx, sources: sources, timeout_ms: 300)
      assert :ok = ModelCatalog.refresh_async(name)

      started = System.monotonic_time(:millisecond)
      snap = ModelCatalog.snapshot(name)
      elapsed = System.monotonic_time(:millisecond) - started

      assert elapsed < 1_000
      # Still serving the pre-refresh (first-launch) list from cache.
      assert Enum.map(snap.harnesses["claude"].models, & &1.id) ==
               ["fable", "opus", "sonnet", "haiku"]

      # Joining the in-flight refresh completes quickly via the timeout.
      join_started = System.monotonic_time(:millisecond)
      assert :ok = ModelCatalog.refresh(name)
      assert System.monotonic_time(:millisecond) - join_started < 3_000

      snap = ModelCatalog.snapshot(name)
      assert snap.harnesses["claude"].last_error =~ "timeout"

      assert Enum.map(snap.harnesses["claude"].models, & &1.id) ==
               ["fable", "opus", "sonnet", "haiku"]

      assert [%{id: "gpt-x"}] = snap.harnesses["codex"].models
    end

    test "failed and empty refreshes keep the last good list; other harnesses update", ctx do
      {:ok, control} = Agent.start_link(fn -> :v1 end)

      sources = %{
        "claude" => fn ->
          case Agent.get(control, & &1) do
            :v1 -> {:ok, [%{id: "opus", label: "Opus v1"}]}
            :v2 -> {:ok, [%{id: "opus", label: "Opus v2"}]}
            :error -> {:error, :boom}
            :empty -> {:ok, []}
          end
        end,
        "codex" => fn ->
          case Agent.get(control, & &1) do
            :error -> {:error, :boom}
            _ -> {:ok, [%{id: "gpt-x", label: "GPT X"}]}
          end
        end,
        "agy" => fn ->
          case Agent.get(control, & &1) do
            :error -> {:error, :boom}
            :v2 -> {:ok, [%{id: "gemini-new", label: "Gemini New"}]}
            _ -> {:ok, [%{id: "gemini-x", label: "Gemini X"}]}
          end
        end
      }

      {_pid, name} = start_catalog(ctx, sources: sources)
      assert :ok = ModelCatalog.refresh(name)
      first = ModelCatalog.snapshot(name)
      assert [%{label: "Opus v1"}] = first.harnesses["claude"].models
      refreshed_at = first.harnesses["claude"].refreshed_at

      Agent.update(control, fn _ -> :error end)
      assert :ok = ModelCatalog.refresh(name)
      after_error = ModelCatalog.snapshot(name)
      assert [%{label: "Opus v1"}] = after_error.harnesses["claude"].models
      assert after_error.harnesses["claude"].refreshed_at == refreshed_at
      assert after_error.harnesses["claude"].last_error != nil

      Agent.update(control, fn _ -> :empty end)
      assert :ok = ModelCatalog.refresh(name)
      after_empty = ModelCatalog.snapshot(name)
      assert [%{label: "Opus v1"}] = after_empty.harnesses["claude"].models
      assert after_empty.harnesses["claude"].last_error != nil

      # One failure (claude empty is covered above; here codex fails in
      # :v2? no) — in :v2 claude and agy update while codex keeps GPT X.
      Agent.update(control, fn _ -> :v2 end)
      assert :ok = ModelCatalog.refresh(name)
      after_v2 = ModelCatalog.snapshot(name)
      assert [%{label: "Opus v2"}] = after_v2.harnesses["claude"].models
      assert [%{id: "gemini-new"}] = after_v2.harnesses["agy"].models
      assert [%{id: "gpt-x"}] = after_v2.harnesses["codex"].models
      assert after_v2.harnesses["claude"].last_error == nil
    end

    test "a source failure for one harness leaves the others updated", ctx do
      sources = %{
        claude: fn -> {:ok, [%{id: "opus", label: "Opus Fresh"}]} end,
        codex: fn -> {:error, :listing_failed} end,
        agy: fn -> {:ok, [%{id: "gemini-fresh", label: "Gemini Fresh"}]} end
      }

      {_pid, name} = start_catalog(ctx, sources: sources)
      assert :ok = ModelCatalog.refresh(name)
      snap = ModelCatalog.snapshot(name)

      assert [%{label: "Opus Fresh"}] = snap.harnesses["claude"].models
      assert [%{id: "gemini-fresh"}] = snap.harnesses["agy"].models
      assert snap.harnesses["codex"].models == []
      assert snap.harnesses["codex"].last_error != nil
      assert snap.harnesses["codex"].refreshed_at == nil
    end

    test "a restart reloads the saved list without a refresh", ctx do
      sources = %{
        claude: fn -> {:ok, [%{id: "opus", label: "Opus Saved", default: true}]} end,
        codex: fn -> {:ok, [%{id: "gpt-saved", label: "GPT Saved"}]} end,
        agy: fn -> {:ok, [%{id: "gemini-saved", label: "Gemini Saved"}]} end
      }

      {pid, name} = start_catalog(ctx, sources: sources)
      assert :ok = ModelCatalog.refresh(name)
      assert File.exists?(Path.join(ctx.state_dir, "model_catalog.json"))

      GenServer.stop(pid)

      {_pid2, _name2} =
        start_catalog(ctx, sources: %{})

      snap = ModelCatalog.snapshot(name)
      assert [%{id: "opus", label: "Opus Saved"}] = snap.harnesses["claude"].models
      assert [%{id: "gpt-saved"}] = snap.harnesses["codex"].models
      assert %DateTime{} = snap.harnesses["claude"].refreshed_at
    end

    test "a corrupt or unknown-version file starts cleanly with defaults", ctx do
      path = Path.join(ctx.state_dir, "model_catalog.json")
      File.write!(path, "{not json")

      {_pid, name} = start_catalog(ctx)
      snap = ModelCatalog.snapshot(name)

      assert Enum.map(snap.harnesses["claude"].models, & &1.id) == [
               "fable",
               "opus",
               "sonnet",
               "haiku"
             ]

      assert snap.harnesses["codex"].models == []
    end

    test "an unknown-version file is treated as empty", ctx do
      path = Path.join(ctx.state_dir, "model_catalog.json")

      File.write!(
        path,
        Jason.encode!(%{
          "version" => 999,
          "harnesses" => %{"claude" => %{"models" => [%{"id" => "bogus", "label" => "Bogus"}]}}
        })
      )

      {_pid, name} = start_catalog(ctx)
      snap = ModelCatalog.snapshot(name)
      refute Enum.any?(snap.harnesses["claude"].models, &(&1.id == "bogus"))
    end
  end

  describe "menu data" do
    defp sample_snapshot do
      %{
        harnesses: %{
          "claude" => %{
            installed: true,
            models: [
              %{id: "opus", label: "Opus", default: true},
              %{id: "sonnet", label: "Sonnet", default: false}
            ],
            default_model: %{id: "claude-opus-5-6", label: "Opus 5.6"},
            refreshed_at: nil,
            last_error: nil
          },
          "codex" => %{
            installed: false,
            models: [%{id: "gpt-x", label: "GPT X", default: true}],
            default_model: %{id: "gpt-x", label: "GPT X"},
            refreshed_at: nil,
            last_error: nil
          },
          "agy" => %{
            installed: true,
            models: [],
            default_model: nil,
            refreshed_at: nil,
            last_error: nil
          }
        },
        pi_installed: false
      }
    end

    test "groups by harness with a leading default entry and a workhorse tail" do
      groups = ModelCatalog.menu_groups("claude:opus", sample_snapshot())
      headings = Enum.map(groups, & &1.heading)

      # Codex is uninstalled and not selected, so it is omitted.
      assert headings == ["Claude Code", "Antigravity", "Workhorse (requires Pi)"]

      claude = Enum.find(groups, &(&1.harness == "claude"))
      assert Enum.map(claude.options, & &1.value) == ["claude", "claude:opus", "claude:sonnet"]
      assert hd(claude.options).label == "Default model (Opus 5.6)"

      agy = Enum.find(groups, &(&1.harness == "agy"))
      assert [%{value: "agy", default: true}] = agy.options

      workhorse = List.last(groups)
      assert workhorse.disabled == true
      assert Enum.any?(workhorse.options, &(&1.value == "pi:openrouter/tencent/hy4.1-flash"))
      assert List.last(workhorse.options).label == "Other workhorse model…"
      assert List.last(workhorse.options).value == PlannerSelection.other_workhorse_sentinel()
    end

    test "a missing selected model stays visible and marked" do
      groups = ModelCatalog.menu_groups("claude:retired-model", sample_snapshot())
      claude = Enum.find(groups, &(&1.harness == "claude"))
      missing = Enum.find(claude.options, & &1.missing)

      assert missing.value == "claude:retired-model"
      assert missing.label =~ "not in current list"
    end

    test "an uninstalled selected harness keeps its group and selection marked" do
      groups = ModelCatalog.menu_groups("codex:gpt-x", sample_snapshot())
      codex = Enum.find(groups, &(&1.harness == "codex"))

      assert codex != nil
      selected = Enum.find(codex.options, &(&1.value == "codex:gpt-x"))
      assert selected.label =~ "not installed"
    end

    test "a bare selected value shows the reported default model name" do
      groups = ModelCatalog.menu_groups("claude", sample_snapshot())
      claude = Enum.find(groups, &(&1.harness == "claude"))
      assert hd(claude.options).label == "Default model (Opus 5.6)"
    end

    test "a custom workhorse selection stays visible; presets are never default" do
      snap = put_in(sample_snapshot(), [:pi_installed], true)
      groups = ModelCatalog.menu_groups("pi:openrouter/acme/custom-1", snap)
      workhorse = List.last(groups)

      assert workhorse.heading == "Workhorse (via Pi)"
      assert workhorse.disabled == false

      custom = Enum.find(workhorse.options, &(&1.value == "pi:openrouter/acme/custom-1"))
      assert custom != nil
      assert custom.label =~ "not in current list"

      # Selecting the sentinel alone never selects a preset by default.
      groups2 = ModelCatalog.menu_groups("claude", snap)
      refute Enum.any?(List.last(groups2).options, &(&1.value == "claude"))
    end

    test "workhorse presets are the openrouter builder presets, de-duplicated" do
      presets = ModelCatalog.workhorse_presets()
      values = Enum.map(presets, & &1.value)

      assert "pi:openrouter/tencent/hy4.1-flash" in values
      assert length(values) == length(Enum.uniq(values))
      refute Enum.any?(values, &(&1 =~ "subq"))
    end
  end

  describe "persistence of planner choices" do
    test "choosing codex:<id> updates thread and workspace default; new threads inherit" do
      {:ok, ws} = Workspaces.create_workspace(%{name: "Persist", repo_paths: ["/tmp/persist"]})
      {:ok, thread} = Threads.create_thread(ws, %{title: "First"})

      {:ok, updated} =
        Threads.update_thread_models(thread, %{"planner" => "codex:gpt-test-1"})

      assert updated.planner == "codex:gpt-test-1"
      assert Workspaces.get_workspace!(ws.id).default_planner == "codex:gpt-test-1"

      {:ok, second} =
        Threads.create_thread(Workspaces.get_workspace!(ws.id), %{title: "Second"})

      assert second.planner == "codex:gpt-test-1"
    end

    # mix test test/factory_harness_ui/model_catalog_test.exs --only planner_inheritance
    @tag :planner_inheritance
    test "an explicit workhorse on creation leaves the next thread on the local planner" do
      {:ok, ws} =
        Workspaces.create_workspace(%{
          name: "Plans",
          repo_paths: ["/tmp/plans"],
          default_planner: "codex:local"
        })

      preset = hd(ModelCatalog.workhorse_presets()).value
      {:ok, first} = Threads.create_thread(ws, %{title: "Explicit", planner: preset})
      assert first.planner == preset
      {:ok, next} = Threads.create_thread(ws.id, %{title: "Inherited"})
      assert next.planner == "codex:local"
    end

    test "choosing the other-workhorse sentinel alone stores nothing" do
      {:ok, ws} = Workspaces.create_workspace(%{name: "Sentinel", repo_paths: ["/tmp/sentinel"]})
      {:ok, thread} = Threads.create_thread(ws, %{title: "First", planner: "claude"})

      assert {:error, changeset} =
               Threads.update_thread_models(thread, %{
                 "planner" => PlannerSelection.other_workhorse_sentinel()
               })

      assert %{planner: _} = errors_on(changeset)
      assert Threads.get_thread!(thread.id).planner == "claude"
      assert Workspaces.get_workspace!(ws.id).default_planner == "claude"
    end

    test "legacy bare values keep working through the context" do
      {:ok, ws} = Workspaces.create_workspace(%{name: "Legacy", repo_paths: ["/tmp/legacy"]})
      {:ok, thread} = Threads.create_thread(ws, %{title: "Old", planner: "agy"})
      assert thread.planner == "agy"

      {:ok, updated} = Threads.update_thread_models(thread, %{"planner" => "codex"})
      assert updated.planner == "codex"
    end
  end
end
