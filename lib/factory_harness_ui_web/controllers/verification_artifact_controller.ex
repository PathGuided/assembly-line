defmodule FactoryHarnessUiWeb.VerificationArtifactController do
  @moduledoc """
  Serves sandboxed verification evidence artifacts (such as captured app
  screenshots) strictly confined within the verification's plan or receipts
  directory.
  """

  use FactoryHarnessUiWeb, :controller

  alias FactoryHarnessUi.{EvidenceArtifacts, Threads}

  def show(conn, %{"id" => id, "path" => path_segments}) do
    with {vid, ""} <- Integer.parse(to_string(id)),
         %{} = verification <- Threads.get_verification(vid),
         {:ok, abs_path, content_type} <-
           EvidenceArtifacts.resolve_artifact_file(verification, path_segments) do
      conn
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("cache-control", "private, max-age=60")
      |> put_resp_content_type(content_type)
      |> send_file(200, abs_path)
    else
      _ ->
        send_resp(conn, 404, "Artifact not found")
    end
  end
end
