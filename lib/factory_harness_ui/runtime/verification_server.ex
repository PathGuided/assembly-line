defmodule FactoryHarnessUi.Runtime.VerificationServer do
  @moduledoc """
  Supervised GenServer managing Post-Review Verification Planning:

  - **Stage 1 (`plan_verification/3`)**: Answers Q1 (*"What needs to be verified
    before merging?"*) via `verification-plan scan --scaffold` + `contract`
    (with optional non-blocking `UtilityModel` risk summary enrichment),
    persists `evidence-plan.json` under `<run_dir>/verification/`, and posts a
    `"verification"` channel message.
  - **Stage 2 (`run_verification/3`)**: Answers Q2 (*"Is it safe to merge now?"*)
    by executing merge gates gate-by-gate against a clean snapshot of
    `run.checkout_dir` (never mutating `run.checkout_dir` or the user's repo),
    streaming per-gate progress live into `verdict_json["gates"]`, signing
    receipts with app-managed Ed25519 keys (`FactoryHarnessUi.VerificationKeys`),
    and computing a fail-closed `SAFE` / `UNSAFE` / `INCOMPLETE` verdict.

  Lives under `FactoryHarnessUi.RunSupervisor` and registers in
  `FactoryHarnessUi.RunRegistry` as `{:verification, thread_id}` so switching
  threads never interrupts verification.
  """

  use GenServer, restart: :temporary

  require Logger

  alias FactoryHarnessUi.{
    FrozenData,
    Journeys,
    LocalEnv,
    Qa,
    SpecFiles,
    Threads,
    UtilityModel,
    VerificationKeys,
    Workspaces
  }

  alias FactoryHarnessUi.Runtime.{GitPr, RunServer}
  alias FactoryHarnessUi.Threads.{Message, Run, Thread, Verification}

  @registry FactoryHarnessUi.RunRegistry
  @supervisor FactoryHarnessUi.RunSupervisor
  @max_failure_excerpt_bytes 1_500

  defstruct [
    :thread,
    :run,
    :verification,
    :stage,
    :opts,
    :worker_pid,
    :worker_ref,
    cancelled: false
  ]

  # --- Public API ---

  @doc """
  Starts Stage 1 (Q1 verification plan derivation) for a completed Spec `run`.
  Returns `{:ok, verification}` immediately while planning executes asynchronously.
  """
  @spec plan_verification(Thread.t(), Run.t(), keyword()) ::
          {:ok, Verification.t()} | {:error, term()}
  def plan_verification(%Thread{} = thread, %Run{} = run, opts \\ []) do
    with_plan_lock(thread.id, fn -> do_plan_verification(thread, run, opts) end)
  end

  defp do_plan_verification(thread, run, opts) do
    with :ok <- validate_spec_thread(thread),
         :ok <- validate_run_belongs(thread, run),
         :ok <- validate_run_dirs(run),
         :ok <- ensure_not_running(thread.id) do
      verification_dir = Path.join([run.run_dir, "verification", Ecto.UUID.generate()])
      plan_path = Path.join(verification_dir, "evidence-plan.json")
      receipts_dir = Path.join(verification_dir, "receipts")
      now = utc_now_sec()

      with {:ok, verification} <-
             Threads.create_verification(thread, %{
               run_id: run.id,
               status: "planning",
               plan_path: plan_path,
               receipts_dir: receipts_dir,
               started_at: now
             }) do
        _ = upsert_verification_message(thread, verification)

        case DynamicSupervisor.start_child(
               @supervisor,
               {__MODULE__, {:plan, thread, run, verification, opts}}
             ) do
          {:ok, _pid} ->
            {:ok, Threads.get_verification(verification.id) || verification}

          {:error, {:already_started, _pid}} ->
            {:error, :already_running}

          {:error, reason} ->
            _ =
              Threads.update_verification(verification, %{
                status: "error",
                error_message: "Failed to start VerificationServer: #{inspect(reason)}",
                finished_at: utc_now_sec()
              })

            {:error, reason}
        end
      end
    end
  end

  @doc """
  Starts Stage 2 (Q2 signed local execution & fail-closed verdict) for a
  planned (or previously executed) `verification`.
  """
  @spec run_verification(Thread.t(), Verification.t(), keyword()) ::
          {:ok, Verification.t()} | {:error, term()}
  def run_verification(%Thread{} = thread, %Verification{} = verification, opts \\ []) do
    with_plan_lock(thread.id, fn -> do_run_verification(thread, verification, opts) end)
  end

  defp do_run_verification(thread, verification, opts) do
    with :ok <- validate_spec_thread(thread),
         :ok <- validate_verification_belongs(thread, verification),
         :ok <- ensure_not_running(thread.id),
         %Verification{} = verification <-
           Threads.get_verification(verification.id) || {:error, :plan_not_found},
         %Run{} = run <- Threads.get_run(verification.run_id) || {:error, :run_not_found},
         :ok <- validate_run_dirs(run),
         {:ok, plan_map} <- load_plan_for_execution(verification) do
      now = utc_now_sec()
      initial_gates = build_initial_gate_rows(plan_map)

      with {:ok, running} <-
             Threads.update_verification(verification, %{
               status: "running",
               summary_markdown: nil,
               plan_json: plan_map,
               verdict_json: %{
                 "verdict" => nil,
                 "gates" => initial_gates,
                 "blockers" => []
               },
               error_message: nil,
               started_at: now,
               finished_at: nil
             }) do
        _ = upsert_verification_message(thread, running)

        case DynamicSupervisor.start_child(
               @supervisor,
               {__MODULE__, {:run, thread, run, running, opts}}
             ) do
          {:ok, _pid} ->
            {:ok, Threads.get_verification(running.id) || running}

          {:error, {:already_started, _pid}} ->
            {:error, :already_running}

          {:error, reason} ->
            _ =
              Threads.update_verification(running, %{
                status: "error",
                error_message: "Failed to start VerificationServer: #{inspect(reason)}",
                finished_at: utc_now_sec()
              })

            {:error, reason}
        end
      end
    end
  end

  @doc """
  Stops an active Stage 1 or Stage 2 verification process for `thread_id`.
  """
  @spec stop_verification(integer()) :: :ok | {:error, :not_running}
  def stop_verification(thread_id) do
    case lookup(thread_id) do
      {:ok, pid} ->
        try do
          GenServer.call(pid, :stop, 5_000)
        catch
          :exit, _ -> :ok
        end

      :error ->
        {:error, :not_running}
    end
  end

  @doc """
  Returns `true` if a verification server is actively running for `thread_id`.
  """
  @spec active?(integer()) :: boolean()
  def active?(thread_id) do
    case lookup(thread_id) do
      {:ok, pid} -> Process.alive?(pid)
      :error -> false
    end
  end

  @doc """
  Safely reads the JSON text of `verification.plan_path` (falling back to
  pretty-printed `verification.plan_json` when the file is absent).
  """
  @spec read_plan_file(Verification.t()) :: {:ok, String.t()} | {:error, term()}
  def read_plan_file(%Verification{plan_path: path, plan_json: plan_json}) do
    cond do
      is_binary(path) and path != "" and File.regular?(path) ->
        File.read(path)

      is_map(plan_json) ->
        {:ok, Jason.encode!(plan_json, pretty: true) <> "\n"}

      true ->
        {:error, :plan_not_found}
    end
  end

  @doc """
  Validates and saves edited `evidence-plan.json` text for `verification`,
  atomically updating `verification.plan_path` and `verification.plan_json`.
  """
  @spec save_plan_file(Verification.t(), String.t(), keyword()) ::
          {:ok, Verification.t()} | {:error, term()}
  def save_plan_file(%Verification{} = verification, json_text, opts \\ [])
      when is_binary(json_text) do
    with_plan_lock(verification.thread_id, fn ->
      do_save_plan_file(verification, json_text, opts)
    end)
  end

  defp do_save_plan_file(verification, json_text, opts) do
    with :ok <- ensure_not_running(verification.thread_id),
         %Verification{} = verification <-
           Threads.get_verification(verification.id) || {:error, :plan_not_found},
         {:ok, decoded} <- decode_plan_json(json_text),
         :ok <- validate_plan_structure(decoded),
         path when is_binary(path) and path != "" <-
           verification.plan_path || {:error, :plan_path_missing},
         :ok <- validate_plan_with_cli(decoded, opts),
         :ok <- write_json_atomic(path, decoded) do
      with {:ok, updated} <-
             Threads.update_verification(verification, %{
               status: "planned",
               plan_json: decoded,
               verdict_json: nil,
               summary_markdown: nil,
               finished_at: nil,
               error_message: nil
             }) do
        if thread = Threads.get_thread(updated.thread_id) do
          _ = upsert_verification_message(thread, updated)
        end

        {:ok, updated}
      end
    end
  end

  @doc """
  Formats a crisp, actionable repair instruction listing every failing gate in
  `verification` and resumes `run` via `RunServer.resume_run/3`.
  """
  @spec resume_from_verification_failure(Thread.t(), Verification.t(), keyword()) ::
          {:ok, Run.t()} | {:error, term()}
  def resume_from_verification_failure(
        %Thread{} = thread,
        %Verification{} = verification,
        opts \\ []
      ) do
    with :ok <- validate_spec_thread(thread),
         :ok <- validate_verification_belongs(thread, verification),
         %Run{} = run <- Threads.get_run(verification.run_id) || {:error, :run_not_found},
         {:ok, repair_prompt} <- build_repair_prompt(verification) do
      # Let RunServer persist the transition only after its preflight succeeds.
      resumable_run = for_repair(run)
      RunServer.resume_run(thread, resumable_run, Keyword.put(opts, :message, repair_prompt))
    end
  end

  @doc """
  Builds a crisp Markdown repair prompt for all failing gates / blockers in
  `verification`. Returns `{:error, :no_failures}` if no failing gates or
  blockers exist.
  """
  @spec build_repair_prompt(Verification.t()) :: {:ok, String.t()} | {:error, :no_failures}
  def build_repair_prompt(%Verification{verdict_json: verdict_json}) when is_map(verdict_json) do
    gates = Map.get(verdict_json, "gates", [])
    failing_gates = Enum.filter(gates, &(&1["status"] == "failed"))
    blockers = Map.get(verdict_json, "blockers", [])

    cond do
      failing_gates != [] ->
        gate_sections =
          Enum.map_join(failing_gates, "\n\n", fn g ->
            exit_part = if is_integer(g["exit_code"]), do: " (exit #{g["exit_code"]})", else: ""

            lines =
              [
                "### #{g["id"]}: #{g["title"] || "Verification gate"}#{exit_part}",
                if(non_blank?(g["command"]), do: "- Command: `#{g["command"]}`"),
                if(non_blank?(g["proof"]), do: "- Proof: #{g["proof"]}"),
                if(non_blank?(g["output_tail"]),
                  do: "- Output tail:\n```\n#{g["output_tail"]}\n```"
                )
              ]
              |> Enum.reject(&is_nil/1)

            Enum.join(lines, "\n")
          end)

        {:ok,
         """
         Local post-review verification returned UNSAFE. Fix the failing verification gate(s) below and re-run the failing command(s) until they pass cleanly:

         #{gate_sections}
         """
         |> String.trim()}

      blockers != [] ->
        blocker_lines =
          Enum.map_join(blockers, "\n", fn b ->
            gate_prefix = if non_blank?(b["gateId"]), do: "#{b["gateId"]} ", else: ""
            "- [#{b["code"] || "blocker"}] #{gate_prefix}#{b["message"]}"
          end)

        {:ok,
         """
         Local post-review verification blocked merge with the following blocker(s). Resolve them and verify cleanly:

         #{blocker_lines}
         """
         |> String.trim()}

      true ->
        {:error, :no_failures}
    end
  end

  def build_repair_prompt(_), do: {:error, :no_failures}

  @doc """
  Formats a completed verification (`safe`, `unsafe`, `incomplete`) into a
  concise `## Verification Evidence` Markdown section for PR bodies.
  Returns `nil` if the verification is not completed.
  """
  @spec format_verification_markdown(Verification.t() | nil) :: String.t() | nil
  def format_verification_markdown(%Verification{status: status} = verification)
      when status in ["safe", "unsafe", "incomplete"] do
    cond do
      is_binary(verification.summary_markdown) and
          String.trim(verification.summary_markdown) != "" ->
        trimmed = String.trim(verification.summary_markdown)

        if String.starts_with?(trimmed, "## Verification Evidence") do
          trimmed
        else
          "## Verification Evidence\n\n" <> trimmed
        end

      is_map(verification.verdict_json) ->
        "## Verification Evidence\n\n" <>
          build_summary_markdown(verification.verdict_json, verification.plan_json)

      true ->
        nil
    end
  end

  def format_verification_markdown(_), do: nil

  # --- GenServer callbacks ---

  def start_link({stage, %Thread{} = thread, %Run{} = run, %Verification{} = verification, opts})
      when stage in [:plan, :run] do
    GenServer.start_link(
      __MODULE__,
      {stage, thread, run, verification, opts},
      name: via_tuple(thread.id)
    )
  end

  @impl true
  def init({stage, thread, run, verification, opts}) do
    state = %__MODULE__{
      thread: thread,
      run: run,
      verification: verification,
      stage: stage,
      opts: opts
    }

    {:ok, state, {:continue, :start_worker}}
  end

  @impl true
  def handle_continue(:start_worker, state) do
    parent = self()

    {worker_pid, worker_ref} =
      spawn_monitor(fn ->
        result =
          try do
            case state.stage do
              :plan -> execute_stage_1(state.thread, state.run, state.verification, state.opts)
              :run -> execute_stage_2(state.thread, state.run, state.verification, state.opts)
            end
          rescue
            e -> {:error, Exception.message(e)}
          catch
            kind, reason -> {:error, {kind, reason}}
          end

        send(parent, {:verification_worker_done, result})
      end)

    {:noreply, %{state | worker_pid: worker_pid, worker_ref: worker_ref}}
  end

  @impl true
  def handle_call(:stop, _from, state) do
    kill_worker(state)
    state = %{state | cancelled: true, worker_pid: nil, worker_ref: nil}

    if current = Threads.get_verification(state.verification.id) do
      next_status =
        if state.stage == :run and is_map(current.plan_json), do: "planned", else: "error"

      case Threads.update_verification(current, %{
             status: next_status,
             error_message: "Verification stopped by user.",
             finished_at: utc_now_sec()
           }) do
        {:ok, updated} -> _ = upsert_verification_message(state.thread, updated)
        _ -> :ok
      end
    end

    {:stop, :normal, :ok, state}
  end

  @impl true
  def handle_info({:verification_worker_done, result}, state) do
    if is_reference(state.worker_ref), do: Process.demonitor(state.worker_ref, [:flush])

    case result do
      {:error, reason} -> mark_worker_error(state, reason)
      _ -> :ok
    end

    {:stop, :normal, %{state | worker_pid: nil, worker_ref: nil}}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{worker_ref: ref} = state) do
    unless state.cancelled, do: mark_worker_error(state, reason)
    {:stop, :normal, %{state | worker_pid: nil, worker_ref: nil}}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  defp mark_worker_error(state, reason) do
    case Threads.get_verification(state.verification.id) do
      %Verification{status: status} = current when status in ["planning", "running"] ->
        finalize_error(
          state.thread,
          current,
          format_cli_error("Verification worker failed", reason)
        )

      _ ->
        :ok
    end
  end

  @impl true
  def terminate(_reason, state) do
    kill_worker(state)
    if state.stage == :run, do: File.rm_rf(snapshot_path(state.verification))
    Registry.unregister(@registry, {:verification, state.thread.id})
    Threads.broadcast_thread_updated(state.thread)
    :ok
  end

  defp kill_worker(%{worker_pid: pid, worker_ref: ref}) do
    if is_pid(pid) and Process.alive?(pid), do: Process.exit(pid, :kill)
    if is_reference(ref), do: Process.demonitor(ref, [:flush])
    :ok
  end

  # --- Stage 1: Q1 Verification Plan Derivation ---

  defp execute_stage_1(thread, run, verification, opts) do
    case resolve_cli(opts) do
      {:error, :not_found} ->
        finalize_unavailable(
          thread,
          verification,
          "Local verification-planning CLI or Node.js runtime was not found. You can still open a pull request directly."
        )

      {:ok, cli} ->
        File.mkdir_p!(Path.dirname(verification.plan_path))
        File.mkdir_p!(verification.receipts_dir)

        base_ref = resolve_base_ref(run)
        spec_path = resolve_spec_path_if_ready(thread)

        scan_args =
          [
            "scan",
            run.checkout_dir,
            "--working-tree",
            "--scaffold",
            verification.plan_path,
            "--json"
          ]
          |> maybe_append_flag("--base", base_ref)
          |> maybe_append_flag("--spec", spec_path)

        with {:ok, scan_json} <- run_cli_json(cli, scan_args, opts),
             {:ok, plan_json} <- read_scaffolded_plan(verification.plan_path, scan_json) do
          contract_args =
            ["contract", run.checkout_dir, "--working-tree", "--json"]
            |> maybe_append_flag("--base", base_ref)
            |> maybe_append_flag("--spec", spec_path)

          contract_json =
            case run_cli_json(cli, contract_args, opts) do
              {:ok, %{} = contract} -> contract
              _ -> fallback_contract_from_scan(scan_json)
            end

          contract_json =
            maybe_enrich_with_utility_model(thread, run, plan_json, contract_json, opts)

          {:ok, updated} =
            Threads.update_verification(verification, %{
              status: "planned",
              plan_json: plan_json,
              contract_json: contract_json,
              error_message: nil,
              finished_at: utc_now_sec()
            })

          _ = upsert_verification_message(thread, updated)
          {:ok, updated}
        else
          {:error, reason} ->
            finalize_error(
              thread,
              verification,
              format_cli_error("Verification planning failed", reason)
            )
        end
    end
  end

  defp maybe_enrich_with_utility_model(thread, run, plan_json, contract_json, opts) do
    if Keyword.get(opts, :enrich_with_ai, true) == false do
      contract_json
    else
      try do
        workspace = Keyword.get(opts, :workspace) || Workspaces.get_workspace(thread.workspace_id)

        gates_summary =
          (plan_json["gates"] || [])
          |> Enum.map_join("\n", fn g ->
            "- #{g["id"]} [#{g["phase"]}/#{g["type"]}]: #{g["title"]} (`#{g["command"]}`)"
          end)

        spec_excerpt =
          case SpecFiles.read_file(thread, "spec.md") do
            {:ok, text} -> String.slice(String.trim(text), 0, 2_000)
            _ -> ""
          end

        diff_files =
          case GitPr.draft_summary(run) do
            {:ok, %{files: files}} -> Enum.map_join(files, ", ", & &1.path)
            _ -> ""
          end

        sys =
          "You write a crisp 2-3 sentence plain-English merge risk summary for a code verification plan. Be concrete, cite real changed files or gates, and return plain text only."

        usr =
          """
          Thread: #{thread.title}
          Changed files: #{diff_files}
          Gates:
          #{gates_summary}
          Spec excerpt:
          #{spec_excerpt}
          """
          |> String.trim()

        case UtilityModel.complete(workspace, sys, usr, Keyword.put_new(opts, :max_tokens, 260)) do
          {:ok, %{content: notes, model: model}} when is_binary(notes) and notes != "" ->
            contract_json
            |> Map.put("ai_notes", String.trim(notes))
            |> Map.put("ai_notes_model", model)

          _ ->
            contract_json
        end
      rescue
        _ -> contract_json
      catch
        _, _ -> contract_json
      end
    end
  end

  # --- Stage 2: Q2 Local Signed Execution & Verdict ---

  defp execute_stage_2(thread, run, verification, opts) do
    case resolve_cli(opts) do
      {:error, :not_found} ->
        finalize_unavailable(
          thread,
          verification,
          "Local verification-planning CLI or Node.js runtime was not found. You can still open a pull request directly."
        )

      {:ok, cli} ->
        with {:ok, keys} <- VerificationKeys.ensure_keypair(opts),
             {:ok, plan_map} <- load_plan_for_execution(verification),
             {:ok, exec_repo} <- prepare_execution_repo(run, verification),
             {:ok, fixture_lease} <- maybe_prepare_frozen_fixture(thread, verification, opts) do
          try do
            File.rm_rf!(verification.receipts_dir)
            File.mkdir_p!(verification.receipts_dir)
            plan_dir = Path.dirname(verification.plan_path)
            base_ref = resolve_base_ref(run)
            spec_path = resolve_spec_path_if_ready(thread)

            secrets = fixture_redact(fixture_lease)
            gate_opts = attach_fixture_opts(opts, fixture_lease)

            merge_gates =
              plan_map
              |> Map.get("gates", [])
              |> Enum.filter(&(&1["phase"] == "merge"))

            initial_rows = build_initial_gate_rows(plan_map)

            {final_rows, latest_verification} =
              Enum.reduce(merge_gates, {initial_rows, verification}, fn gate, {rows, cur_ver} ->
                running_rows = update_gate_row(rows, gate["id"], %{"status" => "running"})

                {:ok, cur_ver} =
                  Threads.update_verification(cur_ver, %{
                    verdict_json:
                      Map.merge(cur_ver.verdict_json || %{}, %{"gates" => running_rows})
                  })

                _ = upsert_verification_message(thread, cur_ver)

                run_args =
                  [
                    "run",
                    verification.plan_path,
                    "--repo",
                    exec_repo,
                    "--gate",
                    gate["id"],
                    "--phase",
                    "merge",
                    "--receipts-dir",
                    verification.receipts_dir,
                    "--sign-key",
                    keys.private_key,
                    "--write",
                    "--json"
                  ]
                  |> maybe_append_flag("--base", base_ref)

                gate_update =
                  execute_gate_command(cli, run_args, gate, plan_dir, gate_opts)

                updated_rows = update_gate_row(running_rows, gate["id"], gate_update)

                {:ok, cur_ver} =
                  Threads.update_verification(cur_ver, %{
                    verdict_json:
                      Map.merge(cur_ver.verdict_json || %{}, %{"gates" => updated_rows})
                  })

                _ = upsert_verification_message(thread, cur_ver)
                {updated_rows, cur_ver}
              end)

            verdict_args =
              [
                "verdict",
                verification.plan_path,
                "--receipts",
                verification.receipts_dir,
                "--repo",
                exec_repo,
                "--head",
                "HEAD",
                "--artifact-dir",
                plan_dir,
                "--public-key",
                keys.public_key,
                "--require-signature",
                "--no-falsify-required",
                "--no-deploy-required",
                "--json"
              ]
              |> maybe_append_flag("--base", base_ref)
              |> maybe_append_flag("--spec", spec_path)

            case run_cli_json_any_exit(cli, verdict_args, Keyword.put(opts, :redact, secrets)) do
              {:ok, verdict_map} ->
                {qa_gate_rows, qa_runs_meta} =
                  execute_verification_qa_gates(
                    thread,
                    exec_repo,
                    base_ref,
                    latest_verification,
                    opts
                  )

                all_gate_rows = final_rows ++ qa_gate_rows
                signed? = all_gate_rows != [] and Enum.all?(all_gate_rows, & &1["signed"])

                {effective_verdict, effective_reasons} =
                  apply_qa_verdict_override(
                    verdict_map["verdict"],
                    verdict_map["reasons"] || [],
                    qa_gate_rows
                  )

                status = map_verdict_status(effective_verdict)

                merged_verdict =
                  verdict_map
                  |> Map.put("verdict", effective_verdict)
                  |> Map.put("reasons", effective_reasons)
                  |> Map.put("gates", all_gate_rows)
                  |> Map.put("signed", signed?)
                  |> Map.put("algorithm", if(signed?, do: "ed25519"))
                  |> maybe_put_frozen_ref(fixture_lease)
                  |> maybe_put_qa_runs(qa_runs_meta)

                refreshed_plan =
                  case read_json_file(verification.plan_path) do
                    {:ok, p} -> redact_output(p, secrets)
                    _ -> plan_map
                  end

                summary_md = build_summary_markdown(merged_verdict, refreshed_plan)

                {:ok, finished} =
                  Threads.update_verification(latest_verification, %{
                    status: status,
                    plan_json: refreshed_plan,
                    verdict_json: merged_verdict,
                    summary_markdown: summary_md,
                    error_message: nil,
                    finished_at: utc_now_sec()
                  })

                _ = upsert_verification_message(thread, finished)
                if status == "unsafe", do: Threads.reset_thread_alert(thread.id)
                {:ok, finished}

              {:error, reason} ->
                finalize_error(
                  thread,
                  latest_verification,
                  format_cli_error("Failed to compute signed verdict", reason)
                )
            end
          after
            release_frozen_fixture(fixture_lease, opts)
          end
        else
          {:error, reason} ->
            finalize_error(
              thread,
              verification,
              format_cli_error("Verification execution failed", reason)
            )
        end
    end
  end

  defp execute_gate_command(cli, run_args, gate, plan_dir, opts) do
    case run_cli_json_any_exit(cli, run_args, opts) do
      {:ok, %{"results" => [result | _]} = payload} ->
        receipt =
          case payload["receipts"] do
            [r | _] when is_map(r) -> r
            _ -> nil
          end

        ok? = result["ok"] == true
        redact_secrets = Keyword.get(opts, :redact, [])

        output_tail =
          if ok?,
            do: nil,
            else: read_gate_artifact_tail(gate, plan_dir, redact_secrets)

        evidence = result["evidence"] || (receipt && receipt["evidence"]) || gate["evidence"]

        %{
          "status" => if(ok?, do: "passed", else: "failed"),
          "type" => gate["type"] || (evidence && evidence["receiptType"]),
          "phase" => gate["phase"] || "merge",
          "exit_code" => result["exitCode"],
          "duration_ms" => round_ms(result["durationMs"]),
          "proof" => result["proof"] || (evidence && evidence["summary"]),
          "boundary" => gate["boundary"] || get_in(evidence || %{}, ["epistemic", "limit"]),
          "falsified" => (receipt && receipt["falsification"]) || gate["falsified"],
          "anomalies" => result["anomalies"] || [],
          "receipt_path" => result["receiptPath"],
          "evidence" => evidence,
          "evidence_digest" => receipt && receipt["evidenceDigest"],
          "signed" =>
            match?(
              %{"signature" => %{"algorithm" => "ed25519", "value" => value}}
              when is_binary(value) and value != "",
              receipt
            ),
          "telemetry" => extract_gate_telemetry_summary(receipt),
          "output_tail" => output_tail
        }

      {:error, reason} ->
        %{
          "status" => "failed",
          "exit_code" => 1,
          "duration_ms" => 0,
          "proof" => format_cli_error("Gate invocation failed", reason),
          "anomalies" => [],
          "signed" => false,
          "output_tail" => nil
        }
    end
  end

  defp read_gate_artifact_tail(gate, plan_dir, secrets) do
    artifact_rel =
      case gate["artifact"] do
        [first | _] when is_binary(first) -> first
        path when is_binary(path) -> path
        _ -> nil
      end

    if is_binary(artifact_rel) and artifact_rel != "" and
         not String.starts_with?(artifact_rel, "/") do
      abs_path = Path.expand(artifact_rel, plan_dir)

      if String.starts_with?(abs_path, Path.expand(plan_dir) <> "/") and File.regular?(abs_path) do
        case read_json_file(abs_path) do
          {:ok, %{} = artifact} ->
            combined =
              [artifact["stderr"], artifact["stdout"]]
              |> Enum.filter(&(is_binary(&1) and String.trim(&1) != ""))
              |> Enum.join("\n")
              |> redact_text(secrets)
              |> String.trim()

            if combined == "", do: nil, else: tail_bytes(combined, @max_failure_excerpt_bytes)

          _ ->
            nil
        end
      else
        nil
      end
    else
      nil
    end
  end

  defp extract_gate_telemetry_summary(%{"telemetry" => %{} = t}) do
    %{
      "error_logs" => get_in(t, ["logs", "errors"]) || t["errorLogs"] || 0,
      "outbound_hosts" => t["outboundHosts"] || []
    }
  end

  defp extract_gate_telemetry_summary(_), do: nil

  # --- Snapshot preparation (never mutates run.checkout_dir) ---

  defp snapshot_path(verification),
    do: Path.join(Path.dirname(verification.plan_path), "snapshot")

  defp prepare_execution_repo(%Run{checkout_dir: checkout_dir}, verification) do
    snapshot_dir = snapshot_path(verification)
    File.rm_rf!(snapshot_dir)

    # Stage with the same index and ignore rules as PR creation. All Git writes
    # go to the disposable clone, including objects for uncommitted changes.
    index = Path.join(snapshot_dir, ".git/index")

    env = [
      {"GIT_INDEX_FILE", index},
      {"GIT_OBJECT_DIRECTORY", Path.join(snapshot_dir, ".git/objects")}
    ]

    with {_, 0} <-
           System.cmd(
             "git",
             ["clone", "--no-hardlinks", "--no-checkout", checkout_dir, snapshot_dir],
             stderr_to_stdout: true
           ),
         {source_index, 0} <-
           System.cmd(
             "git",
             ["-C", checkout_dir, "rev-parse", "--path-format=absolute", "--git-path", "index"],
             stderr_to_stdout: true
           ),
         :ok <- File.cp(String.trim_trailing(source_index), index),
         {_, 0} <-
           System.cmd("git", ["-C", checkout_dir, "add", "-A"], env: env, stderr_to_stdout: true),
         {_, 0} <-
           System.cmd("git", ["-C", snapshot_dir, "checkout-index", "--all"],
             stderr_to_stdout: true
           ),
         :ok <- commit_snapshot_if_needed(snapshot_dir) do
      copy_ignored_deps(checkout_dir, snapshot_dir)
      {:ok, snapshot_dir}
    else
      {:error, reason} -> {:error, reason}
      {err, code} when is_integer(code) -> {:error, {:snapshot_failed, code, String.trim(err)}}
    end
  end

  defp commit_snapshot_if_needed(snapshot_dir) do
    case System.cmd("git", ["-C", snapshot_dir, "status", "--porcelain"], stderr_to_stdout: true) do
      {out, 0} ->
        if String.trim(out) == "" do
          :ok
        else
          case System.cmd(
                 "git",
                 [
                   "-C",
                   snapshot_dir,
                   "-c",
                   "user.name=Factory Harness Verifier",
                   "-c",
                   "user.email=verifier@factory-harness.local",
                   "commit",
                   "-m",
                   "Verification snapshot"
                 ],
                 stderr_to_stdout: true
               ) do
            {_, 0} -> :ok
            {err, code} -> {:error, {:snapshot_commit_failed, code, String.trim(err)}}
          end
        end

      {err, code} ->
        {:error, {:git_status_failed, code, String.trim(err)}}
    end
  end

  defp copy_ignored_deps(checkout_dir, snapshot_dir) do
    for dep <- ["node_modules", "deps", "_build"] do
      src = Path.join(checkout_dir, dep)
      dst = Path.join(snapshot_dir, dep)

      if match?({:ok, %{type: :directory}}, File.lstat(src)) and
           File.lstat(dst) == {:error, :enoent} do
        case System.cmd("git", ["-C", checkout_dir, "check-ignore", "-q", dep],
               stderr_to_stdout: true
             ) do
          {_, 0} -> File.cp_r!(src, dst)
          _ -> :ok
        end
      end
    end

    :ok
  end

  # --- Channel message upsert & Markdown summary ---

  defp upsert_verification_message(%Thread{} = thread, %Verification{} = verification) do
    meta = build_message_metadata(verification)
    body = build_message_body(verification)

    existing =
      thread.id
      |> Threads.list_messages()
      |> Enum.reverse()
      |> Enum.find(fn msg ->
        msg.kind == "verification" and msg.metadata["verification_id"] == verification.id
      end)

    case existing do
      %Message{} = msg ->
        Threads.update_message(msg, %{body: body, metadata: meta})

      nil ->
        Threads.create_message(thread, %{
          role: "system",
          author: "Verifier",
          kind: "verification",
          body: body,
          metadata: meta
        })
    end
  end

  defp build_message_metadata(%Verification{} = v) do
    gates = (v.plan_json && v.plan_json["gates"]) || []
    merge_gates = Enum.filter(gates, &(&1["phase"] == "merge"))
    exclusions = (v.plan_json && v.plan_json["excludedChecks"]) || []
    gaps = (v.plan_json && v.plan_json["capabilityGaps"]) || []
    verdict_gates = (v.verdict_json && v.verdict_json["gates"]) || []
    passed_count = Enum.count(verdict_gates, &(&1["status"] == "passed"))
    failed_count = Enum.count(verdict_gates, &(&1["status"] == "failed"))

    %{
      "verification_id" => v.id,
      "run_id" => v.run_id,
      "status" => v.status,
      "verdict" => v.verdict_json && v.verdict_json["verdict"],
      "merge_gates_count" => length(merge_gates),
      "passed_count" => passed_count,
      "failed_count" => failed_count,
      "exclusions_count" => length(exclusions),
      "gaps_count" => Enum.count(gaps, &(&1["status"] == "open")),
      "signed" => (v.verdict_json && v.verdict_json["signed"]) == true
    }
  end

  defp build_message_body(%Verification{status: "planning"}),
    do: "Deriving post-review verification plan…"

  defp build_message_body(%Verification{status: "planned", plan_json: plan}) do
    count = plan |> Map.get("gates", []) |> Enum.count(&(&1["phase"] == "merge"))
    "Verification plan ready (#{count} merge #{if count == 1, do: "gate", else: "gates"})."
  end

  defp build_message_body(%Verification{status: "running", verdict_json: verdict}) do
    gates = (verdict && verdict["gates"]) || []
    done = Enum.count(gates, &(&1["status"] in ["passed", "failed"]))
    "Running verification (#{done}/#{length(gates)} gates completed)…"
  end

  defp build_message_body(%Verification{status: "safe", verdict_json: verdict}) do
    gates = (verdict && verdict["gates"]) || []
    passed = Enum.count(gates, &(&1["status"] == "passed"))
    signed = if verdict["signed"], do: " · Signed Ed25519", else: ""
    "SAFE — Merge ready (#{passed}/#{length(gates)} merge gates passed#{signed})."
  end

  defp build_message_body(%Verification{status: "unsafe", verdict_json: verdict}) do
    gates = (verdict && verdict["gates"]) || []
    failed = Enum.count(gates, &(&1["status"] == "failed"))

    "UNSAFE — Verification failed (#{failed} failing #{if failed == 1, do: "gate", else: "gates"})."
  end

  defp build_message_body(%Verification{status: "incomplete"}),
    do: "INCOMPLETE — Additional verification evidence required."

  defp build_message_body(%Verification{status: "unavailable", error_message: msg}),
    do: msg || "Local verification runner unavailable."

  defp build_message_body(%Verification{error_message: msg}),
    do: msg || "Verification encountered an error."

  defp build_summary_markdown(verdict_json, plan_json) do
    verdict = verdict_json["verdict"] || "UNKNOWN"
    gates = verdict_json["gates"] || []
    blockers = verdict_json["blockers"] || []
    passed = Enum.count(gates, &(&1["status"] == "passed"))
    total = length(gates)
    signed_note = if verdict_json["signed"] == true, do: " · Signed Ed25519", else: ""

    headline = "**Verdict:** `#{verdict}` (#{passed}/#{total} merge gates passed#{signed_note})"

    gates_table =
      case gates do
        [] ->
          nil

        list ->
          header = "| Gate | Status | Duration | Proof |\n| --- | --- | --- | --- |"

          rows =
            Enum.map_join(list, "\n", fn g ->
              status_label =
                case g["status"] do
                  "passed" -> "PASS"
                  "failed" -> "FAIL"
                  other -> String.upcase(to_string(other || "pending"))
                end

              dur =
                if is_integer(g["duration_ms"]),
                  do: "#{Float.round(g["duration_ms"] / 1000, 1)}s",
                  else: "—"

              proof = sanitize_md_cell(g["proof"] || g["command"] || "")
              title = sanitize_md_cell(g["title"] || g["id"])
              "| `#{g["id"]}` #{title} | #{status_label} | #{dur} | #{proof} |"
            end)

          header <> "\n" <> rows
      end

    blockers_section =
      case blockers do
        [] ->
          nil

        list ->
          items =
            Enum.map_join(list, "\n", fn b ->
              "- `[#{b["code"] || "blocker"}]` #{b["message"]}"
            end)

          "### Blockers\n\n" <> items
      end

    exclusions_count = length((plan_json && plan_json["excludedChecks"]) || [])

    footer =
      if exclusions_count > 0 do
        "_Verified with `@pathguided/verification-planning` (#{exclusions_count} machine-verified exclusions)._"
      else
        "_Verified with `@pathguided/verification-planning`._"
      end

    [headline, gates_table, blockers_section, footer]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  defp sanitize_md_cell(text) do
    text
    |> to_string()
    |> String.replace(~r/\s+/, " ")
    |> String.replace("|", "\\|")
    |> String.trim()
    |> String.slice(0, 140)
  end

  # --- CLI & JSON helpers ---

  defp resolve_cli(opts) do
    case Keyword.get(opts, :cli) do
      %{exec: exec, prefix_args: prefix} = cli when is_binary(exec) and is_list(prefix) ->
        {:ok, cli}

      _ ->
        LocalEnv.verification_plan_cli(opts)
    end
  end

  defp run_cli_json(cli, args, opts) do
    cmd_fun = Keyword.get(opts, :cmd_fun, &default_cmd/3)

    case cmd_fun.(cli.exec, cli.prefix_args ++ args, stderr_to_stdout: false) do
      {output, 0} ->
        parse_json_output(output)

      {output, code} ->
        {:error, {:cli_failed, code, String.trim(output)}}
    end
  end

  defp run_cli_json_any_exit(cli, args, opts) do
    cmd_fun = Keyword.get(opts, :cmd_fun, &default_cmd/3)
    secrets = Keyword.get(opts, :redact, [])
    cmd_opts = build_cmd_opts(opts)
    {output, code} = cmd_fun.(cli.exec, cli.prefix_args ++ args, cmd_opts)

    # Scrub decoded fields before streaming gate updates or saving verdicts.
    # For non-JSON failures, redact before format_cli_error truncates the message.
    with true <- code in [0, 1, 2],
         {:ok, decoded} <- parse_json_output(output) do
      {:ok, redact_output(decoded, secrets)}
    else
      _ -> {:error, {:cli_failed, code, output |> redact_text(secrets) |> String.trim()}}
    end
  end

  defp build_cmd_opts(opts) do
    base = [stderr_to_stdout: false]

    case Keyword.get(opts, :extra_env) do
      env when is_map(env) and map_size(env) > 0 ->
        Keyword.put(base, :env, Enum.map(env, fn {k, v} -> {to_string(k), to_string(v)} end))

      env when is_list(env) and env != [] ->
        Keyword.put(base, :env, env)

      _ ->
        base
    end
  end

  defp maybe_prepare_frozen_fixture(thread, verification, opts) do
    ref =
      case Keyword.get(opts, :frozen_dataset_ref) do
        r when is_binary(r) and r != "" -> r
        _ -> default_workspace_dataset_ref(thread.workspace_id)
      end

    if is_binary(ref) and ref != "" do
      case Workspaces.get_workspace(thread.workspace_id) do
        nil ->
          {:error, {:frozen_fixture_failed, :workspace_not_found}}

        workspace ->
          prepare_opts =
            [
              owner_kind: "verification",
              owner_id: to_string(verification.id),
              owner_pid: self(),
              ttl_seconds: 1_800
            ]
            |> maybe_put_opt(:root_path, Keyword.get(opts, :frozen_root_path))
            |> maybe_put_opt(:cmd_fun, Keyword.get(opts, :frozen_cmd_fun))

          case FrozenData.prepare_run(workspace, ref, prepare_opts) do
            {:ok, lease} -> {:ok, lease}
            {:error, reason} -> {:error, {:frozen_fixture_failed, reason}}
          end
      end
    else
      {:ok, nil}
    end
  end

  defp default_workspace_dataset_ref(workspace_id) do
    case FrozenData.get_settings(workspace_id) do
      %{default_dataset_ref: ref} when is_binary(ref) and ref != "" -> ref
      _ -> nil
    end
  end

  defp release_frozen_fixture(nil, _opts), do: :ok

  defp release_frozen_fixture(%{run: %{id: run_id}}, opts) do
    release_opts =
      [reason: "Verification run completed."]
      |> maybe_put_opt(:cmd_fun, Keyword.get(opts, :frozen_cmd_fun))

    _ = FrozenData.release_run(run_id, release_opts)
    :ok
  end

  defp attach_fixture_opts(opts, nil), do: opts

  defp attach_fixture_opts(opts, %{env: env, redact: redact}) do
    opts
    |> Keyword.put(:extra_env, env)
    |> Keyword.put(:redact, redact || [])
  end

  defp fixture_redact(%{redact: list}) when is_list(list), do: list
  defp fixture_redact(_), do: []

  defp maybe_put_frozen_ref(verdict_map, %{ref: ref}) when is_binary(ref) and ref != "" do
    Map.put(verdict_map, "frozen_dataset_ref", ref)
  end

  defp maybe_put_frozen_ref(verdict_map, _), do: verdict_map

  defp maybe_put_opt(opts, _key, nil), do: opts
  defp maybe_put_opt(opts, key, val), do: Keyword.put(opts, key, val)

  defp redact_output(value, []), do: value
  defp redact_output(value, secrets) when is_binary(value), do: redact_text(value, secrets)

  defp redact_output(map, secrets) when is_map(map) do
    Map.new(map, fn {key, value} -> {redact_text(key, secrets), redact_output(value, secrets)} end)
  end

  defp redact_output(list, secrets) when is_list(list),
    do: Enum.map(list, &redact_output(&1, secrets))

  defp redact_output(value, _secrets), do: value

  defp redact_text(text, []), do: text

  defp redact_text(text, secrets) when is_binary(text) and is_list(secrets) do
    Enum.reduce(secrets, text, fn
      secret, acc when is_binary(secret) and byte_size(secret) > 0 ->
        String.replace(acc, secret, "[REDACTED]")

      _, acc ->
        acc
    end)
  end

  defp parse_json_output(output) when is_binary(output) do
    trimmed = String.trim(output)

    case Jason.decode(trimmed) do
      {:ok, %{} = map} ->
        {:ok, map}

      _ ->
        case Regex.run(~r/\{[\s\S]*\}/, trimmed) do
          [json_slice] ->
            case Jason.decode(json_slice) do
              {:ok, %{} = map} -> {:ok, map}
              _ -> {:error, {:invalid_json, String.slice(trimmed, 0, 300)}}
            end

          _ ->
            {:error, {:invalid_json, String.slice(trimmed, 0, 300)}}
        end
    end
  end

  defp default_cmd(exec, args, opts) do
    System.cmd(exec, args, opts)
  rescue
    e -> {Exception.message(e), 1}
  end

  defp read_scaffolded_plan(plan_path, _scan_json) do
    read_json_file(plan_path)
  end

  defp load_plan_for_execution(%Verification{plan_path: path, plan_json: plan_json}) do
    cond do
      is_binary(path) and path != "" and File.regular?(path) ->
        read_json_file(path)

      is_map(plan_json) ->
        {:ok, plan_json}

      true ->
        {:error, :plan_not_found}
    end
  end

  defp read_json_file(path) do
    case File.read(path) do
      {:ok, raw} ->
        case Jason.decode(raw) do
          {:ok, %{} = decoded} -> {:ok, decoded}
          {:ok, _} -> {:error, :invalid_plan_json}
          {:error, reason} -> {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp decode_plan_json(json_text) do
    case Jason.decode(json_text) do
      {:ok, %{} = map} -> {:ok, map}
      {:ok, _} -> {:error, "Verification plan must be a JSON object."}
      {:error, err} -> {:error, "Invalid JSON: #{Exception.message(err)}"}
    end
  end

  defp validate_plan_structure(%{"gates" => gates}) when is_list(gates), do: :ok

  defp validate_plan_structure(_),
    do: {:error, "Verification plan must include a \"gates\" list."}

  defp validate_plan_with_cli(plan_map, opts) do
    case resolve_cli(opts) do
      {:ok, cli} ->
        tmp = Path.join(System.tmp_dir!(), "fh_ui_vp_validate_#{Ecto.UUID.generate()}.json")

        try do
          with :ok <- File.write(tmp, Jason.encode!(plan_map, pretty: true) <> "\n"),
               {:ok, %{"ok" => true}} <- run_cli_json(cli, ["validate", tmp, "--json"], opts) do
            :ok
          else
            {:error, {:cli_failed, 1, output}} ->
              case parse_json_output(output) do
                {:ok, %{"problems" => problems}} when is_list(problems) ->
                  msg =
                    problems
                    |> Enum.take(3)
                    |> Enum.map_join("; ", fn p -> "#{p["at"]}: #{p["message"]}" end)

                  {:error, "Invalid evidence plan: #{msg}"}

                _ ->
                  {:error, "Verification plan validation failed."}
              end

            _ ->
              {:error, "Verification plan validation failed."}
          end
        after
          File.rm(tmp)
        end

      {:error, :not_found} ->
        {:error, "Install the verification-planning CLI to validate and save the plan."}
    end
  end

  defp write_json_atomic(path, map) do
    dir = Path.dirname(path)
    File.mkdir_p!(dir)
    temp = Path.join(dir, ".plan-#{Ecto.UUID.generate()}.tmp")
    content = Jason.encode!(map, pretty: true) <> "\n"

    with :ok <- File.write(temp, content),
         :ok <- File.rename(temp, path) do
      :ok
    else
      err ->
        _ = File.rm(temp)
        err
    end
  end

  defp build_initial_gate_rows(plan_map) do
    plan_map
    |> Map.get("gates", [])
    |> Enum.filter(&(&1["phase"] == "merge"))
    |> Enum.map(fn g ->
      %{
        "id" => g["id"],
        "title" => g["title"],
        "type" => g["type"],
        "phase" => g["phase"],
        "required" => g["required"] == true,
        "command" => g["command"],
        "status" => "queued",
        "exit_code" => nil,
        "duration_ms" => nil,
        "proof" => nil,
        "anomalies" => [],
        "signed" => false,
        "output_tail" => nil
      }
    end)
  end

  defp update_gate_row(rows, gate_id, attrs) do
    Enum.map(rows, fn row ->
      if row["id"] == gate_id, do: Map.merge(row, attrs), else: row
    end)
  end

  defp fallback_contract_from_scan(scan_json) when is_map(scan_json) do
    rec = scan_json["recommendations"] || %{}

    %{
      "subject" => scan_json["subject"],
      "posture" => rec["posture"],
      "changedFiles" => scan_json["changedFiles"] || [],
      "surfaces" => scan_json["surfaces"] || %{},
      "obligations" => rec["mergeReceipts"] || [],
      "verifiedExclusions" => rec["excludedChecks"] || [],
      "blockersToPlan" => [],
      "impact" => scan_json["impact"]
    }
  end

  defp finalize_unavailable(thread, verification, message) do
    {:ok, updated} =
      Threads.update_verification(verification, %{
        status: "unavailable",
        error_message: message,
        finished_at: utc_now_sec()
      })

    _ = upsert_verification_message(thread, updated)
    {:ok, updated}
  end

  defp finalize_error(thread, verification, message) do
    {:ok, updated} =
      Threads.update_verification(verification, %{
        status: "error",
        error_message: message,
        finished_at: utc_now_sec()
      })

    _ = upsert_verification_message(thread, updated)
    {:error, message}
  end

  defp for_repair(%Run{status: "finished"} = run) do
    %{run | status: "blocked", result_json: Map.put(run.result_json || %{}, "resumable", true)}
  end

  defp for_repair(run), do: run

  # Serialize plan writes with the active check and worker registration.
  defp with_plan_lock(thread_id, action) do
    :global.trans({{__MODULE__, thread_id}, self()}, action, [node()])
  end

  # --- Validation & misc helpers ---

  defp via_tuple(thread_id), do: {:via, Registry, {@registry, {:verification, thread_id}}}

  defp lookup(thread_id) do
    case Registry.lookup(@registry, {:verification, thread_id}) do
      [{pid, _}] -> {:ok, pid}
      _ -> :error
    end
  end

  defp ensure_not_running(thread_id) do
    if active?(thread_id), do: {:error, :already_running}, else: :ok
  end

  defp validate_spec_thread(%Thread{thread_type: type}) when type in ["spec", nil], do: :ok
  defp validate_spec_thread(%Thread{}), do: {:error, :not_a_spec_thread}

  defp validate_run_belongs(%Thread{id: tid}, %Run{thread_id: tid}), do: :ok
  defp validate_run_belongs(_, _), do: {:error, :invalid_run}

  defp validate_verification_belongs(%Thread{id: tid}, %Verification{thread_id: tid}), do: :ok
  defp validate_verification_belongs(_, _), do: {:error, :invalid_verification}

  defp validate_run_dirs(%Run{checkout_dir: co, run_dir: rd}) do
    cond do
      not (is_binary(co) and co != "" and File.dir?(co)) -> {:error, :checkout_not_found}
      not (is_binary(rd) and rd != "" and File.dir?(rd)) -> {:error, :run_dir_not_found}
      true -> :ok
    end
  end

  defp resolve_base_ref(%Run{result_json: %{"start_commit" => sha}})
       when is_binary(sha) and sha != "" do
    String.trim(sha)
  end

  defp resolve_base_ref(_), do: nil

  defp resolve_spec_path_if_ready(thread) do
    if SpecFiles.spec_ready?(thread), do: SpecFiles.spec_path(thread), else: nil
  end

  defp maybe_append_flag(args, _flag, nil), do: args
  defp maybe_append_flag(args, _flag, ""), do: args
  defp maybe_append_flag(args, flag, val), do: args ++ [flag, val]

  defp map_verdict_status("SAFE"), do: "safe"
  defp map_verdict_status("UNSAFE"), do: "unsafe"
  defp map_verdict_status("INCOMPLETE"), do: "incomplete"
  defp map_verdict_status(_), do: "error"

  defp round_ms(val) when is_number(val), do: round(val)
  defp round_ms(_), do: nil

  defp utc_now_sec, do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp non_blank?(val) when is_binary(val), do: String.trim(val) != ""
  defp non_blank?(_), do: false

  defp tail_bytes(text, max_bytes) when byte_size(text) <= max_bytes, do: text

  defp tail_bytes(text, max_bytes) do
    start = byte_size(text) - max_bytes
    "… " <> String.byte_slice(text, start, max_bytes)
  end

  defp format_cli_error(prefix, {:cli_failed, code, out}) do
    detail = if out == "", do: "exit #{code}", else: "exit #{code}: #{String.slice(out, 0, 300)}"
    "#{prefix} (#{detail})"
  end

  defp format_cli_error(prefix, reason) when is_binary(reason), do: "#{prefix}: #{reason}"
  defp format_cli_error(prefix, reason), do: "#{prefix}: #{inspect(reason)}"

  # --- Q2 QA Gate Integration ---------------------------------------------

  defp execute_verification_qa_gates(thread, exec_repo, base_ref, verification, opts) do
    with %{} = workspace <- Workspaces.get_workspace(thread.workspace_id),
         {:ok, touched} when touched != [] <-
           touched_surface_ids_for_exec_repo(workspace, thread, exec_repo, base_ref, opts),
         suites when suites != [] <- Qa.list_verification_suites(workspace.id, touched) do
      qa_runner_opts =
        Keyword.get(opts, :qa_runner_opts, [])
        |> Keyword.put(:verification_worker, self())
        |> Keyword.put(:trigger, "verification")
        |> Keyword.put(:verification_id, verification.id)

      Enum.reduce(suites, {[], []}, fn suite, {gate_acc, run_acc} ->
        case Qa.run_sync(workspace, suite, qa_runner_opts) do
          {:ok, qa_run} ->
            gate_row = build_qa_gate_row(suite, qa_run)

            run_meta = %{
              "suite_id" => suite.id,
              "suite_slug" => suite.slug,
              "qa_run_id" => qa_run.id,
              "status" => qa_run.status,
              "open_p1_count" => qa_run.open_p1_count
            }

            {gate_acc ++ [gate_row], run_acc ++ [run_meta]}

          {:error, reason} ->
            gate_row = %{
              "id" => "qa_suite:#{suite.slug}",
              "title" => "QA Suite: #{suite.title}",
              "type" => "qa_suite",
              "phase" => "merge",
              "required" => true,
              "status" => "failed",
              "qa_status" => "error",
              "proof" => "QA suite could not run: #{inspect(reason)}",
              "signed" => false,
              "anomalies" => []
            }

            {gate_acc ++ [gate_row], run_acc}
        end
      end)
    else
      {:unknown_changes, surface_ids} ->
        gates =
          for suite <- Qa.list_verification_suites(thread.workspace_id, surface_ids) do
            %{
              "id" => "qa_suite:#{suite.slug}",
              "title" => "QA Suite: #{suite.title}",
              "type" => "qa_suite",
              "phase" => "merge",
              "required" => true,
              "status" => "unassessed",
              "qa_status" => "unassessed",
              "proof" => "Could not compare the verification snapshot with its base commit.",
              "signed" => false,
              "anomalies" => []
            }
          end

        {gates, []}

      _ ->
        {[], []}
    end
  end

  defp touched_surface_ids_for_exec_repo(workspace, thread, exec_repo, base_ref, opts) do
    repo_name = if is_binary(thread.repo_path), do: Path.basename(thread.repo_path)

    surfaces =
      for surface <- Journeys.list_surfaces(workspace.id),
          is_nil(repo_name) or surface.repository in [nil, repo_name],
          surface.source_files_json not in [nil, []],
          do: surface

    changes =
      case Keyword.get(opts, :qa_changed_files) do
        list when is_list(list) -> {:ok, list}
        _ -> git_changed_files(exec_repo, base_ref)
      end

    case changes do
      {:ok, files} ->
        touched =
          for surface <- surfaces,
              Enum.any?(surface.source_files_json, &source_changed?(&1, files)),
              do: surface.screen_id

        {:ok, touched}

      :error ->
        {:unknown_changes, Enum.map(surfaces, & &1.screen_id)}
    end
  end

  defp source_changed?(src, files) do
    prefix = String.trim_trailing(src, "/") <> "/"
    Enum.any?(files, &(&1 == src or String.starts_with?(&1, prefix)))
  end

  defp git_changed_files(exec_repo, base_ref) when is_binary(base_ref) and base_ref != "" do
    # Compare committed snapshots and include both paths of a rename.
    args = [
      "diff",
      "--no-renames",
      "--name-only",
      "-z",
      "--end-of-options",
      base_ref,
      "HEAD",
      "--"
    ]

    case System.cmd("git", args, cd: exec_repo, stderr_to_stdout: false) do
      {output, 0} -> {:ok, String.split(output, "\0", trim: true)}
      _ -> :error
    end
  end

  defp git_changed_files(_, _), do: :error

  defp build_qa_gate_row(suite, qa_run) do
    gate_status =
      case qa_run.status do
        "passed" -> "passed"
        "unassessed" -> "unassessed"
        _ -> "failed"
      end

    %{
      "id" => "qa_suite:#{suite.slug}",
      "title" => "QA Suite: #{suite.title}",
      "type" => "qa_suite",
      "phase" => "merge",
      "required" => true,
      "status" => gate_status,
      "qa_run_id" => qa_run.id,
      "qa_status" => qa_run.status,
      "open_p1_count" => qa_run.open_p1_count,
      "proof" =>
        "QA run ##{qa_run.id} finished with status #{qa_run.status} (#{qa_run.open_p1_count} open P1s).",
      "signed" => false,
      "anomalies" => []
    }
  end

  defp apply_qa_verdict_override(verdict, reasons, []), do: {verdict, reasons}

  defp apply_qa_verdict_override(verdict, reasons, qa_gate_rows) do
    failed = Enum.filter(qa_gate_rows, &(&1["status"] == "failed"))
    unassessed = Enum.filter(qa_gate_rows, &(&1["status"] == "unassessed"))
    reasons = List.wrap(reasons)

    cond do
      failed != [] ->
        names = Enum.map_join(failed, ", ", & &1["id"])
        {"UNSAFE", reasons ++ ["Required QA gate(s) failed: #{names}"]}

      unassessed != [] and verdict == "SAFE" ->
        names = Enum.map_join(unassessed, ", ", & &1["id"])
        {"INCOMPLETE", reasons ++ ["Required QA gate(s) unassessed: #{names}"]}

      true ->
        {verdict, reasons}
    end
  end

  defp maybe_put_qa_runs(verdict_map, []), do: verdict_map
  defp maybe_put_qa_runs(verdict_map, runs), do: Map.put(verdict_map, "qa_runs", runs)
end
