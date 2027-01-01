defmodule FactoryHarnessUi.FrozenData.Runtime do
  @moduledoc """
  Ephemeral seeded database lifecycle manager for Frozen Data fixtures.

  Supports two isolated local engines:
  - `sqlite_clone`: copies a verified `.sqlite` file into a private `0700`
    per-run temp directory under `<state_dir>/workspaces/<id>/frozen_runs/`.
  - `podman`: starts a rootless PostgreSQL container bound strictly to
    `127.0.0.1:<ephemeral_port>` with an ephemeral CSPRNG password, mounts the
    verified payload `:ro`, waits for readiness, and restores `postgresql-sql`
    or `postgresql-dump`.

  Security & cleanup guarantees:
  - Always runs streaming SHA-256 verification before booting any dataset;
    tampered or incomplete revisions are refused.
  - Plaintext passwords are never stored in SQLite or logs; callers receive
    `redact: [password]` alongside the in-memory `database_url`.
  - Monitors owning processes (releasing automatically on crash) and sweeps
    expired leases on a periodic TTL timer + on server boot via `reconcile_orphans/1`.
  """
  use GenServer

  import Ecto.Query
  require Logger

  alias FactoryHarnessUi.{FrozenData, Repo, SpecFiles, Workspaces}
  alias FactoryHarnessUi.FrozenData.{Canonical, Run, Store}
  alias FactoryHarnessUi.Design.LibraryFiles
  alias FactoryHarnessUi.Workspaces.Workspace

  @sweep_interval :timer.seconds(60)
  @default_ttl_seconds 1_800
  @max_ttl_seconds 14_400
  @pg_ready_attempts 300
  @stream_chunk_bytes 65_536

  # --- Public API ---------------------------------------------------------

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Prepares and boots an isolated database lease for `dataset_ref` (`frozen:<id>@<rev>`).

  Options:
  - `:owner_kind` — `"manual" | "verification" | "qa" | "spec_run" | "verify"` (default `"manual"`)
  - `:owner_id` — optional string identifier for the caller
  - `:owner_pid` — PID to monitor for automatic cleanup (defaults to `self()` unless `monitor_owner: false`)
  - `:monitor_owner` — boolean (default `true`; pass `false` for manual UI sessions that rely on TTL + Stop button)
  - `:ttl_seconds` — lease duration (default 1800, max 14400)
  - `:root_path` — optional custom frozen-data root override
  - `:cmd_fun` — injectable 3-arity `(cmd, args, opts)` for Podman tests
  - `:port` — optional fixed port override for tests
  """
  @spec prepare_run(Workspace.t(), String.t(), keyword()) ::
          {:ok,
           %{
             run: Run.t(),
             ref: String.t(),
             database_url: String.t(),
             env: %{String.t() => String.t()},
             redact: [String.t()],
             parameters: map()
           }}
          | {:error, term()}
  def prepare_run(%Workspace{} = ws, dataset_ref, opts \\ []) when is_binary(dataset_ref) do
    with {:ok, current} <- Store.writable_workspace(ws) do
      do_prepare_run(current, dataset_ref, opts)
    end
  end

  @doc """
  Stops and cleans up an active ephemeral run (Podman container or SQLite clone dir).
  Idempotent on already-stopped runs.
  """
  @spec release_run(Run.t() | pos_integer(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def release_run(run_or_id, opts \\ [])

  def release_run(%Run{id: id}, opts), do: release_run(id, opts)

  def release_run(run_id, opts) when is_integer(run_id) and run_id > 0 do
    reason = Keyword.get(opts, :reason) || "Lease released."

    case request_launch_cancel(run_id, reason) do
      :in_flight ->
        mark_stopping(run_id, reason)
        {:error, :cleanup_pending}

      :not_launching ->
        LibraryFiles.lock({__MODULE__, run_id}, fn ->
          do_release(run_id, opts)
        end)
    end
  end

  def release_run(_, _), do: {:error, :invalid_id}

  defp do_release(run_id, opts) do
    case Repo.get(Run, run_id) do
      nil ->
        {:error, :not_found}

      %Run{status: status} = run when status in ["stopped", "failed"] ->
        {:ok, run}

      %Run{} = run ->
        reason = Keyword.get(opts, :reason) || "Lease released."

        case request_launch_cancel(run.id, reason) do
          :in_flight ->
            mark_stopping(run.id, reason)
            {:error, :cleanup_pending}

          :not_launching ->
            cmd_fun = Keyword.get(opts, :cmd_fun, &System.cmd/3)
            finish_run(run, cmd_fun, "stopped", Keyword.get(opts, :reason))
        end
    end
  end

  # Cleanup may have finished by the time the cancellation request reaches SQLite.
  defp mark_stopping(run_id, reason) do
    from(r in Run, where: r.id == ^run_id and r.status == "starting")
    |> Repo.update_all(
      set: [
        status: "stopping",
        error_message: reason,
        updated_at: DateTime.truncate(DateTime.utc_now(), :second)
      ]
    )
  end

  defp finish_run(run, cmd_fun, status, reason) do
    result = cleanup_resources(run, cmd_fun)

    attrs =
      if result == :ok do
        %{
          status: status,
          stopped_at: DateTime.truncate(DateTime.utc_now(), :second),
          error_message: reason
        }
      else
        %{status: "stopping", error_message: "Cleanup failed. Will retry."}
      end

    with {:ok, updated} <- run |> Run.changeset(attrs) |> Repo.update() do
      untrack_run(run.id)
      Workspaces.broadcast(updated.workspace_id, {:frozen_data_updated, updated.workspace_id})
      if result == :ok, do: {:ok, updated}, else: {:error, :cleanup_failed}
    end
  end

  @spec list_active_runs(Workspace.t() | pos_integer()) :: [Run.t()]
  def list_active_runs(%Workspace{id: id}), do: list_active_runs(id)

  def list_active_runs(workspace_id) when is_integer(workspace_id) and workspace_id > 0 do
    from(r in Run,
      where: r.workspace_id == ^workspace_id and r.status in ["starting", "ready", "stopping"],
      order_by: [desc: r.inserted_at]
    )
    |> Repo.all()
  end

  def list_active_runs(_), do: []

  @doc """
  Independently verifies a frozen dataset revision: streams SHA-256 checksums for
  every declared file AND dry-boots + immediately releases an ephemeral DB instance.
  """
  @spec verify_revision(Workspace.t(), String.t(), String.t(), keyword()) ::
          {:ok, %{checksum: :verified, boot: :ok | :skipped, engine: String.t() | nil}}
          | {:error, term()}
  def verify_revision(%Workspace{} = ws, dataset_id, revision, opts \\ [])
      when is_binary(dataset_id) and is_binary(revision) do
    with {:ok, root} <- resolve_workspace_root(ws, opts),
         {:ok, %{status: :verified}} <-
           Store.verify_payload_checksums(root, dataset_id, revision, workspace: ws),
         {:ok, entry} <- Store.get_revision(root, dataset_id, revision) do
      case primary_data_file(entry) do
        nil ->
          {:ok, %{checksum: :verified, boot: :skipped, engine: nil}}

        _data_file ->
          ref = Canonical.format_ref(dataset_id, revision)

          boot_opts =
            opts
            |> Keyword.put(:owner_kind, "verify")
            |> Keyword.put(:monitor_owner, false)
            |> Keyword.put(:ttl_seconds, 120)

          with {:ok, %{run: run}} <- prepare_run(ws, ref, boot_opts),
               {:ok, _} <- release_run(run.id, Keyword.take(opts, [:cmd_fun])) do
            {:ok, %{checksum: :verified, boot: :ok, engine: run.engine}}
          end
      end
    else
      {:ok, %{status: status}} -> {:error, status}
      err -> err
    end
  end

  @doc """
  Cleans up active leases on restart and retries pending removals on every sweep.
  Called by `FactoryHarnessUi.Runtime.Reconciler` on boot and periodically by `Runtime`.
  """
  @spec reconcile_orphans(keyword()) :: {:ok, %{cleaned: non_neg_integer()}}
  def reconcile_orphans(opts \\ []) do
    cmd_fun = Keyword.get(opts, :cmd_fun, &System.cmd/3)
    only_expired? = Keyword.get(opts, :only_expired, false)
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    query =
      if only_expired? do
        from(r in Run,
          where:
            r.status == "stopping" or
              (r.status in ["starting", "ready"] and not is_nil(r.expires_at) and
                 r.expires_at <= ^now)
        )
      else
        from(r in Run, where: r.status in ["starting", "ready", "stopping"])
      end

    runs = Repo.all(query)
    reason = if only_expired?, do: "Lease expired.", else: "Cleaned up after server restart."

    cleaned =
      Enum.count(runs, fn run ->
        message = if run.status == "stopping", do: "Cleanup retried.", else: reason
        match?({:ok, _}, release_run(run.id, cmd_fun: cmd_fun, reason: message))
      end)

    {:ok, %{cleaned: cleaned}}
  end

  # --- GenServer Callbacks ------------------------------------------------

  @impl true
  def init(_opts) do
    Process.send_after(self(), :sweep_expired, @sweep_interval)
    {:ok, %{monitors: %{}, run_refs: %{}, launching: %{}, launcher_refs: %{}}}
  end

  @impl true
  def handle_call({:track, run_id, owner_pid, cmd_fun}, _from, state) when is_pid(owner_pid) do
    ref = Process.monitor(owner_pid)

    next = %{
      state
      | monitors: Map.put(state.monitors, ref, {run_id, cmd_fun}),
        run_refs: Map.put(state.run_refs, run_id, ref)
    }

    {:reply, :ok, next}
  end

  def handle_call({:start_monitored_launch, run_id, owner_pid, cmd_fun, fun}, _from, state)
      when is_pid(owner_pid) and is_function(fun, 0) do
    if Process.alive?(owner_pid) do
      owner_ref = Process.monitor(owner_pid)
      {launcher_pid, launcher_ref} = spawn_monitor(fun)

      launch_entry = %{
        launcher_pid: launcher_pid,
        launcher_ref: launcher_ref,
        cmd_fun: cmd_fun,
        cancel_reason: nil
      }

      next = %{
        state
        | monitors: Map.put(state.monitors, owner_ref, {run_id, cmd_fun}),
          run_refs: Map.put(state.run_refs, run_id, owner_ref),
          launching: Map.put(state.launching, run_id, launch_entry),
          launcher_refs: Map.put(state.launcher_refs, launcher_ref, run_id)
      }

      {:reply, {:ok, launcher_pid}, next}
    else
      {:reply, {:error, :owner_dead}, state}
    end
  end

  def handle_call({:request_launch_cancel, run_id, reason}, _from, state) do
    case Map.get(state.launching, run_id) do
      nil ->
        {:reply, :not_launching, state}

      entry ->
        next_entry = cancel_launch(entry, run_id, reason)
        {:reply, :in_flight, %{state | launching: Map.put(state.launching, run_id, next_entry)}}
    end
  end

  def handle_call({:launch_cancel_reason, run_id}, _from, state) do
    reason =
      case Map.get(state.launching, run_id) do
        %{cancel_reason: r} -> r
        nil -> nil
      end

    {:reply, reason, state}
  end

  def handle_call({:finish_launch, run_id}, _from, state) do
    {entry, launching} = Map.pop(state.launching, run_id)

    launcher_refs =
      case entry do
        %{launcher_ref: ref} ->
          Process.demonitor(ref, [:flush])
          Map.delete(state.launcher_refs, ref)

        nil ->
          state.launcher_refs
      end

    {:reply, (entry && entry.cancel_reason) || nil,
     %{state | launching: launching, launcher_refs: launcher_refs}}
  end

  def handle_call({:untrack, run_id}, _from, state) do
    {ref, run_refs} = Map.pop(state.run_refs, run_id)

    monitors =
      if ref do
        Process.demonitor(ref, [:flush])
        Map.delete(state.monitors, ref)
      else
        state.monitors
      end

    {:reply, :ok, %{state | monitors: monitors, run_refs: run_refs}}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    cond do
      Map.has_key?(state.launcher_refs, ref) ->
        {run_id, launcher_refs} = Map.pop(state.launcher_refs, ref)
        {entry, launching} = Map.pop(state.launching, run_id)
        next = %{state | launcher_refs: launcher_refs, launching: launching}

        if entry && is_binary(entry.cancel_reason) do
          Task.start(fn ->
            _ = release_run(run_id, reason: entry.cancel_reason, cmd_fun: entry.cmd_fun)
          end)
        end

        {:noreply, next}

      Map.has_key?(state.monitors, ref) ->
        {{run_id, cmd_fun}, monitors} = Map.pop(state.monitors, ref)
        run_refs = Map.delete(state.run_refs, run_id)

        case Map.get(state.launching, run_id) do
          nil ->
            Task.start(fn ->
              _ = release_run(run_id, reason: "Owner process exited.", cmd_fun: cmd_fun)
            end)

            {:noreply, %{state | monitors: monitors, run_refs: run_refs}}

          entry ->
            next_entry = cancel_launch(entry, run_id, "Owner process exited.")
            Task.start(fn -> mark_stopping(run_id, next_entry.cancel_reason) end)

            {:noreply,
             %{
               state
               | monitors: monitors,
                 run_refs: run_refs,
                 launching: Map.put(state.launching, run_id, next_entry)
             }}
        end

      true ->
        {:noreply, state}
    end
  end

  def handle_info(:sweep_expired, state) do
    Process.send_after(self(), :sweep_expired, @sweep_interval)

    Task.start(fn ->
      _ = reconcile_orphans(only_expired: true)
    end)

    {:noreply, state}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  # --- Boot Engines -------------------------------------------------------

  defp do_prepare_run(ws, dataset_ref, opts) do
    ttl =
      opts
      |> Keyword.get(:ttl_seconds, @default_ttl_seconds)
      |> max(30)
      |> min(@max_ttl_seconds)

    owner_kind = Keyword.get(opts, :owner_kind, "manual")
    owner_id = opts |> Keyword.get(:owner_id) |> then(&if(&1, do: to_string(&1)))
    cmd_fun = Keyword.get(opts, :cmd_fun, &System.cmd/3)

    with {:ok, %{dataset_id: id, revision: rev}} <- Canonical.parse_ref(dataset_ref),
         {:ok, root} <- resolve_workspace_root(ws, opts),
         {:ok, %{status: :verified}} <-
           verify_or_fail(root, id, rev, ws),
         {:ok, entry} <- Store.get_revision(root, id, rev),
         %{} = data_file <- primary_data_file(entry) || {:error, :no_data_payload},
         {:ok, data_path, _meta} <- Store.resolve_data_file(root, id, rev, data_file["path"]),
         {:ok, engine} <- engine_for_format(data_file["format"]),
         :ok <- check_engine(engine, cmd_fun),
         {:ok, _} <- Store.writable_workspace(ws) do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      expires_at = DateTime.add(now, ttl, :second)

      with {:ok, run} <-
             %Run{}
             |> Run.changeset(%{
               workspace_id: ws.id,
               dataset_id: id,
               revision: rev,
               format: data_file["format"],
               engine: engine,
               container_id: if(engine == "podman", do: "pal-frozen-#{Ecto.UUID.generate()}"),
               work_dir:
                 if(engine == "sqlite_clone",
                   do: Path.join(runs_root_dir(ws.id), "run-#{Ecto.UUID.generate()}")
                 ),
               owner_kind: owner_kind,
               owner_id: owner_id,
               status: "starting",
               started_at: now,
               expires_at: expires_at
             })
             |> Repo.insert() do
        if Keyword.get(opts, :monitor_owner, true) and Process.whereis(__MODULE__) do
          run_monitored_launch(run, entry, data_file, data_path, cmd_fun, opts)
        else
          # Unmonitored launches serialize directly under the per-run lock.
          LibraryFiles.lock({__MODULE__, run.id}, fn ->
            if match?(%Run{status: "starting"}, Repo.get(Run, run.id)) do
              start_lease(run, entry, data_file, data_path, cmd_fun, opts)
            else
              {:error, :cancelled}
            end
          end)
        end
      end
    end
  end

  defp run_monitored_launch(run, entry, data_file, data_path, cmd_fun, opts) do
    caller = self()
    owner_pid = Keyword.get(opts, :owner_pid, caller)

    launch_fun = fn ->
      result =
        LibraryFiles.lock({__MODULE__, run.id}, fn ->
          if is_binary(launch_cancel_reason(run.id)) or
               not match?(%Run{status: "starting"}, Repo.get(Run, run.id)) do
            reason = finish_launch(run.id) || "Lease cancelled."
            _ = finish_run(run, cmd_fun, "stopped", reason)
            {:error, :cancelled}
          else
            complete_monitored_lease(run, entry, data_file, data_path, cmd_fun, opts)
          end
        end)

      send(caller, {:frozen_launch_result, run.id, result})
    end

    case GenServer.call(
           __MODULE__,
           {:start_monitored_launch, run.id, owner_pid, cmd_fun, launch_fun}
         ) do
      {:ok, launcher_pid} ->
        run_id = run.id
        ref = Process.monitor(launcher_pid)

        receive do
          {:frozen_launch_result, ^run_id, result} ->
            Process.demonitor(ref, [:flush])
            result

          {:DOWN, ^ref, :process, ^launcher_pid, reason} ->
            exit(reason)
        end

      {:error, :owner_dead} ->
        _ = finish_run(run, cmd_fun, "stopped", "Owner process exited.")
        {:error, :owner_dead}
    end
  end

  defp complete_monitored_lease(run, entry, data_file, data_path, cmd_fun, opts) do
    result =
      case run.engine do
        "sqlite_clone" -> boot_sqlite_clone(run, data_path)
        "podman" -> boot_podman_postgres(run, entry, data_file, data_path, cmd_fun, opts)
      end

    cancel_reason = finish_launch(run.id)

    cond do
      is_binary(cancel_reason) ->
        run_for_cleanup = persist_container_id_if_present(run, result)
        _ = finish_run(run_for_cleanup, cmd_fun, "stopped", cancel_reason)
        {:error, :cancelled}

      true ->
        case result do
          {:ok, boot} ->
            with {:ok, ready_run} <- mark_ready(run, boot) do
              Workspaces.broadcast(run.workspace_id, {:frozen_data_updated, run.workspace_id})

              env =
                boot.env
                |> Map.put("FROZEN_DATASET_REF", entry.ref)
                |> merge_replay_params(entry.parameters)

              {:ok,
               %{
                 run: ready_run,
                 ref: entry.ref,
                 database_url: boot.database_url,
                 env: env,
                 redact: boot.redact,
                 parameters: entry.parameters
               }}
            end

          {:error, reason} ->
            run_for_cleanup = persist_container_id_if_present(run, result)

            with {:ok, _} <- finish_run(run_for_cleanup, cmd_fun, "failed", inspect(reason)) do
              {:error, reason}
            end
        end
    end
  end

  defp persist_container_id_if_present(run, {:ok, %{container_id: cid}})
       when is_binary(cid) and cid != "" and cid != run.container_id do
    case run |> Run.changeset(%{container_id: cid}) |> Repo.update() do
      {:ok, updated} -> updated
      _ -> %{run | container_id: cid}
    end
  end

  defp persist_container_id_if_present(run, {:error, {:cancelled_after_create, cid}})
       when is_binary(cid) and cid != "" do
    case run |> Run.changeset(%{container_id: cid}) |> Repo.update() do
      {:ok, updated} -> updated
      _ -> %{run | container_id: cid}
    end
  end

  defp persist_container_id_if_present(run, _), do: run

  defp start_lease(run, entry, data_file, data_path, cmd_fun, opts) do
    result =
      case run.engine do
        "sqlite_clone" -> boot_sqlite_clone(run, data_path)
        "podman" -> boot_podman_postgres(run, entry, data_file, data_path, cmd_fun, opts)
      end

    with {:ok, boot} <- result,
         {:ok, ready_run} <- mark_ready(run, boot) do
      Workspaces.broadcast(run.workspace_id, {:frozen_data_updated, run.workspace_id})

      env =
        boot.env
        |> Map.put("FROZEN_DATASET_REF", entry.ref)
        |> merge_replay_params(entry.parameters)

      {:ok,
       %{
         run: ready_run,
         ref: entry.ref,
         database_url: boot.database_url,
         env: env,
         redact: boot.redact,
         parameters: entry.parameters
       }}
    else
      {:error, reason} ->
        with {:ok, _} <- finish_run(run, cmd_fun, "failed", inspect(reason)) do
          {:error, reason}
        end
    end
  end

  defp mark_ready(run, boot) do
    run
    |> Run.changeset(%{
      status: "ready",
      container_id: boot[:container_id],
      host_port: boot[:host_port],
      database_url_redacted: boot.database_url_redacted
    })
    |> Repo.update()
  end

  defp verify_or_fail(root, id, rev, ws) do
    case Store.verify_payload_checksums(root, id, rev, workspace: ws) do
      {:ok, %{status: :verified}} = ok -> ok
      {:ok, %{status: status}} -> {:error, status}
      err -> err
    end
  end

  defp boot_sqlite_clone(run, source_path) do
    dest = Path.join(run.work_dir, "fixture.sqlite")

    with {:ok, root} <- LibraryFiles.directory(runs_store(run.workspace_id), true),
         :ok <- File.chmod(root, 0o700),
         :ok <- File.mkdir(run.work_dir),
         :ok <- File.chmod(run.work_dir, 0o700),
         :ok <- stream_copy_exclusive(source_path, dest),
         :ok <- File.chmod(dest, 0o600),
         :ok <- check_sqlite(dest) do
      url = "sqlite://#{dest}"

      {:ok,
       %{
         database_url: url,
         database_url_redacted: url,
         env: %{"DATABASE_PATH" => dest, "DATABASE_URL" => url},
         redact: []
       }}
    end
  end

  defp check_sqlite(path) do
    case Exqlite.Sqlite3.open(path, mode: :readonly) do
      {:ok, conn} ->
        try do
          case Exqlite.Sqlite3.execute(conn, "SELECT count(*) FROM sqlite_schema") do
            :ok -> :ok
            _ -> {:error, :invalid_sqlite}
          end
        after
          Exqlite.Sqlite3.close(conn)
        end

      _ ->
        {:error, :invalid_sqlite}
    end
  end

  defp boot_podman_postgres(run, entry, data_file, data_path, cmd_fun, opts) do
    major =
      get_in(entry.requirements, ["postgres", "major_version"]) ||
        get_in(entry.requirements, ["postgres", "major"]) || 16

    if not (is_integer(major) and major in 10..30) do
      {:error, :invalid_postgres_version}
    else
      with {:ok, port} <- allocate_loopback_port(Keyword.get(opts, :port)) do
        password = :crypto.strong_rand_bytes(24) |> Base.url_encode64(padding: false)
        container_name = run.container_id
        payload_dir = Path.dirname(data_path)
        payload_name = Path.basename(data_path)
        image = "docker.io/library/postgres:#{major}-alpine"

        run_args = [
          "run",
          "-d",
          "--rm",
          "--name",
          container_name,
          "--label",
          "pal.frozen_run=#{run.id}",
          "-p",
          "127.0.0.1:#{port}:5432",
          "-e",
          "POSTGRES_USER=postgres",
          "-e",
          "POSTGRES_DB=app",
          "-e",
          "POSTGRES_PASSWORD",
          "-v",
          "#{payload_dir}:/frozen:ro",
          image
        ]

        with {:ok, out} <- podman(cmd_fun, :run, run_args, env: [{"POSTGRES_PASSWORD", password}]),
             container_id = first_nonempty_line(out) || container_name,
             :ok <-
               initialize_postgres(run.id, container_id, opts, fn ->
                 attempts = Keyword.get(opts, :ready_attempts, @pg_ready_attempts)

                 with :ok <- wait_pg_ready(cmd_fun, container_id, attempts) do
                   restore_pg_payload(cmd_fun, container_id, data_file["format"], payload_name)
                 end
               end) do
          url = "postgres://postgres:#{password}@127.0.0.1:#{port}/app"
          redacted = "postgres://postgres:***@127.0.0.1:#{port}/app"

          {:ok,
           %{
             container_id: container_id,
             host_port: port,
             database_url: url,
             database_url_redacted: redacted,
             env: %{
               "DATABASE_URL" => url,
               "PGHOST" => "127.0.0.1",
               "PGPORT" => Integer.to_string(port),
               "PGUSER" => "postgres",
               "PGPASSWORD" => password,
               "PGDATABASE" => "app"
             },
             redact: [password]
           }}
        end
      end
    end
  end

  defp wait_pg_ready(_cmd_fun, _cid, attempts) when attempts <= 0,
    do: {:error, :postgres_not_ready}

  defp wait_pg_ready(cmd_fun, cid, attempts) do
    # The image starts a socket-only server during initdb.
    case podman(cmd_fun, :readiness, [
           "exec",
           cid,
           "pg_isready",
           "-h",
           "127.0.0.1",
           "-U",
           "postgres",
           "-d",
           "app"
         ]) do
      {:ok, _} ->
        :ok

      _ ->
        Process.sleep(100)
        wait_pg_ready(cmd_fun, cid, attempts - 1)
    end
  end

  defp restore_pg_payload(cmd_fun, cid, "postgresql-sql", filename) do
    args = [
      "exec",
      cid,
      "psql",
      "-v",
      "ON_ERROR_STOP=1",
      "-U",
      "postgres",
      "-d",
      "app",
      "-f",
      "/frozen/#{filename}"
    ]

    with {:ok, _} <- podman(cmd_fun, :restore, args), do: :ok
  end

  defp restore_pg_payload(cmd_fun, cid, "postgresql-dump", filename) do
    args = [
      "exec",
      cid,
      "pg_restore",
      "--no-owner",
      "--no-privileges",
      "-U",
      "postgres",
      "-d",
      "app",
      "/frozen/#{filename}"
    ]

    with {:ok, _} <- podman(cmd_fun, :restore, args), do: :ok
  end

  defp cleanup_resources(%Run{engine: "podman", container_id: cid}, cmd_fun)
       when is_binary(cid) and cid != "" do
    with {:ok, _} <- podman(cmd_fun, :remove, ["rm", "-f", "--ignore", cid]), do: :ok
  end

  defp cleanup_resources(%Run{engine: "sqlite_clone", workspace_id: id, work_dir: dir}, _)
       when is_binary(dir) do
    with {:ok, root} <- LibraryFiles.directory(runs_store(id), true),
         true <- Path.dirname(dir) == root and String.starts_with?(Path.basename(dir), "run-"),
         {:ok, _} <- File.rm_rf(dir) do
      :ok
    else
      _ -> {:error, :cleanup_failed}
    end
  end

  defp cleanup_resources(_, _), do: {:error, :missing_resource}

  # --- Helpers ------------------------------------------------------------

  defp primary_data_file(%{files: files}) when is_list(files) do
    Enum.find(files, fn f ->
      f["role"] == "data" and f["format"] in ~w(sqlite postgresql-sql postgresql-dump)
    end)
  end

  defp primary_data_file(_), do: nil

  # Do not create a lease that can never be removed on SQLite-only installations.
  defp check_engine("podman", cmd_fun) do
    if cmd_fun == (&System.cmd/3) and is_nil(System.find_executable("podman")),
      do: {:error, :podman_unavailable},
      else: :ok
  end

  defp check_engine(_, _), do: :ok

  defp engine_for_format("sqlite"), do: {:ok, "sqlite_clone"}
  defp engine_for_format(fmt) when fmt in ~w(postgresql-sql postgresql-dump), do: {:ok, "podman"}
  defp engine_for_format(_), do: {:error, :unsupported_format}

  defp resolve_workspace_root(ws, opts) do
    custom = Keyword.get(opts, :root_path) || FrozenData.configured_root_path(ws.id)
    Store.resolve_root(ws.id, custom)
  end

  defp runs_store(workspace_id) do
    {SpecFiles.state_dir(), ["workspaces", Integer.to_string(workspace_id), "frozen_runs"]}
  end

  defp runs_root_dir(workspace_id) do
    {root, dirs} = runs_store(workspace_id)
    Path.join([root | dirs])
  end

  defp allocate_loopback_port(port) when is_integer(port) and port in 1024..65535, do: {:ok, port}

  defp allocate_loopback_port(_) do
    case :gen_tcp.listen(0, [:binary, {:ip, {127, 0, 0, 1}}, {:reuseaddr, true}]) do
      {:ok, sock} ->
        port = :inet.port(sock)
        :gen_tcp.close(sock)
        port

      err ->
        err
    end
  end

  defp merge_replay_params(env, params) when is_map(params) do
    mapping = [
      {"service_date", "SERVICE_DATE"},
      {"timezone", "TIMEZONE"},
      {"replay_clock", "REPLAY_CLOCK"}
    ]

    Enum.reduce(mapping, env, fn {src, dest}, acc ->
      case Map.get(params, src) do
        v when is_binary(v) and v != "" -> Map.put(acc, dest, v)
        _ -> acc
      end
    end)
  end

  defp merge_replay_params(env, _), do: env

  defp stream_copy_exclusive(src, dest) do
    with {:ok, %{type: :regular}} <- File.lstat(src),
         {:ok, in_io} <- File.open(src, [:read, :binary, :raw]),
         {:ok, out_io} <- File.open(dest, [:write, :exclusive, :binary, :raw]) do
      try do
        copy_chunks(in_io, out_io)
      after
        File.close(in_io)
        File.close(out_io)
      end
    else
      {:ok, _} -> {:error, :forbidden}
      err -> err
    end
  end

  defp copy_chunks(in_io, out_io) do
    case :file.read(in_io, @stream_chunk_bytes) do
      {:ok, chunk} ->
        case :file.write(out_io, chunk) do
          :ok -> copy_chunks(in_io, out_io)
          err -> err
        end

      :eof ->
        :ok

      err ->
        err
    end
  end

  # Diagnostics can contain credentials and SQL rows. Keep only the stage and exit code.
  defp podman(cmd_fun, stage, args, opts \\ []) do
    case cmd_fun.("podman", args, [stderr_to_stdout: true] ++ opts) do
      {output, 0} -> {:ok, output}
      {_, code} when is_integer(code) -> {:error, {:command_failed, stage, code}}
      _ -> {:error, {:command_failed, stage}}
    end
  rescue
    _ -> {:error, {:command_failed, stage}}
  end

  defp first_nonempty_line(out) when is_binary(out) do
    out
    |> String.split("\n", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.find(fn line ->
      line != "" and not String.starts_with?(line, "-") and
        Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_.-]{0,127}\z/, line)
    end)
  end

  defp first_nonempty_line(_), do: nil

  defp cancel_launch(%{cancel_reason: nil} = entry, run_id, reason) do
    send(entry.launcher_pid, {:cancel_launch, run_id})
    %{entry | cancel_reason: reason}
  end

  defp cancel_launch(entry, _run_id, _reason), do: entry

  # Keep the launcher alive through podman run. Once creation finishes, the
  # launcher can interrupt a stalled exec and remove the known container.
  defp initialize_postgres(run_id, container_id, opts, initialize) do
    cond do
      not Keyword.get(opts, :monitor_owner, true) ->
        initialize.()

      is_binary(launch_cancel_reason(run_id)) ->
        {:error, {:cancelled_after_create, container_id}}

      true ->
        task = Task.async(initialize)
        ref = task.ref

        receive do
          {^ref, result} ->
            Process.demonitor(ref, [:flush])
            result

          {:cancel_launch, ^run_id} ->
            Task.shutdown(task, :brutal_kill)
            {:error, {:cancelled_after_create, container_id}}

          {:DOWN, ^ref, :process, _, _reason} ->
            {:error, :initialization_failed}
        end
    end
  end

  defp request_launch_cancel(run_id, reason) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:request_launch_cancel, run_id, reason})
    else
      :not_launching
    end
  end

  defp launch_cancel_reason(run_id) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:launch_cancel_reason, run_id})
    else
      nil
    end
  end

  defp finish_launch(run_id) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:finish_launch, run_id})
    else
      nil
    end
  end

  defp untrack_run(run_id) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:untrack, run_id})
    else
      :ok
    end
  end
end
