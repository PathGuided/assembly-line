defmodule FactoryHarnessUi.Search.Embedder do
  @moduledoc false

  use GenServer

  require Logger

  alias FactoryHarnessUi.{Repo, RuntimeConfig, Search}
  alias FactoryHarnessUi.Search.Chunk

  import Ecto.Query, warn: false

  @query_prefix "Represent this sentence for searching relevant passages: "
  @model_name "BAAI/bge-small-en-v1.5"
  @model_revision "5c38ec7c405ec4b44b94cc5a9bb96e735b38267a"
  @default_model_id @model_name <> "@" <> @model_revision
  @embedding_bytes 1_536
  @embedding_dimensions 384
  @batch_size 8
  @sequence_length 512
  @max_inputs 32
  @long_batch_size 3
  @short_length 256
  @query_timeout_ms 2_000

  # --- Public API ---

  def start_link(_opts \\ []) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  def download_model do
    table = Search.status_table()

    if :ets.whereis(table) == :undefined do
      GenServer.cast(__MODULE__, :download_model)
      :ok
    else
      model = lookup_table(table, :model, :not_downloaded)

      if model in [:not_downloaded, :failed] and claim_download(table) do
        GenServer.cast(__MODULE__, :download_model)
      end

      :ok
    end
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  def request_backfill do
    GenServer.cast(__MODULE__, :backfill)
    :ok
  catch
    :exit, _ -> :ok
  end

  def embed_query(text) when is_binary(text) do
    case GenServer.call(
           __MODULE__,
           {:embed, :query, [@query_prefix <> text]},
           @query_timeout_ms + 3_000
         ) do
      {:ok, [vector]} -> {:ok, vector}
      {:error, _} = error -> error
    end
  catch
    :exit, _ -> {:error, :not_running}
  end

  def embed_query(_), do: {:error, :invalid_text}

  @doc "Embed unprefixed passages in input order, yielding to interactive queries between batches."
  def embed_documents(texts, opts \\ []) do
    if valid_inputs?(texts) do
      timeout = Keyword.get(opts, :timeout, 30_000)

      # Submit one batch at a time so a disconnected caller can't leave a whole
      # repository queued, and query requests can always jump the queue.
      texts
      |> document_batches()
      |> Enum.reduce_while({:ok, []}, fn {kind, batch}, {:ok, acc} ->
        {inputs, indices} = Enum.unzip(batch)

        case GenServer.call(__MODULE__, {:embed, kind, inputs}, timeout) do
          {:ok, vectors} -> {:cont, {:ok, Enum.zip(indices, vectors) ++ acc}}
          {:error, _} = error -> {:halt, error}
        end
      end)
      |> case do
        {:ok, pairs} -> {:ok, pairs |> Enum.sort() |> Enum.map(&elem(&1, 1))}
        error -> error
      end
    else
      {:error, :invalid_inputs}
    end
  catch
    :exit, {:timeout, _} -> {:error, :timeout}
    :exit, _ -> {:error, :not_running}
  end

  defp valid_inputs?(texts) when is_list(texts) and length(texts) in 1..@max_inputs do
    Enum.all?(texts, &(is_binary(&1) and byte_size(&1) in 1..65_536 and String.valid?(&1))) and
      Enum.sum(Enum.map(texts, &byte_size/1)) <= 1_048_576
  end

  defp valid_inputs?(_), do: false

  @doc "Cumulative submitted document lengths before truncation and time spent embedding documents."
  def document_stats do
    for key <- [:up_to_128, :up_to_256, :up_to_512, :over_512, :embedding_ms], into: %{} do
      {key, lookup_table(Search.status_table(), {:documents, key}, 0)}
    end
  end

  defp count(key, amount) do
    key = {:documents, key}
    :ets.update_counter(Search.status_table(), key, amount, {key, 0})
  end

  defp document_batches(texts) do
    indexed = Enum.with_index(texts)

    case lookup_table(Search.status_table(), :document_tokenizer, nil) do
      nil ->
        Enum.map(Enum.chunk_every(indexed, @batch_size), &{:documents, &1})

      tokenizer ->
        # Measure before truncation. Avoid padding short passages to 512 tokens.
        %{"length" => lengths} = Bumblebee.apply_tokenizer(tokenizer, texts)
        lengths = Nx.to_flat_list(lengths)
        Enum.each(Enum.frequencies_by(lengths, &bucket/1), fn {key, n} -> count(key, n) end)

        lengths |> Enum.zip(indexed) |> Enum.sort(:desc) |> pack_batches()
    end
  end

  defp pack_batches([]), do: []

  defp pack_batches([{longest, _} | _] = entries) do
    {kind, size} =
      if longest <= @short_length,
        do: {:short_documents, @batch_size},
        else: {:documents, @long_batch_size}

    {batch, rest} = Enum.split(entries, size)
    [{kind, Enum.map(batch, &elem(&1, 1))} | pack_batches(rest)]
  end

  defp bucket(length) when length <= 128, do: :up_to_128
  defp bucket(length) when length <= @short_length, do: :up_to_256
  defp bucket(length) when length <= @sequence_length, do: :up_to_512
  defp bucket(_), do: :over_512

  @doc "The model identifier stored in `search_chunks.embedding_model`."
  def model_id do
    case Search.config(:model_id, nil) do
      id when is_binary(id) and id != "" ->
        id

      _ ->
        case backend() do
          {:module, mod, opts} ->
            custom_model_id(mod, opts) || @default_model_id

          {:map, map} ->
            map_model_id(map) || @default_model_id

          _ ->
            @default_model_id
        end
    end
  rescue
    _ -> @default_model_id
  catch
    _, _ -> @default_model_id
  end

  def model_state, do: lookup_table(Search.status_table(), :model, :stopped)
  def model_name, do: @model_name
  def model_revision, do: @model_revision
  def query_prefix, do: @query_prefix
  def embedding_bytes, do: @embedding_bytes
  def embedding_dimensions, do: @embedding_dimensions

  @doc "Cache directory under `<state_dir>/models`, created 0700."
  def cache_dir do
    state_dir =
      Application.get_env(:factory_harness_ui, :state_dir) ||
        RuntimeConfig.default_state_dir()

    RuntimeConfig.ensure_state_dir!(Path.join(Path.expand(state_dir), "models"))
  end

  def marker_path do
    Path.join(cache_dir(), ".bge-small-en-v1.5-#{@model_revision}.complete")
  end

  def cache_complete? do
    File.regular?(marker_path())
  rescue
    _ -> false
  end

  # --- GenServer callbacks ---

  @impl true
  def init(:ok) do
    table = Search.status_table()
    attempted = :persistent_term.get({__MODULE__, :auto_load_attempted}, false)
    initial = if attempted, do: :failed, else: :not_downloaded

    if :ets.whereis(table) != :undefined do
      :ets.delete(table, :document_tokenizer)
      :ets.insert(table, {:model, initial})
      :ets.insert(table, {:download_claimed, false})
    end

    state = %{
      model_state: initial,
      serving: nil,
      model_info: nil,
      tokenizer: nil,
      backend_state: nil,
      worker: nil,
      query_queue: [],
      doc_queue: [],
      backfill_active: false,
      failed_chunks: MapSet.new()
    }

    continue = if attempted, do: :announce_failed, else: :boot
    {:ok, state, {:continue, continue}}
  end

  @impl true
  def handle_continue(:announce_failed, state) do
    Search.broadcast_status()
    {:noreply, state}
  end

  def handle_continue(:boot, state) do
    backend = backend()

    cond do
      not Search.auto_index?() ->
        {:noreply, state}

      match?({:module, _, _}, backend) or match?({:map, _}, backend) ->
        if custom_cache_available?(backend) do
          :persistent_term.put({__MODULE__, :auto_load_attempted}, true)
          state = set_model_state(state, :loading)

          case do_load(state, backend) do
            {:ok, state} ->
              {:noreply, finish_ready(state)}

            {:error, _kind} ->
              {:noreply, set_model_state(state, :failed)}
          end
        else
          {:noreply, state}
        end

      true ->
        if cache_complete?() do
          :persistent_term.put({__MODULE__, :auto_load_attempted}, true)
          state = set_model_state(state, :loading)

          case do_load(state, backend) do
            {:ok, state} ->
              {:noreply, finish_ready(state)}

            {:error, :missing_cache} ->
              {:noreply, set_model_state(state, :not_downloaded)}

            {:error, _kind} ->
              {:noreply, set_model_state(state, :failed)}
          end
        else
          {:noreply, state}
        end
    end
  end

  @impl true
  def handle_cast(:download_model, state) do
    try do
      cond do
        state.model_state not in [:not_downloaded, :failed] ->
          {:noreply, state}

        true ->
          :persistent_term.put({__MODULE__, :auto_load_attempted}, true)
          state = set_model_state(state, :downloading)
          backend = backend()

          case do_download(state, backend) do
            {:ok, state} ->
              state = set_model_state(state, :loading)

              case do_load(state, backend) do
                {:ok, state} ->
                  {:noreply, finish_ready(state)}

                {:error, _kind} ->
                  {:noreply, set_model_state(state, :failed)}
              end

            {:error, _kind} ->
              {:noreply, set_model_state(state, :failed)}
          end
      end
    after
      set_download_claimed(false)
    end
  end

  def handle_cast(:backfill, state) do
    state = if state.model_state == :ready, do: %{state | backfill_active: true}, else: state
    if state.model_state == :ready, do: send(self(), :continue_backfill)
    {:noreply, state}
  end

  @impl true
  def handle_call({:embed, _kind, _texts}, _from, %{model_state: model_state} = state)
      when model_state != :ready do
    {:reply, {:error, :not_ready}, state}
  end

  def handle_call({:embed, kind, texts}, from, state) do
    caller = elem(from, 0)

    if Process.alive?(caller) do
      request = %{kind: kind, texts: texts, from: from, caller: caller}
      queue = if kind == :query, do: :query_queue, else: :doc_queue
      state = Map.update!(state, queue, &(&1 ++ [request]))
      {:noreply, start_next_job(state)}
    else
      {:reply, {:error, :not_running}, state}
    end
  end

  @impl true
  def handle_info(:continue_backfill, state) do
    state =
      cond do
        state.worker != nil ->
          state

        state.model_state != :ready ->
          state

        state.query_queue != [] or state.doc_queue != [] ->
          start_next_job(state)

        state.backfill_active ->
          start_doc_job(state)

        true ->
          state
      end

    {:noreply, state}
  end

  def handle_info({:embed_worker_result, ref, result}, state) do
    case state.worker do
      %{ref: ^ref} = worker ->
        cleanup_worker(worker)
        state = %{state | worker: nil}
        state = handle_worker_result(worker, result, state)
        {:noreply, state}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info({:DOWN, mon, :process, _pid, _reason}, state) do
    case state.worker do
      %{mon: ^mon} = worker ->
        state = %{state | worker: nil}
        state = handle_worker_result(worker, {:error, {:exit, :worker_down}}, state)
        {:noreply, state}

      %{caller_mon: ^mon} = worker ->
        Process.demonitor(worker.mon, [:flush])
        Process.exit(worker.pid, :kill)
        state = %{state | worker: nil}
        send(self(), :continue_backfill)
        {:noreply, state}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  # --- Loading / downloading ---

  defp set_model_state(state, new_state) do
    table = Search.status_table()

    if :ets.whereis(table) != :undefined do
      :ets.insert(table, {:model, new_state})
    end

    Search.broadcast_status()
    %{state | model_state: new_state}
  end

  defp finish_ready(state) do
    state = %{state | failed_chunks: MapSet.new(), backfill_active: true}
    state = set_model_state(state, :ready)
    send(self(), :continue_backfill)
    state
  end

  defp do_download(state, {:module, _mod, _opts}), do: do_custom_download(state, backend())
  defp do_download(state, {:map, _map}), do: do_custom_download(state, backend())
  defp do_download(state, {:fun, _fun}), do: {:ok, state}

  defp do_download(state, _backend) do
    # The marker only controls offline startup. An explicit retry must let
    # Bumblebee replace files that disappeared after the last download.
    case load_bumblebee(offline: false) do
      {:ok, model_info, tokenizer} ->
        _ = continue_bumblebee_download()
        {:ok, %{state | model_info: model_info, tokenizer: tokenizer}}

      {:error, kind} ->
        {:error, kind}
    end
  end

  defp do_load(state, {:module, _mod, _opts}), do: do_custom_load(state, backend())
  defp do_load(state, {:map, _map}), do: do_custom_load(state, backend())
  defp do_load(state, {:fun, _fun}), do: {:ok, state}

  defp do_load(state, _backend) do
    {model_info, tokenizer} =
      case {state.model_info, state.tokenizer} do
        {nil, _} ->
          case load_bumblebee(offline: true) do
            {:ok, mi, tok} -> {mi, tok}
            {:error, kind} -> throw({:load_failed, kind})
          end

        {_, nil} ->
          case load_bumblebee(offline: true) do
            {:ok, mi, tok} -> {mi, tok}
            {:error, kind} -> throw({:load_failed, kind})
          end

        pair ->
          pair
      end

    serving =
      try do
        build_and_warm_serving(model_info, tokenizer)
      catch
        kind, _reason -> throw({:load_failed, classify_catch(kind)})
      end

    {:ok, %{state | model_info: model_info, tokenizer: tokenizer, serving: serving}}
  catch
    {:load_failed, kind} -> {:error, kind}
  end

  defp load_bumblebee(opts) do
    cache_dir = cache_dir()
    revision = @model_revision

    repository =
      {:hf, @model_name,
       revision: revision, cache_dir: cache_dir, offline: Keyword.fetch!(opts, :offline)}

    try do
      with {:ok, model_info} <-
             Bumblebee.load_model(repository, log_params_diff: false),
           {:ok, tokenizer} <- Bumblebee.load_tokenizer(repository) do
        {:ok, model_info, tokenizer}
      else
        {:error, message} when is_binary(message) ->
          if String.contains?(message, "could not find file in local cache") do
            {:error, :missing_cache}
          else
            {:error, :model_load_failed}
          end

        {:error, _other} ->
          {:error, :model_load_failed}
      end
    rescue
      _error -> {:error, :model_load_failed}
    catch
      kind, _reason -> {:error, classify_catch(kind)}
    end
  end

  defp continue_bumblebee_download do
    try do
      RuntimeConfig.atomic_write_private!(marker_path(), "complete\n")
      :ok
    rescue
      _ -> :error
    end
  end

  defp build_and_warm_serving(model_info, tokenizer) do
    if Phoenix.Endpoint.server?(:factory_harness_ui, FactoryHarnessUiWeb.Endpoint) do
      # EXLA computes every padded row. Compile lightweight query and document
      # shapes over the same parameters; a single query mustn't cost 8 x 512.
      query = serving(model_info, tokenizer, 1, [64, @sequence_length])
      short = serving(model_info, tokenizer, @batch_size, [128, @short_length])
      docs = serving(model_info, tokenizer, @long_batch_size, @sequence_length)
      counter = Bumblebee.configure(tokenizer, length: nil, return_length: true)
      :ets.insert(Search.status_table(), {:document_tokenizer, counter})

      %{
        query: query,
        short_documents: short,
        documents: docs,
        docs: docs,
        batch_size: @long_batch_size
      }
    else
      default = serving(model_info, tokenizer, @batch_size, @sequence_length)
      %{query: default, documents: default, docs: default, batch_size: @batch_size}
    end
  end

  defp serving(model_info, tokenizer, batch_size, sequence_length) do
    serving =
      Bumblebee.Text.text_embedding(model_info, tokenizer,
        output_attribute: :hidden_state,
        output_pool: :cls_token_pooling,
        embedding_processor: :l2_norm,
        compile: [batch_size: batch_size, sequence_length: sequence_length],
        defn_options: [compiler: EXLA]
      )

    _ = Nx.Serving.run(serving, [@query_prefix <> "warmup"])
    serving
  end

  defp do_custom_download(state, backend) do
    result = custom_download_result(backend)

    case result do
      :ok -> {:ok, state}
      {:ok, value} -> {:ok, %{state | backend_state: value}}
      {:error, _kind} -> {:error, :download_failed}
    end
  end

  defp do_custom_load(state, backend) do
    result = custom_load_result(backend, state.backend_state)

    case result do
      :ok -> {:ok, state}
      {:ok, value} -> {:ok, %{state | backend_state: value}}
      {:error, _kind} -> {:error, :load_failed}
    end
  end

  # --- Job scheduling ---

  defp start_next_job(state) do
    cond do
      state.worker != nil ->
        state

      state.model_state != :ready ->
        state

      state.query_queue != [] ->
        start_request(state, :query_queue)

      state.doc_queue != [] ->
        start_request(state, :doc_queue)

      true ->
        state
    end
  end

  defp start_request(state, queue) do
    [request | rest] = Map.fetch!(state, queue)
    state = Map.put(state, queue, rest)
    %{kind: kind, texts: texts, from: from, caller: caller} = request

    if Process.alive?(caller) do
      ref = make_ref()
      parent = self()
      backend = backend()
      serving = state.serving[kind]

      {pid, mon} =
        spawn_monitor(fn ->
          result =
            if kind == :query do
              safe_compute(backend, serving, :query, texts)
            else
              {us, result} =
                :timer.tc(fn ->
                  safe_compute(backend, serving, :docs, texts, strict: true)
                end)

              count(:embedding_ms, round(us / 1000))
              result
            end

          send(parent, {:embed_worker_result, ref, result})
        end)

      caller_mon = Process.monitor(caller)

      worker = %{
        kind: :request,
        ref: ref,
        pid: pid,
        mon: mon,
        from: from,
        caller: caller,
        caller_mon: caller_mon
      }

      %{state | worker: worker}
    else
      start_next_job(state)
    end
  end

  defp start_doc_job(state) do
    model_id = model_id()
    batch_size = state.serving[:batch_size] || @batch_size

    failed_ids =
      state.failed_chunks
      |> MapSet.to_list()

    query =
      from c in Chunk,
        where:
          is_nil(c.embedding) or is_nil(c.embedding_model) or
            c.embedding_model != ^model_id,
        order_by: [asc: c.id],
        limit: ^batch_size,
        select: %{id: c.id, content: c.content, source_hash: c.source_hash}

    query =
      if failed_ids == [] do
        query
      else
        where(query, [c], c.id not in ^failed_ids)
      end

    chunks =
      try do
        Repo.all(query)
      rescue
        _ -> []
      catch
        _, _ -> []
      end

    if chunks == [] do
      %{state | backfill_active: false}
    else
      ref = make_ref()
      parent = self()
      backend = backend()
      serving = state.serving[:docs]
      texts = Enum.map(chunks, & &1.content)

      {pid, mon} =
        spawn_monitor(fn ->
          result = safe_compute(backend, serving, :docs, texts)
          send(parent, {:embed_worker_result, ref, result})
        end)

      worker = %{
        kind: :docs,
        ref: ref,
        pid: pid,
        mon: mon,
        chunks: chunks
      }

      %{state | worker: worker}
    end
  end

  defp cleanup_worker(%{mon: mon} = worker) do
    Process.demonitor(mon, [:flush])

    if is_reference(worker[:caller_mon]) do
      Process.demonitor(worker[:caller_mon], [:flush])
    end

    :ok
  end

  defp handle_worker_result(%{kind: :request, from: from}, result, state) do
    GenServer.reply(from, result)
    send(self(), :continue_backfill)
    start_next_job(state)
  end

  defp handle_worker_result(%{kind: :docs, chunks: chunks}, result, state) do
    state =
      case result do
        {:ok, vectors} when is_list(vectors) and length(vectors) == length(chunks) ->
          save_vectors(chunks, vectors)
          Search.broadcast_status()
          state

        {:ok, _wrong} ->
          Logger.warning("search embed_documents returned unexpected vector count")
          mark_failed_chunks(state, chunks)

        {:error, kind} ->
          Logger.warning("search embed_documents failed error=#{error_label(kind)}")
          mark_failed_chunks(state, chunks)
      end

    send(self(), :continue_backfill)
    state
  end

  defp save_vectors(chunks, vectors) do
    model_id = model_id()

    Enum.zip(chunks, vectors)
    |> Enum.each(fn {chunk, vector} ->
      binary = encode_embedding(vector)

      try do
        Repo.update_all(
          from(c in Chunk,
            where:
              c.id == ^chunk.id and c.source_hash == ^chunk.source_hash and
                c.content == ^chunk.content
          ),
          set: [embedding: binary, embedding_model: model_id]
        )
      rescue
        _ -> :ok
      catch
        _, _ -> :ok
      end
    end)
  end

  defp mark_failed_chunks(state, chunks) do
    failed =
      Enum.reduce(chunks, state.failed_chunks, fn chunk, acc ->
        MapSet.put(acc, chunk.id)
      end)

    %{state | failed_chunks: failed}
  end

  defp lookup_table(table, key, default) do
    case :ets.lookup(table, key) do
      [{^key, value}] -> value
      _ -> default
    end
  rescue
    _ -> default
  catch
    _, _ -> default
  end

  defp claim_download(table) do
    :ets.select_replace(table, [
      {{:download_claimed, false}, [], [{{:download_claimed, true}}]}
    ]) == 1
  rescue
    _ -> false
  catch
    _, _ -> false
  end

  defp set_download_claimed(flag) do
    table = Search.status_table()

    if :ets.whereis(table) != :undefined do
      :ets.insert(table, {:download_claimed, flag})
    end

    :ok
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  # --- Model backends ---

  def backend do
    case Search.config(:embedder, __MODULE__) do
      nil ->
        :bumblebee

      :bumblebee ->
        :bumblebee

      __MODULE__ ->
        :bumblebee

      fun when is_function(fun, 1) ->
        {:fun, fun}

      fun when is_function(fun, 2) ->
        {:fun, fun}

      {mod, opts} when is_atom(mod) ->
        {:module, mod, opts}

      mod when is_atom(mod) ->
        {:module, mod, []}

      map when is_map(map) ->
        {:map, map}

      _ ->
        :bumblebee
    end
  end

  defp custom_cache_available?({:module, mod, opts}) do
    names = [
      :cached?,
      :cache_available?,
      :available?,
      :downloaded?,
      :model_cached?,
      :model_available?,
      :cached_model?,
      :cache_exists?,
      :models_cached?
    ]

    case call_hook(mod, opts, names) do
      {:called, {:ok, value}} when value in [true, :ok] -> true
      {:called, {:ok, {:ok, true}}} -> true
      _ -> false
    end
  end

  defp custom_cache_available?({:map, map}) do
    keys = [:cached?, "cached?", :cache_available?, "cache_available?", :available?, "available?"]

    found =
      Enum.find_value(keys, fn key -> Map.get(map, key) end)

    case found do
      fun when is_function(fun, 0) -> safe_fun(fun, []) == {:ok, true}
      fun when is_function(fun, 1) -> safe_fun(fun, [map]) == {:ok, true}
      value when is_boolean(value) -> value
      _ -> false
    end
  end

  defp custom_cache_available?(_), do: false

  defp custom_model_id(mod, opts) do
    case call_hook(mod, opts, [:model_id, :model_name, :model, :id, :name]) do
      {:called, {:ok, value}} when is_binary(value) and value != "" -> value
      _ -> nil
    end
  end

  defp map_model_id(map) do
    case Map.get(map, :model_id) || Map.get(map, "model_id") || Map.get(map, :model_name) do
      value when is_binary(value) and value != "" ->
        value

      fun when is_function(fun, 0) ->
        case safe_fun(fun, []) do
          {:ok, value} when is_binary(value) and value != "" -> value
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp custom_download_result({:module, mod, opts}) do
    case call_hook(mod, opts, [:download, :download_model]) do
      :missing -> :ok
      {:called, {:ok, value}} -> interpret_hook_result(value)
      {:called, {:error, _kind}} -> {:error, :exception}
    end
  end

  defp custom_download_result({:map, map}) do
    call_map_hook(map, [:download, :download_model, :download?], map)
  end

  defp custom_download_result(_), do: :ok

  defp custom_load_result({:module, mod, opts}, _backend_state) do
    case call_hook(mod, opts, [:load, :load_model]) do
      :missing -> :ok
      {:called, {:ok, value}} -> interpret_hook_result(value)
      {:called, {:error, _kind}} -> {:error, :exception}
    end
  end

  defp custom_load_result({:map, map}, _backend_state) do
    call_map_hook(map, [:load, :load_model], map)
  end

  defp custom_load_result(_, _), do: :ok

  defp call_map_hook(map, names, arg) do
    found =
      Enum.find_value(names, fn name ->
        case Map.get(map, name) || Map.get(map, Atom.to_string(name)) do
          fun when is_function(fun, 0) -> {:found, fun, []}
          fun when is_function(fun, 1) -> {:found, fun, [arg]}
          nil -> nil
          value -> {:found, fn -> value end, []}
        end
      end)

    case found do
      nil ->
        :ok

      {:found, fun, args} ->
        case safe_fun(fun, args) do
          {:ok, value} -> interpret_hook_result(value)
          {:error, _} -> {:error, :exception}
        end
    end
  end

  defp interpret_hook_result({:error, _}), do: {:error, :hook_error}
  defp interpret_hook_result(false), do: {:error, :hook_error}
  defp interpret_hook_result(:error), do: {:error, :hook_error}
  defp interpret_hook_result({:ok, value}), do: {:ok, value}
  defp interpret_hook_result(value), do: {:ok, value}

  defp call_hook(mod, opts, names) do
    Enum.reduce_while(names, :missing, fn name, _acc ->
      cond do
        function_exported?(mod, name, 1) ->
          {:halt, {:called, safe_apply(mod, name, [opts])}}

        function_exported?(mod, name, 0) ->
          {:halt, {:called, safe_apply(mod, name, [])}}

        true ->
          {:cont, :missing}
      end
    end)
  end

  defp safe_apply(mod, name, args) do
    try do
      {:ok, apply(mod, name, args)}
    rescue
      error -> {:error, {:exception, error.__struct__}}
    catch
      kind, _reason -> {:error, {kind, classify_catch(kind)}}
    end
  end

  defp safe_fun(fun, args) do
    try do
      {:ok, apply(fun, args)}
    rescue
      error -> {:error, {:exception, error.__struct__}}
    catch
      kind, _reason -> {:error, {kind, classify_catch(kind)}}
    end
  end

  # --- Computing embeddings ---

  defp safe_compute(backend, serving, kind, texts, opts \\ []) do
    try do
      result =
        case backend do
          :bumblebee ->
            serving_embeddings(serving, texts)

          {:fun, fun} ->
            call_fun_embed(fun, texts)

          {:module, mod, opts} ->
            call_module_embed(mod, opts, kind, texts)

          {:map, map} ->
            call_map_embed(map, kind, texts)
        end

      strict =
        Keyword.get(
          opts,
          :strict,
          backend == :bumblebee
        )

      extract_vectors(result, length(texts), strict)
    rescue
      error -> {:error, {:exception, error.__struct__}}
    catch
      kind, _reason -> {:error, {kind, classify_catch(kind)}}
    end
  end

  defp serving_embeddings(serving, texts) do
    result = Nx.Serving.run(serving, texts)

    case result do
      %{embedding: tensor} ->
        [Nx.to_flat_list(tensor)]

      list when is_list(list) ->
        Enum.map(list, fn
          %{embedding: tensor} -> Nx.to_flat_list(tensor)
          tensor -> Nx.to_flat_list(tensor)
        end)

      tensor ->
        [Nx.to_flat_list(tensor)]
    end
  end

  defp call_fun_embed(fun, texts) do
    cond do
      is_function(fun, 1) ->
        safe_fun(fun, [texts])

      is_function(fun, 2) ->
        safe_fun(fun, [texts, []])

      true ->
        {:error, :invalid_embedder}
    end
  end

  defp call_module_embed(mod, opts, :query, [text]) do
    candidates = [
      {:embed_query, [text]},
      {:embed_query, [text, opts]},
      {:embed_documents, [[text]]},
      {:embed_documents, [[text], opts]},
      {:embed, [[text]]},
      {:embed, [[text], opts]},
      {:embeddings, [[text]]},
      {:embeddings, [[text], opts]},
      {:encode, [[text]]},
      {:encode, [[text], opts]}
    ]

    try_embed_candidates(mod, candidates)
  end

  defp call_module_embed(mod, opts, :docs, texts) do
    candidates = [
      {:embed_documents, [texts]},
      {:embed_documents, [texts, opts]},
      {:embed, [texts]},
      {:embed, [texts, opts]},
      {:embeddings, [texts]},
      {:embeddings, [texts, opts]},
      {:encode, [texts]},
      {:encode, [texts, opts]}
    ]

    try_embed_candidates(mod, candidates)
  end

  defp try_embed_candidates(mod, candidates) do
    result =
      Enum.reduce_while(candidates, :none, fn {name, args}, _acc ->
        arity = length(args)

        if function_exported?(mod, name, arity) do
          case safe_apply(mod, name, args) do
            {:ok, {:error, _reason}} -> {:halt, {:error, :embedder_error}}
            {:ok, {:ok, value}} -> {:halt, {:ok, value}}
            {:ok, value} -> {:halt, {:ok, value}}
            {:error, kind} -> {:halt, {:error, kind}}
          end
        else
          {:cont, :none}
        end
      end)

    case result do
      :none -> {:error, :no_embedder_function}
      other -> other
    end
  end

  defp call_map_embed(map, kind, texts) do
    keys =
      case kind do
        :query ->
          [:embed_query, :embed_documents, :embed, "embed_query", "embed_documents", "embed"]

        :docs ->
          [:embed_documents, :embed, "embed_documents", "embed"]
      end

    found =
      Enum.find_value(keys, fn key ->
        arg =
          case {kind, key} do
            {:query, :embed_query} -> List.first(texts) || ""
            {:query, "embed_query"} -> List.first(texts) || ""
            _ -> texts
          end

        case Map.get(map, key) do
          fun when is_function(fun, 1) -> {:found, fun, [arg]}
          fun when is_function(fun, 2) -> {:found, fun, [arg, map]}
          nil -> nil
        end
      end)

    case found do
      nil ->
        {:error, :no_embedder_function}

      {:found, fun, args} ->
        case safe_fun(fun, args) do
          {:ok, {:error, _}} -> {:error, :embedder_error}
          {:ok, {:ok, value}} -> {:ok, value}
          {:ok, value} -> {:ok, value}
          {:error, kind} -> {:error, kind}
        end
    end
  end

  defp extract_vectors(value, expected_count, strict) do
    with {:ok, unwrapped} <- unwrap_result(value),
         {:ok, vectors} <- coerce_vectors(unwrapped) do
      cond do
        length(vectors) != expected_count ->
          {:error, :vector_count_mismatch}

        strict and not Enum.all?(vectors, &valid_vector?/1) ->
          {:error, :invalid_embedding}

        true ->
          {:ok, Enum.map(vectors, &normalize_vector/1)}
      end
    end
  end

  # The local search profile must never silently pad or truncate provider output.
  defp valid_vector?(vector) do
    is_list(vector) and length(vector) == @embedding_dimensions and
      Enum.all?(vector, &is_number/1) and Enum.any?(vector, &(&1 != 0))
  end

  defp unwrap_result({:ok, value}), do: unwrap_result(value)
  defp unwrap_result({:error, _reason}), do: {:error, :embedder_error}
  defp unwrap_result(%{embedding: embedding}), do: {:ok, [embedding]}
  defp unwrap_result(%Nx.Tensor{} = tensor), do: {:ok, tensor_to_vectors(tensor)}
  defp unwrap_result(value), do: {:ok, value}

  defp coerce_vectors(value) when is_binary(value) do
    if rem(byte_size(value), 4) == 0 do
      {:ok, [decode_embedding(value)]}
    else
      {:error, :invalid_embedding}
    end
  end

  defp coerce_vectors([]), do: {:error, :empty_embedding}

  defp coerce_vectors([first | _] = list) when is_number(first) do
    {:ok, [list]}
  end

  defp coerce_vectors(list) when is_list(list) do
    cond do
      Enum.all?(list, &map_embedding?/1) ->
        {:ok, Enum.map(list, &map_embedding/1)}

      Enum.all?(list, &(is_list(&1) or match?(%Nx.Tensor{}, &1) or is_binary(&1))) ->
        {:ok, Enum.map(list, &single_vector/1)}

      true ->
        {:error, :invalid_embedding}
    end
  end

  defp coerce_vectors(_), do: {:error, :invalid_embedding}

  defp map_embedding?(value) when is_map(value) do
    Map.has_key?(value, :embedding) or Map.has_key?(value, "embedding")
  end

  defp map_embedding?(%Nx.Tensor{}), do: true
  defp map_embedding?(_), do: false

  defp map_embedding(%Nx.Tensor{} = tensor), do: tensor

  defp map_embedding(map) when is_map(map) do
    Map.get(map, :embedding) || Map.get(map, "embedding")
  end

  defp single_vector(%Nx.Tensor{} = tensor) do
    tensor |> Nx.to_flat_list() |> List.flatten()
  end

  defp single_vector(binary) when is_binary(binary), do: decode_embedding(binary)
  defp single_vector(list) when is_list(list), do: List.flatten(list)
  defp single_vector(other), do: other

  defp tensor_to_vectors(%Nx.Tensor{} = tensor) do
    cond do
      Nx.rank(tensor) == 1 -> [Nx.to_flat_list(tensor)]
      Nx.rank(tensor) == 2 -> Nx.to_list(tensor)
      true -> [Nx.to_flat_list(tensor)]
    end
  end

  defp normalize_vector(vector) when is_list(vector) do
    floats =
      vector
      |> Enum.map(fn
        value when is_number(value) -> value * 1.0
        _ -> 0.0
      end)
      |> Enum.take(@embedding_dimensions)

    padded =
      if length(floats) < @embedding_dimensions do
        floats ++ List.duplicate(0.0, @embedding_dimensions - length(floats))
      else
        floats
      end

    norm = :math.sqrt(Enum.reduce(padded, 0.0, fn x, acc -> acc + x * x end))

    if norm > 0.0 do
      Enum.map(padded, &(&1 / norm))
    else
      padded
    end
  end

  defp normalize_vector(_), do: List.duplicate(0.0, @embedding_dimensions)

  def encode_embedding(vector) when is_list(vector) do
    if length(vector) == @embedding_dimensions do
      for value <- vector, into: <<>>, do: <<value * 1.0::float-little-32>>
    else
      encode_embedding(normalize_vector(vector))
    end
  end

  def decode_embedding(binary) when is_binary(binary) do
    for <<value::float-little-32 <- binary>>, do: value
  end

  defp classify_catch(:exit), do: :exit
  defp classify_catch(:throw), do: :throw
  defp classify_catch(:error), do: :error
  defp classify_catch(other), do: other

  defp error_label({:exception, mod}), do: inspect(mod)
  defp error_label({kind, detail}), do: "#{kind}:#{inspect(detail)}"
  defp error_label(kind) when is_atom(kind), do: Atom.to_string(kind)
  defp error_label(_), do: "error"
end
