defmodule FactoryHarnessUi.ChatAttachments do
  @moduledoc """
  Local-first content-addressed storage for chat message attachments,
  with optional encrypted cloud sync via `Sync.Attachments` and cached
  background image analysis summaries (`vision_summary`).
  """

  use Ecto.Schema

  import Ecto.Changeset
  import Ecto.Query, warn: false

  alias FactoryHarnessUi.{Repo, RuntimeConfig, SpecFiles, Threads}
  alias FactoryHarnessUi.Sync.Crypto
  alias FactoryHarnessUi.Threads.{Message, Thread}
  alias FactoryHarnessUi.Workspaces.Workspace

  @max_bytes 24 * 1024 * 1024
  @image_types ~w(image/png image/jpeg image/webp image/gif)
  @allowed_extensions %{
    ".png" => "image/png",
    ".jpg" => "image/jpeg",
    ".jpeg" => "image/jpeg",
    ".webp" => "image/webp",
    ".gif" => "image/gif",
    ".pdf" => "application/pdf",
    ".md" => "text/markdown",
    ".txt" => "text/plain",
    ".json" => "application/json",
    ".csv" => "text/csv",
    ".log" => "text/plain",
    ".diff" => "text/x-diff",
    ".patch" => "text/x-diff",
    ".html" => "text/html",
    ".css" => "text/css",
    ".ex" => "text/plain",
    ".exs" => "text/plain",
    ".ts" => "text/plain",
    ".js" => "text/plain",
    ".py" => "text/plain",
    ".rs" => "text/plain"
  }

  schema "chat_attachments" do
    field :sync_id, :string, autogenerate: {FactoryHarnessUi.Sync.Id, :generate, []}
    field :filename, :string
    field :content_type, :string
    field :byte_size, :integer
    field :sha256, :string
    field :object_key, :string
    field :vision_summary, :string
    field :vision_model, :string

    belongs_to :workspace, Workspace
    belongs_to :thread, Thread
    belongs_to :message, Message

    timestamps(type: :utc_datetime)
  end

  def max_bytes, do: @max_bytes
  def allowed_extensions, do: Map.keys(@allowed_extensions)
  def image?(%__MODULE__{content_type: ct}), do: ct in @image_types
  def image?(_), do: false

  def changeset(attachment, attrs) do
    attachment
    |> cast(attrs, [
      :workspace_id,
      :thread_id,
      :message_id,
      :filename,
      :content_type,
      :byte_size,
      :sha256,
      :object_key,
      :vision_summary,
      :vision_model
    ])
    |> validate_required([
      :workspace_id,
      :thread_id,
      :filename,
      :content_type,
      :byte_size,
      :sha256
    ])
    |> validate_number(:byte_size, greater_than: 0, less_than_or_equal_to: @max_bytes)
    |> validate_format(:sha256, ~r/\A[0-9a-f]{64}\z/)
  end

  @doc "Root directory for local content-addressed attachment blobs."
  def blobs_dir(opts \\ []) do
    state_dir = Keyword.get(opts, :state_dir) || SpecFiles.state_dir()
    Path.join(state_dir, "blobs")
  end

  @doc "Exact local path for a SHA-256 content-addressed blob."
  def blob_path(sha256, opts \\ []) when is_binary(sha256) do
    Path.join(blobs_dir(opts), sha256)
  end

  @doc "Stores raw attachment bytes deduplicated by SHA-256 and persists metadata."
  def store_bytes(%Workspace{} = workspace, %Thread{} = thread, filename, bytes, opts \\ [])
      when is_binary(filename) and is_binary(bytes) do
    clean_name = sanitize_filename(filename)
    size = byte_size(bytes)

    with :ok <- validate_filename(clean_name),
         :ok <- validate_size(size),
         {:ok, content_type} <- resolve_content_type(clean_name, Keyword.get(opts, :content_type)),
         sha = Crypto.sha256(bytes),
         :ok <- write_blob(sha, bytes, opts) do
      attrs = %{
        workspace_id: workspace.id,
        thread_id: thread.id,
        message_id: Keyword.get(opts, :message_id),
        filename: clean_name,
        content_type: content_type,
        byte_size: size,
        sha256: sha,
        object_key: Keyword.get(opts, :object_key)
      }

      %__MODULE__{}
      |> changeset(attrs)
      |> Repo.insert()
    end
  end

  @doc "Reads local blob bytes for an attachment."
  def read_bytes(%__MODULE__{sha256: sha256}, opts \\ []) do
    path = blob_path(sha256, opts)

    case File.read(path) do
      {:ok, bytes} ->
        if Crypto.sha256(bytes) == sha256 do
          {:ok, bytes}
        else
          {:error, :corrupt_blob}
        end

      {:error, _} ->
        {:error, :blob_missing}
    end
  end

  def get(id), do: Repo.get(__MODULE__, id)

  def list_for_thread(thread_id) do
    __MODULE__
    |> where([a], a.thread_id == ^thread_id)
    |> order_by([a], asc: a.inserted_at, asc: a.id)
    |> Repo.all()
  end

  def list_staged_for_thread(thread_id) do
    __MODULE__
    |> where([a], a.thread_id == ^thread_id and is_nil(a.message_id))
    |> order_by([a], asc: a.inserted_at, asc: a.id)
    |> Repo.all()
  end

  def list_for_message(message_id) do
    __MODULE__
    |> where([a], a.message_id == ^message_id)
    |> order_by([a], asc: a.inserted_at, asc: a.id)
    |> Repo.all()
  end

  def grouped_by_message(thread_id) do
    __MODULE__
    |> where([a], a.thread_id == ^thread_id and not is_nil(a.message_id))
    |> order_by([a], asc: a.inserted_at, asc: a.id)
    |> Repo.all()
    |> Enum.group_by(& &1.message_id)
  end

  @doc "Binds staged attachment IDs to a saved message ID."
  def attach_to_message(attachment_ids, %Message{} = message) when is_list(attachment_ids) do
    ids =
      attachment_ids
      |> Enum.map(&parse_int/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    if ids == [] do
      {:ok, []}
    else
      {_count, _} =
        __MODULE__
        |> where([a], a.id in ^ids and a.thread_id == ^message.thread_id and is_nil(a.message_id))
        |> Repo.update_all(set: [message_id: message.id])

      attachments = list_for_message(message.id)
      {:ok, attachments}
    end
  end

  def delete_staged(%__MODULE__{message_id: nil} = attachment) do
    Repo.delete(attachment)
  end

  def delete_staged(_), do: {:error, :already_attached}

  def save_vision_summary(%__MODULE__{} = attachment, summary, model)
      when is_binary(summary) and is_binary(model) do
    with {:ok, updated} <-
           attachment
           |> changeset(%{vision_summary: String.trim(summary), vision_model: model})
           |> Repo.update() do
      Phoenix.PubSub.broadcast(
        FactoryHarnessUi.PubSub,
        Threads.thread_topic(updated.thread_id),
        {:attachment_analyzed, updated.thread_id, updated}
      )

      FactoryHarnessUi.Search.reindex_thread(updated.thread_id)
      {:ok, updated}
    end
  end

  defp write_blob(sha256, bytes, opts) do
    dir = blobs_dir(opts)
    path = Path.join(dir, sha256)

    if File.exists?(path) do
      :ok
    else
      File.mkdir_p!(dir)
      RuntimeConfig.atomic_write_private!(path, bytes)
      :ok
    end
  rescue
    _ -> {:error, :write_failed}
  end

  defp sanitize_filename(name) do
    name
    |> Path.basename()
    |> String.replace(~r/[\r\n\0\/\\]/, "_")
    |> String.trim()
    |> String.slice(0, 180)
  end

  defp validate_filename(""), do: {:error, :invalid_filename}

  defp validate_filename(name) do
    if String.starts_with?(name, ".") or String.contains?(name, ".."),
      do: {:error, :invalid_filename},
      else: :ok
  end

  defp validate_size(size) when size > 0 and size <= @max_bytes, do: :ok
  defp validate_size(0), do: {:error, :empty_file}
  defp validate_size(_), do: {:error, :file_too_large}

  defp resolve_content_type(filename, explicit_type) do
    ext = filename |> Path.extname() |> String.downcase()

    cond do
      Map.has_key?(@allowed_extensions, ext) ->
        {:ok, @allowed_extensions[ext]}

      is_binary(explicit_type) and explicit_type in Map.values(@allowed_extensions) ->
        {:ok, explicit_type}

      true ->
        {:error, :unsupported_file_type}
    end
  end

  defp parse_int(id) when is_integer(id), do: id

  defp parse_int(id) when is_binary(id) do
    case Integer.parse(String.trim(id)) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp parse_int(_), do: nil
end
