defmodule FactoryHarnessUi.ProviderUsage do
  @moduledoc """
  Non-blocking, ETS-cached usage & credit telemetry for connected inference providers
  (`:claude`, `:codex`, `:openrouter`, `:deepseek`).

  ## Architecture & safety properties
  - LiveView mounts read `snapshot/0` directly from a read-concurrent ETS table —
    reads never call the GenServer, spawn CLIs, or perform network I/O.
  - Background refreshes run in a monitored worker process outside the GenServer,
    querying providers concurrently with strict per-provider timeouts (default 3.5s).
  - Refreshes are deduplicated and governed by a cache TTL (default 5 minutes);
    calling `refresh_async/0` within the TTL is a cheap no-op unless `force: true`.
  - When a refresh completes, `{:provider_usage_updated, snapshot}` is broadcast on
    `FactoryHarnessUi.PubSub` topic `"provider_usage"`.
  - Raw API keys and OAuth tokens are wrapped in `FactoryHarnessUi.Secret` and
    unwrapped solely at the HTTP header boundary; they are never logged, stored in
    ETS, or returned in snapshots.
  - Unconnected / signed-out providers are omitted rather than fabricated. If a
    connected provider's balance or usage endpoint is unreachable or unsupported,
    it degrades cleanly to `health: :neutral` with `headline: "Connected"`.
  """

  use GenServer

  require Logger

  alias FactoryHarnessUi.{Credentials, LocalEnv, Secret}

  @pubsub FactoryHarnessUi.PubSub
  @topic "provider_usage"
  @provider_order [:claude, :codex, :openrouter, :deepseek]
  @default_ttl_ms 5 * 60 * 1_000
  @default_interval_ms 5 * 60 * 1_000
  @default_timeout_ms 3_500
  @claude_disk_cache_ttl_ms 60_000

  @claude_usage_url "https://api.anthropic.com/api/oauth/usage"
  @openrouter_key_url "https://openrouter.ai/api/v1/key"
  @openrouter_credits_url "https://openrouter.ai/api/v1/credits"
  @deepseek_balance_url "https://api.deepseek.com/user/balance"

  @provider_meta %{
    claude: %{short_label: "Claude", label: "Claude Code"},
    codex: %{short_label: "Codex", label: "Codex"},
    openrouter: %{short_label: "OpenRouter", label: "OpenRouter"},
    deepseek: %{short_label: "DeepSeek", label: "DeepSeek"}
  }

  defmodule Entry do
    @moduledoc """
    Normalized usage/credit entry for one connected provider.
    Never contains raw tokens, API keys, or authorization headers.
    """

    @enforce_keys [:id, :short_label, :label, :health, :headline]
    defstruct [
      :id,
      :short_label,
      :label,
      :health,
      :percent_remaining,
      :headline,
      :detail,
      :updated_at
    ]

    @type provider_id :: :claude | :codex | :openrouter | :deepseek
    @type health :: :ok | :warn | :low | :neutral

    @type t :: %__MODULE__{
            id: provider_id(),
            short_label: String.t(),
            label: String.t(),
            health: health(),
            percent_remaining: 0..100 | nil,
            headline: String.t(),
            detail: String.t() | nil,
            updated_at: DateTime.t() | nil
          }
  end

  @type snapshot :: %{
          providers: [Entry.t()],
          updated_at: DateTime.t() | nil,
          refreshing: boolean()
        }

  # --- Public API (ETS reads — never block) ---

  @doc "PubSub topic broadcast on when a refresh completes."
  @spec topic() :: String.t()
  def topic, do: @topic

  @doc "Whether LiveView mounts should trigger opportunistic TTL-gated background refreshes."
  @spec refresh_on_mount?() :: boolean()
  def refresh_on_mount? do
    Keyword.get(app_config(), :refresh_on_mount, true) != false
  end

  @doc "Subscribes the calling process to `{:provider_usage_updated, snapshot}` broadcasts."
  @spec subscribe(keyword()) :: :ok | {:error, term()}
  def subscribe(opts \\ []) do
    pubsub = Keyword.get(opts, :pubsub, @pubsub)
    topic = Keyword.get(opts, :topic, @topic)
    Phoenix.PubSub.subscribe(pubsub, topic)
  end

  @doc """
  Instant ETS read of the cached provider usage snapshot. Never calls the GenServer
  or blocks on I/O. Returns an empty snapshot if the service is not running.
  """
  @spec snapshot(atom() | keyword()) :: snapshot()
  def snapshot(arg \\ __MODULE__)

  def snapshot(opts) when is_list(opts) do
    table =
      Keyword.get(opts, :table) || Keyword.get(opts, :server) || Keyword.get(opts, :name) ||
        __MODULE__

    snapshot_from_table(table)
  end

  def snapshot(table) when is_atom(table), do: snapshot_from_table(table)
  def snapshot(_other), do: default_snapshot()

  @doc "Default empty snapshot returned before first refresh or when stopped."
  @spec default_snapshot() :: snapshot()
  def default_snapshot do
    %{providers: [], updated_at: nil, refreshing: false}
  end

  @doc """
  Triggers a deduplicated background refresh if the cache TTL has elapsed (or when
  `force: true`). Returns `:ok` immediately without blocking.
  """
  @spec refresh_async(atom() | pid() | keyword()) :: :ok
  def refresh_async(arg \\ __MODULE__)

  def refresh_async(opts) when is_list(opts) do
    server = Keyword.get(opts, :server) || Keyword.get(opts, :name) || __MODULE__
    force = Keyword.get(opts, :force, false)
    GenServer.cast(server, {:refresh_async, force})
    :ok
  catch
    :exit, _ -> :ok
  end

  def refresh_async(server) when is_atom(server) or is_pid(server) do
    GenServer.cast(server, {:refresh_async, false})
    :ok
  catch
    :exit, _ -> :ok
  end

  @doc """
  Synchronous refresh helper intended for tests and explicit manual refreshes.
  Joins any in-flight refresh and returns `{:ok, snapshot}`.
  Pass `force: false` to honor the cache TTL.
  """
  @spec refresh(atom() | pid() | keyword()) :: {:ok, snapshot()} | {:error, term()}
  def refresh(arg \\ __MODULE__)

  def refresh(opts) when is_list(opts) do
    server = Keyword.get(opts, :server) || Keyword.get(opts, :name) || __MODULE__
    force = Keyword.get(opts, :force, true)
    GenServer.call(server, {:refresh, force}, :infinity)
  catch
    :exit, _ -> {:error, :not_running}
  end

  def refresh(server) when is_atom(server) or is_pid(server) do
    GenServer.call(server, {:refresh, true}, :infinity)
  catch
    :exit, _ -> {:error, :not_running}
  end

  # --- Health classification (pure) ---

  @doc """
  Classifies remaining subscription quota percentage into health levels:
  - `>= 50` -> `:ok`
  - `20..49` -> `:warn`
  - `< 20` -> `:low`
  - `nil` -> `:neutral`
  """
  @spec classify_percent_health(number() | nil) :: Entry.health()
  def classify_percent_health(nil), do: :neutral
  def classify_percent_health(pct) when is_number(pct) and pct >= 50, do: :ok
  def classify_percent_health(pct) when is_number(pct) and pct >= 20, do: :warn
  def classify_percent_health(pct) when is_number(pct), do: :low
  def classify_percent_health(_), do: :neutral

  @doc """
  Classifies prepaid credit balance (USD) into health levels:
  - `>= 5.0` -> `:ok`
  - `>= 1.0` and `< 5.0` -> `:warn`
  - `< 1.0` -> `:low`
  - `nil` -> `:neutral`
  """
  @spec classify_credit_health(number() | nil) :: Entry.health()
  def classify_credit_health(nil), do: :neutral
  def classify_credit_health(usd) when is_number(usd) and usd >= 5.0, do: :ok
  def classify_credit_health(usd) when is_number(usd) and usd >= 1.0, do: :warn
  def classify_credit_health(usd) when is_number(usd), do: :low
  def classify_credit_health(_), do: :neutral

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
    :ets.insert(table, {:snapshot, default_snapshot()})

    auto_refresh = Keyword.get(merged, :auto_refresh, true) != false

    interval_ms =
      case Keyword.get(
             merged,
             :interval_ms,
             if(auto_refresh, do: @default_interval_ms, else: nil)
           ) do
        val when is_integer(val) and val > 0 -> val
        _ -> nil
      end

    state = %{
      table: table,
      pubsub: Keyword.get(merged, :pubsub, @pubsub),
      topic: Keyword.get(merged, :topic, @topic),
      ttl_ms: Keyword.get(merged, :ttl_ms, @default_ttl_ms),
      timeout_ms: Keyword.get(merged, :timeout_ms, @default_timeout_ms),
      interval_ms: interval_ms,
      auto_refresh: auto_refresh,
      offline: Keyword.get(merged, :offline, false) == true,
      now_fun: Keyword.get(merged, :now_fun, &DateTime.utc_now/0),
      monotonic_now_fun:
        Keyword.get(merged, :monotonic_now_fun, fn -> System.monotonic_time(:millisecond) end),
      fetchers: normalize_fetchers(Keyword.get(merged, :fetchers)),
      http_get: Keyword.get(merged, :http_get, &default_http_get/3),
      claude_creds_reader: Keyword.get(merged, :claude_creds_reader),
      claude_logged_in_fun: Keyword.get(merged, :claude_logged_in_fun),
      codex_rpc_runner: Keyword.get(merged, :codex_rpc_runner),
      credentials_opts: Keyword.get(merged, :credentials_opts, []),
      start_opts: merged,
      last_refreshed_mono: nil,
      refreshing: nil
    }

    schedule_tick(state.interval_ms)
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
  def handle_cast({:refresh_async, force}, state) do
    cond do
      state.refreshing != nil ->
        {:noreply, state}

      not force and within_ttl?(state) ->
        {:noreply, state}

      true ->
        {:noreply, start_refresh(state, [])}
    end
  end

  @impl true
  def handle_call({:refresh, force}, from, state) do
    cond do
      state.refreshing != nil ->
        {:noreply,
         %{state | refreshing: %{state.refreshing | waiters: state.refreshing.waiters ++ [from]}}}

      not force and within_ttl?(state) ->
        {:reply, {:ok, snapshot_from_table(state.table)}, state}

      true ->
        {:noreply, start_refresh(state, [from])}
    end
  end

  @impl true
  def handle_info(:refresh_tick, state) do
    schedule_tick(state.interval_ms)

    if state.refreshing == nil and not within_ttl?(state) do
      {:noreply, start_refresh(state, [])}
    else
      {:noreply, state}
    end
  end

  def handle_info({:provider_usage_refresh_done, ref, providers, updated_at}, state) do
    case state.refreshing do
      %{ref: ^ref, monitor: monitor, waiters: waiters} ->
        Process.demonitor(monitor, [:flush])

        snap = %{
          providers: providers,
          updated_at: updated_at,
          refreshing: false
        }

        :ets.insert(state.table, {:snapshot, snap})
        broadcast(state.pubsub, state.topic, {:provider_usage_updated, snap})
        Enum.each(waiters, &GenServer.reply(&1, {:ok, snap}))

        {:noreply, %{state | refreshing: nil, last_refreshed_mono: state.monotonic_now_fun.()}}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info(
        {:DOWN, ref, :process, _pid, _reason},
        %{refreshing: %{monitor: ref, waiters: waiters}} = state
      ) do
    snap = %{snapshot_from_table(state.table) | refreshing: false}
    :ets.insert(state.table, {:snapshot, snap})
    Enum.each(waiters, &GenServer.reply(&1, {:ok, snap}))
    {:noreply, %{state | refreshing: nil}}
  end

  def handle_info(_other, state), do: {:noreply, state}

  # --- Refresh orchestration ---

  defp within_ttl?(%{last_refreshed_mono: nil}), do: false

  defp within_ttl?(%{last_refreshed_mono: last, ttl_ms: ttl, monotonic_now_fun: mono_fun})
       when is_integer(ttl) and ttl > 0 do
    mono_fun.() - last < ttl
  end

  defp within_ttl?(_), do: false

  defp start_refresh(state, waiters) do
    parent = self()
    ref = make_ref()
    previous = snapshot_from_table(state.table)
    ctx = build_fetch_ctx(state, previous)

    :ets.insert(state.table, {:snapshot, %{previous | refreshing: true}})

    {pid, monitor} =
      spawn_monitor(fn ->
        now = ctx.now_fun.()
        providers = fetch_all_providers(ctx, now)
        send(parent, {:provider_usage_refresh_done, ref, providers, now})
      end)

    %{state | refreshing: %{pid: pid, ref: ref, monitor: monitor, waiters: waiters}}
  end

  defp build_fetch_ctx(state, previous_snapshot) do
    previous_by_id =
      Map.new(previous_snapshot.providers, fn entry -> {entry.id, entry} end)

    %{
      timeout_ms: state.timeout_ms,
      offline: state.offline,
      now_fun: state.now_fun,
      fetchers: state.fetchers,
      http_get: state.http_get,
      claude_creds_reader: state.claude_creds_reader,
      claude_logged_in_fun: state.claude_logged_in_fun,
      codex_rpc_runner: state.codex_rpc_runner,
      credentials_opts: state.credentials_opts,
      start_opts: state.start_opts,
      previous_by_id: previous_by_id
    }
  end

  defp fetch_all_providers(ctx, now) do
    stream_timeout = ctx.timeout_ms + 750

    @provider_order
    |> Task.async_stream(
      fn id -> {id, fetch_one_provider(id, ctx, now)} end,
      timeout: stream_timeout,
      max_concurrency: length(@provider_order),
      on_timeout: :kill_task
    )
    |> Stream.zip(@provider_order)
    |> Enum.reduce([], fn
      {{:ok, {_id, %Entry{} = entry}}, _provider_id}, acc ->
        [entry | acc]

      {{:ok, {_id, nil}}, _provider_id}, acc ->
        acc

      {{:exit, _reason}, provider_id}, acc ->
        case fallback_on_timeout(provider_id, ctx, now) do
          %Entry{} = entry -> [entry | acc]
          nil -> acc
        end
    end)
    |> Enum.reverse()
  end

  defp fetch_one_provider(id, ctx, now) do
    case Map.get(ctx.fetchers, id) do
      nil ->
        fetch_builtin_provider(id, ctx, now)

      fetcher ->
        fetcher
        |> invoke_custom_fetcher(id, ctx)
        |> normalize_custom_result(id, now)
    end
  rescue
    error ->
      Logger.debug("ProviderUsage #{id} fetch error: #{sanitize_error(Exception.message(error))}")
      fallback_on_error(id, ctx, now)
  catch
    _kind, _reason ->
      fallback_on_error(id, ctx, now)
  end

  defp invoke_custom_fetcher(fun, _id, _ctx) when is_function(fun, 0), do: fun.()

  defp invoke_custom_fetcher(fun, id, ctx) when is_function(fun, 1),
    do: fun.(Map.put(ctx, :provider, id))

  defp invoke_custom_fetcher(static, _id, _ctx), do: static

  defp normalize_custom_result(nil, _id, _now), do: nil
  defp normalize_custom_result(:not_connected, _id, _now), do: nil
  defp normalize_custom_result(:signed_out, _id, _now), do: nil
  defp normalize_custom_result(:not_configured, _id, _now), do: nil
  defp normalize_custom_result({:error, :not_connected}, _id, _now), do: nil
  defp normalize_custom_result({:error, :signed_out}, _id, _now), do: nil
  defp normalize_custom_result({:error, :not_configured}, _id, _now), do: nil

  defp normalize_custom_result(%Entry{} = entry, _id, now) do
    %{entry | updated_at: entry.updated_at || now}
  end

  defp normalize_custom_result({:ok, %Entry{} = entry}, _id, now) do
    %{entry | updated_at: entry.updated_at || now}
  end

  defp normalize_custom_result({:ok, %{windows: windows} = data}, id, now)
       when is_list(windows) do
    build_subscription_entry(id, windows, Map.get(data, :plan), now)
  end

  defp normalize_custom_result({:ok, %{balance_usd: balance} = data}, id, now) do
    build_prepaid_entry(id, balance, data, now)
  end

  defp normalize_custom_result({:ok, :connected}, id, now) do
    neutral_entry(id, nil, now)
  end

  defp normalize_custom_result({:ok, {:connected, detail}}, id, now) do
    neutral_entry(id, detail, now)
  end

  defp normalize_custom_result({:ok, %{} = map}, id, now) do
    meta = Map.fetch!(@provider_meta, id)

    %Entry{
      id: id,
      short_label: Map.get(map, :short_label, meta.short_label),
      label: Map.get(map, :label, meta.label),
      health: Map.get(map, :health, :neutral),
      percent_remaining: Map.get(map, :percent_remaining),
      headline: Map.get(map, :headline, "Connected"),
      detail: Map.get(map, :detail),
      updated_at: Map.get(map, :updated_at, now)
    }
  end

  defp normalize_custom_result({:error, :timeout}, id, now) do
    neutral_entry(id, "Usage check timed out", now)
  end

  defp normalize_custom_result({:error, _reason}, id, now) do
    neutral_entry(id, "Usage unavailable", now)
  end

  defp normalize_custom_result(_other, _id, _now), do: nil

  defp fallback_on_timeout(id, ctx, now) do
    # Never perform credential/keychain I/O outside the bounded task; rely strictly on in-memory state.
    cond do
      Map.has_key?(ctx.fetchers, id) ->
        neutral_entry(id, "Usage check timed out", now)

      Map.has_key?(ctx.previous_by_id, id) ->
        neutral_entry(id, "Usage check timed out", now)

      true ->
        nil
    end
  end

  defp fallback_on_error(id, ctx, now) do
    # Never retry credential/keychain I/O on error; rely strictly on in-memory state.
    if Map.has_key?(ctx.previous_by_id, id) do
      neutral_entry(id, "Usage unavailable", now)
    else
      nil
    end
  end

  # --- Built-in provider fetchers ---

  defp fetch_builtin_provider(_id, %{offline: true}, _now), do: nil
  defp fetch_builtin_provider(:claude, ctx, now), do: fetch_claude(ctx, now)
  defp fetch_builtin_provider(:codex, ctx, now), do: fetch_codex(ctx, now)
  defp fetch_builtin_provider(:openrouter, ctx, now), do: fetch_openrouter(ctx, now)
  defp fetch_builtin_provider(:deepseek, ctx, now), do: fetch_deepseek(ctx, now)

  # --- Claude Code ---

  defp fetch_claude(ctx, now) do
    case read_fresh_claude_disk_cache(ctx, now) do
      {:ok, windows, plan} ->
        build_subscription_entry(:claude, windows, plan, now)

      :miss ->
        fetch_claude_live(ctx, now)
    end
  end

  defp fetch_claude_live(ctx, now) do
    creds_result =
      case ctx.claude_creds_reader do
        fun when is_function(fun, 0) -> fun.()
        _ -> default_read_claude_credentials(ctx)
      end

    case creds_result do
      {:ok, %{} = creds} ->
        token_raw = creds["accessToken"] || creds[:access_token] || creds[:accessToken]
        plan = creds["subscriptionType"] || creds[:subscription_type] || creds[:subscriptionType]
        expires_at = creds["expiresAt"] || creds[:expires_at] || creds[:expiresAt]

        case Secret.new(token_raw) do
          {:ok, secret} ->
            now_ms = DateTime.to_unix(now, :millisecond)

            if is_integer(expires_at) and expires_at <= now_ms do
              neutral_entry(:claude, "Session token refreshes on next Claude Code use", now)
            else
              query_claude_usage_api(secret, plan, ctx, now)
            end

          {:error, _} ->
            check_claude_logged_in_fallback(ctx, now)
        end

      :signed_out ->
        nil

      _ ->
        check_claude_logged_in_fallback(ctx, now)
    end
  end

  defp query_claude_usage_api(%Secret{} = secret, plan, ctx, now) do
    headers = [
      {"authorization", "Bearer " <> Secret.expose(secret)},
      {"accept", "application/json"},
      {"anthropic-beta", "oauth-2025-04-20"},
      {"user-agent", "claude-code/2.1.0"}
    ]

    case ctx.http_get.(@claude_usage_url, headers, ctx.timeout_ms) do
      {:ok, status, body} when status in 200..299 ->
        with {:ok, decoded} <- ensure_decoded_map(body) do
          windows = parse_claude_windows(decoded)

          if windows == [] do
            neutral_entry(:claude, format_plan_detail(plan, "Claude Code connected"), now)
          else
            build_subscription_entry(:claude, windows, plan, now)
          end
        else
          _ -> neutral_entry(:claude, "Usage unavailable", now)
        end

      {:ok, 401, _body} ->
        case claude_logged_in?(ctx) do
          false -> nil
          _ -> neutral_entry(:claude, "Session token refreshes on next Claude Code use", now)
        end

      {:ok, 429, _body} ->
        reuse_or_neutral(:claude, ctx, "Usage temporarily rate-limited", now)

      {:ok, _status, _body} ->
        reuse_or_neutral(:claude, ctx, "Usage unavailable", now)

      {:error, :timeout} ->
        reuse_or_neutral(:claude, ctx, "Usage check timed out", now)

      {:error, _reason} ->
        reuse_or_neutral(:claude, ctx, "Usage unavailable", now)
    end
  end

  defp check_claude_logged_in_fallback(ctx, now) do
    case claude_logged_in?(ctx) do
      true -> neutral_entry(:claude, "Signed in via Claude Code", now)
      _ -> nil
    end
  end

  defp claude_logged_in?(ctx) do
    case ctx.claude_logged_in_fun do
      fun when is_function(fun, 0) ->
        fun.()

      _ ->
        case LocalEnv.find_planner_executable("claude", ctx.start_opts) do
          nil ->
            false

          exec ->
            case run_cli_with_timeout(
                   exec,
                   ["auth", "status", "--json"],
                   min(ctx.timeout_ms, 2_000)
                 ) do
              {:ok, output} ->
                case Jason.decode(output) do
                  {:ok, %{"loggedIn" => true}} -> true
                  {:ok, %{"loggedIn" => false}} -> false
                  _ -> nil
                end

              _ ->
                nil
            end
        end
    end
  end

  defp default_read_claude_credentials(ctx) do
    get_env = Keyword.get(ctx.start_opts, :get_env, &System.get_env/1)
    os_type = Keyword.get(ctx.start_opts, :os_type, :os.type())

    from_keychain =
      if os_type == {:unix, :darwin} do
        read_claude_keychain(get_env, min(ctx.timeout_ms, 1_500))
      else
        :error
      end

    case from_keychain do
      {:ok, _} = ok -> ok
      _ -> read_claude_credentials_file(get_env)
    end
  end

  defp read_claude_keychain(get_env, timeout_ms) do
    service = claude_keychain_service(get_env)
    user = safe_get_env(get_env, "USER")

    arg_lists =
      if is_binary(user) and user != "" do
        [
          ["find-generic-password", "-s", service, "-a", user, "-w"],
          ["find-generic-password", "-s", service, "-w"]
        ]
      else
        [["find-generic-password", "-s", service, "-w"]]
      end

    Enum.find_value(arg_lists, :error, fn args ->
      case run_cli_with_timeout("/usr/bin/security", args, timeout_ms) do
        {:ok, output} ->
          case Jason.decode(String.trim(output)) do
            {:ok, %{"claudeAiOauth" => %{} = oauth}} -> {:ok, oauth}
            _ -> nil
          end

        _ ->
          nil
      end
    end)
  end

  defp read_claude_credentials_file(get_env) do
    home = safe_get_env(get_env, "HOME") || System.user_home() || ""
    config_dir = safe_get_env(get_env, "CLAUDE_CONFIG_DIR") || Path.join(home, ".claude")
    path = Path.join(config_dir, ".credentials.json")

    with {:ok, raw} <- File.read(path),
         {:ok, %{"claudeAiOauth" => %{} = oauth}} <- Jason.decode(raw) do
      {:ok, oauth}
    else
      _ -> :error
    end
  end

  defp read_fresh_claude_disk_cache(ctx, now) do
    # Never consult host disk cache when a test injects custom credentials or HTTP fetchers.
    if ctx.claude_creds_reader != nil or ctx.http_get != (&default_http_get/3) do
      :miss
    else
      get_env = Keyword.get(ctx.start_opts, :get_env, &System.get_env/1)
      os_type = Keyword.get(ctx.start_opts, :os_type, :os.type())
      home = safe_get_env(get_env, "HOME") || System.user_home() || ""

      cache_base =
        if os_type == {:unix, :darwin} do
          Path.join([home, "Library", "Caches"])
        else
          safe_get_env(get_env, "XDG_CACHE_HOME") || Path.join(home, ".cache")
        end

      service_slug =
        get_env
        |> claude_keychain_service()
        |> String.replace(~r/\W+/, "-")

      path = Path.join([cache_base, "agent-quota", "claude-#{service_slug}.json"])

      with {:ok, raw} <- File.read(path),
           {:ok,
            %{"status" => "ok", "fetched_at" => fetched_iso, "windows" => raw_windows} = data}
           when is_binary(fetched_iso) and is_list(raw_windows) <- Jason.decode(raw),
           {:ok, fetched_dt, _} <- DateTime.from_iso8601(fetched_iso),
           age_ms when age_ms >= 0 and age_ms < @claude_disk_cache_ttl_ms <-
             DateTime.diff(now, fetched_dt, :millisecond) do
        windows =
          Enum.flat_map(raw_windows, fn
            %{"name" => name, "used_percent" => used} = w
            when is_binary(name) and is_number(used) ->
              [%{name: name, used_percent: used, resets_at: parse_iso_datetime(w["resets_at"])}]

            _ ->
              []
          end)

        if windows != [], do: {:ok, windows, data["plan"]}, else: :miss
      else
        _ -> :miss
      end
    end
  end

  @doc false
  def claude_keychain_service(get_env \\ &System.get_env/1) do
    case safe_get_env(get_env, "CLAUDE_CONFIG_DIR") do
      nil ->
        "Claude Code-credentials"

      dir ->
        hash =
          dir
          |> :unicode.characters_to_nfc_binary()
          |> then(&:crypto.hash(:sha256, &1))
          |> Base.encode16(case: :lower)
          |> binary_part(0, 8)

        "Claude Code-credentials-#{hash}"
    end
  end

  @doc false
  def parse_claude_windows(%{"limits" => limits}) when is_list(limits) and limits != [] do
    limits
    |> Enum.filter(&(is_map(&1) and is_number(&1["percent"])))
    |> Enum.map(fn limit ->
      %{
        name: claude_limit_name(limit),
        used_percent: limit["percent"],
        resets_at: parse_iso_datetime(limit["resets_at"])
      }
    end)
  end

  def parse_claude_windows(%{} = body) do
    [
      {"five_hour", "session"},
      {"seven_day", "weekly"},
      {"seven_day_opus", "weekly_opus"},
      {"seven_day_sonnet", "weekly_sonnet"}
    ]
    |> Enum.flat_map(fn {key, name} ->
      case body[key] do
        %{"utilization" => util} = w when is_number(util) ->
          [%{name: name, used_percent: util, resets_at: parse_iso_datetime(w["resets_at"])}]

        _ ->
          []
      end
    end)
  end

  def parse_claude_windows(_), do: []

  defp claude_limit_name(%{"kind" => "session"}), do: "session"
  defp claude_limit_name(%{"kind" => "weekly_all"}), do: "weekly"

  defp claude_limit_name(%{"kind" => "weekly_scoped", "scope" => %{"model" => %{} = model}}) do
    model_name = model["display_name"] || model["id"]

    if is_binary(model_name) and model_name != "" do
      "weekly_" <> (model_name |> String.downcase() |> String.replace(~r/\W+/, "_"))
    else
      "weekly_scoped"
    end
  end

  defp claude_limit_name(%{"kind" => kind}) when is_binary(kind), do: kind
  defp claude_limit_name(_), do: "session"

  # --- Codex ---

  defp fetch_codex(ctx, now) do
    rpc_result =
      case ctx.codex_rpc_runner do
        fun when is_function(fun, 1) ->
          fun.(ctx.timeout_ms)

        fun when is_function(fun, 0) ->
          fun.()

        _ ->
          default_codex_rpc_runner(ctx)
      end

    case rpc_result do
      :not_installed ->
        nil

      :signed_out ->
        nil

      {:ok, %{} = result} ->
        {plan, windows} = parse_codex_rate_limits(result)

        if windows == [] do
          neutral_entry(:codex, format_plan_detail(plan, "Codex connected"), now)
        else
          build_subscription_entry(:codex, windows, plan, now)
        end

      {:error, :timeout} ->
        if codex_appears_authenticated?(ctx) do
          reuse_or_neutral(:codex, ctx, "Usage check timed out", now)
        else
          nil
        end

      {:error, _reason} ->
        if codex_appears_authenticated?(ctx) do
          reuse_or_neutral(:codex, ctx, "Usage unavailable", now)
        else
          nil
        end
    end
  end

  defp codex_appears_authenticated?(ctx) do
    Map.has_key?(ctx.previous_by_id, :codex) or codex_auth_file_present?(ctx)
  end

  defp codex_auth_file_present?(ctx) do
    get_env = Keyword.get(ctx.start_opts, :get_env, &System.get_env/1)
    home = safe_get_env(get_env, "HOME") || System.user_home() || ""
    codex_home = safe_get_env(get_env, "CODEX_HOME") || Path.join(home, ".codex")
    auth_path = Path.join(codex_home, "auth.json")

    case File.stat(auth_path) do
      {:ok, %File.Stat{size: size}} when size > 2 -> true
      _ -> false
    end
  end

  defp default_codex_rpc_runner(ctx) do
    case LocalEnv.find_planner_executable("codex", ctx.start_opts) do
      nil ->
        :not_installed

      exec_path ->
        run_codex_rate_limits_rpc(exec_path, ctx.timeout_ms)
    end
  end

  @doc false
  def run_codex_rate_limits_rpc(exec_path, timeout_ms \\ @default_timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms

    port =
      Port.open(
        {:spawn_executable, exec_path},
        [
          :binary,
          :exit_status,
          :use_stdio,
          {:args, ["-s", "read-only", "-a", "never", "app-server"]},
          {:cd, System.tmp_dir!()}
        ]
      )

    try do
      send_rpc(port, %{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "initialize",
        "params" => %{
          "clientInfo" => %{"name" => "factory-harness-ui", "version" => "1.0.0"}
        }
      })

      with {:ok, :initialized} <-
             await_rpc_match(port, "", deadline, fn
               %{"id" => 1} -> {:match, {:ok, :initialized}}
               _ -> :continue
             end) do
        send_rpc(port, %{"jsonrpc" => "2.0", "method" => "initialized"})
        send_rpc(port, %{"jsonrpc" => "2.0", "id" => 2, "method" => "account/rateLimits/read"})

        await_rpc_match(port, "", deadline, fn
          %{"id" => 2, "error" => %{} = err} ->
            msg = to_string(err["message"] || "")

            if Regex.match?(~r/authentication required|not authenticated|signed out/i, msg) do
              {:match, :signed_out}
            else
              {:match, {:error, :rpc_error}}
            end

          %{"id" => 2, "result" => %{} = result} ->
            {:match, {:ok, result}}

          %{"id" => 2} ->
            {:match, {:error, :unparseable}}

          _ ->
            :continue
        end)
      end
    after
      kill_port(port)
    end
  rescue
    _ -> {:error, :spawn_failed}
  end

  @doc false
  def parse_codex_rate_limits(%{"rateLimits" => %{} = limits}) do
    windows =
      [limits["primary"], limits["secondary"]]
      |> Enum.flat_map(fn
        %{"usedPercent" => used} = w when is_number(used) ->
          [
            %{
              name: codex_window_name(w["windowDurationMins"]),
              used_percent: used,
              resets_at: parse_unix_datetime(w["resetsAt"])
            }
          ]

        _ ->
          []
      end)

    {limits["planType"], windows}
  end

  def parse_codex_rate_limits(_), do: {nil, []}

  defp codex_window_name(300), do: "session"
  defp codex_window_name(10_080), do: "weekly"
  defp codex_window_name(mins) when is_integer(mins) and mins > 0, do: "#{mins}m"
  defp codex_window_name(_), do: "session"

  # --- OpenRouter ---

  defp fetch_openrouter(ctx, now) do
    case Credentials.get_secret(:openrouter, ctx.credentials_opts) do
      :error ->
        nil

      {:ok, secret, _source} ->
        headers = [
          {"authorization", "Bearer " <> Secret.expose(secret)},
          {"accept", "application/json"}
        ]

        try do
          results =
            [@openrouter_key_url, @openrouter_credits_url]
            |> Task.async_stream(
              fn url -> ctx.http_get.(url, headers, ctx.timeout_ms) end,
              timeout: ctx.timeout_ms + 500,
              max_concurrency: 2,
              on_timeout: :kill_task
            )
            |> Enum.map(fn
              {:ok, res} -> res
              {:exit, _} -> {:error, :timeout}
            end)

          [key_res, credits_res] = results
          build_openrouter_entry(key_res, credits_res, now)
        rescue
          error ->
            Logger.debug(
              "ProviderUsage openrouter fetch error: #{sanitize_error(Exception.message(error))}"
            )

            neutral_entry(:openrouter, "Balance unavailable", now)
        end
    end
  end

  defp build_openrouter_entry(key_res, credits_res, now) do
    key_data = extract_ok_data(key_res)
    credits_data = extract_ok_data(credits_res)

    cond do
      key_data == nil and credits_data == nil ->
        detail =
          if match?({:ok, 401, _}, key_res) or match?({:ok, 401, _}, credits_res) do
            "API key rejected"
          else
            "Balance unavailable"
          end

        neutral_entry(:openrouter, detail, now)

      true ->
        # Only /api/v1/credits reports prepaid account balance; key limit_remaining is a key spending cap, not account credit.
        balance_usd =
          if is_map(credits_data) and is_number(credits_data["total_credits"]) and
               is_number(credits_data["total_usage"]) do
            max(credits_data["total_credits"] - credits_data["total_usage"], 0.0) * 1.0
          else
            nil
          end

        weekly_spend = parse_number(key_data && key_data["usage_weekly"])
        monthly_spend = parse_number(key_data && key_data["usage_monthly"])
        lifetime_spend = parse_number(key_data && key_data["usage"])

        build_prepaid_entry(
          :openrouter,
          balance_usd,
          %{
            weekly_spend: weekly_spend,
            monthly_spend: monthly_spend,
            lifetime_spend: lifetime_spend
          },
          now
        )
    end
  end

  # --- DeepSeek ---

  defp fetch_deepseek(ctx, now) do
    case Credentials.get_secret(:deepseek, ctx.credentials_opts) do
      :error ->
        nil

      {:ok, secret, _source} ->
        headers = [
          {"authorization", "Bearer " <> Secret.expose(secret)},
          {"accept", "application/json"}
        ]

        try do
          case ctx.http_get.(@deepseek_balance_url, headers, ctx.timeout_ms) do
            {:ok, status, body} when status in 200..299 ->
              case ensure_decoded_map(body) do
                {:ok, decoded} -> build_deepseek_entry(decoded, now)
                _ -> neutral_entry(:deepseek, "Balance unavailable", now)
              end

            {:ok, 401, _body} ->
              neutral_entry(:deepseek, "API key rejected", now)

            _ ->
              neutral_entry(:deepseek, "Balance unavailable", now)
          end
        rescue
          error ->
            Logger.debug(
              "ProviderUsage deepseek fetch error: #{sanitize_error(Exception.message(error))}"
            )

            neutral_entry(:deepseek, "Balance unavailable", now)
        end
    end
  end

  defp build_deepseek_entry(%{} = body, now) do
    available? = body["is_available"] != false
    infos = if is_list(body["balance_infos"]), do: body["balance_infos"], else: []

    chosen =
      Enum.find(infos, &(is_map(&1) and &1["currency"] == "USD")) ||
        Enum.find(infos, &(is_map(&1) and parse_number(&1["total_balance"]) != nil))

    case chosen do
      %{} = info ->
        currency = info["currency"] || "USD"
        total = parse_number(info["total_balance"])
        paid = parse_number(info["topped_up_balance"])
        granted = parse_number(info["granted_balance"])

        if total == nil do
          neutral_entry(:deepseek, "Balance unavailable", now)
        else
          # Approximate USD equivalent for health thresholds when DeepSeek reports CNY.
          usd_equiv = if currency == "CNY", do: total / 7.2, else: total
          health = if available?, do: classify_credit_health(usd_equiv), else: :low
          headline = format_currency(total, currency) <> " credit"

          detail =
            cond do
              not available? ->
                "API balance depleted"

              is_number(paid) and is_number(granted) and granted > 0 ->
                "Paid #{format_currency(paid, currency)} · Granted #{format_currency(granted, currency)}"

              true ->
                "Prepaid balance"
            end

          meta = Map.fetch!(@provider_meta, :deepseek)

          %Entry{
            id: :deepseek,
            short_label: meta.short_label,
            label: meta.label,
            health: health,
            percent_remaining: nil,
            headline: headline,
            detail: detail,
            updated_at: now
          }
        end

      nil ->
        neutral_entry(:deepseek, "Balance unavailable", now)
    end
  end

  # --- Entry builders & formatting ---

  defp build_subscription_entry(id, windows, plan, now) do
    meta = Map.fetch!(@provider_meta, id)

    normalized =
      windows
      |> Enum.flat_map(fn
        %{name: name, used_percent: used} = w when is_number(used) ->
          remaining = used |> then(&(100 - &1)) |> round() |> max(0) |> min(100)
          [%{name: to_string(name), remaining: remaining, resets_at: Map.get(w, :resets_at)}]

        _ ->
          []
      end)

    case normalized do
      [] ->
        neutral_entry(id, format_plan_detail(plan, "#{meta.label} connected"), now)

      list ->
        min_win = Enum.min_by(list, & &1.remaining)
        session_win = Enum.find(list, &(&1.name == "session"))
        weekly_win = Enum.find(list, &(&1.name == "weekly"))

        # Health always reflects the most constrained window so low weekly caps aren't masked.
        health = classify_percent_health(min_win.remaining)

        featured =
          if min_win.remaining < 50 do
            min_win
          else
            session_win || weekly_win || min_win
          end

        detail = format_subscription_detail(featured, session_win, weekly_win, now)

        %Entry{
          id: id,
          short_label: meta.short_label,
          label: meta.label,
          health: health,
          percent_remaining: featured.remaining,
          headline: "#{featured.remaining}% left",
          detail: detail,
          updated_at: now
        }
    end
  end

  defp format_subscription_detail(featured, session_win, weekly_win, now) do
    cond do
      featured.name == "session" ->
        primary_part = format_window_reset("5h session", featured.resets_at, now)

        if weekly_win do
          "#{primary_part} · Weekly #{weekly_win.remaining}% left"
        else
          primary_part
        end

      featured.name == "weekly" ->
        weekly_part = format_window_reset("Weekly", featured.resets_at, now)

        if session_win do
          "Session #{session_win.remaining}% left · #{weekly_part}"
        else
          weekly_part
        end

      true ->
        label = humanize_window_name(featured.name)
        primary_part = format_window_reset(label, featured.resets_at, now)

        if is_map(session_win) and session_win.name != featured.name do
          "Session #{session_win.remaining}% left · #{primary_part}"
        else
          primary_part
        end
    end
  end

  defp format_window_reset(label, %DateTime{} = resets_at, now) do
    case format_relative_reset(resets_at, now) do
      nil -> label
      rel -> "#{label} resets #{rel}"
    end
  end

  defp format_window_reset(label, _resets_at, _now), do: label

  @doc false
  def format_relative_reset(%DateTime{} = resets_at, %DateTime{} = now) do
    diff_sec = DateTime.diff(resets_at, now, :second)

    cond do
      diff_sec <= 0 ->
        "soon"

      diff_sec < 60 ->
        "in <1m"

      true ->
        total_mins = div(diff_sec + 30, 60)
        days = div(total_mins, 1440)
        hours = div(rem(total_mins, 1440), 60)
        mins = rem(total_mins, 60)

        cond do
          days > 0 and hours > 0 -> "in #{days}d #{hours}h"
          days > 0 -> "in #{days}d"
          hours > 0 and mins > 0 -> "in #{hours}h #{mins}m"
          hours > 0 -> "in #{hours}h"
          true -> "in #{mins}m"
        end
    end
  end

  def format_relative_reset(_, _), do: nil

  defp humanize_window_name("weekly_" <> model) do
    "Weekly (" <> (model |> String.replace("_", " ") |> String.capitalize()) <> ")"
  end

  defp humanize_window_name(name), do: String.capitalize(name)

  defp build_prepaid_entry(id, nil, data, now) do
    weekly = Map.get(data, :weekly_spend)
    monthly = Map.get(data, :monthly_spend)
    lifetime = Map.get(data, :lifetime_spend)

    detail =
      cond do
        is_number(weekly) -> "$#{format_usd(weekly)} spent this week"
        is_number(monthly) -> "$#{format_usd(monthly)} spent this month"
        is_number(lifetime) -> "$#{format_usd(lifetime)} total spend"
        true -> "API key connected"
      end

    neutral_entry(id, detail, now)
  end

  defp build_prepaid_entry(id, balance_usd, data, now) when is_number(balance_usd) do
    meta = Map.fetch!(@provider_meta, id)
    weekly = Map.get(data, :weekly_spend)
    monthly = Map.get(data, :monthly_spend)

    detail =
      cond do
        is_number(weekly) -> "$#{format_usd(weekly)} spent this week · Prepaid balance"
        is_number(monthly) -> "$#{format_usd(monthly)} spent this month · Prepaid balance"
        true -> "Prepaid balance"
      end

    %Entry{
      id: id,
      short_label: meta.short_label,
      label: meta.label,
      health: classify_credit_health(balance_usd),
      percent_remaining: nil,
      headline: "$#{format_usd(balance_usd)} credit",
      detail: detail,
      updated_at: now
    }
  end

  defp neutral_entry(id, detail, now) do
    meta = Map.fetch!(@provider_meta, id)

    %Entry{
      id: id,
      short_label: meta.short_label,
      label: meta.label,
      health: :neutral,
      percent_remaining: nil,
      headline: "Connected",
      detail: detail,
      updated_at: now
    }
  end

  # Degrade cleanly to neutral on refresh failure rather than re-stamping stale percentages or
  # stale relative reset strings with a fresh snapshot timestamp.
  defp reuse_or_neutral(id, _ctx, fallback_detail, now) do
    neutral_entry(id, fallback_detail, now)
  end

  defp format_plan_detail(plan, _fallback) when is_binary(plan) and plan != "" do
    String.capitalize(plan) <> " plan"
  end

  defp format_plan_detail(_, fallback), do: fallback

  defp format_currency(amount, "USD"), do: "$" <> format_usd(amount)
  defp format_currency(amount, currency), do: "#{format_usd(amount)} #{currency}"

  defp format_usd(value) when is_number(value) do
    :erlang.float_to_binary(value * 1.0, decimals: 2)
  end

  # --- HTTP & CLI transport helpers ---

  defp default_http_get(url, headers, timeout_ms) do
    _ = Application.ensure_all_started(:inets)
    _ = Application.ensure_all_started(:ssl)

    charlist_headers =
      Enum.map(headers, fn {k, v} -> {String.to_charlist(k), String.to_charlist(v)} end)

    http_opts = [
      autoredirect: true,
      timeout: timeout_ms,
      connect_timeout: min(timeout_ms, 3_000),
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        customize_hostname_check: [
          match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
        ]
      ]
    ]

    case :httpc.request(
           :get,
           {String.to_charlist(url), charlist_headers},
           http_opts,
           body_format: :binary
         ) do
      {:ok, {{_, status, _}, _, body}} ->
        {:ok, status, body}

      {:error, :timeout} ->
        {:error, :timeout}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp run_cli_with_timeout(exec_path, args, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms

    port =
      Port.open(
        {:spawn_executable, exec_path},
        [:binary, :exit_status, :stderr_to_stdout, :use_stdio, {:args, args}]
      )

    try do
      collect_port_output(port, "", deadline)
    after
      kill_port(port)
    end
  rescue
    _ -> {:error, :spawn_failed}
  end

  defp collect_port_output(port, acc, deadline) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining <= 0 do
      {:error, :timeout}
    else
      receive do
        {^port, {:data, chunk}} ->
          collect_port_output(port, acc <> chunk, deadline)

        {^port, {:exit_status, 0}} ->
          {:ok, acc}

        {^port, {:exit_status, code}} ->
          {:error, {:exit_status, code}}
      after
        remaining ->
          {:error, :timeout}
      end
    end
  end

  defp await_rpc_match(port, buffer, deadline, matcher) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining <= 0 do
      {:error, :timeout}
    else
      receive do
        {^port, {:data, chunk}} ->
          {partial, lines} = (buffer <> chunk) |> String.split("\n") |> List.pop_at(-1)

          case scan_rpc_lines(lines, matcher) do
            {:match, value} -> value
            :continue -> await_rpc_match(port, partial, deadline, matcher)
          end

        {^port, {:exit_status, _code}} ->
          case scan_rpc_lines([buffer], matcher) do
            {:match, value} -> value
            :continue -> {:error, :exited_early}
          end
      after
        remaining ->
          {:error, :timeout}
      end
    end
  end

  defp scan_rpc_lines(lines, matcher) do
    Enum.find_value(lines, :continue, fn line ->
      case Jason.decode(String.trim(line)) do
        {:ok, %{} = decoded} ->
          case matcher.(decoded) do
            {:match, val} -> {:match, val}
            :continue -> nil
          end

        _ ->
          nil
      end
    end)
  end

  defp send_rpc(port, message) do
    Port.command(port, Jason.encode!(message) <> "\n")
  end

  defp kill_port(port) when is_port(port) do
    os_pid =
      case Port.info(port, :os_pid) do
        {:os_pid, pid} -> pid
        _ -> nil
      end

    if is_integer(os_pid), do: kill_os_pid(os_pid, "TERM")

    try do
      Port.close(port)
    catch
      _, _ -> :ok
    end

    if is_integer(os_pid), do: kill_os_pid(os_pid, "KILL")
    :ok
  end

  defp kill_port(_), do: :ok

  defp kill_os_pid(pid, signal) do
    System.cmd("kill", ["-" <> signal, Integer.to_string(pid)], stderr_to_stdout: true)
    :ok
  rescue
    _ -> :ok
  end

  # --- Utility helpers ---

  defp snapshot_from_table(table) do
    if table != nil and :ets.whereis(table) != :undefined do
      case :ets.lookup(table, :snapshot) do
        [{:snapshot, snap}] -> snap
        _ -> default_snapshot()
      end
    else
      default_snapshot()
    end
  rescue
    _ -> default_snapshot()
  end

  defp default_table(name) when is_atom(name), do: name
  defp default_table(_), do: __MODULE__

  defp app_config do
    case Application.get_env(:factory_harness_ui, :provider_usage, []) do
      opts when is_list(opts) -> opts
      _ -> []
    end
  end

  defp schedule_tick(interval) when is_integer(interval) and interval > 0 do
    Process.send_after(self(), :refresh_tick, interval)
  end

  defp schedule_tick(_), do: nil

  defp broadcast(pubsub, topic, message) do
    Phoenix.PubSub.broadcast(pubsub, topic, message)
  rescue
    _ -> :ok
  end

  defp normalize_fetchers(nil), do: %{}

  defp normalize_fetchers(%{} = map) do
    Enum.reduce(map, %{}, fn {k, v}, acc ->
      case normalize_provider_id(k) do
        nil -> acc
        id -> Map.put(acc, id, v)
      end
    end)
  end

  defp normalize_fetchers(_), do: %{}

  defp normalize_provider_id(id) when id in @provider_order, do: id
  defp normalize_provider_id("claude"), do: :claude
  defp normalize_provider_id("codex"), do: :codex
  defp normalize_provider_id("openrouter"), do: :openrouter
  defp normalize_provider_id("deepseek"), do: :deepseek
  defp normalize_provider_id(_), do: nil

  defp extract_ok_data({:ok, status, body}) when status in 200..299 do
    case ensure_decoded_map(body) do
      {:ok, %{"data" => %{} = data}} -> data
      {:ok, %{} = data} -> data
      _ -> nil
    end
  end

  defp extract_ok_data(_), do: nil

  defp ensure_decoded_map(%{} = map), do: {:ok, map}

  defp ensure_decoded_map(bin) when is_binary(bin) do
    case Jason.decode(bin) do
      {:ok, %{} = decoded} -> {:ok, decoded}
      _ -> {:error, :invalid_json}
    end
  end

  defp ensure_decoded_map(_), do: {:error, :invalid_json}

  defp parse_number(v) when is_number(v), do: v * 1.0

  defp parse_number(v) when is_binary(v) do
    case Float.parse(String.trim(v)) do
      {f, ""} -> f
      _ -> nil
    end
  end

  defp parse_number(_), do: nil

  defp parse_iso_datetime(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _offset} -> dt
      _ -> nil
    end
  end

  defp parse_iso_datetime(%DateTime{} = dt), do: dt
  defp parse_iso_datetime(_), do: nil

  defp parse_unix_datetime(ts) when is_integer(ts) and ts > 0 do
    case DateTime.from_unix(ts) do
      {:ok, dt} -> dt
      _ -> nil
    end
  end

  defp parse_unix_datetime(_), do: nil

  defp safe_get_env(get_env, key) do
    case get_env.(key) do
      val when is_binary(val) ->
        trimmed = String.trim(val)
        if trimmed == "", do: nil, else: trimmed

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  defp sanitize_error(msg) when is_binary(msg) do
    msg
    |> String.replace(~r/Bearer\s+\S+/i, "Bearer [REDACTED]")
    |> String.replace(~r/sk-[A-Za-z0-9_-]{8,}/, "[REDACTED]")
    |> String.slice(0, 160)
  end

  defp sanitize_error(_), do: "error"
end
