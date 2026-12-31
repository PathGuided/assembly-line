defmodule FactoryHarnessUiWeb.ThreadHeaderLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{DesignArtifacts, Epics, SpecFiles, Threads, Workspaces}

  setup do
    tmp = Path.join(System.tmp_dir!(), "pal_header_#{System.unique_integer([:positive])}")
    repo_dir = Path.join(tmp, "factory-ui")
    File.mkdir_p!(repo_dir)
    old_state = Application.get_env(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, Path.join(tmp, "state"))

    on_exit(fn ->
      if old_state,
        do: Application.put_env(:factory_harness_ui, :state_dir, old_state),
        else: Application.delete_env(:factory_harness_ui, :state_dir)

      File.rm_rf!(tmp)
    end)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Factory UI", repo_paths: [repo_dir]})
    %{ws: ws, repo_dir: repo_dir, tmp: tmp}
  end

  test "Spec header shows unified # spec- prefix, Row 2 Run stream toggle, Checkout popover, and ⋯ menu",
       %{conn: conn, ws: ws, repo_dir: repo_dir} do
    {:ok, thread} = Threads.create_thread(ws, %{title: "App voice", repo_path: repo_dir})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# App voice\n\nOffline spoken summary.\n")

    {:ok, run} =
      Threads.create_run(thread, %{
        status: "finished",
        checkout_dir: "/tmp/worktrees/spec-app-voice",
        run_dir: "/tmp/runs/run-1",
        budget_usd: 5.0,
        cost_usd: 1.84,
        result_json: %{"branch" => "spec/app-voice", "target_pr_branch" => "main"}
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Uniform # spec- prefix matching sidebar, no permanent 3rd checkout bar
    assert has_element?(view, "h1", "spec-app-voice")
    refute has_element?(view, "#run-checkout-info")
    assert has_element?(view, "#header-checkout-trigger")
    assert has_element?(view, "#header-more-btn")
    assert has_element?(view, "#header-run-stream-toggle", "Run ##{run.id}")
    assert length(Regex.scan(~r/<h1\b/, html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, html)) == 1

    # Opening Checkout popover reveals repo/run spend and is mutually exclusive with ⋯ menu
    view |> element("#header-checkout-trigger") |> render_click()
    assert has_element?(view, "#run-checkout-info")
    assert render(view) =~ "$1.84"

    view |> element("#header-more-btn") |> render_click()
    refute has_element?(view, "#run-checkout-info")
    assert has_element?(view, "#header-more-menu")
    assert has_element?(view, "#archive-thread-btn", "Archive channel")
    assert has_element?(view, "#header-compact-thread-btn", "Compact thread context")

    # Clicking Run #N on Row 2 opens the Run Stream pane and toggles cleanly
    view |> element("#header-run-stream-toggle") |> render_click()
    assert_patch(view, "/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}")
  end

  test "Research header uses unified # research- prefix, split Handoff CTA, Row 2 Notes, and Lineage popover",
       %{conn: conn, ws: ws, repo_dir: repo_dir} do
    {:ok, epic} = Epics.create_epic(ws, %{title: "Audio & Voice"})

    {:ok, research} =
      Threads.create_thread(ws, %{
        thread_type: "research",
        title: "NPM org",
        repo_path: repo_dir,
        epic_id: epic.id
      })

    {:ok, _} = SpecFiles.write_file(research, "findings.md", "# Findings\n")

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{research.id}")

    assert has_element?(view, "h1", "research-npm-org")
    assert has_element?(view, "#research-create-spec-btn", "Create spec")
    assert has_element?(view, "#research-handoff-menu-btn")
    assert has_element?(view, "#research-notes-toggle", "Notes")
    assert has_element?(view, "#thread-lineage-trigger")
    assert has_element?(view, "#thread-epic-pill", "epic: #{epic.slug}")
    assert length(Regex.scan(~r/<h1\b/, html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, html)) == 1

    # Split handoff menu holds Start design & Create epic cleanly at every width
    view |> element("#research-handoff-menu-btn") |> render_click()
    assert has_element?(view, "#research-handoff-menu")
    assert has_element?(view, "#research-start-design-btn", "Start design")
    assert has_element?(view, "#research-create-epic-btn", "Create epic")

    # Opening Lineage popover closes Handoff menu and shows View epic link
    view |> element("#thread-lineage-trigger") |> render_click()
    refute has_element?(view, "#research-handoff-menu")
    assert has_element?(view, "#thread-lineage-popover")
    assert has_element?(view, "#lineage-view-epic-link", "View epic")
  end

  test "Design header uses unified # design- prefix, Row 2 stage/system controls, and ⋯ studio menu",
       %{conn: conn, ws: ws, repo_dir: repo_dir} do
    {:ok, pkg_path} = DesignArtifacts.scaffold_package(ws, %{title: "PAL Shell"})

    {:ok, design} =
      Threads.create_thread(ws, %{
        thread_type: "design",
        title: "PAL Shell",
        repo_path: repo_dir,
        design_package_path: pkg_path
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{design.id}")

    assert has_element?(view, "h1", "design-pal-shell")
    assert has_element?(view, "#design-create-spec-btn", "Create spec")
    assert has_element?(view, "#design-handoff-menu-btn")
    assert has_element?(view, "#design-artifacts-toggle")
    assert has_element?(view, "#studio-bind")
    assert length(Regex.scan(~r/<h1\b/, html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, html)) == 1

    # Studio maintenance actions live cleanly in ⋯ overflow menu
    view |> element("#header-more-btn") |> render_click()
    assert has_element?(view, "#header-studio-reload-btn", "Reload package")
    assert has_element?(view, "#header-studio-readiness-btn", "Handoff readiness")
    assert has_element?(view, "#header-change-package-btn", "Change package path")
    assert has_element?(view, "#archive-thread-btn", "Archive channel")
  end

  test "#general renders a clean 1-row header with zero Row 2 bookmarks strip", %{
    conn: conn,
    ws: ws
  } do
    {:ok, general} = Threads.ensure_general_thread(ws)
    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{general.id}")

    assert has_element?(view, "h1", "general")
    assert html =~ "Workspace planning"
    refute has_element?(view, "div[aria-label='Pinned to thread']")
    refute has_element?(view, "#thread-epic-pill")
    assert has_element?(view, "#header-checkout-trigger")
    assert has_element?(view, "#header-more-btn")
  end

  # mix test --only general_new_thread test/factory_harness_ui_web/live/thread_header_live_test.exs
  @tag :general_new_thread
  test "New thread from #general creates a thread in the same workspace", %{conn: conn, ws: ws} do
    {:ok, general} = Threads.ensure_general_thread(ws)
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{general.id}")

    view |> element("#header-new-thread-btn") |> render_click()
    view |> form("#new-thread-form", thread: %{title: "New project"}) |> render_submit()

    created = Threads.get_thread_by_slug(ws.id, "new-project")
    assert_patch(view, ~p"/workspaces/#{ws.id}/threads/#{created.id}")
  end

  # mix test --only general_environment test/factory_harness_ui_web/live/thread_header_live_test.exs
  @tag :general_environment
  test "#general menu opens the current workspace environment", %{conn: conn, ws: ws} do
    {:ok, general} = Threads.ensure_general_thread(ws)
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{general.id}")

    view |> element("#header-more-btn") |> render_click()
    view |> element("#header-environment-link") |> render_click()
    assert_patch(view, ~p"/workspaces/#{ws.id}/environment")
  end
end
