defmodule FactoryHarnessUi.Journeys.GraphTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Journeys.Graph

  test "classifies in_app, cross_repo_seam, external_seam, and branch_or_exit edges and detects context loss" do
    surfaces = [
      %{
        "screen_id" => "SCRN-001",
        "slug" => "pricing",
        "name" => "Pricing",
        "repository" => "marketing-site",
        "route_pattern" => "/pricing"
      },
      %{
        "screen_id" => "SCRN-002",
        "slug" => "sign-in",
        "name" => "Sign In",
        "repository" => "app-monolith",
        "route_pattern" => "/login"
      },
      %{
        "screen_id" => "SCRN-003",
        "slug" => "checkout",
        "name" => "Checkout",
        "repository" => "app-monolith",
        "route_pattern" => "/billing/checkout"
      },
      %{
        "screen_id" => "SCRN-004",
        "slug" => "workspace-home",
        "name" => "Workspace Home",
        "repository" => "app-monolith",
        "route_pattern" => "/workspaces/:id"
      },
      %{
        "screen_id" => "SCRN-005",
        "slug" => "orphan-settings",
        "name" => "Legacy Settings",
        "repository" => "app-monolith",
        "route_pattern" => "/legacy"
      }
    ]

    journeys = [
      %{
        "journey_id" => "JRNY-001",
        "title" => "Pricing to Paid Workspace",
        "steps" => [
          %{
            "order" => 1,
            "screen_id" => "SCRN-001",
            "trigger_cta" => "Start Pro trial",
            "context_established" => ["selected_plan", "billing_interval"],
            "exits" => [
              %{"to_surface_id" => "SCRN-002", "condition" => "Already have an account"}
            ]
          },
          %{
            "order" => 2,
            "screen_id" => "SCRN-002",
            "trigger_cta" => "Continue with email",
            "context_established" => ["user_session"],
            "context_required" => ["selected_plan", "return_to"]
          },
          %{
            "order" => 3,
            "screen_id" => "SCRN-003",
            "trigger_cta" => "Pay with Stripe",
            "channel" => "stripe",
            "context_established" => ["stripe_session_id"],
            "context_required" => ["user_session", "selected_plan"]
          },
          %{
            "order" => 4,
            "screen_id" => "SCRN-004",
            "context_required" => ["stripe_session_id"]
          }
        ],
        "seams" => [
          %{
            "from_position" => 1,
            "trigger_cta" => "Start Pro trial",
            "citations" => ["marketing-site:app/pricing.tsx:42", "app-monolith:lib/auth.ex:18"]
          }
        ]
      }
    ]

    graph = Graph.build(surfaces, journeys)

    assert length(graph.nodes) == 5
    assert graph.orphans == ["SCRN-005"]
    assert graph.dead_ends == []
    assert graph.repositories == ["app-monolith", "marketing-site"]

    kinds = Enum.map(graph.edges, &{&1.from_surface_id, &1.to_surface_id, &1.kind})
    assert {"SCRN-001", "SCRN-002", "cross_repo_seam"} in kinds
    assert {"SCRN-001", "SCRN-002", "branch_or_exit"} in kinds
    assert {"SCRN-002", "SCRN-003", "in_app"} in kinds
    assert {"SCRN-003", "SCRN-004", "external_seam"} in kinds

    # Step 1 established selected_plan + billing_interval, Step 2 required selected_plan + return_to -> return_to lost!
    seam_edge = Enum.find(graph.cross_repo_seams, &(&1.from_surface_id == "SCRN-001"))
    assert "return_to" in seam_edge.context_lost
    assert seam_edge.risk_severity == "medium"

    assert seam_edge.citations == [
             "marketing-site:app/pricing.tsx:42",
             "app-monolith:lib/auth.ex:18"
           ]

    # Neighborhood & blast radius
    hood = Graph.surface_neighborhood(graph, "SCRN-002")
    assert Enum.map(hood.upstream_surfaces, & &1.screen_id) == ["SCRN-001"]
    assert Enum.map(hood.downstream_surfaces, & &1.screen_id) == ["SCRN-003"]
    assert hood.journeys == ["JRNY-001"]

    radius = Graph.blast_radius(graph, ["SCRN-002"])
    assert radius.affected_journeys == ["JRNY-001"]
    assert radius.multi_repo? == true
    assert radius.touched_repositories == ["app-monolith", "marketing-site"]
  end

  test "repeated handoffs use their own evidence and report unmet requirements" do
    a = %{"screen_id" => "SCRN-001"}
    b = %{"screen_id" => "SCRN-002", "context_required" => ["session"]}
    pair = %{"from" => "SCRN-001", "to" => "SCRN-002"}

    seams = [
      Map.merge(pair, %{"from_position" => 1, "context_established" => ["session"]}),
      Map.merge(pair, %{"from_position" => 3, "trigger_cta" => "Finish"})
    ]

    graph =
      Graph.build([a, b], [
        %{"journey_id" => "JRNY-001", "steps" => [a, b, a, b], "seams" => seams}
      ])

    assert [
             %{
               step_position: 3,
               trigger_cta: "Finish",
               context_lost: ["session"],
               risk_severity: "medium"
             }
           ] = graph.context_loss_edges
  end

  test "a named exit remains visible without a destination" do
    a = %{"screen_id" => "SCRN-001", "exits" => ["Cancel"]}
    graph = Graph.build([a], [%{"journey_id" => "JRNY-001", "steps" => [a]}])
    assert [%{kind: "branch_or_exit", trigger_cta: "Cancel"}] = graph.edges
  end
end
