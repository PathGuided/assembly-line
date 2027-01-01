defmodule FactoryHarnessUi.Journeys.HandoffsTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{Epics, Journeys, SpecFiles, Threads, Workspaces}
  alias FactoryHarnessUi.Journeys.Handoffs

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
      Workspaces.create_workspace(%{name: "Connected PAL", repo_paths: [repo_web, repo_app]})

    {:ok, _} =
      Journeys.upsert_surface(ws, %{
        "screen_id" => "SCRN-001",
        "slug" => "pricing",
        "name" => "Pricing",
        "repository" => "marketing",
        "route_pattern" => "/pricing",
        "implementation_status" => "live",
        "polish" => %{"state" => "needs_polish", "ai_triage_notes" => ["CTA contrast low"]},
        "promises" => ["Shows annual vs monthly pricing"]
      })

    {:ok, _} =
      Journeys.upsert_surface(ws, %{
        "screen_id" => "SCRN-002",
        "slug" => "login",
        "name" => "Sign In",
        "repository" => "app",
        "route_pattern" => "/login",
        "implementation_status" => "live",
        "polish" => %{"state" => "needs_polish", "ai_triage_notes" => ["Preserve return_to"]},
        "promises" => ["Preserves return_to after login"]
      })

    {:ok, _} =
      Journeys.upsert_surface(ws, %{
        "screen_id" => "SCRN-003",
        "slug" => "home",
        "name" => "Home",
        "repository" => "app",
        "route_pattern" => "/home",
        "implementation_status" => "live",
        "polish" => %{"state" => "polished"}
      })

    {:ok, _} =
      Journeys.upsert_journey(ws, %{
        "journey_id" => "JRNY-001",
        "slug" => "trial-signup",
        "title" => "Trial Sign Up",
        "actor" => "Visitor",
        "status" => "live",
        "steps" => [
          %{
            "order" => 1,
            "id" => "s1",
            "screen_id" => "SCRN-001",
            "trigger_cta" => "Start Pro trial",
            "context_established" => ["plan"]
          },
          %{
            "order" => 2,
            "id" => "s2",
            "screen_id" => "SCRN-002",
            "trigger_cta" => "Continue",
            "context_required" => ["plan", "return_to"],
            "context_established" => ["session"]
          },
          %{
            "order" => 3,
            "id" => "s3",
            "screen_id" => "SCRN-003",
            "context_required" => ["session"]
          }
        ]
      })

    %{workspace: ws, repo_web: repo_web, repo_app: repo_app}
  end

  test "spawn_design_for_surface scaffolds brief with upstream/downstream connections and blast radius",
       %{workspace: ws} do
    assert {:ok, thread} =
             Handoffs.spawn_design_for_surface(ws, "SCRN-002", journey_id: "JRNY-001")

    assert thread.thread_type == "design"
    assert is_binary(thread.design_package_path)

    brief = File.read!(Path.join(thread.design_package_path, "brief.md"))
    assert brief =~ "SCRN-001"
    assert brief =~ "SCRN-003"
    assert brief =~ "return_to"
    assert brief =~ "JRNY-001"
    assert brief =~ "Preserves return_to after login"
  end

  test "spawn_spec_for_step creates spec thread with journey-context.md and rejects unbound repos",
       %{workspace: ws, repo_app: repo_app} do
    assert {:ok, thread} = Handoffs.spawn_spec_for_step(ws, "JRNY-001", "SCRN-002")
    assert thread.thread_type == "spec"
    assert thread.repo_path == repo_app
    assert {:ok, ctx} = SpecFiles.read_file(thread, "journey-context.md")
    assert ctx =~ "SCRN-002"
    assert ctx =~ "Start Pro trial"

    {:ok, _} =
      Journeys.upsert_surface(ws, %{
        "screen_id" => "SCRN-099",
        "slug" => "foreign-screen",
        "name" => "Foreign",
        "repository" => "unbound-repo"
      })

    assert {:error, :unbound_repository} =
             Handoffs.spawn_spec_for_step(ws, "JRNY-001", "SCRN-099")
  end

  test "spawn_spec_for_seam creates single-repo Spec for in-app edge and multi-repo Epic for cross-repo seam",
       %{workspace: ws} do
    conns = Journeys.list_connections(ws, journey_id: "JRNY-001")
    cross_edge = Enum.find(conns, &(&1.kind == "cross_repo_seam"))
    in_app_edge = Enum.find(conns, &(&1.kind == "in_app"))

    assert {:ok, %{kind: :spec, thread: in_app_thread}} =
             Handoffs.spawn_spec_for_seam(ws, "JRNY-001", in_app_edge.edge_key)

    assert in_app_thread.thread_type == "spec"

    assert {:ok, %{kind: :epic, epic: epic, threads: epic_threads}} =
             Handoffs.spawn_spec_for_seam(ws, "JRNY-001", cross_edge.edge_key)

    assert length(epic_threads) == 2
    assert Enum.all?(epic_threads, &(&1.epic_id == epic.id))
  end

  test "spawn_refine_batch enforces repo-group choice and creates scoped spec", %{workspace: ws} do
    assert {:error, {:choice_required, %{groups: groups}}} =
             Handoffs.spawn_refine_batch(ws, "JRNY-001", ["SCRN-001", "SCRN-002"])

    assert length(groups) == 2

    assert {:ok, %{thread: thread, plan: plan}} =
             Handoffs.spawn_refine_batch(ws, "JRNY-001", ["SCRN-001", "SCRN-002"],
               repository: "app"
             )

    assert plan.surface_ids == ["SCRN-002"]
    assert thread.thread_type == "spec"
  end

  test "spawn_epic_for_journey creates multi-repo Epic with one Spec thread per repo segment", %{
    workspace: ws
  } do
    assert {:ok, %{epic: epic, threads: threads, excluded_repos: []}} =
             Handoffs.spawn_epic_for_journey(ws, "JRNY-001")

    assert Epics.get_epic(epic.id) != nil
    assert length(threads) == 2
    assert Enum.all?(threads, &(&1.epic_id == epic.id))
  end

  test "update_surface_polish enforces CAS digest and updates canonical surface", %{workspace: ws} do
    assert {:error, :conflict} =
             Handoffs.update_surface_polish(ws, "SCRN-002", "polished",
               expected_sha256: "stale-digest"
             )

    assert {:ok, %{surface: updated}} = Handoffs.update_surface_polish(ws, "SCRN-002", "polished")
    assert updated.polish_state == "polished"
    assert Threads.list_threads(ws.id) == []
  end
end
