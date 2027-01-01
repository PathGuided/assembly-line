defmodule FactoryHarnessUi.Journeys.Connection do
  @moduledoc "Directed screen-to-screen transition or cross-repo seam edge in the Product Graph."
  use Ecto.Schema
  import Ecto.Changeset

  @kinds ~w(in_app cross_repo_seam external_seam branch_or_exit)
  @severities ~w(low medium high critical)

  schema "product_connections" do
    field :edge_key, :string
    field :from_surface_id, :string
    field :to_surface_id, :string
    field :journey_id, :string
    field :step_position, :integer
    field :kind, :string
    field :channel, :string
    field :trigger_cta, :string
    field :context_established_json, {:array, :string}, default: []
    field :context_required_json, {:array, :string}, default: []
    field :context_lost_json, {:array, :string}, default: []
    field :risk_severity, :string
    field :citations_json, {:array, :string}, default: []

    belongs_to :workspace, FactoryHarnessUi.Workspaces.Workspace

    timestamps(type: :utc_datetime)
  end

  def kinds, do: @kinds
  def severities, do: @severities

  def changeset(connection, attrs) do
    connection
    |> cast(attrs, [
      :workspace_id,
      :edge_key,
      :from_surface_id,
      :to_surface_id,
      :journey_id,
      :step_position,
      :kind,
      :channel,
      :trigger_cta,
      :context_established_json,
      :context_required_json,
      :context_lost_json,
      :risk_severity,
      :citations_json
    ])
    |> validate_required([:workspace_id, :edge_key, :from_surface_id, :kind])
    |> validate_inclusion(:kind, @kinds)
    |> validate_inclusion(:risk_severity, @severities)
    |> unique_constraint([:workspace_id, :edge_key])
    |> foreign_key_constraint(:workspace_id)
  end
end
