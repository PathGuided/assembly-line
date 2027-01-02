defmodule FactoryHarnessUi.WorkspacesReposTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{Threads, Workspaces}
  alias FactoryHarnessUi.Threads.Thread
  alias FactoryHarnessUi.Workspaces.Workspace

  setup do
    tmp = Path.join(System.tmp_dir!(), "fhui-ws-repos-#{System.unique_integer([:positive])}")
    state_dir = Path.join(tmp, "state")
    File.mkdir_p!(state_dir)

    prev_state = Application.get_env(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, state_dir)

    on_exit(fn ->
      File.rm_rf!(tmp)

      if prev_state do
        Application.put_env(:factory_harness_ui, :state_dir, prev_state)
      else
        Application.delete_env(:factory_harness_ui, :state_dir)
      end
    end)

    %{tmp: tmp}
  end

  defp init_git_repo!(dir, opts \\ []) do
    File.mkdir_p!(dir)
    branch = Keyword.get(opts, :branch, "main")
    remote = Keyword.get(opts, :remote)
    dirty? = Keyword.get(opts, :dirty?, false)

    {_, 0} = System.cmd("git", ["-C", dir, "init", "-b", branch], stderr_to_stdout: true)
    {_, 0} = System.cmd("git", ["-C", dir, "config", "user.email", "test@example.com"])
    {_, 0} = System.cmd("git", ["-C", dir, "config", "user.name", "Test User"])
    File.write!(Path.join(dir, "README.md"), "# Repo\n")
    {_, 0} = System.cmd("git", ["-C", dir, "add", "."], stderr_to_stdout: true)
    {_, 0} = System.cmd("git", ["-C", dir, "commit", "-m", "init"], stderr_to_stdout: true)

    if is_binary(remote) do
      {_, 0} = System.cmd("git", ["-C", dir, "remote", "add", "origin", remote])
    end

    if dirty? do
      File.write!(Path.join(dir, "README.md"), "# Repo modified\n")
    end

    dir
  end

  # mix test --only repo_safety test/factory_harness_ui/workspaces_repos_test.exs
  @tag :repo_safety
  test "repository status excludes origin credentials and URL parameters", %{tmp: tmp} do
    path =
      init_git_repo!(Path.join(tmp, "private"),
        remote: "https://user:example@git.example.org:8443/team/project.git?token=sample#ref"
      )

    {:ok, ws} = Workspaces.create_workspace(%{name: "Private", repo_paths: [path]})

    assert [%{remote_url: "https://git.example.org:8443/team/project.git"}] =
             Workspaces.list_repo_statuses(ws)
  end

  @tag :repo_safety
  test "oversized Git status output is never reported as clean", %{tmp: tmp} do
    path = init_git_repo!(Path.join(tmp, "many-changes"))
    # Exceed the bounded status reader with untracked files at the repository root.
    for i <- 1..1400, do: File.touch!(Path.join(path, "#{i}-" <> String.duplicate("a", 190)))
    {:ok, ws} = Workspaces.create_workspace(%{name: "Large", repo_paths: [path]})

    assert [%{git_repo?: true, dirty?: nil}] = Workspaces.list_repo_statuses(ws)
  end

  @tag :repo_safety
  test "an active run prevents the entire replacement until retargeting is disabled", %{tmp: tmp} do
    old = Path.join(tmp, "old")
    new = Path.join(tmp, "new")
    File.mkdir_p!(new)
    {:ok, ws} = Workspaces.create_workspace(%{name: "Running", repo_paths: [old]})
    {:ok, idle} = Threads.create_thread(ws, %{title: "Idle"})
    {:ok, busy} = Threads.create_thread(ws, %{title: "Busy"})
    {:ok, _run} = Threads.create_run(busy, %{checkout_dir: tmp, run_dir: tmp, status: "working"})

    assert {:error, :run_active} = Workspaces.replace_repo_path(ws, old, new)
    assert Workspaces.get_workspace!(ws.id).repo_paths == [old]
    assert Threads.get_thread!(idle.id).repo_path == old
    assert Threads.get_thread!(busy.id).repo_path == old

    assert {:ok, _, 0} = Workspaces.replace_repo_path(ws, old, new, retarget_threads: false)
    assert Threads.get_thread!(busy.id).repo_path == old
  end

  @tag :repo_safety
  test "local path edits cannot change a workspace linked since the page loaded", %{tmp: tmp} do
    old = Path.join(tmp, "one")
    paths = [old, Path.join(tmp, "two")]
    {:ok, ws} = Workspaces.create_workspace(%{name: "Shared", repo_paths: paths})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Shared thread"})

    ws
    |> Ecto.Changeset.change(sync_mode: "linked", repo_bindings: %{"one" => old})
    |> Repo.update!()

    assert {:error, :linked_workspace} = Workspaces.add_repo_path(ws, tmp)
    assert {:error, :linked_workspace} = Workspaces.replace_repo_path(ws, old, tmp)
    assert {:error, :linked_workspace} = Workspaces.remove_repo_path(ws, old)
    assert Workspaces.get_workspace!(ws.id).repo_paths == paths
    assert Threads.get_thread!(thread.id).repo_path == old
  end

  describe "Workspaces.list_repo_statuses/1" do
    test "reports git health, missing directories, and open/total thread counts safely", %{
      tmp: tmp
    } do
      clean_repo =
        init_git_repo!(Path.join(tmp, "billing-api"),
          branch: "main",
          remote: "git@github.com:acme/billing-api.git"
        )

      dirty_repo =
        init_git_repo!(Path.join(tmp, "billing-web"),
          branch: "develop",
          dirty?: true
        )

      plain_dir = Path.join(tmp, "docs-folder")
      File.mkdir_p!(plain_dir)
      missing_dir = Path.join(tmp, "archived-legacy")

      {:ok, ws} =
        Workspaces.create_workspace(%{
          name: "Harbor",
          repo_paths: [clean_repo, dirty_repo, plain_dir, missing_dir]
        })

      {:ok, _general} = Threads.ensure_general_thread(ws)
      {:ok, _t1} = Threads.create_thread(ws, %{title: "API Auth", repo_path: clean_repo})
      {:ok, t2} = Threads.create_thread(ws, %{title: "API Old", repo_path: clean_repo})
      {:ok, _archived} = Threads.archive_thread(t2)
      {:ok, _t3} = Threads.create_thread(ws, %{title: "Legacy Fix", repo_path: missing_dir})

      statuses = Workspaces.list_repo_statuses(ws)
      assert length(statuses) == 4

      [s_clean, s_dirty, s_plain, s_missing] = statuses

      assert s_clean.path == clean_repo
      assert s_clean.basename == "billing-api"
      assert s_clean.exists? == true
      assert s_clean.git_repo? == true
      assert s_clean.branch == "main"
      assert s_clean.remote_url == "git@github.com:acme/billing-api.git"
      assert s_clean.dirty? == false
      assert s_clean.active_thread_count == 1
      assert s_clean.total_thread_count == 2

      assert s_dirty.path == dirty_repo
      assert s_dirty.exists? == true
      assert s_dirty.git_repo? == true
      assert s_dirty.branch == "develop"
      assert s_dirty.remote_url == nil
      assert s_dirty.dirty? == true
      assert s_dirty.active_thread_count == 0
      assert s_dirty.total_thread_count == 0

      assert s_plain.path == plain_dir
      assert s_plain.exists? == true
      assert s_plain.git_repo? == false
      assert s_plain.branch == nil
      assert s_plain.dirty? == false

      assert s_missing.path == missing_dir
      assert s_missing.basename == "archived-legacy"
      assert s_missing.exists? == false
      assert s_missing.git_repo? == false
      assert s_missing.branch == nil
      assert s_missing.remote_url == nil
      assert s_missing.dirty? == false
      assert s_missing.active_thread_count == 1
      assert s_missing.total_thread_count == 1
    end
  end

  describe "Workspaces.add_repo_path/2" do
    test "normalizes and adds an existing directory and rejects duplicates or invalid paths", %{
      tmp: tmp
    } do
      repo1 = init_git_repo!(Path.join(tmp, "repo-one"))
      repo2 = init_git_repo!(Path.join(tmp, "repo-two"))
      missing = Path.join(tmp, "does-not-exist")

      {:ok, ws} = Workspaces.create_workspace(%{name: "Add Test", repo_paths: [repo1]})

      assert {:error, :blank_path} = Workspaces.add_repo_path(ws, "   ")
      assert {:error, :not_a_directory} = Workspaces.add_repo_path(ws, missing)
      assert {:error, :already_linked} = Workspaces.add_repo_path(ws, repo1 <> "/")

      assert {:ok, %Workspace{} = updated} = Workspaces.add_repo_path(ws, "  #{repo2}/  ")
      assert updated.repo_paths == [repo1, repo2]
    end
  end

  describe "Workspaces.replace_repo_path/4" do
    test "atomically preserves position and retargets non-archived threads by default", %{
      tmp: tmp
    } do
      repo_a = init_git_repo!(Path.join(tmp, "repo-a"))
      repo_b = Path.join(tmp, "repo-b-archived")
      repo_c = init_git_repo!(Path.join(tmp, "repo-c"))
      repo_b_new = init_git_repo!(Path.join(tmp, "repo-b-v2"))

      {:ok, ws} =
        Workspaces.create_workspace(%{name: "Replace Test", repo_paths: [repo_a, repo_b, repo_c]})

      {:ok, open1} = Threads.create_thread(ws, %{title: "Open 1", repo_path: repo_b})
      {:ok, open2} = Threads.create_thread(ws, %{title: "Open 2", repo_path: repo_b})
      {:ok, archived} = Threads.create_thread(ws, %{title: "Archived", repo_path: repo_b})
      {:ok, archived} = Threads.archive_thread(archived)
      {:ok, other} = Threads.create_thread(ws, %{title: "Other", repo_path: repo_a})

      assert {:error, :not_found} = Workspaces.replace_repo_path(ws, "/nope", repo_b_new)
      assert {:error, :not_a_directory} = Workspaces.replace_repo_path(ws, repo_b, "/missing/dir")
      assert {:error, :already_linked} = Workspaces.replace_repo_path(ws, repo_b, repo_c)

      assert {:ok, updated_ws, 2} = Workspaces.replace_repo_path(ws, repo_b, repo_b_new)
      assert updated_ws.repo_paths == [repo_a, repo_b_new, repo_c]

      assert Threads.get_thread!(open1.id).repo_path == repo_b_new
      assert Threads.get_thread!(open2.id).repo_path == repo_b_new
      assert Threads.get_thread!(archived.id).repo_path == repo_b
      assert Threads.get_thread!(other.id).repo_path == repo_a
    end

    test "skips thread retargeting when retarget_threads: false", %{tmp: tmp} do
      repo_old = init_git_repo!(Path.join(tmp, "repo-old"))
      repo_new = init_git_repo!(Path.join(tmp, "repo-new"))

      {:ok, ws} = Workspaces.create_workspace(%{name: "No Retarget", repo_paths: [repo_old]})
      {:ok, open} = Threads.create_thread(ws, %{title: "Keep Old", repo_path: repo_old})

      assert {:ok, updated_ws, 0} =
               Workspaces.replace_repo_path(ws, repo_old, repo_new, retarget_threads: false)

      assert updated_ws.repo_paths == [repo_new]
      assert Threads.get_thread!(open.id).repo_path == repo_old
    end
  end

  describe "Workspaces.remove_repo_path/2" do
    test "removes repo when multiple exist and refuses removing the last repository", %{tmp: tmp} do
      repo1 = init_git_repo!(Path.join(tmp, "r1"))
      repo2 = init_git_repo!(Path.join(tmp, "r2"))

      {:ok, ws} = Workspaces.create_workspace(%{name: "Remove Test", repo_paths: [repo1, repo2]})

      assert {:error, :not_found} = Workspaces.remove_repo_path(ws, "/nonexistent")
      assert {:ok, updated} = Workspaces.remove_repo_path(ws, repo1)
      assert updated.repo_paths == [repo2]
      assert {:error, :last_repository} = Workspaces.remove_repo_path(updated, repo2)
    end
  end

  describe "Threads.retarget_repo/2" do
    test "validates workspace membership, disk existence, and active runs", %{tmp: tmp} do
      repo1 = init_git_repo!(Path.join(tmp, "t-repo-1"))
      repo2 = init_git_repo!(Path.join(tmp, "t-repo-2"))
      repo3_outside = init_git_repo!(Path.join(tmp, "outside"))
      missing_bound = Path.join(tmp, "bound-but-missing")

      {:ok, ws} =
        Workspaces.create_workspace(%{
          name: "Retarget Test",
          repo_paths: [repo1, repo2, missing_bound]
        })

      {:ok, general} = Threads.ensure_general_thread(ws)
      assert {:error, :cannot_retarget_general} = Threads.retarget_repo(general, repo2)

      {:ok, thread} = Threads.create_thread(ws, %{title: "Feature", repo_path: repo1})

      assert {:error, :repo_not_in_workspace} = Threads.retarget_repo(thread, repo3_outside)
      assert {:error, :not_a_directory} = Threads.retarget_repo(thread, missing_bound)

      {:ok, active_run} =
        Threads.create_run(thread, %{
          checkout_dir: tmp,
          run_dir: tmp,
          status: "working"
        })

      assert {:error, :run_active} = Threads.retarget_repo(thread, repo2)

      {:ok, _} = Threads.update_run(active_run, %{status: "error"})

      assert {:ok, %Thread{} = retargeted} = Threads.retarget_repo(thread, repo2)
      assert retargeted.repo_path == repo2
    end
  end
end
