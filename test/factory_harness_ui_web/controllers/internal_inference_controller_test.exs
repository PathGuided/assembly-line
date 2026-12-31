defmodule FactoryHarnessUiWeb.InternalInferenceControllerTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  alias FactoryHarnessUi.{Credentials, Threads, Workspaces}
  alias FactoryHarnessUi.Runtime.InferenceLease

  setup do
    InferenceLease.clear_all()

    tmp = Path.join(System.tmp_dir!(), "fhui_inf_proxy_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    creds_file = Path.join(tmp, "providers.json")

    real_key = "sk-or-v1-real-host-secret-7788"

    cred_opts = [
      credential_store: {:local_file, creds_file},
      pi_auth_path: Path.join(tmp, "none-auth.json"),
      pi_models_path: Path.join(tmp, "none-models.json"),
      get_env: fn _ -> nil end
    ]

    {:ok, :local_file} = Credentials.put_key(:openrouter, real_key, cred_opts)

    on_exit(fn ->
      InferenceLease.clear_all()
      Application.delete_env(:factory_harness_ui, :inference_proxy_http_get)
      Application.delete_env(:factory_harness_ui, :inference_proxy_http_stream)
      File.rm_rf(tmp)
    end)

    {:ok, tmp: tmp, real_key: real_key, cred_opts: cred_opts}
  end

  test "a detached run reloads its workspace and original model route after restart" do
    {:ok, workspace} = Workspaces.create_workspace(%{name: "Restart", repo_paths: ["/tmp/restart"]})
    {:ok, thread} = Threads.create_thread(workspace, %{title: "Continue"})
    {:ok, lease} = InferenceLease.issue()
    {:ok, run} = Threads.create_run(thread, %{
      status: "working",
      builder_model: "openrouter-tencent/tencent/hy4.1-flash",
      inference_lease_hash: lease.token_hash,
      inference_lease_expires_at: lease.expires_at
    })

    InferenceLease.clear_all()
    assert :ok = InferenceLease.rehydrate(Threads.get_run(run.id))
    assert {:ok, restored} = InferenceLease.verify(lease.token)
    assert restored.workspace_id == workspace.id
    assert InferenceLease.model_allowed?(restored, "tencent/hy4.1-flash")
  end

  test "rejects missing, invalid, expired, and revoked lease tokens", %{conn: conn, cred_opts: cred_opts} do
    # Missing Authorization header
    conn1 = get(conn, ~p"/internal/inference/v1/models/tencent/hy4.1-flash/endpoints")
    assert json_response(conn1, 401)["error"]["message"] =~ "Invalid or missing"

    # Bogus token (even if someone passes a real OpenRouter key directly!)
    conn2 =
      conn
      |> put_req_header("authorization", "Bearer sk-or-v1-real-host-secret-7788")
      |> get(~p"/internal/inference/v1/models/tencent/hy4.1-flash/endpoints")

    assert json_response(conn2, 401)

    # Expired lease
    {:ok, expired} = InferenceLease.issue(ttl_seconds: -5, cred_opts: cred_opts)

    conn3 =
      conn
      |> put_req_header("authorization", "Bearer #{expired.token}")
      |> get(~p"/internal/inference/v1/models/tencent/hy4.1-flash/endpoints")

    assert json_response(conn3, 401)["error"]["message"] =~ "expired"

    # Revoked lease
    {:ok, active} = InferenceLease.issue(run_id: 999, cred_opts: cred_opts)
    assert :ok = InferenceLease.revoke_run(999, clear_db: false)

    conn4 =
      conn
      |> put_req_header("authorization", "Bearer #{active.token}")
      |> get(~p"/internal/inference/v1/models/tencent/hy4.1-flash/endpoints")

    assert json_response(conn4, 401)

    # Browser Origin header is always rejected (blocks cross-origin DNS rebinding)
    {:ok, valid} = InferenceLease.issue(run_id: 1000, cred_opts: cred_opts)

    conn5 =
      conn
      |> put_req_header("authorization", "Bearer #{valid.token}")
      |> put_req_header("origin", "http://evil.example")
      |> get(~p"/internal/inference/v1/models/tencent/hy4.1-flash/endpoints")

    assert json_response(conn5, 401)
  end

  test "injects real OpenRouter API key on /models/*path and enforces model allowlist on /chat/completions",
       %{conn: conn, real_key: real_key, cred_opts: cred_opts} do
    parent = self()

    Application.put_env(:factory_harness_ui, :inference_proxy_http_get, fn url, headers ->
      send(parent, {:upstream_get, url, headers})
      body = Jason.encode!(%{"data" => %{"endpoints" => [%{"tag" => "tencent/fp8", "context_length" => 131_072}]}})
      {:ok, 200, [{~c"content-type", ~c"application/json"}], body}
    end)

    {:ok, lease} =
      InferenceLease.issue(
        run_id: 101,
        allowed_models: ["tencent/hy4.1-flash"],
        cred_opts: cred_opts
      )

    # Model discovery succeeds and sends real key (not lease token) upstream
    conn1 =
      conn
      |> put_req_header("authorization", "Bearer #{lease.token}")
      |> get(~p"/internal/inference/v1/models/tencent/hy4.1-flash/endpoints")

    assert %{"data" => %{"endpoints" => [_]}} = json_response(conn1, 200)
    assert_receive {:upstream_get, url, headers}
    assert url == "https://openrouter.ai/api/v1/models/tencent/hy4.1-flash/endpoints"
    assert {~c"authorization", String.to_charlist("Bearer " <> real_key)} in headers
    refute Enum.any?(headers, fn {_, v} -> to_string(v) =~ lease.token end)

    # Disallowed model is blocked with 403 before ever hitting upstream
    conn2 =
      conn
      |> put_req_header("authorization", "Bearer #{lease.token}")
      |> put_req_header("content-type", "application/json")
      |> post(~p"/internal/inference/v1/chat/completions", %{
        "model" => "unauthorized/expensive-model",
        "messages" => []
      })

    assert json_response(conn2, 403)["error"]["message"] =~ "not authorized"
  end

  test "streams SSE chunks end-to-end from a real loopback upstream HTTP server", %{
    conn: conn,
    real_key: real_key,
    cred_opts: cred_opts
  } do
    parent = self()

    # Spin up a tiny real TCP server mimicking OpenRouter SSE streaming
    {:ok, listen} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(listen)

    server_task =
      Task.async(fn ->
        {:ok, sock} = :gen_tcp.accept(listen, 5_000)
        {:ok, req} = :gen_tcp.recv(sock, 0, 5_000)
        send(parent, {:raw_upstream_request, req})

        chunk1 = "data: " <> Jason.encode!(%{"id" => "gen-1", "choices" => [%{"delta" => %{"content" => "Hello "}}]}) <> "\n\n"
        chunk2 = "data: " <> Jason.encode!(%{"id" => "gen-1", "choices" => [%{"delta" => %{"content" => "world"}}]}) <> "\n\n"
        chunk3 = "data: [DONE]\n\n"

        headers =
          "HTTP/1.1 200 OK\r\n" <>
            "Content-Type: text/event-stream\r\n" <>
            "Transfer-Encoding: chunked\r\n" <>
            "Connection: close\r\n\r\n"

        :ok = :gen_tcp.send(sock, headers)

        for chunk <- [chunk1, chunk2, chunk3] do
          hex = Integer.to_string(byte_size(chunk), 16)
          :ok = :gen_tcp.send(sock, "#{hex}\r\n#{chunk}\r\n")
          Process.sleep(10)
        end

        :ok = :gen_tcp.send(sock, "0\r\n\r\n")
        :gen_tcp.close(sock)
        :gen_tcp.close(listen)
      end)

    {:ok, lease} =
      InferenceLease.issue(
        run_id: 202,
        allowed_models: ["tencent/hy4.1-flash"],
        cred_opts: cred_opts,
        upstream_url: "http://127.0.0.1:#{port}/v1"
      )

    resp_conn =
      conn
      |> put_req_header("authorization", "Bearer #{lease.token}")
      |> put_req_header("content-type", "application/json")
      |> post(~p"/internal/inference/v1/chat/completions", %{
        "model" => "tencent/hy4.1-flash",
        "stream" => true,
        "messages" => [%{"role" => "user", "content" => "hi"}]
      })

    Task.await(server_task, 5_000)

    assert resp_conn.status == 200
    assert resp_conn.resp_body =~ "Hello "
    assert resp_conn.resp_body =~ "world"
    assert resp_conn.resp_body =~ "[DONE]"

    assert_receive {:raw_upstream_request, raw_req}
    assert raw_req =~ "POST /v1/chat/completions HTTP/1.1"
    assert String.downcase(raw_req) =~ String.downcase("authorization: Bearer #{real_key}")
    refute raw_req =~ lease.token
  end

  test "rehydrates active detached run lease from SQLite after ETS clear", %{tmp: tmp} do
    repo_dir = Path.join(tmp, "repo")
    File.mkdir_p!(repo_dir)

    {:ok, workspace} =
      Workspaces.create_workspace(%{name: "Lease WS", repo_paths: [repo_dir]})

    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Detached run",
        repo_path: repo_dir,
        builder: "tencent/hy4.1-flash",
        reviewer: "meta/muse-ember-1.1"
      })

    {:ok, lease} = InferenceLease.issue(allowed_models: ["tencent/hy4.1-flash"])

    {:ok, run} =
      Threads.create_run(thread, %{
        status: "working",
        inference_lease_hash: lease.token_hash,
        inference_lease_expires_at: lease.expires_at
      })

    # Simulate server restart wiping ETS
    InferenceLease.clear_all()
    assert InferenceLease.active_count() == 0

    # Verification rehydrates from DB seamlessly
    assert {:ok, meta} = InferenceLease.verify(lease.token)
    assert meta.run_id == run.id
    assert "tencent/hy4.1-flash" in meta.allowed_models

    # Revoking clears both ETS and DB
    assert :ok = InferenceLease.revoke_run(run.id)
    assert {:error, :unauthorized} = InferenceLease.verify(lease.token)
    assert Threads.get_run!(run.id).inference_lease_hash == nil
  end
end
