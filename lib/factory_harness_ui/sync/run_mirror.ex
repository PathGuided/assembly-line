defmodule FactoryHarnessUi.Sync.RunMirror do
  @moduledoc "Shares a local Builder run's redacted trace and monitors its workspace lease."
  use GenServer, restart: :temporary

  import Ecto.Query

  alias FactoryHarnessUi.{Repo, SpecFiles, Threads, WorkspaceSecrets, Workspaces}
  alias FactoryHarnessUi.Runtime.RunServer
  alias FactoryHarnessUi.Sync.{Connection, Crypto, Id, Outbox, Transport, WorkspaceWorker}

  @chunk_bytes 96 * 1024
  @live_rows 200
  @terminal ~w(finished error cancelled blocked)

  def start_link({workspace, thread, run}),
    do:
      GenServer.start_link(__MODULE__, {workspace, thread, run},
        name: {:via, Registry, {FactoryHarnessUi.Sync.Registry, {:run, run.sync_id}}}
      )

  def claim(thread, run_id, allow_team_control) do
    workspace = Workspaces.get_workspace(thread.workspace_id)

    case workspace do
      %{sync_mode: "linked"} ->
        params = %{
          thread_sync_id: thread.sync_id,
          run_sync_id: run_id,
          allow_team_control: allow_team_control
        }

        with {:ok, _} <- Transport.request(workspace, :post, "/leases", params),
             do: {:ok, workspace}

      _ ->
        {:ok, nil}
    end
  end

  # Trace uploads can block for multiple network round trips. Keep renewal
  # independent and bind it to the owning RunServer, including on reattach.
  def watch_lease(nil, _, _, _), do: nil

  def watch_lease(workspace, thread, run, opts) do
    interval = min(10_000, Keyword.get(opts, :lease_interval_ms, 10_000))
    owner = self()
    {:ok, _} = Registry.register(FactoryHarnessUi.RunRegistry, {:shared_run, run.sync_id}, nil)

    {_, ref} =
      spawn_monitor(fn ->
        renew(Process.monitor(owner), workspace, thread, run, interval)
      end)

    ref
  end

  defp renew(owner, workspace, thread, run, interval) do
    receive do
      {:DOWN, ^owner, :process, _, _} -> :ok
    after
      interval ->
        task = Task.async(fn -> claim(thread, run.sync_id, run.allow_team_control) end)

        case Task.yield(task, 10_000) || Task.shutdown(task, :brutal_kill) do
          {:ok, {:ok, %{cloud_workspace_id: id}}} when id == workspace.cloud_workspace_id ->
            renew(owner, workspace, thread, run, interval)

          _ ->
            :lease_lost
        end
    end
  end

  def launch_fly(workspace, thread, prompt) do
    with true <- workspace.cloud_role in ["admin", "editor"],
         false <- Repo.exists?(from o in Outbox, where: o.workspace_id == ^workspace.id),
         {:ok, spec} <- SpecFiles.read_file(thread, "spec.md", 60_000),
         true <- is_binary(thread.repo_alias),
         {:ok, result} <-
           Transport.request(workspace, :post, "/fly-runs", %{
             thread_sync_id: thread.sync_id,
             run_sync_id: Id.generate(),
             repo_alias: thread.repo_alias,
             prompt: prompt <> "\n\n" <> spec
           }) do
      WorkspaceWorker.wake(workspace.id)
      {:ok, result}
    else
      _ -> {:error, :cloud_run_unavailable}
    end
  end

  def start(nil, _, _), do: :ok

  def start(workspace, thread, run) do
    case DynamicSupervisor.start_child(
           FactoryHarnessUi.Sync.Workers,
           {__MODULE__, {workspace, thread, run}}
         ) do
      {:ok, _} -> :ok
      {:error, {:already_started, _}} -> :ok
      error -> error
    end
  end

  def release(nil, _), do: :ok
  def release(workspace, run), do: Transport.request(workspace, :delete, "/leases/#{run}")

  def topic(workspace, run), do: "sync:run:#{workspace.cloud_workspace_id}:#{run.sync_id}"

  def command(workspace, run, %{"type" => type} = command)
      when type in ["steer", "follow_up", "answer", "abort"] do
    with true <- run.allow_team_control and workspace.cloud_role in ["admin", "editor"],
         {:ok, key, epoch, _} <- Transport.key(workspace) do
      topic = topic(workspace, run)

      bytes =
        Crypto.encrypt(Jason.encode!(command), key, workspace.cloud_workspace_id, topic, epoch)

      Connection.command(topic, "run:command", {:binary, bytes})
    else
      _ -> {:error, :team_control_unavailable}
    end
  end

  def decrypt_frame(workspace, topic, <<epoch::unsigned-big-32, _::binary>> = bytes) do
    with {:ok, key, ^epoch, _} <- Transport.key(workspace, epoch),
         {:ok, plain} <- Crypto.decrypt(bytes, key, workspace.cloud_workspace_id, topic, epoch),
         {:ok, value} <- Jason.decode(plain) do
      {:ok, value}
    end
  end

  def decrypt_frame(_, _, _), do: {:error, :invalid_frame}

  def decrypt_trace(workspace, topic, <<epoch::unsigned-big-32, _::binary>> = bytes, cached) do
    with {:ok, key} <- frame_key(workspace, epoch, cached),
         {:ok, plain} <- Crypto.decrypt(bytes, key, workspace.cloud_workspace_id, topic, epoch),
         {:ok, rows} when is_list(rows) <- Jason.decode(plain) do
      {:ok, rows, {epoch, key}}
    end
  end

  defp frame_key(_, epoch, {epoch, key}), do: {:ok, key}

  defp frame_key(workspace, epoch, _) do
    with {:ok, key, ^epoch, _} <- Transport.key(workspace, epoch), do: {:ok, key}
  end

  def historical(workspace, run) do
    keys = get_in(run.trace_manifest || %{}, ["segments"]) || []

    keys
    |> Enum.chunk_every(200)
    |> Enum.reduce_while({:ok, []}, fn batch, {:ok, all} ->
      with {:ok, objects} <-
             Transport.request(workspace, :post, "/download-urls", %{object_keys: batch}),
           {:ok, rows} <- download_objects(workspace, objects) do
        {:cont, {:ok, take_recent(all ++ rows)}}
      else
        error -> {:halt, error}
      end
    end)
  end

  @impl true
  def init({workspace, thread, run}) do
    topic = topic(workspace, run)
    Connection.follow(topic)

    send(self(), :poll)

    {:ok,
     %{
       workspace: workspace,
       key_pattern: WorkspaceSecrets.redaction_pattern(workspace),
       thread: thread,
       run_id: run.id,
       sync_id: run.sync_id,
       topic: topic,
       last_seq: get_in(run.trace_manifest || %{}, ["last_seq"]) || 0,
       offset: get_in(run.trace_manifest || %{}, ["offset"]) || 0,
       recent: []
     }}
  end

  @impl true
  def handle_info(:poll, state) do
    case Threads.get_run(state.run_id) do
      nil ->
        {:stop, :normal, state}

      run ->
        case read_chunk(run, state) do
          {:ok, []} when run.status in @terminal ->
            # A resumed run still has its old terminal status during startup.
            if shared_owner(state.sync_id) do
              poll_later(state, 800)
            else
              release(state.workspace, state.sync_id)
              {:stop, :normal, state}
            end

          {:ok, []} ->
            poll_later(state, 800)

          {:ok, frames, offset, last_seq} ->
            state =
              case publish_chunk(state, run, frames, offset, last_seq) do
                {:ok, next} -> next
                _ -> state
              end

            poll_later(state, 700)

          _ ->
            poll_later(state, 1_500)
        end
    end
  end

  def handle_info({:shared_topic_frame, _, "trace:request", _}, state) do
    if state.recent != [] do
      publish_live(state, state.recent)
    end

    {:noreply, state}
  end

  def handle_info({:shared_topic_frame, topic, "run:command", {:binary, bytes}}, state) do
    with %{allow_team_control: true} <- Threads.get_run(state.run_id),
         {:ok, %{"type" => type} = command} when type in ["steer", "follow_up", "answer", "abort"] <-
           decrypt_frame(state.workspace, topic, bytes) do
      if owner = shared_owner(state.sync_id) do
        RunServer.send_command(owner, Map.take(command, ~w(type request_id text choice by)))
      end
    end

    {:noreply, state}
  end

  def handle_info({:shared_topic_frame, _, _, _}, state), do: {:noreply, state}

  defp shared_owner(sync_id) do
    case Registry.lookup(FactoryHarnessUi.RunRegistry, {:shared_run, sync_id}) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  defp poll_later(state, delay) do
    Process.send_after(self(), :poll, delay)
    {:noreply, state}
  end

  # Attached harnesses stream events on stdout. Spool only the shareable
  # fields so the trace worker can retry independently of the Builder.
  def record_port_event(run, event) do
    File.write(run.run_dir <> ".shared.jsonl", [Jason.encode!(safe_frame(event)), "\n"], [:append])
  end

  defp read_chunk(%{run_dir: dir}, state) when is_binary(dir) do
    port_trace = dir <> ".shared.jsonl"
    path = if File.regular?(port_trace), do: port_trace, else: Path.join(dir, "events.jsonl")

    case File.open(path, [:read, :binary], fn file ->
           {:ok, _} = :file.position(file, state.offset)
           read_lines(file, state.offset, state.last_seq, [], 0, state.key_pattern)
         end) do
      {:ok, {:ok, [_ | _] = frames, offset, last_seq}} ->
        {:ok, Enum.reverse(frames), offset, last_seq}

      {:ok, _} ->
        {:ok, []}

      {:error, :enoent} ->
        {:ok, []}

      error ->
        error
    end
  end

  defp read_chunk(_, _), do: {:ok, []}

  defp read_lines(_file, offset, last_seq, frames, size, _pattern) when size >= @chunk_bytes,
    do: {:ok, frames, offset, last_seq}

  defp read_lines(file, offset, last_seq, frames, size, pattern) do
    case IO.binread(file, :line) do
      line when is_binary(line) ->
        if String.ends_with?(line, "\n") do
          offset = offset + byte_size(line)

          case Jason.decode(line) do
            {:ok, %{"seq" => seq} = event} when is_integer(seq) and seq > last_seq ->
              rows = [safe_frame(RunServer.redact_decoded_event(event, pattern)) | frames]
              read_lines(file, offset, seq, rows, size + min(byte_size(line), 8192), pattern)

            _ ->
              read_lines(file, offset, last_seq, frames, size, pattern)
          end
        else
          {:ok, frames, offset, last_seq}
        end

      _ ->
        {:ok, frames, offset, last_seq}
    end
  end

  defp safe_frame(event) do
    for {field, value} <-
          Map.take(
            event,
            ~w(type seq status tool name step phase attempt duration_ms reason text summary message)
          ),
        into: %{} do
      {field, safe_value(field, value)}
    end
  end

  defp safe_value(_, value) when is_binary(value) do
    value = String.slice(value, 0, 2_000)

    value =
      Regex.replace(
        ~r{(?:/Users/|/home/|/tmp/|/private/var/|[A-Za-z]:\\)[^\s"'`<>]+},
        value,
        "[local path]"
      )

    Regex.replace(
      ~r{(?i)(?:bearer\s+[a-z0-9._-]+|(?:api[_-]?key|password|secret|token)\s*[:=]\s*\S+)},
      value,
      "[redacted]"
    )
  end

  defp safe_value("message", %{} = value),
    do: Map.take(value, ~w(role)) |> Map.put("text", safe_value("text", value["text"]))

  defp safe_value(_, value) when is_number(value) or is_boolean(value), do: value
  defp safe_value(_, _), do: nil

  defp publish_chunk(state, run, frames, offset, last_seq) do
    with {:ok, key, epoch, _} <- Transport.key(state.workspace) do
      prefix = Transport.prefix(state.workspace)
      path = prefix <> "traces/#{run.sync_id}/#{Id.generate()}.jsonl.z.enc"
      plain = Enum.map_join(frames, "\n", &Jason.encode!/1)

      cipher =
        Crypto.encrypt(
          Crypto.compress(plain),
          key,
          state.workspace.cloud_workspace_id,
          path,
          epoch
        )

      recent = take_recent(state.recent ++ frames)
      broadcast_live(state, frames, key, epoch)

      with {:ok, _} <- Transport.upload(state.workspace, path, cipher, epoch),
           segments = (get_in(run.trace_manifest || %{}, ["segments"]) || []) ++ [path],
           {:ok, _} <-
             Threads.update_run(run, %{
               trace_manifest: %{segments: segments, offset: offset, last_seq: last_seq}
             }) do
        {:ok, %{state | offset: offset, last_seq: last_seq, recent: recent}}
      end
    end
  end

  defp publish_live(state, frames) do
    with {:ok, key, epoch, _} <- Transport.key(state.workspace),
         do: broadcast_live(state, frames, key, epoch)
  end

  defp broadcast_live(state, frames, key, epoch) do
    Enum.each(Enum.chunk_every(frames, 15), fn batch ->
      cipher =
        Crypto.encrypt(
          Jason.encode!(batch),
          key,
          state.workspace.cloud_workspace_id,
          state.topic,
          epoch
        )

      Connection.send_frame(state.topic, "trace:chunk", {:binary, cipher})
    end)
  end

  defp download_objects(workspace, objects) do
    Enum.reduce_while(objects, {:ok, []}, fn object, {:ok, rows} ->
      with {:ok, compressed} <- Transport.download(workspace, object),
           {:ok, bytes} <- Crypto.decompress(compressed) do
        events = bytes |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)
        {:cont, {:ok, take_recent(rows ++ events)}}
      else
        error -> {:halt, error}
      end
    end)
  end

  defp take_recent(rows),
    do: rows |> Enum.uniq_by(& &1["seq"]) |> Enum.sort_by(& &1["seq"]) |> Enum.take(-@live_rows)
end
