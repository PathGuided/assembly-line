defmodule FactoryHarnessUi.ModelFreshness do
  @moduledoc """
  Detects outdated or unavailable models across the user's Preferred list and
  workspace role defaults by comparing saved model keys against the curated
  recommendations manifest (`ModelRecommendations`) and the live provider
  catalogs.

  Upgrade recommendations prioritize curated manifest upgrades and ordered
  model lineages, falling back only to strict same-line semantic version
  comparisons that exclude `:batch`, `:tee`, `:free`, `~*-latest`, experimental,
  and unrelated model lines.
  """

  alias FactoryHarnessUi.{
    ModelCatalog,
    ModelPreferences,
    ModelRecommendations,
    Models,
    PlannerSelection,
    Repo,
    Workspaces
  }

  @type status :: :unavailable | :outdated

  @type alert :: %{
          model_key: String.t(),
          display_name: String.t(),
          status: status(),
          reason: String.t(),
          recommended_key: String.t() | nil,
          recommended_label: String.t() | nil,
          in_preferred?: boolean(),
          affected_roles: [String.t()]
        }

  @workspace_role_fields [
    {:conversation, :default_conversation, "Conversation"},
    {:planner, :default_planner, "Planner"},
    {:builder, :default_builder, "Builder"},
    {:reviewer, :default_reviewer, "Reviewer"},
    {:decision, :default_decision, "Decision"},
    {:vision, :default_vision, "Image analysis"},
    {:judgement, :default_judgement, "Judgement"},
    {:utility, :default_utility, "Utility"}
  ]

  @variant_suffix_regex ~r/:(batch|tee|free|exacto|nitro|floor|extended)$/i
  @non_prod_tokens ~w(preview exp alpha beta safeguard distill oss image audio embed)

  @doc """
  Computes freshness alerts for `preferred_models` and `workspaces` against `catalog`.
  Returns `[]` when no remote catalog has been loaded yet so first-launch / offline
  sessions do not emit false unavailable warnings.
  """
  @spec analyze([String.t()], [Workspaces.Workspace.t()], map() | nil) :: [alert()]
  def analyze(preferred_models, workspaces, catalog \\ nil) do
    catalog = catalog || ModelCatalog.snapshot()
    remote_models = ModelCatalog.all_remote_models(catalog)

    if remote_models == [] do
      []
    else
      remote_by_key = Map.new(remote_models, &{&1.key, &1})
      by_provider = Enum.group_by(remote_models, &normalize_provider(&1.provider))
      pref_set = MapSet.new(preferred_models || [])
      role_map = workspace_role_usage(workspaces || [])

      candidate_keys =
        (MapSet.to_list(pref_set) ++ Map.keys(role_map))
        |> Enum.uniq()
        |> Enum.reject(&ModelPreferences.cli_key?/1)

      candidate_keys
      |> Enum.map(fn key ->
        prov = provider(key)

        # An absent catalog says nothing about that provider's saved models.
        if models = by_provider[prov] do
          inspect_key(
            key,
            prov,
            remote_by_key,
            models,
            MapSet.member?(pref_set, key),
            Map.get(role_map, key, [])
          )
        end
      end)
      |> Enum.reject(&is_nil/1)
      |> Enum.sort_by(fn alert ->
        {if(alert.status == :unavailable, do: 0, else: 1), alert.model_key}
      end)
    end
  end

  @doc """
  Upgrades `old_key` to `new_key` across `ModelPreferences` and every workspace's
  matching role defaults, preserving historical threads and messages unchanged.
  """
  @spec upgrade_model(String.t(), String.t()) ::
          {:ok, %{preferred_updated: boolean(), workspaces_updated: non_neg_integer()}}
          | {:error, term()}
  def upgrade_model(old_key, new_key) when is_binary(old_key) and is_binary(new_key) do
    with {:ok, old} <- ModelPreferences.key(old_key),
         {:ok, new} <- ModelPreferences.key(new_key),
         false <- ModelPreferences.cli_key?(new) or ModelPreferences.cli_key?(old),
         false <- direct_non_gateway_key?(new) or direct_non_gateway_key?(old),
         true <- old != new and provider(old) == provider(new) do
      Repo.transact(
        fn ->
          count = Enum.count(Workspaces.list_workspaces(), &upgrade_roles(&1, old, new))

          with {:ok, changed?} <- ModelPreferences.replace(old, new) do
            if changed? or count > 0 do
              {:ok, %{preferred_updated: changed?, workspaces_updated: count}}
            else
              {:error, :no_matching_model}
            end
          end
        end,
        mode: :immediate
      )
    else
      _ -> {:error, :invalid_replacement}
    end
  end

  defp provider("opencode-go/" <> _), do: "opencode_go"
  defp provider("subq/" <> _), do: "subq"

  defp provider(key) when is_binary(key) do
    if Models.direct_provider_key?(key) do
      key |> String.split(":", parts: 2) |> hd() |> normalize_provider()
    else
      "openrouter"
    end
  end

  defp provider(_), do: "openrouter"

  defp normalize_provider(:opencode_go), do: "opencode_go"
  defp normalize_provider("opencode-go"), do: "opencode_go"
  defp normalize_provider(p) when is_atom(p), do: Atom.to_string(p)
  defp normalize_provider(p) when is_binary(p), do: String.downcase(p)

  @doc """
  Upgrades every alert that has a non-nil `recommended_key`.
  """
  @spec upgrade_all([alert()]) :: {:ok, non_neg_integer()}
  def upgrade_all(alerts) when is_list(alerts) do
    count =
      alerts
      |> Enum.filter(&is_binary(&1.recommended_key))
      |> Enum.reduce(0, fn alert, acc ->
        case upgrade_model(alert.model_key, alert.recommended_key) do
          {:ok, _} -> acc + 1
          _ -> acc
        end
      end)

    {:ok, count}
  end

  defp inspect_key(key, prov, remote_by_key, provider_models, in_preferred?, affected_roles) do
    cond do
      # Direct-only non-OpenRouter models (e.g. subq/*, deepseek:*) aren't tracked in OpenRouter catalog.
      direct_non_gateway_key?(key) ->
        nil

      not Map.has_key?(remote_by_key, key) ->
        rec = suggest_replacement(key, prov, provider_models)

        %{
          model_key: key,
          display_name: Models.display_name(key),
          status: :unavailable,
          reason: "No longer listed in the active provider catalog.",
          recommended_key: rec && rec.key,
          recommended_label: rec && rec.display_name,
          in_preferred?: in_preferred?,
          affected_roles: affected_roles
        }

      true ->
        current = Map.fetch!(remote_by_key, key)

        case find_recommended_upgrade(current, provider_models) do
          nil ->
            nil

          newer ->
            %{
              model_key: key,
              display_name: current.display_name,
              status: :outdated,
              reason:
                "Newer #{current.family || "model"} release available (#{newer.display_name}).",
              recommended_key: newer.key,
              recommended_label: newer.display_name,
              in_preferred?: in_preferred?,
              affected_roles: affected_roles
            }
        end
    end
  end

  defp direct_non_gateway_key?(key) when is_binary(key) do
    String.starts_with?(key, "subq/") or
      key in ["deepseek-chat", "deepseek-reasoner"] or
      Models.direct_provider_key?(key)
  end

  defp direct_non_gateway_key?(_), do: false

  defp find_recommended_upgrade(current, provider_models) do
    provider_by_key = Map.new(provider_models, &{&1.key, &1})
    available_keys = MapSet.new(Map.keys(provider_by_key))

    case ModelRecommendations.curated_upgrade(current.key, available_keys) do
      {:upgrade, target_key} ->
        Map.get(provider_by_key, target_key)

      :current ->
        # Already top of its curated lineage — only suggest a strictly newer
        # same-line semantic version if a brand-new release arrived ahead of the manifest.
        newer_same_line_version(current, provider_models)

      :unknown ->
        newer_same_line_version(current, provider_models)
    end
  end

  defp suggest_replacement(key, prov, provider_models) do
    provider_by_key = Map.new(provider_models, &{&1.key, &1})
    available_keys = MapSet.new(Map.keys(provider_by_key))
    clean_models = Enum.reject(provider_models, &excluded_upgrade_candidate?(&1.key, key))

    # 1. Explicit curated upgrade or lineage target available on this provider.
    curated =
      case ModelRecommendations.curated_upgrade(key, available_keys) do
        {:upgrade, target_key} -> Map.get(provider_by_key, target_key)
        _ -> nil
      end

    # 2. Same exact model line on this provider.
    line = model_line(key)

    same_line =
      if is_nil(curated) and is_binary(line) do
        clean_models
        |> Enum.filter(&(&1.key != key and model_line(&1.key) == line))
        |> sort_newest_first()
        |> List.first()
      else
        nil
      end

    # 3. Curated fallback replacement for this {provider, tier}.
    tier = Models.tier(key)

    manifest_fallback =
      if is_nil(curated) and is_nil(same_line) do
        case ModelRecommendations.fallback_replacement(prov, tier) do
          target when is_binary(target) -> Map.get(provider_by_key, target)
          _ -> nil
        end
      else
        nil
      end

    # 4. Curated starter model on this provider with matching tier, else clean same-tier model.
    fallback_pool =
      if clean_models != [],
        do: clean_models,
        else: Enum.reject(provider_models, &(variant_suffix(String.downcase(&1.key)) != nil))

    curated ||
      same_line ||
      manifest_fallback ||
      pick_clean_tier_fallback(fallback_pool, key, tier)
  end

  defp pick_clean_tier_fallback(clean_models, key, tier) do
    starters = MapSet.new(Models.starter_preferred_models())

    starter_match =
      clean_models
      |> Enum.find(&(&1.key != key and &1.tier == tier and MapSet.member?(starters, &1.key)))

    starter_match ||
      clean_models
      |> Enum.filter(&(&1.key != key and &1.tier == tier))
      |> sort_newest_first()
      |> List.first() ||
      clean_models
      |> Enum.find(&(&1.key != key))
  end

  defp newer_same_line_version(current, provider_models) do
    current_line = model_line(current.key)
    current_ver = semantic_version(current.key)

    if is_nil(current_line) or elem(current_ver, 0) == [] do
      nil
    else
      provider_models
      |> Enum.filter(fn candidate ->
        candidate.key != current.key and
          normalize_provider(candidate.provider) == normalize_provider(current.provider) and
          candidate.tier == current.tier and
          not excluded_upgrade_candidate?(candidate.key, current.key) and
          model_line(candidate.key) == current_line and
          semantic_version_newer?(semantic_version(candidate.key), current_ver)
      end)
      |> sort_newest_first()
      |> List.first()
    end
  end

  defp excluded_upgrade_candidate?(candidate_key, current_key) do
    cand_lower = String.downcase(candidate_key)
    curr_lower = String.downcase(current_key)

    cond do
      String.starts_with?(cand_lower, "~") ->
        true

      # Exclude routing suffixes (:batch, :tee, :free, etc.) unless current already uses the same suffix.
      variant_suffix(cand_lower) != variant_suffix(curr_lower) and
          variant_suffix(cand_lower) != nil ->
        true

      # Exclude preview/exp/oss/distill/safeguard/image/audio variants unless current also has that token.
      Enum.any?(@non_prod_tokens, fn token ->
        has_token?(cand_lower, token) and not has_token?(curr_lower, token)
      end) ->
        true

      true ->
        false
    end
  end

  defp variant_suffix(key) do
    case Regex.run(@variant_suffix_regex, key) do
      [_, suffix] -> suffix
      _ -> nil
    end
  end

  defp has_token?(key, token) do
    slug = key |> String.split("/") |> List.last() |> to_string() |> String.split(":") |> hd()
    # Treat preview/exp/alpha/beta/etc. as modifiers, not when the entire slug is that single word.
    slug != token and Regex.match?(~r/(?:^|[-_.])#{Regex.escape(token)}(?=$|[-_.])/i, slug)
  end

  defp sort_newest_first(models) do
    Enum.sort_by(
      models,
      fn m ->
        {major_nums, date_code} = semantic_version(m.key)
        padded = pad_version(major_nums, 4)
        # Prefer non-variant base slugs over suffixed ones and higher semver first.
        {padded, date_code, if(variant_suffix(m.key) == nil, do: 1, else: 0), m.key}
      end,
      :desc
    )
  end

  @doc false
  def model_line(key) when is_binary(key) do
    clean =
      key
      |> String.trim()
      |> String.downcase()
      |> String.split(":")
      |> hd()

    case String.split(clean, "/", parts: 2) do
      [vendor, slug] ->
        line_slug = normalize_line_slug(slug)
        if line_slug == "", do: nil, else: "#{vendor}/#{line_slug}"

      [slug] ->
        line_slug = normalize_line_slug(slug)
        if line_slug == "", do: nil, else: line_slug
    end
  end

  def model_line(_), do: nil

  defp normalize_line_slug(slug) do
    slug
    # Strip trailing 4-digit or 8-digit release dates (e.g. -1214, -0528, -2603, -20250514)
    |> String.replace(~r/[-_](?:\d{8}|\d{4})(?=$|[-_])/, "")
    # Strip parameter counts (e.g. -120b, -35b-a3b, -70b, -16k)
    |> String.replace(~r/[-_]a?\d+(?:\.\d+)?[bk](?=$|[-_])/i, "")
    # Strip version numbers: both v4.1 / -4.7 / -5.6 and inline digit after prefix like hy4.1 -> hy, r1 -> r
    |> String.replace(~r/[-_]v?\d+(?:\.\d+)*(?=$|[-_])/i, "")
    |> String.replace(~r/(?<=[a-z])\d+(?:\.\d+)*/i, "")
    |> String.replace(~r/[-_]+/, "-")
    |> String.trim("-")
  end

  @doc false
  def semantic_version(key) when is_binary(key) do
    slug =
      key
      |> String.trim()
      |> String.downcase()
      |> String.split("/")
      |> List.last()
      |> to_string()
      |> String.split(":")
      |> hd()

    # Extract trailing 4-digit MMDD/YYMM or 8-digit YYYYMMDD date code as tiebreaker only.
    {slug_no_date, date_code} =
      case Regex.run(~r/[-_](\d{8}|\d{4})$/, slug) do
        [full, digits] ->
          {String.replace_suffix(slug, full, ""), String.to_integer(digits)}

        _ ->
          {slug, 0}
      end

    # Remove parameter sizes (120b, 35b, a3b, 32k) and standalone 4-digit dates before parsing version.
    cleaned =
      slug_no_date
      |> String.replace(~r/(?:^|[-_.])a?\d+(?:\.\d+)?[bk](?=$|[-_.])/i, "")
      |> String.replace(~r/(?:^|[-_.])(?:\d{8}|\d{4})(?=$|[-_.])/, "")

    nums =
      ~r/(?:^|[-_.v]|(?<=[a-z]))(\d+(?:\.\d+)*)/i
      |> Regex.scan(cleaned)
      |> Enum.flat_map(fn [_, num] ->
        num
        |> String.split(".")
        |> Enum.map(&String.to_integer/1)
      end)
      # Reject large non-version numbers (e.g. years, build IDs)
      |> Enum.reject(&(&1 >= 100))

    {nums, date_code}
  end

  def semantic_version(_), do: {[], 0}

  @doc false
  def version_tuple(key) when is_binary(key) do
    {nums, _date} = semantic_version(key)
    nums
  end

  defp semantic_version_newer?({cand_nums, cand_date}, {curr_nums, curr_date})
       when cand_nums != [] and curr_nums != [] do
    max_len = max(length(cand_nums), length(curr_nums))
    pa = pad_version(cand_nums, max_len)
    pb = pad_version(curr_nums, max_len)

    cond do
      pa > pb -> true
      pa < pb -> false
      true -> cand_date > curr_date and curr_date > 0
    end
  end

  defp semantic_version_newer?(_, _), do: false

  defp pad_version(nums, len) when length(nums) >= len, do: Enum.take(nums, len)
  defp pad_version(nums, len), do: nums ++ List.duplicate(0, len - length(nums))

  defp workspace_role_usage(workspaces) do
    Enum.reduce(workspaces, %{}, fn workspace, acc ->
      Enum.reduce(@workspace_role_fields, acc, fn {_role, field, label}, inner ->
        raw = Map.get(workspace, field)

        case canonical_workspace_value(raw) do
          nil ->
            inner

          key ->
            role_label = "#{workspace.name}: #{label}"
            Map.update(inner, key, [role_label], fn list -> Enum.uniq(list ++ [role_label]) end)
        end
      end)
    end)
  end

  defp upgrade_roles(workspace, old_key, new_key) do
    # Explicit role writes allow Pi defaults. Thread inheritance intentionally skips them.
    updated =
      Enum.reduce(@workspace_role_fields, workspace, fn {role, field, _}, ws ->
        if canonical_workspace_value(Map.get(ws, field)) == old_key do
          model = if role == :planner, do: "pi:openrouter/" <> new_key, else: new_key

          case Workspaces.set_role_default(ws, role, %{model: model}) do
            {:ok, saved} -> saved
            {:error, reason} -> Repo.rollback(reason)
          end
        else
          ws
        end
      end)

    updated != workspace
  end

  defp canonical_workspace_value(nil), do: nil
  defp canonical_workspace_value(""), do: nil

  defp canonical_workspace_value(value) when is_binary(value) do
    case PlannerSelection.parse(value) do
      {:ok, %{harness: "pi", model: "openrouter/" <> id}} -> id
      {:ok, %{harness: "pi", model: id}} when is_binary(id) -> id
      {:ok, %{harness: harness}} when harness in ["claude", "codex", "agy"] -> value
      _ -> value |> String.replace_prefix("openrouter/", "") |> String.trim()
    end
  end
end
