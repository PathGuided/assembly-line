defmodule FactoryHarnessUiWeb.CustomEmojiController do
  use FactoryHarnessUiWeb, :controller

  alias FactoryHarnessUi.Emojis
  alias FactoryHarnessUi.Emojis.CustomEmoji

  def show(conn, %{"id" => raw_id}) do
    with {id, ""} <- Integer.parse(to_string(raw_id)),
         %CustomEmoji{} = emoji <- Emojis.get_custom_emoji(id),
         {:ok, bytes} <- Emojis.read_custom_emoji_bytes(emoji) do
      conn
      |> put_resp_content_type(emoji.content_type)
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("cache-control", "public, max-age=31536000, immutable")
      |> send_resp(200, bytes)
    else
      _ -> send_resp(conn, 404, "Not found")
    end
  end
end
