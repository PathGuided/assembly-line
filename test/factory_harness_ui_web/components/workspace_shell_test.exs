defmodule FactoryHarnessUiWeb.WorkspaceShellTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Skills, Threads, Workspaces}
  alias FactoryHarnessUi.Workspaces.Workspace
  alias FactoryHarnessUiWeb.WorkspaceShell

  defp sample_workspaces do
    [
      %Workspace{id: 1, name: "Factory Harness UI", repo_paths: ["/tmp/fhui"]},
      %Workspace{id: 2, name: "TransitOps", repo_paths: ["/tmp/transit", "/tmp/ops"]}
    ]
  end

  test "exposes workspace navigation contracts, topbar_right slot, mobile drawer reset, and CSP compliance" do
    [ws1, _ws2] = workspaces = sample_workspaces()

    html =
      render_component(&WorkspaceShell.workspace_shell/1,
        id: "test-shell",
        workspaces: workspaces,
        workspace: ws1,
        active_nav: :skills,
        workspace_switch_suffix: "/skills",
        sidebar_counts: %{skills: 7},
        topbar_right: [
          %{__slot__: :topbar_right, inner_block: fn _, _ -> "Provider Usage Slot" end}
        ],
        inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "Canvas body" end}]
      )

    # Strict CSP and zero floating flash toasts
    refute html =~ ~r/\sstyle=/i
    refute html =~ "flash-group"

    doc = LazyHTML.from_fragment(html)

    # Rail workspace switcher initials & routes
    assert [ws1_tile] =
             doc
             |> LazyHTML.query("nav[aria-label='Workspaces'] a[data-workspace-tile='1']")
             |> Enum.to_list()

    assert LazyHTML.text(ws1_tile) |> String.trim() == "FH"
    assert LazyHTML.attribute(ws1_tile, "href") == ["/workspaces/1/skills"]

    assert [ws2_tile] =
             doc
             |> LazyHTML.query("nav[aria-label='Workspaces'] a[data-workspace-tile='2']")
             |> Enum.to_list()

    assert LazyHTML.text(ws2_tile) |> String.trim() == "TO"
    assert LazyHTML.attribute(ws2_tile, "href") == ["/workspaces/2/skills"]

    # All 6 workspace tool links + Models & Accounts routes
    assert Enum.count(
             LazyHTML.query(doc, "#sidebar-files-arch-btn[href='/workspaces/1?view=files']")
           ) == 1

    assert Enum.count(
             LazyHTML.query(doc, "#rail-design-systems[href='/workspaces/1/design-systems']")
           ) == 1

    assert Enum.count(LazyHTML.query(doc, "#rail-journeys[href='/workspaces/1/journeys']")) == 1

    assert Enum.count(
             LazyHTML.query(
               doc,
               "#rail-skills[href='/workspaces/1/skills'][aria-current='page']"
             )
           ) == 1

    assert Enum.count(LazyHTML.query(doc, "#rail-frozen-data[href='/workspaces/1/frozen-data']")) ==
             1

    assert Enum.count(LazyHTML.query(doc, "#rail-qa[href='/workspaces/1/qa']")) == 1
    assert Enum.count(LazyHTML.query(doc, "#rail-settings-link[href='/models']")) == 1
    assert Enum.count(LazyHTML.query(doc, "#rail-accounts-link[href='/accounts']")) == 1

    # Top command bar search route & Phase 2 topbar_right mount point
    assert Enum.count(LazyHTML.query(doc, "#topbar-search-btn[href='/workspaces/1?view=search']")) ==
             1

    assert html =~ "Provider Usage Slot"

    # Mobile drawer controls: menu toggle starts aria-expanded="false", every drawer link
    # resets aria-expanded="false", and desktop-only Files & Code is omitted from mobile drawer
    assert [menu_btn] = doc |> LazyHTML.query("#test-shell-mobile-menu-btn") |> Enum.to_list()
    assert LazyHTML.attribute(menu_btn, "aria-controls") == ["test-shell-mobile-drawer"]
    assert LazyHTML.attribute(menu_btn, "aria-expanded") == ["false"]

    drawer_links = doc |> LazyHTML.query("#test-shell-mobile-drawer a") |> Enum.to_list()
    assert length(drawer_links) > 0

    for link <- drawer_links do
      [click_cmd] = LazyHTML.attribute(link, "phx-click")
      assert click_cmd =~ "aria-expanded"
      assert click_cmd =~ "false"
    end

    assert Enum.count(
             LazyHTML.query(doc, "#test-shell-mobile-drawer a[href='/workspaces/1?view=files']")
           ) == 0

    assert Enum.count(LazyHTML.query(doc, "#test-shell-mobile-drawer a[href='/workspaces/1/qa']")) ==
             1
  end

  test "standalone ?view=search and ?view=files entry links open Search and Files in ThreadLive",
       %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Nav Check", repo_paths: ["/tmp/nav-check"]})
    {:ok, _t} = Threads.create_thread(ws, %{title: "Home thread"})

    {:ok, search_view, _html} = live(conn, ~p"/workspaces/#{ws.id}?view=search")
    assert has_element?(search_view, "#search-view")

    {:ok, files_view, _html} = live(conn, ~p"/workspaces/#{ws.id}?view=files")
    assert has_element?(files_view, ".workspace-browser")
  end

  test "SkillsLive toggles data-file-dirty on WorkspaceShell for unsaved draft navigation guards",
       %{conn: conn} do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Draft Guard", repo_paths: ["/tmp/draft-guard"]})

    slug = "guard-check-#{System.unique_integer([:positive])}"

    {:ok, skill} =
      Skills.create(ws, :workspace, slug, Skills.starter_template(slug, "Guard"))

    on_exit(fn -> _ = Skills.delete_skill(ws, :workspace, slug, skill.sha256) end)

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/skills/workspace/#{skill.slug}")

    assert has_element?(view, "#skills-page[data-file-dirty='false']")

    view
    |> element("button[phx-click='select_editor_tab'][phx-value-tab='edit']")
    |> render_click()

    render_change(view, "draft_changed", %{"content" => skill.content <> "\nUnsaved edit\n"})
    assert has_element?(view, "#skills-page[data-file-dirty='true']")

    render_click(view, "revert_draft")
    assert has_element?(view, "#skills-page[data-file-dirty='false']")
  end

  test "ThreadLive mobile drawer exposes all threads beyond 12 and resets menu expanded state on selection",
       %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Many Threads", repo_paths: ["/tmp/many"]})

    threads =
      for i <- 1..15 do
        {:ok, t} = Threads.create_thread(ws, %{title: "Thread #{i}", slug: "thread-#{i}"})
        t
      end

    first = hd(threads)
    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{first.id}")
    doc = LazyHTML.from_document(html)

    for i <- 1..15 do
      assert has_element?(view, "#thread-live-shell-mobile-drawer a", "thread-#{i}")
    end

    drawer_thread_links =
      doc
      |> LazyHTML.query(
        "#thread-live-shell-mobile-drawer a[href^='/workspaces/#{ws.id}/threads/']"
      )
      |> Enum.to_list()

    assert length(drawer_thread_links) == 15

    for link <- drawer_thread_links do
      [click_cmd] = LazyHTML.attribute(link, "phx-click")
      assert click_cmd =~ "aria-expanded"
      assert click_cmd =~ "false"
    end
  end
end
