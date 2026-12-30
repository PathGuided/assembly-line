defmodule FactoryHarnessUi.Sync.Coordinator do
  @moduledoc false
  use GenServer

  alias FactoryHarnessUi.CloudAuth
  alias FactoryHarnessUi.Sync.{Connection, Link, Workers, WorkspaceWorker}

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_) do
    CloudAuth.subscribe()
    Phoenix.PubSub.subscribe(FactoryHarnessUi.PubSub, "pathguided:sync")
    send(self(), :workspace_linked)
    {:ok, %{}}
  end

  @impl true
  def handle_info({:pathguided_account, _}, workers), do: handle_info(:workspace_linked, workers)

  def handle_info(:workspace_linked, workers) do
    user_id =
      case CloudAuth.identity() do
        %{user: %{"id" => id}} -> id
        _ -> nil
      end

    workspaces = Link.linked_for(user_id)
    desired = MapSet.new(workspaces, & &1.id)

    Enum.each(workers, fn {id, _pid} ->
      if not MapSet.member?(desired, id) do
        case GenServer.whereis(WorkspaceWorker.via(id)) do
          nil -> :ok
          current -> DynamicSupervisor.terminate_child(Workers, current)
        end
      end
    end)

    active =
      Map.new(workspaces, fn workspace ->
        pid =
          case GenServer.whereis(WorkspaceWorker.via(workspace.id)) do
            nil ->
              {:ok, pid} = DynamicSupervisor.start_child(Workers, {WorkspaceWorker, workspace.id})
              pid

            pid ->
              pid
          end

        {workspace.id, pid}
      end)

    Connection.workspaces(workspaces)
    {:noreply, active}
  end
end
