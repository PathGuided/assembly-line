defmodule FactoryHarnessUi.VerificationTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{
    Credentials,
    LocalEnv,
    Runtime,
    SpecFiles,
    Threads,
    UtilityModel,
    VerificationKeys,
    Workspaces
  }

  alias FactoryHarnessUi.Runtime.{GitPr, VerificationServer}
  alias FactoryHarnessUi.Threads.Verification

  @real_vp_cli LocalEnv.verification_plan_cli()
  @stub_cli %{exec: "verification-plan", prefix_args: []}

  setup do
    tmp_root =
      Path.join(System.tmp_dir!(), "fh_ui_verify_test_#{System.unique_integer([:positive])}")

    state_dir = Path.join(tmp_root, "state")
    repo_dir = Path.join(tmp_root, "repo")
    creds_file = Path.join(tmp_root, "credentials.json")

    File.mkdir_p!(state_dir)
    File.mkdir_p!(repo_dir)
    init_node_git_repo!(repo_dir)

    prev_state_dir = Application.get_env(:factory_harness_ui, :state_dir)
    prev_cred_store = Application.get_env(:factory_harness_ui, :credential_store)

    Application.put_env(:factory_harness_ui, :state_dir, state_dir)
    Application.put_env(:factory_harness_ui, :credential_store, {:local_file, creds_file})

    on_exit(fn ->
      restore_env(:state_dir, prev_state_dir)
      restore_env(:credential_store, prev_cred_store)
      File.rm_rf!(tmp_root)
    end)

    {:ok, workspace} =
      Workspaces.create_workspace(%{name: "Verify WS", repo_paths: [repo_dir]})

    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Add multiply helper",
        slug: "add-multiply-helper",
        repo_path: repo_dir
      })

    {:ok, _} =
      SpecFiles.write_file(
        thread,
        "spec.md",
        """
        # Add Multiply Helper

        ## Requirements
        - REQ-1: Export `multiply(a, b)` returning `a * b` in `src/math.mjs`.
        """
      )

    %{
      tmp_root: tmp_root,
      state_dir: state_dir,
      repo_dir: repo_dir,
      workspace: workspace,
      thread: thread,
      creds_file: creds_file
    }
  end

  describe "LocalEnv.verification_plan_cli/1 and VerificationKeys" do
    test "resolves explicit CLI path, PATH binary, local sibling cli.mjs, or :not_found", %{
      tmp_root: tmp_root
    } do
      fake_node = Path.join(tmp_root, "fake-node")
      File.write!(fake_node, "#!/bin/sh\nexit 0\n")
      File.chmod!(fake_node, 0o755)

      sibling_cli = Path.join(tmp_root, "verification-planning/src/cli.mjs")
      File.mkdir_p!(Path.dirname(sibling_cli))
      File.write!(sibling_cli, "// cli\n")

      # Explicit .mjs via opt
      assert {:ok,
              %{exec: ^fake_node, prefix_args: [^sibling_cli], version_or_path: ^sibling_cli}} =
               LocalEnv.verification_plan_cli(
                 verification_plan_cli: sibling_cli,
                 find_executable: fn
                   "node" -> fake_node
                   _ -> nil
                 end,
                 get_env: fn _ -> nil end,
                 home: tmp_root
               )

      # Sibling local repo discovery via cwd
      fake_cwd = Path.join(tmp_root, "factory-harness-ui")
      File.mkdir_p!(fake_cwd)

      assert {:ok, %{exec: ^fake_node, prefix_args: [^sibling_cli]}} =
               LocalEnv.verification_plan_cli(
                 cwd: fake_cwd,
                 home: tmp_root,
                 find_executable: fn
                   "node" -> fake_node
                   _ -> nil
                 end,
                 get_env: fn _ -> nil end
               )

      # Not found when neither binary nor sibling exists
      empty_home = Path.join(tmp_root, "isolated/empty-home")
      File.mkdir_p!(empty_home)

      assert {:error, :not_found} =
               LocalEnv.verification_plan_cli(
                 cwd: empty_home,
                 home: empty_home,
                 find_executable: fn _ -> nil end,
                 get_env: fn _ -> nil end
               )
    end

    test "VerificationKeys.ensure_keypair generates persistent Ed25519 PEMs with 0600 private key",
         %{state_dir: state_dir, tmp_root: tmp_root} do
      # Test native Elixir :crypto fallback when CLI is unavailable
      assert {:ok, %{private_key: priv, public_key: pub}} =
               VerificationKeys.ensure_keypair(
                 state_dir: state_dir,
                 cwd: tmp_root,
                 home: tmp_root,
                 find_executable: fn _ -> nil end,
                 get_env: fn _ -> nil end
               )

      assert File.read!(priv) =~ "BEGIN PRIVATE KEY"
      assert File.read!(pub) =~ "BEGIN PUBLIC KEY"

      {:ok, %File.Stat{mode: priv_mode}} = File.stat(priv)
      assert Bitwise.band(priv_mode, 0o777) == 0o600

      # Idempotent reuse on second call
      first_pub = File.read!(pub)

      assert {:ok, %{private_key: ^priv, public_key: ^pub}} =
               VerificationKeys.ensure_keypair(state_dir: state_dir)

      assert File.read!(pub) == first_pub
    end
  end

  describe "Threads Verification CRUD and PubSub" do
    test "creates, queries, updates verifications and broadcasts :verification_updated", %{
      workspace: workspace,
      thread: thread,
      tmp_root: tmp_root
    } do
      assert "safe" in Verification.statuses()
      assert "unsafe" in Verification.statuses()
      assert "incomplete" in Verification.statuses()
      assert "unavailable" in Verification.statuses()

      {:ok, run} =
        Threads.create_run(thread, %{
          checkout_dir: Path.join(tmp_root, "co-1"),
          run_dir: Path.join(tmp_root, "run-1"),
          status: "finished"
        })

      Threads.subscribe_thread(thread.id)
      Workspaces.subscribe(workspace.id)

      assert {:ok, ver} =
               Threads.create_verification(thread, %{
                 run_id: run.id,
                 status: "planning",
                 plan_path: Path.join(tmp_root, "run-1/verification/evidence-plan.json")
               })

      ver_id = ver.id
      thread_id = thread.id
      assert_received {:verification_updated, ^thread_id, ^ver_id}
      assert Threads.latest_verification_for_run(run.id).id == ver.id
      assert Threads.latest_verification_for_thread(thread.id).id == ver.id
      assert [%{id: ^ver_id}] = Threads.list_verifications_for_thread(thread.id)

      assert {:ok, updated} = Threads.update_verification(ver, %{status: "planned"})
      assert updated.status == "planned"
    end
  end

  describe "Stage 1 & Stage 2 with stubbed CLI" do
    test "gracefully marks verification unavailable when CLI is missing without blocking PR", %{
      tmp_root: tmp_root,
      repo_dir: repo_dir,
      thread: thread
    } do
      {run, _start_sha} = create_isolated_run!(tmp_root, repo_dir, thread)
      empty_home = Path.join(tmp_root, "no-cli")
      File.mkdir_p!(empty_home)

      assert {:ok, ver} =
               Runtime.plan_verification(thread, run,
                 cwd: empty_home,
                 home: empty_home,
                 find_executable: fn _ -> nil end,
                 get_env: fn _ -> nil end,
                 enrich_with_ai: false
               )

      wait_until(fn -> not Runtime.verification_active?(thread.id) end)

      updated = Threads.get_verification!(ver.id)
      assert updated.status == "unavailable"
      assert updated.error_message =~ "not found"

      ver_msg = Enum.find(Threads.list_messages(thread.id), &(&1.kind == "verification"))
      assert ver_msg != nil
      assert ver_msg.metadata["verification_id"] == ver.id
      assert ver_msg.metadata["status"] == "unavailable"
    end

    test "validates and saves edited evidence-plan.json via read_verification_plan and save_verification_plan",
         %{tmp_root: tmp_root, repo_dir: repo_dir, thread: thread} do
      {run, _sha} = create_isolated_run!(tmp_root, repo_dir, thread)
      plan_path = Path.join(run.run_dir, "verification/evidence-plan.json")
      File.mkdir_p!(Path.dirname(plan_path))

      initial_plan = %{
        "schemaVersion" => 2,
        "gates" => [
          %{
            "id" => "EV-1",
            "phase" => "merge",
            "required" => true,
            "title" => "Unit tests",
            "command" => "node --test"
          }
        ]
      }

      File.write!(plan_path, Jason.encode!(initial_plan, pretty: true))

      {:ok, ver} =
        Threads.create_verification(thread, %{
          run_id: run.id,
          status: "safe",
          verdict_json: %{"verdict" => "SAFE"},
          summary_markdown: "Previous evidence",
          plan_path: plan_path,
          plan_json: initial_plan
        })

      assert {:ok, raw_json} = Runtime.read_verification_plan(ver)
      assert raw_json =~ "EV-1"

      # Invalid JSON rejected cleanly
      assert {:error, msg} =
               Runtime.save_verification_plan(ver, "{not json")

      assert msg =~ "Invalid JSON"

      # Missing gates key rejected cleanly
      assert {:error, msg2} =
               Runtime.save_verification_plan(ver, ~s({"schemaVersion": 2}))

      assert msg2 =~ "gates"

      invalid = ~s({"gates":[null]})

      assert {:error, _} =
               Runtime.save_verification_plan(ver, invalid,
                 verification_plan_cli: Path.join(tmp_root, "missing")
               )

      assert {:error, _} =
               Runtime.save_verification_plan(ver, invalid,
                 cli: @stub_cli,
                 cmd_fun: fn _, _, _ -> {"", 1} end
               )

      assert Jason.decode!(File.read!(plan_path)) == initial_plan
      assert Threads.get_verification!(ver.id).status == "safe"

      # Valid edited plan persisted to disk and DB
      edited = put_in(initial_plan, ["gates", Access.at(0), "title"], "Focused math tests")

      assert {:ok, saved} =
               Runtime.save_verification_plan(ver, Jason.encode!(edited, pretty: true),
                 cli: @stub_cli,
                 cmd_fun: fn _, ["validate", _, "--json"], _ -> {~s({"ok":true}), 0} end
               )

      assert saved.status == "planned"
      assert is_nil(saved.verdict_json)
      assert is_nil(saved.summary_markdown)
      assert hd(saved.plan_json["gates"])["title"] == "Focused math tests"
      assert File.read!(plan_path) =~ "Focused math tests"
    end

    test "regeneration isolates plan files and a planning exception ends in error", ctx do
      {run, _} = create_isolated_run!(ctx.tmp_root, ctx.repo_dir, ctx.thread)
      plan = ~s({"gates":[]})

      stub = fn
        _, ["scan", _, "--working-tree", "--scaffold", path | _], _ ->
          File.write!(path, plan)
          {"{}", 0}

        _, ["contract" | _], _ ->
          {"{}", 0}
      end

      assert {:ok, first} =
               Runtime.plan_verification(ctx.thread, run,
                 cli: @stub_cli,
                 cmd_fun: stub,
                 enrich_with_ai: false
               )

      wait_until(fn -> not Runtime.verification_active?(ctx.thread.id) end)

      assert {:ok, second} =
               Runtime.plan_verification(ctx.thread, run,
                 cli: @stub_cli,
                 cmd_fun: fn _, _, _ -> raise "scan failed" end
               )

      wait_until(fn -> not Runtime.verification_active?(ctx.thread.id) end)
      failed = Threads.get_verification!(second.id)
      assert failed.status == "error"
      assert failed.error_message =~ "scan failed"
      assert failed.finished_at
      refute first.plan_path == second.plan_path
      refute first.receipts_dir == second.receipts_dir
      assert File.read!(first.plan_path) == plan
    end

    test "failed repair preflight preserves finished and working run state", ctx do
      {run, _} = create_isolated_run!(ctx.tmp_root, ctx.repo_dir, ctx.thread)

      {:ok, ver} =
        Threads.create_verification(ctx.thread, %{
          run_id: run.id,
          status: "unsafe",
          verdict_json: %{"gates" => [%{"id" => "EV-1", "status" => "failed"}]}
        })

      assert {:error, :harness_not_found} =
               Runtime.resume_from_verification_failure(ctx.thread, ver, harness_bin: "")

      assert Threads.get_run!(run.id) == run
      {:ok, working} = Threads.update_run(run, %{status: "working"})

      assert {:error, :run_not_resumable} =
               Runtime.resume_from_verification_failure(ctx.thread, ver, harness_bin: "")

      assert Threads.get_run!(run.id) == working
    end

    test "gates use private files for clean and dirty checkouts and cannot save edits mid-run",
         ctx do
      {run, _} = create_isolated_run!(ctx.tmp_root, ctx.repo_dir, ctx.thread)
      co = run.checkout_dir
      dir = Path.join(run.run_dir, "verification")
      path = Path.join(dir, "evidence-plan.json")
      File.mkdir_p!(dir)
      plan = %{"gates" => [%{"id" => "EV-1", "phase" => "merge"}]}
      File.write!(path, Jason.encode!(plan))

      {:ok, ver} =
        Threads.create_verification(ctx.thread, %{
          run_id: run.id,
          status: "planned",
          plan_json: plan,
          plan_path: path,
          receipts_dir: Path.join(dir, "receipts")
        })

      parent = self()

      stub = fn
        _, ["run", _, "--repo", repo | _], _ ->
          send(parent, {:snapshot, self(), repo})

          receive do
            :finish -> {~s({"results":[{"ok":false}],"receipts":[]}), 1}
          after
            5000 -> raise "timeout"
          end

        _, ["verdict" | _], _ ->
          {~s({"verdict":"INCOMPLETE"}), 2}
      end

      opts = [
        cli: @stub_cli,
        cmd_fun: stub,
        verification_plan_cli: Path.join(ctx.tmp_root, "missing")
      ]

      on_exit(fn -> Runtime.stop_verification(ctx.thread.id) end)
      assert {:ok, _} = Runtime.run_verification(ctx.thread, ver, opts)
      assert_receive {:snapshot, worker, snapshot}, 5000
      refute snapshot == co
      File.write!(Path.join(snapshot, "src/math.mjs"), "changed by gate")
      assert {:error, :already_running} = Runtime.save_verification_plan(ver, Jason.encode!(plan))
      send(worker, :finish)
      wait_until(fn -> not Runtime.verification_active?(ctx.thread.id) end)
      assert File.read!(Path.join(co, "src/math.mjs")) =~ "function add"
      incomplete = Threads.get_verification!(ver.id)
      assert incomplete.status == "incomplete"
      refute incomplete.verdict_json["signed"]
      refute incomplete.summary_markdown =~ "Signed Ed25519"

      File.write!(Path.join(co, ".gitignore"), "deps/\n")
      File.mkdir_p!(Path.join(co, "deps"))
      File.write!(Path.join(co, "deps/cache"), "original")
      File.mkdir_p!(Path.join(co, ".github"))
      File.write!(Path.join(co, ".github/template.md"), "template")
      File.rm!(Path.join(co, "src/math.mjs"))
      index = File.read!(Path.join(co, ".git/index"))

      assert {:ok, _} = Runtime.run_verification(ctx.thread, incomplete, opts)
      assert_receive {:snapshot, worker, snapshot}, 5000
      assert File.read!(Path.join(snapshot, ".github/template.md")) == "template"
      refute File.exists?(Path.join(snapshot, "src/math.mjs"))
      assert File.read!(Path.join(snapshot, "deps/cache")) == "original"
      File.write!(Path.join(snapshot, "deps/cache"), "rebuilt")
      send(worker, :finish)
      wait_until(fn -> not Runtime.verification_active?(ctx.thread.id) end)
      assert File.read!(Path.join(co, "deps/cache")) == "original"
      assert File.read!(Path.join(co, ".git/index")) == index
      refute File.exists?(snapshot)
    end

    test "rejects planning verification on non-spec threads", %{
      workspace: workspace,
      repo_dir: repo_dir,
      tmp_root: tmp_root
    } do
      {:ok, research} =
        Threads.create_thread(workspace, %{
          title: "Research only",
          thread_type: "research",
          repo_path: repo_dir
        })

      {:ok, run} =
        Threads.create_run(research, %{
          checkout_dir: repo_dir,
          run_dir: tmp_root,
          status: "finished"
        })

      assert {:error, :not_a_spec_thread} = Runtime.plan_verification(research, run)
    end
  end

  describe "Real integration with @pathguided/verification-planning CLI" do
    if @real_vp_cli == {:error, :not_found} do
      @describetag skip:
                     "Install verification-plan or set VERIFICATION_PLAN_CLI for real CLI integration"
    end

    test "runs Stage 1 scan+contract and Stage 2 signed Ed25519 execution yielding real SAFE verdict and attaches Verification Evidence to PR",
         %{
           tmp_root: tmp_root,
           repo_dir: repo_dir,
           thread: thread,
           creds_file: creds_file
         } do
      assert {:ok, cli} = @real_vp_cli

      {run, _start_sha} = create_isolated_run!(tmp_root, repo_dir, thread)

      # Make an UNCOMMITTED working-tree change in run.checkout_dir (just like factory-harness!)
      File.write!(Path.join(run.checkout_dir, "src/math.mjs"), """
      export function add(a, b) {
        return a + b;
      }

      export function multiply(a, b) {
        return a * b;
      }
      """)

      File.write!(Path.join(run.checkout_dir, "test/math.test.mjs"), """
      import test from 'node:test';
      import assert from 'node:assert/strict';
      import { add, multiply } from '../src/math.mjs';

      test('add works', () => {
        assert.equal(add(2, 3), 5);
      });

      test('multiply works', () => {
        assert.equal(multiply(3, 4), 12);
      });
      """)

      # Stage 1: derive plan + contract against uncommitted working tree
      assert {:ok, ver1} =
               Runtime.plan_verification(thread, run,
                 cli: cli,
                 enrich_with_ai: false
               )

      wait_until(fn -> not Runtime.verification_active?(thread.id) end, 400)

      planned = Threads.get_verification!(ver1.id)
      assert planned.status == "planned", "Expected planned, got: #{inspect(planned)}"
      assert is_map(planned.plan_json)
      assert is_map(planned.contract_json)
      assert File.regular?(planned.plan_path)
      merge_gates = Enum.filter(planned.plan_json["gates"], &(&1["phase"] == "merge"))
      assert merge_gates != []

      # Stage 2: run merge gates on clean snapshot with host-side Ed25519 signing -> real SAFE verdict!
      assert {:ok, _running} =
               Runtime.run_verification(thread, planned, cli: cli)

      wait_until(fn -> not Runtime.verification_active?(thread.id) end, 400)

      safe = Threads.get_verification!(planned.id)
      assert safe.status == "safe", "Expected SAFE verdict, got: #{inspect(safe.verdict_json)}"
      assert safe.verdict_json["verdict"] == "SAFE"
      assert safe.verdict_json["safeToMerge"] == true
      assert safe.verdict_json["signed"] == true
      assert safe.verdict_json["algorithm"] == "ed25519"
      assert Enum.all?(safe.verdict_json["gates"], &(&1["status"] == "passed"))
      assert safe.summary_markdown =~ "SAFE"
      assert safe.summary_markdown =~ "Signed Ed25519"

      # Verify run.checkout_dir was NEVER mutated (still has the uncommitted changes)
      {wt_status, 0} = System.cmd("git", ["-C", run.checkout_dir, "status", "--porcelain"])
      assert String.trim(wt_status) != ""
      refute File.exists?(Path.join(Path.dirname(safe.plan_path), "snapshot"))

      # Verify GitPr.open_pr default body includes ## Verification Evidence!
      bare_remote = Path.join(tmp_root, "origin.git")
      {_, 0} = System.cmd("git", ["init", "--bare", bare_remote], stderr_to_stdout: true)
      {_, 0} = System.cmd("git", ["-C", repo_dir, "remote", "add", "origin", bare_remote])

      {_, 0} =
        System.cmd("git", ["-C", repo_dir, "push", "-u", "origin", "main"],
          stderr_to_stdout: true
        )

      {_, 0} =
        System.cmd("git", ["-C", run.checkout_dir, "remote", "set-url", "origin", bare_remote])

      test_pid = self()

      gh_fun = fn args, _opts ->
        send(test_pid, {:gh_pr_args, args})
        {"https://github.com/PathGuided/demo/pull/99\n", 0}
      end

      assert {:ok, %{number: 99}} = GitPr.open_pr(thread, run, gh_cmd_fun: gh_fun)
      assert_received {:gh_pr_args, gh_args}
      body_idx = Enum.find_index(gh_args, &(&1 == "--body"))
      pr_body = Enum.at(gh_args, body_idx + 1)
      assert pr_body =~ "## Verification Evidence"
      assert pr_body =~ "`SAFE`"

      # Verify UtilityModel.draft_pr_copy also includes ## Verification Evidence
      cred_opts = [
        credential_store: {:local_file, creds_file},
        pi_auth_path: Path.join(tmp_root, "no-auth.json"),
        pi_models_path: Path.join(tmp_root, "no-models.json"),
        get_env: fn _ -> nil end
      ]

      {:ok, :local_file} = Credentials.put_key(:openrouter, "sk-or-v1-verify-pr-1234", cred_opts)

      fake_http = fn _url, _headers, _payload, _opts ->
        {:ok, 200,
         %{
           "choices" => [
             %{
               "message" => %{
                 "content" =>
                   Jason.encode!(%{
                     "title" => "Add multiply helper",
                     "body" => "## Summary\nAdds `multiply(a, b)`."
                   })
               }
             }
           ]
         }}
      end

      assert {:ok, %{title: "Add multiply helper", body: drafted_body}} =
               UtilityModel.draft_pr_copy(
                 thread,
                 run,
                 Keyword.merge(cred_opts, http_fun: fake_http)
               )

      assert drafted_body =~ "## Verification Evidence"
      assert drafted_body =~ "`SAFE`"
    end

    test "real failing gate yields UNSAFE verdict and builds actionable repair prompt", %{
      tmp_root: tmp_root,
      repo_dir: repo_dir,
      thread: thread
    } do
      assert {:ok, cli} = @real_vp_cli
      {run, _start_sha} = create_isolated_run!(tmp_root, repo_dir, thread)

      # Intentionally broken multiply implementation so real `node --test` fails!
      File.write!(Path.join(run.checkout_dir, "src/math.mjs"), """
      export function add(a, b) {
        return a + b;
      }

      export function multiply(a, b) {
        return a + b;
      }
      """)

      File.write!(Path.join(run.checkout_dir, "test/math.test.mjs"), """
      import test from 'node:test';
      import assert from 'node:assert/strict';
      import { add, multiply } from '../src/math.mjs';

      test('add works', () => {
        assert.equal(add(2, 3), 5);
      });

      test('multiply works', () => {
        assert.equal(multiply(3, 4), 12);
      });
      """)

      assert {:ok, ver1} =
               Runtime.plan_verification(thread, run,
                 cli: cli,
                 enrich_with_ai: false
               )

      wait_until(fn -> not Runtime.verification_active?(thread.id) end, 400)
      planned = Threads.get_verification!(ver1.id)
      assert planned.status == "planned"

      assert {:ok, _} =
               Runtime.run_verification(thread, planned, cli: cli)

      wait_until(fn -> not Runtime.verification_active?(thread.id) end, 400)

      unsafe = Threads.get_verification!(planned.id)
      assert unsafe.status == "unsafe"
      assert unsafe.verdict_json["verdict"] == "UNSAFE"
      assert unsafe.verdict_json["safeToMerge"] == false
      assert Enum.any?(unsafe.verdict_json["gates"], &(&1["status"] == "failed"))

      assert {:ok, repair_prompt} = VerificationServer.build_repair_prompt(unsafe)
      assert repair_prompt =~ "UNSAFE"
      assert repair_prompt =~ "EV-"
      assert repair_prompt =~ "Command:"
    end
  end

  defp init_node_git_repo!(dir) do
    File.mkdir_p!(Path.join(dir, "src"))
    File.mkdir_p!(Path.join(dir, "test"))
    {_, 0} = System.cmd("git", ["init", "-b", "main", dir], stderr_to_stdout: true)
    {_, 0} = System.cmd("git", ["-C", dir, "config", "user.name", "Test User"])
    {_, 0} = System.cmd("git", ["-C", dir, "config", "user.email", "test@example.com"])

    File.write!(
      Path.join(dir, "package.json"),
      Jason.encode!(%{
        "name" => "math-demo",
        "version" => "1.0.0",
        "type" => "module",
        "scripts" => %{"test" => "node --test"}
      })
    )

    File.write!(Path.join(dir, "src/math.mjs"), """
    export function add(a, b) {
      return a + b;
    }
    """)

    File.write!(Path.join(dir, "test/math.test.mjs"), """
    import test from 'node:test';
    import assert from 'node:assert/strict';
    import { add } from '../src/math.mjs';

    test('add works', () => {
      assert.equal(add(2, 3), 5);
    });
    """)

    {_, 0} = System.cmd("git", ["-C", dir, "add", "."])
    {_, 0} = System.cmd("git", ["-C", dir, "commit", "-m", "Initial commit"])
  end

  defp create_isolated_run!(tmp_root, repo_dir, thread) do
    uid = System.unique_integer([:positive])
    checkout_dir = Path.join(tmp_root, "co-#{uid}")
    run_dir = Path.join(tmp_root, "run-#{uid}")
    File.mkdir_p!(run_dir)

    {_, 0} =
      System.cmd("git", ["clone", "--no-hardlinks", repo_dir, checkout_dir],
        stderr_to_stdout: true
      )

    {start_sha, 0} = System.cmd("git", ["-C", checkout_dir, "rev-parse", "HEAD"])
    start_sha = String.trim(start_sha)

    {:ok, run} =
      Threads.create_run(thread, %{
        checkout_dir: checkout_dir,
        run_dir: run_dir,
        status: "finished",
        result_json: %{"outcome" => "finished", "start_commit" => start_sha}
      })

    {run, start_sha}
  end

  defp restore_env(key, nil), do: Application.delete_env(:factory_harness_ui, key)
  defp restore_env(key, val), do: Application.put_env(:factory_harness_ui, key, val)

  defp wait_until(fun, attempts \\ 200)
  defp wait_until(_fun, 0), do: flunk("Condition not met in time")

  defp wait_until(fun, attempts) do
    if fun.() do
      :ok
    else
      Process.sleep(25)
      wait_until(fun, attempts - 1)
    end
  end
end
