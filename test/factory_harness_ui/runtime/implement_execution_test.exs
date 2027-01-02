defmodule FactoryHarnessUi.Runtime.ImplementExecutionTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{Credentials, Models, Runtime, SpecFiles, Threads, Workspaces}
  alias FactoryHarnessUi.Runtime.PlannerRunner

  setup do
    tmp_root =
      Path.join(System.tmp_dir!(), "fh_ui_impl_exec_#{System.unique_integer([:positive])}")

    state_dir = Path.join(tmp_root, "state")
    repo_a = Path.join(tmp_root, "alpha-api")
    repo_b = Path.join(tmp_root, "beta-replacement")
    File.mkdir_p!(state_dir)
    File.mkdir_p!(repo_a)
    File.mkdir_p!(repo_b)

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

    {:ok, workspace} =
      Workspaces.create_workspace(%{
        name: "Impl WS",
        repo_paths: [repo_a, repo_b],
        default_builder: "meta/muse-ember-1.1"
      })

    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Transplant Branch",
        repo_path: repo_a,
        planner: "claude:opus",
        builder: "tencent/hy4.1-flash",
        status: "review"
      })

    %{
      tmp_root: tmp_root,
      workspace: workspace,
      thread: thread,
      repo_a: repo_a,
      repo_b: repo_b
    }
  end

  test "selects thread.builder (not thread.planner), wraps gateway model via pi with bash tools, preserves status/spec.md, and attributes to builder",
       %{
         workspace: workspace,
         thread: thread,
         repo_a: repo_a,
         repo_b: repo_b
       } do
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Original Spec\n\nDo not touch.\n")

    {:ok, _} =
      Threads.create_message(thread, %{
        role: "user",
        author: "You",
        kind: "chat",
        body: "Earlier we noticed beta-replacement needs the branch."
      })

    test_pid = self()
    Threads.subscribe_thread(thread.id)

    cmd_fun = fn ctx ->
      send(test_pid, {:impl_invoked, ctx})
      {"Cherry-picked 2 commits onto beta-replacement and verified with `git status`.", 0}
    end

    assert {:ok, pid} =
             Runtime.run_implementation(
               thread,
               "Cherry-pick the worktree changes onto beta-replacement",
               workspace: workspace,
               planner_cmd_fun: cmd_fun
             )

    assert is_pid(pid)

    assert_receive {:impl_invoked, ctx}, 2_000
    assert ctx.mode == :implement
    assert ctx.step.id == "implement"
    assert ctx.cli == "pi"
    assert ctx.model == "openrouter/tencent/hy4.1-flash"
    assert ctx.builder_model == "tencent/hy4.1-flash"
    assert ctx.cd == repo_a

    # Full coding + terminal tools including bash!
    tools_idx = Enum.find_index(ctx.args, &(&1 == "--tools"))
    assert is_integer(tools_idx)
    tools_arg = Enum.at(ctx.args, tools_idx + 1)
    assert tools_arg =~ "bash"
    assert tools_arg =~ "edit"
    assert tools_arg =~ "write"
    assert tools_arg =~ "read"

    # Prompt includes all bound workspace repos & recent context
    assert ctx.full_prompt =~ repo_a
    assert ctx.full_prompt =~ repo_b
    assert ctx.full_prompt =~ "beta-replacement"
    assert ctx.full_prompt =~ "Earlier we noticed beta-replacement needs the branch."
    assert ctx.full_prompt =~ "Cherry-pick the worktree changes onto beta-replacement"

    thread_id = thread.id
    assert_receive {:planner_status, ^thread_id, :running}, 2_000
    assert_receive {:planner_status, ^thread_id, :completed}, 2_000
    wait_until(fn -> not Runtime.planner_active?(thread_id) end)

    # Thread status and spec.md are untouched!
    reloaded = Threads.get_thread!(thread.id)
    assert reloaded.status == "review"
    assert {:ok, "# Original Spec\n\nDo not touch.\n"} = SpecFiles.read_file(reloaded, "spec.md")

    messages = Threads.list_messages(thread.id)
    refute Enum.any?(messages, &(&1.kind == "spec_card"))

    progress_msg = Enum.find(messages, &(&1.kind == "progress"))
    assert progress_msg.role == "builder"
    assert progress_msg.author == Models.display_name("tencent/hy4.1-flash")
    assert progress_msg.metadata["kind"] == "spec_lifecycle"
    assert progress_msg.metadata["mode"] == "implement"
    assert progress_msg.metadata["model"] == "tencent/hy4.1-flash"
    assert progress_msg.metadata["implementation_task"] == true
    assert progress_msg.metadata["state"] == "completed"

    final_msg =
      messages
      |> Enum.filter(&(&1.kind == "chat" and &1.role == "builder"))
      |> List.last()

    assert final_msg != nil
    assert final_msg.author == Models.display_name("tencent/hy4.1-flash")
    assert final_msg.body =~ "Cherry-picked 2 commits"
    assert final_msg.metadata["model"] == "tencent/hy4.1-flash"
    assert final_msg.metadata["implementation_task"] == true
    assert final_msg.metadata["planner"] == "pi"
    assert final_msg.metadata["mode"] == "implement"
  end

  test "works in #general without spec.md or spec_dir, falling back to first bound workspace repo",
       %{workspace: workspace, repo_a: repo_a, tmp_root: tmp_root} do
    {:ok, general} = Threads.ensure_general_thread(workspace)
    general_no_spec = %{general | spec_dir: nil, repo_path: nil, builder: nil}
    other_repo = Path.join(tmp_root, "other-workspace")
    File.mkdir_p!(other_repo)
    {:ok, other} = Workspaces.create_workspace(%{name: "Other WS", repo_paths: [other_repo]})

    test_pid = self()
    Threads.subscribe_thread(general.id)

    cmd_fun = fn ctx ->
      send(test_pid, {:general_impl, ctx})
      {"Ran `mix test` cleanly in alpha-api.", 0}
    end

    assert {:ok, _pid} =
             Runtime.run_implementation(
               general_no_spec,
               "Run mix test in alpha-api",
               workspace: other,
               planner_cmd_fun: cmd_fun
             )

    assert_receive {:general_impl, ctx}, 2_000
    assert ctx.cd == repo_a
    refute ctx.full_prompt =~ other_repo
    # Falls back to workspace.default_builder when thread.builder is nil
    assert ctx.cli == "pi"
    assert ctx.model == "openrouter/meta/muse-ember-1.1"
    assert ctx.builder_model == "meta/muse-ember-1.1"

    tid = general.id
    assert_receive {:planner_status, ^tid, :completed}, 2_000
    wait_until(fn -> not Runtime.planner_active?(tid) end)

    final_msg =
      Threads.list_messages(general.id)
      |> Enum.find(&(&1.kind == "chat" and &1.role == "builder"))

    assert final_msg.metadata["model"] == "meta/muse-ember-1.1"
    assert final_msg.author == Models.display_name("meta/muse-ember-1.1")
  end

  # mix test test/factory_harness_ui/runtime/implement_execution_test.exs --only implementation_target
  @tag :implementation_target
  test "a missing or unbound target never redirects a Builder to another checkout or spec storage",
       %{workspace: workspace, thread: thread, repo_a: repo_a, repo_b: repo_b} do
    {:ok, general} = Threads.ensure_general_thread(workspace)
    opts = [workspace: workspace, planner_cmd_fun: fn _ -> {"unexpected launch", 1} end]

    {:ok, _} = Workspaces.update_workspace(workspace, %{repo_paths: [repo_b]})
    assert {:error, :repo_not_found} = Runtime.run_implementation(thread, "Run tests", opts)

    {:ok, _} = Workspaces.update_workspace(workspace, %{repo_paths: [repo_a, repo_b]})
    File.rmdir!(repo_a)
    assert {:error, :repo_not_found} = Runtime.run_implementation(thread, "Run tests", opts)

    File.rmdir!(repo_b)
    assert {:error, :repo_not_found} = Runtime.run_implementation(general, "Run tests", opts)
  end

  test "resolve_implementation_selection maps CLI prefixes, direct providers, and gateway models accurately" do
    assert %{harness: "claude", model: "sonnet"} =
             PlannerRunner.resolve_implementation_selection("claude:sonnet")

    assert %{harness: "codex", model: "gpt-5.4"} =
             PlannerRunner.resolve_implementation_selection("codex:gpt-5.4")

    assert %{harness: "agy", model: nil} =
             PlannerRunner.resolve_implementation_selection("agy")

    assert %{harness: "pi", model: "openrouter/tencent/hy4.1-flash"} =
             PlannerRunner.resolve_implementation_selection("tencent/hy4.1-flash")

    assert %{harness: "pi", model: "openrouter/deepseek/deepseek-v4.1-flash-1214"} =
             PlannerRunner.resolve_implementation_selection(
               "openrouter/deepseek/deepseek-v4.1-flash-1214"
             )

    assert %{harness: "pi", model: "subq/subq-savant-1.5"} =
             PlannerRunner.resolve_implementation_selection("subq/subq-savant-1.5")

    assert %{harness: "pi", model: "opencode-go/qwen3-coder"} =
             PlannerRunner.resolve_implementation_selection("opencode-go/qwen3-coder")

    assert %{harness: "pi", model: "deepseek/deepseek-chat"} =
             PlannerRunner.resolve_implementation_selection("deepseek:deepseek-chat")
  end

  test "propagates missing CLI and missing provider credential errors cleanly without crashing",
       %{tmp_root: tmp_root, workspace: workspace, thread: thread} do
    fake_home = Path.join(tmp_root, "empty_home")
    File.mkdir_p!(fake_home)
    Threads.subscribe_thread(thread.id)

    # 1. Missing pi CLI
    assert {:ok, _pid} =
             Runtime.run_implementation(
               thread,
               "Fix failing test",
               workspace: workspace,
               home: fake_home,
               find_executable: fn _ -> nil end,
               executable_file?: fn _ -> false end
             )

    tid = thread.id
    assert_receive {:planner_status, ^tid, :error}, 2_000
    wait_until(fn -> not Runtime.planner_active?(tid) end)

    err1 = Threads.list_messages(tid) |> Enum.filter(&(&1.kind == "error")) |> List.last()
    assert err1.role == "builder"
    assert err1.body =~ "Builder CLI `pi` was not found"
    assert err1.metadata["implementation_task"] == true

    # 2. Fake pi present, but SubQ API key missing for a subq builder model
    local_bin = Path.join(fake_home, ".local/bin")
    File.mkdir_p!(local_bin)
    fake_pi = Path.join(local_bin, "pi")
    File.write!(fake_pi, "#!/bin/sh\necho should-not-run\n")
    File.chmod!(fake_pi, 0o755)

    assert {:ok, _pid} =
             Runtime.run_implementation(
               thread,
               "Fix failing test",
               workspace: workspace,
               builder_model: "subq/subq-savant-1.5",
               home: fake_home,
               find_executable: fn _ -> nil end,
               credential_store: {:local_file, Path.join(fake_home, "creds.json")},
               pi_auth_path: Path.join(fake_home, "auth.json"),
               pi_models_path: Path.join(fake_home, "models.json"),
               get_env: fn _ -> nil end
             )

    assert_receive {:planner_status, ^tid, :error}, 2_000
    wait_until(fn -> not Runtime.planner_active?(tid) end)

    err2 = Threads.list_messages(tid) |> Enum.filter(&(&1.kind == "error")) |> List.last()
    assert err2.role == "builder"
    assert err2.body =~ "SUBQ_API_KEY"
    assert err2.body =~ "Open Accounts & Credentials"

    # 3. With SubQ API key configured, pi receives SUBQ_API_KEY in env and redacts it if echoed
    creds_file = Path.join(fake_home, "creds.json")

    cred_opts = [
      credential_store: {:local_file, creds_file},
      pi_auth_path: Path.join(fake_home, "auth.json"),
      pi_models_path: Path.join(fake_home, "models.json"),
      get_env: fn _ -> nil end
    ]

    {:ok, :local_file} = Credentials.put_key(:subq, "subq-secret-token-42", cred_opts)
    File.write!(fake_pi, "#!/bin/sh\necho \"done with $SUBQ_API_KEY\"\n")
    File.chmod!(fake_pi, 0o755)

    assert {:ok, _pid} =
             Runtime.run_implementation(
               thread,
               "Run verification",
               Keyword.merge(cred_opts,
                 workspace: workspace,
                 builder_model: "subq/subq-savant-1.5",
                 home: fake_home,
                 find_executable: fn _ -> nil end
               )
             )

    assert_receive {:planner_status, ^tid, :completed}, 2_000
    wait_until(fn -> not Runtime.planner_active?(tid) end)

    chat =
      Threads.list_messages(tid)
      |> Enum.filter(&(&1.kind == "chat" and &1.role == "builder"))
      |> List.last()

    assert chat.body =~ "done with [REDACTED]"
    refute chat.body =~ "subq-secret-token-42"
  end

  defp wait_until(fun, attempts \\ 100) do
    if fun.() do
      :ok
    else
      if attempts <= 0 do
        flunk("condition not met before timeout")
      else
        Process.sleep(20)
        wait_until(fun, attempts - 1)
      end
    end
  end
end
