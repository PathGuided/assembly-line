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

  test "VS Code-style slide-up Git Changes panel shows modified files and opens diff", %{conn: conn} do
    repo_dir = init_temp_git_repo("panel")
    File.write!(Path.join(repo_dir, "README.md"), "# Demo\nUpdated line\n")
    File.write!(Path.join(repo_dir, "new_file.txt"), "hello\n")

    {:ok, ws} = Workspaces.create_workspace(%{name: "Git Demo", repo_paths: [repo_dir]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Git Panel Spec", slug: "git-panel"})

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    assert has_element?(view, "#sidebar-git-changes-toggle", "Git Changes")
    assert has_element?(view, "#sidebar-git-changes-toggle", "2")

    view |> element("#sidebar-git-changes-toggle") |> render_click()
    assert has_element?(view, "#sidebar-git-changes-list", "README.md")
    assert has_element?(view, "#sidebar-git-changes-list", "new_file.txt")

    view |> element("#sidebar-git-changes-list button", "README.md") |> render_click()
    assert render(view) =~ "Changes"
  end
end
