defmodule FactoryHarnessUi.Proactive.QuotaGuard do
  @moduledoc """
  Per-user subscription & credit quota guard for background proactive runs
  (`scheduled` and `event` triggers).

  Protects interactive coding/chat headroom by checking two fast, zero-I/O
  signals before any background proactive scout or semantic lint spends tokens:
  1. Daily background run cap per workspace in `proactive_runs`
  2. Live ETS-cached `FactoryHarnessUi.ProviderUsage.snapshot/0` headroom
     (pausing background runs when the target provider's health is `:low` or
     `percent_remaining <= min_percent_remaining`, default 15%).

  Manual user-clicked `"Scout now"` runs (`trigger: "manual"`) bypass this
  guard so interactive actions are never blocked unexpectedly.
  """

  import Ecto.Query, warn: false

  alias FactoryHarnessUi.{ProviderUsage, Repo}
  alias FactoryHarnessUi.Proactive.Run
  alias FactoryHarnessUi.Workspaces.Workspace

  @default_min_percent_remaining 15
  @default_max_daily_background_runs 20

  @spec check(Workspace.t() | integer(), String.t() | nil, keyword()) ::
          :ok | {:error, {:quota_guarded, String.t()}}
  def check(workspace_or_id, model_key, opts \\ []) do
    trigger = Keyword.get(opts, :trigger, "manual")
    enforce_manual? = Keyword.get(opts, :enforce_manual, false)

    if trigger == "manual" and not enforce_manual? do
      :ok
    else
      workspace_id =
        case workspace_or_id do
          %Workspace{id: id} -> id
          id when is_integer(id) -> id
        end

      with :ok <- check_daily_cap(workspace_id, opts),
           :ok <- check_provider_headroom(model_key, opts) do
        :ok
      end
    end
  end

  @doc "Maps a model key to its `ProviderUsage` provider ID (`:claude | :codex | :openrouter | :deepseek`)."
  @spec provider_for_model(String.t() | nil) :: atom()
  def provider_for_model(nil), do: :openrouter

  def provider_for_model(model_key) when is_binary(model_key) do
    lower = String.downcase(String.trim(model_key))

    cond do
      lower == "claude" or String.starts_with?(lower, "claude:") ->
        :claude

      lower == "codex" or String.starts_with?(lower, "codex:") ->
        :codex

      String.starts_with?(lower, "deepseek/") or String.starts_with?(lower, "deepseek:") ->
        :deepseek

      true ->
        :openrouter
    end
  end

  defp check_daily_cap(workspace_id, opts) do
    max_runs =
      Keyword.get(opts, :max_daily_background_runs) ||
        get_config(:max_daily_background_runs, @default_max_daily_background_runs)

    cutoff = DateTime.add(DateTime.utc_now(), -86_400, :second)

    used =
      Repo.one(
        from r in Run,
          where:
            r.workspace_id == ^workspace_id and r.trigger != "manual" and
              r.outcome not in ["no_change", "deferred", "budget_exhausted"] and
              r.inserted_at >= ^cutoff,
          select: count(r.id)
      ) || 0

    if used >= max_runs do
      {:error,
       {:quota_guarded,
        "Daily background proactive run cap reached (#{used}/#{max_runs} in last 24h)"}}
    else
      :ok
    end
  end

  defp check_provider_headroom(model_key, opts) do
    min_pct =
      Keyword.get(opts, :min_percent_remaining) ||
        get_config(:min_percent_remaining, @default_min_percent_remaining)

    snapshot = Keyword.get(opts, :usage_snapshot) || safe_usage_snapshot()
    provider_id = provider_for_model(model_key)
    providers = Map.get(snapshot || %{}, :providers, [])

    case Enum.find(providers, &(&1.id == provider_id)) do
      nil ->
        :ok

      entry ->
        cond do
          entry.health == :low ->
            {:error,
             {:quota_guarded,
              "#{entry.label} quota is low (#{entry.headline}); pausing background proactive run"}}

          is_integer(entry.percent_remaining) and entry.percent_remaining <= min_pct ->
            {:error,
             {:quota_guarded,
              "#{entry.label} remaining quota #{entry.percent_remaining}% <= #{min_pct}% background reserve"}}

          true ->
            :ok
        end
    end
  end

  defp safe_usage_snapshot do
    ProviderUsage.snapshot()
  rescue
    _ -> %{providers: []}
  catch
    _, _ -> %{providers: []}
  end

  defp get_config(key, default) do
    Application.get_env(:factory_harness_ui, :proactive_quota, [])
    |> Keyword.get(key, default)
  end
end
