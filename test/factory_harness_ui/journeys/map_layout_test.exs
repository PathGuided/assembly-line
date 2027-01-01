defmodule FactoryHarnessUi.Journeys.MapLayoutTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Journeys.{Graph, MapLayout}

  test "groups surfaces into aligned repository swimlanes and computes typed SVG edge paths" do
    surfaces = [
      %{
        "screen_id" => "SCRN-001",
        "slug" => "pricing",
        "name" => "Pricing",
        "repository" => "marketing"
      },
      %{"screen_id" => "SCRN-002", "slug" => "login", "name" => "Sign In", "repository" => "app"},
      %{"screen_id" => "SCRN-003", "slug" => "home", "name" => "Workspace", "repository" => "app"}
    ]

    journeys = [
      %{
        "journey_id" => "JRNY-001",
        "title" => "Signup",
        "steps" => [
          %{
            "order" => 1,
            "screen_id" => "SCRN-001",
            "trigger_cta" => "Start trial",
            "context_established" => ["plan"],
            "exits" => [%{"to_surface_id" => "SCRN-002", "condition" => "Existing user"}]
          },
          %{
            "order" => 2,
            "screen_id" => "SCRN-002",
            "trigger_cta" => "Continue",
            "context_required" => ["plan", "return_to"]
          },
          %{"order" => 3, "screen_id" => "SCRN-003"}
        ]
      }
    ]

    graph = Graph.build(surfaces, journeys)
    layout = MapLayout.build(graph)

    assert Enum.map(layout.lanes, & &1.repository) == ["app", "marketing"]
    assert Enum.uniq(Enum.map(layout.lanes, & &1.width)) |> length() == 1
    assert length(layout.nodes) == 3
    # Exits hidden by default
    assert length(layout.edges) == 2
    assert layout.stats.cross_repo_count == 1
    assert layout.stats.context_loss_count == 1

    # Showing exits adds the branch edge
    with_exits = MapLayout.build(graph, show_exits?: true)
    assert length(with_exits.edges) == 3

    # Context-loss overlay filters to only edges with context_lost
    loss_only = MapLayout.build(graph, only_context_loss?: true)
    assert length(loss_only.edges) == 1
    assert hd(loss_only.edges).from_surface_id == "SCRN-001"
  end
end
