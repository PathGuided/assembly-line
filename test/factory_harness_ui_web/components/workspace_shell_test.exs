defmodule FactoryHarnessUiWeb.WorkspaceShellTest do
  use FactoryHarnessUiWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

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
