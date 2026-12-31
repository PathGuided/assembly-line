defmodule FactoryHarnessUi.UtilityModelTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{
    Credentials,
    Models,
    Reasoning,
    SpecFiles,
    Threads,
    UtilityModel,
    Workspaces
  }

  alias FactoryHarnessUi.Runtime.GitPr
  alias FactoryHarnessUi.Threads.Run

  @openrouter_secret "sk-or-v1-utility-secret-99887766"
  @subq_secret "sk-subq-utility-secret-11223344"
  @deepseek_secret "sk-deepseek-utility-secret-55667788"

  setup do
    tmp_root =
      Path.join(System.tmp_dir!(), "fh_ui_utility_test_#{System.unique_integer([:positive])}")

    state_dir = Path.join(tmp_root, "state")
    repo_dir = Path.join(tmp_root, "repo")
    creds_file = Path.join(tmp_root, "credentials.json")

    File.mkdir_p!(state_dir)
    File.mkdir_p!(repo_dir)
    init_git_repo!(repo_dir)

    prev_state_dir = Application.get_env(:factory_harness_ui, :state_dir)
    prev_cred_store = Application.get_env(:factory_harness_ui, :credential_store)
    prev_http_fun = Application.get_env(:factory_harness_ui, :utility_http_fun)

    Application.put_env(:factory_harness_ui, :state_dir, state_dir)
    Application.put_env(:factory_harness_ui, :credential_store, {:local_file, creds_file})
    Application.delete_env(:factory_harness_ui, :utility_http_fun)

    on_exit(fn ->
      restore_env(:state_dir, prev_state_dir)
      restore_env(:credential_store, prev_cred_store)
      restore_env(:utility_http_fun, prev_http_fun)
      File.rm_rf!(tmp_root)
    end)

    {:ok, workspace} =
      Workspaces.create_workspace(%{name: "Utility WS", repo_paths: [repo_dir]})

    cred_opts = [
      credential_store: {:local_file, creds_file},
      pi_auth_path: Path.join(tmp_root, "missing-auth.json"),
      pi_models_path: Path.join(tmp_root, "missing-models.json"),
      get_env: fn _ -> nil end
    ]

    %{
      tmp_root: tmp_root,
      state_dir: state_dir,
      repo_dir: repo_dir,
      workspace: workspace,
      cred_opts: cred_opts
    }
  end

  describe "Workspace utility model defaults and Reasoning support" do
    test "defaults to Models.default_utility_model/0 and persists default_utility + reasoning",
         %{workspace: workspace} do
      assert Models.default_utility_model() == "tencent/hy4.1-flash"

      assert {:error, invalid} =
               Workspaces.set_role_default(workspace, :utility, %{model: "claude:opus"})

      assert invalid.errors[:default_utility]
      assert workspace.default_utility == nil
      assert workspace.default_utility_reasoning == nil
      assert Workspaces.effective_utility_model(workspace) == "tencent/hy4.1-flash"
      assert Workspaces.effective_utility_reasoning(workspace) == nil

      assert {:selectable, levels} = Reasoning.support(:utility, "tencent/hy4.1-flash")
      assert "low" in levels
      assert "high" in levels

      # Persist via update_workspace_defaults/2
      assert {:ok, updated} =
               Workspaces.update_workspace_defaults(workspace, %{
                 default_utility: "deepseek/deepseek-v4.1-flash-1214",
                 default_utility_reasoning: "low"
               })

      assert updated.default_utility == "deepseek/deepseek-v4.1-flash-1214"
      assert updated.default_utility_reasoning == "low"
      assert Workspaces.effective_utility_model(updated) == "deepseek/deepseek-v4.1-flash-1214"
      assert Workspaces.effective_utility_reasoning(updated) == "low"

      # Persist via set_role_default(ws, :utility, ...) including direct SubQ + reasoning clamp
      assert {:ok, subq_ws} =
               Workspaces.set_role_default(updated, :utility, %{
                 "model" => "subq/subq-savant-1.5",
                 "reasoning" => "high"
               })

      assert subq_ws.default_utility == "subq/subq-savant-1.5"
      assert subq_ws.default_utility_reasoning == "high"

      # Switching to HY4.1 Flash clamps unsupported "max" -> "high"
      assert {:ok, clamped_ws} =
               Workspaces.set_role_default(subq_ws, :utility, %{
                 "model" => "tencent/hy4.1-flash",
                 "reasoning" => "max"
               })

      assert clamped_ws.default_utility == "tencent/hy4.1-flash"
      assert clamped_ws.default_utility_reasoning == "high"

      # Blank utility clears back to nil fallback
      assert {:ok, cleared} =
               Workspaces.update_workspace_defaults(clamped_ws, %{default_utility: "   "})

      assert cleared.default_utility == nil
      assert Workspaces.effective_utility_model(cleared) == "tencent/hy4.1-flash"
    end
  end

  describe "UtilityModel.complete/4" do
    # mix test --only utility_routes test/factory_harness_ui/utility_model_test.exs
    @tag :utility_routes
    test "refuses malformed or CLI-only models before resolving credentials and preserves OpenRouter pins",
         %{cred_opts: cred_opts} do
      refute UtilityModel.supported_model?("")
      refute UtilityModel.supported_model?("   ")

      for model <- [
            "claude:opus",
            "codex:gpt-5.4",
            "openrouter/subq/subq-savant-1.5",
            "bad model with spaces",
            "only-one-segment"
          ] do
        refute UtilityModel.supported_model?(model)

        assert {:error, :unsupported_model} =
                 UtilityModel.complete(model, "sys", "usr", cred_opts)
      end

      assert UtilityModel.supported_model?("anthropic/claude-opus-4.7")
      assert UtilityModel.supported_model?("openrouter/anthropic/claude-haiku-5.5")
      assert UtilityModel.supported_model?("opencode-go/hy4-flash")

      {:ok, :local_file} = Credentials.put_key(:openrouter, @openrouter_secret, cred_opts)
      model = "openrouter/tencent/hy4.1-flash"
      assert UtilityModel.supported_model?(model)

      http_fun = fn _url, _headers, payload, _opts ->
        assert payload["model"] == "tencent/hy4.1-flash"
        assert payload["provider"] == %{"only" => ["tencent/fp8"]}
        assert payload["reasoning"] == %{"effort" => "high"}
        {:ok, 200, %{"choices" => [%{"message" => %{"content" => "ok"}}]}}
      end

      assert {:ok, %{content: "ok"}} =
               UtilityModel.complete(
                 model,
                 "sys",
                 "usr",
                 Keyword.merge(cred_opts, reasoning: "max", http_fun: http_fun)
               )
    end

    # mix test --only utility_offline test/factory_harness_ui/utility_model_test.exs
    @tag :utility_offline
    test "test transport stays offline without a stub even with a saved key",
         %{cred_opts: cred_opts} do
      assert Application.fetch_env!(:factory_harness_ui, :utility_offline)
      {:ok, :local_file} = Credentials.put_key(:openrouter, @openrouter_secret, cred_opts)

      assert {:error, {:request_failed, ":offline"}} =
               UtilityModel.complete(nil, "sys", "usr", cred_opts)
    end

    test "sends OpenRouter payload with pinned provider, reasoning effort, and auth header without leaking secrets on errors",
         %{workspace: workspace, cred_opts: cred_opts} do
      {:ok, :local_file} = Credentials.put_key(:openrouter, @openrouter_secret, cred_opts)

      {:ok, ws} =
        Workspaces.update_workspace_defaults(workspace, %{
          default_utility: "tencent/hy4.1-flash",
          default_utility_reasoning: "low"
        })

      test_pid = self()

      http_fun = fn url, headers, payload, req_opts ->
        send(test_pid, {:http_call, url, headers, payload, req_opts})

        {:ok, 200,
         Jason.encode!(%{
           "choices" => [%{"message" => %{"content" => "  Synthesized response text  "}}]
         })}
      end

      assert {:ok, %{content: "Synthesized response text", model: "tencent/hy4.1-flash"}} =
               UtilityModel.complete(
                 ws,
                 "Be concise.",
                 "Summarize findings.",
                 Keyword.merge(cred_opts, http_fun: http_fun, max_tokens: 700)
               )

      assert_received {:http_call, "https://openrouter.ai/api/v1/chat/completions", headers,
                       payload, req_opts}

      assert {"authorization", "Bearer #{@openrouter_secret}"} in headers
      assert payload["model"] == "tencent/hy4.1-flash"
      assert payload["provider"] == %{"only" => ["tencent/fp8"]}
      assert payload["reasoning"] == %{"effort" => "low"}
      assert payload["max_tokens"] == 700
      assert length(payload["messages"]) == 2
      assert req_opts[:provider] == :openrouter

      # Error responses redact API key completely
      err_http = fn _url, _headers, _payload, _opts ->
        {:ok, 401,
         Jason.encode!(%{
           "error" => %{"message" => "Invalid key Bearer #{@openrouter_secret} rejected"}
         })}
      end

      assert {:error, {:http_error, 401, detail}} =
               UtilityModel.complete(
                 ws,
                 "sys",
                 "usr",
                 Keyword.merge(cred_opts, http_fun: err_http)
               )

      assert detail =~ "[REDACTED]"
      refute detail =~ @openrouter_secret

      long_error = fn _, _, _ -> {:ok, 400, String.duplicate("x", 280) <> @openrouter_secret} end

      assert {:error, {:http_error, 400, safe_detail}} =
               UtilityModel.complete(
                 ws,
                 "sys",
                 "usr",
                 Keyword.put(cred_opts, :http_fun, long_error)
               )

      refute safe_detail =~ "sk-or-"
      assert safe_detail =~ "[REDACTED]"
    end

    test "routes SubQ and DeepSeek models to their direct endpoints and reports missing keys cleanly",
         %{cred_opts: cred_opts} do
      assert {:error, {:missing_api_key, :openrouter}} =
               UtilityModel.complete("tencent/hy4.1-flash", "sys", "usr", cred_opts)

      {:ok, :local_file} = Credentials.put_key(:subq, @subq_secret, cred_opts)
      {:ok, :local_file} = Credentials.put_key(:deepseek, @deepseek_secret, cred_opts)
      test_pid = self()

      capture_http = fn url, headers, payload, _opts ->
        send(test_pid, {:route_call, url, headers, payload})
        {:ok, 200, %{"choices" => [%{"message" => %{"content" => "ok"}}]}}
      end

      assert {:ok, %{content: "ok", model: "subq/subq-savant-1.5"}} =
               UtilityModel.complete(
                 "subq/subq-savant-1.5",
                 "sys",
                 "usr",
                 Keyword.merge(cred_opts, http_fun: capture_http)
               )

      assert_received {:route_call, "https://api.subq.ai/v1/chat/completions", subq_headers,
                       subq_payload}

      assert {"authorization", "Bearer #{@subq_secret}"} in subq_headers
      refute Map.has_key?(subq_payload, "provider")

      assert {:ok, %{content: "ok", model: "deepseek-chat"}} =
               UtilityModel.complete(
                 "deepseek:deepseek-chat",
                 "sys",
                 "usr",
                 Keyword.merge(cred_opts, http_fun: capture_http)
               )

      assert_received {:route_call, "https://api.deepseek.com/chat/completions", ds_headers,
                       ds_payload}

      assert {"authorization", "Bearer #{@deepseek_secret}"} in ds_headers
      assert ds_payload["model"] == "deepseek-chat"
    end
  end

  describe "UtilityModel.synthesize_handoff/2" do
    test "synthesizes a structured Markdown brief from research messages and selected notes",
         %{workspace: workspace, repo_dir: repo_dir, cred_opts: cred_opts} do
      {:ok, :local_file} = Credentials.put_key(:openrouter, @openrouter_secret, cred_opts)

      {:ok, research} =
        Threads.create_thread(workspace, %{
          title: "Auth token lifecycle",
          slug: "auth-token-lifecycle",
          thread_type: "research",
          repo_path: repo_dir
        })

      {:ok, _} = SpecFiles.write_file(research, "findings.md", "# Findings\n`lib/auth.ex:42`\n")
      {:ok, _} = SpecFiles.write_file(research, "notes.md", "# Private scratch\nIGNORE_THIS\n")

      {:ok, _} =
        Threads.create_message(research, %{
          role: "user",
          author: "You",
          kind: "chat",
          body: "How do refresh tokens expire?"
        })

      {:ok, _} =
        Threads.create_message(research, %{
          role: "planner",
          author: "Claude",
          kind: "chat",
          body: "Refresh tokens rotate on every call in `lib/auth/tokens.ex:88`."
        })

      test_pid = self()

      http_fun = fn _url, _headers, payload, _opts ->
        send(test_pid, {:synth_payload, payload})

        {:ok, 200,
         %{
           "choices" => [
             %{
               "message" => %{
                 "content" =>
                   "## Goal\nImplement sliding refresh token revocation.\n\n## Key Findings & Decisions\n- Rotate tokens in `lib/auth/tokens.ex:88`."
               }
             }
           ]
         }}
      end

      assert {:ok, %{summary: summary, model: "tencent/hy4.1-flash", source: :llm}} =
               UtilityModel.synthesize_handoff(
                 research,
                 Keyword.merge(cred_opts,
                   target_type: "spec",
                   selected_artifacts: ["note:findings.md"],
                   http_fun: http_fun
                 )
               )

      assert summary =~ "## Goal"
      assert summary =~ "lib/auth/tokens.ex:88"

      assert_received {:synth_payload, payload}
      user_prompt = Enum.find(payload["messages"], &(&1["role"] == "user"))["content"]
      assert user_prompt =~ "findings.md"
      assert user_prompt =~ "lib/auth.ex:42"
      refute user_prompt =~ "IGNORE_THIS"
    end

    test "falls back cleanly to deterministic summary when API key is missing or HTTP fails",
         %{workspace: workspace, repo_dir: repo_dir, cred_opts: cred_opts} do
      {:ok, research} =
        Threads.create_thread(workspace, %{
          title: "Cache eviction",
          slug: "cache-eviction",
          thread_type: "research",
          repo_path: repo_dir
        })

      {:ok, _} = SpecFiles.write_file(research, "findings.md", "ETS table TTL is 60s.\n")

      # Missing API key -> graceful fallback
      assert {:fallback, %{summary: det_summary, reason: reason, source: :deterministic}} =
               UtilityModel.synthesize_handoff(research, cred_opts)

      assert det_summary =~ "Cache eviction"
      assert det_summary =~ "ETS table TTL is 60s."
      assert reason =~ "OpenRouter API key"

      # HTTP timeout/failure -> graceful fallback
      {:ok, :local_file} = Credentials.put_key(:openrouter, @openrouter_secret, cred_opts)

      failing_http = fn _url, _headers, _payload, _opts -> {:error, :timeout} end

      assert {:fallback, %{summary: det_summary2, reason: reason2, source: :deterministic}} =
               UtilityModel.synthesize_handoff(
                 research,
                 Keyword.merge(cred_opts, http_fun: failing_http)
               )

      assert det_summary2 =~ "Cache eviction"
      assert reason2 =~ "timeout"

      assert {:fallback, %{summary: selected_summary}} =
               UtilityModel.synthesize_handoff(
                 research,
                 Keyword.merge(cred_opts, selected_artifacts: [], http_fun: failing_http)
               )

      refute selected_summary =~ "ETS table TTL"
    end
  end

  describe "UtilityModel.draft_pr_copy/3" do
    # mix test --only utility_blocked test/factory_harness_ui/utility_model_test.exs
    @tag :utility_blocked
    test "preserves blocked warnings and sends a bounded file summary without patch contents",
         %{workspace: workspace, cred_opts: cred_opts} do
      {:ok, :local_file} = Credentials.put_key(:openrouter, @openrouter_secret, cred_opts)
      {:ok, thread} = Threads.create_thread(workspace, %{title: "Check job status"})
      run = %Run{status: "blocked", result_json: %{"reviewed" => false}}

      files = for i <- 1..1_000, do: %{path: "job-#{i}.ex", additions: 2, deletions: 1}
      summary = %{files: files, raw: "+PRIVATE_PATCH_CONTENT"}

      http_fun = fn _url, _headers, payload, _opts ->
        prompt = List.last(payload["messages"])["content"]
        assert byte_size(prompt) <= 16_000
        assert prompt =~ "job-1.ex"
        assert prompt =~ "omitted"
        refute prompt =~ "job-1000.ex"
        refute prompt =~ "PRIVATE_PATCH_CONTENT"
        content = Jason.encode!(%{title: "Check job status", body: "Work in progress"})

        {:ok, 200,
         %{"choices" => [%{"finish_reason" => "stop", "message" => %{"content" => content}}]}}
      end

      assert {:ok, %{body: body}} =
               UtilityModel.draft_pr_copy(
                 thread,
                 run,
                 Keyword.merge(cred_opts, diff_summary: summary, http_fun: http_fun)
               )

      assert body == GitPr.blocked_note(run) <> "\n\nWork in progress"
    end

    # mix test --only utility_invalid test/factory_harness_ui/utility_model_test.exs
    @tag :utility_invalid
    test "rejects truncated and malformed drafts instead of treating them as PR bodies",
         %{workspace: workspace, cred_opts: cred_opts} do
      {:ok, :local_file} = Credentials.put_key(:openrouter, @openrouter_secret, cred_opts)
      {:ok, thread} = Threads.create_thread(workspace, %{title: "Validate result"})

      for {reason, content} <- [
            {"length", Jason.encode!(%{title: "A", body: "B"})},
            {"stop", ~s({"title":"Partial", "body":)},
            {"stop", Jason.encode!(%{title: " ", body: "B"})},
            {"stop", "I cannot draft a PR."}
          ] do
        http_fun = fn _url, _headers, _payload, _opts ->
          {:ok, 200,
           %{"choices" => [%{"finish_reason" => reason, "message" => %{"content" => content}}]}}
        end

        assert {:error, :invalid_response} =
                 UtilityModel.draft_pr_copy(
                   thread,
                   %Run{status: "finished"},
                   Keyword.merge(cred_opts, http_fun: http_fun, diff_summary: %{files: []})
                 )
      end
    end

    test "drafts structured PR title and Markdown body from spec.md, diff summary, and run result",
         %{tmp_root: tmp_root, workspace: workspace, repo_dir: repo_dir, cred_opts: cred_opts} do
      {:ok, :local_file} = Credentials.put_key(:openrouter, @openrouter_secret, cred_opts)

      {:ok, thread} =
        Threads.create_thread(workspace, %{
          title: "Add health endpoint",
          slug: "add-health-endpoint",
          repo_path: repo_dir
        })

      {:ok, _} =
        SpecFiles.write_file(
          thread,
          "spec.md",
          "# Add Health Endpoint\n\n- REQ-1: GET /healthz\n"
        )

      checkout_dir = Path.join(tmp_root, "checkout-pr")
      {_, 0} = System.cmd("git", ["clone", "--no-hardlinks", repo_dir, checkout_dir])
      File.write!(Path.join(checkout_dir, "health.ex"), "defmodule Health, do: :ok\n")

      {:ok, run} =
        Threads.create_run(thread, %{
          checkout_dir: checkout_dir,
          run_dir: Path.join(tmp_root, "run-pr"),
          status: "finished",
          result_json: %{
            "outcome" => "finished",
            "verdict" => "pass",
            "report" => "Implemented /healthz and verified tests."
          }
        })

      test_pid = self()

      http_fun = fn _url, _headers, payload, _opts ->
        send(test_pid, {:pr_payload, payload})

        fenced_json = """
        ```json
        {"title": "Add GET /healthz endpoint", "body": "## Summary\\nAdds health check endpoint.\\n\\n## Changes\\n- Added `health.ex`"}
        ```
        """

        {:ok, 200, %{"choices" => [%{"message" => %{"content" => fenced_json}}]}}
      end

      assert {:ok,
              %{
                title: "Add GET /healthz endpoint",
                body: body,
                model: "tencent/hy4.1-flash"
              }} =
               UtilityModel.draft_pr_copy(
                 thread,
                 run,
                 Keyword.merge(cred_opts, http_fun: http_fun)
               )

      assert body =~ "## Summary"
      assert body =~ "health.ex"

      assert {"health.ex\n", 0} =
               System.cmd("git", [
                 "-C",
                 checkout_dir,
                 "ls-files",
                 "--others",
                 "--exclude-standard"
               ])

      assert_received {:pr_payload, payload}
      user_prompt = Enum.find(payload["messages"], &(&1["role"] == "user"))["content"]
      assert user_prompt =~ "REQ-1: GET /healthz"
      assert user_prompt =~ "health.ex"
      assert user_prompt =~ "Implemented /healthz"
      refute user_prompt =~ "defmodule Health"
    end
  end

  defp init_git_repo!(dir) do
    {_, 0} = System.cmd("git", ["init", "-b", "main", dir], stderr_to_stdout: true)
    {_, 0} = System.cmd("git", ["-C", dir, "config", "user.name", "Test User"])
    {_, 0} = System.cmd("git", ["-C", dir, "config", "user.email", "test@example.com"])
    File.write!(Path.join(dir, "README.md"), "# Demo\n")
    {_, 0} = System.cmd("git", ["-C", dir, "add", "."])
    {_, 0} = System.cmd("git", ["-C", dir, "commit", "-m", "Initial commit"])
  end

  defp restore_env(key, nil), do: Application.delete_env(:factory_harness_ui, key)
  defp restore_env(key, val), do: Application.put_env(:factory_harness_ui, key, val)
end
