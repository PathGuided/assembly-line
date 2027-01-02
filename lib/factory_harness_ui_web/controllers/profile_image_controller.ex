defmodule FactoryHarnessUiWeb.ProfileImageController do
  use FactoryHarnessUiWeb, :controller

  alias FactoryHarnessUi.ProfileImages
  alias FactoryHarnessUiWeb.BrowserProfile

  def show(conn, %{"version" => version}) do
    conn =
      conn
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("cross-origin-resource-policy", "same-origin")

    session_profile_id =
      try do
        Plug.Conn.get_session(conn, "profile_id")
      rescue
        _ -> nil
      end

    cond do
      not BrowserProfile.valid_profile_id?(session_profile_id) ->
        send_resp(conn, 403, "")

      true ->
        case ProfileImages.fetch(version) do
          {:ok, png} ->
            conn
            |> put_resp_content_type("image/png", nil)
            |> send_resp(200, png)

          {:error, :not_found} ->
            send_resp(conn, 404, "")

          _ ->
            send_resp(conn, 503, "")
        end
    end
  end
end
