defmodule FactoryHarnessUi.Runtime.DetachedRunServerTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{Credentials, Runtime, SpecFiles, Threads, Workspaces}
  alias FactoryHarnessUi.Runtime.RunServer

  @test_api_key "sk-or-v1-detached-secret-token-987654"

  setup do
    tmp_root =
      Path.join(System.tmp_dir!(), "fh_ui_detached_test_#{System.unique_integer([:positive])}")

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

    Application.put_env(:factory_harness_ui, :state_dir, state_dir)
    Application.put_env(:factory_harness_ui, :credential_store, {:local_file, creds_file})
    {:ok, :local_file} = Credentials.put_key(:openrouter, @test_api_key)

    {:ok, workspace} =
      Workspaces.create_workspace(%{name: "Detached WS", repo_paths: [repo_dir]})

    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Detached Run Feature",
        repo_path: repo_dir,
        builder: "deepseek/deepseek-v4.1-flash-1214",
        reviewer: "meta/muse-ember-1.1"
      })

    {:ok, _} =
      SpecFiles.write_file(
        thread,
        "spec.md",
        "# Detached Run Feature\n\n- REQ-1: Survive UI restarts.\n"
      )

    {:ok, tracked_pids} = Agent.start(fn -> [] end)

    on_exit(fn ->
      pids = Agent.get(tracked_pids, & &1)
      Agent.stop(tracked_pids)

      Enum.each(pids, fn os_pid ->
        if is_integer(os_pid) and os_pid > 0 do
          _ = System.cmd("kill", ["-TERM", Integer.to_string(os_pid)], stderr_to_stdout: true)
        end
      end)

      case Registry.lookup(FactoryHarnessUi.RunRegistry, {:run, thread.id}) do
        [{pid, _}] when is_pid(pid) ->
          try do
            GenServer.stop(pid, :normal, 1_000)
          catch
            _, _ -> :ok
          end

        _ ->
          :ok
      end

      restore_env(:state_dir, prev_state_dir)
      restore_env(:credential_store, prev_cred_store)
      File.rm_rf!(tmp_root)
    end)

    base_opts = [
      home: home_dir,
      get_env: fn _ -> "" end,
      poll_interval_ms: 40,
      startup_grace_ms: 200
    ]

    %{
      tmp_root: tmp_root,
      state_dir: state_dir,
      repo_dir: repo_dir,
      home_dir: home_dir,
      workspace: workspace,
      thread: thread,
      base_opts: base_opts,
      tracked_pids: tracked_pids
    }
  end

  # mix test test/factory_harness_ui/runtime/detached_run_server_test.exs --only queue_checkpoint
  @tag :queue_checkpoint
  test "a failed event checkpoint cannot send the queued follow-up twice", %{
    thread: thread,
    tmp_root: root
  } do
    state = queued_run(thread, root)
    control = RunServer.control_file_path(root)
    run = state.run

    Repo.query!("""
    CREATE TEMP TRIGGER fail_checkpoint BEFORE UPDATE OF last_event_seq ON runs
    BEGIN SELECT RAISE(ABORT, 'test checkpoint failure'); END
    """)

    {:noreply, retry} = RunServer.handle_info(:poll_events, state)
    Process.cancel_timer(retry.poll_timer)
    assert Threads.get_run!(run.id).last_event_seq == 0
    assert retry.queued_follow_ups == state.queued_follow_ups
    refute File.exists?(control)

    Repo.query!("DROP TRIGGER fail_checkpoint")
    {:noreply, next} = RunServer.handle_info(:poll_events, retry)
    Process.cancel_timer(next.poll_timer)
    assert Threads.get_run!(run.id).last_event_seq == 1
    assert next.queued_follow_ups == []

    assert [%{"type" => "follow_up", "message" => "Check rounding"}] =
             File.stream!(control) |> Enum.map(&Jason.decode!/1)
  end

  @tag :queue_checkpoint
  test "a failed delivery status write cannot replay a command already handed off", %{
    thread: thread,
    tmp_root: root
  } do
    state = queued_run(thread, root)

    Repo.query!("""
    CREATE TEMP TRIGGER fail_delivery BEFORE UPDATE OF metadata ON messages
    WHEN NEW.role = 'user' BEGIN SELECT RAISE(ABORT, 'test delivery failure'); END
    """)

    {:noreply, next} = RunServer.handle_info(:poll_events, state)
    Process.cancel_timer(next.poll_timer)
    Repo.query!("DROP TRIGGER fail_delivery")
    assert next.last_event_seq == 1
    assert next.queued_follow_ups == []

    assert [%{"type" => "follow_up", "message" => "Check rounding"}] =
             RunServer.control_file_path(root) |> File.stream!() |> Enum.map(&Jason.decode!/1)
  end

  defp queued_run(thread, root) do
    {:ok, run} = Threads.create_run(thread, %{status: "working", run_dir: root})
    item = %{id: "q-1", run_id: run.id, author: "You", body: "Check rounding"}

    state = %RunServer{
      mode: :detached,
      thread: thread,
      run: run,
      os_pid: 1,
      pid_alive_fun: fn _ -> true end,
      poll_interval_ms: 60_000,
      queued_follow_ups: [item]
    }

    File.write!(Path.join(root, "events.jsonl"), """
    {"type":"message","seq":1,"message":{"role":"assistant","content":"Ready"}}
    """)

    state
  end

  # mix test test/factory_harness_ui/runtime/detached_run_server_test.exs --only stream_review
  @tag :stream_review
  test "a failed decision write cannot advance the cursor to the next event", %{
    thread: thread,
    tmp_root: root
  } do
    {:ok, run} = Threads.create_run(thread, %{status: "working", run_dir: root})

    state = %RunServer{
      mode: :detached,
      thread: thread,
      run: run,
      os_pid: 1,
      pid_alive_fun: fn _ -> true end,
      poll_interval_ms: 60_000
    }

    path = Path.join(root, "events.jsonl")

    File.write!(path, """
    {"type":"decision_request","seq":1,"request_id":"q","request":{"headline":"Proceed?"}}
    {"type":"decision_wait","seq":2,"request_id":"q"}
    """)

    Repo.query!("""
    CREATE TEMP TRIGGER fail_decision BEFORE INSERT ON messages
    WHEN NEW.kind = 'decision' BEGIN SELECT RAISE(ABORT, 'test write failure'); END
    """)

    {:noreply, retry} = RunServer.handle_info(:poll_events, state)
    Process.cancel_timer(retry.poll_timer)
    assert Threads.get_run!(run.id).last_event_seq == 0
    assert Threads.list_messages(thread.id) == []

    Repo.query!("DROP TRIGGER fail_decision")
    {:noreply, next} = RunServer.handle_info(:poll_events, retry)
    Process.cancel_timer(next.poll_timer)
    assert Threads.get_run!(run.id).last_event_seq == 2

    assert [%{kind: "decision", metadata: %{"request_id" => "q"}}] =
             Threads.list_messages(thread.id)
  end

  @tag :stream_review
  test "an exited harness with a persistent write failure stops at the last committed line",
       %{thread: thread, tmp_root: root} do
    {:ok, run} = Threads.create_run(thread, %{status: "working", run_dir: root})

    state = %RunServer{
      mode: :detached,
      thread: thread,
      run: run,
      os_pid: 1,
      pid_alive_fun: fn _ -> false end,
      poll_interval_ms: 60_000
    }

    File.write!(Path.join(root, "events.jsonl"), """
    {"type":"message","seq":1,"message":{"role":"assistant","content":"Saved first"}}
    {"type":"decision_request","seq":2,"request_id":"q"}
    {"type":"decision_wait","seq":3,"request_id":"q"}
    """)

    Repo.query!("""
    CREATE TEMP TRIGGER fail_final_decision BEFORE INSERT ON messages
    WHEN NEW.kind = 'decision' BEGIN SELECT RAISE(ABORT, 'test write failure'); END
    """)

    retry =
      Enum.reduce(1..2, state, fn _, prev ->
        {:noreply, next} = RunServer.handle_info(:poll_events, prev)
        Process.cancel_timer(next.poll_timer)
        next
      end)

    assert {:stop, :normal, %{run_ended: true}} = RunServer.handle_info(:poll_events, retry)
    assert %{status: "error", last_event_seq: 1} = Threads.get_run!(run.id)
    assert [%{kind: "chat"}, %{kind: "error"}] = Threads.list_messages(thread.id)
  end

  @tag :stream_review
  test "a port write failure stops the run without advancing its cursor", %{thread: thread} do
    {:ok, run} = Threads.create_run(thread, %{status: "working"})
    port = make_ref()
    state = %RunServer{mode: :port, port: port, thread: thread, run: run}

    Repo.query!("""
    CREATE TEMP TRIGGER fail_port_decision BEFORE INSERT ON messages
    WHEN NEW.kind = 'decision' BEGIN SELECT RAISE(ABORT, 'test write failure'); END
    """)

    event = Jason.encode!(%{type: "decision_request", seq: 1, request_id: "q"})

    assert {:stop, :normal, %{run_ended: true}} =
             RunServer.handle_info({port, {:data, {:eol, event}}}, state)

    assert %{status: "error", last_event_seq: 0} = Threads.get_run!(run.id)
    assert Threads.get_thread!(thread.id).status == "blocked"
    assert [%{kind: "error"}] = Threads.list_messages(thread.id)
  end

  @tag :run_stream
  test "detached launch keeps run_dir empty on start, tails events.jsonl, routes initial prompt/decision/steer via control.jsonl, and persists last_event_seq",
       %{
         tmp_root: tmp_root,
         thread: thread,
         base_opts: base_opts,
         tracked_pids: tracked_pids
       } do
    argv_log = Path.join(tmp_root, "argv.json")
    env_log = Path.join(tmp_root, "env.txt")
    bin = Path.join(tmp_root, "fake-factory-harness")

    write_executable!(bin, """
    #!/usr/bin/env python3
    import json, os, signal, sys, time

    if "--help" in sys.argv:
        print("Options:\\n  --model <M>\\n  --provider <P>\\n  --review-model <R>\\n  --review-provider <RP>\\n  --budget <B>\\n  --run-dir <D>\\n  --detached")
        sys.exit(0)

    signal.signal(signal.SIGHUP, signal.SIG_IGN)

    with open(#{inspect(argv_log)}, "w") as f:
        json.dump(sys.argv[1:], f)
    with open(#{inspect(env_log)}, "w") as f:
        f.write(os.environ.get("OPENROUTER_API_KEY", ""))

    run_dir = sys.argv[sys.argv.index("--run-dir") + 1]

    # Match real factory-harness empty run_dir invariant!
    existing = os.listdir(run_dir)
    if existing:
        sys.stderr.write(f"run_dir is not empty: {existing}\\n")
        sys.exit(2)

    events_path = os.path.join(run_dir, "events.jsonl")
    control_path = os.path.join(run_dir, "control.jsonl")

    def emit(obj):
        with open(events_path, "a") as f:
            f.write(json.dumps(obj) + "\\n")
            f.flush()

    # Write seq 1 in two chunks to verify partial-line buffering
    line1 = json.dumps({"seq": 1, "time": 1000, "type": "run_start", "run_id": "det-1", "start_commit": "abc1234"}) + "\\n"
    with open(events_path, "a") as f:
        f.write(line1[:25])
        f.flush()
    time.sleep(0.06)
    with open(events_path, "a") as f:
        f.write(line1[25:])
        f.flush()

    def wait_for_commands(count):
        deadline = time.time() + 10.0
        while time.time() < deadline:
            if os.path.exists(control_path):
                with open(control_path) as f:
                    lines = [l.strip() for l in f if l.strip()]
                if len(lines) >= count:
                    return [json.loads(l) for l in lines]
            time.sleep(0.03)
        raise RuntimeError("timed out waiting for control.jsonl commands")

    # 1) Receive initial prompt steer queued once events.jsonl exists
    cmds = wait_for_commands(1)
    assert cmds[0]["type"] == "steer"
    assert cmds[0]["message"] == "Focus on detached durability"

    emit({
        "seq": 2,
        "time": 1001,
        "type": "decision_request",
        "request_id": "dec-det-1",
        "call_id": "call-1",
        "request": {
            "headline": "Pick transport",
            "question": "Use control.jsonl?",
            "recommendation": "Yes",
            "alternatives": [{"label": "Yes"}, {"label": "No"}]
        }
    })

    # 2) Receive decision answer via control.jsonl
    cmds = wait_for_commands(2)
    assert cmds[1]["type"] == "answer"
    assert cmds[1]["request_id"] == "dec-det-1"
    emit({"seq": 3, "time": 1002, "type": "decision_answer", "request_id": "dec-det-1"})

    # 3) Receive follow_up builder message via control.jsonl
    cmds = wait_for_commands(3)
    assert cmds[2]["type"] == "follow_up"
    assert cmds[2]["message"] == "Keep stderr outside run_dir"

    with open("detached_output.txt", "w") as f:
        f.write("detached works\\n")

    emit({"seq": 4, "time": 1003, "type": "review_start", "number": 1, "model": "meta/muse-ember-1.1"})
    emit({"seq": 5, "time": 1004, "type": "review_end", "number": 1, "verdict": "pass", "summary": "All good.", "findings": [], "cost_usd": 0.04})
    emit({
        "seq": 6,
        "time": 1005,
        "type": "run_end",
        "result": {
            "outcome": "finished",
            "reviewed": True,
            "reviews": 1,
            "report": "Detached run succeeded.",
            "cost_usd": 0.19,
            "total_cost_usd": 0.19,
            "turns": 4,
            "findings": []
        }
    })
    """)

    Threads.subscribe_thread(thread.id)

    assert {:ok, run} =
             Runtime.start_run(
               thread,
               Keyword.merge(base_opts,
                 harness_bin: bin,
                 prompt: "Focus on detached durability",
                 author_profile_id: "11111111-1111-4111-8111-111111111111"
               )
             )

    [{pid, _}] = Registry.lookup(FactoryHarnessUi.RunRegistry, {:run, thread.id})

    wait_until(fn ->
      :sys.get_state(pid).mode == :detached and is_integer(:sys.get_state(pid).os_pid)
    end)

    state = :sys.get_state(pid)
    track_pid(tracked_pids, state.os_pid)

    assert state.mode == :detached
    assert File.exists?(RunServer.sidecar_pid_path(run.run_dir))
    assert File.exists?(RunServer.stderr_log_path(run.run_dir))
    refute :erlang.term_to_binary(state) =~ @test_api_key

    # Wait for decision_request from events.jsonl
    wait_until(fn -> Threads.get_run!(run.id).status == "waiting_decision" end)
    assert Threads.get_run!(run.id).last_event_seq == 2

    # Answer decision -> routed to control.jsonl
    assert :ok =
             Runtime.send_command(thread.id, %{
               "type" => "answer",
               "request_id" => "dec-det-1",
               "answer" => "Yes"
             })

    wait_until(fn -> Threads.get_run!(run.id).status == "working" end)

    # Send run-scoped Builder follow_up message -> routed to control.jsonl
    assert {:ok, builder_msg} =
             Runtime.send_builder_message(
               thread.id,
               run.id,
               "follow_up",
               "Keep stderr outside run_dir",
               author_profile_id: "22222222-2222-4222-8222-222222222222"
             )

    assert builder_msg.metadata["delivery_state"] == "queued"
    assert builder_msg.author_profile_id == "22222222-2222-4222-8222-222222222222"

    # Wait for run completion
    wait_until(fn -> not Runtime.run_active?(thread.id) end)

    finished = Threads.get_run!(run.id)
    assert finished.status == "finished"
    assert finished.last_event_seq == 6
    assert finished.result_json["verdict"] == "pass"
    assert finished.result_json["start_commit"] == "abc1234"
    assert Threads.get_thread!(thread.id).status == "review"
    refute File.exists?(RunServer.sidecar_pid_path(run.run_dir))
    refute File.exists?(RunServer.pid_file_path(run.run_dir))

    # Verify CLI args included --detached and never contained the secret
    argv = argv_log |> File.read!() |> Jason.decode!()
    assert "--detached" in argv
    refute Enum.any?(argv, &String.contains?(&1, @test_api_key))
    assert File.read!(env_log) == @test_api_key

    # Initial prompt marked delivered
    messages = Threads.list_messages(thread.id)

    initial_prompt_msg =
      Enum.find(messages, &(&1.role == "user" and &1.body == "Focus on detached durability"))

    assert initial_prompt_msg.metadata["delivery_state"] == "delivered"
    assert initial_prompt_msg.author_profile_id == "11111111-1111-4111-8111-111111111111"
    assert_secret_absent_from_db!(thread.id, @test_api_key)
  end

  @tag :run_stream
  @tag :workspace_redaction
  test "stopping RunServer in detached mode does NOT abort or kill child OS process, and attach_run replays only seq > last_event_seq with zero duplicates",
       %{
         tmp_root: tmp_root,
         thread: thread,
         base_opts: base_opts,
         tracked_pids: tracked_pids
       } do
    {:ok, _} =
      FactoryHarnessUi.WorkspaceSecrets.put(
        thread.workspace_id,
        "BUILD_TOKEN",
        "fixture-build-key",
        scope: "run_env",
        home: base_opts[:home]
      )

    trigger_file = Path.join(tmp_root, "emit_while_disconnected.trigger")
    bin = Path.join(tmp_root, "fake-factory-harness")

    write_executable!(bin, """
    #!/usr/bin/env python3
    import json, os, signal, sys, time

    if "--help" in sys.argv:
        print("Options:\\n  --model <M>\\n  --budget <B>\\n  --run-dir <D>\\n  --detached")
        sys.exit(0)

    signal.signal(signal.SIGHUP, signal.SIG_IGN)
    run_dir = sys.argv[sys.argv.index("--run-dir") + 1]
    events_path = os.path.join(run_dir, "events.jsonl")
    control_path = os.path.join(run_dir, "control.jsonl")

    def emit(obj):
        with open(events_path, "a") as f:
            f.write(json.dumps(obj) + "\\n")
            f.flush()

    emit({"seq": 1, "time": 2000, "type": "run_start", "run_id": "survive-1", "start_commit": "deadbeef"})
    emit({"seq": 2, "time": 2001, "type": "message", "message": {"role": "assistant", "content": [{"type": "text", "text": "Phase 1 before disconnect"}]}})

    # Wait until test triggers disconnected work
    deadline = time.time() + 15.0
    while time.time() < deadline and not os.path.exists(#{inspect(trigger_file)}):
        time.sleep(0.03)

    emit({"seq": 3, "time": 2002, "type": "message", "message": {"role": "assistant", "content": [{"type": "text", "text": "Phase 2 while UI was stopped " + os.environ["BUILD_TOKEN"]}]}})
    emit({"seq": 4, "time": 2003, "type": "review_end", "number": 1, "verdict": "pass", "summary": "Looks solid.", "findings": [], "cost_usd": 0.05})

    # Wait for live steer command after re-attach
    while time.time() < deadline:
        if os.path.exists(control_path):
            with open(control_path) as f:
                lines = [l.strip() for l in f if l.strip()]
            for line in lines:
                cmd = json.loads(line)
                if cmd.get("type") == "steer" and cmd.get("message") == "wrap up":
                    emit({
                        "seq": 5,
                        "time": 2004,
                        "type": "run_end",
                        "result": {
                            "outcome": "finished",
                            "reviewed": True,
                            "reviews": 1,
                            "report": "Completed after reconnect.",
                            "cost_usd": 0.22,
                            "total_cost_usd": 0.22,
                            "turns": 6,
                            "findings": []
                        }
                    })
                    sys.exit(0)
        time.sleep(0.03)
    """)

    assert {:ok, run} = Runtime.start_run(thread, Keyword.put(base_opts, :harness_bin, bin))

    # Wait for seq 2 ("Phase 1 before disconnect") to be ingested
    wait_until(fn -> Threads.get_run!(run.id).last_event_seq >= 2 end)

    [{pid, _}] = Registry.lookup(FactoryHarnessUi.RunRegistry, {:run, thread.id})
    os_pid = :sys.get_state(pid).os_pid
    track_pid(tracked_pids, os_pid)
    assert is_integer(os_pid) and os_pid > 0

    # Simulate UI/RunServer shutdown
    assert :ok = GenServer.stop(pid, :shutdown)
    wait_until(fn -> not Runtime.run_active?(thread.id) end)

    # Child OS process MUST still be alive, PID file preserved, and NO abort written!
    assert os_pid_alive?(os_pid)
    assert File.exists?(RunServer.sidecar_pid_path(run.run_dir))

    control_path = RunServer.control_file_path(run.run_dir)
    refute File.exists?(control_path) and File.read!(control_path) =~ "abort"

    # Let child emit seq 3 & seq 4 while UI is disconnected
    File.write!(trigger_file, "go\n")

    wait_until(fn ->
      case File.read(RunServer.events_file_path(run.run_dir)) do
        {:ok, content} ->
          String.contains?(content, ~s("seq": 4)) or String.contains?(content, ~s("seq":4))

        _ ->
          false
      end
    end)

    # Re-attach RunServer via Runtime.attach_run/3
    refreshed_thread = Threads.get_thread!(thread.id)
    refreshed_run = Threads.get_run!(run.id)
    assert refreshed_run.last_event_seq == 2

    assert {:ok, _attached} =
             Runtime.attach_run(refreshed_thread, %{run | last_event_seq: 0},
               home: base_opts[:home],
               poll_interval_ms: 40
             )

    assert Runtime.run_active?(thread.id)

    # Missed events seq 3 & seq 4 are caught up immediately
    wait_until(fn -> Threads.get_run!(run.id).last_event_seq == 4 end)

    messages = Threads.list_messages(thread.id)
    phase1_msgs = Enum.filter(messages, &(&1.body == "Phase 1 before disconnect"))
    phase2_msgs = Enum.filter(messages, &(&1.body == "Phase 2 while UI was stopped [REDACTED]"))
    review_msgs = Enum.filter(messages, &(&1.role == "reviewer" and &1.kind == "chat"))

    assert length(phase1_msgs) == 1
    assert length(phase2_msgs) == 1
    assert length(review_msgs) == 1

    # Live command via control.jsonl completes the reattached run
    assert :ok = Runtime.send_command(thread.id, %{"type" => "steer", "message" => "wrap up"})
    wait_until(fn -> not Runtime.run_active?(thread.id) end)

    final_run = Threads.get_run!(run.id)
    assert final_run.status == "finished"
    assert final_run.last_event_seq == 5
    # start_commit was restored from skipped seq 1; review_verdict came from caught-up seq 4
    assert final_run.result_json["start_commit"] == "deadbeef"
    assert final_run.result_json["verdict"] == "pass"
    assert Threads.get_thread!(thread.id).status == "review"
    refute File.exists?(RunServer.sidecar_pid_path(run.run_dir))
    refute File.exists?(RunServer.pid_file_path(run.run_dir))
  end

  @tag :run_stream
  test "Reconciler.reconcile_orphaned_runs(reattach_live: true) re-attaches live detached runs without duplicates and routes abort",
       %{
         tmp_root: tmp_root,
         thread: thread,
         base_opts: base_opts,
         tracked_pids: tracked_pids
       } do
    trigger_file = Path.join(tmp_root, "reconcile_emit.trigger")
    bin = Path.join(tmp_root, "fake-factory-harness")

    write_executable!(bin, """
    #!/usr/bin/env python3
    import json, os, signal, sys, time

    if "--help" in sys.argv:
        print("Options:\\n  --model <M>\\n  --budget <B>\\n  --run-dir <D>\\n  --detached")
        sys.exit(0)

    signal.signal(signal.SIGHUP, signal.SIG_IGN)
    run_dir = sys.argv[sys.argv.index("--run-dir") + 1]
    events_path = os.path.join(run_dir, "events.jsonl")
    control_path = os.path.join(run_dir, "control.jsonl")

    def emit(obj):
        with open(events_path, "a") as f:
            f.write(json.dumps(obj) + "\\n")
            f.flush()

    emit({"seq": 1, "time": 3000, "type": "run_start", "run_id": "rec-1", "start_commit": "HEAD"})
    emit({"seq": 2, "time": 3001, "type": "message", "message": {"role": "assistant", "content": [{"type": "text", "text": "Initial message"}]}})

    deadline = time.time() + 15.0
    while time.time() < deadline and not os.path.exists(#{inspect(trigger_file)}):
        time.sleep(0.03)

    emit({"seq": 3, "time": 3002, "type": "message", "message": {"role": "assistant", "content": [{"type": "text", "text": "Emitted during server restart"}]}})

    while time.time() < deadline:
        if os.path.exists(control_path):
            with open(control_path) as f:
                lines = [l.strip() for l in f if l.strip()]
            for line in lines:
                cmd = json.loads(line)
                if cmd.get("type") == "abort":
                    emit({"seq": 4, "time": 3003, "type": "run_end", "result": {"outcome": "cancelled", "cost_usd": 0.03, "total_cost_usd": 0.03}})
                    sys.exit(130)
        time.sleep(0.03)
    """)

    assert {:ok, run} = Runtime.start_run(thread, Keyword.put(base_opts, :harness_bin, bin))
    wait_until(fn -> Threads.get_run!(run.id).last_event_seq >= 2 end)

    [{pid, _}] = Registry.lookup(FactoryHarnessUi.RunRegistry, {:run, thread.id})
    os_pid = :sys.get_state(pid).os_pid
    track_pid(tracked_pids, os_pid)

    assert :ok = GenServer.stop(pid, :shutdown)
    wait_until(fn -> not Runtime.run_active?(thread.id) end)

    # Emit seq 3 while disconnected
    File.write!(trigger_file, "emit\n")

    wait_until(fn ->
      case File.read(RunServer.events_file_path(run.run_dir)) do
        {:ok, content} -> String.contains?(content, "Emitted during server restart")
        _ -> false
      end
    end)

    # With reattach_live: false, reconciler skips without attaching
    assert {:ok,
            %{
              runs_hydrated: 0,
              runs_reattached: 0,
              runs_skipped_live: 1,
              runs_blocked: 0,
              runs_errored: 0,
              threads_reconciled: 0
            }} = Runtime.reconcile_orphaned_runs(reattach_live: false)

    refute Runtime.run_active?(thread.id)

    # With reattach_live: true, reconciler re-attaches live RunServer
    assert {:ok,
            %{
              runs_hydrated: 0,
              runs_reattached: 1,
              runs_skipped_live: 0,
              runs_blocked: 0,
              runs_errored: 0,
              threads_reconciled: 0
            }} = Runtime.reconcile_orphaned_runs(reattach_live: true, poll_interval_ms: 40)

    assert Runtime.run_active?(thread.id)
    wait_until(fn -> Threads.get_run!(run.id).last_event_seq == 3 end)

    # Repeating reconcile while already attached is a clean no-op
    assert {:ok, %{runs_reattached: 0, runs_skipped_live: 0, runs_blocked: 0}} =
             Runtime.reconcile_orphaned_runs(reattach_live: true, poll_interval_ms: 40)

    messages = Threads.list_messages(thread.id)
    assert Enum.count(messages, &(&1.body == "Initial message")) == 1
    assert Enum.count(messages, &(&1.body == "Emitted during server restart")) == 1

    # Explicit user abort stops the reattached process via control.jsonl
    assert :ok = Runtime.send_command(thread.id, %{"type" => "abort"})
    wait_until(fn -> not Runtime.run_active?(thread.id) end)

    cancelled = Threads.get_run!(run.id)
    assert cancelled.status == "cancelled"
    assert cancelled.last_event_seq == 4
    assert Threads.get_thread!(thread.id).status == "blocked"
  end

  @tag :workspace_redaction
  test "detects unexpected detached process crash without run_end, redacts stderr log, and cleans up PID files",
       %{
         tmp_root: tmp_root,
         thread: thread,
         base_opts: base_opts
       } do
    bin = Path.join(tmp_root, "fake-factory-harness")

    write_executable!(bin, """
    #!/usr/bin/env python3
    import os, sys

    if "--help" in sys.argv:
        print("Options:\\n  --model <M>\\n  --budget <B>\\n  --run-dir <D>\\n  --detached")
        sys.exit(0)

    key = os.environ.get("OPENROUTER_API_KEY", "")
    sys.stderr.write(f"fatal provider error using {key} and {os.environ['BUILD_TOKEN']}\\n")
    sys.stderr.flush()
    sys.exit(1)
    """)

    {:ok, _} =
      FactoryHarnessUi.WorkspaceSecrets.put(
        thread.workspace_id,
        "BUILD_TOKEN",
        "fixture-build-key",
        scope: "run_env",
        home: base_opts[:home]
      )

    assert {:ok, run} =
             Runtime.start_run(
               thread,
               Keyword.merge(base_opts, harness_bin: bin, startup_grace_ms: 100)
             )

    wait_until(fn -> not Runtime.run_active?(thread.id) end)

    errored = Threads.get_run!(run.id)
    assert errored.status == "error"
    assert errored.error_message =~ "fatal provider error using [REDACTED]"
    refute errored.error_message =~ @test_api_key
    log = File.read!(RunServer.stderr_log_path(run.run_dir))
    assert log =~ "fatal provider error using [REDACTED] and [REDACTED]"
    refute log =~ "fixture-build-key"
    refute log =~ @test_api_key
    assert Threads.get_thread!(thread.id).status == "blocked"
    refute File.exists?(RunServer.sidecar_pid_path(run.run_dir))
    refute File.exists?(RunServer.pid_file_path(run.run_dir))
    assert_secret_absent_from_db!(thread.id, @test_api_key)
  end

  test "detached resume_run passes --detached, skips pre-resume events, and completes cleanly", %{
    tmp_root: tmp_root,
    repo_dir: repo_dir,
    thread: thread,
    base_opts: base_opts
  } do
    checkout_dir = Path.join(tmp_root, "co-resume-det")
    run_dir = Path.join(tmp_root, "run-resume-det")
    argv_log = Path.join(tmp_root, "resume_argv.json")
    bin = Path.join(tmp_root, "fake-factory-harness")

    {_, 0} =
      System.cmd("git", ["clone", "--no-hardlinks", repo_dir, checkout_dir],
        stderr_to_stdout: true
      )

    File.mkdir_p!(run_dir)

    File.write!(
      Path.join(run_dir, "events.jsonl"),
      Enum.join(
        [
          Jason.encode!(%{"seq" => 1, "type" => "run_start", "start_commit" => "HEAD"}),
          Jason.encode!(%{
            "seq" => 2,
            "type" => "message",
            "message" => %{
              "role" => "assistant",
              "content" => [%{"type" => "text", "text" => "Old pre-resume text"}]
            }
          }),
          Jason.encode!(%{"seq" => 3, "type" => "run_end", "result" => %{"outcome" => "blocked"}})
        ],
        "\n"
      ) <> "\n"
    )

    {:ok, run} =
      Threads.create_run(thread, %{
        checkout_dir: checkout_dir,
        run_dir: run_dir,
        status: "blocked",
        result_json: %{"outcome" => "blocked", "resumable" => true}
      })

    write_executable!(bin, """
    #!/usr/bin/env python3
    import json, os, sys

    if "--help" in sys.argv:
        print("Options:\\n  --budget <B>\\n  --message <M>\\n  --detached")
        sys.exit(0)

    with open(#{inspect(argv_log)}, "w") as f:
        json.dump(sys.argv[1:], f)

    run_dir = sys.argv[2]
    events_path = os.path.join(run_dir, "events.jsonl")

    def emit(obj):
        with open(events_path, "a") as f:
            f.write(json.dumps(obj) + "\\n")
            f.flush()

    emit({"seq": 4, "time": 4000, "type": "resume", "run_id": "res-det-1"})
    emit({"seq": 5, "time": 4001, "type": "message", "message": {"role": "assistant", "content": [{"type": "text", "text": "Resumed detached progress"}]}})
    emit({
        "seq": 6,
        "time": 4002,
        "type": "run_end",
        "result": {"outcome": "finished", "reviewed": True, "reviews": 1, "cost_usd": 0.11, "total_cost_usd": 0.11, "findings": []}
    })
    """)

    assert {:ok, _resumed} =
             Runtime.resume_run(
               thread,
               run,
               Keyword.merge(base_opts, harness_bin: bin, message: "finish it")
             )

    wait_until(fn -> not Runtime.run_active?(thread.id) end)

    argv = argv_log |> File.read!() |> Jason.decode!()
    assert "--detached" in argv

    finished = Threads.get_run!(run.id)
    assert finished.status == "finished"
    assert finished.last_event_seq == 6

    messages = Threads.list_messages(thread.id)
    refute Enum.any?(messages, &(&1.body == "Old pre-resume text"))
    assert Enum.any?(messages, &(&1.body == "Resumed detached progress"))
  end

  test "backwards compatibility: binary without --detached in --help uses attached Port mode and persists last_event_seq",
       %{
         tmp_root: tmp_root,
         thread: thread,
         base_opts: base_opts
       } do
    argv_log = Path.join(tmp_root, "legacy_argv.json")
    bin = Path.join(tmp_root, "legacy-factory-harness")

    write_executable!(bin, """
    #!/usr/bin/env python3
    import json, sys

    if "--help" in sys.argv:
        print("Options:\\n  --model <M>\\n  --provider <P>\\n  --review-model <R>\\n  --review-provider <RP>\\n  --budget <B>\\n  --run-dir <D>")
        sys.exit(0)

    with open(#{inspect(argv_log)}, "w") as f:
        json.dump(sys.argv[1:], f)

    print(json.dumps({"seq": 1, "time": 5000, "type": "run_start", "run_id": "leg-1", "start_commit": "HEAD"}), flush=True)
    print(json.dumps({"seq": 2, "time": 5001, "type": "run_end", "result": {"outcome": "finished", "cost_usd": 0.05, "total_cost_usd": 0.05, "findings": []}}), flush=True)
    """)

    assert {:ok, run} = Runtime.start_run(thread, Keyword.put(base_opts, :harness_bin, bin))
    wait_until(fn -> not Runtime.run_active?(thread.id) end)

    argv = argv_log |> File.read!() |> Jason.decode!()
    refute "--detached" in argv

    finished = Threads.get_run!(run.id)
    assert finished.status == "finished"
    assert finished.last_event_seq == 2
  end

  test "explicit detached: false forces legacy Port mode even when binary advertises --detached",
       %{
         tmp_root: tmp_root,
         thread: thread,
         base_opts: base_opts
       } do
    argv_log = Path.join(tmp_root, "forced_port_argv.json")
    bin = Path.join(tmp_root, "fake-factory-harness")

    write_executable!(bin, """
    #!/usr/bin/env python3
    import json, sys

    if "--help" in sys.argv:
        print("Options:\\n  --model <M>\\n  --budget <B>\\n  --run-dir <D>\\n  --detached")
        sys.exit(0)

    with open(#{inspect(argv_log)}, "w") as f:
        json.dump(sys.argv[1:], f)

    print(json.dumps({"seq": 1, "time": 5100, "type": "run_start", "run_id": "port-1", "start_commit": "HEAD"}), flush=True)
    print(json.dumps({"seq": 2, "time": 5101, "type": "run_end", "result": {"outcome": "finished", "cost_usd": 0.02, "total_cost_usd": 0.02, "findings": []}}), flush=True)
    """)

    assert {:ok, run} =
             Runtime.start_run(
               thread,
               Keyword.merge(base_opts, harness_bin: bin, detached: false)
             )

    wait_until(fn -> not Runtime.run_active?(thread.id) end)

    argv = argv_log |> File.read!() |> Jason.decode!()
    refute "--detached" in argv
    assert Threads.get_run!(run.id).status == "finished"
    assert Threads.get_run!(run.id).last_event_seq == 2
  end

  test "Reconciler re-attaches a live waiting_decision run so a user can answer it after UI restart",
       %{
         tmp_root: tmp_root,
         thread: thread,
         base_opts: base_opts,
         tracked_pids: tracked_pids
       } do
    bin = Path.join(tmp_root, "fake-factory-harness")

    write_executable!(bin, """
    #!/usr/bin/env python3
    import json, os, signal, sys, time

    if "--help" in sys.argv:
        print("Options:\\n  --model <M>\\n  --budget <B>\\n  --run-dir <D>\\n  --detached")
        sys.exit(0)

    signal.signal(signal.SIGHUP, signal.SIG_IGN)
    run_dir = sys.argv[sys.argv.index("--run-dir") + 1]
    events_path = os.path.join(run_dir, "events.jsonl")
    control_path = os.path.join(run_dir, "control.jsonl")

    def emit(obj):
        with open(events_path, "a") as f:
            f.write(json.dumps(obj) + "\\n")
            f.flush()

    emit({"seq": 1, "time": 6000, "type": "run_start", "run_id": "dec-rec-1", "start_commit": "HEAD"})
    emit({
        "seq": 2,
        "time": 6001,
        "type": "decision_request",
        "request_id": "dec-restart-1",
        "call_id": "call-r1",
        "request": {"headline": "Confirm strategy", "question": "Proceed?", "recommendation": "Yes", "alternatives": [{"label": "Yes"}]}
    })

    deadline = time.time() + 15.0
    while time.time() < deadline:
        if os.path.exists(control_path):
            with open(control_path) as f:
                lines = [l.strip() for l in f if l.strip()]
            for line in lines:
                cmd = json.loads(line)
                if cmd.get("type") == "answer" and cmd.get("request_id") == "dec-restart-1":
                    emit({"seq": 3, "time": 6002, "type": "decision_answer", "request_id": "dec-restart-1"})
                    emit({"seq": 4, "time": 6003, "type": "run_end", "result": {"outcome": "finished", "cost_usd": 0.08, "total_cost_usd": 0.08, "findings": []}})
                    sys.exit(0)
        time.sleep(0.03)
    """)

    assert {:ok, run} = Runtime.start_run(thread, Keyword.put(base_opts, :harness_bin, bin))
    wait_until(fn -> Threads.get_run!(run.id).status == "waiting_decision" end)

    [{pid, _}] = Registry.lookup(FactoryHarnessUi.RunRegistry, {:run, thread.id})
    os_pid = :sys.get_state(pid).os_pid
    track_pid(tracked_pids, os_pid)

    assert :ok = GenServer.stop(pid, :shutdown)
    wait_until(fn -> not Runtime.run_active?(thread.id) end)

    assert {:ok, %{runs_reattached: 1, runs_skipped_live: 0}} =
             Runtime.reconcile_orphaned_runs(reattach_live: true, poll_interval_ms: 40)

    assert Runtime.run_active?(thread.id)

    assert :ok =
             Runtime.send_command(thread.id, %{
               "type" => "answer",
               "request_id" => "dec-restart-1",
               "answer" => "Yes"
             })

    wait_until(fn -> not Runtime.run_active?(thread.id) end)

    finished = Threads.get_run!(run.id)
    assert finished.status == "finished"
    assert finished.last_event_seq == 4
    assert length(Enum.filter(Threads.list_messages(thread.id), &(&1.kind == "decision"))) == 1
  end

  # mix test --only detached_recovery test/factory_harness_ui/runtime/detached_run_server_test.exs
  @tag :detached_recovery
  test "restart delivers a pending launch instruction once, even if the receipt was interrupted",
       %{thread: thread, tmp_root: root, base_opts: opts, tracked_pids: tracked} do
    bin = Path.join(root, "fake-factory-harness")

    write_executable!(bin, """
    #!/usr/bin/env python3
    import time
    time.sleep(15)
    """)

    opts =
      Keyword.merge(opts,
        harness_bin: bin,
        supported_flags: ["--detached"],
        detached: true,
        prompt: "Keep the original plan"
      )

    assert {:ok, run} = Runtime.start_run(thread, opts)
    [{pid, _}] = Registry.lookup(FactoryHarnessUi.RunRegistry, {:run, thread.id})
    track_pid(tracked, :sys.get_state(pid).os_pid)
    assert :ok = GenServer.stop(pid, :shutdown)
    control = RunServer.control_file_path(run.run_dir)
    refute File.exists?(control)
    pending = Enum.find(Threads.list_messages(thread.id), &(&1.role == "user"))
    assert pending.metadata["delivery_state"] == "pending"

    File.touch!(RunServer.events_file_path(run.run_dir))
    assert {:ok, _} = Runtime.attach_run(thread, run, opts)
    wait_until(fn -> File.exists?(control) end)
    [{pid, _}] = Registry.lookup(FactoryHarnessUi.RunRegistry, {:run, thread.id})
    assert :ok = GenServer.stop(pid, :shutdown)

    assert File.read!(control) |> Jason.decode!() == %{
             "type" => "steer",
             "message" => pending.body
           }

    # Restore the state between appending the command and recording its receipt.
    delivered = Enum.find(Threads.list_messages(thread.id), &(&1.id == pending.id))
    assert delivered.metadata["delivery_state"] == "delivered"
    {:ok, _} = Threads.update_message(delivered, %{metadata: pending.metadata})
    assert {:ok, _} = Runtime.attach_run(thread, run, opts)

    wait_until(fn ->
      Enum.any?(
        Threads.list_messages(thread.id),
        &(&1.id == pending.id and &1.metadata["delivery_state"] == "delivered")
      )
    end)

    assert [command] = File.stream!(control) |> Enum.map(&Jason.decode!/1)
    assert command["message"] == pending.body
  end

  @tag :detached_recovery
  @tag :run_stream
  @tag :workspace_redaction
  test "offline completion after an answer saves only missed chat, review and result",
       %{thread: thread, tmp_root: root} do
    {:ok, thread} = Threads.update_thread_status(thread, "waiting_decision")

    {:ok, run} =
      Threads.create_run(thread, %{
        run_dir: root,
        status: "waiting_decision",
        last_event_seq: 2,
        decision_json: %{"request_id" => "req"}
      })

    {:ok, _} =
      FactoryHarnessUi.WorkspaceSecrets.put(
        thread.workspace_id,
        "BUILD_TOKEN",
        "fixture-build-key",
        scope: "run_env",
        credentials_dir: root
      )

    File.write!(RunServer.events_file_path(root), """
    {"seq":1,"type":"run_start"}
    {"seq":2,"type":"decision_request","request_id":"req"}
    {"seq":3,"type":"decision_answer","request_id":"req"}
    {"seq":4,"type":"message","message":{"role":"assistant","content":"Finished work fixture-build-key"}}
    {"seq":5,"type":"review_end","verdict":"pass","summary":"Verified"}
    {"seq":6,"type":"run_end","result":{"outcome":"finished","report":"Done fixture-build-key"}}
    """)

    assert {:ok, %{runs_hydrated: 1}} = Runtime.reconcile_orphaned_runs(credentials_dir: root)
    assert Threads.get_run!(run.id).result_json["report"] == "Done [REDACTED]"
    assert {:ok, %{runs_hydrated: 0}} = Runtime.reconcile_orphaned_runs()
    assert %{status: "finished", last_event_seq: 6, decision_json: nil} = Threads.get_run!(run.id)
    assert Threads.get_thread!(thread.id).status == "review"

    assert [
             %{role: "builder", body: "Finished work [REDACTED]"},
             %{role: "reviewer", metadata: %{"verdict" => "pass"}},
             %{kind: "result", metadata: %{"verdict" => "pass"}}
           ] = Threads.list_messages(thread.id)
  end

  @tag :run_stream
  test "Reconciler hydration persists last_event_seq and avoids duplicating already-ingested run_end result messages",
       %{tmp_root: tmp_root, repo_dir: repo_dir, workspace: workspace} do
    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Hydrated seq dedup",
        repo_path: repo_dir,
        status: "working"
      })

    run_dir = Path.join(tmp_root, "run-hydrated-seq")
    File.mkdir_p!(run_dir)

    File.write!(
      Path.join(run_dir, "events.jsonl"),
      Enum.join(
        [
          Jason.encode!(%{"seq" => 1, "type" => "run_start", "start_commit" => "HEAD"}),
          Jason.encode!(%{
            "seq" => 4,
            "type" => "run_end",
            "result" => %{"outcome" => "finished", "total_cost_usd" => 0.15}
          })
        ],
        "\n"
      ) <> "\n"
    )

    {:ok, run} =
      Threads.create_run(thread, %{
        run_dir: run_dir,
        status: "working",
        last_event_seq: 4
      })

    assert {:ok, %{runs_hydrated: 1, runs_reattached: 0}} = Runtime.reconcile_orphaned_runs()
    hydrated = Threads.get_run!(run.id)
    assert hydrated.status == "finished"
    assert hydrated.last_event_seq == 4
    # run_end seq 4 was already <= last_event_seq, so no duplicate result message is inserted
    assert Enum.filter(Threads.list_messages(thread.id), &(&1.kind == "result")) == []
  end

  @tag :run_stream
  test "offline replay redacts recovered fields and replays only unseen events", %{thread: thread} do
    alias FactoryHarnessUi.Runtime.RunServer

    {:ok, run} = Threads.create_run(thread, %{status: "working", last_event_seq: 0})
    run = FactoryHarnessUi.Repo.preload(run, :thread)

    secret = "sk-or-v1-offline-secret-1234"

    event = %{
      "seq" => 1,
      "type" => "message",
      "message" => %{
        "role" => "assistant",
        "content" => "working with " <> secret,
        "tool_calls" => []
      }
    }

    redacted = RunServer.redact_recovered_event(event, [])
    refute inspect(redacted) =~ secret
    assert redacted["message"]["content"] =~ "[REDACTED]"

    RunServer.replay_before_completion(run, [redacted])
    rows = Threads.list_messages(thread.id) |> Enum.filter(&(&1.kind == "chat"))
    assert [message] = rows
    refute inspect(message) =~ secret
    assert message.metadata == %{"run_id" => run.id, "tool_calls" => []}
  end

  defp init_git_repo!(dir) do
    {_, 0} = System.cmd("git", ["init", "-b", "main", dir], stderr_to_stdout: true)
    {_, 0} = System.cmd("git", ["-C", dir, "config", "user.name", "Test User"])
    {_, 0} = System.cmd("git", ["-C", dir, "config", "user.email", "test@example.com"])
    File.write!(Path.join(dir, "README.md"), "# Demo\n")
    {_, 0} = System.cmd("git", ["-C", dir, "add", "-f", "README.md"])

    {_, 0} =
      System.cmd("git", ["-C", dir, "commit", "--allow-empty", "-m", "Initial commit"],
        stderr_to_stdout: true
      )
  end

  defp write_executable!(path, content) do
    File.write!(path, content)
    File.chmod!(path, 0o755)
  end

  defp os_pid_alive?(pid) when is_integer(pid) and pid > 0 do
    match?({_, 0}, System.cmd("kill", ["-0", Integer.to_string(pid)], stderr_to_stdout: true))
  end

  defp track_pid(agent, pid) when is_integer(pid) and pid > 0 do
    Agent.update(agent, &[pid | &1])
  end

  defp track_pid(_, _), do: :ok

  defp assert_secret_absent_from_db!(thread_id, secret) do
    for run <- Threads.list_runs(thread_id) do
      refute inspect(run) =~ secret
    end

    for msg <- Threads.list_messages(thread_id) do
      refute inspect(msg) =~ secret
    end
  end

  defp restore_env(key, nil), do: Application.delete_env(:factory_harness_ui, key)
  defp restore_env(key, val), do: Application.put_env(:factory_harness_ui, key, val)

  defp wait_until(fun, attempts \\ 200)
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
