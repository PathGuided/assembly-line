defmodule FactoryHarnessUi.Qa.Write do
  @moduledoc false

  alias FactoryHarnessUi.{Repo, Workspaces}
  alias FactoryHarnessUi.Sync.DocBridge

  # Keep the ownership and role checks in the same SQLite write transaction as the mutation.
  def transact(workspace_id, fun) do
    result =
      Repo.transact(
        fn ->
          with :ok <- writable(workspace_id), do: fun.()
        end,
        mode: :immediate
      )

    if match?({:ok, _}, result) do
      Workspaces.broadcast(workspace_id, {:qa_updated, workspace_id})
    end

    result
  end

  def writable(workspace_id) do
    case Workspaces.get_workspace(workspace_id) do
      nil -> {:error, :workspace_not_found}
      fresh -> if DocBridge.writable?(fresh), do: :ok, else: {:error, :read_only}
    end
  end

  def current(workspace_id, %schema{workspace_id: workspace_id, id: id}) when is_integer(id) do
    case Repo.get_by(schema, id: id, workspace_id: workspace_id) do
      nil -> {:error, :not_found}
      record -> {:ok, record}
    end
  end

  def current(_, _), do: {:error, :workspace_mismatch}
end
