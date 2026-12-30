defmodule FactoryHarnessUi.Search.Supervisor do
  @moduledoc false

  use Supervisor

  alias FactoryHarnessUi.Search
  alias FactoryHarnessUi.Search.Embedder

  def start_link(arg \\ []) do
    Supervisor.start_link(__MODULE__, arg, name: __MODULE__)
  end

  @impl true
  def init(_arg) do
    ensure_status_table()
    :persistent_term.put({Embedder, :auto_load_attempted}, false)

    children = [
      {Embedder, []},
      {Search.Indexer, []}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end

  defp ensure_status_table do
    table = Search.status_table()

    if :ets.whereis(table) != :undefined do
      try do
        :ets.delete(table)
      rescue
        _ -> :ok
      end
    end

    :ets.new(table, [:named_table, :public, :set, read_concurrency: true])

    :ets.insert(table, {:model, :not_downloaded})
    :ets.insert(table, {:indexing, false})
    :ets.insert(table, {:download_claimed, false})
    :ets.insert(table, {:last_status, nil})
  end
end
