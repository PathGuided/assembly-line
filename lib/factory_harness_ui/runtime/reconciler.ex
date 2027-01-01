defmodule FactoryHarnessUi.Runtime.Reconciler do
  @moduledoc """
  Boot-time and on-demand reconciler for orphaned `"working"` / `"starting"`
  runs and `"working"` / `"planning"` threads left behind after a server restart.

  Safety checks before marking any run interrupted/errored:
  1. Check the launching server and harness PIDs before consulting old results.
     A resumed harness can be live before it appends its first event.
  2. Hydrate a terminal run_end after the latest run_start or resume, if present.

  Also kicks off a non-blocking async GitHub PR status sync on boot so threads
  whose PRs were merged or closed while the server was stopped reflect their
  true state without blocking startup.
  """

  use GenServer, restart: :temporary

  import Ecto.Query, warn: false

  require Logger

  alias FactoryHarnessUi.{Repo, Threads, Workspaces}
  alias FactoryHarnessUi.Runtime.{GitPr, InferenceLease, PlannerRunner, RunServer}
  alias FactoryHarnessUi.Threads.{Run, Thread}

  @restart_reason "Server restarted while run was in progress."
  @protected_thread_statuses ["merged", "pr_open", "closed"]

  @type summary :: %{
          runs_hydrated: non_neg_integer(),
          runs_reattached: non_neg_integer(),
          runs_skipped_live: non_neg_integer(),
          runs_blocked: non_neg_integer(),
          runs_errored: non_neg_integer(),
          threads_reconciled: non_neg_integer()
        }

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(opts) do
    {:ok, opts, {:continue, :reconcile_on_boot}}
  end

  @impl true
  def handle_continue(:reconcile_on_boot, opts) do
    try do
      _ = FactoryHarnessUi.FrozenData.Runtime.reconcile_orphans(opts)
      _ = FactoryHarnessUi.Qa.Runner.reconcile_orphans()
      {:ok, summary} = reconcile_orphaned_runs(opts)

      if summary.runs_hydrated > 0 or summary.runs_reattached > 0 or summary.runs_skipped_live > 0 or
           summary.runs_blocked > 0 or summary.runs_errored > 0 or summary.threads_reconciled > 0 do
        Logger.info(
          "Reconciled state on boot: runs_hydrated=#{summary.runs_hydrated} runs_reattached=#{summary.runs_reattached} runs_skipped_live=#{summary.runs_skipped_live} runs_blocked=#{summary.runs_blocked} runs_errored=#{summary.runs_errored} threads_reconciled=#{summary.threads_reconciled}"
        )
      end

      if Keyword.get(opts, :sync_prs_on_boot, true) do
        Task.start(fn -> sync_all_open_prs(opts) end)
      end
    rescue
      error ->
        Logger.warning("Boot reconciliation failed: #{Exception.message(error)}")
    end

    {:stop, :normal, opts}
  end

  @doc """
  Idempotently reconciles orphaned active runs and threads whose backing OTP
  processes (`RunServer` / `PlannerRunner`) are no longer running.

  Options:
  - `:pid_alive_fun` (`(pos_integer() -> boolean())`): overrides live OS PID
    detection for `<run_dir>.pid` / `harness.pid` checks (useful in tests).
  - `:reattach_live` (boolean): when `true` (default in `:dev`/`:prod`),
    re-attaches a detached `RunServer` to any live orphaned run without a
    terminal `run_end` in `events.jsonl`.
  - `:sync_prs` (boolean, default `false`): when `true`, also runs
    `GitPr.sync_pr_status/2` for open-PR threads.
  - Any options supported by `GitPr.sync_pr_status/2` (e.g. `:gh_cmd_fun`).
  """
  @spec reconcile_orphaned_runs(keyword()) :: {:ok, summary()}
  def reconcile_orphaned_runs(opts \\ []) do
    run_stats = reconcile_runs(opts)
    {threads_reconciled, thread_workspace_ids} = reconcile_threads(run_stats.live_thread_ids)

    changed_workspaces =
      (run_stats.workspace_ids ++ thread_workspace_ids)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    Enum.each(changed_workspaces, fn ws_id ->
      Workspaces.broadcast(ws_id, {:workspace_updated, ws_id})
    end)

    if Keyword.get(opts, :sync_prs, false) do
      sync_all_open_prs(opts)
    end

    {:ok,
     %{
       runs_hydrated: run_stats.hydrated,
       runs_reattached: run_stats.reattached,
       runs_skipped_live: run_stats.skipped_live,
       runs_blocked: run_stats.blocked,
       runs_errored: run_stats.errored,
       threads_reconciled: run_stats.threads_updated + threads_reconciled
     }}
  end

  @doc """
  Returns `true` when `run` has an isolated checkout directory and a saved
  `factory-harness` run directory containing resumable state (`events.jsonl`
  with content or a saved `files-*.bundle`), and is not explicitly marked
  `resumable: false`.
  """
  @spec resumable_saved_run?(Run.t()) :: boolean()
  def resumable_saved_run?(%Run{checkout_dir: checkout_dir, run_dir: run_dir, result_json: res}) do
    not (is_map(res) and res["resumable"] == false) and
      is_binary(checkout_dir) and checkout_dir != "" and File.dir?(checkout_dir) and
      is_binary(run_dir) and run_dir != "" and File.dir?(run_dir) and
      has_saved_run_state?(run_dir)
  end

  @doc false
  @spec read_latest_run_end(String.t() | nil) :: {:ok, map(), String.t() | nil} | :none
  def read_latest_run_end(run_dir) do
    case read_latest_run_end_with_seq(run_dir) do
      {:ok, result, start_commit, _run_end_seq, _max_seq} -> {:ok, result, start_commit}
      :none -> :none
    end
  end

  @doc false
  @spec read_latest_run_end_with_seq(String.t() | nil) ::
          {:ok, map(), String.t() | nil, integer() | nil, integer() | nil} | :none
  def read_latest_run_end_with_seq(run_dir) do
    case read_completion(run_dir, nil) do
      {:ok, result, commit, end_seq, max_seq, _events} -> {:ok, result, commit, end_seq, max_seq}
      :none -> :none
    end
  end

  # Collect only unseen events from the final attempt, from the same snapshot
  # as the terminal result. A nil cursor keeps legacy hydration result-only.
  defp read_completion(run_dir, cursor) when is_binary(run_dir) and run_dir != "" do
    events_path = Path.join(run_dir, "events.jsonl")

    if File.regular?(events_path) do
      try do
        {latest_result, start_commit, latest_verdict, run_end_seq, max_seq, events} =
          events_path
          |> File.stream!()
          |> Enum.reduce({nil, nil, nil, nil, nil, []}, fn raw_line,
                                                           {res_acc, commit_acc, verdict_acc,
                                                            end_seq_acc, max_seq_acc, pending} ->
            trimmed = String.trim(raw_line)

            if trimmed == "" do
              {res_acc, commit_acc, verdict_acc, end_seq_acc, max_seq_acc, pending}
            else
              case Jason.decode(trimmed) do
                {:ok, %{} = ev} ->
                  next_max_seq =
                    case ev["seq"] do
                      seq when is_integer(seq) ->
                        if is_integer(max_seq_acc), do: max(max_seq_acc, seq), else: seq

                      _ ->
                        max_seq_acc
                    end

                  pending =
                    if is_integer(cursor) and is_integer(ev["seq"]) and ev["seq"] > cursor and
                         ev["type"] != "run_end" do
                      [ev | pending]
                    else
                      pending
                    end

                  case ev do
                    %{"type" => "run_start"} ->
                      {nil, non_blank_or_nil(ev["start_commit"]) || commit_acc, nil, nil,
                       next_max_seq, []}

                    %{"type" => "resume"} ->
                      {nil, commit_acc, nil, nil, next_max_seq, []}

                    %{"type" => "review_start"} ->
                      {res_acc, commit_acc, nil, end_seq_acc, next_max_seq, pending}

                    %{"type" => "review_end", "verdict" => verdict} when is_binary(verdict) ->
                      {res_acc, commit_acc, verdict, end_seq_acc, next_max_seq, pending}

                    %{"type" => "run_end", "result" => %{} = result} ->
                      end_seq = if is_integer(ev["seq"]), do: ev["seq"], else: nil
                      {result, commit_acc, verdict_acc, end_seq, next_max_seq, pending}

                    _ ->
                      {res_acc, commit_acc, verdict_acc, end_seq_acc, next_max_seq, pending}
                  end

                _ ->
                  {res_acc, commit_acc, verdict_acc, end_seq_acc, max_seq_acc, pending}
              end
            end
          end)

        case latest_result do
          %{} = result ->
            result =
              if latest_verdict && is_nil(result["verdict"]),
                do: Map.put(result, "verdict", latest_verdict),
                else: result

            {:ok, result, start_commit, run_end_seq, max_seq, Enum.reverse(events)}

          nil ->
            :none
        end
      rescue
        _ -> :none
      end
    else
      :none
    end
  end

  defp read_completion(_, _), do: :none

  @doc false
  @spec live_harness_pid?(Run.t(), keyword()) :: boolean()
  def live_harness_pid?(run, opts \\ [])

  def live_harness_pid?(%Run{run_dir: run_dir}, opts)
      when is_binary(run_dir) and run_dir != "" do
    # Check in handoff order: launch marker first, then sidecar <run_dir>.pid
    # and legacy <run_dir>/harness.pid.
    live_pid_file?(RunServer.launch_pid_path(run_dir), &launch_owner_alive?/1) or
      RunServer.find_live_pid(run_dir, opts) != :error
  end

  def live_harness_pid?(_, _), do: false

  defp live_pid_file?(path, alive?) do
    with {:ok, raw} <- File.read(path),
         {pid, ""} when pid > 0 <- Integer.parse(String.trim(raw)) do
      alive?.(pid) == true
    else
      _ -> false
    end
  rescue
    _ -> false
  end

  defp launch_owner_alive?(pid) do
    Integer.to_string(pid) == System.pid() or
      match?({_, 0}, System.cmd("kill", ["-0", Integer.to_string(pid)], stderr_to_stdout: true))
  end

  defp has_saved_run_state?(run_dir) do
    events_path = Path.join(run_dir, "events.jsonl")

    events_non_empty? =
      case File.stat(events_path) do
        {:ok, %File.Stat{type: :regular, size: size}} when size > 0 -> true
        _ -> false
      end

    events_non_empty? or has_bundle_file?(run_dir)
  end

  defp has_bundle_file?(run_dir) do
    case File.ls(run_dir) do
      {:ok, entries} ->
        Enum.any?(entries, fn name ->
          String.starts_with?(name, "files-") and String.ends_with?(name, ".bundle") and
            File.regular?(Path.join(run_dir, name))
        end)

      _ ->
        false
    end
  end

  defp reconcile_runs(opts) do
    reattach_live? =
      Keyword.get(
        opts,
        :reattach_live,
        Application.get_env(:factory_harness_ui, :reattach_live_on_reconcile, true)
      )

    orphans =
      from(r in Run,
        where: r.status in ["working", "starting", "waiting_decision"],
        preload: [:thread]
      )
      |> Repo.all()
      |> Enum.reject(fn run -> RunServer.active?(run.thread_id) end)

    {live, stopped} = Enum.split_with(orphans, &live_harness_pid?(&1, opts))

    initial = %{
      hydrated: 0,
      reattached: 0,
      skipped_live: 0,
      blocked: 0,
      errored: 0,
      threads_updated: 0,
      workspace_ids: [],
      live_thread_ids: MapSet.new()
    }

    after_live =
      Enum.reduce(live, initial, fn run, acc ->
        ws_id = run.thread && run.thread.workspace_id
        acc = %{acc | live_thread_ids: MapSet.put(acc.live_thread_ids, run.thread_id)}

        if reattach_live? and run.thread != nil and not RunServer.active?(run.thread_id) and
             read_latest_run_end(run.run_dir) == :none do
          _ = InferenceLease.rehydrate(run)

          case RunServer.find_live_pid(run.run_dir, opts) do
            {:ok, os_pid} ->
              attach_opts =
                opts
                |> Keyword.put(:os_pid, os_pid)
                |> Keyword.put(:rebind_egress_port, run.egress_proxy_port)

              case RunServer.attach_run(run.thread, run, attach_opts) do
                {:ok, _} ->
                  %{
                    acc
                    | reattached: acc.reattached + 1,
                      workspace_ids: [ws_id | acc.workspace_ids]
                  }

                {:error, _} ->
                  %{acc | skipped_live: acc.skipped_live + 1}
              end

            :error ->
              %{acc | skipped_live: acc.skipped_live + 1}
          end
        else
          %{acc | skipped_live: acc.skipped_live + 1}
        end
      end)

    Enum.reduce(stopped, after_live, fn run, acc ->
      ws_id = run.thread && run.thread.workspace_id

      cursor =
        if (is_integer(run.last_event_seq) and run.last_event_seq > 0) or
             (is_binary(run.run_dir) and File.regular?(RunServer.sidecar_pid_path(run.run_dir))),
           do: run.last_event_seq

      case read_completion(run.run_dir, cursor) do
        {:ok, _, _, seq, _, _}
        when run.status == "waiting_decision" and
               (not is_integer(seq) or seq <= run.last_event_seq) ->
          acc

        {:ok, result, start_commit, run_end_seq, max_seq, events} ->
          [result, start_commit, events] =
            RunServer.redact_recovered_event(
              [result, start_commit, events],
              Keyword.put(opts, :workspace_id, ws_id)
            )

          live_thread? = MapSet.member?(acc.live_thread_ids, run.thread_id)

          case hydrate_completed_run(
                 run,
                 result,
                 start_commit,
                 run_end_seq,
                 max_seq,
                 events,
                 live_thread?
               ) do
            {:ok, thread_changed?} ->
              _ = InferenceLease.revoke_run(run.id)

              %{
                acc
                | hydrated: acc.hydrated + 1,
                  threads_updated: acc.threads_updated + if(thread_changed?, do: 1, else: 0),
                  workspace_ids: [ws_id | acc.workspace_ids]
              }

            {:error, _} ->
              acc
          end

        :none when run.status == "waiting_decision" ->
          acc

        :none ->
          case persist_if_current(run, fn -> {:ok, mark_interrupted_run(run, ws_id, acc)} end) do
            {:ok, stats} ->
              _ = InferenceLease.revoke_run(run.id)
              stats

            {:error, _} ->
              acc
          end
      end
    end)
  end

  # Another boot or the live server can finish a run while we inspect its
  # files. Serialize the status check and writes, including the result message.
  defp persist_if_current(run, persist) do
    Threads.without_broadcasts(fn ->
      Repo.transact(
        fn ->
          case Threads.get_run(run.id) do
            %Run{} = current
            when current.status == run.status and current.updated_at == run.updated_at and
                   current.last_event_seq == run.last_event_seq ->
              persist.()

            _ ->
              {:error, :stale_run}
          end
        end,
        mode: :immediate
      )
    end)
    |> tap(fn
      {:ok, _} ->
        RunServer.remove_pid_file(run.run_dir)
        Threads.broadcast_thread_updated(run.thread)

      _ ->
        :ok
    end)
  end

  defp hydrate_completed_run(
         %Run{} = run,
         result,
         start_commit,
         run_end_seq,
         max_seq,
         events,
         live_thread?
       ) do
    outcome = result["outcome"] || "error"
    {run_status, thread_status} = RunServer.map_outcome_statuses(outcome)

    existing_commit =
      start_commit ||
        (is_map(run.result_json) && non_blank_or_nil(run.result_json["start_commit"]))

    result_with_commit =
      if is_binary(existing_commit) and not Map.has_key?(result, "start_commit") do
        Map.put(result, "start_commit", existing_commit)
      else
        result
      end

    error_message =
      cond do
        outcome == "finished" -> nil
        run_status in ["error", "blocked"] -> non_blank_or_nil(result["reason"])
        true -> nil
      end

    prev_seq = run.last_event_seq || 0
    next_seq = if is_integer(max_seq), do: max(prev_seq, max_seq), else: prev_seq

    attrs = %{
      status: run_status,
      result_json: result_with_commit,
      error_message: error_message,
      last_event_seq: next_seq
    }

    # Keep Git operations outside the SQLite writer lock.
    diff_stats = compute_diff_stats(%{run | result_json: result_with_commit})

    persist_if_current(run, fn ->
      run = RunServer.replay_before_completion(run, events)
      cost_usd = coerce_float(result["total_cost_usd"] || result["cost_usd"] || run.cost_usd)

      decision_json =
        if outcome == "needs-decision" do
          run.decision_json || result["decision"]
        else
          nil
        end

      attrs = Map.merge(attrs, %{decision_json: decision_json, cost_usd: cost_usd})

      with {:ok, updated_run} <- Threads.update_run(run, attrs) do
        thread = Threads.get_thread(run.thread_id)

        thread_changed? =
          if thread && not live_thread? &&
               match?(%Run{id: id} when id == run.id, Threads.latest_run(thread.id)) &&
               thread.status not in @protected_thread_statuses &&
               thread.status != thread_status &&
               not RunServer.active?(thread.id) &&
               not PlannerRunner.active?(thread.id) do
            _ = PlannerRunner.recover_interrupted(thread.id, thread_status)

            case Threads.update_thread_status(thread, thread_status) do
              {:ok, _} -> true
              {:error, _} -> false
            end
          else
            false
          end

        if thread do
          maybe_insert_hydrated_result_message(
            thread,
            updated_run,
            prev_seq,
            run_end_seq,
            outcome,
            result,
            diff_stats
          )
        end

        {:ok, thread_changed?}
      end
    end)
  end

  defp maybe_insert_hydrated_result_message(
         thread,
         run,
         prev_seq,
         run_end_seq,
         outcome,
         result,
         diff_stats
       ) do
    already_ingested_seq? = is_integer(run_end_seq) and run_end_seq <= prev_seq

    # Resumes reuse the run ID. Only a result after the last resume
    # represents this attempt and can serve as its action snapshot.
    last_boundary =
      thread.id
      |> Threads.list_messages()
      |> Enum.reverse()
      |> Enum.find(fn msg ->
        msg.metadata["run_id"] == run.id and
          (msg.kind == "result" or msg.metadata["phase"] == "resume")
      end)

    unless already_ingested_seq? or match?(%{kind: "result"}, last_boundary) do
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
            "cost_usd" => run.cost_usd,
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
            "deletions" => total_deletions,
            "hydrated" => true
          }
        })
    end

    :ok
  end

  defp mark_interrupted_run(run, ws_id, acc) do
    if resumable_saved_run?(run) do
      existing = if is_map(run.result_json), do: run.result_json, else: %{}

      merged_result =
        Map.merge(existing, %{
          "outcome" => "interrupted",
          "reason" => @restart_reason,
          "resumable" => true
        })

      case Threads.update_run(run, %{
             status: "blocked",
             error_message: @restart_reason,
             result_json: merged_result
           }) do
        {:ok, _updated} ->
          %{acc | blocked: acc.blocked + 1, workspace_ids: [ws_id | acc.workspace_ids]}

        {:error, _} ->
          acc
      end
    else
      case Threads.update_run(run, %{
             status: "error",
             error_message: @restart_reason
           }) do
        {:ok, _updated} ->
          %{acc | errored: acc.errored + 1, workspace_ids: [ws_id | acc.workspace_ids]}

        {:error, _} ->
          acc
      end
    end
  end

  defp reconcile_threads(live_thread_ids) do
    orphans =
      from(t in Thread, where: t.status in ["working", "planning"])
      |> Repo.all()
      |> Enum.reject(fn thread ->
        MapSet.member?(live_thread_ids, thread.id) or
          RunServer.active?(thread.id) or
          PlannerRunner.active?(thread.id)
      end)

    Enum.reduce(orphans, {0, []}, fn thread, {count, ws_ids} ->
      next_status = derive_reconciled_thread_status(thread)

      if next_status == thread.status do
        {count, ws_ids}
      else
        result =
          if thread.status == "planning" do
            PlannerRunner.recover_interrupted(thread.id, next_status)
          else
            _ = PlannerRunner.recover_interrupted(thread.id, next_status)
            with {:ok, _} <- Threads.update_thread_status(thread, next_status), do: :ok
          end

        case result do
          :ok -> {count + 1, [thread.workspace_id | ws_ids]}
          {:error, _} -> {count, ws_ids}
        end
      end
    end)
  end

  defp derive_reconciled_thread_status(%Thread{} = thread) do
    cond do
      is_integer(thread.pr_number) or non_blank?(thread.pr_url) ->
        "pr_open"

      true ->
        case Threads.latest_run(thread.id) do
          %Run{status: status} when status in ["working", "starting"] -> thread.status
          %Run{status: "blocked"} -> "blocked"
          %Run{status: "finished"} -> "review"
          %Run{status: "error"} -> "blocked"
          %Run{status: "cancelled"} -> "blocked"
          %Run{status: "waiting_decision"} -> "waiting_decision"
          _ -> "draft"
        end
    end
  end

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
        1 -> "1 file changed (+#{adds} / -#{dels})"
        n -> "#{n} files changed (+#{adds} / -#{dels})"
      end

    detail = non_blank_or_nil(result["report"]) || non_blank_or_nil(result["reason"])

    [headline, diff_line, detail]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  defp builder_author(model) when is_binary(model) and model != "" do
    model |> String.split("/") |> List.last()
  end

  defp builder_author(_), do: "Builder"

  defp coerce_float(val) when is_float(val) and val >= 0.0, do: val
  defp coerce_float(val) when is_integer(val) and val >= 0, do: val * 1.0

  defp coerce_float(val) when is_binary(val) do
    case Float.parse(val) do
      {f, _} when f >= 0.0 -> f
      _ -> 0.0
    end
  end

  defp coerce_float(_), do: 0.0

  defp sync_all_open_prs(opts) do
    Workspaces.list_workspaces()
    |> Enum.each(fn ws ->
      _ = GitPr.sync_workspace_prs(ws.id, opts)
    end)

    :ok
  end

  defp non_blank?(val) when is_binary(val), do: String.trim(val) != ""
  defp non_blank?(_), do: false

  defp non_blank_or_nil(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp non_blank_or_nil(_), do: nil
end
