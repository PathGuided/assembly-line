defmodule FactoryHarnessUiWeb.ProfileImageControllerTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  @moduletag :profile_image

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{ProfileImages, Threads, Workspaces}

  defp white, do: String.duplicate("/", 49_152)

  defp signed_in_conn(profile_id) do
    build_conn() |> init_test_session(%{"profile_id" => profile_id})
  end

  test "no session returns 403 empty, even for malformed version, and mints no profile cookie" do
    conn = get(build_conn(), "/profile-images/bad")
    assert conn.status == 403
    assert conn.resp_body == ""
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert get_resp_header(conn, "cross-origin-resource-policy") == ["same-origin"]
    refute inspect(get_resp_header(conn, "set-cookie")) =~ "_factory_profile_"
  end

  test "valid different reader receives the current PNG; stale and malformed are 404 empty" do
    author = Ecto.UUID.generate()
    reader = Ecto.UUID.generate()
    {:ok, v1} = ProfileImages.put(author, white())

    conn = get(signed_in_conn(reader), "/profile-images/#{v1}")
    assert conn.status == 200
    assert get_resp_header(conn, "content-type") == ["image/png"]
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    assert binary_part(conn.resp_body, 0, 8) == <<137, 80, 78, 71, 13, 10, 26, 10>>

    # Query overrides are ignored.
    conn2 = get(signed_in_conn(reader), "/profile-images/#{v1}?profile_id=#{author}")
    assert conn2.status == 200

    stale = get(signed_in_conn(reader), "/profile-images/bad")
    assert stale.status == 404
    assert stale.resp_body == ""

    {:ok, v2} = ProfileImages.put(author, String.duplicate("A", 49_152))
    old = get(signed_in_conn(reader), "/profile-images/#{v1}")
    assert old.status == 404
    assert old.resp_body == ""

    {:ok, nil} = ProfileImages.remove(author)
    gone = get(signed_in_conn(reader), "/profile-images/#{v2}")
    assert gone.status == 404
    assert gone.resp_body == ""
  end

  test "page visit establishes scoped cookies with rolling renewal" do
    {:ok, _ws} = Workspaces.create_workspace(%{name: "Cookie WS", repo_paths: ["/tmp/cookie"]})

    conn = get(build_conn(), "/")
    set_cookie = conn |> get_resp_header("set-cookie") |> Enum.join("\n")
    assert set_cookie =~ "_factory_profile_"
    assert set_cookie =~ "_factory_harness_ui_key_"
    refute set_cookie =~ "domain="
    assert set_cookie =~ "path=/"
    assert String.contains?(String.downcase(set_cookie), "httponly")
    assert String.contains?(String.downcase(set_cookie), "samesite=lax")
    assert set_cookie =~ "max-age=31536000"

    session = Plug.Conn.get_session(conn, "profile_id")
    assert ProfileImages.valid_id?(session)

    # Second visit reuses the same identity.
    conn2 =
      build_conn()
      |> Plug.Conn.put_req_header("cookie", session_cookie_header(conn))
      |> get("/")

    profile_cookie = profile_cookie_value(conn)
    assert Plug.Conn.get_session(conn2, "profile_id") == profile_cookie
  end

  test "accounts before workspace setup shows the profile image picker" do
    assert {:ok, _view, html} = live(build_conn(), "/accounts")
    assert html =~ "Profile image"
    assert html =~ "Accounts &amp; credentials"
  end

  test "threads written through the live writer path carry attribution (context level)" do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Writer WS", repo_paths: ["/tmp/writer"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Writer thread"})
    a = Ecto.UUID.generate()

    {:ok, msg} =
      Threads.create_message(thread, %{
        role: "user",
        author: "You",
        author_profile_id: a,
        kind: "chat",
        body: "hello"
      })

    assert msg.author_profile_id == a
  end

  defp cookie_header_pairs(conn) do
    conn
    |> get_resp_header("set-cookie")
    |> Enum.map(fn s -> s |> String.split(";") |> hd() |> String.trim() end)
  end

  defp session_cookie_header(conn), do: Enum.join(cookie_header_pairs(conn), "; ")

  defp profile_cookie_value(conn) do
    conn
    |> cookie_header_pairs()
    |> Enum.find_value(fn pair ->
      case String.split(pair, "=", parts: 2) do
        [name, value] -> if String.starts_with?(name, "_factory_profile_"), do: value
        _ -> nil
      end
    end)
    |> then(fn signed ->
      # The session (not the signed cookie value) carries the raw profile id.
      _ = signed
      Plug.Conn.get_session(conn, "profile_id")
    end)
  end
end
