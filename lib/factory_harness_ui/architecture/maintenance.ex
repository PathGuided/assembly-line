defmodule FactoryHarnessUi.Architecture.Maintenance do
  @moduledoc "Opt-in, serialized default-branch analysis, independent of the search service."
  use GenServer
  alias FactoryHarnessUi.{Architecture, WorkspaceFiles, Workspaces}
  alias FactoryHarnessUi.Architecture.{Analysis, Publication, Snapshot, Store}
  alias FactoryHarnessUi.LocalSearch.IndexManager

  @interval :timer.minutes(5)
  @policy "automatic-analysis"

  def start_link(_), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)

  def review(c) do
    with {:ok, source} <- Snapshot.source(c) do
      model = Architecture.model(c)

      {:ok,
       %{
         model: model,
         source: Snapshot.label(source),
         consent: Store.digest({c.id, source, model})
       }}
    end
  end

  def status(c) do
    state = if Process.whereis(__MODULE__), do: GenServer.call(__MODULE__, {:state, c.id})
    %{enabled: enabled?(c), state: state || :idle, publication: Publication.current(c)}
  end

  def change(c, action), do: GenServer.call(__MODULE__, {:change, c, action}, 20_000)

  @impl true
  def init(_) do
    send(self(), :poll)
    {:ok, %{active: nil, queue: [], states: %{}}}
  end

  @impl true
  def handle_call({:state, id}, _, state), do: {:reply, state.states[id], state}

  def handle_call({:change, c, :stop}, _, state) do
    case Store.save(c, @policy, %{"enabled" => false}) do
      :ok ->
        state =
          case state.active do
            {%{id: id}, task} when id == c.id ->
              Task.shutdown(task, :brutal_kill)
              Snapshot.discard(c)
              %{state | active: nil}

            _ ->
              state
          end

        state = %{
          state
          | queue: Enum.reject(state.queue, &(&1.id == c.id)),
            states: Map.delete(state.states, c.id)
        }

        {:reply, :ok, dispatch(state)}

      error ->
        {:reply, error, state}
    end
  end

  def handle_call({:change, c, action}, _, state) do
    with :ok <- approve(c, action) do
      {:reply, :ok, enqueue(state, c) |> dispatch()}
    else
      error -> {:reply, error, state}
    end
  end

  defp approve(c, {:enable, consent}) do
    with {:ok, %{consent: ^consent}} <- review(c) do
      Store.save(c, @policy, %{"enabled" => true, "consent" => consent})
    else
      _ -> {:error, :scope_changed}
    end
  end

  defp approve(c, :check), do: if(enabled?(c), do: :ok, else: {:error, :scope_changed})
  defp enabled?(c), do: Store.load(c, @policy)["enabled"] == true

  @impl true
  def handle_info(:poll, state) do
    Process.send_after(self(), :poll, @interval)

    jobs =
      for ws <- Workspaces.list_workspaces(),
          c <- WorkspaceFiles.workspace_checkouts(ws.id),
          enabled?(c),
          retry?(state.states[c.id]),
          do: c

    {:noreply, Enum.reduce(jobs, state, &enqueue(&2, &1)) |> dispatch()}
  end

  def handle_info({:progress, pid, info}, %{active: {c, %{pid: pid}}} = state),
    do: {:noreply, put_in(state.states[c.id], info)}

  def handle_info({ref, result}, %{active: {c, %{ref: ref}}} = state) do
    Process.demonitor(ref, [:flush])
    if result == :published, do: IndexManager.publication_changed()
    state = put_in(state.states[c.id], result)
    {:noreply, dispatch(%{state | active: nil})}
  end

  def handle_info(_, state), do: {:noreply, state}

  # Provider failures require a deliberate retry to avoid repeated billable requests.
  defp retry?({:error, reason}),
    do: reason in [:remote, :snapshot, :git_failed, :timeout, :no_sources]

  defp retry?(_), do: true

  defp enqueue(state, c) do
    if match?({%{id: id}, _} when id == c.id, state.active) or
         Enum.any?(state.queue, &(&1.id == c.id)) do
      state
    else
      %{state | queue: state.queue ++ [c], states: Map.put(state.states, c.id, :queued)}
    end
  end

  defp dispatch(%{active: nil, queue: [c | rest]} = state) do
    owner = self()
    task = Task.async(fn -> run(c, fn info -> send(owner, {:progress, self(), info}) end) end)
    %{state | active: {c, task}, queue: rest, states: Map.put(state.states, c.id, :checking)}
  end

  defp dispatch(state), do: state

  defp run(c, progress) do
    with %{"enabled" => true, "consent" => consent} <- Store.load(c, @policy),
         {:ok, source} <- Snapshot.source(c) do
      authorize = fn ->
        with true <-
               Enum.any?(WorkspaceFiles.workspace_checkouts(c.workspace_id), &(&1.id == c.id)),
             %{} = ws <- Workspaces.get_workspace(c.workspace_id),
             {:ok, ^source} <- Snapshot.source(c),
             ^consent <- Store.digest({c.id, source, Architecture.provider(ws)}),
             %{"enabled" => true, "consent" => ^consent} <- Store.load(c, @policy) do
          ws
        else
          _ -> throw({:analysis, :scope_changed})
        end
      end

      authorize.()
      Analysis.run(c, source, consent, authorize, progress)
    else
      _ -> {:error, :scope_changed}
    end
  rescue
    _ -> {:error, :analysis_failed}
  catch
    {:analysis, reason} -> {:error, reason}
    :exit, _ -> {:error, :analysis_failed}
  after
    Snapshot.discard(c)
  end
end
