defmodule FactoryHarnessUiWeb.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  import other functionality to make it easier
  to build common data structures and query the data layer.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use FactoryHarnessUiWeb.ConnCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      # The default endpoint for testing
      @endpoint FactoryHarnessUiWeb.Endpoint

      use FactoryHarnessUiWeb, :verified_routes

      # Import conveniences for testing with connections
      import Plug.Conn
      import Phoenix.ConnTest
      import FactoryHarnessUiWeb.ConnCase
    end
  end

  @doc "Keep explicit Accounts rescans offline in synchronous LiveView tests."
  def stub_account_catalog do
    previous = Application.fetch_env(:factory_harness_ui, :model_catalog_sources)

    sources =
      Map.new(~w(claude codex agy), &{&1, fn -> :not_installed end})
      |> Map.merge(%{
        "openrouter" => fn -> {:error, :offline} end,
        "opencode_go" => fn -> {:error, :offline} end,
        "recommendations" => fn -> {:error, :offline} end,
        "registered_providers" => fn -> [] end
      })

    Application.put_env(:factory_harness_ui, :model_catalog_sources, sources)

    ExUnit.Callbacks.on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:factory_harness_ui, :model_catalog_sources, value)
        :error -> Application.delete_env(:factory_harness_ui, :model_catalog_sources)
      end
    end)
  end

  setup tags do
    FactoryHarnessUi.DataCase.setup_sandbox(tags)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end
end
