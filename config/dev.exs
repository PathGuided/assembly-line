import Config

dev_reload? = System.get_env("DEV_RELOAD") in ["true", "1", "yes"]

# Configure your database
config :factory_harness_ui, FactoryHarnessUi.Repo,
  database: Path.expand("../factory_harness_ui_dev.db", __DIR__),
  pool_size: 5,
  stacktrace: true,
  show_sensitive_data_on_connection_error: true

# Disable hot-reloading by default so LiveView state and form drafts are never
# wiped when editing or self-hosting. Opt in explicitly with DEV_RELOAD=true.
config :factory_harness_ui, FactoryHarnessUiWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}],
  code_reloader: dev_reload?,
  debug_errors: true,
  secret_key_base: "/iKP841tifLH6rgR5qLAOYs1vxsOcjfccZxG3Uz0owdFfTPXrQsq8Hj1jXMnQWtG",
  watchers:
    if(dev_reload?,
      do: [
        esbuild:
          {Esbuild, :install_and_run, [:factory_harness_ui, ~w(--sourcemap=inline --watch)]},
        tailwind: {Tailwind, :install_and_run, [:factory_harness_ui, ~w(--watch)]}
      ],
      else: []
    )

# Enable dev routes for dashboard and mailbox
config :factory_harness_ui, dev_routes: true

# Do not include metadata nor timestamps in development logs
config :logger, :default_formatter, format: "[$level] $message\n"

# Set a higher stacktrace during development. Avoid configuring such
# in production as building large stacktraces may be expensive.
config :phoenix, :stacktrace_depth, 20

# Initialize plugs at runtime for faster development compilation
config :phoenix, :plug_init_mode, :runtime

config :phoenix_live_view,
  # Include debug annotations and locations in rendered markup.
  # Changing this configuration will require mix clean and a full recompile.
  debug_heex_annotations: true,
  debug_attributes: true,
  # Enable helpful, but potentially expensive runtime checks
  enable_expensive_runtime_checks: true
