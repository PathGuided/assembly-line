defmodule FactoryHarnessUi.Models do
  @moduledoc """
  Canonical workhorse model catalog and curated defaults for Factory Harness UI.

  Curated workhorse entries, starter preferred picks, and role defaults are
  sourced from `FactoryHarnessUi.ModelRecommendations` (`priv/model_recommendations.json`,
  periodically refreshed from GitHub raw `main`).
  """

  alias FactoryHarnessUi.ModelRecommendations

  @type route :: :openrouter | :opencode_go | :subq
  @type tier :: :premium | :workhorse

  @type model_entry :: %{
          id: String.t(),
          name: String.t(),
          short_label: String.t(),
          badge: String.t(),
          tier: tier(),
          family: String.t() | nil,
          provider_pin: String.t() | nil,
          pi_selector: String.t(),
          route: route(),
          reasoning_levels: [String.t()],
          capabilities: %{
            vision: boolean(),
            tools: boolean(),
            structured_output: boolean()
          }
        }

  @alias_families %{
    "opus" => "opus",
    "sonnet" => "sonnet",
    "haiku" => "haiku",
    "claude" => "opus",
    "astra" => "gpt",
    "gpt" => "gpt",
    "codex" => "gpt",
    "neon" => "gemini",
    "gemini" => "gemini",
    "deepseek" => "deepseek",
    "ds" => "deepseek",
    "hy4" => "hy4",
    "mistral" => "mistral",
    "muse" => "muse",
    "qwen" => "qwen",
    "glm" => "glm"
  }

  @doc """
  Returns the curated standard pinned workhorse models in canonical order.
  """
  @spec standard() :: [model_entry()]
  def standard, do: ModelRecommendations.current().standard_workhorses

  @doc """
  Returns the curated first-run starter preferred model keys covering workhorse,
  vision, decision, judgement, and premium models.
  """
  @spec starter_preferred_models() :: [String.t()]
  def starter_preferred_models, do: ModelRecommendations.current().starter_preferred

  @doc """
  Returns the curated recommended System One decision models (used via
  OpenRouter's Decisions API for fast routing and structured judgments).
  """
  @spec recommended_decision_models() :: [String.t()]
  def recommended_decision_models, do: ModelRecommendations.current().recommended_decision_models

  @doc """
  Returns the default fast, low-cost General / Utility model ID used for
  one-shot background tasks such as handoff synthesis and PR copy drafting.
  """
  @spec default_utility_model() :: String.t()
  def default_utility_model, do: ModelRecommendations.current().role_defaults.utility

  @spec default_conversation_model() :: String.t()
  def default_conversation_model, do: ModelRecommendations.current().role_defaults.conversation

  @spec default_decision_model() :: String.t()
  def default_decision_model, do: ModelRecommendations.current().role_defaults.decision

  @spec default_vision_model() :: String.t()
  def default_vision_model, do: ModelRecommendations.current().role_defaults.vision

  @spec default_judgement_model() :: String.t()
  def default_judgement_model, do: ModelRecommendations.current().role_defaults.judgement

  @doc """
  Classifies a model ID or catalog descriptor as `:premium` or `:workhorse`.
  """
  @spec tier(term(), map() | nil) :: tier()
  def tier(model_or_id, catalog \\ nil)

  def tier(%{tier: t}, _catalog) when t in [:premium, :workhorse], do: t

  def tier(id, catalog) when is_binary(id) do
    trimmed = normalize_id(id)

    cond do
      trimmed == "" ->
        :workhorse

      entry = find(trimmed) ->
        entry.tier

      String.starts_with?(trimmed, ["claude:", "codex:", "agy:"]) ->
        :premium

      remote = lookup_remote(trimmed, catalog) ->
        remote.tier

      premium_heuristic?(trimmed) ->
        :premium

      true ->
        :workhorse
    end
  end

  def tier(_, _), do: :workhorse

  @doc """
  Returns the normalized family name for latest-version aliasing (e.g. `"opus"`, `"gemini"`, `"gpt"`).
  """
  @spec family(term()) :: String.t() | nil
  def family(id) when is_binary(id) do
    trimmed = id |> normalize_id() |> String.downcase()

    cond do
      entry = find(trimmed) -> entry.family
      String.contains?(trimmed, "opus") -> "opus"
      String.contains?(trimmed, "sonnet") -> "sonnet"
      String.contains?(trimmed, "haiku") -> "haiku"
      String.contains?(trimmed, "fable") -> "fable"
      String.contains?(trimmed, ["gpt-", "gpt5", "gpt6", "astra", "codex"]) -> "gpt"
      String.contains?(trimmed, ["gemini", "neon", "carbon", "helium", "argon", "hydrogen"]) -> "gemini"
      String.contains?(trimmed, "deepseek") -> "deepseek"
      String.contains?(trimmed, "hy4") -> "hy4"
      String.contains?(trimmed, "mistral") -> "mistral"
      String.contains?(trimmed, "muse") -> "muse"
      String.contains?(trimmed, "qwen") -> "qwen"
      String.contains?(trimmed, "glm") -> "glm"
      true -> nil
    end
  end

  def family(_), do: nil

  @doc """
  Returns capability flags (`vision`, `tools`, `structured_output`, `decisions`) for a model key.
  """
  @spec capabilities(term(), map() | nil) :: %{
          vision: boolean(),
          tools: boolean(),
          structured_output: boolean(),
          decisions: boolean()
        }
  def capabilities(id, catalog \\ nil)

  def capabilities(id, catalog) when is_binary(id) do
    trimmed = normalize_id(id)

    cond do
      entry = find(trimmed) ->
        Map.put_new(entry.capabilities, :decisions, false)

      remote = lookup_remote(trimmed, catalog) ->
        Map.put_new(remote.capabilities, :decisions, decision_model_slug?(trimmed))

      true ->
        lower = String.downcase(trimmed)
        decisions? = decision_model_slug?(trimmed)

        %{
          vision:
            String.contains?(lower, [
              "claude-opus",
              "claude-sonnet",
              "claude-haiku",
              "claude-3",
              "claude-4",
              "claude-5",
              "gemini",
              "gpt-4o",
              "gpt-5",
              "gpt-6",
              "liquid/d1",
              "subq-snap",
              "typesafe/jev",
              "vision",
              "-vl",
              "pixtral"
            ]),
          tools: not decisions?,
          structured_output: not decisions?,
          decisions: decisions?
        }
    end
  end

  def capabilities(_, _),
    do: %{vision: false, tools: false, structured_output: false, decisions: false}

  @spec supports_vision?(term(), map() | nil) :: boolean()
  def supports_vision?(id, catalog \\ nil), do: capabilities(id, catalog).vision == true

  @spec supports_tools?(term(), map() | nil) :: boolean()
  def supports_tools?(id, catalog \\ nil), do: capabilities(id, catalog).tools == true

  @doc """
  Returns true when `id` is a dedicated System One decision model served via
  OpenRouter's Decisions API (`POST /api/v1/decisions`).
  """
  @spec decision_model?(term(), map() | nil) :: boolean()
  def decision_model?(id, catalog \\ nil)

  def decision_model?(id, catalog) when is_binary(id) do
    trimmed = normalize_id(id)

    trimmed != "" and
      (trimmed in recommended_decision_models() or
         decision_model_slug?(trimmed) or
         Enum.any?(FactoryHarnessUi.ModelCatalog.openrouter_models(catalog || []), fn model ->
           model.key == trimmed and get_in(model, [:capabilities, :decisions]) == true
         end))
  end

  def decision_model?(_, _), do: false

  @doc false
  def decision_model_slug?(id) when is_binary(id) do
    lower = id |> normalize_id() |> String.downcase()

    Regex.match?(
      ~r{^(?:~)?(?:liquid/d1|subquadratic/subq-snap|typesafe/jev-|google/gemini-decision|openai/gpt-[^/]+-decisions|perplexity/.*decider|cloudflare/clef|cloudflare/clairic|microsoft/microsoft-decision|upstage/solar-decide|nvidia/.*-decision|celeris/.*-decision|parallel/decisions|nace-ai/drex|scaledown/classify|morph/prism|morph/reflex|levanto/sage|heygen/heygen-decision|antdigital/.*-decision)},
      lower
    )
  end

  def decision_model_slug?(_), do: false

  @doc """
  Resolves a short `@alias` (like `"opus"`, `"astra"`, `"neon"`, `"deepseek"`) to the
  latest matching model key, prioritizing `preferred_models` before falling back to
  the live catalog and curated defaults.
  """
  @spec resolve_alias(String.t(), [String.t()], map() | nil) :: {:ok, String.t()} | :error
  def resolve_alias(alias_name, preferred_models \\ [], catalog \\ nil)
      when is_binary(alias_name) do
    clean = alias_name |> String.trim() |> String.trim_leading("@") |> String.downcase()
    target_family = Map.get(@alias_families, clean, clean)

    candidates =
      (preferred_models || [])
      |> Enum.filter(&(family(&1) == target_family or String.downcase(&1) == clean))
      |> Enum.reject(&decision_model?(&1, catalog))
      |> sort_latest_keys()

    case candidates do
      [best | _] ->
        {:ok, best}

      [] ->
        remote_keys = all_remote_keys(catalog)

        starters =
          starter_preferred_models()
          |> Enum.filter(&(family(&1) == target_family))
          |> Enum.reject(&decision_model?(&1, catalog))

        curated_remote = Enum.find(starters, &(&1 in remote_keys))

        remote_match =
          curated_remote ||
            remote_keys
            |> Enum.reject(&variant_key?/1)
            |> Enum.filter(&(family(&1) == target_family))
            |> Enum.reject(&decision_model?(&1, catalog))
            |> sort_latest_keys()
            |> List.first()

        case remote_match do
          key when is_binary(key) ->
            {:ok, key}

          nil ->
            starters
            |> sort_latest_keys()
            |> case do
              [starter | _] -> {:ok, starter}
              [] -> :error
            end
        end
    end
  end

  defp normalize_id(id) do
    id
    |> String.trim()
    |> String.replace_prefix("pi:", "")
    |> String.replace_prefix("openrouter/", "")
  end

  defp lookup_remote(key, nil), do: FactoryHarnessUi.ModelCatalog.find_remote_model(key)
  defp lookup_remote(key, catalog), do: FactoryHarnessUi.ModelCatalog.find_remote_model(key, catalog)

  defp all_remote_keys(catalog) do
    catalog
    |> FactoryHarnessUi.ModelCatalog.all_remote_models()
    |> Enum.map(& &1.key)
  rescue
    _ -> []
  end

  defp variant_key?(key) when is_binary(key) do
    String.starts_with?(key, "~") or
      Regex.match?(~r/:(batch|tee|free|exacto|nitro|floor|extended)$/i, key)
  end

  defp sort_latest_keys(keys) do
    Enum.sort_by(
      keys,
      fn key ->
        slug =
          key
          |> String.split("/")
          |> List.last()
          |> to_string()
          |> String.split(":")
          |> List.first()
          |> to_string()

        # Ignore parameter counts (e.g. 120b, 35b, 32k) and 4+/8-digit dates.
        cleaned =
          slug
          |> String.replace(~r/(?:^|[-_.])a?\d+(?:\.\d+)?[bk](?=$|[-_.])/i, "")

        nums =
          ~r/(?:^|[-_.v])(\d+(?:\.\d+)*)/
          |> Regex.scan(cleaned)
          |> Enum.flat_map(fn [_, n] -> n |> String.split(".") |> Enum.map(&String.to_integer/1) end)
          |> Enum.reject(&(&1 >= 100))

        {nums, key}
      end,
      :desc
    )
  end

  defp premium_heuristic?(id) do
    lower = String.downcase(id)

    String.contains?(lower, [
      "claude-opus",
      "claude-sonnet",
      "gpt-5",
      "gpt-6",
      "o1",
      "o3",
      "gemini-2.5-pro",
      "gemini-3",
      "gemini-4",
      "pro",
      "opus",
      "sonnet"
    ]) and not String.contains?(lower, ["flash", "mini", "nano", "haiku", "lite"])
  end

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
      Enum.find(standard(), fn entry ->
        entry.id == trimmed or entry.pi_selector == trimmed
      end)
    end
  end

  def find(_), do: nil

  # The harness currently has only an OpenRouter transport. Keep direct models
  # in the catalog so saved selections remain recognizable.
  def harness_supported?(model, catalog \\ nil) do
    case find(model) do
      nil ->
        cond do
          not is_binary(model) ->
            false

          String.starts_with?(normalize_id(model), ["opencode-go/", "subq/"]) ->
            false

          direct_provider_key?(normalize_id(model)) ->
            false

          decision_model?(model, catalog) ->
            false

          true ->
            true
        end

      entry ->
        entry.route == :openrouter
    end
  end

  @doc """
  Returns true when `key` uses the `<provider>:<model_id>` direct registered
  provider format (excluding local CLI harnesses `claude`, `codex`, `agy`, `pi`
  and OpenRouter colon variants like `vendor/model:free`).
  """
  @spec direct_provider_key?(term()) :: boolean()
  def direct_provider_key?(key) when is_binary(key) do
    case String.split(key, ":", parts: 2) do
      [prefix, rest] when rest != "" ->
        prefix not in ["claude", "codex", "agy", "pi"] and
          not String.contains?(prefix, "/") and
          Regex.match?(~r/^[a-z][a-z0-9_-]*$/, prefix)

      _ ->
        false
    end
  end

  def direct_provider_key?(_), do: false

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
  Returns `[{label, id}]` select options for all standard models.
  If `current_value` is a non-blank custom model ID not already in the standard list,
  it is preserved at the end so existing saved threads never lose their selection.
  """
  @spec select_options(String.t() | nil) :: [{String.t(), String.t()}]
  def select_options(current_value \\ nil) do
    std = standard()
    base = Enum.map(std, fn entry -> {entry.short_label, entry.id} end)

    case current_value do
      value when is_binary(value) ->
        trimmed = String.trim(value)

        cond do
          trimmed == "" ->
            base

          Enum.any?(std, &(&1.id == trimmed)) ->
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

      direct_provider_key?(trimmed) ->
        trimmed
        |> String.split(":", parts: 2)
        |> List.last()
        |> String.split("/")
        |> List.last()
        |> String.slice(0, 24)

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
