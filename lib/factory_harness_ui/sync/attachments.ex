defmodule FactoryHarnessUi.Sync.Attachments do
  @moduledoc "Explicitly shares files from a thread's artifact directory."
  use Ecto.Schema

  import Ecto.Query

  alias FactoryHarnessUi.{Repo, SpecFiles}
  alias FactoryHarnessUi.Sync.{Crypto, Events, Transport}

  @max_bytes 24 * 1024 * 1024
  @types %{
    ".png" => "image/png",
    ".jpg" => "image/jpeg",
    ".jpeg" => "image/jpeg",
    ".webp" => "image/webp",
    ".pdf" => "application/pdf",
    ".diff" => "text/x-diff",
    ".patch" => "text/x-diff"
  }

  schema "shared_attachments" do
    field :sync_id, :string, autogenerate: {FactoryHarnessUi.Sync.Id, :generate, []}
    field :filename, :string
    field :object_key, :string
    field :sha256, :string
    field :byte_size, :integer
    field :content_type, :string
    belongs_to :thread, FactoryHarnessUi.Threads.Thread
    timestamps(type: :utc_datetime)
  end

  def candidates(thread) do
    with {:ok, filenames} <- File.ls(thread.spec_dir) do
      filenames
      |> Enum.filter(fn file ->
        Map.has_key?(@types, Path.extname(file)) and SpecFiles.file_exists?(thread, file)
      end)
      |> Enum.sort()
    else
      _ -> []
    end
  end

  def list(thread_id),
    do:
      Repo.all(
        from a in __MODULE__,
          where: a.thread_id == ^thread_id,
          order_by: [desc: a.inserted_at, desc: a.id]
      )

  def share(workspace, thread, filename) do
    with true <-
           workspace.sync_mode == "linked" and thread.workspace_id == workspace.id and
             workspace.cloud_role in ["admin", "editor"],
         type when is_binary(type) <- @types[Path.extname(filename)],
         {:ok, content} <- SpecFiles.read_file(thread, filename, @max_bytes),
         sha = Crypto.sha256(content),
         object_key = Transport.prefix(workspace) <> "blobs/" <> sha,
         {:ok, key, epoch, _} <- Transport.key(workspace),
         ciphertext =
           Crypto.encrypt(content, key, workspace.cloud_workspace_id, object_key, epoch),
         :ok <- upload(workspace, object_key, ciphertext, epoch, sha) do
      Events.attach(workspace, thread, %{
        "filename" => filename,
        "object_key" => object_key,
        "content_type" => type,
        "byte_size" => byte_size(content),
        "sha256" => sha
      })
    else
      _ -> {:error, :attachment_unavailable}
    end
  end

  def fetch(workspace, attachment) do
    with {:ok, [grant]} <-
           Transport.request(workspace, :post, "/download-urls", %{
             object_keys: [attachment.object_key]
           }),
         {:ok, bytes} <- Transport.download(workspace, grant),
         true <-
           byte_size(bytes) == attachment.byte_size and Crypto.sha256(bytes) == attachment.sha256 do
      {:ok, bytes}
    else
      _ -> {:error, :attachment_unavailable}
    end
  end

  def valid?(workspace, %{
        "filename" => name,
        "content_type" => type,
        "byte_size" => size,
        "sha256" => sha,
        "object_key" => key
      })
      when is_binary(name) and is_binary(type) and is_integer(size) and size > 0 and
             size <= @max_bytes and is_binary(sha) do
    safe_name?(name) and @types[Path.extname(name)] == type and
      Regex.match?(~r/\A[0-9a-f]{64}\z/, sha) and
      key == Transport.prefix(workspace) <> "blobs/" <> sha
  end

  def valid?(_, _), do: false

  defp safe_name?(name),
    do:
      byte_size(name) in 1..180 and not String.starts_with?(name, ".") and
        not String.contains?(name, ["/", "\\", "..", "\r", "\n", <<0>>])

  defp upload(workspace, key, ciphertext, epoch, digest) do
    case Transport.upload(workspace, key, ciphertext, epoch) do
      {:ok, _} ->
        :ok

      {:error, {:http, 409}} ->
        with {:ok, [grant]} <-
               Transport.request(workspace, :post, "/download-urls", %{object_keys: [key]}),
             {:ok, bytes} <- Transport.download(workspace, grant),
             true <- Crypto.sha256(bytes) == digest do
          :ok
        else
          _ -> {:error, :blob_conflict}
        end

      error ->
        error
    end
  end
end
