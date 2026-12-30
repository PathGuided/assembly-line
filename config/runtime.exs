import Config

alias FactoryHarnessUi.RuntimeConfig

# Zero-env local-first configuration. Every setting has a safe local default;
# environment variables remain optional overrides only.

if url = System.get_env("PATHGUIDED_URL") do
  case URI.new(url) do
    {:ok, %URI{scheme: scheme, host: host, path: path, query: nil, fragment: nil, userinfo: nil}}
    when path in [nil, ""] and is_binary(host) and
           (scheme == "https" or (scheme == "http" and host == "127.0.0.1")) ->
      config :factory_harness_ui, :pathguided_url, url

    _ ->
      raise ArgumentError, "PATHGUIDED_URL must be an HTTPS origin or an HTTP loopback origin"
  end
end

if config_env() != :test do
  state_dir = RuntimeConfig.ensure_state_dir!()
  port = RuntimeConfig.resolve_loopback_port()
  host = RuntimeConfig.prod_host()

  config :factory_harness_ui, state_dir: state_dir

  check_origins =
    Enum.uniq([
      "http://127.0.0.1:#{port}",
      "http://localhost:#{port}",
      "http://#{host}:#{port}"
    ])

  config :factory_harness_ui, FactoryHarnessUiWeb.Endpoint,
    http: [ip: {127, 0, 0, 1}, port: port],
    url: [host: host, port: port, scheme: "http"],
    check_origin: check_origins
end

if config_env() == :dev do
  if System.get_env("PHX_SERVER") in ["true", "1", "yes"] do
    config :factory_harness_ui, FactoryHarnessUiWeb.Endpoint, server: true
  end

  if RuntimeConfig.dev_reload_enabled?() do
    config :factory_harness_ui, FactoryHarnessUiWeb.Endpoint,
      live_reload: [
        web_console_logger: true,
        patterns: [
          ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
          ~r"priv/gettext/.*\.po$"E,
          ~r"lib/factory_harness_ui_web/router\.ex$"E,
          ~r"lib/factory_harness_ui_web/(controllers|live|components)/.*\.(ex|heex)$"E
        ]
      ]
  end
end

if config_env() == :prod do
  state_dir = RuntimeConfig.ensure_state_dir!()
  database_path = RuntimeConfig.default_database_path(state_dir: state_dir)
  secret_key_base = RuntimeConfig.ensure_secret_key_base(state_dir: state_dir)
  server? = RuntimeConfig.prod_server_enabled?()
  pool_size = String.to_integer(System.get_env("POOL_SIZE") || "5")

  config :factory_harness_ui, FactoryHarnessUi.Repo,
    database: database_path,
    pool_size: pool_size,
    busy_timeout: 5_000

  config :factory_harness_ui, FactoryHarnessUiWeb.Endpoint,
    server: server?,
    secret_key_base: secret_key_base
end

if config_env() != :test do
  config :factory_harness_ui, :local_search,
    poll_ms: max(1_000, String.to_integer(System.get_env("LOCAL_SEARCH_POLL_MS", "15000")))
end
