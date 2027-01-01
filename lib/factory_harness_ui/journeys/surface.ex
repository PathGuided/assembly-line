defmodule FactoryHarnessUi.Journeys.Surface do
  @moduledoc "SQLite projection of one canonical workspace screen (`SCRN-###`)."
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(live merged planned hypothetical)
  @polish_states ~w(polished needs_polish planned in_refinement not_needed)
  @screen_id_re ~r/\ASCRN-[0-9]{3,}\z/
  @slug_re ~r/\A[a-z0-9][a-z0-9-]{0,63}\z/

  schema "product_surfaces" do
    field :screen_id, :string
    field :slug, :string
    field :name, :string
    field :repository, :string
    field :route_pattern, :string
    field :sample_path, :string
    field :shell_group, :string
    field :implementation_status, :string, default: "planned"
    field :polish_state, :string, default: "planned"
    field :ai_triage_count, :integer, default: 0
    field :design_package_path, :string
    field :design_screen_id, :string
    field :live_capture_path, :string
    field :design_capture_path, :string
    field :shared_journey_count, :integer, default: 0
    field :inbound_count, :integer, default: 0
    field :outbound_count, :integer, default: 0
    field :promises_json, {:array, :string}, default: []
    field :source_files_json, {:array, :string}, default: []
    field :digest, :string

    belongs_to :workspace, FactoryHarnessUi.Workspaces.Workspace

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses
  def polish_states, do: @polish_states

  def changeset(surface, attrs) do
    surface
    |> cast(attrs, [
      :workspace_id,
      :screen_id,
      :slug,
      :name,
      :repository,
      :route_pattern,
      :sample_path,
      :shell_group,
      :implementation_status,
      :polish_state,
      :ai_triage_count,
      :design_package_path,
      :design_screen_id,
      :live_capture_path,
      :design_capture_path,
      :shared_journey_count,
      :inbound_count,
      :outbound_count,
      :promises_json,
      :source_files_json,
      :digest
    ])
    |> validate_required([:workspace_id, :screen_id, :slug, :name])
    |> validate_format(:screen_id, @screen_id_re)
    |> validate_format(:slug, @slug_re)
    |> validate_inclusion(:implementation_status, @statuses)
    |> validate_inclusion(:polish_state, @polish_states)
    |> validate_number(:ai_triage_count, greater_than_or_equal_to: 0)
    |> validate_number(:shared_journey_count, greater_than_or_equal_to: 0)
    |> validate_number(:inbound_count, greater_than_or_equal_to: 0)
    |> validate_number(:outbound_count, greater_than_or_equal_to: 0)
    |> unique_constraint([:workspace_id, :screen_id])
    |> unique_constraint([:workspace_id, :slug])
    |> foreign_key_constraint(:workspace_id)
  end
end
