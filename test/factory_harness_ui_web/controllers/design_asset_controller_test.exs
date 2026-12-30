defmodule FactoryHarnessUiWeb.DesignAssetControllerTest do
  use FactoryHarnessUiWeb.ConnCase, async: true

  alias FactoryHarnessUi.{Threads, Workspaces}

  setup do
    tmp_root =
      Path.join(
        System.tmp_dir!(),
        "fhui_design_asset_ctrl_#{System.unique_integer([:positive])}"
      )

    pkg_dir = Path.join(tmp_root, "pkg")
    outside_file = Path.join(tmp_root, "secret.html")

    File.mkdir_p!(Path.join(pkg_dir, "screens"))
    File.mkdir_p!(Path.join(pkg_dir, "captures"))
    File.mkdir_p!(Path.join(pkg_dir, "vendor"))

    File.write!(Path.join(pkg_dir, "brief.md"), "# Design Brief\n\nDetails.\n")
    File.write!(Path.join(pkg_dir, "screens/01-home.html"), "<!doctype html><h1>Home</h1>")

    File.write!(
      Path.join(pkg_dir, "captures/01-home@1280.png"),
      <<137, 80, 78, 71, 13, 10, 26, 10>>
    )

    File.write!(Path.join(pkg_dir, "vendor/fonts.css"), "body { font-family: sans-serif; }")
    File.write!(Path.join(pkg_dir, ".env"), "SECRET=1")
    File.write!(Path.join(pkg_dir, "notes.txt"), "not allowed")
    File.write!(outside_file, "<h1>Outside secret</h1>")
    File.ln_s!(outside_file, Path.join(pkg_dir, "screens/escape.html"))

    {:ok, ws} = Workspaces.create_workspace(%{name: "Design Assets", repo_paths: [tmp_root]})
    {:ok, other_ws} = Workspaces.create_workspace(%{name: "Other WS", repo_paths: [tmp_root]})

    {:ok, design_thread} =
      Threads.create_thread(ws, %{
        title: "Thread types UX",
        thread_type: "design",
        design_package_path: pkg_dir
      })

    {:ok, unlinked_thread} =
      Threads.create_thread(ws, %{
        title: "Unlinked design",
        thread_type: "design"
      })

    on_exit(fn -> File.rm_rf!(tmp_root) end)

    %{
      ws: ws,
      other_ws: other_ws,
      thread: design_thread,
      unlinked: unlinked_thread,
      pkg_dir: pkg_dir
    }
  end

  test "serves valid HTML, PNG, MD, and CSS assets with proper headers and nosniff", %{
    conn: conn,
    ws: ws,
    thread: thread
  } do
    html_conn =
      get(conn, "/workspaces/#{ws.id}/threads/#{thread.id}/design-assets/screens/01-home.html")

    assert html_conn.status == 200
    assert get_resp_header(html_conn, "x-content-type-options") == ["nosniff"]
    assert hd(get_resp_header(html_conn, "content-type")) =~ "text/html"
    assert html_conn.resp_body =~ "<h1>Home</h1>"

    png_conn =
      conn
      |> put_req_header("accept", "image/png,*/*;q=0.8")
      |> get("/workspaces/#{ws.id}/threads/#{thread.id}/design-assets/captures/01-home@1280.png")

    assert png_conn.status == 200
    assert get_resp_header(png_conn, "x-content-type-options") == ["nosniff"]
    assert hd(get_resp_header(png_conn, "content-type")) =~ "image/png"

    md_conn = get(conn, "/workspaces/#{ws.id}/threads/#{thread.id}/design-assets/brief.md")
    assert md_conn.status == 200
    assert hd(get_resp_header(md_conn, "content-type")) =~ "text/markdown"
    assert md_conn.resp_body =~ "# Design Brief"

    css_conn =
      conn
      |> put_req_header("accept", "text/css,*/*;q=0.1")
      |> get("/workspaces/#{ws.id}/threads/#{thread.id}/design-assets/vendor/fonts.css")

    assert css_conn.status == 200
    assert hd(get_resp_header(css_conn, "content-type")) =~ "text/css"
  end

  test "blocks path traversal, dotfiles, disallowed extensions, escaping symlinks, and mismatched scopes",
       %{conn: conn, ws: ws, other_ws: other_ws, thread: thread, unlinked: unlinked} do
    # Encoded traversal segment
    trav1 =
      get(
        conn,
        "/workspaces/#{ws.id}/threads/#{thread.id}/design-assets/screens/%2e%2e/%2e%2e/secret.html"
      )

    assert trav1.status in [403, 404]
    refute trav1.resp_body =~ "Outside secret"

    # Direct controller invocation with raw ".." segments
    trav2 =
      FactoryHarnessUiWeb.DesignAssetController.show(conn, %{
        "workspace_id" => Integer.to_string(ws.id),
        "thread_id" => Integer.to_string(thread.id),
        "path" => ["..", "secret.html"]
      })

    assert trav2.status == 403
    refute trav2.resp_body =~ "Outside secret"

    # Escaping symlink
    sym_conn =
      get(conn, "/workspaces/#{ws.id}/threads/#{thread.id}/design-assets/screens/escape.html")

    assert sym_conn.status == 403
    refute sym_conn.resp_body =~ "Outside secret"

    # Dotfile
    dot_conn = get(conn, "/workspaces/#{ws.id}/threads/#{thread.id}/design-assets/.env")
    assert dot_conn.status == 403
    refute dot_conn.resp_body =~ "SECRET=1"

    # Disallowed extension
    txt_conn = get(conn, "/workspaces/#{ws.id}/threads/#{thread.id}/design-assets/notes.txt")
    assert txt_conn.status == 403

    # Missing file
    missing_conn =
      get(conn, "/workspaces/#{ws.id}/threads/#{thread.id}/design-assets/screens/nope.html")

    assert missing_conn.status == 404

    # Unlinked design thread
    unlinked_conn =
      get(conn, "/workspaces/#{ws.id}/threads/#{unlinked.id}/design-assets/brief.md")

    assert unlinked_conn.status == 404

    # Wrong workspace ID
    wrong_ws_conn =
      get(conn, "/workspaces/#{other_ws.id}/threads/#{thread.id}/design-assets/brief.md")

    assert wrong_ws_conn.status == 404
  end
end
