defmodule FactoryHarnessUi.Qa.VerificationAndToolboxTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Journeys, Qa, Runtime, Threads, Toolbox, UnifiedSearch, Workspaces}

  @stub_cli %{exec: "/usr/bin/env", prefix_args: ["verification-plan"]}

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    repo_dir = Path.join(root, "app")
    state_dir = Path.join(root, "state")
    creds_dir = Path.join(root, "creds")
    File.mkdir_p!(repo_dir)
    File.mkdir_p!(state_dir)
    File.mkdir_p!(creds_dir)

    prev_state = Application.get_env(:factory_harness_ui, :state_dir)
    prev_creds = Application.get_env(:factory_harness_ui, :credentials_dir)
    Application.put_env(:factory_harness_ui, :state_dir, state_dir)
    Application.put_env(:factory_harness_ui, :credentials_dir, creds_dir)

    on_exit(fn ->
      restore_env(:state_dir, prev_state)
      restore_env(:credentials_dir, prev_creds)
    end)

    {:ok, ws} = Workspaces.create_workspace(%{name: "QA Gate Lab", repo_paths: [repo_dir]})
    {:ok, other_ws} = Workspaces.create_workspace(%{name: "Other Lab", repo_paths: [repo_dir]})

    %{ws: ws, other_ws: other_ws, root: root, state_dir: state_dir, repo_dir: repo_dir}
  end

  defp restore_env(key, nil), do: Application.delete_env(:factory_harness_ui, key)
  defp restore_env(key, val), do: Application.put_env(:factory_harness_ui, key, val)

  defp write_executable!(path, body) do
    File.write!(path, body)
    File.chmod!(path, 0o755)
    path
  end

  defp init_git_repo!(repo_dir) do
    {_, 0} = System.cmd("git", ["init", "-q"], cd: repo_dir)
    {_, 0} = System.cmd("git", ["config", "user.email", "test@example.com"], cd: repo_dir)
    {_, 0} = System.cmd("git", ["config", "user.name", "Test"], cd: repo_dir)
    File.mkdir_p!(Path.join(repo_dir, "lib"))
    File.write!(Path.join(repo_dir, "lib/checkout.ex"), "defmodule Checkout, do: :ok\n")
    {_, 0} = System.cmd("git", ["add", "."], cd: repo_dir)
    {_, 0} = System.cmd("git", ["commit", "-q", "-m", "init"], cd: repo_dir)
    {base_sha, 0} = System.cmd("git", ["rev-parse", "HEAD"], cd: repo_dir)

    File.write!(Path.join(repo_dir, "lib/checkout.ex"), "defmodule Checkout, do: :updated\n")
    {_, 0} = System.cmd("git", ["add", "."], cd: repo_dir)
    {_, 0} = System.cmd("git", ["commit", "-q", "-m", "touch checkout"], cd: repo_dir)
    String.trim(base_sha)
  end

  defp setup_verification!(ws, root, state_dir, repo_dir, base_sha) do
    {:ok, _} =
      FactoryHarnessUi.VerificationKeys.ensure_keypair(
        state_dir: state_dir,
        verification_plan_cli: Path.join(root, "absent-cli")
      )

    {:ok, thread} = Threads.create_thread(ws, %{title: "Checkout tweak", repo_path: repo_dir})

    run_dir = Path.join(root, "run_#{System.unique_integer([:positive])}")
    checkout_dir = Path.join(run_dir, "checkout")
    File.mkdir_p!(checkout_dir)
    {_, 0} = System.cmd("git", ["clone", "-q", repo_dir, checkout_dir])

    {:ok, run} =
      Threads.create_run(thread, %{
        status: "finished",
        outcome: "finished",
        result_json: %{"start_commit" => base_sha},
        run_dir: run_dir,
        checkout_dir: checkout_dir
      })

    plan_path = Path.join(run_dir, "verification/evidence-plan.json")
    receipts_dir = Path.join(run_dir, "verification/receipts")
    File.mkdir_p!(Path.dirname(plan_path))

    plan = %{
      "schemaVersion" => 2,
      "gates" => [
        %{
          "id" => "EV-1",
          "phase" => "merge",
          "required" => true,
          "title" => "Unit tests",
          "command" => "mix test"
        }
      ]
    }

    File.write!(plan_path, Jason.encode!(plan, pretty: true))

    {:ok, ver} =
      Threads.create_verification(thread, %{
        run_id: run.id,
        status: "planned",
        plan_path: plan_path,
        receipts_dir: receipts_dir,
        plan_json: plan
      })

    {thread, ver}
  end

  defp wait_until(fun, attempts \\ 160)
  defp wait_until(_fun, 0), do: flunk("Timed out waiting for verification")

  defp wait_until(fun, attempts) do
    if fun.() do
      :ok
    else
      Process.sleep(25)
      wait_until(fun, attempts - 1)
    end
  end

  defp stub_safe_cli do
    fn _exec, args, _opts ->
      case args do
        ["verification-plan", "run" | _] ->
          {Jason.encode!(%{
             "results" => [%{"ok" => true, "exitCode" => 0, "durationMs" => 5}],
             "receipts" => [
               %{
                 "signature" => %{"algorithm" => "ed25519", "value" => "sig"},
                 "evidenceDigest" => "dig"
               }
             ]
           }), 0}

        ["verification-plan", "verdict" | _] ->
          {Jason.encode!(%{"verdict" => "SAFE", "reasons" => []}), 0}
      end
    end
  end

  describe "VerificationServer Q2 QA Gate integration" do
    setup %{ws: ws, repo_dir: repo_dir} do
      base_sha = init_git_repo!(repo_dir)

      {:ok, _} =
        Journeys.upsert_surface(ws, %{
          "screen_id" => "SCRN-001",
          "slug" => "checkout",
          "name" => "Checkout",
          "repository" => "app",
          "route_pattern" => "/checkout",
          "source_files" => ["lib/checkout.ex"],
          "implementation_status" => "live"
        })

      {:ok, site} =
        Qa.create_site(ws, %{
          slug: "app",
          name: "App",
          base_url: "http://localhost:4000",
          repository: "app"
        })

      {:ok, suite} =
        Qa.create_suite(ws, %{
          site_id: site.id,
          slug: "checkout-gate",
          title: "Checkout Gate",
          surface_ids_json: ["SCRN-001"],
          include_in_verification: true,
          scenarios_json: [
            %{
              "id" => "checkout",
              "name" => "Checkout",
              "route" => "/checkout",
              "screen_id" => "SCRN-001"
            }
          ]
        })

      %{base_sha: base_sha, suite: suite}
    end

    # mix test --only qa_gate_lifecycle test/factory_harness_ui/qa/verification_and_toolbox_test.exs
    @tag :qa_gate_lifecycle
    test "an unavailable base leaves applicable QA unassessed without starting a run",
         %{ws: ws, root: root, state_dir: state_dir, repo_dir: repo_dir} do
      {thread, verification} = setup_verification!(ws, root, state_dir, repo_dir, nil)

      assert {:ok, _} =
               Runtime.run_verification(thread, verification,
                 cli: @stub_cli,
                 cmd_fun: stub_safe_cli()
               )

      wait_until(fn -> not Runtime.verification_active?(thread.id) end)

      result = Threads.get_verification!(verification.id)
      assert result.status == "incomplete"

      assert Enum.any?(
               result.verdict_json["gates"],
               &(&1["id"] == "qa_suite:checkout-gate" and &1["status"] == "unassessed")
             )

      assert Qa.list_runs(ws) == []
    end

    @tag :qa_gate_lifecycle
    test "renaming a mapped source starts QA and stopping verification cancels its runner",
         %{ws: ws, root: root, state_dir: state_dir, repo_dir: repo_dir, suite: suite} do
      {head, 0} = System.cmd("git", ["rev-parse", "HEAD"], cd: repo_dir)

      {thread, verification} =
        setup_verification!(ws, root, state_dir, repo_dir, String.trim(head))

      checkout = Threads.get_run(verification.run_id).checkout_dir
      File.rename!(Path.join(checkout, "lib/checkout.ex"), Path.join(checkout, "lib/moved.ex"))
      script = write_executable!(Path.join(root, "wait.mjs"), "setTimeout(() => {}, 15000);")

      assert {:ok, _} =
               Runtime.run_verification(thread, verification,
                 cli: @stub_cli,
                 cmd_fun: stub_safe_cli(),
                 qa_runner_opts: [runner_script: script]
               )

      wait_until(fn -> match?(%{status: "running"}, Qa.latest_run_for_suite(suite.id)) end)
      run = Qa.latest_run_for_suite(suite.id)
      assert run.verification_id == verification.id
      assert :ok = Runtime.stop_verification(thread.id)
      wait_until(fn -> not Qa.run_active?(run.id) end)
      assert Qa.get_run(ws, run.id).status == "cancelled"
    end

    test "fails closed to UNSAFE on failing QA gate, INCOMPLETE on unassessed QA gate, and SAFE when QA passes",
         %{ws: ws, root: root, state_dir: state_dir, repo_dir: repo_dir, base_sha: base_sha} do
      # 1. Failing QA suite -> overrides SAFE CLI verdict to UNSAFE
      failing_script =
        write_executable!(
          Path.join(root, "fail_qa.mjs"),
          """
          #!/usr/bin/env node
          process.stdout.write(JSON.stringify({
            type: "scenario_result",
            scenario_id: "checkout",
            title: "Checkout",
            screen_id: "SCRN-001",
            route: "/checkout",
            pillars: {
              functional: { state: "fail", reason: "Submit button broken" },
              visual: { state: "pass" },
              console: { state: "pass" },
              a11y: { state: "pass" }
            },
            console_errors: [],
            duration_ms: 15
          }) + "\\n");
          """
        )

      {t1, v1} = setup_verification!(ws, root, state_dir, repo_dir, base_sha)

      assert {:ok, _} =
               Runtime.run_verification(t1, v1,
                 cli: @stub_cli,
                 cmd_fun: stub_safe_cli(),
                 qa_runner_opts: [runner_script: failing_script, attach_captures: false]
               )

      wait_until(fn -> not Runtime.verification_active?(t1.id) end)
      fin1 = Threads.get_verification!(v1.id)
      assert fin1.status == "unsafe"
      assert fin1.verdict_json["verdict"] == "UNSAFE"

      assert Enum.any?(
               fin1.verdict_json["gates"],
               &(&1["id"] == "qa_suite:checkout-gate" and &1["status"] == "failed")
             )

      assert [%{"suite_slug" => "checkout-gate", "status" => "failed"}] =
               fin1.verdict_json["qa_runs"]

      # 2. Unassessed QA suite -> overrides SAFE CLI verdict to INCOMPLETE
      unassessed_script =
        write_executable!(
          Path.join(root, "unassessed_qa.mjs"),
          """
          #!/usr/bin/env node
          process.stdout.write(JSON.stringify({
            type: "scenario_result",
            scenario_id: "checkout",
            title: "Checkout",
            screen_id: "SCRN-001",
            route: "/checkout",
            pillars: {
              functional: { state: "pass" },
              visual: { state: "unassessed" },
              console: { state: "pass" },
              a11y: { state: "pass" }
            },
            console_errors: [],
            duration_ms: 10
          }) + "\\n");
          """
        )

      {t2, v2} = setup_verification!(ws, root, state_dir, repo_dir, base_sha)

      assert {:ok, _} =
               Runtime.run_verification(t2, v2,
                 cli: @stub_cli,
                 cmd_fun: stub_safe_cli(),
                 qa_runner_opts: [runner_script: unassessed_script, attach_captures: false]
               )

      wait_until(fn -> not Runtime.verification_active?(t2.id) end)
      fin2 = Threads.get_verification!(v2.id)
      assert fin2.status == "incomplete"
      assert fin2.verdict_json["verdict"] == "INCOMPLETE"

      # 3. Passing QA suite -> preserves SAFE verdict
      passing_script =
        write_executable!(
          Path.join(root, "pass_qa.mjs"),
          """
          #!/usr/bin/env node
          process.stdout.write(JSON.stringify({
            type: "scenario_result",
            scenario_id: "checkout",
            title: "Checkout",
            screen_id: "SCRN-001",
            route: "/checkout",
            pillars: {
              functional: { state: "pass" },
              visual: { state: "pass" },
              console: { state: "pass" },
              a11y: { state: "pass" }
            },
            console_errors: [],
            duration_ms: 10
          }) + "\\n");
          """
        )

      {t3, v3} = setup_verification!(ws, root, state_dir, repo_dir, base_sha)

      assert {:ok, _} =
               Runtime.run_verification(t3, v3,
                 cli: @stub_cli,
                 cmd_fun: stub_safe_cli(),
                 qa_runner_opts: [runner_script: passing_script, attach_captures: false]
               )

      wait_until(fn -> not Runtime.verification_active?(t3.id) end)
      fin3 = Threads.get_verification!(v3.id)
      assert fin3.status == "safe"
      assert fin3.verdict_json["verdict"] == "SAFE"
      assert hd(fin3.verdict_json["gates"])["signed"]
      assert fin3.verdict_json["signed"] == false
      assert is_nil(fin3.verdict_json["algorithm"])

      assert Enum.any?(
               fin3.verdict_json["gates"],
               &(&1["id"] == "qa_suite:checkout-gate" and &1["status"] == "passed")
             )
    end
  end

  describe "JourneysLive QA results & Run QA CTA, Toolbox & UnifiedSearch" do
    test "scopes QA tools to the workspace and opens the run from search and journey details",
         %{conn: conn, ws: ws, other_ws: other_ws} do
      {:ok, _} =
        Journeys.upsert_surface(ws, %{
          "screen_id" => "SCRN-001",
          "slug" => "checkout",
          "name" => "Checkout",
          "repository" => "app",
          "route_pattern" => "/checkout",
          "implementation_status" => "live"
        })

      {:ok, _} =
        Journeys.upsert_journey(ws, %{
          "journey_id" => "JRNY-001",
          "slug" => "checkout-flow",
          "title" => "Checkout Flow",
          "status" => "live",
          "steps" => [%{"order" => 1, "id" => "s1", "screen_id" => "SCRN-001"}]
        })

      {:ok, site} =
        Qa.create_site(ws, %{
          slug: "app",
          name: "App",
          base_url: "http://localhost:4000",
          repository: "app"
        })

      {:ok, _} =
        Qa.put_auth_profile(ws, site, %{
          "cookies" => [%{"name" => "sid", "value" => "never-expose-me"}],
          "origins" => []
        })

      {:ok, suite} =
        Qa.create_suite(ws, %{
          site_id: site.id,
          slug: "checkout-e2e",
          title: "Checkout E2E",
          journey_id: "JRNY-001",
          surface_ids_json: ["SCRN-001"],
          scenarios_json: [
            %{
              "id" => "cart",
              "name" => "Checkout cart",
              "route" => "/checkout",
              "screen_id" => "SCRN-001"
            }
          ]
        })

      {:ok, run} = Qa.create_run(ws, suite, %{status: "failed", open_p1_count: 1})

      {:ok, _} =
        Qa.record_scenario_result(run, %{
          scenario_id: "cart",
          title: "Checkout cart",
          screen_id: "SCRN-001",
          route: "/checkout",
          status: "fail",
          pillars_json: %{"functional" => %{"state" => "fail", "reason" => "HTTP 500"}},
          console_errors_json: [
            %{"kind" => "http", "status" => 500, "url" => "http://localhost:4000/api/cart"}
          ],
          failure_group_key: "http:500:/api/cart"
        })

      # Toolbox definitions include list_qa_suites & inspect_qa_run
      names = Enum.map(Toolbox.conversation_tool_definitions(), &get_in(&1, ["function", "name"]))
      assert "list_qa_suites" in names
      assert "inspect_qa_run" in names

      # Execute read-only tools and confirm zero auth leakage + cross-workspace isolation
      assert {:ok, list_res} = Toolbox.execute_read_tool("list_qa_suites", %{}, %{workspace: ws})
      assert list_res.count == 1
      assert list_res.open_p1_count == 1
      refute inspect(list_res) =~ "never-expose-me"

      assert {:ok, run_res} =
               Toolbox.execute_read_tool("inspect_qa_run", %{"suite_slug" => "checkout-e2e"}, %{
                 workspace: ws
               })

      assert run_res.run_id == run.id
      assert run_res.status == "failed"
      assert length(run_res.failure_groups) == 1
      refute inspect(run_res) =~ "never-expose-me"

      assert {:error, :not_found} =
               Toolbox.execute_read_tool("inspect_qa_run", %{"run_id" => run.id}, %{
                 workspace: other_ws
               })

      # UnifiedSearch returns QA suite hit linking directly to the QA run
      {:ok, %{results: hits}} = UnifiedSearch.query(ws, "checkout-e2e", "all")
      qa_hit = Enum.find(hits, &(&1.source == :qa))
      assert qa_hit != nil
      assert qa_hit.url == "/workspaces/#{ws.id}/qa/runs/#{run.id}"

      {:ok, thread} = Threads.create_thread(ws, %{title: "QA search"})
      {:ok, search, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
      render_click(search, "open_search")
      render_click(search, "search_scope", %{"scope" => "journeys"})
      render_submit(search, "search_submit", %{"query" => suite.slug})
      render_async(search)
      search |> element("#search-results button", suite.title) |> render_click()
      assert_redirect(search, qa_hit.url)

      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/journeys/JRNY-001")
      view |> element("#lens-tab-promises") |> render_click()
      view |> element("#journey-step-qa-results a", "Checkout cart") |> render_click()
      assert_redirect(view, qa_hit.url <> "?scenario=cart")
    end

    # mix test --only journey_suite test/factory_harness_ui/qa/verification_and_toolbox_test.exs
    @tag :journey_suite
    test "Run QA prefers the linked suite over earlier shared-screen suites",
         %{conn: conn, ws: ws, root: root} do
      {:ok, _} =
        Journeys.upsert_journey(ws, %{
          "journey_id" => "JRNY-001",
          "slug" => "checkout",
          "title" => "Checkout",
          "status" => "live",
          "steps" => [%{"order" => 1, "id" => "s1", "screen_id" => "SCRN-001"}]
        })

      {:ok, site} =
        Qa.create_site(ws, %{slug: "shop", name: "Shop", base_url: "http://localhost:4000"})

      create = fn slug, journey_id ->
        {:ok, suite} =
          Qa.create_suite(ws, %{
            slug: slug,
            title: slug,
            site_id: site.id,
            journey_id: journey_id,
            surface_ids_json: ["SCRN-001"],
            scenarios_json: [%{"id" => "cart", "name" => "Cart", "route" => "/cart"}]
          })

        suite
      end

      create.("another", "JRNY-002")
      create.("common", nil)
      linked = create.("linked", "JRNY-001")
      script = write_executable!(Path.join(root, "stub.mjs"), "process.exit(1);")
      prev = Application.get_env(:factory_harness_ui, :qa_runner_opts)
      Application.put_env(:factory_harness_ui, :qa_runner_opts, runner_script: script)
      on_exit(fn -> restore_env(:qa_runner_opts, prev) end)

      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/journeys/JRNY-001")
      view |> form("#journey-run-qa") |> render_submit()
      assert [run] = Qa.list_runs(ws)
      assert run.suite_id == linked.id
      assert_redirect(view, ~p"/workspaces/#{ws.id}/qa/runs/#{run.id}")
      wait_until(fn -> not Qa.run_active?(run.id) end)
    end
  end
end
