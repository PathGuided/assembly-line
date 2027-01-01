defmodule FactoryHarnessUi.Journeys.Journey do
  @moduledoc "SQLite projection of one registered workspace User Journey (`JRNY-###`)."
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(live mixed planned hypothetical)
  @journey_id_re ~r/\AJRNY-[0-9]{3,}\z/
  @slug_re ~r/\A[a-z0-9][a-z0-9-]{0,63}\z/

  schema "product_journeys" do
    field :journey_id, :string
    field :slug, :string
    field :title, :string
    field :actor, :string
    field :trigger, :string
    field :outcome, :string
    field :status, :string, default: "planned"
    field :step_count, :integer, default: 0
    field :seam_count, :integer, default: 0
    field :needs_polish_count, :integer, default: 0
    field :surface_ids_json, {:array, :string}, default: []
    field :continues_in_json, {:array, :string}, default: []
    field :digest, :string

    belongs_to :workspace, FactoryHarnessUi.Workspaces.Workspace

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  def changeset(journey, attrs) do
    journey
    |> cast(attrs, [
      :workspace_id,
      :journey_id,
      :slug,
      :title,
      :actor,
      :trigger,
      :outcome,
      :status,
      :step_count,
      :seam_count,
      :needs_polish_count,
      :surface_ids_json,
      :continues_in_json,
      :digest
    ])
    |> validate_required([:workspace_id, :journey_id, :slug, :title])
    |> validate_format(:journey_id, @journey_id_re)
    |> validate_format(:slug, @slug_re)
    |> validate_inclusion(:status, @statuses)
    |> validate_number(:step_count, greater_than_or_equal_to: 0)
    |> validate_number(:seam_count, greater_than_or_equal_to: 0)
    |> validate_number(:needs_polish_count, greater_than_or_equal_to: 0)
    |> unique_constraint([:workspace_id, :journey_id])
    |> unique_constraint([:workspace_id, :slug])
    |> foreign_key_constraint(:workspace_id)
  end
end
