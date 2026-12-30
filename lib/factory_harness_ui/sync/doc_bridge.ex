defmodule FactoryHarnessUi.Sync.DocBridge do
  @moduledoc "Binds an open Markdown file to its authenticated Yjs document topic."

  alias FactoryHarnessUi.{CloudAuth, Repo, Runtime, SpecFiles, Threads, Workspaces}
  alias FactoryHarnessUi.Threads.Thread
  alias FactoryHarnessUi.Sync.{Crypto, Events, Id, Transport, WorkspaceWorker}
  alias FactoryHarnessUiWeb.Endpoint

  @salt "shared markdown document v1"
  @max_markdown 512 * 1024

  def grant(
        %{sync_mode: "linked", cloud_user_id: user_id},
        %{sync_id: sync_id} = thread,
        filename
      )
      when is_binary(filename) do
    if String.downcase(Path.extname(filename)) == ".md" do
      digest = Crypto.sha256(filename)
      topic = "local_doc:#{sync_id}:#{digest}"
      token = Phoenix.Token.sign(Endpoint, @salt, {thread.id, filename, user_id})
      %{topic: topic, token: token}
    end
  end

  def grant(_, _, _), do: nil

  def authorize(local_topic, token) do
    with {:ok, {thread_id, filename, user_id}} <-
           Phoenix.Token.verify(Endpoint, @salt, token, max_age: 86_400),
         %{user: %{"id" => ^user_id} = user} <- CloudAuth.identity(),
         %{sync_id: sync_id} = thread <- Threads.get_thread(thread_id),
         %{sync_mode: "linked", cloud_user_id: ^user_id} = workspace <-
           Workspaces.get_workspace(thread.workspace_id),
         digest = Crypto.sha256(filename),
         ^local_topic <- "local_doc:#{sync_id}:#{digest}",
         {:ok, _} <- SpecFiles.safe_path(thread, filename) do
      cloud_topic =
        "sync:doc:#{workspace.cloud_workspace_id}:#{digest_for_thread(sync_id, digest)}"

      file = %{
        thread: thread,
        workspace: workspace,
        filename: filename,
        digest: digest,
        cloud_topic: cloud_topic
      }

      {:ok, file, user}
    else
      _ -> {:error, :forbidden}
    end
  end

  def writable?(%{sync_mode: "linked", cloud_user_id: user_id, cloud_role: role}),
    do: role in ["admin", "editor"] and match?(%{user: %{"id" => ^user_id}}, CloudAuth.identity())

  def writable?(%{sync_mode: "local"}), do: true
  def writable?(_), do: false

  def still_allowed?(file, write? \\ false) do
    with %{user: %{"id" => account}} <- CloudAuth.identity(),
         %{sync_mode: "linked", cloud_user_id: ^account} = workspace <-
           Workspaces.get_workspace(file.workspace.id) do
      not write? or writable?(workspace)
    else
      _ -> false
    end
  end

  defp permit_document_write(file) do
    with true <- still_allowed?(file, true),
         %Thread{} = thread <- Threads.get_thread(file.thread.id) do
      if file.filename == "spec.md" and
           (thread.status == "planning" or Runtime.planner_active?(thread.id)),
         do: {:error, :planner_active},
         else: :ok
    else
      _ -> {:error, :forbidden}
    end
  end

  def read(file) do
    case SpecFiles.read_file(file.thread, file.filename, @max_markdown) do
      {:ok, markdown} -> {markdown, Crypto.sha256(markdown)}
      {:error, :enoent} -> {"", Crypto.sha256("")}
      _ -> {nil, nil}
    end
  end

  def save(file, markdown, expected) when byte_size(markdown) <= @max_markdown do
    with :ok <- permit_document_write(file),
         true <- String.valid?(markdown) do
      :global.trans({{__MODULE__, file.thread.id, file.filename}, self()}, fn ->
        case read(file) do
          {^markdown, hash} ->
            {:ok, hash}

          {_, ^expected} when is_binary(expected) ->
            with {:ok, _} <- SpecFiles.write_file(file.thread, file.filename, markdown) do
              Workspaces.broadcast(file.workspace.id, {:workspace_updated, file.workspace.id})
              {:ok, Crypto.sha256(markdown)}
            end

          {disk, hash} when is_binary(disk) ->
            {:error, :disk_changed, disk, hash}

          _ ->
            {:error, :disk_unavailable}
        end
      end)
    else
      false -> {:error, :invalid_markdown}
      error -> error
    end
  end

  def save(_, _, _), do: {:error, :invalid_markdown}

  def preserve_conflict(file, content)
      when is_binary(content) and byte_size(content) <= @max_markdown do
    if still_allowed?(file, true) do
      base = Path.rootname(file.filename, ".md")
      suffix = Id.generate() |> String.split("-") |> Enum.at(3)
      filename = base <> ".conflict-" <> suffix <> ".md"

      with {:ok, _} <- SpecFiles.write_file(file.thread, filename, content, :create) do
        {:ok, filename}
      end
    else
      {:error, :forbidden}
    end
  end

  def preserve_conflict(_, _), do: {:error, :invalid_markdown}

  def list_files(%{sync_mode: "linked"}, thread) do
    local = SpecFiles.list_files(thread)
    names = MapSet.new(local, & &1.name)

    remote =
      for name <- Events.document_names(thread),
          not MapSet.member?(names, name),
          String.downcase(Path.extname(name)) == ".md",
          {:ok, path} <- [SpecFiles.safe_path(thread, name)] do
        %{name: name, path: path, size: 0, updated_at: nil, remote: true}
      end

    local ++ remote
  end

  def list_files(_, thread), do: SpecFiles.list_files(thread)

  def checkpoints(file) do
    path = checkpoint_path(file)

    local =
      for checkpoint <- [queue_path(file), path],
          {:ok, bytes} <- [File.read(checkpoint)],
          do: bytes

    suffix = "/docs/#{file.thread.sync_id}/#{file.digest}"

    remote =
      case Transport.request(file.workspace, :get, suffix) do
        {:ok, entries} when is_list(entries) ->
          for entry <- entries,
              {:ok, bytes} <- [Transport.download(file.workspace, entry)],
              do: bytes

        _ ->
          []
      end

    Enum.uniq(local ++ remote)
  end

  def store_checkpoint(file, bytes) when byte_size(bytes) <= 1024 * 1024 do
    path = queue_path(file)
    stage = Path.join(Path.dirname(path), ".#{Id.generate()}.tmp")

    with :ok <- permit_document_write(file),
         {:ok, _} <- SpecFiles.safe_path(file.thread, file.filename),
         :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(stage, bytes, [:binary, :exclusive]),
         :ok <- File.chmod(stage, 0o600),
         :ok <- checkpoint_lock(path, fn -> File.rename(stage, path) end) do
      WorkspaceWorker.wake(file.workspace.id)
      :ok
    else
      error ->
        File.rm(stage)
        error
    end
  end

  def flush_checkpoints(%{id: workspace_id}) do
    workspace = Workspaces.get_workspace(workspace_id)

    if match?(%{sync_mode: "linked"}, workspace) and writable?(workspace) do
      workspace
      |> workspace_checkpoint_dir()
      |> Path.join("*/queued/*")
      |> Path.wildcard()
      |> Enum.reduce_while(:ok, fn path, :ok ->
        case upload_queued(workspace, path) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)
    else
      :ok
    end
  end

  defp upload_queued(workspace, path) do
    directory = path |> Path.dirname() |> Path.dirname()
    thread = Path.basename(directory)
    filename = Path.basename(path)
    digest = Crypto.sha256(filename)

    with {:ok, ^thread} <- Ecto.UUID.cast(thread),
         %Thread{} = row <- Repo.get_by(Thread, workspace_id: workspace.id, sync_id: thread),
         {:ok, _} <- SpecFiles.safe_path(row, filename),
         {:ok, bytes} <- File.read(path),
         {:ok, key, epoch, _} <- Transport.key(workspace),
         object =
           Transport.prefix(workspace) <> "docs/#{thread}/#{digest}/#{Id.generate()}.yjs.enc",
         cipher = Crypto.encrypt(bytes, key, workspace.cloud_workspace_id, object, epoch),
         {:ok, _} <- Transport.upload(workspace, object, cipher, epoch),
         {:ok, _} <- Events.announce_document(workspace, row, filename) do
      checkpoint_lock(path, fn ->
        case File.read(path) do
          {:ok, ^bytes} -> File.rename(path, Path.join(directory, digest <> ".yjs"))
          _ -> :ok
        end
      end)
    else
      {:error, :enoent} -> :ok
      :error -> :ok
      nil -> :ok
      error -> error
    end
  end

  defp checkpoint_lock(path, fun), do: :global.trans({{__MODULE__, path}, self()}, fun)

  def relay(file, event, bytes, {key, epoch}) do
    cipher =
      Crypto.encrypt(bytes, key, file.workspace.cloud_workspace_id, file.cloud_topic, epoch)

    FactoryHarnessUi.Sync.Connection.send_frame(file.cloud_topic, event, {:binary, cipher})
  end

  def open_frame(file, <<epoch::unsigned-big-32, _::binary>> = frame, {key, epoch}) do
    Crypto.decrypt(frame, key, file.workspace.cloud_workspace_id, file.cloud_topic, epoch)
  end

  def open_frame(_, _, _), do: {:error, :stale_epoch}

  defp queue_path(file),
    do:
      Path.join([
        workspace_checkpoint_dir(file.workspace),
        file.thread.sync_id,
        "queued",
        file.filename
      ])

  defp checkpoint_path(file) do
    Path.join([
      workspace_checkpoint_dir(file.workspace),
      file.thread.sync_id,
      file.digest <> ".yjs"
    ])
  end

  defp workspace_checkpoint_dir(workspace),
    do: Path.join([SpecFiles.state_dir(), "collaboration", workspace.cloud_workspace_id])

  defp digest_for_thread(thread, digest), do: Crypto.sha256(thread <> ":" <> digest)
end
