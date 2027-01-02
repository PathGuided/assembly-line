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

  test "filtering out the current provider clears editing and removes its actions", %{
    conn: conn,
    ws: ws
  } do
    {:ok, view, _} = live(conn, ~p"/accounts?workspace_id=#{ws.id}")
    render_async(view)
    view |> element("#inspector-edit-cred-btn") |> render_click()
    view |> element("#accounts-filter-connected") |> render_click()
    refute has_element?(view, "#accounts-inspector [phx-click=edit_credential]")
    refute has_element?(view, "#credential-form-openrouter")
    view |> element("#accounts-reset-filter-btn") |> render_click()
    refute has_element?(view, "#credential-form-openrouter")

    view
    |> element("#credential-row-opencode_go button[phx-click=select_account_connection]")
    |> render_click()

    view |> element("#inspector-edit-cred-btn") |> render_click()
    assert has_element?(view, "#credential-form-opencode_go")
  end

  test "rescan stays busy until the last account probe completes", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/accounts")
    render_async(view)
    parent = self()

    lookup = fn
      "gh" ->
        send(parent, {:probe, self()})

        receive do
          :finish -> nil
        after
          3000 -> exit(:probe_timeout)
        end

      _ ->
        nil
    end

    Application.put_env(:factory_harness_ui, :local_env_opts,
      probe_github: true,
      executable_file?: fn _ -> false end,
      find_executable: lookup
    )

    stub_account_catalog()
    view |> element("#accounts-rescan-btn") |> render_click()
    assert_receive {:probe, pid}, 2000
    assert has_element?(view, "#accounts-rescan-btn[disabled][aria-busy=true]")
    refute has_element?(view, "#accounts-rescanned-badge")
    send(pid, :finish)
    render_async(view)
    assert has_element?(view, "#accounts-rescanned-badge")
    refute has_element?(view, "#accounts-rescan-btn[disabled]")
  end

  test "Cloud return selects sign-in, and switching rows preserves the runner component until sign-out",
       %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/accounts?connection=cloud")
    render_async(view)
    assert has_element?(view, "#accounts-inspector form[action='/auth/pathguided']")

    account = %{
      "user" => %{"id" => "fixture", "name" => "Sample"},
      "orgs" => [%{"id" => "one", "name" => "Org", "runner_images_enabled" => true}],
      "workspaces" => []
    }

    send(view.pid, {:pathguided_account, account})
    view |> element("#account-row-runners button") |> render_click()
    assert has_element?(view, "#pathguided-runner-images")
    view |> element("#account-row-github button") |> render_click()
    assert has_element?(view, "[hidden] #pathguided-runner-images")
    view |> element("#account-row-runners button") |> render_click()
    refute has_element?(view, "[hidden] #pathguided-runner-images")
    send(view.pid, {:pathguided_account, nil})
    refute has_element?(view, "#pathguided-runner-images")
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
    view |> element("#accounts-filter-needs_setup") |> render_click()
    refute has_element?(view, "#inspector-delete-cred-btn")
    view |> element("#accounts-filter-connected") |> render_click()
    assert {:ok, ^secret, :local_file} = Credentials.get_key(:openrouter, cred_opts)

    view |> element("#inspector-delete-cred-btn") |> render_click()
    render_async(view)
    assert :error = Credentials.get_key(:openrouter, cred_opts)
    refute has_element?(view, "#inspector-delete-cred-btn")
  end

  @tag :profile_image
  test "selecting Profile image or opening /accounts?connection=profile reveals the picker", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, ~p"/accounts")
    render_async(view)
    assert has_element?(view, "#account-row-profile-image")
    assert has_element?(view, "[hidden] #profile-image-picker")

    view |> element("#account-row-profile-image button") |> render_click()
    refute has_element?(view, "[hidden] #profile-image-picker")
    assert has_element?(view, "#accounts-profile-image-heading")

    {:ok, direct_view, _html} = live(conn, ~p"/accounts?connection=profile")
    render_async(direct_view)
    refute has_element?(direct_view, "[hidden] #profile-image-picker")
    assert has_element?(direct_view, "#accounts-profile-image-heading")
  end
end
