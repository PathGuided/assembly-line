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
end
