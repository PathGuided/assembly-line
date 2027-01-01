defmodule FactoryHarnessUiWeb.CloudAuthController do
  use FactoryHarnessUiWeb, :controller

  alias FactoryHarnessUi.CloudAuth

  plug :private_response

  defp private_response(conn, _opts) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
  end

  def start(%{remote_ip: {127, 0, 0, 1}} = conn, _params) do
    {:ok, url} = CloudAuth.begin_sign_in()
    redirect(conn, external: url)
  end

  def start(conn, _params), do: send_resp(conn, 403, "")

  def callback(%{remote_ip: {127, 0, 0, 1}, host: "127.0.0.1"} = conn, %{
        "code" => code,
        "state" => state
      })
      when is_binary(code) and is_binary(state) do
    case CloudAuth.complete(code, state) do
      :ok ->
        redirect(conn, to: ~p"/accounts?connection=cloud")

      _ ->
        conn
        |> put_flash(:error, "Start a new PathGuided sign-in.")
        |> redirect(to: ~p"/accounts?connection=cloud")
    end
  end

  def callback(conn, _params), do: send_resp(conn, 400, "Invalid desktop sign-in")
end
