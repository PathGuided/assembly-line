defmodule FactoryHarnessUi.ModelRecommendations do
  @moduledoc """
  Loads, caches, validates, and periodically refreshes curated model
  recommendations from `priv/model_recommendations.json`.

  The bundled `priv/model_recommendations.json` ships with the app as the
  offline baseline. During background catalog refreshes (and manual "Refresh
  catalog"), `ModelCatalog` pulls the latest manifest from GitHub raw `main`
  (configurable via `:model_recommendations_url` or `MODEL_RECOMMENDATIONS_URL`),
  validates its schema, and persists it atomically to
  `<state_dir>/model_recommendations.json`.

  At startup or reload, whichever valid manifest has the newer `updated_at`
  date (cached remote vs. bundled repo file) wins, so updating the local app
  never gets stuck behind an older cached copy.
  """

  require Logger

  alias FactoryHarnessUi.{Reasoning, RuntimeConfig}

  @default_remote_url "https://raw.githubusercontent.com/PathGuided/assembly-line/main/priv/model_recommendations.json"
  # Version 1 readers send every routing default to chat completions.
  @schema_version 2
  @cache_key {__MODULE__, :current}
  @bundled_cache_key {__MODULE__, :bundled}
  @default_timeout_ms 10_000

  @type manifest :: %{
          version: pos_integer(),
          updated_at: String.t(),
          source: :bundled | :remote_cache,
          standard_workhorses: [map()],
          role_defaults: %{
            conversation: String.t(),
            decision: String.t(),
            vision: String.t(),
            judgement: String.t(),
            utility: String.t()
          },
          recommended_decision_models: [String.t()],
          starter_preferred: [String.t()],
          upgrades: %{String.t() => String.t()},
          lineages: %{String.t() => [String.t()]},
          fallback_replacements: %{String.t() => %{optional(String.t()) => String.t()}}
        }

  @doc "Default remote manifest URL pulled periodically from GitHub raw main."
  @spec remote_url(keyword()) :: String.t() | nil
  def remote_url(opts \\ []) do
    cond do
      Keyword.has_key?(opts, :url) ->
        Keyword.get(opts, :url)

      env = System.get_env("MODEL_RECOMMENDATIONS_URL") ->
        trimmed = String.trim(env)
        if trimmed == "", do: nil, else: trimmed

      Application.get_env(:factory_harness_ui, :model_recommendations_url, :unset) != :unset ->
        Application.get_env(:factory_harness_ui, :model_recommendations_url)

      true ->
        @default_remote_url
    end
  end

  @doc "Path to the bundled `priv/model_recommendations.json` manifest."
  @spec bundled_path() :: String.t()
  def bundled_path do
    case :code.priv_dir(:factory_harness_ui) do
      dir when is_list(dir) ->
        Path.join(List.to_string(dir), "model_recommendations.json")

      _ ->
        Path.expand("../../priv/model_recommendations.json", __DIR__)
    end
  end

  @doc "Path to the cached remote manifest inside `state_dir`."
  @spec cache_path(String.t()) :: String.t()
  def cache_path(state_dir) when is_binary(state_dir) do
    Path.join(state_dir, "model_recommendations.json")
  end

  @doc """
  Returns the currently active validated recommendations manifest from fast
  in-memory cache, falling back to the bundled repo manifest.
  """
  @spec current() :: manifest()
  def current do
    case :persistent_term.get(@cache_key, nil) do
      %{} = manifest ->
        manifest

      nil ->
        bundled()
    end
  end

  @doc "Returns the bundled repo manifest (parsed and cached once)."
  @spec bundled() :: manifest()
  def bundled do
    case :persistent_term.get(@bundled_cache_key, nil) do
      %{} = manifest ->
        manifest

      nil ->
        manifest = load_bundled!()
        :persistent_term.put(@bundled_cache_key, manifest)
        manifest
    end
  end

  @doc """
  Loads the best manifest from `state_dir` (comparing cached remote vs bundled
  by `updated_at`) and installs it as `current/0`.
  """
  @spec load_from_state_dir(String.t()) :: manifest()
  def load_from_state_dir(state_dir) when is_binary(state_dir) do
    chosen = newest_local(state_dir)
    put_current(chosen)
    chosen
  end

  defp newest_local(state_dir) do
    base = bundled()

    case read_and_validate_file(cache_path(state_dir), :remote_cache) do
      {:ok, cached} ->
        if strictly_newer_date?(cached.updated_at, base.updated_at), do: cached, else: base

      {:error, _} ->
        base
    end
  end

  @doc "Installs a validated manifest as `current/0` (useful in tests and after sync)."
  @spec put_current(manifest()) :: :ok
  def put_current(%{} = manifest) do
    :persistent_term.put(@cache_key, manifest)
    :ok
  end

  @doc "Resets `current/0` back to the bundled manifest."
  @spec reset_to_bundled() :: :ok
  def reset_to_bundled do
    :persistent_term.put(@cache_key, bundled())
    :ok
  end

  @doc """
  Fetches the remote recommendations manifest (or uses an injected `:fetcher` /
  `:payload`), validates it, persists it atomically to `state_dir`, and updates
  `current/0` if it is at least as fresh as the bundled manifest.
  """
  @spec sync(String.t(), keyword()) :: {:ok, manifest()} | {:error, term()}
  def sync(state_dir, opts \\ []) when is_binary(state_dir) do
    raw_result =
      cond do
        Keyword.has_key?(opts, :payload) ->
          {:ok, Keyword.get(opts, :payload)}

        is_function(Keyword.get(opts, :fetcher), 0) ->
          Keyword.get(opts, :fetcher).()

        Application.get_env(:factory_harness_ui, :utility_offline, false) ->
          {:error, :offline}

        true ->
          case remote_url(opts) do
            url when is_binary(url) and url != "" ->
              fetch_json(url, Keyword.get(opts, :timeout_ms, @default_timeout_ms))

            _ ->
              {:error, :disabled}
          end
      end

    with {:ok, raw} <- normalize_raw_payload(raw_result),
         {:ok, manifest} <- validate(raw, :remote_cache) do
      base = newest_local(state_dir)

      if strictly_newer_date?(manifest.updated_at, base.updated_at) do
        persist!(state_dir, raw)
        put_current(manifest)
        {:ok, manifest}
      else
        # Keep the newer local manifest active without overwriting with stale remote copy.
        put_current(base)
        {:ok, base}
      end
    end
  end

  @doc """
  Parses and validates a decoded JSON map into the internal manifest shape.
  """
  @spec validate(term(), :bundled | :remote_cache) :: {:ok, manifest()} | {:error, term()}
  def validate(%{"version" => version} = raw, source)
      when version in [1, @schema_version] and source in [:bundled, :remote_cache] do
    with {:ok, updated_at} <- validate_date(raw["updated_at"]),
         {:ok, standard} <- validate_standard(raw["standard_workhorses"]),
         {:ok, defaults} <- validate_role_defaults(raw["role_defaults"]),
         {:ok, decision_models} <-
           validate_optional_string_list(raw["recommended_decision_models"]),
         {:ok, starter} <- validate_string_list(raw["starter_preferred"], :starter_preferred),
         {:ok, upgrades} <- validate_string_map(raw["upgrades"] || %{}, :upgrades),
         {:ok, lineages} <- validate_lineages(raw["lineages"] || %{}),
         {:ok, fallbacks} <- validate_fallbacks(raw["fallback_replacements"] || %{}) do
      {:ok,
       %{
         version: version,
         updated_at: updated_at,
         source: source,
         standard_workhorses: standard,
         role_defaults: defaults,
         recommended_decision_models: decision_models,
         starter_preferred: starter,
         upgrades: upgrades,
         lineages: lineages,
         fallback_replacements: fallbacks
       }}
    end
  end

  def validate(_, _), do: {:error, :invalid_manifest}

  @doc """
  Resolves a curated upgrade target for `model_key` using the manifest's
  explicit `upgrades` table and ordered `lineages` (newest first).

  When `available_keys` (a `MapSet` or list of keys present in the active
  provider catalog) is supplied, returns the first target that exists in
  `available_keys`. When `available_keys` is `nil`, returns the manifest's
  top target directly.

  Returns:
  - `{:upgrade, target_key}` when a strictly newer curated target exists
  - `:current` when `model_key` is already the newest member of its curated lineage
  - `:unknown` when `model_key` is not covered by the manifest
  """
  @spec curated_upgrade(String.t(), MapSet.t() | [String.t()] | nil, manifest() | nil) ::
          {:upgrade, String.t()} | :current | :unknown
  def curated_upgrade(model_key, available_keys \\ nil, manifest \\ nil)

  def curated_upgrade(model_key, available_keys, manifest) when is_binary(model_key) do
    m = manifest || current()
    avail_set = normalize_available_set(available_keys)

    case Map.get(m.upgrades, model_key) do
      target when is_binary(target) and target != model_key ->
        if available?(avail_set, target) do
          {:upgrade, target}
        else
          lineage_upgrade(model_key, avail_set, m)
        end

      _ ->
        lineage_upgrade(model_key, avail_set, m)
    end
  end

  def curated_upgrade(_, _, _), do: :unknown

  @doc "Returns the curated fallback replacement for `{provider, tier}` if configured."
  @spec fallback_replacement(atom() | String.t(), :premium | :workhorse, manifest() | nil) ::
          String.t() | nil
  def fallback_replacement(provider, tier, manifest \\ nil) do
    m = manifest || current()
    provider_str = to_string(provider)
    tier_str = to_string(tier)
    get_in(m.fallback_replacements, [provider_str, tier_str])
  end

  defp lineage_upgrade(model_key, avail_set, manifest) do
    matching_lineage =
      Enum.find_value(manifest.lineages, fn {_name, members} ->
        case Enum.find_index(members, &(&1 == model_key)) do
          nil -> nil
          idx -> {idx, members}
        end
      end)

    case matching_lineage do
      nil ->
        :unknown

      {0, _members} ->
        :current

      {idx, members} ->
        newer_candidates = Enum.take(members, idx)

        case Enum.find(newer_candidates, &available?(avail_set, &1)) do
          target when is_binary(target) -> {:upgrade, target}
          nil -> :current
        end
    end
  end

  defp normalize_available_set(nil), do: nil
  defp normalize_available_set(%MapSet{} = set), do: set
  defp normalize_available_set(list) when is_list(list), do: MapSet.new(list)

  defp available?(nil, _key), do: true
  defp available?(%MapSet{} = set, key), do: MapSet.member?(set, key)

  # --- File & HTTP helpers ---

  defp load_bundled! do
    path = bundled_path()

    case read_and_validate_file(path, :bundled) do
      {:ok, manifest} ->
        manifest

      {:error, reason} ->
        raise "Failed to load bundled model recommendations at #{path}: #{inspect(reason)}"
    end
  end

  defp read_and_validate_file(path, source) do
    with {:ok, raw_bin} <- File.read(path),
         {:ok, decoded} <- Jason.decode(raw_bin) do
      validate(decoded, source)
    end
  end

  defp persist!(state_dir, raw_map) when is_map(raw_map) do
    RuntimeConfig.atomic_write_private!(
      cache_path(state_dir),
      Jason.encode!(raw_map, pretty: true) <> "\n"
    )
  rescue
    e ->
      Logger.warning("ModelRecommendations could not persist cache: #{Exception.message(e)}")
      :ok
  end

  defp normalize_raw_payload({:ok, bin}) when is_binary(bin) do
    case Jason.decode(bin) do
      {:ok, map} when is_map(map) -> {:ok, map}
      _ -> {:error, :invalid_json}
    end
  end

  defp normalize_raw_payload({:ok, map}) when is_map(map), do: {:ok, map}
  defp normalize_raw_payload(%{} = map), do: {:ok, map}
  defp normalize_raw_payload({:error, reason}), do: {:error, reason}
  defp normalize_raw_payload(_), do: {:error, :invalid_payload}

  defp fetch_json(url, timeout_ms) do
    _ = Application.ensure_all_started(:inets)
    _ = Application.ensure_all_started(:ssl)

    headers = [{~c"accept", ~c"application/json"}]

    http_opts = [
      autoredirect: true,
      timeout: timeout_ms,
      connect_timeout: min(timeout_ms, 6_000),
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        customize_hostname_check: [
          match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
        ]
      ]
    ]

    case :httpc.request(:get, {String.to_charlist(url), headers}, http_opts, body_format: :binary) do
      {:ok, {{_, status, _}, _, body}} when status in 200..299 ->
        case Jason.decode(body) do
          {:ok, decoded} when is_map(decoded) -> {:ok, decoded}
          _ -> {:error, :invalid_json}
        end

      {:ok, {{_, status, _}, _, _}} ->
        {:error, {:http_error, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # --- Schema validation ---

  defp validate_date(val) when is_binary(val) do
    trimmed = String.trim(val)
    if Regex.match?(~r/^\d{4}-\d{2}-\d{2}/, trimmed), do: {:ok, trimmed}, else: {:error, :invalid_updated_at}
  end

  defp validate_date(_), do: {:error, :invalid_updated_at}

  defp strictly_newer_date?(candidate, baseline)
       when is_binary(candidate) and is_binary(baseline) do
    candidate > baseline
  end

  defp strictly_newer_date?(_, _), do: false

  defp validate_standard(list) when is_list(list) and list != [] do
    parsed =
      Enum.reduce_while(list, [], fn item, acc ->
        case parse_standard_entry(item) do
          {:ok, entry} -> {:cont, [entry | acc]}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)

    case parsed do
      {:error, reason} -> {:error, reason}
      entries -> {:ok, Enum.reverse(entries)}
    end
  end

  defp validate_standard(_), do: {:error, :invalid_standard_workhorses}

  defp parse_standard_entry(%{} = item) do
    id = non_blank(item["id"])
    name = non_blank(item["name"])
    short_label = non_blank(item["short_label"]) || name
    badge = non_blank(item["badge"]) || "AI"
    pi_selector = non_blank(item["pi_selector"]) || id
    route = parse_route(item["route"])
    tier = parse_tier(item["tier"])

    if id && name && route do
      caps = item["capabilities"] || %{}

      {:ok,
       %{
         id: id,
         name: name,
         short_label: short_label,
         badge: badge,
         tier: tier,
         family: non_blank(item["family"]),
         provider_pin: non_blank(item["provider_pin"]),
         pi_selector: pi_selector,
         route: route,
         reasoning_levels: Reasoning.normalize_levels(item["reasoning_levels"] || []),
         capabilities: %{
           vision: caps["vision"] == true,
           tools: caps["tools"] != false,
           structured_output: caps["structured_output"] != false
         }
       }}
    else
      {:error, :invalid_standard_entry}
    end
  end

  defp parse_standard_entry(_), do: {:error, :invalid_standard_entry}

  defp parse_route("openrouter"), do: :openrouter
  defp parse_route("opencode_go"), do: :opencode_go
  defp parse_route("subq"), do: :subq
  defp parse_route(_), do: nil

  defp parse_tier("premium"), do: :premium
  defp parse_tier(_), do: :workhorse

  defp validate_role_defaults(%{} = map) do
    keys = [:conversation, :decision, :vision, :judgement, :utility]

    result =
      Enum.reduce_while(keys, %{}, fn key, acc ->
        case non_blank(map[Atom.to_string(key)]) do
          val when is_binary(val) -> {:cont, Map.put(acc, key, val)}
          nil -> {:halt, {:error, {:missing_role_default, key}}}
        end
      end)

    case result do
      {:error, reason} -> {:error, reason}
      defaults -> {:ok, defaults}
    end
  end

  defp validate_role_defaults(_), do: {:error, :invalid_role_defaults}

  defp validate_optional_string_list(list) when is_list(list) do
    cleaned =
      list
      |> Enum.map(&non_blank/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    {:ok, cleaned}
  end

  defp validate_optional_string_list(nil), do: {:ok, []}
  defp validate_optional_string_list(_), do: {:error, :invalid_recommended_decision_models}

  defp validate_string_list(list, _field) when is_list(list) and list != [] do
    cleaned =
      list
      |> Enum.map(&non_blank/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    if cleaned == [], do: {:error, :empty_list}, else: {:ok, cleaned}
  end

  defp validate_string_list(_, field), do: {:error, {:invalid_field, field}}

  defp validate_string_map(%{} = map, _field) do
    cleaned =
      Enum.reduce(map, %{}, fn {k, v}, acc ->
        case {non_blank(k), non_blank(v)} do
          {ks, vs} when is_binary(ks) and is_binary(vs) -> Map.put(acc, ks, vs)
          _ -> acc
        end
      end)

    {:ok, cleaned}
  end

  defp validate_string_map(_, field), do: {:error, {:invalid_field, field}}

  defp validate_lineages(%{} = map) do
    cleaned =
      Enum.reduce(map, %{}, fn {k, v}, acc ->
        if is_binary(k) and is_list(v) do
          members = v |> Enum.map(&non_blank/1) |> Enum.reject(&is_nil/1) |> Enum.uniq()
          if members != [], do: Map.put(acc, k, members), else: acc
        else
          acc
        end
      end)

    {:ok, cleaned}
  end

  defp validate_lineages(_), do: {:error, :invalid_lineages}

  defp validate_fallbacks(%{} = map) do
    cleaned =
      Enum.reduce(map, %{}, fn {prov, tiers}, acc ->
        if is_binary(prov) and is_map(tiers) do
          inner =
            Enum.reduce(tiers, %{}, fn {tier, model}, tacc ->
              case {non_blank(tier), non_blank(model)} do
                {ts, ms} when is_binary(ts) and is_binary(ms) -> Map.put(tacc, ts, ms)
                _ -> tacc
              end
            end)

          Map.put(acc, prov, inner)
        else
          acc
        end
      end)

    {:ok, cleaned}
  end

  defp validate_fallbacks(_), do: {:error, :invalid_fallbacks}

  defp non_blank(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp non_blank(_), do: nil
end
