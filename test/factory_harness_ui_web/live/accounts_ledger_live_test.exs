defmodule FactoryHarnessUiWeb.AccountsLedgerLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Credentials, Workspaces}

  setup do
    tmp = Path.join(System.tmp_dir!(), "accounts-ledger-" <> Ecto.UUID.generate())
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf!(tmp) end)

    prev_cred = Application.fetch_env(:factory_harness_ui, :credentials_opts)
    prev_env = Application.fetch_env(:factory_harness_ui, :local_env_opts)

    cred_opts = [
      credential_store: {:local_file, Path.join(tmp, "creds.json")},
      pi_auth_path: Path.join(tmp, "missing_pi_auth.json"),
      pi_models_path: Path.join(tmp, "missing_pi_models.json"),
      get_env: fn _ -> nil end
    ]

    env_opts = [
      probe_github: false,
      executable_file?: fn _ -> false end,
      find_executable: fn _ -> nil end
    ]

    Application.put_env(:factory_harness_ui, :credentials_opts, cred_opts)
    Application.put_env(:factory_harness_ui, :local_env_opts, env_opts)

    on_exit(fn ->
      case prev_cred do
        {:ok, value} -> Application.put_env(:factory_harness_ui, :credentials_opts, value)
        :error -> Application.delete_env(:factory_harness_ui, :credentials_opts)
      end

      case prev_env do
        {:ok, value} -> Application.put_env(:factory_harness_ui, :local_env_opts, value)
        :error -> Application.delete_env(:factory_harness_ui, :local_env_opts)
      end
    end)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Accounts Test", repo_paths: [tmp]})

    %{ws: ws, cred_opts: cred_opts}
  end

  test "renders Concept B connections ledger, filter tabs, blank slates, and switches setup inspector",
       %{conn: conn, ws: ws} do
    {:ok, view, _html} = live(conn, ~p"/accounts?workspace_id=#{ws.id}")
    html = render_async(view)

    assert has_element?(view, "#accounts-view")
    assert has_element?(view, "#accounts-ledger")
    assert has_element?(view, "#accounts-inspector")
    assert has_element?(view, "#accounts-onboarding-banner")
    assert html =~ "Build &amp; Review (API Keys)"
    assert html =~ "Plan (Local CLIs)"
    assert html =~ "Ship &amp; Team Sync"

    # Empty Connected filter renders a welcoming blank slate with 1-click reset
    view |> element("#accounts-filter-connected") |> render_click()
    assert has_element?(view, "#accounts-ledger-empty", "No connections active yet")
    view |> element("#accounts-reset-filter-btn") |> render_click()
    assert has_element?(view, "#credential-row-openrouter")

    # Switch inspector to GitHub CLI (local mode blank slate)
    view
    |> element("#account-row-github button[phx-click='select_account_connection']")
    |> render_click()

    assert view |> element("#accounts-inspector") |> render() =~ "GitHub CLI is not signed in"

    # Switch inspector to PathGuided Cloud (signed-out blank slate)
    view
    |> element("#account-row-cloud button[phx-click='select_account_connection']")
    |> render_click()

    assert view |> element("#accounts-inspector") |> render() =~ "PathGuided Cloud"

    # Filter ledger to Not connected
    view |> element("#accounts-filter-needs_setup") |> render_click()
    assert has_element?(view, "#credential-row-openrouter")

    # Rescan sets inline rescanned badge
    view |> element("#accounts-rescan-btn") |> render_click()
    assert has_element?(view, "#accounts-rescanned-badge", "Rescanned")
  end

  test "saves and removes provider API key directly from the right-hand setup inspector", %{
    conn: conn,
    ws: ws,
    cred_opts: cred_opts
  } do
    {:ok, view, _html} = live(conn, ~p"/accounts?workspace_id=#{ws.id}")
    render_async(view)

    view
    |> element("#credential-row-openrouter button[phx-click='select_account_connection']")
    |> render_click()

    view |> element("#inspector-edit-cred-btn") |> render_click()
    assert has_element?(view, "#credential-form-openrouter")

    secret = "sk-or-v1-test-key-9988"

    view
    |> form("#credential-form-openrouter", credential: %{secret: secret})
    |> render_submit()

    after_save = render_async(view)
    assert after_save =~ "…9988"
    refute after_save =~ secret
    refute has_element?(view, "#accounts-onboarding-banner")
    assert {:ok, ^secret, :local_file} = Credentials.get_key(:openrouter, cred_opts)

    view |> element("#inspector-delete-cred-btn") |> render_click()
    render_async(view)
    assert :error = Credentials.get_key(:openrouter, cred_opts)
    assert has_element?(view, "#accounts-onboarding-banner")
  end
end
