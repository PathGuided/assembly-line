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

  alias FactoryHarnessUiWeb.ThreadLive.{Components, Helpers}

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

  def workspace_models_list(catalog, preferred_models, credential_statuses) do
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

    extra_starred =
      preferred_models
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

    (standard ++ cli ++ extra_starred ++ remote_gateway)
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
            last =
              if selection.model,
                do: selection.model |> String.split("-") |> List.last(),
                else: nil

            if Reasoning.valid_level?(last), do: "Fixed · #{level_label(last)}", else: "Fixed"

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
    rows = workspace_models_list(catalog, prefs, assigns.credential_statuses)
    filtered_rows = filter_rows(rows, assigns.search, assigns.models_filter)
    default_roles = default_role_labels(workspace)
    freshness_alerts = ModelFreshness.analyze(prefs, workspaces, catalog)
    missing_openrouter? = openrouter_missing_key?(assigns.credential_statuses)

    build_role_state = fn role ->
      model = workspace_model(workspace, role)
      level = workspace_level(workspace, role)
      support = Reasoning.support(role, model, catalog)
      tier = Models.tier(model, catalog)

      %{
        role: role,
        label: role_label(role),
        sublabel: role_sublabel(role),
        model: model,
        tier: tier,
        vision_warning?: role == :vision and not Models.supports_vision?(model, catalog),
        decision_warning?: role == :decision and not Models.decision_model?(model, catalog),
        level: level,
        support: support,
        model_options:
          if(role == :planner,
            do: [],
            else: default_workhorse_options(role, model, catalog, prefs)
          ),
        level_options: default_level_options(role, model, level, support, catalog)
      }
    end

    work_states = Enum.map(@work_roles, build_role_state)
    system_states = Enum.map(@system_roles, build_role_state)

    base_filter_chips = [
      {"all", "All"},
      {"preferred", "Preferred"},
      {"premium", "Premium"},
      {"workhorse", "Workhorse"},
      {"vision", "Vision"},
      {"decisions", "Decision"},
      {"openrouter", "OpenRouter"},
      {"opencode_go", "OpenCode Go"},
      {"cli", "Local CLIs"}
    ]

    dynamic_provider_chips =
      rows
      |> Enum.filter(
        &(&1.kind == :workhorse and &1.harness_id not in ["openrouter", "opencode_go"])
      )
      |> Enum.group_by(& &1.harness_id)
      |> Enum.map(fn {prov_id, prov_rows} ->
        first = hd(prov_rows)
        {prov_id, "#{first.harness_name} (#{length(prov_rows)})"}
      end)
      |> Enum.sort_by(fn {_id, label} -> String.downcase(label) end)

    filter_chips = base_filter_chips ++ dynamic_provider_chips
    recommendations = ModelRecommendations.current()

    assigns =
      assigns
      |> assign(:rows, rows)
      |> assign(:filtered_rows, filtered_rows)
      |> assign(:filter_chips, filter_chips)
      |> assign(:recommendations_updated_at, recommendations.updated_at)
      |> assign(:default_roles, default_roles)
      |> assign(:work_states, work_states)
      |> assign(:system_states, system_states)
      |> assign(:freshness_alerts, freshness_alerts)
      |> assign(:missing_openrouter?, missing_openrouter?)
      |> assign(:trimmed_search, String.trim(assigns.search || ""))

    ~H"""
    <div class="flex min-h-0 min-w-0 flex-1 flex-col overflow-hidden bg-white">
      <header class="shrink-0 border-b border-border">
        <div class="flex h-14 items-center justify-between gap-4 px-6">
          <div class="flex min-w-0 items-baseline gap-3">
            <h1 class="text-[17.5px] font-semibold text-ink">Models</h1>
            <span class="truncate text-[13.5px] text-muted">
              Registered providers, Preferred list &amp; universal roles · Recommendations {@recommendations_updated_at}
            </span>
          </div>
          <div class="flex shrink-0 items-center gap-2">
            <button
              :if={@preferred_models == []}
              type="button"
              phx-click="seed_preferred_models"
              class="inline-flex h-9 shrink-0 items-center rounded-control bg-cta px-3.5 text-[13.5px] font-semibold text-white hover:bg-cta-hover"
            >
              Seed starter models
            </button>
            <button
              id="refresh-model-catalog-btn"
              type="button"
              phx-click="refresh_model_catalog"
              class="inline-flex h-9 shrink-0 items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink hover:bg-surface"
            >
              Refresh catalog
            </button>
            <button
              type="button"
              phx-click="open_accounts"
              class="inline-flex h-9 shrink-0 items-center rounded-control border border-border-strong bg-white px-3.5 text-[13.5px] font-semibold text-ink hover:bg-surface"
            >
              Accounts &amp; keys
            </button>
          </div>
        </div>
      </header>

      <div id="models-page-scroll" class="min-h-0 flex-1 overflow-y-auto px-6 py-6">
        <div class="max-w-[960px]">
          <section
            :if={@missing_openrouter?}
            id="models-openrouter-onboarding"
            class="mb-5 rounded-panel border border-caution-border bg-caution-bg px-4 py-3.5 text-[13.5px] text-caution-fg"
          >
            <div class="flex flex-wrap items-center justify-between gap-3">
              <div>
                <p class="font-semibold text-ink">
                  Connect an OpenRouter account to unlock the full workflow
                </p>
                <p class="mt-0.5 text-ink-2">
                  Assembly Line routes conversations, decision checks, image analysis, and workhorse builds through OpenRouter (or low-cost flat-rate gateways like OpenCode Go).
                </p>
              </div>
              <button
                type="button"
                phx-click="open_accounts"
                class="inline-flex h-9 shrink-0 items-center rounded-control bg-cta px-3.5 text-[13.5px] font-semibold text-white hover:bg-cta-hover"
              >
                Connect OpenRouter key
              </button>
            </div>
          </section>

          <section
            :if={@freshness_alerts != []}
            id="models-freshness-banner"
            class="mb-5 rounded-panel border border-caution-border bg-caution-bg px-4 py-3.5 text-[13.5px]"
          >
            <div class="flex flex-wrap items-center justify-between gap-3">
              <div>
                <p class="font-semibold text-ink">
                  {length(@freshness_alerts)} preferred or default {if length(@freshness_alerts) == 1,
                    do: "model needs",
                    else: "models need"} attention
                </p>
                <p class="mt-0.5 text-ink-2">
                  Background freshness checks detected outdated or delisted models in your catalog.
                </p>
              </div>
              <button
                type="button"
                phx-click="upgrade_all_freshness_models"
                class="inline-flex h-8 shrink-0 items-center rounded-control bg-cta px-3 text-[13px] font-semibold text-white hover:bg-cta-hover"
              >
                Upgrade flagged models
              </button>
            </div>
            <ul class="mt-2.5 divide-y divide-caution-border/60 border-t border-caution-border/60 pt-2">
              <li
                :for={alert <- @freshness_alerts}
                class="flex flex-wrap items-center justify-between gap-2 py-1.5 text-[13px]"
              >
                <div class="min-w-0">
                  <span class="font-mono font-medium text-ink">{alert.model_key}</span>
                  <span class="ml-1.5 text-caution-fg">· {alert.reason}</span>
                </div>
                <button
                  :if={alert.recommended_key}
                  type="button"
                  phx-click="upgrade_freshness_model"
                  phx-value-old={alert.model_key}
                  phx-value-new={alert.recommended_key}
                  class="inline-flex h-7 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12.5px] font-semibold text-ink hover:bg-surface"
                >
                  Upgrade to {alert.recommended_label || alert.recommended_key}
                </button>
              </li>
            </ul>
          </section>

          <section aria-labelledby="defaults-heading" class="mb-5">
            <div>
              <h2 id="defaults-heading" class="text-[15px] font-semibold text-ink">
                Work role defaults
              </h2>
              <p class="mt-0.5 text-[13.5px] text-muted">
                Applies to new threads in {@workspace.name}. Any Preferred or catalog model can be assigned to any role; Premium and Workhorse tiers stay labeled clearly.
              </p>
            </div>

            <div class="mt-2.5 divide-y divide-border rounded-panel border border-border-strong bg-white">
              <form
                :for={state <- @work_states}
                id={"models-default-#{state.role}-form"}
                phx-change="set_role_default"
                class="grid grid-cols-[204px_minmax(0,1fr)_132px] items-center gap-3 px-4 py-2.5"
              >
                <input type="hidden" name="role" value={state.role} />
                <div>
                  <div class="flex items-center gap-1.5">
                    <label
                      for={"default-#{state.role}"}
                      class="block text-[14px] font-semibold text-ink"
                    >
                      {state.label}
                    </label>
                    <span class={[
                      "rounded-badge px-1.5 py-0.5 font-mono text-[11px] font-medium",
                      state.tier == :premium && "bg-ink text-white",
                      state.tier != :premium && "bg-surface-2 text-ink-2"
                    ]}>
                      {if state.tier == :premium, do: "Premium", else: "Workhorse"}
                    </span>
                  </div>
                  <span class="block text-[12.5px] text-muted">{state.sublabel}</span>
                </div>

                <div>
                  <%= if state.role == :planner do %>
                    <Components.planner_select
                      id="default-planner"
                      name="model"
                      selected={state.model}
                      model_catalog={@model_catalog}
                      other_open?={@planner_other_open? and @planner_other_location == "models"}
                      other_value={@planner_other_value}
                      other_error={@planner_other_error}
                      location="models"
                      class="h-9 w-full appearance-none rounded-control border border-input-border bg-white pl-3 pr-9 text-[13.5px] font-medium text-ink focus:border-pine focus:outline-none"
                    />
                  <% else %>
                    <div class="relative">
                      <select
                        id={"default-#{state.role}"}
                        name="model"
                        aria-label={"Default #{state.role} model"}
                        class="h-9 w-full appearance-none rounded-control border border-input-border bg-white pl-3 pr-9 text-[13.5px] font-medium text-ink focus:border-pine focus:outline-none"
                      >
                        <option
                          :for={option <- state.model_options}
                          value={option.value}
                          selected={option.value == state.model}
                          disabled={not option.available?}
                        >
                          {option.label}{if not option.available?, do: " (unavailable)", else: ""}
                        </option>
                      </select>
                      <span class="pointer-events-none absolute right-2.5 top-1/2 -translate-y-1/2 text-muted">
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
                          <path d="M4.5 6.5 8 10l3.5-3.5" />
                        </svg>
                      </span>
                    </div>
                  <% end %>
                </div>

                <div>
                  <%= case state.support do %>
                    <% {:selectable, _levels} -> %>
                      <div class="relative">
                        <select
                          id={"default-#{state.role}-level"}
                          name="reasoning"
                          aria-label={"Default #{state.role} reasoning level"}
                          class="h-9 w-full appearance-none rounded-control border border-input-border bg-white pl-3 pr-9 text-[13.5px] font-medium text-ink focus:border-pine focus:outline-none"
                        >
                          <option
                            :for={level <- state.level_options}
                            value={level}
                            selected={(state.level || "") == level}
                          >
                            {if level == "", do: "Model default", else: full_level_label(level)}
                          </option>
                        </select>
                        <span class="pointer-events-none absolute right-2.5 top-1/2 -translate-y-1/2 text-muted">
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
                            <path d="M4.5 6.5 8 10l3.5-3.5" />
                          </svg>
                        </span>
                      </div>
                    <% {:fixed, fixed} -> %>
                      <span class="block text-[13px] font-medium text-ink-2">
                        {if is_binary(fixed),
                          do: "Fixed · " <> full_level_label(fixed),
                          else: "Fixed reasoning"}
                      </span>
                    <% :unknown -> %>
                      <%= if state.level do %>
                        <div class="flex flex-col gap-1">
                          <span class="text-[12.5px] text-ink-2">
                            Current: {full_level_label(state.level)}
                          </span>
                          <button
                            type="button"
                            phx-click="set_role_default"
                            phx-value-role={state.role}
                            phx-value-reasoning=""
                            class="w-fit text-[12.5px] font-semibold text-pine hover:underline"
                          >
                            Use model default
                          </button>
                        </div>
                      <% else %>
                        <span class="block text-[13px] font-medium text-ink-2">
                          Model default
                        </span>
                      <% end %>
                  <% end %>
                </div>
              </form>
            </div>

            <div id="models-system-roles" class="mt-3 rounded-panel border border-border bg-canvas">
              <button
                id="models-system-roles-toggle"
                type="button"
                phx-click="toggle_models_system_roles"
                aria-expanded={to_string(@system_roles_open?)}
                aria-controls="models-system-roles-panel"
                class="flex w-full items-center justify-between gap-2 px-4 py-2.5 text-left text-[13.5px] font-semibold text-ink hover:text-pine"
              >
                <span>System &amp; background roles (Decision, Image analysis, Utility)</span>
                <svg
                  class={[
                    "h-4 w-4 shrink-0 text-muted transition-transform",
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
              </button>
              <div
                :if={@system_roles_open?}
                id="models-system-roles-panel"
                class="divide-y divide-border border-t border-border bg-white"
              >
                <form
                  :for={state <- @system_states}
                  id={"models-default-#{state.role}-form"}
                  phx-change="set_role_default"
                  class="grid grid-cols-[204px_minmax(0,1fr)_132px] items-center gap-3 px-4 py-2.5"
                >
                  <input type="hidden" name="role" value={state.role} />
                  <div>
                    <label
                      for={"default-#{state.role}"}
                      class="block text-[14px] font-semibold text-ink"
                    >
                      {state.label}
                    </label>
                    <span class="block text-[12.5px] text-muted">{state.sublabel}</span>
                  </div>
                  <div>
                    <div class="relative">
                      <select
                        id={"default-#{state.role}"}
                        name="model"
                        aria-label={"Default #{state.role} model"}
                        class="h-9 w-full appearance-none rounded-control border border-input-border bg-white pl-3 pr-9 text-[13.5px] font-medium text-ink focus:border-pine focus:outline-none"
                      >
                        <option
                          :for={option <- state.model_options}
                          value={option.value}
                          selected={option.value == state.model}
                          disabled={not option.available?}
                        >
                          {option.label}{if not option.available?, do: " (unavailable)", else: ""}
                        </option>
                      </select>
                      <span class="pointer-events-none absolute right-2.5 top-1/2 -translate-y-1/2 text-muted">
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
                          <path d="M4.5 6.5 8 10l3.5-3.5" />
                        </svg>
                      </span>
                    </div>
                    <p
                      :if={state.vision_warning?}
                      class="mt-1 text-[12px] font-medium text-caution-fg"
                    >
                      Selected model is not marked Vision-capable — choose a Vision model for screenshot analysis.
                    </p>
                    <p
                      :if={state.decision_warning?}
                      class="mt-1 text-[12px] font-medium text-caution-fg"
                    >
                      Selected model is not a dedicated Decision model — routing will fall back to slower chat JSON.
                    </p>
                  </div>
                  <div>
                    <%= if state.role == :utility do %>
                      <%= case state.support do %>
                        <% {:selectable, _levels} -> %>
                          <select
                            id={"default-#{state.role}-level"}
                            name="reasoning"
                            aria-label={"Default #{state.role} reasoning level"}
                            class="h-9 w-full appearance-none rounded-control border border-input-border bg-white pl-3 pr-9 text-[13.5px] font-medium text-ink focus:border-pine focus:outline-none"
                          >
                            <option
                              :for={level <- state.level_options}
                              value={level}
                              selected={(state.level || "") == level}
                            >
                              {if level == "", do: "Model default", else: full_level_label(level)}
                            </option>
                          </select>
                        <% _ -> %>
                          <span class="block text-[13px] font-medium text-ink-2">Model default</span>
                      <% end %>
                    <% else %>
                      <span class="block text-[12.5px] font-mono text-muted">
                        {if state.role == :vision, do: "Vision", else: "Decision API"}
                      </span>
                    <% end %>
                  </div>
                </form>
              </div>
            </div>
          </section>

          <section aria-labelledby="catalog-heading">
            <div class="mb-3 flex flex-wrap items-start justify-between gap-3">
              <div>
                <h2 id="catalog-heading" class="text-[15px] font-semibold text-ink">
                  Preferred models &amp; local catalog
                </h2>
                <p class="mt-0.5 text-[13.5px] text-muted">
                  Starred models appear first in every thread's model picker. Provider routes are pinned automatically for workhorse runs.
                </p>
              </div>
              <div class="flex items-center gap-2">
                <span class="rounded-badge bg-pine-bg px-2 py-0.5 font-mono text-[12px] font-medium text-pine-fg">
                  {length(@preferred_models)} preferred
                </span>
                <form
                  id="models-search-form"
                  phx-change="models_search"
                  phx-submit="models_search"
                  class="relative w-[240px]"
                >
                  <label for="model-search" class="sr-only">Search local models</label>
                  <input
                    id="model-search"
                    name="query"
                    type="search"
                    value={@search}
                    placeholder="Search models or routes…"
                    class="h-9 w-full rounded-control border border-input-border bg-white px-3 text-[13.5px] text-ink placeholder:text-muted focus:border-pine focus:outline-none"
                  />
                </form>
              </div>
            </div>

            <div
              id="models-filter-bar"
              role="group"
              aria-label="Filter model catalog"
              class="mb-3 flex flex-wrap items-center gap-1.5"
            >
              <button
                :for={{value, label} <- @filter_chips}
                type="button"
                phx-click="models_filter"
                phx-value-filter={value}
                aria-pressed={to_string(@models_filter == value)}
                class={[
                  "inline-flex h-8 items-center rounded-control border px-2.5 text-[12.5px] font-medium transition-colors",
                  @models_filter == value &&
                    "border-pine-border bg-pine-bg font-semibold text-pine-fg",
                  @models_filter != value && "border-border bg-white text-ink-2 hover:bg-surface"
                ]}
              >
                {label}
              </button>
            </div>

            <div
              :if={@preferred_models == []}
              id="models-empty-preferred"
              class="mb-3 rounded-panel border border-border-strong bg-canvas px-4 py-3 text-[13.5px] text-ink-2"
            >
              <p class="font-semibold text-ink">No preferred models yet</p>
              <p class="mt-0.5 text-muted">
                Star any model below to pin it to the top of every thread's model picker.
              </p>
            </div>

            <div
              :if={@filtered_rows == []}
              id="models-no-match"
              class="rounded-panel border border-border-strong bg-white px-4 py-6 text-center"
            >
              <p class="text-[14px] font-semibold text-ink">
                No models match "{@trimmed_search}"
              </p>
              <p class="mt-1 text-[13px] text-muted">
                Try a model name, model ID or harness name.
              </p>
              <button
                type="button"
                phx-click="clear_models_search"
                class="mt-3 inline-flex h-9 items-center rounded-control border border-border-strong bg-white px-3.5 text-[13.5px] font-semibold text-ink hover:bg-surface"
              >
                Clear search
              </button>
            </div>

            <div
              :if={@filtered_rows != []}
              class="overflow-x-auto rounded-panel border border-border-strong bg-white"
            >
              <table class="w-full border-collapse text-[13.5px]">
                <thead class="bg-surface text-left text-[12.5px] text-muted">
                  <tr>
                    <th scope="col" class="py-2.5 pl-4 pr-3 font-medium">Model</th>
                    <th scope="col" class="px-3 py-2.5 font-medium">Provider / route</th>
                    <th scope="col" class="px-3 py-2.5 font-medium">Reasoning</th>
                    <th scope="col" class="px-3 py-2.5 font-medium">Local readiness</th>
                    <th scope="col" class="px-3 py-2.5 font-medium">Default role</th>
                    <th scope="col" class="py-2.5 pl-3 pr-4 text-right font-medium">Preferred</th>
                  </tr>
                </thead>
                <tbody class="divide-y divide-border">
                  <tr :for={row <- @filtered_rows} data-model-key={row.key} class="hover:bg-canvas">
                    <th scope="row" class="max-w-[300px] py-2 pl-4 pr-2.5 text-left font-normal">
                      <div class="flex flex-wrap items-center gap-1.5">
                        <span class="max-w-[200px] truncate font-semibold text-ink" title={row.label}>{row.label}</span>
                        <span class={[
                          "shrink-0 rounded-badge px-1.5 py-0.5 font-mono text-[10.5px] font-medium",
                          row.tier == :premium && "bg-ink text-white",
                          row.tier != :premium && "bg-surface-2 text-ink-2"
                        ]}>
                          {if row.tier == :premium, do: "Premium", else: "Workhorse"}
                        </span>
                        <span
                          :if={is_binary(row.family) and row.family != ""}
                          class="shrink-0 rounded-badge bg-pine-bg px-1.5 py-0.5 font-mono text-[10.5px] font-medium text-pine-fg"
                        >
                          @{row.family}
                        </span>
                      </div>
                      <div class="mt-0.5 flex flex-wrap items-center gap-1.5 font-mono text-[11.5px] text-muted">
                        <span class="max-w-[220px] truncate" title={row.id}>{row.id}</span>
                        <span
                          :if={ctx = format_context(Map.get(row, :context_length))}
                          class="whitespace-nowrap text-ink-2"
                        >
                          · {ctx}
                        </span>
                        <span
                          :if={get_in(row, [:capabilities, :vision]) == true}
                          class="rounded-badge bg-surface px-1.5 py-0.5 text-[10.5px] text-ink-2"
                        >
                          Vision
                        </span>
                        <span
                          :if={get_in(row, [:capabilities, :decisions]) == true}
                          class="rounded-badge bg-pine-bg px-1.5 py-0.5 text-[10.5px] font-medium text-pine-fg"
                        >
                          Decision
                        </span>
                      </div>
                    </th>
                    <td class="px-2.5 py-2 font-mono text-[12px] text-ink-2 whitespace-nowrap">
                      <div>{row.harness_name}</div>
                      <div
                        :if={price = format_price(Map.get(row, :pricing_per_1m))}
                        class="text-[11px] text-muted tabular-nums"
                      >
                        {price} / 1M
                      </div>
                    </td>
                    <td class="px-2.5 py-2 text-[13px] text-ink-2 whitespace-nowrap">
                      {reasoning_summary(row)}
                    </td>
                    <td class="px-2.5 py-2">
                      <div class="flex flex-wrap items-center gap-1.5">
                        <%= cond do %>
                          <% row.missing_key? -> %>
                            <button
                              type="button"
                              phx-click="open_accounts"
                              class="inline-flex items-center whitespace-nowrap rounded-badge bg-caution-bg px-2 py-0.5 text-[12px] font-medium text-caution-fg hover:underline"
                            >
                              Needs API key → Accounts
                            </button>
                          <% get_in(row, [:capabilities, :decisions]) == true -> %>
                            <span
                              title="Dedicated System One Decision model (OpenRouter Decisions API)"
                              class="inline-flex items-center whitespace-nowrap rounded-badge bg-pine-bg px-2 py-0.5 text-[12px] font-medium text-pine-fg"
                            >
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
                              class="inline-flex items-center whitespace-nowrap rounded-badge bg-surface px-2 py-0.5 text-[12px] font-medium text-muted"
                            >
                              {if row.utility_supported?,
                                do: "Chat / Utility only",
                                else: "Unavailable"}
                            </span>
                          <% row.not_installed? -> %>
                            <span class="inline-flex items-center whitespace-nowrap rounded-badge bg-surface px-2 py-0.5 text-[12px] font-medium text-muted">
                              Not installed
                            </span>
                          <% row.not_in_list? -> %>
                            <span class="inline-flex items-center whitespace-nowrap rounded-badge bg-caution-bg px-2 py-0.5 text-[12px] font-medium text-caution-fg">
                              Not in current list
                            </span>
                          <% true -> %>
                            <span class="inline-flex items-center whitespace-nowrap rounded-badge bg-pine-bg px-2 py-0.5 text-[12px] font-medium text-pine-fg">
                              Ready
                            </span>
                        <% end %>
                        <button
                          :if={row.missing_key? and not row.unavailable? and not row.not_installed?}
                          type="button"
                          phx-click="open_accounts"
                          class="text-[12px] font-medium text-pine hover:underline"
                        >
                          Accounts
                        </button>
                      </div>
                    </td>
                    <td class="px-2.5 py-2">
                      <div class="flex flex-wrap gap-1">
                        <span
                          :for={role_label <- Map.get(@default_roles, row.key, [])}
                          class="inline-flex items-center whitespace-nowrap rounded-badge bg-surface px-2 py-0.5 text-[12px] font-medium text-ink-2"
                        >
                          {role_label}
                        </span>
                      </div>
                    </td>
                    <td class="py-2 pl-2.5 pr-4 text-right">
                      <button
                        :if={row.key}
                        type="button"
                        phx-click="toggle_preferred_model"
                        phx-value-value={row.value}
                        aria-pressed={to_string(row.preferred?)}
                        aria-label={
                          if(row.preferred?,
                            do: "Remove #{row.label} from preferred models",
                            else: "Add #{row.label} to preferred models"
                          )
                        }
                        class={[
                          "inline-flex h-8 w-8 items-center justify-center rounded-control",
                          row.preferred? && "bg-pine-bg text-pine hover:bg-pine-border/40",
                          not row.preferred? &&
                            "text-muted hover:bg-surface hover:text-ink"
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
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>
          </section>
        </div>
      </div>
    </div>
    """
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

  defp default_workhorse_options(:decision, current_value, catalog, preferred_models) do
    pref_set = MapSet.new(preferred_models)
    current_opt = option_for_value(:decision, current_value, catalog, pref_set, [], current_value)

    curated_decisions =
      Models.recommended_decision_models()
      |> Enum.map(fn key ->
        opt = option_for_value(:decision, key, catalog, pref_set, [], current_value)

        case ModelCatalog.find_remote_model(key, catalog) do
          %{display_name: name} when is_binary(name) and name != "" -> %{opt | label: name}
          _ -> %{opt | label: key}
        end
      end)

    catalog_decisions =
      catalog
      |> ModelCatalog.all_remote_models()
      |> Enum.filter(fn m ->
        get_in(m, [:capabilities, :decisions]) == true and
          not String.starts_with?(m.key, "~")
      end)
      |> Enum.map(fn m ->
        option_for_value(:decision, m.key, catalog, pref_set, [], current_value)
        |> Map.put(:label, m.display_name)
      end)

    starred_fallbacks =
      preferred_models
      |> Enum.reject(&ModelPreferences.cli_key?/1)
      |> Enum.filter(&UtilityModel.supported_model?/1)
      |> Enum.map(fn key ->
        option_for_value(:decision, key, catalog, pref_set, [], current_value)
      end)

    options =
      Enum.uniq_by(curated_decisions ++ catalog_decisions ++ starred_fallbacks, & &1.value)

    if current_value != nil and not Enum.any?(options, &(&1.value == current_value)) do
      options ++ [current_opt]
    else
      options
    end
  end

  defp default_workhorse_options(role, current_value, catalog, preferred_models) do
    pref_set = MapSet.new(preferred_models)
    current_opt = option_for_value(role, current_value, catalog, pref_set, [], current_value)

    standard =
      Models.standard()
      |> Enum.flat_map(fn entry ->
        option = option_for_value(role, entry.id, catalog, pref_set, [], current_value)
        [%{option | label: entry.name}]
      end)
      |> Enum.uniq_by(& &1.value)

    starred =
      preferred_models
      |> Enum.reject(&ModelPreferences.cli_key?/1)
      |> Enum.reject(&Models.decision_model?(&1, catalog))
      |> Enum.reject(fn key ->
        role in [:utility, :vision, :judgement] and not UtilityModel.supported_model?(key)
      end)
      |> Enum.reject(fn key -> Enum.any?(standard, &(&1.value == key)) end)
      |> Enum.map(fn key ->
        option_for_value(role, key, catalog, pref_set, [], current_value)
      end)

    role_curated =
      if role == :vision do
        vision_default = Models.default_vision_model()

        if Enum.any?(standard ++ starred, &(&1.value == vision_default)) do
          []
        else
          [option_for_value(role, vision_default, catalog, pref_set, [], current_value)]
        end
      else
        []
      end

    options = Enum.uniq_by(standard ++ role_curated ++ starred, & &1.value)

    if current_value != nil and not Enum.any?(options, &(&1.value == current_value)) do
      options ++ [current_opt]
    else
      options
    end
  end

  defp default_level_options(_role, _model, level, {:selectable, levels}, _catalog) do
    options = ["" | levels]

    if is_binary(level) and level != "" and not Enum.member?(levels, level) do
      options ++ [level]
    else
      options
    end
  end

  defp default_level_options(_role, _model, _level, _support, _catalog), do: [""]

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
                phx-value-value={option.value}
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
              phx-value-value={@planner_other_value}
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
