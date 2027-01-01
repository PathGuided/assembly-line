defmodule FactoryHarnessUi.Qa.Runner do
  @moduledoc """
  Supervised GenServer executing a `Qa.Suite` locally via `priv/qa/runner.mjs`.

  Lives under `FactoryHarnessUi.RunSupervisor` and registers in
  `FactoryHarnessUi.RunRegistry` as `{:qa_run, run_id}`.

  Lifecycle & Safety guarantees:
  - Boots an optional `FrozenData.Runtime` ephemeral DB when the suite or site
    declares a `frozen:<id>@<16-hex>` ref, and guarantees `release_run/2` in
    `after` / termination / cancellation.
  - Decrypts `Qa.AuthProfile` into a private `0600` temp file and
    removes plaintext on launch failure and runner termination.
  - Confines all screenshot captures strictly under
    `<state_dir>/workspaces/<ws_id>/qa_runs/<run_id>/captures/` (symlink-refused)
    and measures real PNG IHDR dimensions via `Qa.Triage.png_dimensions/1`.
  - Closes the loop with the Product Graph by attaching verified captures to
    mapped `SCRN-###` surfaces via `Journeys.Maintenance.attach_verification_capture/4`
    and optionally running `Journeys.Parity.analyze_surface/3`.
  """
  use GenServer, restart: :temporary

  import Ecto.Query
  require Logger

  alias FactoryHarnessUi.{
    DesignArtifacts,
    FrozenData,
    Qa,
    Repo,
    SpecFiles,
    Workspaces
  }

  alias FactoryHarnessUi.Journeys.{Maintenance, Parity}
  alias FactoryHarnessUi.Qa.{AuthProfile, Run, Suite, Triage}
  alias FactoryHarnessUi.Workspaces.Workspace

  @registry FactoryHarnessUi.RunRegistry
  @supervisor FactoryHarnessUi.RunSupervisor
  @max_png_bytes 10_485_760
  @default_sync_timeout 120_000

  defstruct [
    :workspace,
    :suite,
    :site,
    :run,
    :opts,
    :port,
    :os_pid,
    :frozen_lease,
    :config_path,
    :redaction_pattern,
    :artifacts_dir,
    :waiters,
    :verification_ref,
    cancelled?: false,
    line_buffer: "",
    results: [],
    runner_error: nil
  ]

  # --- Public API ---------------------------------------------------------

  @spec start_run(Workspace.t(), Suite.t(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def start_run(%Workspace{} = ws, %Suite{} = suite, opts \\ []) do
    run_attrs = %{
      trigger: Keyword.get(opts, :trigger, "manual"),
      status: "queued",
      verification_id: Keyword.get(opts, :verification_id),
      commit_sha: Keyword.get(opts, :commit_sha)
    }

    with {:ok, run} <- Qa.create_run(ws, suite, run_attrs) do
      case DynamicSupervisor.start_child(@supervisor, {__MODULE__, {ws, run.suite, run, opts}}) do
        {:ok, _pid} ->
          {:ok, run}

        {:error, reason} ->
          _ =
            Qa.update_run(run, %{
              status: "error",
              error_message: "Failed to start QA runner: #{inspect(reason)}",
              finished_at: utc_now_sec()
            })

          {:error, reason}
      end
    end
  end

  @doc """
  Starts a QA run and synchronously awaits its terminal `Qa.Run` record.
  Used by `VerificationServer` Stage 2 gates and integration tests.
  """
  @spec run_sync(Workspace.t(), Suite.t(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def run_sync(%Workspace{} = ws, %Suite{} = suite, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, @default_sync_timeout)

    with {:ok, run} <- start_run(ws, suite, opts) do
      await_run(ws.id, run.id, timeout)
    end
  end

  @doc "Cancels an active QA run cleanly, terminating any child process and releasing leases."
  @spec cancel_run(Run.t() | pos_integer()) :: :ok | {:error, term()}
  def cancel_run(%Run{id: id}), do: cancel_run(id)

  def cancel_run(run_id) when is_integer(run_id) and run_id > 0 do
    case Registry.lookup(@registry, {:qa_run, run_id}) do
      [{pid, _}] ->
        ref = Process.monitor(pid)

        try do
          reply = GenServer.call(pid, :cancel, 10_000)

          receive do
            {:DOWN, ^ref, :process, ^pid, _} -> :ok
          after
            2_000 -> :ok
          end

          reply
        catch
          :exit, _ -> :ok
        after
          Process.demonitor(ref, [:flush])
        end

      [] ->
        case Repo.get(Run, run_id) do
          nil ->
            {:error, :not_found}

          %Run{status: s} when s in ["queued", "running"] ->
            case Qa.update_run(Repo.get!(Run, run_id), %{
                   status: "cancelled",
                   error_message: "Cancelled by operator.",
                   finished_at: utc_now_sec()
                 }) do
              {:ok, _} -> :ok
              err -> err
            end

          %Run{} ->
            :ok
        end
    end
  end

  def cancel_run(_), do: {:error, :invalid_id}

  @spec active?(pos_integer()) :: boolean()
  def active?(run_id) when is_integer(run_id) and run_id > 0 do
    # A caller can receive DOWN before Registry has removed the terminated worker.
    Enum.any?(Registry.lookup(@registry, {:qa_run, run_id}), fn {pid, _} ->
      Process.alive?(pid)
    end)
  end

  def active?(_), do: false

  @doc """
  Reconciles orphaned `"queued"` / `"running"` QA runs left behind after a
  server restart (called by `Runtime.Reconciler` on boot).
  """
  @spec reconcile_orphans() :: {:ok, %{reconciled: non_neg_integer()}}
  def reconcile_orphans do
    orphans =
      from(r in Run, where: r.status in ["queued", "running"])
      |> Repo.all()
      |> Enum.reject(&active?(&1.id))

    now = utc_now_sec()

    reconciled =
      Enum.reduce(orphans, 0, fn run, count ->
        case run
             |> Run.changeset(%{
               status: "error",
               error_message: "Server restarted while QA run was in progress.",
               finished_at: now
             })
             |> Repo.update() do
          {:ok, updated} ->
            Workspaces.broadcast(updated.workspace_id, {:qa_updated, updated.workspace_id})
            count + 1

          _ ->
            count
        end
      end)

    {:ok, %{reconciled: reconciled}}
  end

  @doc "Resolves the confined captures directory for a QA run."
  @spec captures_dir_for_run(pos_integer(), pos_integer()) :: String.t()
  def captures_dir_for_run(workspace_id, run_id) do
    Path.join([
      SpecFiles.state_dir(),
      "workspaces",
      to_string(workspace_id),
      "qa_runs",
      to_string(run_id),
      "captures"
    ])
  end

  # --- GenServer Callbacks ------------------------------------------------

  def start_link({%Workspace{}, %Suite{}, %Run{id: run_id}, _opts} = init_arg) do
    GenServer.start_link(__MODULE__, init_arg, name: via(run_id))
  end

  @impl true
  def init({workspace, suite, run, opts}) do
    Process.flag(:trap_exit, true)
    site = Qa.get_site(workspace.id, suite.site_id)

    state = %__MODULE__{
      workspace: workspace,
      suite: suite,
      site: site,
      run: run,
      opts: opts,
      verification_ref: if(worker = opts[:verification_worker], do: Process.monitor(worker)),
      waiters: []
    }

    {:ok, state, {:continue, :execute}}
  end

  @impl true
  def handle_continue(:execute, state) do
    case prepare_and_launch(state) do
      {:ok, next_state} ->
        {:noreply, next_state}

      {:error, reason, next_state} ->
        final_state = finalize_error(next_state, reason)
        {:stop, :normal, final_state}
    end
  end

  @impl true
  def handle_call(:await, from, state) do
    {:noreply, %{state | waiters: [from | state.waiters]}}
  end

  def handle_call(:cancel, _from, state) do
    {:stop, :normal, :ok, cancel(state)}
  end

  defp cancel(state) do
    kill_active_process(state)

    updated_run =
      case Qa.update_run(state.run, %{
             status: "cancelled",
             error_message: "Cancelled by operator.",
             finished_at: utc_now_sec()
           }) do
        {:ok, r} -> r
        _ -> state.run
      end

    next = %{state | run: updated_run, cancelled?: true, port: nil, os_pid: nil}
    cleanup_resources(next)
    reply_waiters(next.waiters, {:ok, updated_run})
    %{next | waiters: []}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _, _}, %{verification_ref: ref} = state)
      when is_reference(ref) do
    {:stop, :normal, cancel(state)}
  end

  def handle_info({port, {:data, chunk}}, %{port: port} = state) when is_binary(chunk) do
    combined = state.line_buffer <> chunk
    {lines, rest} = split_complete_lines(combined)

    next_state =
      Enum.reduce(lines, %{state | line_buffer: rest}, fn line, acc ->
        process_ndjson_line(acc, line)
      end)

    {:noreply, next_state}
  end

  def handle_info({port, {:exit_status, code}}, %{port: port} = state) do
    state =
      if String.trim(state.line_buffer) != "" do
        process_ndjson_line(%{state | line_buffer: ""}, state.line_buffer)
      else
        state
      end

    state = %{state | port: nil, os_pid: nil}

    final_state =
      cond do
        state.cancelled? ->
          state

        state.runner_error != nil ->
          finalize_error(state, state.runner_error)

        code != 0 ->
          finalize_error(state, "QA runner exited with status #{code}")

        true ->
          finalize_completed(state)
      end

    {:stop, :normal, final_state}
  end

  def handle_info({:EXIT, _pid, _reason}, state) do
    {:noreply, state}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    kill_active_process(state)
    cleanup_resources(state)
    :ok
  end

  # --- Execution Pipeline -------------------------------------------------

  defp prepare_and_launch(%{site: nil} = state) do
    {:error, "Target QA site was not found in this workspace.", state}
  end

  defp prepare_and_launch(state) do
    with {:ok, artifacts_dir, captures_dir} <-
           prepare_artifacts_dir(state.workspace.id, state.run.id),
         {:ok, running} <-
           Qa.update_run(state.run, %{
             status: "running",
             artifacts_dir: artifacts_dir,
             started_at: utc_now_sec()
           }) do
      state = %{state | run: running, artifacts_dir: artifacts_dir}

      case maybe_boot_frozen_fixture(state) do
        {:error, reason} ->
          {:error, "Failed to boot Frozen Data fixture: #{inspect(reason)}", state}

        {:ok, lease, state} ->
          state = %{state | frozen_lease: lease}

          case launch_runner_port(state, captures_dir) do
            {:ok, next_state} -> {:ok, next_state}
            {:error, reason, failed} -> {:error, reason, failed}
          end
      end
    else
      {:error, reason} -> {:error, reason, state}
    end
  end

  defp maybe_boot_frozen_fixture(state) do
    ref = state.suite.frozen_dataset_ref || state.site.frozen_dataset_ref

    if is_binary(ref) and ref != "" do
      prep_opts =
        [
          owner_kind: "qa",
          owner_id: to_string(state.run.id),
          owner_pid: self(),
          ttl_seconds: 1_800
        ]
        |> maybe_put(:root_path, Keyword.get(state.opts, :frozen_root_path))
        |> maybe_put(:cmd_fun, Keyword.get(state.opts, :frozen_cmd_fun))

      case FrozenData.prepare_run(state.workspace, ref, prep_opts) do
        {:ok, lease} ->
          updated_run =
            case Qa.update_run(state.run, %{frozen_run_id: lease.run.id}) do
              {:ok, r} -> r
              _ -> state.run
            end

          {:ok, lease, %{state | run: updated_run}}

        {:error, reason} ->
          {:error, reason}
      end
    else
      {:ok, nil, state}
    end
  end

  defp launch_runner_port(state, captures_dir) do
    auth_opts = Keyword.take(state.opts, [:credentials_dir, :vault_key_path, :key_ring])

    case prepare_auth_temp_file(state.workspace, state.site, auth_opts) do
      {:error, reason} ->
        {:error, "Failed to decrypt site auth profile: #{inspect(reason)}", state}

      {:ok, auth_path, pattern} ->
        config_path = Path.join(state.artifacts_dir, "runner-config.json")
        state = %{state | config_path: {config_path, auth_path}, redaction_pattern: pattern}
        open_runner(state, captures_dir)
    end
  end

  defp open_runner(%{config_path: {config_path, auth_path}} = state, captures_dir) do
    config = %{
      "baseUrl" => state.site.base_url,
      "capturesDir" => captures_dir,
      "storageStatePath" => auth_path,
      "scenarios" => state.suite.scenarios_json
    }

    File.write!(config_path, Jason.encode!(config), [:binary, :exclusive])
    File.chmod!(config_path, 0o600)
    {exec, args} = resolve_runner_command(config_path, state.opts)

    if is_nil(exec) do
      {:error, "Local Node.js runtime was not found on PATH.", state}
    else
      port =
        Port.open({:spawn_executable, exec}, [
          :binary,
          :exit_status,
          :use_stdio,
          {:args, args},
          {:env, build_runner_env(state.frozen_lease, auth_path)}
        ])

      pid =
        case Port.info(port, :os_pid) do
          {:os_pid, pid} -> pid
          _ -> nil
        end

      {:ok, %{state | port: port, os_pid: pid}}
    end
  rescue
    error ->
      # The GenServer has not received the new state yet. Return it for normal cleanup.
      {:error, "Failed to launch QA runner (#{inspect(error.__struct__)}).", state}
  end

  defp prepare_auth_temp_file(workspace, site, opts) do
    case AuthProfile.load_storage_state(workspace, site, opts) do
      {:error, :not_found} ->
        {:ok, nil, nil}

      {:error, reason} ->
        {:error, reason}

      {:ok, secret} ->
        tmp_dir =
          Path.join(
            System.tmp_dir!(),
            "pal_qa_run_auth_#{site.id}_#{:crypto.strong_rand_bytes(8) |> Base.url_encode64(padding: false)}"
          )

        tmp_file = Path.join(tmp_dir, "storage_state.json")

        try do
          File.mkdir_p!(tmp_dir)
          :ok = File.chmod(tmp_dir, 0o700)

          :ok =
            File.write(tmp_file, FactoryHarnessUi.Secret.expose(secret), [
              :write,
              :binary,
              :exclusive
            ])

          :ok = File.chmod(tmp_file, 0o600)
          {:ok, tmp_file, auth_pattern(FactoryHarnessUi.Secret.expose(secret))}
        rescue
          e ->
            _ = File.rm_rf(tmp_dir)
            {:error, Exception.message(e)}
        end
    end
  end

  defp auth_pattern(json) do
    profile = Jason.decode!(json)

    storage =
      for %{"localStorage" => entries} <- profile["origins"] || [],
          is_list(entries),
          entry <- entries,
          do: entry

    values =
      for %{"value" => value} <- profile["cookies"] ++ storage,
          is_binary(value) and value != "",
          do: value

    if values != [], do: :binary.compile_pattern(values)
  end

  defp resolve_runner_command(config_path, opts) do
    case Keyword.get(opts, :runner_cmd) do
      {exec, prefix_args} when is_binary(exec) and is_list(prefix_args) ->
        {exec, prefix_args ++ ["--config", config_path]}

      _ ->
        script = Keyword.get(opts, :runner_script) || default_runner_script()
        node = Keyword.get(opts, :node_bin) || System.find_executable("node")
        if is_binary(node), do: {node, [script, "--config", config_path]}, else: {nil, []}
    end
  end

  defp default_runner_script do
    Application.app_dir(:factory_harness_ui, "priv/qa/runner.mjs")
  end

  defp build_runner_env(lease, _auth_path) do
    case lease do
      %{env: env} when is_map(env) ->
        Enum.map(env, fn {k, v} ->
          {String.to_charlist(to_string(k)), String.to_charlist(to_string(v))}
        end)

      _ ->
        []
    end
  end

  # --- NDJSON Event Handling & Product Graph Loop -------------------------

  defp process_ndjson_line(state, line) do
    trimmed = String.trim(line)

    case Jason.decode(trimmed) do
      {:ok, %{"type" => "scenario_result"} = event} ->
        persist_scenario_event(state, event)

      {:ok, %{"type" => "error", "message" => msg}} when is_binary(msg) ->
        %{state | runner_error: sanitize_text(msg, state)}

      _ ->
        state
    end
  end

  defp persist_scenario_event(state, event) do
    scenario_id = to_string(event["scenario_id"] || "scenario-#{length(state.results) + 1}")
    title = to_string(event["title"] || scenario_id)
    screen_id = event["screen_id"]
    route = strip_query(event["route"] || "/")
    raw_pillars = sanitize_pillars(event["pillars"], state)
    console_errors = sanitize_errors(event["console_errors"], state)

    duration_ms =
      if is_integer(event["duration_ms"]) and event["duration_ms"] >= 0,
        do: event["duration_ms"],
        else: 0

    {capture_rel, abs_capture, width, height} =
      resolve_and_measure_capture(state.artifacts_dir, event["capture_rel_path"])

    {pillars_after_graph, pins} =
      maybe_close_product_graph_loop(
        state,
        screen_id,
        capture_rel,
        abs_capture,
        raw_pillars,
        event["pins"]
      )

    graded = Triage.grade_pillars(pillars_after_graph)
    status_str = Atom.to_string(graded.status)

    group_key =
      Triage.failure_group_key(%{
        status: status_str,
        route: route,
        pillars_json: pillars_after_graph,
        console_errors_json: console_errors
      })

    attrs = %{
      scenario_id: scenario_id,
      title: title,
      screen_id: screen_id,
      route: route,
      status: status_str,
      pillars_json: stringify_pillars(pillars_after_graph),
      capture_rel_path: capture_rel,
      capture_width: width,
      capture_height: height,
      pins_json: if(is_list(pins), do: pins, else: []),
      console_errors_json: console_errors,
      failure_group_key: group_key,
      duration_ms: duration_ms
    }

    case Qa.record_scenario_result(state.run, attrs) do
      {:ok, result} -> %{state | results: state.results ++ [result]}
      {:error, _reason} -> %{state | runner_error: "Could not save a QA scenario result."}
    end
  end

  defp resolve_and_measure_capture(artifacts_dir, rel_path)
       when is_binary(artifacts_dir) and is_binary(rel_path) and rel_path != "" do
    captures_root = Path.join(artifacts_dir, "captures")

    with true <- not String.starts_with?(rel_path, "/"),
         true <- not String.contains?(rel_path, ["..", "\\", "\0"]),
         "captures/" <> filename <- rel_path,
         true <- filename != "" and not String.contains?(filename, "/"),
         {:ok, ^captures_root} <- DesignArtifacts.canonical_dir(captures_root),
         abs_path = Path.join(captures_root, filename),
         {:ok, %File.Stat{type: :regular, size: size}} when size > 0 and size <= @max_png_bytes <-
           File.lstat(abs_path),
         {:ok, bytes} when byte_size(bytes) <= @max_png_bytes <- File.read(abs_path) do
      case Triage.png_dimensions(bytes) do
        {:ok, {w, h}} -> {rel_path, abs_path, w, h}
        :error -> {nil, nil, nil, nil}
      end
    else
      _ -> {nil, nil, nil, nil}
    end
  end

  defp resolve_and_measure_capture(_, _), do: {nil, nil, nil, nil}

  defp maybe_close_product_graph_loop(
         state,
         screen_id,
         capture_rel,
         abs_capture,
         raw_pillars,
         raw_pins
       ) do
    attach? = Keyword.get(state.opts, :attach_captures, true)
    run_parity? = Keyword.get(state.opts, :run_parity, false)
    pins = if is_list(raw_pins), do: raw_pins, else: []

    if is_binary(screen_id) and is_binary(abs_capture) and attach? do
      case Maintenance.attach_verification_capture(state.workspace, screen_id, abs_capture) do
        {:ok, _} when run_parity? ->
          parity_opts = Keyword.get(state.opts, :parity_opts, [])

          case Parity.analyze_surface(state.workspace, screen_id, parity_opts) do
            {:ok, %{notes: []}} ->
              updated_visual = %{
                "state" => "pass",
                "reason" => "Vision parity matched design baseline.",
                "capture" => capture_rel
              }

              {Map.put(raw_pillars, "visual", updated_visual), pins}

            {:ok, %{notes: notes}} when is_list(notes) ->
              updated_visual = %{
                "state" => "fail",
                "verified" => false,
                "reason" => Enum.join(notes, "; "),
                "capture" => capture_rel
              }

              {Map.put(raw_pillars, "visual", updated_visual), pins}

            _ ->
              {raw_pillars, pins}
          end

        _ ->
          {raw_pillars, pins}
      end
    else
      {raw_pillars, pins}
    end
  end

  # --- Finalization & Cleanup ---------------------------------------------

  defp finalize_completed(state) do
    expected = Enum.map(state.suite.scenarios_json, & &1["id"])
    actual = Enum.map(state.results, & &1.scenario_id)

    if Enum.sort(expected) == Enum.sort(actual) do
      save_summary(state, Triage.summarize_run(state.results))
    else
      finalize_error(state, "QA runner did not report exactly one result per scenario.")
    end
  end

  defp save_summary(state, summary) do
    updated_run =
      case Qa.update_run(state.run, %{
             status: summary.status,
             open_p1_count: summary.open_p1_count,
             pillars_summary_json: summary.pillars_summary,
             error_message: nil,
             finished_at: utc_now_sec()
           }) do
        {:ok, r} -> r
        _ -> state.run
      end

    next = %{state | run: updated_run}
    cleanup_resources(next)

    reply_waiters(
      next.waiters,
      {:ok, Qa.get_run(state.workspace.id, updated_run.id) || updated_run}
    )

    %{next | waiters: []}
  end

  defp finalize_error(state, reason) do
    msg = reason |> format_reason() |> redact_secrets(state.frozen_lease)

    updated_run =
      case Qa.update_run(state.run, %{
             status: "error",
             open_p1_count: 0,
             error_message: msg,
             finished_at: utc_now_sec()
           }) do
        {:ok, r} -> r
        _ -> state.run
      end

    next = %{state | run: updated_run}
    cleanup_resources(next)

    reply_waiters(
      next.waiters,
      {:ok, Qa.get_run(state.workspace.id, updated_run.id) || updated_run}
    )

    %{next | waiters: []}
  end

  defp cleanup_resources(state) do
    case state.config_path do
      {cfg, auth} ->
        cleanup_file(cfg)
        cleanup_auth_file(auth)

      _ ->
        :ok
    end

    case state.frozen_lease do
      %{run: %{id: frozen_id}} ->
        release_opts =
          [reason: "QA run completed."]
          |> maybe_put(:cmd_fun, Keyword.get(state.opts, :frozen_cmd_fun))

        _ = FrozenData.release_run(frozen_id, release_opts)
        :ok

      _ ->
        :ok
    end
  end

  defp kill_active_process(%{port: port, os_pid: os_pid}) do
    if is_port(port) and Port.info(port) != nil do
      try do
        Port.close(port)
      catch
        _, _ -> :ok
      end
    end

    if is_integer(os_pid) and os_pid > 0 do
      _ = System.cmd("kill", ["-TERM", to_string(os_pid)], stderr_to_stdout: true)
    end

    :ok
  end

  defp cleanup_file(nil), do: :ok
  defp cleanup_file(path) when is_binary(path), do: _ = File.rm(path)

  defp cleanup_auth_file(nil), do: :ok

  defp cleanup_auth_file(path) when is_binary(path) do
    _ = File.rm(path)
    _ = File.rm_rf(Path.dirname(path))
    :ok
  end

  defp prepare_artifacts_dir(workspace_id, run_id) do
    root = SpecFiles.state_dir()

    # Create each component separately so a link cannot redirect mkdir or chmod.
    with :ok <- File.mkdir_p(root),
         {:ok, root} <- DesignArtifacts.canonical_dir(root),
         {:ok, workspaces} <- ensure_dir(root, "workspaces"),
         {:ok, workspace} <- ensure_dir(workspaces, to_string(workspace_id)),
         {:ok, base} <- ensure_dir(workspace, "qa_runs"),
         run_dir = Path.join(base, to_string(run_id)),
         :ok <- File.mkdir(run_dir),
         :ok <- File.chmod(run_dir, 0o700),
         captures_dir = Path.join(run_dir, "captures"),
         :ok <- File.mkdir(captures_dir) do
      {:ok, run_dir, captures_dir}
    end
  end

  defp ensure_dir(parent, name) do
    path = Path.join(parent, name)

    case File.mkdir(path) do
      :ok ->
        {:ok, path}

      {:error, :eexist} ->
        case File.lstat(path) do
          {:ok, %File.Stat{type: :directory}} -> {:ok, path}
          _ -> {:error, :unsafe_path}
        end

      err ->
        err
    end
  end

  defp await_run(workspace_id, run_id, timeout) do
    case Registry.lookup(@registry, {:qa_run, run_id}) do
      [{pid, _}] ->
        try do
          case GenServer.call(pid, :await, timeout) do
            {:ok, run} -> terminal_result(run)
            error -> error
          end
        catch
          :exit, {:timeout, _} ->
            cancel_run(run_id)
            {:error, :timeout}

          :exit, _ ->
            terminal_result(Qa.get_run(workspace_id, run_id))
        end

      [] ->
        terminal_result(Qa.get_run(workspace_id, run_id))
    end
  end

  defp terminal_result(nil), do: {:error, :not_found}

  defp terminal_result(%Run{status: s}) when s in ["queued", "running"],
    do: {:error, :incomplete_run}

  defp terminal_result(%Run{} = run), do: {:ok, run}

  defp reply_waiters(waiters, reply) do
    Enum.each(waiters, fn from -> GenServer.reply(from, reply) end)
  end

  defp split_complete_lines(binary) do
    parts = String.split(binary, "\n")

    case Enum.reverse(parts) do
      [last | rev_lines] -> {Enum.reverse(rev_lines), last}
      [] -> {[], ""}
    end
  end

  defp stringify_pillars(map) when is_map(map) do
    Map.new(map, fn {k, v} -> {to_string(k), stringify_deep(v)} end)
  end

  defp stringify_deep(%{} = m), do: Map.new(m, fn {k, v} -> {to_string(k), stringify_deep(v)} end)
  defp stringify_deep(list) when is_list(list), do: Enum.map(list, &stringify_deep/1)

  defp stringify_deep(val) when is_atom(val) and not is_boolean(val) and not is_nil(val),
    do: Atom.to_string(val)

  defp stringify_deep(val), do: val

  # Filter browser output before it reaches SQLite, failure groups or handoff briefs.
  # Leave protocol fields (scenario IDs, states and capture paths) intact.
  defp sanitize_errors(errors, state) when is_list(errors) do
    for error when is_map(error) <- Enum.take(errors, 50) do
      error
      |> Map.take(["kind", "status", "url", "message"])
      |> Map.new(fn
        {"url", url} -> {"url", sanitize_text(strip_query(url), state)}
        {key, value} -> {key, sanitize_text(value, state)}
      end)
    end
  end

  defp sanitize_errors(_, _), do: []

  defp sanitize_pillars(pillars, state) when is_map(pillars) do
    Map.new(pillars, fn
      {key, %{"reason" => reason} = grade} ->
        {key, %{grade | "reason" => sanitize_text(reason, state)}}

      entry ->
        entry
    end)
  end

  defp sanitize_pillars(_, _), do: %{}

  defp strip_query(url) when is_binary(url), do: hd(String.split(url, ["?", "#"], parts: 2))
  defp strip_query(value), do: value

  defp sanitize_text(text, state) when is_binary(text) do
    text =
      if state.redaction_pattern,
        do: :binary.replace(text, state.redaction_pattern, "[REDACTED]", [:global]),
        else: text

    text
    |> redact_secrets(state.frozen_lease)
    |> String.replace(~r{(https?://[^\s?#]+)[?#]\S+}i, "\\1")
    |> String.slice(0, 400)
  end

  defp sanitize_text(value, _state), do: value

  defp redact_secrets(text, %{redact: secrets}) when is_binary(text) and is_list(secrets) do
    Enum.reduce(secrets, text, fn
      s, acc when is_binary(s) and byte_size(s) > 0 -> String.replace(acc, s, "[REDACTED]")
      _, acc -> acc
    end)
  end

  defp redact_secrets(text, _), do: text

  defp format_reason(r) when is_binary(r), do: r
  defp format_reason(r), do: inspect(r)

  defp maybe_put(opts, _k, nil), do: opts
  defp maybe_put(opts, k, v), do: Keyword.put(opts, k, v)

  defp via(run_id), do: {:via, Registry, {@registry, {:qa_run, run_id}}}
  defp utc_now_sec, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
