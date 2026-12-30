defmodule FactoryHarnessUi.Repo do
  use Ecto.Repo,
    otp_app: :factory_harness_ui,
    adapter: Ecto.Adapters.SQLite3
end
