defmodule FactoryHarnessUi.Runtime.RunServerTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{Credentials, Models, Runtime, SpecFiles, Threads, Workspaces}
  alias FactoryHarnessUi.Runtime.RunServer
  alias FactoryHarnessUi.Threads.Run

  setup do
    tmp_root =
      Path.join(System.tmp_dir!(), "fh_ui_run_test_#{System.unique_integer([:positive])}")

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

    test_api_key = "sk-or-v1-appstore-secret-94f2"
    {:ok, :local_file} = Credentials.put_key(:openrouter, test_api_key)

    empty_env = fn _var -> "" end

    base_run_opts = [
      home: home_dir,
      get_env: empty_env
    ]

    on_exit(fn ->
      if prev_state_dir do
        Application.put_env(:factory_harness_ui, :state_dir, prev_state_dir)
      else
        Application.delete_env(:factory_harness_ui, :state_dir)
      end

      if prev_cred_store do
        Application.put_env(:factory_harness_ui, :credential_store, prev_cred_store)
      else
        Application.delete_env(:factory_harness_ui, :credential_store)
      end

      File.rm_rf!(tmp_root)
    end)

    {:ok, workspace} =
      Workspaces.create_workspace(%{
        name: "Harness Test WS",
        repo_paths: [repo_dir],
        default_budget_usd: 3.5
      })

    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Add greeting helper",
        repo_path: repo_dir,
        builder: "tencent/hy4.1-flash",
        reviewer: "meta/muse-ember-1.1"
      })

    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Greeting helper\n\nAdd hello.txt\n")

    %{
      tmp_root: tmp_root,
      state_dir: state_dir,
      repo_dir: repo_dir,
      home_dir: home_dir,
      creds_file: creds_file,
      test_api_key: test_api_key,
      base_run_opts: base_run_opts,
      workspace: workspace,
      thread: thread
    }
  end

  # mix test test/factory_harness_ui/runtime/run_server_test.exs --only drawer_launch
  @tag :drawer_launch
  test "a competing launch or updated result prevents a second run record", %{
    thread: thread,
    base_run_opts: opts
  } do
    {:ok, prior} = Threads.create_run(thread, %{status: "finished"})
    opts = Keyword.merge(opts, harness_bin: "/bin/true", expected_result: {prior.id, nil})

    {:ok, _} =
      Threads.create_message(thread, %{
        role: "builder",
        author: "Builder",
        kind: "result",
        body: "New result",
        metadata: %{"run_id" => prior.id}
      })

    assert {:error, :stale_result} = Runtime.start_run(thread, opts)
    assert Threads.latest_run(thread.id).id == prior.id

    {:ok, winner} = Threads.create_run(thread, %{status: "starting"})
    assert {:error, :stale_result} = Runtime.start_run(thread, opts)
    assert Threads.latest_run(thread.id).id == winner.id
  end

  @tag :run_stream
  test "runs full JSONL protocol lifecycle against executable fake-harness script", %{
    tmp_root: tmp_root,
    state_dir: state_dir,
    repo_dir: repo_dir,
    test_api_key: test_api_key,
    base_run_opts: base_run_opts,
    workspace: workspace,
    thread: thread
  } do
    args_log = Path.join(tmp_root, "argv.json")
    stdin_log = Path.join(tmp_root, "stdin.jsonl")
    env_log = Path.join(tmp_root, "env.json")
    fake_bin = write_fake_harness_script!(tmp_root, args_log, stdin_log, env_log)

    Threads.subscribe_thread(thread.id)
    Workspaces.subscribe(workspace.id)

    custom_key = "sk-or-custom-env-secret"

    opts =
      Keyword.merge(base_run_opts,
        harness_bin: fake_bin,
        prompt: "Keep the API",
        env: [{"OPENROUTER_API_KEY", custom_key}]
      )

    assert {:ok, run} = Runtime.start_run(thread, opts)

    assert Path.dirname(run.checkout_dir) == Path.join(state_dir, "checkouts")
    assert Path.dirname(run.run_dir) == Path.join(state_dir, "runs")
    assert Path.basename(run.checkout_dir) == Path.basename(run.run_dir)
    assert Runtime.run_active?(thread.id)

    # Verify RunServer GenServer state NEVER stores the raw API key
    [{server_pid, _}] = Registry.lookup(FactoryHarnessUi.RunRegistry, {:run, thread.id})
    state = :sys.get_state(server_pid) |> :erlang.term_to_binary()
    refute String.contains?(state, [test_api_key, custom_key])

    # Wait until the fake harness emits decision_request and moves thread to waiting_decision
    wait_until(fn ->
      r = Threads.get_run!(run.id)
      r.status == "waiting_decision" and is_map(r.decision_json)
    end)

    waiting_run = Threads.get_run!(run.id)
    waiting_thread = Threads.get_thread!(thread.id)
    assert waiting_thread.status == "waiting_decision"
    assert waiting_run.decision_json["request_id"] == "req-42"
    assert waiting_run.decision_json["request"]["headline"] == "Keep legacy greeting?"

    decision_msgs = Threads.list_messages(thread.id) |> Enum.filter(&(&1.kind == "decision"))
    assert [decision_msg] = decision_msgs
    assert decision_msg.metadata["request_id"] == "req-42"
    assert length(decision_msg.metadata["alternatives"]) == 2

    # Send a steer command and answer the decision over stdin!
    assert :ok =
             Runtime.send_command(thread.id, %{
               "type" => "steer",
               "message" => "Keep README concise"
             })

    assert :ok =
             Runtime.send_command(thread.id, %{
               "type" => "answer",
               "request_id" => "req-42",
               "choice" => 1,
               "text" => "Keep it for v1",
               "by" => "Ryan"
             })

    # Wait until run finishes cleanly
    wait_until(fn ->
      not Runtime.run_active?(thread.id) and Threads.get_run!(run.id).status == "finished"
    end)

    finished_run = Threads.get_run!(run.id)
    finished_thread = Threads.get_thread!(thread.id)

    assert finished_run.status == "finished"
    assert finished_run.decision_json == nil
    assert_in_delta finished_run.cost_usd, 0.42, 0.0001
    assert finished_run.result_json["outcome"] == "finished"
    assert finished_run.result_json["reviewed"] == true
    assert finished_thread.status == "review"

    # Verify CLI arguments passed to fake harness (including provider pins; secret is NOT in args!)
    recorded_args = args_log |> File.read!() |> Jason.decode!()
    assert Enum.at(recorded_args, 0) == "run"
    assert Enum.at(recorded_args, 1) == Path.expand(SpecFiles.spec_path(thread))
    assert "--model" in recorded_args
    assert "tencent/hy4.1-flash" in recorded_args
    assert "--provider" in recorded_args
    assert "tencent/fp8" in recorded_args
    assert "--review-model" in recorded_args
    assert "meta/muse-ember-1.1" in recorded_args
    assert "--review-provider" in recorded_args
    assert "meta" in recorded_args
    assert "--budget" in recorded_args
    assert "3.5" in recorded_args
    assert "--run-dir" in recorded_args
    assert run.run_dir in recorded_args
    refute Enum.any?(recorded_args, &String.contains?(&1, test_api_key))

    # Verify secret was passed ONLY via Port :env even with empty host OPENROUTER_API_KEY
    recorded_env = env_log |> File.read!() |> Jason.decode!()
    assert recorded_env["OPENROUTER_API_KEY"] == test_api_key

    # Verify secret NEVER appears anywhere in persisted SQLite runs or messages
    assert_secret_absent_from_db!(thread.id, test_api_key)

    # Verify stdin JSONL commands received by fake harness
    stdin_cmds =
      stdin_log
      |> File.read!()
      |> String.split("\n", trim: true)
      |> Enum.map(&Jason.decode!/1)

    assert [%{"type" => "steer", "message" => "Keep the API"} | _] = stdin_cmds
    assert Enum.count(stdin_cmds, &(&1["message"] == "Keep the API")) == 1

    assert Enum.any?(
             stdin_cmds,
             &(&1["type"] == "steer" and &1["message"] == "Keep README concise")
           )

    assert Enum.any?(
             stdin_cmds,
             &(&1["type"] == "answer" and &1["request_id"] == "req-42" and &1["choice"] == 1)
           )

    # Verify messages: toolResults were folded into progress (not spammed as top-level chats),
    # assistant text, decision, reviewer messages, and result summary with diff stats all exist.
    messages = Threads.list_messages(thread.id)
    refute Enum.any?(messages, &(&1.body =~ "RAW_TOOL_RESULT_SECRET"))

    progress_msgs = Enum.filter(messages, &(&1.kind == "progress" and &1.role == "builder"))
    assert length(progress_msgs) == 1

    reviewer_msgs = Enum.filter(messages, &(&1.role == "reviewer"))
    assert Enum.any?(reviewer_msgs, &(&1.metadata["verdict"] == "pass"))

    result_msgs = Enum.filter(messages, &(&1.kind == "result"))
    assert [result_msg] = result_msgs
    assert result_msg.metadata["files_changed"] == 2
    assert result_msg.metadata["additions"] >= 2

    # Verify PubSub events fired
    thread_id = thread.id
    workspace_id = workspace.id
    assert_received {:run_updated, ^thread_id, _}
    assert_received {:thread_updated, ^thread_id}
    assert_received {:workspace_updated, ^workspace_id}

    # Verify the original user repo working tree was NEVER mutated!
    {status_out, 0} = System.cmd("git", ["-C", repo_dir, "status", "--porcelain"])
    assert status_out == ""
    refute File.exists?(Path.join(repo_dir, "hello.txt"))
    assert File.exists?(Path.join(finished_run.checkout_dir, "hello.txt"))
  end

  test "starts cleanly with empty OPENROUTER_API_KEY env var when piggybacking Pi settings", %{
    tmp_root: tmp_root,
    home_dir: home_dir,
    creds_file: creds_file,
    thread: thread
  } do
    # Remove app-stored key so RunServer must piggyback ~/.pi/agent/auth.json
    File.rm_rf!(creds_file)
    pi_secret = "sk-or-v1-pi-piggyback-7788"
    pi_auth_dir = Path.join(home_dir, ".pi/agent")
    File.mkdir_p!(pi_auth_dir)
    File.write!(Path.join(pi_auth_dir, "auth.json"), Jason.encode!(%{"openrouter" => pi_secret}))

    args_log = Path.join(tmp_root, "pi_argv.json")
    env_log = Path.join(tmp_root, "pi_env.json")
    bin_path = Path.join(tmp_root, "pi-check-harness")

    File.write!(bin_path, """
    #!/usr/bin/env python3
    import json, os, sys
    if "--help" in sys.argv:
        print("Options:\\n  --model <MODEL>\\n  --provider <PROVIDER>\\n  --review-model <M>\\n  --review-provider <P>\\n  --budget <B>\\n  --run-dir <D>")
        sys.exit(0)
    with open(#{inspect(args_log)}, "w") as f:
        json.dump(sys.argv[1:], f)
    with open(#{inspect(env_log)}, "w") as f:
        json.dump({"OPENROUTER_API_KEY": os.environ.get("OPENROUTER_API_KEY")}, f)
    print(json.dumps({"seq": 1, "time": 1, "type": "run_start", "run_id": "pi-r1", "start_commit": "HEAD"}), flush=True)
    print(json.dumps({"seq": 2, "time": 2, "type": "run_end", "result": {"outcome": "finished", "cost_usd": 0.01, "total_cost_usd": 0.01}}), flush=True)
    """)

    File.chmod!(bin_path, 0o755)

    assert {:ok, run} =
             Runtime.start_run(thread,
               harness_bin: bin_path,
               home: home_dir,
               get_env: fn _ -> "" end
             )

    wait_until(fn ->
      not Runtime.run_active?(thread.id) and Threads.get_run!(run.id).status == "finished"
    end)

    assert Jason.decode!(File.read!(env_log))["OPENROUTER_API_KEY"] == pi_secret
    refute Enum.any?(Jason.decode!(File.read!(args_log)), &String.contains?(&1, pi_secret))
    assert_secret_absent_from_db!(thread.id, pi_secret)
  end

  test "returns clear user-facing error when no API key is found in Keychain, Pi settings, or env",
       %{
         home_dir: home_dir,
         creds_file: creds_file,
         thread: thread
       } do
    File.rm_rf!(creds_file)

    assert {:error, {:missing_api_key, message}} =
             Runtime.start_run(thread,
               harness_bin: "/bin/true",
               home: home_dir,
               get_env: fn _ -> "" end
             )

    assert message =~ "OpenRouter API key"
    assert message =~ "Pi settings"
    assert message =~ "Accounts & Credentials"
    assert Runtime.format_error({:missing_api_key, message}) == message
    assert Threads.list_runs(thread.id) == []
  end

  test "reusing a database ID preserves previous checkout and run files", %{
    thread: thread,
    state_dir: state_dir,
    base_run_opts: base_run_opts
  } do
    {:ok, old} = Threads.create_run(thread)
    # Simulate the same SQLite row ID in an independent database.
    files =
      for kind <- ["checkouts", "runs"] do
        dir = Path.join([state_dir, kind, "run-#{old.id + 1}"])
        File.mkdir_p!(dir)
        file = Path.join(dir, "previous.txt")
        File.write!(file, "preserve")
        file
      end

    assert {:ok, run} =
             Runtime.start_run(thread, Keyword.put(base_run_opts, :harness_bin, "/bin/true"))

    wait_until(fn -> not Runtime.run_active?(thread.id) end)
    assert run.id == old.id + 1
    assert File.dir?(run.run_dir)
    assert File.dir?(run.checkout_dir)
    for file <- files, do: assert(File.read!(file) == "preserve")
  end

  test "handles unexpected harness crash cleanly, captures and redacts stderr without crashing RunSupervisor",
       %{
         tmp_root: tmp_root,
         base_run_opts: base_run_opts,
         test_api_key: test_api_key,
         thread: thread
       } do
    sup_pid_before = Process.whereis(FactoryHarnessUi.RunSupervisor)
    crash_bin = Path.join(tmp_root, "crash-harness")

    File.write!(crash_bin, """
    #!/bin/sh
    if [ "$2" = "--help" ]; then exit 1; fi
    echo '{"seq":1,"time":1700000000000,"type":"run_start","run_id":"r-crash","start_commit":"HEAD"}'
    echo "error: checkout has uncommitted changes (key=$OPENROUTER_API_KEY other=sk-or-v1-leaked999999)" >&2
    exit 2
    """)

    File.chmod!(crash_bin, 0o755)

    assert {:ok, run} =
             Runtime.start_run(thread, Keyword.put(base_run_opts, :harness_bin, crash_bin))

    wait_until(fn ->
      not Runtime.run_active?(thread.id) and Threads.get_run!(run.id).status == "error"
    end)

    assert Process.whereis(FactoryHarnessUi.RunSupervisor) == sup_pid_before
    crashed_run = Threads.get_run!(run.id)
    assert crashed_run.status == "error"
    assert crashed_run.error_message =~ "status 2"
    assert crashed_run.error_message =~ "checkout has uncommitted changes"
    assert crashed_run.error_message =~ "[REDACTED]"
    refute crashed_run.error_message =~ test_api_key
    refute crashed_run.error_message =~ "sk-or-v1-leaked999999"

    assert Threads.get_thread!(thread.id).status == "blocked"
    err_msg = Enum.find(Threads.list_messages(thread.id), &(&1.kind == "error"))
    assert err_msg != nil
    assert err_msg.body =~ "checkout has uncommitted changes"
    assert err_msg.body =~ "[REDACTED]"
    assert_secret_absent_from_db!(thread.id, test_api_key)
    assert_secret_absent_from_db!(thread.id, "sk-or-v1-leaked999999")
  end

  test "redacts the launch key from a per-run credential store before buffering diagnostics", %{
    tmp_root: tmp_root,
    base_run_opts: opts,
    thread: thread
  } do
    store = {:local_file, Path.join(tmp_root, "run-credentials.json")}
    secret = "per-run-opaque-token"
    {:ok, :local_file} = Credentials.put_key(:openrouter, secret, credential_store: store)
    bin = Path.join(tmp_root, "diagnostic-harness")

    File.write!(bin, """
    #!/bin/sh
    echo "failed with key=$OPENROUTER_API_KEY" >&2
    read -r command
    exit 2
    """)

    File.chmod!(bin, 0o755)
    opts = Keyword.merge(opts, harness_bin: bin, credential_store: store, supported_flags: :all)
    assert {:ok, run} = Runtime.start_run(thread, opts)
    [{pid, _}] = Registry.lookup(FactoryHarnessUi.RunRegistry, {:run, thread.id})
    wait_until(fn -> :sys.get_state(pid).stderr_lines != [] end)
    state = :sys.get_state(pid)
    assert :ok = Runtime.send_command(thread.id, %{"type" => "get_state"})
    wait_until(fn -> not Runtime.run_active?(thread.id) end)

    refute :erlang.term_to_binary(state) =~ secret
    assert state.stderr_lines == ["failed with key=[REDACTED]"]
    assert Threads.get_run!(run.id).error_message =~ "failed with key=[REDACTED]"
    assert_secret_absent_from_db!(thread.id, secret)
  end

  test "failed or unrecognized help does not enable review flags", %{thread: thread} do
    run = %Run{builder_model: thread.builder, reviewer_model: thread.reviewer}

    for flags <- [RunServer.probe_supported_flags("/usr/bin/false"), "Help unavailable"] do
      args = RunServer.build_harness_args("spec.md", run, supported_flags: flags)
      assert "--provider" in args
      refute "--review-model" in args
      refute "--review-provider" in args
    end
  end

  test "omits --review-model and --review-provider for older harness binaries lacking those flags and posts warning",
       %{
         tmp_root: tmp_root,
         base_run_opts: base_run_opts,
         thread: thread
       } do
    args_log = Path.join(tmp_root, "older_argv.json")
    old_bin = Path.join(tmp_root, "older-factory-harness")

    File.write!(old_bin, """
    #!/usr/bin/env python3
    import json, sys

    if len(sys.argv) >= 3 and sys.argv[1] == "run" and sys.argv[2] == "--help":
        print("Options:\\n  --model <MODEL>\\n  --provider <PROVIDER>\\n  --budget <BUDGET>\\n  --run-dir <RUN_DIR>")
        sys.exit(0)

    if "--review-model" in sys.argv or "--review-provider" in sys.argv:
        sys.stderr.write("error: unexpected argument '--review-model' found\\n")
        sys.exit(2)

    with open(#{inspect(args_log)}, "w") as f:
        json.dump(sys.argv[1:], f)

    print(json.dumps({"seq": 1, "time": 1, "type": "run_start", "run_id": "old-r1", "start_commit": "HEAD"}), flush=True)
    print(json.dumps({"type": "review_start", "number": 1}), flush=True)
    print(json.dumps({"type": "review_end", "number": 1, "verdict": "pass"}), flush=True)
    print(json.dumps({"seq": 4, "time": 4, "type": "run_end", "result": {"outcome": "finished", "cost_usd": 0.02, "total_cost_usd": 0.02}}), flush=True)
    """)

    File.chmod!(old_bin, 0o755)

    assert {:ok, run} =
             Runtime.start_run(thread, Keyword.put(base_run_opts, :harness_bin, old_bin))

    wait_until(fn ->
      not Runtime.run_active?(thread.id) and Threads.get_run!(run.id).status == "finished"
    end)

    recorded_args = args_log |> File.read!() |> Jason.decode!()
    assert "--model" in recorded_args
    assert "--provider" in recorded_args
    refute "--review-model" in recorded_args
    refute "--review-provider" in recorded_args

    messages = Threads.list_messages(thread.id)
    assert Enum.any?(messages, &(&1.metadata["warning"] == "unsupported_review_model"))
    assert Threads.get_run!(run.id).reviewer_model == thread.builder
    start = Enum.find(messages, &(&1.metadata["phase"] == "review_start"))
    verdict = Enum.find(messages, &(&1.metadata["verdict"] == "pass"))
    assert start.metadata["model"] == thread.builder
    assert verdict.author == start.author
  end

  test "passes --review-model and --review-provider for newer harness binaries whose run --help includes them",
       %{
         tmp_root: tmp_root,
         base_run_opts: base_run_opts,
         thread: thread
       } do
    args_log = Path.join(tmp_root, "newer_argv.json")
    new_bin = Path.join(tmp_root, "newer-factory-harness")

    File.write!(new_bin, """
    #!/usr/bin/env python3
    import json, sys

    if len(sys.argv) >= 3 and sys.argv[1] == "run" and sys.argv[2] == "--help":
        print("Options:\\n  --model <MODEL>\\n  --provider <PROVIDER>\\n  --review-model <M>\\n  --review-provider <P>\\n  --budget <BUDGET>\\n  --run-dir <RUN_DIR>")
        sys.exit(0)

    with open(#{inspect(args_log)}, "w") as f:
        json.dump(sys.argv[1:], f)

    print(json.dumps({"seq": 1, "time": 1, "type": "run_start", "run_id": "new-r1", "start_commit": "HEAD"}), flush=True)
    print(json.dumps({"seq": 2, "time": 2, "type": "run_end", "result": {"outcome": "finished", "cost_usd": 0.03, "total_cost_usd": 0.03}}), flush=True)
    """)

    File.chmod!(new_bin, 0o755)

    assert {:ok, run} =
             Runtime.start_run(thread, Keyword.put(base_run_opts, :harness_bin, new_bin))

    wait_until(fn ->
      not Runtime.run_active?(thread.id) and Threads.get_run!(run.id).status == "finished"
    end)

    recorded_args = args_log |> File.read!() |> Jason.decode!()
    assert "--review-model" in recorded_args
    assert "meta/muse-ember-1.1" in recorded_args
    assert "--review-provider" in recorded_args
    assert "meta" in recorded_args

    messages = Threads.list_messages(thread.id)
    refute Enum.any?(messages, &(&1.metadata["warning"] == "unsupported_review_model"))
  end

  test "hard-gates start_run when spec.md is missing, blank, symlinked, or planning is in progress",
       %{
         thread: thread,
         base_run_opts: base_run_opts
       } do
    # Missing spec.md (blurb-only thread)
    :ok = SpecFiles.delete_file(thread, "spec.md")

    assert {:error, {:spec_not_ready, msg}} =
             Runtime.start_run(thread, Keyword.put(base_run_opts, :harness_bin, "/bin/true"))

    assert msg =~ "Write spec"
    assert msg =~ "Fast spec"
    assert Runtime.format_error({:spec_not_ready, msg}) == msg

    {:ok, other} = SpecFiles.write_file(thread, "proposal.md", "# Proposal")

    assert {:error, {:spec_not_ready, _}} =
             Runtime.start_run(
               thread,
               Keyword.merge(base_run_opts, spec_path: other, harness_bin: "/bin/true")
             )

    # Whitespace-only spec.md is NOT ready
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "   \n\t  \n")

    assert {:error, {:spec_not_ready, _}} =
             Runtime.start_run(thread, Keyword.put(base_run_opts, :harness_bin, "/bin/true"))

    # Symlinked spec.md is rejected
    :ok = SpecFiles.delete_file(thread, "spec.md")
    File.ln_s!(Path.join(thread.repo_path, "README.md"), SpecFiles.spec_path(thread))

    assert {:error, {:spec_not_ready, _}} =
             Runtime.start_run(thread, Keyword.put(base_run_opts, :harness_bin, "/bin/true"))

    assert {:error, :invalid_filename} = Runtime.run_planner(thread, "Update this spec")

    # Active planning blocks start_run even when a valid spec.md already exists
    File.rm!(SpecFiles.spec_path(thread))
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Real Spec\n\n- REQ-1: Works.\n")

    test_pid = self()

    slow_planner = fn _ctx ->
      send(test_pid, :planner_running)
      Process.sleep(10_000)
      {"done", 0}
    end

    assert {:ok, _pid} =
             Runtime.run_planner(thread, "Revise spec",
               mode: :revise,
               planner_cmd_fun: slow_planner
             )

    assert_receive :planner_running, 2_000

    assert {:error, {:planning_in_progress, planning_msg}} =
             Runtime.start_run(thread, Keyword.put(base_run_opts, :harness_bin, "/bin/true"))

    assert planning_msg =~ "planning to finish"
    assert Runtime.format_error({:planning_in_progress, planning_msg}) == planning_msg

    assert :ok = Runtime.cancel_planner(thread.id)
    wait_until(fn -> not Runtime.planner_active?(thread.id) end)

    assert {:error, :not_running} = Runtime.send_command(thread.id, %{"type" => "abort"})

    assert {:error, {:unsupported_command, "unknown"}} =
             Runtime.send_command(thread.id, %{"type" => "unknown"})
  end

  test "direct SubQ selections never start an OpenRouter run", %{
    thread: thread,
    base_run_opts: opts
  } do
    direct = "subq/subq-savant-1.5"

    assert {:error, :unsupported_direct_model} =
             Runtime.start_run(%{thread | builder: direct}, opts)

    assert {:error, :unsupported_direct_model} =
             Runtime.start_run(thread, Keyword.put(opts, :reviewer_model, direct))

    assert Threads.get_thread_with_details!(thread.id).runs == []
  end

  test "resume_run resumes a blocked run in-place, forwards --budget/--message, probes --turns, streams events, and clears error",
       %{
         tmp_root: tmp_root,
         repo_dir: repo_dir,
         test_api_key: test_api_key,
         base_run_opts: base_run_opts,
         workspace: workspace,
         thread: thread
       } do
    checkout_dir = Path.join(tmp_root, "resume_checkout")
    run_dir = Path.join(tmp_root, "resume_run_dir")
    File.mkdir_p!(run_dir)

    {_, 0} =
      System.cmd("git", ["clone", "--no-hardlinks", repo_dir, checkout_dir],
        stderr_to_stdout: true
      )

    {start_commit, 0} = System.cmd("git", ["-C", checkout_dir, "rev-parse", "HEAD"])
    start_commit = String.trim(start_commit)

    {:ok, blocked_run} =
      Threads.create_run(thread, %{
        checkout_dir: checkout_dir,
        run_dir: run_dir,
        status: "blocked",
        budget_usd: 3.5,
        cost_usd: 0.20,
        error_message: "reached budget limit",
        result_json: %{
          "outcome" => "blocked",
          "reason" => "reached budget limit",
          "resumable" => true,
          "start_commit" => start_commit
        }
      })

    {:ok, thread} = Threads.update_thread_status(thread, "blocked")

    args_log = Path.join(tmp_root, "resume_argv.json")
    env_log = Path.join(tmp_root, "resume_env.json")
    resume_bin = Path.join(tmp_root, "fake-resume-harness")

    File.write!(resume_bin, """
    #!/usr/bin/env python3
    import json, os, sys

    if len(sys.argv) >= 3 and sys.argv[1] == "resume" and sys.argv[2] == "--help":
        print("Options:\\n  --budget <BUDGET>\\n  --message <MESSAGE>\\n  --turns <TURNS>")
        sys.exit(0)

    with open(#{inspect(args_log)}, "w") as f:
        json.dump(sys.argv[1:], f)
    with open(#{inspect(env_log)}, "w") as f:
        json.dump({"OPENROUTER_API_KEY": os.environ.get("OPENROUTER_API_KEY")}, f)

    with open("resumed.txt", "w") as f:
        f.write("completed after resume\\n")

    print(json.dumps({"seq": 10, "time": 1, "type": "resume", "run_id": "res-1", "restored": True}), flush=True)
    print(json.dumps({"seq": 11, "time": 2, "type": "review_start", "number": 1, "model": "meta/muse-ember-1.1"}), flush=True)
    print(json.dumps({"seq": 12, "time": 3, "type": "review_end", "number": 1, "verdict": "pass", "summary": "Looks great", "findings": []}), flush=True)
    print(json.dumps({"seq": 13, "time": 4, "type": "run_end", "result": {"outcome": "finished", "reviewed": True, "reviews": 1, "cost_usd": 0.15, "total_cost_usd": 0.35, "start_commit": #{inspect(start_commit)}}}), flush=True)
    """)

    File.chmod!(resume_bin, 0o755)

    Threads.subscribe_thread(thread.id)
    Workspaces.subscribe(workspace.id)

    assert {:ok, resumed} =
             Runtime.resume_run(
               thread,
               blocked_run,
               Keyword.merge(base_run_opts,
                 harness_bin: resume_bin,
                 budget_usd: 4.5,
                 message: "Finish the remaining test",
                 turns: 50
               )
             )

    assert resumed.id == blocked_run.id

    wait_until(fn ->
      not Runtime.run_active?(thread.id) and Threads.get_run!(blocked_run.id).status == "finished"
    end)

    finished_run = Threads.get_run!(blocked_run.id)
    assert finished_run.status == "finished"
    assert finished_run.error_message == nil
    assert_in_delta finished_run.cost_usd, 0.35, 0.0001
    assert Threads.get_thread!(thread.id).status == "review"
    refute File.exists?(RunServer.pid_file_path(run_dir))

    recorded_args = args_log |> File.read!() |> Jason.decode!()

    assert recorded_args == [
             "resume",
             run_dir,
             "--budget",
             "4.5",
             "--message",
             "Finish the remaining test",
             "--turns",
             "50"
           ]

    assert Jason.decode!(File.read!(env_log))["OPENROUTER_API_KEY"] == test_api_key
    assert_secret_absent_from_db!(thread.id, test_api_key)

    messages = Threads.list_messages(thread.id)

    assert Enum.any?(
             messages,
             &(&1.kind == "progress" and &1.metadata["phase"] == "resume" and
                 &1.body =~ "Finish the remaining test")
           )

    assert Enum.any?(messages, &(&1.kind == "result" and &1.metadata["files_changed"] == 1))
    assert File.exists?(Path.join(checkout_dir, "resumed.txt"))
  end

  test "a resumed budget stop retains its review verdict, redacts the key and signals availability after exit",
       %{thread: thread, tmp_root: root, repo_dir: repo, base_run_opts: opts, test_api_key: key} do
    checkout = Path.join(root, "checkout")

    {_, 0} =
      System.cmd("git", ["clone", "--no-hardlinks", repo, checkout], stderr_to_stdout: true)

    {:ok, run} =
      Threads.create_run(thread, %{
        status: "blocked",
        checkout_dir: checkout,
        run_dir: root,
        result_json: %{"resumable" => true}
      })

    harness = Path.join(root, "budget-stop")

    File.write!(harness, """
    #!/bin/sh
    echo '{"type":"review_end","verdict":"needs-fix"}'
    printf '{"type":"run_end","result":{"outcome":"budget","reason":"limit %s","reviewed":true,"reviews":1,"resumable":true}}\\n' "$OPENROUTER_API_KEY"
    read -r command
    read -r command
    """)

    File.chmod!(harness, 0o755)

    id = thread.id
    Threads.subscribe_thread(id)

    assert {:ok, _} =
             Runtime.resume_run(
               thread,
               run,
               Keyword.merge(opts,
                 harness_bin: harness,
                 supported_flags: [],
                 message: "retry #{key}"
               )
             )

    assert_receive {:message_created, ^id, %{kind: "result"}}, 2000
    assert Runtime.run_active?(id)
    stopped = Threads.get_run!(run.id)
    assert stopped.status == "blocked"
    assert stopped.result_json["verdict"] == "needs-fix"
    assert stopped.error_message == "limit [REDACTED]"
    assert_secret_absent_from_db!(id, key)

    # Synchronize with the server after it has finished broadcasting the result.
    assert :ok = Runtime.send_command(id, %{type: "get_state"})

    listener =
      Task.async(fn ->
        Threads.subscribe_thread(id)
        assert :ok = Runtime.send_command(id, %{type: "get_state"})
        assert_receive {:thread_updated, ^id}, 2000
        Runtime.run_active?(id)
      end)

    refute Task.await(listener)
  end

  test "build_resume_args omits --turns unless explicitly passed and advertised by resume --help" do
    run = %Run{run_dir: "/tmp/run-1", budget_usd: 5.0}

    # Without --turns in supported flags (e.g. factory-harness with turn-limit removed)
    no_turns_flags = MapSet.new(["--budget", "--message"])

    assert RunServer.build_resume_args(run,
             supported_flags: no_turns_flags,
             message: "Keep going",
             turns: 100
           ) == ["resume", "/tmp/run-1", "--budget", "5.0", "--message", "Keep going"]

    # With --turns advertised and passed
    with_turns_flags = MapSet.new(["--budget", "--message", "--turns"])

    assert RunServer.build_resume_args(run,
             supported_flags: with_turns_flags,
             budget_usd: 8.0,
             turns: 75
           ) == ["resume", "/tmp/run-1", "--budget", "8.0", "--turns", "75"]

    # Blank message omitted
    assert RunServer.build_resume_args(run,
             supported_flags: with_turns_flags,
             message: "   "
           ) == ["resume", "/tmp/run-1", "--budget", "5.0"]
  end

  test "resume_run captures and redacts stderr on crash and validates resumability preconditions",
       %{
         tmp_root: tmp_root,
         repo_dir: repo_dir,
         test_api_key: test_api_key,
         base_run_opts: base_run_opts,
         thread: thread
       } do
    checkout_dir = Path.join(tmp_root, "resume_err_checkout")
    run_dir = Path.join(tmp_root, "resume_err_run_dir")
    File.mkdir_p!(run_dir)

    {_, 0} =
      System.cmd("git", ["clone", "--no-hardlinks", repo_dir, checkout_dir],
        stderr_to_stdout: true
      )

    # Non-resumable finished run
    {:ok, finished_run} =
      Threads.create_run(thread, %{
        checkout_dir: checkout_dir,
        run_dir: run_dir,
        status: "finished"
      })

    assert {:error, :run_not_resumable} =
             Runtime.resume_run(
               thread,
               finished_run,
               Keyword.put(base_run_opts, :harness_bin, "/bin/true")
             )

    # Explicitly non-resumable blocked run (resumable: false)
    {:ok, unresumable_run} =
      Threads.create_run(thread, %{
        checkout_dir: checkout_dir,
        run_dir: run_dir,
        status: "blocked",
        result_json: %{"outcome" => "blocked", "resumable" => false}
      })

    assert {:error, :run_not_resumable} =
             Runtime.resume_run(
               thread,
               unresumable_run,
               Keyword.put(base_run_opts, :harness_bin, "/bin/true")
             )

    # Missing run_dir
    {:ok, missing_dir_run} =
      Threads.create_run(thread, %{
        checkout_dir: checkout_dir,
        run_dir: Path.join(tmp_root, "does_not_exist"),
        status: "blocked"
      })

    assert {:error, :run_dir_not_found} =
             Runtime.resume_run(
               thread,
               missing_dir_run,
               Keyword.put(base_run_opts, :harness_bin, "/bin/true")
             )

    # Missing checkout_dir
    {:ok, missing_co_run} =
      Threads.create_run(thread, %{
        checkout_dir: Path.join(tmp_root, "missing_co"),
        run_dir: run_dir,
        status: "blocked"
      })

    assert {:error, :checkout_not_found} =
             Runtime.resume_run(
               thread,
               missing_co_run,
               Keyword.put(base_run_opts, :harness_bin, "/bin/true")
             )

    # Crash during resume captures & redacts stderr
    {:ok, crash_run} =
      Threads.create_run(thread, %{
        checkout_dir: checkout_dir,
        run_dir: run_dir,
        status: "blocked"
      })

    crash_bin = Path.join(tmp_root, "resume-crash-harness")

    File.write!(crash_bin, """
    #!/bin/sh
    if [ "$2" = "--help" ]; then exit 1; fi
    echo "error: bundle missing for key=$OPENROUTER_API_KEY" >&2
    exit 2
    """)

    File.chmod!(crash_bin, 0o755)

    assert {:ok, _} =
             Runtime.resume_run(
               thread,
               crash_run,
               Keyword.put(base_run_opts, :harness_bin, crash_bin)
             )

    wait_until(fn ->
      not Runtime.run_active?(thread.id) and Threads.get_run!(crash_run.id).status == "error"
    end)

    failed = Threads.get_run!(crash_run.id)
    assert failed.error_message =~ "bundle missing"
    assert failed.error_message =~ "[REDACTED]"
    refute failed.error_message =~ test_api_key
    assert_secret_absent_from_db!(thread.id, test_api_key)
  end

  test "build_harness_args passes --provider and --review-provider for all 4 OpenRouter pinned models and omits for unpinned/SubQ models" do
    pinned_models = [
      {"tencent/hy4.1-flash", "tencent/fp8"},
      {"deepseek/deepseek-v4.1-flash-1214", "pareto-inference/fp8"},
      {"mistralai/mistral-5-nano", "mistral/contributor"},
      {"meta/muse-ember-1.1", "meta"}
    ]

    for {model_id, expected_pin} <- pinned_models do
      assert Models.provider_pin(model_id) == expected_pin

      run = %Run{
        builder_model: model_id,
        reviewer_model: model_id,
        budget_usd: 5.0,
        run_dir: "/tmp/run-dir"
      }

      args = RunServer.build_harness_args("/tmp/spec.md", run)

      selector = Models.find(model_id).pi_selector
      from_pi = %{run | builder_model: selector, reviewer_model: selector}
      assert RunServer.build_harness_args("/tmp/spec.md", from_pi) == args

      assert args == [
               "run",
               "/tmp/spec.md",
               "--model",
               model_id,
               "--provider",
               expected_pin,
               "--review-model",
               model_id,
               "--review-provider",
               expected_pin,
               "--budget",
               "5.0",
               "--run-dir",
               "/tmp/run-dir"
             ]
    end

    # SubQ and custom unpinned models have provider_pin == nil -> omit --provider / --review-provider
    for unpinned_model <- ["subq/subq-savant-1.5", "custom/unpinned-model"] do
      assert Models.provider_pin(unpinned_model) == nil

      run = %Run{
        builder_model: unpinned_model,
        reviewer_model: unpinned_model,
        budget_usd: 2.5,
        run_dir: "/tmp/run-dir"
      }

      args = RunServer.build_harness_args("/tmp/spec.md", run)
      refute "--provider" in args
      refute "--review-provider" in args

      assert args == [
               "run",
               "/tmp/spec.md",
               "--model",
               unpinned_model,
               "--review-model",
               unpinned_model,
               "--budget",
               "2.5",
               "--run-dir",
               "/tmp/run-dir"
             ]
    end

    # Explicit opts[:provider] and opts[:review_provider] override catalog pins (including nil to omit)
    pinned_run = %Run{
      builder_model: "tencent/hy4.1-flash",
      reviewer_model: "meta/muse-ember-1.1",
      budget_usd: 5.0,
      run_dir: "/tmp/run-dir"
    }

    overridden =
      RunServer.build_harness_args("/tmp/spec.md", pinned_run,
        provider: "custom-builder/fp8",
        review_provider: nil
      )

    assert "--provider" in overridden
    assert "custom-builder/fp8" in overridden
    refute "tencent/fp8" in overridden
    refute "--review-provider" in overridden
    refute "meta" in overridden
  end

  test "RunServer stays alive under RunSupervisor when a caller/LiveView exits and handles abort",
       %{
         tmp_root: tmp_root,
         base_run_opts: base_run_opts,
         thread: thread
       } do
    abort_bin = Path.join(tmp_root, "abort-harness")

    File.write!(abort_bin, """
    #!/usr/bin/env python3
    import json, sys

    if "--help" in sys.argv:
        print("Options:\\n  --model <MODEL>\\n  --provider <PROVIDER>\\n  --review-model <M>\\n  --review-provider <P>\\n  --budget <B>\\n  --run-dir <D>")
        sys.exit(0)

    def emit(obj):
        sys.stdout.write(json.dumps(obj) + "\\n")
        sys.stdout.flush()

    # Hold the launch window open until the test inspects the empty directory.
    sys.stdin.readline()
    emit({"seq": 1, "time": 1700000000001, "type": "run_start", "run_id": "r-abort", "start_commit": "HEAD"})

    for raw in sys.stdin:
        line = raw.strip()
        if not line:
            continue
        cmd = json.loads(line)
        if cmd.get("type") == "abort":
            emit({
                "seq": 2, "time": 1700000000002, "type": "run_end",
                "result": {
                    "outcome": "cancelled",
                    "reason": "aborted by user",
                    "cost_usd": 0.05,
                    "total_cost_usd": 0.05
                }
            })
            sys.exit(130)
    """)

    File.chmod!(abort_bin, 0o755)

    # Start the run from a short-lived process (simulating a LiveView that mounts then navigates away)
    parent = self()

    starter =
      spawn(fn ->
        result = Runtime.start_run(thread, Keyword.put(base_run_opts, :harness_bin, abort_bin))
        send(parent, {:started, result})
      end)

    assert_receive {:started, {:ok, run}}, 5_000
    ref = Process.monitor(starter)
    assert_receive {:DOWN, ^ref, :process, ^starter, _}, 2_000

    # RunServer must still be alive under RunSupervisor!
    wait_until(fn -> Threads.get_run!(run.id).status == "working" end)
    assert Runtime.run_active?(thread.id)

    assert File.ls!(run.run_dir) == []
    assert FactoryHarnessUi.Runtime.Reconciler.live_harness_pid?(run)
    assert :ok = Runtime.send_command(thread.id, %{type: "get_state"})

    # harness.pid is written while running with a valid positive OS PID
    pid_file = RunServer.pid_file_path(run.run_dir)
    wait_until(fn -> File.regular?(pid_file) end)
    assert {os_pid, ""} = pid_file |> File.read!() |> String.trim() |> Integer.parse()
    assert os_pid > 0
    wait_until(fn -> not File.exists?(RunServer.launch_pid_path(run.run_dir)) end)

    # Send abort command and verify clean cancelled completion & harness.pid cleanup
    assert :ok = Runtime.send_command(thread.id, %{"type" => "abort"})

    wait_until(fn ->
      not Runtime.run_active?(thread.id) and Threads.get_run!(run.id).status == "cancelled"
    end)

    refute File.exists?(pid_file)

    cancelled_run = Threads.get_run!(run.id)
    assert cancelled_run.status == "cancelled"
    assert_in_delta cancelled_run.cost_usd, 0.05, 0.0001
    assert Threads.get_thread!(thread.id).status == "blocked"
  end

  # --- Helpers ---

  defp init_git_repo!(dir) do
    {_, 0} = System.cmd("git", ["init", "-b", "main", dir], stderr_to_stdout: true)
    {_, 0} = System.cmd("git", ["-C", dir, "config", "user.name", "Test User"])
    {_, 0} = System.cmd("git", ["-C", dir, "config", "user.email", "test@example.com"])
    File.write!(Path.join(dir, "README.md"), "# Demo Repo\nLine 1\n")
    {_, 0} = System.cmd("git", ["-C", dir, "add", "."])
    {_, 0} = System.cmd("git", ["-C", dir, "commit", "-m", "Initial commit"])
  end

  defp write_fake_harness_script!(tmp_root, args_log, stdin_log, env_log) do
    script_path = Path.join(tmp_root, "fake-factory-harness")

    script = """
    #!/usr/bin/env python3
    import json, os, subprocess, sys

    if "--help" in sys.argv:
        print("Options:\\n  --model <MODEL>\\n  --provider <PROVIDER>\\n  --review-model <M>\\n  --review-provider <P>\\n  --budget <B>\\n  --run-dir <D>")
        sys.exit(0)

    args_log = #{inspect(args_log)}
    stdin_log = #{inspect(stdin_log)}
    env_log = #{inspect(env_log)}

    with open(args_log, "w") as f:
        json.dump(sys.argv[1:], f)

    with open(env_log, "w") as f:
        json.dump({"OPENROUTER_API_KEY": os.environ.get("OPENROUTER_API_KEY")}, f)

    def emit(obj):
        sys.stdout.write(json.dumps(obj) + "\\n")
        sys.stdout.flush()

    start_commit = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()

    emit({
        "seq": 1, "time": 1700000000001, "type": "run_start",
        "run_id": "fake-run-1", "start_commit": start_commit,
        "model": "tencent/hy4.1-flash", "review_model": "meta/muse-ember-1.1"
    })
    emit({"seq": 2, "time": 1700000000002, "type": "tool_start", "call_id": "c1", "tool": "write_file"})
    emit({
        "seq": 3, "time": 1700000000003, "type": "message",
        "message": {"role": "toolResult", "content": "RAW_TOOL_RESULT_SECRET_1"}
    })
    emit({"seq": 4, "time": 1700000000004, "type": "tool_start", "call_id": "c2", "tool": "bash"})
    emit({
        "seq": 5, "time": 1700000000005, "type": "message",
        "message": {"role": "toolResult", "content": "RAW_TOOL_RESULT_SECRET_2"}
    })
    emit({
        "seq": 6, "time": 1700000000006, "type": "message",
        "message": {
            "role": "assistant",
            "content": [{"type": "text", "text": "Implemented the initial helper and checking compatibility."}]
        }
    })
    emit({
        "seq": 7, "time": 1700000000007, "type": "decision_request",
        "request_id": "req-42", "call_id": "c3",
        "request": {
            "headline": "Keep legacy greeting?",
            "situation": "An older greeting file exists.",
            "question": "Should we keep it alongside hello.txt?",
            "recommendation": 1,
            "alternatives": [
                {"title": "Keep legacy", "summary": "Preserve backwards compatibility"},
                {"title": "Remove legacy", "summary": "Drop old file"}
            ]
        }
    })
    emit({"seq": 8, "time": 1700000000008, "type": "decision_wait", "request_id": "req-42", "until": 1800000000000})

    # Wait for answer command on stdin (recording any steer/follow_up commands too)
    answered = False
    with open(stdin_log, "w") as logf:
        for raw_line in sys.stdin:
            line = raw_line.strip()
            if not line:
                continue
            logf.write(line + "\\n")
            logf.flush()
            cmd = json.loads(line)
            if cmd.get("type") == "answer" and cmd.get("request_id") == "req-42":
                emit({
                    "seq": 9, "time": 1700000000009, "type": "decision_answer",
                    "request_id": "req-42", "answer": cmd
                })
                answered = True
                break

    if not answered:
        sys.exit(6)

    # Mutate isolated checkout (modify tracked file + add untracked file)
    with open("README.md", "a") as f:
        f.write("Updated by fake harness\\n")
    with open("hello.txt", "w") as f:
        f.write("Hello from isolated run!\\n")

    emit({"seq": 10, "time": 1700000000010, "type": "review_start", "number": 1, "model": "meta/muse-ember-1.1"})
    emit({
        "seq": 11, "time": 1700000000011, "type": "review_end",
        "number": 1, "verdict": "pass", "summary": "Changes match the spec cleanly.",
        "findings": [], "cost_usd": 0.08
    })
    emit({
        "seq": 12, "time": 1700000000012, "type": "run_end",
        "result": {
            "outcome": "finished",
            "reason": "completed",
            "report": "Added hello.txt and updated README.md.",
            "reviewed": True,
            "reviews": 1,
            "review_model": "meta/muse-ember-1.1",
            "findings": [],
            "turns": 4,
            "cost_usd": 0.34,
            "total_cost_usd": 0.42,
            "start_commit": start_commit
        }
    })
    """

    File.write!(script_path, script)
    File.chmod!(script_path, 0o755)
    script_path
  end

  defp assert_secret_absent_from_db!(thread_id, secret) do
    for run <- Threads.list_runs(thread_id) do
      refute inspect(run) =~ secret
    end

    for msg <- Threads.list_messages(thread_id) do
      refute inspect(msg) =~ secret
    end
  end

  test "sends and records reasoning flags when run --help lists them", %{
    tmp_root: tmp_root,
    base_run_opts: base_run_opts,
    thread: thread
  } do
    args_log = Path.join(tmp_root, "reasoning_argv.json")
    bin = Path.join(tmp_root, "reasoning-factory-harness")

    File.write!(bin, """
    #!/usr/bin/env python3
    import json, sys

    if len(sys.argv) >= 3 and sys.argv[1] == "run" and sys.argv[2] == "--help":
        print("Options:\\n  --model <MODEL>\\n  --provider <PROVIDER>\\n  --reasoning <LEVEL>\\n  --review-model <M>\\n  --review-provider <P>\\n  --review-reasoning <LEVEL>\\n  --budget <BUDGET>\\n  --run-dir <RUN_DIR>")
        sys.exit(0)

    with open(#{inspect(args_log)}, "w") as f:
        json.dump(sys.argv[1:], f)

    print(json.dumps({"seq": 1, "time": 1, "type": "run_start", "run_id": "reasoning-r1", "start_commit": "HEAD"}), flush=True)
    print(json.dumps({"seq": 2, "time": 2, "type": "run_end", "result": {"outcome": "finished", "cost_usd": 0.02, "total_cost_usd": 0.02}}), flush=True)
    """)

    File.chmod!(bin, 0o755)

    {:ok, thread} =
      Threads.update_thread(thread, %{builder_reasoning: "high", reviewer_reasoning: "low"})

    assert {:ok, run} =
             Runtime.start_run(thread, Keyword.put(base_run_opts, :harness_bin, bin))

    wait_until(fn ->
      not Runtime.run_active?(thread.id) and Threads.get_run!(run.id).status == "finished"
    end)

    args = args_log |> File.read!() |> Jason.decode!()
    assert reasoning_pair(args, "--reasoning") == "high"
    assert reasoning_pair(args, "--review-reasoning") == "low"

    recorded = Threads.get_run!(run.id)
    assert recorded.builder_reasoning == "high"
    assert recorded.reviewer_reasoning == "low"

    messages = Threads.list_messages(thread.id)
    refute Enum.any?(messages, &(&1.metadata["warning"] == "unsupported_reasoning"))
  end

  for {builder, reviewer, expected} <- [
        {"high", "high", "high"},
        {"none", "high", nil},
        {"high", nil, nil}
      ] do
    test "shared reasoning flag with Builder #{builder} and Reviewer #{inspect(reviewer)}", %{
      tmp_root: tmp_root,
      base_run_opts: opts,
      thread: thread
    } do
      bin = Path.join(tmp_root, "shared-reasoning")
      log = Path.join(tmp_root, "arguments")

      File.write!(bin, """
      #!/bin/sh
      if [ "$2" = "--help" ]; then
        echo '--model <MODEL> --review-model <REVIEW_MODEL> --reasoning <REASONING>'
        exit 0
      fi
      printf '%s\\n' "$@" > "#{log}"
      echo '{"seq":1,"time":1,"type":"run_start","run_id":"shared","start_commit":"HEAD"}'
      echo '{"seq":2,"time":2,"type":"run_end","result":{"outcome":"finished","cost_usd":0.01}}'
      """)

      File.chmod!(bin, 0o755)

      {:ok, thread} =
        Threads.update_thread(thread, %{
          builder_reasoning: unquote(builder),
          reviewer_reasoning: unquote(reviewer)
        })

      assert {:ok, run} = Runtime.start_run(thread, Keyword.put(opts, :harness_bin, bin))

      wait_until(fn ->
        not Runtime.run_active?(thread.id) and Threads.get_run!(run.id).status == "finished"
      end)

      args = File.read!(log) |> String.split("\n", trim: true)
      refute "--review-reasoning" in args
      assert reasoning_pair(args, "--reasoning") == unquote(expected)
      saved = Threads.get_run!(run.id)

      assert {saved.builder_reasoning, saved.reviewer_reasoning} ==
               {unquote(expected), unquote(expected)}

      warnings =
        Enum.filter(
          Threads.list_messages(thread.id),
          &(&1.metadata["warning"] == "unsupported_reasoning")
        )

      assert length(warnings) == unquote(if expected, do: 0, else: 1)
    end
  end

  test "omits unlisted reasoning flags, records nil and posts one warning naming dropped roles",
       %{
         tmp_root: tmp_root,
         base_run_opts: base_run_opts,
         thread: thread
       } do
    args_log = Path.join(tmp_root, "old_reasoning_argv.json")
    bin = Path.join(tmp_root, "old-reasoning-factory-harness")

    File.write!(bin, """
    #!/usr/bin/env python3
    import json, sys

    if len(sys.argv) >= 3 and sys.argv[1] == "run" and sys.argv[2] == "--help":
        print("Options:\\n  --model <MODEL>\\n  --provider <PROVIDER>\\n  --review-model <M>\\n  --review-provider <P>\\n  --budget <BUDGET>\\n  --run-dir <RUN_DIR>")
        sys.exit(0)

    if "--reasoning" in sys.argv or "--review-reasoning" in sys.argv:
        sys.stderr.write("error: unexpected reasoning flag\\n")
        sys.exit(2)

    with open(#{inspect(args_log)}, "w") as f:
        json.dump(sys.argv[1:], f)

    print(json.dumps({"seq": 1, "time": 1, "type": "run_start", "run_id": "old-reasoning-r1", "start_commit": "HEAD"}), flush=True)
    print(json.dumps({"seq": 2, "time": 2, "type": "run_end", "result": {"outcome": "finished", "cost_usd": 0.02, "total_cost_usd": 0.02}}), flush=True)
    """)

    File.chmod!(bin, 0o755)

    {:ok, thread} =
      Threads.update_thread(thread, %{builder_reasoning: "high", reviewer_reasoning: "low"})

    assert {:ok, run} =
             Runtime.start_run(thread, Keyword.put(base_run_opts, :harness_bin, bin))

    wait_until(fn ->
      not Runtime.run_active?(thread.id) and Threads.get_run!(run.id).status == "finished"
    end)

    args = args_log |> File.read!() |> Jason.decode!()
    refute "--reasoning" in args
    refute "--review-reasoning" in args

    recorded = Threads.get_run!(run.id)
    assert recorded.builder_reasoning == nil
    assert recorded.reviewer_reasoning == nil

    warnings =
      Threads.list_messages(thread.id)
      |> Enum.filter(&(&1.metadata["warning"] == "unsupported_reasoning"))

    assert [warning] = warnings
    assert warning.role == "system"
    assert warning.author == "Harness"
    assert warning.kind == "progress"
    assert warning.body =~ "Builder"
    assert warning.body =~ "Reviewer"
    assert warning.metadata["run_id"] == run.id

    assert warning.metadata["requested_reasoning"] == %{
             "builder" => "high",
             "reviewer" => "low"
           }
  end

  test "a stored level on an unknown-support model is still sent", %{
    tmp_root: tmp_root,
    base_run_opts: base_run_opts,
    thread: thread
  } do
    args_log = Path.join(tmp_root, "unknown_argv.json")
    bin = Path.join(tmp_root, "unknown-reasoning-factory-harness")

    File.write!(bin, """
    #!/usr/bin/env python3
    import json, sys

    if len(sys.argv) >= 3 and sys.argv[1] == "run" and sys.argv[2] == "--help":
        print("Options:\\n  --model <MODEL>\\n  --provider <PROVIDER>\\n  --reasoning <LEVEL>\\n  --review-model <M>\\n  --review-provider <P>\\n  --review-reasoning <LEVEL>\\n  --budget <BUDGET>\\n  --run-dir <RUN_DIR>")
        sys.exit(0)

    with open(#{inspect(args_log)}, "w") as f:
        json.dump(sys.argv[1:], f)

    print(json.dumps({"seq": 1, "time": 1, "type": "run_start", "run_id": "unknown-r1", "start_commit": "HEAD"}), flush=True)
    print(json.dumps({"seq": 2, "time": 2, "type": "run_end", "result": {"outcome": "finished", "cost_usd": 0.02, "total_cost_usd": 0.02}}), flush=True)
    """)

    File.chmod!(bin, 0o755)

    thread =
      FactoryHarnessUi.Repo.update!(
        Ecto.Changeset.change(thread, builder: "acme/model", builder_reasoning: "high")
      )

    assert {:ok, run} =
             Runtime.start_run(thread, Keyword.put(base_run_opts, :harness_bin, bin))

    wait_until(fn ->
      not Runtime.run_active?(thread.id) and Threads.get_run!(run.id).status == "finished"
    end)

    args = args_log |> File.read!() |> Jason.decode!()
    assert reasoning_pair(args, "--reasoning") == "high"
    assert Threads.get_run!(run.id).builder_reasoning == "high"
  end

  describe "apply_step_event/3" do
    test "inserts, repeats, retries and resumes step entries" do
      now = ~U[2026-01-01 10:00:00.000Z]

      event = %{
        "type" => "step",
        "step" => 3,
        "name" => "Wire reasoning",
        "status" => "running",
        "attempt" => 1,
        "time" => 1_700_000_000_000
      }

      steps = RunServer.apply_step_event(nil, event, now)

      assert [entry] = steps

      assert entry == %{
               "step" => 3,
               "name" => "Wire reasoning",
               "status" => "running",
               "attempt" => 1,
               "subagent" => nil,
               "reason" => nil,
               "started_at" => "2023-11-14T22:13:20.000Z",
               "finished_at" => nil
             }

      assert RunServer.apply_step_event(steps, event, now) == steps

      blocked = %{
        "type" => "step",
        "step" => 3,
        "status" => "blocked",
        "reason" => "Tests fail",
        "attempt" => 1,
        "time" => 1_700_000_030_000
      }

      blocked_steps = RunServer.apply_step_event(steps, blocked, now)
      assert [%{"status" => "blocked", "reason" => "Tests fail"}] = blocked_steps

      resumed = %{
        "type" => "step",
        "step" => 3,
        "status" => "running",
        "attempt" => 1,
        "time" => 1_700_000_060_000
      }

      assert [entry] = RunServer.apply_step_event(blocked_steps, resumed, now)
      assert entry["status"] == "running"
      assert entry["started_at"] == "2023-11-14T22:14:20.000Z"
      assert entry["finished_at"] == nil
      assert entry["reason"] == nil
    end

    test "ignores lower attempts, malformed input and unknown statuses; steps_applied closes running" do
      now = ~U[2026-01-01 10:00:00.000Z]

      step = %{
        "type" => "step",
        "step" => 1,
        "name" => "One",
        "status" => "running",
        "attempt" => 2,
        "time" => 1_700_000_000_000
      }

      steps = RunServer.apply_step_event(nil, step, now)
      lower = Map.merge(step, %{"attempt" => 1, "status" => "done"})
      assert RunServer.apply_step_event(steps, lower, now) == steps

      assert RunServer.apply_step_event(
               steps,
               %{"type" => "step", "step" => -1, "status" => "running"},
               now
             ) == steps

      assert RunServer.apply_step_event(
               steps,
               %{"type" => "step", "step" => 2, "status" => "bogus"},
               now
             ) == steps

      assert RunServer.apply_step_event(nil, %{"type" => "steps_applied"}, now) == nil

      [entry] =
        RunServer.apply_step_event(
          steps,
          %{"type" => "steps_applied", "time" => 1_700_000_005_000},
          now
        )

      assert entry["status"] == "done"
      assert entry["finished_at"] == "2023-11-14T22:13:25.000Z"
    end
  end

  test "a failed checkout keeps one redacted launch instruction", %{
    thread: thread,
    tmp_root: root,
    base_run_opts: opts,
    test_api_key: key
  } do
    invalid = Path.join(root, "not-a-repository")
    File.mkdir!(invalid)
    opts = Keyword.merge(opts, harness_bin: "/bin/true", prompt: "Keep #{key} private")
    assert {:ok, run} = Runtime.start_run(%{thread | repo_path: invalid}, opts)

    wait_until(fn ->
      not Runtime.run_active?(thread.id) and Threads.get_run!(run.id).status == "error"
    end)

    assert [instruction] = Enum.filter(Threads.list_messages(thread.id), &(&1.role == "user"))
    assert instruction.body == "Keep [REDACTED] private"
    assert instruction.metadata["run_id"] == run.id
    assert instruction.metadata["delivery_state"] == "failed"
    assert_secret_absent_from_db!(thread.id, key)
  end

  @tag :profile_image
  test "send_builder_message delivers steer/follow_up, redacts the key and stores delivery state",
       %{
         tmp_root: tmp_root,
         base_run_opts: base_run_opts,
         thread: thread,
         test_api_key: test_api_key
       } do
    args_log = Path.join(tmp_root, "builder_args.json")
    stdin_log = Path.join(tmp_root, "builder_stdin.jsonl")
    env_log = Path.join(tmp_root, "builder_env.json")
    bin = write_fake_harness_script!(tmp_root, args_log, stdin_log, env_log)

    opts =
      Keyword.merge(base_run_opts,
        harness_bin: bin,
        prompt: "Start #{test_api_key}",
        author: "@ryan",
        author_profile_id: "33333333-3333-4333-8333-333333333333"
      )

    assert {:ok, run} = Runtime.start_run(thread, opts)
    wait_until(fn -> Threads.get_run!(run.id).status == "waiting_decision" end)

    assert {:error, :empty_message} =
             Runtime.send_builder_message(thread.id, run.id, "steer", "   ")

    assert {:error, {:unsupported_command, "bogus"}} =
             Runtime.send_builder_message(thread.id, run.id, "bogus", "Hello")

    assert {:error, :not_running} =
             Runtime.send_builder_message(thread.id, run.id + 999, "steer", "Hello")

    {:ok, starting_run} = Threads.update_run(Threads.get_run!(run.id), %{status: "starting"})

    assert {:error, :run_starting} =
             Runtime.send_builder_message(thread.id, run.id, "steer", "Too early")

    {:ok, _restored_run} =
      Threads.update_run(starting_run, %{status: "waiting_decision"})

    Process.sleep(50)
    refute File.exists?(stdin_log) and File.read!(stdin_log) =~ "Too early"

    initial = Enum.find(Threads.list_messages(thread.id), &(&1.body =~ "Start"))
    assert initial.author_profile_id == "33333333-3333-4333-8333-333333333333"

    assert {:ok, steer} =
             Runtime.send_builder_message(
               thread.id,
               run.id,
               "steer",
               "  Keep #{test_api_key} JSON  ",
               author: "@ryan",
               author_profile_id: "44444444-4444-4444-8444-444444444444"
             )

    assert steer.author_profile_id == "44444444-4444-4444-8444-444444444444"

    assert steer.body == "Keep [REDACTED] JSON"
    assert steer.author == "@ryan"

    assert steer.metadata == %{
             "run_id" => run.id,
             "delivery_mode" => "steer",
             "target" => "builder",
             "delivery_state" => "delivered"
           }

    assert {:ok, follow_up} =
             Runtime.send_builder_message(thread.id, run.id, "follow_up", "Later")

    assert follow_up.metadata["delivery_state"] == "queued"

    wait_until(fn ->
      File.exists?(stdin_log) and File.read!(stdin_log) =~ "Keep [REDACTED] JSON"
    end)

    assert :ok =
             Runtime.send_command(thread.id, %{
               "type" => "answer",
               "request_id" => "req-42",
               "choice" => 1,
               "text" => "ok",
               "by" => "Ryan"
             })

    wait_until(fn ->
      not Runtime.run_active?(thread.id) and Threads.get_run!(run.id).status == "finished"
    end)

    assert {:error, :not_running} =
             Runtime.send_builder_message(thread.id, run.id, "steer", "After end")

    assert Threads.get_run!(run.id).steps_json == nil

    lines =
      stdin_log |> File.read!() |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)

    assert [initial] =
             Enum.filter(Threads.list_messages(thread.id), &(&1.body == "Start [REDACTED]"))

    assert initial.role == "user" and initial.author == "@ryan"
    assert initial.metadata["run_id"] == run.id
    assert initial.metadata["delivery_state"] == "delivered"
    assert Enum.count(lines, &(&1["message"] == "Start [REDACTED]")) == 1
    assert Enum.any?(lines, &(&1 == %{"type" => "steer", "message" => "Keep [REDACTED] JSON"}))
    assert Enum.any?(lines, &(&1 == %{"type" => "follow_up", "message" => "Later"}))
    refute File.read!(stdin_log) =~ "Too early"
    refute File.read!(stdin_log) =~ test_api_key
    assert_secret_absent_from_db!(thread.id, test_api_key)
  end

  test "rejects builder messages for starting runs and persists/broadcasts step events", %{
    tmp_root: tmp_root,
    base_run_opts: base_run_opts,
    thread: thread
  } do
    {:ok, starting} =
      Threads.create_run(thread, %{
        repo_path: thread.repo_path,
        builder_model: thread.builder,
        reviewer_model: thread.reviewer,
        status: "starting"
      })

    assert {:error, :run_starting} =
             Runtime.send_builder_message(thread.id, starting.id, "steer", "Too early")

    assert Threads.list_messages(thread.id) == []

    script = Path.join(tmp_root, "step-harness")

    File.write!(script, """
    #!/usr/bin/env python3
    import json, subprocess, sys

    if "--help" in sys.argv:
        print("Options:\\n  --model <M>\\n  --provider <P>\\n  --review-model <M>\\n  --review-provider <P>\\n  --budget <B>\\n  --run-dir <D>")
        sys.exit(0)

    commit = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()

    def emit(obj):
        sys.stdout.write(json.dumps(obj) + "\\n")
        sys.stdout.flush()

    emit({"seq": 1, "time": 1700000001000, "type": "run_start", "run_id": "step-r1", "start_commit": commit})
    emit({"seq": 2, "time": 1700000002000, "type": "step", "step": 1, "name": "Wire", "status": "running", "attempt": 1})
    emit({"seq": 3, "time": 1700000003000, "type": "steps_applied"})
    emit({"seq": 4, "time": 1700000004000, "type": "run_end", "result": {"outcome": "finished", "cost_usd": 0.02, "total_cost_usd": 0.02}})
    """)

    File.chmod!(script, 0o755)
    thread_id = thread.id
    Threads.subscribe_thread(thread_id)

    assert {:ok, run} =
             Runtime.start_run(
               thread,
               Keyword.merge(base_run_opts, harness_bin: script, prompt: "Go")
             )

    assert_receive {:run_updated, ^thread_id, %{steps_json: [%{"step" => 1}]}}, 2_000

    wait_until(fn ->
      not Runtime.run_active?(thread_id) and Threads.get_run!(run.id).status == "finished"
    end)

    assert [%{"step" => 1, "name" => "Wire", "status" => "done"}] =
             Threads.get_run!(run.id).steps_json
  end

  describe "run_stream progress folding" do
    @tag :run_stream
    test "folds declarations, starts and results into one detailed progress message", %{
      thread: thread
    } do
      {:ok, run} = Threads.create_run(thread, %{status: "working", last_event_seq: 0})
      run = FactoryHarnessUi.Repo.preload(run, :thread)

      events = [
        %{
          "seq" => 1,
          "type" => "message",
          "message" => %{
            "role" => "assistant",
            "content" => [
              %{"type" => "toolCall", "name" => "read"},
              %{"type" => "toolCall", "name" => "read"}
            ]
          }
        },
        %{
          "seq" => 2,
          "type" => "tool_start",
          "call_id" => "A",
          "tool" => "read",
          "input" => %{"path" => "/secret/input"}
        },
        %{
          "seq" => 3,
          "type" => "message",
          "message" => %{
            "role" => "toolResult",
            "toolCallId" => "A",
            "toolName" => "read",
            "isError" => false,
            "content" => "raw secret result"
          }
        },
        %{"seq" => 4, "type" => "tool_start", "call_id" => "B", "tool" => "read"},
        %{
          "seq" => 5,
          "type" => "message",
          "message" => %{
            "role" => "toolResult",
            "toolCallId" => "B",
            "toolName" => "read",
            "isError" => false,
            "details" => %{"exitCode" => 0}
          }
        }
      ]

      RunServer.replay_before_completion(run, events)

      progress = Threads.list_messages(thread.id) |> Enum.filter(&(&1.kind == "progress"))
      assert [message] = progress
      assert message.body == "Ran 2 tool steps, 2 completed (read, read)"

      assert message.metadata == %{
               "run_id" => run.id,
               "tool_count" => 2,
               "completed_count" => 2,
               "recent_tools" => ["read", "read"],
               "tool_steps" => [
                 %{"name" => "read", "state" => "ok"},
                 %{"name" => "read", "state" => "ok"}
               ]
             }

      refute inspect(message) =~ "/secret/input"
      refute inspect(message) =~ "raw secret result"
    end

    @tag :run_stream
    test "settles by call id, keeps error precedence and degrades on ID-less observations", %{
      thread: thread
    } do
      {:ok, run} = Threads.create_run(thread, %{status: "working", last_event_seq: 0})
      run = FactoryHarnessUi.Repo.preload(run, :thread)

      events = [
        %{"seq" => 1, "type" => "tool_start", "call_id" => "A", "tool" => "read"},
        %{"seq" => 2, "type" => "tool_start", "call_id" => "B", "tool" => "grep"},
        %{
          "seq" => 3,
          "type" => "message",
          "message" => %{
            "role" => "toolResult",
            "toolCallId" => "B",
            "toolName" => "grep",
            "isError" => false
          }
        },
        %{
          "seq" => 4,
          "type" => "message",
          "message" => %{
            "role" => "toolResult",
            "toolCallId" => "A",
            "toolName" => "read",
            "isError" => false,
            "details" => %{"exitCode" => 1}
          }
        },
        %{
          "seq" => 5,
          "type" => "message",
          "message" => %{
            "role" => "toolResult",
            "toolCallId" => "A",
            "toolName" => "read",
            "details" => %{"exitCode" => 0}
          }
        }
      ]

      RunServer.replay_before_completion(run, events)
      [message] = Threads.list_messages(thread.id) |> Enum.filter(&(&1.kind == "progress"))

      assert message.body == "Ran 2 tool steps, 2 completed (read, grep)"

      assert message.metadata["tool_steps"] == [
               %{"name" => "read", "state" => "error"},
               %{"name" => "grep", "state" => "ok"}
             ]

      {:ok, degraded} = Threads.create_run(thread, %{status: "working", last_event_seq: 0})
      degraded = FactoryHarnessUi.Repo.preload(degraded, :thread)

      degraded_events = [
        %{"seq" => 1, "type" => "tool_start", "call_id" => "c1", "tool" => "write_file"},
        %{
          "seq" => 2,
          "type" => "message",
          "message" => %{"role" => "toolResult", "toolName" => "write_file", "isError" => false}
        },
        %{"seq" => 3, "type" => "tool_start", "call_id" => "c2", "tool" => "bash"},
        %{
          "seq" => 4,
          "type" => "message",
          "message" => %{"role" => "toolResult", "toolName" => "bash", "isError" => false}
        }
      ]

      RunServer.replay_before_completion(degraded, degraded_events)

      second =
        Threads.list_messages(thread.id)
        |> Enum.filter(&(&1.kind == "progress" and &1.metadata["run_id"] == degraded.id))
        |> List.first()

      assert second.body == "Ran 2 tool steps, 2 completed (write_file, bash)"
      refute Map.has_key?(second.metadata, "tool_steps")
    end

    @tag :run_stream
    test "recovery starts a fresh segment for unseen events only and is idempotent", %{
      thread: thread
    } do
      {:ok, run} = Threads.create_run(thread, %{status: "working", last_event_seq: 7})
      run = FactoryHarnessUi.Repo.preload(run, :thread)

      pair = [
        %{"seq" => 8, "type" => "tool_start", "call_id" => "A", "tool" => "read"},
        %{
          "seq" => 9,
          "type" => "message",
          "message" => %{
            "role" => "toolResult",
            "toolCallId" => "A",
            "toolName" => "read",
            "isError" => false
          }
        }
      ]

      RunServer.replay_before_completion(run, pair)
      [first] = Threads.list_messages(thread.id) |> Enum.filter(&(&1.kind == "progress"))
      assert first.body == "Ran 1 tool step, 1 completed (read)"

      split_run = %{run | last_event_seq: 8}
      RunServer.replay_before_completion(split_run, [List.last(pair)])

      rows = Threads.list_messages(thread.id) |> Enum.filter(&(&1.kind == "progress"))
      assert length(rows) == 2
      assert Enum.at(rows, 1).body == "Ran 1 tool step, 1 completed (read)"
      assert Enum.at(rows, 1).metadata["tool_steps"] == [%{"name" => "read", "state" => "ok"}]

      RunServer.replay_before_completion(%{run | last_event_seq: 9}, [])

      assert length(Threads.list_messages(thread.id) |> Enum.filter(&(&1.kind == "progress"))) ==
               2
    end
  end

  @tag :run_stream
  test "enqueue_follow_up holds messages in RunServer state, supports cancel before delivery, and promotes via steer on interrupt",
       %{
         tmp_root: tmp_root,
         base_run_opts: base_run_opts,
         thread: thread,
         test_api_key: test_api_key
       } do
    args_log = Path.join(tmp_root, "queued_args.json")
    stdin_log = Path.join(tmp_root, "queued_stdin.jsonl")
    env_log = Path.join(tmp_root, "queued_env.json")
    bin = write_fake_harness_script!(tmp_root, args_log, stdin_log, env_log)

    Threads.subscribe_thread(thread.id)

    opts =
      Keyword.merge(base_run_opts,
        harness_bin: bin,
        author: "@ryan"
      )

    assert {:ok, run} = Runtime.start_run(thread, opts)
    wait_until(fn -> Threads.get_run!(run.id).status == "waiting_decision" end)

    # Reject empty queued follow-up
    assert {:error, :empty_message} = Runtime.enqueue_follow_up(thread.id, run.id, "   ")

    # 1) Enqueue first follow-up -> held in state, NOT written to stdin yet -> Cancel removes it
    assert {:ok, cancelled_item} =
             Runtime.enqueue_follow_up(
               thread.id,
               run.id,
               "Do not send this cancelled note",
               author: "@ryan"
             )

    tid = thread.id
    rid = run.id
    assert_receive {:queued_follow_ups_updated, ^tid, ^rid, [received_item]}, 1000
    assert received_item.id == cancelled_item.id
    assert received_item.body == "Do not send this cancelled note"
    assert [%{body: "Do not send this cancelled note"}] = Runtime.queued_follow_ups(tid, rid)

    Process.sleep(50)
    refute File.exists?(stdin_log) and File.read!(stdin_log) =~ "Do not send this cancelled note"

    assert :ok = Runtime.cancel_queued_follow_up(tid, rid, cancelled_item.id)
    assert_receive {:queued_follow_ups_updated, ^tid, ^rid, []}, 1000
    assert [] = Runtime.queued_follow_ups(tid, rid)
    assert {:error, :not_found} = Runtime.cancel_queued_follow_up(tid, rid, cancelled_item.id)

    # 2) Enqueue second follow-up with secret -> Send now (interrupt) promotes via steer & clears queue
    queued_profile = Ecto.UUID.generate()

    assert {:ok, interrupt_item} =
             Runtime.enqueue_follow_up(
               tid,
               rid,
               "Check #{test_api_key} fallback immediately",
               author: "@ryan",
               author_profile_id: queued_profile
             )

    assert interrupt_item.body == "Check [REDACTED] fallback immediately"
    assert_receive {:queued_follow_ups_updated, ^tid, ^rid, [_]}, 1000

    assert {:ok, steered_msg} =
             Runtime.promote_queued_follow_up(tid, rid, interrupt_item.id,
               author: "Promoter",
               author_profile_id: Ecto.UUID.generate()
             )

    assert steered_msg.author == "@ryan"
    assert steered_msg.author_profile_id == queued_profile

    assert steered_msg.body == "Check [REDACTED] fallback immediately"
    assert steered_msg.metadata["delivery_mode"] == "steer"
    assert steered_msg.metadata["delivery_state"] == "delivered"
    assert_receive {:queued_follow_ups_updated, ^tid, ^rid, []}, 1000
    assert [] = Runtime.queued_follow_ups(tid, rid)

    wait_until(fn ->
      File.exists?(stdin_log) and
        File.read!(stdin_log) =~ "Check [REDACTED] fallback immediately"
    end)

    # 3) Answer decision to finish run cleanly and assert cancelled message was NEVER sent
    assert :ok =
             Runtime.send_command(tid, %{
               "type" => "answer",
               "request_id" => "req-42",
               "choice" => 1,
               "text" => "ok",
               "by" => "Ryan"
             })

    wait_until(fn ->
      not Runtime.run_active?(tid) and Threads.get_run!(rid).status == "finished"
    end)

    lines =
      stdin_log |> File.read!() |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)

    assert Enum.any?(
             lines,
             &(&1 == %{"type" => "steer", "message" => "Check [REDACTED] fallback immediately"})
           )

    refute Enum.any?(lines, &(&1["message"] == "Do not send this cancelled note"))
    assert_secret_absent_from_db!(tid, test_api_key)
  end

  defp reasoning_pair(args, flag) do
    case Enum.find_index(args, &(&1 == flag)) do
      nil -> nil
      idx -> Enum.at(args, idx + 1)
    end
  end

  defp wait_until(fun, attempts \\ 120)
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
