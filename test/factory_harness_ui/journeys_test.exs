defmodule FactoryHarnessUi.JourneysTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{DesignArtifacts, Journeys, Workspaces}
  alias FactoryHarnessUi.Journeys.Store

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    repo_web = Path.join(root, "marketing")
    repo_app = Path.join(root, "app")
    File.mkdir_p!(repo_web)
    File.mkdir_p!(repo_app)

    previous = Application.fetch_env!(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, Path.join(root, "state"))
    on_exit(fn -> Application.put_env(:factory_harness_ui, :state_dir, previous) end)

    {:ok, workspace} =
      Workspaces.create_workspace(%{name: "Product", repo_paths: [repo_web, repo_app]})

    %{root: root, workspace: workspace, repo_web: repo_web, repo_app: repo_app}
  end

  test "upserts canonical surfaces and journeys, reindexes SQLite, and enforces CAS", %{
    workspace: ws
  } do
    {:ok, %{surface: s1, digest: d1}} =
      Journeys.upsert_surface(ws, %{
        "screen_id" => "SCRN-001",
        "slug" => "marketing-home",
        "name" => "Marketing Home",
        "repository" => "marketing",
        "route_pattern" => "/",
        "implementation_status" => "live",
        "polish" => %{"state" => "polished"},
        "promises" => ["Shows clear CTA into sign-up"]
      })

    assert s1.screen_id == "SCRN-001"
    assert s1.polish_state == "polished"

    # CAS mismatch fails closed
    assert {:error, :conflict} =
             Journeys.upsert_surface(
               ws,
               %{"screen_id" => "SCRN-001", "slug" => "marketing-home", "name" => "Renamed"},
               expected_sha256: "deadbeef"
             )

    # CAS match succeeds
    assert {:ok, %{surface: s1_updated}} =
             Journeys.upsert_surface(
               ws,
               %{
                 "screen_id" => "SCRN-001",
                 "slug" => "marketing-home",
                 "name" => "Marketing Home v2",
                 "repository" => "marketing",
                 "implementation_status" => "live",
                 "polish" => %{"state" => "polished"}
               },
               expected_sha256: d1
             )

    assert s1_updated.name == "Marketing Home v2"

    {:ok, _} =
      Journeys.upsert_surface(ws, %{
        "screen_id" => "SCRN-002",
        "slug" => "app-signup",
        "name" => "App Sign Up",
        "repository" => "app",
        "route_pattern" => "/signup",
        "implementation_status" => "live",
        "polish" => %{"state" => "needs_polish", "ai_triage_notes" => ["Missing password hint"]}
      })

    {:ok, %{journey: j1}} =
      Journeys.upsert_journey(ws, %{
        "journey_id" => "JRNY-001",
        "slug" => "visitor-signup",
        "title" => "Visitor Sign Up",
        "actor" => "New visitor",
        "status" => "live",
        "steps" => [
          %{
            "order" => 1,
            "id" => "step-1",
            "screen_id" => "SCRN-001",
            "trigger_cta" => "Get started"
          },
          %{"order" => 2, "id" => "step-2", "screen_id" => "SCRN-002"}
        ]
      })

    assert j1.journey_id == "JRNY-001"
    assert j1.step_count == 2
    assert j1.seam_count == 1
    assert j1.needs_polish_count == 1

    conns = Journeys.list_connections(ws, journey_id: "JRNY-001")

    assert [%{from_surface_id: "SCRN-001", to_surface_id: "SCRN-002", kind: "cross_repo_seam"}] =
             conns

    {:ok, radius} = Journeys.blast_radius(ws, ["SCRN-002"])
    assert radius.affected_journeys == ["JRNY-001"]
    assert radius.multi_repo? == true
  end

  test "resolves live capture vs design baseline fallback with honest provenance and blocks traversal",
       %{workspace: ws, root: root} do
    {:ok, pkg_dir} =
      DesignArtifacts.scaffold_package(ws, %{slug: "signup-design", title: "Signup"})

    File.mkdir_p!(Path.join(pkg_dir, "captures"))
    File.write!(Path.join(pkg_dir, "screens/01-signup.html"), "<h1>Signup</h1>")

    File.write!(
      Path.join(pkg_dir, "captures/01-signup@1280.png"),
      <<137, 80, 78, 71, 13, 10, 26, 10>>
    )

    {:ok, _} =
      Journeys.upsert_surface(ws, %{
        "screen_id" => "SCRN-010",
        "slug" => "signup",
        "name" => "Signup",
        "repository" => "app",
        "design_baseline" => %{"package_path" => pkg_dir, "screen_id" => "01-signup"}
      })

    # Falls back to design capture when no live capture exists
    assert {:ok, design_path, :design_fallback} = Journeys.resolve_capture(ws, "SCRN-010")
    assert String.ends_with?(design_path, "01-signup@1280.png")
    assert {:error, :not_found} = Journeys.resolve_capture(ws, "SCRN-010", kind: :live)

    # Adding a live capture prefers :live
    {:ok, pg_root} = Journeys.root_dir(ws)
    File.mkdir_p!(Path.join(pg_root, "captures"))

    File.write!(
      Path.join(pg_root, "captures/signup-live.png"),
      <<137, 80, 78, 71, 13, 10, 26, 10>>
    )

    {:ok, _} =
      Journeys.upsert_surface(ws, %{
        "screen_id" => "SCRN-010",
        "slug" => "signup",
        "name" => "Signup",
        "repository" => "app",
        "live_capture" => "captures/signup-live.png",
        "design_baseline" => %{"package_path" => pkg_dir, "screen_id" => "01-signup"}
      })

    assert {:ok, live_path, :live} = Journeys.resolve_capture(ws, "SCRN-010")
    assert String.ends_with?(live_path, "signup-live.png")
    assert {:ok, _, :design_fallback} = Journeys.resolve_capture(ws, "SCRN-010", kind: :design)

    # Traversal and escaping symlinks rejected
    outside = Path.join(root, "secret.png")
    File.write!(outside, <<137, 80, 78, 71, 13, 10, 26, 10>>)
    File.ln_s!(outside, Path.join(pg_root, "captures/escape.png"))

    assert {:error, :forbidden} = Store.resolve_asset_path(pg_root, "../secret.png")
    assert {:error, :forbidden} = Store.resolve_asset_path(pg_root, "captures/escape.png")
    assert {:error, :invalid_id} = Store.read_surface_owner(pg_root, "../etc")
    assert {:error, :invalid_id} = Store.read_journey_owner(pg_root, "../etc")
  end

  test "links an external restory-format product graph root and reindexes index + owner authority",
       %{workspace: ws, root: root} do
    ext = Path.join(root, "external_graph")
    File.mkdir_p!(Path.join(ext, "surfaces/restory-login"))
    File.mkdir_p!(Path.join(ext, "journeys/JRNY-003"))

    File.write!(
      Path.join(ext, "surfaces/index.json"),
      Jason.encode!(%{
        "version" => 1,
        "surfaces" => [
          %{
            "screen_id" => "SCRN-004",
            "id" => "restory-login",
            "name" => "Stale Index Name",
            "implementation_status" => "live",
            "polish_state" => "polished"
          }
        ]
      })
    )

    # Owner document wins over stale index summary
    File.write!(
      Path.join(ext, "surfaces/restory-login/surface.json"),
      Jason.encode!(%{
        "version" => 1,
        "screen_id" => "SCRN-004",
        "id" => "restory-login",
        "name" => "Sign In",
        "repository" => "app",
        "route_pattern" => "/login",
        "implementation_status" => "live",
        "polish" => %{"state" => "needs_polish", "ai_triage_notes" => ["Align button"]}
      })
    )

    File.write!(
      Path.join(ext, "journeys/JRNY-003/journey.json"),
      Jason.encode!(%{
        "journey_id" => "JRNY-003",
        "slug" => "member-login",
        "title" => "Member Login",
        "actor" => "Member",
        "implementation_status" => "live",
        "steps" => [
          %{"order" => 1, "id" => "login", "surface_id" => "restory-login"}
        ]
      })
    )

    assert {:ok, settings} = Journeys.configure_root(ws, ext)
    assert is_binary(settings.root_path)

    [surface] = Journeys.list_surfaces(ws)
    assert surface.screen_id == "SCRN-004"
    assert surface.name == "Sign In"
    assert surface.polish_state == "needs_polish"
    assert surface.ai_triage_count == 1
    assert surface.shared_journey_count == 1

    {:ok, %{record: journey, steps: steps}} = Journeys.get_journey(ws, "JRNY-003")
    assert journey.title == "Member Login"
    assert journey.needs_polish_count == 1
    assert length(steps) == 1

    {:ok, _} = Journeys.configure_root(ws, nil)
    assert Journeys.list_surfaces(ws) == []
  end
end
