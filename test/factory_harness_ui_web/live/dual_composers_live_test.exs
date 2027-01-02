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

  test "Upgraded Run composer matches main composer tools and queues mid-turn follow-ups inside the dark terminal with Cancel and Send now (interrupt)",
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

    Application.put_env(
      :factory_harness_ui,
      :runtime_module,
      FactoryHarnessUiWeb.ThreadLiveTest.FakeRuntime
    )

    Application.put_env(:factory_harness_ui, :fake_active_threads, [thread.id])
    Application.put_env(:factory_harness_ui, :fake_runtime_pid, self())

    on_exit(fn ->
      Application.delete_env(:factory_harness_ui, :fake_runtime_pid)

      if old_runtime,
        do: Application.put_env(:factory_harness_ui, :runtime_module, old_runtime),
        else: Application.delete_env(:factory_harness_ui, :runtime_module)

      if old_active,
        do: Application.put_env(:factory_harness_ui, :fake_active_threads, old_active),
        else: Application.delete_env(:factory_harness_ui, :fake_active_threads)
    end)

    {:ok, view, html} =
      live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}")

    # Header hides Run spec while run is active and uses a crisp 16px SVG close X
    refute has_element?(view, "#header-run-spec-btn")
    assert has_element?(view, "#run-thread-close svg[width='16'][height='16']")

    # Upgraded Run composer has +, @, / triggers, locked model badge, and Send button
    assert has_element?(view, "#builder-composer-form")
    assert has_element?(view, "#builder-composer-form button[data-run-composer-trigger='#']")
    assert has_element?(view, "#builder-composer-form button[data-run-composer-trigger='@']")
    assert has_element?(view, "#builder-composer-form button[data-run-composer-trigger='/']")
    assert has_element?(view, "#run-builder-model-badge")
    assert has_element?(view, "#builder-composer-send", "Send")
    refute has_element?(view, "#run-terminal-queued-list")
    assert html =~ "Send follow-up to "

    # 1) Enqueue -> visible inside dark terminal stream -> Cancel removes it
    view
    |> form("#builder-composer-form",
      builder: %{run_id: run.id, body: "Verify empty cache fallback"}
    )
    |> render_submit()

    assert has_element?(view, "#run-stream-#{run.id} #run-terminal-queued-list")
    assert has_element?(view, "#run-terminal-queued-list", "queued · next turn")
    assert has_element?(view, "#run-terminal-queued-list", "Verify empty cache fallback")
    assert has_element?(view, "#run-terminal-queued-list button", "Send now (interrupt)")
    assert has_element?(view, "#run-terminal-queued-list button", "Cancel")

    view |> element("#run-terminal-queued-list button", "Cancel") |> render_click()
    refute has_element?(view, "#run-terminal-queued-list")

    # 2) Enqueue -> Send now (interrupt) promotes via steer and clears queue
    view
    |> form("#builder-composer-form",
      builder: %{run_id: run.id, body: "Use strict JSON schema"}
    )
    |> render_submit()

    assert has_element?(view, "#run-terminal-queued-list", "Use strict JSON schema")

    view
    |> element("#run-terminal-queued-list button", "Send now (interrupt)")
    |> render_click()

    assert_received {:fake_runtime,
                     {:send_builder_message, tid, rid, "steer", "Use strict JSON schema", _opts}}

    assert tid == thread.id and rid == run.id
    refute has_element?(view, "#run-terminal-queued-list")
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
