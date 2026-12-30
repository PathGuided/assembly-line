defmodule FactoryHarnessUi.Runtime.GitPrTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{Runtime, Threads, Workspaces}
  alias FactoryHarnessUi.Threads.Run

  setup do
    tmp_root =
      Path.join(System.tmp_dir!(), "fh_ui_git_pr_test_#{System.unique_integer([:positive])}")

    bare_remote = Path.join(tmp_root, "remote.git")
    local_repo = Path.join(tmp_root, "local_repo")
    checkout_dir = Path.join(tmp_root, "checkout")
    state_dir = Path.join(tmp_root, "state")

    File.mkdir_p!(state_dir)

    prev_state_dir = Application.get_env(:factory_harness_ui, :state_dir)
    prev_gh_fun = Application.get_env(:factory_harness_ui, :gh_cmd_fun)
    Application.put_env(:factory_harness_ui, :state_dir, state_dir)

    on_exit(fn ->
      if prev_state_dir do
        Application.put_env(:factory_harness_ui, :state_dir, prev_state_dir)
      else
        Application.delete_env(:factory_harness_ui, :state_dir)
      end

      if prev_gh_fun do
        Application.put_env(:factory_harness_ui, :gh_cmd_fun, prev_gh_fun)
      else
        Application.delete_env(:factory_harness_ui, :gh_cmd_fun)
      end

      File.rm_rf!(tmp_root)
    end)

    # Create bare remote + local repo + isolated run checkout
    {_, 0} = System.cmd("git", ["init", "--bare", bare_remote], stderr_to_stdout: true)
    {_, 0} = System.cmd("git", ["init", "-b", "main", local_repo], stderr_to_stdout: true)
    {_, 0} = System.cmd("git", ["-C", local_repo, "config", "user.name", "Local Dev"])
    {_, 0} = System.cmd("git", ["-C", local_repo, "config", "user.email", "dev@example.com"])

    File.write!(Path.join(local_repo, "app.txt"), "line 1\nline 2\nline 3\n")
    {_, 0} = System.cmd("git", ["-C", local_repo, "add", "."])
    {_, 0} = System.cmd("git", ["-C", local_repo, "commit", "-m", "Initial commit"])
    {_, 0} = System.cmd("git", ["-C", local_repo, "remote", "add", "origin", bare_remote])

    {_, 0} =
      System.cmd("git", ["-C", local_repo, "push", "-u", "origin", "main"],
        stderr_to_stdout: true
      )

    {start_commit, 0} = System.cmd("git", ["-C", local_repo, "rev-parse", "HEAD"])
    start_commit = String.trim(start_commit)

    # Clone local_repo into checkout_dir just like RunServer does
    {_, 0} =
      System.cmd("git", ["clone", "--no-hardlinks", local_repo, checkout_dir],
        stderr_to_stdout: true
      )

    {:ok, workspace} = Workspaces.create_workspace(%{name: "PR WS", repo_paths: [local_repo]})

    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Improve app output",
        slug: "improve-app-output",
        repo_path: local_repo
      })

    {:ok, run} =
      Threads.create_run(thread, %{
        checkout_dir: checkout_dir,
        status: "finished",
        cost_usd: 0.1234,
        result_json: %{"outcome" => "finished", "start_commit" => start_commit}
      })

    %{
      bare_remote: bare_remote,
      local_repo: local_repo,
      checkout_dir: checkout_dir,
      workspace: workspace,
      thread: thread,
      run: run
    }
  end

  test "diff_summary captures modified tracked files and untracked new files accurately", %{
    local_repo: local_repo,
    checkout_dir: checkout_dir,
    run: run
  } do
    # Modify tracked file (-1 line, +2 lines) and add untracked file (+2 lines)
    File.write!(Path.join(checkout_dir, "app.txt"), "line 1\nline 2 updated\nline 3\nline 4\n")
    File.write!(Path.join(checkout_dir, "new_feature.ex"), "defmodule NewFeature do\nend\n")

    assert {:ok, %{files: files, raw: raw}} = Runtime.diff_summary(run)

    by_path = Map.new(files, &{&1.path, &1})
    assert by_path["app.txt"] == %{path: "app.txt", additions: 2, deletions: 1}
    assert by_path["new_feature.ex"] == %{path: "new_feature.ex", additions: 2, deletions: 0}

    assert raw =~ "diff --git a/app.txt b/app.txt"
    assert raw =~ "+line 2 updated"
    assert raw =~ "-line 2"
    assert raw =~ "diff --git a/new_feature.ex b/new_feature.ex"
    assert raw =~ "+defmodule NewFeature do"

    # Original local repo untouched
    {local_status, 0} = System.cmd("git", ["-C", local_repo, "status", "--porcelain"])
    assert local_status == ""
  end

  test "review includes both committed and pending files", %{checkout_dir: dir, run: run} do
    File.write!(Path.join(dir, "app.txt"), "in commit\n")

    {_, 0} =
      System.cmd("git", [
        "-C",
        dir,
        "-c",
        "user.name=Test",
        "-c",
        "user.email=test@example.com",
        "commit",
        "-am",
        "Update app"
      ])

    File.write!(Path.join(dir, "pending.txt"), "still pending\n")
    assert {:ok, %{files: files, raw: raw}} = Runtime.diff_summary(run)
    assert Enum.sort(Enum.map(files, & &1.path)) == ["app.txt", "pending.txt"]
    assert raw =~ "+in commit"
    assert raw =~ "+still pending"
  end

  test "a missing upstream cannot send a PR branch to the source checkout",
       %{local_repo: source, checkout_dir: dir, thread: thread, run: run} do
    {_, 0} = System.cmd("git", ["-C", source, "remote", "remove", "origin"])
    File.write!(Path.join(dir, "pending.txt"), "change")

    assert {:error, :missing_upstream} =
             Runtime.open_pr(thread, run, gh_cmd_fun: fn _, _ -> flunk("unexpected PR") end)

    assert {"", 0} = System.cmd("git", ["-C", source, "branch", "--list", "spec/*"])
  end

  test "open_pr creates spec/<slug> branch, commits, pushes to bare remote, runs gh, updates thread & broadcasts",
       %{
         bare_remote: bare_remote,
         local_repo: local_repo,
         checkout_dir: checkout_dir,
         workspace: workspace,
         thread: thread,
         run: run
       } do
    File.write!(Path.join(checkout_dir, "app.txt"), "line 1\nline 2 improved\nline 3\n")
    File.write!(Path.join(checkout_dir, "CHANGELOG.md"), "- Improved app output\n")

    test_pid = self()
    Threads.subscribe_thread(thread.id)
    Workspaces.subscribe(workspace.id)

    gh_shim = fn args, opts ->
      send(test_pid, {:gh_called, args, opts})
      {"https://github.com/PathGuided/demo/pull/42\n", 0}
    end

    assert {:ok, %{url: url, number: 42, branch: "spec/improve-app-output"}} =
             Runtime.open_pr(thread, run,
               title: "Improve app output",
               body: "Automated PR body",
               gh_cmd_fun: gh_shim
             )

    assert url == "https://github.com/PathGuided/demo/pull/42"

    # Verify gh args and working directory
    assert_receive {:gh_called, gh_args, gh_opts}

    assert gh_args == [
             "pr",
             "create",
             "--title",
             "Improve app output",
             "--body",
             "Automated PR body",
             "--head",
             "spec/improve-app-output"
           ]

    assert Keyword.fetch!(gh_opts, :cd) == checkout_dir

    # Verify branch was pushed to the real bare remote (NOT just local_repo!)
    {remote_heads, 0} =
      System.cmd("git", ["ls-remote", "--heads", bare_remote, "spec/improve-app-output"])

    assert remote_heads =~ "refs/heads/spec/improve-app-output"

    # Verify thread state updated
    updated_thread = Threads.get_thread!(thread.id)
    assert updated_thread.status == "pr_open"
    assert updated_thread.pr_url == url
    assert updated_thread.pr_number == 42

    # Verify PR message created
    assert [pr_msg] = Threads.list_messages(thread.id)
    assert pr_msg.kind == "pr"
    assert pr_msg.metadata["url"] == url
    assert pr_msg.metadata["number"] == 42
    assert pr_msg.metadata["branch"] == "spec/improve-app-output"

    # Verify PubSub broadcasts
    thread_id = thread.id
    workspace_id = workspace.id
    assert_received {:thread_updated, ^thread_id}
    assert_received {:workspace_updated, ^workspace_id}

    # Diff summary still reflects committed changes against start_commit!
    assert {:ok, %{files: committed_files}} = Runtime.diff_summary(run)
    assert Enum.any?(committed_files, &(&1.path == "CHANGELOG.md"))

    # Local repo still completely untouched
    {local_status, 0} = System.cmd("git", ["-C", local_repo, "status", "--porcelain"])
    assert local_status == ""
  end

  test "returns errors cleanly for missing checkout, no changes, or gh failure", %{
    checkout_dir: checkout_dir,
    thread: thread,
    run: run
  } do
    missing_run = %Run{id: 999, thread_id: thread.id, checkout_dir: "/nonexistent/path"}
    assert {:error, :checkout_not_found} = Runtime.diff_summary(missing_run)
    assert {:error, :checkout_not_found} = Runtime.open_pr(thread, missing_run)

    # No changes in checkout -> :no_changes
    assert {:error, :no_changes} =
             Runtime.open_pr(thread, run, gh_cmd_fun: fn _args, _opts -> {"", 0} end)

    # With changes, gh failure propagates cleanly
    File.write!(Path.join(checkout_dir, "extra.txt"), "hello\n")

    assert {:error, {:gh_failed, 1, "not authenticated"}} =
             Runtime.open_pr(thread, run,
               gh_cmd_fun: fn _args, _opts -> {"not authenticated\n", 1} end
             )
  end

  test "checkout_info inspects isolated clone, git worktree, and missing checkouts read-only", %{
    local_repo: local_repo,
    checkout_dir: checkout_dir,
    thread: thread,
    run: run
  } do
    # Isolated clone (.git directory)
    info = Runtime.checkout_info(run, thread)
    assert info.exists? == true
    assert info.isolation == "isolated_clone"
    assert info.branch == "main"
    assert is_binary(info.start_commit) and String.length(info.start_commit) in 7..8
    assert info.target_pr_branch == "spec/improve-app-output"
    assert info.checkout_dir == checkout_dir

    # Without thread -> target_pr_branch is nil
    assert Runtime.checkout_info(run).target_pr_branch == nil

    # Real git worktree (.git file)
    wt_dir = Path.join(Path.dirname(checkout_dir), "wt-checkout")

    {_, 0} =
      System.cmd("git", ["-C", local_repo, "worktree", "add", "-b", "wt-branch", wt_dir],
        stderr_to_stdout: true
      )

    wt_run = %Run{checkout_dir: wt_dir, result_json: %{}}
    wt_info = Runtime.checkout_info(wt_run, thread)
    assert wt_info.exists? == true
    assert wt_info.isolation == "worktree"
    assert wt_info.branch == "wt-branch"
    assert is_binary(wt_info.start_commit) and String.length(wt_info.start_commit) in 7..8
    assert wt_info.target_pr_branch == "spec/improve-app-output"
    assert wt_info.checkout_dir == wt_dir

    # Missing checkout directory & nil run are safe
    missing_info =
      Runtime.checkout_info(%Run{checkout_dir: "/nonexistent/checkout", result_json: %{}}, thread)

    assert missing_info == %{
             exists?: false,
             isolation: "missing",
             branch: nil,
             start_commit: nil,
             target_pr_branch: "spec/improve-app-output",
             checkout_dir: "/nonexistent/checkout"
           }

    assert Runtime.checkout_info(nil, thread) == %{
             exists?: false,
             isolation: "missing",
             branch: nil,
             start_commit: nil,
             target_pr_branch: "spec/improve-app-output",
             checkout_dir: nil
           }
  end

  test "open_pr rejects blocked runs by default and succeeds with allow_blocked: true", %{
    bare_remote: bare_remote,
    checkout_dir: checkout_dir,
    thread: thread,
    run: run
  } do
    File.write!(Path.join(checkout_dir, "blocked_change.txt"), "partial progress\n")

    {:ok, blocked_run} =
      Threads.update_run(run, %{
        status: "blocked",
        error_message: "Budget reached before review",
        result_json:
          Map.merge(run.result_json || %{}, %{"outcome" => "blocked", "reviewed" => false})
      })

    # Strict default rejects blocked runs
    assert {:error, :invalid_run} =
             Runtime.open_pr(thread, blocked_run,
               gh_cmd_fun: fn _args, _opts ->
                 flunk("gh should not be called without allow_blocked")
               end
             )

    test_pid = self()

    gh_shim = fn args, _opts ->
      send(test_pid, {:gh_args, args})
      {"https://github.com/PathGuided/demo/pull/99\n", 0}
    end

    # Explicit allow_blocked: true succeeds and publishes branch to remote
    assert {:ok,
            %{
              url: "https://github.com/PathGuided/demo/pull/99",
              number: 99,
              branch: "spec/improve-app-output"
            }} =
             Runtime.open_pr(thread, blocked_run, allow_blocked: true, gh_cmd_fun: gh_shim)

    assert_receive {:gh_args, args}
    body_idx = Enum.find_index(args, &(&1 == "--body")) + 1
    assert Enum.at(args, body_idx) =~ "blocked run"

    {remote_heads, 0} =
      System.cmd("git", ["ls-remote", "--heads", bare_remote, "spec/improve-app-output"])

    assert remote_heads =~ "refs/heads/spec/improve-app-output"

    updated_thread = Threads.get_thread!(thread.id)
    assert updated_thread.status == "pr_open"
    assert updated_thread.pr_number == 99

    assert [pr_msg] = Threads.list_messages(thread.id)
    assert pr_msg.kind == "pr"
    assert pr_msg.metadata["allow_blocked"] == true
  end
end
