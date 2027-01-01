defmodule FactoryHarnessUi.FrozenData.RuntimeTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{FrozenData, Repo, Workspaces}
  alias FactoryHarnessUi.FrozenData.Run

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    repo_app = Path.join(root, "app")
    File.mkdir_p!(repo_app)

    prev_state = Application.fetch_env!(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, Path.join(root, "state"))
    on_exit(fn -> Application.put_env(:factory_harness_ui, :state_dir, prev_state) end)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Runtime Lab", repo_paths: [repo_app]})
    %{workspace: ws, repo_app: repo_app, root: root}
  end

  test "sqlite_clone boots an isolated clone, refuses tampered data, exposes replay env, and cleans up on release and owner crash",
       %{workspace: ws, root: root} do
    source = Path.join(root, "orders.sqlite")
    {:ok, db} = Exqlite.Sqlite3.open(source)
    :ok = Exqlite.Sqlite3.execute(db, "CREATE TABLE orders(id INTEGER)")
    :ok = Exqlite.Sqlite3.close(db)

    {:ok, rev} =
      FrozenData.publish_revision(
        ws,
        %{
          "id" => "orders-sqlite",
          "description" => "Seeded orders SQLite snapshot",
          "parameters" => %{"service_date" => "2027-01-01", "timezone" => "America/New_York"}
        },
        [
          %{
            path: "payload/orders.sqlite",
            role: "data",
            format: "sqlite",
            source_path: source
          }
        ]
      )

    # Boot isolated clone
    assert {:ok, lease} =
             FrozenData.prepare_run(ws, rev.ref, owner_kind: "verification", owner_id: "v-1")

    assert lease.run.engine == "sqlite_clone"
    assert lease.run.status == "ready"
    assert lease.env["SERVICE_DATE"] == "2027-01-01"
    assert lease.env["TIMEZONE"] == "America/New_York"
    assert lease.env["FROZEN_DATASET_REF"] == rev.ref
    assert File.regular?(lease.env["DATABASE_PATH"])
    assert {:ok, _} = FactoryHarnessUi.Runtime.Reconciler.reconcile_orphaned_runs()
    assert [lease.run] == FrozenData.list_active_runs(ws)
    assert {:error, :active_frozen_runs} = Workspaces.delete_workspace(ws)

    # Release removes temp directory and marks stopped
    assert {:ok, stopped} = FrozenData.release_run(lease.run.id)
    assert stopped.status == "stopped"
    refute File.exists?(lease.run.work_dir)
    assert FrozenData.list_active_runs(ws) == []

    # Owner process crash triggers automatic cleanup via Runtime monitor
    parent = self()

    owner =
      spawn(fn ->
        {:ok, l2} = FrozenData.prepare_run(ws, rev.ref, owner_kind: "spec_run")
        send(parent, {:booted, l2.run})

        receive do
          :exit_now -> :ok
        end
      end)

    assert_receive {:booted, run2}, 2_000
    assert File.dir?(run2.work_dir)
    send(owner, :exit_now)

    # Poll briefly for async :DOWN cleanup
    Enum.reduce_while(1..20, nil, fn _, _ ->
      case Repo.get(Run, run2.id) do
        %Run{status: "stopped"} ->
          {:halt, :ok}

        _ ->
          Process.sleep(25)
          {:cont, nil}
      end
    end)

    assert Repo.get!(Run, run2.id).status == "stopped"
    refute File.exists?(run2.work_dir)

    # Tampering with payload causes prepare_run to fail closed with :tampered
    File.write!(Path.join(rev.dir, "payload/orders.sqlite"), "CORRUPTED")
    assert {:error, :tampered} = FrozenData.prepare_run(ws, rev.ref)
  end

  # mix test --only invalid_clone test/factory_harness_ui/frozen_data/runtime_test.exs
  @tag :invalid_clone
  test "dry boot rejects a checksummed but unreadable SQLite schema", %{workspace: ws} do
    {:ok, rev} =
      FrozenData.publish_revision(
        ws,
        %{"id" => "broken", "description" => "Unreadable database"},
        [
          %{
            path: "db.sqlite",
            role: "data",
            format: "sqlite",
            bytes: "SQLite format 3\0" <> String.duplicate("A", 512)
          }
        ]
      )

    assert {:error, :invalid_sqlite} = FrozenData.verify_revision(ws, rev.id, rev.revision)
    assert [%Run{status: "failed", work_dir: dir}] = Repo.all(Run)
    refute File.exists?(dir)
  end

  defp postgres_revision(ws) do
    {:ok, rev} =
      FrozenData.publish_revision(
        ws,
        %{
          "id" => "checkout-pg",
          "description" => "Seeded Postgres 16 checkout schema",
          "requirements" => %{"postgres" => %{"major_version" => 16}}
        },
        [
          %{
            path: "payload/seed.sql",
            role: "data",
            format: "postgresql-sql",
            bytes: "CREATE TABLE orders(id int);\nINSERT INTO orders VALUES (1);\n"
          }
        ]
      )

    rev
  end

  # mix test --only failed_restore test/factory_harness_ui/frozen_data/runtime_test.exs
  @tag :failed_restore
  test "restore errors keep private rows out of history and remove the recorded container", %{
    workspace: ws
  } do
    rev = postgres_revision(ws)
    parent = self()

    stub = fn
      "podman", ["run" | _] = args, _ ->
        [starting] = FrozenData.list_active_runs(ws)
        send(parent, {:starting, starting.container_id, args})
        {"cid", 0}

      "podman", ["exec", _, "pg_isready" | _], _ ->
        {"", 0}

      "podman", ["exec", _, "psql" | _], _ ->
        {"invalid input: private fixture row", 1}

      "podman", ["rm", "-f", "--ignore", name], _ ->
        send(parent, {:removed, name})
        {"", 0}
    end

    assert {:error, {:command_failed, :restore, 1}} =
             FrozenData.prepare_run(ws, rev.ref, port: 55432, cmd_fun: stub)

    assert_received {:starting, name, args}
    assert is_binary(name) and name in args
    assert_received {:removed, ^name}
    assert [%Run{status: "failed", error_message: error}] = Repo.all(Run)
    refute error =~ "private fixture row"
  end

  # mix test --only interrupted_boot test/factory_harness_ui/frozen_data/runtime_test.exs
  @tag :interrupted_boot
  test "boot reconciliation removes a container after an interrupted startup", %{workspace: ws} do
    rev = postgres_revision(ws)

    launch = fn "podman", ["run", "-d", "--rm", "--name", name | _], _ ->
      exit({:interrupted, name})
    end

    assert {:interrupted, name} =
             catch_exit(
               FrozenData.prepare_run(ws, rev.ref,
                 port: 55432,
                 monitor_owner: false,
                 cmd_fun: launch
               )
             )

    assert [%Run{status: "starting", container_id: ^name}] = FrozenData.list_active_runs(ws)
    remove = fn "podman", ["rm", "-f", "--ignore", ^name], _ -> {"", 0} end

    assert {:stop, :normal, _} =
             FactoryHarnessUi.Runtime.Reconciler.handle_continue(
               :reconcile_on_boot,
               cmd_fun: remove,
               sync_prs_on_boot: false
             )

    assert FrozenData.list_active_runs(ws) == []
  end

  # mix test --only cleanup_retry test/factory_harness_ui/frozen_data/runtime_test.exs
  @tag :cleanup_retry
  test "dry boot reports failed cleanup and the next sweep retries before TTL", %{workspace: ws} do
    rev = postgres_revision(ws)

    unavailable = fn
      "podman", ["run" | _], _ -> {"cid", 0}
      "podman", ["exec" | _], _ -> {"", 0}
      "podman", ["rm" | _], _ -> {"unavailable", 125}
    end

    assert {:error, :cleanup_failed} =
             FrozenData.verify_revision(ws, rev.id, rev.revision,
               port: 55432,
               cmd_fun: unavailable
             )

    assert [%Run{status: "stopping", stopped_at: nil}] = FrozenData.list_active_runs(ws)
    assert {:error, :active_frozen_runs} = Workspaces.delete_workspace(ws)

    recovered = fn "podman", ["rm", "-f", "--ignore", "cid"], _ -> {"", 0} end

    assert {:ok, %{cleaned: 1}} =
             FrozenData.reconcile_orphans(only_expired: true, cmd_fun: recovered)

    assert {:ok, _} = Workspaces.delete_workspace(ws)
  end

  # mix test --only owner_exit_during_launch test/factory_harness_ui/frozen_data/runtime_test.exs
  @tag :owner_exit_during_launch
  test "owner exit during delayed external launch keeps cleanup pending until launch finishes and removal is confirmed",
       %{workspace: ws} do
    rev = postgres_revision(ws)
    parent = self()
    {:ok, state_agent} = Agent.start_link(fn -> %{created: false, removed: false} end)

    delayed_podman = fn
      "podman", ["run", "-d", "--rm", "--name", name | _], _ ->
        send(parent, {:launch_in_flight, self(), name})

        receive do
          :complete_create -> :ok
        after
          5_000 -> raise "timed out waiting for test signal"
        end

        Agent.update(state_agent, &%{&1 | created: true})
        {"cid_delayed_99\n", 0}

      "podman", ["rm", "-f", "--ignore", target], _ ->
        created? = Agent.get(state_agent, & &1.created)
        send(parent, {:rm_called, target, created?})

        if created? do
          Agent.update(state_agent, &%{&1 | removed: true})
        end

        {"", 0}

      "podman", ["exec" | _], _ ->
        {"", 0}
    end

    owner =
      spawn(fn ->
        _ =
          FrozenData.prepare_run(ws, rev.ref,
            port: 55434,
            monitor_owner: true,
            cmd_fun: delayed_podman
          )
      end)

    assert_receive {:launch_in_flight, launcher_pid, _name}, 2_000
    [in_flight_run] = FrozenData.list_active_runs(ws)

    # Kill owner while external podman run is still in progress
    Process.exit(owner, :kill)

    # Wait for Runtime to register owner exit -> lease must stay "stopping", NOT "stopped",
    # and podman rm must NOT have run before creation completed.
    Enum.reduce_while(1..20, nil, fn _, _ ->
      case Repo.get(Run, in_flight_run.id) do
        %Run{status: "stopping"} ->
          {:halt, :ok}

        _ ->
          Process.sleep(20)
          {:cont, nil}
      end
    end)

    assert Repo.get!(Run, in_flight_run.id).status == "stopping"
    refute_received {:rm_called, _, _}

    assert {:error, :cleanup_pending} =
             FrozenData.release_run(in_flight_run.id, cmd_fun: delayed_podman)

    # Now allow the delayed external podman run to finish creating the container
    send(launcher_pid, :complete_create)

    # Cleanup runs AFTER container creation, removes the real container id, and only then marks stopped
    assert_receive {:rm_called, "cid_delayed_99", true}, 2_000

    Enum.reduce_while(1..20, nil, fn _, _ ->
      case Repo.get(Run, in_flight_run.id) do
        %Run{status: "stopped"} ->
          {:halt, :ok}

        _ ->
          Process.sleep(20)
          {:cont, nil}
      end
    end)

    assert Repo.get!(Run, in_flight_run.id).status == "stopped"
    assert Agent.get(state_agent, & &1.removed) == true
    assert FrozenData.list_active_runs(ws) == []
  end

  # mix test --only owner_exit_during_restore test/factory_harness_ui/frozen_data/runtime_test.exs
  @tag :owner_exit_during_restore
  test "owner exit removes a created container without waiting for a blocked restore", %{
    workspace: ws
  } do
    rev = postgres_revision(ws)
    parent = self()

    owner =
      spawn_link(fn ->
        receive do
          :stop -> :ok
        end
      end)

    on_exit(fn -> send(owner, :stop) end)

    podman = fn
      "podman", ["run" | _], _ ->
        {"cid_restore", 0}

      "podman", ["exec", "cid_restore", "pg_isready" | _], _ ->
        {"", 0}

      "podman", ["exec", "cid_restore", "psql" | _], _ ->
        send(parent, {:restoring, self()})

        receive do
          :resume -> {"", 0}
        after
          5_000 -> {"timeout", 1}
        end

      "podman", ["rm", "-f", "--ignore", target], _ ->
        send(parent, {:removed, target})
        {"", 0}
    end

    launch =
      Task.async(fn ->
        FrozenData.prepare_run(ws, rev.ref, owner_pid: owner, port: 55435, cmd_fun: podman)
      end)

    assert_receive {:restoring, worker}, 2_000
    [run] = FrozenData.list_active_runs(ws)
    send(owner, :stop)

    try do
      assert_receive {:removed, "cid_restore"}, 2_000
      assert {:error, :cancelled} = Task.await(launch)
      assert Repo.get!(Run, run.id).status == "stopped"
    after
      send(worker, :resume)
    end
  end

  test "podman engine binds strictly to 127.0.0.1, mounts :ro, redacts password from SQLite, restores SQL, and cleans up on boot reconciliation",
       %{workspace: ws} do
    rev = postgres_revision(ws)
    parent = self()

    stub_podman = fn "podman", args, opts ->
      send(parent, {:podman, args})

      case args do
        ["run" | _] ->
          send(parent, {:env, opts[:env]})
          {"cid_pg_12345\n", 0}

        ["exec", "cid_pg_12345", "pg_isready" | _] ->
          {"accepting connections\n", 0}

        ["exec", "cid_pg_12345", "psql" | _] ->
          {"INSERT 0 1\n", 0}

        ["rm", "-f", "--ignore", _] ->
          {"cid_pg_12345\n", 0}

        _ ->
          {"unexpected", 1}
      end
    end

    assert {:ok, lease} =
             FrozenData.prepare_run(ws, rev.ref,
               owner_kind: "qa",
               monitor_owner: false,
               port: 55432,
               cmd_fun: stub_podman
             )

    assert_received {:podman, run_args}
    assert "127.0.0.1:55432:5432" in run_args
    assert Enum.any?(run_args, &String.ends_with?(&1, ":/frozen:ro"))
    assert "docker.io/library/postgres:16-alpine" in run_args

    assert_received {:podman, ["exec", "cid_pg_12345", "pg_isready", "-h", "127.0.0.1" | _]}
    assert_received {:podman, ["exec", "cid_pg_12345", "psql" | _]}

    [password] = lease.redact
    assert_received {:env, [{"POSTGRES_PASSWORD", ^password}]}
    refute Enum.any?(run_args, &String.contains?(&1, password))
    assert lease.database_url =~ password
    refute lease.run.database_url_redacted =~ password
    assert lease.run.database_url_redacted == "postgres://postgres:***@127.0.0.1:55432/app"

    # Reconciler cleans up orphaned active containers cleanly
    assert {:ok, %{cleaned: 1}} = FrozenData.reconcile_orphans(cmd_fun: stub_podman)
    assert_received {:podman, ["rm", "-f", "--ignore", "cid_pg_12345"]}
    assert Repo.get!(Run, lease.run.id).status == "stopped"

    # verify_revision runs checksum + dry-boot + immediate release
    assert {:ok, %{checksum: :verified, boot: :ok, engine: "podman"}} =
             FrozenData.verify_revision(ws, "checkout-pg", rev.revision,
               port: 55433,
               cmd_fun: stub_podman
             )
  end

  test "settings configure_root refuses repo overlap, sets default ref, and respects read-only workspaces",
       %{workspace: ws, repo_app: repo_app, root: root} do
    assert {:error, :inside_repository} = FrozenData.configure_root(ws, repo_app)

    ext_root = Path.join(root, "external_frozen")
    File.mkdir_p!(ext_root)
    assert {:ok, settings} = FrozenData.configure_root(ws, ext_root)
    assert settings.root_path == Path.expand(ext_root)

    {:ok, rev} =
      FrozenData.publish_revision(
        ws,
        %{"id" => "ext-ds", "description" => "External root dataset"},
        [%{path: "usage.md", role: "recipe", format: "markdown", bytes: "# Usage\n"}]
      )

    assert {:ok, updated} = FrozenData.set_default_dataset(ws, rev.ref)
    assert updated.default_dataset_ref == rev.ref

    readonly_ws =
      ws
      |> Ecto.Changeset.change(
        sync_mode: "linked",
        cloud_workspace_id: "cw_ro",
        cloud_user_id: "someone_else",
        cloud_role: "viewer"
      )
      |> Repo.update!()

    assert {:error, :read_only} = FrozenData.prepare_run(readonly_ws, rev.ref)
    assert {:error, :read_only} = FrozenData.configure_root(readonly_ws, ext_root)
    assert {:error, :read_only} = FrozenData.set_default_dataset(readonly_ws, rev.ref)

    assert {:error, :read_only} = FrozenData.prepare_run(ws, rev.ref)
    assert {:error, :read_only} = FrozenData.configure_root(ws, nil)
    assert {:error, :read_only} = FrozenData.set_default_dataset(ws, nil)
    {:ok, other} = Workspaces.create_workspace(%{name: "Other", repo_paths: [repo_app]})

    assert {:ok, _} =
             FrozenData.verify_payload_checksums(ws, rev.id, rev.revision, workspace: other)

    refute File.exists?(Path.join(rev.dir, "verification.json"))
  end
end
