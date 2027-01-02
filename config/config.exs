# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :factory_harness_ui,
  ecto_repos: [FactoryHarnessUi.Repo],
  generators: [timestamp_type: :utc_datetime]

# Configure the endpoint
config :factory_harness_ui, FactoryHarnessUiWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: FactoryHarnessUiWeb.ErrorHTML, json: FactoryHarnessUiWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: FactoryHarnessUi.PubSub,
  live_view: [signing_salt: "6P1HPvnU"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  factory_harness_ui: [
    args:
      ~w(js/app.js js/design_frame_bridge.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --external:/voice/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ],
  # Only these vendor profiles need assets/node_modules. App builds import
  # the committed bundles, including in offline releases.
  codemirror_vendor: [
    args:
      ~w(vendor/codemirror.entry.mjs --bundle --format=esm --minify --legal-comments=inline --supported:template-literal=false --platform=browser --target=es2022 --outfile=vendor/codemirror.mjs),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../assets/node_modules", __DIR__)]}
  ],
  tiptap_vendor: [
    args:
      ~w(vendor/tiptap.entry.mjs --bundle --format=esm --platform=browser --target=es2022 --outfile=vendor/tiptap.mjs),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../assets/node_modules", __DIR__)]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.3",
  factory_harness_ui: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# LiveView logs form event parameters in development.
config :phoenix, :filter_parameters, [
  "password",
  "token",
  "secret",
  "storage_state",
  "profile_pixels"
]

# Local semantic and keyword search settings, read at call time.
config :factory_harness_ui, :search,
  auto_index: true,
  window_ms: 2_000

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
