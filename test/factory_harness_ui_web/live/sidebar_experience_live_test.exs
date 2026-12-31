defmodule FactoryHarnessUiWeb.SidebarExperienceLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Epics, Repo, Threads, Workspaces}
  alias FactoryHarnessUi.Threads.Thread

  defp init_temp_git_repo(name) do
    dir = Path.join(System.tmp_dir!(), "pal_sidebar_git_#{name}_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    {_, 0} = System.cmd("git", ["init", "-q", "-b", "main"], cd: dir)
    {_, 0} = System.cmd("git", ["config", "user.email", "dev@example.com"], cd: dir)
    {_, 0} = System.cmd("git", ["config", "user.name", "Dev"], cd: dir)
    File.write!(Path.join(dir, "README.md"), "# Demo\n")
    {_, 0} = System.cmd("git", ["add", "."], cd: dir)
    {_, 0} = System.cmd("git", ["commit", "-q", "-m", "init"], cd: dir)
    on_exit(fn -> File.rm_rf(dir) end)
    dir
  end

  test "renders uniform # channels with automatic type prefixes without double-prefixing", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Factory UI", repo_paths: ["/tmp/demo"]})
    {:ok, t_spec} = Threads.create_thread(ws, %{title: "Voice Readback", slug: "app-voice", thread_type: "spec"})
    {:ok, _t_prefixed} = Threads.create_thread(ws, %{title: "Already Prefixed", slug: "spec-already", thread_type: "spec"})
    {:ok, _t_research} = Threads.create_thread(ws, %{title: "NPM Org", slug: "npm-org", thread_type: "research"})
    {:ok, _t_design} = Threads.create_thread(ws, %{title: "PAL Shell", slug: "pal-shell", thread_type: "design"})

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{t_spec.id}")
    sidebar = view |> element("#left-sidebar") |> render()

    assert sidebar =~ "spec-"
    assert sidebar =~ "app-voice"
    assert sidebar =~ "research-"
    assert sidebar =~ "npm-org"
    assert sidebar =~ "design-"
    assert sidebar =~ "pal-shell"
    refute sidebar =~ "spec-spec-already"
  end

  test "tracks unread activity across threads, filters by unread, and clears dot on open", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Factory UI", repo_paths: ["/tmp/demo"]})
    {:ok, active} = Threads.create_thread(ws, %{title: "Active Spec", slug: "active-spec"})
    {:ok, other} = Threads.create_thread(ws, %{title: "Background Research", slug: "bg-research", thread_type: "research"})

    # Stamp other's last_read_at in the past and insert a newer message
    past = DateTime.add(DateTime.utc_now(), -120, :second) |> DateTime.truncate(:second)
    Repo.update!(Ecto.Changeset.change(other, last_read_at: past))
    {:ok, _msg} = Threads.create_message(other, %{role: "planner", author: "Planner", body: "Fresh findings ready."})

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{active.id}")

    assert has_element?(view, "[data-unread-dot='#{other.id}']")

    # Filter to Unread only via inline filter popover
    view |> element("#sidebar-thread-filter-btn") |> render_click()
    view |> element("#thread-type-filter-bar button", "Unread only") |> render_click()

    assert has_element?(view, "#left-sidebar", "bg-research")
    refute has_element?(view, "#left-sidebar", "active-spec")

    # Open the unread thread -> marks read and clears the unread dot
    view |> element("#left-sidebar a[href='/workspaces/#{ws.id}/threads/#{other.id}']") |> render_click()
    assert_patch(view, ~p"/workspaces/#{ws.id}/threads/#{other.id}")

    view |> element("#sidebar-clear-filter-btn") |> render_click()
    refute has_element?(view, "[data-unread-dot='#{other.id}']")

    reloaded = Repo.get!(Thread, other.id)
    assert DateTime.compare(reloaded.last_read_at, past) == :gt
  end

  test "unified settings gear opens Workspace + Local Machine sidebar and Done returns cleanly", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Factory UI", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Voice Spec", slug: "voice-spec"})

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    view |> element("#rail-settings-link") |> render_click()
    sidebar_html = view |> element("#left-sidebar") |> render()

    assert sidebar_html =~ "Settings"
    assert sidebar_html =~ "Workspace · Factory UI"
    assert sidebar_html =~ "Environment &amp; Sandbox"
    assert sidebar_html =~ "Design Systems"
    assert sidebar_html =~ "Local Machine (Global)"
    assert sidebar_html =~ "Models &amp; Role Defaults"
    assert sidebar_html =~ "Accounts &amp; API Keys"

    # Switch to Environment inside unified settings without losing Settings sidebar
    view |> element("#sidebar-environment-link") |> render_click()
    assert has_element?(view, "#left-sidebar", "Local Machine (Global)")

    # Done returns to active thread
    view |> element("#left-sidebar a", "Done") |> render_click()
    assert has_element?(view, "#left-sidebar", "Active threads")
  end

  test "global activity bell aggregates attention items across workspaces and profile popover toggles", %{conn: conn} do
    {:ok, ws1} = Workspaces.create_workspace(%{name: "Factory UI", repo_paths: ["/tmp/demo1"]})
    {:ok, ws2} = Workspaces.create_workspace(%{name: "Pi Modulator", repo_paths: ["/tmp/demo2"]})
    {:ok, t1} = Threads.create_thread(ws1, %{title: "Healthy Spec", slug: "healthy-spec"})
    {:ok, _t2} = Threads.create_thread(ws2, %{title: "Blocked Run", slug: "blocked-run", status: "waiting_decision"})

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws1.id}/threads/#{t1.id}")

    assert has_element?(view, "#rail-needs-badge", "1")

    view |> element("#rail-activity-btn") |> render_click()
    html = render(view)

    assert html =~ "Global Activity"
    assert html =~ "blocked-run"
    assert html =~ "Pi Modulator"
    assert length(Regex.scan(~r/<h1\b/, html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, html)) <= 1

    # Profile popover toggles open and closes on Escape event
    view |> element("#rail-profile-btn") |> render_click()
    assert has_element?(view, "#rail-profile-popover")
    render_click(view, "close_sidebar_popovers", %{})
    refute has_element?(view, "#rail-profile-popover")
  end

  test "inline epics keep workspace sidebar intact without swapping sidebars", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Factory UI", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Voice Spec", slug: "voice-spec"})
    {:ok, epic} = Epics.create_epic(ws, %{title: "Audio & Voice", slug: "audio-voice", goal: "Voice features"})

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    assert has_element?(view, "#left-sidebar", "Audio & Voice")
    view |> element("#left-sidebar a[href='/workspaces/#{ws.id}/epics/#{epic.slug}']") |> render_click()
    assert_patch(view, ~p"/workspaces/#{ws.id}/epics/#{epic.slug}")

    # Active threads remain right there in the sidebar — no epics_sidebar swap!
    assert has_element?(view, "#left-sidebar", "voice-spec")
    assert has_element?(view, "#left-sidebar", "Audio & Voice")
  end

  defp state(view), do: :sys.get_state(view.pid).socket.assigns

  test "returning from Files loads the latest reply and clears the selected thread's unread state",
       %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Files", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Active", slug: "active"})
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    view |> element("#sidebar-files-arch-btn") |> render_click()
    view |> element(".workspace-browser [phx-value-view=architecture]") |> render_click()
    assert state(view).browser_request.mode == :architecture
    view |> element(".workspace-browser [phx-value-view=changes]") |> render_click()
    assert state(view).browser_request.mode == :changes
    view |> element(".workspace-browser [phx-value-view=files]") |> render_click()
    {:ok, reply} = Threads.create_message(thread, %{role: "planner", author: "Planner", body: "Ready"})
    assert thread.id in state(view).unread_thread_ids

    render_click(view, "close_search")
    assert Enum.any?(state(view).messages, &(&1.id == reply.id))
    refute thread.id in state(view).unread_thread_ids
  end

  test "live activity updates the active badge and other workspaces without navigating",
       %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Local", repo_paths: ["/tmp/demo1"]})
    {:ok, other} = Workspaces.create_workspace(%{name: "Remote", repo_paths: ["/tmp/demo2"]})
    {:ok, active} = Threads.create_thread(ws, %{title: "Active", slug: "active"})
    {:ok, bg} = Threads.create_thread(other, %{title: "Background", slug: "background"})
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{active.id}")

    {:ok, _} = Threads.update_thread_status(active, "waiting_decision")
    assert state(view).global_needs_count == 1

    render_click(view, "open_activity")
    {:ok, _} = Threads.update_thread_status(bg, "waiting_decision")
    assert state(view).global_needs_count == 2
    assert other.id in state(view).unread_workspace_ids
    assert Enum.any?(state(view).global_activity_items, &(&1.id == bg.id))
  end

  test "workspace changes open the selected patch beside the thread, preserving staging",
       %{conn: conn} do
    repo_dir = init_temp_git_repo("panel")
    File.write!(Path.join(repo_dir, "README.md"), "# Demo\nStaged\n")
    {_, 0} = System.cmd("git", ["add", "README.md"], cd: repo_dir)
    File.write!(Path.join(repo_dir, "README.md"), "# Demo\nStaged\nPending\n")
    File.write!(Path.join(repo_dir, "new_file.txt"), "hello\n")

    {:ok, ws} = Workspaces.create_workspace(%{name: "Git Demo", repo_paths: [repo_dir]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Git Panel Spec", slug: "git-panel"})
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    view |> element("#sidebar-git-changes-toggle") |> render_click()
    assert %{count: 2, total_add: 3, total_del: 0} = state(view).sidebar_git_changes

    view |> element("#sidebar-git-changes-list [phx-value-group=staged]") |> render_click()
    assert %{view_mode: :thread, sidebar_mode: :diff, selected_diff_path: "README.md"} = state(view)
    assert state(view).diff_data.raw =~ "+Staged"
    refute state(view).diff_data.raw =~ "+Pending"

    view |> element("#sidebar-git-changes-list [phx-value-group=unstaged]") |> render_click()
    assert state(view).diff_data.raw =~ "+Pending"

    render_click(view, "open_workspace_view", %{"view" => "files"})
    render_click(view, "open_sidebar_git_file", %{"path" => "new_file.txt"})
    assert %{mode: :changes, target: %{change: %{group: :untracked, path: "new_file.txt"}}} =
             state(view).browser_request
  end

  test "run changes distinguish appends from additions and open from Files", %{conn: conn} do
    dir = init_temp_git_repo("run")
    File.write!(Path.join(dir, "README.md"), "# Demo\nMore\n")
    File.write!(Path.join(dir, "added.txt"), "new\n")
    {_, 0} = System.cmd("git", ["add", "added.txt"], cd: dir)
    {:ok, ws} = Workspaces.create_workspace(%{name: "Run", repo_paths: [dir]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Run", slug: "run"})
    {:ok, run} = Threads.create_run(thread, %{checkout_dir: dir, status: "finished"})
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    assert Map.new(state(view).sidebar_git_changes.files, &{&1.path, &1.status}) ==
             %{"README.md" => "M", "added.txt" => "A"}

    render_click(view, "open_workspace_view", %{"view" => "files"})
    render_click(view, "open_sidebar_git_file", %{"path" => "README.md"})
    assert state(view).view_mode == :thread
    assert state(view).diff_run_id == run.id
    assert state(view).selected_diff_path == "README.md"
  end
end
