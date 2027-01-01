defmodule FactoryHarnessUi.Design.JourneyBridgeTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{DesignArtifacts, Journeys, Threads, Workspaces}
  alias FactoryHarnessUi.Design.{FlowLinks, Handoff, JourneyBridge}
  alias FactoryHarnessUi.Runtime.PlannerRunner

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
      Workspaces.create_workspace(%{name: "Bridge Studio", repo_paths: [repo_web, repo_app]})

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
        "promises" => ["Preserves selected plan across login"]
      })

    {:ok, _} =
      Journeys.upsert_surface(ws, %{
        "screen_id" => "SCRN-003",
        "slug" => "workspace-home",
        "name" => "Workspace Home",
        "repository" => "app",
        "route_pattern" => "/home",
        "implementation_status" => "live"
      })

    {:ok, _} =
      Journeys.upsert_journey(ws, %{
        "journey_id" => "JRNY-001",
        "slug" => "trial-signup",
        "title" => "Trial Sign Up",
        "status" => "live",
        "steps" => [
          %{
            "order" => 1,
            "id" => "s1",
            "screen_id" => "SCRN-001",
            "trigger_cta" => "Start trial"
          },
          %{"order" => 2, "id" => "s2", "screen_id" => "SCRN-002", "trigger_cta" => "Sign in"},
          %{"order" => 3, "id" => "s3", "screen_id" => "SCRN-003"}
        ]
      })

    {:ok, pkg_dir} =
      DesignArtifacts.scaffold_package(ws, %{slug: "login-redesign", title: "Login Redesign"})

    File.write!(
      Path.join(pkg_dir, "screens/01-login.html"),
      """
      <!doctype html>
      <html>
        <head><title>Login</title></head>
        <body>
          <button data-pg-link-surface="SCRN-003" data-pg-seam="in_app">Go to workspace</button>
          <a data-pg-link-surface="javascript:alert(1)">Bad link</a>
        </body>
      </html>
      """
    )

    {:ok, thread} =
      Threads.create_thread(ws, %{
        title: "Login Redesign",
        thread_type: "design",
        repo_path: repo_app,
        design_package_path: pkg_dir
      })

    %{workspace: ws, pkg_dir: pkg_dir, thread: thread}
  end

  test "FlowLinks extracts and validates data-pg-link-surface links while rejecting invalid targets" do
    html = """
    <html><body>
      <button data-pg-link-surface="SCRN-003" data-pg-seam="cross_repo_seam">Continue</button>
      <a data-pg-link-surface="../etc">Traversal</a>
      <a data-pg-link-surface="SCRN-999">Unknown</a>
    </body></html>
    """

    assert {:ok, %{valid_links: [valid], broken_links: broken}} =
             FlowLinks.extract_surface_links(html, allowed_surfaces: ["SCRN-003"])

    assert valid.to_surface_id == "SCRN-003"
    assert valid.seam_kind == "cross_repo_seam"
    assert valid.label == "Continue"
    assert Enum.map(broken, & &1.reason) |> Enum.sort() == [:invalid_surface_id, :unknown_surface]
  end

  test "binds screen surface in design.json, compiles Handoff v2 journey impact, and injects connected prompt context",
       %{workspace: ws, pkg_dir: pkg_dir, thread: thread} do
    assert {:error, :invalid_surface_id} =
             DesignArtifacts.bind_screen_surface(pkg_dir, "01-login", "../bad")

    assert :ok = DesignArtifacts.bind_screen_surface(pkg_dir, "01-login", "SCRN-002")

    pkg = DesignArtifacts.inspect_package(pkg_dir)
    assert [%{id: "01-login", surface_id: "SCRN-002"}] = pkg.screens

    contract = Handoff.compile_contract(thread, pkg)
    assert contract.schema_version == 1
    assert contract.surface_bindings == %{"screens/01-login.html" => "SCRN-002"}
    assert contract.affected_journeys == ["JRNY-001"]
    assert contract.multi_repo_impact? == true
    assert Enum.any?(contract.cross_surface_links, &(&1.to_surface_id == "SCRN-003"))

    summary = Handoff.summary(contract)
    assert summary =~ "Affected journeys: JRNY-001"
    assert summary =~ "consider an Epic"

    prompt = PlannerRunner.build_prompt(thread, "Refine the login hierarchy")
    assert prompt =~ "## Connected Surfaces & Journey Context"
    assert prompt =~ "SCRN-002"
    assert prompt =~ "SCRN-001"
    assert prompt =~ "Preserves selected plan across login"

    # Selected-screen scoping excludes unselected screens' surface bindings
    File.write!(
      Path.join(pkg_dir, "screens/02-pricing.html"),
      "<html><body>Pricing</body></html>"
    )

    assert :ok = DesignArtifacts.bind_screen_surface(pkg_dir, "02-pricing", "SCRN-001")
    pkg_two = DesignArtifacts.inspect_package(pkg_dir)

    scoped = Handoff.compile_contract(thread, pkg_two, selected: ["screens/01-login.html"])
    assert scoped.surface_bindings == %{"screens/01-login.html" => "SCRN-002"}

    # Unbinding clears cleanly
    assert :ok = DesignArtifacts.bind_screen_surface(pkg_dir, "01-login", nil)
    assert :ok = DesignArtifacts.bind_screen_surface(pkg_dir, "02-pricing", nil)

    assert [%{id: "01-login", surface_id: nil}, %{id: "02-pricing", surface_id: nil}] =
             DesignArtifacts.inspect_package(pkg_dir).screens

    assert JourneyBridge.package_impact(ws.id, DesignArtifacts.inspect_package(pkg_dir), %{
             surface_links: []
           }).surface_bindings == %{}
  end

  test "DesignStage binds surface, shows connections bar, handles cross-surface Play Flow preview, and shows impact in Handoff readiness",
       %{conn: conn, workspace: ws, pkg_dir: pkg_dir, thread: thread} do
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Expand Design stage and open Focus to bind surface via UI
    view |> element("button", "Expand stage") |> render_click()
    assert render(view) =~ "→ SCRN-003"

    view |> element("button.studio-open", "Login") |> render_click()

    view
    |> element("form[phx-change='bind_surface']")
    |> render_change(%{"surface_id" => "SCRN-002"})

    assert has_element?(view, "#design-screen-connections-bar")
    assert render(view) =~ "JRNY-001"

    assert [%{id: "01-login", surface_id: "SCRN-002"}] =
             DesignArtifacts.inspect_package(pkg_dir).screens

    # Enter Play Flow and trigger cross-surface exit preview
    view |> element("button", "Play flow") |> render_click()

    view
    |> element("#stage-#{thread.id}")
    |> render_hook("design_surface_flow", %{"surface" => "SCRN-003", "seam" => "in_app"})

    assert has_element?(view, "#play-flow-surface-preview")
    assert render(view) =~ "Workspace Home"

    # Open Handoff Readiness drawer via overflow menu -> shows Journey & Seam Impact
    view |> element("#header-more-btn") |> render_click()
    view |> element("#header-studio-readiness-btn") |> render_click()
    assert has_element?(view, "#handoff-journey-impact")
    assert render(view) =~ "Cross-repo seams touched"
  end
end
