defmodule FactoryHarnessUiWeb.InternalToolsController do
  @moduledoc """
  Loopback Tool Gateway HTTP endpoints (`/internal/tools/v1/...`), authenticated
  strictly via ephemeral `Bearer fht_...` capability tokens issued by
  `FactoryHarnessUi.UserTools.Gateway`.
  """
  use FactoryHarnessUiWeb, :controller

  alias FactoryHarnessUi.UserTools.Gateway

  def index(conn, _params) do
    with {:ok, token} <- bearer_token(conn),
         {:ok, tools} <- Gateway.list_tools_for_token(token) do
      json(conn, %{tools: tools})
    else
      {:error, :expired} ->
        conn |> put_status(401) |> json(%{error: "token_expired"})

      _ ->
        conn |> put_status(401) |> json(%{error: "unauthorized"})
    end
  end

  def invoke(conn, %{"slug" => slug} = params) do
    args = if is_map(params["args"]), do: params["args"], else: %{}

    with {:ok, token} <- bearer_token(conn),
         {:ok, result} <- Gateway.invoke_for_token(token, slug, args) do
      json(conn, result)
    else
      {:error, :unauthorized} ->
        conn |> put_status(401) |> json(%{error: "unauthorized"})

      {:error, :expired} ->
        conn |> put_status(401) |> json(%{error: "token_expired"})

      {:error, :call_limit_exceeded} ->
        conn |> put_status(429) |> json(%{error: "call_limit_exceeded"})

      {:error, :write_tool_not_allowed} ->
        conn |> put_status(403) |> json(%{error: "write_tool_not_allowed"})

      {:error, :not_found} ->
        conn |> put_status(404) |> json(%{error: "tool_not_found"})

      {:error, reason} ->
        conn |> put_status(422) |> json(%{error: inspect(reason)})
    end
  end

  defp bearer_token(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token] when token != "" -> {:ok, String.trim(token)}
      _ -> {:error, :unauthorized}
    end
  end
end
