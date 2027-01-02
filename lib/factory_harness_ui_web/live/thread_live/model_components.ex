defmodule FactoryHarnessUiWeb.ThreadLive.ModelComponents do
  @moduledoc """
  Models page and per-role model/reasoning control.
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUi.{
    Credentials,
    ModelCatalog,
    ModelFreshness,
    ModelPreferences,
    ModelRecommendations,
    Models,
    PlannerSelection,
    Reasoning,
    UtilityModel,
    Workspaces
  }

  alias FactoryHarnessUiWeb.ThreadLive.Helpers

  @work_roles [:conversation, :planner, :builder, :reviewer]
  @system_roles [:decision, :vision, :utility]
  @roles @work_roles ++ @system_roles

  # --- Public view-model helpers (also used by ThreadLive) ---

  def roles, do: @roles
  def work_roles, do: @work_roles
  def system_roles, do: @system_roles

  def level_label("none"), do: "Off"
  def level_label("minimal"), do: "Min"
  def level_label("low"), do: "Low"
  def level_label("medium"), do: "Med"
  def level_label("high"), do: "High"
  def level_label("xhigh"), do: "Extra high"
  def level_label("max"), do: "Max"
  def level_label(other) when is_binary(other), do: String.capitalize(other)
  def level_label(_), do: ""

  def full_level_label("none"), do: "Off"
  def full_level_label("minimal"), do: "Minimal"
  def full_level_label("low"), do: "Low"
  def full_level_label("medium"), do: "Medium"
  def full_level_label("high"), do: "High"
  def full_level_label("xhigh"), do: "Extra high"
  def full_level_label("max"), do: "Max"
  def full_level_label(other) when is_binary(other), do: String.capitalize(other)
  def full_level_label(_), do: ""

  def default_control_view(role, preferred_models, catalog) do
    offered =
      preferred_models
      |> Enum.map(fn key -> offered_value(role, key) end)
      |> Enum.reject(&is_nil/1)

    if Enum.any?(offered, fn value -> availability(role, value, catalog).available? end) do
      "preferred"
    else
      "all"
    end
  end

  def offered_value(:planner, key), do: ModelPreferences.planner_value(key)

  def offered_value(:conversation, key), do: key

  def offered_value(role, key)
      when role in [:builder, :reviewer, :utility, :decision, :vision, :judgement] do
    if ModelPreferences.cli_key?(key), do: nil, else: key
  end

  def availability(role, value, catalog) do
    cond do
      role in [:conversation, :vision, :utility] and Models.decision_model?(value, catalog) ->
        %{available?: false, reason: :unavailable}

      role in [:builder, :reviewer] and not Models.harness_supported?(value, catalog) ->
        %{available?: false, reason: :unavailable}

      role in [:utility, :decision, :vision, :judgement] and
          not UtilityModel.supported_model?(value) ->
        %{available?: false, reason: :unavailable}

      role == :conversation ->
        if UtilityModel.supported_model?(value) or PlannerSelection.validate(value) == :ok,
          do: %{available?: true},
          else: %{available?: false, reason: :unavailable}

      role == :planner ->
        selection = PlannerSelection.parse!(value)

        case selection.harness do
          harness when harness in ["claude", "codex", "agy"] ->
            if installed?(catalog, harness) do
              %{
                available?: true,
                not_in_list?: cli_not_in_list?(catalog, harness, selection.model)
              }
            else
              %{available?: false, reason: :not_installed}
            end

          "pi" ->
            case selection.model do
              "openrouter/" <> id ->
                if Models.harness_supported?(id, catalog),
                  do: pi_availability(catalog),
                  else: %{available?: false, reason: :unavailable}

              _ ->
                pi_availability(catalog)
            end

          _ ->
            %{available?: true}
        end

      role in [:builder, :reviewer] ->
        %{available?: true}

      true ->
        %{available?: true}
    end
  end

  def installed?(catalog, harness) do
    entry = Helpers.model_catalog_entry(catalog || %{}, harness)
    entry[:installed] != false
  end

  defp pi_availability(catalog) do
    if pi_installed?(catalog),
      do: %{available?: true, not_in_list?: false},
      else: %{available?: false, reason: :not_installed}
  end

  def pi_installed?(catalog) do
    case catalog do
      %{pi_installed: true} -> true
      %{"pi_installed" => true} -> true
      _ -> false
    end
  end

  def cli_not_in_list?(_catalog, _harness, nil), do: false

  def cli_not_in_list?(catalog, harness, model_id) when is_binary(model_id) do
    entry = Helpers.model_catalog_entry(catalog || %{}, harness)

    models =
      entry[:models] ||
        entry["models"] ||
        []

    not Enum.any?(models, fn model ->
      (model[:id] || model["id"]) == model_id
    end)
  end

  def canonical_key(value) do
    case ModelPreferences.key(value) do
      {:ok, key} -> key
      _ -> nil
    end
  end

  def openrouter_missing_key?(statuses) when is_list(statuses) and statuses != [] do
    status =
      Enum.find(statuses, fn s ->
        provider = Map.get(s, :provider) || Map.get(s, "provider")
        provider in [:openrouter, "openrouter"]
      end)

    case status do
      nil ->
        false

      s ->
        not (Map.get(s, :connected) == true or Map.get(s, "connected") == true)
    end
  end

  def openrouter_missing_key?(_), do: false

  def is_workhorse_value?(:planner, value) do
    PlannerSelection.parse!(value).harness == "pi"
  end

  def is_workhorse_value?(role, _value) when role in [:builder, :reviewer, :utility], do: true
  def is_workhorse_value?(_, _), do: false

  def default_role_labels(workspace) do
    roles = [
      {"Conversation", Workspaces.effective_conversation_model(workspace)},
      {"Planner", workspace.default_planner},
      {"Builder", workspace.default_builder},
      {"Reviewer", workspace.default_reviewer},
      {"Decision", Workspaces.effective_decision_model(workspace)},
      {"Vision", Workspaces.effective_vision_model(workspace)},
      {"Utility", Workspaces.effective_utility_model(workspace)}
    ]

    Enum.reduce(roles, %{}, fn {label, value}, acc ->
      case canonical_key(value) do
        nil -> acc
        key -> Map.update(acc, key, [label], fn list -> Enum.uniq(list ++ [label]) end)
      end
    end)
  end

  # --- Models page rows/search ---

  def workspace_models_list(catalog, preferred_models, credential_statuses, extra_keys \\ []) do
    pref_set = MapSet.new(preferred_models)
    catalog = catalog || %{}
    missing_key? = openrouter_missing_key?(credential_statuses)

    standard =
      Enum.map(Models.standard(), fn entry ->
        %{
          key: entry.id,
          value: entry.id,
          id: entry.id,
          label: entry.name,
          tier: entry.tier,
          family: entry.family,
          capabilities: entry.capabilities,
          harness: :workhorse,
          harness_name: if(entry.route == :subq, do: "SubQ", else: "OpenRouter"),
          harness_id: if(entry.route == :subq, do: "subq", else: "openrouter"),
          kind: :workhorse,
          group: :standard,
          manifest_entry: entry
        }
      end)

    remote_gateway =
      ModelCatalog.all_remote_models(catalog)
      |> Enum.map(fn m ->
        prov_id = normalize_provider_id(m.provider)
        prov_name = provider_display_name(prov_id, Map.get(m, :provider_name))

        %{
          key: m.key,
          value: m.key,
          id: m.id,
          label: m.display_name,
          tier: m.tier,
          family: m.family,
          capabilities: m.capabilities,
          reasoning_levels: Map.get(m, :reasoning_levels, []),
          context_length: m.context_length,
          pricing_per_1m: m.pricing_per_1m,
          harness: if(prov_id == "opencode_go", do: :opencode_go, else: :workhorse),
          harness_name: prov_name,
          harness_id: prov_id,
          kind: :workhorse,
          group: :remote
        }
      end)

    cli =
      for harness <- ["claude", "codex", "agy"],
          entry = Helpers.model_catalog_entry(catalog, harness),
          model <- entry[:models] || [],
          model_id = model[:id] || model["id"],
          is_binary(model_id) do
        value = PlannerSelection.build(harness, model_id)

        %{
          key: canonical_key(value) || value,
          value: value,
          id: model_id,
          label: model[:label] || model["label"] || model_id,
          tier: :premium,
          family: Models.family(model_id),
          capabilities: Models.capabilities(model_id, catalog),
          harness: String.to_atom(harness),
          harness_name: PlannerSelection.harness_name(harness),
          harness_id: harness,
          kind: :cli,
          group: :cli
        }
      end

    known_keys = MapSet.new(Enum.map(standard ++ remote_gateway ++ cli, & &1.key))

    extra_rows =
      (preferred_models ++ extra_keys)
      |> Enum.reject(&MapSet.member?(known_keys, &1))
      |> Enum.map(fn key ->
        if ModelPreferences.cli_key?(key) do
          selection = PlannerSelection.parse!(key)
          harness = selection.harness

          %{
            key: key,
            value: key,
            id: selection.model || key,
            label: Helpers.planner_label(key),
            tier: :premium,
            family: Models.family(selection.model || key),
            capabilities: Models.capabilities(key, catalog),
            harness: String.to_atom(harness),
            harness_name: PlannerSelection.harness_name(harness),
            harness_id: harness,
            kind: :cli,
            group: :starred_cli
          }
        else
          {prov_id, prov_name, model_id} = parse_workhorse_provider(key, catalog)

          %{
            key: key,
            value: key,
            id: model_id,
            label: Models.display_name(key),
            tier: Models.tier(key, catalog),
            family: Models.family(key),
            capabilities: Models.capabilities(key, catalog),
            harness: if(prov_id == "opencode_go", do: :opencode_go, else: :workhorse),
            harness_name: prov_name,
            harness_id: prov_id,
            kind: :workhorse,
            group: :starred_workhorse
          }
        end
      end)

    connected_providers = connected_provider_set(credential_statuses, catalog)

    (standard ++ cli ++ extra_rows ++ remote_gateway)
    |> Enum.uniq_by(& &1.key)
    |> Enum.map(fn row ->
      row =
        row
        |> Map.put(:preferred?, MapSet.member?(pref_set, row.key))
        |> Map.put(:search_text, row_search_text(row))

      case row.kind do
        :cli ->
          availability = availability(:planner, row.value, catalog)

          row
          |> Map.put(:not_installed?, availability[:reason] == :not_installed)
          |> Map.put(:unavailable?, false)
          |> Map.put(
            :not_in_list?,
            availability[:not_in_list?] == true or row.group == :starred_cli
          )
          |> Map.put(:missing_key?, false)

        :workhorse ->
          unsupported? = not Models.harness_supported?(row.value, catalog)
          utility_ok? = UtilityModel.supported_model?(row.value)

          row_missing_key? =
            cond do
              row.harness_id == "openrouter" ->
                missing_key?

              MapSet.member?(connected_providers, row.harness_id) ->
                false

              Map.has_key?(ModelCatalog.registered_providers(catalog), row.harness_id) ->
                true

              row.harness_id in ["opencode_go", "deepseek", "subq"] ->
                provider_status_missing?(credential_statuses, row.harness_id)

              true ->
                false
            end

          row
          |> Map.put(:not_installed?, false)
          |> Map.put(:unavailable?, unsupported?)
          |> Map.put(:utility_supported?, utility_ok?)
          |> Map.put(:not_in_list?, false)
          |> Map.put(:missing_key?, row_missing_key?)
      end
    end)
  end

  defp normalize_provider_id(:opencode_go), do: "opencode_go"
  defp normalize_provider_id("opencode-go"), do: "opencode_go"
  defp normalize_provider_id(p) when is_atom(p), do: Atom.to_string(p)
  defp normalize_provider_id(p) when is_binary(p), do: String.downcase(p)
  defp normalize_provider_id(_), do: "openrouter"

  defp provider_display_name(_prov_id, name) when is_binary(name) and name != "", do: name
  defp provider_display_name("openrouter", _), do: "OpenRouter"
  defp provider_display_name("opencode_go", _), do: "OpenCode Go"
  defp provider_display_name("deepseek", _), do: "DeepSeek"
  defp provider_display_name("subq", _), do: "SubQ"

  defp provider_display_name(prov_id, _) do
    Credentials.provider_info(prov_id).name
  rescue
    _ -> prov_id
  end

  defp parse_workhorse_provider(key, catalog) do
    cond do
      String.starts_with?(key, "opencode-go/") ->
        {"opencode_go", "OpenCode Go", String.replace_prefix(key, "opencode-go/", "")}

      String.starts_with?(key, "subq/") ->
        {"subq", "SubQ", key}

      Models.direct_provider_key?(key) ->
        [prov_id, model_id] = String.split(key, ":", parts: 2)
        reg = Map.get(ModelCatalog.registered_providers(catalog), prov_id)
        prov_name = provider_display_name(prov_id, reg && Map.get(reg, :name))
        {prov_id, prov_name, model_id}

      true ->
        {"openrouter", "OpenRouter", key}
    end
  end

  defp connected_provider_set(credential_statuses, catalog) do
    from_creds =
      (credential_statuses || [])
      |> Enum.filter(fn s ->
        Map.get(s, :connected) == true or Map.get(s, "connected") == true
      end)
      |> Enum.map(fn s ->
        normalize_provider_id(Map.get(s, :provider) || Map.get(s, "provider"))
      end)

    from_catalog =
      catalog
      |> ModelCatalog.registered_providers()
      |> Enum.filter(fn {_id, entry} ->
        entry.connected and Map.get(entry, :has_api_key?, true)
      end)
      |> Enum.map(fn {id, _} -> normalize_provider_id(id) end)

    MapSet.new(from_creds ++ from_catalog)
  end

  defp provider_status_missing?(statuses, prov_id) when is_list(statuses) and statuses != [] do
    case Enum.find(statuses, fn s ->
           normalize_provider_id(Map.get(s, :provider) || Map.get(s, "provider")) == prov_id
         end) do
      nil -> false
      s -> not (Map.get(s, :connected) == true or Map.get(s, "connected") == true)
    end
  end

  defp provider_status_missing?(_, _), do: false

  defp row_search_text(row) do
    [row.label, row.id, row.value, row.harness_name, row.harness_id]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
    |> String.downcase()
  end

  def filter_rows(rows, query, filter \\ "all") do
    by_chip =
      case filter do
        "all" -> rows
        "" -> rows
        nil -> rows
        "preferred" -> Enum.filter(rows, &(&1.preferred? == true))
        "premium" -> Enum.filter(rows, &(&1.tier == :premium))
        "workhorse" -> Enum.filter(rows, &(&1.tier != :premium))
        "vision" -> Enum.filter(rows, &(get_in(&1, [:capabilities, :vision]) == true))
        "decisions" -> Enum.filter(rows, &(get_in(&1, [:capabilities, :decisions]) == true))
        "cli" -> Enum.filter(rows, &(&1.kind == :cli))
        provider_id -> Enum.filter(rows, &(&1.harness_id == provider_id))
      end

    trimmed = query |> to_string() |> String.trim() |> String.downcase()

    if trimmed == "" do
      by_chip
    else
      Enum.filter(by_chip, fn row -> String.contains?(row.search_text, trimmed) end)
    end
  end

  @variant_level_regex ~r/^(.+?)\s+\((Off|None|Minimal|Min|Low|Medium|Med|High|XHigh|Extra High|Max)\)$/i
  @variant_level_order %{
    "off" => 0,
    "none" => 0,
    "minimal" => 1,
    "min" => 1,
    "low" => 2,
    "medium" => 3,
    "med" => 3,
    "high" => 4,
    "xhigh" => 5,
    "extra high" => 5,
    "max" => 6
  }

  @doc """
  Groups catalog rows that share `{harness_id, base_label}` across reasoning/level
  variants (for example `Gemini Neon (Low)`, `(Medium)`, `(High)`, `(XHigh)`) into
  a single row with ordered, individually star-able `variants`.
  """
  def group_catalog_rows(rows) when is_list(rows) do
    annotated =
      Enum.with_index(rows, fn row, idx ->
        case parse_variant_label(row.label) do
          {:ok, base_label, level_key, level_label} ->
            {idx, {:group, row.harness_id, base_label}, row, level_key, level_label}

          :none ->
            {idx, {:single, idx}, row, nil, nil}
        end
      end)

    grouped = Enum.group_by(annotated, &elem(&1, 1))

    grouped
    |> Enum.map(fn
      {{:single, _}, [{idx, _, row, _, _}]} ->
        {idx, Map.put(row, :grouped?, false)}

      {{:group, _harness_id, _base_label}, [{idx, _, row, _, _}]} ->
        {idx, Map.put(row, :grouped?, false)}

      {{:group, _harness_id, base_label}, members} ->
        first_idx = members |> Enum.map(&elem(&1, 0)) |> Enum.min()

        variants =
          members
          |> Enum.sort_by(fn {idx, _, _, level_key, _} ->
            {Map.get(@variant_level_order, level_key, 99), idx}
          end)
          |> Enum.map(fn {_, _, row, level_key, level_label} ->
            %{
              level_key: level_key,
              level_label: level_label,
              key: row.key,
              value: row.value,
              id: row.id,
              label: row.label,
              preferred?: row.preferred?,
              row: row
            }
          end)

        primary =
          Enum.find(variants, & &1.preferred?) ||
            Enum.find(variants, &(&1.level_key == "high")) ||
            Enum.find(variants, &(&1.level_key == "medium")) ||
            hd(variants)

        first_level = hd(variants).level_label
        last_level = List.last(variants).level_label

        range =
          if first_level == last_level, do: first_level, else: "#{first_level}–#{last_level}"

        merged =
          primary.row
          |> Map.put(:label, base_label)
          |> Map.put(:grouped?, true)
          |> Map.put(:variants, variants)
          |> Map.put(:preferred?, Enum.any?(variants, & &1.preferred?))
          |> Map.put(:reasoning_range, range)
          |> Map.put(:not_installed?, Enum.all?(variants, & &1.row.not_installed?))
          |> Map.put(:missing_key?, Enum.all?(variants, & &1.row.missing_key?))
          |> Map.put(:unavailable?, Enum.all?(variants, & &1.row.unavailable?))
          |> Map.put(:not_in_list?, Enum.all?(variants, & &1.row.not_in_list?))

        {first_idx, merged}
    end)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
  end

  defp parse_variant_label(label) when is_binary(label) do
    case Regex.run(@variant_level_regex, String.trim(label)) do
      [_, base, raw_level] ->
        norm = String.downcase(raw_level)

        short =
          case norm do
            "off" -> "Off"
            "none" -> "Off"
            "minimal" -> "Min"
            "min" -> "Min"
            "low" -> "Low"
            "medium" -> "Med"
            "med" -> "Med"
            "high" -> "High"
            "xhigh" -> "XHigh"
            "extra high" -> "XHigh"
            "max" -> "Max"
            _ -> raw_level
          end

        {:ok, String.trim(base), norm, short}

      _ ->
        :none
    end
  end

  defp parse_variant_label(_), do: :none

  defp group_role_labels(row, default_roles) do
    if Map.get(row, :grouped?) do
      row.variants
      |> Enum.flat_map(fn v ->
        Map.get(default_roles, v.key, [])
        |> Enum.map(&"#{&1} (#{v.level_label})")
      end)
      |> Enum.uniq()
    else
      Map.get(default_roles, row.key, [])
    end
  end

  @provider_chip_order %{
    "claude" => 0,
    "codex" => 1,
    "agy" => 2,
    "openrouter" => 3,
    "opencode_go" => 4
  }

  @core_provider_chips [
    {"openrouter", "OpenRouter"},
    {"opencode_go", "OpenCode Go"}
  ]

  def build_provider_chips(rows) when is_list(rows) do
    grouped_by_provider =
      rows
      |> group_catalog_rows()
      |> Enum.group_by(& &1.harness_id)

    present =
      Map.new(grouped_by_provider, fn {prov_id, prov_rows} ->
        first = hd(prov_rows)
        {prov_id, "#{first.harness_name} (#{length(prov_rows)})"}
      end)

    merged =
      Enum.reduce(@core_provider_chips, present, fn {prov_id, label}, acc ->
        Map.put_new(acc, prov_id, label)
      end)

    merged
    |> Enum.sort_by(fn {prov_id, label} ->
      {Map.get(@provider_chip_order, prov_id, 100), String.downcase(label)}
    end)
  end

  defp format_context(n) when is_integer(n) and n >= 1_000_000,
    do: "#{Float.round(n / 1_000_000, 1)}M ctx"

  defp format_context(n) when is_integer(n) and n >= 1_000, do: "#{div(n, 1_000)}k ctx"
  defp format_context(_), do: nil

  defp format_price(%{prompt_usd: p, completion_usd: c}) when is_number(p) and is_number(c) do
    "$#{format_usd(p)} / $#{format_usd(c)}"
  end

  defp format_price(_), do: nil

  defp format_usd(v) when v < 1.0, do: :erlang.float_to_binary(v * 1.0, decimals: 2)
  defp format_usd(v), do: :erlang.float_to_binary(v * 1.0, decimals: 2)

  def reasoning_summary(row) do
    case row.kind do
      :workhorse ->
        case Models.find(row.value) do
          %{reasoning_levels: levels} ->
            range_label(level_choices_from(levels))

          _ ->
            case Map.get(row, :reasoning_levels, []) do
              levels when is_list(levels) and levels != [] ->
                range_label(level_choices_from(levels))

              _ ->
                "Unknown"
            end
        end

      :cli ->
        selection = PlannerSelection.parse!(row.value)

        cond do
          selection.harness == "claude" ->
            "Low–Max"

          selection.harness == "agy" ->
            "None–Max"

          selection.harness == "pi" ->
            "None–Max"

          true ->
            # Codex levels are read from the cached model; row already carries label only.
            "See model"
        end

      _ ->
        "Unknown"
    end
  end

  defp range_label([]), do: "Unknown"
  defp range_label([single]), do: "Fixed · #{level_label(single)}"

  defp range_label([first | _] = levels),
    do: "#{level_label(first)}–#{level_label(List.last(levels))}"

  defp level_choices_from(levels) do
    Reasoning.normalize_levels(levels)
  end

  # --- Control option building ---

  def control_options(
        role,
        view,
        current_value,
        catalog,
        preferred_models,
        credential_statuses,
        search
      ) do
    pref_set = MapSet.new(preferred_models)
    catalog = catalog || %{}
    preferred_models = Enum.reject(preferred_models, &Models.decision_model?(&1, catalog))

    options =
      case {role, view} do
        {:planner, "preferred"} ->
          preferred_options(
            :planner,
            current_value,
            catalog,
            preferred_models,
            pref_set,
            credential_statuses
          )

        {:planner, _} ->
          all_planner_options(
            current_value,
            catalog,
            preferred_models,
            pref_set,
            credential_statuses
          )

        {role, "preferred"} when role in [:conversation, :builder, :reviewer] ->
          preferred_options(
            role,
            current_value,
            catalog,
            preferred_models,
            pref_set,
            credential_statuses
          )

        {role, _} when role in [:conversation, :builder, :reviewer] ->
          all_workhorse_options(
            role,
            current_value,
            catalog,
            preferred_models,
            pref_set,
            credential_statuses
          )
      end

    options =
      if view == "all" do
        filter_options(options, search)
      else
        options
      end

    options
  end

  defp preferred_options(
         role,
         current_value,
         catalog,
         preferred_models,
         pref_set,
         credential_statuses
       ) do
    offered =
      preferred_models
      |> Enum.map(fn key -> offered_value(role, key) end)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    options =
      Enum.map(offered, fn value ->
        option_for_value(role, value, catalog, pref_set, credential_statuses, current_value)
      end)

    options =
      if Enum.any?(options, &(&1.value == current_value)) do
        options
      else
        option_for_value(
          role,
          current_value,
          catalog,
          pref_set,
          credential_statuses,
          current_value
        )
        |> List.wrap()
        |> then(&(options ++ &1))
      end

    if role == :planner do
      options ++ [other_option(catalog, current_value)]
    else
      options
    end
  end

  defp all_planner_options(
         current_value,
         catalog,
         preferred_models,
         pref_set,
         credential_statuses
       ) do
    groups = ModelCatalog.menu_groups(current_value, catalog)

    from_menu =
      Enum.flat_map(groups, fn group ->
        Enum.map(group.options, fn opt ->
          if opt[:other] do
            other_option(catalog, current_value)
            |> Map.put(:group_heading, group.heading)
          else
            option =
              option_for_value(
                :planner,
                opt.value,
                catalog,
                pref_set,
                credential_statuses,
                current_value
              )

            option =
              option
              |> Map.put(:group_heading, group.heading)
              |> Map.put(:not_in_list?, option.not_in_list? or opt.missing == true)
              |> Map.put(
                :not_installed?,
                option.not_installed? or opt.not_installed == true or group.installed == false
              )

            if opt[:default] and option.label == option.id do
              %{option | label: opt.label}
            else
              option
            end
          end
        end)
      end)

    existing_values = MapSet.new(Enum.map(from_menu, & &1.value))

    starred_extras =
      preferred_models
      |> Enum.map(fn key -> offered_value(:planner, key) end)
      |> Enum.reject(&is_nil/1)
      |> Enum.reject(&MapSet.member?(existing_values, &1))
      |> Enum.map(fn value ->
        option_for_value(:planner, value, catalog, pref_set, credential_statuses, current_value)
      end)

    options =
      (from_menu ++ starred_extras)
      |> Enum.uniq_by(& &1.value)

    options =
      if current_value != nil and not Enum.any?(options, &(&1.value == current_value)) do
        options ++
          [
            option_for_value(
              :planner,
              current_value,
              catalog,
              pref_set,
              credential_statuses,
              current_value
            )
          ]
      else
        options
      end

    options
    |> Enum.reject(&(&1.other? == true))
    |> then(&(&1 ++ [other_option(catalog, current_value)]))
  end

  defp all_workhorse_options(
         role,
         current_value,
         catalog,
         preferred_models,
         pref_set,
         credential_statuses
       ) do
    standard =
      Enum.map(Models.standard(), fn entry ->
        option_for_value(role, entry.id, catalog, pref_set, credential_statuses, current_value)
        |> Map.put(:label, entry.name)
        |> Map.put(:group_heading, "Workhorse")
      end)

    standard_values = MapSet.new(Enum.map(standard, & &1.value))

    starred =
      preferred_models
      |> Enum.reject(&ModelPreferences.cli_key?/1)
      |> Enum.reject(&MapSet.member?(standard_values, &1))
      |> Enum.map(fn key ->
        option_for_value(role, key, catalog, pref_set, credential_statuses, current_value)
      end)

    options = Enum.uniq_by(standard ++ starred, & &1.value)

    options =
      if current_value != nil and not Enum.any?(options, &(&1.value == current_value)) do
        options ++
          [
            option_for_value(
              role,
              current_value,
              catalog,
              pref_set,
              credential_statuses,
              current_value
            )
          ]
      else
        options
      end

    Enum.sort_by(options, fn option -> if option.preferred?, do: 0, else: 1 end)
  end

  defp option_for_value(role, value, catalog, pref_set, credential_statuses, current_value) do
    key = canonical_key(value)
    availability = availability(role, value, catalog)
    selection = PlannerSelection.parse!(value)

    {label, detail, kind} =
      cond do
        role == :planner and selection.harness in ["claude", "codex", "agy"] ->
          model_label = Helpers.planner_model_label(value, catalog)

          detail =
            PlannerSelection.harness_name(selection.harness) <>
              if selection.model, do: " · " <> selection.model, else: ""

          {model_label, detail, :cli}

        role == :planner ->
          model_label = Helpers.planner_model_label(value, catalog)
          tail = String.replace_prefix(selection.model || "", "openrouter/", "")
          {model_label, tail, :workhorse}

        true ->
          label =
            case Models.find(value) do
              %{name: name} when is_binary(name) -> name
              _ -> Models.display_name(value)
            end

          {label, value, :workhorse}
      end

    missing_key? = kind == :workhorse and openrouter_missing_key?(credential_statuses)

    %{
      key: key,
      value: value,
      id: selection.model || value,
      label: label,
      detail: detail,
      harness: selection.harness,
      kind: kind,
      group_heading: nil,
      preferred?: key != nil and MapSet.member?(pref_set, key),
      selected?: value == current_value,
      available?: availability.available?,
      unavailable?: availability[:reason] == :unavailable,
      not_installed?: availability[:reason] == :not_installed,
      not_in_list?: availability[:not_in_list?] == true,
      missing_key?: missing_key?,
      other?: false
    }
  end

  defp other_option(catalog, current_value) do
    %{
      key: nil,
      value: PlannerSelection.other_workhorse_sentinel(),
      id: nil,
      label: "Other workhorse model…",
      detail: "Pi · OpenRouter",
      harness: "pi",
      kind: :other,
      group_heading: "Workhorse (via Pi)",
      preferred?: false,
      selected?: false,
      available?: pi_installed?(catalog),
      unavailable?: false,
      not_installed?: not pi_installed?(catalog),
      not_in_list?: false,
      missing_key?: false,
      other?: true,
      current_value: current_value
    }
  end

  defp filter_options(options, search) do
    trimmed = search |> to_string() |> String.trim() |> String.downcase()

    if trimmed == "" do
      options
    else
      Enum.filter(options, fn option ->
        if option.other? do
          String.contains?(String.downcase(option.label), trimmed)
        else
          haystack =
            [option.label, option.detail, option.id, option.value, option.harness]
            |> Enum.reject(&is_nil/1)
            |> Enum.join(" ")
            |> String.downcase()

          String.contains?(haystack, trimmed)
        end
      end)
    end
  end

  def staging_notice(role, assigns) do
    planner_active? = Map.get(assigns, :planner_active?, false)
    run_active? = Map.get(assigns, :run_active?, false)
    latest_run = Map.get(assigns, :latest_run)

    cond do
      role == :planner and planner_active? ->
        %{title: "Applies to next run", detail: nil}

      role in [:builder, :reviewer] and run_active? ->
        %{title: "Applies to next run", detail: nil}

      role in [:builder, :reviewer] and
          Helpers.resumable_run?(latest_run, run_active?, planner_active?) ->
        %{
          title: "Applies to next run",
          detail: "Resume keeps this run's models and reasoning level."
        }

      true ->
        nil
    end
  end

  # --- Components ---

  attr :workspace, :map, required: true
  attr :threads, :list, default: []
  attr :active_thread, :map, default: nil
  attr :github_user, :map, default: %{authenticated: false, login: nil}
  attr :view_mode, :atom, default: :models
  attr :preferred_models, :list, default: []

  def local_setup_sidebar(assigns) do
    assigns =
      assign(
        assigns,
        :back_path,
        back_path(assigns.workspace, assigns.active_thread)
      )

    ~H"""
    <nav
      id="left-sidebar"
      aria-label="Local configuration"
      class="left-sidebar flex shrink-0 flex-col overflow-y-auto border-r border-border bg-canvas pb-4 text-[14px] text-ink"
    >
      <div class="flex h-14 shrink-0 items-center justify-between border-b border-border pl-4 pr-3">
        <h2 class="font-display text-[15.5px] font-semibold tracking-[-0.02em] text-ink">
          Local setup
        </h2>
        <.link patch={@back_path} class="text-[13px] font-medium text-pine-fg hover:underline">
          Back
        </.link>
      </div>
      <ul class="mt-3 space-y-1">
        <li>
          <.link
            patch={models_path(@workspace, @active_thread)}
            aria-current="page"
            class="mx-2 flex min-h-9 flex-col justify-center rounded-control border border-pine-border bg-pine-bg px-2.5 py-1.5 font-semibold text-pine-fg"
          >
            <span class="text-[14px] leading-tight">Models</span>
            <span class="text-[12px] font-normal text-pine-fg/80">
              {length(@preferred_models)} preferred · 4 defaults
            </span>
          </.link>
        </li>
        <li>
          <button
            type="button"
            phx-click="open_accounts"
            class="mx-2 flex min-h-9 w-[calc(100%-1rem)] flex-col justify-center rounded-control px-2.5 py-1.5 text-left text-ink-2 transition-colors hover:bg-surface-2 hover:text-ink"
          >
            <span class="text-[14px] leading-tight">Accounts &amp; keys</span>
            <span class="text-[12px] text-muted">OpenRouter, SubQ, CLIs</span>
          </button>
        </li>
        <li>
          <.link
            patch={@back_path}
            class="mx-2 flex min-h-9 flex-col justify-center rounded-control px-2.5 py-1.5 text-ink-2 transition-colors hover:bg-surface-2 hover:text-ink"
          >
            <span class="text-[14px] leading-tight">Workspace</span>
            <span class="text-[12px] text-muted">
              {@workspace.name} · {length(@workspace.repo_paths)} repos
            </span>
          </.link>
        </li>
        <li>
          <span class="mx-2 flex min-h-9 flex-col justify-center px-2.5 py-1.5">
            <span class="text-[14px] leading-tight text-ink">GitHub identity</span>
            <span class="text-[12px] text-muted">
              {if @github_user.authenticated and @github_user.login,
                do: "@" <> @github_user.login <> " · local gh",
                else: "Local mode"}
            </span>
          </span>
        </li>
      </ul>
    </nav>
    """
  end

  defp back_path(nil, _thread), do: ~p"/"
  defp back_path(workspace, nil), do: ~p"/workspaces/#{workspace.id}"

  defp back_path(workspace, thread),
    do: ~p"/workspaces/#{workspace.id}/threads/#{thread.id}"

  defp models_path(workspace, thread) do
    case thread do
      %{id: thread_id} -> ~p"/models?#{[workspace_id: workspace.id, thread_id: thread_id]}"
      _ -> ~p"/models?#{[workspace_id: workspace.id]}"
    end
  end

  attr :workspace, :map, required: true
  attr :workspaces, :list, default: []
  attr :model_catalog, :map, default: %{}
  attr :preferred_models, :list, default: []
  attr :credential_statuses, :list, default: []
  attr :search, :string, default: ""
  attr :models_filter, :string, default: "all"
  attr :models_tab, :string, default: "roles"
  attr :models_picker_role, :atom, default: nil
  attr :models_picker_search, :string, default: ""
  attr :models_saved_role, :atom, default: nil
  attr :system_roles_open?, :boolean, default: false
  attr :primary_cta, :atom, default: :models_none
  attr :planner_other_open?, :boolean, default: false
  attr :planner_other_value, :string, default: ""
  attr :planner_other_error, :string, default: nil
  attr :planner_other_location, :string, default: nil

  def models_page(assigns) do
    workspace = assigns.workspace
    workspaces = if assigns.workspaces == [], do: [workspace], else: assigns.workspaces
    catalog = assigns.model_catalog || %{}
    prefs = assigns.preferred_models || []

    picker_keys =
      if role = assigns.models_picker_role do
        current = workspace_model(workspace, role)
        key = canonical_key(current)
        defaults = picker_defaults(role)
        if key && offered_value(role, key) == current, do: [key | defaults], else: defaults
      else
        []
      end

    rows = workspace_models_list(catalog, prefs, assigns.credential_statuses, picker_keys)
    rows_by_key = Map.new(rows, &{&1.key, &1})

    filtered_rows =
      rows
      |> filter_rows(assigns.search, assigns.models_filter)
      |> group_catalog_rows()

    default_roles = default_role_labels(workspace)
    freshness_alerts = ModelFreshness.analyze(prefs, workspaces, catalog)
    missing_openrouter? = openrouter_missing_key?(assigns.credential_statuses)

    build_role_state = fn role ->
      model = workspace_model(workspace, role)
      level = workspace_level(workspace, role)
      support = Reasoning.support(role, model, catalog)
      tier = Models.tier(model, catalog)
      key = canonical_key(model) || model
      row_meta = Map.get(rows_by_key, key)

      display_label =
        cond do
          row_meta != nil -> row_meta.label
          role == :planner -> Helpers.planner_model_label(model, catalog)
          true -> Models.display_name(model)
        end

      provider_name =
        cond do
          row_meta != nil ->
            row_meta.harness_name

          role == :planner ->
            PlannerSelection.harness_name(PlannerSelection.parse!(model).harness)

          true ->
            {_id, name, _mid} = parse_workhorse_provider(model, catalog)
            name
        end

      price_label =
        cond do
          row_meta && format_price(Map.get(row_meta, :pricing_per_1m)) ->
            format_price(Map.get(row_meta, :pricing_per_1m)) <> " / 1M"

          row_meta && row_meta.kind == :cli ->
            "Local CLI"

          row_meta && row_meta.harness_id == "opencode_go" ->
            "Flat-rate gateway"

          true ->
            nil
        end

      ctx_label = row_meta && format_context(Map.get(row_meta, :context_length))

      readiness =
        cond do
          row_meta != nil and row_meta.missing_key? ->
            :missing_key

          row_meta != nil and row_meta.not_installed? ->
            :not_installed

          row_meta != nil and row_meta.unavailable? and role in [:builder, :reviewer] ->
            :unavailable

          true ->
            :ready
        end

      %{
        role: role,
        label: role_label(role),
        sublabel: role_sublabel(role),
        model: model,
        display_label: display_label,
        provider_name: provider_name,
        price_label: price_label,
        ctx_label: ctx_label,
        readiness: readiness,
        tier: tier,
        vision_warning?: role == :vision and not Models.supports_vision?(model, catalog),
        decision_warning?: role == :decision and not Models.decision_model?(model, catalog),
        level: level,
        support: support
      }
    end

    work_states = Enum.map(@work_roles, build_role_state)
    system_states = Enum.map(@system_roles, build_role_state)

    scope_chips = [
      {"all", "All"},
      {"preferred", "Preferred"},
      {"workhorse", "Workhorse"},
      {"premium", "Premium"},
      {"vision", "Vision"},
      {"decisions", "Decision"}
    ]

    provider_chips = build_provider_chips(rows)

    picker_options =
      if assigns.models_picker_role do
        compatible_picker_options(
          assigns.models_picker_role,
          workspace_model(workspace, assigns.models_picker_role),
          rows,
          catalog,
          assigns.models_picker_search
        )
      else
        []
      end

    picker_preferred = Enum.filter(picker_options, & &1.preferred?)
    picker_others = Enum.reject(picker_options, & &1.preferred?)
    recommendations = ModelRecommendations.current()
    presets = workspace_model_presets(catalog)
    active_preset_id = matching_preset_id(workspace, presets)

    primary_banner_cta =
      cond do
        missing_openrouter? -> :openrouter
        freshness_alerts != [] -> :freshness
        prefs == [] -> :seed
        true -> :none
      end

    assigns =
      assigns
      |> assign(:rows, rows)
      |> assign(:filtered_rows, filtered_rows)
      |> assign(:scope_chips, scope_chips)
      |> assign(:provider_chips, provider_chips)
      |> assign(:recommendations_updated_at, recommendations.updated_at)
      |> assign(:default_roles, default_roles)
      |> assign(:work_states, work_states)
      |> assign(:system_states, system_states)
      |> assign(:freshness_alerts, freshness_alerts)
      |> assign(:missing_openrouter?, missing_openrouter?)
      |> assign(:primary_banner_cta, primary_banner_cta)
      |> assign(:trimmed_search, String.trim(assigns.search || ""))
      |> assign(:picker_options, picker_options)
      |> assign(:picker_preferred, picker_preferred)
      |> assign(:picker_others, picker_others)
      |> assign(:presets, presets)
      |> assign(:active_preset_id, active_preset_id)

    ~H"""
    <div class="relative flex min-h-0 min-w-0 flex-1 overflow-hidden bg-white">
      <div class="@container flex min-h-0 min-w-0 flex-1 flex-col overflow-y-auto bg-white md:overflow-hidden">
        <header class="shrink-0 border-b border-hairline bg-white">
          <div class="flex min-h-[54px] flex-wrap items-center justify-between gap-2.5 px-4 py-2.5 sm:px-6">
            <div class="flex min-w-0 items-center gap-2.5">
              <h1 class="font-display text-[17px] font-semibold leading-tight tracking-[-0.015em] text-ink sm:text-[18px]">
                Models
              </h1>
              <span class="truncate rounded-pill bg-canvas px-2.5 py-0.5 font-mono text-[11.5px] font-medium text-muted">
                {@workspace.name}
              </span>
            </div>
            <div class="flex w-full shrink-0 flex-wrap items-center gap-2 sm:w-auto">
              <button
                :if={@preferred_models == []}
                type="button"
                phx-click="seed_preferred_models"
                phx-disable-with="Seeding…"
                class={[
                  "inline-flex min-h-[40px] shrink-0 cursor-pointer items-center rounded-control px-3 text-[12.5px] font-semibold transition-colors disabled:opacity-60 md:min-h-0 md:h-8",
                  @primary_banner_cta == :seed && "bg-cta text-white hover:bg-cta-hover",
                  @primary_banner_cta != :seed &&
                    "border border-hairline-med bg-white text-ink hover:border-border-strong hover:bg-surface"
                ]}
              >
                Seed starter models
              </button>
              <button
                id="refresh-model-catalog-btn"
                type="button"
                phx-click="refresh_model_catalog"
                phx-disable-with="Refreshing…"
                class="inline-flex min-h-[40px] shrink-0 cursor-pointer items-center gap-1.5 rounded-control border border-hairline-med bg-white px-2.5 text-[12.5px] font-medium text-ink-2 transition-colors hover:border-border-strong hover:bg-surface hover:text-ink disabled:opacity-60 sm:px-3 md:min-h-0 md:h-8"
              >
                <svg
                  class="h-3.5 w-3.5 shrink-0"
                  viewBox="0 0 16 16"
                  fill="none"
                  stroke="currentColor"
                  stroke-width="1.6"
                  stroke-linecap="round"
                  stroke-linejoin="round"
                  aria-hidden="true"
                >
                  <path d="M13 8a5 5 0 1 1-1.3-3.3M13 2.8v2.7h-2.7" />
                </svg>
                <span class="hidden sm:inline">Refresh catalog</span>
                <span class="sm:hidden">Refresh</span>
              </button>
              <button
                id="models-accounts-btn"
                type="button"
                phx-click="open_accounts"
                class="inline-flex min-h-[40px] shrink-0 cursor-pointer items-center gap-1.5 rounded-control border border-hairline-med bg-white px-2.5 text-[12.5px] font-semibold text-ink transition-colors hover:border-border-strong hover:bg-surface sm:px-3 md:min-h-0 md:h-8"
              >
                <svg
                  class="h-3.5 w-3.5 shrink-0 text-pine-fg"
                  viewBox="0 0 16 16"
                  fill="none"
                  stroke="currentColor"
                  stroke-width="1.6"
                  stroke-linecap="round"
                  stroke-linejoin="round"
                  aria-hidden="true"
                >
                  <circle cx="5.5" cy="10.5" r="2.7" />
                  <path d="m7.5 8.5 5.8-5.8M11 5l1.8 1.8" />
                </svg>
                <span class="hidden sm:inline">Accounts &amp; keys</span>
                <span class="sm:hidden">Accounts</span>
              </button>
              <.link
                id="models-environment-link"
                patch={~p"/workspaces/#{@workspace.id}/environment"}
                class="inline-flex min-h-[40px] shrink-0 items-center gap-1 rounded-control border border-hairline-med bg-white px-2.5 text-[12.5px] font-medium text-ink-2 transition-colors hover:border-border-strong hover:bg-surface hover:text-ink sm:px-3 md:min-h-0 md:h-8"
              >
                <span>Environment</span>
                <span aria-hidden="true">→</span>
              </.link>
            </div>
          </div>

          <div class="no-scrollbar flex min-h-[44px] items-center justify-between gap-3 overflow-x-auto border-t border-hairline bg-canvas/50 px-4 text-[13px] sm:px-6 md:h-[42px] md:min-h-0">
            <nav class="flex h-full shrink-0 items-stretch gap-5" aria-label="Models sections">
              <button
                id="models-tab-roles"
                type="button"
                phx-click="switch_models_tab"
                phx-value-tab="roles"
                aria-current={@models_tab == "roles" && "page"}
                class={[
                  "relative flex min-h-[44px] shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap transition-colors md:min-h-0 md:h-full",
                  @models_tab == "roles" && "font-semibold text-pine-fg",
                  @models_tab != "roles" && "font-medium text-muted hover:text-ink"
                ]}
              >
                <svg
                  class="h-3.5 w-3.5 shrink-0"
                  viewBox="0 0 16 16"
                  fill="none"
                  stroke="currentColor"
                  stroke-width="1.6"
                  stroke-linecap="round"
                  aria-hidden="true"
                >
                  <path d="M2.5 4.5h11M2.5 8h11M2.5 11.5h11" />
                  <circle cx="5.5" cy="4.5" r="1.4" fill="currentColor" />
                  <circle cx="10.5" cy="8" r="1.4" fill="currentColor" />
                  <circle cx="7" cy="11.5" r="1.4" fill="currentColor" />
                </svg>
                <span>Workspace Roles</span>
                <span
                  :if={@models_tab == "roles"}
                  class="absolute inset-x-0 bottom-0 h-[2px] bg-pine"
                />
              </button>

              <button
                id="models-tab-catalog"
                type="button"
                phx-click="switch_models_tab"
                phx-value-tab="catalog"
                aria-current={@models_tab == "catalog" && "page"}
                class={[
                  "relative flex min-h-[44px] shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap transition-colors md:min-h-0 md:h-full",
                  @models_tab == "catalog" && "font-semibold text-pine-fg",
                  @models_tab != "catalog" && "font-medium text-muted hover:text-ink"
                ]}
              >
                <svg
                  class="h-3.5 w-3.5 shrink-0"
                  viewBox="0 0 16 16"
                  fill="none"
                  stroke="currentColor"
                  stroke-width="1.5"
                  stroke-linejoin="round"
                  aria-hidden="true"
                >
                  <path d="M8 1.8l1.9 3.8 4.2.6-3.05 3 .72 4.2L8 11.4l-3.77 2 .72-4.2L1.9 6.2l4.2-.6L8 1.8Z" />
                </svg>
                <span>Catalog &amp; Preferred</span>
                <span class="rounded-pill bg-surface px-1.5 py-0.5 font-mono text-[10.5px] font-medium text-ink-2 tabular-nums">
                  {length(@preferred_models)} ★
                </span>
                <span
                  :if={@models_tab == "catalog"}
                  class="absolute inset-x-0 bottom-0 h-[2px] bg-pine"
                />
              </button>
            </nav>

            <span class="hidden shrink-0 truncate font-mono text-[11.5px] text-muted @xl:inline">
              Recommendations {@recommendations_updated_at}
            </span>
          </div>
        </header>

        <section
          :if={@missing_openrouter?}
          id="models-openrouter-onboarding"
          class="flex shrink-0 flex-wrap items-center justify-between gap-3 border-b border-hairline border-l-[3px] border-l-waypoint bg-caution-bg/65 px-4 py-3 text-[13.5px] leading-[1.5] sm:px-6"
        >
          <div class="min-w-0">
            <span class="font-semibold text-ink">
              Connect an OpenRouter account to unlock the full workflow.
            </span>
            <span class="ml-1 text-ink-2">
              Routes conversations, decision checks, image analysis, and workhorse builds (or use flat-rate gateways like OpenCode Go).
            </span>
          </div>
          <button
            type="button"
            phx-click="open_accounts"
            class={[
              "inline-flex min-h-[40px] shrink-0 cursor-pointer items-center rounded-control px-3.5 text-[12.5px] font-semibold transition-colors md:min-h-0 md:h-8 md:px-3",
              @primary_banner_cta == :openrouter && "bg-cta text-white hover:bg-cta-hover",
              @primary_banner_cta != :openrouter &&
                "border border-hairline-med bg-white text-ink hover:border-border-strong hover:bg-surface"
            ]}
          >
            Connect OpenRouter key
          </button>
        </section>

        <section
          :if={@freshness_alerts != []}
          id="models-freshness-banner"
          class="shrink-0 border-b border-hairline border-l-[3px] border-l-waypoint bg-caution-bg/55 px-4 py-3 text-[13.5px] sm:px-6 md:max-h-[30vh] md:overflow-y-auto"
        >
          <div class="flex flex-wrap items-center justify-between gap-3">
            <div class="min-w-0">
              <p class="font-semibold text-ink">
                {length(@freshness_alerts)} preferred or default {if length(@freshness_alerts) == 1,
                  do: "model needs",
                  else: "models need"} attention
              </p>
              <p class="mt-0.5 text-[13px] text-ink-2">
                Background freshness checks detected outdated or delisted models in your catalog.
              </p>
            </div>
            <button
              type="button"
              phx-click="upgrade_all_freshness_models"
              phx-disable-with="Upgrading…"
              class={[
                "inline-flex min-h-[40px] shrink-0 cursor-pointer items-center rounded-control px-3.5 text-[12.5px] font-semibold transition-colors disabled:opacity-60 md:min-h-0 md:h-8 md:px-3",
                @primary_banner_cta == :freshness && "bg-cta text-white hover:bg-cta-hover",
                @primary_banner_cta != :freshness &&
                  "border border-hairline-med bg-white text-ink hover:border-border-strong hover:bg-surface"
              ]}
            >
              Upgrade flagged models
            </button>
          </div>
          <ul class="mt-2.5 divide-y divide-caution-border/50 border-t border-caution-border/50 pt-1.5">
            <li
              :for={alert <- @freshness_alerts}
              class="flex flex-wrap items-center justify-between gap-2 py-2 text-[13px]"
            >
              <div class="min-w-0">
                <span class="break-all font-mono font-medium text-ink">{alert.model_key}</span>
                <span class="ml-1.5 text-caution-fg">· {alert.reason}</span>
              </div>
              <button
                :if={alert.recommended_key}
                type="button"
                phx-click="upgrade_freshness_model"
                phx-value-old={alert.model_key}
                phx-value-new={alert.recommended_key}
                phx-disable-with="Upgrading…"
                class="inline-flex min-h-[38px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3 text-[12px] font-semibold text-ink transition-colors hover:border-border-strong hover:bg-surface disabled:opacity-60 md:min-h-0 md:h-7 md:px-2.5"
              >
                Upgrade to {alert.recommended_label || alert.recommended_key}
              </button>
            </li>
          </ul>
        </section>

        <%= if @models_tab == "catalog" do %>
          <div class="flex shrink-0 flex-wrap items-center justify-between gap-3 border-b border-hairline bg-canvas/50 px-4 py-3 sm:px-6">
            <div
              id="models-filter-bar"
              role="group"
              aria-label="Filter model catalog"
              class="flex flex-wrap items-center gap-1.5"
            >
              <button
                :for={{value, label} <- @scope_chips}
                type="button"
                phx-click="models_filter"
                phx-value-filter={value}
                aria-pressed={to_string(@models_filter == value)}
                class={[
                  "inline-flex min-h-[36px] cursor-pointer items-center rounded-pill px-3 text-[12.5px] transition-colors md:min-h-0 md:h-7 md:px-2.5 md:text-[12px]",
                  @models_filter == value && "bg-pine-bg font-semibold text-pine-fg",
                  @models_filter != value && "font-medium text-ink-2 hover:bg-surface"
                ]}
              >
                {label}
              </button>
              <span class="mx-1 hidden h-4 w-px bg-hairline-med sm:inline-block" aria-hidden="true" />
              <button
                :for={{value, label} <- @provider_chips}
                type="button"
                phx-click="models_filter"
                phx-value-filter={value}
                aria-pressed={to_string(@models_filter == value)}
                class={[
                  "inline-flex min-h-[36px] cursor-pointer items-center rounded-control border px-2.5 text-[12.5px] transition-colors md:min-h-0 md:h-7 md:px-2 md:text-[12px]",
                  @models_filter == value &&
                    "border-pine-border bg-pine-bg font-semibold text-pine-fg",
                  @models_filter != value &&
                    "border-hairline-med bg-white font-medium text-ink-2 hover:border-border-strong hover:bg-surface"
                ]}
              >
                {label}
              </button>
            </div>

            <form
              id="models-search-form"
              phx-change="models_search"
              phx-submit="models_search"
              class="relative w-full sm:w-[248px]"
            >
              <label for="model-search" class="sr-only">Search local models</label>
              <svg
                class="pointer-events-none absolute left-3 top-1/2 h-3.5 w-3.5 -translate-y-1/2 text-muted"
                viewBox="0 0 16 16"
                fill="none"
                stroke="currentColor"
                stroke-width="1.6"
                stroke-linecap="round"
                aria-hidden="true"
              >
                <circle cx="7.2" cy="7.2" r="4.6" />
                <path d="m10.7 10.7 3 3" />
              </svg>
              <input
                id="model-search"
                name="query"
                type="search"
                value={@search}
                placeholder="Search models or providers…"
                class="h-10 w-full rounded-control border border-hairline-med bg-white pl-8.5 pr-3 text-[13px] text-ink placeholder:text-muted focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15 md:h-8 md:text-[12.5px]"
              />
            </form>
          </div>

          <div id="models-page-scroll" class="shrink-0 pb-8 md:min-h-0 md:flex-1 md:overflow-y-auto">
            <div
              :if={@preferred_models == []}
              id="models-empty-preferred"
              class="border-b border-hairline border-l-[3px] border-l-pine bg-canvas px-4 py-3 text-[13.5px] leading-[1.5] text-ink-2 sm:px-6"
            >
              <strong class="font-semibold text-ink">No preferred models yet.</strong>
              Star any model below to pin it to the top of every thread’s model picker.
            </div>

            <div
              :if={@filtered_rows == []}
              id="models-no-match"
              class="px-4 py-12 text-center sm:px-6"
            >
              <p class="text-[15px] font-semibold text-ink">
                No models match "{@trimmed_search}"
              </p>
              <p class="mt-1 text-[13.5px] text-muted">
                Try a model name, model ID, or provider name.
              </p>
              <button
                type="button"
                phx-click="clear_models_search"
                class="mt-3.5 inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3.5 text-[13px] font-semibold text-ink hover:border-border-strong hover:bg-surface md:min-h-0 md:h-8 md:text-[12.5px]"
              >
                Clear search
              </button>
            </div>

            <div :if={@filtered_rows != []} class="min-w-0">
              <table class="block w-full border-collapse text-[13.5px] md:table">
                <thead class="hidden border-b border-hairline bg-canvas/45 text-left text-[11.5px] font-semibold uppercase tracking-[0.04em] text-muted md:table-header-group">
                  <tr>
                    <th scope="col" class="py-2.5 pl-6 pr-3">Model</th>
                    <th scope="col" class="px-3 py-2.5">Provider</th>
                    <th scope="col" class="px-3 py-2.5">Status</th>
                    <th scope="col" class="py-2.5 pl-3 pr-6 text-right">Actions</th>
                  </tr>
                </thead>
                <tbody class="block divide-y divide-hairline md:table-row-group">
                  <tr
                    :for={row <- @filtered_rows}
                    data-model-key={row.key}
                    class="block px-4 py-3.5 transition-colors hover:bg-canvas/65 md:table-row md:p-0"
                  >
                    <th
                      scope="row"
                      class="block text-left font-normal md:table-cell md:py-3.5 md:pl-6 md:pr-3"
                    >
                      <div class="flex flex-wrap items-center gap-2">
                        <span class="text-[14px] font-semibold text-ink">{row.label}</span>
                        <span class={[
                          "shrink-0 rounded-badge px-1.5 py-0.5 font-mono text-[10.5px] font-medium",
                          row.tier == :premium &&
                            "border border-hairline-med bg-surface-2/80 text-ink-2",
                          row.tier != :premium && "bg-canvas text-muted"
                        ]}>
                          {if row.tier == :premium, do: "Premium", else: "Workhorse"}
                        </span>
                        <% row_roles = group_role_labels(row, @default_roles) %>
                        <span
                          :if={row_roles != []}
                          class="rounded-pill bg-pine-bg px-2 py-0.5 text-[11px] font-semibold text-pine-fg"
                        >
                          Role: {Enum.join(row_roles, ", ")}
                        </span>
                      </div>
                      <%= if Map.get(row, :grouped?) do %>
                        <div class="mt-1 flex flex-wrap items-center gap-x-1.5 gap-y-0.5 font-mono text-[11.5px] text-muted">
                          <span>{length(row.variants)} levels</span>
                          <span>· Reasoning: {row.reasoning_range}</span>
                          <span
                            :if={get_in(row, [:capabilities, :vision]) == true}
                            class="font-medium text-ink-2"
                          >
                            · Vision
                          </span>
                        </div>
                        <div
                          class="mt-2 flex flex-wrap items-center gap-1.5"
                          role="group"
                          aria-label={"#{row.label} levels"}
                        >
                          <button
                            :for={variant <- row.variants}
                            type="button"
                            data-variant-key={variant.key}
                            phx-click="toggle_preferred_model"
                            phx-value-model={variant.value}
                            aria-pressed={to_string(variant.preferred?)}
                            aria-label={
                              if(variant.preferred?,
                                do: "Remove #{variant.label} from preferred models",
                                else: "Add #{variant.label} to preferred models"
                              )
                            }
                            title={
                              if(variant.preferred?,
                                do: "Preferred · click to remove #{variant.label}",
                                else: "Click to prefer #{variant.label}"
                              )
                            }
                            class={[
                              "inline-flex min-h-[30px] cursor-pointer items-center gap-1 rounded-control border px-2 text-[11.5px] transition-colors md:min-h-0 md:h-6",
                              variant.preferred? &&
                                "border-pine-border bg-pine-bg font-semibold text-pine-fg hover:bg-pine-border/40",
                              not variant.preferred? &&
                                "border-hairline-med bg-white font-medium text-ink-2 hover:border-border-strong hover:bg-canvas hover:text-ink"
                            ]}
                          >
                            <svg
                              class="h-3 w-3 shrink-0"
                              viewBox="0 0 16 16"
                              fill={if variant.preferred?, do: "currentColor", else: "none"}
                              stroke="currentColor"
                              stroke-width="1.5"
                              aria-hidden="true"
                            >
                              <path d="M8 1.75l1.92 3.89 4.3.62-3.11 3.03.73 4.28L8 11.55l-3.84 2.02.73-4.28-3.11-3.03 4.3-.62L8 1.75Z" />
                            </svg>
                            <span>{variant.level_label}</span>
                          </button>
                        </div>
                      <% else %>
                        <div class="mt-1 flex flex-wrap items-center gap-x-1.5 gap-y-0.5 font-mono text-[11.5px] text-muted">
                          <span class="break-all sm:break-normal">{row.id}</span>
                          <span :if={ctx = format_context(Map.get(row, :context_length))}>
                            · {ctx}
                          </span>
                          <span>· Reasoning: {reasoning_summary(row)}</span>
                          <span
                            :if={get_in(row, [:capabilities, :vision]) == true}
                            class="font-medium text-ink-2"
                          >
                            · Vision
                          </span>
                          <span
                            :if={get_in(row, [:capabilities, :decisions]) == true}
                            class="font-medium text-pine-fg"
                          >
                            · Decision
                          </span>
                        </div>
                      <% end %>
                    </th>

                    <td class="mt-2 flex flex-wrap items-center gap-2 font-mono text-[12px] md:mt-0 md:table-cell md:whitespace-nowrap md:px-3 md:py-3.5">
                      <div class="text-ink-2">{row.harness_name}</div>
                      <div
                        :if={price = format_price(Map.get(row, :pricing_per_1m))}
                        class="text-[11.5px] text-muted tabular-nums"
                      >
                        {price} / 1M
                      </div>
                    </td>

                    <td class="mt-2 block md:mt-0 md:table-cell md:whitespace-nowrap md:px-3 md:py-3.5">
                      <%= cond do %>
                        <% row.missing_key? -> %>
                          <button
                            type="button"
                            phx-click="open_accounts"
                            class="inline-flex min-h-[32px] cursor-pointer items-center rounded-pill bg-caution-bg px-2.5 py-0.5 text-[11.5px] font-semibold text-caution-fg hover:underline md:min-h-0"
                          >
                            Needs API key →
                          </button>
                        <% get_in(row, [:capabilities, :decisions]) == true -> %>
                          <span class="inline-flex items-center rounded-pill bg-pine-bg px-2.5 py-0.5 text-[11.5px] font-semibold text-pine-fg">
                            Decision API
                          </span>
                        <% row.unavailable? -> %>
                          <span
                            title={
                              if Map.get(row, :utility_supported?, false),
                                do:
                                  "Ready for Chat, Utility & System roles (Builder/Reviewer uses OpenRouter)",
                                else: "Unavailable for Builder/Reviewer"
                            }
                            class="inline-flex items-center rounded-pill bg-surface px-2.5 py-0.5 text-[11.5px] font-medium text-muted"
                          >
                            {if row.utility_supported?,
                              do: "Chat / Utility only",
                              else: "Unavailable"}
                          </span>
                        <% row.not_installed? -> %>
                          <button
                            type="button"
                            phx-click="open_accounts"
                            class="inline-flex min-h-[32px] cursor-pointer items-center rounded-pill bg-surface px-2.5 py-0.5 text-[11.5px] font-medium text-ink-2 hover:underline md:min-h-0"
                          >
                            Not installed · Setup →
                          </button>
                        <% row.not_in_list? -> %>
                          <span class="inline-flex items-center rounded-pill bg-caution-bg px-2.5 py-0.5 text-[11.5px] font-semibold text-caution-fg">
                            Not in current list
                          </span>
                        <% true -> %>
                          <span class="inline-flex items-center rounded-pill bg-pine-bg px-2.5 py-0.5 text-[11.5px] font-semibold text-pine-fg">
                            Ready
                          </span>
                      <% end %>
                    </td>

                    <td class="mt-3 block md:mt-0 md:table-cell md:whitespace-nowrap md:py-3.5 md:pl-3 md:pr-6 md:text-right">
                      <div class="inline-flex items-center gap-2 md:gap-1.5">
                        <button
                          :if={primary_role = primary_assignable_role(row, @model_catalog)}
                          type="button"
                          phx-click="open_models_picker"
                          phx-value-role={primary_role}
                          class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3 text-[12.5px] font-medium text-ink-2 transition-colors hover:border-pine-border hover:text-pine-fg md:min-h-0 md:h-7 md:px-2.5 md:text-[12px]"
                        >
                          Assign…
                        </button>
                        <button
                          :if={row.key && not Map.get(row, :grouped?, false)}
                          type="button"
                          phx-click="toggle_preferred_model"
                          phx-value-model={row.value}
                          aria-pressed={to_string(row.preferred?)}
                          aria-label={
                            if(row.preferred?,
                              do: "Remove #{row.label} from preferred models",
                              else: "Add #{row.label} to preferred models"
                            )
                          }
                          class={[
                            "inline-flex min-h-[40px] min-w-[40px] cursor-pointer items-center justify-center rounded-control transition-colors md:min-h-0 md:min-w-0 md:h-7 md:w-7",
                            row.preferred? && "bg-pine-bg text-pine hover:bg-pine-border/40",
                            not row.preferred? && "text-muted hover:bg-surface hover:text-ink"
                          ]}
                        >
                          <svg
                            class="h-4 w-4 shrink-0"
                            viewBox="0 0 16 16"
                            fill={if row.preferred?, do: "currentColor", else: "none"}
                            stroke="currentColor"
                            stroke-width="1.4"
                            aria-hidden="true"
                          >
                            <path d="M8 1.75l1.92 3.89 4.3.62-3.11 3.03.73 4.28L8 11.55l-3.84 2.02.73-4.28-3.11-3.03 4.3-.62L8 1.75Z" />
                          </svg>
                        </button>
                      </div>
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>
          </div>
        <% else %>
          <div id="models-page-scroll" class="shrink-0 pb-8 md:min-h-0 md:flex-1 md:overflow-y-auto">
            <div class="border-b border-hairline bg-canvas/50 px-4 py-3.5 sm:px-6">
              <div class="flex flex-wrap items-center justify-between gap-3">
                <div class="min-w-0">
                  <div class="text-[11px] font-semibold uppercase tracking-[0.04em] text-muted">
                    Quick workspace profiles
                  </div>
                  <p class="mt-0.5 text-[13.5px] leading-[1.5] text-ink-2">
                    Applies to new threads in <strong class="font-semibold text-ink">{@workspace.name}</strong>. Pick a starting recipe or click
                    <strong class="font-semibold text-ink">Change</strong> on any role below.
                  </p>
                </div>
                <div class="grid w-full grid-cols-3 gap-1.5 sm:flex sm:w-auto sm:flex-wrap sm:items-center sm:gap-2">
                  <button
                    :for={preset <- @presets}
                    id={"models-preset-#{preset.id}"}
                    type="button"
                    phx-click="apply_models_preset"
                    phx-value-preset={preset.id}
                    phx-disable-with="Applying…"
                    title={preset.desc}
                    class={[
                      "inline-flex min-h-[44px] cursor-pointer flex-col items-start justify-center gap-0.5 rounded-control border px-2.5 py-1.5 text-left text-[12px] leading-tight transition-colors disabled:opacity-60 sm:min-h-0 sm:h-8 sm:flex-row sm:items-center sm:gap-2 sm:px-3 sm:py-0 sm:text-[12.5px]",
                      @active_preset_id == preset.id &&
                        "border-pine-border bg-pine-bg font-semibold text-pine-fg",
                      @active_preset_id != preset.id &&
                        "border-hairline-med bg-white font-medium text-ink-2 hover:border-border-strong hover:bg-surface hover:text-ink"
                    ]}
                  >
                    <span class="truncate max-w-full">{preset.name}</span>
                    <span class={[
                      "font-mono text-[11px]",
                      @active_preset_id == preset.id && "text-pine-fg",
                      @active_preset_id != preset.id && "text-ink-2"
                    ]}>
                      {preset.cost_tag}
                    </span>
                  </button>
                </div>
              </div>
            </div>

            <section aria-labelledby="defaults-heading">
              <div class="border-b border-hairline bg-canvas/35 px-4 py-2 sm:px-6">
                <h2
                  id="defaults-heading"
                  class="text-[11px] font-semibold uppercase tracking-[0.04em] text-muted"
                >
                  Work role defaults · Core workflow
                </h2>
              </div>

              <div class="divide-y divide-hairline border-b border-hairline">
                <.workspace_role_row
                  :for={state <- @work_states}
                  state={state}
                  picking?={@models_picker_role == state.role}
                  saved?={@models_saved_role == state.role}
                />
              </div>

              <div id="models-system-roles">
                <button
                  id="models-system-roles-toggle"
                  type="button"
                  phx-click="toggle_models_system_roles"
                  aria-expanded={to_string(@system_roles_open?)}
                  aria-controls="models-system-roles-panel"
                  class="flex min-h-[44px] w-full cursor-pointer items-center justify-between gap-2 border-b border-hairline bg-canvas/35 px-4 py-2 text-left text-[11.5px] font-semibold uppercase tracking-[0.04em] text-muted transition-colors hover:bg-canvas hover:text-ink sm:px-6 md:min-h-0"
                >
                  <span>System &amp; background roles (Decision, Image analysis, Utility)</span>
                  <span class="inline-flex shrink-0 items-center gap-1 text-[12px] font-medium normal-case text-ink-2">
                    <span>{if @system_roles_open?, do: "Hide", else: "Show (3)"}</span>
                    <svg
                      class={[
                        "h-3.5 w-3.5 shrink-0 transition-transform",
                        @system_roles_open? && "rotate-180"
                      ]}
                      viewBox="0 0 16 16"
                      fill="none"
                      stroke="currentColor"
                      stroke-width="1.6"
                      stroke-linecap="round"
                      stroke-linejoin="round"
                      aria-hidden="true"
                    >
                      <path d="M4.5 6.5 8 10l3.5-3.5" />
                    </svg>
                  </span>
                </button>

                <div
                  :if={@system_roles_open?}
                  id="models-system-roles-panel"
                  class="divide-y divide-hairline border-b border-hairline bg-white"
                >
                  <.workspace_role_row
                    :for={state <- @system_states}
                    state={state}
                    picking?={@models_picker_role == state.role}
                    saved?={@models_saved_role == state.role}
                  />
                </div>
              </div>
            </section>
          </div>
        <% end %>
      </div>

      <aside
        :if={@models_picker_role != nil}
        id="models-picker-drawer"
        aria-label={"Choose #{role_label(@models_picker_role)} model"}
        class="fixed inset-0 z-40 flex min-h-0 w-full flex-col bg-white md:static md:inset-auto md:z-auto md:w-[410px] md:shrink-0 md:border-l md:border-hairline"
      >
        <header class="shrink-0 border-b border-hairline bg-white">
          <div class="flex min-h-[54px] items-center justify-between gap-2 px-4">
            <h2 class="truncate font-display text-[16px] font-semibold text-ink">
              Choose {role_label(@models_picker_role)} model
            </h2>
            <button
              id="models-picker-close"
              type="button"
              phx-click="close_models_picker"
              aria-label="Close model picker"
              class="flex min-h-[40px] min-w-[40px] cursor-pointer items-center justify-center rounded-control text-muted transition-colors hover:bg-surface hover:text-ink md:min-h-0 md:min-w-0 md:h-8 md:w-8"
            >
              <svg
                class="h-4 w-4 shrink-0"
                viewBox="0 0 16 16"
                fill="none"
                stroke="currentColor"
                stroke-width="1.6"
                stroke-linecap="round"
                stroke-linejoin="round"
                aria-hidden="true"
              >
                <path d="m4.5 4.5 7 7M11.5 4.5l-7 7" />
              </svg>
            </button>
          </div>

          <form
            id="models-picker-search-form"
            phx-change="models_picker_search"
            phx-submit="models_picker_search"
            class="flex min-h-[44px] items-center gap-2 border-t border-hairline bg-canvas/50 px-4 md:h-[42px] md:min-h-0"
          >
            <svg
              class="h-3.5 w-3.5 shrink-0 text-muted"
              viewBox="0 0 16 16"
              fill="none"
              stroke="currentColor"
              stroke-width="1.6"
              stroke-linecap="round"
              aria-hidden="true"
            >
              <circle cx="7.2" cy="7.2" r="4.6" />
              <path d="m10.7 10.7 3 3" />
            </svg>
            <label for="models-picker-search-input" class="sr-only">Filter compatible models</label>
            <input
              id="models-picker-search-input"
              type="search"
              name="query"
              value={@models_picker_search}
              placeholder={"Filter #{length(@picker_options)} compatible models…"}
              class="min-w-0 flex-1 border-0 bg-transparent text-[13.5px] text-ink placeholder:text-muted focus:outline-none md:text-[13px]"
            />
          </form>
        </header>

        <div class="min-h-0 flex-1 overflow-y-auto">
          <div :if={@picker_options == []} class="px-4 py-10 text-center text-[13.5px] text-muted">
            No compatible models match "{String.trim(@models_picker_search)}".
          </div>

          <div :if={@picker_preferred != []}>
            <div class="border-b border-hairline bg-canvas/45 px-4 py-2 text-[11px] font-semibold uppercase tracking-[0.04em] text-muted">
              Preferred · {length(@picker_preferred)}
            </div>
            <div class="divide-y divide-hairline border-b border-hairline">
              <.picker_option_row
                :for={opt <- @picker_preferred}
                opt={opt}
                role={@models_picker_role}
              />
            </div>
          </div>

          <div :if={@picker_others != []}>
            <div class="border-b border-hairline bg-canvas/45 px-4 py-2 text-[11px] font-semibold uppercase tracking-[0.04em] text-muted">
              All compatible · {length(@picker_others)}
            </div>
            <div class="divide-y divide-hairline border-b border-hairline">
              <.picker_option_row
                :for={opt <- @picker_others}
                opt={opt}
                role={@models_picker_role}
              />
            </div>
          </div>
        </div>

        <form
          :if={@models_picker_role == :planner}
          id="models-planner-custom-form"
          phx-submit="pick_custom_planner_model"
          class="shrink-0 border-t border-hairline bg-canvas/60 px-4 py-3.5"
        >
          <label
            for="models-planner-custom-input"
            class="block text-[12px] font-semibold text-ink-2"
          >
            Other OpenRouter / Pi model ID
          </label>
          <div class="mt-1.5 flex items-center gap-2">
            <input
              id="models-planner-custom-input"
              type="text"
              name="workhorse_model"
              value={@planner_other_value}
              placeholder="e.g. moonshotai/kimi-k2.5"
              class="h-10 min-w-0 flex-1 rounded-control border border-hairline-med bg-white px-2.5 font-mono text-[12.5px] text-ink placeholder:text-muted focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15 md:h-8 md:text-[12px]"
            />
            <button
              type="submit"
              phx-disable-with="Saving…"
              class={[
                "inline-flex min-h-[40px] shrink-0 cursor-pointer items-center rounded-control px-3 text-[12.5px] font-semibold transition-colors disabled:opacity-60 md:min-h-0 md:h-8 md:text-[12px]",
                @primary_banner_cta == :none && "bg-cta text-white hover:bg-cta-hover",
                @primary_banner_cta != :none &&
                  "border border-pine-border bg-pine-bg text-pine-fg hover:bg-pine-bg/80"
              ]}
            >
              Use model
            </button>
          </div>
          <p
            :if={@planner_other_error}
            role="alert"
            class="mt-2 border-l-[3px] border-l-error bg-error-bg/70 px-2.5 py-1.5 text-[12px] font-medium text-error-fg"
          >
            {@planner_other_error}
          </p>
        </form>

        <div class="flex shrink-0 flex-wrap items-center justify-between gap-2 border-t border-hairline bg-canvas/50 px-4 py-3 text-[12px] text-muted">
          <span>
            Compatible with <strong class="font-semibold text-ink-2">{role_label(@models_picker_role)}</strong>.
          </span>
          <button
            type="button"
            phx-click="open_accounts"
            class="cursor-pointer font-semibold text-pine-fg hover:underline"
          >
            Manage keys &amp; CLIs →
          </button>
        </div>
      </aside>
    </div>
    """
  end

  attr :state, :map, required: true
  attr :picking?, :boolean, default: false
  attr :saved?, :boolean, default: false

  defp workspace_role_row(assigns) do
    ~H"""
    <div
      id={"models-role-row-#{@state.role}"}
      class={[
        "grid items-center gap-3.5 border-l-[3px] px-4 py-4 transition-colors sm:px-6 @3xl:grid-cols-[232px_minmax(0,1fr)_auto]",
        @picking? && "border-l-pine bg-pine-bg/35",
        not @picking? && "border-l-transparent hover:bg-canvas/65"
      ]}
    >
      <div class="min-w-0">
        <div class="flex flex-wrap items-center gap-2">
          <span class="font-display text-[15px] font-semibold text-ink">{@state.label}</span>
          <span
            :if={@saved?}
            role="status"
            class="border-l-[2px] border-l-pine bg-pine-bg/75 px-2 py-0.5 text-[11.5px] font-semibold text-pine-fg"
          >
            Saved
          </span>
        </div>
        <p class="mt-0.5 text-[13px] leading-[1.45] text-muted">{@state.sublabel}</p>
      </div>

      <div class="min-w-0">
        <button
          id={"models-role-change-#{@state.role}"}
          type="button"
          phx-click="open_models_picker"
          phx-value-role={@state.role}
          class={[
            "group flex min-h-[48px] w-full min-w-0 cursor-pointer items-center justify-between gap-3 rounded-control border px-3.5 py-2.5 text-left transition-colors",
            @picking? && "border-pine-border bg-white ring-2 ring-pine/15",
            not @picking? && "border-hairline-med bg-white hover:border-border-strong"
          ]}
        >
          <div class="min-w-0">
            <div class="flex flex-wrap items-center gap-1.5">
              <span class="truncate text-[14px] font-semibold text-ink">{@state.display_label}</span>
              <span class={[
                "shrink-0 rounded-badge px-1.5 py-0.5 font-mono text-[10.5px] font-medium",
                @state.tier == :premium && "border border-hairline-med bg-surface-2/80 text-ink-2",
                @state.tier != :premium && "bg-canvas text-muted"
              ]}>
                {if @state.tier == :premium, do: "Premium", else: "Workhorse"}
              </span>
            </div>
            <div class="mt-1 flex flex-wrap items-center gap-x-2 gap-y-0.5 font-mono text-[12px] text-ink-2">
              <span class="break-all sm:truncate">{@state.model}</span>
              <span>· {@state.provider_name}</span>
              <span :if={@state.price_label}>· {@state.price_label}</span>
              <span :if={@state.ctx_label}>· {@state.ctx_label}</span>
              <span class={[
                @state.readiness == :missing_key && "font-semibold text-caution-fg",
                @state.readiness == :not_installed && "font-semibold text-ink-2",
                @state.readiness == :ready && "font-semibold text-pine-fg"
              ]}>
                · {case @state.readiness do
                  :missing_key -> "Needs API key"
                  :not_installed -> "Not installed"
                  :unavailable -> "Unavailable"
                  :ready -> "Ready"
                end}
              </span>
            </div>
          </div>
          <span class="shrink-0 text-[13px] font-semibold text-pine-fg group-hover:underline">
            Change
          </span>
        </button>

        <div
          :if={@state.readiness == :missing_key}
          class="mt-2 flex flex-wrap items-center justify-between gap-2 border-l-[3px] border-l-waypoint bg-caution-bg/50 px-3 py-1.5 text-[12.5px] text-ink-2"
        >
          <span>Provider API key is not connected for {@state.provider_name}.</span>
          <button
            type="button"
            phx-click="open_accounts"
            class="cursor-pointer font-semibold text-pine-fg hover:underline"
          >
            Connect key in Accounts →
          </button>
        </div>

        <div
          :if={@state.readiness == :not_installed}
          class="mt-2 flex flex-wrap items-center justify-between gap-2 border-l-[3px] border-l-border-strong bg-canvas px-3 py-1.5 text-[12.5px] text-ink-2"
        >
          <span>{@state.provider_name} CLI was not detected on PATH.</span>
          <button
            type="button"
            phx-click="open_accounts"
            class="cursor-pointer font-semibold text-pine-fg hover:underline"
          >
            Check CLI in Accounts →
          </button>
        </div>

        <p
          :if={@state.vision_warning?}
          class="mt-2 border-l-[3px] border-l-waypoint bg-caution-bg/50 px-3 py-1.5 text-[12.5px] font-medium text-caution-fg"
        >
          Selected model is not marked Vision-capable — choose a Vision model for screenshot analysis.
        </p>
        <p
          :if={@state.decision_warning?}
          class="mt-2 border-l-[3px] border-l-waypoint bg-caution-bg/50 px-3 py-1.5 text-[12.5px] font-medium text-caution-fg"
        >
          Selected model is not a dedicated Decision model — routing will fall back to slower chat JSON.
        </p>
      </div>

      <div class="min-w-0">
        <%= if @state.role in [:decision, :vision] do %>
          <span class="font-mono text-[12px] text-muted">
            {if @state.role == :vision, do: "Vision", else: "Decision API"}
          </span>
        <% else %>
          <%= case @state.support do %>
            <% {:selectable, levels} -> %>
              <div
                role="group"
                aria-label={"Default #{@state.role} reasoning level"}
                class="no-scrollbar flex w-full max-w-full items-center gap-0.5 overflow-x-auto rounded-control border border-hairline-med bg-canvas p-0.5 text-[11.5px] md:w-auto md:min-w-[228px]"
              >
                <button
                  id={"models-role-reasoning-#{@state.role}-default"}
                  type="button"
                  phx-click="set_role_reasoning"
                  phx-value-role={@state.role}
                  phx-value-reasoning=""
                  aria-pressed={to_string(@state.level in [nil, ""])}
                  class={[
                    "min-h-[40px] flex-1 cursor-pointer whitespace-nowrap rounded-[6px] px-2 transition-colors md:min-h-0 md:h-7 md:px-1.5",
                    @state.level in [nil, ""] && "bg-pine font-semibold text-white",
                    @state.level not in [nil, ""] && "font-medium text-ink-2 hover:text-ink"
                  ]}
                >
                  Auto
                </button>
                <button
                  :for={lvl <- levels}
                  id={"models-role-reasoning-#{@state.role}-#{lvl}"}
                  type="button"
                  phx-click="set_role_reasoning"
                  phx-value-role={@state.role}
                  phx-value-reasoning={lvl}
                  aria-pressed={to_string(@state.level == lvl)}
                  class={[
                    "min-h-[40px] flex-1 cursor-pointer whitespace-nowrap rounded-[6px] px-2 transition-colors md:min-h-0 md:h-7 md:px-1.5",
                    @state.level == lvl && "bg-pine font-semibold text-white",
                    @state.level != lvl && "font-medium text-ink-2 hover:text-ink"
                  ]}
                >
                  {compact_pill_level(lvl)}
                </button>
              </div>
            <% {:fixed, fixed} -> %>
              <span class="font-mono text-[12px] text-muted">
                {if is_binary(fixed),
                  do: "Fixed · " <> full_level_label(fixed),
                  else: "Fixed reasoning"}
              </span>
            <% :unknown -> %>
              <span class="font-mono text-[12px] text-muted">
                {if @state.level, do: full_level_label(@state.level), else: "Model default"}
              </span>
              <button
                :if={@state.level}
                type="button"
                phx-click="set_role_reasoning"
                phx-value-role={@state.role}
                phx-value-reasoning=""
                class="ml-2 cursor-pointer text-[12.5px] font-semibold text-pine-fg hover:underline"
              >
                Use model default
              </button>
          <% end %>
        <% end %>
      </div>
    </div>
    """
  end

  attr :opt, :map, required: true
  attr :role, :atom, required: true

  defp picker_option_row(assigns) do
    ~H"""
    <button
      id={"models-picker-opt-#{@role}-#{String.replace(@opt.value, ~r/[^a-zA-Z0-9_-]/, "-")}"}
      type="button"
      phx-click="pick_role_model"
      phx-value-role={@role}
      phx-value-model={@opt.value}
      disabled={not @opt.available?}
      class={[
        "flex min-h-[52px] w-full items-start justify-between gap-3 border-l-[3px] px-4 py-3 text-left transition-colors",
        @opt.available? && "cursor-pointer",
        not @opt.available? && "cursor-not-allowed bg-canvas/60",
        @opt.selected? && "border-l-pine bg-pine-bg/45",
        (not @opt.selected? and @opt.available?) && "border-l-transparent hover:bg-canvas",
        (not @opt.selected? and not @opt.available?) && "border-l-transparent"
      ]}
    >
      <div class="min-w-0 flex-1">
        <div class="flex flex-wrap items-center gap-1.5">
          <span class={[
            "text-[14px] font-semibold",
            @opt.available? && "text-ink",
            not @opt.available? && "text-ink-2"
          ]}>
            {@opt.label}
          </span>
          <span class={[
            "shrink-0 rounded-badge px-1.5 py-0.5 font-mono text-[10px] font-medium",
            @opt.tier == :premium && "border border-hairline-med bg-surface-2/80 text-ink-2",
            @opt.tier != :premium && "bg-canvas text-muted"
          ]}>
            {if @opt.tier == :premium, do: "Premium", else: "Workhorse"}
          </span>
        </div>
        <div class="mt-0.5 flex flex-wrap items-center gap-x-1.5 font-mono text-[12px] text-ink-2">
          <span>{@opt.provider}</span>
          <span :if={@opt.price}>· {@opt.price}</span>
          <span :if={@opt.ctx}>· {@opt.ctx}</span>
        </div>
      </div>

      <div class="flex shrink-0 items-center gap-1.5 pt-0.5">
        <span
          :if={@opt.missing_key?}
          class="rounded-pill bg-caution-bg px-2 py-0.5 text-[11px] font-semibold text-caution-fg"
        >
          Needs key
        </span>
        <span
          :if={@opt.not_installed?}
          class="rounded-pill bg-surface px-2 py-0.5 text-[11px] font-medium text-ink-2"
        >
          Not installed
        </span>
        <svg
          :if={@opt.selected?}
          class="h-4 w-4 shrink-0 text-pine-fg"
          viewBox="0 0 16 16"
          fill="none"
          stroke="currentColor"
          stroke-width="2"
          stroke-linecap="round"
          stroke-linejoin="round"
          aria-hidden="true"
        >
          <path d="m3.5 8.5 3 3 6-7" />
        </svg>
      </div>
    </button>
    """
  end

  defp compact_pill_level("xhigh"), do: "XHigh"
  defp compact_pill_level(lvl), do: level_label(lvl)

  defp primary_assignable_role(row, catalog) do
    cond do
      get_in(row, [:capabilities, :decisions]) == true -> :decision
      row.kind == :cli -> :planner
      Models.harness_supported?(row.value, catalog) -> :builder
      UtilityModel.supported_model?(row.value) -> :conversation
      true -> nil
    end
  end

  defp picker_defaults(:planner), do: PlannerSelection.local_harnesses()
  defp picker_defaults(:decision), do: Models.recommended_decision_models()
  defp picker_defaults(:vision), do: [Models.default_vision_model()]
  defp picker_defaults(_), do: []

  # Use the same role conversion and availability checks for rendering and saving.
  def picker_model_allowed?(role, value, catalog) do
    with key when is_binary(key) <- canonical_key(value),
         ^value <- offered_value(role, key),
         %{available?: true} <- picker_availability(role, value, catalog) do
      true
    else
      _ -> false
    end
  end

  defp picker_availability(:vision, value, catalog) do
    if value == Models.default_vision_model() or Models.supports_vision?(value, catalog),
      do: availability(:vision, value, catalog),
      else: %{available?: false, reason: :unavailable}
  end

  defp picker_availability(role, value, catalog), do: availability(role, value, catalog)

  defp compatible_picker_options(role, current_value, rows, catalog, search) do
    q = search |> to_string() |> String.trim() |> String.downcase()

    options =
      for row <- rows,
          value = offered_value(role, row.key),
          avail = picker_availability(role, value, catalog),
          avail.available? or avail[:reason] == :not_installed do
        %{
          key: row.key,
          value: value,
          label: row.label,
          tier: row.tier,
          provider: row.harness_name,
          price: format_price(Map.get(row, :pricing_per_1m)),
          ctx: format_context(Map.get(row, :context_length)),
          preferred?: row.preferred?,
          selected?: value == current_value,
          available?: avail.available?,
          missing_key?: row.missing_key?,
          not_installed?: avail[:reason] == :not_installed,
          decision?: get_in(row, [:capabilities, :decisions]) == true,
          search_text: row.search_text
        }
      end

    options =
      if role == :decision do
        Enum.sort_by(options, fn opt ->
          {if(opt.decision?, do: 0, else: 1), if(opt.preferred?, do: 0, else: 1), opt.label}
        end)
      else
        options
      end

    if q == "" do
      options
    else
      Enum.filter(options, &String.contains?(&1.search_text, q))
    end
  end

  @doc "Curated one-click workspace model presets built from real catalog recommendations."
  def workspace_model_presets(catalog) do
    planner_balanced =
      cond do
        installed?(catalog, "claude") -> "claude:sonnet"
        installed?(catalog, "codex") -> "codex"
        true -> "pi:openrouter/meta/muse-ember-1.1"
      end

    planner_frontier =
      cond do
        installed?(catalog, "claude") -> "claude:opus"
        installed?(catalog, "codex") -> "codex"
        true -> "pi:openrouter/meta/muse-ember-1.1"
      end

    [
      %{
        id: "balanced",
        name: "Balanced",
        cost_tag: "~$$",
        desc: "Frontier planner paired with fast workhorse build & review",
        assignments: %{
          conversation: %{model: "tencent/hy4.1-flash", reasoning: "low"},
          planner: %{model: planner_balanced, reasoning: "high"},
          builder: %{model: "meta/muse-ember-1.1", reasoning: "medium"},
          reviewer: %{model: "deepseek/deepseek-v4.1-flash-1214", reasoning: "medium"},
          decision: %{model: Models.default_decision_model()},
          vision: %{model: Models.default_vision_model()},
          utility: %{model: Models.default_utility_model(), reasoning: "low"}
        }
      },
      %{
        id: "workhorse",
        name: "Workhorse Saver",
        cost_tag: "~$",
        desc: "Lowest-cost fast workhorse models across every workflow role",
        assignments: %{
          conversation: %{model: "tencent/hy4.1-flash", reasoning: "none"},
          planner: %{model: "pi:openrouter/tencent/hy4.1-flash", reasoning: "medium"},
          builder: %{model: "deepseek/deepseek-v4.1-flash-1214", reasoning: "medium"},
          reviewer: %{model: "mistralai/mistral-5-nano", reasoning: "low"},
          decision: %{model: Models.default_decision_model()},
          vision: %{model: Models.default_vision_model()},
          utility: %{model: "mistralai/mistral-5-nano", reasoning: "low"}
        }
      },
      %{
        id: "frontier",
        name: "Frontier Max",
        cost_tag: "~$$$",
        desc: "Maximum reasoning depth on planning, implementation, and review",
        assignments: %{
          conversation: %{model: "meta/muse-ember-1.1", reasoning: "medium"},
          planner: %{model: planner_frontier, reasoning: "high"},
          builder: %{model: "meta/muse-ember-1.1", reasoning: "high"},
          reviewer: %{model: "deepseek/deepseek-v4.1-flash-1214", reasoning: "high"},
          decision: %{model: Models.default_decision_model()},
          vision: %{model: Models.default_vision_model()},
          utility: %{model: "deepseek/deepseek-v4.1-flash-1214", reasoning: "low"}
        }
      }
    ]
    |> Enum.map(fn preset ->
      assignments =
        Map.new(preset.assignments, fn
          {role, %{model: model, reasoning: level} = attrs} ->
            # A preset replaces any old level, even when the new model has no known levels.
            support = Reasoning.support(role, model, catalog)
            effective = if support != :unknown, do: Reasoning.clamp(level, support)
            {role, %{attrs | reasoning: effective}}

          assignment ->
            assignment
        end)

      %{preset | assignments: assignments}
    end)
  end

  def matching_preset_id(workspace, presets) do
    Enum.find_value(presets, fn preset ->
      matches? =
        Enum.all?(preset.assignments, fn {role, desired} ->
          workspace_model(workspace, role) == desired.model and
            workspace_level(workspace, role) == desired[:reasoning]
        end)

      if matches?, do: preset.id
    end)
  end

  defp workspace_model(workspace, :conversation),
    do: Workspaces.effective_conversation_model(workspace)

  defp workspace_model(workspace, :planner), do: workspace.default_planner
  defp workspace_model(workspace, :builder), do: workspace.default_builder
  defp workspace_model(workspace, :reviewer), do: workspace.default_reviewer
  defp workspace_model(workspace, :decision), do: Workspaces.effective_decision_model(workspace)
  defp workspace_model(workspace, :vision), do: Workspaces.effective_vision_model(workspace)
  defp workspace_model(workspace, :judgement), do: Workspaces.effective_judgement_model(workspace)
  defp workspace_model(workspace, :utility), do: Workspaces.effective_utility_model(workspace)

  defp workspace_level(workspace, :conversation),
    do: Workspaces.effective_conversation_reasoning(workspace)

  defp workspace_level(workspace, :planner), do: workspace.default_planner_reasoning
  defp workspace_level(workspace, :builder), do: workspace.default_builder_reasoning
  defp workspace_level(workspace, :reviewer), do: workspace.default_reviewer_reasoning
  defp workspace_level(workspace, :utility), do: Workspaces.effective_utility_reasoning(workspace)
  defp workspace_level(_workspace, _system_role), do: nil

  defp role_label(:conversation), do: "Conversation"
  defp role_label(:planner), do: "Planner"
  defp role_label(:builder), do: "Builder"
  defp role_label(:reviewer), do: "Reviewer"
  defp role_label(:decision), do: "Decision"
  defp role_label(:vision), do: "Image analysis"
  defp role_label(:judgement), do: "Decision"
  defp role_label(:utility), do: "General / Utility"

  defp role_sublabel(:conversation), do: "Daily chat · RAG & read-only tools"
  defp role_sublabel(:planner), do: "Specs, design & deep scouting"
  defp role_sublabel(:builder), do: "Code implementation & PRs"
  defp role_sublabel(:reviewer), do: "Isolated diff & spec review"

  defp role_sublabel(:decision),
    do: "Fast routing & judgment (reply vs. quiet, proposals, triage)"

  defp role_sublabel(:vision), do: "Attachment & screenshot analysis"

  defp role_sublabel(:judgement),
    do: "Fast routing & judgment (reply vs. quiet, proposals, triage)"

  defp role_sublabel(:utility), do: "Handoff briefs & PR copy"

  # --- Role model control (composer) ---

  attr :role, :atom, required: true
  attr :thread, :map, required: true
  attr :model_catalog, :map, default: %{}
  attr :preferred_models, :list, default: []
  attr :credential_statuses, :list, default: []
  attr :open_role, :atom, default: nil
  attr :control_view, :string, default: "preferred"
  attr :control_search, :string, default: ""
  attr :clamp_notice, :map, default: nil
  attr :latest_run, :map, default: nil
  attr :run_active?, :boolean, default: false
  attr :planner_active?, :boolean, default: false
  attr :planner_other_open?, :boolean, default: false
  attr :planner_other_value, :string, default: ""
  attr :planner_other_error, :string, default: nil
  attr :planner_other_location, :string, default: nil
  attr :workspace, :map, default: nil
  attr :sidebar_open?, :boolean, default: false
  attr :label_override, :string, default: nil
  attr :in_popover?, :boolean, default: false

  def role_model_control(assigns) do
    role = assigns.role
    thread = assigns.thread

    current_value =
      if role == :conversation,
        do:
          thread.conversation_model || Workspaces.effective_conversation_model(assigns.workspace),
        else: Map.get(thread, role)

    level_field = Reasoning.reasoning_field(role)
    current_level = Map.get(thread, level_field)
    open? = assigns.open_role == role
    catalog = assigns.model_catalog || %{}
    support = Reasoning.support(role, current_value, catalog)

    {model_label, level_text} =
      case role do
        :planner ->
          {Helpers.planner_model_label(current_value, catalog),
           if(current_level, do: " · " <> level_label(current_level), else: "")}

        _ ->
          {Helpers.model_display_name(current_value),
           if(current_level, do: " · " <> level_label(current_level), else: "")}
      end

    options =
      if open? do
        control_options(
          role,
          assigns.control_view,
          current_value,
          catalog,
          assigns.preferred_models || [],
          assigns.credential_statuses || [],
          assigns.control_search
        )
      else
        []
      end

    staging = if open?, do: staging_notice(role, assigns), else: nil

    notice =
      if (open? and assigns.clamp_notice) && assigns.clamp_notice.role == role,
        do: assigns.clamp_notice,
        else: nil

    popover_id = "role-model-popover-#{role}"
    trigger_id = "role-model-trigger-#{role}"
    models_link = models_link(assigns.workspace, thread)

    assigns =
      assigns
      |> assign(:current_value, current_value)
      |> assign(:current_level, current_level)
      |> assign(:open?, open?)
      |> assign(:support, support)
      |> assign(:model_label, model_label)
      |> assign(:level_text, level_text)
      |> assign(:options, options)
      |> assign(:staging, staging)
      |> assign(:notice, notice)
      |> assign(:popover_id, popover_id)
      |> assign(:trigger_id, trigger_id)
      |> assign(:models_link, models_link)
      |> assign(
        :show_other_form?,
        open? and role == :planner and assigns.planner_other_open? and
          assigns.planner_other_location not in ["new-thread", "models"]
      )
      |> assign(
        :other_location,
        if(assigns.planner_other_location in [nil, "new-thread", "models"],
          do: "control",
          else: assigns.planner_other_location
        )
      )

    ~H"""
    <div
      id={"role-model-control-#{@role}"}
      class="relative"
      phx-click-away={
        if @open?,
          do:
            JS.push("close_model_control", value: %{"role" => Atom.to_string(@role)})
            |> JS.focus(to: "##{@trigger_id}"),
          else: nil
      }
      phx-keydown={
        if @open?,
          do:
            JS.push("close_model_control", value: %{"role" => Atom.to_string(@role)})
            |> JS.focus(to: "##{@trigger_id}"),
          else: nil
      }
      phx-key="Escape"
    >
      <button
        id={@trigger_id}
        type="button"
        phx-click="open_model_control"
        phx-value-role={@role}
        aria-expanded={to_string(@open?)}
        aria-haspopup="dialog"
        aria-controls={if @open?, do: @popover_id, else: nil}
        class={[
          "flex min-w-0 cursor-pointer items-center gap-1 whitespace-nowrap rounded-control transition-colors",
          @in_popover? &&
            "h-7 border border-border-strong bg-white px-2 text-[12px] hover:bg-canvas",
          !@in_popover? && "h-8 px-1.5 text-[12.5px] hover:bg-surface"
        ]}
      >
        <span :if={!@in_popover?} class="text-muted">{@label_override || role_label(@role)}</span>
        <span :if={@in_popover?} class="sr-only">{@label_override || role_label(@role)}</span>
        <span class={[
          "truncate font-semibold text-ink",
          @in_popover? && "max-w-[132px]",
          !@in_popover? && "max-w-[140px]"
        ]}>{@model_label}</span>
        <span :if={@level_text != ""} class="font-medium text-ink-2">{@level_text}</span>
        <span class="text-muted" aria-hidden="true">
          <svg
            class="h-3 w-3 shrink-0"
            viewBox="0 0 16 16"
            fill="none"
            stroke="currentColor"
            stroke-width="1.6"
            stroke-linecap="round"
            stroke-linejoin="round"
          >
            <path d="M4.5 6.5 8 10l3.5-3.5" />
          </svg>
        </span>
      </button>

      <div
        :if={@open?}
        id={@popover_id}
        role="dialog"
        aria-label={"#{role_label(@role)} model and reasoning"}
        tabindex="-1"
        phx-keydown={
          JS.push("close_model_control", value: %{"role" => Atom.to_string(@role)})
          |> JS.focus(to: "##{@trigger_id}")
        }
        phx-key="Escape"
        phx-mounted={JS.focus_first()}
        class={[
          "absolute bottom-[calc(100%+10px)] w-[360px] max-w-[90vw] rounded-panel border border-border-strong bg-white p-3 shadow-lg",
          @in_popover? && "right-0 z-50",
          !@in_popover? && "z-40"
        ]}
      >
        <div
          :if={@staging}
          role="status"
          class="mb-2 rounded-control border border-caution-border bg-caution-bg px-2.5 py-2 text-[12.5px] text-caution-fg"
        >
          <p class="font-semibold">{@staging.title}</p>
          <p :if={@staging.detail} class="mt-0.5">{@staging.detail}</p>
        </div>

        <div
          :if={@notice}
          role="status"
          class="mb-2 rounded-control border border-caution-border bg-caution-bg px-2.5 py-2 text-[12.5px] text-caution-fg"
        >
          {clamp_notice_text(@notice)}
        </div>

        <div class="mb-2">
          <p class="text-[12px] font-medium text-muted">Reasoning</p>
          <%= case @support do %>
            <% {:selectable, levels} -> %>
              <div
                class="mt-1 flex flex-wrap gap-1"
                role="group"
                aria-label={"#{role_label(@role)} reasoning level"}
              >
                <button
                  :for={level <- levels}
                  type="button"
                  phx-click="select_thread_reasoning"
                  phx-value-role={@role}
                  phx-value-level={level}
                  aria-pressed={to_string(@current_level == level)}
                  class={[
                    "h-7 rounded-control px-2 text-[12px] font-medium",
                    @current_level == level && "bg-cta text-white",
                    @current_level != level && "bg-surface text-ink-2 hover:bg-surface-2"
                  ]}
                >
                  {level_label(level)}
                </button>
              </div>
            <% {:fixed, fixed} -> %>
              <p class="mt-1 text-[12.5px] text-ink-2">
                {if is_binary(fixed),
                  do: "Fixed reasoning · " <> full_level_label(fixed),
                  else: "Fixed reasoning"}
              </p>
            <% :unknown -> %>
              <div class="mt-1 flex flex-wrap items-center gap-2">
                <button
                  type="button"
                  phx-click="select_thread_reasoning"
                  phx-value-role={@role}
                  phx-value-level=""
                  aria-pressed={to_string(is_nil(@current_level))}
                  class={[
                    "h-7 rounded-control px-2 text-[12px] font-medium",
                    is_nil(@current_level) && "bg-cta text-white",
                    not is_nil(@current_level) && "bg-surface text-ink-2 hover:bg-surface-2"
                  ]}
                >
                  Model default
                </button>
                <span :if={@current_level} class="text-[12px] text-ink-2">
                  Current: {full_level_label(@current_level)}
                </span>
              </div>
          <% end %>
        </div>

        <div class="mb-2 flex items-center justify-between gap-2 border-t border-border pt-2">
          <div class="flex items-center gap-1" role="tablist" aria-label="Model views">
            <button
              type="button"
              role="tab"
              phx-click="model_control_view"
              phx-value-role={@role}
              phx-value-view="preferred"
              aria-selected={to_string(@control_view == "preferred")}
              class={[
                "h-7 rounded-control px-2 text-[12px] font-medium",
                @control_view == "preferred" && "bg-surface-2 font-semibold text-ink",
                @control_view != "preferred" && "text-muted hover:bg-surface"
              ]}
            >
              Preferred ({length(@preferred_models)})
            </button>
            <button
              type="button"
              role="tab"
              phx-click="model_control_view"
              phx-value-role={@role}
              phx-value-view="all"
              aria-selected={to_string(@control_view == "all")}
              class={[
                "h-7 rounded-control px-2 text-[12px] font-medium",
                @control_view == "all" && "bg-surface-2 font-semibold text-ink",
                @control_view != "all" && "text-muted hover:bg-surface"
              ]}
            >
              All models
            </button>
          </div>
        </div>

        <form
          :if={@control_view == "all"}
          id={"model-control-search-#{@role}"}
          phx-change="model_control_search"
          phx-submit="model_control_search"
          class="mb-2"
        >
          <input
            id={"model-control-search-input-#{@role}"}
            name="query"
            type="search"
            value={@control_search}
            placeholder="Search models…"
            class="h-8 w-full rounded-control border border-input-border bg-white px-2.5 text-[12.5px] text-ink placeholder:text-muted focus:border-pine focus:outline-none"
          />
        </form>

        <div
          :if={@control_view == "preferred" and @preferred_models == []}
          class="mb-2 rounded-control border border-border bg-canvas px-2.5 py-2 text-[12.5px] text-muted"
        >
          No preferred models yet. Use All models to star one.
        </div>

        <div
          :if={@options == [] and @control_view == "all" and String.trim(@control_search) != ""}
          class="rounded-control border border-border bg-canvas px-2.5 py-2 text-[12.5px] text-muted"
        >
          <p>No models match "{String.trim(@control_search)}".</p>
          <button
            type="button"
            phx-click="model_control_search"
            phx-value-query=""
            class="mt-1 text-[12px] font-semibold text-pine hover:underline"
          >
            Clear search
          </button>
        </div>

        <ul class="max-h-[260px] space-y-1 overflow-y-auto">
          <li
            :for={option <- @options}
            class={[
              "flex items-center justify-between gap-1.5 rounded-control border px-2 py-1.5",
              option.selected? && "border-pine bg-pine-bg/40",
              not option.selected? && "border-transparent hover:bg-canvas"
            ]}
          >
            <button
              type="button"
              phx-click="select_thread_model"
              phx-value-role={@role}
              phx-value-model={option.value}
              disabled={not option.available?}
              class={[
                "min-w-0 flex-1 text-left text-[12.5px]",
                option.available? && "cursor-pointer",
                not option.available? && "cursor-not-allowed opacity-60"
              ]}
            >
              <span class="block truncate font-semibold text-ink">{option.label}</span>
              <span class="block truncate font-mono text-[11px] text-muted">{option.detail}</span>
              <span class="mt-0.5 flex flex-wrap gap-1">
                <span
                  :if={option.selected?}
                  class="rounded-badge bg-pine px-1.5 py-0.5 text-[10.5px] font-semibold text-white"
                >
                  Current
                </span>
                <span
                  :if={option.unavailable?}
                  class="rounded-badge bg-surface px-1.5 py-0.5 text-[10.5px] font-medium text-muted"
                >
                  Unavailable
                </span>
                <span
                  :if={option.not_installed?}
                  class="rounded-badge bg-surface px-1.5 py-0.5 text-[10.5px] font-medium text-muted"
                >
                  Not installed
                </span>
                <span
                  :if={option.not_in_list?}
                  class="rounded-badge bg-caution-bg px-1.5 py-0.5 text-[10.5px] font-medium text-caution-fg"
                >
                  Not in current list
                </span>
              </span>
            </button>

            <div class="flex shrink-0 items-center gap-1">
              <button
                :if={option.missing_key? and option.available?}
                type="button"
                phx-click="open_accounts"
                class="rounded-badge bg-caution-bg px-1.5 py-0.5 text-[10.5px] font-medium text-caution-fg hover:underline"
              >
                Needs API key
              </button>
              <button
                :if={not option.other? and option.key != nil}
                type="button"
                phx-click="toggle_preferred_model"
                phx-value-model={option.value}
                aria-pressed={to_string(option.preferred?)}
                aria-label={
                  if(option.preferred?,
                    do: "Remove #{option.label} from preferred models",
                    else: "Add #{option.label} to preferred models"
                  )
                }
                class={[
                  "inline-flex h-7 w-7 items-center justify-center rounded-control",
                  option.preferred? && "bg-pine-bg text-pine",
                  not option.preferred? && "text-muted hover:bg-surface hover:text-ink"
                ]}
              >
                <svg
                  class="h-3.5 w-3.5 shrink-0"
                  viewBox="0 0 16 16"
                  fill={if option.preferred?, do: "currentColor", else: "none"}
                  stroke="currentColor"
                  stroke-width="1.4"
                  aria-hidden="true"
                >
                  <path d="M8 1.75l1.92 3.89 4.3.62-3.11 3.03.73 4.28L8 11.55l-3.84 2.02.73-4.28-3.11-3.03 4.3-.62L8 1.75Z" />
                </svg>
              </button>
            </div>
          </li>
        </ul>

        <div
          :if={@show_other_form?}
          class="mt-2 rounded-control border border-border bg-canvas px-2.5 py-2"
        >
          <label
            for={"#{@popover_id}-workhorse-model"}
            class="block text-[12px] font-medium text-muted"
          >
            OpenRouter model ID
          </label>
          <input
            id={"#{@popover_id}-workhorse-model"}
            name="workhorse_model"
            type="text"
            value={@planner_other_value}
            placeholder="vendor/model"
            autocomplete="off"
            spellcheck="false"
            phx-keyup="workhorse_model_input"
            class="mt-1 h-8 w-full rounded-control border border-input-border bg-white px-2.5 text-[12.5px] text-ink focus:border-pine focus:outline-none"
          />
          <p
            :if={@planner_other_error}
            role="alert"
            class="mt-1 text-[12px] font-medium text-error-fg"
          >
            {@planner_other_error}
          </p>
          <div class="mt-2 flex items-center gap-1.5">
            <button
              type="button"
              phx-click="use_workhorse_model"
              phx-value-location={@other_location}
              phx-value-model={@planner_other_value}
              class="inline-flex h-7 items-center rounded-control bg-cta px-2.5 text-[12px] font-semibold text-white hover:bg-cta-hover"
            >
              Use model
            </button>
            <button
              type="button"
              phx-click="cancel_workhorse_model"
              phx-value-location={@other_location}
              class="inline-flex h-7 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface"
            >
              Cancel
            </button>
          </div>
        </div>

        <div class="mt-2 flex items-center justify-between border-t border-border pt-2">
          <.link
            patch={@models_link}
            class="text-[12px] font-semibold text-pine hover:underline"
          >
            Manage preferred models →
          </.link>
        </div>
      </div>
    </div>
    """
  end

  defp clamp_notice_text(%{from: from, to: to}) do
    case {from, to} do
      {nil, _} ->
        "Reasoning adjusted for this model."

      {from, nil} ->
        "#{full_level_label(from)} isn't supported by this model. Reset to the model default."

      {from, to} ->
        "#{full_level_label(from)} isn't available on this model. Adjusted to #{full_level_label(to)}."
    end
  end

  defp models_link(nil, _thread), do: ~p"/models"

  defp models_link(workspace, %{id: thread_id}) do
    ~p"/models?#{[workspace_id: workspace.id, thread_id: thread_id]}"
  end

  defp models_link(workspace, _thread) do
    ~p"/models?#{[workspace_id: workspace.id]}"
  end
end
