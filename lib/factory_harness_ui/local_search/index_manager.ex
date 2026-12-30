defmodule FactoryHarnessUi.LocalSearch.IndexManager do
  @moduledoc """
  Owns a single indexing Port. Repeated requests for a corpus share one
  pending pass, including requests received while that corpus is running.
  """
  use GenServer

  alias FactoryHarnessUi.{Search, SpecFiles, WorkspaceFiles, Workspaces}
  alias FactoryHarnessUi.Architecture.Publication
  alias FactoryHarnessUi.LocalSearch.{Identity, Runtime, Server, Settings}

  @topic "local_search:index"
  @timeout :timer.hours(2)

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  def pause(paused), do: GenServer.cast(__MODULE__, {:pause, paused})
  def reindex(workspace_id), do: GenServer.cast(__MODULE__, {:reindex, workspace_id})
  def publication_changed, do: GenServer.cast(__MODULE__, :publication_changed)
  def subscribe, do: Phoenix.PubSub.subscribe(FactoryHarnessUi.PubSub, @topic)

  # Workspace selection can precede installation or a service restart.
  # Keep the current integer id in this VM only.
  def prioritize(workspace_id) when is_integer(workspace_id) do
    :persistent_term.put({__MODULE__, :priority}, workspace_id)
    GenServer.cast(__MODULE__, {:prioritize, workspace_id})
  end

  def status do
    case :ets.whereis(__MODULE__) do
      :undefined -> %{}
      table -> Map.new(:ets.tab2list(table))
    end
  end

  @impl true
  def init(_opts) do
    :ets.new(__MODULE__, [:named_table, :protected, read_concurrency: true])
    Search.subscribe()
    send(self(), :poll)

    {:ok,
     %{
       ids: MapSet.new(),
       pending: [],
       semantic: [],
       priority: :persistent_term.get({__MODULE__, :priority}, nil),
       requested: MapSet.new(),
       forced: MapSet.new(),
       active: nil,
       retry: nil,
       window: nil
     }}
  end

  @impl true
  def handle_cast(:publication_changed, state), do: {:noreply, debounce(state)}

  def handle_cast({:pause, true}, state) do
    if state.active do
      stop_port(state.active)
      publish(state.active, %{status: :paused})
    end

    {:noreply, %{state | active: nil, pending: []}}
  end

  def handle_cast({:pause, false}, state), do: {:noreply, debounce(state)}

  def handle_cast({:prioritize, id}, state) do
    if id != state.priority && state.active && state.active.job.id != id &&
         Enum.any?(state.semantic ++ state.pending, &(&1.id == id)) do
      yield_semantic(state.active)
    end

    state = %{
      state
      | priority: id,
        pending: prioritize(state.pending, id),
        semantic: prioritize(state.semantic, id)
    }

    {:noreply, state}
  end

  def handle_cast({:reindex, id}, state) do
    if id in state.ids and id not in state.requested, do: yield_semantic(state.active)
    {:noreply, debounce(%{state | requested: MapSet.put(state.requested, id)})}
  end

  @impl true
  def handle_info(:poll, state) do
    Process.send_after(self(), :poll, config()[:poll_ms] || 15_000)
    {:noreply, debounce(state)}
  end

  def handle_info({:workspace_updated, _}, state), do: {:noreply, debounce(state)}
  def handle_info({:search_status, %{model: :ready}}, state), do: {:noreply, dispatch(state)}

  def handle_info(:refresh, state) do
    workspaces = Enum.filter(Workspaces.list_workspaces(), &Settings.enabled?/1)
    ids = MapSet.new(workspaces, & &1.id)
    Enum.each(MapSet.difference(ids, state.ids), &Workspaces.subscribe/1)

    for id <- MapSet.difference(state.ids, ids) do
      Phoenix.PubSub.unsubscribe(FactoryHarnessUi.PubSub, Workspaces.workspace_topic(id))
    end

    jobs = workspaces |> Enum.flat_map(&jobs/1) |> prioritize(state.priority)
    keys = Enum.map(jobs, &key/1)
    current = Map.new(jobs, &{key(&1), &1.workspaceId})

    for {k, info} <- status(), current[k] != info.workspace_id, do: :ets.delete(__MODULE__, k)

    state =
      if state.active && state.active.job not in jobs do
        stop_port(state.active)
        %{state | active: nil}
      else
        state
      end

    # Keep queue order on each poll so a slow repository cannot starve others.
    pending = Enum.filter(state.pending, &(&1 in jobs))

    forced =
      for {id, _} = k <- keys,
          id in state.requested or k in state.forced,
          into: MapSet.new(),
          do: k

    # Avoid perpetually refilling a slow keyword sweep before it can drain.
    # New checkouts and explicit requests still join the current sweep.
    additions =
      if pending == [] do
        jobs
      else
        Enum.filter(jobs, fn job ->
          last = :ets.lookup_element(__MODULE__, key(job), 2, nil)
          key(job) in forced or is_nil(last) or last[:generation] != generation(job)
        end)
      end

    state = %{
      state
      | pending: Enum.uniq(pending ++ additions),
        semantic: Enum.filter(state.semantic, &(&1 in jobs)),
        ids: ids,
        window: nil,
        requested: MapSet.new(),
        forced: forced
    }

    {:noreply, dispatch(state)}
  end

  def handle_info(:retry, state), do: {:noreply, dispatch(%{state | retry: nil})}

  def handle_info({port, {:data, {:eol, line}}}, %{active: %{port: port} = task} = state) do
    case Jason.decode(line) do
      {:ok, %{"running" => true}} ->
        publish(task, %{status: :running})
        {:noreply, state}

      {:ok, %{"progress" => true, "completed" => n, "total" => total}} ->
        elapsed = System.monotonic_time(:millisecond) - task.start

        eta =
          if n > 0 and n < total and elapsed > 2000, do: ceil(elapsed * (total - n) / n / 60_000)

        publish(task, %{status: :running, completed: n, total: total, eta: eta})
        {:noreply, state}

      {:ok, result} when is_map(result) ->
        {:noreply, put_in(state.active.result, result)}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info({port, {:exit_status, code}}, %{active: %{port: port} = task} = state) do
    Process.cancel_timer(task.timer)

    state =
      case {code, task.result} do
        {0, %{"yielded" => true}} ->
          publish(task, %{status: :ready, keyword_only: true})
          pending = Enum.uniq(state.pending ++ [task.job]) |> prioritize(state.priority)
          %{state | pending: pending}

        {0, %{"unchanged" => others}} when is_list(others) ->
          pending =
            Enum.reject(state.pending, fn job ->
              job.workspaceId == task.job.workspaceId and job.corpusId in others and
                key(job) not in state.forced
            end)

          %{state | pending: pending}

        _ ->
          finish(state, task, code, System.monotonic_time(:millisecond) - task.start)
      end

    {:noreply, dispatch(%{state | active: nil})}
  end

  def handle_info({:timeout, port}, %{active: %{port: port} = task} = state) do
    stop_port(task)
    publish(task, %{status: :error, last_error: "timeout"})
    state = drop_semantic(state, task.job)
    {:noreply, dispatch(%{state | active: nil})}
  end

  def handle_info(_, state), do: {:noreply, state}

  defp debounce(%{window: nil} = state) do
    %{state | window: Process.send_after(self(), :refresh, 250)}
  end

  defp debounce(state), do: state

  defp prioritize(jobs, id), do: Enum.sort_by(jobs, &(&1.id != id))

  defp jobs(workspace) do
    repos = Identity.repositories(workspace)
    base = %{id: workspace.id, workspaceId: Identity.workspace_id(workspace)}

    publications =
      for c <- WorkspaceFiles.workspace_checkouts(workspace.id),
          Map.has_key?(repos, c.repo),
          pointer = Publication.current(c),
          into: %{},
          do: {c.repo, pointer["dir"]}

    repo_jobs =
      for {name, root} <- Enum.sort(repos), kind <- ["architecture", "code"] do
        Map.merge(base, %{
          alias: name,
          publication: if(kind == "architecture", do: publications[name]),
          kind: kind,
          corpusId: "#{kind}~#{name}~main",
          repositories: %{name => root}
        })
      end

    docs =
      Map.merge(base, %{
        kind: "workspace_docs",
        corpusId: "workspace_docs",
        repositories: repos,
        threads:
          Path.join([SpecFiles.state_dir(), "workspaces", to_string(workspace.id), "threads"])
      })

    repo_jobs ++ [docs]
  end

  # Drain all keyword work before touching the model. A failed embedding
  # pass can only be retried after a subsequent keyword poll.
  defp dispatch(%{active: nil} = state) do
    cond do
      Settings.paused?() ->
        state

      state.pending != [] ->
        start_next(state, :pending, :keyword)

      state.semantic != [] and Search.Embedder.model_state() == :ready ->
        start_next(state, :semantic, :semantic)

      true ->
        state
    end
  end

  defp dispatch(state), do: state

  defp start_next(state, queue, phase) do
    if Server.status() != :ready do
      %{state | retry: state.retry || Process.send_after(self(), :retry, 500)}
    else
      [job | rest] = Map.fetch!(state, queue)
      force = key(job) in state.forced
      state = Map.put(state, queue, rest)
      state = %{state | forced: MapSet.delete(state.forced, key(job))}

      case start_port(job, phase, force, rest) do
        {:ok, active} ->
          %{state | active: active}

        :error ->
          publish(%{job: job, phase: phase}, %{status: :error, last_error: "worker-unavailable"})
          dispatch(drop_semantic(state, job))
      end
    end
  end

  defp drop_semantic(state, job), do: %{state | semantic: List.delete(state.semantic, job)}

  defp start_port(job, phase, force, rest) do
    last = :ets.lookup_element(__MODULE__, key(job), 2, nil)

    previous =
      if phase == :keyword and !force and last[:workspace_id] == job.workspaceId,
        do: last[:fingerprint]

    # Let an idle poll check several corpora in one Bun process. A changed
    # corpus still gets its own supervised pass and budget.
    checks =
      if previous do
        for other <- Enum.take(rest, 24),
            other.workspaceId == job.workspaceId,
            last = :ets.lookup_element(__MODULE__, key(other), 2, nil),
            last[:fingerprint] do
          Map.put(other, :previous, last.fingerprint)
        end
      else
        []
      end

    input =
      Map.merge(job, %{
        phase: phase,
        keywordFingerprint: if(phase == :semantic, do: last[:fingerprint]),
        checks: checks,
        previous: previous
      })

    script = Path.join(Runtime.directory(), "client/index.mjs")
    embedding_ms = Search.Embedder.document_stats().embedding_ms

    port =
      Port.open({:spawn_executable, Runtime.bun()}, [
        :binary,
        :exit_status,
        {:line, 4096},
        {:cd, Runtime.directory()},
        {:env, Server.port_env(Server.client_env())},
        {:args, ["--no-install", "--no-env-file", script, Jason.encode!(input)]}
      ])

    timer = Process.send_after(self(), {:timeout, port}, @timeout)

    {:ok,
     %{
       phase: phase,
       port: port,
       embedding_ms: embedding_ms,
       job: job,
       timer: timer,
       start: System.monotonic_time(:millisecond),
       result: %{}
     }}
  rescue
    _ -> :error
  end

  # A running embedding request may finish. Do not tear down the writer
  # while it is committing a batch to the local store.
  defp yield_semantic(%{phase: :semantic, port: port}) do
    Port.command(port, "yield")
  rescue
    ArgumentError -> :ok
  end

  defp yield_semantic(_), do: :ok

  defp stop_port(task) do
    Process.cancel_timer(task.timer)
    Port.close(task.port)
  rescue
    ArgumentError -> :ok
  end

  defp finish(
         state,
         %{job: job, result: %{"fingerprint" => fingerprint} = result} = task,
         0,
         duration
       ) do
    keyword_only = result["keyword_only"] == true

    publish(task, %{
      status: :ready,
      keyword_only: keyword_only,
      checked_at: DateTime.utc_now(),
      fingerprint: fingerprint,
      duration_ms: duration,
      chunk_count: result["chunk_count"],
      trimmed: result["trimmed"] || 0,
      oversized: result["oversized"] || 0,
      chunk_ms: result["chunk_ms"],
      publish_ms: result["publish_ms"],
      embedding_ms: Search.Embedder.document_stats().embedding_ms - task.embedding_ms,
      sha: result["sha"],
      dirty: result["dirty"],
      source_revision: result["source_revision"],
      upsert_files: result["upsert_files"],
      delete_files: result["delete_files"],
      last_error: nil
    })

    if keyword_only and task.phase == :keyword do
      %{state | semantic: Enum.uniq(state.semantic ++ [job]) |> prioritize(state.priority)}
    else
      drop_semantic(state, job)
    end
  end

  defp finish(state, task, code, duration) do
    publish(task, %{
      status: :error,
      duration_ms: duration,
      last_error: task.result["error"] || "worker-exit-#{code}"
    })

    drop_semantic(state, task.job)
  end

  defp publish(%{job: job, phase: phase}, info) do
    key = key(job)
    previous = :ets.lookup_element(__MODULE__, key, 2, %{})

    info =
      Map.merge(
        %{
          workspace_id: job.workspaceId,
          generation: generation(job),
          phase: phase,
          keyword_only: previous[:keyword_only] || false
        },
        info
      )

    :ets.insert(__MODULE__, {key, info})
    Phoenix.PubSub.broadcast(FactoryHarnessUi.PubSub, @topic, {:local_search_index, key, info})
  end

  defp generation(job), do: job[:publication] && Path.basename(job.publication)
  defp key(job), do: {job.id, job.corpusId}
  defp config, do: Application.get_env(:factory_harness_ui, :local_search, [])
end
