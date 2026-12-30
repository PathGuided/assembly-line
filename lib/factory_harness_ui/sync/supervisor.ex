defmodule FactoryHarnessUi.Sync.Supervisor do
  @moduledoc "Supervises collaboration processes while leaving unlinked workspaces idle."
  use Supervisor

  alias FactoryHarnessUi.Sync.Connection

  def start_link(_), do: Supervisor.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_) do
    children = [
      {Registry, keys: :unique, name: FactoryHarnessUi.Sync.Registry},
      {DynamicSupervisor, strategy: :one_for_one, name: FactoryHarnessUi.Sync.Workers},
      Connection,
      FactoryHarnessUi.Sync.Coordinator
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
