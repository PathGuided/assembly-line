defmodule FactoryHarnessUi.Qa.ScenarioResult do
  @moduledoc """
  Per-scenario 4-pillar QA result, screenshot metadata (including measured PNG
  IHDR dimensions), candidate visual pins, and console/network error log.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias FactoryHarnessUi.Journeys.State, as: JourneyState
  alias FactoryHarnessUi.Qa.Run

  @statuses ~w(pass fail unassessed error)

  schema "qa_scenario_results" do
    field :scenario_id, :string
    field :title, :string
    field :screen_id, :string
    field :route, :string
    field :status, :string, default: "unassessed"
    field :pillars_json, :map, default: %{}
    field :capture_rel_path, :string
    field :capture_width, :integer
    field :capture_height, :integer
    field :pins_json, {:array, :map}, default: []
    field :console_errors_json, {:array, :map}, default: []
    field :failure_group_key, :string
    field :duration_ms, :integer

    belongs_to :qa_run, Run

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  @doc false
  def changeset(result, attrs) do
    result
    |> cast(attrs, [
      :qa_run_id,
      :scenario_id,
      :title,
      :screen_id,
      :route,
      :status,
      :pillars_json,
      :capture_rel_path,
      :capture_width,
      :capture_height,
      :pins_json,
      :console_errors_json,
      :failure_group_key,
      :duration_ms
    ])
    |> validate_required([
      :qa_run_id,
      :scenario_id,
      :title,
      :status,
      :pillars_json,
      :pins_json,
      :console_errors_json
    ])
    |> validate_inclusion(:status, @statuses)
    |> validate_screen_id()
    |> validate_capture_rel_path()
    |> validate_number(:capture_width, greater_than: 0)
    |> validate_number(:capture_height, greater_than: 0)
    |> validate_number(:duration_ms, greater_than_or_equal_to: 0)
    |> foreign_key_constraint(:qa_run_id)
  end

  defp validate_screen_id(changeset) do
    case get_field(changeset, :screen_id) do
      nil ->
        changeset

      "" ->
        put_change(changeset, :screen_id, nil)

      sid when is_binary(sid) ->
        if JourneyState.canonical_surface_id?(sid),
          do: changeset,
          else: add_error(changeset, :screen_id, "must be a canonical SCRN-### identifier")
    end
  end

  defp validate_capture_rel_path(changeset) do
    case get_field(changeset, :capture_rel_path) do
      nil ->
        changeset

      path when is_binary(path) ->
        cond do
          path == "" ->
            put_change(changeset, :capture_rel_path, nil)

          String.starts_with?(path, "/") or String.contains?(path, ["..", "\\", "\0"]) ->
            add_error(changeset, :capture_rel_path, "must be a safe relative path")

          true ->
            changeset
        end
    end
  end
end
