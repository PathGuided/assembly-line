defmodule FactoryHarnessUi.ModelCatalog do
  @moduledoc """
  Background cache of models available from each local planner harness.

  A supervised `GenServer` (started after PubSub, before the Endpoint)
  owns an ETS table that LiveViews read directly — reads never call this
  process or a CLI, so a hanging harness can never block a page load, a
  menu open, or a model change. Refreshes run outside the GenServer
  process, query harnesses concurrently with a per-harness timeout, and
  keep the last good list for a harness when a refresh fails. The last
  good state persists to `<state_dir>/model_catalog.json` (via
  `RuntimeConfig.atomic_write_private!/2`) and reloads at startup.

  List sources are injectable for tests: pass `sources:` (a map of
  harness => fun/0, fun/1, or a static result) to `start_link/1`, or set
  the `:model_catalog_sources` application env. Automatic refresh is off
  in the test environment (`config/test.exs`).
  """

  use GenServer

  require Logger

  alias FactoryHarnessUi.{
    Credentials,
    ModelRecommendations,
    Models,
    PlannerSelection,
    Reasoning,
    RuntimeConfig
  }

  @pubsub FactoryHarnessUi.PubSub
  @topic "model_catalog"
  @version 1
  @harnesses ["claude", "codex", "agy"]
  @remote_providers ["openrouter", "opencode_go"]
  @openrouter_models_url "https://openrouter.ai/api/v1/models"
  @openrouter_decision_models_url "https://openrouter.ai/api/v1/models?output_modalities=decisions"
  @opencode_go_models_url "https://opencode.ai/inference/go/v1/models"
  @default_timeout_ms 15_000
  @default_interval_ms 6 * 60 * 60 * 1000

  @claude_fallback_models [
    %{id: "fable", label: "Fable", default: false},
    %{id: "opus", label: "Opus", default: false},
    %{id: "sonnet", label: "Sonnet", default: false},
    %{id: "haiku", label: "Haiku", default: false}
  ]

  # --- Public reads (ETS only; never call the GenServer or a CLI) ---

  @doc "PubSub topic broadcast on when a refresh finishes."
  def topic, do: @topic

  def subscribe, do: Phoenix.PubSub.subscribe(@pubsub, @topic)

  @doc """
  Returns `%{harnesses: %{\"claude\" => entry, ...}, pi_installed: boolean}`.
  An entry has `:installed`, `:models` (`id`/`label`/`default`),
  `:default_model`, `:refreshed_at`, and `:last_error`. When the catalog
  is not running, first-launch defaults are returned.
  """
  def snapshot(arg \\ [])

  def snapshot([]), do: snapshot(__MODULE__)

  def snapshot(opts) when is_list(opts) do
    table =
      Keyword.get(opts, :table) || Keyword.get(opts, :server) || Keyword.get(opts, :name) ||
        __MODULE__

    snapshot_from_table(table)
  end

  def snapshot(%{table: table}), do: snapshot_from_table(table)
  def snapshot(table) when is_atom(table), do: snapshot_from_table(table)

  def snapshot(_other), do: default_snapshot()

  @doc "Alias for `snapshot/0`."
  def catalog, do: snapshot()

  @doc "Returns the catalog snapshot with harnesses keyed by name."
  def harnesses, do: snapshot().harnesses

  @doc "Returns one harness entry (defaults when unknown)."
  def entry(harness, opts \\ []) do
    snap = snapshot(opts)
    Map.get(snap.harnesses, to_string(harness)) || default_entry(to_string(harness))
  end

  def get_entry(harness, opts \\ []), do: entry(harness, opts)

  @doc "Models (`id`/`label`/`default`) offered by a harness from cache."
  def models_for(harness, opts \\ []), do: entry(harness, opts).models

  @doc "Whether the local `pi` CLI was found at the last check."
  def pi_installed?(opts \\ []), do: snapshot(opts).pi_installed

  @doc "Cached OpenRouter remote catalog models."
  def openrouter_models(snapshot_or_opts \\ [])

  def openrouter_models(%{remote: %{openrouter: list}}) when is_list(list), do: list
  def openrouter_models(%{"remote" => %{"openrouter" => list}}) when is_list(list), do: list

  def openrouter_models(opts) do
    get_in(snapshot(opts), [:remote, :openrouter]) || []
  end

  @doc "Cached OpenCode Go remote catalog models."
  def opencode_go_models(snapshot_or_opts \\ [])

  def opencode_go_models(%{remote: %{opencode_go: list}}) when is_list(list), do: list
  def opencode_go_models(%{"remote" => %{"opencode_go" => list}}) when is_list(list), do: list

  def opencode_go_models(opts) do
    get_in(snapshot(opts), [:remote, :opencode_go]) || []
  end

  @doc "Cached registered provider catalogs (beyond OpenRouter and OpenCode Go)."
  def registered_providers(snapshot_or_opts \\ [])

  def registered_providers(%{registered_providers: map}) when is_map(map), do: map
  def registered_providers(%{"registered_providers" => map}) when is_map(map), do: map

  def registered_providers(opts) do
    Map.get(snapshot(opts), :registered_providers) || %{}
  end

  @doc "All cached remote gateway and registered-provider models."
  def all_remote_models(snapshot_or_opts \\ [])

  def all_remote_models(nil), do: all_remote_models([])

  def all_remote_models(%{remote: remote} = snap) when is_map(remote) do
    base =
      (Map.get(remote, :openrouter) || Map.get(remote, "openrouter") || []) ++
        (Map.get(remote, :opencode_go) || Map.get(remote, "opencode_go") || [])

    extra =
      snap
      |> registered_providers()
      |> Map.values()
      |> Enum.flat_map(&(Map.get(&1, :models) || Map.get(&1, "models") || []))

    Enum.uniq_by(base ++ extra, & &1.key)
  end

  def all_remote_models(%{"remote" => remote} = snap) when is_map(remote) do
    base =
      (Map.get(remote, "openrouter") || Map.get(remote, :openrouter) || []) ++
        (Map.get(remote, "opencode_go") || Map.get(remote, :opencode_go) || [])

    extra =
      snap
      |> registered_providers()
      |> Map.values()
      |> Enum.flat_map(&(Map.get(&1, :models) || Map.get(&1, "models") || []))

    Enum.uniq_by(base ++ extra, & &1.key)
  end

  def all_remote_models(opts) do
    snap = snapshot(opts)
    all_remote_models(snap)
  end

  @doc "Finds a remote catalog descriptor by canonical key."
  def find_remote_model(key, snapshot_or_opts \\ [])

  def find_remote_model(key, snapshot_or_opts) when is_binary(key) do
    trimmed = key |> String.trim() |> String.replace_prefix("openrouter/", "")
    Enum.find(all_remote_models(snapshot_or_opts), &(&1.key == trimmed or &1.id == trimmed))
  end

  def find_remote_model(_, _), do: nil

  defp snapshot_from_table(table) do
    if table != nil and :ets.whereis(table) != :undefined do
      harnesses =
        Map.new(@harnesses, fn harness ->
          case :ets.lookup(table, harness) do
            [{^harness, entry}] -> {harness, entry}
            [] -> {harness, default_entry(harness)}
          end
        end)

      pi_installed =
        case :ets.lookup(table, :meta) do
          [{:meta, %{pi_installed: pi}}] -> pi == true
          _ -> false
        end

      remote =
        case :ets.lookup(table, :remote) do
          [{:remote, map}] when is_map(map) -> map
          _ -> default_remote()
        end

      registered =
        case :ets.lookup(table, :registered_providers) do
          [{:registered_providers, map}] when is_map(map) -> map
          _ -> %{}
        end

      %{
        harnesses: harnesses,
        pi_installed: pi_installed,
        remote: remote,
        registered_providers: registered
      }
    else
      default_snapshot()
    end
  rescue
    _ -> default_snapshot()
  end

  @doc "The first-launch catalog used until a refresh succeeds."
  def default_snapshot do
    %{
      harnesses: Map.new(@harnesses, &{&1, default_entry(&1)}),
      pi_installed: false,
      remote: default_remote(),
      registered_providers: %{}
    }
  end

  defp default_remote, do: %{openrouter: [], opencode_go: []}

  @doc "First-launch entry for a harness."
  def default_entry(harness) do
    models = if harness == "claude", do: @claude_fallback_models, else: []

    %{
      harness: harness,
      label: PlannerSelection.harness_name(harness),
      installed: true,
      models: models,
      default_model: nil,
      refreshed_at: nil,
      last_error: nil
    }
  end

  # --- Refresh triggers ---

  @doc """
  Starts a background refresh and returns `:ok` immediately. A request
  while a refresh is already running joins it (no second refresh runs).
  """
  def refresh_async(server \\ __MODULE__)

  def refresh_async(opts) when is_list(opts) do
    server = Keyword.get(opts, :server) || Keyword.get(opts, :name) || __MODULE__
    GenServer.cast(server, :refresh_async)
    :ok
  catch
    :exit, _ -> :ok
  end

  def refresh_async(server) when is_atom(server) or is_pid(server) do
    GenServer.cast(server, :refresh_async)
    :ok
  catch
    :exit, _ -> :ok
  end

  @doc "Alias for `refresh_async/0`."
  def rescan(server \\ __MODULE__), do: refresh_async(server)

  @doc "Alias for `refresh_async/0`."
  def trigger_refresh(server \\ __MODULE__), do: refresh_async(server)

  @doc """
  Runs a refresh and waits for it (joining an in-flight one). Returns
  `:ok` on completion. Intended for tests and maintenance; page code
  should use `refresh_async/0`.
  """
  def refresh(server \\ __MODULE__)

  def refresh(opts) when is_list(opts) do
    server = Keyword.get(opts, :server) || Keyword.get(opts, :name) || __MODULE__
    GenServer.call(server, :refresh, :infinity)
  catch
    :exit, _ -> {:error, :not_running}
  end

  def refresh(server) when is_atom(server) or is_pid(server) do
    GenServer.call(server, :refresh, :infinity)
  catch
    :exit, _ -> {:error, :not_running}
  end

  # --- GenServer ---

  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @impl true
  def init(opts) do
    config = app_config()
    merged = Keyword.merge(config, opts)

    name = Keyword.get(merged, :name, __MODULE__)
    table = Keyword.get(merged, :table) || default_table(name)

    if :ets.whereis(table) != :undefined, do: :ets.delete(table)
    :ets.new(table, [:named_table, :public, read_concurrency: true])

    state_dir =
      Keyword.get(merged, :state_dir) ||
        Application.get_env(:factory_harness_ui, :state_dir) ||
        RuntimeConfig.default_state_dir()

    state_dir =
      try do
        RuntimeConfig.ensure_state_dir!(state_dir)
      rescue
        _ -> state_dir
      end

    _ = ModelRecommendations.load_from_state_dir(state_dir)

    {loaded_harnesses, loaded_remote, loaded_registered} = load_persisted(state_dir)

    entries =
      Map.new(@harnesses, fn harness ->
        {harness, Map.merge(default_entry(harness), Map.get(loaded_harnesses, harness, %{}))}
      end)

    Enum.each(entries, fn {harness, entry} -> :ets.insert(table, {harness, entry}) end)
    :ets.insert(table, {:remote, Map.merge(default_remote(), loaded_remote)})
    :ets.insert(table, {:registered_providers, loaded_registered})

    pi_installed = compute_pi_installed(merged)
    :ets.insert(table, {:meta, %{pi_installed: pi_installed, refreshing: false}})

    state = %{
      table: table,
      state_dir: state_dir,
      sources: normalize_sources(Keyword.get(merged, :sources)),
      fetcher: Keyword.get(merged, :fetcher) || Keyword.get(merged, :model_fetcher),
      timeout_ms: timeout_opt(merged) || timeout_opt(config) || @default_timeout_ms,
      interval_ms: interval_opt(merged, config),
      auto_refresh: auto_refresh_opt(merged, config),
      start_opts: merged,
      refreshing: nil
    }

    schedule_refresh(state.interval_ms)
    {:ok, state, {:continue, :maybe_auto_refresh}}
  end

  @impl true
  def handle_continue(:maybe_auto_refresh, state) do
    if state.auto_refresh do
      {:noreply, start_refresh(state, [])}
    else
      {:noreply, state}
    end
  end

  @impl true
  def handle_cast(:refresh_async, state) do
    {:noreply, start_refresh(state, [])}
  end

  @impl true
  def handle_call(:refresh, from, state) do
    {:noreply, start_refresh(state, [from])}
  end

  @impl true
  def handle_info(:refresh_tick, state) do
    schedule_refresh(state.interval_ms)
    {:noreply, start_refresh(state, [])}
  end

  def handle_info({:model_catalog_refresh_done, ref, results}, state) do
    case state.refreshing do
      %{ref: ^ref, waiters: waiters} ->
        entries = apply_results(state, results)
        remote = apply_remote_results(state, results)
        registered = apply_registered_results(state, results)
        snap = snapshot_from_entries(state.table, entries, results.pi_installed, remote, registered)
        persist(state, entries, remote, registered)

        Phoenix.PubSub.broadcast(@pubsub, @topic, {:model_catalog_updated, snap})

        Enum.each(waiters, &GenServer.reply(&1, :ok))
        {:noreply, %{state | refreshing: nil}}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info(
        {:DOWN, ref, :process, _pid, _reason},
        %{refreshing: %{monitor: ref, waiters: waiters}} = state
      ) do
    :ets.insert(state.table, {:meta, %{pi_installed: current_pi(state.table), refreshing: false}})
    Enum.each(waiters, &GenServer.reply(&1, {:error, :refresh_failed}))
    {:noreply, %{state | refreshing: nil}}
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp current_pi(table) do
    case :ets.lookup(table, :meta) do
      [{:meta, %{pi_installed: pi}}] -> pi
      _ -> false
    end
  end

  defp default_table(name) when is_atom(name), do: name
  defp default_table(_name), do: __MODULE__

  defp schedule_refresh(interval) when is_integer(interval) and interval > 0 do
    Process.send_after(self(), :refresh_tick, interval)
  end

  defp schedule_refresh(_), do: nil

  defp start_refresh(%{refreshing: %{waiters: waiters} = refreshing} = state, new_waiters) do
    %{state | refreshing: %{refreshing | waiters: waiters ++ new_waiters}}
  end

  defp start_refresh(state, waiters) do
    parent = self()
    ref = make_ref()
    ctx = refresh_context(state)

    {pid, monitor} =
      spawn_monitor(fn ->
        results = query_all(ctx)
        send(parent, {:model_catalog_refresh_done, ref, results})
      end)

    :ets.insert(state.table, {:meta, %{pi_installed: current_pi(state.table), refreshing: true}})
    %{state | refreshing: %{pid: pid, ref: ref, monitor: monitor, waiters: waiters}}
  end

  defp refresh_context(state) do
    %{
      harness: nil,
      sources: Map.merge(env_sources(), state.sources),
      fetcher: state.fetcher || env_fetcher(),
      timeout_ms: state.timeout_ms,
      state_dir: state.state_dir,
      cd: Keyword.get(state.start_opts, :cd) || state.state_dir,
      start_opts: state.start_opts
    }
  end

  defp apply_results(state, results) do
    now = DateTime.utc_now()

    Map.new(@harnesses, fn harness ->
      previous =
        case :ets.lookup(state.table, harness) do
          [{^harness, entry}] -> entry
          [] -> default_entry(harness)
        end

      entry =
        case Map.get(results.results, harness) do
          {:ok, data} when is_map(data) ->
            models = data.models || []

            if models == [] do
              %{previous | installed: true, last_error: "empty model list"}
            else
              default_model =
                data.default_model ||
                  case Enum.find(models, & &1.default) do
                    %{id: id, label: label} -> %{id: id, label: label}
                    _ -> nil
                  end

              %{
                previous
                | installed: true,
                  models: models,
                  default_model: default_model,
                  refreshed_at: now,
                  last_error: nil
              }
            end

          {:error, reason, installed} ->
            %{previous | installed: installed, last_error: sanitize_reason(reason)}

          {:error, reason} ->
            %{previous | last_error: sanitize_reason(reason)}

          _ ->
            previous
        end

      :ets.insert(state.table, {harness, entry})
      {harness, entry}
    end)
    |> tap(fn _ ->
      :ets.insert(state.table, {:meta, %{pi_installed: results.pi_installed, refreshing: false}})
    end)
  end

  defp apply_remote_results(state, results) do
    previous =
      case :ets.lookup(state.table, :remote) do
        [{:remote, map}] when is_map(map) -> Map.merge(default_remote(), map)
        _ -> default_remote()
      end

    remote_results = Map.get(results, :remote, %{})

    updated =
      Enum.reduce(@remote_providers, previous, fn provider, acc ->
        atom_key = String.to_atom(provider)

        case Map.get(remote_results, provider) do
          {:openrouter_feeds, chat, decisions} ->
            Map.put(acc, :openrouter, merge_openrouter_feeds(previous.openrouter, chat, decisions))

          {:ok, models} when is_list(models) and models != [] ->
            Map.put(acc, atom_key, models)

          _ ->
            acc
        end
      end)

    :ets.insert(state.table, {:remote, updated})
    updated
  end

  defp apply_registered_results(state, results) do
    previous =
      case :ets.lookup(state.table, :registered_providers) do
        [{:registered_providers, map}] when is_map(map) -> map
        _ -> %{}
      end

    case Map.get(results, :registered_providers) do
      %{} = incoming ->
        merged =
          Enum.reduce(incoming, %{}, fn {prov_id, entry}, acc ->
            {refresh_empty?, entry} = Map.pop!(entry, :refresh_empty?)
            prior = previous[prov_id]

            models =
              if refresh_empty? && prior && prior.base_url == entry.base_url && entry.connected do
                merge_registered_models(prior.models, entry.models)
              else
                entry.models
              end

            Map.put(acc, prov_id, %{entry | models: models})
          end)

        :ets.insert(state.table, {:registered_providers, merged})
        merged

      _ ->
        previous
    end
  end

  defp snapshot_from_entries(table, entries, pi_installed, remote, registered) do
    _ = table

    %{
      harnesses: entries,
      pi_installed: pi_installed,
      remote: remote,
      registered_providers: registered
    }
  end

  # --- Refresh querying (runs in the worker process, not the GenServer) ---

  defp query_all(ctx) do
    results =
      Task.async_stream(
        @harnesses,
        fn harness -> {harness, query_harness(harness, %{ctx | harness: harness})} end,
        # Grace period beyond the per-harness deadline so the fetch's own
        # timeout path (which kills its CLI port) runs before the stream
        # kills the worker task.
        timeout: ctx.timeout_ms + 1_000,
        max_concurrency: length(@harnesses),
        on_timeout: :kill_task
      )
      |> Enum.to_list()
      |> Map.new(fn
        {:ok, {harness, result}} -> {harness, result}
        {:exit, _} -> {nil, nil}
        other -> {nil, other}
      end)
      |> Map.delete(nil)

    results =
      Map.new(@harnesses, fn harness ->
        {harness, Map.get(results, harness, {:error, :timeout})}
      end)

    _ = maybe_sync_recommendations(ctx)
    remote = query_remote_providers(ctx)
    registered_providers = query_registered_providers(ctx)

    %{
      results: results,
      remote: remote,
      registered_providers: registered_providers,
      pi_installed: compute_pi_installed(ctx.start_opts)
    }
  end

  defp maybe_sync_recommendations(ctx) do
    case Map.get(ctx.sources, "recommendations") do
      nil ->
        ModelRecommendations.sync(ctx.state_dir, timeout_ms: min(ctx.timeout_ms, 8_000))

      source ->
        ModelRecommendations.sync(ctx.state_dir,
          fetcher: fn -> call_source(source, %{ctx | harness: "recommendations"}) end
        )
    end
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  defp query_registered_providers(ctx) do
    injected = Map.get(ctx.sources, "registered_providers")
    offline? = Application.get_env(:factory_harness_ui, :utility_offline, false)

    cred_opts =
      Keyword.merge(
        Application.get_env(:factory_harness_ui, :credentials_opts, []),
        Keyword.get(ctx.start_opts, :credentials_opts, [])
      )

    providers =
      cond do
        injected != nil ->
          case call_source(injected, %{ctx | harness: "registered_providers"}) do
            {:ok, list} when is_list(list) -> list
            list when is_list(list) -> list
            _ -> :unavailable
          end

        offline? and cred_opts == [] ->
          :unavailable

        true ->
          Credentials.discover_registered_providers(cred_opts)
      end

    if is_list(providers) do
      fetch_registered_entries(providers, ctx, cred_opts, offline?)
    else
      :unavailable
    end
  rescue
    _ -> :unavailable
  catch
    _, _ -> :unavailable
  end

  defp fetch_registered_entries(providers, ctx, cred_opts, offline?) do
    active =
      providers
      |> Enum.reject(&(&1.id in ["openrouter", "opencode_go"]))
      |> Enum.filter(&(&1.connected or &1.static_models != []))

    active
    |> Task.async_stream(
      &fetch_registered_provider_entry(&1, ctx, cred_opts, offline?),
      timeout: min(ctx.timeout_ms, 10_000) + 1_000,
      max_concurrency: 6,
      on_timeout: :kill_task
    )
    |> Stream.zip(active)
    |> Map.new(fn
      {{:ok, entry}, prov} -> {prov.id, entry}
      {{:exit, _}, prov} -> {prov.id, registered_entry(prov, [])}
    end)
  end

  defp fetch_registered_provider_entry(prov, ctx, cred_opts, offline?) do
    source = Map.get(ctx.sources, prov.id)

    live_models =
      cond do
        source != nil ->
          case source
               |> call_source(%{ctx | harness: prov.id})
               |> normalize_registered_result(prov.id, prov.name) do
            {:ok, list} -> list
            _ -> []
          end

        offline? or not prov.has_api_key? ->
          []

        true ->
          fetch_live_registered_models(prov, cred_opts, min(ctx.timeout_ms, 8_000))
      end

    registered_entry(prov, live_models)
  end

  defp registered_entry(prov, live_models) do
    static_models = normalize_registered_models(prov.static_models, prov.id, prov.name)

    %{
      id: prov.id,
      name: prov.name,
      connected: prov.connected,
      has_api_key?: prov.has_api_key?,
      base_url: prov.base_url,
      api: prov.api,
      headers: Map.get(prov, :headers, []),
      refresh_empty?: live_models == [],
      models: merge_registered_models(live_models, static_models)
    }
  end

  defp fetch_live_registered_models(prov, cred_opts, timeout_ms) do
    lookup_id =
      if prov.id in ["openrouter", "opencode_go", "deepseek", "subq"],
        do: String.to_existing_atom(prov.id),
        else: prov.id

    with {:ok, key, _source} <- Credentials.get_key(lookup_id, cred_opts),
         {url, extra_headers} when is_binary(url) <- live_models_request(prov, key),
         {:ok, decoded} <- fetch_remote_json_with_headers(url, extra_headers, timeout_ms),
         {:ok, models} <- normalize_registered_result({:ok, decoded}, prov.id, prov.name) do
      models
    else
      _ -> []
    end
  end

  defp live_models_request(%{id: "anthropic", models_url: url}, key) when is_binary(url) do
    {url, [{"x-api-key", key}, {"anthropic-version", "2023-06-01"}]}
  end

  defp live_models_request(%{id: "google", models_url: url}, key) when is_binary(url) do
    {url <> "?key=" <> URI.encode_www_form(key), []}
  end

  defp live_models_request(%{models_url: url, headers: headers}, key) when is_binary(url) do
    {url, [{"authorization", "Bearer #{key}"} | List.wrap(headers)]}
  end

  defp live_models_request(%{api: api, base_url: base_url, headers: headers}, key)
       when api in ["openai-completions", nil] and is_binary(base_url) do
    if String.starts_with?(base_url, "https://") do
      url = String.trim_trailing(base_url, "/") <> "/models"
      {url, [{"authorization", "Bearer #{key}"} | List.wrap(headers)]}
    else
      nil
    end
  end

  defp live_models_request(_, _), do: nil

  defp merge_registered_models(live_models, static_models) do
    static_by_key = Map.new(static_models, &{&1.key, &1})

    enriched_live =
      Enum.map(live_models, fn live ->
        case Map.get(static_by_key, live.key) do
          nil ->
            live

          static ->
            %{
              live
              | display_name:
                  if(live.display_name == live.id, do: static.display_name, else: live.display_name),
                context_length: live.context_length || static.context_length,
                pricing_per_1m:
                  if(live.pricing_per_1m.prompt_usd != nil,
                    do: live.pricing_per_1m,
                    else: static.pricing_per_1m
                  ),
                capabilities: %{
                  vision: live.capabilities.vision or static.capabilities.vision,
                  tools: live.capabilities.tools or static.capabilities.tools,
                  structured_output:
                    live.capabilities.structured_output or static.capabilities.structured_output
                },
                reasoning_levels:
                  if(live.reasoning_levels != [],
                    do: live.reasoning_levels,
                    else: static.reasoning_levels
                  )
            }
        end
      end)

    Enum.uniq_by(static_models ++ enriched_live, & &1.key)
  end

  defp normalize_registered_result({:ok, %{"data" => list}}, prov_id, prov_name) when is_list(list),
    do: {:ok, normalize_registered_models(list, prov_id, prov_name)}

  defp normalize_registered_result({:ok, %{"models" => list}}, prov_id, prov_name) when is_list(list),
    do: {:ok, normalize_registered_models(list, prov_id, prov_name)}

  defp normalize_registered_result({:ok, list}, prov_id, prov_name) when is_list(list),
    do: {:ok, normalize_registered_models(list, prov_id, prov_name)}

  defp normalize_registered_result(list, prov_id, prov_name) when is_list(list),
    do: {:ok, normalize_registered_models(list, prov_id, prov_name)}

  defp normalize_registered_result({:error, reason}, _, _), do: {:error, reason}
  defp normalize_registered_result(_, _, _), do: {:error, :unparseable}

  defp normalize_registered_models(list, prov_id, prov_name) when is_list(list) do
    list
    |> Enum.map(&normalize_registered_model(&1, prov_id, prov_name))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.key)
  end

  defp normalize_registered_models(_, _, _), do: []

  defp normalize_registered_model(entry, prov_id, prov_name) when is_map(entry) do
    raw_id =
      field(entry, ["id", "model", "slug", "name"])
      |> case do
        "models/" <> rest -> rest
        other -> other
      end

    if not is_binary(raw_id) or String.trim(raw_id) == "" do
      nil
    else
      id = String.trim(raw_id)
      key = canonical_registered_key(prov_id, id)

      if valid_model_id?(id) and valid_model_id?(key) do
        name = field(entry, ["name", "display_name", "displayName", "label"]) || Models.display_name(id)

        context_length =
          parse_positive_int(
            field(entry, ["context_length", "contextLength", "contextWindow", "inputTokenLimit"])
          )

        pricing = parse_registered_pricing(entry)
        capabilities = parse_registered_capabilities(entry, id)
        reasoning_levels = parse_registered_reasoning(entry, id)
        tier = infer_remote_tier(id, pricing, field(entry, ["tier"]))

        %{
          key: key,
          id: id,
          provider: prov_id,
          provider_name: prov_name,
          display_name: to_string(name) |> String.trim() |> String.slice(0, 120),
          family: Models.family(id),
          tier: tier,
          context_length: context_length,
          pricing_per_1m: pricing,
          capabilities: capabilities,
          reasoning_levels: reasoning_levels
        }
      else
        nil
      end
    end
  end

  defp normalize_registered_model(_, _, _), do: nil

  defp canonical_registered_key("subq", id) do
    "subq/" <> String.replace_prefix(id, "subq/", "")
  end

  defp canonical_registered_key(prov_id, id) do
    prefix = prov_id <> ":"
    if String.starts_with?(id, prefix), do: id, else: prefix <> id
  end

  defp parse_registered_pricing(entry) do
    cond do
      is_map(field(entry, ["pricing"])) ->
        parse_pricing(field(entry, ["pricing"]))

      is_map(field(entry, ["cost"])) ->
        cost = field(entry, ["cost"])
        # Pi models.json stores cost.input / cost.output already in USD per 1M tokens.
        %{
          prompt_usd: parse_usd_per_1m(field(cost, ["input", "prompt"])),
          completion_usd: parse_usd_per_1m(field(cost, ["output", "completion"]))
        }

      true ->
        %{prompt_usd: nil, completion_usd: nil}
    end
  end

  defp parse_usd_per_1m(v) when is_number(v) and v >= 0, do: Float.round(v * 1.0, 4)

  defp parse_usd_per_1m(v) when is_binary(v) do
    case Float.parse(String.trim(v)) do
      {f, _} when f >= 0 -> Float.round(f * 1.0, 4)
      _ -> nil
    end
  end

  defp parse_usd_per_1m(_), do: nil

  defp parse_registered_capabilities(entry, id) do
    inputs = field(entry, ["input"])

    if is_list(inputs) and inputs != [] do
      %{
        vision: Enum.any?(inputs, &(to_string(&1) == "image")),
        tools: true,
        structured_output: true
      }
    else
      parse_remote_capabilities(entry, id)
    end
  end

  defp parse_registered_reasoning(entry, id) do
    explicit = parse_remote_reasoning(entry, id)

    cond do
      explicit != [] -> explicit
      field(entry, ["reasoning"]) == true -> ["low", "medium", "high"]
      true -> []
    end
  end

  defp query_remote_providers(ctx) do
    @remote_providers
    |> Task.async_stream(
      fn provider -> {provider, query_remote_provider(provider, ctx)} end,
      timeout: ctx.timeout_ms + 1_000,
      max_concurrency: length(@remote_providers),
      on_timeout: :kill_task
    )
    |> Enum.reduce(%{}, fn
      {:ok, {provider, res}}, acc -> Map.put(acc, provider, res)
      _, acc -> acc
    end)
  end

  defp query_remote_provider(provider, ctx) do
    source = Map.get(ctx.sources, provider)

    cond do
      source != nil ->
        source
        |> call_source(%{ctx | harness: provider})
        |> normalize_remote_result(provider)

      Application.get_env(:factory_harness_ui, :utility_offline, false) ->
        {:error, :offline}

      provider == "openrouter" ->
        fetch_openrouter_catalog(ctx.timeout_ms)

      provider == "opencode_go" ->
        case FactoryHarnessUi.Credentials.get_key(:opencode_go) do
          {:ok, key, _} ->
            fetch_remote_json(@opencode_go_models_url, key, ctx.timeout_ms)
            |> normalize_remote_result("opencode_go")

          :error ->
            {:error, :no_key}
        end

      true ->
        {:error, :unsupported}
    end
  rescue
    e -> {:error, sanitize_reason(Exception.message(e))}
  catch
    _, _ -> {:error, :remote_failed}
  end

  defp fetch_openrouter_catalog(timeout_ms) do
    urls = [@openrouter_models_url, @openrouter_decision_models_url]

    results =
      Task.async_stream(
        urls,
        fn url ->
          fetch_remote_json(url, nil, timeout_ms)
          |> normalize_remote_result("openrouter")
        end,
        timeout: timeout_ms + 1_000,
        max_concurrency: 2,
        on_timeout: :kill_task
      )
      |> Enum.map(fn
        {:ok, res} -> res
        _ -> {:error, :timeout}
      end)

    [chat, decisions] = results
    {:openrouter_feeds, chat, decisions}
  end

  @doc false
  def merge_openrouter_feeds(previous, chat, decisions) do
    {old_decisions, old_chat} = Enum.split_with(previous, & &1.capabilities[:decisions])
    chat_models = refreshed_feed(chat, old_chat)
    decision_models = refreshed_feed(decisions, old_decisions)

    Enum.uniq_by(chat_models ++ decision_models, & &1.key)
  end

  defp refreshed_feed({:ok, [_ | _] = models}, _previous), do: models
  defp refreshed_feed(_, previous), do: previous

  defp fetch_remote_json(url, bearer_token, timeout_ms) do
    extra_headers =
      if is_binary(bearer_token) and bearer_token != "",
        do: [{"authorization", "Bearer #{bearer_token}"}],
        else: []

    fetch_remote_json_with_headers(url, extra_headers, timeout_ms)
  end

  defp fetch_remote_json_with_headers(url, extra_headers, timeout_ms) do
    _ = Application.ensure_all_started(:inets)
    _ = Application.ensure_all_started(:ssl)

    headers = [{"accept", "application/json"} | extra_headers]

    charlist_headers = Enum.map(headers, fn {k, v} -> {String.to_charlist(k), String.to_charlist(v)} end)

    http_opts = [
      autoredirect: true,
      timeout: timeout_ms,
      connect_timeout: min(timeout_ms, 8_000),
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        customize_hostname_check: [
          match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
        ]
      ]
    ]

    case :httpc.request(:get, {String.to_charlist(url), charlist_headers}, http_opts, body_format: :binary) do
      {:ok, {{_, status, _}, _, body}} when status in 200..299 ->
        case Jason.decode(body) do
          {:ok, decoded} -> {:ok, decoded}
          _ -> {:error, :invalid_json}
        end

      {:ok, {{_, status, _}, _, _}} ->
        {:error, {:http_error, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp normalize_remote_result({:ok, %{"data" => list}}, provider) when is_list(list),
    do: {:ok, normalize_remote_models(list, provider)}

  defp normalize_remote_result({:ok, %{"models" => list}}, provider) when is_list(list),
    do: {:ok, normalize_remote_models(list, provider)}

  defp normalize_remote_result({:ok, list}, provider) when is_list(list),
    do: {:ok, normalize_remote_models(list, provider)}

  defp normalize_remote_result(list, provider) when is_list(list),
    do: {:ok, normalize_remote_models(list, provider)}

  defp normalize_remote_result({:error, reason}, _provider), do: {:error, reason}
  defp normalize_remote_result(_, _provider), do: {:error, :unparseable}

  defp normalize_remote_models(list, provider) do
    provider_atom = String.to_atom(provider)

    list
    |> Enum.map(&normalize_remote_model(&1, provider_atom))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.key)
  end

  defp normalize_remote_model(entry, provider_atom) when is_map(entry) do
    raw_id = field(entry, ["id", "model", "slug"])

    if not is_binary(raw_id) or String.trim(raw_id) == "" do
      nil
    else
      id = String.trim(raw_id)
      key = if provider_atom == :opencode_go and not String.starts_with?(id, "opencode-go/"), do: "opencode-go/" <> id, else: id
      name = field(entry, ["name", "display_name", "label"]) || Models.display_name(id)
      context_length = parse_positive_int(field(entry, ["context_length", "contextLength"]))
      pricing = parse_pricing(field(entry, ["pricing"]))
      capabilities = parse_remote_capabilities(entry, id)
      reasoning_levels = parse_remote_reasoning(entry, id)
      tier = infer_remote_tier(id, pricing, field(entry, ["tier"]))

      %{
        key: key,
        id: id,
        provider: provider_atom,
        display_name: to_string(name) |> String.trim() |> String.slice(0, 120),
        family: Models.family(id),
        tier: tier,
        context_length: context_length,
        pricing_per_1m: pricing,
        capabilities: capabilities,
        reasoning_levels: reasoning_levels
      }
    end
  end

  defp normalize_remote_model(_, _), do: nil

  defp parse_positive_int(n) when is_integer(n) and n > 0, do: n

  defp parse_positive_int(s) when is_binary(s) do
    case Integer.parse(s) do
      {n, ""} when n > 0 -> n
      _ -> nil
    end
  end

  defp parse_positive_int(_), do: nil

  defp parse_pricing(%{} = map) do
    prompt = parse_price_per_token(field(map, ["prompt", "input"]))
    completion = parse_price_per_token(field(map, ["completion", "output"]))
    %{prompt_usd: prompt, completion_usd: completion}
  end

  defp parse_pricing(_), do: %{prompt_usd: nil, completion_usd: nil}

  defp parse_price_per_token(v) when is_number(v) and v >= 0, do: Float.round(v * 1_000_000.0, 4)

  defp parse_price_per_token(v) when is_binary(v) do
    case Float.parse(String.trim(v)) do
      {f, _} when f >= 0 -> Float.round(f * 1_000_000.0, 4)
      _ -> nil
    end
  end

  defp parse_price_per_token(_), do: nil

  defp parse_remote_capabilities(entry, id) do
    arch = field(entry, ["architecture"]) || %{}
    input_mods = field(arch, ["input_modalities", "inputModalities"]) || []
    output_mods = field(arch, ["output_modalities", "outputModalities"]) || []
    modality_str = to_string(field(arch, ["modality"]) || "")
    supported_params = field(entry, ["supported_parameters", "supportedParameters"]) || []
    explicit_caps = field(entry, ["capabilities"]) || %{}

    decisions? =
      cond do
        is_boolean(field(explicit_caps, ["decisions"])) ->
          field(explicit_caps, ["decisions"])

        is_list(output_mods) and output_mods != [] ->
          Enum.any?(output_mods, &(to_string(&1) == "decisions"))

        modality_str != "" ->
          String.ends_with?(String.downcase(modality_str), "->decisions")

        true ->
          Models.decision_model_slug?(id)
      end

    vision? =
      cond do
        is_boolean(field(explicit_caps, ["vision"])) -> field(explicit_caps, ["vision"])
        is_list(input_mods) and input_mods != [] -> Enum.any?(input_mods, &(to_string(&1) == "image"))
        modality_str != "" -> String.contains?(String.downcase(modality_str), "image")
        true -> Models.supports_vision?(id, %{remote: %{openrouter: [], opencode_go: []}})
      end

    tools? =
      cond do
        decisions? -> false
        is_boolean(field(explicit_caps, ["tools"])) -> field(explicit_caps, ["tools"])
        is_list(supported_params) and supported_params != [] -> Enum.any?(supported_params, &(to_string(&1) in ["tools", "tool_choice"]))
        true -> true
      end

    structured? =
      cond do
        decisions? -> false
        is_boolean(field(explicit_caps, ["structured_output"])) -> field(explicit_caps, ["structured_output"])
        is_list(supported_params) and supported_params != [] -> Enum.any?(supported_params, &(to_string(&1) in ["response_format", "structured_outputs"]))
        true -> true
      end

    %{vision: vision?, tools: tools?, structured_output: structured?, decisions: decisions?}
  end

  defp parse_remote_reasoning(entry, id) do
    explicit = Reasoning.normalize_levels(field(entry, ["reasoning_levels", "reasoningLevels"]))
    supported_params = field(entry, ["supported_parameters", "supportedParameters"]) || []

    cond do
      explicit != [] ->
        explicit

      std = Models.find(id) ->
        std.reasoning_levels

      is_list(supported_params) and Enum.any?(supported_params, &(to_string(&1) in ["reasoning", "include_reasoning"])) ->
        ["none", "low", "medium", "high"]

      true ->
        []
    end
  end

  defp infer_remote_tier(_id, _pricing, "premium"), do: :premium
  defp infer_remote_tier(_id, _pricing, :premium), do: :premium
  defp infer_remote_tier(_id, _pricing, "workhorse"), do: :workhorse
  defp infer_remote_tier(_id, _pricing, :workhorse), do: :workhorse

  defp infer_remote_tier(id, %{prompt_usd: prompt, completion_usd: comp}, _) do
    cond do
      Models.find(id) != nil -> :workhorse
      is_number(prompt) and prompt >= 2.0 -> :premium
      is_number(comp) and comp >= 8.0 -> :premium
      is_number(prompt) and prompt < 2.0 -> :workhorse
      true -> Models.tier(id, %{remote: %{openrouter: [], opencode_go: []}})
    end
  end

  defp query_harness(harness, ctx) do
    source = Map.get(ctx.sources, harness)

    cond do
      source != nil ->
        source
        |> call_source(ctx)
        |> normalize_source_result(harness)

      ctx.fetcher != nil ->
        ctx.fetcher
        |> call_source(%{ctx | fetcher_call: :harness})
        |> normalize_source_result(harness)

      true ->
        real_query(harness, ctx)
    end
  rescue
    e -> {:error, sanitize_reason(Exception.message(e))}
  catch
    kind, value -> {:error, sanitize_reason("#{kind} #{inspect(value)}")}
  end

  defp call_source(source, _ctx) when is_function(source, 0), do: source.()

  defp call_source(source, ctx) when is_function(source, 1) do
    if Map.get(ctx, :fetcher_call) == :harness do
      source.(ctx.harness)
    else
      source.(ctx)
    end
  end

  defp call_source(source, _ctx) when is_function(source), do: {:error, :unparseable}

  # Static (non-function) injection: the term itself is the result.
  defp call_source(static, _ctx), do: static

  defp normalize_source_result({:ok, {:ok, inner}}, harness),
    do: normalize_source_result({:ok, inner}, harness)

  defp normalize_source_result({:ok, output}, harness) when is_binary(output) do
    case parse_for_harness(harness, output) do
      {:ok, data} -> {:ok, data}
      {:error, reason} -> {:error, reason}
    end
  end

  defp normalize_source_result({:ok, %{models: models} = map}, _harness) do
    default_model =
      normalize_default_model(
        Map.get(map, :default_model) || Map.get(map, "default_model") ||
          Map.get(map, :default) || Map.get(map, "default")
      )

    {:ok, %{models: normalize_models(models), default_model: default_model}}
  end

  defp normalize_source_result({:ok, %{"models" => models} = map}, _harness) do
    {:ok,
     %{
       models: normalize_models(models),
       default_model:
         normalize_default_model(Map.get(map, "default_model") || Map.get(map, :default_model))
     }}
  end

  defp normalize_source_result({:ok, %{"data" => data}}, _harness) when is_list(data) do
    {:ok, models_data(normalize_models(data))}
  end

  defp normalize_source_result({:ok, models}, _harness) when is_list(models) do
    {:ok, models_data(normalize_models(models))}
  end

  defp normalize_source_result({:ok, _other}, _harness), do: {:error, :unparseable}
  defp normalize_source_result(:not_installed, _harness), do: {:error, :not_installed, false}

  defp normalize_source_result({:error, :not_installed}, _harness),
    do: {:error, :not_installed, false}

  defp normalize_source_result({:error, reason}, _harness), do: {:error, reason}

  defp normalize_source_result(models, _harness) when is_list(models),
    do: {:ok, models_data(normalize_models(models))}

  defp normalize_source_result(_other, _harness), do: {:error, :unparseable}

  defp models_data(models) do
    default_model =
      case Enum.find(models, & &1.default) do
        %{id: id, label: label} -> %{id: id, label: label}
        _ -> nil
      end

    %{models: models, default_model: default_model}
  end

  defp normalize_default_model(%{} = map) do
    id = field(map, ["id", "value", "model"])
    label = field(map, ["label", "displayName", "display_name", "name"]) || id

    if is_binary(id) and id != "" and valid_model_id?(id) do
      %{id: id, label: to_string(label)}
    else
      nil
    end
  end

  defp normalize_default_model(_other), do: nil

  defp normalize_models(models) when is_list(models) do
    models
    |> Enum.map(&normalize_model/1)
    |> Enum.reject(&is_nil/1)
    |> dedupe_models()
  end

  defp normalize_models(_other), do: []

  defp normalize_model(entry) when is_map(entry) do
    id = field(entry, ["id", "value", "model", "name"])
    label = field(entry, ["label", "displayName", "display_name", "name", "title"]) || id

    cond do
      not is_binary(id) or id == "" ->
        nil

      not valid_model_id?(id) ->
        nil

      true ->
        %{
          id: id,
          label: label |> to_string() |> String.trim() |> fallback_label(id),
          default: truthy?(field(entry, ["default", "isDefault", "is_default", "default?"])),
          reasoning_levels:
            Reasoning.normalize_levels(field(entry, ["reasoning_levels", "reasoningLevels"]))
        }
    end
  end

  defp normalize_model(id) when is_binary(id) do
    if valid_model_id?(id),
      do: %{id: id, label: id, default: false, reasoning_levels: []},
      else: nil
  end

  defp normalize_model(_other), do: nil

  defp dedupe_models(models) do
    {result, _seen} =
      Enum.reduce(models, {[], MapSet.new()}, fn model, {acc, seen} ->
        if MapSet.member?(seen, model.id) do
          # Keep the first occurrence, but preserve a default flag.
          acc =
            if model.default do
              Enum.map(acc, fn existing ->
                if existing.id == model.id, do: %{existing | default: true}, else: existing
              end)
            else
              acc
            end

          {acc, seen}
        else
          {[model | acc], MapSet.put(seen, model.id)}
        end
      end)

    Enum.reverse(result)
  end

  # Returns the first present key's value (string or existing-atom key),
  # which may legitimately be `false` or `nil`; missing keys yield nil.
  defp field(map, keys) when is_map(map) do
    Enum.reduce_while(keys, nil, fn key, _acc ->
      atom_key =
        cond do
          is_atom(key) ->
            key

          is_binary(key) ->
            try do
              String.to_existing_atom(key)
            rescue
              _ -> nil
            end

          true ->
            nil
        end

      cond do
        Map.has_key?(map, key) -> {:halt, Map.get(map, key)}
        atom_key != nil and Map.has_key?(map, atom_key) -> {:halt, Map.get(map, atom_key)}
        true -> {:cont, nil}
      end
    end)
  end

  defp field(_map, _keys), do: nil

  defp truthy?(value), do: value == true or value == "true"

  defp fallback_label("", id), do: id

  defp fallback_label(label, _id),
    do: label |> String.replace(~r/[[:cntrl:]]/, " ") |> String.slice(0, 200)

  defp valid_model_id?(id) when is_binary(id) do
    PlannerSelection.validate("x:" <> id) == :ok
  end

  defp valid_model_id?(_other), do: false

  defp sanitize_reason(reason) when is_atom(reason) do
    reason
    |> Atom.to_string()
    |> String.replace("_", " ")
    |> String.slice(0, 200)
  end

  defp sanitize_reason(reason) when is_binary(reason) do
    reason
    |> String.replace(~r/[[:cntrl:]]/, " ")
    |> String.trim()
    |> String.slice(0, 200)
  end

  defp sanitize_reason(reason), do: reason |> inspect() |> sanitize_reason()

  # --- Real CLI listing sources ---

  defp real_query(harness, ctx) do
    exec_path = find_harness_executable(harness, ctx.start_opts)

    cond do
      exec_path == nil ->
        {:error, :not_installed, false}

      true ->
        result =
          try do
            fetch_real(harness, exec_path, ctx)
          rescue
            e -> {:error, sanitize_reason(Exception.message(e))}
          catch
            kind, value -> {:error, sanitize_reason("#{kind} #{inspect(value)}")}
          end

        case result do
          {:ok, data} -> {:ok, data}
          {:error, reason} -> {:error, reason, true}
        end
    end
  end

  defp find_harness_executable(harness, opts) do
    find_opts = Keyword.take(opts, [:home, :find_executable, :executable_file?])

    FactoryHarnessUi.Runtime.PlannerRunner.find_cli_executable(harness, find_opts)
  rescue
    _ -> nil
  end

  defp compute_pi_installed(opts) do
    cond do
      is_boolean(Keyword.get(opts, :pi_installed)) ->
        Keyword.get(opts, :pi_installed)

      is_function(Keyword.get(opts, :pi_installed_fun)) ->
        !!Keyword.get(opts, :pi_installed_fun).()

      true ->
        find_harness_executable("pi", opts_list(opts)) != nil
    end
  rescue
    _ -> false
  end

  defp opts_list(opts) when is_list(opts), do: opts
  defp opts_list(_other), do: []

  defp fetch_real("claude", exec_path, ctx), do: fetch_claude(exec_path, ctx)
  defp fetch_real("codex", exec_path, ctx), do: fetch_codex(exec_path, ctx)
  defp fetch_real("agy", exec_path, ctx), do: fetch_agy(exec_path, ctx)
  defp fetch_real(_other, _exec_path, _ctx), do: {:error, :unparseable}

  @doc """
  Lists Claude Code models via an `initialize` control request over
  stream-json. Returns `{:ok, %{models: [...], default_model: ...}}`.
  """
  def fetch_claude(exec_path, ctx \\ %{})

  def fetch_claude(exec_path, ctx) do
    timeout = Map.get(ctx, :timeout_ms, @default_timeout_ms)
    cd = Map.get(ctx, :cd) || safe_cd(ctx)

    args = [
      "-p",
      "--input-format",
      "stream-json",
      "--output-format",
      "stream-json",
      "--verbose",
      "--safe-mode",
      "--no-session-persistence"
    ]

    port = open_port(exec_path, args, cd)

    request = %{
      "type" => "control_request",
      "request_id" => "model-catalog",
      "request" => %{"subtype" => "initialize"}
    }

    Port.command(port, Jason.encode!(request) <> "\n")

    matcher = fn decoded ->
      case claude_data(decoded) do
        {:ok, data} -> {:match, {:ok, data}}
        :error_response -> {:match, {:error, :unparseable}}
        :continue -> :continue
      end
    end

    await_match(port, "", deadline(timeout), matcher, true)
  end

  @doc """
  Lists Codex models via `model/list` on `codex app-server`.
  Returns `{:ok, %{models: [...], default_model: ...}}`.
  """
  def fetch_codex(exec_path, ctx \\ %{})

  def fetch_codex(exec_path, ctx) do
    timeout = Map.get(ctx, :timeout_ms, @default_timeout_ms)
    cd = Map.get(ctx, :cd) || safe_cd(ctx)
    deadline = deadline(timeout)
    port = open_port(exec_path, ["app-server"], cd)

    try do
      send_rpc(port, %{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "initialize",
        "params" => %{
          "clientInfo" => %{"name" => "factory-harness-ui", "version" => "1.0.0"},
          "capabilities" => %{"experimentalApi" => true}
        }
      })

      with {:ok, :ok} <-
             await_match(
               port,
               "",
               deadline,
               fn decoded ->
                 cond do
                   decoded["id"] == 1 and match?(%{}, decoded["result"]) -> {:match, {:ok, :ok}}
                   decoded["id"] == 1 -> {:match, {:error, :unparseable}}
                   true -> :continue
                 end
               end,
               false
             ) do
        send_rpc(port, %{"jsonrpc" => "2.0", "method" => "initialized", "params" => %{}})
        fetch_codex_pages(port, deadline, nil, [], nil, 0)
      end
    after
      kill_port(port)
    end
  end

  defp fetch_codex_pages(_port, _deadline, _cursor, _acc, _default, page) when page >= 10 do
    {:error, :unparseable}
  end

  defp fetch_codex_pages(port, deadline, cursor, acc, default_model, page) do
    params = %{"cursor" => cursor, "includeHidden" => false, "limit" => 100}
    send_rpc(port, %{"jsonrpc" => "2.0", "id" => 2, "method" => "model/list", "params" => params})

    matcher = fn decoded ->
      cond do
        decoded["id"] != 2 ->
          :continue

        match?(%{"result" => %{"data" => _}}, decoded) ->
          {:match, {:ok, decoded["result"]}}

        true ->
          {:match, {:error, :unparseable}}
      end
    end

    case await_match(port, "", deadline, matcher, false) do
      {:ok, result} ->
        data = transform_codex_data(result)
        acc = acc ++ data.models
        default_model = default_model || data.default_model
        next_cursor = result["nextCursor"]

        if is_binary(next_cursor) and next_cursor != "" do
          fetch_codex_pages(port, deadline, next_cursor, acc, default_model, page + 1)
        else
          {:ok, %{models: dedupe_models(acc), default_model: default_model}}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Lists Antigravity models via `agy models`.
  Returns `{:ok, %{models: [...], default_model: nil}}`.
  """
  def fetch_agy(exec_path, ctx \\ %{})

  def fetch_agy(exec_path, ctx) do
    timeout = Map.get(ctx, :timeout_ms, @default_timeout_ms)
    cd = Map.get(ctx, :cd) || safe_cd(ctx)
    port = open_port(exec_path, ["models"], cd)
    collect_until_exit(port, "", deadline(timeout), {:ok, :agy})
  end

  defp collect_until_exit(port, acc, deadline_ms, {:ok, :agy}) do
    remaining = deadline_ms - System.monotonic_time(:millisecond)

    if remaining <= 0 do
      kill_port(port)
      {:error, :timeout}
    else
      receive do
        {^port, {:data, chunk}} ->
          collect_until_exit(port, acc <> chunk, deadline_ms, {:ok, :agy})

        {^port, {:exit_status, 0}} ->
          parse_agy_models(acc)

        {^port, {:exit_status, _code}} ->
          {:error, :exit_status}
      after
        remaining ->
          kill_port(port)
          {:error, :timeout}
      end
    end
  end

  # --- Parsers (public for fixture tests) ---

  @doc """
  Parses Claude Code stream-json output, extracting `models` from the
  `initialize` control response. The `default` entry is reported as
  `:default_model` rather than as a selectable model.
  """
  def parse_claude_models(output) when is_binary(output) do
    output
    |> String.split("\n")
    |> Enum.find_value(fn line ->
      case decode_json(line) do
        {:ok, decoded} ->
          case claude_data(decoded) do
            {:ok, data} -> {:ok, data}
            _ -> nil
          end

        _ ->
          nil
      end
    end)
    |> case do
      {:ok, _data} = ok -> ok
      nil -> {:error, :unparseable}
    end
  end

  def parse_claude_models(_other), do: {:error, :unparseable}

  defp claude_data(%{} = decoded) do
    response = decoded["response"]

    cond do
      is_map(response) and response["subtype"] == "error" ->
        :error_response

      is_map(response) and is_map(response["response"]) and
          is_list(response["response"]["models"]) ->
        {:ok, transform_claude_models(response["response"]["models"])}

      true ->
        :continue
    end
  end

  defp claude_data(_other), do: :continue

  defp transform_claude_models(entries) do
    default_entry = Enum.find(entries, &(is_map(&1) and &1["value"] == "default"))

    models =
      entries
      |> Enum.reject(&(is_map(&1) and &1["value"] == "default"))
      |> Enum.map(fn entry ->
        id = entry["value"]
        label = entry["displayName"] || id

        %{
          id: id,
          label: label,
          default:
            is_map(default_entry) and is_binary(entry["resolvedModel"]) and
              entry["resolvedModel"] == default_entry["resolvedModel"] and
              entry["resolvedModel"] != ""
        }
      end)
      |> normalize_models()

    default_model =
      if is_map(default_entry) do
        resolved = default_entry["resolvedModel"]

        label =
          Enum.find_value(entries, fn entry ->
            if is_map(entry) and entry["value"] != "default" and
                 entry["resolvedModel"] == resolved and resolved not in [nil, ""],
               do: entry["displayName"],
               else: nil
          end) ||
            default_entry["displayName"] ||
            resolved

        if is_binary(resolved) and label do
          %{id: resolved, label: label}
        else
          nil
        end
      end

    %{models: models, default_model: default_model}
  end

  @doc """
  Parses Codex app-server output, aggregating every `model/list` result
  (`result.data`) found. Hidden models are skipped; `isDefault` models
  become `:default_model`.
  """
  def parse_codex_models(output) when is_binary(output) do
    results =
      output
      |> String.split("\n")
      |> Enum.flat_map(fn line ->
        case decode_json(line) do
          {:ok, %{"result" => %{"data" => data}}} when is_list(data) -> [data]
          _ -> []
        end
      end)

    if results == [] do
      {:error, :unparseable}
    else
      models =
        results
        |> List.flatten()
        |> Enum.reject(&(is_map(&1) and &1["hidden"] == true))
        |> Enum.map(fn entry ->
          id = entry["model"] || entry["id"]
          label = entry["displayName"] || id

          %{
            id: id,
            label: label,
            default: entry["isDefault"] == true,
            reasoning_levels: codex_reasoning_levels(entry)
          }
        end)
        |> normalize_models()

      {:ok, models_data(models)}
    end
  end

  def parse_codex_models(_other), do: {:error, :unparseable}

  defp transform_codex_data(%{"data" => data}) when is_list(data) do
    models =
      data
      |> Enum.reject(&(is_map(&1) and &1["hidden"] == true))
      |> Enum.map(fn entry ->
        id = entry["model"] || entry["id"]
        label = entry["displayName"] || id

        %{
          id: id,
          label: label,
          default: entry["isDefault"] == true,
          reasoning_levels: codex_reasoning_levels(entry)
        }
      end)
      |> normalize_models()

    models_data(models)
  end

  defp transform_codex_data(_other), do: %{models: [], default_model: nil}

  defp codex_reasoning_levels(entry) when is_map(entry) do
    case entry["supportedReasoningEfforts"] || entry[:supportedReasoningEfforts] do
      list when is_list(list) ->
        list
        |> Enum.map(fn
          %{"reasoningEffort" => effort} -> effort
          %{reasoningEffort: effort} -> effort
          effort when is_binary(effort) -> effort
          _ -> nil
        end)
        |> Reasoning.normalize_levels()

      _ ->
        []
    end
  end

  defp codex_reasoning_levels(_), do: []

  @doc """
  Parses `agy models` output: tab-separated `id<TAB>label` lines,
  ignoring the leading "Fetching available models..." line.
  """
  def parse_agy_models(output) when is_binary(output) do
    models =
      output
      |> String.split("\n")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == "" or &1 == "Fetching available models..."))
      |> Enum.map(fn line ->
        case String.split(line, "\t", parts: 2) do
          [id, label] -> %{id: String.trim(id), label: String.trim(label), default: false}
          [single] -> %{id: single, label: single, default: false}
        end
      end)
      |> Enum.reject(&String.contains?(&1.id, " "))
      |> normalize_models()

    if models == [],
      do: {:error, :unparseable},
      else: {:ok, %{models: models, default_model: nil}}
  end

  def parse_agy_models(_other), do: {:error, :unparseable}

  defp parse_for_harness("claude", output), do: parse_claude_models(output)
  defp parse_for_harness("codex", output), do: parse_codex_models(output)
  defp parse_for_harness("agy", output), do: parse_agy_models(output)
  defp parse_for_harness(_other, _output), do: {:error, :unparseable}

  # --- Port helpers ---

  # Receives newline-delimited JSON until `matcher` matches a decoded
  # message. Kills the port on a terminal match (when `kill_on_match`)
  # and on timeout, so no CLI process is left running.
  defp await_match(port, buffer, deadline_ms, matcher, kill_on_match) do
    remaining = deadline_ms - System.monotonic_time(:millisecond)

    cond do
      remaining <= 0 ->
        kill_port(port)
        {:error, :timeout}

      true ->
        receive do
          {^port, {:data, chunk}} ->
            # List.pop_at/2 returns {element, list}: the trailing partial
            # line is the element, all complete lines are the list.
            {partial, lines} =
              (buffer <> chunk) |> String.split("\n") |> List.pop_at(-1)

            case scan_lines(lines, matcher) do
              {:match, value} ->
                if kill_on_match, do: kill_port(port)
                value

              :continue ->
                await_match(port, partial, deadline_ms, matcher, kill_on_match)
            end

          {^port, {:exit_status, _code}} ->
            case scan_lines([buffer], matcher) do
              {:match, value} -> value
              :continue -> {:error, :unparseable}
            end
        after
          remaining ->
            kill_port(port)
            {:error, :timeout}
        end
    end
  end

  defp scan_lines(lines, matcher) do
    Enum.find_value(lines, :continue, fn line ->
      case decode_json(line) do
        {:ok, decoded} ->
          case matcher.(decoded) do
            {:match, value} -> {:match, value}
            :continue -> nil
          end

        _ ->
          nil
      end
    end)
  end

  defp open_port(exec_path, args, cd) do
    Port.open(
      {:spawn_executable, exec_path},
      [:binary, :exit_status, :stderr_to_stdout, :use_stdio, {:args, args}, {:cd, cd}]
    )
  end

  defp kill_port(port) when is_port(port) do
    os_pid =
      case Port.info(port, :os_pid) do
        {:os_pid, pid} -> pid
        _ -> nil
      end

    if is_integer(os_pid), do: kill_pid(os_pid, "TERM")

    try do
      Port.close(port)
    catch
      _, _ -> :ok
    end

    if is_integer(os_pid), do: kill_pid(os_pid, "KILL")
    :ok
  end

  defp kill_port(_other), do: :ok

  defp kill_pid(pid, signal) do
    # The dash is required: `kill TERM <pid>` treats "TERM" as a process
    # id and signals nothing, leaking the timed-out CLI process.
    System.cmd("kill", ["-" <> signal, Integer.to_string(pid)], stderr_to_stdout: true)
    :ok
  rescue
    _ -> :ok
  end

  defp send_rpc(port, message) do
    Port.command(port, Jason.encode!(message) <> "\n")
  end

  defp decode_json(line) when is_binary(line) do
    case Jason.decode(String.trim(line)) do
      {:ok, decoded} when is_map(decoded) -> {:ok, decoded}
      _ -> :error
    end
  end

  defp deadline(timeout_ms), do: System.monotonic_time(:millisecond) + timeout_ms

  defp safe_cd(ctx) do
    dir = Map.get(ctx, :state_dir)

    cond do
      is_binary(dir) and File.dir?(dir) -> dir
      true -> System.tmp_dir!()
    end
  end

  # --- Persistence ---

  defp catalog_path(state_dir), do: Path.join(state_dir, "model_catalog.json")

  defp persist(state, entries, remote, registered) do
    data = %{
      "version" => @version,
      "harnesses" => Map.new(entries, fn {harness, entry} -> {harness, serialize(entry)} end),
      "remote" => serialize_remote(remote),
      "registered_providers" => serialize_registered_providers(registered)
    }

    RuntimeConfig.atomic_write_private!(catalog_path(state.state_dir), Jason.encode!(data))
    :ok
  rescue
    e ->
      Logger.warning("ModelCatalog could not persist catalog: #{Exception.message(e)}")
      {:error, e}
  end

  defp serialize_registered_providers(registered) when is_map(registered) do
    Map.new(registered, fn {prov_id, entry} ->
      {to_string(prov_id),
       %{
         "id" => entry.id,
         "name" => entry.name,
         "connected" => entry.connected == true,
         "has_api_key" => Map.get(entry, :has_api_key?, entry.connected == true),
         "base_url" => entry.base_url,
         "api" => entry.api,
         "headers" => Map.new(Map.get(entry, :headers, [])),
         "models" => Enum.map(entry.models || [], &serialize_remote_model/1)
       }}
    end)
  end

  defp serialize_registered_providers(_), do: %{}

  defp serialize_remote_model(m) do
    %{
      "key" => m.key,
      "id" => m.id,
      "name" => m.display_name,
      "tier" => Atom.to_string(m.tier),
      "context_length" => m.context_length,
      "pricing" => %{
        "prompt" =>
          if(is_number(m.pricing_per_1m.prompt_usd), do: m.pricing_per_1m.prompt_usd / 1_000_000.0),
        "completion" =>
          if(is_number(m.pricing_per_1m.completion_usd),
            do: m.pricing_per_1m.completion_usd / 1_000_000.0
          )
      },
      "capabilities" => %{
        "vision" => m.capabilities.vision,
        "tools" => m.capabilities.tools,
        "structured_output" => m.capabilities.structured_output,
        "decisions" => Map.get(m.capabilities, :decisions, false)
      },
      "reasoning_levels" => m.reasoning_levels
    }
  end

  defp serialize_remote(remote) when is_map(remote) do
    Map.new(@remote_providers, fn provider ->
      atom_key = String.to_atom(provider)
      models = Map.get(remote, atom_key) || []
      {provider, Enum.map(models, &serialize_remote_model/1)}
    end)
  end

  defp serialize_remote(_), do: %{}

  defp serialize(entry) do
    %{
      "installed" => entry.installed == true,
      "models" =>
        Enum.map(entry.models, fn m ->
          %{
            "id" => m.id,
            "label" => m.label,
            "default" => m.default == true,
            "reasoning_levels" => Reasoning.normalize_levels(Map.get(m, :reasoning_levels, []))
          }
        end),
      "default_model" =>
        case entry.default_model do
          %{id: id, label: label} -> %{"id" => id, "label" => label}
          _ -> nil
        end,
      "refreshed_at" =>
        case entry.refreshed_at do
          %DateTime{} = dt -> DateTime.to_iso8601(dt)
          _ -> nil
        end,
      "last_error" => entry.last_error
    }
  end

  defp load_persisted(state_dir) do
    case File.read(catalog_path(state_dir)) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, %{"version" => @version, "harnesses" => harnesses} = decoded} when is_map(harnesses) ->
            loaded_h =
              Map.new(@harnesses, fn harness ->
                {harness, deserialize(Map.get(harnesses, harness))}
              end)
              |> Enum.reject(fn {_h, entry} -> entry == %{} end)
              |> Map.new()

            raw_remote = Map.get(decoded, "remote") || %{}

            loaded_r =
              Map.new(@remote_providers, fn provider ->
                list = Map.get(raw_remote, provider) || []
                {String.to_atom(provider), normalize_remote_models(list, provider)}
              end)

            raw_reg = Map.get(decoded, "registered_providers") || %{}

            loaded_reg =
              Enum.reduce(raw_reg, %{}, fn
                {prov_id, %{} = raw_entry}, acc when is_binary(prov_id) ->
                  prov_name = raw_entry["name"] || prov_id
                  models = normalize_registered_models(raw_entry["models"] || [], prov_id, prov_name)

                  Map.put(acc, prov_id, %{
                    id: prov_id,
                    name: prov_name,
                    connected: raw_entry["connected"] == true,
                    has_api_key?: raw_entry["has_api_key"] == true,
                    base_url: raw_entry["base_url"],
                    api: raw_entry["api"],
                    headers: deserialize_headers(raw_entry["headers"]),
                    models: models
                  })

                _, acc ->
                  acc
              end)

            {loaded_h, loaded_r, loaded_reg}

          _ ->
            {%{}, %{}, %{}}
        end

      _ ->
        {%{}, %{}, %{}}
    end
  rescue
    _ -> {%{}, %{}, %{}}
  end

  defp deserialize_headers(%{} = map) do
    Enum.reduce(map, [], fn {k, v}, acc ->
      ks = k |> to_string() |> String.trim()
      vs = v |> to_string() |> String.trim()
      lower = String.downcase(ks)

      if ks != "" and vs != "" and lower not in ["authorization", "content-type", "accept"] do
        [{ks, vs} | acc]
      else
        acc
      end
    end)
    |> Enum.reverse()
  end

  defp deserialize_headers(_), do: []

  defp deserialize(%{} = raw) do
    entry = %{}
    entry = put_if(entry, :installed, if(is_boolean(raw["installed"]), do: raw["installed"]))
    entry = put_if(entry, :models, normalize_models(raw["models"] || []))

    entry =
      put_if(
        entry,
        :default_model,
        normalize_default_model(raw["default_model"])
      )

    entry = put_if(entry, :refreshed_at, parse_time(raw["refreshed_at"]))
    entry = put_if(entry, :last_error, sanitize_or_nil(raw["last_error"]))
    entry
  end

  defp deserialize(_other), do: %{}

  defp put_if(map, _key, nil), do: map
  defp put_if(map, key, false) when key == :installed, do: Map.put(map, key, false)
  defp put_if(map, key, value), do: Map.put(map, key, value)

  defp parse_time(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _offset} -> dt
      _ -> nil
    end
  end

  defp parse_time(_other), do: nil

  defp sanitize_or_nil(nil), do: nil

  defp sanitize_or_nil(value) when is_binary(value) do
    case sanitize_reason(value) do
      "" -> nil
      sanitized -> sanitized
    end
  end

  defp sanitize_or_nil(_other), do: nil

  # --- Config helpers ---

  defp app_config do
    case Application.get_env(:factory_harness_ui, :model_catalog, []) do
      opts when is_list(opts) -> opts
      _ -> []
    end
  end

  defp env_sources do
    Application.get_env(:factory_harness_ui, :model_catalog_sources)
    |> normalize_sources()
  end

  defp env_fetcher do
    Application.get_env(:factory_harness_ui, :model_catalog_fetcher) ||
      Application.get_env(:factory_harness_ui, :model_catalog_fun)
  end

  defp normalize_sources(nil), do: %{}

  defp normalize_sources(map) when is_map(map) do
    Map.new(map, fn {harness, source} -> {to_string(harness), source} end)
  end

  defp normalize_sources(_other), do: %{}

  defp timeout_opt(opts) do
    Keyword.get(opts, :timeout_ms) || Keyword.get(opts, :refresh_timeout_ms) ||
      Keyword.get(opts, :source_timeout_ms)
  end

  defp interval_opt(opts, config) do
    interval =
      Keyword.get(opts, :refresh_interval_ms) || Keyword.get(opts, :interval_ms) ||
        Keyword.get(config, :refresh_interval_ms) || Keyword.get(config, :interval_ms) ||
        @default_interval_ms

    if interval == false or interval == nil, do: nil, else: interval
  end

  defp auto_refresh_opt(opts, config) do
    cond do
      Keyword.has_key?(opts, :auto_refresh) -> Keyword.get(opts, :auto_refresh) != false
      Keyword.has_key?(config, :auto_refresh) -> Keyword.get(config, :auto_refresh) != false
      true -> Application.get_env(:factory_harness_ui, :model_catalog_auto_refresh, true) != false
    end
  end

  # --- Menu data (pure) ---

  @doc """
  Builds the planner menu groups for `selected_value` from a catalog
  snapshot (or the live cache when omitted). See the Planner Model
  Detail spec: local harness groups with a leading "Default model"
  entry, missing/uninstalled selections kept visible, and a final
  Workhorse group via Pi ending in "Other workhorse model…".
  """
  def menu_groups(selected_value, snapshot_input \\ nil)

  def menu_groups(selected_value, nil), do: menu_groups(selected_value, snapshot())

  def menu_groups(selected_value, snapshot_input) do
    {harness_entries, pi_installed} = normalize_snapshot_input(snapshot_input)
    selection = PlannerSelection.parse!(selected_value)
    selected_value = PlannerSelection.build(selection.harness, selection.model)

    local_groups =
      Enum.map(@harnesses, fn harness ->
        entry = Map.get(harness_entries, harness) || default_entry(harness)
        installed = entry[:installed] != false
        is_selected_harness = selection.harness == harness

        if installed or is_selected_harness do
          local_group(harness, entry, selection, selected_value)
        else
          nil
        end
      end)
      |> Enum.reject(&is_nil/1)

    local_groups ++ [workhorse_group(selection, selected_value, pi_installed)]
  end

  defp local_group(harness, entry, selection, selected_value) do
    installed = entry[:installed] != false
    is_selected_harness = selection.harness == harness
    models = entry[:models] || []
    model_ids = MapSet.new(Enum.map(models, & &1.id))

    default_label =
      case entry[:default_model] do
        %{label: label} when is_binary(label) and label != "" ->
          "Default model (#{label})"

        _ ->
          "Default model · " <> PlannerSelection.harness_name(harness)
      end

    default_option = %{
      value: harness,
      label: default_label,
      model: nil,
      default: true,
      missing: false,
      not_installed: false
    }

    model_options =
      Enum.map(models, fn model ->
        %{
          value: PlannerSelection.build(harness, model.id),
          label: model.label,
          model: model.id,
          default: model.default == true,
          missing: false,
          not_installed: false
        }
      end)

    missing_options =
      if is_selected_harness and selection.model != nil and
           not MapSet.member?(model_ids, selection.model) do
        [
          %{
            value: selected_value,
            label: "#{humanize_model_id(selection.model)} (not in current list)",
            model: selection.model,
            default: false,
            missing: true,
            not_installed: false
          }
        ]
      else
        []
      end

    options =
      ([default_option] ++ missing_options ++ model_options)
      |> Enum.map(fn option ->
        if not installed and is_selected_harness and option.value == selected_value do
          %{option | label: option.label <> " · not installed", not_installed: true}
        else
          option
        end
      end)

    %{
      harness: harness,
      heading: PlannerSelection.harness_name(harness),
      installed: installed,
      disabled: false,
      options: options
    }
  end

  defp workhorse_group(selection, selected_value, pi_installed) do
    heading = if pi_installed, do: "Workhorse (via Pi)", else: "Workhorse (requires Pi)"

    presets =
      workhorse_presets()
      |> Enum.map(fn preset ->
        %{
          value: preset.value,
          label: preset.label,
          model: preset.model,
          default: false,
          missing: false,
          not_installed: false,
          preset: true
        }
      end)

    preset_values = MapSet.new(Enum.map(presets, & &1.value))

    missing_options =
      if selection.harness == "pi" and selection.model != nil and
           not MapSet.member?(preset_values, selected_value) do
        [
          %{
            value: selected_value,
            label: "#{humanize_model_id(selection.model)} (not in current list)",
            model: selection.model,
            default: false,
            missing: true,
            not_installed: false,
            preset: false
          }
        ]
      else
        []
      end

    other_option = %{
      value: PlannerSelection.other_workhorse_sentinel(),
      label: "Other workhorse model…",
      model: nil,
      default: false,
      missing: false,
      not_installed: false,
      other: true
    }

    %{
      harness: "pi",
      heading: heading,
      installed: pi_installed,
      disabled: not pi_installed,
      options: presets ++ missing_options ++ [other_option]
    }
  end

  @doc """
  Workhorse presets offered in the planner menu: the de-duplicated
  union of the existing builder/reviewer presets that run on OpenRouter.
  """
  def workhorse_presets do
    Models.standard()
    |> Enum.filter(&(&1.route == :openrouter))
    |> Enum.uniq_by(& &1.id)
    |> Enum.map(fn entry ->
      %{
        id: entry.id,
        label: entry.short_label,
        model: "openrouter/" <> entry.id,
        value: "pi:openrouter/" <> entry.id
      }
    end)
  end

  @doc """
  A fingerprint of the menu-relevant catalog contents (models,
  installed flags, Pi availability), excluding refresh timestamps and
  errors. LiveViews use it to re-render menus only when they change.
  """
  def fingerprint(snapshot_input \\ nil)

  def fingerprint(nil), do: fingerprint(snapshot())

  def fingerprint(snapshot_input) do
    {entries, pi_installed} = normalize_snapshot_input(snapshot_input)

    relevant =
      Map.new(@harnesses, fn harness ->
        entry = Map.get(entries, harness) || default_entry(harness)

        {harness,
         %{
           installed: entry[:installed] != false,
           models: entry[:models] || [],
           default_model: entry[:default_model]
         }}
      end)

    :erlang.phash2(%{harnesses: relevant, pi_installed: pi_installed})
  end

  defp normalize_snapshot_input(nil), do: normalize_snapshot_input(snapshot())

  defp normalize_snapshot_input(%{harnesses: harnesses} = snap) when is_map(harnesses) do
    pi = Map.get(snap, :pi_installed) || Map.get(snap, "pi_installed")
    {normalize_entries(harnesses), pi == true}
  end

  defp normalize_snapshot_input(%{"harnesses" => harnesses} = snap) when is_map(harnesses) do
    pi = Map.get(snap, "pi_installed") || Map.get(snap, :pi_installed)
    {normalize_entries(harnesses), pi == true}
  end

  defp normalize_snapshot_input(%{} = snap) do
    pi_entry = snap["pi"] || snap[:pi]

    pi =
      snap["pi_installed"] || snap[:pi_installed] || (is_map(pi_entry) && pi_entry["installed"])

    entries =
      Map.new(@harnesses, fn harness ->
        {harness, normalize_entry(harness, fetch_key(snap, harness))}
      end)

    {entries, pi == true}
  end

  defp normalize_snapshot_input(entries) when is_list(entries) do
    map =
      Map.new(entries, fn entry ->
        harness = field(entry, ["harness", "id", "name"]) || "claude"
        {to_string(harness), entry}
      end)

    normalize_snapshot_input(map)
  end

  defp normalize_snapshot_input(_other), do: normalize_snapshot_input(snapshot())

  defp normalize_entries(map) do
    Map.new(@harnesses, fn harness ->
      {harness, normalize_entry(harness, fetch_key(map, harness))}
    end)
  end

  defp fetch_key(map, string_key) when is_map(map) do
    case field(map, [string_key]) do
      nil ->
        try do
          Map.get(map, String.to_existing_atom(string_key))
        rescue
          _ -> nil
        end

      value ->
        value
    end
  end

  defp fetch_key(_map, _key), do: nil

  defp normalize_entry(harness, nil), do: default_entry(harness)

  defp normalize_entry(harness, %{} = raw) do
    base = default_entry(harness)

    %{
      base
      | installed: field(raw, ["installed"]) != false,
        models: normalize_models(field(raw, ["models"]) || base.models),
        default_model:
          normalize_default_model(
            field(raw, ["default_model", "defaultModel"]) || raw[:default_model]
          )
    }
  rescue
    _ -> default_entry(harness)
  end

  defp normalize_entry(harness, _other), do: default_entry(harness)

  @doc "Humanizes a model ID for display when no catalog label exists."
  def humanize_model_id(model) when is_binary(model) do
    model
    |> String.replace_prefix("openrouter/", "")
    |> String.split("/")
    |> List.last()
    |> humanize_segment()
  end

  def humanize_model_id(_other), do: "Default model"

  defp humanize_segment(segment) when is_binary(segment) and segment != "" do
    case String.first(segment) do
      first
      when first in [
             "a",
             "b",
             "c",
             "d",
             "e",
             "f",
             "g",
             "h",
             "i",
             "j",
             "k",
             "l",
             "m",
             "n",
             "o",
             "p",
             "q",
             "r",
             "s",
             "t",
             "u",
             "v",
             "w",
             "x",
             "y",
             "z"
           ] ->
        String.upcase(first) <> String.slice(segment, 1..-1//1)

      _ ->
        segment
    end
  rescue
    _ -> segment
  end

  defp humanize_segment(segment), do: segment
end
