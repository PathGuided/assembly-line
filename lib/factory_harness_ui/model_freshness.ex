defmodule FactoryHarnessUi.ModelFreshness do
  @moduledoc """
  Detects outdated or unavailable models across the user's Preferred list and
  workspace role defaults by comparing saved model keys against the live
  OpenRouter / OpenCode Go / local CLI catalog.
  """

  alias FactoryHarnessUi.{ModelCatalog, ModelPreferences, Models, PlannerSelection, Repo, Workspaces}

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
      by_provider = Enum.group_by(remote_models, & &1.provider)
      pref_set = MapSet.new(preferred_models || [])
      role_map = workspace_role_usage(workspaces || [])

      candidate_keys =
        (MapSet.to_list(pref_set) ++ Map.keys(role_map))
        |> Enum.uniq()
        |> Enum.reject(&ModelPreferences.cli_key?/1)

      candidate_keys
      |> Enum.map(fn key ->
        # An absent catalog says nothing about that provider's saved models.
        if models = by_provider[provider(key)] do
          inspect_key(
            key,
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

  defp provider("opencode-go/" <> _), do: :opencode_go
  defp provider(_), do: :openrouter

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

  defp inspect_key(key, remote_by_key, remote_models, in_preferred?, affected_roles) do
    cond do
      # Direct-only non-OpenRouter models (e.g. subq/*) aren't tracked in OpenRouter catalog.
      direct_non_gateway_key?(key) ->
        nil

      not Map.has_key?(remote_by_key, key) ->
        rec = suggest_replacement(key, remote_models)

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

        case newer_family_version(current, remote_models) do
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

  defp direct_non_gateway_key?(key) do
    String.starts_with?(key, "subq/") or String.starts_with?(key, "deepseek:") or
      key in ["deepseek-chat", "deepseek-reasoner"]
  end

  defp suggest_replacement(key, remote_models) do
    family = Models.family(key)
    tier = Models.tier(key)

    same_family =
      if is_binary(family) do
        remote_models
        |> Enum.filter(&(&1.family == family and &1.key != key))
        |> sort_newest_first()
        |> List.first()
      else
        nil
      end

    same_family ||
      remote_models
      |> Enum.filter(&(&1.tier == tier and &1.key != key))
      |> sort_newest_first()
      |> List.first()
  end

  defp newer_family_version(%{family: nil}, _remote_models), do: nil

  defp newer_family_version(current, remote_models) do
    current_ver = version_tuple(current.key)

    if current_ver == [] do
      nil
    else
      remote_models
      |> Enum.filter(fn candidate ->
        candidate.key != current.key and
          candidate.provider == current.provider and
          candidate.family == current.family and
          version_newer?(version_tuple(candidate.key), current_ver)
      end)
      |> sort_newest_first()
      |> List.first()
    end
  end

  defp sort_newest_first(models) do
    Enum.sort_by(models, fn m -> {version_tuple(m.key), m.key} end, :desc)
  end

  @doc false
  def version_tuple(key) when is_binary(key) do
    # Extract semantic version numbers from the model slug (after vendor/).
    slug = key |> String.split("/") |> List.last() |> to_string()

    ~r/(?:^|[-_.v])(\d+(?:\.\d+)*)/
    |> Regex.scan(slug)
    |> Enum.flat_map(fn [_, num] ->
      num
      |> String.split(".")
      |> Enum.map(&String.to_integer/1)
    end)
    |> Enum.reject(&(&1 >= 2020 and &1 <= 2035))
  end

  defp version_newer?(a, b) when is_list(a) and is_list(b) and a != [] and b != [] do
    max_len = max(length(a), length(b))
    pa = a ++ List.duplicate(0, max_len - length(a))
    pb = b ++ List.duplicate(0, max_len - length(b))
    pa > pb
  end

  defp version_newer?(_, _), do: false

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
