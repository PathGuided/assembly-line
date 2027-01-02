defmodule FactoryHarnessUiWeb.JourneysDetailLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Journeys, Workspaces}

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
      Workspaces.create_workspace(%{name: "Detail Studio", repo_paths: [repo_web, repo_app]})

    {:ok, _} =
      Journeys.upsert_surface(ws, %{
        "screen_id" => "SCRN-001",
        "slug" => "pricing",
        "name" => "Pricing",
        "repository" => "marketing",
        "route_pattern" => "/pricing",
        "implementation_status" => "live",
        "polish" => %{"state" => "needs_polish", "ai_triage_notes" => ["Improve hierarchy"]},
        "promises" => ["Shows clear monthly and annual options"]
      })

    {:ok, _} =
      Journeys.upsert_surface(ws, %{
        "screen_id" => "SCRN-002",
        "slug" => "login",
        "name" => "Sign In",
        "repository" => "app",
        "route_pattern" => "/login",
        "implementation_status" => "live",
        "polish" => %{"state" => "needs_polish", "ai_triage_notes" => ["Keep return_to param"]},
        "promises" => ["Preserves return_to across auth"]
      })

    {:ok, _} =
      Journeys.upsert_journey(ws, %{
        "journey_id" => "JRNY-001",
        "slug" => "trial-signup",
        "title" => "Trial Sign Up",
        "actor" => "New visitor",
        "trigger" => "Clicks Start trial on pricing",
        "outcome" => "Signs in and lands in workspace",
        "status" => "live",
        "steps" => [
          %{
            "order" => 1,
            "id" => "s1",
            "screen_id" => "SCRN-001",
            "trigger_cta" => "Start trial",
            "context_established" => ["plan"],
            "citations" => ["marketing:pricing.tsx:12"],
            "exits" => [%{"to_surface_id" => "SCRN-002", "condition" => "Already signed up"}]
          },
          %{
            "order" => 2,
            "id" => "s2",
            "screen_id" => "SCRN-002",
            "context_required" => ["plan", "return_to"]
          }
        ]
      })

    %{workspace: ws}
  end

  test "switches 4 step inspector lenses, inspects Source->Seam->Target, updates polish, and opens multi-repo refine modal",
       %{conn: conn, workspace: ws} do
    {:ok, view, html} =
      live(conn, "/workspaces/#{ws.id}/journeys/JRNY-001?position=2&surface=SCRN-002")

    assert html =~ "Trial Sign Up"
    assert has_element?(view, "#journey-step-inspector")
    assert has_element?(view, "#lens-panel-visuals")
    assert has_element?(view, "a[href='/workspaces/#{ws.id}/design-systems']")
    assert has_element?(view, "a[href='/workspaces/#{ws.id}/qa']")

    # Connections & Seams lens shows upstream screen and blast radius
    view |> element("#lens-tab-connections") |> render_click()
    assert has_element?(view, "#lens-panel-connections")
    assert render(view) =~ "SCRN-001"
    assert render(view) =~ "Touches cross-repo seams"

    # Promises & Verification lens
    view |> element("#lens-tab-promises") |> render_click()
    assert has_element?(view, "#lens-panel-promises")
    assert render(view) =~ "Preserves return_to across auth"

    # Polish & Actions lens + live polish update
    view |> element("#lens-tab-polish") |> render_click()
    assert has_element?(view, "#lens-panel-polish")
    assert render(view) =~ "Keep return_to param"

    view |> element("#set-polish-polished") |> render_click()
    assert render(view) =~ "polished"

    # Inspect Seam between step 1 and step 2
    view |> element("#detail-seam-pill-1") |> render_click()
    assert has_element?(view, "#journey-seam-inspector")
    seam_html = render(view)
    assert seam_html =~ "Source → Seam → Target Contract"
    assert seam_html =~ "return_to"
    assert seam_html =~ "marketing:pricing.tsx:12"

    # Create Design thread directly from step 1
    view |> element("#detail-step-pill-1") |> render_click()
    assert has_element?(view, "#journey-step-exits-rail")

    assert {:error, {:live_redirect, %{to: "/workspaces/" <> _}}} =
             view |> element("#step-design-handoff-btn") |> render_click()
  end

  test "shows multi-repo choice modal on Refine flagged and spawns multi-repo Epic", %{
    conn: conn,
    workspace: ws
  } do
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/journeys/JRNY-001")

    view |> element("#journey-refine-flagged-btn") |> render_click()
    assert has_element?(view, "#journey-refine-modal")
    assert has_element?(view, "[data-journey-refine-choice]")

    assert {:error, {:live_redirect, %{to: "/workspaces/" <> _}}} =
             view
             |> form("#journey-refine-choice-form", %{repository: "app"})
             |> render_submit()

    # Epic launcher
    {:ok, view2, _html} = live(conn, ~p"/workspaces/#{ws.id}/journeys/JRNY-001")

    assert {:error, {:live_redirect, %{to: "/workspaces/" <> path}}} =
             view2 |> element("#journey-create-epic-btn") |> render_click()

    assert path =~ "/epics/"
  end

  test "a delayed polish action cannot overwrite an updated step", %{conn: conn, workspace: ws} do
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/journeys/JRNY-001")
    {:ok, %{doc: doc, digest: old}} = Journeys.get_surface(ws, "SCRN-001")
    {:ok, _} = Journeys.upsert_surface(ws, Map.put(doc, "name", "New pricing"))
    render(view)

    render_click(view, "update_surface_polish", %{
      "surface_id" => "SCRN-001",
      "state" => "polished",
      "digest" => old
    })

    assert {:ok, %{record: %{polish_state: "needs_polish", name: "New pricing"}}} =
             Journeys.get_surface(ws, "SCRN-001")
  end

  test "a map link opens the exact surface exit even under conflicting overlays", %{
    conn: conn,
    workspace: ws
  } do
    {:ok, %{doc: doc}} = Journeys.get_surface(ws, "SCRN-001")

    {:ok, _} =
      Journeys.upsert_surface(
        ws,
        Map.put(doc, "outbound_connections", [
          %{"kind" => "branch_or_exit", "label" => "Leave pricing"}
        ])
      )

    {:ok, graph} = Journeys.workspace_graph(ws)
    exit = Enum.find(graph.edges, &is_nil(&1.journey_id))
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/journeys?view=map")
    view |> element("#toggle-context-loss-btn") |> render_click()
    render_patch(view, ~p"/workspaces/#{ws.id}/journeys/JRNY-001")
    view |> element("#lens-tab-connections") |> render_click()
    view |> element("a[href*='#{exit.edge_key}']") |> render_click()
    assert has_element?(view, "#edge-map-inspector", "Leave pricing")
  end
end
