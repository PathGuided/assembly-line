defmodule FactoryHarnessUi.Qa.Suite do
  @moduledoc """
  Executable QA scenario suite linked to a `Qa.Site` and optionally mapped to a
  Product Graph journey (`JRNY-###`) and screens (`SCRN-###`).

  When `include_in_verification: true`, `VerificationServer` executes this suite
  as a Q2 merge gate whenever a Spec PR touches files belonging to the suite's
  covered `SCRN-###` surfaces.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias FactoryHarnessUi.FrozenData
  alias FactoryHarnessUi.Journeys.State, as: JourneyState
  alias FactoryHarnessUi.Qa.Site
  alias FactoryHarnessUi.Workspaces.Workspace

  @slug_regex ~r/^[a-z0-9][a-z0-9_-]{0,63}$/
  @scenario_id_regex ~r/^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/
  @max_scenarios 50

  schema "qa_suites" do
    field :slug, :string
    field :title, :string
    field :journey_id, :string
    field :surface_ids_json, {:array, :string}, default: []
    field :frozen_dataset_ref, :string
    field :scenarios_json, {:array, :map}, default: []
    field :include_in_verification, :boolean, default: false

    belongs_to :workspace, Workspace
    belongs_to :site, Site

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(suite, attrs) do
    suite
    |> cast(attrs, [
      :workspace_id,
      :site_id,
      :slug,
      :title,
      :journey_id,
      :surface_ids_json,
      :frozen_dataset_ref,
      :scenarios_json,
      :include_in_verification
    ])
    |> normalize_fields()
    |> validate_required([
      :workspace_id,
      :site_id,
      :slug,
      :title,
      :scenarios_json,
      :surface_ids_json,
      :include_in_verification
    ])
    |> validate_format(:slug, @slug_regex,
      message: "must start with a lowercase letter or digit and use only a-z, 0-9, -, _"
    )
    |> validate_length(:title, min: 1, max: 140)
    |> validate_journey_id()
    |> validate_surface_ids()
    |> validate_frozen_ref()
    |> validate_scenarios()
    |> unique_constraint([:workspace_id, :slug])
    |> foreign_key_constraint(:workspace_id)
    |> foreign_key_constraint(:site_id)
  end

  defp normalize_fields(changeset) do
    changeset
    |> update_change(:slug, &trim_downcase/1)
    |> update_change(:title, &trim_string/1)
    |> update_change(:journey_id, &blank_to_nil/1)
    |> update_change(:frozen_dataset_ref, &blank_to_nil/1)
    |> update_change(:surface_ids_json, fn
      list when is_list(list) ->
        list
        |> Enum.filter(&is_binary/1)
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == ""))
        |> Enum.uniq()

      other ->
        other
    end)
    |> update_change(:scenarios_json, &normalize_scenarios/1)
  end

  defp normalize_scenarios(list) when is_list(list) do
    Enum.map(list, fn
      %{} = s ->
        Map.new(s, fn {k, v} -> {to_string(k), v} end)

      other ->
        other
    end)
  end

  defp normalize_scenarios(other), do: other

  defp validate_journey_id(changeset) do
    case get_field(changeset, :journey_id) do
      nil ->
        changeset

      id ->
        if JourneyState.canonical_journey_id?(id),
          do: changeset,
          else: add_error(changeset, :journey_id, "must be a canonical JRNY-### identifier")
    end
  end

  defp validate_surface_ids(changeset) do
    ids = get_field(changeset, :surface_ids_json) || []

    if Enum.all?(ids, &JourneyState.canonical_surface_id?/1) do
      changeset
    else
      add_error(changeset, :surface_ids_json, "must contain only canonical SCRN-### identifiers")
    end
  end

  defp validate_frozen_ref(changeset) do
    case get_field(changeset, :frozen_dataset_ref) do
      nil ->
        changeset

      ref when is_binary(ref) ->
        case FrozenData.parse_ref(ref) do
          {:ok, _} ->
            changeset

          {:error, _} ->
            add_error(changeset, :frozen_dataset_ref, "must be a valid frozen:<id>@<16-hex> ref")
        end
    end
  end

  defp validate_scenarios(changeset) do
    scenarios = get_field(changeset, :scenarios_json) || []

    cond do
      not is_list(scenarios) ->
        add_error(changeset, :scenarios_json, "must be a list of scenarios")

      length(scenarios) > @max_scenarios ->
        add_error(changeset, :scenarios_json, "exceeds maximum of #{@max_scenarios} scenarios")

      not Enum.all?(scenarios, &valid_scenario?/1) ->
        add_error(
          changeset,
          :scenarios_json,
          "each scenario must have a valid id, non-empty name, and route starting with /"
        )

      has_duplicate_ids?(scenarios) ->
        add_error(changeset, :scenarios_json, "scenario ids must be unique within a suite")

      true ->
        changeset
    end
  end

  defp valid_scenario?(%{"id" => id, "name" => name, "route" => route} = s)
       when is_binary(id) and is_binary(name) and is_binary(route) do
    screen_ok? =
      case s["screen_id"] do
        nil -> true
        "" -> true
        sid when is_binary(sid) -> JourneyState.canonical_surface_id?(sid)
        _ -> false
      end

    Regex.match?(@scenario_id_regex, id) and
      String.trim(name) != "" and
      String.starts_with?(route, "/") and
      not String.contains?(route, ["\n", "\r"]) and
      screen_ok?
  end

  defp valid_scenario?(_), do: false

  defp has_duplicate_ids?(scenarios) do
    ids = Enum.map(scenarios, & &1["id"])
    length(ids) != length(Enum.uniq(ids))
  end

  defp trim_downcase(val) when is_binary(val), do: val |> String.trim() |> String.downcase()
  defp trim_downcase(val), do: val

  defp trim_string(val) when is_binary(val), do: String.trim(val)
  defp trim_string(val), do: val

  defp blank_to_nil(val) when is_binary(val) do
    case String.trim(val) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(val), do: val
end
