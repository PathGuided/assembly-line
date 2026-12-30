defmodule FactoryHarnessUi.Sync.Policy do
  @moduledoc false

  alias FactoryHarnessUi.Workspaces
  alias FactoryHarnessUi.Workspaces.Workspace

  def permit_local_execution(thread),
    do: permit_routing(Workspaces.get_workspace(thread.workspace_id))

  def permit_model_use(%Workspace{id: id} = workspace) when is_integer(id),
    do: permit_routing(Workspaces.get_workspace(id) || workspace)

  def permit_model_use(workspace_or_model), do: permit_routing(workspace_or_model)

  defp permit_routing(workspace) do
    case workspace do
      %{sync_mode: "linked", org_policy: policy} ->
        # Desktop model requests cannot attest routing, location or retention.
        if restricted?(policy), do: {:error, :workspace_model_policy}, else: :ok

      _ ->
        :ok
    end
  end

  defp restricted?(policy) do
    policy["zdr_only"] == true or policy["us_only"] == true or
      policy["allowed_providers"] not in [nil, []] or policy["openrouter"] not in [nil, %{}]
  end
end
