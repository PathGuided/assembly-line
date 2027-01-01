defmodule FactoryHarnessUi.Runtime.LocalSandboxingIntegrationTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Credentials, Runtime, SpecFiles, Threads, WorkspaceSecrets, Workspaces}
  alias FactoryHarnessUi.Runtime.{InferenceLease, SandboxPolicy}

  setup do
    InferenceLease.clear_all()

    tmp_root = Path.join(System.tmp_dir!(), "fhui_sb_int_#{System.unique_integer([:positive])}")
    state_dir = Path.join(tmp_root, "state")
    repo_dir = Path.join(tmp_root, "repo")
    home_dir = Path.join(tmp_root, "home")
    creds_file = Path.join(tmp_root, "providers.json")

    File.mkdir_p!(state_dir)
    File.mkdir_p!(repo_dir)
    File.mkdir_p!(home_dir)
    init_git_repo!(repo_dir)

    prev_state_dir = Application.get_env(:factory_harness_ui, :state_dir)
    prev_cred_store = Application.get_env(:factory_harness_ui, :credential_store)
    Application.put_env(:factory_harness_ui, :state_dir, state_dir)
    Application.put_env(:factory_harness_ui, :credential_store, {:local_file, creds_file})

    real_key = "sk-or-v1-host-only-secret-4242"
    {:ok, :local_file} = Credentials.put_key(:openrouter, real_key)

    on_exit(fn ->
      InferenceLease.clear_all()

      if prev_state_dir,
        do: Application.put_env(:factory_harness_ui, :state_dir, prev_state_dir),
        else: Application.delete_env(:factory_harness_ui, :state_dir)

      if prev_cred_store,
        do: Application.put_env(:factory_harness_ui, :credential_store, prev_cred_store),
        else: Application.delete_env(:factory_harness_ui, :credential_store)

      File.rm_rf!(tmp_root)
    end)

    {:ok, workspace} =
      Workspaces.create_workspace(%{name: "Sandbox WS", repo_paths: [repo_dir]})

    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Sandboxed run",
        repo_path: repo_dir,
        builder: "tencent/hy4.1-flash",
        reviewer: "meta/muse-ember-1.1"
      })

    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Sandboxed task\n")

    {:ok,
     tmp_root: tmp_root,
     state_dir: state_dir,
     repo_dir: repo_dir,
     home_dir: home_dir,
     real_key: real_key,
     workspace: workspace,
     thread: thread}
  end

  test "RunServer issues opaque inference lease, writes 0600 Seatbelt profile, starts per-run egress proxy, and revokes on exit",
       %{
         tmp_root: tmp_root,
         home_dir: home_dir,
         real_key: real_key,
         workspace: workspace,
         thread: thread
       } do
    args_log = Path.join(tmp_root, "args.json")
    env_log = Path.join(tmp_root, "env.json")
    fake_bin = write_sandbox_capable_fake_harness!(tmp_root, args_log, env_log)

    {:ok, _ws} =
      Workspaces.update_sandbox_policy(workspace, %{
        "mode" => "auto",
        "egress_mode" => "proxy_allowlist",
        "egress_presets" => ["package_registries"],
        "allowed_domains" => ["builds.example.com"],
        "allow_loopback_tests" => false
      })

    opts = [
      home: home_dir,
      get_env: fn _ -> "" end,
      harness_bin: fake_bin,
      inference_proxy: true,
      os_type: {:unix, :darwin},
      file_exists?: fn "/usr/bin/sandbox-exec" -> true end
    ]

    assert {:ok, run} = Runtime.start_run(thread, opts)

    wait_until(fn ->
      not Runtime.run_active?(thread.id) and Threads.get_run!(run.id).status == "finished"
    end)

    finished = Threads.get_run!(run.id)
    assert finished.sandbox_mode == "seatbelt"
    assert is_integer(finished.egress_proxy_port) and finished.egress_proxy_port > 0

    recorded_args = args_log |> File.read!() |> Jason.decode!()
    recorded_env = env_log |> File.read!() |> Jason.decode!()

    # 1. Zero raw API keys in harness env; opaque fhl_ lease + loopback proxy URL instead
    lease_token = recorded_env["OPENROUTER_API_KEY"]
    assert InferenceLease.lease_token?(lease_token)
    refute lease_token == real_key
    assert recorded_env["FACTORY_OPENROUTER_URL"] =~ ~r|\Ahttp://127\.0\.0\.1:\d+/internal/inference/v1\z|

    # 2. Lease is revoked immediately after run finishes
    assert {:error, :unauthorized} = InferenceLease.verify(lease_token)
    assert finished.inference_lease_hash == nil

    # 3. Seatbelt profile written 0600 in sibling sidecar dir (leaving run_dir empty!) and passed via --sandbox-profile
    sandbox_dir = finished.run_dir <> ".sandbox"
    sb_path = Path.join(sandbox_dir, "sandbox.sb")
    assert File.regular?(sb_path)
    {:ok, %File.Stat{mode: sb_mode}} = File.stat(sb_path)
    assert Bitwise.band(sb_mode, 0o777) == 0o600
    assert "--sandbox-profile" in recorded_args
    assert sb_path in recorded_args

    sb_contents = File.read!(sb_path)
    assert sb_contents =~ ~s{(allow network-outbound (remote tcp "localhost:#{finished.egress_proxy_port}"))}

    # 4. Egress proxy env + redirected caches/TMPDIR present, and proxy port closed on exit
    assert recorded_env["HTTP_PROXY"] == "http://127.0.0.1:#{finished.egress_proxy_port}"
    assert recorded_env["HTTPS_PROXY"] == "http://127.0.0.1:#{finished.egress_proxy_port}"
    assert recorded_env["TMPDIR"] == SandboxPolicy.canonicalize(Path.join(sandbox_dir, "tmp"))
    assert String.contains?(recorded_env["MIX_HOME"], "workspace-#{workspace.id}")

    assert {:error, :econnrefused} =
             :gen_tcp.connect({127, 0, 0, 1}, finished.egress_proxy_port, [], 500)
  end

  @tag :workspace_redaction
  test "RunServer injects run_env workspace secrets (not host_only), scrubs echoed secrets, and reports blocked egress",
       %{
         tmp_root: tmp_root,
         home_dir: home_dir,
         workspace: workspace,
         thread: thread
       } do
    env_log = Path.join(tmp_root, "ws_secret_env.json")
    creds_dir = Path.join(tmp_root, "tier2-creds")
    File.mkdir_p!(creds_dir)

    {:ok, _} =
      WorkspaceSecrets.put(workspace.id, "HOST_ONLY_TOKEN", "host-only-9999",
        credentials_dir: creds_dir,
        scope: "host_only"
      )

    {:ok, _} =
      WorkspaceSecrets.put(workspace.id, "CUSTOM_BUILD_VAR", "run-env-\"secret-7777",
        credentials_dir: creds_dir,
        scope: "run_env"
      )

    # Fake harness dumps env, hits blocked domain on HTTP_PROXY, and echoes CUSTOM_BUILD_VAR in report
    probe_bin = Path.join(tmp_root, "probe-harness")

    File.write!(probe_bin, """
    #!/usr/bin/env python3
    import json, os, socket, sys

    if len(sys.argv) >= 3 and sys.argv[1] in ("run", "resume") and sys.argv[2] == "--help":
        print("Usage: factory-harness run --model <M> --provider <P> --review-model <R> --review-provider <RP> --sandbox-profile <SB>")
        sys.exit(0)

    with open(#{inspect(env_log)}, "w") as f:
        json.dump(dict(os.environ), f)

    proxy = os.environ.get("HTTP_PROXY", "")
    if proxy.startswith("http://127.0.0.1:"):
        port = int(proxy.rsplit(":", 1)[1])
        s = socket.create_connection(("127.0.0.1", port), timeout=2)
        s.sendall(b"CONNECT blocked.evil.example:443 HTTP/1.1\\r\\nHost: blocked.evil.example:443\\r\\n\\r\\n")
        s.recv(4096)
        s.close()

    leaked = os.environ.get("CUSTOM_BUILD_VAR", "")
    print(json.dumps({"seq": 1, "type": "run_start", "run_id": "sb-audit-1", "start_commit": "abc123"}), flush=True)
    print(json.dumps({"seq": 2, "type": "run_end", "result": {"outcome": "finished", "report": f"Used {leaked}", "total_cost_usd": 0.01}}), flush=True)
    """)

    File.chmod!(probe_bin, 0o755)

    opts = [
      home: home_dir,
      credentials_dir: creds_dir,
      get_env: fn _ -> "" end,
      harness_bin: probe_bin,
      inference_proxy: true,
      os_type: {:unix, :darwin},
      file_exists?: fn "/usr/bin/sandbox-exec" -> true end
    ]

    assert {:ok, run} = Runtime.start_run(thread, opts)

    wait_until(fn ->
      not Runtime.run_active?(thread.id) and Threads.get_run!(run.id).status == "finished"
    end)

    recorded_env = env_log |> File.read!() |> Jason.decode!()
    assert recorded_env["CUSTOM_BUILD_VAR"] == "run-env-\"secret-7777"
    refute Map.has_key?(recorded_env, "HOST_ONLY_TOKEN")

    finished = Threads.get_run!(run.id)
    # Echoed run_env secret was scrubbed before persistence!
    assert finished.result_json["report"] == "Used [REDACTED]"
    refute inspect(finished.result_json) =~ "run-env-\"secret-7777"

    # Blocked egress attempt was recorded on result_json AND surfaced as a thread system note!
    assert finished.result_json["sandbox"]["mode"] == "seatbelt"
    assert finished.result_json["sandbox"]["blocked_egress_count"] == 1
    assert "blocked.evil.example:443" in finished.result_json["sandbox"]["blocked_domains"]

    messages = Threads.list_messages(thread.id)

    assert Enum.any?(messages, fn m ->
             m.metadata["kind"] == "egress_blocked_summary" and
               m.body =~ "blocked.evil.example:443"
           end)
  end

  @tag :workspace_redaction
  test "RunServer fails closed when workspace requires seatbelt but harness lacks --sandbox-profile",
       %{tmp_root: tmp_root, home_dir: home_dir, workspace: workspace, thread: thread} do
    # A legacy harness that does NOT advertise --sandbox-profile
    legacy_bin = Path.join(tmp_root, "legacy-harness")

    File.write!(legacy_bin, """
    #!/usr/bin/env bash
    if [ "$1" = "run" ] && [ "$2" = "--help" ]; then
      echo "Usage: factory-harness run --model <M> --provider <P>"
      exit 0
    fi
    exit 0
    """)

    File.chmod!(legacy_bin, 0o755)

    {:ok, _} = Workspaces.update_sandbox_policy(workspace, %{"mode" => "seatbelt"})

    assert {:ok, run} =
             Runtime.start_run(thread,
               home: home_dir,
               get_env: fn _ -> "" end,
               harness_bin: legacy_bin
             )

    wait_until(fn ->
      not Runtime.run_active?(thread.id) and Threads.get_run!(run.id).status == "error"
    end)

    errored = Threads.get_run!(run.id)
    assert errored.error_message =~ "Seatbelt isolation was explicitly required"
  end

  @tag :workspace_redaction
  test "Environment LiveView edits sandbox policy, validates custom egress domains, and shows Seatbelt/OpenShell previews",
       %{conn: conn, workspace: workspace} do
    {:ok, view, html} = live(conn, ~p"/workspaces/#{workspace.id}/environment")
    assert html =~ "Containerfile"
    assert has_element?(view, "#env-tab-sandbox")
    assert has_element?(view, "#env-tab-secrets")

    # Switch to Sandbox & Egress tab
    sandbox_html = view |> element("#env-tab-sandbox") |> render_click()
    assert sandbox_html =~ "Local Sandbox &amp; Egress Policy"
    assert sandbox_html =~ "Inference Proxy · Zero raw keys in harness"
    assert has_element?(view, "#env-preview-seatbelt-btn")
    assert has_element?(view, "#env-preview-openshell-btn")
    assert sandbox_html =~ "(version 1)"

    openshell_html = view |> element("#env-preview-openshell-btn") |> render_click()
    assert openshell_html =~ "network_policy:"

    # Update policy via form (unchecking github_readonly and allow_loopback_tests)
    view
    |> form("#workspace-sandbox-policy-form", %{
      "mode" => "seatbelt",
      "egress_mode" => "offline",
      "preset_package_registries" => true,
      "preset_github_readonly" => false,
      "allow_loopback_tests" => false
    })
    |> render_submit()

    saved = Workspaces.sandbox_policy(Workspaces.get_workspace!(workspace.id))
    assert saved.mode == "seatbelt"
    assert saved.egress_mode == "offline"
    assert saved.egress_presets == ["package_registries"]
    assert saved.allow_loopback_tests == false

    # Add valid public domain
    view
    |> form("#workspace-egress-domain-form", %{"domain" => "Artifacts.Example.COM"})
    |> render_submit()

    assert Workspaces.sandbox_policy(Workspaces.get_workspace!(workspace.id)).allowed_domains == [
             "artifacts.example.com"
           ]

    # Reject private/IP domain
    view
    |> form("#workspace-egress-domain-form", %{"domain" => "127.0.0.1"})
    |> render_submit()

    assert render(view) =~ "Enter a valid public hostname"
    assert Workspaces.sandbox_policy(Workspaces.get_workspace!(workspace.id)).allowed_domains == [
             "artifacts.example.com"
           ]

    # Remove domain
    view
    |> element("button[phx-click='remove_workspace_egress_domain'][phx-value-domain='artifacts.example.com']")
    |> render_click()

    assert Workspaces.sandbox_policy(Workspaces.get_workspace!(workspace.id)).allowed_domains == []

    # Switch to Encrypted Workspace Secrets tab: save, verify masked-only render, refuse reserved, delete
    view |> element("#env-tab-secrets") |> render_click()

    view
    |> form("#workspace-secret-form", %{
      "name" => "NPM_TOKEN",
      "secret_value" => "npm_live_token_8899",
      "scope" => "run_env"
    })
    |> render_submit()

    rendered = render(view)
    assert rendered =~ "NPM_TOKEN"
    assert rendered =~ "…8899"
    refute rendered =~ "npm_live_token_8899"

    view
    |> form("#workspace-secret-form", %{
      "name" => "PATH",
      "secret_value" => "/tmp/evil",
      "scope" => "run_env"
    })
    |> render_submit()

    assert render(view) =~ "reserved by the runtime or OS"

    view
    |> element("button[phx-click='delete_workspace_secret'][phx-value-name='NPM_TOKEN']")
    |> render_click()

    refute render(view) =~ "workspace-secret-NPM_TOKEN"
  end

  defp init_git_repo!(dir) do
    {_, 0} = System.cmd("git", ["init", "-q"], cd: dir)
    {_, 0} = System.cmd("git", ["config", "user.email", "test@example.com"], cd: dir)
    {_, 0} = System.cmd("git", ["config", "user.name", "Test"], cd: dir)
    File.write!(Path.join(dir, "README.md"), "# test\n")
    {_, 0} = System.cmd("git", ["add", "."], cd: dir)
    {_, 0} = System.cmd("git", ["commit", "-q", "-m", "init"], cd: dir)
  end

  defp write_sandbox_capable_fake_harness!(dir, args_log, env_log) do
    path = Path.join(dir, "fake-sandbox-harness")

    script = """
    #!/usr/bin/env python3
    import json, os, sys

    if len(sys.argv) >= 3 and sys.argv[1] in ("run", "resume") and sys.argv[2] == "--help":
        print("Usage: factory-harness run --model <M> --provider <P> --review-model <R> --review-provider <RP> --sandbox-profile <SB>")
        sys.exit(0)

    with open(#{inspect(args_log)}, "w") as f:
        json.dump(sys.argv[1:], f)

    with open(#{inspect(env_log)}, "w") as f:
        json.dump(dict(os.environ), f)

    print(json.dumps({"seq": 1, "type": "run_start", "run_id": "sb-test-1", "start_commit": "abc123"}), flush=True)
    print(json.dumps({"seq": 2, "type": "run_end", "result": {"outcome": "finished", "report": "All good", "total_cost_usd": 0.01}}), flush=True)
    """

    File.write!(path, script)
    File.chmod!(path, 0o755)
    path
  end

  defp wait_until(fun, timeout_ms \\ 5_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_wait_until(fun, deadline)
  end

  defp do_wait_until(fun, deadline) do
    if fun.() do
      :ok
    else
      if System.monotonic_time(:millisecond) >= deadline do
        flunk("Timed out waiting for condition")
      else
        Process.sleep(25)
        do_wait_until(fun, deadline)
      end
    end
  end
end
