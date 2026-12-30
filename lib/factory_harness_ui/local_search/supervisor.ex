defmodule FactoryHarnessUi.LocalSearch.Supervisor do
  @moduledoc false
  use Supervisor

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_) do
    alias FactoryHarnessUi.LocalSearch.{Server, IndexManager}
    Supervisor.init([{Server, []}, {IndexManager, []}], strategy: :rest_for_one)
  end
end
