defmodule FactoryHarnessUiWeb.ProductGraphAssetControllerTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  alias FactoryHarnessUi.{DesignArtifacts, Journeys, Workspaces}

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    repo = Path.join(root, "repo")
    File.mkdir_p!(repo)

    previous = Application.fetch_env!(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, Path.join(root, "state"))
    on_exit(fn -> Application.put_env(:factory_harness_ui, :state_dir, previous) end)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Graph Assets", repo_paths: [repo]})
    {:ok, other_ws} = Workspaces.create_workspace(%{name: "Other WS", repo_paths: [repo]})

    {:ok, pkg} = DesignArtifacts.scaffold_package(ws, %{slug: "home-design", title: "Home"})
    File.mkdir_p!(Path.join(pkg, "captures"))
    File.write!(Path.join(pkg, "screens/01-home.html"), "<h1>Home</h1>")
    File.write!(Path.join(pkg, "captures/01-home@1280.png"), <<137, 80, 78, 71, 13, 10, 26, 10>>)

    {:ok, _} =
      Journeys.upsert_surface(ws, %{
        "screen_id" => "SCRN-001",
        "slug" => "home",
        "name" => "Home",
        "repository" => "repo",
        "design_baseline" => %{"package_path" => pkg, "screen_id" => "01-home"}
      })

    {:ok, pg_root} = Journeys.root_dir(ws)
    File.mkdir_p!(Path.join(pg_root, "captures"))
    File.write!(Path.join(pg_root, "captures/live-home.png"), <<137, 80, 78, 71, 13, 10, 26, 10>>)

    outside = Path.join(root, "secret.png")
    File.write!(outside, <<137, 80, 78, 71, 13, 10, 26, 10>>)
    File.ln_s!(outside, Path.join(pg_root, "captures/escape.png"))

    %{ws: ws, other_ws: other_ws, pg_root: pg_root, pkg: pkg}
  end

  test "serves design fallback and live captures with honest provenance header", %{
    conn: conn,
    ws: ws,
    other_ws: other_ws
  } do
    fallback = get(conn, "/workspaces/#{ws.id}/product-graph/surfaces/SCRN-001/capture")
    assert fallback.status == 200
    assert get_resp_header(fallback, "x-capture-provenance") == ["design_fallback"]
    assert get_resp_header(fallback, "x-content-type-options") == ["nosniff"]

    # Cross-workspace access denied
    denied = get(conn, "/workspaces/#{other_ws.id}/product-graph/surfaces/SCRN-001/capture")
    assert denied.status == 404

    # Live asset served and escaping symlink forbidden
    ok_asset = get(conn, "/workspaces/#{ws.id}/product-graph/assets/captures/live-home.png")
    assert ok_asset.status == 200

    escape = get(conn, "/workspaces/#{ws.id}/product-graph/assets/captures/escape.png")
    assert escape.status == 403
  end

  test "an imported baseline needs its own workspace link", %{
    conn: conn,
    other_ws: other,
    pkg: pkg
  } do
    {:ok, _} =
      Journeys.upsert_surface(other, %{
        "screen_id" => "SCRN-002",
        "slug" => "foreign",
        "design_baseline" => %{"package_path" => pkg, "screen_id" => "01-home"}
      })

    response = get(conn, "/workspaces/#{other.id}/product-graph/surfaces/SCRN-002/capture")
    assert response.status in [403, 404]
    assert get_resp_header(response, "x-capture-provenance") == []

    {:ok, _} =
      FactoryHarnessUi.Threads.create_thread(other, %{
        title: "Linked design",
        thread_type: "design",
        design_package_path: pkg
      })

    linked = get(conn, "/workspaces/#{other.id}/product-graph/surfaces/SCRN-002/capture")
    assert linked.status == 200
    assert get_resp_header(linked, "x-capture-provenance") == ["design_fallback"]
  end
end
