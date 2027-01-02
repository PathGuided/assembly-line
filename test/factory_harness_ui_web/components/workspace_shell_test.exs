defmodule FactoryHarnessUiWeb.WorkspaceShellTest do
  use FactoryHarnessUiWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.Epics.Epic
  alias FactoryHarnessUi.Threads.Thread
  alias FactoryHarnessUi.Workspaces.Workspace
  alias FactoryHarnessUiWeb.WorkspaceShell

  defp sample_workspaces do
    [
      %Workspace{id: 1, name: "Factory Harness UI", repo_paths: ["/tmp/fhui"]},
      %Workspace{id: 2, name: "TransitOps", repo_paths: ["/tmp/transit", "/tmp/ops"]}
    ]
  end

  test "renders Maritime Slate Ink rail, 6 workspace tool icons, flush search bar, and inset rounded workspace sheet with zero inline styles" do
    [ws1, _ws2] = workspaces = sample_workspaces()

    html =
      render_component(&WorkspaceShell.workspace_shell/1,
        id: "test-shell",
        workspaces: workspaces,
        workspace: ws1,
        active_nav: :skills,
        workspace_switch_suffix: "/skills",
        sidebar_counts: %{skills: 7},
        inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "Canvas body" end}]
      )

    # Zero inline style= attributes (strict CSP) and zero floating flash_group
    refute html =~ ~r/\sstyle=/i
    refute html =~ "flash-group"

    # Full-height 60px Slate Ink rail with PAL mark, workspace tiles, 6 tools, gear + brass-gold key
    assert html =~ "bg-chrome-rail"
    assert html =~ "bg-chrome-sidebar"
    assert html =~ "bg-chrome-active-bg"
    assert html =~ "PAL"
    assert html =~ "FH"
    assert html =~ "TO"
    assert html =~ ~s(id="sidebar-files-arch-btn")
    assert html =~ ~s(id="rail-design-systems")
    assert html =~ ~s(id="rail-journeys")
    assert html =~ ~s(id="rail-skills")
    assert html =~ ~s(id="rail-frozen-data")
    assert html =~ ~s(id="rail-qa")
    assert html =~ ~s(id="rail-settings-link")
    assert html =~ ~s(id="rail-accounts-link")
    assert html =~ "#F2C45A"

    # Flush top search bar + mobile drawer (desktop-only Files omitted from mobile drawer)
    assert html =~ ~s(id="topbar-search-btn")
    assert html =~ "Search Factory Harness UI…"
    assert html =~ "⌘K"
    assert html =~ ~s(id="test-shell-mobile-menu-btn")
    assert html =~ ~s(id="test-shell-mobile-drawer")

    # Mobile drawer omits desktop-only Files & Code link
    [_before, drawer_html] = String.split(html, ~s(id="test-shell-mobile-drawer"), parts: 2)
    refute drawer_html =~ "Files &amp; Code"
    assert drawer_html =~ "Skills"
    assert drawer_html =~ "Frozen Data"
    assert drawer_html =~ "QA Suites"

    # Desktop canonical sidebar has zero duplicate Workspace Tools list
    [sidebar_section, _rest] = String.split(html, ~s(id="test-shell-mobile-drawer"), parts: 2)
    refute sidebar_section =~ "Workspace Tools"
    assert sidebar_section =~ ~s(id="sidebar-general-link")
    assert sidebar_section =~ ~s(id="sidebar-epics-link")
    assert sidebar_section =~ ~s(id="sidebar-git-changes-link")
    assert sidebar_section =~ "Active threads"
    assert sidebar_section =~ "Git Changes"
    refute sidebar_section =~ "builds running"
  end

  test "renders canonical Slate Ink sidebar with active threads, needs-attention badge, epics, collapsible finished checkmarks, git changes, and active-only builds indicator" do
    [ws1 | _] = workspaces = sample_workspaces()

    active_needs = %Thread{
      id: 101,
      workspace_id: ws1.id,
      slug: "checkout-flow",
      title: "Checkout flow",
      thread_type: "spec",
      status: "waiting_decision",
      repo_path: "/tmp/fhui"
    }

    active_running = %Thread{
      id: 102,
      workspace_id: ws1.id,
      slug: "api-cleanup",
      title: "API cleanup",
      thread_type: "spec",
      status: "working",
      repo_path: "/tmp/fhui"
    }

    finished_merged = %Thread{
      id: 103,
      workspace_id: ws1.id,
      slug: "auth-refresh",
      title: "Auth refresh",
      thread_type: "spec",
      status: "merged",
      repo_path: "/tmp/fhui"
    }

    epic = %Epic{id: 11, workspace_id: ws1.id, slug: "q2-launch", title: "Q2 Launch"}

    sidebar_snapshot = %{
      workspace_id: ws1.id,
      threads: [active_needs, active_running, finished_merged],
      epic_rollups: [
        %{epic: epic, needs_you_count: 0, specs_merged_count: 1, specs_total_count: 3}
      ],
      epics_count: 1,
      live_working_ids: MapSet.new([102]),
      git_changes: %{
        files: [%{path: "lib/a.ex", status: "M", additions: 12, deletions: 4}],
        count: 2,
        branch: "main",
        total_add: 42,
        total_del: 7,
        source: :workspace
      }
    }

    html =
      render_component(&WorkspaceShell.workspace_shell/1,
        id: "canonical-shell",
        workspaces: workspaces,
        workspace: ws1,
        active_nav: :design_systems,
        workspace_switch_suffix: "/design-systems",
        workspace_sidebar: sidebar_snapshot,
        inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "Body" end}]
      )

    refute html =~ ~r/\sstyle=/i
    refute html =~ "Workspace Tools"

    [desktop_html, drawer_html] =
      String.split(html, ~s(id="canonical-shell-mobile-drawer"), parts: 2)

    # Desktop canonical sidebar parity with ThreadLive
    assert desktop_html =~ ~s(id="sidebar-new-thread-link")
    assert desktop_html =~ ~s(href="/workspaces/#{ws1.id}")
    assert desktop_html =~ ~s(href="/workspaces/#{ws1.id}/general")
    assert desktop_html =~ "Plan"
    assert desktop_html =~ ~s(href="/workspaces/#{ws1.id}/epics")
    assert desktop_html =~ ~s(id="sidebar-epics-count")
    assert desktop_html =~ "Q2 Launch"
    assert desktop_html =~ "1/3"
    assert desktop_html =~ ~s(href="/workspaces/#{ws1.id}/threads/101")
    assert desktop_html =~ "checkout-flow"
    assert desktop_html =~ "Answer"
    assert desktop_html =~ ~s(href="/workspaces/#{ws1.id}/threads/102")
    assert desktop_html =~ "api-cleanup"
    assert desktop_html =~ "Run"
    assert desktop_html =~ ~s(<details id="sidebar-finished-threads")
    assert desktop_html =~ "Finished"
    assert desktop_html =~ "✓"
    assert desktop_html =~ "auth-refresh"
    assert desktop_html =~ ~s(href="/workspaces/#{ws1.id}?view=changes")
    assert desktop_html =~ "Git Changes"
    assert desktop_html =~ "· 2"
    assert desktop_html =~ "+42"
    assert desktop_html =~ "−7"
    assert desktop_html =~ ~s(id="sidebar-working-link")
    assert desktop_html =~ "build running"

    # Mobile drawer includes Channels, Active threads, Finished checkmarks, Tools, and aria-expanded reset
    assert drawer_html =~ "Channels"
    assert drawer_html =~ "Active threads (2)"
    assert drawer_html =~ "checkout-flow"
    assert drawer_html =~ "Finished (1)"
    assert drawer_html =~ "✓"
    assert drawer_html =~ "auth-refresh"
    assert drawer_html =~ "aria-expanded"
    refute drawer_html =~ "Files &amp; Code"
  end

  test "renders topbar_right slot when provided (Phase 2 Usage Capsule mount point)" do
    [ws1 | _] = workspaces = sample_workspaces()

    html =
      render_component(&WorkspaceShell.workspace_shell/1,
        id: "capsule-shell",
        workspaces: workspaces,
        workspace: ws1,
        active_nav: :threads,
        topbar_right: [
          %{__slot__: :topbar_right, inner_block: fn _, _ -> "Claude · Codex" end}
        ],
        inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "Body" end}]
      )

    assert html =~ "Claude · Codex"
    assert html =~ ~s(href="/models?workspace_id=#{ws1.id}")
    assert html =~ ~s(href="/accounts?workspace_id=#{ws1.id}")
  end

  test "falls back to unscoped /models and /accounts paths when workspace is nil" do
    html =
      render_component(&WorkspaceShell.workspace_shell/1,
        id: "nil-ws-shell",
        workspaces: [],
        workspace: nil,
        active_nav: :models,
        inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "Body" end}]
      )

    assert html =~ ~s(href="/models")
    assert html =~ ~s(href="/accounts")
    refute html =~ "workspace_id="
  end
end
