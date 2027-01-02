defmodule FactoryHarnessUiWeb.DesignStageTest do
  use FactoryHarnessUiWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{DesignArtifacts, DesignSystems, Threads, Workspaces}
  alias FactoryHarnessUi.Design.{Handoff, Revisions}

  @moduletag :tmp_dir
  @one ~s(<!doctype html><body><!-- Café --><a class="bg-[#186756]" data-pg-link-screen="two">Next</a></body>)
  @two ~s(<body><p style="color:#186756">Travel</p></body>)

  setup %{tmp_dir: dir} do
    old = Application.fetch_env!(:factory_harness_ui, :state_dir)

    on_exit(fn ->
      Application.put_env(:factory_harness_ui, :state_dir, old)
      File.rm_rf!(dir)
    end)

    Application.put_env(:factory_harness_ui, :state_dir, Path.join(dir, "state"))
    repo = Path.join(dir, "source")
    File.mkdir!(repo)
    {:ok, ws} = Workspaces.create_workspace(%{name: "Travel", repo_paths: [repo]})
    {:ok, system} = DesignSystems.create_package(ws, "Guide", "")
    File.write!(Path.join(system.package_path, "theme.css"), "@theme { --color-pine: #186756; }")
    {:ok, ws} = DesignSystems.assign_system(ws, nil, system.id)
    {:ok, path} = DesignArtifacts.scaffold_package(ws, %{title: "Booking"})
    one = Path.join(path, "screens/one.html")
    two = Path.join(path, "screens/two.html")
    File.write!(one, @one)
    File.write!(two, @two)
    {:ok, thread} = Threads.create_thread(ws, %{thread_type: "design", design_package_path: path})

    %{
      ws: ws,
      thread: thread,
      path: path,
      one: one,
      two: two,
      url: "/workspaces/#{ws.id}/threads/#{thread.id}"
    }
  end

  # mix test --only handoff_cas test/factory_harness_ui_web/live/design_stage_test.exs
  @tag :handoff_cas
  test "snaps one observed batch, refuses a stale undo and restores a selected version", c do
    {:ok, view, _} = live(c.conn, c.url)
    render_click(view, :studio_expand)
    render_click(view, :studio_snap)
    snapped = File.read!(c.one)
    assert snapped == String.replace(@one, "bg-[#186756]", "bg-pine")
    assert File.read!(c.two) =~ "text-pine"

    File.write!(c.two, "External edit")
    render_click(view, :studio_undo)
    assert File.read!(c.one) == snapped
    assert File.read!(c.two) == "External edit"

    render_click(view, :studio_reload)
    [_, original] = Revisions.list(c.ws.id, c.path, "screens/one.html")
    view |> element("[phx-click=focus][phx-value-id=one]") |> render_click()
    view |> element("[phx-value-choice=history]") |> render_click()
    view |> element("[phx-click=version][phx-value-id='#{original.id}']") |> render_click()
    view |> element("[phx-click=restore]") |> render_click()
    assert File.read!(c.one) == @one
    render(view)
    render_click(view, :studio_undo)
    assert File.read!(c.one) == snapped
  end

  # mix test --only flow_contract test/factory_harness_ui_web/live/design_stage_test.exs
  @tag :flow_contract
  test "the saved handoff graph and purity describe the exact selected screen bytes", c do
    {:ok, spec} = Threads.spawn_spec_from_thread(c.thread, %{})
    data = File.read!(Path.join(spec.spec_dir, "handoff-contract.json"))
    contract = Jason.decode!(data)
    assert contract["design_system"]["light_tokens"]["--color-pine"] == "#186756"
    assert [%{"from_id" => "one", "to_id" => "two"}] = contract["flow_graph"]["edges"]
    assert [screen, _] = contract["screens"]
    assert screen["sha256"] == Revisions.digest(@one)
    assert screen["purity"]["snappable_count"] == 1
    assert [%{"to_id" => "two"}] = screen["flow_links_out"]

    assert Jason.encode!(
             Handoff.compile_contract(c.thread, DesignArtifacts.inspect_package(c.path)),
             pretty: true
           ) <> "\n" == data
  end

  # mix test --only preview_scope test/factory_harness_ui_web/live/design_stage_test.exs
  @tag :preview_scope
  test "preview sandbox and revision scopes apply even on direct navigation", c do
    [revision | _] = Revisions.observe(c.ws.id, c.path)
    url = "/workspaces/#{c.ws.id}/design-revisions/#{revision.id}/preview?thread="

    for route <- [
          url <> to_string(c.thread.id),
          c.url <> "/design-assets/screens/one.html?mode=light"
        ] do
      result = get(c.conn, route)
      assert result.status == 200
      assert [policy] = get_resp_header(result, "content-security-policy")
      assert policy =~ "sandbox allow-scripts;"
      refute policy =~ "allow-same-origin"
      assert get_resp_header(result, "x-content-type-options") == ["nosniff"]
    end

    {:ok, other} = Threads.create_thread(c.ws, %{thread_type: "design"})
    assert get(c.conn, url <> to_string(other.id)).status == 404
    {:ok, foreign} = Workspaces.create_workspace(%{name: "Other", repo_paths: c.ws.repo_paths})

    assert get(
             c.conn,
             "/workspaces/#{foreign.id}/design-revisions/#{revision.id}/preview?thread=#{c.thread.id}"
           ).status == 404
  end

  test "Concept A workbench: floating dock, focus subbar, vertical inspector, and tabbed right rail",
       c do
    {:ok, view, html} = live(c.conn, c.url)
    assert has_element?(view, "#design-readiness-toggle")
    assert html =~ "Readiness · 2 drift"

    # Expand into unified split workbench
    render_click(view, :studio_expand)
    assert has_element?(view, ".studio-split .studio-topbar")
    assert has_element?(view, ".studio-right-rail .studio-rail-tabs")
    assert has_element?(view, ".dt-dock[role=toolbar]")
    assert has_element?(view, ".dt-dock button[phx-value-name=components]")

    # Switch right rail to Readiness tab and snap screens to @theme
    view
    |> element(".studio-rail-tab[phx-click=studio_right_tab][phx-value-tab=readiness]")
    |> render_click()

    assert has_element?(view, ".studio-right-rail aside.studio-readiness")
    refute has_element?(view, ".studio-right-rail aside.studio-readiness button", "Close")

    snap_html = render_click(view, :studio_snap)
    assert snap_html =~ "Readiness · Clean"

    # Switch right rail back to Chat
    view
    |> element(".studio-rail-tab[phx-click=studio_right_tab][phx-value-tab=chat]")
    |> render_click()

    assert has_element?(view, ".studio-right-rail .studio-chat")

    # Focus a screen -> slim subbar + bottom dock gains Pick/Sketch/Visual edit
    view |> element("button[phx-click=focus][phx-value-id=one]") |> render_click()
    assert has_element?(view, ".studio-subbar .studio-mode-tabs")
    assert has_element?(view, ".dt-dock button[phx-value-mode=pick]")
    assert has_element?(view, ".dt-dock button[phx-value-mode=sketch]")
    assert has_element?(view, ".dt-dock button[phx-value-mode=edit]")

    # Open Visual Edit -> vertical inspector drawer + studio-has-inspector class
    view |> element(".dt-dock button[phx-value-mode=edit]") |> render_click()
    assert has_element?(view, "section.studio-has-inspector")
    assert has_element?(view, "aside.dt-editor[aria-label='Visual inspector']")

    # Inline design error without floating flash toast
    err_html = render_change(view, :studio_bind, %{"system" => "999999"})
    assert err_html =~ "Choose a system from this workspace."
    assert has_element?(view, "button[phx-click=studio_dismiss_error]")
    render_click(view, :studio_dismiss_error)
    refute has_element?(view, "button[phx-click=studio_dismiss_error]")
  end

  test "mobile notice links to tokens and returns to chat closing stage and Readiness in one step",
       c do
    {:ok, view, _html} = live(c.conn, c.url)
    render_click(view, :studio_expand)

    assert has_element?(view, "#design-studio-mobile-notice")

    assert has_element?(
             view,
             "#design-studio-mobile-tokens-link[href='/workspaces/#{c.ws.id}/design-systems/guide?tab=tokens']"
           )

    # Open the Readiness panel inside Design Studio before tapping Back to thread chat
    view
    |> element("button[phx-click=studio_right_tab][phx-value-tab=readiness]")
    |> render_click()

    assert has_element?(view, "aside[aria-label='Handoff readiness']")
    assert has_element?(view, "#thread-chat-pane[hidden]")

    # Clicking the mobile back button dismisses both the stage and Readiness drawer in one tap
    view |> element("#design-studio-mobile-back-btn") |> render_click()
    refute has_element?(view, "#design-studio-mobile-notice")
    refute has_element?(view, "aside[aria-label='Handoff readiness']")
    assert has_element?(view, "#thread-chat-pane:not([hidden])")
  end

  # mix test --only studio_back_to_chat test/factory_harness_ui_web/live/design_stage_test.exs
  @tag :studio_back_to_chat
  test "returning to chat closes the expanded stage and active readiness panel", c do
    alias FactoryHarnessUiWeb.ThreadLive.DesignStudio

    socket =
      %Phoenix.LiveView.Socket{}
      |> DesignStudio.reset()
      |> Phoenix.Component.assign(
        active_thread: c.thread,
        design_package: DesignArtifacts.inspect_package(c.path),
        design_stage: true,
        design_readiness: true
      )

    returned = DesignStudio.event("expand", %{"return" => "chat"}, socket)
    refute returned.assigns.design_stage
    refute returned.assigns.design_readiness
  end
end
