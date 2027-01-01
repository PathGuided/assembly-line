defmodule FactoryHarnessUi.Journeys.ProductGraph do
  @moduledoc "Per-workspace Product Graph configuration and indexing digest."
  use Ecto.Schema
  import Ecto.Changeset

  schema "workspace_product_graphs" do
    field :root_path, :string
    field :auto_drift_enabled, :boolean, default: false
    field :last_indexed_at, :utc_datetime
    field :digest, :string

    belongs_to :workspace, FactoryHarnessUi.Workspaces.Workspace

    timestamps(type: :utc_datetime)
  end

  def changeset(graph, attrs) do
    graph
    |> cast(attrs, [:workspace_id, :root_path, :auto_drift_enabled, :last_indexed_at, :digest])
    |> validate_required([:workspace_id])
    |> unique_constraint(:workspace_id)
    |> foreign_key_constraint(:workspace_id)
  end
end
