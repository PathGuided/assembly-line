defmodule FactoryHarnessUiWeb.SharedAttachmentController do
  use FactoryHarnessUiWeb, :controller

  alias FactoryHarnessUi.{Repo, Threads, Workspaces}
  alias FactoryHarnessUi.Sync.Attachments

  def show(%{remote_ip: {127, 0, 0, 1}} = conn, %{"id" => id}) do
    with {id, ""} <- Integer.parse(id),
         %Attachments{} = attachment <- Repo.get(Attachments, id),
         %{workspace_id: workspace_id} <- Threads.get_thread(attachment.thread_id),
         %{sync_mode: "linked"} = workspace <- Workspaces.get_workspace(workspace_id),
         {:ok, bytes} <- Attachments.fetch(workspace, attachment) do
      conn
      |> put_resp_header("cache-control", "no-store")
      |> send_download({:binary, bytes},
        filename: attachment.filename,
        content_type: "application/octet-stream"
      )
    else
      _ -> send_resp(conn, 404, "Attachment unavailable")
    end
  end

  def show(conn, _), do: send_resp(conn, 404, "Attachment unavailable")
end
