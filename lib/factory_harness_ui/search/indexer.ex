defmodule FactoryHarnessUi.Search.Indexer do
  @moduledoc false

  use GenServer

  require Logger

  import Ecto.Query, warn: false

  alias FactoryHarnessUi.{
    ChatAttachments,
    Repo,
    ResearchTopics,
    SpecFiles,
    WorkspaceDocs,
    Workspaces
  }

  alias FactoryHarnessUi.Search
  alias FactoryHarnessUi.Search.{Chunk, Chunker, Embedder}
  alias FactoryHarnessUi.Threads.{Message, Thread}

  @indexed_message_kinds ~w(chat decision result pr error)
  @max_file_bytes 1_048_576
  @max_scan_bytes 16 * @max_file_bytes

  # --- Public API ---

  def start_link(_opts \\ []) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  def request_thread(thread_id) do
    GenServer.cast(__MODULE__, {:request_thread, thread_id})
    :ok
  catch
    :exit, _ -> :ok
  end

  def request_workspace(workspace_id) do
    GenServer.cast(__MODULE__, {:request_workspace, workspace_id})
    :ok
  catch
    :exit, _ -> :ok
  end

  # --- GenServer ---

  @impl true
  def init(:ok) do
    table = Search.status_table()

    if :ets.whereis(table) != :undefined do
      :ets.insert(table, {:indexing, false})
    end

    send(self(), :startup)
    {:ok, %{threads: %{}, workers: %{}}}
  end

  @impl true
  def handle_cast({:request_thread, thread_id}, state) do
    state =
      if Search.auto_index?() do
        state = accept_request(state, thread_id)
        Search.broadcast_status()
        state
      else
        state
      end

    {:noreply, state}
  end

  def handle_cast({:request_workspace, workspace_id}, state) do
    state =
      if Search.auto_index?() do
        ids =
          try do
            Repo.all(
              from t in Thread,
                where: t.workspace_id == ^workspace_id,
                select: t.id
            )
          rescue
            _ -> []
          catch
            _, _ -> []
          end

        state = Enum.reduce(ids, state, fn thread_id, acc -> accept_request(acc, thread_id) end)

        if map_size(state.threads) == 0 do
          set_indexing(false)
        else
          Search.broadcast_status()
        end

        state
      else
        state
      end

    {:noreply, state}
  end

  @impl true
  def handle_info(:startup, state) do
    state =
      if Search.auto_index?() do
        ids =
          try do
            Repo.all(from t in Thread, select: t.id)
          rescue
            _ -> []
          catch
            _, _ -> []
          end

        Enum.reduce(ids, state, fn thread_id, acc -> accept_request(acc, thread_id) end)
      else
        state
      end

    {:noreply, state}
  end

  def handle_info({:window_expired, thread_id, ref}, state) do
    case Map.get(state.threads, thread_id) do
      %{phase: :window, ref: ^ref} = entry ->
        state = put_in(state.threads[thread_id], %{entry | phase: :running, more: false})
        {:noreply, start_pass(state, thread_id)}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info({:pass_finished, ref, thread_id}, state) do
    case find_worker_by_ref(state.workers, ref) do
      {mon, worker} ->
        Process.demonitor(mon, [:flush])
        state = %{state | workers: Map.delete(state.workers, mon)}
        {:noreply, finish_pass(state, thread_id, worker)}

      nil ->
        {:noreply, state}
    end
  end

  def handle_info({:DOWN, mon, :process, _pid, _reason}, state) do
    case Map.get(state.workers, mon) do
      nil ->
        {:noreply, state}

      %{thread_id: thread_id} = worker ->
        Logger.warning("search indexer pass failed thread_id=#{thread_id} error=worker_down")

        state = %{state | workers: Map.delete(state.workers, mon)}
        {:noreply, finish_pass(state, thread_id, worker)}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  # --- Request batching ---

  defp accept_request(state, thread_id) when is_integer(thread_id) or is_binary(thread_id) do
    case Map.get(state.threads, thread_id) do
      nil ->
        ref = make_ref()
        window_ms = Search.window_ms()

        Process.send_after(self(), {:window_expired, thread_id, ref}, window_ms)

        state =
          put_in(state.threads[thread_id], %{phase: :window, ref: ref, more: false})

        set_indexing(true)
        state

      %{phase: :window} ->
        state

      %{phase: :running} = entry ->
        put_in(state.threads[thread_id], %{entry | more: true})
    end
  end

  defp accept_request(state, _invalid), do: state

  defp start_pass(state, thread_id) do
    ref = make_ref()
    parent = self()
    thread_id_for_log = thread_id

    {pid, mon} =
      spawn_monitor(fn ->
        try do
          run_pass(thread_id)
        rescue
          error ->
            Logger.warning(
              "search indexer pass failed thread_id=#{thread_id_for_log} error=#{inspect(error.__struct__)}"
            )
        catch
          kind, _reason ->
            Logger.warning(
              "search indexer pass failed thread_id=#{thread_id_for_log} error=#{kind}"
            )
        end

        send(parent, {:pass_finished, ref, thread_id_for_log})
      end)

    worker = %{pid: pid, mon: mon, ref: ref, thread_id: thread_id}
    %{state | workers: Map.put(state.workers, mon, worker)}
  end

  defp finish_pass(state, thread_id, _worker) do
    case Map.get(state.threads, thread_id) do
      %{phase: :running, more: true} = entry ->
        state = put_in(state.threads[thread_id], %{entry | more: false})
        start_pass(state, thread_id)

      _ ->
        state = %{state | threads: Map.delete(state.threads, thread_id)}

        if map_size(state.threads) == 0 do
          set_indexing(false)
        end

        state
    end
  end

  defp find_worker_by_ref(workers, ref) do
    Enum.find(workers, fn {_mon, worker} -> worker.ref == ref end)
  end

  defp set_indexing(flag) when is_boolean(flag) do
    table = Search.status_table()

    if :ets.whereis(table) != :undefined do
      current =
        case :ets.lookup(table, :indexing) do
          [{:indexing, value}] -> value
          _ -> false
        end

      if current != flag do
        :ets.insert(table, {:indexing, flag})
        Search.broadcast_status()
      end
    end

    :ok
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  # --- Pass (runs in a disposable worker process) ---

  @doc false
  def run_pass(thread_id) do
    thread =
      try do
        Repo.get(Thread, thread_id)
      rescue
        _ -> :error
      catch
        _, _ -> :error
      end

    case thread do
      %Thread{} = thread ->
        guarded(thread_id, "thread", fn -> process_thread_source(thread) end)
        guarded(thread_id, "message", fn -> process_messages(thread) end)
        guarded(thread_id, "file", fn -> process_files(thread) end)

      :error ->
        :ok

      nil ->
        guarded(thread_id, "thread", fn -> remove_all_thread_chunks(thread_id) end)
    end

    :ok
  end

  defp guarded(thread_id, source_type, fun) do
    fun.()
    :ok
  rescue
    error ->
      Logger.warning(
        "search indexer source failed thread_id=#{thread_id} source_type=#{source_type} error=#{inspect(error.__struct__)}"
      )

      :ok
  catch
    kind, _reason ->
      Logger.warning(
        "search indexer source failed thread_id=#{thread_id} source_type=#{source_type} error=#{kind}"
      )

      :ok
  end

  defp process_thread_source(%Thread{} = thread) do
    text = [thread.title || "", thread.slug || ""] |> Enum.join("\n")
    hash = hash(text)
    chunks = Chunker.chunk(text)

    if unchanged?(thread.id, "thread", "", hash) do
      :ok
    else
      result =
        if chunks == [] do
          remove_source(thread.id, "thread", "")
        else
          replace_chunks(thread.id, "thread", "", chunks, hash, nil)
        end

      notify_chunks_changed(result)
    end
  end

  defp process_messages(%Thread{} = thread) do
    messages =
      Repo.all(
        from m in Message,
          where: m.thread_id == ^thread.id,
          order_by: [asc: m.inserted_at, asc: m.id]
      )

    summaries =
      Repo.all(
        from a in ChatAttachments,
          where:
            a.thread_id == ^thread.id and not is_nil(a.message_id) and
              not is_nil(a.vision_summary),
          order_by: a.id,
          select: {a.message_id, a.vision_summary}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    eligible =
      for message <- messages,
          is_nil(message.deleted_at) and message.kind in @indexed_message_kinds,
          parts = [message.body | Map.get(summaries, message.id, [])],
          body = parts |> Enum.filter(&eligible_body?/1) |> Enum.join("\n\n"),
          body != "",
          do: {message.id, body}

    existing_keys =
      Repo.all(
        from c in Chunk,
          where: c.thread_id == ^thread.id and c.source_type == "message",
          select: c.source_key,
          distinct: true
      )

    eligible_keys = MapSet.new(eligible, fn {id, _} -> to_string(id) end)

    stale_keys = Enum.reject(existing_keys, fn key -> MapSet.member?(eligible_keys, key) end)

    Enum.each(stale_keys, fn key ->
      guarded(thread.id, "message", fn ->
        remove_source(thread.id, "message", key) |> notify_chunks_changed()
      end)
    end)

    Enum.each(eligible, fn {id, body} ->
      guarded(thread.id, "message", fn -> process_message(thread.id, id, body) end)
    end)
  end

  defp process_message(thread_id, id, body) do
    key = to_string(id)
    hash = hash(body)
    chunks = Chunker.chunk(body)

    if unchanged?(thread_id, "message", key, hash) do
      :ok
    else
      result =
        if chunks == [] do
          remove_source(thread_id, "message", key)
        else
          replace_chunks(thread_id, "message", key, chunks, hash, nil)
        end

      notify_chunks_changed(result)
    end
  end

  defp process_files(%Thread{} = thread) do
    listing =
      try do
        SpecFiles.list_files(thread)
      rescue
        _ -> []
      catch
        _, _ -> []
      end

    listed_names = MapSet.new(listing, fn entry -> entry.name end)
    workspace_entries = workspace_doc_entries(thread)
    all_keys = MapSet.union(listed_names, MapSet.new(workspace_entries, & &1.key))

    existing_keys =
      Repo.all(
        from c in Chunk,
          where: c.thread_id == ^thread.id and c.source_type == "file",
          select: c.source_key,
          distinct: true
      )

    stale_keys = Enum.reject(existing_keys, fn key -> MapSet.member?(all_keys, key) end)

    Enum.each(stale_keys, fn key ->
      guarded(thread.id, "file", fn ->
        remove_source(thread.id, "file", key) |> notify_chunks_changed()
      end)
    end)

    Enum.each(listing, fn entry ->
      guarded(thread.id, "file", fn -> process_file(thread, entry) end)
    end)

    Enum.each(workspace_entries, fn entry ->
      guarded(thread.id, "file", fn -> process_workspace_doc(thread, entry) end)
    end)
  end

  defp workspace_doc_entries(%Thread{thread_type: "general", workspace_id: ws_id}) do
    case Workspaces.get_workspace(ws_id) do
      nil ->
        []

      ws ->
        root_docs =
          [
            {"workspace:initiatives.md", WorkspaceDocs.initiatives_path(ws)},
            {"workspace:todo.md", WorkspaceDocs.todo_path(ws)}
          ]
          |> Enum.flat_map(fn {key, path} ->
            case File.stat(path, time: :posix) do
              {:ok, %File.Stat{type: :regular, size: size, mtime: mtime}}
              when size > 0 and size <= @max_scan_bytes ->
                updated_at =
                  case DateTime.from_unix(mtime) do
                    {:ok, dt} -> dt
                    _ -> nil
                  end

                [%{key: key, path: path, updated_at: updated_at}]

              _ ->
                []
            end
          end)

        research_docs =
          ResearchTopics.indexable_entries(ws)
          |> Enum.filter(fn entry ->
            case File.stat(entry.path) do
              {:ok, %File.Stat{type: :regular, size: size}} ->
                size > 0 and size <= @max_scan_bytes

              _ ->
                false
            end
          end)

        root_docs ++ research_docs
    end
  end

  defp workspace_doc_entries(_), do: []

  defp process_workspace_doc(%Thread{} = thread, %{key: key, path: path, updated_at: updated_at}) do
    case File.read(path) do
      {:ok, content} ->
        if eligible_file_content?(content) do
          text = content |> workspace_search_text(key) |> indexed_prefix()
          hash = hash(text)

          unless unchanged?(thread.id, "file", key, hash) do
            result =
              case Chunker.chunk(text) do
                [] -> remove_source(thread.id, "file", key)
                chunks -> replace_chunks(thread.id, "file", key, chunks, hash, updated_at)
              end

            notify_chunks_changed(result)
          end
        else
          notify_chunks_changed(remove_source(thread.id, "file", key))
        end

      _ ->
        notify_chunks_changed(remove_source(thread.id, "file", key))
    end
  end

  # Only the search index needs the plain text. Keep the snapshot inert on
  # disk and in Markdown previews, and leave ordinary uploads untouched.
  defp workspace_search_text("# Source snapshot" <> _ = content, "research:" <> key) do
    if Regex.match?(~r/:sources\/source-[0-9a-f]{64}\.md\z/, key) do
      Regex.replace(~r/&#([0-9]{1,7});/, content, fn entity, digits ->
        case String.to_integer(digits) do
          cp when cp in 1..0x10FFFF and cp not in 0xD800..0xDFFF -> <<cp::utf8>>
          _ -> entity
        end
      end)
    else
      content
    end
  end

  defp workspace_search_text(content, _key), do: content

  defp process_file(%Thread{} = thread, %{name: name} = entry) do
    with :ok <- FactoryHarnessUi.WorkspaceFiles.Paths.allowed?(name),
         true <- entry.size <= @max_scan_bytes,
         {:ok, content} <- SpecFiles.read_file(thread, name, @max_scan_bytes),
         true <- eligible_file_content?(content) do
      text = indexed_prefix(content)
      hash = hash(text)

      unless unchanged?(thread.id, "file", name, hash) do
        result =
          case Chunker.chunk(text) do
            [] -> remove_source(thread.id, "file", name)
            chunks -> replace_chunks(thread.id, "file", name, chunks, hash, entry.updated_at)
          end

        notify_chunks_changed(result)
      end
    else
      {:error, reason} when reason not in [:enoent, :invalid_filename, :forbidden, :too_large] ->
        Logger.warning(
          "search indexer file read failed thread_id=#{thread.id} error=#{inspect(reason)}"
        )

      _ ->
        notify_chunks_changed(remove_source(thread.id, "file", name))
    end
  end

  defp indexed_prefix(content) when byte_size(content) <= @max_file_bytes, do: content

  defp indexed_prefix(content) do
    case :unicode.characters_to_binary(binary_part(content, 0, @max_file_bytes)) do
      {:incomplete, prefix, _} -> prefix
      prefix when is_binary(prefix) -> prefix
    end
  end

  defp eligible_body?(body) when is_binary(body) do
    String.valid?(body) and String.trim(body) != ""
  end

  defp eligible_body?(_), do: false

  defp eligible_file_content?(content) when is_binary(content) do
    String.valid?(content) and
      not String.contains?(content, <<0>>) and String.trim(content) != ""
  end

  defp eligible_file_content?(_), do: false

  # --- Storage operations (one transaction per source, immediate) ---

  defp unchanged?(thread_id, source_type, source_key, hash) do
    hashes =
      Repo.all(
        from c in Chunk,
          where:
            c.thread_id == ^thread_id and c.source_type == ^source_type and
              c.source_key == ^source_key,
          select: c.source_hash
      )

    hashes != [] and Enum.all?(hashes, fn existing -> existing == hash end)
  end

  defp source_has_chunks?(thread_id, source_type, source_key) do
    Repo.exists?(
      from c in Chunk,
        where:
          c.thread_id == ^thread_id and c.source_type == ^source_type and
            c.source_key == ^source_key
    )
  end

  defp replace_chunks(thread_id, source_type, source_key, chunks, hash, source_updated_at) do
    result =
      Repo.transact(
        fn ->
          if Repo.get(Thread, thread_id) do
            Repo.delete_all(
              from c in Chunk,
                where:
                  c.thread_id == ^thread_id and c.source_type == ^source_type and
                    c.source_key == ^source_key
            )

            chunks
            |> Enum.with_index()
            |> Enum.each(fn {content, position} ->
              Repo.insert!(%Chunk{
                thread_id: thread_id,
                source_type: source_type,
                source_key: source_key,
                position: position,
                content: content,
                source_hash: hash,
                source_updated_at: source_updated_at,
                embedding: nil,
                embedding_model: nil
              })
            end)

            {:ok, :stored}
          else
            delete_all_thread_chunks(thread_id)
            {:ok, :thread_missing}
          end
        end,
        mode: :immediate
      )

    result
  end

  defp remove_source(thread_id, source_type, source_key) do
    if source_has_chunks?(thread_id, source_type, source_key) do
      Repo.transact(
        fn ->
          Repo.delete_all(
            from c in Chunk,
              where:
                c.thread_id == ^thread_id and c.source_type == ^source_type and
                  c.source_key == ^source_key
          )

          {:ok, :removed}
        end,
        mode: :immediate
      )
    else
      {:ok, :unchanged}
    end
  end

  defp remove_all_thread_chunks(thread_id) do
    if Repo.exists?(from c in Chunk, where: c.thread_id == ^thread_id) do
      Repo.transact(
        fn ->
          delete_all_thread_chunks(thread_id)
          {:ok, :removed}
        end,
        mode: :immediate
      )
    else
      {:ok, :unchanged}
    end
  end

  defp delete_all_thread_chunks(thread_id) do
    Repo.delete_all(from c in Chunk, where: c.thread_id == ^thread_id)
  end

  defp notify_chunks_changed(result) do
    case result do
      {:ok, status} when status in [:stored, :removed, :thread_missing] ->
        Search.broadcast_status()

        if Search.status().model == :ready do
          Embedder.request_backfill()
        end

      _ ->
        :ok
    end

    result
  rescue
    _ -> result
  catch
    _, _ -> result
  end

  defp hash(text) do
    :crypto.hash(:sha256, text) |> Base.encode16(case: :lower)
  end
end
