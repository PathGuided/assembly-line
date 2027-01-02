defmodule FactoryHarnessUiWeb.ToolsLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{UserTools, WorkspaceDocs, Workspaces}
  alias FactoryHarnessUi.UserTools.Gateway

  setup do
    tmp =
      Path.join(
        System.tmp_dir!(),
        "fhui_tools_live_test_#{System.unique_integer([:positive])}"
      )

    repo = Path.join(tmp, "repo")
    File.mkdir_p!(repo)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Kestrel", repo_paths: [repo]})
    old_dry_opts = Application.get_env(:factory_harness_ui, :user_tool_dry_run_opts)

    on_exit(fn ->
      if is_nil(old_dry_opts),
        do: Application.delete_env(:factory_harness_ui, :user_tool_dry_run_opts),
        else: Application.put_env(:factory_harness_ui, :user_tool_dry_run_opts, old_dry_opts)

      File.rm_rf(WorkspaceDocs.workspace_dir(ws))
      File.rm_rf(tmp)
    end)

    {:ok, workspace: ws}
  end

  test "installs EXA template, saves write-only secret in LocalVault, and runs Dry-Run with redacted output",
       %{conn: conn, workspace: ws} do
    secret_val = "exa_live_ui_test_key_9901"

    Application.put_env(:factory_harness_ui, :user_tool_dry_run_opts,
      resolve: fn "api.exa.ai", _ms -> {:ok, [{93, 184, 216, 34}]} end,
      http_request: fn req ->
        assert {"x-api-key", secret_val} in req.headers

        {:ok,
         %{
           status: 200,
           headers: [{"content-type", "application/json"}],
           body:
             Jason.encode!(%{
               "results" => [%{"title" => "Elixir OTP Guide", "leaked" => secret_val}]
             })
         }}
      end
    )

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/tools")
    assert html =~ "Secret-Safe User Tools"
    assert has_element?(view, "#rail-tools[aria-current='page']")

    # Install built-in EXA Web Search template
    view |> element("#install-template-exa-search") |> render_click()
    assert_patch(view, ~p"/workspaces/#{ws.id}/tools/exa-search")
    assert render(view) =~ "EXA_API_KEY"
    assert render(view) =~ "Missing"

    # Store EXA_API_KEY in LocalVault (write-only; plaintext never echoed in DOM!)
    view
    |> form("#tool-secret-form", %{"name" => "EXA_API_KEY", "secret_value" => secret_val})
    |> render_submit()

    after_secret = render(view)
    assert after_secret =~ "Ready"
    refute after_secret =~ secret_val

    # Run Dry-Run tester
    view
    |> form("#tool-dry-run-form", %{
      "args_json" => Jason.encode!(%{"query" => "elixir otp", "numResults" => 2})
    })
    |> render_submit()

    dry_html = render(view)
    assert has_element?(view, "#tool-dry-run-result")
    assert dry_html =~ "Elixir OTP Guide"
    assert dry_html =~ "[REDACTED]"
    refute dry_html =~ secret_val
  end

  # mix test test/factory_harness_ui_web/live/tools_live_test.exs --only tool_stale
  @tag :tool_stale
  test "saving a draft preserves another editor's intervening change", %{
    conn: conn,
    workspace: ws
  } do
    {:ok, original} = UserTools.install_template(ws, "exa-search")
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/tools/exa-search")
    draft = String.replace(original.raw_yaml, "EXA Web Search", "Local draft")
    render_change(view, "update_yaml_draft", %{"yaml" => draft})
    {:ok, latest} = UserTools.set_enabled(ws, "exa-search", false)
    render_submit(view, "save_tool_yaml", %{"yaml" => draft})
    assert File.read!(original.path) == latest.raw_yaml
  end

  test "InternalToolsController enforces Bearer capability tokens on /internal/tools/v1", %{
    conn: conn,
    workspace: ws
  } do
    yaml = """
    slug: "ping-api"
    name: "Ping API"
    description: "Read-only ping"
    tier: http
    side_effects: read_only
    enabled: true
    secrets: []
    allowed_domains:
      - "ping.example.org"
    method: GET
    url: "https://ping.example.org/ok"
    headers: {}
    limits:
      timeout_ms: 5000
      max_response_bytes: 16384
      max_calls_per_turn: 4
    input_schema: {"type":"object","properties":{},"required":[]}
    """

    assert {:ok, _} = UserTools.save_tool(ws, "ping-api", yaml)

    # Unauthenticated request refused
    unauth = get(conn, ~p"/internal/tools/v1/tools")
    assert unauth.status == 401

    {:ok, %{token: token}} =
      Gateway.issue_token(ws,
        mode: :read_only,
        runner_opts: [
          resolve: fn "ping.example.org", _ms -> {:ok, [{93, 184, 216, 34}]} end,
          http_request: fn _req -> {:ok, %{status: 200, headers: [], body: ~s({"pong":true})}} end
        ]
      )

    authed_list =
      build_conn()
      |> put_req_header("authorization", "Bearer #{token}")
      |> get(~p"/internal/tools/v1/tools")

    assert authed_list.status == 200
    assert %{"tools" => [%{"slug" => "ping-api"}]} = json_response(authed_list, 200)

    authed_invoke =
      build_conn()
      |> put_req_header("authorization", "Bearer #{token}")
      |> post(~p"/internal/tools/v1/tools/ping-api/invoke", %{"args" => %{}})

    assert authed_invoke.status == 200
    assert %{"data" => %{"pong" => true}} = json_response(authed_invoke, 200)

    :ok = Gateway.revoke_token(token)
  end
end
