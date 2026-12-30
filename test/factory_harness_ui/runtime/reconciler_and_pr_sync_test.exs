defmodule FactoryHarnessUi.Runtime.ReconcilerAndPrSyncTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{Credentials, Runtime, SpecFiles, Threads, Workspaces}
  alias FactoryHarnessUi.Threads.Thread

  setup do
    tmp_root =
      Path.join(System.tmp_dir!(), "fh_ui_reconcile_test_#{System.unique_integer([:positive])}")

    state_dir = Path.join(tmp_root, "state")
    repo_dir = Path.join(tmp_root, "repo")
    home_dir = Path.join(tmp_root, "home")
    creds_file = Path.join(tmp_root, "credentials.json")

    File.mkdir_p!(state_dir)
    File.mkdir_p!(repo_dir)
    File.mkdir_p!(home_dir)
    init_git_repo!(repo_dir)

    prev_state_dir = Application.get_env(:factory_harness_ui, :state_dir)
    prev_cred_store = Application.get_env(:factory_harness_ui, :credential_store)
    prev_gh_fun = Application.get_env(:factory_harness_ui, :gh_cmd_fun)

    Application.put_env(:factory_harness_ui, :state_dir, state_dir)
    Application.put_env(:factory_harness_ui, :credential_store, {:local_file, creds_file})
    {:ok, :local_file} = Credentials.put_key(:openrouter, "sk-or-v1-reconcile-secret-1234")

    on_exit(fn ->
      restore_env(:state_dir, prev_state_dir)
      restore_env(:credential_store, prev_cred_store)
      restore_env(:gh_cmd_fun, prev_gh_fun)
      File.rm_rf!(tmp_root)
    end)

    {:ok, workspace} =
      Workspaces.create_workspace(%{name: "Reconcile WS", repo_paths: [repo_dir]})

    %{
      tmp_root: tmp_root,
      state_dir: state_dir,
      repo_dir: repo_dir,
      home_dir: home_dir,
      workspace: workspace
    }
  end

  test "Thread schema supports both merged and closed statuses" do
    assert "merged" in Thread.statuses()
    assert "closed" in Thread.statuses()
  end

  test "reconciles orphaned working run with resumable saved run_dir to blocked and preserves existing result_json",
       %{tmp_root: tmp_root, repo_dir: repo_dir, workspace: workspace} do
    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Interrupted feature",
        repo_path: repo_dir,
        status: "working"
      })

    checkout_dir = Path.join(tmp_root, "co-resumable")
    run_dir = Path.join(tmp_root, "run-resumable")
    File.mkdir_p!(checkout_dir)
    File.mkdir_p!(run_dir)
    File.write!(Path.join(run_dir, "events.jsonl"), ~s({"seq":1,"type":"run_start"}\n))

    {:ok, run} =
      Threads.create_run(thread, %{
        checkout_dir: checkout_dir,
        run_dir: run_dir,
        status: "working",
        result_json: %{"start_commit" => "abc1234", "turns" => 7}
      })

    {:ok, _card} =
      Threads.create_message(thread, %{
        role: "planner",
        author: "Planner",
        kind: "progress",
        body: "Planning interrupted by restart",
        metadata: %{
          "kind" => "spec_lifecycle",
          "state" => "running",
          "steps" => [%{"status" => "running"}]
        }
      })

    Threads.subscribe_thread(thread.id)
    Workspaces.subscribe(workspace.id)

    assert {:ok, %{runs_blocked: 1, runs_errored: 0, threads_reconciled: 1}} =
             Runtime.reconcile_orphaned_runs()

    updated_run = Threads.get_run!(run.id)
    assert updated_run.status == "blocked"
    assert updated_run.error_message == "Server restarted while run was in progress."
    assert updated_run.result_json["outcome"] == "interrupted"
    assert updated_run.result_json["reason"] == "Server restarted while run was in progress."
    assert updated_run.result_json["resumable"] == true
    assert updated_run.result_json["start_commit"] == "abc1234"
    assert updated_run.result_json["turns"] == 7

    assert Threads.get_thread!(thread.id).status == "blocked"
    assert [closed_card] = Threads.list_messages(thread.id)
    assert closed_card.metadata["state"] == "cancelled"

    thread_id = thread.id
    workspace_id = workspace.id
    assert_received {:thread_updated, ^thread_id}
    assert_received {:workspace_updated, ^workspace_id}

    # Idempotent on repeat run
    assert {:ok, %{runs_blocked: 0, runs_errored: 0, threads_reconciled: 0}} =
             Runtime.reconcile_orphaned_runs()
  end

  test "reconciles orphaned working run without resumable files to error", %{
    tmp_root: tmp_root,
    repo_dir: repo_dir,
    workspace: workspace
  } do
    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Unresumable feature",
        repo_path: repo_dir,
        status: "working"
      })

    checkout_dir = Path.join(tmp_root, "co-empty")
    run_dir = Path.join(tmp_root, "run-empty")
    File.mkdir_p!(checkout_dir)
    File.mkdir_p!(run_dir)

    {:ok, run} =
      Threads.create_run(thread, %{
        checkout_dir: checkout_dir,
        run_dir: run_dir,
        status: "working"
      })

    assert {:ok, %{runs_blocked: 0, runs_errored: 1, threads_reconciled: 1}} =
             Runtime.reconcile_orphaned_runs()

    updated_run = Threads.get_run!(run.id)
    assert updated_run.status == "error"
    assert updated_run.error_message == "Server restarted while run was in progress."
    assert Threads.get_thread!(thread.id).status == "blocked"
  end

  test "reconciles orphaned working thread with PR to pr_open, then sync_pr_status merges idempotently",
       %{repo_dir: repo_dir, workspace: workspace} do
    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Merged PR thread",
        repo_path: repo_dir,
        status: "working",
        pr_number: 42,
        pr_url: "https://github.com/PathGuided/factory-harness-ui/pull/42"
      })

    assert {:ok, %{runs_blocked: 0, runs_errored: 0, threads_reconciled: 1}} =
             Runtime.reconcile_orphaned_runs()

    reconciled = Threads.get_thread!(thread.id)
    assert reconciled.status == "pr_open"

    test_pid = self()
    Threads.subscribe_thread(thread.id)
    Workspaces.subscribe(workspace.id)

    gh_merged = fn args, opts ->
      send(test_pid, {:gh_called, args, opts})

      {Jason.encode!(%{
         "state" => "MERGED",
         "mergedAt" => "2026-12-28T01:15:00Z",
         "url" => "https://github.com/PathGuided/factory-harness-ui/pull/42"
       }), 0}
    end

    assert {:ok, {:updated, merged_thread}} =
             Runtime.sync_pr_status(reconciled, gh_cmd_fun: gh_merged)

    assert merged_thread.status == "merged"
    assert merged_thread.pr_number == 42
    assert merged_thread.pr_url == "https://github.com/PathGuided/factory-harness-ui/pull/42"

    url = thread.pr_url
    assert_receive {:gh_called, ["pr", "view", ^url, "--json", "state,mergedAt,url"], opts}
    assert Keyword.fetch!(opts, :cd) == repo_dir

    thread_id = thread.id
    workspace_id = workspace.id
    assert_received {:thread_updated, ^thread_id}
    assert_received {:workspace_updated, ^workspace_id}

    merged_msgs =
      Threads.list_messages(thread.id)
      |> Enum.filter(&(&1.kind == "pr" and &1.metadata["event"] == "merged"))

    assert [msg] = merged_msgs
    assert msg.body == "Pull request #42 was merged."
    assert msg.metadata["merged_at"] == "2026-12-28T01:15:00Z"

    # Second call without force skips gh completely and returns :unchanged
    assert {:ok, :unchanged} =
             Runtime.sync_pr_status(merged_thread,
               gh_cmd_fun: fn _, _ -> flunk("should not invoke gh for already merged thread") end
             )

    # Even with force: true, the merged system message is NOT duplicated
    assert {:ok, :unchanged} =
             Runtime.sync_pr_status(merged_thread, force: true, gh_cmd_fun: gh_merged)

    merged_msgs_after =
      Threads.list_messages(thread.id)
      |> Enum.filter(&(&1.kind == "pr" and &1.metadata["event"] == "merged"))

    assert length(merged_msgs_after) == 1
  end

  test "sync_pr_status handles CLOSED, OPEN-on-stuck-working, workspace batching, and non-fatal gh errors",
       %{repo_dir: repo_dir, workspace: workspace} do
    {:ok, closed_thread} =
      Threads.create_thread(workspace, %{
        title: "Closed PR",
        repo_path: repo_dir,
        status: "pr_open",
        pr_number: 11,
        pr_url: "https://github.com/PathGuided/factory-harness-ui/pull/11"
      })

    {:ok, stuck_open_thread} =
      Threads.create_thread(workspace, %{
        title: "Stuck Open PR",
        repo_path: repo_dir,
        status: "working",
        pr_number: 12,
        pr_url: "https://github.com/PathGuided/factory-harness-ui/pull/12"
      })

    {:ok, error_thread} =
      Threads.create_thread(workspace, %{
        title: "Offline PR",
        repo_path: repo_dir,
        status: "pr_open",
        pr_number: 13,
        pr_url: "https://github.com/PathGuided/factory-harness-ui/pull/13"
      })

    gh_router = fn
      ["pr", "view", "https://github.com/PathGuided/factory-harness-ui/pull/11" | _], _opts ->
        {Jason.encode!(%{"state" => "CLOSED", "mergedAt" => nil, "url" => closed_thread.pr_url}),
         0}

      ["pr", "view", "https://github.com/PathGuided/factory-harness-ui/pull/12" | _], _opts ->
        {Jason.encode!(%{
           "state" => "OPEN",
           "mergedAt" => nil,
           "url" => stuck_open_thread.pr_url
         }), 0}

      ["pr", "view", "https://github.com/PathGuided/factory-harness-ui/pull/13" | _], _opts ->
        {"error connecting to api.github.com", 1}
    end

    assert {:ok, summary} = Runtime.sync_workspace_prs(workspace.id, gh_cmd_fun: gh_router)
    assert summary.checked == 3
    assert summary.updated == 2
    assert summary.closed == 1
    assert summary.merged == 0
    assert summary.errors == 1

    assert Threads.get_thread!(closed_thread.id).status == "closed"
    assert Threads.get_thread!(stuck_open_thread.id).status == "pr_open"
    assert Threads.get_thread!(error_thread.id).status == "pr_open"

    # Non-fatal offline / invalid JSON error on direct call
    assert {:error, {:gh_failed, 1, "error connecting to api.github.com"}} =
             Runtime.sync_pr_status(error_thread, gh_cmd_fun: gh_router)

    assert {:error, {:invalid_pr_json, "not-json"}} =
             Runtime.sync_pr_status(error_thread, gh_cmd_fun: fn _, _ -> {"not-json", 0} end)
  end

  test "refresh restores a reopened PR to pr_open", %{workspace: workspace} do
    {:ok, thread} =
      Threads.create_thread(workspace, %{title: "Reopened", status: "closed", pr_number: 7})

    url = "https://github.com/example/app/pull/7"
    opened = fn ["pr", "view", "7" | _], _ -> {Jason.encode!(%{state: "OPEN", url: url}), 0} end

    assert {:ok, {:updated, _}} = Runtime.sync_pr_status(thread, gh_cmd_fun: opened)
    assert %{status: "pr_open", pr_url: ^url} = Threads.get_thread!(thread.id)
  end

  test "number-only sync cannot fall back to the server repository", %{
    workspace: workspace,
    tmp_root: root
  } do
    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Removed checkout",
        status: "pr_open",
        pr_number: 7,
        repo_path: Path.join(root, "missing")
      })

    assert {:error, :checkout_not_found} =
             Runtime.sync_pr_status(thread, gh_cmd_fun: fn _, _ -> flunk("no repository") end)

    assert Threads.get_thread!(thread.id).status == "pr_open"
  end

  test "a delayed response cannot undo a merge saved by another sync", %{workspace: workspace} do
    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Overlap",
        status: "pr_open",
        pr_number: 7,
        pr_url: "https://github.com/example/app/pull/7"
      })

    merged = fn _, _ -> {Jason.encode!(%{state: "MERGED", url: thread.pr_url}), 0} end

    delayed = fn _, _ ->
      {:ok, {:updated, _}} = Runtime.sync_pr_status(thread, gh_cmd_fun: merged)
      {Jason.encode!(%{state: "CLOSED", url: thread.pr_url}), 0}
    end

    assert {:ok, :unchanged} = Runtime.sync_pr_status(thread, gh_cmd_fun: delayed)
    assert {:ok, :unchanged} = Runtime.sync_pr_status(thread, gh_cmd_fun: merged)
    assert Threads.get_thread!(thread.id).status == "merged"
    assert [%{metadata: %{"event" => "merged"}}] = Threads.list_messages(thread.id)
  end

  test "active RunServer is NOT touched by reconcile_orphaned_runs", %{
    tmp_root: tmp_root,
    repo_dir: repo_dir,
    home_dir: home_dir,
    workspace: workspace
  } do
    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Active live run",
        repo_path: repo_dir
      })

    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Live spec\n\n- REQ-1: Stay active.\n")

    hold_bin = Path.join(tmp_root, "hold-harness")

    File.write!(hold_bin, """
    #!/usr/bin/env python3
    import json, sys

    if "--help" in sys.argv:
        print("Options:\\n  --model <M>\\n  --provider <P>\\n  --review-model <R>\\n  --review-provider <RP>\\n  --budget <B>\\n  --run-dir <D>")
        sys.exit(0)

    print(json.dumps({"seq": 1, "time": 1, "type": "run_start", "run_id": "live-1", "start_commit": "HEAD"}), flush=True)
    for line in sys.stdin:
        if "abort" in line:
            print(json.dumps({"seq": 2, "time": 2, "type": "run_end", "result": {"outcome": "cancelled", "cost_usd": 0.01, "total_cost_usd": 0.01}}), flush=True)
            sys.exit(130)
    """)

    File.chmod!(hold_bin, 0o755)

    assert {:ok, run} =
             Runtime.start_run(thread,
               harness_bin: hold_bin,
               home: home_dir,
               get_env: fn _ -> "" end
             )

    wait_until(fn -> Threads.get_run!(run.id).status == "working" end)
    assert Runtime.run_active?(thread.id)

    # Reconciler must skip the active run and active thread completely!
    assert {:ok, %{runs_blocked: 0, runs_errored: 0, threads_reconciled: 0}} =
             Runtime.reconcile_orphaned_runs()

    assert Runtime.run_active?(thread.id)
    assert Threads.get_run!(run.id).status == "working"
    assert Threads.get_thread!(thread.id).status == "working"

    assert :ok = Runtime.send_command(thread.id, %{"type" => "abort"})
    wait_until(fn -> not Runtime.run_active?(thread.id) end)
  end

  test "reconciles orphaned working thread with finished latest run to review and orphaned planning thread to draft",
       %{repo_dir: repo_dir, workspace: workspace} do
    {:ok, finished_thread} =
      Threads.create_thread(workspace, %{
        title: "Finished run thread",
        repo_path: repo_dir,
        status: "working"
      })

    {:ok, _} = Threads.create_run(finished_thread, %{status: "finished"})

    {:ok, planning_thread} =
      Threads.create_thread(workspace, %{
        title: "Stuck planning thread",
        repo_path: repo_dir,
        status: "planning"
      })

    {:ok, _} =
      Threads.create_message(planning_thread, %{
        role: "planner",
        author: "Planner",
        kind: "progress",
        body: "Drafting",
        metadata: %{
          "kind" => "spec_lifecycle",
          "state" => "running",
          "steps" => [%{"status" => "running"}]
        }
      })

    assert {:ok, %{runs_blocked: 0, runs_errored: 0, threads_reconciled: 2}} =
             Runtime.reconcile_orphaned_runs()

    assert Threads.get_thread!(finished_thread.id).status == "review"
    assert Threads.get_thread!(planning_thread.id).status == "draft"
    assert [progress] = Threads.list_messages(planning_thread.id)
    assert progress.metadata["state"] == "cancelled"
    assert [%{"status" => "cancelled"}] = progress.metadata["steps"]
  end

  test "hydrates a working run from a terminal finished run_end in events.jsonl, clears stale error, and inserts result message idempotently",
       %{tmp_root: tmp_root, repo_dir: repo_dir, workspace: workspace} do
    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Completed while restarting",
        repo_path: repo_dir,
        status: "working"
      })

    checkout_dir = Path.join(tmp_root, "co-hydrated")
    run_dir = Path.join(tmp_root, "run-hydrated")

    {_, 0} =
      System.cmd("git", ["clone", "--no-hardlinks", repo_dir, checkout_dir],
        stderr_to_stdout: true
      )

    File.write!(Path.join(checkout_dir, "hydrated.txt"), "finished work\n")
    File.mkdir_p!(run_dir)
    File.write!(Path.join(run_dir, "harness.pid"), "999999\n")

    events =
      Enum.join(
        [
          Jason.encode!(%{"seq" => 1, "type" => "run_start", "start_commit" => "HEAD"}),
          Jason.encode!(%{
            "seq" => 2,
            "type" => "review_end",
            "number" => 1,
            "verdict" => "pass"
          }),
          Jason.encode!(%{
            "seq" => 3,
            "type" => "run_end",
            "result" => %{
              "outcome" => "finished",
              "reviewed" => true,
              "reviews" => 1,
              "report" => "All checks passed.",
              "cost_usd" => 0.25,
              "total_cost_usd" => 0.25,
              "turns" => 5,
              "findings" => []
            }
          }),
          "{\"partial_corrupt_line"
        ],
        "\n"
      )

    File.write!(Path.join(run_dir, "events.jsonl"), events)

    {:ok, run} =
      Threads.create_run(thread, %{
        checkout_dir: checkout_dir,
        run_dir: run_dir,
        status: "working",
        error_message: "stale warning from earlier attempt"
      })

    assert {:ok,
            %{
              runs_hydrated: 1,
              runs_skipped_live: 0,
              runs_blocked: 0,
              runs_errored: 0,
              threads_reconciled: 1
            }} = Runtime.reconcile_orphaned_runs()

    hydrated = Threads.get_run!(run.id)
    assert hydrated.status == "finished"
    assert hydrated.error_message == nil
    assert_in_delta hydrated.cost_usd, 0.25, 0.0001
    assert hydrated.result_json["reviewed"] == true
    assert hydrated.result_json["verdict"] == "pass"
    refute File.exists?(Path.join(run_dir, "harness.pid"))

    assert Threads.get_thread!(thread.id).status == "review"

    result_msgs = Enum.filter(Threads.list_messages(thread.id), &(&1.kind == "result"))
    assert [result_msg] = result_msgs
    assert result_msg.metadata["run_id"] == run.id
    assert result_msg.metadata["reviewed"] == true
    assert result_msg.metadata["hydrated"] == true
    assert result_msg.metadata["files_changed"] == 1

    # Idempotent repeat does not duplicate result message or change counts
    assert {:ok,
            %{
              runs_hydrated: 0,
              runs_skipped_live: 0,
              runs_blocked: 0,
              runs_errored: 0,
              threads_reconciled: 0
            }} = Runtime.reconcile_orphaned_runs()

    assert length(Enum.filter(Threads.list_messages(thread.id), &(&1.kind == "result"))) == 1
  end

  test "hydrating a run does not overwrite protected thread statuses (merged, pr_open, closed)",
       %{tmp_root: tmp_root, repo_dir: repo_dir, workspace: workspace} do
    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Already merged thread",
        repo_path: repo_dir,
        status: "merged",
        pr_number: 55
      })

    run_dir = Path.join(tmp_root, "run-merged-protected")
    File.mkdir_p!(run_dir)

    File.write!(
      Path.join(run_dir, "events.jsonl"),
      Jason.encode!(%{
        "seq" => 2,
        "type" => "run_end",
        "result" => %{"outcome" => "finished", "reviewed" => true, "total_cost_usd" => 0.12}
      }) <> "\n"
    )

    {:ok, run} = Threads.create_run(thread, %{run_dir: run_dir, status: "working"})

    assert {:ok, %{runs_hydrated: 1, threads_reconciled: 0}} = Runtime.reconcile_orphaned_runs()
    assert Threads.get_run!(run.id).status == "finished"
    assert Threads.get_thread!(thread.id).status == "merged"
  end

  test "skips reconciling a working run and its thread when harness.pid points to a live OS process",
       %{tmp_root: tmp_root, repo_dir: repo_dir, workspace: workspace} do
    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Live under another server",
        repo_path: repo_dir,
        status: "working"
      })

    checkout_dir = Path.join(tmp_root, "co-live-pid")
    run_dir = Path.join(tmp_root, "run-live-pid")
    File.mkdir_p!(checkout_dir)
    File.mkdir_p!(run_dir)
    File.write!(Path.join(run_dir, "events.jsonl"), ~s({"seq":1,"type":"run_start"}\n))
    File.write!(Path.join(run_dir, "harness.pid"), "424242\n")

    {:ok, run} =
      Threads.create_run(thread, %{
        checkout_dir: checkout_dir,
        run_dir: run_dir,
        status: "working"
      })

    test_pid = self()

    assert {:ok,
            %{
              runs_hydrated: 0,
              runs_skipped_live: 1,
              runs_blocked: 0,
              runs_errored: 0,
              threads_reconciled: 0
            }} =
             Runtime.reconcile_orphaned_runs(
               pid_alive_fun: fn pid ->
                 send(test_pid, {:checked_pid, pid})
                 true
               end
             )

    assert_received {:checked_pid, 424_242}
    assert Threads.get_run!(run.id).status == "working"
    assert Threads.get_thread!(thread.id).status == "working"
    assert File.exists?(Path.join(run_dir, "harness.pid"))
  end

  # mix test --only boot_recovery test/factory_harness_ui/runtime/reconciler_and_pr_sync_test.exs
  @tag :boot_recovery
  test "live resume wins over an earlier stop and an older orphan cannot finish its thread",
       %{tmp_root: root, repo_dir: repo, workspace: ws} do
    {:ok, thread} =
      Threads.create_thread(ws, %{title: "Concurrent boot", repo_path: repo, status: "working"})

    old = Path.join(root, "old")
    File.mkdir_p!(old)

    File.write!(
      Path.join(old, "events.jsonl"),
      ~s({"type":"run_end","result":{"outcome":"finished"}})
    )

    {:ok, previous} = Threads.create_run(thread, %{run_dir: old, status: "working"})

    File.write!(
      Path.join(root, "events.jsonl"),
      ~s({"type":"run_end","result":{"outcome":"blocked"}})
    )

    marker = Path.join(root, "harness.pid")
    File.write!(marker, "424242")
    {:ok, live} = Threads.create_run(thread, %{run_dir: root, status: "working"})

    assert {:ok, %{runs_skipped_live: 1, runs_hydrated: 1, threads_reconciled: 0}} =
             Runtime.reconcile_orphaned_runs(pid_alive_fun: &(&1 == 424_242))

    assert Threads.get_run!(previous.id).status == "finished"
    assert Threads.get_run!(live.id).status == "working"
    assert Threads.get_thread!(thread.id).status == "working"
    assert File.read!(marker) == "424242"
  end

  @tag :boot_recovery
  test "a second boot discards its stale snapshot after another boot finishes recovery",
       %{tmp_root: root, repo_dir: repo, workspace: ws} do
    {:ok, thread} =
      Threads.create_thread(ws, %{title: "Two boots", repo_path: repo, status: "working"})

    {:ok, _} = Threads.create_run(thread, %{run_dir: root, status: "working"})
    File.write!(Path.join(root, "harness.pid"), "555555")

    File.write!(
      Path.join(root, "events.jsonl"),
      ~s({"type":"run_end","result":{"outcome":"finished"}})
    )

    # Complete the other boot after the first query but before its writes.
    parent = self()

    check_pid = fn _ ->
      send(parent, Runtime.reconcile_orphaned_runs(pid_alive_fun: fn _ -> false end))
      false
    end

    assert {:ok, %{runs_hydrated: 0}} = Runtime.reconcile_orphaned_runs(pid_alive_fun: check_pid)
    assert_received {:ok, %{runs_hydrated: 1}}
    assert [%{kind: "result"}] = Threads.list_messages(thread.id)
  end

  @tag :boot_recovery
  test "a resumed budget stop keeps history, clears the old verdict and redacts stored fields",
       %{tmp_root: root, repo_dir: repo, workspace: ws} do
    {:ok, thread} =
      Threads.create_thread(ws, %{title: "Second attempt", repo_path: repo, status: "working"})

    {:ok, run} = Threads.create_run(thread, %{run_dir: root, status: "working"})

    {:ok, first} =
      Threads.create_message(thread, %{
        role: "builder",
        author: "Builder",
        kind: "result",
        metadata: %{"run_id" => run.id, "outcome" => "blocked"}
      })

    {:ok, _} =
      Threads.create_message(thread, %{
        role: "system",
        author: "Harness",
        kind: "progress",
        metadata: %{"run_id" => run.id, "phase" => "resume"}
      })

    key = "fixture-key-for-recovery"
    {:ok, :local_file} = Credentials.put_key(:openrouter, key)

    events = [
      %{type: "review_end", verdict: "pass"},
      %{type: "run_end", result: %{outcome: "blocked"}},
      %{type: "resume"},
      %{
        type: "run_end",
        result: %{
          outcome: "budget",
          reason: "limit #{key}",
          report: key,
          findings: [%{summary: key}],
          resumable: true
        }
      }
    ]

    File.write!(Path.join(root, "events.jsonl"), Enum.map_join(events, "\n", &Jason.encode!/1))

    assert {:ok, %{runs_hydrated: 1}} = Runtime.reconcile_orphaned_runs()
    assert {:ok, %{runs_hydrated: 0}} = Runtime.reconcile_orphaned_runs()
    stopped = Threads.get_run!(run.id)
    assert stopped.status == "blocked"
    assert stopped.error_message == "limit [REDACTED]"
    assert is_nil(stopped.result_json["verdict"])
    assert stopped.result_json["findings"] == [%{"summary" => "[REDACTED]"}]

    assert [^first, latest] =
             Enum.filter(Threads.list_messages(thread.id), &(&1.kind == "result"))

    assert latest.metadata["outcome"] == "budget"
    assert :nomatch = :binary.match(:erlang.term_to_binary({stopped, latest}), key)
  end

  @tag :boot_recovery
  test "a time limit during a new review cannot inherit a pass",
       %{tmp_root: root, repo_dir: repo, workspace: ws} do
    {:ok, thread} =
      Threads.create_thread(ws, %{title: "Time limit", repo_path: repo, status: "working"})

    {:ok, run} = Threads.create_run(thread, %{run_dir: root, status: "working"})

    File.write!(Path.join(root, "events.jsonl"), """
    {"type":"review_end","verdict":"pass"}
    {"type":"review_start"}
    {"type":"run_end","result":{"outcome":"time-limit"}}
    """)

    assert {:ok, %{runs_hydrated: 1}} = Runtime.reconcile_orphaned_runs()
    updated = Threads.get_run!(run.id)
    assert updated.status == "blocked"
    assert is_nil(updated.result_json["verdict"])
  end

  test "marks run blocked (interrupted) and removes stale harness.pid when PID is dead and resume has no run_end",
       %{tmp_root: tmp_root, repo_dir: repo_dir, workspace: workspace} do
    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Dead after resume",
        repo_path: repo_dir,
        status: "working"
      })

    checkout_dir = Path.join(tmp_root, "co-dead-pid")
    run_dir = Path.join(tmp_root, "run-dead-pid")
    File.mkdir_p!(checkout_dir)
    File.mkdir_p!(run_dir)

    # Earlier run_end followed by a newer resume with no subsequent run_end -> NOT finished!
    File.write!(
      Path.join(run_dir, "events.jsonl"),
      Enum.join(
        [
          Jason.encode!(%{"seq" => 1, "type" => "run_start", "start_commit" => "abc1234"}),
          Jason.encode!(%{
            "seq" => 2,
            "type" => "run_end",
            "result" => %{"outcome" => "blocked"}
          }),
          Jason.encode!(%{"seq" => 3, "type" => "resume", "run_id" => "r-1"})
        ],
        "\n"
      ) <> "\n"
    )

    File.write!(Path.join(run_dir, "harness.pid"), "555555\n")

    {:ok, run} =
      Threads.create_run(thread, %{
        checkout_dir: checkout_dir,
        run_dir: run_dir,
        status: "working"
      })

    assert {:ok,
            %{
              runs_hydrated: 0,
              runs_skipped_live: 0,
              runs_blocked: 1,
              runs_errored: 0,
              threads_reconciled: 1
            }} = Runtime.reconcile_orphaned_runs(pid_alive_fun: fn _ -> false end)

    updated = Threads.get_run!(run.id)
    assert updated.status == "blocked"
    assert updated.error_message == "Server restarted while run was in progress."
    assert updated.result_json["outcome"] == "interrupted"
    assert updated.result_json["resumable"] == true
    assert Threads.get_thread!(thread.id).status == "blocked"
    refute File.exists?(Path.join(run_dir, "harness.pid"))
  end

  defp init_git_repo!(dir) do
    {_, 0} = System.cmd("git", ["init", "-b", "main", dir], stderr_to_stdout: true)
    {_, 0} = System.cmd("git", ["-C", dir, "config", "user.name", "Test User"])
    {_, 0} = System.cmd("git", ["-C", dir, "config", "user.email", "test@example.com"])
    File.write!(Path.join(dir, "README.md"), "# Demo\n")
    {_, 0} = System.cmd("git", ["-C", dir, "add", "."])
    {_, 0} = System.cmd("git", ["-C", dir, "commit", "-m", "Initial commit"])
  end

  defp restore_env(key, nil), do: Application.delete_env(:factory_harness_ui, key)
  defp restore_env(key, val), do: Application.put_env(:factory_harness_ui, key, val)

  defp wait_until(fun, attempts \\ 80)
  defp wait_until(_fun, 0), do: flunk("Condition not met in time")

  defp wait_until(fun, attempts) do
    if fun.() do
      :ok
    else
      Process.sleep(25)
      wait_until(fun, attempts - 1)
    end
  end
end
