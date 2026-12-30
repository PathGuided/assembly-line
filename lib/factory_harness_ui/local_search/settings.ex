defmodule FactoryHarnessUi.LocalSearch.Settings do
  @moduledoc "Owns persisted search consent and the lifetime of the local service."
  use GenServer
  alias FactoryHarnessUi.{Workspaces, RuntimeConfig}
  alias FactoryHarnessUi.LocalSearch.{Identity, IndexManager, Runtime, Server}

  @default %{"enabled" => false, "paused" => false, "workspaces" => %{}}

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  def change(action), do: GenServer.call(__MODULE__, action, 15_000)
  def subscribe, do: Phoenix.PubSub.subscribe(FactoryHarnessUi.PubSub, "local_search:settings")

  def notify_change do
    Phoenix.PubSub.broadcast(
      FactoryHarnessUi.PubSub,
      "local_search:settings",
      :repository_search_changed
    )
  end

  def preferences, do: lookup(:preferences, @default)
  def enabled?(ws), do: preferences()["enabled"] and selected(ws) != []
  def paused?, do: preferences()["paused"]

  def selected(ws) do
    selected = get_in(preferences(), ["workspaces", key(ws)]) || []
    Enum.filter(ws.repo_paths, &(&1 in selected))
  end

  def snapshot(ws) do
    prefs = preferences()

    %{
      enabled: prefs["enabled"],
      paused: prefs["paused"],
      selected: selected(ws),
      service: if(prefs["enabled"], do: lookup(:status, :disabled), else: :disabled),
      server: Server.status(),
      indexes: IndexManager.status(),
      bytes: lookup(:bytes, 0)
    }
  end

  defp key(ws), do: "#{ws.id}-#{DateTime.to_unix(ws.inserted_at)}"
  defp file, do: Path.join(Runtime.root(), "settings.json")

  defp lookup(key, default) do
    :ets.lookup_element(__MODULE__, key, 2, default)
  rescue
    ArgumentError -> default
  end

  @impl true
  def init(_) do
    Process.flag(:trap_exit, true)
    :ets.new(__MODULE__, [:named_table, :protected, read_concurrency: true])

    prefs =
      with {:ok, data} <- File.read(file()),
           {:ok, %{"enabled" => e, "paused" => p, "workspaces" => w} = prefs}
           when is_boolean(e) and is_boolean(p) and is_map(w) <- Jason.decode(data),
           true <-
             Enum.all?(w, fn {_, paths} -> is_list(paths) and Enum.all?(paths, &is_binary/1) end) do
        prefs
      else
        _ -> @default
      end

    :ets.insert(__MODULE__, {:preferences, prefs})
    send(self(), :start)
    send(self(), :measure)
    {:ok, %{service: nil, install: nil}}
  end

  @impl true
  def handle_call(action, _from, state) do
    prefs = preferences()

    with {:ok, updated} <- update(action, prefs),
         :ok <- persist(updated) do
      :ets.insert(__MODULE__, {:preferences, updated})

      # Revoke access before removing data. Close all native handles first.
      state =
        if action in [:disable, :delete, :rebuild] or prefs["workspaces"] != updated["workspaces"],
          do: stop(state),
          else: state

      result = if action in [:delete, :rebuild], do: clear_data(), else: :ok
      if action in [:pause, :resume], do: IndexManager.pause(updated["paused"])
      send(self(), if(action == :retry, do: :restart, else: :start))
      notify_change()
      {:reply, result, state}
    else
      _ -> {:reply, :error, state}
    end
  end

  defp update(:enable, p), do: {:ok, Map.put(p, "enabled", true)}

  defp update(a, p) when a in [:disable, :delete],
    do: {:ok, %{p | "enabled" => false, "paused" => false}}

  defp update(:retry, p), do: {:ok, p}

  defp update(a, p) when a in [:pause, :resume, :rebuild],
    do: {:ok, Map.put(p, "paused", a == :pause)}

  defp update({:select, id, paths}, p) when is_list(paths) do
    with %{} = ws <- Workspaces.get_workspace(id), true <- paths -- ws.repo_paths == [] do
      {:ok, put_in(p, ["workspaces", key(ws)], Enum.uniq(paths))}
    else
      _ -> :error
    end
  end

  defp update(_, _), do: :error

  defp persist(prefs) do
    RuntimeConfig.ensure_state_dir!(Runtime.root())
    tmp = file() <> ".new"
    with :ok <- File.write(tmp, Jason.encode!(prefs)), do: File.rename(tmp, file())
  rescue
    _ -> :error
  end

  defp clear_data do
    case File.rm_rf(Runtime.data()) do
      {:ok, _} ->
        :ets.insert(__MODULE__, {:bytes, 0})
        :ok

      _ ->
        :error
    end
  end

  @impl true
  def handle_info(:start, %{service: nil, install: nil} = state) do
    if preferences()["enabled"] do
      :ets.insert(__MODULE__, {:status, :installing})
      {:noreply, %{state | install: Task.async(&Runtime.install/0)}}
    else
      {:noreply, state}
    end
  end

  def handle_info(:restart, %{install: nil} = state) do
    state = stop(state)
    :ets.insert(__MODULE__, {:status, :installing})
    {:noreply, %{state | install: Task.async(fn -> Runtime.install(true) end)}}
  end

  def handle_info({ref, result}, %{install: %{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    state = %{state | install: nil}

    cond do
      !preferences()["enabled"] ->
        {:noreply, state}

      result == :ok ->
        prune_obsolete()
        {:ok, pid} = FactoryHarnessUi.LocalSearch.Supervisor.start_link([])
        :ets.insert(__MODULE__, {:status, :installed})
        {:noreply, %{state | service: pid}}

      true ->
        :ets.insert(
          __MODULE__,
          {:status, if(result == {:error, :unsupported}, do: :unsupported, else: :failed)}
        )

        notify_change()
        {:noreply, state}
    end
  end

  def handle_info({:DOWN, ref, :process, _, _}, %{install: %{ref: ref}} = state) do
    :ets.insert(__MODULE__, {:status, :failed})
    notify_change()
    {:noreply, %{state | install: nil}}
  end

  def handle_info({:EXIT, pid, _}, %{service: pid} = state) do
    Process.send_after(self(), :start, 5000)
    {:noreply, %{state | service: nil}}
  end

  def handle_info(:measure, state) do
    Process.send_after(self(), :measure, 30_000)
    parent = self()
    Task.start(fn -> send(parent, {:bytes, bytes(Runtime.data())}) end)
    {:noreply, state}
  end

  def handle_info({:bytes, n}, state) do
    :ets.insert(__MODULE__, {:bytes, n})
    {:noreply, state}
  end

  def handle_info(_, state), do: {:noreply, state}

  defp bytes(dir) do
    case File.lstat(dir) do
      {:ok, %{type: :regular, size: n}} ->
        n

      {:ok, %{type: :directory}} ->
        case File.ls(dir) do
          {:ok, names} -> Enum.sum(Enum.map(names, &bytes(Path.join(dir, &1))))
          _ -> 0
        end

      _ ->
        0
    end
  end

  defp prune_obsolete do
    keep =
      for ws <- Workspaces.list_workspaces(), enabled?(ws), into: MapSet.new() do
        :crypto.hash(:sha256, Identity.workspace_id(ws)) |> Base.encode16(case: :lower)
      end

    base = Path.join(Runtime.data(), "workspaces")

    with {:ok, %{type: :directory}} <- File.lstat(base), {:ok, names} <- File.ls(base) do
      for name <- names,
          name not in keep,
          Regex.match?(~r/^[a-f0-9]{64}$/, name),
          do: File.rm_rf(Path.join(base, name))
    end
  end

  defp stop(state) do
    if state.service && Process.alive?(state.service), do: Supervisor.stop(state.service)
    %{state | service: nil}
  end

  @impl true
  def terminate(_, state), do: stop(state)
end
