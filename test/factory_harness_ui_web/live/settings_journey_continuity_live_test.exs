defmodule FactoryHarnessUiWeb.SettingsJourneyContinuityLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Credentials, WorkspaceDocs, Workspaces}

  setup do
    tmp = Path.join(System.tmp_dir!(), "settings-journey-" <> Ecto.UUID.generate())
    repo = Path.join(tmp, "web-app")
    File.mkdir_p!(repo)
    File.write!(Path.join(repo, "mix.exs"), "defmodule WebApp.MixProject do end\n")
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

    {:ok, ws} = Workspaces.create_workspace(%{name: "Harbor Settings", repo_paths: [repo]})
    ws_doc_dir = WorkspaceDocs.workspace_dir(ws)
    File.rm_rf!(ws_doc_dir)
    on_exit(fn -> File.rm_rf!(ws_doc_dir) end)

    %{ws: ws, cred_opts: cred_opts}
  end

  # mix test --only workspace_navigation test/factory_harness_ui_web/live/settings_journey_continuity_live_test.exs
  @tag :workspace_navigation
  test "Accounts links keep the selected workspace through Models, Environment and Secrets", %{
    conn: conn,
    ws: first,
    cred_opts: cred_opts
  } do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Second workspace", repo_paths: first.repo_paths})

    {:ok, :local_file} = Credentials.put_key(:openrouter, "sk-or-v1-journey-7744", cred_opts)

    {:ok, view, _} = live(conn, ~p"/accounts?workspace_id=#{ws.id}")
    render_async(view)

    view |> element("#accounts-inspector-next-step a") |> render_click()
    assert_patch(view, ~p"/models?workspace_id=#{ws.id}")

    view |> element("#models-environment-link") |> render_click()
    assert_patch(view, ~p"/workspaces/#{ws.id}/environment")

    view |> element("#env-tab-secrets") |> render_click()
    assert_patch(view, ~p"/workspaces/#{ws.id}/environment?tab=secrets")

    view |> element("#env-secrets-accounts-link") |> render_click()
    assert_patch(view, ~p"/accounts?workspace_id=#{ws.id}")

    view |> element("#accounts-models-link") |> render_click()
    assert_patch(view, ~p"/models?workspace_id=#{ws.id}")
  end

  @tag :workspace_navigation
  test "all standalone workbenches preserve the 2nd workspace across rail, mobile drawer, and Usage Capsule links",
       %{conn: conn, ws: first} do
    {:ok, ws2} =
      Workspaces.create_workspace(%{name: "Second workspace", repo_paths: first.repo_paths})

    for path <- [
          ~p"/workspaces/#{ws2.id}/design-systems",
          ~p"/workspaces/#{ws2.id}/journeys",
          ~p"/workspaces/#{ws2.id}/qa",
          ~p"/workspaces/#{ws2.id}/skills",
          ~p"/workspaces/#{ws2.id}/frozen-data"
        ] do
      {:ok, view, html} = live(conn, path)

      assert has_element?(
               view,
               "nav[aria-label='Workspaces'] a[href='/models?workspace_id=#{ws2.id}']"
             ),
             "expected rail Models link on #{path} to preserve workspace_id=#{ws2.id}"

      assert has_element?(
               view,
               "nav[aria-label='Workspaces'] a[href='/accounts?workspace_id=#{ws2.id}']"
             ),
             "expected rail Accounts link on #{path} to preserve workspace_id=#{ws2.id}"

      assert has_element?(
               view,
               "nav[aria-label='Mobile workspace navigation'] a[href='/models?workspace_id=#{ws2.id}']"
             ),
             "expected mobile drawer Models link on #{path} to preserve workspace_id=#{ws2.id}"

      assert has_element?(
               view,
               "nav[aria-label='Mobile workspace navigation'] a[href='/accounts?workspace_id=#{ws2.id}']"
             ),
             "expected mobile drawer Accounts link on #{path} to preserve workspace_id=#{ws2.id}"

      assert html =~ ~s(href="/accounts?workspace_id=#{ws2.id}")
    end
  end

  test "Models surfaces inline Accounts action when a selected role lacks credentials and keeps <= 1 solid CTA",
       %{conn: conn, ws: ws} do
    {:ok, view, _initial_html} = live(conn, ~p"/models?workspace_id=#{ws.id}")
    html = render_async(view)

    assert html =~ "Connect key in Accounts"
    assert count_solid_ctas(html) <= 1

    # Opening the Planner picker drawer with custom form still preserves <= 1 solid CTA
    view |> element("#models-role-change-planner") |> render_click()
    picker_html = render(view)
    assert has_element?(view, "#models-picker-drawer")
    assert picker_html =~ "Manage keys &amp; CLIs"
    assert count_solid_ctas(picker_html) <= 1

    # Switching to Catalog tab also keeps <= 1 solid CTA and single <h1>
    view |> element("#models-tab-catalog") |> render_click()
    catalog_html = render(view)
    assert count_solid_ctas(catalog_html) <= 1
    assert length(Regex.scan(~r/<h1\b/, catalog_html)) == 1
  end

  test "Workspace Environment preserves <= 1 solid CTA across Containerfile, Refiner, Proposal, Sandbox, and Secrets",
       %{conn: conn, ws: ws} do
    {:ok, _} =
      WorkspaceDocs.write_containerfile(ws, "FROM debian:bookworm-slim\nWORKDIR /workspace\n")

    {:ok, view, container_html} = live(conn, ~p"/workspaces/#{ws.id}/environment")
    assert has_element?(view, "#build-workspace-container-btn")
    assert has_element?(view, "#env-refine-toggle")
    assert count_solid_ctas(container_html) == 1

    # Open AI refiner -> Propose update takes sole primary CTA
    view |> element("#env-refine-toggle") |> render_click()
    refiner_html = render(view)
    assert count_solid_ctas(refiner_html) == 1

    # Submit refinement -> Apply Containerfile takes sole primary CTA
    view
    |> form("#workspace-container-refine-form", %{"instruction" => "Add jq"})
    |> render_submit()

    proposal_html = render(view)
    assert has_element?(view, "#container-ai-proposal-card")
    assert count_solid_ctas(proposal_html) == 1

    # Sandbox tab -> Save sandbox policy is sole primary CTA
    view |> element("#env-tab-sandbox") |> render_click()
    sandbox_html = render(view)
    assert count_solid_ctas(sandbox_html) == 1

    # Secrets tab -> Save secret is sole primary CTA
    view |> element("#env-tab-secrets") |> render_click()
    secrets_html = render(view)
    assert count_solid_ctas(secrets_html) == 1
  end

  defp count_solid_ctas(html) do
    length(Regex.scan(~r/\bbg-cta\b[^"]*\btext-white\b|\btext-white\b[^"]*\bbg-cta\b/, html))
  end
end
