defmodule FactoryHarnessUiWeb.JourneysLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{DesignArtifacts, Journeys, Workspaces}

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
end
