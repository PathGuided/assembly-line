defmodule FactoryHarnessUiWeb.WorkspaceReposLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Threads, Workspaces}

  setup do
    tmp = Path.join(System.tmp_dir!(), "fhui-repos-live-#{System.unique_integer([:positive])}")
    state_dir = Path.join(tmp, "state")
    File.mkdir_p!(state_dir)

    prev_state = Application.get_env(:factory_harness_ui, :state_dir)
    prev_env = Application.get_env(:factory_harness_ui, :local_env_opts)

    Application.put_env(:factory_harness_ui, :state_dir, state_dir)

    Application.put_env(:factory_harness_ui, :local_env_opts,
      probe_github: false,
      executable_file?: fn _ -> false end,
      find_executable: fn _ -> nil end
    )

    on_exit(fn ->
      File.rm_rf!(tmp)

      if prev_state,
        do: Application.put_env(:factory_harness_ui, :state_dir, prev_state),
        else: Application.delete_env(:factory_harness_ui, :state_dir)

      if prev_env,
        do: Application.put_env(:factory_harness_ui, :local_env_opts, prev_env),
        else: Application.delete_env(:factory_harness_ui, :local_env_opts)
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
      File.write!(Path.join(dir, "README.md"), "# Modified\n")
    end

    dir
  end

  defp count_solid_ctas(html) do
    length(Regex.scan(~r/\bbg-cta\b[^"]*\btext-white\b|\btext-white\b[^"]*\bbg-cta\b/, html))
  end

  test "Settings -> Repositories renders statuses, single CTA, zero inline styles, and supports add/replace/remove",
       %{conn: conn, tmp: tmp} do
    active_repo =
      init_git_repo!(Path.join(tmp, "harbor-core"),
        branch: "main",
        remote: "git@github.com:acme/harbor-core.git"
      )

    missing_repo = Path.join(tmp, "legacy-billing")
    replacement_repo = init_git_repo!(Path.join(tmp, "billing-v2"), branch: "main", dirty?: true)
    extra_repo = init_git_repo!(Path.join(tmp, "harbor-docs"), branch: "main")

    {:ok, ws} =
      Workspaces.create_workspace(%{
        name: "Harbor",
        repo_paths: [active_repo, missing_repo]
      })

    {:ok, open_thread} =
      Threads.create_thread(ws, %{title: "Legacy Invoice Fix", repo_path: missing_repo})

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/repositories")

    assert has_element?(view, "#sidebar-repositories-link[aria-current='page']")
    assert html =~ "harbor-core"
    assert html =~ "Clean · main"
    assert html =~ "git@github.com:acme/harbor-core.git"
    assert html =~ "legacy-billing"
    assert html =~ "Missing on disk"
    assert html =~ "1 active thread"
    assert count_solid_ctas(html) == 1
    assert length(Regex.scan(~r/<h1\b/, html)) == 1
    refute html =~ ~r/\bstyle=/

    # Adding a non-existent path shows inline validation error
    view
    |> form("#add-repo-form", %{"repo" => %{"path" => Path.join(tmp, "nope")}})
    |> render_submit()

    assert has_element?(view, "#add-repo-error")
    assert render(view) =~ "does not exist on disk"

    # Adding an already-linked path shows duplicate error
    view
    |> form("#add-repo-form", %{"repo" => %{"path" => active_repo}})
    |> render_submit()

    assert render(view) =~ "already linked"

    # Adding a valid repo appends it and shows square-rail inline feedback
    view
    |> form("#add-repo-form", %{"repo" => %{"path" => extra_repo}})
    |> render_submit()

    added_html = render(view)
    assert has_element?(view, "#workspace-repos-feedback")
    assert added_html =~ "harbor-docs"
    assert Workspaces.get_workspace!(ws.id).repo_paths == [active_repo, missing_repo, extra_repo]

    # Open inline Replace on missing_repo (index 1) -> sole solid CTA moves to Save replacement
    view |> element("#repo-replace-toggle-1") |> render_click()
    replace_open_html = render(view)
    assert has_element?(view, "#replace-repo-panel")
    assert replace_open_html =~ "Retarget 1 open thread to the new repository"
    assert count_solid_ctas(replace_open_html) == 1

    # Submit replacement with retarget checked
    view
    |> form("#replace-repo-form", %{
      "replace" => %{
        "old_path" => missing_repo,
        "new_path" => replacement_repo,
        "retarget_threads" => "true"
      }
    })
    |> render_submit()

    replaced_html = render(view)
    refute has_element?(view, "#replace-repo-panel")
    assert replaced_html =~ "Replaced legacy-billing with billing-v2. Retargeted 1 open thread."
    assert replaced_html =~ "Uncommitted changes · main"

    assert Workspaces.get_workspace!(ws.id).repo_paths == [
             active_repo,
             replacement_repo,
             extra_repo
           ]

    assert Threads.get_thread!(open_thread.id).repo_path == replacement_repo

    # Removing a repo with 0 active threads (extra_repo at index 2) removes immediately
    view |> element("#repo-remove-btn-2") |> render_click()
    assert Workspaces.get_workspace!(ws.id).repo_paths == [active_repo, replacement_repo]

    # Removing a repo with 1 active thread (replacement_repo at index 1) prompts inline confirmation
    view |> element("#repo-remove-btn-1") |> render_click()
    assert has_element?(view, "#confirm-remove-repo-panel")
    assert render(view) =~ "1 open thread points to"
    assert render(view) =~ "retarget notice"

    view |> element("#confirm-remove-repo-btn") |> render_click()
    refute has_element?(view, "#confirm-remove-repo-panel")
    assert Workspaces.get_workspace!(ws.id).repo_paths == [active_repo]

    # Last remaining repo has Remove disabled with non-dimmed explanation
    assert has_element?(view, "#repo-remove-btn-0[disabled]")
    assert has_element?(view, "#repo-last-hint-0")
  end

  test "thread retarget banner appears for removed or missing repo and retargets cleanly", %{
    conn: conn,
    tmp: tmp
  } do
    active_repo = init_git_repo!(Path.join(tmp, "harbor-next"))
    archived_repo = init_git_repo!(Path.join(tmp, "harbor-legacy"))

    {:ok, ws} =
      Workspaces.create_workspace(%{
        name: "Harbor",
        repo_paths: [active_repo, archived_repo]
      })

    {:ok, thread} =
      Threads.create_thread(ws, %{title: "Audit Log", repo_path: archived_repo})

    # Healthy thread has no retarget banner
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    refute has_element?(view, "#thread-repo-retarget-banner")

    # Remove archived_repo from workspace -> banner appears live via PubSub!
    {:ok, _updated_ws} = Workspaces.remove_repo_path(ws, archived_repo)

    banner_html = render(view)
    assert has_element?(view, "#thread-repo-retarget-banner")
    assert banner_html =~ "This thread points to harbor-legacy, which is no longer bound"
    assert has_element?(view, "#thread-banner-manage-repos-link")

    # Banner uses square-rail border-l-[3px] with zero rounded-*
    banner_el = view |> element("#thread-repo-retarget-banner") |> render()
    assert banner_el =~ "border-l-[3px]"
    refute banner_el =~ ~r/id="thread-repo-retarget-banner"[^>]*rounded-/

    # Submit retarget -> updates thread and clears banner
    view
    |> form("#thread-repo-retarget-form", %{"repo_path" => active_repo})
    |> render_submit()

    refute has_element?(view, "#thread-repo-retarget-banner")
    assert Threads.get_thread!(thread.id).repo_path == active_repo

    # Deleting directory on disk also triggers the banner on load
    File.rm_rf!(active_repo)
    {:ok, view2, html2} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    assert has_element?(view2, "#thread-repo-retarget-banner")
    assert html2 =~ "harbor-next"
    assert html2 =~ "missing on disk"

    # Clicking Manage repositories navigates to /workspaces/:id/repositories
    view2 |> element("#thread-banner-manage-repos-link") |> render_click()
    assert_patch(view2, ~p"/workspaces/#{ws.id}/repositories")
  end

  test "#general thread does not show retarget banner and links to Workspace repositories", %{
    conn: conn,
    tmp: tmp
  } do
    missing_repo = Path.join(tmp, "gone-repo")
    {:ok, ws} = Workspaces.create_workspace(%{name: "General WS", repo_paths: [missing_repo]})

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/general")
    refute has_element?(view, "#thread-repo-retarget-banner")

    view |> element("#header-more-btn") |> render_click()
    assert has_element?(view, "#header-repositories-link")

    view |> element("#header-repositories-link") |> render_click()
    assert_patch(view, ~p"/workspaces/#{ws.id}/repositories")
  end
end
