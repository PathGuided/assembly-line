defmodule FactoryHarnessUi.Journeys.StateTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Journeys.State

  test "list_state applies six-row precedence table" do
    assert State.list_state(%{load: :unavailable, total: 5, scoped: 5, visible: 5}) ==
             :unavailable

    assert State.list_state(%{load: :pending, total: 0, scoped: 0, visible: 0}) == :loading
    assert State.list_state(%{load: :ok, total: 0, scoped: 0, visible: 0}) == :empty
    assert State.list_state(%{load: :ok, total: 3, scoped: 0, visible: 0}) == :project_empty
    assert State.list_state(%{load: :ok, total: 3, scoped: 2, visible: 0}) == :filtered_empty
    assert State.list_state(%{load: :ok, total: 3, scoped: 2, visible: 1}) == :ready
    assert State.list_state(%{load: :ok, total: 1, scoped: 2, visible: 1}) == :unavailable
  end

  test "select_step supports legacy id, exact position+surface, moved step, and feedback" do
    steps = [
      %{"id" => "s1", "order" => 1, "surface_id" => "SCRN-001"},
      %{"id" => "s2", "order" => 2, "surface_id" => "SCRN-002"},
      %{"id" => "s3", "order" => 3, "surface_id" => "SCRN-003"}
    ]

    assert %{step: %{"id" => "s2"}, source: :legacy, feedback: nil} =
             State.select_step(steps, %{step: "s2"})

    assert %{step: %{"id" => "s2"}, source: :position, feedback: nil} =
             State.select_step(steps, %{position: "2", surface: "SCRN-002"})

    # Step moved from slot 1 to slot 3 -> unique exact surface match wins
    assert %{step: %{"id" => "s3"}, source: :moved, feedback: nil} =
             State.select_step(steps, %{position: "1", surface: "SCRN-003"})

    assert %{step: %{"id" => "s1"}, source: :default, feedback: :invalid_position} =
             State.select_step(steps, %{position: "99", surface: "SCRN-002"})

    assert %{step: %{"id" => "s1"}, source: :default, feedback: :missing_surface} =
             State.select_step(steps, %{position: "2"})

    assert %{step: %{"id" => "s1"}, source: :default, feedback: :surface_mismatch} =
             State.select_step(steps, %{position: "2", surface: "SCRN-999"})

    assert %{step: nil, source: :empty, feedback: nil} = State.select_step([], %{position: "1"})
  end

  test "filmstrip groups into attention, holding, and planned with shared markers" do
    surfaces = [
      %{
        screen_id: "SCRN-001",
        slug: "login",
        name: "Sign In",
        repository: "app",
        polish_state: "needs_polish"
      },
      %{
        screen_id: "SCRN-002",
        slug: "home",
        name: "Home",
        repository: "app",
        polish_state: "polished"
      },
      %{
        screen_id: "SCRN-003",
        slug: "billing",
        name: "Billing",
        repository: "billing",
        polish_state: "planned"
      }
    ]

    journeys = [
      %{
        journey_id: "JRNY-001",
        title: "Sign in to workspace",
        actor: "Operator",
        status: "live",
        seam_count: 0,
        surface_ids_json: ["SCRN-001", "SCRN-002"]
      },
      %{
        journey_id: "JRNY-002",
        title: "Upgrade plan",
        actor: "Admin",
        status: "planned",
        seam_count: 1,
        surface_ids_json: ["SCRN-001", "SCRN-003"]
      },
      %{
        journey_id: "JRNY-003",
        title: "Browse home",
        actor: "Member",
        status: "live",
        seam_count: 0,
        surface_ids_json: ["SCRN-002"]
      }
    ]

    model = State.filmstrip(journeys, surfaces, %{query: "", filter: "all"})
    assert model.visible == 3
    assert Enum.map(model.groups, & &1.key) == [:attention, :holding, :planned]

    [attention] = Enum.find(model.groups, &(&1.key == :attention)).entries
    assert attention.id == "JRNY-001"
    assert attention.flagged_surface_ids == ["SCRN-001"]
    assert hd(attention.frames).shared == ["JRNY-002"]

    cross = State.filmstrip(journeys, surfaces, %{query: "", filter: "cross_repo"})
    assert Enum.map(cross.entries, & &1.id) == ["JRNY-002"]
  end

  test "refinement_plan groups by repository and enforces 16-surface cap" do
    surfaces = [
      %{screen_id: "SCRN-001", repository: "web", polish_state: "needs_polish"},
      %{screen_id: "SCRN-002", repository: "app", polish_state: "needs_polish"}
    ]

    assert {:error, {:choice_required, %{groups: groups}}} =
             State.refinement_plan(surfaces, ["SCRN-001", "SCRN-002"],
               bound_repositories: ["web", "app"],
               journey_id: "JRNY-001"
             )

    assert length(groups) == 2

    assert {:ok, %{repository: "app", surface_ids: ["SCRN-002"]}} =
             State.refinement_plan(surfaces, ["SCRN-001", "SCRN-002"],
               bound_repositories: ["web", "app"],
               repository: "app",
               journey_id: "JRNY-001"
             )

    many_surfaces =
      for i <- 1..17 do
        id = "SCRN-" <> String.pad_leading(Integer.to_string(i), 3, "0")
        %{screen_id: id, repository: "app", polish_state: "needs_polish"}
      end

    many_ids = Enum.map(many_surfaces, & &1.screen_id)

    assert {:error, {:subset_required, %{count: 17, repository: "app"}}} =
             State.refinement_plan(many_surfaces, many_ids, bound_repositories: ["app"])
  end

  test "view and filter translation preserve shared filters across filmstrips, map, and table" do
    assert State.filmstrip_view(nil) == :filmstrips
    assert State.filmstrip_view("table") == :table
    assert State.filmstrip_view("map") == :map
    assert State.translate_filter(:map, "cross_repo") == "cross_repo"
    assert State.translate_filter(:map, "qa_p1") == "all"
    assert State.translate_filter(:table, "needs_polish") == "needs_polish"
  end
end
