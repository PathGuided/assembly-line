defmodule FactoryHarnessUiWeb.ResearchAssetController do
  @moduledoc """
  Safely serves immutable raw source files stored under `research/<slug>/sources/`.
  """
  use FactoryHarnessUiWeb, :controller

  alias FactoryHarnessUi.{ResearchTopics, Workspaces}

  def show(conn, %{"workspace_id" => raw_id, "slug" => slug, "path" => path_segments}) do
    with {id, ""} <- Integer.parse(to_string(raw_id)),
         %{} = workspace <- Workspaces.get_workspace(id),
         [leaf] <- List.wrap(path_segments),
         {:ok, %{bytes: bytes, name: name, content_type: content_type}} <-
           ResearchTopics.read_source_binary(workspace, slug, leaf) do
      disposition =
        if String.starts_with?(content_type, "image/") or content_type == "application/pdf",
          do: ~s(inline; filename="#{safe_header_filename(name)}"),
          else: ~s(attachment; filename="#{safe_header_filename(name)}")

      conn
      |> put_resp_content_type(content_type)
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("content-security-policy", "sandbox")
      |> put_resp_header("content-disposition", disposition)
      |> put_resp_header("cache-control", "private, max-age=3600")
      |> send_resp(200, bytes)
    else
      _ -> send_resp(conn, 404, "Not found")
    end
  end

  defp safe_header_filename(name) do
    name
    |> String.replace(~r/["\\\r\n]/, "_")
    |> String.slice(0, 120)
  end
end
