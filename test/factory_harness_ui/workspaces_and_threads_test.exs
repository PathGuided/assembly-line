defmodule FactoryHarnessUi.WorkspacesAndThreadsTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{SpecFiles, Threads, Workspaces}
  alias FactoryHarnessUi.Threads.{Message, Run, Thread}
  alias FactoryHarnessUi.Workspaces.Workspace

  setup do
    tmp_state =
      Path.join(System.tmp_dir!(), "fhui_threads_test_#{System.unique_integer([:positive])}")

    prev_state = Application.get_env(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, tmp_state)

    on_exit(fn ->
      File.rm_rf(tmp_state)

      if prev_state do
        Application.put_env(:factory_harness_ui, :state_dir, prev_state)
      else
        Application.delete_env(:factory_harness_ui, :state_dir)
      end
    end)

    :ok
  end

  describe "workspaces" do
    test "creates workspace with defaults and validates at least one repo path" do
      assert {:error, changeset} = Workspaces.create_workspace(%{name: "Empty", repo_paths: []})
      assert "must include at least one local repository path" in errors_on(changeset).repo_paths

      assert {:ok, %Workspace{} = ws} =
               Workspaces.create_workspace(%{
                 name: "Harbor Billing",
                 repo_paths: [" /tmp/harbor-api ", "/tmp/harbor-web", "/tmp/harbor-api"]
               })

      assert ws.repo_paths == ["/tmp/harbor-api", "/tmp/harbor-web"]
      assert ws.default_planner == "claude:opus"
      assert ws.default_builder == "tencent/hy4.1-flash"
      assert ws.default_reviewer == "meta/muse-ember-1.1"
      assert ws.default_budget_usd == 5.0
    end
  end

  describe "threads & sticky model defaults" do
    test "recreating a thread with the same slug keeps its specs separate" do
      {:ok, ws} = Workspaces.create_workspace(%{name: "Specs", repo_paths: ["/tmp/app"]})
      {:ok, old} = Threads.create_thread(ws, %{title: "Alerts"})
      {:ok, _} = SpecFiles.write_file(old, "spec.md", "original")
      {:ok, _} = Threads.delete_thread(old)
      {:ok, new} = Threads.create_thread(ws, %{title: "Alerts"})
      assert new.slug == old.slug
      refute SpecFiles.file_exists?(new, "spec.md")
      assert {:ok, "original"} = SpecFiles.read_file(old, "spec.md")
    end

    test "inherits workspace defaults and persists overrides across subsequent threads" do
      {:ok, ws} =
        Workspaces.create_workspace(%{
          name: "Harbor Billing",
          repo_paths: ["/tmp/harbor-api", "/tmp/harbor-web"]
        })

      Workspaces.subscribe(ws.id)

      # First thread inherits defaults
      {:ok, %Thread{} = t1} = Threads.create_thread(ws, %{title: "Usage Alerts"})
      assert t1.slug == "usage-alerts"
      assert t1.repo_path == "/tmp/harbor-api"
      assert t1.planner == "claude:opus"
      assert t1.builder == "tencent/hy4.1-flash"
      assert t1.reviewer == "meta/muse-ember-1.1"
      assert t1.status == "draft"
      assert File.dir?(t1.spec_dir)
      assert_receive {:thread_updated, t1_id}
      assert t1_id == t1.id

      # Updating thread models persists sticky defaults on the workspace
      {:ok, t1_updated} =
        Threads.update_thread_models(t1, %{
          planner: "codex",
          builder: "deepseek/deepseek-v4.1-flash",
          reviewer: "google/gemini-3.1-pro"
        })

      assert t1_updated.planner == "codex"
      ws_reloaded = Workspaces.get_workspace!(ws.id)
      assert ws_reloaded.default_planner == "codex"
      assert ws_reloaded.default_builder == "deepseek/deepseek-v4.1-flash"
      assert ws_reloaded.default_reviewer == "google/gemini-3.1-pro"

      # Next thread inherits the new sticky defaults automatically
      {:ok, %Thread{} = t2} = Threads.create_thread(ws_reloaded, %{title: "Usage Alerts"})
      assert t2.slug == "usage-alerts-2"
      assert t2.planner == "codex"
      assert t2.builder == "deepseek/deepseek-v4.1-flash"
      assert t2.reviewer == "google/gemini-3.1-pro"

      # Creating a thread with explicit model overrides also updates workspace defaults
      {:ok, %Thread{} = t3} =
        Threads.create_thread(ws.id, %{
          title: "Webhook Retries",
          planner: "agy",
          builder: "z-ai/glm-5.3"
        })

      assert t3.planner == "agy"
      assert t3.builder == "z-ai/glm-5.3"
      assert t3.reviewer == "google/gemini-3.1-pro"

      ws_final = Workspaces.get_workspace!(ws.id)
      assert ws_final.default_planner == "agy"
      assert ws_final.default_builder == "z-ai/glm-5.3"
      assert ws_final.default_reviewer == "google/gemini-3.1-pro"
    end

    test "creates and lists messages and runs with PubSub broadcasts" do
      {:ok, ws} =
        Workspaces.create_workspace(%{name: "Demo", repo_paths: ["/tmp/demo"]})

      {:ok, thread} = Threads.create_thread(ws, %{title: "Invoice Exports"})
      Threads.subscribe_thread(thread.id)

      {:ok, %Message{} = msg} =
        Threads.create_message(thread, %{
          role: "planner",
          author: "Claude Code",
          kind: "spec_card",
          body: "# Invoice Exports",
          metadata: %{"file" => "spec.md", "revision" => 1}
        })

      assert msg.metadata == %{"file" => "spec.md", "revision" => 1}
      assert_receive {:message_created, _, ^msg}
      assert_receive {:thread_updated, _}

      {:ok, %Run{} = run} =
        Threads.create_run(thread, %{
          checkout_dir: "/tmp/checkout-1",
          run_dir: "/tmp/run-1",
          budget_usd: 4.5
        })

      assert run.repo_path == "/tmp/demo"
      assert run.builder_model == thread.builder
      assert run.reviewer_model == thread.reviewer
      assert run.status == "starting"
      assert_receive {:run_updated, _, ^run}

      {:ok, updated_run} =
        Threads.update_run(run, %{
          status: "waiting_decision",
          cost_usd: 0.42,
          decision_json: %{"question" => "Keep old records?"}
        })

      assert updated_run.decision_json == %{"question" => "Keep old records?"}
      assert Threads.latest_run(thread.id).id == updated_run.id

      details = Threads.get_thread_with_details!(thread.id)
      assert length(details.messages) == 1
      assert length(details.runs) == 1
      assert SpecFiles.list_files(details) == []
    end
  end

  describe "reasoning defaults and write rules" do
    defp put_codex_entry(models, default_model) do
      previous = :ets.lookup(FactoryHarnessUi.ModelCatalog, "codex")

      entry = %{
        installed: true,
        models: models,
        default_model: default_model,
        refreshed_at: nil,
        last_error: nil
      }

      :ets.insert(FactoryHarnessUi.ModelCatalog, {"codex", entry})

      on_exit(fn ->
        case previous do
          [{_, old}] -> :ets.insert(FactoryHarnessUi.ModelCatalog, {"codex", old})
          [] -> :ets.delete(FactoryHarnessUi.ModelCatalog, "codex")
        end
      end)
    end

    test "new threads inherit model and level from workspace defaults" do
      {:ok, ws} =
        Workspaces.create_workspace(%{name: "Reasoning", repo_paths: ["/tmp/reasoning"]})

      {:ok, ws} =
        Workspaces.set_role_default(ws, :planner, %{
          "model" => "claude:opus",
          "reasoning" => "high"
        })

      {:ok, ws} =
        Workspaces.set_role_default(ws, :builder, %{
          "model" => "meta/muse-ember-1.1",
          "reasoning" => "low"
        })

      {:ok, thread} = Threads.create_thread(ws, %{title: "Inherited levels"})
      assert thread.planner == "claude:opus"
      assert thread.planner_reasoning == "high"
      assert thread.builder == "meta/muse-ember-1.1"
      assert thread.builder_reasoning == "low"

      {:ok, explicit} =
        Threads.create_thread(ws, %{
          title: "Explicit levels",
          planner: "claude:sonnet",
          planner_reasoning: "medium"
        })

      assert explicit.planner == "claude:sonnet"
      assert explicit.planner_reasoning == "medium"
    end

    test "switching models clamps levels and writes both to the workspace" do
      put_codex_entry(
        [%{id: "gpt-x", label: "GPT X", reasoning_levels: ["low", "medium", "high"]}],
        %{id: "gpt-x", label: "GPT X"}
      )

      {:ok, ws} =
        Workspaces.create_workspace(%{name: "Clamp", repo_paths: ["/tmp/clamp"]})

      {:ok, thread} =
        Threads.create_thread(ws, %{
          title: "Clamp thread",
          planner: "claude:opus",
          planner_reasoning: "max"
        })

      {:ok, moved} =
        Threads.update_thread_models(thread, %{"planner" => "codex:gpt-x"})

      assert moved.planner == "codex:gpt-x"
      assert moved.planner_reasoning == "high"
      ws = Workspaces.get_workspace!(ws.id)
      assert ws.default_planner == "codex:gpt-x"
      assert ws.default_planner_reasoning == "high"

      {:ok, back} = Threads.update_thread_models(moved, %{"planner" => "claude:opus"})
      assert back.planner_reasoning == "high"
      assert Workspaces.get_workspace!(ws.id).default_planner_reasoning == "high"
    end

    test "empty catalog keeps saved levels on unrelated updates and status changes" do
      put_codex_entry(
        [%{id: "gpt-x", label: "GPT X", reasoning_levels: ["low", "medium", "high"]}],
        %{id: "gpt-x", label: "GPT X"}
      )

      {:ok, ws} =
        Workspaces.create_workspace(%{name: "Empty catalog", repo_paths: ["/tmp/empty"]})

      {:ok, thread} =
        Threads.create_thread(ws, %{
          title: "Empty catalog thread",
          planner: "codex:gpt-x",
          planner_reasoning: "high"
        })

      :ets.insert(
        FactoryHarnessUi.ModelCatalog,
        {"codex",
         %{
           installed: true,
           models: [],
           default_model: nil,
           refreshed_at: nil,
           last_error: nil
         }}
      )

      {:ok, updated} =
        Threads.update_thread_models(thread, %{"builder" => "mistralai/mistral-5-nano"})

      assert updated.builder == "mistralai/mistral-5-nano"
      assert updated.planner_reasoning == "high"
      assert Workspaces.get_workspace!(ws.id).default_planner_reasoning == "high"

      {:ok, status} = Threads.update_thread_status(updated, "working")
      assert status.planner_reasoning == "high"
      assert Workspaces.get_workspace!(ws.id).default_planner_reasoning == "high"
    end

    test "changing one role does not reset another role's newer workspace default" do
      {:ok, ws} =
        Workspaces.create_workspace(%{name: "Sticky", repo_paths: ["/tmp/sticky"]})

      {:ok, older} =
        Threads.create_thread(ws, %{
          title: "Older",
          builder: "tencent/hy4.1-flash",
          builder_reasoning: "low"
        })

      {:ok, ws} =
        Workspaces.set_role_default(ws, :builder, %{
          "model" => "meta/muse-ember-1.1",
          "reasoning" => "medium"
        })

      {:ok, updated} = Threads.update_thread_models(older, %{"planner" => "claude:sonnet"})
      assert updated.builder == "tencent/hy4.1-flash"
      ws = Workspaces.get_workspace!(ws.id)
      assert ws.default_builder == "meta/muse-ember-1.1"
      assert ws.default_builder_reasoning == "medium"
    end

    test "invalid level returns changeset error on planner_reasoning and changes nothing" do
      {:ok, ws} =
        Workspaces.create_workspace(%{name: "Invalid", repo_paths: ["/tmp/invalid"]})

      {:ok, thread} = Threads.create_thread(ws, %{title: "Invalid level"})

      assert {:error, changeset} =
               Threads.update_thread_models(thread, %{"planner_reasoning" => "turbo"})

      assert Keyword.has_key?(changeset.errors, :planner_reasoning)
      assert Threads.get_thread!(thread.id).planner_reasoning == nil
      assert Workspaces.get_workspace!(ws.id).default_planner_reasoning == nil
    end

    test "unknown support rejects a new level but keeps stored level when model unchanged" do
      {:ok, ws} =
        Workspaces.create_workspace(%{name: "Unknown", repo_paths: ["/tmp/unknown"]})

      {:ok, thread} =
        Threads.create_thread(ws, %{
          title: "Unknown support",
          builder: "acme/model"
        })

      thread =
        FactoryHarnessUi.Repo.update!(Ecto.Changeset.change(thread, builder_reasoning: "high"))

      assert {:error, changeset} =
               Threads.update_thread_models(thread, %{"builder_reasoning" => "low"})

      assert Keyword.has_key?(changeset.errors, :builder_reasoning)
      assert Threads.get_thread!(thread.id).builder_reasoning == "high"
    end

    test "unsupported Builder selection is refused" do
      {:ok, ws} =
        Workspaces.create_workspace(%{name: "Unsupported", repo_paths: ["/tmp/unsupported"]})

      {:ok, thread} = Threads.create_thread(ws, %{title: "Unsupported builder"})

      assert {:error, _} =
               Threads.update_thread_models(thread, %{"builder" => "subq/subq-savant-1.5"})

      assert Threads.get_thread!(thread.id).builder == thread.builder

      assert {:error, _} =
               Workspaces.set_role_default(ws, :reviewer, %{"model" => "subq/subq-savant-1.5"})
    end

    test "a starred model absent from the catalog stays listed" do
      {:ok, _} = FactoryHarnessUi.ModelPreferences.star("codex:retired-model")

      rows =
        FactoryHarnessUiWeb.ThreadLive.ModelComponents.workspace_models_list(
          %{},
          FactoryHarnessUi.ModelPreferences.list(),
          []
        )

      assert Enum.any?(rows, &(&1.key == "codex:retired-model"))
    end
  end

  describe "author_profile_id attribution" do
    @tag :profile_image
    test "insert validation, string keys and update immutability" do
      {:ok, ws} = Workspaces.create_workspace(%{name: "PI WS", repo_paths: ["/tmp/pi"]})
      {:ok, thread} = Threads.create_thread(ws, %{title: "PI thread"})
      id = Ecto.UUID.generate()

      assert {:ok, msg} =
               Threads.create_message(thread, %{
                 "role" => "user",
                 "author" => "You",
                 "author_profile_id" => id,
                 "kind" => "chat",
                 "body" => "hello"
               })

      assert msg.author_profile_id == id

      assert {:error, changeset} =
               Threads.create_message(thread, %{
                 role: "user",
                 author: "You",
                 author_profile_id: "  ",
                 kind: "chat",
                 body: "x"
               })

      assert {"is invalid", _} = changeset.errors[:author_profile_id]
      # No message event / row for the invalid insert.
      assert Threads.list_messages(thread.id) |> Enum.map(& &1.id) == [msg.id]

      assert {:ok, updated} =
               Threads.update_message(msg, %{author_profile_id: nil, body: "edited"})

      assert updated.author_profile_id == id
    end

    @tag :profile_image
    test "absent and nil attribution are allowed for any role" do
      {:ok, ws} = Workspaces.create_workspace(%{name: "PI2 WS", repo_paths: ["/tmp/pi2"]})
      {:ok, thread} = Threads.create_thread(ws, %{title: "PI2 thread"})

      assert {:ok, _} =
               Threads.create_message(thread, %{
                 role: "planner",
                 author: "P",
                 kind: "chat",
                 body: "x"
               })

      assert {:ok, msg} =
               Threads.create_message(thread, %{
                 role: "user",
                 author: "You",
                 author_profile_id: nil,
                 kind: "chat",
                 body: "y"
               })

      assert msg.author_profile_id == nil
    end
  end
end
