defmodule FactoryHarnessUiWeb.MultiTypeThreadsLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{CloudAuth, Repo, SpecFiles, Threads, Workspaces}
  alias FactoryHarnessUiWeb.ThreadLiveTest.FakeRuntime

  setup do
    prev_runtime = Application.get_env(:factory_harness_ui, :runtime_module)
    prev_pid = Application.get_env(:factory_harness_ui, :fake_runtime_pid)
    prev_active = Application.get_env(:factory_harness_ui, :fake_active_threads)
    prev_planners = Application.get_env(:factory_harness_ui, :fake_active_planners)

    Application.put_env(:factory_harness_ui, :runtime_module, FakeRuntime)
    Application.put_env(:factory_harness_ui, :fake_runtime_pid, self())
    Application.put_env(:factory_harness_ui, :fake_active_threads, [])
    Application.put_env(:factory_harness_ui, :fake_active_planners, [])

    on_exit(fn ->
      restore_env(:runtime_module, prev_runtime)
      restore_env(:fake_runtime_pid, prev_pid)
      restore_env(:fake_active_threads, prev_active)
      restore_env(:fake_active_planners, prev_planners)
    end)

    :ok
  end

  defp restore_env(key, nil), do: Application.delete_env(:factory_harness_ui, key)
  defp restore_env(key, val), do: Application.put_env(:factory_harness_ui, key, val)

  defp create_temp_design_package do
    dir =
      Path.join(
        System.tmp_dir!(),
        "fhui_design_pkg_live_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(Path.join(dir, "screens"))
    File.mkdir_p!(Path.join(dir, "captures"))

    File.write!(
      Path.join(dir, "brief.md"),
      "# Multi-Type Threads Brief\n\nExplore Spec, Research, and Design thread workflows.\n"
    )

    File.write!(
      Path.join(dir, "screens/01-research-chat.html"),
      "<!doctype html><html><body><h1>Research chat</h1></body></html>"
    )

    File.write!(
      Path.join(dir, "screens/01-research-chat.md"),
      "# 01 · Research chat\n\n- Single preferred-aware model pill.\n- Clickable file:line citations.\n"
    )

    File.write!(
      Path.join(dir, "captures/01-research-chat@1280.png"),
      <<137, 80, 78, 71, 13, 10, 26, 10>>
    )

    File.write!(
      Path.join(dir, "captures/01-research-chat@1440.png"),
      <<137, 80, 78, 71, 13, 10, 26, 10>>
    )

    dir
  end

  # mix test --only design_intake test/factory_harness_ui_web/live/{thread_live_test,multi_type_threads_live_test}.exs
  @tag :design_intake
  @tag :tmp_dir
  test "local intake requires opt-in and passes the new package and one-shot feedback to the designer",
       %{conn: conn, tmp_dir: dir} do
    old = Application.fetch_env!(:factory_harness_ui, :state_dir)

    on_exit(fn ->
      restore_env(:state_dir, old)
      File.rm_rf!(dir)
    end)

    Application.put_env(:factory_harness_ui, :state_dir, Path.join(dir, "state"))
    repo = Path.join(dir, "source")
    File.mkdir!(repo)
    {:ok, ws} = Workspaces.create_workspace(%{name: "Travel", repo_paths: [repo]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Start"})
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    view |> element("button[aria-label='New spec thread']") |> render_click()
    view |> form("#new-thread-form", thread: %{thread_type: "design"}) |> render_change()

    params = %{
      thread_type: "design",
      title: "Landing",
      design_url: "http://127.0.0.1:4001",
      design_width: "390",
      repo_path: repo
    }

    view |> form("#new-thread-form", thread: params) |> render_submit()
    refute Threads.get_thread_by_slug(ws.id, "landing")
    refute_received {:fake_runtime, {:run_planner, _, _, _}}

    view
    |> form("#new-thread-form", thread: Map.put(params, :design_local, "true"))
    |> render_submit()

    assert_received {:fake_runtime, {:run_planner, id, prompt, [mode: :design]}}
    assert prompt =~ "390×844"
    assert prompt =~ "<untrusted-url-intake>\nhttp://127.0.0.1:4001\n</untrusted-url-intake>"
    design = Threads.get_thread!(id)
    assert File.dir?(Path.join(design.design_package_path, "screens"))
    assert File.ls!(repo) == []

    render_click(view, :design_suggest, %{"slug" => "/polish"})
    render_submit(view, :send_message, %{"composer" => %{"body" => "Review spacing"}})
    assert_received {:fake_runtime, {:run_planner, ^id, feedback, [mode: :design]}}
    assert feedback =~ "Review spacing\n\nActive skill /polish"
    render_submit(view, :send_message, %{"composer" => %{"body" => "Continue"}})
    assert_received {:fake_runtime, {:run_planner, ^id, "Continue", [mode: :design]}}
  end

  test "creates spec, research, and design threads and filters them cleanly in the sidebar", %{
    conn: conn
  } do
    pkg_dir = create_temp_design_package()
    on_exit(fn -> File.rm_rf!(pkg_dir) end)

    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, existing_spec} = Threads.create_thread(ws, %{title: "Usage alerts", status: "blocked"})

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{existing_spec.id}")

    # 1. Create a Research thread via the type picker
    view |> element("button[aria-label='New spec thread']") |> render_click()

    view
    |> form("#new-thread-form", thread: %{thread_type: "research"})
    |> render_change()

    research_form_html = render(view)
    assert research_form_html =~ "New research thread"
    assert research_form_html =~ "Create thread"
    refute research_form_html =~ ~s(id="new-thread-builder")
    refute research_form_html =~ ~s(id="new-thread-reviewer")
    assert length(Regex.scan(~r/<h1\b/, research_form_html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, research_form_html)) == 1

    view
    |> form("#new-thread-form",
      thread: %{
        thread_type: "research",
        title: "Auth token lifecycle",
        prompt: "Trace refresh token rotation.",
        repo_path: "/tmp/harbor-api"
      }
    )
    |> render_submit()

    assert_received {:fake_runtime,
                     {:run_planner, research_id, "Trace refresh token rotation.",
                      [mode: :research]}}

    research_thread = Threads.get_thread!(research_id)
    assert research_thread.thread_type == "research"
    assert research_thread.slug == "auth-token-lifecycle"

    # 2. Create a Design thread with linked package path
    view |> element("button[aria-label='New spec thread']") |> render_click()

    view
    |> form("#new-thread-form", thread: %{thread_type: "design"})
    |> render_change()

    design_form_html = render(view)
    assert design_form_html =~ "New design thread"
    assert design_form_html =~ ~s(id="new-thread-design-path")
    refute design_form_html =~ ~s(id="new-thread-builder")

    view
    |> form("#new-thread-form",
      thread: %{
        thread_type: "design",
        title: "Thread types UX",
        design_package_path: pkg_dir,
        repo_path: "/tmp/harbor-api"
      }
    )
    |> render_submit()

    design_thread = Threads.get_thread_by_slug(ws.id, "thread-types-ux")
    assert design_thread.thread_type == "design"
    assert design_thread.design_package_path == pkg_dir

    # 3. Sidebar filter tabs (All / Specs / Research / Design) & clean queue counts
    all_html = render(view)
    assert all_html =~ "usage-alerts"
    assert all_html =~ "auth-token-lifecycle"
    assert all_html =~ "thread-types-ux"
    # Needs you counts ONLY the blocked spec thread (1), never Research/Design
    assert has_element?(view, "#sidebar-needs-count", "1")
    assert has_element?(view, "#sidebar-working-count", "0")

    view |> element("#sidebar-thread-filter-btn") |> render_click()

    view
    |> element("#thread-type-filter-bar button", "Research")
    |> render_click()

    assert has_element?(view, "#left-sidebar", "auth-token-lifecycle")
    refute has_element?(view, "#left-sidebar", "usage-alerts")
    refute has_element?(view, "#left-sidebar", "thread-types-ux")

    view |> element("#sidebar-thread-filter-btn") |> render_click()

    view
    |> element("#thread-type-filter-bar button", "Design")
    |> render_click()

    assert has_element?(view, "#left-sidebar", "thread-types-ux")
    refute has_element?(view, "#left-sidebar", "auth-token-lifecycle")

    view |> element("#sidebar-thread-filter-btn") |> render_click()

    view
    |> element("#thread-type-filter-bar button", "Specs")
    |> render_click()

    assert has_element?(view, "#left-sidebar", "usage-alerts")
    refute has_element?(view, "#left-sidebar", "thread-types-ux")
  end

  # mix test --only linked_handoff test/factory_harness_ui_web/live/{multi_type_threads_live,thread_live}_test.exs
  @tag :linked_handoff
  test "a dirty note survives new note, handoff and design drawer actions", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Drafts", repo_paths: ["/tmp/harbor-api"]})

    for type <- ["research", "design"] do
      {:ok, thread} = Threads.create_thread(ws, %{title: "Draft #{type}", thread_type: type})
      {:ok, _} = SpecFiles.write_file(thread, "notes.md", "Original")
      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
      render_click(view, "edit_file", %{"filename" => "notes.md"})
      render_change(view, "editor_change", %{"file" => %{"content" => "Pending edits"}})

      if type == "research" do
        render_submit(view, "create_research_note", %{"filename" => "other.md"})
        refute SpecFiles.file_exists?(thread, "other.md")
      else
        render_click(view, "open_design_artifacts")
      end

      render_click(view, "open_handoff_modal", %{"target" => "spec"})
      render_submit(view, "submit_handoff", %{"handoff" => %{"title" => "Linked"}})
      assert Threads.list_spawned_threads(thread.id) == []
      render_submit(view, "save_file", %{})
      assert {:ok, "Pending edits"} = SpecFiles.read_file(thread, "notes.md")
    end
  end

  defp link_as_viewer(workspace) do
    user = %{"id" => Ecto.UUID.generate(), "name" => "Teammate"}
    saved = %{"account" => %{"user" => user}, "device_id" => Ecto.UUID.generate()}
    previous = :sys.get_state(CloudAuth)
    on_exit(fn -> :sys.replace_state(CloudAuth, fn _ -> previous end) end)
    :sys.replace_state(CloudAuth, &%{&1 | saved: saved})

    workspace
    |> Ecto.Changeset.change(
      sync_mode: "linked",
      cloud_workspace_id: Ecto.UUID.generate(),
      cloud_user_id: user["id"],
      cloud_role: "viewer"
    )
    |> Repo.update!()
  end

  @tag :viewer_actions
  test "a viewer cannot pin a research message into findings", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Team", repo_paths: ["/tmp/harbor-api"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Evidence", thread_type: "research"})

    {:ok, message} =
      Threads.create_message(thread, %{
        role: "planner",
        author: "Researcher",
        kind: "chat",
        body: "New excerpt"
      })

    {:ok, _} = SpecFiles.write_file(thread, "findings.md", "Original")
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    link_as_viewer(ws)
    view |> element("#pin-to-findings-#{message.id}") |> render_click()
    assert {:ok, "Original"} = SpecFiles.read_file(thread, "findings.md")
  end

  @tag :viewer_actions
  test "a viewer cannot launch a spec from a prior prompt or lose a draft", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Team", repo_paths: ["/tmp/harbor-api"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Plan"})

    {:ok, msg} =
      Threads.create_message(thread, %{
        role: "user",
        author: "You",
        kind: "chat",
        body: "Earlier goal"
      })

    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    linked = link_as_viewer(ws)

    render_click(view, "launch_spec_plan", %{"mode" => "fast"})
    render_change(view, "composer_change", %{"composer" => %{"body" => "Keep this draft"}})
    render_click(view, "launch_spec_plan", %{"mode" => "full"})
    assert [^msg] = Threads.list_messages(thread.id)
    refute_received {:fake_runtime, {:run_planner, _, _, _}}

    linked |> Ecto.Changeset.change(cloud_role: "editor") |> Repo.update!()
    render_click(view, "launch_spec_plan", %{"mode" => "full"})
    assert_received {:fake_runtime, {:run_planner, _, "Keep this draft", [mode: :full]}}
    assert [^msg, %{role: "user", body: "Keep this draft"}] = Threads.list_messages(thread.id)
  end

  test "research thread hides spec/builder chrome, supports Pin to findings.md, and edits notes in drawer",
       %{conn: conn} do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} =
      Threads.create_thread(ws, %{
        title: "Auth token lifecycle",
        thread_type: "research"
      })

    {:ok, assistant_msg} =
      Threads.create_message(thread, %{
        role: "planner",
        author: "Researcher",
        kind: "chat",
        body:
          "Race condition lives in lib/harbor/auth/session_store.ex:142 and lib/harbor/auth/token_verifier.ex:88."
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Zero Spec / Builder / Reviewer chrome
    refute html =~ "Run spec"
    refute html =~ "Write spec"
    refute html =~ "Fast spec"
    refute html =~ "role-model-trigger-builder"
    refute html =~ "role-model-trigger-reviewer"

    # Channel Models popover exposes Conversation + Model (zero Builder / Reviewer)
    assert has_element?(view, "#composer-roles-trigger")
    view |> element("#composer-roles-trigger") |> render_click()
    roles_html = render(view)
    assert has_element?(view, "#role-model-trigger-planner")
    refute roles_html =~ "role-model-trigger-builder"
    refute roles_html =~ "role-model-trigger-reviewer"
    view |> element("#composer-roles-trigger") |> render_click()

    assert has_element?(view, "#research-create-spec-btn", "Create spec")
    view |> element("#research-handoff-menu-btn") |> render_click()
    assert has_element?(view, "#research-start-design-btn", "Start design")
    view |> element("#research-handoff-menu-btn") |> render_click()
    assert html =~ "lib/harbor/auth/session_store.ex:142"
    assert has_element?(view, "#pin-to-findings-#{assistant_msg.id}", "Pin to findings.md")
    assert length(Regex.scan(~r/<h1\b/, html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, html)) == 1

    # Sending a question routes to planner with mode: :research
    view
    |> form("#thread-composer-form", composer: %{body: "Does superseded_at exist already?"})
    |> render_submit()

    assert_received {:fake_runtime,
                     {:run_planner, tid, "Does superseded_at exist already?", [mode: :research]}}

    assert tid == thread.id

    # Clicking Pin to findings.md appends the excerpt to findings.md on disk
    view
    |> element("#pin-to-findings-#{assistant_msg.id}")
    |> render_click()

    assert {:ok, findings} = SpecFiles.read_file(thread, "findings.md")
    assert findings =~ "lib/harbor/auth/session_store.ex:142"

    # Open Research Notes drawer, create a second note, edit and save it
    view |> element("#research-notes-toggle") |> render_click()
    drawer_html = render(view)
    assert drawer_html =~ ~s(id="research-notes-drawer")
    assert drawer_html =~ "findings.md"
    assert length(Regex.scan(~r/bg-cta text-white/, drawer_html)) <= 1

    view |> element("#research-new-note-btn") |> render_click()

    view
    |> form("#new-research-note-form", note: %{filename: "notes.md"})
    |> render_submit()

    assert render(view) =~ "notes.md"

    updated_note = "# Notes\n\nConfirmed superseded_at already exists.\n"

    view
    |> form("#spec-file-editor-form", file: %{content: updated_note})
    |> render_change()

    dirty_html = render(view)
    assert dirty_html =~ "Unsaved"
    assert dirty_html =~ "Save note"
    assert length(Regex.scan(~r/bg-cta text-white/, dirty_html)) == 1

    view
    |> form("#spec-file-editor-form", file: %{content: updated_note})
    |> render_submit()

    assert {:ok, ^updated_note} = SpecFiles.read_file(thread, "notes.md")
  end

  test "design thread links package, renders Artifacts drawer, brief preview, and screen preview with viewport toggle",
       %{conn: conn} do
    pkg_dir = create_temp_design_package()
    on_exit(fn -> File.rm_rf!(pkg_dir) end)

    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} =
      Threads.create_thread(ws, %{
        title: "Thread types UX",
        thread_type: "design"
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    refute html =~ "Run spec"
    refute html =~ "role-model-trigger-builder"
    assert has_element?(view, "#design-package-path-form")
    assert length(Regex.scan(~r/<h1\b/, html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, html)) == 1

    # Link design package inline
    view
    |> form("#design-package-path-form", design_package_path: pkg_dir)
    |> render_submit()

    artifacts_html = render(view)
    assert artifacts_html =~ ~s(id="design-artifacts-drawer")
    assert artifacts_html =~ "brief.md"
    assert artifacts_html =~ ~s(id="design-screen-card-01-research-chat")
    assert artifacts_html =~ "/design-assets/screens/01-research-chat.html"
    assert length(Regex.scan(~r/bg-cta text-white/, artifacts_html)) <= 1

    # Toggle Read brief
    view |> element("#design-read-brief-btn") |> render_click()
    assert render(view) =~ ~s(id="design-brief-preview")
    assert render(view) =~ "Explore Spec, Research, and Design thread workflows."

    # Open screen preview & toggle 1280 / 1440 captures
    view
    |> element("#design-screen-card-01-research-chat button", "Preview")
    |> render_click()

    preview_html = render(view)
    assert preview_html =~ ~s(id="design-artifact-preview")
    assert preview_html =~ "captures/01-research-chat@1280.png"
    assert preview_html =~ "Single preferred-aware model pill."
    assert preview_html =~ "Open in browser"
    assert length(Regex.scan(~r/bg-cta text-white/, preview_html)) == 1

    view
    |> element("#design-artifact-preview button", "1440×900")
    |> render_click()

    assert render(view) =~ "captures/01-research-chat@1440.png"

    # Back to artifacts grid
    view |> element("#design-back-to-artifacts") |> render_click()
    assert render(view) =~ ~s(id="design-artifacts-drawer")

    # Design composer routes with mode: :design
    view
    |> form("#thread-composer-form", composer: %{body: "Tighten spacing on the drawer header."})
    |> render_submit()

    assert_received {:fake_runtime,
                     {:run_planner, tid, "Tighten spacing on the drawer header.", [mode: :design]}}

    assert tid == thread.id
  end

  test "spawning a linked Spec thread from Research carries files, shows bidirectional backlinks, and keeps source intact",
       %{conn: conn} do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, research} =
      Threads.create_thread(ws, %{
        title: "Auth token lifecycle",
        thread_type: "research"
      })

    {:ok, _} =
      SpecFiles.write_file(
        research,
        "findings.md",
        "# Findings\n\nAdd 15s grace window in TokenVerifier.valid?/2.\n"
      )

    {:ok, _} = SpecFiles.write_file(research, "notes.md", "# Raw scratchpad\n")

    {:ok, _} =
      Threads.create_message(research, %{
        role: "planner",
        author: "Researcher",
        kind: "chat",
        body: "No DB migration needed; superseded_at already exists."
      })

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{research.id}")

    # Open Create linked spec modal
    view |> element("#research-create-spec-btn") |> render_click()

    modal_html = render(view)
    assert modal_html =~ ~s(id="handoff-modal")
    assert modal_html =~ "Create linked spec thread"
    assert modal_html =~ "stays intact"
    assert modal_html =~ "findings.md"
    assert modal_html =~ "notes.md"
    assert length(Regex.scan(~r/bg-cta text-white/, modal_html)) == 1

    # Submit handoff keeping only findings.md
    view
    |> form("#handoff-modal-form",
      handoff: %{
        title: "Token refresh spec",
        repo_path: "/tmp/harbor-api",
        summary: "Implement a 15s dual-accept grace window in TokenVerifier.valid?/2.",
        selected_artifacts: ["note:findings.md"]
      }
    )
    |> render_submit()

    spawned = Threads.get_thread_by_slug(ws.id, "token-refresh-spec")
    assert spawned != nil
    assert spawned.thread_type == "spec"
    assert spawned.source_thread_id == research.id

    # Carried over findings.md only (not notes.md, and did not auto-create spec.md)
    assert {:ok, copied} = SpecFiles.read_file(spawned, "findings.md")
    assert copied =~ "15s grace window"
    assert {:error, :enoent} = SpecFiles.read_file(spawned, "notes.md")
    refute SpecFiles.spec_ready?(spawned)

    # Spawned Spec thread UI: Lineage popover with provenance backlink, carried file pinned, Write spec / gated Run spec, Channel Models popover with all 4 roles
    spec_html = render(view)
    assert has_element?(view, "#thread-lineage-trigger")
    assert spec_html =~ "findings.md"
    assert spec_html =~ "Write spec"
    assert spec_html =~ "Fast spec"
    assert spec_html =~ "Write spec.md before running"
    assert has_element?(view, "#composer-roles-trigger")
    view |> element("#composer-roles-trigger") |> render_click()
    roles_html = render(view)
    assert roles_html =~ "role-model-trigger-planner"
    assert roles_html =~ "role-model-trigger-builder"
    assert roles_html =~ "role-model-trigger-reviewer"
    view |> element("#composer-roles-trigger") |> render_click()
    assert length(Regex.scan(~r/<h1\b/, spec_html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, spec_html)) == 1

    # Open Lineage popover -> see provenance backlink -> click back to intact Research thread with Spawned spec backlink!
    view |> element("#thread-lineage-trigger") |> render_click()
    assert has_element?(view, "#provenance-backlink", "auth-token-lifecycle")
    assert render(view) =~ "From research:"

    view |> element("#provenance-backlink") |> render_click()

    back_html = render(view)
    assert back_html =~ "auth-token-lifecycle"
    view |> element("#thread-lineage-trigger") |> render_click()
    assert has_element?(view, "#spawned-backlink-#{spawned.id}", "#token-refresh-spec")
    assert Threads.get_thread!(research.id).thread_type == "research"
    assert {:ok, _} = SpecFiles.read_file(research, "notes.md")
  end

  test "spawning a linked Spec thread from Design carries brief.md and shows From design provenance",
       %{conn: conn} do
    pkg_dir = create_temp_design_package()
    on_exit(fn -> File.rm_rf!(pkg_dir) end)

    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, design} =
      Threads.create_thread(ws, %{
        title: "Thread types UX",
        thread_type: "design",
        design_package_path: pkg_dir
      })

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{design.id}")

    view |> element("#design-create-spec-btn") |> render_click()
    assert render(view) =~ "Design brief (brief.md)"

    view
    |> form("#handoff-modal-form",
      handoff: %{
        title: "Multi type threads spec",
        repo_path: "/tmp/harbor-api",
        summary: "Implement Spec, Research, and Design threads per brief.md.",
        selected_artifacts: ["design:brief.md", "design:screens/01-research-chat.html"]
      }
    )
    |> render_submit()

    spawned = Threads.get_thread_by_slug(ws.id, "multi-type-threads-spec")
    assert spawned.thread_type == "spec"
    assert spawned.source_thread_id == design.id
    assert {:ok, brief} = SpecFiles.read_file(spawned, "brief.md")
    assert brief =~ "Multi-Type Threads Brief"

    spec_html = render(view)
    assert spec_html =~ "brief.md"
    view |> element("#thread-lineage-trigger") |> render_click()
    assert has_element?(view, "#provenance-backlink", "thread-types-ux")
    assert render(view) =~ "From design:"
  end

  test "research progress card shows Research, Stop research, live tool activity & preview while running and collapses on completion",
       %{conn: conn} do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} =
      Threads.create_thread(ws, %{
        title: "Auth token lifecycle",
        thread_type: "research",
        status: "planning"
      })

    Application.put_env(:factory_harness_ui, :fake_active_planners, [thread.id])

    {:ok, progress_msg} =
      Threads.create_message(thread, %{
        role: "planner",
        author: "Codex",
        kind: "progress",
        body: "Researching repository...",
        metadata: %{
          "kind" => "spec_lifecycle",
          "mode" => "research",
          "state" => "running",
          "steps" => [
            %{
              "index" => 1,
              "label" => "Explore codebase",
              "description" => "Inspect repository files and write findings",
              "status" => "running"
            }
          ],
          "active_activity" => ~s(rg "rotate" lib/),
          "live_preview" => "Found SessionStore.rotate/2 revoking parent token family.",
          "tool_activities" => [
            %{
              "id" => "item_1",
              "kind" => "search",
              "label" => "session_store.ex",
              "status" => "completed",
              "exit_code" => 0,
              "summary" => "Matched 3 lines"
            },
            %{
              "id" => "item_2",
              "kind" => "command",
              "label" => ~s(rg "rotate" lib/),
              "status" => "running",
              "exit_code" => nil,
              "summary" => nil
            }
          ]
        }
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Research label & stop button (never "Write spec" / "Stop planning")
    assert has_element?(view, "#spec-lifecycle-#{progress_msg.id}", "Research")
    assert has_element?(view, "#spec-lifecycle-#{progress_msg.id} button", "Stop research")
    refute has_element?(view, "#spec-lifecycle-#{progress_msg.id}", "Write spec")
    refute has_element?(view, "#spec-lifecycle-#{progress_msg.id}", "Stop planning")

    # Sidebar stays closed by default; channel shows live status indicator & stream trigger
    refute has_element?(view, "#planner-thread-pane")
    assert has_element?(view, "#spec-lifecycle-active-#{progress_msg.id}", ~s(rg "rotate" lib/))
    assert has_element?(view, "#spec-lifecycle-active-#{progress_msg.id}", "2 tool steps")
    assert has_element?(view, "#spec-lifecycle-open-stream-#{progress_msg.id}", "Open live stream")

    # Opening the sidebar renders the streamed tools and preview inside the dark terminal pane
    view |> element("#spec-lifecycle-open-stream-#{progress_msg.id}") |> render_click()
    assert has_element?(view, "#planner-thread-pane")
    assert has_element?(view, "#planner-stream-#{progress_msg.id}", "session_store.ex")
    assert has_element?(view, "#planner-stream-#{progress_msg.id}", ~s(rg "rotate" lib/))

    assert has_element?(
             view,
             "#planner-stream-#{progress_msg.id}",
             "Found SessionStore.rotate/2 revoking parent token family."
           )

    assert length(Regex.scan(~r/<h1\b/, html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, html)) <= 1

    # Close sidebar and transition progress card to completed
    view |> element("#planner-thread-close") |> render_click()
    refute has_element?(view, "#planner-thread-pane")

    Application.put_env(:factory_harness_ui, :fake_active_planners, [])
    {:ok, _} = Threads.update_thread_status(thread, "draft")

    {:ok, _} =
      Threads.update_message(progress_msg, %{
        metadata: %{
          "kind" => "spec_lifecycle",
          "mode" => "research",
          "state" => "completed",
          "steps" => [
            %{
              "index" => 1,
              "label" => "Explore codebase",
              "description" => "Inspect repository files and write findings",
              "status" => "completed",
              "duration_ms" => 1400
            }
          ],
          "active_activity" => nil,
          "live_preview" => nil,
          "tool_activities" => [
            %{
              "id" => "item_1",
              "kind" => "search",
              "label" => "session_store.ex",
              "status" => "completed",
              "exit_code" => 0,
              "summary" => "Matched 3 lines"
            },
            %{
              "id" => "item_2",
              "kind" => "command",
              "label" => ~s(rg "rotate" lib/),
              "status" => "completed",
              "exit_code" => 0,
              "summary" => nil
            }
          ]
        }
      })

    Threads.broadcast_thread_updated(thread)
    _ = render(view)

    refute has_element?(view, "#spec-lifecycle-active-#{progress_msg.id}")
    assert has_element?(view, "#spec-lifecycle-summary-#{progress_msg.id}", "Used 2 tool steps")
    assert has_element?(view, "#spec-lifecycle-open-stream-#{progress_msg.id}", "Open stream")
  end

  test "design progress card shows Design exploration and Stop design", %{conn: conn} do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} =
      Threads.create_thread(ws, %{
        title: "Thread types UX",
        thread_type: "design",
        status: "planning"
      })

    Application.put_env(:factory_harness_ui, :fake_active_planners, [thread.id])

    {:ok, progress_msg} =
      Threads.create_message(thread, %{
        role: "planner",
        author: "Codex",
        kind: "progress",
        body: "Exploring design...",
        metadata: %{
          "kind" => "spec_lifecycle",
          "mode" => "design",
          "state" => "running",
          "steps" => [
            %{"index" => 1, "label" => "Design exploration", "status" => "running"}
          ]
        }
      })

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    assert has_element?(view, "#spec-lifecycle-#{progress_msg.id}", "Design exploration")
    assert has_element?(view, "#spec-lifecycle-#{progress_msg.id} button", "Stop design")
    refute has_element?(view, "#spec-lifecycle-#{progress_msg.id}", "Write spec")
    refute has_element?(view, "#spec-lifecycle-#{progress_msg.id}", "Stop planning")
  end
end
