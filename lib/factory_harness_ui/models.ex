defmodule FactoryHarnessUi.Models do
  @moduledoc """
  Canonical workhorse model catalog for Factory Harness UI.

  Lists the 5 officially supported standard pinned workhorse endpoints (4 OpenRouter
  single-provider pins plus the official first-party SubQ route) used consistently
  for both Builder and Reviewer selection and `factory-harness` provider pinning.
  """

  @type route :: :openrouter | :subq

  @type model_entry :: %{
          id: String.t(),
          name: String.t(),
          short_label: String.t(),
          badge: String.t(),
          provider_pin: String.t() | nil,
          pi_selector: String.t(),
          route: route(),
          reasoning_levels: [String.t()]
        }

  @standard_models [
    %{
      id: "tencent/hy4.1-flash",
      name: "Tencent HY4.1 Flash",
      short_label: "HY4.1 Flash",
      badge: "HY",
      provider_pin: "tencent/fp8",
      pi_selector: "openrouter-tencent/tencent/hy4.1-flash",
      route: :openrouter,
      reasoning_levels: ["none", "low", "medium", "high"]
    },
    %{
      id: "deepseek/deepseek-v4.1-flash-1214",
      name: "DeepSeek V4.1 Flash (1214)",
      short_label: "DeepSeek V4.1 Flash",
      badge: "DS",
      provider_pin: "pareto-inference/fp8",
      pi_selector: "openrouter-pareto/deepseek/deepseek-v4.1-flash-1214",
      route: :openrouter,
      reasoning_levels: ["none", "minimal", "low", "medium", "high", "max"]
    },
    %{
      id: "mistralai/mistral-5-nano",
      name: "Mistral 5 Nano",
      short_label: "Mistral 5 Nano",
      badge: "M5",
      provider_pin: "mistral/contributor",
      pi_selector: "openrouter-mistral-contributor/mistralai/mistral-5-nano",
      route: :openrouter,
      reasoning_levels: ["minimal", "low", "medium", "high", "max"]
    },
    %{
      id: "meta/muse-ember-1.1",
      name: "Meta Muse Ember 1.1",
      short_label: "Muse Ember 1.1",
      badge: "ME",
      provider_pin: "meta",
      pi_selector: "openrouter-meta/meta/muse-ember-1.1",
      route: :openrouter,
      reasoning_levels: ["minimal", "low", "medium", "high", "max"]
    },
    %{
      id: "subq/subq-savant-1.5",
      name: "SubQ Savant 1.5",
      short_label: "SubQ Savant 1.5",
      badge: "SQ",
      provider_pin: nil,
      pi_selector: "subq/subq-savant-1.5",
      route: :subq,
      reasoning_levels: ["minimal", "low", "medium", "high", "max"]
    }
  ]

  @doc """
  Returns the 5 standard pinned workhorse models in canonical order.
  """
  @spec standard() :: [model_entry()]
  def standard, do: @standard_models

  @doc """
  Returns the default fast, low-cost General / Utility model ID used for
  one-shot background tasks such as handoff synthesis and PR copy drafting.
  """
  @spec default_utility_model() :: String.t()
  def default_utility_model, do: "tencent/hy4.1-flash"

  @doc """
  Finds a standard model entry by its `id` or `pi_selector`.
  Returns `nil` for unknown, blank, or non-string values.
  """
  @spec find(term()) :: model_entry() | nil
  def find(id_or_selector) when is_binary(id_or_selector) do
    trimmed = String.trim(id_or_selector)

    if trimmed == "" do
      nil
    else
      Enum.find(@standard_models, fn entry ->
        entry.id == trimmed or entry.pi_selector == trimmed
      end)
    end
  end

  def find(_), do: nil

  # The harness currently has only an OpenRouter transport. Keep direct models
  # in the catalog so saved selections remain recognizable.
  def harness_supported?(model) do
    case find(model) do
      nil -> true
      entry -> entry.route == :openrouter
    end
  end

  def harness_id(model) do
    case find(model) do
      nil -> model
      entry -> entry.id
    end
  end

  @doc """
  Returns the pinned OpenRouter provider tag for `id_or_selector`, or `nil`
  when the model uses a direct route (e.g. SubQ) or is a custom unpinned model.
  """
  @spec provider_pin(term()) :: String.t() | nil
  def provider_pin(id_or_selector) do
    case find(id_or_selector) do
      %{provider_pin: pin} -> pin
      nil -> nil
    end
  end

  @doc """
  Returns `[{label, id}]` select options for all 5 standard models.
  If `current_value` is a non-blank custom model ID not already in the standard list,
  it is preserved at the end so existing saved threads never lose their selection.
  """
  @spec select_options(String.t() | nil) :: [{String.t(), String.t()}]
  def select_options(current_value \\ nil) do
    base = Enum.map(@standard_models, fn entry -> {entry.short_label, entry.id} end)

    case current_value do
      value when is_binary(value) ->
        trimmed = String.trim(value)

        cond do
          trimmed == "" ->
            base

          Enum.any?(@standard_models, &(&1.id == trimmed)) ->
            base

          true ->
            base ++ [{display_name(trimmed), trimmed}]
        end

      _ ->
        base
    end
  end

  @doc """
  Returns a concise human-readable display label for a model ID or Pi selector.
  """
  @spec display_name(term()) :: String.t()
  def display_name(nil), do: "—"
  def display_name(""), do: "—"

  def display_name(id_or_selector) when is_binary(id_or_selector) do
    trimmed = String.trim(id_or_selector)
    selection = FactoryHarnessUi.PlannerSelection.parse!(trimmed)
    planner_model = planner_model_part(selection, trimmed)

    cond do
      trimmed == "" ->
        "—"

      planner_model != nil ->
        planner_display_name(planner_model)

      entry = find(trimmed) ->
        entry.short_label

      true ->
        trimmed
        |> String.split("/")
        |> List.last()
        |> String.slice(0, 24)
    end
  end

  def display_name(_), do: "—"

  @doc """
  Returns the 2-character compact badge for a model ID, Pi selector, or planner CLI.
  """
  @spec short_badge(term()) :: String.t()
  def short_badge("claude"), do: "CC"
  def short_badge("codex"), do: "CX"
  def short_badge("agy"), do: "AG"
  def short_badge("pi"), do: "PI"

  def short_badge(id_or_selector) when is_binary(id_or_selector) do
    selection = FactoryHarnessUi.PlannerSelection.parse!(id_or_selector)

    cond do
      selection.model != nil and
          FactoryHarnessUi.PlannerSelection.known_harness?(selection.harness) ->
        # Planner values badge by their model's monogram (e.g. claude:opus -> OP).
        trimmed = String.trim(id_or_selector)
        planner_model = planner_model_part(selection, trimmed)

        case find(planner_model) do
          %{badge: badge} -> badge
          _ -> fallback_badge(planner_display_name(planner_model))
        end

      true ->
        case find(id_or_selector) do
          %{badge: badge} ->
            badge

          nil ->
            fallback_badge(display_name(id_or_selector))
        end
    end
  end

  def short_badge(_), do: "AI"

  # Returns the model part when `trimmed` is a planner selection with a
  # model (e.g. "claude:opus" -> "opus", "pi:openrouter/x/y" -> "x/y"),
  # else nil. For pi the openrouter/ prefix is stripped so standard
  # workhorse presets resolve through find/1.
  defp planner_model_part(%{harness: "pi", model: model}, _trimmed) when is_binary(model) do
    String.replace_prefix(model, "openrouter/", "")
  end

  defp planner_model_part(%{harness: harness, model: model}, _trimmed)
       when is_binary(model) and harness in ["claude", "codex", "agy"] do
    model
  end

  defp planner_model_part(_selection, _trimmed), do: nil

  defp planner_display_name(model) when is_binary(model) do
    case find(model) do
      %{short_label: label} ->
        label

      nil ->
        model
        |> String.split("/")
        |> List.last()
        |> String.slice(0, 24)
    end
  end

  defp fallback_badge("—"), do: "AI"

  defp fallback_badge(label) do
    words =
      label
      |> String.replace(~r/[^A-Za-z0-9\s-]/u, " ")
      |> String.split(~r/[\s-]+/, trim: true)

    case words do
      [] ->
        "AI"

      [single] ->
        single |> String.slice(0, 2) |> String.upcase()

      [first, second | _] ->
        (String.first(first) <> String.first(second)) |> String.upcase()
    end
  end
end
