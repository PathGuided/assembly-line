defmodule FactoryHarnessUi.Runtime do
  @moduledoc """
  Public facade for executing local planning CLIs, running Factory Harness
  processes, inspecting diffs, and opening GitHub pull requests.

  Delegates to:
  - `FactoryHarnessUi.Runtime.PlannerRunner`
  - `FactoryHarnessUi.Runtime.RunServer`
  - `FactoryHarnessUi.Runtime.GitPr`

  PubSub topics used across runtime and LiveView:
  - `"thread:\#{thread.id}"`
  - `"workspace:\#{thread.workspace_id}"`

  Events broadcast:
  - `{:thread_updated, thread_id}`
  - `{:workspace_updated, workspace_id}`
  - `{:planner_status, thread_id, status}`
  - `{:message_created, thread_id, message}`
  - `{:message_updated, thread_id, message}`
  - `{:run_updated, thread_id, run}`
  """

  alias FactoryHarnessUi.Runtime.{GitPr, PlannerRunner, Reconciler, RunServer, VerificationServer}
  alias FactoryHarnessUi.Threads.{Message, Run, Thread, Verification}

  @type command_map :: %{
          required(String.t() | atom()) => term()
        }

  @type diff_file :: %{
          path: String.t(),
          additions: non_neg_integer(),
          deletions: non_neg_integer()
        }

  @doc """
  Starts an asynchronous planning turn using the thread's configured local CLI
  (`claude`, `codex`, or `agy`).

  Broadcasts `{:thread_updated, thread.id}`, `{:workspace_updated, thread.workspace_id}`,
  and `{:planner_status, thread.id, status}` on `"thread:\#{thread.id}"` and
  `"workspace:\#{thread.workspace_id}"`.
  """
  @spec run_planner(Thread.t(), String.t(), keyword()) :: {:ok, pid()} | {:error, term()}
  def run_planner(%Thread{} = thread, prompt, opts \\ []) when is_binary(prompt) do
    PlannerRunner.run(thread, prompt, opts)
  end

  @doc """
  Starts an asynchronous hands-on implementation turn using the thread's configured
  Implementation (Builder) model with full coding and terminal tools.

  Executes in `:implement` mode without overwriting `spec.md` or changing the
  thread's spec lifecycle status, streaming live progress via `PlannerStream`
  and attributing the final message to `role: "builder"`.
  """
  @spec run_implementation(Thread.t(), String.t(), keyword()) :: {:ok, pid()} | {:error, term()}
  def run_implementation(%Thread{} = thread, prompt, opts \\ []) when is_binary(prompt) do
    PlannerRunner.run_implementation(thread, prompt, opts)
  end

  @doc """
  Cancels an active planning turn for `thread_id`, if one is running.
  """
  @spec cancel_planner(integer()) :: :ok | {:error, term()}
  def cancel_planner(thread_id) do
    PlannerRunner.cancel(thread_id)
  end

  @doc """
  Returns `true` if a planning turn is currently active for `thread_id`.
  """
  @spec planner_active?(integer()) :: boolean()
  def planner_active?(thread_id) do
    PlannerRunner.active?(thread_id)
  end

  @doc """
  Starts a Factory Harness run for `thread` under `FactoryHarnessUi.RunSupervisor`
  registered in `FactoryHarnessUi.RunRegistry`.
  """
  @spec start_run(Thread.t(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def start_run(%Thread{} = thread, opts \\ []) do
    RunServer.start_run(thread, opts)
  end

  @doc """
  Resumes a saved Factory Harness `run` in-place inside `run.checkout_dir`
  using `factory-harness resume <run_dir>`.
  """
  @spec resume_run(Thread.t(), Run.t(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def resume_run(%Thread{} = thread, %Run{} = run, opts \\ []) do
    RunServer.resume_run(thread, run, opts)
  end

  @doc """
  Re-attaches a `RunServer` in detached mode to an already-running
  `factory-harness` process for `thread` and `run`, tailing `events.jsonl`
  starting after `run.last_event_seq` and routing live commands through
  `<run_dir>/control.jsonl`.
  """
  @spec attach_run(Thread.t(), Run.t(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def attach_run(%Thread{} = thread, %Run{} = run, opts \\ []) do
    RunServer.attach_run(thread, run, opts)
  end

  @doc """
  Stores a run-scoped Builder message and hands it to the live harness as
  `steer` or `follow_up`, recording the delivery state on the message.
  """
  @spec send_builder_message(integer(), integer(), String.t(), String.t(), keyword()) ::
          {:ok, Message.t()} | {:error, term()}
  def send_builder_message(thread_id, run_id, mode, body, opts \\ []) do
    RunServer.send_builder_message(thread_id, run_id, mode, body, opts)
  end

  @doc """
  Enqueues a mid-turn follow-up message in `RunServer` state for the next turn boundary.
  """
  @spec enqueue_follow_up(integer(), integer(), String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def enqueue_follow_up(thread_id, run_id, body, opts \\ []) do
    RunServer.enqueue_follow_up(thread_id, run_id, body, opts)
  end

  @doc """
  Returns pending queued follow-up items for `thread_id` (optionally scoped to `run_id`).
  """
  @spec queued_follow_ups(integer(), integer() | nil) :: [map()]
  def queued_follow_ups(thread_id, run_id \\ nil) do
    RunServer.queued_follow_ups(thread_id, run_id)
  end

  @doc """
  Cancels a queued follow-up message before it is delivered.
  """
  @spec cancel_queued_follow_up(integer(), integer(), String.t() | integer()) ::
          :ok | {:error, term()}
  def cancel_queued_follow_up(thread_id, run_id, queue_id) do
    RunServer.cancel_queued_follow_up(thread_id, run_id, queue_id)
  end

  @doc """
  Promotes a queued follow-up message immediately via `"steer"`.
  """
  @spec promote_queued_follow_up(integer(), integer(), String.t() | integer(), keyword()) ::
          {:ok, Message.t()} | {:error, term()}
  def promote_queued_follow_up(thread_id, run_id, queue_id, opts \\ []) do
    RunServer.promote_queued_follow_up(thread_id, run_id, queue_id, opts)
  end

  @doc """
  Sends a live JSONL command (`steer`, `follow_up`, `abort`, or `answer`)
  to the active `RunServer` for `thread_id`.
  """
  @spec send_command(integer(), command_map()) :: :ok | {:error, term()}
  def send_command(thread_id, command_map) when is_map(command_map) do
    RunServer.send_command(thread_id, command_map)
  end

  @doc """
  Returns `true` if a `RunServer` is currently active for `thread_id`.
  """
  @spec run_active?(integer()) :: boolean()
  def run_active?(thread_id) do
    RunServer.active?(thread_id)
  end

  @doc """
  Starts Stage 1 post-review verification plan derivation (`evidence-plan.json`)
  for `thread` and `run`.
  """
  @spec plan_verification(Thread.t(), Run.t(), keyword()) ::
          {:ok, Verification.t()} | {:error, term()}
  def plan_verification(%Thread{} = thread, %Run{} = run, opts \\ []) do
    VerificationServer.plan_verification(thread, run, opts)
  end

  @doc """
  Starts Stage 2 signed local verification execution and fail-closed verdict
  evaluation for `thread` and `verification`.
  """
  @spec run_verification(Thread.t(), Verification.t(), keyword()) ::
          {:ok, Verification.t()} | {:error, term()}
  def run_verification(%Thread{} = thread, %Verification{} = verification, opts \\ []) do
    VerificationServer.run_verification(thread, verification, opts)
  end

  @doc """
  Stops an active verification process for `thread_id`.
  """
  @spec stop_verification(integer()) :: :ok | {:error, :not_running}
  def stop_verification(thread_id) do
    VerificationServer.stop_verification(thread_id)
  end

  @doc """
  Returns `true` if a verification server is active for `thread_id`.
  """
  @spec verification_active?(integer()) :: boolean()
  def verification_active?(thread_id) do
    VerificationServer.active?(thread_id)
  end

  @doc """
  Reads the JSON text of `verification`'s `evidence-plan.json`.
  """
  @spec read_verification_plan(Verification.t()) :: {:ok, String.t()} | {:error, term()}
  def read_verification_plan(%Verification{} = verification) do
    VerificationServer.read_plan_file(verification)
  end

  @doc """
  Validates and saves edited `evidence-plan.json` text for `verification`.
  """
  @spec save_verification_plan(Verification.t(), String.t(), keyword()) ::
          {:ok, Verification.t()} | {:error, term()}
  def save_verification_plan(%Verification{} = verification, json_text, opts \\ []) do
    VerificationServer.save_plan_file(verification, json_text, opts)
  end

  @doc """
  Resumes `verification`'s run with a crisp repair prompt listing failing gates.
  """
  @spec resume_from_verification_failure(Thread.t(), Verification.t(), keyword()) ::
          {:ok, Run.t()} | {:error, term()}
  def resume_from_verification_failure(
        %Thread{} = thread,
        %Verification{} = verification,
        opts \\ []
      ) do
    VerificationServer.resume_from_verification_failure(thread, verification, opts)
  end

  @doc """
  Computes a parsed diff summary and raw patch text for a finished or active `run`.
  """
  @spec diff_summary(Run.t()) ::
          {:ok, %{files: [diff_file()], raw: binary()}} | {:error, term()}
  def diff_summary(%Run{} = run) do
    GitPr.diff_summary(run)
  end

  defdelegate draft_summary(run), to: GitPr

  @doc """
  Returns read-only Git checkout and branch metadata for `run` (and optional `thread`).
  """
  @spec checkout_info(Run.t() | nil, Thread.t() | nil) :: GitPr.checkout_info()
  def checkout_info(run, thread \\ nil) do
    GitPr.checkout_info(run, thread)
  end

  @doc """
  Commits, pushes, and opens a GitHub pull request for `thread` and `run`.
  """
  @spec open_pr(Thread.t(), Run.t(), keyword()) ::
          {:ok, %{url: String.t(), number: integer() | nil, branch: String.t()}}
          | {:error, term()}
  def open_pr(%Thread{} = thread, %Run{} = run, opts \\ []) do
    GitPr.open_pr(thread, run, opts)
  end

  @doc """
  Idempotently reconciles orphaned `"working"`/`"starting"` runs and
  `"working"`/`"planning"` threads whose OTP processes are no longer active.
  """
  @spec reconcile_orphaned_runs(keyword()) :: {:ok, Reconciler.summary()}
  def reconcile_orphaned_runs(opts \\ []) do
    Reconciler.reconcile_orphaned_runs(opts)
  end

  @doc """
  Syncs GitHub PR merge/close status for `thread` via `gh pr view`.
  """
  @spec sync_pr_status(Thread.t(), keyword()) ::
          {:ok, :unchanged | {:updated, Thread.t()}} | {:error, term()}
  def sync_pr_status(%Thread{} = thread, opts \\ []) do
    GitPr.sync_pr_status(thread, opts)
  end

  @doc """
  Syncs GitHub PR status for all non-merged threads with PRs in `workspace_id`.
  """
  @spec sync_workspace_prs(integer(), keyword()) :: {:ok, map()}
  def sync_workspace_prs(workspace_id, opts \\ []) do
    GitPr.sync_workspace_prs(workspace_id, opts)
  end

  @doc """
  Formats a runtime error tuple or atom into a concise, user-facing message.
  """
  @spec format_error(term()) :: String.t()
  def format_error({:missing_api_key, message}) when is_binary(message), do: message

  def format_error(:missing_api_key) do
    "No OpenRouter API key found in local credentials, Pi settings, or environment. Open Accounts & Credentials to connect OpenRouter."
  end

  def format_error({:spec_not_ready, message}) when is_binary(message), do: message

  def format_error(:spec_not_ready) do
    "Generate a spec with Write spec or Fast spec (or create spec.md) before running Factory Harness. A thread description is input to planning, not a spec."
  end

  def format_error({:planning_in_progress, message}) when is_binary(message), do: message

  def format_error(:planning_in_progress) do
    "Wait for spec planning to finish (or stop it) before running Factory Harness."
  end

  def format_error(:unsupported_direct_model) do
    "Factory Harness cannot connect directly to SubQ. Choose an OpenRouter model for both Builder and Reviewer."
  end

  def format_error(:harness_not_found) do
    "Could not find the `factory-harness` executable on PATH, in ~/.local/bin, or via FACTORY_HARNESS_BIN."
  end

  def format_error(:spec_not_found), do: "Create spec.md before starting a run."

  def format_error(:not_a_spec_thread),
    do:
      "Only Spec threads can run Factory Harness. Use Create spec to spawn a linked Spec thread first."

  def format_error(:repo_not_found),
    do: "The configured repository directory was not found on disk."

  def format_error(:already_running), do: "A run is already active for this thread."
  def format_error(:not_running), do: "No active run is currently attached to this thread."

  def format_error(:run_starting),
    do: "The run is still starting. Your message was not sent."

  def format_error(:empty_message), do: "Write a message first."

  def format_error(:port_closed),
    do: "The run has stopped accepting messages. Your message was not sent."

  def format_error(:timeout),
    do: "The run did not confirm your message. Check the thread before sending it again."

  def format_error(:checkout_not_found), do: "Run checkout directory was not found on disk."
  def format_error(:run_dir_not_found), do: "Saved run directory was not found on disk."
  def format_error(:run_not_resumable), do: "This run cannot be resumed."
  def format_error(:invalid_run), do: "This run is not eligible for publishing a pull request."

  def format_error(:invalid_verification),
    do: "This verification record does not belong to this thread."

  def format_error(:plan_not_found), do: "Verification plan file was not found on disk."
  def format_error(:no_failures), do: "No failing verification gates were found to repair."

  def format_error(:missing_upstream),
    do: "No pushable Git origin remote is configured for this repository."

  def format_error(:no_changes), do: "There are no changes to commit for a pull request."
  def format_error(message) when is_binary(message), do: message
  def format_error(reason), do: inspect(reason)
end
