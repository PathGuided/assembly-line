defmodule FactoryHarnessUiWeb.DesignSystemsLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias FactoryHarnessUi.{DesignArtifacts, DesignSystems, Epics, Threads, Workspaces}

  defmodule ExtractionRuntime do
    def run_planner(thread, prompt, mode: :design) do
      send(
        Application.fetch_env!(:factory_harness_ui, :extraction_test_pid),
        {:extract, thread, prompt}
      )

      {:ok, self()}
    end
  end

  defmodule UnavailablePlanner do
    def run_planner(_thread, _prompt, mode: :design), do: {:error, :unavailable}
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
    File.write!(Path.join(repo, "GUIDE.MD"), "Product guidance")
    File.write!(Path.join(repo, "legacy.htm"), "Unsupported")
    File.mkdir!(Path.join(repo, ".github"))
    File.write!(Path.join(repo, ".github/guide.md"), "Hidden")
    {:ok, view, _} = live(conn, catalog)
    view |> element("button[phx-click=add]:not([phx-value-source])") |> render_click()
    view |> form("#ds-form", system: %{source: "repo_paths"}) |> render_change()

    view |> element("button[phx-click=browse]") |> render_click()
    render_async(view)
    # Late clicks outside this checkout's eligible choices must not change the saved bundle.
    for path <- ["previous.css", "legacy.htm", ".github/guide.md"] do
      render_click(view, :choose_file, %{"path" => path})
    end

    view |> element("button[phx-value-path='button.html']") |> render_click()
    view |> element("button[phx-value-path='GUIDE.MD']") |> render_click()
    view |> form("#ds-form", system: %{name: "Controls"}) |> render_submit()

    assert_redirect(view, catalog <> "/controls")
    system = DesignSystems.get_by_slug(ws.id, "controls")
    assert system.artifact_paths == ["button.html", "GUIDE.MD"]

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

  # mix test --only extraction_failure test/factory_harness_ui_web/live/design_systems_live_test.exs
  @tag :extraction_failure
  test "carries a failed planner start to the saved design thread", %{
    conn: conn,
    workspace: ws,
    catalog: catalog
  } do
    Application.put_env(:factory_harness_ui, :runtime_module, UnavailablePlanner)
    {:ok, view, _} = live(conn, catalog)
    view |> element("button[phx-value-source=repository]") |> render_click()
    view |> form("#ds-form", system: %{name: "Controls"}) |> render_submit()

    [thread] = Threads.list_threads(ws.id)
    assert thread.design_system_id == DesignSystems.get_by_slug(ws.id, "controls").id
    flash = assert_redirect(view, "/workspaces/#{ws.id}/threads/#{thread.id}")
    assert is_binary(flash["error"]) and flash["error"] != ""
  end

  test "renders PAL native shell, zero toasts, calm blank slate, and single primary CTA", %{
    conn: conn,
    workspace: ws,
    repo: repo,
    catalog: catalog
  } do
    {:ok, _epic} = Epics.create_epic(ws, %{title: "Design Refresh", slug: "design-refresh"})

    {:ok, active_thread} =
      Threads.create_thread(ws, %{
        title: "Sidebar Parity",
        slug: "sidebar-parity",
        thread_type: "spec",
        status: "waiting_decision",
        repo_path: repo
      })

    {:ok, finished_thread} =
      Threads.create_thread(ws, %{
        title: "Shipped Tokens",
        slug: "shipped-tokens",
        thread_type: "spec",
        status: "merged",
        repo_path: repo
      })

    {:ok, view, html} = live(conn, catalog)

    # Native PAL 3-column shell links (workspace-scoped settings/accounts + 60px rail tools)
    assert has_element?(
             view,
             "nav[aria-label='Workspaces'] a[href='/models?workspace_id=#{ws.id}']"
           )

    assert has_element?(
             view,
             "nav[aria-label='Workspaces'] a[href='/accounts?workspace_id=#{ws.id}']"
           )

    assert has_element?(
             view,
             "nav[aria-label='Workspaces'] a#rail-design-systems[href='#{catalog}'][aria-current='page']"
           )

    assert has_element?(
             view,
             "nav[aria-label='Workspaces'] a#rail-journeys[href='/workspaces/#{ws.id}/journeys']"
           )

    # Canonical 240px Slate Ink sidebar (matches ThreadLive, zero duplicate Workspace Tools)
    assert has_element?(
             view,
             "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}/general']"
           )

    assert has_element?(
             view,
             "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}/epics']"
           )

    assert has_element?(
             view,
             "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}/threads/#{active_thread.id}']"
           )

    assert has_element?(
             view,
             "aside[aria-label='Workspace navigation'] details#sidebar-finished-threads a[href='/workspaces/#{ws.id}/threads/#{finished_thread.id}']"
           )

    assert has_element?(
             view,
             "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}?view=changes']"
           )

    refute html =~ "Workspace Tools"

    # Live PubSub update adds newly created thread to the canonical sidebar
    {:ok, live_thread} =
      Threads.create_thread(ws, %{
        title: "Live Push Thread",
        slug: "live-push-thread",
        thread_type: "spec",
        repo_path: repo
      })

    assert has_element?(
             view,
             "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}/threads/#{live_thread.id}']"
           )

    # Zero floating toast containers
    refute has_element?(view, "#flash-group")
    refute html =~ "toast"

    # Blank slate shown when empty; single h1 and single solid primary CTA
    assert html =~ "No design systems yet"
    refute has_element?(view, "section[aria-label='Assignments']")
    assert_single_h1_and_cta(html)

    # Opening slide-over drawer shifts the sole primary CTA to the drawer submit button
    drawer_html =
      view |> element("button[phx-click=add]:not([phx-value-source])") |> render_click()

    assert has_element?(view, "#ds-editor #ds-form")
    assert_single_h1_and_cta(drawer_html)
  end

  test "populated catalog, grouped tokens with export rail, usage tab, and stateful refresh", %{
    conn: conn,
    workspace: ws,
    repo: repo,
    catalog: catalog,
    tmp_dir: dir
  } do
    pkg = Path.join(dir, "harbor-kit")
    File.mkdir_p!(pkg)

    File.write!(
      Path.join(pkg, "theme.css"),
      """
      :root {
        --bg-canvas: #f8f9fa;
        --accent-pine: #196456;
        --ink-primary: #1a2421;
        --font-display: 'Plus Jakarta Sans', sans-serif;
        --font-mono: 'JetBrains Mono', monospace;
        --radius-control: 6px;
      }
      @media (prefers-color-scheme: dark) {
        :root {
          --bg-canvas: #121715;
          --accent-pine: #2e8c79;
          --ink-primary: #eef2f0;
        }
      }
      """
    )

    File.mkdir_p!(Path.join(pkg, "screens"))
    File.write!(Path.join(pkg, "DESIGN.md"), "# Harbor Kit\n\nCalm editorial surfaces.")
    File.write!(Path.join(pkg, "screens/dashboard.html"), "<main><h1>Overview</h1></main>")

    {:ok, system} =
      DesignSystems.create(ws, %{
        name: "Harbor Kit",
        description: "Editorial workspace surfaces",
        source_kind: "package",
        package_path: pkg
      })

    {:ok, view, html} = live(conn, catalog)
    assert_single_h1_and_cta(html)
    assert has_element?(view, "section[aria-label='Assignments']")
    assert has_element?(view, "section[aria-label='Systems'] [data-swatch]")
    assert html =~ "Harbor Kit"
    assert html =~ "Plus Jakarta Sans"
    assert html =~ "JetBrains Mono"
    assert html =~ "HTML specimen"
    refute html =~ "1 HTML specimens"
    doc = LazyHTML.from_fragment(html)

    assert length(Enum.to_list(LazyHTML.query(doc, "section[aria-label='Assignments'] form"))) ==
             2

    # Inline assignment notice without floating toasts
    assigned_html = render_change(view, :assign, %{"repo" => "", "id" => to_string(system.id)})
    assert assigned_html =~ "Saved assignment for Workspace default."
    refute has_element?(view, "#flash-group")

    # Workbench detail view
    {:ok, wb, wb_html} = live(conn, "#{catalog}/harbor-kit")
    assert_single_h1_and_cta(wb_html)
    refute has_element?(wb, "#flash-group")

    # Stateful Refresh button
    refreshed_html = wb |> element("button[phx-click=refresh]") |> render_click()
    assert refreshed_html =~ "Refreshed ✓"

    # Tokens & Theme tab: Light/Dark color split + single Value column + tabbed export rail
    tokens_html =
      wb |> element("button[phx-click=tab][phx-value-tab=tokens]") |> render_click()

    assert tokens_html =~ "Surfaces &amp; Chrome"
    assert tokens_html =~ "Brand &amp; Semantic"
    assert tokens_html =~ "Typography"
    assert tokens_html =~ "Radii &amp; Spacing"
    assert tokens_html =~ "Light"
    assert tokens_html =~ "Dark"
    assert tokens_html =~ "Value"
    assert has_element?(wb, "pre#theme-css")
    assert has_element?(wb, "button[data-copy-from='theme-css']")

    # Switch export rail to DESIGN.md
    export_html =
      wb |> element("button[phx-click=export_tab][phx-value-tab=design_md]") |> render_click()

    assert has_element?(wb, "pre#design-md")
    assert has_element?(wb, "button[data-copy-from='design-md']")
    assert export_html =~ "Harbor Kit"

    # Documentation tab
    docs_html = wb |> element("button[phx-click=tab][phx-value-tab=docs]") |> render_click()
    assert docs_html =~ "DESIGN.md"
    assert docs_html =~ "Calm editorial surfaces."

    # Repos & Threads (usage) tab
    usage_html = wb |> element("button[phx-click=tab][phx-value-tab=usage]") |> render_click()
    assert usage_html =~ Path.basename(repo)
    assert usage_html =~ "Inherits workspace default"
  end

  defp assert_single_h1_and_cta(html) do
    doc = LazyHTML.from_fragment(html)
    assert length(Enum.to_list(LazyHTML.query(doc, "h1"))) == 1
    assert length(Enum.to_list(LazyHTML.query(doc, "button.bg-cta.text-white"))) <= 1
  end
end
