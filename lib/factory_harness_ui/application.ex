defmodule FactoryHarnessUi.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  alias FactoryHarnessUi.RuntimeConfig

  @impl true
  def start(_type, _args) do
    state_dir =
      Application.get_env(:factory_harness_ui, :state_dir) ||
        RuntimeConfig.default_state_dir()

    RuntimeConfig.ensure_state_dir!(state_dir)

    children =
      [
        FactoryHarnessUiWeb.Telemetry,
        FactoryHarnessUi.Repo,
        {Ecto.Migrator,
         repos: Application.fetch_env!(:factory_harness_ui, :ecto_repos), skip: skip_migrations?()},
        {Phoenix.PubSub, name: FactoryHarnessUi.PubSub},
        Supervisor.child_spec({FactoryHarnessUi.Search.Supervisor, []}, restart: :temporary),
        FactoryHarnessUi.ModelCatalog,
        FactoryHarnessUi.ProviderUsage,
        FactoryHarnessUi.CloudAuth,
        FactoryHarnessUi.Sync.Supervisor,
        FactoryHarnessUi.FrozenData.Runtime,
        FactoryHarnessUi.Runtime.InferenceLease,
        FactoryHarnessUi.UserTools.Gateway,
        FactoryHarnessUi.Proactive.Scheduler,
        {DynamicSupervisor,
         strategy: :one_for_one, name: FactoryHarnessUi.Runtime.EgressProxy.Supervisor},
        {Registry, keys: :unique, name: FactoryHarnessUi.RunRegistry},
        {DynamicSupervisor, strategy: :one_for_one, name: FactoryHarnessUi.RunSupervisor}
      ] ++
        reconciler_children() ++
        [
          # Start to serve requests, typically the last entry
          FactoryHarnessUiWeb.Endpoint
        ] ++ local_search_children()

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: FactoryHarnessUi.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    FactoryHarnessUiWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  defp local_search_children do
    if Phoenix.Endpoint.server?(:factory_harness_ui, FactoryHarnessUiWeb.Endpoint) do
      [
        {FactoryHarnessUi.LocalSearch.Settings, []},
        FactoryHarnessUi.Architecture.Maintenance,
        FactoryHarnessUi.Journeys.Maintenance
      ]
    else
      []
    end
  end

  defp reconciler_children do
    if Application.get_env(:factory_harness_ui, :reconcile_on_boot, true) do
      [{FactoryHarnessUi.Runtime.Reconciler, []}]
    else
      []
    end
  end

  defp skip_migrations?() do
    not (Application.get_env(:factory_harness_ui, :run_migrations, false) or
           System.get_env("RELEASE_NAME") != nil)
  end
end
