defmodule FactoryHarnessUi.Runtime.RunServer do
  @moduledoc """
  Supervised GenServer managing a live `factory-harness` run.

  Supports two execution modes:
  - `:detached` (preferred when `factory-harness` advertises `--detached`):
    spawns `factory-harness` detached from the BEAM so UI restarts never
    interrupt active builds or reviews, tails `<run_dir>/events.jsonl`
    persisting `last_event_seq`, and delivers commands via
    `<run_dir>/control.jsonl`.
  - `:port` (backwards-compatible fallback for older binaries or explicit
    `detached: false`): manages `factory-harness` directly over an Erlang `Port`.

  Lives under `FactoryHarnessUi.RunSupervisor` and registers in
  `FactoryHarnessUi.RunRegistry` as `{:run, thread.id}` so switching LiveViews
  or threads never interrupts active runs.
  """

  use GenServer, restart: :temporary

  require Logger

  alias FactoryHarnessUi.{
    Credentials,
    LocalEnv,
    ModelCatalog,
    Models,
    Reasoning,
    Repo,
    RuntimeConfig,
    Secret,
    SpecFiles,
    Threads,
    WorkspaceSecrets,
    Workspaces
  }

  alias FactoryHarnessUi.LocalSearch.Agent, as: SearchAgent

  alias FactoryHarnessUi.Runtime.{
    EgressProxy,
    GitPr,
    InferenceLease,
    PlannerRunner,
    SandboxPolicy
  }

  alias FactoryHarnessUi.Threads.{Message, Run, Thread}

  @registry FactoryHarnessUi.RunRegistry
  @supervisor FactoryHarnessUi.RunSupervisor
  @supported_commands ~w(steer follow_up abort answer get_state)
  @max_stderr_lines 20
  @probe_timeout_ms 2_000
  @default_poll_interval_ms 250
  @default_startup_grace_ms 2_000
  # Keep the existing builder provider pin when help is unavailable.
  @unverified_flags MapSet.new(["--provider"])
  @credential_opt_keys [
    :credential_store,
    :credentials_file,
    :pi_auth_path,
    :pi_models_path,
    :get_env,
    :home,
    :cmd_runner,
    :security_bin,
    :secret_tool_bin,
    :os_type,
    :find_executable,
    :file_exists?
  ]

  defstruct [
    :thread,
    :run,
    :spec_path,
    :harness_bin,
    :port,
    :os_pid,
    :key_pattern,
    :workspace_secret_names,
    :effective_reviewer,
    :review_verdict,
    :harness_run_id,
    :start_commit,
    :progress_message_id,
    :stderr_log_path,
    :pid_alive_fun,
    :detached_started_at,
    :pending_initial_message,
    :lease_ref,
    :poll_timer,
    :egress_proxy_pid,
    :egress_proxy_port,
    :sandbox_mode,
    :inference_lease_hash,
    :inference_lease_expires_at,
    mode: :port,
    last_event_seq: 0,
    events_offset: 0,
    event_failures: 0,
    poll_interval_ms: @default_poll_interval_ms,
    startup_grace_ms: @default_startup_grace_ms,
    line_buffer: "",
    stderr_lines: [],
    tool_events: [],
    tool_results_count: 0,
    tool_steps: [],
    tool_ids: MapSet.new(),
    tool_settled_ids: MapSet.new(),
    tool_aggregate?: false,
    tool_start_names: [],
    tool_start_count: 0,
    tool_completed_count: 0,
    queued_follow_ups: [],
    run_ended: false
  ]

  alias FactoryHarnessUi.Sync.{Id, Policy, RunMirror}

  # --- Public API ---

  @spec start_run(Thread.t(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def start_run(%Thread{} = thread, opts \\ []) do
    builder = Keyword.get(opts, :builder_model) || thread.builder
    reviewer = Keyword.get(opts, :reviewer_model) || thread.reviewer
    run_sync_id = Id.generate()
    opts = Keyword.put(opts, :sync_id, run_sync_id)

    with :ok <- validate_thread(thread),
         :ok <- Policy.permit_local_execution(thread),
         :ok <- validate_spec_thread(thread),
         :ok <- ensure_not_planning(thread.id),
         :ok <- ensure_not_running(thread.id),
         {:ok, spec_path} <- resolve_spec_path(thread, opts),
         :ok <- validate_routes(builder, reviewer),
         {:ok, harness_bin} <- resolve_harness_bin(opts),
         :ok <- validate_repo_dir(thread.repo_path),
         {:ok, secret, _source} <- resolve_api_key(opts),
         {:ok, shared} <- RunMirror.claim(thread, run_sync_id, opts[:allow_team_control] == true),
         {:ok, run} <- create_claimed_run(shared, thread, opts, builder, reviewer) do
      opts =
        Keyword.update(opts, :prompt, nil, fn text ->
          if prompt = non_blank_or_nil(text), do: redact_secret(prompt, secret)
        end)

      case DynamicSupervisor.start_child(
             @supervisor,
             {__MODULE__, {thread, run, spec_path, harness_bin, lease_opts(opts, shared)}}
           ) do
        {:ok, _pid} ->
          RunMirror.start(shared, thread, run)
          {:ok, Threads.get_run(run.id) || run}

        {:error, reason} ->
          RunMirror.release(shared, run_sync_id)
          File.rm(launch_pid_path(run.run_dir))

          _ =
            Threads.update_run(run, %{
              status: "error",
              error_message: "Failed to start RunServer: #{inspect(reason)}"
            })

          case reason do
            {:already_started, _pid} -> {:error, :already_running}
            _ -> {:error, reason}
          end
      end
    end
  end

  @doc """
  Resumes a saved Factory Harness `run` in-place using `factory-harness resume <run_dir>`
  inside `run.checkout_dir`.
  """
  @spec resume_run(Thread.t(), Run.t(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def resume_run(%Thread{} = thread, %Run{} = run, opts \\ []) do
    with :ok <- validate_thread(thread),
         :ok <- Policy.permit_local_execution(thread),
         :ok <- validate_resumable_run(thread, run),
         :ok <- ensure_not_planning(thread.id),
         :ok <- ensure_not_running(thread.id),
         :ok <- validate_routes(run.builder_model, run.reviewer_model),
         {:ok, harness_bin} <- resolve_harness_bin(opts),
         {:ok, _key_source} <- ensure_api_key_available(opts),
         {:ok, shared} <- RunMirror.claim(thread, run.sync_id, run.allow_team_control) do
      case DynamicSupervisor.start_child(
             @supervisor,
             {__MODULE__, {:resume, thread, run, harness_bin, lease_opts(opts, shared)}}
           ) do
        {:ok, _pid} ->
          RunMirror.start(shared, thread, run)
          {:ok, Threads.get_run(run.id) || run}

        {:error, {:already_started, _pid}} ->
          {:error, :already_running}

        {:error, reason} ->
          RunMirror.release(shared, run.sync_id)

          _ =
            Threads.update_run(run, %{
              status: "error",
              error_message: "Failed to resume RunServer: #{inspect(reason)}"
            })

          {:error, reason}
      end
    end
  end

  @doc """
  Re-attaches a `RunServer` in `:detached` mode to an already-running
  `factory-harness` OS process for `thread` and `run`.

  Tails `<run_dir>/events.jsonl` skipping events with `seq <= run.last_event_seq`
  so zero messages are duplicated, and routes live commands through
  `<run_dir>/control.jsonl`.
  """
  @spec attach_run(Thread.t(), Run.t(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def attach_run(%Thread{} = thread, %Run{} = run, opts \\ []) do
    with :ok <- validate_thread(thread),
         :ok <- ensure_not_running(thread.id),
         %Run{} = run <- Threads.get_run(run.id) || {:error, :not_running},
         :ok <- validate_attachable_run(thread, run),
         {:ok, os_pid} <- resolve_live_attach_pid(run.run_dir, opts),
         {:ok, shared} <- reclaim_lease(thread, run) do
      case DynamicSupervisor.start_child(
             @supervisor,
             {__MODULE__, {:attach, thread, run, os_pid, lease_opts(opts, shared)}}
           ) do
        {:ok, _pid} ->
          RunMirror.start(shared, thread, run)
          {:ok, Threads.get_run(run.id) || run}

        {:error, {:already_started, _pid}} ->
          {:error, :already_running}

        {:error, reason} ->
          if shared, do: write_detached_command(run.run_dir, %{"type" => "abort"})
          {:error, reason}
      end
    end
  end

  # New shared runs must stop with their lease owner. Local runs retain
  # detached mode. Existing detached runs must reclaim before replay.
  defp lease_opts(opts, nil), do: opts
  defp lease_opts(opts, shared), do: Keyword.merge(opts, shared: shared, detached: false)

  defp reclaim_lease(thread, run) do
    case RunMirror.claim(thread, run.sync_id, run.allow_team_control) do
      {:ok, _} = ok ->
        ok

      error ->
        write_detached_command(run.run_dir, %{"type" => "abort"})
        error
    end
  end

  @doc """
  Enqueues a mid-turn follow-up message in `RunServer` state so it is held for
  the next turn boundary, can be cancelled before delivery, or can be promoted
  immediately via `"steer"`.
  """
  @spec enqueue_follow_up(integer(), integer(), term(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def enqueue_follow_up(thread_id, run_id, body, opts \\ []) do
    with :ok <- validate_builder_body(body),
         {:ok, run} <- fetch_builder_run(thread_id, run_id),
         :ok <- validate_builder_run_status(run) do
      case lookup(thread_id) do
        {:ok, pid} ->
          try do
            GenServer.call(pid, {:enqueue_follow_up, run_id, body, opts}, 5_000)
          catch
            :exit, {:timeout, _} -> {:error, :timeout}
            :exit, _ -> {:error, :not_running}
          end

        :error ->
          {:error, :not_running}
      end
    end
  end

  @doc """
  Returns pending queued follow-up items tracked in `RunServer` for `thread_id`
  (optionally scoped to `run_id`).
  """
  @spec queued_follow_ups(integer(), integer() | nil) :: [map()]
  def queued_follow_ups(thread_id, run_id \\ nil) do
    case lookup(thread_id) do
      {:ok, pid} ->
        try do
          GenServer.call(pid, {:get_queued_follow_ups, run_id}, 2_000)
        catch
          :exit, _ -> []
        end

      :error ->
        []
    end
  end

  @doc """
  Cancels a queued follow-up message before it is delivered to the harness.
  """
  @spec cancel_queued_follow_up(integer(), integer(), String.t() | integer()) ::
          :ok | {:error, term()}
  def cancel_queued_follow_up(thread_id, run_id, queue_id) do
    case lookup(thread_id) do
      {:ok, pid} ->
        try do
          GenServer.call(pid, {:cancel_queued_follow_up, run_id, to_string(queue_id)}, 5_000)
        catch
          :exit, {:timeout, _} -> {:error, :timeout}
          :exit, _ -> {:error, :not_running}
        end

      :error ->
        {:error, :not_running}
    end
  end

  @doc """
  Promotes a queued follow-up message to an immediate `"steer"` interrupt,
  delivering it to the live harness and removing it from the pending queue.
  """
  @spec promote_queued_follow_up(integer(), integer(), String.t() | integer(), keyword()) ::
          {:ok, Message.t()} | {:error, term()}
  def promote_queued_follow_up(thread_id, run_id, queue_id, opts \\ []) do
    case lookup(thread_id) do
      {:ok, pid} ->
        try do
          GenServer.call(
            pid,
            {:promote_queued_follow_up, run_id, to_string(queue_id), opts},
            5_000
          )
        catch
          :exit, {:timeout, _} -> {:error, :timeout}
          :exit, _ -> {:error, :not_running}
        end

      :error ->
        {:error, :not_running}
    end
  end

  @doc """
  Stores a run-scoped Builder message and sends it to the live harness as
  `steer` or `follow_up`.
  """
  @spec send_builder_message(integer(), integer(), String.t(), term(), keyword()) ::
          {:ok, Message.t()} | {:error, term()}
  def send_builder_message(thread_id, run_id, mode, body, opts \\ []) do
    with :ok <- validate_builder_mode(mode),
         :ok <- validate_builder_body(body),
         {:ok, run} <- fetch_builder_run(thread_id, run_id),
         :ok <- validate_builder_run_status(run) do
      case lookup(thread_id) do
        {:ok, pid} ->
          try do
            GenServer.call(pid, {:send_builder_message, run_id, mode, body, opts}, 5_000)
          catch
            :exit, {:timeout, _} -> {:error, :timeout}
            :exit, _ -> {:error, :not_running}
          end

        :error ->
          {:error, :not_running}
      end
    end
  end

  @spec send_command(integer() | pid(), map()) :: :ok | {:error, term()}
  def send_command(target, command_map) when is_map(command_map) do
    with {:ok, normalized} <- normalize_command(command_map),
         {:ok, pid} <- command_target(target) do
      try do
        GenServer.call(pid, {:send_command, normalized}, 5_000)
      catch
        :exit, _ -> {:error, :not_running}
      end
    else
      :error -> {:error, :not_running}
      {:error, reason} -> {:error, reason}
    end
  end

  defp command_target(pid) when is_pid(pid), do: {:ok, pid}
  defp command_target(thread_id), do: lookup(thread_id)

  @spec active?(integer()) :: boolean()
  def active?(thread_id) do
    case lookup(thread_id) do
      {:ok, pid} -> Process.alive?(pid)
      :error -> false
    end
  end

  @doc """
  Returns the path to the live OS PID marker file inside `run_dir`.
  """
  @spec pid_file_path(String.t()) :: String.t()
  def pid_file_path(run_dir) when is_binary(run_dir) do
    Path.join(run_dir, "harness.pid")
  end

  @doc """
  Returns the path to the sidecar OS PID file stored outside `run_dir` so fresh
  `factory-harness run` invocations still observe an empty `run_dir`.
  """
  @spec sidecar_pid_path(String.t()) :: String.t()
  def sidecar_pid_path(run_dir) when is_binary(run_dir) do
    run_dir <> ".pid"
  end

  @doc """
  Returns the path to the sidecar stderr log stored outside `run_dir`.
  """
  @spec stderr_log_path(String.t()) :: String.t()
  def stderr_log_path(run_dir) when is_binary(run_dir) do
    run_dir <> ".stderr.log"
  end

  @doc """
  Returns the path to `<run_dir>/events.jsonl`.
  """
  @spec events_file_path(String.t()) :: String.t()
  def events_file_path(run_dir) when is_binary(run_dir) do
    Path.join(run_dir, "events.jsonl")
  end

  @doc """
  Returns the path to `<run_dir>/control.jsonl`.
  """
  @spec control_file_path(String.t()) :: String.t()
  def control_file_path(run_dir) when is_binary(run_dir) do
    Path.join(run_dir, "control.jsonl")
  end

  # The harness requires an empty run directory until run_start.
  @doc false
  def launch_pid_path(run_dir), do: run_dir <> ".launch.pid"

  @doc false
  @spec read_pid_candidates(String.t() | nil) :: [pos_integer()]
  def read_pid_candidates(run_dir) when is_binary(run_dir) and run_dir != "" do
    [sidecar_pid_path(run_dir), pid_file_path(run_dir)]
    |> Enum.flat_map(fn path ->
      case parse_pid_file(path) do
        {:ok, pid} -> [pid]
        :error -> []
      end
    end)
    |> Enum.uniq()
  end

  def read_pid_candidates(_), do: []

  @doc false
  @spec read_pid_file(String.t() | nil) :: {:ok, pos_integer()} | :error
  def read_pid_file(run_dir) do
    case read_pid_candidates(run_dir) do
      [pid | _] -> {:ok, pid}
      [] -> :error
    end
  end

  @doc false
  @spec find_live_pid(String.t() | nil, keyword()) :: {:ok, pos_integer()} | :error
  def find_live_pid(run_dir, opts \\ [])

  def find_live_pid(run_dir, opts) when is_binary(run_dir) and run_dir != "" do
    alive? = Keyword.get(opts, :pid_alive_fun, &default_pid_alive?/1)

    case Enum.find(read_pid_candidates(run_dir), fn pid -> alive?.(pid) == true end) do
      pid when is_integer(pid) and pid > 0 -> {:ok, pid}
      _ -> :error
    end
  end

  def find_live_pid(_, _), do: :error

  @doc false
  @spec default_pid_alive?(pos_integer()) :: boolean()
  def default_pid_alive?(pid) when is_integer(pid) and pid > 0 do
    process_alive_for_bin?(pid, nil)
  end

  def default_pid_alive?(_), do: false

  @doc false
  @spec write_sidecar_pid_file(String.t() | nil, pos_integer() | nil) :: :ok
  def write_sidecar_pid_file(run_dir, os_pid)
      when is_binary(run_dir) and run_dir != "" and is_integer(os_pid) and os_pid > 0 do
    _ = File.mkdir_p(Path.dirname(run_dir))

    if File.write(sidecar_pid_path(run_dir), "#{os_pid}\n") == :ok do
      _ = File.rm(launch_pid_path(run_dir))
    end

    :ok
  end

  def write_sidecar_pid_file(_, _), do: :ok

  @doc false
  @spec write_pid_file(String.t() | nil, pos_integer() | nil) :: :ok
  def write_pid_file(run_dir, os_pid)
      when is_binary(run_dir) and run_dir != "" and is_integer(os_pid) and os_pid > 0 do
    if File.dir?(run_dir) do
      if File.write(pid_file_path(run_dir), "#{os_pid}\n") == :ok do
        _ = File.rm(launch_pid_path(run_dir))
      end
    end

    :ok
  end

  def write_pid_file(_, _), do: :ok

  @doc false
  @spec remove_pid_file(String.t() | nil) :: :ok
  def remove_pid_file(run_dir) when is_binary(run_dir) and run_dir != "" do
    _ = File.rm(pid_file_path(run_dir))
    _ = File.rm(sidecar_pid_path(run_dir))
    _ = File.rm(launch_pid_path(run_dir))
    :ok
  end

  def remove_pid_file(_), do: :ok

  # --- GenServer callbacks ---

  def start_link({:attach, %Thread{} = thread, %Run{} = run, os_pid, opts}) do
    GenServer.start_link(
      __MODULE__,
      {:attach, thread, run, os_pid, opts},
      name: via_tuple(thread.id)
    )
  end

  def start_link({:resume, %Thread{} = thread, %Run{} = run, harness_bin, opts}) do
    GenServer.start_link(
      __MODULE__,
      {:resume, thread, run, harness_bin, opts},
      name: via_tuple(thread.id)
    )
  end

  def start_link({%Thread{} = thread, %Run{} = run, spec_path, harness_bin, opts}) do
    GenServer.start_link(
      __MODULE__,
      {thread, run, spec_path, harness_bin, opts},
      name: via_tuple(thread.id)
    )
  end

  @impl true
  def init({:attach, %Thread{} = thread, %Run{} = run, os_pid, opts}) do
    Process.flag(:trap_exit, true)

    start_commit =
      case run.result_json do
        %{"start_commit" => sha} when is_binary(sha) and sha != "" -> sha
        _ -> nil
      end

    pattern = recovery_pattern(thread.workspace_id, opts)

    pid_alive_fun =
      case Keyword.get(opts, :pid_alive_fun) do
        fun when is_function(fun, 1) -> fun
        _ -> &default_pid_alive?/1
      end

    # Rehydrate inference lease and re-bind egress proxy for live detached runs across restarts
    _ = InferenceLease.rehydrate(run)

    {egress_proxy_pid, egress_proxy_port} =
      maybe_rebind_egress_proxy(thread, run, Keyword.get(opts, :rebind_egress_port))

    state = %__MODULE__{
      lease_ref: RunMirror.watch_lease(opts[:shared], thread, run, opts),
      thread: thread,
      run: run,
      os_pid: os_pid,
      mode: :detached,
      key_pattern: pattern,
      effective_reviewer: run.reviewer_model,
      start_commit: start_commit,
      last_event_seq: run.last_event_seq || 0,
      events_offset: 0,
      stderr_log_path: stderr_log_path(run.run_dir),
      pid_alive_fun: pid_alive_fun,
      detached_started_at: nil,
      pending_initial_message: pending_instruction(run),
      egress_proxy_pid: egress_proxy_pid,
      egress_proxy_port: egress_proxy_port,
      sandbox_mode: run.sandbox_mode,
      inference_lease_hash: run.inference_lease_hash,
      inference_lease_expires_at: run.inference_lease_expires_at,
      poll_interval_ms: Keyword.get(opts, :poll_interval_ms, @default_poll_interval_ms),
      startup_grace_ms: Keyword.get(opts, :startup_grace_ms, @default_startup_grace_ms)
    }

    {:ok, state, {:continue, :attach_boot}}
  end

  def init({:resume, %Thread{} = thread, %Run{} = run, harness_bin, opts}) do
    start_commit =
      case run.result_json do
        %{"start_commit" => sha} when is_binary(sha) and sha != "" -> sha
        _ -> nil
      end

    state = %__MODULE__{
      lease_ref: RunMirror.watch_lease(opts[:shared], thread, run, opts),
      thread: thread,
      run: run,
      harness_bin: harness_bin,
      effective_reviewer: run.reviewer_model,
      start_commit: start_commit,
      last_event_seq: run.last_event_seq || 0,
      poll_interval_ms: Keyword.get(opts, :poll_interval_ms, @default_poll_interval_ms),
      startup_grace_ms: Keyword.get(opts, :startup_grace_ms, @default_startup_grace_ms)
    }

    {:ok, state, {:continue, {:resume_boot, opts}}}
  end

  def init({%Thread{} = thread, %Run{} = run, spec_path, harness_bin, opts}) do
    state = %__MODULE__{
      lease_ref: RunMirror.watch_lease(opts[:shared], thread, run, opts),
      thread: thread,
      run: run,
      spec_path: spec_path,
      harness_bin: harness_bin,
      last_event_seq: run.last_event_seq || 0,
      poll_interval_ms: Keyword.get(opts, :poll_interval_ms, @default_poll_interval_ms),
      startup_grace_ms: Keyword.get(opts, :startup_grace_ms, @default_startup_grace_ms)
    }

    # Persist the redacted instruction before the caller clears the composer.
    {prompt, opts} = Keyword.pop(opts, :prompt)

    initial =
      if prompt do
        create_builder_message(state, "steer", prompt, opts, %{"delivery_state" => "pending"})
      else
        {:ok, nil}
      end

    case initial do
      {:ok, message} -> {:ok, state, {:continue, {:boot, opts, message}}}
      {:error, _} -> {:stop, :prompt_storage_failed}
    end
  end

  @impl true
  def handle_continue(:attach_boot, state) do
    handle_detached_poll(state)
  end

  def handle_continue({:boot, opts, message}, state) do
    with :ok <- prepare_isolated_checkout(state.thread.repo_path, state.run.checkout_dir),
         :ok <- create_directory(state.run.run_dir),
         {:ok, state} <- spawn_harness(state, opts, message),
         :ok <- maybe_send_port_initial_instruction(state, message) do
      {:ok, run} =
        Threads.update_run(state.run, %{
          status: "working",
          reviewer_model: state.effective_reviewer
        })

      {:ok, thread} = Threads.update_thread_status(state.thread, "working")
      broadcast_workspace_update(thread)

      state = %{state | run: run, thread: thread}
      state = maybe_schedule_initial_poll(state)
      {:noreply, state}
    else
      {:error, reason} ->
        if message, do: record_delivery(message, "failed")
        fail_boot(state, reason)
        {:stop, :normal, %{state | run_ended: true}}
    end
  end

  def handle_continue({:resume_boot, opts}, state) do
    with {:ok, state, follow_up_msg} <- spawn_resume(state, opts) do
      budget_usd = Keyword.get(opts, :budget_usd) || state.run.budget_usd

      {:ok, run} =
        Threads.update_run(state.run, %{
          status: "working",
          budget_usd: budget_usd,
          error_message: nil,
          decision_json: nil,
          last_event_seq: state.last_event_seq
        })

      {:ok, thread} = Threads.update_thread_status(state.thread, "working")

      body =
        if follow_up_msg do
          "Resumed run ##{run.id} with follow-up instruction: #{follow_up_msg}"
        else
          "Resumed run ##{run.id} in isolated checkout."
        end

      metadata =
        %{"run_id" => run.id, "phase" => "resume"}
        |> then(fn m -> if follow_up_msg, do: Map.put(m, "message", follow_up_msg), else: m end)

      _ =
        Threads.create_message(thread, %{
          role: "system",
          author: "Harness",
          kind: "progress",
          body: body,
          metadata: metadata
        })

      broadcast_workspace_update(thread)

      state = %{state | run: run, thread: thread}
      state = maybe_schedule_initial_poll(state)
      {:noreply, state}
    else
      {:error, reason} ->
        fail_boot(state, reason)
        {:stop, :normal, %{state | run_ended: true}}
    end
  end

  @impl true
  def handle_call(
        {:send_builder_message, _run_id, _mode, _body, _opts},
        _from,
        %{run_ended: true} = state
      ) do
    {:reply, {:error, :not_running}, state}
  end

  def handle_call({:send_builder_message, run_id, mode, body, opts}, _from, state) do
    if state.run.id != run_id do
      {:reply, {:error, :not_running}, state}
    else
      {:reply, deliver_builder_message(state, mode, body, opts), state}
    end
  end

  def handle_call({:get_queued_follow_ups, run_id}, _from, state) do
    items =
      if is_nil(run_id) or state.run.id == run_id do
        state.queued_follow_ups
      else
        []
      end

    {:reply, items, state}
  end

  def handle_call(
        {:enqueue_follow_up, _run_id, _body, _opts},
        _from,
        %{run_ended: true} = state
      ) do
    {:reply, {:error, :not_running}, state}
  end

  def handle_call({:enqueue_follow_up, run_id, body, opts}, _from, state) do
    cond do
      state.run.id != run_id ->
        {:reply, {:error, :not_running}, state}

      state.mode == :detached and fresh_run_dir_uninitialized?(state) ->
        {:reply, {:error, :run_starting}, state}

      state.mode == :detached and
          (not detached_pid_alive?(state) or not File.dir?(state.run.run_dir)) ->
        {:reply, {:error, :not_running}, state}

      state.mode != :detached and not port_open?(state.port) ->
        {:reply, {:error, :port_closed}, state}

      true ->
        text = body |> String.trim() |> redact_secret(state.key_pattern)

        item = %{
          id: "q-#{System.unique_integer([:positive, :monotonic])}",
          run_id: state.run.id,
          body: text,
          author: Keyword.get(opts, :author) || "You",
          author_profile_id: Keyword.get(opts, :author_profile_id),
          queued_at: DateTime.utc_now()
        }

        state = %{state | queued_follow_ups: state.queued_follow_ups ++ [item]}
        broadcast_queued_follow_ups(state)
        {:reply, {:ok, item}, state}
    end
  end

  def handle_call({:cancel_queued_follow_up, run_id, queue_id}, _from, state) do
    if state.run.id != run_id do
      {:reply, {:error, :not_running}, state}
    else
      case Enum.split_with(state.queued_follow_ups, &(to_string(&1.id) == queue_id)) do
        {[], _} ->
          {:reply, {:error, :not_found}, state}

        {_removed, remaining} ->
          state = %{state | queued_follow_ups: remaining}
          broadcast_queued_follow_ups(state)
          {:reply, :ok, state}
      end
    end
  end

  def handle_call(
        {:promote_queued_follow_up, _run_id, _queue_id, _opts},
        _from,
        %{run_ended: true} = state
      ) do
    {:reply, {:error, :not_running}, state}
  end

  def handle_call({:promote_queued_follow_up, run_id, queue_id, opts}, _from, state) do
    if state.run.id != run_id do
      {:reply, {:error, :not_running}, state}
    else
      case Enum.split_with(state.queued_follow_ups, &(to_string(&1.id) == queue_id)) do
        {[], _} ->
          {:reply, {:error, :not_found}, state}

        {[item | _], remaining} ->
          deliver_opts =
            opts
            |> Keyword.put_new(:author, item.author)
            |> Keyword.put_new(:author_profile_id, Map.get(item, :author_profile_id))

          case deliver_builder_message(state, "steer", item.body, deliver_opts) do
            {:ok, message} ->
              state = %{state | queued_follow_ups: remaining}
              broadcast_queued_follow_ups(state)
              {:reply, {:ok, message}, state}

            {:error, reason} ->
              {:reply, {:error, reason}, state}
          end
      end
    end
  end

  def handle_call({:send_command, _cmd}, _from, %{mode: :detached, run_ended: true} = state) do
    {:reply, {:error, :not_running}, state}
  end

  def handle_call({:send_command, cmd}, _from, %{mode: :detached} = state) do
    {:reply, send_detached_command(state, cmd), state}
  end

  def handle_call({:send_command, cmd}, _from, %{port: port} = state) when is_port(port) do
    if Port.info(port) != nil do
      payload = Jason.encode!(cmd) <> "\n"

      try do
        Port.command(port, payload)
        {:reply, :ok, state}
      catch
        :error, reason -> {:reply, {:error, reason}, state}
      end
    else
      {:reply, {:error, :port_closed}, state}
    end
  end

  def handle_call({:send_command, _cmd}, _from, state) do
    {:reply, {:error, :port_closed}, state}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _, _}, %{lease_ref: ref, run_ended: false} = state)
      when is_reference(ref) do
    # Only the process that owns this lease can receive the abort. A later
    # run registered for the same thread must never be affected.
    if state.mode == :detached do
      write_detached_command(state.run.run_dir, %{"type" => "abort"})
    else
      if is_port(state.port) and Port.info(state.port) != nil do
        Port.command(state.port, Jason.encode!(%{"type" => "abort"}) <> "\n")
      end
    end

    {:noreply, state}
  end

  def handle_info(:poll_events, %{mode: :detached} = state) do
    handle_detached_poll(%{state | poll_timer: nil})
  end

  def handle_info({port, {:data, {:noeol, chunk}}}, %{port: port} = state) do
    buffer = redact_secret(state.line_buffer <> chunk, state.key_pattern)
    {:noreply, %{state | line_buffer: buffer}}
  end

  def handle_info({port, {:data, {:eol, chunk}}}, %{port: port} = state) do
    line = state.line_buffer <> chunk
    state = %{state | line_buffer: ""}
    {:noreply, process_stdout_line(line, state)}
  catch
    :port_event_failed -> {:stop, :normal, handle_unexpected_exit(:event_write_failed, state)}
  end

  def handle_info({port, {:exit_status, status}}, %{port: port} = state) do
    state =
      if state.line_buffer != "" do
        buffered = state.line_buffer
        process_stdout_line(buffered, %{state | line_buffer: ""})
      else
        state
      end

    state = %{state | port: nil, os_pid: nil}

    state =
      if state.run_ended do
        state
      else
        handle_unexpected_exit(status, state)
      end

    {:stop, :normal, state}
  catch
    :port_event_failed -> {:stop, :normal, handle_unexpected_exit(:event_write_failed, state)}
  end

  def handle_info(_msg, state) do
    {:noreply, state}
  end

  @impl true
  def terminate(_reason, %{mode: :detached} = state) do
    if state.poll_timer, do: Process.cancel_timer(state.poll_timer)

    if state.run_ended do
      remove_pid_file(state.run && state.run.run_dir)
      InferenceLease.revoke_run(state.run && state.run.id)
      EgressProxy.stop(state.egress_proxy_pid)
    else
      # Local detached runs keep their DB lease hash so Reconciler can rehydrate across restarts.
      EgressProxy.stop(state.egress_proxy_pid)
    end

    if state.lease_ref && !state.run_ended do
      write_detached_command(state.run.run_dir, %{"type" => "abort"})
    end

    # Local detached runs retain their live PID markers across UI restarts.
    Registry.unregister(@registry, {:run, state.thread.id})
    Threads.broadcast_thread_updated(state.thread)
    :ok
  end

  def terminate(_reason, state) do
    if is_port(state.port) and Port.info(state.port) != nil do
      try do
        Port.command(state.port, Jason.encode!(%{"type" => "abort"}) <> "\n")
      catch
        _, _ -> :ok
      end

      try do
        Port.close(state.port)
      catch
        _, _ -> :ok
      end
    end

    remove_pid_file(state.run && state.run.run_dir)
    InferenceLease.revoke_run(state.run && state.run.id)
    EgressProxy.stop(state.egress_proxy_pid)

    # The result can reach subscribers before the port exits. Let them recheck
    # availability only after the thread's run registration has been released.
    Registry.unregister(@registry, {:run, state.thread.id})
    Threads.broadcast_thread_updated(state.thread)
    :ok
  end

  # --- Checkout & Port spawning ---

  defp prepare_isolated_checkout(repo_path, checkout_dir) do
    with :ok <- create_directory(checkout_dir) do
      case System.cmd("git", ["clone", "--no-hardlinks", repo_path, checkout_dir],
             stderr_to_stdout: true
           ) do
        {_out, 0} ->
          mirror_upstream_origin(repo_path, checkout_dir)
          :ok

        {out, code} ->
          {:error, {:git_clone_failed, code, String.trim(out)}}
      end
    end
  end

  defp mirror_upstream_origin(repo_path, checkout_dir) do
    case System.cmd("git", ["-C", repo_path, "remote", "get-url", "origin"],
           stderr_to_stdout: true
         ) do
      {url, 0} ->
        trimmed = String.trim(url)

        if trimmed != "" do
          _ =
            System.cmd(
              "git",
              ["-C", checkout_dir, "remote", "set-url", "origin", trimmed],
              stderr_to_stdout: true
            )
        end

      _ ->
        :ok
    end
  end

  defp create_directory(dir) do
    with :ok <- File.mkdir_p(Path.dirname(dir)), do: File.mkdir(dir)
  end

  defp spawn_harness(state, opts, initial_message) do
    supported_flags = probe_supported_flags(state.harness_bin, opts)
    reviewer = effective_reviewer(state, supported_flags)

    requested_builder = state.run.builder_reasoning
    requested_reviewer = state.run.reviewer_reasoning

    {actual_builder, actual_reviewer} = effective_reasoning(state.run, supported_flags)

    dropped =
      %{}
      |> put_dropped("builder", requested_builder, actual_builder)
      |> put_dropped("reviewer", requested_reviewer, actual_reviewer)

    state =
      if actual_builder != requested_builder or actual_reviewer != requested_reviewer do
        {:ok, persisted_run} =
          Threads.update_run(state.run, %{
            builder_reasoning: actual_builder,
            reviewer_reasoning: actual_reviewer
          })

        %{state | run: persisted_run, effective_reviewer: reviewer}
      else
        %{state | effective_reviewer: reviewer}
      end

    if map_size(dropped) > 0 do
      _ =
        Threads.create_message(state.thread, %{
          role: "system",
          author: "Harness",
          kind: "progress",
          body: reasoning_warning_body(dropped, supported_flags),
          metadata: %{
            "run_id" => state.run.id,
            "warning" => "unsupported_reasoning",
            "requested_reasoning" => dropped
          }
        })
    end

    args =
      build_harness_args(
        state.spec_path,
        state.run,
        Keyword.put(opts, :supported_flags, supported_flags)
      )

    with {:ok, state, sandbox_args, sandbox_env} <-
           prepare_sandbox(state, supported_flags, opts),
         {:ok, state, env, pattern, search_args} <-
           build_harness_env(state, supported_flags, opts) do
      args = args ++ search_args ++ sandbox_args
      full_env = env ++ sandbox_env

      result =
        if detached_mode?(supported_flags, opts) do
          with {:ok, detached_state} <-
                 spawn_detached_process_with_env(state, args, full_env, pattern, opts, 0) do
            {:ok, %{detached_state | pending_initial_message: initial_message}}
          end
        else
          spawn_harness_port(state, args, full_env, pattern)
        end

      case result do
        {:ok, _} = ok ->
          ok

        {:error, _} = error ->
          cleanup_sandbox_and_lease(state)
          error
      end
    else
      {:error, _} = error ->
        cleanup_sandbox_and_lease(state)
        error
    end
  end

  defp spawn_harness_port(state, args, env, pattern) do
    if state.lease_ref, do: Process.flag(:trap_exit, true)

    port_opts = [
      :binary,
      :exit_status,
      {:line, 65_536},
      :use_stdio,
      :stderr_to_stdout,
      {:args, args},
      {:cd, state.run.checkout_dir}
    ]

    port_opts = if env == [], do: port_opts, else: [{:env, env} | port_opts]

    try do
      port = Port.open({:spawn_executable, state.harness_bin}, port_opts)

      os_pid =
        case Port.info(port, :os_pid) do
          {:os_pid, pid} -> pid
          _ -> nil
        end

      {:ok,
       %{
         state
         | mode: :port,
           port: port,
           os_pid: os_pid,
           key_pattern: pattern
       }}
    rescue
      e ->
        {:error, {:port_open_failed, redact_secret(Exception.message(e), pattern)}}
    end
  end

  defp spawn_resume(state, opts) do
    supported_flags = probe_resume_flags(state.harness_bin, opts)

    with {:ok, state, sandbox_args, sandbox_env} <-
           prepare_sandbox(state, supported_flags, opts),
         {:ok, state, env, pattern, search_args} <-
           build_harness_env(state, supported_flags, opts) do
      message =
        if text = non_blank_or_nil(Keyword.get(opts, :message)) do
          redact_secret(text, pattern)
        end

      args =
        build_resume_args(
          state.run,
          Keyword.merge(opts, supported_flags: supported_flags, message: message)
        ) ++ search_args ++ sandbox_args

      full_env = env ++ sandbox_env

      result =
        if detached_mode?(supported_flags, opts) do
          events_path = events_file_path(state.run.run_dir)
          pre_resume_offset = file_size(events_path)
          pre_resume_seq = max(state.last_event_seq, max_event_seq(events_path))

          with {:ok, detached_state} <-
                 spawn_detached_process_with_env(
                   %{state | last_event_seq: pre_resume_seq},
                   args,
                   full_env,
                   pattern,
                   opts,
                   pre_resume_offset
                 ) do
            {:ok, detached_state, message}
          end
        else
          with {:ok, resumed} <- spawn_harness_port(state, args, full_env, pattern) do
            write_pid_file(state.run.run_dir, resumed.os_pid)
            {:ok, resumed, message}
          end
        end

      case result do
        {:ok, _, _} = ok ->
          ok

        {:error, _} = error ->
          cleanup_sandbox_and_lease(state)
          error
      end
    else
      {:error, _} = error ->
        cleanup_sandbox_and_lease(state)
        error
    end
  end

  defp spawn_detached_process_with_env(state, args, env, pattern, opts, initial_offset) do
    Process.flag(:trap_exit, true)
    stderr_log = stderr_log_path(state.run.run_dir)
    _ = File.mkdir_p(Path.dirname(stderr_log))
    _ = File.write(stderr_log, "")

    # Pass credentials only via the environment, never in arguments or logs.
    cmd_env =
      [
        {"FACTORY_STDERR_LOG", stderr_log},
        {"FACTORY_REDACT_NAMES", Enum.join(state.workspace_secret_names, " ")}
      ] ++
        Enum.map(env, fn
          {k, false} -> {to_string(k), nil}
          {k, v} -> {to_string(k), to_string(v)}
        end)

    # Return the harness PID on fd 3. Only the redactor may write to the
    # sidecar, even while the UI is down. Match the key literally via ENVIRON.
    sh_script = """
    exec 3>&1
    {
      unset FACTORY_REDACT_NAMES
      nohup "$@" 3>&- </dev/null 2>&1 >/dev/null &
      echo "$!" >&3
    } 2>/dev/null | LC_ALL=C nohup awk '
      function redact(line, key,   pos, prefix) {
        if (!length(key)) return line
        while ((pos = index(line, key)) > 0) {
          prefix = prefix substr(line, 1, pos - 1) "[REDACTED]"
          line = substr(line, pos + length(key))
        }
        return prefix line
      }
      BEGIN { count = split(ENVIRON["FACTORY_REDACT_NAMES"], names, " ") }
      {
        line = redact(redact($0, ENVIRON["OPENROUTER_API_KEY"]), ENVIRON["PATHGUIDED_SEARCH_TOKEN"])
        for (i = 1; i <= count; i++) line = redact(line, ENVIRON[names[i]])
        print line
        fflush()
      }
    ' 3>&- >"$FACTORY_STDERR_LOG" 2>/dev/null &
    """

    try do
      case System.cmd(
             "/bin/sh",
             ["-c", sh_script, "--", state.harness_bin | args],
             cd: state.run.checkout_dir,
             env: cmd_env,
             stderr_to_stdout: true
           ) do
        {output, 0} ->
          case parse_spawned_pid(output) do
            {:ok, os_pid} ->
              write_sidecar_pid_file(state.run.run_dir, os_pid)
              bin_name = Path.basename(state.harness_bin)

              pid_alive_fun =
                case Keyword.get(opts, :pid_alive_fun) do
                  fun when is_function(fun, 1) -> fun
                  _ -> fn pid -> process_alive_for_bin?(pid, bin_name) end
                end

              {:ok,
               %{
                 state
                 | mode: :detached,
                   port: nil,
                   os_pid: os_pid,
                   key_pattern: pattern,
                   stderr_log_path: stderr_log,
                   pid_alive_fun: pid_alive_fun,
                   events_offset: initial_offset,
                   detached_started_at: System.monotonic_time(:millisecond)
               }}

            :error ->
              {:error,
               {:port_open_failed,
                "Detached launcher did not return a valid PID: #{redact_stderr_line(String.trim(output), pattern)}"}}
          end

        {output, code} ->
          {:error,
           {:port_open_failed,
            "Detached launcher exited with status #{code}: #{redact_stderr_line(String.trim(output), pattern)}"}}
      end
    rescue
      e ->
        {:error, {:port_open_failed, redact_secret(Exception.message(e), pattern)}}
    end
  end

  defp parse_spawned_pid(output) when is_binary(output) do
    output
    |> String.split(~r/\r?\n/, trim: true)
    |> List.last()
    |> case do
      nil ->
        :error

      line ->
        case Integer.parse(String.trim(line)) do
          {pid, ""} when pid > 0 -> {:ok, pid}
          _ -> :error
        end
    end
  end

  defp detached_mode?(supported_flags, opts) do
    case Keyword.get(opts, :detached, :auto) do
      false -> false
      true -> true
      _auto -> supports_explicit_flag?(supported_flags, "--detached")
    end
  end

  defp supports_explicit_flag?(%MapSet{} = set, flag), do: MapSet.member?(set, flag)
  defp supports_explicit_flag?(_, _flag), do: false

  defp maybe_schedule_initial_poll(%{mode: :detached, run_ended: false} = state) do
    delay = min(state.poll_interval_ms, 50)
    timer = Process.send_after(self(), :poll_events, delay)
    %{state | poll_timer: timer}
  end

  defp maybe_schedule_initial_poll(state), do: state

  defp schedule_next_poll(%{mode: :detached, run_ended: false} = state) do
    timer = Process.send_after(self(), :poll_events, state.poll_interval_ms)
    %{state | poll_timer: timer}
  end

  defp schedule_next_poll(state), do: state

  defp handle_detached_poll(state) do
    state = drain_events_file(state)

    cond do
      state.run_ended ->
        remove_pid_file(state.run.run_dir)
        {:stop, :normal, %{state | poll_timer: nil}}

      not in_startup_grace?(state) and not detached_pid_alive?(state) ->
        state = state |> drain_events_file() |> flush_trailing_line_buffer()

        if state.run_ended do
          remove_pid_file(state.run.run_dir)
          {:stop, :normal, %{state | poll_timer: nil}}
        else
          if state.pending_initial_message do
            record_delivery(state.pending_initial_message, "failed")
          end

          stderr_lines = read_redacted_stderr_log(state.stderr_log_path, state.key_pattern)
          remove_pid_file(state.run.run_dir)

          state =
            handle_unexpected_exit(
              1,
              %{state | stderr_lines: stderr_lines, pending_initial_message: nil}
            )

          {:stop, :normal, %{state | poll_timer: nil}}
        end

      true ->
        {:noreply, schedule_next_poll(state)}
    end
  catch
    {:retry_event, retry} ->
      retry = %{retry | event_failures: retry.event_failures + 1}

      cond do
        retry.event_failures < 3 ->
          Logger.warning("Could not save a run event. Retrying before reading later events.")
          {:noreply, schedule_next_poll(retry)}

        in_startup_grace?(retry) or detached_pid_alive?(retry) ->
          # Keep ownership of a live process and its PID marker. Back off until
          # storage recovers or the harness exits, without skipping the event.
          timer = Process.send_after(self(), :poll_events, max(5_000, retry.poll_interval_ms))
          {:noreply, %{retry | poll_timer: timer}}

        true ->
          {:stop, :normal, handle_unexpected_exit(:event_write_failed, retry)}
      end
  end

  defp drain_events_file(state) do
    events_path = events_file_path(state.run.run_dir)

    case File.stat(events_path) do
      {:ok, %File.Stat{size: size}} ->
        state = flush_pending_initial_message(state)

        if size > state.events_offset do
          case read_new_bytes(events_path, state.events_offset, size - state.events_offset) do
            {:ok, chunk} when byte_size(chunk) > 0 ->
              next_offset = state.events_offset + byte_size(chunk)
              combined = state.line_buffer <> chunk
              parts = String.split(combined, "\n")
              {complete_lines, [trailing]} = Enum.split(parts, -1)
              safe_trailing = redact_secret(trailing, state.key_pattern)
              # Commit the read position one line at a time. On a failed write,
              # the next poll must start at that line, including any buffered prefix.
              state =
                Enum.reduce(complete_lines, state, fn line, acc ->
                  offset = acc.events_offset + byte_size(line) + 1 - byte_size(acc.line_buffer)
                  next = process_events_line(line, acc)
                  %{next | line_buffer: "", events_offset: offset}
                end)

              %{state | events_offset: next_offset, line_buffer: safe_trailing}

            _ ->
              state
          end
        else
          state
        end

      _ ->
        state
    end
  end

  defp flush_trailing_line_buffer(%{line_buffer: ""} = state), do: state

  defp flush_trailing_line_buffer(%{line_buffer: buffered} = state) do
    next = process_events_line(buffered, state)
    %{next | line_buffer: ""}
  end

  defp read_new_bytes(path, offset, length) when length > 0 do
    case :file.open(path, [:read, :raw, :binary]) do
      {:ok, fd} ->
        try do
          case :file.pread(fd, offset, length) do
            {:ok, data} -> {:ok, data}
            :eof -> {:ok, <<>>}
            {:error, reason} -> {:error, reason}
          end
        after
          :file.close(fd)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp read_new_bytes(_, _, _), do: {:ok, <<>>}

  defp pending_instruction(run) do
    Enum.find(Threads.list_messages(run.thread_id), fn message ->
      message.role == "user" and message.metadata["run_id"] == run.id and
        message.metadata["target"] == "builder" and
        message.metadata["delivery_state"] == "pending"
    end)
  end

  defp flush_pending_initial_message(%{pending_initial_message: nil} = state), do: state

  defp flush_pending_initial_message(%{pending_initial_message: message} = state) do
    # A shutdown can land between the append and the delivery receipt.
    command = %{"type" => "steer", "message" => message.body}
    path = control_file_path(state.run.run_dir)

    already_sent? =
      File.regular?(path) and
        Enum.any?(File.stream!(path), &(Jason.decode(&1) == {:ok, command}))

    status = if already_sent?, do: :ok, else: write_detached_command(state.run.run_dir, command)

    record_delivery(message, if(status == :ok, do: "delivered", else: "failed"))
    %{state | pending_initial_message: nil}
  end

  defp in_startup_grace?(%{detached_started_at: nil}), do: false

  defp in_startup_grace?(state) do
    if File.regular?(events_file_path(state.run.run_dir)) do
      false
    else
      elapsed = System.monotonic_time(:millisecond) - state.detached_started_at
      elapsed < state.startup_grace_ms
    end
  end

  defp detached_pid_alive?(%{os_pid: pid, pid_alive_fun: fun})
       when is_integer(pid) and pid > 0 and is_function(fun, 1) do
    fun.(pid) == true
  rescue
    _ -> false
  end

  defp detached_pid_alive?(%{os_pid: pid}) when is_integer(pid) and pid > 0 do
    default_pid_alive?(pid)
  end

  defp detached_pid_alive?(_), do: false

  defp fresh_run_dir_uninitialized?(state) do
    state.events_offset == 0 and
      not File.regular?(events_file_path(state.run.run_dir))
  end

  defp send_detached_command(state, cmd) do
    cond do
      fresh_run_dir_uninitialized?(state) ->
        {:error, :run_starting}

      not detached_pid_alive?(state) ->
        {:error, :not_running}

      not File.dir?(state.run.run_dir) ->
        {:error, :not_running}

      true ->
        write_detached_command(state.run.run_dir, cmd)
    end
  end

  defp write_detached_command(run_dir, cmd) do
    payload = [Jason.encode!(cmd), "\n"]

    case File.write(control_file_path(run_dir), payload, [:append, :binary]) do
      :ok -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp read_redacted_stderr_log(nil, _key_pattern), do: []

  defp read_redacted_stderr_log(path, key_pattern) when is_binary(path) do
    case File.read(path) do
      {:ok, content} ->
        content
        |> String.split(~r/\r?\n/)
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == ""))
        |> Enum.map(&redact_stderr_line(&1, key_pattern))
        |> Enum.take(-@max_stderr_lines)
        |> Enum.reverse()

      _ ->
        []
    end
  end

  defp file_size(path) do
    case File.stat(path) do
      {:ok, %File.Stat{size: size}} -> size
      _ -> 0
    end
  end

  defp max_event_seq(events_path) do
    if File.regular?(events_path) do
      try do
        events_path
        |> File.stream!()
        |> Enum.reduce(0, fn line, acc ->
          case Jason.decode(String.trim(line)) do
            {:ok, %{"seq" => seq}} when is_integer(seq) and seq > acc -> seq
            _ -> acc
          end
        end)
      rescue
        _ -> 0
      end
    else
      0
    end
  end

  @doc false
  @spec probe_resume_flags(String.t(), keyword()) :: :all | MapSet.t(String.t())
  def probe_resume_flags(harness_bin, opts \\ []) when is_binary(harness_bin) do
    cond do
      Keyword.has_key?(opts, :supported_flags) ->
        normalize_resume_flags(Keyword.get(opts, :supported_flags))

      is_function(Keyword.get(opts, :probe_flags_fun), 1) ->
        opts[:probe_flags_fun].(harness_bin) |> normalize_resume_flags()

      true ->
        task =
          Task.async(fn ->
            try do
              System.cmd(harness_bin, ["resume", "--help"],
                stderr_to_stdout: true,
                env: SearchAgent.clear_env()
              )
            rescue
              _ -> {"", 1}
            end
          end)

        case Task.yield(task, @probe_timeout_ms) || Task.shutdown(task, :brutal_kill) do
          {:ok, {help_output, 0}} when is_binary(help_output) ->
            parse_resume_help_flags(help_output)

          _ ->
            MapSet.new()
        end
    end
  end

  defp normalize_resume_flags(:all), do: :all
  defp normalize_resume_flags(%MapSet{} = set), do: set
  defp normalize_resume_flags(list) when is_list(list), do: MapSet.new(list)

  defp normalize_resume_flags(help_text) when is_binary(help_text),
    do: parse_resume_help_flags(help_text)

  defp normalize_resume_flags(_), do: MapSet.new()

  defp parse_resume_help_flags(help_output) when is_binary(help_output) do
    if String.contains?(help_output, "--budget") do
      ~r/--[a-z][a-z0-9-]*/
      |> Regex.scan(help_output)
      |> List.flatten()
      |> MapSet.new()
    else
      MapSet.new()
    end
  end

  @doc false
  @spec build_resume_args(Run.t(), keyword()) :: [String.t()]
  def build_resume_args(%Run{} = run, opts \\ []) do
    supported_flags = normalize_resume_flags(Keyword.get(opts, :supported_flags, MapSet.new()))
    budget = Keyword.get(opts, :budget_usd) || run.budget_usd || 5.0
    message = non_blank_or_nil(Keyword.get(opts, :message))
    turns = Keyword.get(opts, :turns)

    base = ["resume", run.run_dir, "--budget", format_budget(budget)]

    message_args =
      if is_binary(message) do
        ["--message", message]
      else
        []
      end

    turns_args =
      if is_integer(turns) and turns > 0 and supports_flag?(supported_flags, "--turns") do
        ["--turns", Integer.to_string(turns)]
      else
        []
      end

    detached_args = if detached_mode?(supported_flags, opts), do: ["--detached"], else: []

    extra = Keyword.get(opts, :extra_args, [])
    base ++ message_args ++ turns_args ++ detached_args ++ extra
  end

  @doc false
  @spec probe_supported_flags(String.t(), keyword()) :: :all | MapSet.t(String.t())
  def probe_supported_flags(harness_bin, opts \\ []) when is_binary(harness_bin) do
    cond do
      Keyword.has_key?(opts, :supported_flags) ->
        normalize_supported_flags(Keyword.get(opts, :supported_flags))

      is_function(Keyword.get(opts, :probe_flags_fun), 1) ->
        opts[:probe_flags_fun].(harness_bin) |> normalize_supported_flags()

      true ->
        task =
          Task.async(fn ->
            try do
              System.cmd(harness_bin, ["run", "--help"],
                stderr_to_stdout: true,
                env: SearchAgent.clear_env()
              )
            rescue
              _ -> {"", 1}
            end
          end)

        case Task.yield(task, @probe_timeout_ms) || Task.shutdown(task, :brutal_kill) do
          {:ok, {help_output, 0}} when is_binary(help_output) ->
            parse_help_flags(help_output)

          _ ->
            @unverified_flags
        end
    end
  end

  defp normalize_supported_flags(:all), do: :all
  defp normalize_supported_flags(%MapSet{} = set), do: set
  defp normalize_supported_flags(list) when is_list(list), do: MapSet.new(list)

  defp normalize_supported_flags(help_text) when is_binary(help_text),
    do: parse_help_flags(help_text)

  defp normalize_supported_flags(_), do: @unverified_flags

  defp parse_help_flags(help_output) when is_binary(help_output) do
    if String.contains?(help_output, "--model") do
      ~r/--[a-z][a-z0-9-]*/
      |> Regex.scan(help_output)
      |> List.flatten()
      |> MapSet.new()
    else
      @unverified_flags
    end
  end

  defp supports_flag?(:all, _flag), do: true
  defp supports_flag?(%MapSet{} = set, flag), do: MapSet.member?(set, flag)

  defp effective_reviewer(state, supported_flags) do
    if non_blank?(state.run.reviewer_model) and
         state.run.reviewer_model != state.run.builder_model and
         not supports_flag?(supported_flags, "--review-model") do
      _ =
        Threads.create_message(state.thread, %{
          role: "system",
          author: "Harness",
          kind: "progress",
          body:
            "Could not confirm support for --review-model. Using the builder model #{state.run.builder_model} for review. Check factory-harness run --help or update factory-harness to use a separate reviewer.",
          metadata: %{
            "run_id" => state.run.id,
            "warning" => "unsupported_review_model",
            "requested_reviewer" => state.run.reviewer_model
          }
        })

      state.run.builder_model
    else
      state.run.reviewer_model
    end
  end

  # With only --reasoning, the harness applies one level to every model.
  # A default (nil) on either role is also a choice we must preserve.
  defp shared_reasoning?(flags) do
    supports_flag?(flags, "--reasoning") and not supports_flag?(flags, "--review-reasoning")
  end

  defp effective_reasoning(run, flags) do
    if shared_reasoning?(flags) do
      level = if run.builder_reasoning == run.reviewer_reasoning, do: run.builder_reasoning
      {level, level}
    else
      builder = if supports_flag?(flags, "--reasoning"), do: run.builder_reasoning

      reviewer =
        if non_blank?(run.reviewer_model) and supports_flag?(flags, "--review-model") and
             supports_flag?(flags, "--review-reasoning"),
           do: run.reviewer_reasoning

      {builder, reviewer}
    end
  end

  @doc false
  @spec build_harness_args(String.t(), Run.t(), keyword()) :: [String.t()]
  def build_harness_args(spec_path, %Run{} = run, opts \\ []) do
    supported_flags = normalize_supported_flags(Keyword.get(opts, :supported_flags, :all))
    provider_pin = resolve_provider_pin(run.builder_model, opts, :provider)

    {builder_level, reviewer_level} = effective_reasoning(run, supported_flags)

    builder_reasoning_args =
      if non_blank?(builder_level) do
        ["--reasoning", builder_level]
      else
        []
      end

    base =
      ["run", spec_path, "--model", Models.harness_id(run.builder_model)] ++
        if(is_binary(provider_pin) and supports_flag?(supported_flags, "--provider"),
          do: ["--provider", provider_pin],
          else: []
        ) ++
        builder_reasoning_args

    reviewer_args =
      if non_blank?(run.reviewer_model) and supports_flag?(supported_flags, "--review-model") do
        review_provider_pin = resolve_provider_pin(run.reviewer_model, opts, :review_provider)

        review_reasoning_args =
          if non_blank?(reviewer_level) and supports_flag?(supported_flags, "--review-reasoning") do
            ["--review-reasoning", reviewer_level]
          else
            []
          end

        ["--review-model", Models.harness_id(run.reviewer_model)] ++
          if(
            is_binary(review_provider_pin) and
              supports_flag?(supported_flags, "--review-provider"),
            do: ["--review-provider", review_provider_pin],
            else: []
          ) ++ review_reasoning_args
      else
        []
      end

    tail = [
      "--budget",
      format_budget(run.budget_usd),
      "--run-dir",
      run.run_dir
    ]

    detached_args = if detached_mode?(supported_flags, opts), do: ["--detached"], else: []

    extra = Keyword.get(opts, :extra_args, [])
    base ++ reviewer_args ++ tail ++ detached_args ++ extra
  end

  defp put_dropped(acc, _role, requested, _actual)
       when not is_binary(requested) or requested == "" do
    acc
  end

  defp put_dropped(acc, role, requested, actual) do
    if actual == requested, do: acc, else: Map.put(acc, role, requested)
  end

  defp reasoning_warning_body(dropped, flags) do
    roles =
      dropped
      |> Map.keys()
      |> Enum.map(fn
        "builder" -> "Builder"
        "reviewer" -> "Reviewer"
        other -> other
      end)

    if shared_reasoning?(flags) do
      "This harness uses one reasoning level for Builder and Reviewer. Their choices differ, so this run uses the harness defaults."
    else
      "Requested reasoning level could not be sent for #{Enum.join(roles, " and ")}. The run continues without it."
    end
  end

  defp resolve_provider_pin(model, opts, key) do
    if Keyword.has_key?(opts, key) do
      non_blank_or_nil(Keyword.get(opts, key))
    else
      non_blank_or_nil(Models.provider_pin(model))
    end
  end

  defp build_harness_env(state, flags, opts) do
    custom_env = Keyword.get(opts, :env, [])

    with {:ok, secret, _source} <- resolve_api_key(opts) do
      {state, openrouter_env, lease_secrets} =
        if inference_proxy_enabled?(opts) and is_binary(secret) and secret != "" do
          cred_opts = Keyword.take(opts, @credential_opt_keys)

          allowed_models =
            [
              Models.harness_id(state.run.builder_model),
              if(non_blank?(state.effective_reviewer || state.run.reviewer_model),
                do: Models.harness_id(state.effective_reviewer || state.run.reviewer_model)
              )
            ]
            |> Enum.reject(&is_nil/1)
            |> Enum.uniq()

          {:ok, lease} =
            InferenceLease.issue(
              run_id: state.run.id,
              workspace_id: state.thread.workspace_id,
              provider: :openrouter,
              allowed_models: allowed_models,
              cred_opts: cred_opts,
              upstream_url: Keyword.get(opts, :inference_upstream_url)
            )

          updated_run =
            case Threads.update_run(state.run, %{
                   inference_lease_hash: lease.token_hash,
                   inference_lease_expires_at: lease.expires_at
                 }) do
              {:ok, r} -> r
              _ -> state.run
            end

          proxy_url = Keyword.get(opts, :inference_proxy_url) || default_inference_proxy_url()

          next_state = %{
            state
            | run: updated_run,
              inference_lease_hash: lease.token_hash,
              inference_lease_expires_at: lease.expires_at
          }

          proxy_env = [
            {~c"OPENROUTER_API_KEY", String.to_charlist(lease.token)},
            {~c"FACTORY_OPENROUTER_URL", String.to_charlist(proxy_url)}
          ]

          {next_state, proxy_env, [lease.token]}
        else
          # Fallback for unit tests when Endpoint is not serving: pass resolved key via Port :env only.
          direct_env =
            if is_binary(secret) and secret != "" do
              [{~c"OPENROUTER_API_KEY", String.to_charlist(secret)}]
            else
              []
            end

          {state, direct_env, []}
        end

      proxy_managed? = lease_secrets != []

      formatted_custom =
        custom_env
        |> Enum.reject(fn {k, _v} ->
          key = to_string(k)

          SearchAgent.search_variable?(key) or
            (key == "OPENROUTER_API_KEY" and is_binary(secret) and secret != "") or
            (key == "FACTORY_OPENROUTER_URL" and proxy_managed?)
        end)
        |> Enum.map(fn {k, v} ->
          {String.to_charlist(to_string(k)), String.to_charlist(to_string(v))}
        end)

      # A resumed run keeps the original repository even if the thread changed.
      source = %{workspace_id: state.thread.workspace_id, repo_path: state.run.repo_path}
      search = SearchAgent.builder(source, supports_explicit_flag?(flags, "--local-search"))

      ws_cred_opts = Keyword.take(opts, [:credentials_dir, :home, :get_env, :vault_key_path])
      ws_run_secrets = WorkspaceSecrets.resolve_for_run(state.thread.workspace_id, ws_cred_opts)

      state = %{state | workspace_secret_names: Enum.map(ws_run_secrets, &elem(&1, 0))}

      ws_secret_env =
        Enum.map(ws_run_secrets, fn {name, %Secret{} = ws_secret} ->
          {String.to_charlist(name), String.to_charlist(Secret.expose(ws_secret))}
        end)

      ws_secret_values =
        Enum.map(ws_run_secrets, fn {_name, ws_secret} -> Secret.expose(ws_secret) end)

      ws_allow_env_args =
        if supports_explicit_flag?(flags, "--allow-env") and ws_run_secrets != [] do
          Enum.flat_map(ws_run_secrets, fn {name, _secret} -> ["--allow-env", name] end)
        else
          []
        end

      secrets =
        Enum.filter([secret | lease_secrets ++ ws_secret_values ++ search.secrets], &non_blank?/1)

      pattern = if secrets != [], do: :binary.compile_pattern(secrets)

      {:ok, state, openrouter_env ++ formatted_custom ++ ws_secret_env ++ search.env, pattern,
       search.args ++ ws_allow_env_args}
    end
  end

  defp inference_proxy_enabled?(opts) do
    case Keyword.get(opts, :inference_proxy) do
      val when is_boolean(val) ->
        val

      _ ->
        case Application.get_env(:factory_harness_ui, :inference_proxy_enabled) do
          val when is_boolean(val) ->
            val

          _ ->
            Phoenix.Endpoint.server?(:factory_harness_ui, FactoryHarnessUiWeb.Endpoint)
        end
    end
  end

  defp default_inference_proxy_url do
    port =
      case FactoryHarnessUiWeb.Endpoint.config(:http) do
        http when is_list(http) -> Keyword.get(http, :port, 4000)
        _ -> 4000
      end

    "http://127.0.0.1:#{port}/internal/inference/v1"
  end

  defp prepare_sandbox(state, supported_flags, opts) do
    policy = resolve_sandbox_policy(state, opts)
    harness_seatbelt? = supports_explicit_flag?(supported_flags, "--sandbox-profile")
    harness_bwrap? = supports_explicit_flag?(supported_flags, "--sandbox-bwrap")

    sandbox_opts =
      Keyword.take(opts, [:os_type, :file_exists?])
      |> Keyword.put(:harness_supports_seatbelt?, harness_seatbelt?)
      |> Keyword.put(:harness_supports_bwrap?, harness_bwrap?)

    case SandboxPolicy.resolve_backend(policy, sandbox_opts) do
      {:error, :seatbelt_unavailable} ->
        {:error, :seatbelt_unavailable}

      {:error, :bwrap_unavailable} ->
        {:error, :bwrap_unavailable}

      {:ok, :disabled} ->
        {:ok, %{state | sandbox_mode: "disabled"}, [], []}

      {:ok, :seatbelt} ->
        setup_os_sandbox(state, policy, :seatbelt, opts)

      {:ok, :bwrap} ->
        setup_os_sandbox(state, policy, :bwrap, opts)
    end
  end

  defp setup_os_sandbox(state, policy, backend, opts) when backend in [:seatbelt, :bwrap] do
    run_dir = state.run.run_dir
    # Keep run_dir strictly empty before `factory-harness run` starts (the harness
    # refuses a non-empty --run-dir). Store sandbox profile & TMPDIR in a sibling sidecar dir.
    sandbox_dir = run_dir <> ".sandbox"
    tmp_dir = Path.join(sandbox_dir, "tmp")
    state_dir = SpecFiles.state_dir()
    cache_dir = Path.join([state_dir, "caches", "workspace-#{state.thread.workspace_id}"])

    Enum.each(
      [
        sandbox_dir,
        tmp_dir,
        cache_dir,
        Path.join(cache_dir, "mix"),
        Path.join(cache_dir, "hex"),
        Path.join(cache_dir, "cargo"),
        Path.join(cache_dir, "npm")
      ],
      &File.mkdir_p!/1
    )

    _ = File.chmod(sandbox_dir, 0o700)

    with {:ok, proxy_pid, egress_port} <- maybe_start_egress_proxy(policy, state.run.id, opts) do
      get_env = Keyword.get(opts, :get_env, &System.get_env/1)
      home = Keyword.get(opts, :home) || non_blank_or_nil(get_env.("HOME")) || System.user_home!()

      creds_dir =
        RuntimeConfig.default_credentials_dir(
          Keyword.take(opts, [:credentials_dir, :home, :get_env])
        )

      git_common_dir = detect_git_common_dir(state.run.checkout_dir)

      ctx = %{
        home: home,
        checkout_dir: state.run.checkout_dir,
        run_dir: run_dir,
        tmp_dir: tmp_dir,
        cache_dir: cache_dir,
        state_dir: state_dir,
        credentials_dir: creds_dir,
        egress_port: egress_port,
        git_common_dir: git_common_dir
      }

      {mode_str, sandbox_args} =
        case backend do
          :seatbelt ->
            sb_path = Path.join(sandbox_dir, "sandbox.sb")

            RuntimeConfig.atomic_write_private!(
              sb_path,
              SandboxPolicy.compile_seatbelt(policy, ctx)
            )

            {"seatbelt", ["--sandbox-profile", sb_path]}

          :bwrap ->
            bwrap_path = Path.join(sandbox_dir, "sandbox-bwrap.json")

            RuntimeConfig.atomic_write_private!(
              bwrap_path,
              Jason.encode!(SandboxPolicy.compile_bwrap(policy, ctx), pretty: true) <> "\n"
            )

            {"bwrap", ["--sandbox-bwrap", bwrap_path]}
        end

      updated_run =
        case Threads.update_run(state.run, %{
               sandbox_mode: mode_str,
               egress_proxy_port: egress_port
             }) do
          {:ok, r} -> r
          _ -> state.run
        end

      canonical_tmp = SandboxPolicy.canonicalize(tmp_dir)
      canonical_cache = SandboxPolicy.canonicalize(cache_dir)

      base_env = [
        {~c"TMPDIR", String.to_charlist(canonical_tmp)},
        {~c"MIX_HOME", String.to_charlist(Path.join(canonical_cache, "mix"))},
        {~c"HEX_HOME", String.to_charlist(Path.join(canonical_cache, "hex"))},
        {~c"CARGO_HOME", String.to_charlist(Path.join(canonical_cache, "cargo"))},
        {~c"npm_config_cache", String.to_charlist(Path.join(canonical_cache, "npm"))}
      ]

      proxy_env =
        if is_integer(egress_port) and egress_port > 0 do
          proxy_addr = String.to_charlist("http://127.0.0.1:#{egress_port}")
          no_proxy = ~c"localhost,127.0.0.1"

          [
            {~c"HTTP_PROXY", proxy_addr},
            {~c"HTTPS_PROXY", proxy_addr},
            {~c"http_proxy", proxy_addr},
            {~c"https_proxy", proxy_addr},
            {~c"NO_PROXY", no_proxy},
            {~c"no_proxy", no_proxy}
          ]
        else
          []
        end

      next_state = %{
        state
        | run: updated_run,
          sandbox_mode: mode_str,
          egress_proxy_pid: proxy_pid,
          egress_proxy_port: egress_port
      }

      {:ok, next_state, sandbox_args, base_env ++ proxy_env}
    end
  end

  defp maybe_start_egress_proxy(
         %SandboxPolicy{egress_mode: "proxy_allowlist"} = policy,
         run_id,
         opts
       ) do
    proxy_opts =
      Keyword.take(opts, [:allowed_ports, :dns_resolver, :allow_private_ips_for_test])
      |> Keyword.put(:run_id, run_id)

    case EgressProxy.start_for_run(policy, proxy_opts) do
      {:ok, pid, port} -> {:ok, pid, port}
      {:error, reason} -> {:error, {:egress_proxy_failed, reason}}
    end
  end

  defp maybe_start_egress_proxy(_policy, _run_id, _opts), do: {:ok, nil, nil}

  defp maybe_rebind_egress_proxy(_thread, _run, nil), do: {nil, nil}

  defp maybe_rebind_egress_proxy(thread, run, port) when is_integer(port) and port > 0 do
    policy = Workspaces.sandbox_policy(Workspaces.get_workspace(thread.workspace_id))

    if policy.egress_mode == "proxy_allowlist" do
      case EgressProxy.start_for_run(policy, run_id: run.id, port: port) do
        {:ok, pid, bound_port} -> {pid, bound_port}
        {:error, _} -> {nil, port}
      end
    else
      {nil, nil}
    end
  end

  defp maybe_rebind_egress_proxy(_, _, _), do: {nil, nil}

  defp resolve_sandbox_policy(state, opts) do
    case Keyword.get(opts, :sandbox_policy) do
      %SandboxPolicy{} = p -> p
      map when is_map(map) -> SandboxPolicy.from_map(map, opts)
      _ -> Workspaces.sandbox_policy(Workspaces.get_workspace(state.thread.workspace_id), opts)
    end
  end

  defp detect_git_common_dir(checkout_dir) when is_binary(checkout_dir) do
    dot_git = Path.join(checkout_dir, ".git")

    if File.regular?(dot_git) do
      case File.read(dot_git) do
        {:ok, content} ->
          case Regex.run(~r/gitdir:\s*(.+)/, content) do
            [_, raw] -> Path.expand(String.trim(raw), checkout_dir)
            _ -> nil
          end

        _ ->
          nil
      end
    else
      nil
    end
  end

  defp detect_git_common_dir(_), do: nil

  defp cleanup_sandbox_and_lease(state) do
    if state.run && state.run.id do
      InferenceLease.revoke_run(state.run.id)
    end

    EgressProxy.stop(state.egress_proxy_pid)
    :ok
  end

  defp ensure_api_key_available(opts) do
    case resolve_api_key(opts) do
      {:ok, _secret, source} -> {:ok, source}
      {:error, reason} -> {:error, reason}
    end
  end

  defp resolve_api_key(opts) do
    cred_opts = Keyword.take(opts, @credential_opt_keys)
    require_key? = Keyword.get(opts, :require_api_key, true)

    case Credentials.get_key(:openrouter, cred_opts) do
      {:ok, secret, source} ->
        {:ok, secret, source}

      :error ->
        case find_custom_env_key(Keyword.get(opts, :env, []), "OPENROUTER_API_KEY") do
          key when is_binary(key) ->
            {:ok, key, :custom_env}

          nil ->
            if require_key? do
              {:error, {:missing_api_key, missing_api_key_message(cred_opts)}}
            else
              {:ok, nil, nil}
            end
        end
    end
  end

  defp find_custom_env_key(env_list, target_key) when is_list(env_list) do
    Enum.find_value(env_list, fn
      {k, v} ->
        if to_string(k) == target_key do
          non_blank_or_nil(to_string(v))
        else
          nil
        end

      _ ->
        nil
    end)
  end

  defp find_custom_env_key(_, _), do: nil

  defp missing_api_key_message(cred_opts) do
    store_desc = Credentials.storage_description(cred_opts)

    "No OpenRouter API key found in #{store_desc}, Pi settings (~/.pi/agent/auth.json or models.json), or OPENROUTER_API_KEY. Open Accounts & Credentials to connect OpenRouter."
  end

  # --- JSONL event handling ---

  defp process_stdout_line(line, state) do
    trimmed = String.trim(line)

    if trimmed == "" do
      state
    else
      case Jason.decode(trimmed) do
        {:ok, %{"type" => type} = event} when is_binary(type) ->
          process_decoded_event(type, event, state)

        {:ok, _other} ->
          state

        {:error, _} ->
          sanitized = redact_stderr_line(trimmed, state.key_pattern)
          Logger.debug("RunServer captured non-JSON output: #{String.slice(sanitized, 0, 200)}")
          stderr_lines = [sanitized | state.stderr_lines] |> Enum.take(@max_stderr_lines)
          %{state | stderr_lines: stderr_lines}
      end
    end
  end

  defp process_events_line(line, state) do
    trimmed = String.trim(line)

    if trimmed == "" do
      state
    else
      case Jason.decode(trimmed) do
        {:ok, %{"type" => type} = event} when is_binary(type) ->
          process_decoded_event(type, event, state)

        _ ->
          state
      end
    end
  end

  defp process_decoded_event(type, event, state) do
    # A harness command cannot roll back with a failed event checkpoint.
    # Keep the handoff outside both the transaction and the replay handler.
    case persist_decoded_event(type, event, state) do
      {:skipped, updated} ->
        updated

      {:committed, updated, redacted} ->
        if updated.queued_follow_ups != [] and turn_boundary?(type, redacted),
          do: flush_next_queued_follow_up(updated),
          else: updated
    end
  end

  defp persist_decoded_event(type, event, state) do
    # JSON escaping can hide literal values until after decoding.
    event = redact_decoded_event(event, state.key_pattern)
    seq = event["seq"]

    if is_integer(seq) and seq <= state.last_event_seq do
      {:skipped, absorb_skipped_event_context(type, event, state)}
    else
      # Diff collection runs Git and must stay outside the SQLite writer lock.
      apply_event = prepare_event(type, event, state)

      result =
        Threads.defer_broadcasts(fn ->
          Repo.transact(
            fn ->
              next = maybe_store_total_cost(event, state) |> apply_event.()
              {:ok, persist_last_event_seq(seq, next)}
            end,
            mode: :immediate
          )
        end)

      {:ok, updated} = result
      if state.mode == :port && state.lease_ref, do: RunMirror.record_port_event(state.run, event)
      if updated.run_ended, do: remove_pid_file(updated.run.run_dir)
      {:committed, %{updated | event_failures: 0}, event}
    end
  rescue
    _error ->
      # Only detached runs have a durable source from which to replay a failed write.
      if state.mode == :detached,
        do: throw({:retry_event, state}),
        else: throw(:port_event_failed)
  end

  # Called inside the reconciler's transaction. Only the terminal result
  # determines thread status during recovery, subject to its ownership checks.
  @doc false
  def replay_before_completion(run, events) do
    initial = %__MODULE__{
      mode: :recovery,
      run: run,
      thread: run.thread || Threads.get_thread!(run.thread_id),
      effective_reviewer: run.reviewer_model,
      last_event_seq: run.last_event_seq
    }

    final =
      Enum.reduce(events, initial, fn event, state ->
        case event["seq"] do
          seq when is_integer(seq) and seq > state.last_event_seq ->
            state = maybe_store_total_cost(event, state)
            next = handle_event(event["type"], event, state)
            %{next | last_event_seq: seq}

          _ ->
            state
        end
      end)

    final.run
  end

  defp prepare_event("run_end", %{"result" => %{} = result} = event, state) do
    result = Map.put_new(result, "start_commit", state.start_commit)
    stats = compute_diff_stats(%{state.run | result_json: result})
    fn current -> finish_run(event, current, stats) end
  end

  defp prepare_event(type, event, _state), do: &handle_event(type, event, &1)

  defp absorb_skipped_event_context("run_start", event, state) do
    %{
      state
      | harness_run_id: event["run_id"] || state.harness_run_id,
        start_commit: non_blank_or_nil(event["start_commit"]) || state.start_commit,
        review_verdict: nil
    }
  end

  defp absorb_skipped_event_context("resume", event, state) do
    %{
      state
      | harness_run_id: event["run_id"] || state.harness_run_id,
        review_verdict: nil
    }
  end

  defp absorb_skipped_event_context("review_start", event, state) do
    %{
      state
      | effective_reviewer: event["model"] || state.effective_reviewer,
        review_verdict: nil
    }
  end

  defp absorb_skipped_event_context("review_end", event, state) do
    %{state | review_verdict: event["verdict"] || state.review_verdict}
  end

  defp absorb_skipped_event_context(_type, _event, state), do: state

  defp persist_last_event_seq(seq, state) when is_integer(seq) and seq > state.last_event_seq do
    run = state.run |> Run.changeset(%{last_event_seq: seq}) |> Repo.update!()
    %{state | run: run, last_event_seq: seq}
  end

  defp persist_last_event_seq(_seq, state), do: state

  # A recovered result bypasses process_stdout_line/2. Scrub decoded fields,
  # including nested findings, before storing them in runs or messages.
  @doc false
  def redact_recovered_event(event, opts) do
    redact_fields(event, recovery_pattern(opts[:workspace_id], opts))
  end

  defp recovery_pattern(workspace_id, opts) do
    key =
      case resolve_api_key(Keyword.put(opts, :require_api_key, false)) do
        {:ok, secret, _} -> secret
        _ -> nil
      end

    WorkspaceSecrets.redaction_pattern(workspace_id, opts, [key])
  end

  @doc false
  def redact_decoded_event(data, nil), do: data
  def redact_decoded_event(data, pattern), do: map_strings(data, &redact_secret(&1, pattern))

  defp redact_fields(data, key), do: map_strings(data, &redact_stderr_line(&1, key))

  defp map_strings(data, filter) when is_map(data) do
    Map.new(data, fn {k, v} -> {map_strings(k, filter), map_strings(v, filter)} end)
  end

  defp map_strings(data, filter) when is_list(data), do: Enum.map(data, &map_strings(&1, filter))
  defp map_strings(data, filter) when is_binary(data), do: filter.(data)
  defp map_strings(data, _filter), do: data

  defp redact_stderr_line(line, key_pattern) do
    line
    |> redact_secret(key_pattern)
    |> String.replace(~r/sk-or-[A-Za-z0-9_-]{8,}/, "[REDACTED]")
    |> String.replace(~r/sk-[A-Za-z0-9_-]{16,}/, "[REDACTED]")
    |> String.replace(~r/(OPENROUTER_API_KEY=)[^\s'"]+/, "\\1[REDACTED]")
  end

  defp handle_event("run_start", event, state) do
    # Write harness.pid after run_start so fresh factory-harness runs see an empty run_dir first.
    write_pid_file(state.run.run_dir, state.os_pid)
    run_attrs = %{status: "working"}
    {:ok, run} = Threads.update_run(state.run, run_attrs)
    {:ok, thread} = Threads.update_thread_status(state.thread, "working")
    broadcast_workspace_update(thread)

    %{
      state
      | run: run,
        thread: thread,
        harness_run_id: event["run_id"],
        start_commit: event["start_commit"]
    }
  end

  defp handle_event("resume", event, state) do
    write_pid_file(state.run.run_dir, state.os_pid)

    {:ok, run} =
      if state.run.status == "working" do
        {:ok, state.run}
      else
        Threads.update_run(state.run, %{status: "working"})
      end

    {:ok, thread} =
      if state.thread.status == "working" do
        {:ok, state.thread}
      else
        Threads.update_thread_status(state.thread, "working")
      end

    broadcast_workspace_update(thread)

    %{
      state
      | run: run,
        thread: thread,
        harness_run_id: event["run_id"] || state.harness_run_id
    }
  end

  defp handle_event("tool_start", event, state) do
    name = normalize_tool_name(event["tool"])

    case usable_call_id(event["call_id"]) do
      {:ok, id} ->
        if MapSet.member?(state.tool_ids, id) do
          state
        else
          state = %{state | tool_ids: MapSet.put(state.tool_ids, id)}
          state = record_admitted_start(state, name)

          if state.tool_aggregate? do
            upsert_aggregate_progress(state)
          else
            step = %{id: id, name: name, state: "started"}
            state = %{state | tool_steps: state.tool_steps ++ [step]}
            upsert_detailed_progress(state)
          end
        end

      :none ->
        state = record_admitted_start(state, name)
        state = degrade_to_aggregate(state)
        upsert_aggregate_progress(state)
    end
  end

  defp handle_event("message", %{"message" => %{} = msg} = event, state) do
    role = msg["role"]

    case role do
      "toolResult" ->
        record_tool_result(state, msg)

      "assistant" ->
        handle_assistant_message(msg, state)

      "user" ->
        # Avoid duplicating initial task prompt or UI-authored steer messages
        if is_nil(event["command_id"]), do: state, else: state

      _ ->
        state
    end
  end

  defp handle_event("review_start", event, state) do
    number = if is_integer(event["number"]), do: event["number"], else: 1
    model = event["model"] || state.run.reviewer_model

    {:ok, _} =
      Threads.create_message(state.thread, %{
        role: "reviewer",
        author: reviewer_author(model),
        kind: "progress",
        body: "Starting isolated review ##{number}...",
        metadata: %{
          "run_id" => state.run.id,
          "review_number" => number,
          "model" => model,
          "phase" => "review_start"
        }
      })

    broadcast_workspace_update(state.thread)

    state
    |> Map.merge(%{effective_reviewer: model, review_verdict: nil})
    |> reset_tool_segment()
  end

  defp handle_event("review_end", event, state) do
    number = if is_integer(event["number"]), do: event["number"], else: 1
    verdict = event["verdict"] || "unknown"
    summary = non_blank_or_nil(event["summary"])
    findings = if is_list(event["findings"]), do: event["findings"], else: []
    findings_count = length(findings)
    error = non_blank_or_nil(event["error"])
    cost_usd = coerce_float(event["cost_usd"])

    verdict_label =
      case verdict do
        "pass" -> "Review ##{number} passed"
        "needs-fix" -> "Review ##{number} found #{pluralize(findings_count, "issue")}"
        "failed" -> "Review ##{number} failed"
        "cancelled" -> "Review ##{number} cancelled"
        other -> "Review ##{number}: #{other}"
      end

    body =
      [verdict_label, summary, error]
      |> Enum.reject(&is_nil/1)
      |> Enum.join("\n\n")

    {:ok, _} =
      Threads.create_message(state.thread, %{
        role: "reviewer",
        author: reviewer_author(event["model"] || state.effective_reviewer),
        kind: "chat",
        body: body,
        metadata: %{
          "run_id" => state.run.id,
          "review_number" => number,
          "verdict" => verdict,
          "findings_count" => findings_count,
          "findings" => findings,
          "cost_usd" => cost_usd,
          "error" => error
        }
      })

    broadcast_workspace_update(state.thread)

    state
    |> Map.put(:review_verdict, verdict)
    |> reset_tool_segment()
  end

  defp handle_event("decision_request", event, state) do
    request_id = event["request_id"]
    call_id = event["call_id"]
    request = if is_map(event["request"]), do: event["request"], else: %{}

    decision_payload = %{
      "request_id" => request_id,
      "call_id" => call_id,
      "request" => request
    }

    {:ok, run} =
      Threads.update_run(state.run, %{
        status: "waiting_decision",
        decision_json: decision_payload
      })

    {:ok, thread} = decision_thread_status(state, "waiting_decision")

    headline =
      non_blank_or_nil(request["headline"]) ||
        non_blank_or_nil(request["question"]) ||
        "Decision requested"

    {:ok, _} =
      Threads.create_message(thread, %{
        role: "builder",
        author: builder_author(run.builder_model),
        kind: "decision",
        body: headline,
        metadata:
          decision_payload
          |> Map.put("run_id", run.id)
          |> Map.put("headline", request["headline"])
          |> Map.put("question", request["question"])
          |> Map.put("situation", request["situation"])
          |> Map.put("recommendation", request["recommendation"])
          |> Map.put("alternatives", request["alternatives"] || [])
      })

    broadcast_workspace_update(thread)

    state
    |> Map.merge(%{run: run, thread: thread})
    |> reset_tool_segment()
  end

  defp handle_event("decision_wait", event, state) do
    existing = if is_map(state.run.decision_json), do: state.run.decision_json, else: %{}

    updated_decision =
      existing
      |> Map.put_new("request_id", event["request_id"])
      |> Map.put("until", event["until"])

    {:ok, run} =
      Threads.update_run(state.run, %{
        status: "waiting_decision",
        decision_json: updated_decision
      })

    {:ok, thread} =
      if state.thread.status == "waiting_decision" do
        {:ok, state.thread}
      else
        decision_thread_status(state, "waiting_decision")
      end

    broadcast_workspace_update(thread)
    state |> Map.merge(%{run: run, thread: thread})
  end

  defp handle_event("decision_answer", _event, state) do
    {:ok, run} =
      Threads.update_run(state.run, %{
        status: "working",
        decision_json: nil
      })

    {:ok, thread} = decision_thread_status(state, "working")
    broadcast_workspace_update(thread)
    %{state | run: run, thread: thread}
  end

  defp handle_event(type, event, state)
       when type in ["step", "subagent_start", "subagent_end", "steps_applied", "steps_end"] do
    new_steps = apply_step_event(state.run.steps_json, event, DateTime.utc_now())

    if new_steps == state.run.steps_json do
      state
    else
      {:ok, run} = Threads.update_run(state.run, %{steps_json: new_steps})
      %{state | run: run}
    end
  end

  defp handle_event(_ignored_type, _event, state) do
    state
  end

  defp decision_thread_status(%{mode: :recovery, thread: thread}, _status), do: {:ok, thread}

  defp decision_thread_status(state, status),
    do: Threads.update_thread_status(state.thread, status)

  defp finish_run(%{"result" => result} = event, state, diff_stats) do
    result =
      if state.review_verdict && is_nil(result["verdict"]),
        do: Map.put(result, "verdict", state.review_verdict),
        else: result

    outcome = result["outcome"] || "error"
    {run_status, thread_status} = map_outcome_statuses(outcome)
    cost_usd = coerce_float(result["total_cost_usd"] || result["cost_usd"] || state.run.cost_usd)

    next_seq =
      case event["seq"] do
        seq when is_integer(seq) and seq > state.last_event_seq -> seq
        _ -> state.last_event_seq
      end

    sandbox_summary = collect_sandbox_summary(state)

    result_with_commit =
      result
      |> then(fn r ->
        if is_binary(state.start_commit) and not Map.has_key?(r, "start_commit"),
          do: Map.put(r, "start_commit", state.start_commit),
          else: r
      end)
      |> then(fn r ->
        if sandbox_summary, do: Map.put(r, "sandbox", sandbox_summary), else: r
      end)

    decision_json =
      if outcome == "needs-decision" do
        state.run.decision_json || result["decision"]
      else
        nil
      end

    error_message =
      cond do
        outcome == "finished" -> nil
        run_status in ["error", "blocked"] -> non_blank_or_nil(result["reason"])
        true -> nil
      end

    {:ok, run} =
      Threads.update_run(state.run, %{
        status: run_status,
        cost_usd: cost_usd,
        result_json: result_with_commit,
        decision_json: decision_json,
        error_message: error_message,
        last_event_seq: next_seq
      })

    {:ok, thread} = Threads.update_thread_status(state.thread, thread_status)

    {diff_files, total_additions, total_deletions} = diff_stats
    findings = if is_list(result["findings"]), do: result["findings"], else: []

    body = build_result_body(outcome, result, diff_files, total_additions, total_deletions)

    {:ok, _} =
      Threads.create_message(thread, %{
        role: "builder",
        author: builder_author(run.builder_model),
        kind: "result",
        body: body,
        metadata: %{
          "run_id" => run.id,
          "outcome" => outcome,
          "reason" => result["reason"],
          "report" => result["report"],
          "cost_usd" => cost_usd,
          "reviewed" => result["reviewed"],
          "verdict" => result["verdict"],
          "reviews" => result["reviews"],
          "review_model" => result["review_model"],
          "findings" => findings,
          "findings_count" => length(findings),
          "turns" => result["turns"],
          "diff_files" => diff_files,
          "files_changed" => length(diff_files),
          "additions" => total_additions,
          "deletions" => total_deletions
        }
      })

    if is_map(sandbox_summary) and (sandbox_summary["blocked_egress_count"] || 0) > 0 do
      domains_text = Enum.join(sandbox_summary["blocked_domains"] || [], ", ")

      _ =
        Threads.create_message(thread, %{
          role: "system",
          author: "Sandbox",
          kind: "progress",
          body:
            "Sandbox egress proxy blocked #{sandbox_summary["blocked_egress_count"]} outbound request(s) (#{domains_text}). Approve trusted public domains in Environment -> Local Sandbox & Egress Policy if the build requires them.",
          metadata: %{
            "run_id" => run.id,
            "kind" => "egress_blocked_summary",
            "blocked_egress_count" => sandbox_summary["blocked_egress_count"],
            "blocked_domains" => sandbox_summary["blocked_domains"] || []
          }
        })
    end

    broadcast_workspace_update(thread)

    if run.status == "finished" and thread.thread_type in ["spec", nil] and
         Application.get_env(:factory_harness_ui, :auto_plan_verification, true) do
      Threads.defer_broadcast(fn ->
        Task.start(fn ->
          _ = FactoryHarnessUi.Runtime.VerificationServer.plan_verification(thread, run)
        end)

        :ok
      end)
    end

    had_queued? = state.queued_follow_ups != []

    state =
      state
      |> Map.merge(%{
        run: run,
        thread: thread,
        last_event_seq: next_seq,
        run_ended: true,
        queued_follow_ups: []
      })
      |> reset_tool_segment()

    if had_queued?, do: broadcast_queued_follow_ups(state)
    state
  end

  @doc false
  @spec apply_step_event(nil | [map()], map(), DateTime.t()) :: nil | [map()]
  def apply_step_event(steps, event, now \\ DateTime.utc_now())

  def apply_step_event(steps, event, now) when is_map(event) do
    if is_nil(steps) or is_list(steps) do
      case event["type"] do
        "step" -> apply_step_event_entry(steps, event, now)
        "subagent_start" -> apply_subagent_start_event(steps, event)
        "steps_applied" -> apply_steps_applied_event(steps, event, now)
        _ -> steps
      end
    else
      steps
    end
  end

  def apply_step_event(steps, _event, _now), do: steps

  @doc false
  def redact_secret(text, pattern) when pattern in ["", nil], do: text
  def redact_secret(text, pattern), do: :binary.replace(text, pattern, "[REDACTED]", [:global])

  defp create_builder_message(state, mode, text, opts, extra \\ %{}) do
    Threads.create_message(state.thread, %{
      role: "user",
      author: Keyword.get(opts, :author) || "You",
      author_profile_id: Keyword.get(opts, :author_profile_id),
      kind: "chat",
      body: text,
      metadata:
        Map.merge(extra, %{
          "run_id" => state.run.id,
          "delivery_mode" => mode,
          "target" => "builder"
        })
    })
  end

  defp maybe_send_port_initial_instruction(%{mode: :detached}, _message), do: :ok

  defp maybe_send_port_initial_instruction(state, message),
    do: send_initial_instruction(state.port, message)

  defp send_initial_instruction(_port, nil), do: :ok

  defp send_initial_instruction(port, message) do
    case write_builder_command(port, "steer", message.body) do
      "failed" ->
        {:error, :port_closed}

      status ->
        record_delivery(message, status)
        :ok
    end
  end

  defp deliver_builder_message(%{mode: :detached} = state, mode, body, opts) do
    text = body |> String.trim() |> redact_secret(state.key_pattern)

    cond do
      fresh_run_dir_uninitialized?(state) ->
        {:error, :run_starting}

      not detached_pid_alive?(state) or not File.dir?(state.run.run_dir) ->
        {:error, :not_running}

      true ->
        with {:ok, message} <- create_builder_message(state, mode, text, opts) do
          case write_detached_command(state.run.run_dir, %{"type" => mode, "message" => text}) do
            :ok ->
              status = if mode == "steer", do: "delivered", else: "queued"
              {:ok, record_delivery(message, status)}

            {:error, _} ->
              _ = record_delivery(message, "failed")
              {:error, :port_closed}
          end
        end
    end
  end

  defp deliver_builder_message(state, mode, body, opts) do
    text = body |> String.trim() |> redact_secret(state.key_pattern)

    with true <- port_open?(state.port),
         {:ok, message} <- create_builder_message(state, mode, text, opts) do
      status = write_builder_command(state.port, mode, text)
      updated = record_delivery(message, status)
      if status == "failed", do: {:error, :port_closed}, else: {:ok, updated}
    else
      false -> {:error, :port_closed}
      {:error, _} = error -> error
    end
  end

  # Delivery here means handoff to stdin. The Builder may still be waiting on a decision.
  defp record_delivery(message, status) do
    metadata = Map.put(message.metadata, "delivery_state", status)

    case Threads.update_message(message, %{metadata: metadata}) do
      {:ok, updated} ->
        updated

      {:error, _} ->
        delivery_record_failed(message, status)
    end
  rescue
    _error in [Exqlite.Error, DBConnection.ConnectionError] ->
      # A failed status write cannot undo a command already sent.
      delivery_record_failed(message, status)
  end

  defp delivery_record_failed(message, status) do
    Logger.error("Could not record #{status} delivery for Builder message #{message.id}")
    message
  end

  defp write_builder_command(port, mode, text) do
    Port.command(port, [Jason.encode!(%{type: mode, message: text}), "\n"])
    if mode == "steer", do: "delivered", else: "queued"
  rescue
    ArgumentError -> "failed"
  end

  defp validate_builder_mode(mode) when mode in ["steer", "follow_up"], do: :ok
  defp validate_builder_mode(mode), do: {:error, {:unsupported_command, mode}}

  defp validate_builder_body(body) when is_binary(body) do
    if String.trim(body) == "", do: {:error, :empty_message}, else: :ok
  end

  defp validate_builder_body(_body), do: {:error, :empty_message}

  defp fetch_builder_run(thread_id, run_id) do
    case Threads.get_run(run_id) do
      %Run{thread_id: ^thread_id} = run -> {:ok, run}
      _ -> {:error, :not_running}
    end
  end

  defp validate_builder_run_status(%Run{status: "starting"}), do: {:error, :run_starting}

  defp validate_builder_run_status(%Run{status: status})
       when status in ["working", "waiting_decision"],
       do: :ok

  defp validate_builder_run_status(_run), do: {:error, :not_running}

  defp port_open?(port) when is_port(port), do: Port.info(port) != nil
  defp port_open?(_), do: false

  defp maybe_store_total_cost(event, state) do
    case event["total_cost_usd"] do
      value when is_number(value) and value >= 0 ->
        current = state.run.cost_usd || 0.0

        if is_number(current) and abs(current - value) < 1.0e-9 do
          state
        else
          {:ok, run} = Threads.update_run(state.run, %{cost_usd: value * 1.0})
          %{state | run: run}
        end

      _ ->
        state
    end
  end

  defp apply_step_event_entry(steps, event, now) do
    case event["step"] do
      number when is_integer(number) and number >= 0 ->
        entries = steps || []
        existing = Enum.find(entries, &(&1["step"] == number))
        raw_status = Map.get(event, "status")

        cond do
          is_nil(raw_status) ->
            update_step_fields_only(steps, entries, existing, event)

          true ->
            case normalize_step_status(raw_status) do
              nil ->
                steps

              status ->
                apply_step_status(steps, entries, existing, number, status, event, now)
            end
        end

      _ ->
        steps
    end
  end

  defp update_step_fields_only(steps, _entries, nil, _event), do: steps

  defp update_step_fields_only(steps, entries, existing, event) do
    if lower_attempt?(existing, event) do
      steps
    else
      updated = update_step_fields(existing, event, false)
      sort_entries(replace_entry(entries, updated))
    end
  end

  defp apply_step_status(steps, entries, existing, number, status, event, now) do
    if existing != nil and lower_attempt?(existing, event) do
      steps
    else
      event_time = event_time_iso(event, now)
      stored_attempt = existing && attempt_value(existing["attempt"])
      event_attempt = parse_attempt(event["attempt"])

      attempt =
        cond do
          is_integer(event_attempt) -> event_attempt
          is_integer(stored_attempt) -> stored_attempt
          true -> 1
        end

      base =
        if existing do
          existing
        else
          %{
            "step" => number,
            "name" => step_name(event),
            "status" => status,
            "attempt" => attempt,
            "subagent" => nil,
            "reason" => nil,
            "started_at" => nil,
            "finished_at" => nil
          }
        end

      base = update_step_fields(base, event, existing == nil)
      applied = apply_status_rules(base, existing, status, attempt, event, event_time)
      applied = Map.put(applied, "attempt", attempt)
      sort_entries(replace_entry(entries, applied))
    end
  end

  defp apply_status_rules(entry, _existing, "pending", attempt, _event, _event_time) do
    entry
    |> Map.put("status", "pending")
    |> Map.put("attempt", attempt)
    |> Map.put("started_at", nil)
    |> Map.put("finished_at", nil)
    |> Map.put("reason", nil)
  end

  defp apply_status_rules(entry, existing, "running", attempt, event, event_time) do
    reset? = running_resets_times?(existing, attempt)

    entry =
      entry
      |> Map.put("status", "running")
      |> Map.put("attempt", attempt)

    if reset? do
      entry
      |> Map.put("started_at", event_time)
      |> Map.put("finished_at", nil)
      |> Map.put("reason", supplied_reason(event))
    else
      entry
      |> Map.put("started_at", existing["started_at"])
      |> Map.put("finished_at", existing["finished_at"])
      |> apply_supplied_reason(event, existing["reason"])
    end
  end

  defp apply_status_rules(entry, existing, status, attempt, event, event_time)
       when status in ["done", "failed", "skipped", "blocked"] do
    stored_status = existing && existing["status"]
    stored_attempt = existing && attempt_value(existing["attempt"])

    cond do
      existing == nil or (is_integer(stored_attempt) and attempt > stored_attempt) ->
        entry
        |> Map.put("status", status)
        |> Map.put("attempt", attempt)
        |> Map.put("started_at", nil)
        |> Map.put("finished_at", event_time)
        |> Map.put("reason", supplied_reason(event))

      stored_status == status and attempt == stored_attempt ->
        entry
        |> Map.put("status", status)
        |> Map.put("attempt", attempt)
        |> Map.put("started_at", existing["started_at"])
        |> Map.put("finished_at", existing["finished_at"])
        |> apply_supplied_reason(event, existing["reason"])

      true ->
        entry
        |> Map.put("status", status)
        |> Map.put("attempt", attempt)
        |> Map.put("started_at", existing["started_at"])
        |> Map.put("finished_at", event_time)
        |> apply_supplied_reason(event, existing["reason"])
    end
  end

  defp apply_status_rules(entry, _existing, _status, _attempt, _event, _event_time), do: entry

  defp running_resets_times?(nil, _attempt), do: true

  defp running_resets_times?(existing, attempt) do
    stored_status = existing["status"]
    stored_attempt = attempt_value(existing["attempt"])
    stored_status != "running" or (is_integer(stored_attempt) and attempt > stored_attempt)
  end

  defp update_step_fields(entry, event, new_entry?) do
    entry = Map.put(entry, "step", entry["step"])

    entry =
      if Map.has_key?(event, "name") and non_blank_string?(event["name"]) do
        Map.put(entry, "name", event["name"])
      else
        if new_entry?, do: Map.put(entry, "name", step_name(event)), else: entry
      end

    entry = apply_optional_text_field(entry, event, "subagent")
    apply_optional_text_field(entry, event, "reason")
  end

  defp apply_optional_text_field(entry, event, field) do
    if Map.has_key?(event, field) do
      Map.put(entry, field, blank_to_nil(event[field]))
    else
      entry
    end
  end

  defp apply_supplied_reason(entry, event, fallback) do
    if Map.has_key?(event, "reason") do
      Map.put(entry, "reason", supplied_reason(event))
    else
      Map.put(entry, "reason", fallback)
    end
  end

  defp supplied_reason(event) do
    if Map.has_key?(event, "reason"), do: blank_to_nil(event["reason"]), else: nil
  end

  defp step_name(event), do: if(non_blank_string?(event["name"]), do: event["name"], else: nil)

  defp blank_to_nil(value) when is_binary(value) do
    if String.trim(value) == "", do: nil, else: value
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(value), do: value

  defp non_blank_string?(value) when is_binary(value), do: String.trim(value) != ""
  defp non_blank_string?(_), do: false

  defp lower_attempt?(existing, event) do
    event_attempt = parse_attempt(event["attempt"])
    stored_attempt = existing && attempt_value(existing["attempt"])
    is_integer(event_attempt) and is_integer(stored_attempt) and event_attempt < stored_attempt
  end

  defp parse_attempt(value) when is_integer(value) and value >= 0, do: value
  defp parse_attempt(_), do: nil

  defp attempt_value(value) when is_integer(value) and value >= 0, do: value
  defp attempt_value(_), do: nil

  defp normalize_step_status(status)
       when status in ~w(pending running done failed skipped blocked),
       do: status

  defp normalize_step_status(status) when status in ~w(working repairing merging checking),
    do: "running"

  defp normalize_step_status(status) when status in ~w(ready waiting), do: "pending"
  defp normalize_step_status(_), do: nil

  defp replace_entry(entries, entry) do
    if Enum.any?(entries, &(&1["step"] == entry["step"])) do
      Enum.map(entries, fn existing ->
        if existing["step"] == entry["step"], do: entry, else: existing
      end)
    else
      entries ++ [entry]
    end
  end

  defp sort_entries(entries), do: Enum.sort_by(entries, & &1["step"])

  defp apply_subagent_start_event(steps, event) when is_list(steps) do
    step = event["step"]
    subagent = event["subagent"]

    if is_integer(step) and non_blank_string?(subagent) do
      case Enum.find(steps, &(&1["step"] == step)) do
        nil ->
          steps

        entry ->
          steps
          |> replace_entry(Map.put(entry, "subagent", subagent))
          |> sort_entries()
      end
    else
      steps
    end
  end

  defp apply_subagent_start_event(steps, _event), do: steps

  defp apply_steps_applied_event(nil, _event, _now), do: nil

  defp apply_steps_applied_event(steps, event, now) when is_list(steps) do
    if Enum.any?(steps, &(&1["status"] == "running")) do
      event_time = event_time_iso(event, now)

      Enum.map(steps, fn entry ->
        if entry["status"] == "running" do
          entry
          |> Map.put("status", "done")
          |> Map.put("finished_at", event_time)
        else
          entry
        end
      end)
    else
      steps
    end
  end

  defp apply_steps_applied_event(steps, _event, _now), do: steps

  defp event_time_iso(event, now) do
    ms =
      case event["time"] do
        value when is_integer(value) -> value
        _ -> DateTime.to_unix(now, :millisecond)
      end

    dt =
      case DateTime.from_unix(ms, :millisecond) do
        {:ok, dt} -> dt
        _ -> now
      end

    format_iso_ms(dt)
  end

  defp format_iso_ms(%DateTime{} = dt) do
    ms = rem(DateTime.to_unix(dt, :millisecond), 1000)
    base = dt |> Map.put(:microsecond, {0, 0}) |> DateTime.to_iso8601()

    if String.ends_with?(base, "Z") do
      String.replace_suffix(base, "Z", ".#{String.pad_leading(Integer.to_string(ms), 3, "0")}Z")
    else
      base
    end
  end

  # --- Message & progress consolidation ---

  defp handle_assistant_message(msg, state) do
    content = msg["content"]
    text = extract_message_text(content)
    tool_calls = extract_tool_calls(content)

    if text != "" do
      {:ok, _} =
        Threads.create_message(state.thread, %{
          role: "builder",
          author: builder_author(state.run.builder_model),
          kind: "chat",
          body: text,
          metadata: %{
            "run_id" => state.run.id,
            "tool_calls" => tool_calls
          }
        })

      reset_tool_segment(state)
    else
      state
    end
  end

  defp turn_boundary?("message", %{"message" => %{"role" => "assistant"} = message}),
    do: extract_tool_calls(message["content"]) == []

  defp turn_boundary?(type, _event), do: type in ["review_end", "decision_answer"]

  defp flush_next_queued_follow_up(%{run_ended: true} = state), do: state

  defp flush_next_queued_follow_up(%{queued_follow_ups: [item | rest]} = state) do
    case deliver_builder_message(
           state,
           "follow_up",
           item.body,
           author: item.author,
           author_profile_id: Map.get(item, :author_profile_id)
         ) do
      {:ok, _message} ->
        state = %{state | queued_follow_ups: rest}
        broadcast_queued_follow_ups(state)
        state

      {:error, _reason} ->
        state
    end
  rescue
    _error in [Exqlite.Error, DBConnection.ConnectionError] ->
      Logger.warning("Could not save queued follow-up for run #{state.run.id} before delivery")
      state
  end

  defp normalize_tool_name(value) when is_binary(value) do
    if String.trim(value) == "", do: "tool", else: value
  end

  defp normalize_tool_name(_value), do: "tool"

  defp usable_call_id(value) when is_binary(value) do
    if String.trim(value) == "", do: :none, else: {:ok, value}
  end

  defp usable_call_id(_value), do: :none

  defp record_admitted_start(state, name) do
    %{
      state
      | tool_start_count: state.tool_start_count + 1,
        tool_start_names: [name | state.tool_start_names]
    }
  end

  defp degrade_to_aggregate(state) do
    %{state | tool_aggregate?: true, tool_steps: []}
  end

  defp reset_tool_segment(state) do
    %{
      state
      | progress_message_id: nil,
        tool_events: [],
        tool_results_count: 0,
        tool_steps: [],
        tool_ids: MapSet.new(),
        tool_settled_ids: MapSet.new(),
        tool_aggregate?: false,
        tool_start_names: [],
        tool_start_count: 0,
        tool_completed_count: 0
    }
  end

  defp record_tool_result(state, msg) do
    name = normalize_tool_name(msg["toolName"])
    result_state = tool_result_state(msg)

    case usable_call_id(msg["toolCallId"]) do
      {:ok, id} ->
        cond do
          MapSet.member?(state.tool_settled_ids, id) ->
            state

          MapSet.member?(state.tool_ids, id) ->
            state = %{
              state
              | tool_settled_ids: MapSet.put(state.tool_settled_ids, id),
                tool_completed_count: state.tool_completed_count + 1
            }

            if state.tool_aggregate? do
              upsert_aggregate_progress(state)
            else
              steps =
                Enum.map(state.tool_steps, fn
                  %{id: ^id} = step -> %{step | state: result_state}
                  step -> step
                end)

              upsert_detailed_progress(%{state | tool_steps: steps})
            end

          true ->
            state = %{
              state
              | tool_ids: MapSet.put(state.tool_ids, id),
                tool_settled_ids: MapSet.put(state.tool_settled_ids, id),
                tool_completed_count: state.tool_completed_count + 1
            }

            if state.tool_aggregate? do
              upsert_aggregate_progress(state)
            else
              step = %{id: id, name: name, state: result_state}
              upsert_detailed_progress(%{state | tool_steps: state.tool_steps ++ [step]})
            end
        end

      :none ->
        state =
          state
          |> degrade_to_aggregate()
          |> Map.update!(:tool_completed_count, &(&1 + 1))

        upsert_aggregate_progress(state)
    end
  end

  defp tool_result_state(msg) do
    is_error = msg["isError"]

    exit_code =
      case msg["details"] do
        %{} = details -> details["exitCode"]
        _ -> nil
      end

    error? = is_error == true or (is_integer(exit_code) and exit_code != 0)
    ok? = is_error == false or (is_integer(exit_code) and exit_code == 0)

    cond do
      error? -> "error"
      ok? -> "ok"
      true -> "unknown"
    end
  end

  defp upsert_detailed_progress(state) do
    steps = state.tool_steps
    count = length(steps)
    completed = Enum.count(steps, &(&1.state != "started"))
    recent = steps |> Enum.map(& &1.name) |> Enum.take(-5)

    metadata = %{
      "run_id" => state.run.id,
      "tool_count" => count,
      "completed_count" => completed,
      "recent_tools" => recent,
      "tool_steps" => Enum.map(steps, &%{"name" => &1.name, "state" => &1.state})
    }

    body = format_progress_body(count, completed, recent)

    progress_id =
      upsert_progress_message(state.thread, state.run, state.progress_message_id, body, metadata)

    %{state | progress_message_id: progress_id, tool_completed_count: completed}
  end

  defp upsert_aggregate_progress(state) do
    count = max(state.tool_start_count, state.tool_completed_count)
    completed = state.tool_completed_count
    recent = state.tool_start_names |> Enum.take(5) |> Enum.reverse()

    metadata = %{
      "run_id" => state.run.id,
      "tool_count" => count,
      "completed_count" => completed,
      "recent_tools" => recent
    }

    body = format_progress_body(count, completed, recent)

    progress_id =
      upsert_progress_message(state.thread, state.run, state.progress_message_id, body, metadata)

    %{state | progress_message_id: progress_id}
  end

  defp upsert_progress_message(thread, run, nil, body, metadata) do
    {:ok, msg} =
      Threads.create_message(thread, %{
        role: "builder",
        author: builder_author(run.builder_model),
        kind: "progress",
        body: body,
        metadata: metadata
      })

    msg.id
  end

  defp upsert_progress_message(thread, run, message_id, body, metadata) do
    case FactoryHarnessUi.Repo.get(FactoryHarnessUi.Threads.Message, message_id) do
      nil ->
        upsert_progress_message(thread, run, nil, body, metadata)

      existing ->
        {:ok, updated} = Threads.update_message(existing, %{body: body, metadata: metadata})
        updated.id
    end
  end

  defp format_progress_body(tool_count, completed_count, recent_tools) do
    tools_str =
      case recent_tools do
        [] -> ""
        list -> " (#{Enum.join(list, ", ")})"
      end

    "Ran #{pluralize(tool_count, "tool step")}, #{completed_count} completed#{tools_str}"
  end

  # --- Unexpected exits & boot failure ---

  defp fail_boot(state, reason) do
    msg = format_boot_error(reason)

    {:ok, run} =
      Threads.update_run(state.run, %{
        status: "error",
        error_message: msg
      })

    {:ok, thread} = Threads.update_thread_status(state.thread, "blocked")

    _ =
      Threads.create_message(thread, %{
        role: "system",
        author: "Harness",
        kind: "error",
        body: msg,
        metadata: %{"run_id" => run.id, "reason" => inspect(reason)}
      })

    broadcast_workspace_update(thread)
    :ok
  end

  defp handle_unexpected_exit(status, state) do
    stderr_summary = format_stderr_summary(state.stderr_lines)

    {run_status, thread_status, kind, msg} =
      case status do
        :event_write_failed ->
          {"error", "blocked", "error",
           "A run event could not be saved. Check the run log before resuming."}

        0 ->
          {"finished", "review", "result", "Run process exited cleanly."}

        130 ->
          base = "Run was cancelled (exit status 130)."
          text = if stderr_summary, do: "#{base}\n#{stderr_summary}", else: base
          {"cancelled", "blocked", "error", text}

        other ->
          text =
            if stderr_summary do
              "Factory Harness exited with status #{other}: #{stderr_summary}"
            else
              "Factory Harness exited unexpectedly with status #{other}."
            end

          {"error", "blocked", "error", text}
      end

    {:ok, run} =
      Threads.update_run(state.run, %{
        status: run_status,
        decision_json: nil,
        error_message: if(run_status == "error", do: msg, else: nil)
      })

    {:ok, thread} = Threads.update_thread_status(state.thread, thread_status)

    metadata =
      %{"run_id" => run.id}
      |> then(fn m -> if is_integer(status), do: Map.put(m, "exit_status", status), else: m end)
      |> then(fn m -> if stderr_summary, do: Map.put(m, "stderr", stderr_summary), else: m end)

    _ =
      Threads.create_message(thread, %{
        role: "system",
        author: "Harness",
        kind: kind,
        body: msg,
        metadata: metadata
      })

    broadcast_workspace_update(thread)
    had_queued? = state.queued_follow_ups != []
    state = %{state | run: run, thread: thread, run_ended: true, queued_follow_ups: []}
    if had_queued?, do: broadcast_queued_follow_ups(state)
    state
  end

  defp format_stderr_summary([]), do: nil

  defp format_stderr_summary(lines) when is_list(lines) do
    summary =
      lines
      |> Enum.reverse()
      |> Enum.join("\n")
      |> String.trim()

    if summary == "", do: nil, else: summary
  end

  # --- Validation & helpers ---

  defp via_tuple(thread_id), do: {:via, Registry, {@registry, {:run, thread_id}}}

  defp lookup(thread_id) do
    case Registry.lookup(@registry, {:run, thread_id}) do
      [{pid, _}] -> {:ok, pid}
      _ -> :error
    end
  end

  defp validate_thread(%Thread{
         id: id,
         workspace_id: ws_id,
         repo_path: repo_path,
         spec_dir: spec_dir
       })
       when is_integer(id) and is_integer(ws_id) and is_binary(repo_path) and repo_path != "" and
              is_binary(spec_dir) and spec_dir != "" do
    :ok
  end

  defp validate_thread(_), do: {:error, :invalid_thread}

  defp validate_spec_thread(%Thread{thread_type: type}) when type in ["spec", nil], do: :ok
  defp validate_spec_thread(%Thread{}), do: {:error, :not_a_spec_thread}

  defp validate_resumable_run(%Thread{id: thread_id}, %Run{thread_id: thread_id} = run) do
    cond do
      run.status not in ["blocked", "error", "cancelled", "waiting_decision"] ->
        {:error, :run_not_resumable}

      is_map(run.result_json) and run.result_json["resumable"] == false ->
        {:error, :run_not_resumable}

      not (is_binary(run.checkout_dir) and run.checkout_dir != "" and File.dir?(run.checkout_dir)) ->
        {:error, :checkout_not_found}

      not (is_binary(run.run_dir) and run.run_dir != "" and File.dir?(run.run_dir)) ->
        {:error, :run_dir_not_found}

      true ->
        :ok
    end
  end

  defp validate_resumable_run(_, _), do: {:error, :run_not_resumable}

  defp validate_attachable_run(%Thread{id: thread_id}, %Run{thread_id: thread_id} = run) do
    cond do
      run.status not in ["starting", "working", "waiting_decision"] ->
        {:error, :not_running}

      not (is_binary(run.run_dir) and run.run_dir != "" and File.dir?(run.run_dir)) ->
        {:error, :run_dir_not_found}

      true ->
        :ok
    end
  end

  defp validate_attachable_run(_, _), do: {:error, :not_running}

  defp resolve_live_attach_pid(run_dir, opts) do
    alive? = Keyword.get(opts, :pid_alive_fun, &default_pid_alive?/1)

    case Keyword.get(opts, :os_pid) do
      pid when is_integer(pid) and pid > 0 ->
        if alive?.(pid) == true, do: {:ok, pid}, else: {:error, :not_running}

      _ ->
        case find_live_pid(run_dir, opts) do
          {:ok, pid} -> {:ok, pid}
          :error -> {:error, :not_running}
        end
    end
  end

  defp parse_pid_file(path) when is_binary(path) do
    with {:ok, raw} <- File.read(path),
         {pid, ""} when pid > 0 <- Integer.parse(String.trim(raw)) do
      {:ok, pid}
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  defp process_alive_for_bin?(pid, bin_name) when is_integer(pid) and pid > 0 do
    pid_str = Integer.to_string(pid)

    case System.cmd("ps", ["-p", pid_str, "-o", "stat=,command="], stderr_to_stdout: true) do
      {output, 0} ->
        trimmed = String.trim(output)

        case String.split(trimmed, ~r/\s+/, parts: 2) do
          [stat, cmd] ->
            not String.starts_with?(stat, "Z") and
              matching_harness_cmd?(String.downcase(cmd), bin_name)

          _ ->
            false
        end

      {_output, _code} ->
        false
    end
  rescue
    _ ->
      try do
        match?({_, 0}, System.cmd("kill", ["-0", Integer.to_string(pid)], stderr_to_stdout: true))
      rescue
        _ -> false
      end
  end

  defp matching_harness_cmd?(cmd_down, nil) do
    cmd_down != "" and String.contains?(cmd_down, "factory-harness")
  end

  defp matching_harness_cmd?(cmd_down, bin_name) when is_binary(bin_name) do
    cmd_down != "" and
      (String.contains?(cmd_down, "factory-harness") or
         (bin_name != "" and String.contains?(cmd_down, String.downcase(bin_name))))
  end

  defp ensure_not_planning(thread_id) do
    if PlannerRunner.active?(thread_id) do
      {:error,
       {:planning_in_progress,
        "Wait for spec planning to finish (or stop it) before running Factory Harness."}}
    else
      :ok
    end
  end

  defp ensure_not_running(thread_id) do
    if active?(thread_id), do: {:error, :already_running}, else: :ok
  end

  defp resolve_spec_path(thread, opts) do
    path = Path.expand(SpecFiles.spec_path(thread))
    requested = Keyword.get(opts, :spec_path)

    if (is_nil(requested) or (is_binary(requested) and Path.expand(requested) == path)) and
         SpecFiles.spec_ready?(thread) do
      {:ok, path}
    else
      {:error,
       {:spec_not_ready,
        "Generate a spec with Write spec or Fast spec (or create spec.md) before running Factory Harness. A thread description is input to planning, not a spec."}}
    end
  end

  defp resolve_harness_bin(opts) do
    case Keyword.get(opts, :harness_bin) || LocalEnv.factory_harness_bin(opts) ||
           fallback_user_harness_bin(opts) do
      bin when is_binary(bin) and bin != "" -> {:ok, bin}
      _ -> {:error, :harness_not_found}
    end
  end

  defp fallback_user_harness_bin(opts) do
    if Keyword.get(opts, :fallback_harness_bin, :default) == nil do
      nil
    else
      home =
        Keyword.get(opts, :home) ||
          non_blank_or_nil(System.get_env("HOME")) ||
          System.user_home()

      candidates =
        [
          home && Path.join(home, ".local/bin/factory-harness"),
          home && Path.join(home, ".cargo/bin/factory-harness"),
          "/opt/homebrew/bin/factory-harness",
          "/usr/local/bin/factory-harness"
        ]
        |> Enum.reject(&is_nil/1)

      Enum.find(candidates, &executable_file?/1)
    end
  end

  defp executable_file?(path) when is_binary(path) do
    case File.stat(path) do
      {:ok, %File.Stat{type: :regular, mode: mode}} -> Bitwise.band(mode, 0o111) != 0
      _ -> false
    end
  end

  defp validate_repo_dir(repo_path) do
    if is_binary(repo_path) and File.dir?(repo_path) do
      :ok
    else
      {:error, :repo_not_found}
    end
  end

  defp validate_routes(builder, reviewer) do
    if Models.harness_supported?(builder) and Models.harness_supported?(reviewer),
      do: :ok,
      else: {:error, :unsupported_direct_model}
  end

  defp create_claimed_run(shared, thread, opts, builder, reviewer) do
    case create_run_record(thread, opts, builder, reviewer) do
      {:ok, run} ->
        {:ok, run}

      error ->
        RunMirror.release(shared, opts[:sync_id])
        error
    end
  end

  defp create_run_record(thread, opts, builder, reviewer) do
    workspace = Workspaces.get_workspace(thread.workspace_id)
    budget = Keyword.get(opts, :budget_usd) || (workspace && workspace.default_budget_usd) || 5.0
    state_dir = Keyword.get(opts, :state_dir) || SpecFiles.state_dir()
    {builder_reasoning, reviewer_reasoning} = requested_levels(thread, opts, builder, reviewer)

    # A second server must never see a starting row without its owner marker.
    # Take the write lock before checking the result. A second tab can pass
    # the LiveView check while this launch is still resolving credentials.
    Repo.transact(
      fn ->
        with :ok <- check_launch_result(thread.id, opts[:expected_result]),
             {:ok, run} <-
               Threads.create_run(thread, %{
                 sync_id: opts[:sync_id],
                 allow_team_control: opts[:allow_team_control] == true,
                 repo_path: thread.repo_path,
                 builder_model: builder,
                 reviewer_model: reviewer,
                 builder_reasoning: builder_reasoning,
                 reviewer_reasoning: reviewer_reasoning,
                 budget_usd: budget,
                 status: "starting"
               }) do
          # Separate databases can share the same state directory and row IDs.
          name = "run-#{run.id}-#{Ecto.UUID.generate()}"
          checkout_dir = Path.join([state_dir, "checkouts", name])
          run_dir = Path.join([state_dir, "runs", name])

          with :ok <- File.mkdir_p(Path.dirname(run_dir)),
               :ok <- File.write(launch_pid_path(run_dir), System.pid(), [:exclusive]) do
            Threads.update_run(run, %{
              checkout_dir: checkout_dir,
              run_dir: run_dir
            })
          end
        end
      end,
      mode: :immediate
    )
  end

  defp check_launch_result(_thread_id, nil), do: :ok

  defp check_launch_result(thread_id, expected) do
    if Threads.current_run_for_result(thread_id, expected), do: :ok, else: {:error, :stale_result}
  end

  defp requested_levels(thread, opts, builder, reviewer) do
    catalog = ModelCatalog.snapshot()

    builder_level =
      if Keyword.has_key?(opts, :builder_model) and builder != thread.builder do
        nil
      else
        Reasoning.clamp(thread.builder_reasoning, Reasoning.support(:builder, builder, catalog))
      end

    reviewer_level =
      if Keyword.has_key?(opts, :reviewer_model) and reviewer != thread.reviewer do
        nil
      else
        Reasoning.clamp(
          thread.reviewer_reasoning,
          Reasoning.support(:reviewer, reviewer, catalog)
        )
      end

    {builder_level, reviewer_level}
  end

  defp normalize_command(command_map) do
    stringified =
      Map.new(command_map, fn
        {k, v} when is_atom(k) -> {Atom.to_string(k), v}
        {k, v} -> {to_string(k), v}
      end)

    case stringified["type"] do
      type when type in @supported_commands ->
        {:ok, stringified}

      other ->
        {:error, {:unsupported_command, other}}
    end
  end

  @doc false
  def map_outcome_statuses("finished"), do: {"finished", "review"}

  def map_outcome_statuses(outcome)
      when outcome in ~w(blocked budget out-of-budget turn-limit time-limit),
      do: {"blocked", "blocked"}

  def map_outcome_statuses("cancelled"), do: {"cancelled", "blocked"}
  def map_outcome_statuses("needs-decision"), do: {"waiting_decision", "waiting_decision"}
  def map_outcome_statuses(_), do: {"error", "blocked"}

  defp compute_diff_stats(run) do
    case GitPr.diff_summary(run) do
      {:ok, %{files: files}} ->
        adds = Enum.reduce(files, 0, &(&1.additions + &2))
        dels = Enum.reduce(files, 0, &(&1.deletions + &2))

        serialized =
          Enum.map(files, fn f ->
            %{"path" => f.path, "additions" => f.additions, "deletions" => f.deletions}
          end)

        {serialized, adds, dels}

      {:error, _} ->
        {[], 0, 0}
    end
  end

  defp build_result_body(outcome, result, diff_files, adds, dels) do
    headline =
      case outcome do
        "finished" -> "Run finished"
        "blocked" -> "Run blocked"
        "cancelled" -> "Run cancelled"
        "needs-decision" -> "Run paused awaiting decision"
        other -> "Run ended (#{other})"
      end

    diff_line =
      case length(diff_files) do
        0 -> nil
        n -> "#{pluralize(n, "file")} changed (+#{adds} / -#{dels})"
      end

    detail = non_blank_or_nil(result["report"]) || non_blank_or_nil(result["reason"])

    [headline, diff_line, detail]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  defp extract_message_text(content) when is_binary(content), do: String.trim(content)

  defp extract_message_text(content) when is_list(content) do
    content
    |> Enum.filter(fn
      %{"type" => "text", "text" => t} when is_binary(t) -> true
      _ -> false
    end)
    |> Enum.map(& &1["text"])
    |> Enum.join("\n")
    |> String.trim()
  end

  defp extract_message_text(_), do: ""

  defp extract_tool_calls(content) when is_list(content) do
    content
    |> Enum.filter(fn
      %{"type" => type} when type in ["toolCall", "tool_call", "tool_use"] -> true
      _ -> false
    end)
    |> Enum.map(&declaration_tool_name/1)
  end

  defp extract_tool_calls(_), do: []

  defp declaration_tool_name(%{} = item) do
    cond do
      nonblank_binary?(item["name"]) -> item["name"]
      nonblank_binary?(item["tool"]) -> item["tool"]
      true -> "tool"
    end
  end

  defp declaration_tool_name(_), do: "tool"

  defp nonblank_binary?(value) when is_binary(value), do: String.trim(value) != ""
  defp nonblank_binary?(_), do: false

  defp broadcast_workspace_update(%Thread{workspace_id: workspace_id}) do
    Threads.defer_broadcast(fn ->
      Workspaces.broadcast(workspace_id, {:workspace_updated, workspace_id})
    end)

    :ok
  end

  defp broadcast_queued_follow_ups(
         %{thread: %Thread{id: thread_id}, run: %Run{id: run_id}} = state
       ) do
    items = state.queued_follow_ups

    Threads.defer_broadcast(fn ->
      Phoenix.PubSub.broadcast(
        FactoryHarnessUi.PubSub,
        "thread:#{thread_id}",
        {:queued_follow_ups_updated, thread_id, run_id, items}
      )
    end)

    :ok
  end

  defp broadcast_queued_follow_ups(_state), do: :ok

  defp format_budget(budget) when is_float(budget) do
    :erlang.float_to_binary(budget, [:compact, decimals: 2])
  end

  defp format_budget(budget) when is_integer(budget), do: Integer.to_string(budget)
  defp format_budget(_), do: "5"

  defp coerce_float(val) when is_float(val) and val >= 0.0, do: val
  defp coerce_float(val) when is_integer(val) and val >= 0, do: val * 1.0

  defp coerce_float(val) when is_binary(val) do
    case Float.parse(val) do
      {f, _} when f >= 0.0 -> f
      _ -> 0.0
    end
  end

  defp coerce_float(_), do: 0.0

  defp builder_author(model) when is_binary(model) and model != "" do
    model |> String.split("/") |> List.last()
  end

  defp builder_author(_), do: "Builder"

  defp reviewer_author(model) when is_binary(model) and model != "" do
    "Reviewer (#{model |> String.split("/") |> List.last()})"
  end

  defp reviewer_author(_), do: "Reviewer"

  defp non_blank?(val) when is_binary(val), do: String.trim(val) != ""
  defp non_blank?(_), do: false

  defp non_blank_or_nil(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp non_blank_or_nil(_), do: nil

  defp pluralize(1, singular), do: "1 #{singular}"
  defp pluralize(n, singular), do: "#{n} #{singular}s"

  defp collect_sandbox_summary(state) do
    egress_stats =
      if is_pid(state.egress_proxy_pid) and Process.alive?(state.egress_proxy_pid) do
        try do
          EgressProxy.stats(state.egress_proxy_pid)
        catch
          :exit, _ -> nil
        end
      end

    if state.sandbox_mode || egress_stats do
      blocked = (egress_stats && egress_stats.recent_blocked) || []

      domains =
        blocked
        |> Enum.map(&"#{&1.host}:#{&1.port}")
        |> Enum.uniq()

      %{
        "mode" => state.sandbox_mode || "disabled",
        "blocked_egress_count" => (egress_stats && egress_stats.blocked_count) || 0,
        "blocked_domains" => domains
      }
    else
      nil
    end
  end

  defp format_boot_error({:missing_api_key, msg}) when is_binary(msg), do: msg

  defp format_boot_error(:seatbelt_unavailable) do
    "macOS Seatbelt isolation was explicitly required by this workspace's sandbox policy, but /usr/bin/sandbox-exec or factory-harness --sandbox-profile is unavailable on this host."
  end

  defp format_boot_error(:bwrap_unavailable) do
    "Linux bubblewrap isolation was explicitly required by this workspace's sandbox policy, but /usr/bin/bwrap or factory-harness --sandbox-bwrap is unavailable on this host."
  end

  defp format_boot_error({:egress_proxy_failed, reason}) do
    "Failed to start per-run loopback egress proxy: #{inspect(reason)}"
  end

  defp format_boot_error({:git_clone_failed, code, out}) do
    "Failed to clone isolated checkout (git exit #{code}): #{out}"
  end

  defp format_boot_error({:port_open_failed, msg}) do
    "Failed to start factory-harness process: #{msg}"
  end

  defp format_boot_error(reason) do
    "Failed to boot run: #{inspect(reason)}"
  end
end
