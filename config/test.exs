import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :factory_harness_ui, FactoryHarnessUi.Repo,
  database: Path.expand("../factory_harness_ui_test.db", __DIR__),
  pool_size: 5,
  pool: Ecto.Adapters.SQL.Sandbox

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :factory_harness_ui, FactoryHarnessUiWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "azoC4/W0WQo8i6KfFgJsk9sYVgCfimTwqP6yhpZn95bRbhs3DzzyU/5jqKt3gszT",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# Keep filesystem, credentials, and external probes isolated during tests
# Model catalog never probes real CLIs automatically during tests; tests
# inject fake sources and trigger refreshes explicitly.
config :factory_harness_ui, :model_catalog, auto_refresh: false

config :factory_harness_ui, :provider_usage,
  auto_refresh: false,
  refresh_on_mount: false,
  offline: true

config :factory_harness_ui, :search, auto_index: false

config :factory_harness_ui,
  state_dir: Path.join(System.tmp_dir!(), "factory_harness_ui_test_state"),
  credentials_dir: Path.join(System.tmp_dir!(), "assembly_line_test_credentials"),
  credential_store:
    {:local_file, Path.join(System.tmp_dir!(), "factory_harness_ui_test_credentials.json")},
  # Never fall back to a real utility request when a test removes its HTTP stub.
  utility_offline: true,
  local_env_probe_github: false,
  run_migrations: false,
  reconcile_on_boot: false,
  reattach_live_on_reconcile: false,
  auto_plan_verification: false
