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

  alias FactoryHarnessUi.{DesignArtifacts, FrozenData, Repo, SpecFiles, Workspaces}
  alias FactoryHarnessUi.FrozenData.{Canonical, Run, Store}
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUi.Workspaces.Workspace

  @sweep_interval :timer.seconds(60)
  @default_ttl_seconds 1_800
  @max_ttl_seconds 14_400
  @pg_ready_attempts 30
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
    if not DocBridge.writable?(ws) do
      {:error, :read_only}
    else
      do_prepare_run(ws, dataset_ref, opts)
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
    case Repo.get(Run, run_id) do
      nil ->
        {:error, :not_found}

      %Run{status: status} = run when status in ["stopped", "failed"] ->
        {:ok, run}

      %Run{} = run ->
        cmd_fun = Keyword.get(opts, :cmd_fun, &System.cmd/3)
        reason = Keyword.get(opts, :reason)
        cleanup_resources(run, cmd_fun)
        untrack_run(run.id)

        now = DateTime.utc_now() |> DateTime.truncate(:second)

        attrs =
          %{status: "stopped", stopped_at: now}
          |> then(fn m ->
            if is_binary(reason), do: Map.put(m, :error_message, reason), else: m
          end)

        case run |> Run.changeset(attrs) |> Repo.update() do
          {:ok, updated} ->
            Workspaces.broadcast(
              updated.workspace_id,
              {:frozen_data_updated, updated.workspace_id}
            )

            {:ok, updated}

          err ->
            err
        end
    end
  end

  def release_run(_, _), do: {:error, :invalid_id}

  @spec list_active_runs(Workspace.t() | pos_integer()) :: [Run.t()]
  def list_active_runs(%Workspace{id: id}), do: list_active_runs(id)

  def list_active_runs(workspace_id) when is_integer(workspace_id) and workspace_id > 0 do
    from(r in Run,
      where: r.workspace_id == ^workspace_id and r.status in ["starting", "ready"],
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

          with {:ok, %{run: run}} <- prepare_run(ws, ref, boot_opts) do
            _ = release_run(run.id, Keyword.take(opts, [:cmd_fun]))
            {:ok, %{checksum: :verified, boot: :ok, engine: run.engine}}
          end
      end
    else
      {:ok, %{status: status}} -> {:error, status}
      err -> err
    end
  end

  @doc """
  Cleans up orphaned `starting`/`ready` runs left behind after a restart or expired TTL.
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
            r.status in ["starting", "ready"] and not is_nil(r.expires_at) and
              r.expires_at <= ^now
        )
      else
        from(r in Run, where: r.status in ["starting", "ready"])
      end

    runs = Repo.all(query)
    reason = if only_expired?, do: "Lease expired.", else: "Cleaned up after server restart."

    cleaned =
      Enum.count(runs, fn run ->
        match?({:ok, _}, release_run(run.id, cmd_fun: cmd_fun, reason: reason))
      end)

    {:ok, %{cleaned: cleaned}}
  end

  # --- GenServer Callbacks ------------------------------------------------

  @impl true
  def init(_opts) do
    Process.send_after(self(), :sweep_expired, @sweep_interval)
    {:ok, %{monitors: %{}, run_refs: %{}}}
  end

  @impl true
  def handle_call({:track, run_id, owner_pid}, _from, state) when is_pid(owner_pid) do
    ref = Process.monitor(owner_pid)

    next = %{
      state
      | monitors: Map.put(state.monitors, ref, run_id),
        run_refs: Map.put(state.run_refs, run_id, ref)
    }

    {:reply, :ok, next}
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
    case Map.pop(state.monitors, ref) do
      {nil, _} ->
        {:noreply, state}

      {run_id, monitors} ->
        run_refs = Map.delete(state.run_refs, run_id)

        Task.start(fn ->
          _ = release_run(run_id, reason: "Owner process exited.")
        end)

        {:noreply, %{state | monitors: monitors, run_refs: run_refs}}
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
         {:ok, engine} <- engine_for_format(data_file["format"]) do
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
               owner_kind: owner_kind,
               owner_id: owner_id,
               status: "starting",
               started_at: now,
               expires_at: expires_at
             })
             |> Repo.insert() do
        boot_result =
          case engine do
            "sqlite_clone" ->
              boot_sqlite_clone(ws, run, data_path)

            "podman" ->
              boot_podman_postgres(run, entry, data_file, data_path, cmd_fun, opts)
          end

        case boot_result do
          {:ok, boot} ->
            {:ok, ready_run} =
              run
              |> Run.changeset(%{
                status: "ready",
                container_id: boot[:container_id],
                work_dir: boot[:work_dir],
                host_port: boot[:host_port],
                database_url_redacted: boot.database_url_redacted
              })
              |> Repo.update()

            if Keyword.get(opts, :monitor_owner, true) do
              track_run(ready_run.id, Keyword.get(opts, :owner_pid, self()))
            end

            Workspaces.broadcast(ws.id, {:frozen_data_updated, ws.id})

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

          {:error, reason} ->
            _ =
              run
              |> Run.changeset(%{
                status: "failed",
                stopped_at: DateTime.utc_now() |> DateTime.truncate(:second),
                error_message: inspect(reason)
              })
              |> Repo.update()

            {:error, reason}
        end
      end
    end
  end

  defp verify_or_fail(root, id, rev, ws) do
    case Store.verify_payload_checksums(root, id, rev, workspace: ws) do
      {:ok, %{status: :verified}} = ok -> ok
      {:ok, %{status: status}} -> {:error, status}
      err -> err
    end
  end

  defp boot_sqlite_clone(ws, run, source_path) do
    runs_root = runs_root_dir(ws.id)
    work_dir = Path.join(runs_root, "run-#{run.id}-#{short_uuid()}")
    dest = Path.join(work_dir, "fixture.sqlite")

    with :ok <- File.mkdir_p(runs_root),
         :ok <- File.chmod(runs_root, 0o700),
         {:ok, canonical_runs} <- DesignArtifacts.canonical_dir(runs_root),
         :ok <- File.mkdir(work_dir),
         :ok <- File.chmod(work_dir, 0o700),
         {:ok, canonical_work} <- DesignArtifacts.canonical_dir(work_dir),
         true <- String.starts_with?(canonical_work, canonical_runs <> "/"),
         :ok <- stream_copy_exclusive(source_path, dest),
         :ok <- File.chmod(dest, 0o600) do
      url = "sqlite://#{dest}"

      {:ok,
       %{
         work_dir: canonical_work,
         database_url: url,
         database_url_redacted: url,
         env: %{"DATABASE_PATH" => dest, "DATABASE_URL" => url},
         redact: []
       }}
    else
      err ->
        File.rm_rf(work_dir)
        if is_tuple(err), do: err, else: {:error, :sqlite_boot_failed}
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
        container_name = "pal-frozen-#{run.id}-#{short_uuid()}"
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
          "POSTGRES_PASSWORD=#{password}",
          "-v",
          "#{payload_dir}:/frozen:ro",
          image
        ]

        with {out, 0} <- safe_cmd(cmd_fun, "podman", run_args),
             container_id = first_nonempty_line(out) || container_name,
             :ok <-
               wait_pg_ready(
                 cmd_fun,
                 container_id,
                 Keyword.get(opts, :ready_attempts, @pg_ready_attempts)
               ),
             :ok <- restore_pg_payload(cmd_fun, container_id, data_file["format"], payload_name) do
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
        else
          err ->
            _ = safe_cmd(cmd_fun, "podman", ["rm", "-f", container_name])
            normalize_cmd_error(err)
        end
      end
    end
  end

  defp wait_pg_ready(_cmd_fun, _cid, attempts) when attempts <= 0,
    do: {:error, :postgres_not_ready}

  defp wait_pg_ready(cmd_fun, cid, attempts) do
    case safe_cmd(cmd_fun, "podman", ["exec", cid, "pg_isready", "-U", "postgres", "-d", "app"]) do
      {_, 0} ->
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

    case safe_cmd(cmd_fun, "podman", args) do
      {_, 0} -> :ok
      err -> normalize_cmd_error(err)
    end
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

    case safe_cmd(cmd_fun, "podman", args) do
      {_, 0} -> :ok
      err -> normalize_cmd_error(err)
    end
  end

  defp cleanup_resources(%Run{engine: "podman", container_id: cid}, cmd_fun)
       when is_binary(cid) and cid != "" do
    _ = safe_cmd(cmd_fun, "podman", ["rm", "-f", cid])
    :ok
  end

  defp cleanup_resources(%Run{engine: "sqlite_clone", workspace_id: ws_id, work_dir: work_dir}, _)
       when is_binary(work_dir) and work_dir != "" do
    runs_root = runs_root_dir(ws_id)

    with {:ok, canonical_root} <- DesignArtifacts.canonical_dir(runs_root),
         {:ok, canonical_work} <- DesignArtifacts.canonical_dir(work_dir),
         true <- String.starts_with?(canonical_work, canonical_root <> "/") do
      File.rm_rf(canonical_work)
    end

    :ok
  end

  defp cleanup_resources(_, _), do: :ok

  # --- Helpers ------------------------------------------------------------

  defp primary_data_file(%{files: files}) when is_list(files) do
    Enum.find(files, fn f ->
      f["role"] == "data" and f["format"] in ~w(sqlite postgresql-sql postgresql-dump)
    end)
  end

  defp primary_data_file(_), do: nil

  defp engine_for_format("sqlite"), do: {:ok, "sqlite_clone"}
  defp engine_for_format(fmt) when fmt in ~w(postgresql-sql postgresql-dump), do: {:ok, "podman"}
  defp engine_for_format(_), do: {:error, :unsupported_format}

  defp resolve_workspace_root(ws, opts) do
    custom = Keyword.get(opts, :root_path) || FrozenData.configured_root_path(ws.id)
    Store.resolve_root(ws.id, custom)
  end

  defp runs_root_dir(workspace_id) do
    Path.join([
      SpecFiles.state_dir(),
      "workspaces",
      Integer.to_string(workspace_id),
      "frozen_runs"
    ])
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

  defp safe_cmd(cmd_fun, cmd, args) do
    cmd_fun.(cmd, args, stderr_to_stdout: true)
  rescue
    e in ErlangError -> {:error, e.original}
    e -> {:error, Exception.message(e)}
  end

  defp normalize_cmd_error({:error, _} = err), do: err

  defp normalize_cmd_error({out, code}),
    do: {:error, {:command_failed, code, String.slice(to_string(out), 0, 200)}}

  defp normalize_cmd_error(other), do: {:error, other}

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

  defp short_uuid do
    Ecto.UUID.generate() |> String.split("-") |> hd()
  end

  defp track_run(run_id, owner_pid) when is_pid(owner_pid) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:track, run_id, owner_pid})
    else
      :ok
    end
  end

  defp track_run(_, _), do: :ok

  defp untrack_run(run_id) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:untrack, run_id})
    else
      :ok
    end
  end
end
