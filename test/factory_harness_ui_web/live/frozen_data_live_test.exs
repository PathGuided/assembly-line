defmodule FactoryHarnessUiWeb.FrozenDataLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{FrozenData, Journeys, Repo, Runtime, Threads, Workspaces}

  @stub_cli %{exec: "/usr/bin/env", prefix_args: ["verification-plan"]}

  setup do
    tmp_root =
      Path.join(System.tmp_dir!(), "fh_ui_frozen_live_#{System.unique_integer([:positive])}")

    state_dir = Path.join(tmp_root, "state")
    repo_dir = Path.join(tmp_root, "repo")
    custom_root = Path.join(tmp_root, "custom_frozen")
    File.mkdir_p!(state_dir)
    File.mkdir_p!(repo_dir)
    File.mkdir_p!(custom_root)

    prev_state_dir = Application.get_env(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, state_dir)

    on_exit(fn ->
      for run <- FrozenData.list_active_runs(0), do: FrozenData.release_run(run.id)

      if prev_state_dir == nil,
        do: Application.delete_env(:factory_harness_ui, :state_dir),
        else: Application.put_env(:factory_harness_ui, :state_dir, prev_state_dir)

      File.rm_rf!(tmp_root)
    end)

    {:ok, ws} =
      Workspaces.create_workspace(%{
        name: "Harbor Frozen",
        repo_paths: [repo_dir]
      })

    {:ok,
     tmp_root: tmp_root,
     state_dir: state_dir,
     repo_dir: repo_dir,
     custom_root: custom_root,
     ws: ws}
  end

  defp build_sqlite_bytes!(tmp_root, name) do
    path = Path.join(tmp_root, "#{name}_#{System.unique_integer([:positive])}.sqlite")
    {:ok, conn} = Exqlite.Sqlite3.open(path)

    :ok =
      Exqlite.Sqlite3.execute(conn, "CREATE TABLE items (id INTEGER PRIMARY KEY, title TEXT);")

    :ok = Exqlite.Sqlite3.execute(conn, "INSERT INTO items (title) VALUES ('Widget');")
    :ok = Exqlite.Sqlite3.close(conn)
    bytes = File.read!(path)
    File.rm!(path)
    bytes
  end

  defp publish_sample_sqlite!(ws, tmp_root, id) do
    sqlite_bytes = build_sqlite_bytes!(tmp_root, id)

    attrs = %{
      "id" => id,
      "description" => "Seeded SQLite fixture for demo workflows.",
      "tags" => ["demo", "sqlite"],
      "parameters" => %{"service_date" => "2026-05-01", "tenants" => 2}
    }

    files = [
      %{
        path: "payload/app.sqlite",
        role: "data",
        format: "sqlite",
        bytes: sqlite_bytes
      },
      %{
        path: "recipe/USAGE.md",
        role: "recipe",
        format: "markdown",
        bytes: "# Usage\n\nBoot with **Frozen Data** to inspect seeded items.\n"
      }
    ]

    {:ok, rev} = FrozenData.publish_revision(ws, attrs, files)
    rev
  end

  describe "FrozenDataLive catalog and detail" do
    test "lists datasets, inspects all 4 tabs, verifies, boots, stops, sets default, and has zero inline styles",
         %{conn: conn, ws: ws, tmp_root: tmp_root} do
      rev = publish_sample_sqlite!(ws, tmp_root, "orders-seed")

      {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/frozen-data")
      refute html =~ ~r/\sstyle=/i
      assert html =~ "orders-seed"
      assert html =~ rev.revision

      # Search filter narrows catalog
      view
      |> element("#frozen-search-form")
      |> render_change(%{"q" => "nonexistent-xyz"})

      assert has_element?(view, "#frozen-empty-state")

      view
      |> element("#frozen-search-form")
      |> render_change(%{"q" => "orders"})

      assert has_element?(view, "#frozen-card-orders-seed")

      # Navigate into detail view
      {:ok, detail_view, detail_html} =
        live(conn, ~p"/workspaces/#{ws.id}/frozen-data/orders-seed?revision=#{rev.revision}")

      refute detail_html =~ ~r/\sstyle=/i
      assert detail_html =~ rev.ref
      assert has_element?(detail_view, "#frozen-tab-lineage")
      assert detail_html =~ "2026-05-01"

      # Switch across tabs
      detail_view |> element("#frozen-tab-btn-revisions") |> render_click()
      assert has_element?(detail_view, "#frozen-tab-revisions")
      assert has_element?(detail_view, "#revision-row-#{rev.revision}")

      detail_view |> element("#frozen-tab-btn-files") |> render_click()
      assert has_element?(detail_view, "#frozen-tab-files")
      assert render(detail_view) =~ "payload/app.sqlite"

      detail_view |> element("#frozen-tab-btn-docs") |> render_click()
      assert has_element?(detail_view, "#frozen-usage-doc-body")
      assert render(detail_view) =~ "inspect seeded items"

      # Verify checksums
      detail_view |> element("#verify-checksums-btn") |> render_click()
      detail_view |> element("#frozen-tab-btn-files") |> render_click()
      assert has_element?(detail_view, "#frozen-checksum-report")

      # Dry-boot verify
      detail_view |> element("#dry-boot-verify-btn") |> render_click()
      assert has_element?(detail_view, "#frozen-dry-boot-report")
      assert render(detail_view) =~ "sqlite_clone"

      # Set as workspace default
      detail_view |> element("#set-default-fixture-btn") |> render_click()
      assert has_element?(detail_view, "#revision-default-badge")
      assert FrozenData.get_settings(ws.id).default_dataset_ref == rev.ref

      # Boot temporary DB and stop it
      detail_view |> element("#boot-temp-db-btn") |> render_click()
      assert has_element?(detail_view, "#frozen-boot-notice")
      assert has_element?(detail_view, "#frozen-active-runs")
      [active_run] = FrozenData.list_active_runs(ws.id)

      detail_view |> element("#stop-frozen-run-#{active_run.id}") |> render_click()
      assert FrozenData.list_active_runs(ws.id) == []
      refute has_element?(detail_view, "#frozen-active-runs")
    end

    test "links external custom folder and refuses folder inside repository", %{
      conn: conn,
      ws: ws,
      repo_dir: repo_dir,
      custom_root: custom_root
    } do
      {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/frozen-data")

      view |> element("#open-root-modal-btn") |> render_click()
      assert has_element?(view, "#frozen-root-modal")

      # Inside repo is rejected
      view
      |> form("#frozen-root-form", %{"root_path" => repo_dir})
      |> render_submit()

      assert has_element?(view, "#frozen-root-modal-error")
      assert render(view) =~ "outside all Git repositories"

      # External folder succeeds
      view
      |> form("#frozen-root-form", %{"root_path" => custom_root})
      |> render_submit()

      refute has_element?(view, "#frozen-root-modal")
      assert FrozenData.configured_root_path(ws.id) != nil

      # Reset to default
      view |> element("#open-root-modal-btn") |> render_click()
      view |> element("#reset-root-btn") |> render_click()
      assert FrozenData.configured_root_path(ws.id) == nil
    end

    defmodule StubPlannerRuntime do
      def run_planner(thread, prompt, opts) do
        if pid = Application.get_env(:factory_harness_ui, :frozen_live_test_pid) do
          send(pid, {:run_planner, thread.id, prompt, opts})
        end

        {:ok, :started}
      end
    end

    test "Freeze new dataset spawns a Research thread seeded with frozen-data-create guidance", %{
      conn: conn,
      ws: ws
    } do
      prev_runtime = Application.get_env(:factory_harness_ui, :runtime_module)
      prev_pid = Application.get_env(:factory_harness_ui, :frozen_live_test_pid)
      Application.put_env(:factory_harness_ui, :runtime_module, StubPlannerRuntime)
      Application.put_env(:factory_harness_ui, :frozen_live_test_pid, self())

      on_exit(fn ->
        if prev_runtime == nil,
          do: Application.delete_env(:factory_harness_ui, :runtime_module),
          else: Application.put_env(:factory_harness_ui, :runtime_module, prev_runtime)

        if prev_pid == nil,
          do: Application.delete_env(:factory_harness_ui, :frozen_live_test_pid),
          else: Application.put_env(:factory_harness_ui, :frozen_live_test_pid, prev_pid)
      end)

      {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/frozen-data")

      assert {:error, {:live_redirect, %{to: redirect_to}}} =
               view |> element("#freeze-new-dataset-btn") |> render_click()

      assert redirect_to =~ ~r|^/workspaces/#{ws.id}/threads/\d+$|
      [thread] = Threads.list_threads(ws.id)
      assert thread.thread_type == "research"
      assert [msg | _] = Threads.list_messages(thread.id)
      assert msg.body =~ "/frozen-data-create"
      assert_received {:run_planner, tid, _prompt, [mode: :research]}
      assert tid == thread.id
    end

    test "enforces fresh read-only workspace check on mutation after mount", %{
      conn: conn,
      ws: ws,
      tmp_root: tmp_root
    } do
      rev = publish_sample_sqlite!(ws, tmp_root, "ro-guard")

      {:ok, view, _html} =
        live(conn, ~p"/workspaces/#{ws.id}/frozen-data/ro-guard?revision=#{rev.revision}")

      # Downgrade workspace to read-only after mount
      Repo.update!(
        Ecto.Changeset.change(ws,
          sync_mode: "linked",
          cloud_user_id: "user-1",
          cloud_role: "viewer"
        )
      )

      html = view |> element("#boot-temp-db-btn") |> render_click()
      assert html =~ "read-only"
      assert FrozenData.list_active_runs(ws.id) == []
    end
  end

  describe "VerificationServer Stage 2 Frozen Data integration" do
    defp init_git_repo!(repo_dir) do
      {_, 0} = System.cmd("git", ["init", "-q"], cd: repo_dir)
      {_, 0} = System.cmd("git", ["config", "user.email", "test@example.com"], cd: repo_dir)
      {_, 0} = System.cmd("git", ["config", "user.name", "Test"], cd: repo_dir)
      File.write!(Path.join(repo_dir, "README.md"), "# Demo\n")
      {_, 0} = System.cmd("git", ["add", "."], cd: repo_dir)
      {_, 0} = System.cmd("git", ["commit", "-q", "-m", "init"], cd: repo_dir)
      {sha, 0} = System.cmd("git", ["rev-parse", "HEAD"], cd: repo_dir)
      String.trim(sha)
    end

    defp setup_verification!(ws, tmp_root, repo_dir) do
      sha = init_git_repo!(repo_dir)
      {:ok, thread} = Threads.create_thread(ws, %{title: "Frozen verify", repo_path: repo_dir})

      run_dir = Path.join(tmp_root, "run_#{System.unique_integer([:positive])}")
      checkout_dir = Path.join(run_dir, "checkout")
      File.mkdir_p!(checkout_dir)
      {_, 0} = System.cmd("git", ["clone", "-q", repo_dir, checkout_dir])

      {:ok, run} =
        Threads.create_run(thread, %{
          status: "finished",
          outcome: "finished",
          start_sha: sha,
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
            "title" => "DB integration test",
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

    defp wait_until(fun, attempts \\ 120)
    defp wait_until(_fun, 0), do: flunk("Timed out waiting for condition")

    defp wait_until(fun, attempts) do
      if fun.() do
        :ok
      else
        Process.sleep(25)
        wait_until(fun, attempts - 1)
      end
    end

    test "injects DATABASE_URL/FROZEN_DATASET_REF/SERVICE_DATE, records ref in verdict, and releases lease",
         %{ws: ws, tmp_root: tmp_root, repo_dir: repo_dir} do
      rev = publish_sample_sqlite!(ws, tmp_root, "verify-seed")
      {:ok, _} = FrozenData.set_default_dataset(ws, rev.ref)
      {thread, ver} = setup_verification!(ws, tmp_root, repo_dir)
      test_pid = self()

      cmd_fun = fn _exec, args, cmd_opts ->
        case args do
          ["verification-plan", "run" | _] ->
            send(test_pid, {:gate_env, Keyword.get(cmd_opts, :env)})

            {Jason.encode!(%{
               "results" => [%{"ok" => true, "exitCode" => 0, "durationMs" => 12}],
               "receipts" => [
                 %{
                   "signature" => %{"algorithm" => "ed25519", "value" => "sig123"},
                   "evidenceDigest" => "dig123"
                 }
               ]
             }), 0}

          ["verification-plan", "verdict" | _] ->
            {Jason.encode!(%{"verdict" => "SAFE", "reasons" => []}), 0}
        end
      end

      assert {:ok, _} =
               Runtime.run_verification(thread, ver,
                 cli: @stub_cli,
                 cmd_fun: cmd_fun
               )

      assert_receive {:gate_env, env_list}, 5_000
      env_map = Map.new(env_list)
      assert env_map["FROZEN_DATASET_REF"] == rev.ref
      assert env_map["SERVICE_DATE"] == "2026-05-01"
      assert String.starts_with?(env_map["DATABASE_URL"], "sqlite://")

      wait_until(fn -> not Runtime.verification_active?(thread.id) end)

      finished = Threads.get_verification!(ver.id)
      assert finished.status == "safe"
      assert finished.verdict_json["frozen_dataset_ref"] == rev.ref

      # Ephemeral DB lease was automatically cleaned up
      assert FrozenData.list_active_runs(ws.id) == []
    end

    test "fails closed before running gates if default frozen dataset is tampered", %{
      ws: ws,
      tmp_root: tmp_root,
      repo_dir: repo_dir
    } do
      rev = publish_sample_sqlite!(ws, tmp_root, "tampered-verify")
      {:ok, _} = FrozenData.set_default_dataset(ws, rev.ref)

      # Corrupt the payload on disk after publishing
      File.write!(Path.join(rev.dir, "payload/app.sqlite"), "corrupted-bytes")

      {thread, ver} = setup_verification!(ws, tmp_root, repo_dir)
      test_pid = self()

      cmd_fun = fn _exec, args, _cmd_opts ->
        send(test_pid, {:unexpected_cli_call, args})
        {"{}", 0}
      end

      assert {:ok, _} =
               Runtime.run_verification(thread, ver,
                 cli: @stub_cli,
                 cmd_fun: cmd_fun
               )

      wait_until(fn -> not Runtime.verification_active?(thread.id) end)

      finished = Threads.get_verification!(ver.id)
      assert finished.status == "error"
      assert finished.error_message =~ "frozen_fixture_failed"
      refute_received {:unexpected_cli_call, _}
      assert FrozenData.list_active_runs(ws.id) == []
    end
  end

  describe "JourneysLive frozen_dataset badge" do
    test "renders clickable frozen fixture link on journey detail when frozen_dataset is declared",
         %{conn: conn, ws: ws, tmp_root: tmp_root} do
      rev = publish_sample_sqlite!(ws, tmp_root, "checkout-seed")

      {:ok, _} =
        Journeys.upsert_surface(ws, %{
          "screen_id" => "SCRN-001",
          "slug" => "cart",
          "name" => "Cart",
          "repository" => "repo",
          "route_pattern" => "/cart",
          "implementation_status" => "live"
        })

      {:ok, _} =
        Journeys.upsert_journey(ws, %{
          "journey_id" => "JRNY-001",
          "slug" => "checkout-flow",
          "title" => "Checkout Flow",
          "status" => "live",
          "actor" => "Buyer",
          "trigger" => "Click checkout",
          "outcome" => "Order placed",
          "frozen_dataset" => rev.ref,
          "steps" => [
            %{"order" => 1, "id" => "s1", "screen_id" => "SCRN-001"}
          ]
        })

      {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/journeys/JRNY-001")
      assert has_element?(view, "#journey-frozen-fixture-link")
      assert html =~ rev.ref
      assert html =~ "/workspaces/#{ws.id}/frozen-data/checkout-seed?revision=#{rev.revision}"
    end
  end
end
