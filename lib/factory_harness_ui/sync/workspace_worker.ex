defmodule FactoryHarnessUi.Sync.WorkspaceWorker do
  @moduledoc false
  use GenServer

  import Ecto.Query

  alias FactoryHarnessUi.{Repo, Workspaces}
  alias FactoryHarnessUi.Sync.{Crypto, DocBridge, Events, Id, Outbox, Transport, Upload}

  @batch 50
  @batch_bytes 1024 * 1024

  def start_link(workspace_id),
    do: GenServer.start_link(__MODULE__, workspace_id, name: via(workspace_id))

  def via(id), do: {:via, Registry, {FactoryHarnessUi.Sync.Registry, id}}

  def wake(id) do
    case GenServer.whereis(via(id)) do
      nil -> :ok
      pid -> send(pid, :wake)
    end
  end

  @impl true
  def init(id) do
    send(self(), :wake)
    {:ok, %{id: id, timer: nil, failures: 0}}
  end

  @impl true
  def handle_info(:wake, state) do
    if state.timer, do: Process.cancel_timer(state.timer)

    case Repo.get(Workspaces.Workspace, state.id) do
      %{sync_mode: "linked"} = workspace ->
        result = sync(workspace)
        queued = queued_count(workspace.id)

        {status, failures, delay} =
          case result do
            :ok when queued > 0 ->
              {:syncing, 0, 500}

            :ok ->
              {:synced, 0, 5_000}

            {:error, {:http, 403}} ->
              {:access_denied, 0, 30_000}

            _ ->
              {:offline, state.failures + 1,
               min(30_000, 500 * Integer.pow(2, min(6, state.failures))) + :rand.uniform(250)}
          end

        Workspaces.broadcast(workspace.id, {:shared_sync_status, workspace.id, status, queued})
        {:noreply, %{state | timer: Process.send_after(self(), :wake, delay), failures: failures}}

      _ ->
        {:stop, :normal, state}
    end
  end

  def sync(workspace) do
    with :ok <- catchup(workspace),
         :ok <- flush(workspace),
         :ok <- DocBridge.flush_checkpoints(workspace) do
      :ok
    end
  end

  defp catchup(workspace) do
    suffix = "/catchup?after_seq=#{workspace.last_workspace_seq}"

    with {:ok, %{"segments" => segments, "snapshot" => snapshot, "has_more" => more} = page} <-
           Transport.request(workspace, :get, suffix),
         :ok <- apply_snapshot(workspace, snapshot),
         :ok <- apply_segments(workspace, segments) do
      if more do
        wake(workspace.id)
      else
        maybe_compact(workspace, page)
      end

      :ok
    end
  end

  defp apply_snapshot(_, nil), do: :ok

  defp apply_snapshot(workspace, %{"seq" => seq} = metadata) do
    with {:ok, compressed} <- Transport.download(workspace, metadata),
         {:ok, bytes} <- Crypto.decompress(compressed),
         {:ok, snapshot} <- Jason.decode(bytes) do
      Events.project_snapshot(workspace, snapshot, seq)
    end
  end

  defp maybe_compact(%{cloud_role: "admin"} = workspace, %{
         "current_seq" => current,
         "latest_snapshot_seq" => previous
       })
       when current - previous >= 100 do
    with {:ok, %{seq: ^current} = snapshot} <- Events.snapshot(workspace),
         {:ok, bytes} when byte_size(bytes) <= 16 * 1024 * 1024 <- Jason.encode(snapshot),
         {:ok, key, epoch, _} <- Transport.key(workspace) do
      path = Transport.prefix(workspace) <> "snapshots/#{current}_#{Id.generate()}.snap.z.enc"

      cipher =
        Crypto.encrypt(Crypto.compress(bytes), key, workspace.cloud_workspace_id, path, epoch)

      Transport.upload(workspace, path, cipher, epoch)
    end
  end

  defp maybe_compact(_, _), do: :ok

  defp apply_segments(workspace, segments) do
    Enum.reduce_while(segments, :ok, fn metadata, :ok ->
      result =
        with {:ok, compressed} <- Transport.download(workspace, metadata),
             {:ok, plain} <- Crypto.decompress(compressed),
             {:ok, events} <- decode_events(plain),
             seq when is_integer(seq) <- metadata["seq"] do
          Events.project(workspace, events, metadata, seq)
        end

      if result == :ok, do: {:cont, :ok}, else: {:halt, result}
    end)
  end

  defp decode_events(bytes) do
    bytes
    |> :binary.split("\n", [:global, :trim])
    |> Enum.reduce_while({:ok, []}, fn line, {:ok, events} ->
      case Jason.decode(line) do
        {:ok, %{} = event} -> {:cont, {:ok, [event | events]}}
        _ -> {:halt, {:error, :invalid_segment}}
      end
    end)
    |> case do
      {:ok, [_ | _] = events} -> {:ok, Enum.reverse(events)}
      _ -> {:error, :invalid_segment}
    end
  end

  defp flush(workspace) do
    case Repo.get(Upload, workspace.id) do
      nil ->
        rows =
          Repo.all(
            from o in Outbox,
              where: o.workspace_id == ^workspace.id and o.status == "pending",
              order_by: o.id,
              limit: @batch
          )

        case rows do
          [] -> :ok
          rows -> create_upload(workspace, rows)
        end

      upload ->
        send_upload(workspace, upload)
    end
  end

  defp create_upload(workspace, rows) do
    with {:ok, key, epoch, _} <- Transport.key(workspace),
         {:ok, bytes, through_id} <- encode_batch(rows) do
      path = Transport.prefix(workspace) <> "segments/#{epoch}/#{Id.generate()}.ev.z.enc"

      cipher =
        Crypto.encrypt(Crypto.compress(bytes), key, workspace.cloud_workspace_id, path, epoch)

      upload =
        Repo.insert!(%Upload{
          workspace_id: workspace.id,
          key_epoch: epoch,
          object_key: path,
          ciphertext: cipher,
          through_id: through_id
        })

      send_upload(workspace, upload)
    end
  end

  defp encode_batch(rows) do
    result =
      Enum.reduce_while(rows, {[], 0, nil}, fn row, {lines, size, _} = acc ->
        line = Jason.encode!(row.payload_json) <> "\n"
        total = size + byte_size(line)

        if total <= @batch_bytes or lines == [],
          do: {:cont, {[line | lines], total, row.id}},
          else: {:halt, acc}
      end)

    case result do
      {_, size, _} when size > 4 * @batch_bytes -> {:error, :event_too_large}
      {lines, _, through_id} -> {:ok, IO.iodata_to_binary(Enum.reverse(lines)), through_id}
    end
  end

  defp send_upload(workspace, upload) do
    case Transport.upload(workspace, upload.object_key, upload.ciphertext, upload.key_epoch) do
      {:ok, %{"seq" => seq}} when is_integer(seq) ->
        Repo.transact(fn ->
          Repo.delete_all(
            from o in Outbox,
              where: o.workspace_id == ^workspace.id and o.id <= ^upload.through_id
          )

          Repo.delete!(upload)
          {:ok, :acked}
        end)

        :ok

      {:error, {:http, 409}} = error ->
        case Transport.key(workspace) do
          {:ok, _, epoch, _} when epoch > upload.key_epoch ->
            Repo.delete!(upload)
            wake(workspace.id)
            :ok

          _ ->
            error
        end

      error ->
        error
    end
  end

  defp queued_count(workspace_id),
    do: Repo.aggregate(from(o in Outbox, where: o.workspace_id == ^workspace_id), :count)
end
