defmodule FactoryHarnessUi.Runtime.PlannerRunnerTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{Runtime, SpecFiles, Threads, Workspaces}
  alias FactoryHarnessUi.Runtime.PlannerRunner

  setup do
    tmp_root =
      Path.join(System.tmp_dir!(), "fh_ui_planner_test_#{System.unique_integer([:positive])}")

    state_dir = Path.join(tmp_root, "state")
    repo_dir = Path.join(tmp_root, "repo")
    File.mkdir_p!(state_dir)
    File.mkdir_p!(repo_dir)

    prev_state_dir = Application.get_env(:factory_harness_ui, :state_dir)
    prev_planner_fun = Application.get_env(:factory_harness_ui, :planner_cmd_fun)
    Application.put_env(:factory_harness_ui, :state_dir, state_dir)

    on_exit(fn ->
      if prev_state_dir do
        Application.put_env(:factory_harness_ui, :state_dir, prev_state_dir)
      else
        Application.delete_env(:factory_harness_ui, :state_dir)
      end

      if prev_planner_fun do
        Application.put_env(:factory_harness_ui, :planner_cmd_fun, prev_planner_fun)
      else
        Application.delete_env(:factory_harness_ui, :planner_cmd_fun)
      end

      File.rm_rf!(tmp_root)
    end)

    {:ok, workspace} = Workspaces.create_workspace(%{name: "Demo", repo_paths: [repo_dir]})

    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Add health endpoint",
        repo_path: repo_dir,
        planner: "claude"
      })

    %{workspace: workspace, thread: thread, repo_dir: repo_dir}
  end

  test "runs full 3-step Write spec lifecycle in order, updates progress card step-by-step, writes all artifacts, and posts spec_card",
       %{
         workspace: workspace,
         thread: thread,
         repo_dir: repo_dir
       } do
    test_pid = self()
    Threads.subscribe_thread(thread.id)
    Workspaces.subscribe(workspace.id)

    Application.put_env(:factory_harness_ui, :planner_cmd_fun, fn cli, args, opts ->
      step = Keyword.fetch!(opts, :step)
      mode = Keyword.fetch!(opts, :mode)
      spec_dir = Keyword.fetch!(opts, :spec_dir)
      full_prompt = Keyword.fetch!(opts, :full_prompt)

      send(test_pid, {:step_invoked, mode, step.id, cli, args, full_prompt})

      case step.id do
        "scout_propose" ->
          File.write!(Path.join(spec_dir, "proposal.md"), "# Proposal\n\nAdd GET /healthz.\n")
          {"Scouted repo and wrote proposal.md.", 0}

        "critic" ->
          assert full_prompt =~ "# Proposal"
          File.write!(Path.join(spec_dir, "critique.md"), "# Critique\n\nSettle 503 case.\n")
          {"Reviewed proposal and wrote critique.md.", 0}

        "write_spec" ->
          assert full_prompt =~ "# Proposal"
          assert full_prompt =~ "# Critique"

          File.write!(
            Path.join(spec_dir, "spec.md"),
            """
            # Add Health Endpoint

            ## Requirements
            - REQ-1: Respond 200 OK at GET /healthz with JSON status.
            """
          )

          {"Wrote final spec.md with REQ-1.", 0}
      end
    end)

    # Default mode when spec.md does not exist yet is :full (3 steps)
    assert {:ok, pid} = Runtime.run_planner(thread, "Draft a spec for GET /healthz")
    assert is_pid(pid)

    assert_receive {:step_invoked, :full, "scout_propose", "claude", args1, prompt1}, 2_000
    assert "--add-dir" in args1
    assert thread.spec_dir in args1
    assert prompt1 =~ repo_dir
    assert prompt1 =~ thread.spec_dir
    assert prompt1 =~ "Draft a spec for GET /healthz"

    assert_receive {:step_invoked, :full, "critic", "claude", _args2, _prompt2}, 2_000
    assert_receive {:step_invoked, :full, "write_spec", "claude", _args3, _prompt3}, 2_000

    thread_id = thread.id
    workspace_id = workspace.id
    assert_receive {:planner_status, ^thread_id, :running}, 2_000
    assert_receive {:planner_status, ^thread_id, :completed}, 2_000
    assert_receive {:message_updated, ^thread_id, _}, 2_000
    assert_receive {:thread_updated, ^thread_id}, 2_000
    assert_receive {:workspace_updated, ^workspace_id}, 2_000

    wait_until(fn -> not Runtime.planner_active?(thread.id) end)

    updated = Threads.get_thread!(thread.id)
    assert updated.status == "draft"
    assert SpecFiles.file_exists?(updated, "proposal.md")
    assert SpecFiles.file_exists?(updated, "critique.md")
    assert SpecFiles.spec_ready?(updated)

    messages = Threads.list_messages(thread.id)
    assert [progress_msg, chat_msg, card_msg] = messages

    assert progress_msg.role == "planner"
    assert progress_msg.kind == "progress"
    assert progress_msg.metadata["kind"] == "spec_lifecycle"
    assert progress_msg.metadata["mode"] == "full"
    assert progress_msg.metadata["state"] == "completed"
    assert is_binary(progress_msg.metadata["started_at"])
    assert is_binary(progress_msg.metadata["finished_at"])

    steps = progress_msg.metadata["steps"]
    assert Enum.map(steps, & &1["id"]) == ["scout_propose", "critic", "write_spec"]
    assert Enum.all?(steps, &(&1["status"] == "completed"))
    assert Enum.all?(steps, &(&1["file_written"] == true))
    assert Enum.all?(steps, &(is_integer(&1["duration_ms"]) and &1["duration_ms"] >= 0))

    assert chat_msg.role == "planner"
    assert chat_msg.author == "Claude"
    assert chat_msg.kind == "chat"
    assert chat_msg.body =~ "Wrote final spec.md"

    assert card_msg.role == "planner"
    assert card_msg.kind == "spec_card"
    assert card_msg.metadata["filename"] == "spec.md"
    assert card_msg.metadata["action"] == "created"
    assert card_msg.metadata["mode"] == "full"
    assert card_msg.metadata["title"] == "Add Health Endpoint"
    assert card_msg.metadata["files"] == ["spec.md", "proposal.md", "critique.md"]
  end

  test "runs 1-step Fast spec lifecycle writing only spec.md without proposal.md or critique.md",
       %{thread: thread} do
    test_pid = self()
    Threads.subscribe_thread(thread.id)

    fast_fun = fn ctx ->
      send(test_pid, {:fast_step, ctx.mode, ctx.step.id})
      File.write!(Path.join(ctx.spec_dir, "spec.md"), "# Quick Fix\n\n- REQ-1: Fix typo.\n")
      {"Wrote compact spec.md.", 0}
    end

    assert {:ok, _pid} =
             Runtime.run_planner(thread, "Fix typo in footer",
               mode: :fast,
               planner_cmd_fun: fast_fun
             )

    assert_receive {:fast_step, :fast, "fast_spec"}, 2_000
    thread_id = thread.id
    assert_receive {:planner_status, ^thread_id, :completed}, 2_000
    wait_until(fn -> not Runtime.planner_active?(thread.id) end)

    assert SpecFiles.spec_ready?(thread)
    refute SpecFiles.file_exists?(thread, "proposal.md")
    refute SpecFiles.file_exists?(thread, "critique.md")

    [progress_msg, _chat_msg, card_msg] = Threads.list_messages(thread.id)
    assert progress_msg.metadata["mode"] == "fast"
    assert progress_msg.metadata["state"] == "completed"

    assert [%{"id" => "fast_spec", "status" => "completed", "file_written" => true}] =
             progress_msg.metadata["steps"]

    assert card_msg.kind == "spec_card"
    assert card_msg.metadata["mode"] == "fast"
    assert card_msg.metadata["title"] == "Quick Fix"
  end

  test "defaults to :revise when spec.md is ready and skips spec_card when unchanged", %{
    thread: thread
  } do
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Initial Spec\n\nV1\n")
    {:ok, _} = SpecFiles.write_file(thread, "notes.md", "Extra context\n")
    Threads.subscribe_thread(thread.id)

    # Turn 1: updates spec.md
    update_fun = fn ctx ->
      assert ctx.mode == :revise
      assert ctx.step.id == "revise_spec"
      assert ctx.full_prompt =~ "notes.md"
      assert ctx.full_prompt =~ "# Initial Spec"
      File.write!(Path.join(ctx.spec_dir, "spec.md"), "# Refined Spec\n\nV2\n")
      {"Refined the spec with V2 details.", 0}
    end

    assert {:ok, _pid} = Runtime.run_planner(thread, "Refine to V2", planner_cmd_fun: update_fun)
    thread_id = thread.id
    assert_receive {:planner_status, ^thread_id, :completed}, 2_000
    wait_until(fn -> not Runtime.planner_active?(thread.id) end)

    cards = Threads.list_messages(thread.id) |> Enum.filter(&(&1.kind == "spec_card"))
    assert [card] = cards
    assert card.metadata["action"] == "updated"
    assert card.metadata["title"] == "Refined Spec"

    # Turn 2: answers a question without editing spec.md
    noop_fun = fn _ctx -> {"No spec changes needed; looks good.", 0} end
    assert {:ok, _pid} = Runtime.run_planner(thread, "Any gaps?", planner_cmd_fun: noop_fun)
    assert_receive {:planner_status, ^thread_id, :completed}, 2_000
    wait_until(fn -> not Runtime.planner_active?(thread.id) end)

    cards_after = Threads.list_messages(thread.id) |> Enum.filter(&(&1.kind == "spec_card"))
    assert length(cards_after) == 1
  end

  test "a zero exit without a usable artifact stops the pipeline", %{thread: thread} do
    Threads.subscribe_thread(thread.id)
    thread_id = thread.id
    parent = self()

    for {mode, file} <- [{:full, "proposal.md"}, {:fast, "spec.md"}] do
      runner = fn ctx ->
        send(parent, {:invoked, ctx.step.output_file})
        if mode == :fast, do: File.write!(Path.join(ctx.spec_dir, file), "  \n")
        {"Done", 0}
      end

      assert {:ok, _} = Runtime.run_planner(thread, "Draft", mode: mode, planner_cmd_fun: runner)
      assert_receive {:planner_status, ^thread_id, :error}, 2_000
      wait_until(fn -> not Runtime.planner_active?(thread_id) end)
      assert_received {:invoked, ^file}
      refute_received {:invoked, _}
      [progress, error] = Enum.take(Threads.list_messages(thread_id), -2)
      assert progress.metadata["state"] == "failed"
      assert [%{"status" => "failed", "file_written" => false} | _] = progress.metadata["steps"]
      assert error.body =~ file
      assert Threads.get_thread!(thread_id).status == "draft"
    end
  end

  test "oversized requests fail before invoking a planner", %{thread: thread} do
    parent = self()
    Threads.subscribe_thread(thread.id)
    runner = fn _ -> send(parent, :invoked) end

    assert {:ok, _} =
             Runtime.run_planner(thread, String.duplicate("x", 130_000), planner_cmd_fun: runner)

    assert_receive {:planner_status, _, :error}, 2_000
    wait_until(fn -> not Runtime.planner_active?(thread.id) end)
    refute_received :invoked
    assert List.last(Threads.list_messages(thread.id)).body =~ "too large"
  end

  test "handles failure on step 2 (critic), preserves proposal.md, and marks progress card failed",
       %{thread: thread} do
    Threads.subscribe_thread(thread.id)

    fail_on_step_2 = fn ctx ->
      case ctx.step.id do
        "scout_propose" ->
          File.write!(Path.join(ctx.spec_dir, "proposal.md"), "# Keep Me\n\nSolid proposal.\n")
          {"Wrote proposal.md.", 0}

        "critic" ->
          {"authentication required", 1}
      end
    end

    assert {:ok, _pid} =
             Runtime.run_planner(thread, "Draft spec",
               mode: :full,
               planner_cmd_fun: fail_on_step_2
             )

    thread_id = thread.id
    assert_receive {:planner_status, ^thread_id, :error}, 2_000
    wait_until(fn -> not Runtime.planner_active?(thread.id) end)

    assert Threads.get_thread!(thread.id).status == "draft"
    assert SpecFiles.file_exists?(thread, "proposal.md")
    assert {:ok, "# Keep Me\n\nSolid proposal.\n"} = SpecFiles.read_file(thread, "proposal.md")
    refute SpecFiles.spec_ready?(thread)

    [progress_msg, err_msg] = Threads.list_messages(thread.id)
    assert progress_msg.kind == "progress"
    assert progress_msg.metadata["state"] == "failed"
    assert progress_msg.metadata["error"] =~ "authentication required"

    assert [
             %{"id" => "scout_propose", "status" => "completed", "file_written" => true},
             %{"id" => "critic", "status" => "failed", "file_written" => false},
             %{"id" => "write_spec", "status" => "pending", "file_written" => false}
           ] = progress_msg.metadata["steps"]

    assert err_msg.kind == "error"
    assert err_msg.body =~ "authentication required"
  end

  test "prevents concurrent planner runs and supports mid-pipeline cancellation preserving proposal.md",
       %{thread: thread} do
    test_pid = self()
    Threads.subscribe_thread(thread.id)

    slow_step_2 = fn ctx ->
      case ctx.step.id do
        "scout_propose" ->
          File.write!(Path.join(ctx.spec_dir, "proposal.md"), "# Preserved Proposal\n")
          {"Proposal done.", 0}

        "critic" ->
          send(test_pid, :critic_started)
          Process.sleep(10_000)
          {"should not finish", 0}
      end
    end

    assert {:ok, _pid} =
             Runtime.run_planner(thread, "Long plan",
               mode: :full,
               planner_cmd_fun: slow_step_2
             )

    assert_receive :critic_started, 2_000
    assert Runtime.planner_active?(thread.id)
    assert Threads.get_thread!(thread.id).status == "planning"

    assert {:error, :already_running} =
             Runtime.run_planner(thread, "Second overlapping turn",
               mode: :full,
               planner_cmd_fun: slow_step_2
             )

    assert :ok = Runtime.cancel_planner(thread.id)
    thread_id = thread.id
    assert_receive {:planner_status, ^thread_id, :cancelled}, 2_000
    wait_until(fn -> not Runtime.planner_active?(thread.id) end)

    assert Threads.get_thread!(thread.id).status == "draft"
    assert SpecFiles.file_exists?(thread, "proposal.md")
    refute SpecFiles.spec_ready?(thread)
    assert {:error, :not_running} = Runtime.cancel_planner(thread.id)

    [progress_msg] = Threads.list_messages(thread.id)
    assert progress_msg.metadata["state"] == "cancelled"

    assert [
             %{"id" => "scout_propose", "status" => "completed", "file_written" => true},
             %{"id" => "critic", "status" => "cancelled", "file_written" => false},
             %{"id" => "write_spec", "status" => "cancelled", "file_written" => false}
           ] = progress_msg.metadata["steps"]
  end

  test "builds CLI arguments per planner tool", %{thread: thread} do
    assert [
             "-p",
             "--output-format",
             "stream-json",
             "--verbose",
             "--include-partial-messages",
             "--dangerously-skip-permissions",
             "--add-dir",
             _,
             "--",
             "hi"
           ] = PlannerRunner.cli_args("claude", thread, "hi")

    assert [
             "exec",
             "--cd",
             _,
             "--add-dir",
             _,
             "--dangerously-bypass-approvals-and-sandbox" | _
           ] = PlannerRunner.cli_args("codex", thread, "hi")

    assert [
             "--add-dir",
             _,
             "--mode",
             "auto",
             "--dangerously-skip-permissions",
             "--output-format",
             "stream-json",
             "--print",
             "hi"
           ] = PlannerRunner.cli_args("agy", thread, "hi")
  end

  test "adds the selected model flag for each harness and splits at the first colon",
       %{thread: thread} do
    assert [
             "-p",
             "--output-format",
             "stream-json",
             "--verbose",
             "--include-partial-messages",
             "--dangerously-skip-permissions",
             "--model",
             "opus",
             "--add-dir",
             _,
             "--",
             "hi"
           ] = PlannerRunner.cli_args("claude:opus", thread, "hi")

    assert ["exec", "--model", "gpt-test", "--cd" | _] =
             PlannerRunner.cli_args("codex:gpt-test", thread, "hi")

    assert [
             "--model",
             "gemini-test",
             "--add-dir",
             _,
             "--mode",
             "auto",
             "--dangerously-skip-permissions",
             "--output-format",
             "stream-json",
             "--print",
             "hi"
           ] = PlannerRunner.cli_args("agy:gemini-test", thread, "hi")

    assert [
             "-p",
             "--no-session",
             "--mode",
             "json",
             "--model",
             "openrouter/deepseek/deepseek-v4",
             "--tools",
             "read,grep,find,ls,edit,write",
             "hi"
           ] = PlannerRunner.cli_args("pi:openrouter/deepseek/deepseek-v4", thread, "hi")

    # A model containing a colon keeps everything after the first colon.
    assert ["exec", "--model", "gpt:test:1" | _] =
             PlannerRunner.cli_args("codex:gpt:test:1", thread, "hi")

    # Bare pi runs with pi's own default model (no --model flag invented).
    assert [
             "-p",
             "--no-session",
             "--mode",
             "json",
             "--tools",
             "read,grep,find,ls,edit,write",
             "hi"
           ] = PlannerRunner.cli_args("pi", thread, "hi")
  end

  test "changing the planner mid-run does not change that run's messages", %{thread: thread} do
    test_pid = self()
    {:ok, thread} = Threads.update_thread(thread, %{planner: "codex:gpt-original"})
    Threads.subscribe_thread(thread.id)

    blocking_fun = fn ctx ->
      send(test_pid, {:step_started, self(), ctx.cli, ctx.model, ctx.args})

      receive do
        :continue_step -> :ok
      after
        5_000 -> :ok
      end

      File.write!(Path.join(ctx.spec_dir, "spec.md"), "# Mid Run\n\n- REQ-1: Stay.\n")
      {"done", 0}
    end

    assert {:ok, _pid} =
             Runtime.run_planner(thread, "Draft", mode: :fast, planner_cmd_fun: blocking_fun)

    assert_receive {:step_started, worker_pid, "codex", "gpt-original", args}, 2_000
    assert "--model" in args
    assert "gpt-original" in args

    {:ok, _changed} = Threads.update_thread_models(thread, %{"planner" => "agy:gemini-new"})
    send(worker_pid, :continue_step)

    wait_until(fn -> not Runtime.planner_active?(thread.id) end)

    messages = Threads.list_messages(thread.id)
    chat = Enum.find(messages, &(&1.kind == "chat"))
    progress = Enum.find(messages, &(&1.kind == "progress"))

    assert chat.metadata["planner"] == "codex"
    assert chat.metadata["model"] == "gpt-original"
    assert progress.metadata["planner"] == "codex"
    assert progress.metadata["model"] == "gpt-original"
  end

  # mix test test/factory_harness_ui/runtime/planner_runner_test.exs --only planner_snapshot
  @tag :planner_snapshot
  test "later steps retain the bare default after a model is selected on the same harness", %{
    thread: thread
  } do
    parent = self()

    run_step = fn ctx ->
      if ctx.step.id == "scout_propose" do
        {:ok, _} = Threads.update_thread_models(ctx.thread, %{"planner" => "claude:sonnet"})
      end

      send(parent, {:step_args, ctx.step.id, ctx.args})
      File.write!(Path.join(ctx.spec_dir, ctx.step.output_file), "# Draft")
      {"done", 0}
    end

    assert {:ok, _} = Runtime.run_planner(thread, "Draft", mode: :full, planner_cmd_fun: run_step)
    assert_receive {:step_args, "write_spec", args}, 2_000
    refute "--model" in args
    wait_until(fn -> not Runtime.planner_active?(thread.id) end)
    assert Threads.get_thread!(thread.id).planner == "claude:sonnet"
  end

  test "bare harness run metadata reports a null model", %{thread: thread} do
    test_pid = self()

    fun = fn ctx ->
      send(test_pid, {:bare_step, ctx.cli, ctx.model})
      File.write!(Path.join(ctx.spec_dir, "spec.md"), "# Bare\n\n- REQ-1: Bare.\n")
      {"done", 0}
    end

    assert {:ok, _pid} =
             Runtime.run_planner(thread, "Draft", mode: :fast, planner_cmd_fun: fun)

    assert_receive {:bare_step, "claude", nil}, 2_000
    wait_until(fn -> not Runtime.planner_active?(thread.id) end)

    chat = Enum.find(Threads.list_messages(thread.id), &(&1.kind == "chat"))
    assert chat.metadata["planner"] == "claude"
    assert chat.metadata["model"] == nil
  end

  test "pi runs receive the OpenRouter key only through the Port environment", %{
    thread: thread
  } do
    fake_home =
      Path.join(System.tmp_dir!(), "fh_ui_pi_home_#{System.unique_integer([:positive])}")

    local_bin = Path.join(fake_home, ".local/bin")
    File.mkdir_p!(local_bin)
    env_capture = Path.join(fake_home, "env_capture.txt")
    args_capture = Path.join(fake_home, "args_capture.txt")
    spec_path = Path.join(thread.spec_dir, "spec.md")
    secret = "sk-test-pi-secret-1234567890"

    script = """
    #!/bin/sh
    printf '%s' "$OPENROUTER_API_KEY" > #{env_capture}
    printf '%s\\n' "$@" > #{args_capture}
    printf '# Pi Spec\\n\\n- REQ-1: Pi.\\n' > #{spec_path}
    echo "planned $OPENROUTER_API_KEY" >&2
    """

    fake_pi = Path.join(local_bin, "pi")
    File.write!(fake_pi, script)
    File.chmod!(fake_pi, 0o755)
    on_exit(fn -> File.rm_rf!(fake_home) end)

    {:ok, thread} =
      Threads.update_thread(thread, %{planner: "pi:openrouter/deepseek/deepseek-v4"})

    Threads.subscribe_thread(thread.id)

    assert {:ok, _pid} =
             Runtime.run_planner(thread, "Draft via pi",
               mode: :fast,
               home: fake_home,
               find_executable: fn _ -> nil end,
               openrouter_key: secret
             )

    wait_until(fn -> not Runtime.planner_active?(thread.id) end)

    assert File.read!(env_capture) == secret
    args_text = File.read!(args_capture)
    assert args_text =~ "--model"
    assert args_text =~ "openrouter/deepseek/deepseek-v4"
    assert args_text =~ "read,grep,find,ls,edit,write"
    refute args_text =~ secret

    messages = Threads.list_messages(thread.id)
    bodies = Enum.map_join(messages, "\n", & &1.body)
    refute bodies =~ secret
    chat = Enum.find(messages, &(&1.kind == "chat"))
    assert chat.body =~ "planned [REDACTED]"
    assert chat.metadata["planner"] == "pi"
    assert chat.metadata["model"] == "openrouter/deepseek/deepseek-v4"
  end

  # mix test test/factory_harness_ui/runtime/planner_runner_test.exs --only pi_diagnostics
  @tag :pi_diagnostics
  test "Pi failures redact the launch key in messages and progress metadata", %{
    thread: thread,
    repo_dir: home
  } do
    bin = Path.join(home, ".local/bin/pi")
    File.mkdir_p!(Path.dirname(bin))
    File.write!(bin, "#!/bin/sh\necho denied $OPENROUTER_API_KEY >&2\nexit 1\n")
    File.chmod!(bin, 0o755)
    key = "test-per-launch-secret"
    {:ok, thread} = Threads.update_thread(thread, %{planner: "pi:openrouter/acme/test"})

    assert {:ok, _} =
             Runtime.run_planner(thread, "Plan",
               mode: :fast,
               home: home,
               find_executable: fn _ -> nil end,
               openrouter_key: key
             )

    wait_until(fn -> not Runtime.planner_active?(thread.id) end)

    messages = Threads.list_messages(thread.id)
    assert Enum.find(messages, &(&1.kind == "error")).body =~ "denied [REDACTED]"
    assert Enum.find(messages, &(&1.kind == "progress")).metadata["error"] =~ "denied [REDACTED]"
    refute Jason.encode!(Enum.map(messages, &Map.take(&1, [:body, :metadata]))) =~ key
  end

  test "pi without an OpenRouter key posts the accounts guidance and does not run", %{
    thread: thread
  } do
    fake_home =
      Path.join(System.tmp_dir!(), "fh_ui_pi_no_key_#{System.unique_integer([:positive])}")

    local_bin = Path.join(fake_home, ".local/bin")
    File.mkdir_p!(local_bin)
    ran_marker = Path.join(fake_home, "ran.txt")

    script = "#!/bin/sh\ntouch #{ran_marker}\necho planned\n"
    fake_pi = Path.join(local_bin, "pi")
    File.write!(fake_pi, script)
    File.chmod!(fake_pi, 0o755)
    on_exit(fn -> File.rm_rf!(fake_home) end)

    {:ok, thread} =
      Threads.update_thread(thread, %{planner: "pi:openrouter/deepseek/deepseek-v4"})

    Threads.subscribe_thread(thread.id)

    assert {:ok, _pid} =
             Runtime.run_planner(thread, "Draft via pi",
               mode: :fast,
               home: fake_home,
               find_executable: fn _ -> nil end,
               credential_store: {:local_file, Path.join(fake_home, "creds.json")},
               pi_auth_path: Path.join(fake_home, "auth.json"),
               pi_models_path: Path.join(fake_home, "models.json"),
               get_env: fn _ -> nil end
             )

    wait_until(fn -> not Runtime.planner_active?(thread.id) end)

    refute File.exists?(ran_marker)
    messages = Threads.list_messages(thread.id)
    error = Enum.find(messages, &(&1.kind == "error"))
    assert error != nil
    assert error.body =~ "Open Accounts & Credentials"
    assert error.metadata["planner"] == "pi"
    assert error.metadata["model"] == "openrouter/deepseek/deepseek-v4"
  end

  test "discovers local planning CLI under ~/.local/bin with minimal PATH and handles missing CLI cleanly",
       %{thread: thread} do
    fake_home =
      Path.join(System.tmp_dir!(), "fh_ui_planner_home_#{System.unique_integer([:positive])}")

    local_bin = Path.join(fake_home, ".local/bin")
    File.mkdir_p!(local_bin)
    fake_cli = Path.join(local_bin, "custom-planner-cli")
    File.write!(fake_cli, "#!/bin/sh\necho 'Planned from local bin'\n")
    File.chmod!(fake_cli, 0o755)
    on_exit(fn -> File.rm_rf!(fake_home) end)

    assert PlannerRunner.find_cli_executable("custom-planner-cli",
             home: fake_home,
             find_executable: fn _ -> nil end
           ) == fake_cli

    assert PlannerRunner.find_cli_executable("nonexistent-planner-xyz",
             home: fake_home,
             find_executable: fn _ -> nil end
           ) == nil

    {:ok, missing_thread} = Threads.update_thread(thread, %{planner: "nonexistent-planner-xyz"})
    Threads.subscribe_thread(missing_thread.id)

    assert {:ok, _pid} =
             Runtime.run_planner(missing_thread, "Draft spec",
               mode: :fast,
               home: fake_home,
               find_executable: fn _ -> nil end
             )

    thread_id = missing_thread.id
    assert_receive {:planner_status, ^thread_id, :error}, 2_000
    wait_until(fn -> not Runtime.planner_active?(thread_id) end)

    [_progress_msg, err_msg] = Threads.list_messages(thread_id)
    assert err_msg.kind == "error"
    assert err_msg.body =~ "nonexistent-planner-xyz"
    assert err_msg.body =~ "~/.local/bin"
  end

  test "claude, codex, agy, and pi arguments include the reasoning level", %{thread: thread} do
    assert [
             "-p",
             "--output-format",
             "stream-json",
             "--verbose",
             "--include-partial-messages",
             "--dangerously-skip-permissions",
             "--model",
             "opus",
             "--effort",
             "high",
             "--add-dir",
             _,
             "--",
             "hi"
           ] =
             PlannerRunner.cli_args("claude:opus", thread, "hi", "high")

    codex_args = PlannerRunner.cli_args("codex:gpt-x", thread, "hi", "high")
    assert ["exec", "--model", "gpt-x", "--effort", "high" | rest] = codex_args
    assert "--cd" in rest
    assert "--dangerously-bypass-approvals-and-sandbox" in rest
    assert "--color" in rest
    assert "never" in rest
    assert "--json" in rest
    refute "-c" in codex_args
    refute Enum.any?(codex_args, &String.contains?(&1, "model_reasoning_effort"))

    assert [
             "--effort",
             "high",
             "--add-dir",
             _,
             "--mode",
             "auto",
             "--dangerously-skip-permissions",
             "--output-format",
             "stream-json",
             "--print",
             "hi"
           ] =
             PlannerRunner.cli_args("agy:gemini-test", thread, "hi", "high")
             |> drop_model("gemini-test")

    pi_args = PlannerRunner.cli_args("pi:openrouter/acme/model", thread, "hi", "high")
    assert ["--thinking", "high"] == Enum.slice(pi_args, 6, 2)

    pi_none_args = PlannerRunner.cli_args("pi:openrouter/acme/model", thread, "hi", "none")
    assert "--thinking" in pi_none_args
    assert "off" in pi_none_args
  end

  test "codex uses -o output file to post clean reply without stderr banner/warnings and cleans up temp file",
       %{workspace: workspace, repo_dir: repo_dir} do
    fake_home =
      Path.join(System.tmp_dir!(), "fh_ui_codex_home_#{System.unique_integer([:positive])}")

    local_bin = Path.join(fake_home, ".local/bin")
    File.mkdir_p!(local_bin)
    args_capture = Path.join(fake_home, "codex_args.json")
    output_path_capture = Path.join(fake_home, "codex_out_path.txt")

    script = """
    #!/usr/bin/env python3
    import json, sys

    with open(#{inspect(args_capture)}, "w") as f:
        json.dump(sys.argv[1:], f)

    out_path = sys.argv[sys.argv.index("-o") + 1]
    with open(#{inspect(output_path_capture)}, "w") as f:
        f.write(out_path)

    sys.stderr.write("OpenAI Codex v0.180.0 (research preview)\\n--------\\nworkdir: /tmp\\nmodel: gpt-5\\n")
    sys.stderr.flush()
    print("noisy stdout preamble", flush=True)

    if "trigger_error" in sys.argv[-1]:
        sys.stderr.write("fatal: token expired\\n")
        sys.exit(1)

    with open(out_path, "w") as f:
        f.write("Clean assistant answer citing `lib/auth.ex:42`.\\n")
    """

    fake_codex = Path.join(local_bin, "codex")
    File.write!(fake_codex, script)
    File.chmod!(fake_codex, 0o755)
    on_exit(fn -> File.rm_rf!(fake_home) end)

    {:ok, research} =
      Threads.create_thread(workspace, %{
        title: "Codex clean output",
        thread_type: "research",
        repo_path: repo_dir,
        planner: "codex:gpt-5"
      })

    assert {:ok, _pid} =
             Runtime.run_planner(research, "Where is auth handled?",
               home: fake_home,
               find_executable: fn _ -> nil end
             )

    wait_until(fn -> not Runtime.planner_active?(research.id) end)

    captured_args = args_capture |> File.read!() |> Jason.decode!()
    assert "exec" in captured_args
    assert "--dangerously-bypass-approvals-and-sandbox" in captured_args
    assert "--color" in captured_args
    assert "never" in captured_args
    assert "--json" in captured_args
    assert "-o" in captured_args
    refute "-c" in captured_args

    temp_out_path = File.read!(output_path_capture)
    refute File.exists?(temp_out_path)

    chat = Enum.find(Threads.list_messages(research.id), &(&1.kind == "chat"))
    assert chat.body == "Clean assistant answer citing `lib/auth.ex:42`."
    refute chat.body =~ "OpenAI Codex"
    refute chat.body =~ "noisy stdout preamble"

    # Non-zero exit still surfaces stderr diagnostics and cleans up temp file
    assert {:ok, _pid} =
             Runtime.run_planner(research, "trigger_error",
               home: fake_home,
               find_executable: fn _ -> nil end
             )

    wait_until(fn -> not Runtime.planner_active?(research.id) end)

    err_temp_path = File.read!(output_path_capture)
    refute File.exists?(err_temp_path)

    err_msg = Enum.find(Threads.list_messages(research.id), &(&1.kind == "error"))
    assert err_msg.body =~ "fatal: token expired"
  end

  test "codex streams --json tool_activities and live_preview while running and posts only clean reply",
       %{workspace: workspace, repo_dir: repo_dir} do
    fake_home =
      Path.join(System.tmp_dir!(), "fh_ui_codex_stream_#{System.unique_integer([:positive])}")

    local_bin = Path.join(fake_home, ".local/bin")
    File.mkdir_p!(local_bin)
    gate_file = Path.join(fake_home, "continue.gate")

    script = """
    #!/usr/bin/env python3
    import json, os, sys, time

    out_path = sys.argv[sys.argv.index("-o") + 1]

    def emit(obj):
        print(json.dumps(obj), flush=True)

    sys.stderr.write("OpenAI Codex v0.180.0 banner warning\\n")
    sys.stderr.flush()

    emit({"type": "thread.started", "thread_id": "th_123"})
    emit({"type": "turn.started"})

    # Emit command_execution item.started split across two writes to verify line buffering
    started_line = json.dumps({
        "type": "item.started",
        "item": {
            "id": "item_1",
            "type": "command_execution",
            "command": "/bin/zsh -lc 'rg \\"auth\\" lib/'",
            "status": "in_progress"
        }
    }) + "\\n"
    sys.stdout.write(started_line[:35])
    sys.stdout.flush()
    time.sleep(0.03)
    sys.stdout.write(started_line[35:])
    sys.stdout.flush()

    emit({
        "type": "item.completed",
        "item": {
            "id": "item_1",
            "type": "command_execution",
            "command": "/bin/zsh -lc 'rg \\"auth\\" lib/'",
            "aggregated_output": "SECRET_RAW_FILE_CONTENTS_NEVER_STORED\\nlib/auth.ex:42:def verify",
            "exit_code": 0,
            "status": "completed"
        }
    })

    emit({
        "type": "item.completed",
        "item": {
            "id": "item_2",
            "type": "file_change",
            "changes": [{"path": "/tmp/spec/findings.md", "kind": "update"}],
            "status": "completed"
        }
    })

    emit({
        "type": "item.updated",
        "item": {
            "id": "item_3",
            "type": "agent_message",
            "text": "Drafting summary of auth verification in lib/auth.ex..."
        }
    })

    deadline = time.time() + 10.0
    while time.time() < deadline and not os.path.exists(#{inspect(gate_file)}):
        time.sleep(0.02)

    emit({
        "type": "item.completed",
        "item": {
            "id": "item_3",
            "type": "agent_message",
            "text": "Final JSONL fallback text."
        }
    })
    emit({"type": "turn.completed", "usage": {"input_tokens": 100, "output_tokens": 40}})

    with open(out_path, "w") as f:
        f.write("Clean streamed Markdown reply citing `lib/auth.ex:42`.\\n")
    """

    fake_codex = Path.join(local_bin, "codex")
    File.write!(fake_codex, script)
    File.chmod!(fake_codex, 0o755)
    on_exit(fn -> File.rm_rf!(fake_home) end)

    {:ok, research} =
      Threads.create_thread(workspace, %{
        title: "Codex live streaming",
        thread_type: "research",
        repo_path: repo_dir,
        planner: "codex:gpt-5"
      })

    Threads.subscribe_thread(research.id)

    assert {:ok, _pid} =
             Runtime.run_planner(research, "Trace auth verification",
               home: fake_home,
               find_executable: fn _ -> nil end
             )

    # Wait until live streaming updates land in progress metadata while still running
    wait_until(fn ->
      progress = Enum.find(Threads.list_messages(research.id), &(&1.kind == "progress"))

      progress != nil and
        is_binary(progress.metadata["live_preview"]) and
        length(progress.metadata["tool_activities"] || []) == 2
    end)

    running_progress = Enum.find(Threads.list_messages(research.id), &(&1.kind == "progress"))
    assert running_progress.metadata["state"] == "running"
    assert running_progress.metadata["active_activity"] == "Drafting reply..."
    assert running_progress.metadata["live_preview"] =~ "Drafting summary of auth verification"

    assert [cmd_act, edit_act] = running_progress.metadata["tool_activities"]
    assert cmd_act["id"] == "item_1"
    assert cmd_act["kind"] == "command"
    assert cmd_act["label"] == ~s(rg "auth" lib/)
    assert cmd_act["status"] == "completed"
    assert cmd_act["exit_code"] == 0
    assert cmd_act["summary"] == "Exit 0"

    assert edit_act["id"] == "item_2"
    assert edit_act["kind"] == "edit"
    assert edit_act["label"] == "Edit findings.md"
    assert edit_act["status"] == "completed"

    # Raw command output must NEVER leak into metadata
    refute Jason.encode!(running_progress.metadata) =~ "SECRET_RAW_FILE_CONTENTS_NEVER_STORED"

    # Release stub codex to complete
    File.write!(gate_file, "go\n")
    wait_until(fn -> not Runtime.planner_active?(research.id) end)

    messages = Threads.list_messages(research.id)
    final_progress = Enum.find(messages, &(&1.kind == "progress"))
    chat = Enum.find(messages, &(&1.kind == "chat"))

    assert final_progress.metadata["state"] == "completed"
    assert final_progress.metadata["active_activity"] == nil
    assert final_progress.metadata["live_preview"] == nil
    assert length(final_progress.metadata["tool_activities"]) == 2

    assert chat.body == "Clean streamed Markdown reply citing `lib/auth.ex:42`."
    refute chat.body =~ "thread.started"
    refute chat.body =~ "OpenAI Codex"
  end

  # mix test --only codex_steps test/factory_harness_ui/runtime/planner_runner_test.exs
  @tag :codex_steps
  test "full spec steps keep distinct tool activity for reused IDs and reset the preview", %{
    thread: thread,
    repo_dir: home
  } do
    {:ok, thread} = Threads.update_thread(thread, %{planner: "codex"})
    cli = Path.join(home, ".local/bin/codex")
    File.mkdir_p!(Path.dirname(cli))
    gate = Path.join(home, "continue")

    File.write!(cli, """
    #!/usr/bin/env python3
    import json, sys, time
    from pathlib import Path

    root = Path(sys.argv[sys.argv.index("--add-dir") + 1])
    target = next(name for name in ["proposal.md", "critique.md", "spec.md"]
                  if not (root / name).exists())
    if target == "critique.md":
        deadline = time.monotonic() + 5
        while not Path("continue").exists() and time.monotonic() < deadline:
            time.sleep(0.02)

    for event in ["item.started", "item.completed"]:
        print(json.dumps({"type": event, "item": {
            "id": "item_0", "type": "command_execution", "command": "write " + target
        }}))
    (root / target).write_text("# " + target)
    print(json.dumps({"type": "item.completed", "item": {
        "id": "item_1", "type": "agent_message", "text": "Finished " + target
    }}))
    """)

    File.chmod!(cli, 0o755)

    progress = fn ->
      Enum.find(Threads.list_messages(thread.id), &(&1.kind == "progress")).metadata
    end

    assert {:ok, _} =
             Runtime.run_planner(thread, "Write a spec",
               home: home,
               find_executable: fn _ -> nil end
             )

    wait_until(fn -> progress.()["current_step_id"] == "critic" end)
    critic = progress.()
    File.touch!(gate)
    wait_until(fn -> not Runtime.planner_active?(thread.id) end)

    assert Enum.map(progress.()["tool_activities"], & &1["label"]) ==
             ["write proposal.md", "write critique.md", "write spec.md"]

    assert critic["active_activity"] == nil
    assert critic["live_preview"] == nil

    assert Enum.any?(
             Threads.list_messages(thread.id),
             &(&1.kind == "chat" and &1.body == "Finished spec.md")
           )
  end

  defp drop_model(["--model", _, rest | tail], _model), do: [rest | tail]
  defp drop_model(args, _model), do: args

  test "a level changed during step 1 does not replace the level captured for later steps", %{
    thread: thread
  } do
    test_pid = self()

    {:ok, thread} =
      Threads.update_thread(thread, %{planner: "claude:opus", planner_reasoning: "high"})

    Threads.subscribe_thread(thread.id)

    blocking_fun = fn ctx ->
      send(test_pid, {:step_started, self(), ctx.args})

      receive do
        :continue_step -> :ok
      after
        5_000 -> :ok
      end

      for file <- ["proposal.md", "critique.md", "spec.md"] do
        File.write!(Path.join(ctx.spec_dir, file), "# Step\n\n- REQ-1: Stay.\n")
      end

      {"done", 0}
    end

    assert {:ok, _pid} =
             Runtime.run_planner(thread, "Draft", mode: :full, planner_cmd_fun: blocking_fun)

    assert_receive {:step_started, pid1, first_args}, 2_000
    assert "--effort" in first_args
    assert "high" in first_args

    {:ok, _changed} = Threads.update_thread_models(thread, %{"planner_reasoning" => "low"})
    send(pid1, :continue_step)

    assert_receive {:step_started, pid2, _second_args}, 2_000
    send(pid2, :continue_step)

    assert_receive {:step_started, pid3, third_args}, 2_000
    send(pid3, :continue_step)

    wait_until(fn -> not Runtime.planner_active?(thread.id) end)

    assert "high" in third_args
    refute "low" in third_args

    progress = Threads.list_messages(thread.id) |> Enum.find(&(&1.kind == "progress"))
    assert progress.metadata["reasoning"] == "high"
  end

  test "planner turns during active runs preserve working and waiting_decision status", %{
    thread: thread
  } do
    thread_id = thread.id
    Threads.subscribe_thread(thread_id)
    {:ok, _} = Registry.register(FactoryHarnessUi.RunRegistry, {:run, thread_id}, nil)
    {:ok, thread} = Threads.update_thread_status(thread, "working")

    complete_fun = fn ctx ->
      File.write!(Path.join(ctx.spec_dir, "spec.md"), "# Spec\n")
      {"Done.", 0}
    end

    assert {:ok, _pid} =
             Runtime.run_planner(thread, "Plan during run",
               mode: :fast,
               planner_cmd_fun: complete_fun
             )

    assert_receive {:planner_status, ^thread_id, :completed}, 2_000
    wait_until(fn -> not Runtime.planner_active?(thread_id) end)
    assert Threads.get_thread!(thread_id).status == "working"

    thread =
      Threads.update_thread_status(Threads.get_thread!(thread_id), "waiting_decision") |> elem(1)

    fail_fun = fn _ctx -> {"boom", 1} end

    assert {:ok, _pid} =
             Runtime.run_planner(thread, "Plan fail", mode: :fast, planner_cmd_fun: fail_fun)

    assert_receive {:planner_status, ^thread_id, :error}, 2_000
    wait_until(fn -> not Runtime.planner_active?(thread_id) end)
    assert Threads.get_thread!(thread_id).status == "waiting_decision"

    thread = Threads.update_thread_status(Threads.get_thread!(thread_id), "working") |> elem(1)
    test_pid = self()

    slow_fun = fn _ctx ->
      send(test_pid, :planner_slow_started)
      Process.sleep(10_000)
      {"late", 0}
    end

    assert {:ok, _pid} =
             Runtime.run_planner(thread, "Plan slow", mode: :fast, planner_cmd_fun: slow_fun)

    assert_receive :planner_slow_started, 2_000
    assert :ok = Runtime.cancel_planner(thread_id)
    assert_receive {:planner_status, ^thread_id, :cancelled}, 2_000
    wait_until(fn -> not Runtime.planner_active?(thread_id) end)
    assert Threads.get_thread!(thread_id).status == "working"
  end

  test "planner restores review and new draft thread statuses when no run is active", %{
    workspace: workspace,
    thread: thread,
    repo_dir: repo_dir
  } do
    thread_id = thread.id
    Threads.subscribe_thread(thread_id)
    {:ok, review_thread} = Threads.update_thread_status(thread, "review")

    complete_fun = fn ctx ->
      File.write!(Path.join(ctx.spec_dir, "spec.md"), "# Review Spec\n")
      {"Done.", 0}
    end

    assert {:ok, _pid} =
             Runtime.run_planner(review_thread, "Revise for review",
               mode: :fast,
               planner_cmd_fun: complete_fun
             )

    assert_receive {:planner_status, ^thread_id, :completed}, 2_000
    wait_until(fn -> not Runtime.planner_active?(thread_id) end)
    assert Threads.get_thread!(thread_id).status == "review"

    {:ok, new_thread} =
      Threads.create_thread(workspace, %{
        title: "New draft thread",
        repo_path: repo_dir,
        planner: "claude"
      })

    assert new_thread.status == "draft"
    new_thread_id = new_thread.id
    Threads.subscribe_thread(new_thread_id)

    assert {:ok, _pid} =
             Runtime.run_planner(new_thread, "New plan",
               mode: :fast,
               planner_cmd_fun: complete_fun
             )

    assert_receive {:planner_status, ^new_thread_id, :completed}, 2_000
    wait_until(fn -> not Runtime.planner_active?(new_thread_id) end)
    assert Threads.get_thread!(new_thread.id).status == "draft"
  end

  test "recover_interrupted closes the interrupted card on a waiting_decision thread", %{
    thread: thread
  } do
    {:ok, waiting} = Threads.update_thread_status(thread, "waiting_decision")

    {:ok, _message} =
      Threads.create_message(waiting, %{
        role: "planner",
        author: "Planner",
        kind: "progress",
        body: "Interrupted planning",
        metadata: %{
          "kind" => "spec_lifecycle",
          "state" => "running",
          "steps" => [%{"status" => "running"}]
        }
      })

    assert :ok = PlannerRunner.recover_interrupted(waiting.id)
    assert Threads.get_thread!(waiting.id).status == "waiting_decision"
    assert [closed] = Threads.list_messages(waiting.id)
    assert closed.metadata["state"] == "cancelled"
  end

  defp wait_until(fun, attempts \\ 40)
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
