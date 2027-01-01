defmodule FactoryHarnessUiWeb.DualComposersLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{DesignArtifacts, SpecFiles, Threads, Workspaces}

  setup do
    tmp = Path.join(System.tmp_dir!(), "pal_composers_#{System.unique_integer([:positive])}")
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
    %{ws: ws, repo_dir: repo_dir}
  end

  test "Main Channel Composer removes Plan/Build toggle, surfaces Run spec in header, and consolidates roles into Channel Models popover",
       %{conn: conn, ws: ws, repo_dir: repo_dir} do
    {:ok, thread} = Threads.create_thread(ws, %{title: "App voice", repo_path: repo_dir})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# App voice\n\nOffline spoken summary.\n")

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Zero legacy Plan/Build toggle or spec-gate strip in main composer
    refute html =~ "Switch to Build"
    refute html =~ "composer-spec-gate"
    refute html =~ "Routes to"

    # Explicit build initiation lives in Row 1 of the Spec header
    assert has_element?(view, "#header-run-spec-btn", "Run spec")

    # Single calm bottom toolbar: @, /, and consolidated Channel Models trigger
    assert has_element?(view, "button[data-composer-trigger='@']")
    assert has_element?(view, "button[data-composer-trigger='/']")
    assert has_element?(view, "#composer-roles-trigger", "4 roles")
    assert length(Regex.scan(~r/<h1\b/, html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, html)) == 1

    # Opening Channel Models popover shows Conversation (Default) + Planner + Builder + Reviewer
    view |> element("#composer-roles-trigger") |> render_click()
    popover_html = render(view)
    assert has_element?(view, "#composer-roles-popover")
    assert popover_html =~ "Channel Models"
    assert popover_html =~ "Default"
    assert has_element?(view, "#role-model-trigger-conversation")
    assert has_element?(view, "#role-model-trigger-planner")
    assert has_element?(view, "#role-model-trigger-builder")
    assert has_element?(view, "#role-model-trigger-reviewer")

    # Opening a header popover closes Channel Models cleanly (mutual exclusivity)
    view |> element("#header-checkout-trigger") |> render_click()
    refute has_element?(view, "#composer-roles-popover")
    assert has_element?(view, "#run-checkout-info")
  end

  test "Sibling Live Builder Composer in Run Thread shows locked Builder badge and segmented Steer/Queue toggle",
       %{conn: conn, ws: ws, repo_dir: repo_dir} do
    {:ok, thread} =
      Threads.create_thread(ws, %{title: "Sandbox egress", repo_path: repo_dir, status: "working"})

    {:ok, run} =
      Threads.create_run(thread, %{
        status: "working",
        budget_usd: 5.0,
        cost_usd: 0.42
      })

    old_active = Application.get_env(:factory_harness_ui, :fake_active_threads)
    old_runtime = Application.get_env(:factory_harness_ui, :runtime_module)
    Application.put_env(:factory_harness_ui, :runtime_module, FactoryHarnessUiWeb.ThreadLiveTest.FakeRuntime)
    Application.put_env(:factory_harness_ui, :fake_active_threads, [thread.id])

    on_exit(fn ->
      if old_runtime,
        do: Application.put_env(:factory_harness_ui, :runtime_module, old_runtime),
        else: Application.delete_env(:factory_harness_ui, :runtime_module)

      if old_active,
        do: Application.put_env(:factory_harness_ui, :fake_active_threads, old_active),
        else: Application.delete_env(:factory_harness_ui, :fake_active_threads)
    end)

    {:ok, view, html} =
      live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}")

    # Header hides Run spec while run is active
    refute has_element?(view, "#header-run-spec-btn")

    # Builder composer uses segmented Steer / Queue radios and locked Builder badge
    assert has_element?(view, "#builder-composer-form")
    assert has_element?(view, "#builder-composer-form [role='radiogroup']")
    assert html =~ "Builder"
    assert html =~ "Steer"
    assert html =~ "Queue"
    assert html =~ "Steer "

    # Switching to Queue updates the placeholder dynamically
    view
    |> form("#builder-composer-form", builder: %{run_id: run.id, mode: "follow_up", body: ""})
    |> render_change()

    assert render(view) =~ "Queue next instruction for "
  end

  test "Design and Research threads share the unified Main Channel Composer with 2-role Channel Models popover",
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

    assert has_element?(view, "#composer-roles-trigger", "2 roles")
    assert has_element?(view, "button[data-composer-trigger='@']")
    assert has_element?(view, "button[data-composer-trigger='/']")
    assert length(Regex.scan(~r/<h1\b/, html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, html)) == 1

    view |> element("#composer-roles-trigger") |> render_click()
    assert has_element?(view, "#role-model-trigger-conversation")
    assert has_element?(view, "#role-model-trigger-planner")
    refute has_element?(view, "#role-model-trigger-builder")
  end
end
