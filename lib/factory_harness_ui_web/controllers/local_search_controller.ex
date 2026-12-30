defmodule FactoryHarnessUiWeb.LocalSearchController do
  use FactoryHarnessUiWeb, :controller
  alias FactoryHarnessUi.LocalSearch.Gateway

  @errors %{
    unauthorized: {401, "Authentication is required."},
    forbidden: {403, "Operation is not permitted."},
    invalid_request: {422, "Request does not match the contract."},
    not_found: {404, "Resource not found."},
    service_unavailable: {503, "Service is unavailable."}
  }
  @profile ~w(x-search-embedding-model x-search-embedding-dimensions x-search-embedding-instruction-version)

  def proxy(conn, %{"workspace_id" => id, "path" => path}) do
    case Gateway.proxy(conn, id, path) do
      {:ok, code, headers, body} ->
        conn =
          for {key, value} <- headers, to_string(key) in @profile, reduce: conn do
            acc -> put_resp_header(acc, to_string(key), to_string(value))
          end

        conn |> put_resp_content_type("application/json") |> send_resp(code, body)

      error ->
        {code, message} = Map.fetch!(@errors, error)
        conn |> put_status(code) |> json(%{error: %{reason: error, message: message}})
    end
  end
end
