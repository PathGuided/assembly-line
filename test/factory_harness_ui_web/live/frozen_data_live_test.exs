defmodule FactoryHarnessUiWeb.FrozenDataLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Epics, FrozenData, Journeys, Qa, Repo, Runtime, Threads, Workspaces}
  alias FactoryHarnessUiWeb.FrozenDataLive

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
      refute html =~ "flash-group"
      assert has_element?(view, "#frozen-prompt-hero")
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

      # Navigate into detail view (opens Usage & Accounts first when usage_docs exist)
      {:ok, detail_view, detail_html} =
        live(conn, ~p"/workspaces/#{ws.id}/frozen-data/orders-seed?revision=#{rev.revision}")

      refute detail_html =~ ~r/\sstyle=/i
      refute detail_html =~ "flash-group"
      assert detail_html =~ rev.ref
      assert has_element?(detail_view, "#frozen-usage-doc-body")
      assert has_element?(detail_view, "#frozen-integrity-drawer")
      assert detail_html =~ "inspect seeded items"
      assert detail_html =~ "2026-05-01"

      # Toggle Integrity & Boot drawer closed and open
      detail_view |> element("#close-drawer-btn") |> render_click()
      refute has_element?(detail_view, "#frozen-integrity-drawer")
      detail_view |> element("#toggle-drawer-btn") |> render_click()
      assert has_element?(detail_view, "#frozen-integrity-drawer")

      # Switch across tabs
      detail_view |> element("#frozen-tab-btn-lineage") |> render_click()
      assert has_element?(detail_view, "#frozen-tab-lineage")
      assert render(detail_view) =~ "2026-05-01"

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

    # mix test --only frozen_pin test/factory_harness_ui_web/live/frozen_data_live_test.exs
    @tag :frozen_pin
    test "a missing pinned revision returns to the catalog instead of selecting latest",
         %{conn: conn, ws: ws, tmp_root: tmp_root} do
      publish_sample_sqlite!(ws, tmp_root, "orders")

      assert {:error, {:live_redirect, %{to: target}}} =
               live(conn, ~p"/workspaces/#{ws.id}/frozen-data/orders?revision=0000000000000000")

      assert target == ~p"/workspaces/#{ws.id}/frozen-data"
    end

    # mix test --only frozen_selection test/factory_harness_ui_web/live/frozen_data_live_test.exs
    @tag :frozen_selection
    test "changing revision drops the previous verification and lease state",
         %{ws: ws, tmp_root: tmp_root} do
      first = publish_sample_sqlite!(ws, tmp_root, "orders")

      {:ok, second} =
        FrozenData.publish_revision(ws, %{"id" => "orders", "description" => "New revision"}, [
          %{path: "recipe/USAGE.md", role: "recipe", format: "markdown", bytes: "New recipe"}
        ])

      socket =
        Phoenix.Component.assign(
          %Phoenix.LiveView.Socket{
            assigns: %{__changed__: %{}, flash: %{"info" => "Checksums passed"}}
          },
          live_action: :show,
          workspace: ws,
          selected_revision: first,
          detail_tab: :files,
          checksum_report: %{status: :verified},
          dry_boot_report: %{boot: :ok},
          last_booted_run: %{id: 1}
        )

      params = %{"dataset_id" => first.id, "revision" => second.revision}
      {:noreply, changed} = FactoryHarnessUiWeb.FrozenDataLive.handle_params(params, "", socket)
      assert changed.assigns.selected_revision.ref == second.ref
      assert is_nil(changed.assigns.checksum_report)
      assert is_nil(changed.assigns.dry_boot_report)
      assert is_nil(changed.assigns.last_booted_run)
      assert changed.assigns.flash == %{}
    end

    # mix test --only frozen_usage test/factory_harness_ui_web/live/frozen_data_live_test.exs
    @tag :frozen_usage
    test "the inspector selects the usage recipe ahead of validation evidence", %{ws: ws} do
      {:ok, rev} =
        FrozenData.publish_revision(ws, %{"id" => "orders", "description" => "Orders"}, [
          %{
            path: "evidence/validation.md",
            role: "evidence",
            format: "markdown",
            bytes: "Passed"
          },
          %{path: "recipe/USAGE.md", role: "recipe", format: "markdown", bytes: "Instructions"}
        ])

      socket =
        Phoenix.Component.assign(%Phoenix.LiveView.Socket{}, live_action: :show, workspace: ws)

      {:noreply, detail} = FrozenDataLive.handle_params(%{"dataset_id" => rev.id}, "", socket)
      assert detail.assigns.selected_doc.path == "recipe/USAGE.md"
    end

    # mix test --only frozen_boot_integrity test/factory_harness_ui_web/live/frozen_data_live_test.exs
    @tag :frozen_boot_integrity
    test "refused boots refresh integrity state in the catalog and inspector",
         %{ws: ws, tmp_root: tmp_root} do
      rev = publish_sample_sqlite!(ws, tmp_root, "orders")
      {:ok, %{status: :verified}} = FrozenData.verify_payload_checksums(ws, rev.id, rev.revision)

      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          flash: %{},
          live_action: :index,
          workspace: ws,
          query: "",
          selected_revision: nil
        }
      }

      {:noreply, catalog} = FrozenDataLive.handle_params(%{}, "", socket)
      assert [%{verification_status: "verified"}] = catalog.assigns.datasets

      detail = Phoenix.Component.assign(catalog, :live_action, :show)
      {:noreply, detail} = FrozenDataLive.handle_params(%{"dataset_id" => rev.id}, "", detail)

      detail =
        Phoenix.Component.assign(detail,
          checksum_report: %{status: :verified},
          dry_boot_report: %{boot: :ok}
        )

      payload = Path.join(rev.dir, "payload/app.sqlite")
      File.write!(payload, "changed")

      {:noreply, catalog} =
        FrozenDataLive.handle_event("boot_catalog_db", %{"ref" => rev.ref}, catalog)

      assert [%{verification_status: "tampered"}] = catalog.assigns.datasets

      File.rm!(payload)
      {:noreply, detail} = FrozenDataLive.handle_event("boot_temp_db", %{}, detail)
      assert detail.assigns.selected_revision.verification_status == "incomplete"
      assert is_nil(detail.assigns.checksum_report)
      assert is_nil(detail.assigns.dry_boot_report)
      assert Map.has_key?(detail.assigns.flash, "error")
      assert FrozenData.list_active_runs(ws.id) == []

      returning = Phoenix.Component.assign(detail, :live_action, :index)
      {:noreply, catalog} = FrozenDataLive.handle_params(%{}, "", returning)
      assert catalog.assigns.flash == %{}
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

    defmodule UnavailablePlanner do
      def run_planner(_, _, _), do: {:error, :unavailable}
    end

    # mix test --only frozen_launch test/factory_harness_ui_web/live/frozen_data_live_test.exs
    @tag :frozen_launch
    test "a failed planner start keeps the user in the catalog and preserves the prompt",
         %{ws: ws} do
      previous = Application.fetch_env(:factory_harness_ui, :runtime_module)
      Application.put_env(:factory_harness_ui, :runtime_module, UnavailablePlanner)

      on_exit(fn ->
        case previous do
          :error -> Application.delete_env(:factory_harness_ui, :runtime_module)
          {:ok, value} -> Application.put_env(:factory_harness_ui, :runtime_module, value)
        end
      end)

      socket = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, workspace: ws, flash: %{}}}

      {:noreply, result} =
        FactoryHarnessUiWeb.FrozenDataLive.handle_event("freeze_new_dataset", %{}, socket)

      assert is_nil(result.redirected)
      assert Map.has_key?(result.assigns.flash, "error")
      [thread] = Threads.list_threads(ws.id)
      assert [%{role: "user"}] = Threads.list_messages(thread.id)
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

    test "Prompt-to-Freeze hero forwards custom brief into Research thread and Catalog supports 1-click Boot DB",
         %{conn: conn, ws: ws, tmp_root: tmp_root} do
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

      _rev = publish_sample_sqlite!(ws, tmp_root, "checkout-qa")
      {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/frozen-data")

      # 1-click Boot DB directly from catalog row
      view |> element("#boot-catalog-db-checkout-qa") |> render_click()
      assert has_element?(view, "#frozen-active-runs")
      [active_run] = FrozenData.list_active_runs(ws.id)
      view |> element("#stop-frozen-run-#{active_run.id}") |> render_click()
      assert FrozenData.list_active_runs(ws.id) == []

      # Enter tailored brief in Prompt-to-Freeze hero and submit
      brief = "Seed 12 accounts with 3 past-due Stripe invoices"

      view
      |> form("#frozen-hero-form", %{"brief" => brief})
      |> render_change()

      assert {:error, {:live_redirect, %{to: redirect_to}}} =
               view |> element("#freeze-new-dataset-btn") |> render_click()

      assert redirect_to =~ ~r|^/workspaces/#{ws.id}/threads/\d+$|
      [thread] = Threads.list_threads(ws.id)
      assert thread.title =~ "Seed 12 accounts"
      [msg | _] = Threads.list_messages(thread.id)
      assert msg.body =~ brief
      assert msg.body =~ "/frozen-data-create"
      assert_received {:run_planner, _tid, prompt, [mode: :research]}
      assert prompt =~ brief
    end

    test "failed revision capture opens the existing Research thread for retry", %{
      conn: conn,
      ws: ws,
      tmp_root: root
    } do
      previous = Application.fetch_env(:factory_harness_ui, :runtime_module)
      Application.put_env(:factory_harness_ui, :runtime_module, UnavailablePlanner)

      on_exit(fn ->
        case previous do
          :error -> Application.delete_env(:factory_harness_ui, :runtime_module)
          {:ok, value} -> Application.put_env(:factory_harness_ui, :runtime_module, value)
        end
      end)

      rev = publish_sample_sqlite!(ws, root, "retry")

      {:ok, view, _} =
        live(conn, ~p"/workspaces/#{ws.id}/frozen-data/retry?revision=#{rev.revision}")

      view |> element("#capture-updated-revision-btn") |> render_click()
      [thread] = Threads.list_threads(ws.id)
      flash = assert_redirect(view, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
      assert is_binary(flash["error"])
      assert [%{role: "user"}] = Threads.list_messages(thread.id)
    end

    test "surfaces QA binding handoffs, launches Research capture from detail, and toggles mobile drawer",
         %{conn: conn, ws: ws, tmp_root: tmp_root} do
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

      rev = publish_sample_sqlite!(ws, tmp_root, "billing-qa")
      {:ok, cat_view, _} = live(conn, ~p"/workspaces/#{ws.id}/frozen-data")

      {:ok, _site} =
        Qa.create_site(ws, %{
          "slug" => "staging",
          "name" => "Staging App",
          "base_url" => "http://127.0.0.1:4100",
          "frozen_dataset_ref" => rev.ref
        })

      # Changes from the QA tab must reach an already-open catalog.
      cat_html = render(cat_view)
      assert has_element?(cat_view, "#frozen-catalog-qa-link")
      assert cat_html =~ "Bound to QA"

      # Detail view shows QA binding count, mobile drawer toggle, and launches Research capture
      {:ok, detail_view, detail_html} =
        live(conn, ~p"/workspaces/#{ws.id}/frozen-data/billing-qa?revision=#{rev.revision}")

      refute detail_html =~ ~r/\sstyle=/i
      assert has_element?(detail_view, "#frozen-handoffs-bar")
      assert has_element?(detail_view, "#frozen-qa-handoff-link")
      assert has_element?(detail_view, "#frozen-drawer-handoffs")
      assert detail_html =~ "Bound to 1 QA site"

      detail_view |> element("#mobile-drawer-toggle-btn") |> render_click()
      assert has_element?(detail_view, "#mobile-drawer-toggle-btn[aria-pressed='true']")
      detail_view |> element("#close-drawer-btn") |> render_click()
      refute has_element?(detail_view, "#frozen-integrity-drawer")

      assert {:error, {:live_redirect, %{to: redirect_to}}} =
               detail_view |> element("#capture-updated-revision-btn") |> render_click()

      assert redirect_to =~ ~r|^/workspaces/#{ws.id}/threads/\d+$|
      assert_received {:run_planner, _tid, prompt, [mode: :research]}
      assert prompt =~ "billing-qa"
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
      # Generate local test keys before installing the gate-only command stub.
      {:ok, _} =
        FactoryHarnessUi.VerificationKeys.ensure_keypair(
          state_dir: tmp_root,
          verification_plan_cli: Path.join(tmp_root, "absent-cli")
        )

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
            "command" => "mix test",
            "artifact" => "result.json"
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
                 state_dir: tmp_root,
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

    # mix test --only frozen_redaction test/factory_harness_ui_web/live/frozen_data_live_test.exs
    @tag :frozen_redaction
    test "redacts PostgreSQL credentials in evidence, verdicts and truncated output",
         %{ws: ws, tmp_root: tmp_root, repo_dir: repo_dir} do
      {:ok, rev} =
        FrozenData.publish_revision(
          ws,
          %{
            "id" => "orders-pg",
            "description" => "Orders for PostgreSQL",
            "requirements" => %{"postgres" => %{"major" => 16}}
          },
          [
            %{
              path: "payload/seed.sql",
              role: "data",
              format: "postgresql-sql",
              bytes: "SELECT 1;"
            }
          ]
        )

      {thread, ver} = setup_verification!(ws, tmp_root, repo_dir)
      test_pid = self()
      artifact = Path.join(Path.dirname(ver.plan_path), "result.json")

      podman = fn
        "podman", ["run" | _], _ -> {"cid", 0}
        "podman", ["exec" | _], _ -> {"", 0}
        "podman", ["rm" | _], _ -> {"", 0}
      end

      cmd_fun = fn
        _, ["verification-plan", "run" | _], opts ->
          password = Map.fetch!(Map.new(opts[:env]), "PGPASSWORD")
          send(test_pid, {:fixture_password, password})
          # The unredacted tail would start in the middle of the password.
          File.write!(
            artifact,
            Jason.encode!(%{"stderr" => password <> String.duplicate("x", 1484)})
          )

          result = %{
            "ok" => false,
            "proof" => "connection failed: " <> password,
            "evidence" => %{"details" => [password]}
          }

          {Jason.encode!(%{"results" => [result]}), 1}

        _, ["verification-plan", "verdict" | _], _ ->
          failure = File.read!(artifact) |> Jason.decode!() |> Map.fetch!("stderr")
          {Jason.encode!(%{"verdict" => "UNSAFE", "blockers" => [%{"message" => failure}]}), 1}
      end

      assert {:ok, _} =
               Runtime.run_verification(thread, ver,
                 cli: @stub_cli,
                 state_dir: tmp_root,
                 cmd_fun: cmd_fun,
                 frozen_dataset_ref: rev.ref,
                 frozen_cmd_fun: podman
               )

      assert_receive {:fixture_password, password}, 5_000
      wait_until(fn -> not Runtime.verification_active?(thread.id) end)
      finished = Threads.get_verification!(ver.id)
      assert finished.status == "unsafe"
      [gate] = finished.verdict_json["gates"]
      assert gate["proof"] == "connection failed: [REDACTED]"
      assert gate["evidence"]["details"] == ["[REDACTED]"]
      assert String.starts_with?(gate["output_tail"], "[REDACTED]")
      refute Jason.encode!(finished.verdict_json) =~ password
      refute finished.summary_markdown =~ password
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
                 state_dir: tmp_root,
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

  describe "consistent canonical left sidebar" do
    test "renders canonical Slate Ink sidebar with active/finished threads, epics, git changes, and zero duplicate Workspace Tools",
         %{conn: conn, ws: ws, repo_dir: repo_dir} do
      {:ok, _epic} = Epics.create_epic(ws, %{title: "Fixture Rollout", slug: "fixture-rollout"})

      {:ok, active_thread} =
        Threads.create_thread(ws, %{
          title: "Seed Orders",
          slug: "seed-orders",
          thread_type: "spec",
          repo_path: repo_dir
        })

      {:ok, finished_thread} =
        Threads.create_thread(ws, %{
          title: "Merged Fixtures",
          slug: "merged-fixtures",
          thread_type: "spec",
          status: "merged",
          repo_path: repo_dir
        })

      {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/frozen-data")

      assert has_element?(
               view,
               "nav[aria-label='Workspaces'] a#rail-frozen-data[href='/workspaces/#{ws.id}/frozen-data'][aria-current='page']"
             )

      assert has_element?(
               view,
               "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}/general']"
             )

      assert has_element?(
               view,
               "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}/epics']"
             )

      assert has_element?(
               view,
               "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}/threads/#{active_thread.id}']"
             )

      assert has_element?(
               view,
               "aside[aria-label='Workspace navigation'] details#sidebar-finished-threads a[href='/workspaces/#{ws.id}/threads/#{finished_thread.id}']"
             )

      assert has_element?(
               view,
               "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}?view=changes']"
             )

      refute html =~ "Workspace Tools"

      {:ok, live_thread} =
        Threads.create_thread(ws, %{
          title: "Live Frozen Update",
          slug: "live-frozen-update",
          thread_type: "research",
          repo_path: repo_dir
        })

      assert has_element?(
               view,
               "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}/threads/#{live_thread.id}']"
             )
    end
  end
end
