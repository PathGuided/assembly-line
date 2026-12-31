defmodule FactoryHarnessUi.Runtime.LocalSandboxingIntegrationTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Credentials, Runtime, SpecFiles, Threads, Workspaces}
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

    # 3. Seatbelt profile written 0600 and passed via --sandbox-profile
    sb_path = Path.join(finished.run_dir, "sandbox.sb")
    assert File.regular?(sb_path)
    {:ok, %File.Stat{mode: sb_mode}} = File.stat(sb_path)
    assert Bitwise.band(sb_mode, 0o777) == 0o600
    assert "--sandbox-profile" in recorded_args
    assert sb_path in recorded_args

    sb_contents = File.read!(sb_path)
    assert sb_contents =~ ~s{(allow network-outbound (remote ip "localhost:#{finished.egress_proxy_port}"))}

    # 4. Egress proxy env + redirected caches/TMPDIR present, and proxy port closed on exit
    assert recorded_env["HTTP_PROXY"] == "http://127.0.0.1:#{finished.egress_proxy_port}"
    assert recorded_env["HTTPS_PROXY"] == "http://127.0.0.1:#{finished.egress_proxy_port}"
    assert recorded_env["TMPDIR"] == SandboxPolicy.canonicalize(Path.join(finished.run_dir, "tmp"))
    assert String.contains?(recorded_env["MIX_HOME"], "workspace-#{workspace.id}")

    assert {:error, :econnrefused} =
             :gen_tcp.connect({127, 0, 0, 1}, finished.egress_proxy_port, [], 500)
  end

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

  test "Environment LiveView edits sandbox policy, validates custom egress domains, and shows Seatbelt/OpenShell previews",
       %{conn: conn, workspace: workspace} do
    {:ok, view, html} = live(conn, ~p"/workspaces/#{workspace.id}/environment")
    assert html =~ "Local Sandbox &amp; Egress Policy"
    assert html =~ "Inference Proxy · Zero raw keys in harness"
    assert html =~ "Preview compiled macOS Seatbelt (.sb)"
    assert html =~ "Preview equivalent OpenShell YAML (Linux / Cloud)"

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
