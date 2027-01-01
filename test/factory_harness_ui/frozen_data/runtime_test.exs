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
       %{workspace: ws} do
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
            bytes: "SQLite format 3\0" <> String.duplicate("A", 512)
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
    assert length(FrozenData.list_active_runs(ws)) == 1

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

  test "podman engine binds strictly to 127.0.0.1, mounts :ro, redacts password from SQLite, restores SQL, and cleans up on boot reconciliation",
       %{workspace: ws} do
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

    parent = self()

    stub_podman = fn "podman", args, _opts ->
      send(parent, {:podman, args})

      case args do
        ["run" | _] -> {"cid_pg_12345\n", 0}
        ["exec", "cid_pg_12345", "pg_isready" | _] -> {"accepting connections\n", 0}
        ["exec", "cid_pg_12345", "psql" | _] -> {"INSERT 0 1\n", 0}
        ["rm", "-f", _] -> {"cid_pg_12345\n", 0}
        _ -> {"unexpected", 1}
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

    assert_received {:podman, ["exec", "cid_pg_12345", "pg_isready" | _]}
    assert_received {:podman, ["exec", "cid_pg_12345", "psql" | _]}

    [password] = lease.redact
    assert lease.database_url =~ password
    refute lease.run.database_url_redacted =~ password
    assert lease.run.database_url_redacted == "postgres://postgres:***@127.0.0.1:55432/app"

    # Reconciler cleans up orphaned active containers cleanly
    assert {:ok, %{cleaned: 1}} = FrozenData.reconcile_orphans(cmd_fun: stub_podman)
    assert_received {:podman, ["rm", "-f", "cid_pg_12345"]}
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
  end
end
