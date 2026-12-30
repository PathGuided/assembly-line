defmodule FactoryHarnessUi.LocalSearch.GatewayTest do
  use FactoryHarnessUiWeb.ConnCase, async: false
  alias FactoryHarnessUi.LocalSearch.{Gateway, Identity, Server, Settings}
  alias FactoryHarnessUi.Workspaces

  defp consent(ws) do
    Process.register(self(), Settings)
    :ets.new(Settings, [:named_table, :protected])
    key = "#{ws.id}-#{DateTime.to_unix(ws.inserted_at)}"
    prefs = %{"enabled" => true, "paused" => false, "workspaces" => %{key => ws.repo_paths}}
    :ets.insert(Settings, {:preferences, prefs})
  end

  # mix test test/factory_harness_ui/local_search/gateway_test.exs --only reader
  @tag :reader
  test "only a matching local reader can search, and it cannot publish", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Local", repo_paths: [File.cwd!()]})
    consent(ws)
    id = Identity.workspace_id(ws)
    url = "/api/v1/workspaces/#{id}/corpora/workspace_docs/checkpoint"
    assert post(conn, url, %{}).status == 401
    :ets.new(Server, [:named_table, :protected])
    :ets.insert(Server, [{:status, :ready}, {:gateway, "per-boot-key"}])
    reader = Server.reader_env(ws)["PATHGUIDED_SEARCH_TOKEN"]
    conn = put_req_header(conn, "authorization", "Bearer " <> reader)
    assert post(conn, url, %{}).status == 403
    assert post(conn, "/api/v1/workspaces/#{Ecto.UUID.generate()}/search", %{}).status == 401
    refute Server.authorized?(%{conn | remote_ip: {192, 0, 2, 1}}, {:reader, id})
    refute Server.authorized?(conn, :embedding)

    :ets.insert(Settings, {:preferences, Map.put(Settings.preferences(), "enabled", false)})
    assert post(conn, "/api/v1/workspaces/#{id}/search", %{}).status == 404
  end

  # mix test test/factory_harness_ui/local_search/gateway_test.exs --only resolution
  @tag :resolution
  test "public selectors expand current repositories while preserving path and document filters" do
    body = %{
      "selectors" => [
        %{"corpus_kind" => "code", "path_prefix" => "src/"},
        %{"corpus_kind" => "workspace_docs", "doc_kind" => "plan"}
      ]
    }

    assert {:ok, "read",
            %{
              "selections" => [
                %{"corpus_id" => "code~alpha~main", "path_prefix" => "src/"},
                %{"corpus_id" => "code~beta~main", "path_prefix" => "src/"},
                %{"corpus_id" => "workspace_docs", "doc_kind" => "plan"}
              ]
            }} = Gateway.resolve("POST", ["search"], body, ["alpha", "beta"])

    unknown = %{"selectors" => [%{"corpus_kind" => "architecture", "repo_id" => "gamma"}]}
    assert :not_found = Gateway.resolve("POST", ["search"], unknown, ["alpha"])

    assert :not_found =
             Gateway.resolve("GET", ["corpora", "code~removed~main", "manifest"], %{}, ["alpha"])

    assert :invalid_request =
             Gateway.resolve("POST", ["search"], Map.put(body, "selections", []), ["alpha"])
  end

  # mix test test/factory_harness_ui/local_search/gateway_test.exs --only partial_search
  @tag :partial_search
  test "a missing initial checkpoint preserves available results and distinguishes a failed index" do
    alias FactoryHarnessUi.LocalSearch.IndexManager
    {:ok, ws} = Workspaces.create_workspace(%{name: "Local", repo_paths: ["/tmp/example"]})
    consent(ws)
    id = Identity.workspace_id(ws)
    code = "code~example~main"

    upstream = fn conn, _ ->
      {:ok, body, conn} = read_body(conn)

      if Jason.decode!(body)["selections"] == [%{"corpus_id" => code}] do
        hit = %{
          corpus_id: code,
          path: "example.ts",
          snippet: "export function hello()",
          snippet_start_line: 4,
          snippet_end_line: 4
        }

        response = %{
          workspace_id: id,
          corpus_freshness: [%{corpus: %{corpus_id: code}, freshness: "unknown"}],
          hits: [hit, hit]
        }

        send_resp(conn, 200, Jason.encode!(response))
      else
        send_resp(conn, 404, Jason.encode!(%{error: %{reason: "not_found"}}))
      end
    end

    pid =
      start_supervised!({Bandit, plug: upstream, ip: {127, 0, 0, 1}, port: 0, startup_log: false})

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    :ets.new(Server, [:named_table, :protected])

    :ets.insert(Server, [
      {:status, :ready},
      {:secret, "secret"},
      {:endpoint, "http://127.0.0.1:#{port}"}
    ])

    :ets.insert(Settings, {:status, :installed})
    :ets.new(IndexManager, [:named_table, :protected])
    query = fn -> FactoryHarnessUi.UnifiedSearch.query(ws, "hello", "all") end
    assert {:ok, %{results: [%{path: "example.ts", start: 4}], notice: :pending}} = query.()
    :ets.insert(IndexManager, {{ws.id, "architecture~example~main"}, %{status: :error}})
    assert {:ok, %{results: [%{path: "example.ts"}], notice: :unavailable}} = query.()
  end

  # mix test test/factory_harness_ui/local_search/gateway_test.exs --only parallel_read
  @tag :parallel_read
  test "a long index write cannot hold up reads on the gateway connection", %{conn: conn} do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, ws} = Workspaces.create_workspace(%{name: "Local", repo_paths: [File.cwd!()]})
    consent(ws)
    id = Identity.workspace_id(ws)
    caller = self()

    upstream = fn conn, _ ->
      {:ok, body, conn} = read_body(conn)

      if String.ends_with?(conn.request_path, "chunks:upsert") do
        send(caller, {:writing, self()})

        receive do
          :finish -> :ok
        after
          3000 -> raise "read blocked behind write"
        end
      end

      send_resp(conn, 200, body)
    end

    conn = writer(conn, upstream)
    path = "/api/v1/workspaces/#{id}"
    body = Jason.encode!(%{selectors: [%{corpus_kind: "workspace_docs"}]})
    assert post(conn, path <> "/search", body).status == 200

    write =
      Task.async(fn -> post(conn, path <> "/corpora/workspace_docs/chunks:upsert", "{}") end)

    assert_receive {:writing, worker}, 1000
    read = Task.async(fn -> post(conn, path <> "/search", body) end)

    assert %{"selections" => [%{"corpus_id" => "workspace_docs"}]} =
             json_response(Task.await(read, 1000), 200)

    send(worker, :finish)
    assert Task.await(write).status == 200
  end

  # mix test test/factory_harness_ui/local_search/gateway_test.exs --only document_batch
  @tag :document_batch
  test "the gateway accepts a full search batch and rejects an extra byte", %{conn: conn} do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, ws} = Workspaces.create_workspace(%{name: "Local", repo_paths: [File.cwd!()]})
    consent(ws)
    path = "/api/v1/workspaces/#{Identity.workspace_id(ws)}/corpora/workspace_docs/chunks:upsert"

    limit =
      File.read!("priv/local_search/engine/contracts/v1/contract.json")
      |> Jason.decode!()
      |> get_in(["limits", "max_request_bytes"])

    conn =
      writer(conn, fn upstream, _ ->
        {:ok, body, upstream} = read_body(upstream)
        send_resp(upstream, 200, Jason.encode!(%{bytes: byte_size(body)}))
      end)

    encode = fn content -> Jason.encode!(%{files: [%{chunks: [%{content: content}]}]}) end
    payload = encode.(String.duplicate("a", limit - byte_size(encode.(""))))

    assert %{"bytes" => ^limit} = json_response(post(conn, path, payload), 200)
    assert_error_sent 413, fn -> post(conn, path, payload <> " ") end
  end

  defp writer(conn, upstream) do
    pid =
      start_supervised!({Bandit, plug: upstream, ip: {127, 0, 0, 1}, port: 0, startup_log: false})

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    :ets.new(Server, [:named_table, :protected])

    :ets.insert(Server, [
      {:status, :ready},
      {:gateway, "per-boot-key"},
      {:secret, "secret"},
      {:endpoint, "http://127.0.0.1:#{port}"}
    ])

    conn
    |> put_req_header("authorization", "Bearer per-boot-key")
    |> put_req_header("content-type", "application/json")
  end
end
