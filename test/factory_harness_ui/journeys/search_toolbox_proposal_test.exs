defmodule FactoryHarnessUi.Journeys.SearchToolboxProposalTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Epics, Journeys, Threads, Toolbox, UnifiedSearch, Workspaces}
  alias FactoryHarnessUi.Threads.Proposal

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
      Workspaces.create_workspace(%{name: "Searchable Graph", repo_paths: [repo_web, repo_app]})

    {:ok, _} =
      Journeys.upsert_surface(ws, %{
        "screen_id" => "SCRN-001",
        "slug" => "pricing",
        "name" => "Pricing Matrix",
        "repository" => "marketing",
        "route_pattern" => "/pricing",
        "implementation_status" => "live",
        "promises" => ["Shows annual billing discount clearly"]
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
        "promises" => ["Preserves selected plan across login"]
      })

    {:ok, _} =
      Journeys.upsert_journey(ws, %{
        "journey_id" => "JRNY-001",
        "slug" => "trial-checkout",
        "title" => "Trial Checkout",
        "actor" => "New buyer",
        "trigger" => "Clicks Start Free Trial on Pricing",
        "outcome" => "Lands in workspace with selected tier",
        "status" => "live",
        "steps" => [
          %{
            "order" => 1,
            "id" => "s1",
            "screen_id" => "SCRN-001",
            "trigger_cta" => "Start Free Trial",
            "context_established" => ["selected_tier"]
          },
          %{
            "order" => 2,
            "id" => "s2",
            "screen_id" => "SCRN-002",
            "context_required" => ["selected_tier"],
            "context_lost" => ["selected_tier"]
          }
        ]
      })

    {:ok, general} = Threads.ensure_general_thread(ws)

    %{workspace: ws, general: general}
  end

  test "UnifiedSearch journeys scope returns deep links for journeys, surfaces, promises, and seams",
       %{workspace: ws} do
    assert {:ok, %{results: results}} = UnifiedSearch.query(ws, "selected_tier", "journeys")
    assert Enum.any?(results, &(&1.kind == :seam and &1.url =~ "/journeys/JRNY-001?edge="))

    assert {:ok, %{results: surface_hits}} =
             UnifiedSearch.query(ws, "Preserves selected plan", "journeys")

    assert Enum.any?(
             surface_hits,
             &(&1.kind == :surface and &1.url =~ "/journeys?view=map&surface=SCRN-002")
           )

    assert {:ok, %{results: all_hits}} = UnifiedSearch.query(ws, "Trial Checkout", "all")
    assert Enum.any?(all_hits, &(&1.source == :journey and &1.badge == "JRNY-001"))
  end

  test "Toolbox registers read-only journey/surface tools, parses typed mentions, and computes blast radius",
       %{workspace: ws} do
    catalog = Toolbox.autocomplete_catalog(ws)
    assert Enum.any?(catalog.journeys, &(&1.id == "JRNY-001"))
    assert Enum.any?(catalog.surfaces, &(&1.id == "SCRN-002"))

    directives =
      Toolbox.parse_composer_directives(
        "What breaks if we change @surface:login in #JRNY-001?",
        %{},
        ws
      )

    assert [%{journey_id: "JRNY-001"}] = directives.journey_mentions
    assert [%{screen_id: "SCRN-002"}] = directives.surface_mentions

    assert {:ok, %{count: 1, journeys: [%{journey_id: "JRNY-001"}]}} =
             Toolbox.execute_read_tool("list_journeys", %{}, %{workspace: ws})

    assert {:ok, %{journey_id: "JRNY-001", seams: [_ | _]}} =
             Toolbox.execute_read_tool("inspect_journey", %{"journey_id" => "JRNY-001"}, %{
               workspace: ws
             })

    assert {:ok, %{screen_id: "SCRN-002", polish_state: "needs_polish"}} =
             Toolbox.execute_read_tool("inspect_surface", %{"surface_id" => "SCRN-002"}, %{
               workspace: ws
             })

    assert {:ok, conn_report} =
             Toolbox.execute_read_tool("surface_connections", %{"surface_id" => "SCRN-002"}, %{
               workspace: ws
             })

    assert conn_report.affected_journeys == ["JRNY-001"]
    assert conn_report.multi_repo_impact? == true
    assert conn_report.recommends_epic? == true
    assert length(conn_report.upstream) == 1
  end

  test "Threads.Proposal accepts map_journeys and refine_surfaces (Epic for multi-repo, Spec for single-repo)",
       %{workspace: ws, general: general} do
    {:ok, map_msg} =
      Threads.create_message(general, %{
        role: "system",
        author: "Assistant",
        kind: "action_proposal",
        body: "Map workspace journeys",
        metadata: %{
          "kind" => "map_journeys",
          "proposal_status" => "pending",
          "title" => "Discover workspace journeys"
        }
      })

    assert {:ok, %Threads.Thread{thread_type: "research"}} =
             Proposal.accept(general, map_msg.id, ws, %{})

    # Multi-repo refine_surfaces -> creates an Epic
    {:ok, epic_msg} =
      Threads.create_message(general, %{
        role: "system",
        author: "Assistant",
        kind: "action_proposal",
        body: "Refine pricing -> login seam",
        metadata: %{
          "kind" => "refine_surfaces",
          "proposal_status" => "pending",
          "title" => "Fix pricing to login handoff",
          "surface_ids" => ["SCRN-001", "SCRN-002"]
        }
      })

    assert {:ok, %Epics.Epic{title: "Fix pricing to login handoff"}} =
             Proposal.accept(general, epic_msg.id, ws, %{})

    # Single-repo refine_surfaces (isolated surface) -> creates a Spec thread
    {:ok, _} =
      Journeys.upsert_surface(ws, %{
        "screen_id" => "SCRN-009",
        "slug" => "settings",
        "name" => "Account Settings",
        "repository" => "app",
        "route_pattern" => "/settings",
        "implementation_status" => "live"
      })

    {:ok, spec_msg} =
      Threads.create_message(general, %{
        role: "system",
        author: "Assistant",
        kind: "action_proposal",
        body: "Refine settings screen",
        metadata: %{
          "kind" => "refine_surfaces",
          "proposal_status" => "pending",
          "title" => "Refine settings layout",
          "surface_ids" => ["SCRN-009"]
        }
      })

    assert {:ok, %Threads.Thread{thread_type: "spec", title: "Refine settings layout"}} =
             Proposal.accept(general, spec_msg.id, ws, %{})
  end

  test "JourneysLive renders Check drift and Run visual parity check controls", %{
    conn: conn,
    workspace: ws
  } do
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/journeys")
    assert has_element?(view, "#check-drift-btn")
    view |> element("#check-drift-btn") |> render_click()
    assert render(view) =~ "No mapped surfaces were touched"

    {:ok, detail_view, _html} = live(conn, ~p"/workspaces/#{ws.id}/journeys/JRNY-001?position=2")
    detail_view |> element("#lens-tab-polish") |> render_click()
    assert has_element?(detail_view, "#run-parity-check-btn[disabled]")
  end

  test "ThreadLive Search Journeys scope finds surfaces and navigates directly to JourneysLive",
       %{
         conn: conn,
         workspace: ws,
         general: general
       } do
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{general.id}")

    view |> element("button[phx-click='open_search']") |> render_click()

    view
    |> element("button[phx-click='search_scope'][phx-value-scope='journeys']")
    |> render_click()

    view
    |> form("#search-form", query: "Preserves selected plan")
    |> render_submit()

    html = render_async(view)
    assert html =~ "Journeys &amp; Surfaces"
    assert html =~ "SCRN-002 · Sign In"

    view |> element("#search-preview-open-btn") |> render_click()
    assert_redirect(view, "/workspaces/#{ws.id}/journeys?view=map&surface=SCRN-002")
  end
end
