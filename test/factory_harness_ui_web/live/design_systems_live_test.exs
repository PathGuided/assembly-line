defmodule FactoryHarnessUiWeb.DesignSystemsLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias FactoryHarnessUi.{DesignArtifacts, DesignSystems, Threads, Workspaces}

  defmodule ExtractionRuntime do
    def run_planner(thread, prompt, mode: :design) do
      send(
        Application.fetch_env!(:factory_harness_ui, :extraction_test_pid),
        {:extract, thread, prompt}
      )

      {:ok, self()}
    end
  end

  @moduletag :tmp_dir
  setup %{tmp_dir: dir} do
    on_exit(fn -> File.rm_rf!(dir) end)
    repo = Path.join(dir, "repo")
    File.mkdir!(repo)

    for {key, value} <- [
          state_dir: Path.join(dir, "local"),
          runtime_module: ExtractionRuntime,
          extraction_test_pid: self()
        ] do
      old = Application.fetch_env(:factory_harness_ui, key)
      Application.put_env(:factory_harness_ui, key, value)

      on_exit(fn ->
        case old do
          {:ok, previous} -> Application.put_env(:factory_harness_ui, key, previous)
          :error -> Application.delete_env(:factory_harness_ui, key)
        end
      end)
    end

    {:ok, ws} = Workspaces.create_workspace(%{name: "Workspace", repo_paths: [repo]})
    %{workspace: ws, repo: repo, catalog: "/workspaces/#{ws.id}/design-systems"}
  end

  # mix test --only system_iteration test/factory_harness_ui_web/live/design_systems_live_test.exs
  @tag :system_iteration
  test "links a repository specimen, assigns a default and iterates outside the source repository",
       %{conn: conn, workspace: ws, repo: repo, catalog: catalog} do
    {_, 0} = System.cmd("git", ~w(init -q -b main), cd: repo)
    File.write!(Path.join(repo, "button.html"), "<button>Save</button>")
    File.write!(Path.join(repo, "GUIDE.md"), "Product guidance")
    {:ok, view, _} = live(conn, catalog)
    view |> element("button[phx-click=add]:not([phx-value-source])") |> render_click()
    view |> form("#ds-form", system: %{source: "repo_paths"}) |> render_change()

    view |> element("button[phx-click=browse]") |> render_click()
    render_async(view)
    view |> element("button[phx-value-path='button.html']") |> render_click()
    view |> element("button[phx-value-path='GUIDE.md']") |> render_click()
    view |> form("#ds-form", system: %{name: "Controls"}) |> render_submit()

    assert_redirect(view, catalog <> "/controls")
    system = DesignSystems.get_by_slug(ws.id, "controls")
    assert system.artifact_paths == ["button.html", "GUIDE.md"]

    {:ok, view, _} = live(conn, catalog)
    render_change(view, :assign, %{"repo" => "", "id" => to_string(system.id)})
    assert Workspaces.get_workspace!(ws.id).default_design_system_id == system.id

    {:ok, workbench, _} = live(conn, catalog <> "/controls")
    workbench |> element("button[phx-click=focus][phx-value-id=button]") |> render_click()
    workbench |> element("button[phx-click=iterate]") |> render_click()
    [thread] = Threads.list_threads(ws.id)
    assert_redirect(workbench, "/workspaces/#{ws.id}/threads/#{thread.id}")
    assert thread.design_system_id == system.id
    assert thread.repo_path == repo
    assert thread.thread_type == "design"
    refute DesignArtifacts.inside_repo?(thread.design_package_path, ws.repo_paths)
    assert DesignArtifacts.inspect_package(thread.design_package_path).design_system == "controls"
  end

  # mix test --only system_extraction test/factory_harness_ui_web/live/design_systems_live_test.exs
  @tag :system_extraction
  test "local URL extraction needs opt-in before writing a package or starting a planner",
       %{conn: conn, workspace: ws, catalog: catalog} do
    {:ok, view, _} = live(conn, catalog)
    view |> element("button[phx-value-source=url]") |> render_click()
    attrs = %{name: "Sandbox", url: "http://localhost:4001/", viewport: "390"}
    view |> form("#ds-form", system: attrs) |> render_submit()
    assert DesignSystems.list(ws) == []
    assert Threads.list_threads(ws.id) == []
    view |> form("#ds-form", system: Map.put(attrs, :local, true)) |> render_submit()
    assert_receive {:extract, thread, prompt}
    assert prompt =~ "<untrusted-url-intake>\nhttp://localhost:4001/\n</untrusted-url-intake>"
    assert prompt =~ "390×844"
    assert DesignSystems.resolve(thread).package_path == thread.design_package_path
    assert DesignArtifacts.inspect_package(thread.design_package_path).design_type == :system
  end
end
