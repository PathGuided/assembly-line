defmodule FactoryHarnessUi.Qa.RunnerAndHandoffsTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{FrozenData, Journeys, Qa, Repo, SpecFiles, Threads, Workspaces}
  alias FactoryHarnessUi.Qa.Runner

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    repo_web = Path.join(root, "marketing")
    repo_app = Path.join(root, "app")
    state_dir = Path.join(root, "state")
    creds_dir = Path.join(root, "creds")
    File.mkdir_p!(repo_web)
    File.mkdir_p!(repo_app)
    File.mkdir_p!(state_dir)
    File.mkdir_p!(creds_dir)

    prev_state = Application.get_env(:factory_harness_ui, :state_dir)
    prev_creds = Application.get_env(:factory_harness_ui, :credentials_dir)
    Application.put_env(:factory_harness_ui, :state_dir, state_dir)
    Application.put_env(:factory_harness_ui, :credentials_dir, creds_dir)

    on_exit(fn ->
      if prev_state == nil,
        do: Application.delete_env(:factory_harness_ui, :state_dir),
        else: Application.put_env(:factory_harness_ui, :state_dir, prev_state)

      if prev_creds == nil,
        do: Application.delete_env(:factory_harness_ui, :credentials_dir),
        else: Application.put_env(:factory_harness_ui, :credentials_dir, prev_creds)
    end)

    {:ok, ws} =
      Workspaces.create_workspace(%{
        name: "QA Runner Lab",
        repo_paths: [repo_web, repo_app]
      })

    %{
      ws: ws,
      root: root,
      state_dir: state_dir,
      creds_dir: creds_dir,
      repo_web: repo_web,
      repo_app: repo_app
    }
  end

  defp write_executable!(path, body) do
    File.write!(path, body)
    File.chmod!(path, 0o755)
    path
  end

  defp publish_sqlite!(ws, root, id) do
    source = Path.join(root, "#{id}.sqlite")
    {:ok, db} = Exqlite.Sqlite3.open(source)
    :ok = Exqlite.Sqlite3.execute(db, "CREATE TABLE orders(id INTEGER PRIMARY KEY);")
    :ok = Exqlite.Sqlite3.close(db)

    {:ok, rev} =
      FrozenData.publish_revision(
        ws,
        %{
          "id" => id,
          "description" => "Seeded QA SQLite fixture",
          "parameters" => %{"service_date" => "2027-01-15"}
        },
        [%{path: "payload/qa.sqlite", role: "data", format: "sqlite", source_path: source}]
      )

    rev
  end

  describe "Qa.Runner execution, confinement, FrozenData & Product Graph loop" do
    test "executes scenarios, measures PNG IHDR, attaches capture to SCRN-001, boots+releases FrozenData, and removes auth temp file",
         %{ws: ws, root: root} do
      rev = publish_sqlite!(ws, root, "qa-seed")

      {:ok, _} =
        Journeys.upsert_surface(ws, %{
          "screen_id" => "SCRN-001",
          "slug" => "checkout",
          "name" => "Checkout",
          "repository" => "app",
          "route_pattern" => "/checkout",
          "implementation_status" => "live"
        })

      {:ok, site} =
        Qa.create_site(ws, %{
          slug: "local-app",
          name: "Local App",
          base_url: "http://localhost:4000",
          repository: "app",
          frozen_dataset_ref: rev.ref
        })

      {:ok, site} =
        Qa.put_auth_profile(ws, site, %{
          "cookies" => [%{"name" => "sid", "value" => "secret-session-cookie"}],
          "origins" => []
        })

      {:ok, suite} =
        Qa.create_suite(ws, %{
          site_id: site.id,
          slug: "checkout-qa",
          title: "Checkout QA",
          surface_ids_json: ["SCRN-001"],
          scenarios_json: [
            %{
              "id" => "checkout",
              "name" => "Checkout loads",
              "route" => "/checkout",
              "screen_id" => "SCRN-001"
            },
            %{"id" => "evil-path", "name" => "Traversal attempt", "route" => "/bad"}
          ]
        })

      marker_file = Path.join(root, "runner_observed.json")

      # Stub node script that validates config, auth 0600 temp file, FrozenData env, writes a real PNG header, and emits NDJSON
      stub_script =
        write_executable!(
          Path.join(root, "stub_runner.mjs"),
          """
          #!/usr/bin/env node
          import fs from "node:fs";
          import path from "node:path";

          const cfgIdx = process.argv.indexOf("--config");
          const cfg = JSON.parse(fs.readFileSync(process.argv[cfgIdx + 1], "utf8"));
          const authPath = cfg.storageStatePath;
          const authExists = Boolean(authPath && fs.existsSync(authPath));
          const authMode = authExists ? (fs.statSync(authPath).mode & 0o777) : null;

          fs.writeFileSync(#{Jason.encode!(marker_file)}, JSON.stringify({
            authPath,
            authExists,
            authMode,
            frozenRef: process.env.FROZEN_DATASET_REF || null,
            databaseUrl: process.env.DATABASE_URL || null
          }));

          // Valid 25-byte PNG header with 1440x900 IHDR
          const png = Buffer.from([
            137, 80, 78, 71, 13, 10, 26, 10,
            0, 0, 0, 13,
            73, 72, 68, 82,
            0, 0, 5, 160,
            0, 0, 3, 132,
            8, 2, 0, 0, 0,
            0, 0, 0, 0
          ]);
          fs.writeFileSync(path.join(cfg.capturesDir, "checkout.png"), png);

          process.stdout.write(JSON.stringify({
            type: "scenario_result",
            scenario_id: "checkout",
            title: "Checkout loads",
            screen_id: "SCRN-001",
            route: "/checkout",
            pillars: {
              functional: { state: "pass", reason: "200 OK" },
              visual: { state: "fail", verified: true, capture: "captures/checkout.png", reason: "Button clipped" },
              console: { state: "pass", reason: "Clean" },
              a11y: { state: "pass", reason: "Clean" }
            },
            capture_rel_path: "captures/checkout.png",
            pins: [{ number: 1, x: 400, y: 200, severity: "p1", label: "Clipped CTA" }],
            console_errors: [],
            duration_ms: 42
          }) + "\\n");

          process.stdout.write(JSON.stringify({
            type: "scenario_result",
            scenario_id: "evil-path",
            title: "Traversal attempt",
            route: "/bad",
            pillars: {
              functional: { state: "pass" }
            },
            capture_rel_path: "../../etc/passwd",
            console_errors: [],
            duration_ms: 10
          }) + "\\n");
          """
        )

      assert {:ok, finished} =
               Runner.run_sync(ws, suite,
                 runner_script: stub_script,
                 attach_captures: true
               )

      assert finished.status == "failed"
      assert finished.open_p1_count == 1
      assert length(finished.scenario_results) == 2

      [checkout_res, traversal_res] = finished.scenario_results
      assert checkout_res.status == "fail"
      assert checkout_res.capture_rel_path == "captures/checkout.png"
      assert checkout_res.capture_width == 1440
      assert checkout_res.capture_height == 900

      # Honest :unassessed when required pillars missing, and path traversal rejected!
      assert traversal_res.status == "unassessed"
      assert is_nil(traversal_res.capture_rel_path)
      assert is_nil(traversal_res.capture_width)

      # Runner saw FrozenData env and 0600 auth file, and BOTH were cleaned up afterward!
      observed = Jason.decode!(File.read!(marker_file))
      assert observed["frozenRef"] == rev.ref
      assert String.starts_with?(observed["databaseUrl"], "sqlite://")
      assert observed["authExists"] == true
      assert observed["authMode"] == 0o600
      refute File.exists?(observed["authPath"])
      assert FrozenData.list_active_runs(ws.id) == []

      # Live capture was attached to SCRN-001 in Product Graph
      {:ok, %{record: updated_surface}} = Journeys.get_surface(ws, "SCRN-001")
      assert is_binary(updated_surface.live_capture_path)
      assert String.starts_with?(updated_surface.live_capture_path, "captures/")
    end

    test "cleans up auth temp file when runner crashes and supports cancellation + orphan reconciliation",
         %{ws: ws, root: root} do
      {:ok, site} =
        Qa.create_site(ws, %{
          slug: "crash-site",
          name: "Crash Site",
          base_url: "http://localhost:4000"
        })

      {:ok, _} =
        Qa.put_auth_profile(ws, site, %{
          "cookies" => [%{"name" => "tok", "value" => "must-not-leak"}],
          "origins" => []
        })

      {:ok, suite} =
        Qa.create_suite(ws, %{
          site_id: site.id,
          slug: "crash-suite",
          title: "Crash Suite",
          scenarios_json: [%{"id" => "s1", "name" => "Slow", "route" => "/"}]
        })

      auth_marker = Path.join(root, "crash_auth_path.txt")

      crash_script =
        write_executable!(
          Path.join(root, "crash_runner.mjs"),
          """
          #!/usr/bin/env node
          import fs from "node:fs";
          const cfg = JSON.parse(fs.readFileSync(process.argv[process.argv.indexOf("--config") + 1], "utf8"));
          fs.writeFileSync(#{Jason.encode!(auth_marker)}, cfg.storageStatePath || "");
          process.stdout.write(JSON.stringify({ type: "error", code: "boom", message: "Browser crashed" }) + "\\n");
          process.exit(1);
          """
        )

      assert {:ok, crashed_run} = Runner.run_sync(ws, suite, runner_script: crash_script)
      assert crashed_run.status == "error"
      assert crashed_run.error_message =~ "Browser crashed"
      auth_path = String.trim(File.read!(auth_marker))
      assert auth_path != ""
      refute File.exists?(auth_path)

      # Cancellation of a slow running process
      slow_script =
        write_executable!(
          Path.join(root, "slow_runner.mjs"),
          """
          #!/usr/bin/env node
          setTimeout(() => process.exit(0), 30000);
          """
        )

      assert {:ok, active_run} = Runner.start_run(ws, suite, runner_script: slow_script)
      Process.sleep(100)
      assert Runner.active?(active_run.id)
      assert :ok = Runner.cancel_run(active_run.id)
      refute Runner.active?(active_run.id)
      assert Qa.get_run(ws.id, active_run.id).status == "cancelled"

      # Orphan reconciliation marks stuck queued/running DB rows as error
      {:ok, orphan} = Qa.create_run(ws, suite, %{status: "running"})
      assert {:ok, %{reconciled: 1}} = Runner.reconcile_orphans()
      reconciled = Qa.get_run(ws.id, orphan.id)
      assert reconciled.status == "error"
      assert reconciled.error_message =~ "Server restarted"
    end
  end

  # mix test --only runner_safety test/factory_harness_ui/qa/runner_and_handoffs_test.exs
  describe "runner safeguards" do
    @describetag :runner_safety
    setup %{ws: ws} do
      {:ok, site} =
        Qa.create_site(ws, %{slug: "local", name: "Local", base_url: "http://localhost:4000"})

      {:ok, suite} =
        Qa.create_suite(ws, %{
          site_id: site.id,
          slug: "smoke",
          title: "Smoke",
          scenarios_json: [%{"id" => "home", "name" => "Home", "route" => "/"}]
        })

      {:ok, _} =
        Qa.put_auth_profile(ws, site, %{
          "cookies" => [%{"name" => "sid", "value" => "private-cookie"}],
          "origins" => [
            %{
              "origin" => site.base_url,
              "localStorage" => [%{"name" => "token", "value" => "private-token"}]
            }
          ]
        })

      %{suite: suite}
    end

    @tag :runner_launch_failure
    test "a failed launch removes decrypted state and finishes the run", %{
      ws: ws,
      suite: suite,
      root: root
    } do
      pattern = Path.join(System.tmp_dir!(), "pal_qa_run_auth_#{suite.site_id}_*")
      before = Path.wildcard(pattern)
      assert {:ok, run} = Runner.run_sync(ws, suite, node_bin: Path.join(root, "absent"))
      assert run.status == "error"
      assert run.finished_at
      assert Path.wildcard(pattern) == before
      assert File.ls!(run.artifacts_dir) == ["captures"]
    end

    @tag :runner_link
    test "refuses a linked run root before creating artifacts", %{
      ws: ws,
      suite: suite,
      root: root
    } do
      base = Runner.captures_dir_for_run(ws.id, 1) |> Path.dirname() |> Path.dirname()
      outside = Path.join(root, "outside")
      File.mkdir_p!(Path.dirname(base))
      File.mkdir!(outside)
      File.ln_s!(outside, base)
      assert {:ok, run} = Runner.run_sync(ws, suite)
      assert run.status == "error"
      assert run.error_message =~ "unsafe_path"
      assert File.ls!(outside) == []
    end

    @tag :runner_snapshot
    test "executes the saved suite and filters browser diagnostics before storage", %{
      ws: ws,
      suite: stale,
      root: root
    } do
      {:ok, _} =
        Qa.update_suite(ws, stale, %{
          scenarios_json: [%{"id" => "new", "name" => "New", "route" => "/new"}]
        })

      script =
        write_executable!(Path.join(root, "diagnostics.mjs"), """
        import fs from "node:fs";
        const cfg = JSON.parse(fs.readFileSync(process.argv.at(-1)));
        fs.writeFileSync(cfg.capturesDir + "/new.png", "invalid PNG");
        console.log(JSON.stringify({
          type: "scenario_result", scenario_id: cfg.scenarios[0].id,
          capture_rel_path: "captures/new.png",
          pillars: {console: {state: "fail", reason: "private-cookie"}},
          console_errors: [
            {kind: "http", status: 403, url: "https://example.org/file?signature=private-key"},
            {kind: "console", message: "private-token https://example.org/file?signature=private-key"}
          ]
        }));
        """)

      assert {:ok, run} = Runner.run_sync(ws, stale, runner_script: script)
      assert run.status == "failed"
      assert [result] = run.scenario_results
      assert result.scenario_id == "new"
      assert result.capture_rel_path == nil
      assert result.pillars_json["console"]["reason"] == "[REDACTED]"
      assert [http, console] = result.console_errors_json
      assert http["url"] == "https://example.org/file"
      assert console["message"] == "[REDACTED] https://example.org/file"
      refute result.failure_group_key =~ "private"
    end

    @tag :runner_partial
    test "a passing result cannot hide a failed process or a missing scenario", %{
      ws: ws,
      suite: suite,
      root: root
    } do
      script =
        write_executable!(Path.join(root, "partial.mjs"), """
        import fs from "node:fs";
        const cfg = JSON.parse(fs.readFileSync(process.argv.at(-1)));
        console.log(JSON.stringify({type: "scenario_result", scenario_id: "home",
          pillars: {functional: "pass", visual: "pass", console: "pass", a11y: "pass"}}));
        if (cfg.scenarios.length === 1) process.exitCode = 1;
        """)

      assert {:ok, failed} = Runner.run_sync(ws, suite, runner_script: script)
      assert failed.status == "error"
      assert [%{status: "pass"}] = failed.scenario_results

      {:ok, suite} =
        Qa.update_suite(ws, suite, %{
          scenarios_json:
            suite.scenarios_json ++ [%{"id" => "next", "name" => "Next", "route" => "/next"}]
        })

      assert {:ok, partial} = Runner.run_sync(ws, suite, runner_script: script)
      assert partial.status == "error"
      assert partial.error_message =~ "one result per scenario"
    end

    @tag :runner_timeout
    test "a synchronous timeout cancels the worker instead of returning a running result", %{
      ws: ws,
      suite: suite,
      root: root
    } do
      script = write_executable!(Path.join(root, "waiting.mjs"), "setTimeout(() => {}, 30000);")
      assert {:error, :timeout} = Runner.run_sync(ws, suite, runner_script: script, timeout: 0)
      run = Qa.latest_run_for_suite(suite.id)
      assert run.status == "cancelled"
      refute Runner.active?(run.id)
    end
  end

  describe "Qa.Handoffs Spec vs Cross-Repo Epic creation" do
    test "spawns a scoped Spec thread for single-repo failure and multi-repo Epic for cross-repo seam failure",
         %{ws: ws, root: root} do
      rev = publish_sqlite!(ws, root, "handoff-seed")

      {:ok, _} =
        Journeys.upsert_surface(ws, %{
          "screen_id" => "SCRN-001",
          "slug" => "pricing",
          "name" => "Pricing",
          "repository" => "marketing",
          "route_pattern" => "/pricing",
          "implementation_status" => "live"
        })

      {:ok, _} =
        Journeys.upsert_surface(ws, %{
          "screen_id" => "SCRN-002",
          "slug" => "signup",
          "name" => "Sign Up",
          "repository" => "app",
          "route_pattern" => "/signup",
          "implementation_status" => "live"
        })

      {:ok, _} =
        Journeys.upsert_surface(ws, %{
          "screen_id" => "SCRN-003",
          "slug" => "settings",
          "name" => "Settings",
          "repository" => "app",
          "route_pattern" => "/settings",
          "implementation_status" => "live"
        })

      {:ok, _} =
        Journeys.upsert_journey(ws, %{
          "journey_id" => "JRNY-001",
          "slug" => "trial-signup",
          "title" => "Trial Signup",
          "status" => "live",
          "steps" => [
            %{
              "order" => 1,
              "id" => "s1",
              "screen_id" => "SCRN-001",
              "trigger_cta" => "Start Trial"
            },
            %{"order" => 2, "id" => "s2", "screen_id" => "SCRN-002"}
          ]
        })

      {:ok, site} =
        Qa.create_site(ws, %{
          slug: "prod-sim",
          name: "Prod Sim",
          base_url: "http://localhost:4000",
          repository: "app",
          frozen_dataset_ref: rev.ref
        })

      {:ok, suite} =
        Qa.create_suite(ws, %{
          site_id: site.id,
          slug: "signup-e2e",
          title: "Signup E2E",
          journey_id: "JRNY-001",
          surface_ids_json: ["SCRN-001", "SCRN-002", "SCRN-003"],
          scenarios_json: [
            %{
              "id" => "settings-fail",
              "name" => "Settings save",
              "route" => "/settings",
              "screen_id" => "SCRN-003"
            },
            %{
              "id" => "seam-fail",
              "name" => "Pricing to Signup",
              "route" => "/signup",
              "screen_id" => "SCRN-002"
            }
          ]
        })

      {:ok, run} = Qa.create_run(ws, suite, %{status: "failed"})

      {:ok, single_res} =
        Qa.record_scenario_result(run, %{
          scenario_id: "settings-fail",
          title: "Settings save",
          screen_id: "SCRN-003",
          route: "/settings",
          status: "fail",
          pillars_json: %{"functional" => %{"state" => "fail", "reason" => "HTTP 500"}},
          capture_rel_path: "captures/settings.png",
          console_errors_json: [
            %{"kind" => "http", "status" => 500, "url" => "http://localhost:4000/api/settings"}
          ],
          failure_group_key: "http:500:/api/settings"
        })

      {:ok, seam_res} =
        Qa.record_scenario_result(run, %{
          scenario_id: "seam-fail",
          title: "Pricing to Signup",
          screen_id: "SCRN-002",
          route: "/signup",
          status: "fail",
          pillars_json: %{"functional" => %{"state" => "fail", "reason" => "Lost plan param"}},
          capture_rel_path: "captures/signup.png",
          failure_group_key: "route:/signup:functional"
        })

      # Single-repo isolated surface -> Spec thread
      assert {:ok, %{kind: :spec, thread: spec_thread}} =
               Qa.spawn_fix_for_result(ws, run, single_res)

      assert spec_thread.thread_type == "spec"
      assert Path.basename(spec_thread.repo_path) == "app"
      [msg] = Threads.list_messages(spec_thread.id)
      assert msg.body =~ rev.ref
      assert msg.body =~ "HTTP 500"
      assert msg.body =~ "/qa-runs/#{run.id}/captures/settings.png"
      assert {:ok, ctx_md} = SpecFiles.read_file(spec_thread, "qa-context.md")
      assert ctx_md =~ "SCRN-003"

      # Cross-repo seam surface (SCRN-002 connected to marketing SCRN-001) -> Multi-repo Epic!
      assert {:ok, %{kind: :epic, epic: epic, threads: epic_threads}} =
               Qa.spawn_fix_for_result(ws, run, seam_res)

      assert epic.title =~ "Pricing to Signup"
      assert length(epic_threads) == 2

      assert Enum.map(epic_threads, &Path.basename(&1.repo_path)) |> Enum.sort() == [
               "app",
               "marketing"
             ]

      # Read-only workspace cannot spawn handoffs
      Repo.update!(
        Ecto.Changeset.change(ws,
          sync_mode: "linked",
          cloud_user_id: "u-1",
          cloud_role: "viewer"
        )
      )

      assert {:error, :read_only} = Qa.spawn_fix_for_result(ws, run, single_res)
    end
  end
end
