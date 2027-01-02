defmodule FactoryHarnessUi.ToolboxTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{Threads, Toolbox, Workspaces}

  setup do
    tmp = Path.join(System.tmp_dir!(), "fh_toolbox_git_#{System.unique_integer([:positive])}")
    repo_main = Path.join(tmp, "alpha-repo")
    worktree_dir = Path.join(tmp, "alpha-wt-feature")
    unbound_repo = Path.join(tmp, "outside-repo")

    File.mkdir_p!(repo_main)
    File.mkdir_p!(unbound_repo)

    git!(repo_main, ["init", "-b", "main"])
    git!(repo_main, ["config", "user.email", "test@example.com"])
    git!(repo_main, ["config", "user.name", "Test User"])

    git!(repo_main, [
      "remote",
      "add",
      "origin",
      "https://alice:supersecret@github.com/PathGuided/alpha-repo.git"
    ])

    File.write!(Path.join(repo_main, "README.md"), "# Alpha\n")
    git!(repo_main, ["add", "README.md"])
    git!(repo_main, ["commit", "-m", "Initial commit"])
    git!(repo_main, ["worktree", "add", "-b", "feat/worktree-test", worktree_dir])

    on_exit(fn -> File.rm_rf!(tmp) end)

    {:ok, workspace} = Workspaces.create_workspace(%{name: "Git WS", repo_paths: [repo_main]})

    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Git Inspection",
        slug: "git-inspection",
        repo_path: repo_main
      })

    %{
      workspace: workspace,
      thread: thread,
      repo_main: repo_main,
      worktree_dir: worktree_dir,
      unbound_repo: unbound_repo
    }
  end

  test "exposes list_workspace_repos, git_status, and list_git_worktrees in conversation_tool_definitions/0" do
    names =
      Toolbox.conversation_tool_definitions()
      |> Enum.map(&get_in(&1, ["function", "name"]))

    assert "list_workspace_repos" in names
    assert "git_status" in names
    assert "list_git_worktrees" in names
  end

  test "list_workspace_repos reports bound repos, branch, existence, and sanitized remote URL", %{
    workspace: workspace,
    thread: thread,
    repo_main: repo_main
  } do
    missing_repo = Path.join(Path.dirname(repo_main), "missing-repo")
    ws = %{workspace | repo_paths: [repo_main, missing_repo]}

    assert {:ok, %{count: 2, repos: [r1, r2]}} =
             Toolbox.execute_read_tool("list_workspace_repos", %{}, %{
               workspace: ws,
               thread: thread
             })

    assert r1.name == "alpha-repo"
    assert r1.path == Path.expand(repo_main)
    assert r1.exists == true
    assert r1.branch == "main"
    assert r1.remote_url == "https://github.com/PathGuided/alpha-repo.git"
    refute r1.remote_url =~ "supersecret"

    assert r2.name == "missing-repo"
    assert r2.exists == false
    assert r2.branch == nil
    assert r2.remote_url == nil
  end

  # mix test test/factory_harness_ui/toolbox_test.exs --only nested_repo
  @tag :nested_repo
  test "inspection of a bound subdirectory never reports its enclosing checkout",
       %{workspace: workspace, thread: thread, repo_main: repo} do
    nested = Path.join(repo, "nested")
    File.mkdir_p!(nested)
    ctx = %{workspace: %{workspace | repo_paths: [nested]}, thread: %{thread | repo_path: nested}}

    assert {:ok, %{repos: [%{branch: nil, remote_url: nil}]}} =
             Toolbox.execute_read_tool("list_workspace_repos", %{}, ctx)

    assert {:error, :git_failed} = Toolbox.execute_read_tool("git_status", %{}, ctx)
    assert {:error, :git_failed} = Toolbox.execute_read_tool("list_git_worktrees", %{}, ctx)
  end

  test "git_status inspects clean and dirty states and rejects unbound repos", %{
    workspace: workspace,
    thread: thread,
    repo_main: repo_main
  } do
    ctx = %{workspace: workspace, thread: thread}

    assert {:ok, status} = Toolbox.execute_read_tool("git_status", %{"repo" => "alpha-repo"}, ctx)
    assert status.repo == "alpha-repo"
    assert status.branch =~ "main"
    assert status.clean == true
    assert status.entries == []

    File.write!(Path.join(repo_main, "untracked.txt"), "hello\n")

    assert {:ok, dirty} = Toolbox.execute_read_tool("git_status", %{}, ctx)
    assert dirty.clean == false
    assert Enum.any?(dirty.entries, &String.contains?(&1, "untracked.txt"))

    assert {:error, :repo_not_in_workspace} =
             Toolbox.execute_read_tool("git_status", %{"repo" => "outside-repo"}, ctx)
  end

  test "list_git_worktrees returns parsed porcelain worktrees and rejects unbound repos", %{
    workspace: workspace,
    thread: thread,
    repo_main: repo_main,
    worktree_dir: worktree_dir
  } do
    ctx = %{workspace: workspace, thread: thread}

    assert {:ok, result} =
             Toolbox.execute_read_tool("list_git_worktrees", %{"repo" => "alpha-repo"}, ctx)

    assert result.repo == "alpha-repo"
    assert result.count == 2

    branches = Enum.map(result.worktrees, & &1.branch)
    paths = Enum.map(result.worktrees, & &1.path)

    assert "main" in branches
    assert "feat/worktree-test" in branches
    assert Enum.any?(paths, &String.ends_with?(&1, Path.basename(repo_main)))
    assert Enum.any?(paths, &String.ends_with?(&1, Path.basename(worktree_dir)))

    assert {:error, :repo_not_in_workspace} =
             Toolbox.execute_read_tool("list_git_worktrees", %{"repo" => "outside-repo"}, ctx)
  end

  defp git!(dir, args) do
    {out, 0} = System.cmd("git", args, cd: dir, stderr_to_stdout: true)
    out
  end
end
