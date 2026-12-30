import Config

# Automatically run SQLite migrations on boot in prod (both `mix phx.server` and releases)
config :factory_harness_ui, run_migrations: true

# Serve digested static assets when present (generated via `mix assets.deploy`)
config :factory_harness_ui, FactoryHarnessUiWeb.Endpoint,
  cache_static_manifest: "priv/static/cache_manifest.json"

# Exclude local loopback hosts from SSL redirect (local-first 127.0.0.1 app)
config :factory_harness_ui, FactoryHarnessUiWeb.Endpoint,
  force_ssl: [
    rewrite_on: [:x_forwarded_proto],
    exclude: [
      hosts: ["localhost", "127.0.0.1"]
    ]
  ]

# Do not print debug messages in production
config :logger, level: :info
