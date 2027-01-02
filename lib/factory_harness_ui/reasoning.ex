defmodule FactoryHarnessUi.Reasoning do
  @moduledoc """
  Reasoning-level support, clamping and per-role write rules.
  """

  alias FactoryHarnessUi.{ModelCatalog, Models, PlannerSelection}

  @levels ~w(none minimal low medium high xhigh max)
  @claude_planner_levels ~w(low medium high xhigh max)
  @agy_planner_levels ~w(none low medium high xhigh max)
  @pi_planner_levels ~w(none minimal low medium high xhigh max)

  @spec levels() :: [String.t()]
  def levels, do: @levels

  def valid_level?(level) when is_binary(level), do: level in @levels
  def valid_level?(_), do: false

  def parse_level(nil), do: {:ok, nil}

  def parse_level(value) when is_binary(value) do
    trimmed = String.trim(value)

    cond do
      trimmed == "" -> {:ok, nil}
      trimmed in @levels -> {:ok, trimmed}
      true -> :error
    end
  end

  def parse_level(_), do: :error

  def normalize_level(nil), do: nil

  def normalize_level(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  def normalize_level(value), do: value

  @doc "Drops unrecognized levels, de-duplicates and sorts lowest first."
  def normalize_levels(levels) when is_list(levels) do
    set =
      levels
      |> Enum.reduce(MapSet.new(), fn
        level, acc when is_binary(level) -> MapSet.put(acc, String.trim(level))
        _, acc -> acc
      end)

    Enum.filter(@levels, &MapSet.member?(set, &1))
  end

  def normalize_levels(_), do: []

  @doc """
  Returns reasoning support for a role and stored model value:
  `{:selectable, levels}`, `{:fixed, level_or_nil}` or `:unknown`.
  """
  @spec support(atom(), term(), map() | nil) ::
          {:selectable, [String.t()]} | {:fixed, String.t() | nil} | :unknown
  def support(role, model_value, catalog \\ nil)

  def support(:planner, model_value, catalog) do
    selection = PlannerSelection.parse!(model_value)

    case selection do
      %{harness: "claude"} ->
        {:selectable, @claude_planner_levels}

      %{harness: "codex", model: model} when is_binary(model) ->
        entry = catalog_entry(catalog, "codex")

        case find_catalog_model(entry, model) do
          nil -> :unknown
          found -> support_from_levels(model_levels(found))
        end

      %{harness: "codex", model: nil} ->
        entry = catalog_entry(catalog, "codex")
        default_id = default_model_id(entry)

        with id when is_binary(id) <- default_id,
             found when is_map(found) <- find_catalog_model(entry, id) do
          support_from_levels(model_levels(found))
        else
          _ -> :unknown
        end

      %{harness: "agy"} ->
        {:selectable, @agy_planner_levels}

      %{harness: "pi", model: model} when is_binary(model) ->
        normalized = String.replace_prefix(model, "openrouter/", "")

        case support(:builder, normalized, catalog) do
          {:selectable, _} = supported -> supported
          {:fixed, _} = fixed -> fixed
          :unknown -> {:selectable, @pi_planner_levels}
        end

      %{harness: "pi"} ->
        {:selectable, @pi_planner_levels}

      _ ->
        :unknown
    end
  end

  def support(:utility, "openrouter/" <> id, catalog), do: support(:builder, id, catalog)

  def support(:conversation, model_value, catalog) do
    selection = PlannerSelection.parse!(model_value)

    if selection.harness in ["claude", "codex", "agy"] do
      support(:planner, model_value, catalog)
    else
      support(:builder, String.replace_prefix(to_string(model_value), "openrouter/", ""), catalog)
    end
  end

  def support(role, model_value, catalog)
      when role in [:builder, :reviewer, :utility, :decision, :vision, :judgement] do
    case Models.find(model_value) do
      nil ->
        case ModelCatalog.find_remote_model(model_value, catalog || ModelCatalog.snapshot()) do
          %{reasoning_levels: levels} when is_list(levels) and levels != [] ->
            support_from_levels(levels)

          _ ->
            :unknown
        end

      entry ->
        support_from_levels(Map.get(entry, :reasoning_levels, []))
    end
  end

  def support(_role, _model_value, _catalog), do: :unknown

  defp support_from_levels(levels) do
    case normalize_levels(levels) do
      [] -> :unknown
      [single] -> {:fixed, single}
      [_, _ | _] = list -> {:selectable, list}
    end
  end

  @doc "Clamps a level to a support descriptor."
  def clamp(nil, _support), do: nil

  def clamp(level, {:selectable, levels}) do
    normalized = normalize_levels(levels)

    cond do
      normalized == [] ->
        nil

      level in normalized ->
        level

      true ->
        index = Enum.find_index(@levels, &(&1 == level))

        below =
          if index == nil do
            []
          else
            Enum.filter(normalized, fn candidate ->
              candidate_index = Enum.find_index(@levels, &(&1 == candidate))
              candidate_index != nil and candidate_index < index
            end)
          end

        below
        |> List.last()
        |> case do
          nil -> List.first(normalized)
          result -> result
        end
    end
  end

  def clamp(_level, {:fixed, _fixed}), do: nil
  def clamp(level, :unknown), do: level
  def clamp(level, _other), do: level

  @doc """
  Applies the per-role write rules.

  `supplied_model` and `supplied_level` are `:absent` when not supplied in
  the request. Returns `{:ok, model, level}` or `{:error, field, message}`.
  """
  @spec resolve_write(
          atom(),
          String.t() | nil,
          String.t() | nil,
          term(),
          term(),
          map() | nil
        ) :: {:ok, String.t() | nil, String.t() | nil} | {:error, atom(), String.t()}
  def resolve_write(
        role,
        stored_model,
        stored_level,
        supplied_model,
        supplied_level,
        catalog \\ nil
      ) do
    model_supplied? = supplied_model != :absent
    level_supplied? = supplied_level != :absent

    if not model_supplied? and not level_supplied? do
      {:ok, stored_model, stored_level}
    else
      with {:ok, model} <- effective_model(role, stored_model, supplied_model),
           {:ok, level} <- supplied_level_value(role, stored_level, supplied_level) do
        apply_support(role, stored_model, stored_level, model, level, level_supplied?, catalog)
      end
    end
  end

  defp effective_model(_role, stored_model, :absent), do: {:ok, stored_model}

  defp effective_model(role, _stored_model, value) when is_binary(value) do
    trimmed = String.trim(value)

    cond do
      trimmed == "" -> {:error, role, "can't be blank"}
      value != trimmed and role == :planner -> {:ok, value}
      true -> {:ok, value}
    end
  end

  defp effective_model(role, _stored_model, _value), do: {:error, role, "is invalid"}

  defp supplied_level_value(_role, stored_level, :absent), do: {:ok, stored_level}

  defp supplied_level_value(role, _stored_level, value) do
    case parse_level(value) do
      {:ok, level} -> {:ok, level}
      :error -> {:error, reasoning_field(role), "is invalid"}
    end
  end

  defp apply_support(role, stored_model, stored_level, model, level, level_supplied?, catalog) do
    support = support(role, model, catalog)
    model_changed? = model != stored_model

    case support do
      {:selectable, _} ->
        {:ok, model, clamp(level, support)}

      {:fixed, _} ->
        {:ok, model, nil}

      :unknown ->
        if model_changed? do
          {:ok, model, nil}
        else
          cond do
            not level_supplied? ->
              {:ok, model, stored_level}

            level == nil ->
              {:ok, model, nil}

            level == stored_level ->
              {:ok, model, stored_level}

            true ->
              {:error, reasoning_field(role), "is not supported for this model"}
          end
        end
    end
  end

  def reasoning_field(:conversation), do: :conversation_reasoning
  def reasoning_field(:planner), do: :planner_reasoning
  def reasoning_field(:builder), do: :builder_reasoning
  def reasoning_field(:reviewer), do: :reviewer_reasoning
  def reasoning_field(:utility), do: :utility_reasoning

  def model_field(:conversation), do: :conversation_model
  def model_field(:planner), do: :planner
  def model_field(:builder), do: :builder
  def model_field(:reviewer), do: :reviewer
  def model_field(:utility), do: :utility

  defp catalog_entry(nil, harness) do
    ModelCatalog.snapshot() |> catalog_entry(harness)
  end

  defp catalog_entry(%{harnesses: harnesses}, harness) when is_map(harnesses) do
    entry = Map.get(harnesses, harness) || Map.get(harnesses, safe_atom(harness))
    normalize_entry(entry)
  end

  defp catalog_entry(%{"harnesses" => harnesses}, harness) when is_map(harnesses) do
    entry = Map.get(harnesses, harness) || Map.get(harnesses, safe_atom(harness))
    normalize_entry(entry)
  end

  defp catalog_entry(%{} = map, harness) do
    entry = Map.get(map, harness) || Map.get(map, safe_atom(harness))
    normalize_entry(entry)
  end

  defp catalog_entry(_other, _harness), do: %{models: [], default_model: nil}

  defp normalize_entry(entry) when is_map(entry) do
    %{
      models: entry[:models] || entry["models"] || [],
      default_model: entry[:default_model] || entry["default_model"]
    }
  end

  defp normalize_entry(_other), do: %{models: [], default_model: nil}

  defp find_catalog_model(entry, id) do
    Enum.find(entry.models, fn model ->
      model_id = model[:id] || model["id"]
      model_id == id
    end)
  end

  defp model_levels(model) do
    model[:reasoning_levels] || model["reasoning_levels"] || []
  end

  defp default_model_id(%{default_model: %{id: id}}) when is_binary(id), do: id
  defp default_model_id(%{default_model: %{"id" => id}}) when is_binary(id), do: id
  defp default_model_id(_), do: nil

  defp safe_atom(value) do
    try do
      String.to_existing_atom(value)
    rescue
      _ -> nil
    end
  end
end
