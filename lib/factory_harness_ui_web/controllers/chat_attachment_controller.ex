defmodule FactoryHarnessUiWeb.ChatAttachmentController do
  use FactoryHarnessUiWeb, :controller

  alias FactoryHarnessUi.ChatAttachments

  def show(conn, %{"id" => raw_id}) do
    with {id, ""} <- Integer.parse(to_string(raw_id)),
         %ChatAttachments{} = attachment <- ChatAttachments.get(id),
         {:ok, bytes} <- ChatAttachments.read_bytes(attachment) do
      disposition =
        if ChatAttachments.image?(attachment),
          do: ~s(inline; filename="#{safe_header_filename(attachment.filename)}"),
          else: ~s(attachment; filename="#{safe_header_filename(attachment.filename)}")

      conn
      |> put_resp_content_type(attachment.content_type)
      |> put_resp_header("x-content-type-options", "nosniff")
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
