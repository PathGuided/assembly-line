defmodule FactoryHarnessUiWeb.JourneysLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{DesignArtifacts, Epics, Journeys, Threads, Workspaces}

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    repo_web = Path.join(root, "marketing")
    repo_app = Path.join(root, "app")
    File.mkdir_p!(repo_web)
    File.mkdir_p!(repo_app)

    previous = Application.fetch_env!(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, Path.join(root, "state"))
    on_exit(fn -> Application.put_env(:factory_harness_ui, :state_dir, previous) end)

    {:ok, ws} =
      Workspaces.create_workspace(%{name: "PAL Product", repo_paths: [repo_web, repo_app]})

    %{root: root, workspace: ws, repo_web: repo_web, repo_app: repo_app}
  end

  test "receiving an empty graph update does not publish another one", %{
    conn: conn,
    workspace: ws
  } do
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/journeys")
    Workspaces.subscribe(ws.id)
    send(view.pid, {:product_graph_updated, ws.id})
    render(view)
    refute_received {:product_graph_updated, _}
  end

  test "discovery runs in the thread folder and can publish to both graph collections", %{
    conn: conn,
    workspace: ws
  } do
    parent = self()
    previous = Application.fetch_env(:factory_harness_ui, :planner_cmd_fun)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:factory_harness_ui, :planner_cmd_fun, value)
        :error -> Application.delete_env(:factory_harness_ui, :planner_cmd_fun)
      end
    end)

    Application.put_env(:factory_harness_ui, :planner_cmd_fun, fn ctx ->
      [_, surfaces, journeys] =
        for ["--add-dir", dir] <- Enum.chunk_every(ctx.args, 2, 1, :discard), do: dir

      {:ok, _} =
        Journeys.Store.write_surface_owner(Path.dirname(surfaces), "pricing", %{
          "slug" => "pricing",
          "screen_id" => "SCRN-001",
          "name" => "Pricing",
          "repository" => "marketing"
        })

      {:ok, _} =
        Journeys.Store.write_journey_owner(Path.dirname(journeys), "JRNY-001", %{
          "journey_id" => "JRNY-001",
          "title" => "Pricing Visit",
          "steps" => [%{"order" => 1, "screen_id" => "SCRN-001"}]
        })

      send(parent, {:discovery, ctx})
      {"Graph ready.", 0}
    end)

    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/journeys")
    view |> element("#empty-map-journeys-btn") |> render_click()
    assert_receive {:discovery, ctx}, 3000
    assert_redirect(view, ~p"/workspaces/#{ws.id}/threads/#{ctx.thread.id}")
    assert ctx.cd == ctx.thread.spec_dir
    assert ctx.mode == :research
    assert {:ok, root} = Journeys.root_dir(ws)
    {:ok, root} = DesignArtifacts.canonical_dir(root)
    dirs = for ["--add-dir", dir] <- Enum.chunk_every(ctx.args, 2, 1, :discard), do: dir
    assert dirs == [ctx.spec_dir, Path.join(root, "surfaces"), Path.join(root, "journeys")]
    assert Enum.all?(dirs, &File.dir?/1)
    assert ctx.full_prompt =~ root
    assert Enum.all?(ws.repo_paths, &String.contains?(ctx.full_prompt, &1))

    if pid =
         GenServer.whereis(
           {:via, Registry, {FactoryHarnessUi.RunRegistry, {:planner, ctx.thread.id}}}
         ) do
      ref = Process.monitor(pid)
      assert_receive {:DOWN, ^ref, :process, ^pid, _}, 3000
    end

    assert {:ok, %{journeys: 1, surfaces: 1}} = Journeys.reindex(ws)
  end

  test "discovery refuses a repository or a redirected collection", %{
    workspace: ws,
    repo_web: repo,
    root: root
  } do
    {:ok, _} = Journeys.configure_root(ws, repo)
    assert {:error, :invalid_graph_output} = Journeys.prepare_discovery(ws)
    refute File.exists?(Path.join(repo, "surfaces"))
    graph = Path.join(root, "graph")
    File.mkdir_p!(graph)
    File.ln_s!(repo, Path.join(graph, "journeys"))
    {:ok, _} = Journeys.configure_root(ws, graph)
    assert {:error, :invalid_graph_output} = Journeys.prepare_discovery(ws)
  end

  test "surface, seam and exit links resolve matching steps across repositories", %{
    conn: conn,
    workspace: ws
  } do
    for {id, slug, repo} <- [
          {"SCRN-001", "pricing", "marketing"},
          {"SCRN-002", "login", "app"},
          {"SCRN-003", "account", "app"},
          {"SCRN-004", "help", "app"}
        ] do
      {:ok, _} =
        Journeys.upsert_surface(ws, %{
          "screen_id" => id,
          "slug" => slug,
          "name" => slug,
          "repository" => repo,
          "implementation_status" => "live"
        })
    end

    {:ok, _} =
      Journeys.upsert_journey(ws, %{
        "journey_id" => "JRNY-001",
        "title" => "Registration",
        "slug" => "registration",
        "status" => "live",
        "steps" => [
          %{"order" => 1, "screen_id" => "SCRN-001"},
          %{
            "order" => 2,
            "surface_id" => "login",
            "exits" => ["Cancel", %{"to_surface_id" => "SCRN-004", "label" => "Help"}]
          },
          %{"order" => 3, "screen_id" => "SCRN-003"}
        ]
      })

    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/journeys/JRNY-001?surface=SCRN-002")
    assert has_element?(view, "[aria-current=step]", "SCRN-002")
    render_patch(view, ~p"/workspaces/#{ws.id}/journeys/JRNY-001?seam=2")
    assert has_element?(view, "[aria-current=step]", "SCRN-002")
    render_patch(view, ~p"/workspaces/#{ws.id}/journeys?repo=marketing")
    view |> element("a[href*='position=2'][href*='SCRN-002']") |> render_click()
    assert_patch(view, "/workspaces/#{ws.id}/journeys/JRNY-001?position=2&surface=SCRN-002")
    render_patch(view, ~p"/workspaces/#{ws.id}/journeys?view=map")
    view |> element("#toggle-exits-btn") |> render_click()
    view |> form("#journeys-search-form", q: "absent") |> render_change()
    refute has_element?(view, "#map-node-SCRN-002")
    view |> form("#journeys-search-form", q: "Registration") |> render_change()
    view |> element("#map-node-SCRN-004") |> render_click()
    view |> element("#surface-map-inspector button", "← SCRN-002") |> render_click()
    view |> element("#surface-map-inspector button", "→ exit") |> render_click()
    view |> element("#edge-map-inspector a") |> render_click()
    assert has_element?(view, "[aria-current=step]", "SCRN-002")
  end

  test "renders onboarding empty state and links an external folder via modal", %{
    conn: conn,
    workspace: ws,
    root: root
  } do
    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/journeys")
    assert html =~ "Map your screens and how they connect"

    ext = Path.join(root, "graph_dir")
    File.mkdir_p!(Path.join(ext, "surfaces/pricing"))
    File.mkdir_p!(Path.join(ext, "journeys/JRNY-001"))

    File.write!(
      Path.join(ext, "surfaces/pricing/surface.json"),
      Jason.encode!(%{
        "screen_id" => "SCRN-001",
        "slug" => "pricing",
        "name" => "Pricing",
        "repository" => "marketing",
        "route_pattern" => "/pricing",
        "implementation_status" => "live",
        "polish" => %{"state" => "polished"}
      })
    )

    File.write!(
      Path.join(ext, "journeys/JRNY-001/journey.json"),
      Jason.encode!(%{
        "journey_id" => "JRNY-001",
        "slug" => "pricing-visit",
        "title" => "Pricing Visit",
        "actor" => "Visitor",
        "status" => "live",
        "steps" => [%{"order" => 1, "id" => "s1", "screen_id" => "SCRN-001"}]
      })
    )

    view |> element("#empty-link-folder-btn") |> render_click()
    assert has_element?(view, "#link-product-graph-modal")

    view
    |> form("#link-graph-root-form", graph: %{root_path: ext})
    |> render_submit()

    assert has_element?(view, "#filmstrip-JRNY-001")
    assert render(view) =~ "Pricing Visit"
  end

  test "renders filmstrips with inline seams, honest design fallback badge, interactive connection map, table, and surfaces registry",
       %{conn: conn, workspace: ws} do
    {:ok, pkg} = DesignArtifacts.scaffold_package(ws, %{slug: "signup-pkg", title: "Signup"})
    File.mkdir_p!(Path.join(pkg, "captures"))
    File.write!(Path.join(pkg, "screens/01-login.html"), "<h1>Login</h1>")
    File.write!(Path.join(pkg, "captures/01-login@1280.png"), <<137, 80, 78, 71, 13, 10, 26, 10>>)

    {:ok, _} =
      Journeys.upsert_surface(ws, %{
        "screen_id" => "SCRN-001",
        "slug" => "pricing",
        "name" => "Pricing",
        "repository" => "marketing",
        "route_pattern" => "/pricing",
        "implementation_status" => "live",
        "polish" => %{"state" => "polished"}
      })

    {:ok, _} =
      Journeys.upsert_surface(ws, %{
        "screen_id" => "SCRN-002",
        "slug" => "login",
        "name" => "Sign In",
        "repository" => "app",
        "route_pattern" => "/login",
        "implementation_status" => "live",
        "polish" => %{"state" => "needs_polish"},
        "design_baseline" => %{"package_path" => pkg, "screen_id" => "01-login"},
        "promises" => ["Preserves return_to after sign-in"]
      })

    {:ok, _} =
      Journeys.upsert_journey(ws, %{
        "journey_id" => "JRNY-001",
        "slug" => "trial-signup",
        "title" => "Trial Sign Up",
        "actor" => "Prospective team",
        "status" => "live",
        "steps" => [
          %{
            "order" => 1,
            "id" => "step-1",
            "screen_id" => "SCRN-001",
            "trigger_cta" => "Start trial",
            "context_established" => ["plan"]
          },
          %{
            "order" => 2,
            "id" => "step-2",
            "screen_id" => "SCRN-002",
            "context_required" => ["plan", "return_to"]
          }
        ]
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/journeys")
    assert html =~ "Trial Sign Up"
    assert has_element?(view, "[data-seam-connector='cross_repo_seam']")
    assert has_element?(view, "[data-capture-badge='Design baseline']")

    # Switch to Interactive Screen Connection Map
    view |> element("#view-map-btn") |> render_click()
    assert has_element?(view, "#screen-connection-map")
    assert has_element?(view, "[data-map-lane='marketing']")
    assert has_element?(view, "[data-map-lane='app']")
    assert has_element?(view, "#map-node-SCRN-002")

    # Select surface node -> shows blast radius & upstream neighborhood
    view |> element("#map-node-SCRN-002") |> render_click()
    assert has_element?(view, "#surface-map-inspector")
    inspector_html = render(view)
    assert inspector_html =~ "Blast radius: 1"
    assert inspector_html =~ "Multi-repo seam"
    assert inspector_html =~ "Preserves return_to after sign-in"

    # Toggle context-loss overlay
    view |> element("#toggle-context-loss-btn") |> render_click()
    assert has_element?(view, "[data-edge-kind='cross_repo_seam']")

    # Switch to Table view
    view |> element("#view-table-btn") |> render_click()
    assert has_element?(view, "[data-journeys-table]")

    # Switch to Canonical Surfaces tab
    view |> element("#tab-surfaces") |> render_click()
    assert has_element?(view, "[data-surfaces-table]")
    assert render(view) =~ "SCRN-002"
  end

  test "Concept A shell: PAL 3-column navigation, zero floating toasts, stateful refresh/drift, and single h1/CTA",
       %{conn: conn, workspace: ws, repo_web: repo_web} do
    {:ok, _epic} = Epics.create_epic(ws, %{title: "Journey Audit", slug: "journey-audit"})

    {:ok, active_thread} =
      Threads.create_thread(ws, %{
        title: "Checkout Seam",
        slug: "checkout-seam",
        thread_type: "spec",
        repo_path: repo_web
      })

    {:ok, finished_thread} =
      Threads.create_thread(ws, %{
        title: "Old Onboarding",
        slug: "old-onboarding",
        thread_type: "spec",
        status: "merged",
        repo_path: repo_web
      })

    # Empty state: PAL shell + zero flash toasts + single h1 + single primary CTA
    {:ok, empty_view, empty_html} = live(conn, ~p"/workspaces/#{ws.id}/journeys")

    assert has_element?(
             empty_view,
             "nav[aria-label='Workspaces'] a[href='/models?workspace_id=#{ws.id}']"
           )

    assert has_element?(
             empty_view,
             "nav[aria-label='Workspaces'] a[href='/accounts?workspace_id=#{ws.id}']"
           )

    assert has_element?(
             empty_view,
             "nav[aria-label='Workspaces'] a#rail-journeys[href='/workspaces/#{ws.id}/journeys'][aria-current='page']"
           )

    assert has_element?(
             empty_view,
             "nav[aria-label='Workspaces'] a#rail-design-systems[href='/workspaces/#{ws.id}/design-systems']"
           )

    assert has_element?(
             empty_view,
             "nav[aria-label='Workspaces'] a#rail-qa[href='/workspaces/#{ws.id}/qa']"
           )

    # Canonical 240px Slate Ink sidebar matches ThreadLive (no duplicate Workspace Tools)
    assert has_element?(
             empty_view,
             "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}/general']"
           )

    assert has_element?(
             empty_view,
             "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}/epics']"
           )

    assert has_element?(
             empty_view,
             "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}/threads/#{active_thread.id}']"
           )

    assert has_element?(
             empty_view,
             "aside[aria-label='Workspace navigation'] details#sidebar-finished-threads a[href='/workspaces/#{ws.id}/threads/#{finished_thread.id}']"
           )

    assert has_element?(
             empty_view,
             "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}?view=changes']"
           )

    refute empty_html =~ "Workspace Tools"

    refute has_element?(empty_view, "#flash-group")
    assert_single_h1_and_cta(empty_html)

    # Seed a journey + surface and verify flat tab bar, full-bleed map, and inline notices
    {:ok, _} =
      Journeys.upsert_surface(ws, %{
        "screen_id" => "SCRN-001",
        "slug" => "pricing",
        "name" => "Pricing",
        "repository" => "marketing",
        "route_pattern" => "/pricing",
        "implementation_status" => "live",
        "polish" => %{"state" => "polished"}
      })

    {:ok, _} =
      Journeys.upsert_journey(ws, %{
        "journey_id" => "JRNY-001",
        "slug" => "pricing-visit",
        "title" => "Pricing Visit",
        "status" => "live",
        "steps" => [%{"order" => 1, "id" => "s1", "screen_id" => "SCRN-001"}]
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/journeys")
    refute has_element?(view, "#flash-group")
    assert_single_h1_and_cta(html)

    # Single flat underline tab bar holds Filmstrips, Connection Map, Table, and Canonical Surfaces
    assert has_element?(view, "nav[aria-label='Product graph section'] #view-filmstrips-btn")
    assert has_element?(view, "nav[aria-label='Product graph section'] #view-map-btn")
    assert has_element?(view, "nav[aria-label='Product graph section'] #view-table-btn")
    assert has_element?(view, "nav[aria-label='Product graph section'] #tab-surfaces")

    # Stateful Refresh button shows inline notice + Refreshed ✓ (zero floating toasts)
    refreshed_html = view |> element("#journeys-refresh-btn") |> render_click()
    assert refreshed_html =~ "Refreshed ✓"
    assert refreshed_html =~ "Refreshed Product Graph"
    refute has_element?(view, "#flash-group")

    # Dismiss inline notice
    view |> element("button[phx-click=dismiss_notice]") |> render_click()
    refute has_element?(view, "button[phx-click=dismiss_notice]")

    # Detail route preserves single h1 and single primary CTA
    {:ok, detail_view, detail_html} = live(conn, ~p"/workspaces/#{ws.id}/journeys/JRNY-001")
    refute has_element?(detail_view, "#flash-group")
    assert_single_h1_and_cta(detail_html)
  end

  defp assert_single_h1_and_cta(html) do
    doc = LazyHTML.from_fragment(html)
    assert length(Enum.to_list(LazyHTML.query(doc, "h1"))) == 1
    assert length(Enum.to_list(LazyHTML.query(doc, "button.bg-cta.text-white"))) <= 1
  end
end
