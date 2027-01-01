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

  test "binding refuses a damaged or unreadable manifest without replacing it", %{pkg_dir: root} do
    file = Path.join(root, "design.json")

    for data <- [
          "{",
          "[]",
          ~s({"screens":{}}),
          Jason.encode!(%{"notes" => String.duplicate("x", 262_144)})
        ] do
      File.write!(file, data)
      result = DesignArtifacts.bind_screen_surface(root, "01-login", "SCRN-002")
      assert File.read!(file) == data
      assert {:error, _} = result
    end
  end

  test "an ambiguous shared alias cannot change two bindings", %{pkg_dir: root} do
    File.write!(Path.join(root, "screens/02-login.html"), "<body>More</body>")
    file = Path.join(root, "design.json")
    manifest = Jason.encode!(%{"screens" => [%{"id" => "login"}]})
    File.write!(file, manifest)

    assert {:error, :ambiguous_screen} =
             DesignArtifacts.bind_screen_surface(root, "01-login", "SCRN-002")

    assert File.read!(file) == manifest
  end

  test "only the exact numbered screen changes when names are reused", %{pkg_dir: root} do
    File.write!(Path.join(root, "screens/02-login.html"), "<body>Another login</body>")
    file = Path.join(root, "design.json")
    first = %{"id" => "login", "step" => 1}
    second = %{"id" => "login", "step" => 2, "surface_id" => "SCRN-003"}
    manifest = %{"screens" => [first, second], "extra" => "keep"}
    File.write!(file, Jason.encode!(manifest))
    assert :ok = DesignArtifacts.bind_screen_surface(root, "01-login", "SCRN-002")

    assert Enum.map(DesignArtifacts.inspect_package(root).screens, & &1.surface_id) == [
             "SCRN-002",
             "SCRN-003"
           ]

    assert :ok = DesignArtifacts.bind_screen_surface(root, "01-login", nil)
    assert Jason.decode!(File.read!(file)) == manifest
  end

  test "stale bindings cannot overwrite a change and unresolved IDs survive export", %{
    pkg_dir: root,
    thread: thread
  } do
    assert :ok = DesignArtifacts.bind_screen_surface(root, "01-login", "SCRN-999")

    assert {:error, :conflict} =
             DesignArtifacts.bind_screen_surface(root, "01-login", "SCRN-002", expected: nil)

    contract = Handoff.compile_contract(thread, DesignArtifacts.inspect_package(root))
    assert [%{surface_id: "SCRN-999"}] = contract.screens
    assert contract.surface_bindings == %{"screens/01-login.html" => "SCRN-999"}
  end

  test "only real exits consume the link limit and surface links supersede href" do
    html =
      "<body>" <>
        String.duplicate("<div></div>", 65) <>
        ~s(<a href="other.html" data-pg-link-surface=" SCRN-003 " data-pg-seam=" CROSS_REPO_SEAM ">Go</a></body>)

    assert {:ok, %{links: [%{to_surface_id: "SCRN-003", seam_kind: "cross_repo_seam"}]}} =
             FlowLinks.extract_surface_links(html)

    assert {:ok, %{links: []}} = FlowLinks.extract_screen_links(html)
  end

  test "large exit inventories keep the planner context bounded", %{thread: thread, pkg_dir: root} do
    exits =
      String.duplicate(
        ~s(<a data-pg-link-surface="SCRN-003">#{String.duplicate("界", 90)}</a>),
        64
      )

    File.write!(Path.join(root, "screens/01-login.html"), "<body>#{exits}</body>")
    context = JourneyBridge.prompt_context(thread)
    assert String.valid?(context)
    assert byte_size(context) <= 8192
    assert context =~ "truncated"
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

  test "binds screen surface in design.json, compiles Handoff journey impact, and injects connected prompt context",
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

    assert Handoff.compile_contract(thread, pkg_two,
             selected: MapSet.new(["screens/01-login.html"])
           ) == scoped

    # Unbinding clears cleanly
    assert :ok = DesignArtifacts.bind_screen_surface(pkg_dir, "01-login", nil)
    assert :ok = DesignArtifacts.bind_screen_surface(pkg_dir, "02-pricing", nil)

    assert [%{id: "01-login", surface_id: nil}, %{id: "02-pricing", surface_id: nil}] =
             DesignArtifacts.inspect_package(pkg_dir).screens

    assert JourneyBridge.package_impact(ws.id, DesignArtifacts.inspect_package(pkg_dir), %{
             surface_links: []
           }).surface_bindings == %{}
  end

  test "DesignStage binds the focused screen and refuses a delayed change",
       %{conn: conn, workspace: ws, pkg_dir: pkg_dir, thread: thread} do
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    render_click(view, :studio_expand)
    view |> element("[phx-click=focus][phx-value-id='01-login']") |> render_click()

    view
    |> form("form[phx-change='bind_surface']", %{"surface_id" => "SCRN-002"})
    |> render_change()

    view
    |> element("#stage-#{thread.id}")
    |> render_hook("bind_surface", %{
      "surface_id" => "SCRN-001",
      "screen_id" => "01-login",
      "previous" => "",
      "package_key" => FactoryHarnessUi.Design.Revisions.digest(pkg_dir)
    })

    view
    |> element("#stage-#{thread.id}")
    |> render_hook("bind_surface", %{
      "surface_id" => "SCRN-001",
      "screen_id" => "01-login",
      "previous" => "SCRN-002",
      "package_key" => FactoryHarnessUi.Design.Revisions.digest("previous-package")
    })

    assert [%{id: "01-login", surface_id: "SCRN-002"}] =
             DesignArtifacts.inspect_package(pkg_dir).screens
  end

  test "a deleted surface owner cannot be bound from the cached index", %{
    conn: conn,
    workspace: ws,
    pkg_dir: root,
    thread: thread
  } do
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    render_click(view, :studio_expand)
    view |> element("[phx-click=focus][phx-value-id='01-login']") |> render_click()
    {:ok, graph} = Journeys.root_dir(ws)
    File.rm!(Path.join(graph, "surfaces/login/surface.json"))

    view
    |> form("form[phx-change='bind_surface']", %{"surface_id" => "SCRN-002"})
    |> render_change()

    assert [%{surface_id: nil}] = DesignArtifacts.inspect_package(root).screens
  end
end
