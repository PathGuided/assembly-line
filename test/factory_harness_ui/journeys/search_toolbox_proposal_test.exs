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

  test "explicit graph commands reach the proposal router with their resolved scope", %{
    workspace: ws,
    general: general
  } do
    router = FactoryHarnessUi.Runtime.DecisionRouter

    assert {:propose_action, %{kind: "map_journeys"}} =
             router.route(general, "/map-journeys", nil,
               workspace: ws,
               defer_classification: true
             )

    assert {:propose_action, %{kind: "refine_surfaces", surface_ids: ["SCRN-002"]}} =
             router.route(general, "/refine-surfaces @surface:login", nil,
               workspace: ws,
               defer_classification: true
             )
  end

  test "a changed repository after a chat proposal requires a fresh choice", %{
    conn: conn,
    workspace: ws,
    general: thread
  } do
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/general")
    render_submit(view, :send_message, %{"composer" => %{"body" => "/refine-surfaces SCRN-002"}})
    msg = Enum.find(Threads.list_messages(thread.id), &(&1.kind == "action_proposal"))
    assert msg.metadata["destination"] == "epic"

    {:ok, %{doc: doc, digest: digest}} = Journeys.get_surface(ws, "SCRN-002")

    {:ok, _} =
      Journeys.upsert_surface(ws, Map.put(doc, "repository", "marketing"),
        expected_sha256: digest
      )

    assert {:error, :invalid_proposal} = Proposal.accept(thread, msg.id, ws, %{})
    assert Proposal.pending(thread, msg.id)
  end

  test "typed refinements reject partial resolution and search keeps textual triage notes", %{
    workspace: ws,
    general: thread
  } do
    assert {:error, :invalid_surface_selection} =
             FactoryHarnessUi.Runtime.DecisionRouter.route(
               thread,
               "/refine-surfaces SCRN-001 SCRN-999",
               nil,
               workspace: ws,
               defer_classification: true
             )

    {:ok, %{doc: doc, digest: digest}} = Journeys.get_surface(ws, "SCRN-001")

    {:ok, _} =
      Journeys.upsert_surface(
        ws,
        Map.put(doc, "ai_triage_notes", [%{"note" => "old"}, "Check spacing"]),
        expected_sha256: digest
      )

    assert [%{kind: :surface}] = Journeys.Search.query(ws, "Check spacing")
  end

  test "comma-separated refinements resolve every surface or reject the whole request", %{
    workspace: ws,
    general: thread
  } do
    router = FactoryHarnessUi.Runtime.DecisionRouter

    assert {:propose_action, %{surface_ids: ["SCRN-001", "SCRN-002"]}} =
             router.route(thread, "/refine-surfaces SCRN-001,SCRN-002", nil, workspace: ws)

    assert {:error, :invalid_surface_selection} =
             router.route(thread, "/refine-surfaces SCRN-001,SCRN-999", nil, workspace: ws)
  end

  test "refinements cannot silently drop unknown targets or substitute new ones", %{
    workspace: ws,
    general: general
  } do
    {:ok, msg} =
      Threads.create_message(general, %{
        role: "system",
        author: "Decision Router",
        kind: "action_proposal",
        body: "Refine",
        metadata: %{
          "kind" => "refine_surfaces",
          "proposal_status" => "pending",
          "surface_ids" => ["SCRN-001", "SCRN-999"]
        }
      })

    assert {:error, _} = Proposal.accept(general, msg.id, ws, %{"surface_ids" => ["SCRN-001"]})
    assert {:error, _} = Proposal.accept(general, msg.id, ws, %{})
    assert Proposal.pending(general, msg.id)
  end

  test "a chat command stores the exact surface scope and creates the proposed epic", %{
    conn: conn,
    workspace: ws,
    general: thread
  } do
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/general")

    render_submit(view, :send_message, %{
      "composer" => %{"body" => "/refine-surfaces @surface:login"}
    })

    msg = Enum.find(Threads.list_messages(thread.id), &(&1.kind == "action_proposal"))
    assert msg.metadata["surface_ids"] == ["SCRN-002"]
    assert msg.metadata["destination"] == "epic"
    render_click(view, :accept_action_proposal, %{"id" => to_string(msg.id)})

    assert Enum.find(Threads.list_messages(thread.id), &(&1.id == msg.id)).metadata[
             "created_epic_slug"
           ]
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

    render_async(view)

    view |> element("#search-preview-open-btn") |> render_click()
    assert_redirect(view, "/workspaces/#{ws.id}/journeys?view=map&surface=SCRN-002")
  end
end
