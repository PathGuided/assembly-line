defmodule FactoryHarnessUi.KnowledgeStandardsTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{
    Search,
    SpecFiles,
    ThreadKnowledge,
    Threads,
    Toolbox,
    WorkspaceDocs,
    WorkspaceIndex,
    Workspaces
  }

  alias FactoryHarnessUi.Runtime.DecisionRouter

  setup do
    tmp_root =
      Path.join(
        System.tmp_dir!(),
        "fh_ui_knowledge_standards_#{System.unique_integer([:positive])}"
      )

    state_dir = Path.join(tmp_root, "state")
    repo_dir = Path.join(tmp_root, "repo")
    File.mkdir_p!(state_dir)
    File.mkdir_p!(repo_dir)

    prev_state_dir = Application.get_env(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, state_dir)

    on_exit(fn ->
      if prev_state_dir,
        do: Application.put_env(:factory_harness_ui, :state_dir, prev_state_dir),
        else: Application.delete_env(:factory_harness_ui, :state_dir)

      File.rm_rf!(tmp_root)
    end)

    {:ok, workspace} = Workspaces.create_workspace(%{name: "Beacon", repo_paths: [repo_dir]})

    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Webhook retry policy",
        repo_path: repo_dir,
        thread_type: "spec"
      })

    %{workspace: workspace, thread: thread, repo_dir: repo_dir, state_dir: state_dir}
  end

  describe "WorkspaceDocs initiatives.md" do
    test "reads empty by default, supports create_if_missing, atomic CAS writes, and parsing", %{
      workspace: ws
    } do
      refute WorkspaceDocs.initiatives_exists?(ws)
      assert WorkspaceDocs.read_initiatives(ws) == ""

      starter = WorkspaceDocs.read_initiatives(ws, create_if_missing: true)
      assert starter =~ "# Workspace Initiatives"
      assert WorkspaceDocs.initiatives_exists?(ws)

      content = """
      # Workspace Initiatives

      ## Active
      - **Proactive thread scouts** (`active`) — Surface cited offers from `todo.md` (#webhook-retry-policy)
        - Revisit if: false alarm rate exceeds 20%.
      - **Multi-model context sharing** (`exploring`) — Parallel `@model` fan-out and delta cursors.

      #### Supporting evidence
      More details here.

      ## Parked
      - **Cloud SQLite replication** (`parked`) — Wait until multi-user demand grows (#sync-v2).

      ## Done
      - **Planner CLI streaming** (`done`) — Shipped across claude, codex, agy, pi.
      """

      assert {:ok, ^content} = WorkspaceDocs.write_initiatives(ws, content, expected: starter)
      assert {:error, :stale} = WorkspaceDocs.write_initiatives(ws, "other", expected: "wrong")

      parsed = WorkspaceDocs.parse_initiatives(content)
      assert length(parsed) == 4

      [first, second, third, fourth] = parsed
      assert first.title == "Proactive thread scouts"
      assert first.status == "active"
      assert first.linked_slugs == ["webhook-retry-policy"]
      assert first.details == ["Revisit if: false alarm rate exceeds 20%."]

      assert second.title == "Multi-model context sharing"
      assert second.status == "exploring"

      assert third.title == "Cloud SQLite replication"
      assert third.status == "parked"
      assert third.linked_slugs == ["sync-v2"]

      assert fourth.title == "Planner CLI streaming"
      assert fourth.status == "done"

      diff = WorkspaceDocs.diff_lines(starter, content)
      assert Enum.any?(diff, &(&1.kind == :add and &1.text =~ "Proactive thread scouts"))
    end

    test "DecisionRouter recognizes explicit initiatives.md edit requests", %{
      workspace: ws,
      thread: thread
    } do
      assert {:propose_action, %{kind: "edit_initiatives", title: "Update initiatives.md"}} =
               DecisionRouter.route(thread, "Update initiatives.md to add Q2 memory work", nil,
                 workspace: ws,
                 defer_classification: true
               )
    end
  end

  describe "ThreadKnowledge standards" do
    test "ensures standard files without clobbering and orders SpecFiles cleanly", %{
      thread: thread
    } do
      assert ThreadKnowledge.missing_standard_files(SpecFiles.list_files(thread)) == [
               "summary.md",
               "notes.md",
               "todo.md"
             ]

      assert {:ok, :created, summary} = ThreadKnowledge.ensure_file(thread, "summary.md")
      assert summary =~ "# Summary — Webhook retry policy"
      assert summary =~ "**Still true:** yes"

      {:ok, _} = SpecFiles.write_file(thread, "summary.md", "# Custom Summary\n\nKeep me.\n")

      assert {:ok, :existing, "# Custom Summary\n\nKeep me.\n"} =
               ThreadKnowledge.ensure_file(thread, "summary.md")

      assert {:ok, :created, _} = ThreadKnowledge.ensure_file(thread, "notes.md")
      assert {:ok, :created, _} = ThreadKnowledge.ensure_file(thread, "todo.md")
      assert {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Spec\n")
      assert {:ok, _} = SpecFiles.write_file(thread, "proposal.md", "# Proposal\n")
      assert {:ok, _} = SpecFiles.write_file(thread, "critique.md", "# Critique\n")
      assert {:ok, _} = SpecFiles.write_file(thread, "extra.md", "# Extra\n")

      assert Enum.map(SpecFiles.list_files(thread), & &1.name) == [
               "spec.md",
               "summary.md",
               "notes.md",
               "todo.md",
               "proposal.md",
               "critique.md",
               "extra.md"
             ]

      assert ThreadKnowledge.missing_standard_files(SpecFiles.list_files(thread)) == []
    end

    test "parses summary.md validity, superseding links, gist, and assumptions" do
      md = """
      # Summary — Legacy Auth

      **Status:** superseded
      **Still true:** no

      ## Where this landed
      - Used cookie-only sessions for v1; superseded by #auth-v2.
      - Kept token TTL at 15 minutes.

      ## Key assumptions & revisit triggers
      - Assumes single-region deployment.
      - Revisit if OAuth refresh rotation changes.
      """

      parsed = ThreadKnowledge.parse_summary(md)
      assert parsed.status == "superseded"
      assert parsed.still_true == false
      assert parsed.superseded_by == "auth-v2"
      assert parsed.gist =~ "Used cookie-only sessions for v1"
      assert length(parsed.assumptions) == 2
      assert "auth-v2" in parsed.linked_slugs
    end

    # mix test --only summary_conflict test/factory_harness_ui/knowledge_standards_test.exs
    @tag :summary_conflict
    test "a human edit during synthesis survives summary refresh", %{thread: thread} do
      {:ok, _} = SpecFiles.write_file(thread, "summary.md", "Original")

      http = fn _, _, _ ->
        {:ok, _} = SpecFiles.write_file(thread, "summary.md", "Human edit")
        {:ok, 200, %{"choices" => [%{"message" => %{"content" => "Generated"}}]}}
      end

      assert {:error, :stale} =
               ThreadKnowledge.refresh_summary(thread,
                 model: "deepseek:deepseek-chat",
                 get_env: fn
                   "DEEPSEEK_API_KEY" -> "fixture-only"
                   _ -> nil
                 end,
                 http_fun: http,
                 apply: true
               )

      assert {:ok, "Human edit"} = SpecFiles.read_file(thread, "summary.md")
    end

    test "refresh_summary synthesizes deterministic summary with PR, spec, and todo counts and applies to disk",
         %{thread: thread} do
      {:ok, thread} =
        Threads.update_thread(thread, %{
          status: "pr_open",
          pr_url: "https://github.com/PathGuided/assembly-line/pull/99"
        })

      {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Retry Backoff Spec\n\n- REQ-1\n")

      {:ok, _} =
        SpecFiles.write_file(
          thread,
          "todo.md",
          """
          # Todo
          - [x] Pick exponential backoff bounds
          - [ ] Verify jitter under burst load
          """
        )

      {:ok, _} =
        Threads.create_message(thread, %{
          role: "user",
          author: "Ryan",
          kind: "chat",
          body: "Settled on capped 30s backoff with jitter."
        })

      assert {:ok, %{proposed: proposed, source: :deterministic}} =
               ThreadKnowledge.refresh_summary(thread, deterministic_only: true, apply: true)

      assert proposed =~ "**Status:** in review"
      assert proposed =~ "**Still true:** yes"
      assert proposed =~ "Retry Backoff Spec"
      assert proposed =~ "https://github.com/PathGuided/assembly-line/pull/99"
      assert proposed =~ "1 open item(s) remaining"
      assert proposed =~ "Verify jitter under burst load"

      assert {:ok, on_disk} = SpecFiles.read_file(thread, "summary.md")
      assert on_disk == proposed
    end
  end

  describe "WorkspaceIndex and Toolbox integration" do
    test "compiles initiatives, workspace todo, and thread summaries into compact Markdown", %{
      workspace: ws,
      thread: thread,
      repo_dir: repo_dir
    } do
      {:ok, _} =
        WorkspaceDocs.write_initiatives(
          ws,
          """
          # Workspace Initiatives
          ## Active
          - **Reliable Webhooks** (`active`) — Eliminate silent drops (#{thread.slug}).
          """
        )

      {:ok, _} =
        WorkspaceDocs.write_todo(
          ws,
          """
          # Workspace Todo
          - [ ] Ship webhook retry monitor
          - [x] Add healthcheck
          """
        )

      {:ok, _} =
        SpecFiles.write_file(
          thread,
          "summary.md",
          """
          # Summary — Webhook retry policy
          **Status:** active
          **Still true:** yes

          ## Where this landed
          - Adopted Oban exponential backoff with 5 attempts.
          """
        )

      {:ok, _} =
        SpecFiles.write_file(
          thread,
          "todo.md",
          "- [ ] Benchmark 10k queued jobs\n- [x] Choose queue backend\n"
        )

      {:ok, older} =
        Threads.create_thread(ws, %{
          title: "Old polling prototype",
          repo_path: repo_dir,
          thread_type: "research"
        })

      {:ok, _} =
        SpecFiles.write_file(
          older,
          "summary.md",
          """
          # Summary — Old polling prototype
          **Status:** superseded
          **Still true:** no

          ## Where this landed
          - Superseded by ##{thread.slug} after moving to Oban.
          """
        )

      index = WorkspaceIndex.build(ws)
      assert index.has_initiatives?
      assert length(index.initiatives) == 1
      assert index.workspace_todo.open_count == 1
      assert index.workspace_todo.done_count == 1
      assert length(index.threads) == 2

      md = WorkspaceIndex.to_markdown(index)
      assert md =~ "# Workspace Index — Beacon"
      assert md =~ "## Initiatives"
      assert md =~ "Reliable Webhooks"
      assert md =~ "## Workspace Todo (1 open, 1 done)"
      assert md =~ "##{thread.slug}"
      assert md =~ "Adopted Oban exponential backoff"
      assert md =~ "1 open todo"
      assert md =~ "superseded by ##{thread.slug}"

      assert {:ok, %{workspace: "Beacon", markdown: tool_md}} =
               Toolbox.execute_read_tool("read_workspace_index", %{}, %{workspace: ws})

      assert tool_md =~ "Reliable Webhooks"
    end

    test "ConversationRunner injects initiatives.md and thread knowledge docs into model system prompt",
         %{workspace: ws, thread: thread} do
      {:ok, _} =
        WorkspaceDocs.write_initiatives(
          ws,
          "# Workspace Initiatives\n\n## Active\n- **Orion Launch** (`active`) — Ship multi-model memory.\n"
        )

      {:ok, _} =
        SpecFiles.write_file(
          thread,
          "summary.md",
          "# Summary\n\n**Status:** active\n**Still true:** yes\n\n## Where this landed\n- Chosen Postgres advisory locks.\n"
        )

      {:ok, _} =
        SpecFiles.write_file(
          thread,
          "todo.md",
          "# Todo\n\n- [ ] Benchmark lock contention under 500 TPS\n"
        )

      parent = self()

      http_fun = fn _url, _headers, body, _opts ->
        send(parent, {:captured_payload, body})

        {:ok, 200,
         Jason.encode!(%{
           "choices" => [%{"message" => %{"content" => "Aligned with Orion Launch."}}]
         })}
      end

      assert {:ok, msg} =
               FactoryHarnessUi.Runtime.ConversationRunner.run_turn(
                 thread,
                 "Does this fit our roadmap?",
                 workspace: ws,
                 http_fun: http_fun,
                 get_env: fn
                   "OPENROUTER_API_KEY" -> "sk-test-key"
                   _ -> nil
                 end,
                 enable_tools: false,
                 auto_compact: false
               )

      assert msg.body =~ "Aligned with Orion Launch."
      assert_receive {:captured_payload, payload}
      system_msg = hd(payload["messages"])
      assert system_msg["role"] == "system"
      assert system_msg["content"] =~ "Orion Launch"
      assert system_msg["content"] =~ "Chosen Postgres advisory locks."
      assert system_msg["content"] =~ "Benchmark lock contention under 500 TPS"
    end

    test "Threads.Proposal accepts edit_initiatives and stages diff without overwriting disk", %{
      workspace: ws,
      thread: thread
    } do
      {:ok, initial} =
        WorkspaceDocs.write_initiatives(
          ws,
          "# Workspace Initiatives\n\n## Active\n- **Alpha** (`active`) — First bet.\n"
        )

      {:ok, proposal_msg} =
        Threads.create_message(thread, %{
          role: "system",
          author: "Decision Router",
          kind: "action_proposal",
          body: "Update initiatives.md",
          metadata: %{
            "kind" => "edit_initiatives",
            "title" => "Update initiatives.md",
            "summary" => "Add Beta initiative under Active",
            "proposal_status" => "pending"
          }
        })

      assert {:ok, %{previous: ^initial, proposed: proposed}} =
               WorkspaceDocs.ai_edit_initiatives(ws, "Add Beta",
                 http_fun: fn _url, _headers, _body, _opts ->
                   {:ok, 200,
                    Jason.encode!(%{
                      "choices" => [
                        %{
                          "message" => %{
                            "content" => initial <> "- **Beta** (`active`) — Second bet.\n"
                          }
                        }
                      ]
                    })}
                 end,
                 get_env: fn
                   "OPENROUTER_API_KEY" -> "sk-test-key"
                   _ -> nil
                 end
               )

      assert proposed =~ "**Beta**"
      # Disk remains untouched until human applies
      assert WorkspaceDocs.read_initiatives(ws) == initial
      assert FactoryHarnessUi.Threads.Proposal.pending(thread, proposal_msg.id) != nil
    end
  end

  describe "Search indexing for workspace initiatives.md and thread knowledge files" do
    setup do
      old = Application.get_env(:factory_harness_ui, :search, [])

      Application.put_env(
        :factory_harness_ui,
        :search,
        Keyword.merge(old, auto_index: true, window_ms: 5)
      )

      on_exit(fn -> Application.put_env(:factory_harness_ui, :search, old) end)
      :ok
    end

    test "indexes workspace initiatives.md and thread summary.md/notes.md/todo.md", %{
      workspace: ws,
      thread: thread
    } do
      {:ok, general} = Threads.ensure_general_thread(ws)

      {:ok, _} =
        WorkspaceDocs.write_initiatives(
          ws,
          """
          # Workspace Initiatives
          ## Active
          - **Zephyr Telemetry Rollout** (`active`) — Track latency budgets across regions.
          """
        )

      {:ok, _} =
        SpecFiles.write_file(
          thread,
          "summary.md",
          "# Summary\n\n## Where this landed\n- Adopted Quasar idempotency keys.\n"
        )

      {:ok, _} =
        SpecFiles.write_file(
          thread,
          "notes.md",
          "# Notes\n\nObserved Nebula deadlock under concurrent retries.\n"
        )

      {:ok, _} =
        SpecFiles.write_file(
          thread,
          "todo.md",
          "# Todo\n\n- [ ] Validate Solstice webhook signature rotation.\n"
        )

      Search.reindex_thread(general.id)
      Search.reindex_thread(thread.id)

      wait_until(fn ->
        not Search.status().indexing and
          match?(
            {:ok, %{results: [_ | _]}},
            Search.query(ws.id, "Zephyr Telemetry", scope: :specs)
          ) and
          match?(
            {:ok, %{results: [_ | _]}},
            Search.query(ws.id, "Solstice webhook", scope: :specs)
          )
      end)

      assert {:ok, %{results: init_results}} =
               Search.query(ws.id, "Zephyr Telemetry", scope: :specs)

      assert Enum.any?(init_results, &(&1.filename == "workspace:initiatives.md"))

      assert {:ok, %{results: summary_results}} =
               Search.query(ws.id, "Quasar idempotency", scope: :specs)

      assert Enum.any?(summary_results, &(&1.filename == "summary.md"))

      assert {:ok, %{results: notes_results}} =
               Search.query(ws.id, "Nebula deadlock", scope: :specs)

      assert Enum.any?(notes_results, &(&1.filename == "notes.md"))

      assert {:ok, %{results: todo_results}} =
               Search.query(ws.id, "Solstice webhook", scope: :specs)

      assert Enum.any?(todo_results, &(&1.filename == "todo.md"))
    end
  end

  defp wait_until(fun, timeout \\ 4_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_wait_until(fun, deadline)
  end

  defp do_wait_until(fun, deadline) do
    cond do
      fun.() ->
        :ok

      System.monotonic_time(:millisecond) >= deadline ->
        flunk("condition not met before timeout")

      true ->
        Process.sleep(15)
        do_wait_until(fun, deadline)
    end
  end
end
