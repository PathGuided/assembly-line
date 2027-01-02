defmodule FactoryHarnessUiWeb.ThreadLive.VerificationComponents do
  @moduledoc """
  Phoenix function components for Post-Review Multi-Modal Verification Proof
  (Concept A v2 — Claim-First Proof Ledger + 4-Tab Visual Evidence Inspector):

  - Open square-rail Claim -> Gate Proof Ledger in the channel feed
    (`planning`, `planned`, `running`, `safe`, `unsafe`, `incomplete`, `unavailable`, `error`)
    with 3-phase readiness (`Merge | Deploy | Post-deploy`), epistemic receipt types,
    and scannable inline micro-previews (screenshots, diff coverage, InfoSec severities,
    latency/SQL budgets, and migration rehearsals).
  - Right-hand 4-tab Evidence Inspector Drawer:
    `Visual Evidence | Claims & Gates | PR Receipts | Edit JSON`.
  """

  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUi.EvidenceArtifacts
  alias FactoryHarnessUi.Threads.Verification

  # --- Channel Verification Proof Ledger ---

  attr :message, :map, required: true
  attr :thread, :map, required: true
  attr :verification, :map, default: nil
  attr :latest_verification_id, :integer, default: nil
  attr :latest_run, :map, default: nil
  attr :latest_result_id, :integer, default: nil
  attr :run_active?, :boolean, default: false
  attr :planner_active?, :boolean, default: false
  attr :verification_active?, :boolean, default: false
  attr :selected_gate_id, :string, default: nil
  attr :evidence_filter, :string, default: "all"
  attr :primary_cta, :atom, required: true
  attr :pr_form_open, :boolean, default: false
  attr :pr_form, :map, default: %{}
  attr :drafting_pr_copy?, :boolean, default: false
  attr :utility_model_label, :string, default: "HY4.1 Flash"
  attr :now, :any, default: nil

  def verification_card(assigns) do
    v = assigns.verification
    meta = assigns.message.metadata || %{}
    status = (v && v.status) || meta["status"] || "planned"
    plan = (v && v.plan_json) || %{}
    contract = (v && v.contract_json) || %{}
    verdict = (v && v.verdict_json) || %{}
    run_id = (v && v.run_id) || meta["run_id"]
    verification_id = (v && v.id) || meta["verification_id"]

    pr_already_open? =
      (is_binary(assigns.thread.pr_url) and assigns.thread.pr_url != "") or
        assigns.thread.status in ["pr_open", "merged"]

    latest_verification_match? =
      is_nil(assigns.latest_verification_id) or is_nil(verification_id) or
        assigns.latest_verification_id == verification_id

    latest_run_match? =
      latest_verification_match? and not is_nil(assigns.latest_run) and
        (is_nil(run_id) or assigns.latest_run.id == run_id)

    card_primary_cta =
      if latest_verification_match?, do: assigns.primary_cta, else: :none

    can_open_pr? =
      not pr_already_open? and latest_run_match? and not assigns.run_active? and
        not assigns.planner_active? and
        match?(%{status: "finished"}, assigns.latest_run)

    merge_gates = extract_merge_gates(plan)
    exclusions = extract_exclusions(plan, contract)
    gaps = extract_open_gaps(plan)
    impact_notices = extract_impact_notices(contract)
    gates = EvidenceArtifacts.gates(plan, verdict)
    verdict_gates = Enum.filter(gates, &(&1["phase"] in [nil, "merge"]))
    enriched_gates = enrich_gates(gates, plan, v)
    available_kinds = enriched_gates |> Enum.map(& &1.evidence.kind) |> Enum.uniq()

    filtered_gates =
      if assigns.evidence_filter in [nil, "all"] or length(available_kinds) <= 1 do
        enriched_gates
      else
        Enum.filter(enriched_gates, &(&1.evidence.kind == assigns.evidence_filter))
      end

    blockers = Map.get(verdict, "blockers", [])
    reviews = Map.get(verdict, "reviews", %{})
    ai_notes = non_blank(contract["ai_notes"])
    signed? = Map.get(verdict, "signed", meta["signed"]) == true
    phases = EvidenceArtifacts.phase_readiness(v)

    passed_count = Enum.count(verdict_gates, &(&1["status"] == "passed"))
    failed_count = Enum.count(verdict_gates, &(&1["status"] == "failed"))
    done_count = passed_count + failed_count
    total_count = length(verdict_gates)

    progress_pct =
      if total_count > 0, do: min(100, round(done_count * 100 / total_count)), else: 0

    show_inline_pr_form? =
      assigns.pr_form_open and can_open_pr? and
        (is_nil(assigns.pr_form["run_id"]) or assigns.pr_form["run_id"] == run_id)

    assigns =
      assigns
      |> assign(:v, v)
      |> assign(:status, status)
      |> assign(:plan, plan)
      |> assign(:contract, contract)
      |> assign(:verdict, verdict)
      |> assign(:reviews, reviews)
      |> assign(:phases, phases)
      |> assign(:run_id, run_id)
      |> assign(:verification_id, verification_id)
      |> assign(:pr_already_open?, pr_already_open?)
      |> assign(:can_open_pr?, can_open_pr?)
      |> assign(:show_inline_pr_form?, show_inline_pr_form?)
      |> assign(:merge_gates, merge_gates)
      |> assign(:exclusions, exclusions)
      |> assign(:gaps, gaps)
      |> assign(:impact_notices, impact_notices)
      |> assign(:verdict_gates, verdict_gates)
      |> assign(:enriched_gates, enriched_gates)
      |> assign(:filtered_gates, filtered_gates)
      |> assign(:available_kinds, available_kinds)
      |> assign(:blockers, blockers)
      |> assign(:ai_notes, ai_notes)
      |> assign(:signed?, signed?)
      |> assign(:passed_count, passed_count)
      |> assign(:failed_count, failed_count)
      |> assign(:done_count, done_count)
      |> assign(:total_count, total_count)
      |> assign(:progress_pct, progress_pct)
      |> assign(:elapsed_label, elapsed_label(v, assigns.now))
      |> assign(:total_duration_label, total_duration_label(verdict_gates))
      |> assign(:short_sha, short_sha(verdict["headSha"]))
      |> assign(:telemetry_summary, telemetry_summary(verdict_gates))
      |> assign(:has_plan?, is_map(v && v.plan_json) and map_size(v.plan_json) > 0)
      |> assign(:primary_cta, card_primary_cta)

    ~H"""
    <div
      id={"verification-card-#{@verification_id || @message.id}"}
      data-verification-status={@status}
      class="mt-2"
    >
      <%= case @status do %>
        <% "planning" -> %>
          <article
            aria-label="Planning verification gates"
            class="border-l-[3px] border-l-pine bg-white pl-4"
          >
            <div class="-ml-4 flex flex-wrap items-center justify-between gap-2 border-b border-hairline bg-pine-bg/50 py-2.5 pl-4 pr-3">
              <div class="flex min-w-0 items-center gap-2">
                <span class="h-2.5 w-2.5 animate-pulse rounded-pill bg-pine" aria-hidden="true"></span>
                <span class="text-[14px] font-semibold text-ink">
                  Planning verification gates from diff + spec.md…
                </span>
              </div>
              <span class="font-mono text-[11.5px] text-pine-fg">evidence-plan.json</span>
            </div>
            <div class="flex items-center justify-between gap-2 py-2 pr-2 text-[12px] text-muted">
              <span>Inspecting changed files, obligations, and repository test targets.</span>
              <button
                :if={@verification_active?}
                id="stop-verification-btn"
                type="button"
                phx-click="stop_verification"
                class="inline-flex h-7 shrink-0 cursor-pointer items-center gap-1 rounded-control border border-error-border bg-white px-2.5 text-[12px] font-semibold text-error-fg hover:bg-error-bg"
              >
                <.stop_square_icon />
                <span>Stop</span>
              </button>
            </div>
          </article>
        <% "planned" -> %>
          <article
            aria-label="Verification plan"
            class="border-l-[3px] border-l-waypoint bg-white pl-4"
          >
            <div class="-ml-4 border-b border-hairline bg-canvas/85 py-2.5 pl-4 pr-3">
              <div class="flex flex-wrap items-center justify-between gap-2">
                <div class="flex min-w-0 flex-wrap items-center gap-2">
                  <span class="text-pine-fg"><.shield_check_icon /></span>
                  <span class="text-[14px] font-semibold text-ink">Verification Plan</span>
                  <span class="rounded-pill bg-white px-2 py-0.5 font-mono text-[11.5px] font-medium text-ink-2 ring-1 ring-hairline-med">
                    {length(@merge_gates)} merge {if length(@merge_gates) == 1,
                      do: "gate",
                      else: "gates"}
                  </span>
                  <span
                    :if={@impact_notices != []}
                    class="rounded-pill bg-caution-bg px-2 py-0.5 text-[11.5px] font-semibold text-caution-fg"
                  >
                    {length(@impact_notices)} impact {if length(@impact_notices) == 1,
                      do: "notice",
                      else: "notices"}
                  </span>
                </div>
                <button
                  :if={@verification_id}
                  type="button"
                  phx-click="open_verification_plan"
                  phx-value-verification_id={@verification_id}
                  class="cursor-pointer rounded-badge bg-white px-2 py-0.5 font-mono text-[11.5px] text-muted ring-1 ring-hairline-med hover:bg-canvas hover:text-ink"
                >
                  evidence-plan.json
                </button>
              </div>
              <.phase_strip phases={@phases} />
            </div>

            <div
              :if={@ai_notes}
              class="border-b border-hairline py-2.5 pr-2 text-[12.5px] leading-[1.5] text-ink-2"
            >
              <span class="font-semibold text-ink">Risk summary:</span> {@ai_notes}
            </div>

            <div
              :if={not is_nil(@v) and is_binary(@v.error_message) and @v.error_message != ""}
              role="status"
              class="-ml-4 border-b border-caution-border bg-caution-bg/50 py-2 pl-4 pr-3 text-[12.5px] text-caution-fg"
            >
              {@v.error_message}
            </div>

            <div :if={@merge_gates != []} class="divide-y divide-hairline">
              <div
                :for={gate <- @merge_gates}
                class="flex flex-col gap-1 py-2.5 pr-2"
              >
                <% ev = EvidenceArtifacts.gate_evidence(gate, gate, @v) %>
                <div class="flex flex-wrap items-center gap-x-2 gap-y-1">
                  <span class="shrink-0 font-mono text-[11.5px] font-semibold text-pine-fg">
                    {gate["id"] || "EV"}
                  </span>
                  <span class="inline-flex items-center gap-1 rounded-badge bg-surface px-1.5 py-0.5 text-[10.5px] font-semibold text-ink-2">
                    <.evidence_kind_icon kind={ev.kind} />
                    <span>{ev.epistemic["label"]}</span>
                  </span>
                  <span class="text-[13.5px] font-semibold text-ink">
                    {gate["title"] || gate["type"] || "Verification gate"}
                  </span>
                  <span
                    :if={gate_claim_line(gate, @plan)}
                    class="text-[12.5px] text-ink-2"
                  >
                    — {gate_claim_line(gate, @plan)}
                  </span>
                </div>
                <div :if={non_blank(gate["command"])} class="pl-1">
                  <code class="inline-block max-w-full rounded-badge bg-canvas px-1.5 py-0.5 font-mono text-[11px] text-ink-2">
                    <.slash_breakable text={gate["command"]} />
                  </code>
                </div>
              </div>
            </div>

            <div
              :if={@merge_gates == []}
              class="py-3 text-[13px] text-muted"
            >
              No automated merge gates were derived for this diff. Inspect or edit
              <code class="font-mono text-[12px]">evidence-plan.json</code> to add checks.
            </div>

            <div
              :if={@exclusions != [] or @gaps != []}
              class="flex flex-wrap items-center gap-2 border-t border-hairline py-2 text-[12px]"
            >
              <span
                :for={ex <- Enum.take(@exclusions, 3)}
                class="inline-flex items-center gap-1 rounded-badge bg-canvas px-2 py-0.5 text-ink-2"
              >
                <b class="font-mono text-muted">{ex.id}</b>
                <span>Excluded: {ex.label}</span>
              </span>
              <span
                :for={gap <- Enum.take(@gaps, 3)}
                class="inline-flex items-center gap-1 rounded-badge bg-caution-bg px-2 py-0.5 text-caution-fg"
              >
                <b class="font-mono">{gap.id}</b>
                <span>Capability gap: {gap.label}</span>
              </span>
            </div>

            <%= if @show_inline_pr_form? do %>
              <.inline_pr_form
                run_id={@run_id}
                result_id={@latest_result_id}
                pr_form={@pr_form}
                primary_cta={@primary_cta}
                drafting_pr_copy?={@drafting_pr_copy?}
                utility_model_label={@utility_model_label}
              />
            <% else %>
              <div class="flex flex-wrap items-center justify-between gap-2 border-t border-hairline pt-3 pb-1">
                <div class="flex flex-wrap items-center gap-2">
                  <button
                    :if={@verification_id}
                    id={"run-verification-btn-#{@verification_id}"}
                    type="button"
                    phx-click="run_verification"
                    phx-value-verification_id={@verification_id}
                    disabled={@verification_active? or @run_active?}
                    class={[
                      "inline-flex h-8 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control px-3.5 text-[12.5px] font-semibold disabled:opacity-50",
                      @primary_cta == :verification_run && "bg-cta text-white hover:bg-cta-hover",
                      @primary_cta != :verification_run &&
                        "border border-border-strong bg-white text-ink hover:bg-surface"
                    ]}
                  >
                    <.play_icon />
                    <span>Run verification</span>
                  </button>
                  <button
                    :if={@verification_id}
                    id={"inspect-verification-plan-btn-#{@verification_id}"}
                    type="button"
                    phx-click="open_verification_plan"
                    phx-value-verification_id={@verification_id}
                    class="inline-flex h-8 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface"
                  >
                    <.file_doc_icon />
                    <span>Inspect plan</span>
                  </button>
                  <button
                    :if={@run_id}
                    type="button"
                    phx-click="plan_verification"
                    phx-value-run_id={@run_id}
                    disabled={@verification_active?}
                    class="inline-flex h-8 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-medium text-ink-2 hover:bg-surface disabled:opacity-50"
                  >
                    <.refresh_icon />
                    <span>Regenerate</span>
                  </button>
                  <button
                    :if={@can_open_pr?}
                    type="button"
                    phx-click="start_open_pr"
                    phx-value-run_id={@run_id}
                    phx-value-result_id={@latest_result_id}
                    phx-value-location="verification"
                    class="inline-flex h-8 cursor-pointer items-center whitespace-nowrap rounded-control px-2.5 text-[12.5px] font-medium text-muted hover:bg-surface hover:text-ink"
                  >
                    Open PR anyway
                  </button>
                </div>
                <span class="inline-flex items-center gap-1 font-mono text-[11px] text-muted">
                  <.key_icon />
                  <span>Signed locally with Ed25519</span>
                </span>
              </div>
            <% end %>
          </article>
        <% "running" -> %>
          <article
            aria-label="Running verification"
            class="border-l-[3px] border-l-pine bg-white pl-4"
          >
            <div class="-ml-4 border-b border-pine-border/70 bg-pine-bg/45 py-2.5 pl-4 pr-3">
              <div class="flex flex-wrap items-center justify-between gap-2">
                <div class="flex items-center gap-2">
                  <span
                    class="inline-block h-2.5 w-2.5 animate-pulse rounded-pill bg-pine"
                    aria-hidden="true"
                  ></span>
                  <span class="text-[14px] font-semibold text-ink">
                    Running verification · {@done_count} of {@total_count} {if @total_count == 1,
                      do: "gate",
                      else: "gates"} done
                  </span>
                </div>
                <span class="font-mono text-[11.5px] tabular-nums text-pine-fg">
                  {@elapsed_label} · isolated snapshot
                </span>
              </div>
              <progress
                value={if @total_count > 0, do: @progress_pct}
                max="100"
                aria-label="Verification progress"
                class="usage-meter usage-meter-ok mt-2"
              />
            </div>

            <ul class="divide-y divide-hairline text-[13px]">
              <li
                :for={gate <- @verdict_gates}
                class={[
                  "py-2.5 pr-2",
                  gate["status"] == "running" && "-ml-4 bg-pine-bg/20 pl-4"
                ]}
              >
                <div class="flex items-center justify-between gap-3">
                  <div class="flex min-w-0 items-center gap-2.5">
                    <%= case gate["status"] do %>
                      <% "passed" -> %>
                        <span class="flex h-5 w-5 shrink-0 items-center justify-center rounded-pill bg-pine-bg text-pine-fg">
                          <.check_icon />
                        </span>
                      <% "failed" -> %>
                        <span class="flex h-5 w-5 shrink-0 items-center justify-center rounded-pill bg-error-bg text-error-fg">
                          <.x_icon />
                        </span>
                      <% "running" -> %>
                        <span class="flex h-5 w-5 shrink-0 items-center justify-center rounded-pill border border-pine bg-white">
                          <span class="h-2 w-2 animate-pulse rounded-pill bg-pine"></span>
                        </span>
                      <% _ -> %>
                        <span class="flex h-5 w-5 shrink-0 items-center justify-center rounded-pill border border-input-border bg-white">
                          <span class="h-1.5 w-1.5 rounded-pill bg-muted"></span>
                        </span>
                    <% end %>
                    <span class={[
                      "shrink-0 font-mono text-[12px] font-semibold",
                      gate["status"] == "passed" && "text-pine-fg",
                      gate["status"] == "failed" && "text-error-fg",
                      gate["status"] == "running" && "text-ink",
                      gate["status"] not in ["passed", "failed", "running"] && "text-muted"
                    ]}>
                      {gate["id"]}
                    </span>
                    <span class={[
                      "truncate",
                      gate["status"] == "running" && "font-semibold text-ink",
                      gate["status"] == "passed" && "font-medium text-ink",
                      gate["status"] == "failed" && "font-semibold text-ink",
                      gate["status"] not in ["passed", "failed", "running"] &&
                        "font-medium text-ink-2"
                    ]}>
                      {gate["title"]}
                    </span>
                    <span
                      :if={non_blank(gate["command"])}
                      class="hidden truncate font-mono text-[11.5px] text-muted sm:inline"
                    >
                      {gate["command"]}
                    </span>
                  </div>

                  <span class={[
                    "shrink-0 font-mono text-[12px] tabular-nums",
                    gate["status"] == "passed" && "text-pine-fg",
                    gate["status"] == "failed" && "font-semibold text-error-fg",
                    gate["status"] == "running" && "font-semibold text-pine-fg",
                    gate["status"] not in ["passed", "failed", "running"] && "text-muted"
                  ]}>
                    <%= case gate["status"] do %>
                      <% "passed" -> %>
                        ✓ passed{format_gate_duration_suffix(gate["duration_ms"])}
                      <% "failed" -> %>
                        ✕ failed{format_gate_duration_suffix(gate["duration_ms"])}
                      <% "running" -> %>
                        ● running…
                      <% _ -> %>
                        ○ queued
                    <% end %>
                  </span>
                </div>
                <p
                  :if={gate["status"] == "running" and not is_nil(non_blank(gate["output_tail"]))}
                  class="mt-1.5 truncate pl-7 font-mono text-[11.5px] text-muted"
                >
                  {first_tail_line(gate["output_tail"])}
                </p>
              </li>
            </ul>

            <div class="flex flex-wrap items-center justify-between gap-2 border-t border-hairline pt-2.5 pb-1">
              <span class="text-[12px] text-muted">
                Switching threads keeps verification running in the background.
              </span>
              <button
                id="stop-verification-btn"
                type="button"
                phx-click="stop_verification"
                class="inline-flex h-8 shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control border border-error-border bg-white px-3 text-[12.5px] font-semibold text-error-fg hover:bg-error-bg"
              >
                <.stop_square_icon />
                <span>Stop verification</span>
              </button>
            </div>
          </article>
        <% "safe" -> %>
          <article
            aria-label="SAFE verification verdict"
            class="border-l-[3px] border-l-pine bg-white pl-4"
          >
            <div class="-ml-4 border-b border-hairline bg-pine-bg/55 py-3 pl-4 pr-3">
              <div class="flex flex-wrap items-center justify-between gap-2">
                <div class="flex flex-wrap items-center gap-2">
                  <span class="inline-flex items-center gap-1 rounded-pill bg-pine px-2.5 py-0.5 font-mono text-[11.5px] font-semibold text-white">
                    <.check_icon />
                    <span>SAFE</span>
                  </span>
                  <span class="text-[14.5px] font-semibold text-ink">
                    Merge ready · {@passed_count}/{@total_count} merge {if @total_count == 1,
                      do: "gate",
                      else: "gates"} passed
                  </span>
                </div>
                <span
                  :if={@signed?}
                  class="inline-flex items-center gap-1 font-mono text-[11.5px] font-semibold text-pine-fg"
                >
                  <.key_icon />
                  <span>Signed Ed25519</span>
                </span>
              </div>

              <.phase_strip phases={@phases} />

              <div class="mt-2 flex flex-wrap items-center gap-x-3 gap-y-0.5 font-mono text-[11px] text-ink-2">
                <span :if={@short_sha}>
                  Commit <b class="text-ink">{@short_sha}</b> + working tree verified
                </span>
                <span :if={@short_sha && @telemetry_summary}>·</span>
                <span :if={@telemetry_summary}>
                  Telemetry: <b class="text-pine-fg">{@telemetry_summary.error_logs} error logs</b>
                  · <b class="text-pine-fg">{@telemetry_summary.outbound_hosts} stray hosts</b>
                </span>
                <span :if={@total_duration_label}>·</span>
                <span :if={@total_duration_label}>Total {@total_duration_label}</span>
              </div>
            </div>

            <.evidence_filter_bar
              :if={length(@available_kinds) > 1}
              kinds={@available_kinds}
              active={@evidence_filter}
              total_count={length(@enriched_gates)}
            />

            <div :if={@filtered_gates != []} class="divide-y divide-hairline">
              <.proof_ledger_row
                :for={row <- @filtered_gates}
                row={row}
                verification_id={@verification_id}
                selected?={@selected_gate_id == row.gate["id"]}
                reviews={@reviews}
              />
            </div>

            <div
              :if={@exclusions != [] or @gaps != [] or @impact_notices != []}
              class="flex flex-wrap items-center gap-2 border-t border-hairline py-2 text-[11.5px] text-ink-2"
            >
              <span class="font-mono text-[10.5px] font-semibold uppercase tracking-wide text-muted">
                Limits &amp; scope:
              </span>
              <span
                :for={notice <- Enum.take(@impact_notices, 2)}
                class="rounded-badge bg-caution-bg px-1.5 py-0.5 text-[11px] font-medium text-caution-fg"
              >
                {notice.kind}: {notice.text}
              </span>
              <span :for={ex <- Enum.take(@exclusions, 2)} class="text-muted">
                <b class="font-mono text-ink-2">{ex.id}</b> {ex.label}
              </span>
              <span :for={gap <- Enum.take(@gaps, 2)} class="text-caution-fg">
                <b class="font-mono">{gap.id}</b> {gap.label}
              </span>
            </div>

            <%= if @show_inline_pr_form? do %>
              <.inline_pr_form
                run_id={@run_id}
                result_id={@latest_result_id}
                pr_form={@pr_form}
                primary_cta={@primary_cta}
                drafting_pr_copy?={@drafting_pr_copy?}
                utility_model_label={@utility_model_label}
              />
            <% else %>
              <div class="flex flex-wrap items-center justify-between gap-3 border-t border-hairline pt-3 pb-1">
                <div class="flex flex-wrap items-center gap-2">
                  <button
                    :if={@can_open_pr?}
                    id={"verification-open-pr-btn-#{@verification_id}"}
                    type="button"
                    phx-click="start_open_pr"
                    phx-value-run_id={@run_id}
                    phx-value-result_id={@latest_result_id}
                    phx-value-location="verification"
                    class={[
                      "inline-flex h-8 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control px-3.5 text-[12.5px] font-semibold",
                      @primary_cta == :verification_open_pr &&
                        "bg-cta text-white hover:bg-cta-hover",
                      @primary_cta != :verification_open_pr &&
                        "border border-border-strong bg-white text-ink hover:bg-surface"
                    ]}
                  >
                    <.pr_icon />
                    <span>Open pull request</span>
                  </button>
                  <button
                    :if={not is_nil(@verification_id) and @has_plan?}
                    type="button"
                    phx-click="open_verification_plan"
                    phx-value-verification_id={@verification_id}
                    phx-value-tab="pr"
                    class="inline-flex h-8 cursor-pointer items-center whitespace-nowrap rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface"
                  >
                    PR receipts
                  </button>
                  <button
                    :if={not is_nil(@verification_id) and @has_plan?}
                    type="button"
                    phx-click="open_verification_plan"
                    phx-value-verification_id={@verification_id}
                    class="inline-flex h-8 cursor-pointer items-center whitespace-nowrap rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-medium text-ink-2 hover:bg-surface"
                  >
                    Inspect plan
                  </button>
                  <button
                    :if={@verification_id}
                    type="button"
                    phx-click="run_verification"
                    phx-value-verification_id={@verification_id}
                    disabled={@verification_active? or @run_active?}
                    class="inline-flex h-8 cursor-pointer items-center gap-1 whitespace-nowrap rounded-control px-2.5 text-[12.5px] font-medium text-muted hover:bg-surface hover:text-ink disabled:opacity-50"
                  >
                    <.refresh_icon />
                    <span>Re-run</span>
                  </button>
                </div>
                <span :if={@can_open_pr?} class="text-[12px] font-medium text-pine-fg">
                  Verification summary will be attached to PR
                </span>
              </div>
            <% end %>
          </article>
        <% "unsafe" -> %>
          <article
            aria-label="UNSAFE verification verdict"
            class="border-l-[3px] border-l-error bg-white pl-4"
          >
            <div class="-ml-4 border-b border-error-border bg-error-bg/70 py-3 pl-4 pr-3">
              <div class="flex flex-wrap items-center justify-between gap-2">
                <div class="flex flex-wrap items-center gap-2">
                  <span class="inline-flex items-center gap-1 rounded-pill bg-error px-2.5 py-0.5 font-mono text-[11.5px] font-semibold text-white">
                    <.x_icon />
                    <span>UNSAFE</span>
                  </span>
                  <span class="text-[14.5px] font-semibold text-ink">
                    {@passed_count}/{@total_count} passed · {@failed_count} failed
                    <span :if={@impact_notices != []}>
                      · {length(@impact_notices)} impact {if length(@impact_notices) == 1,
                        do: "warning",
                        else: "warnings"}
                    </span>
                  </span>
                </div>
                <span class="font-mono text-[11.5px] font-semibold text-error-fg">
                  Fail-closed{if @signed?, do: " · Signed Ed25519", else: ""}
                </span>
              </div>
              <.phase_strip phases={@phases} />
            </div>

            <.evidence_filter_bar
              :if={length(@available_kinds) > 1}
              kinds={@available_kinds}
              active={@evidence_filter}
              total_count={length(@enriched_gates)}
            />

            <div class="divide-y divide-hairline">
              <.proof_ledger_row
                :for={row <- @filtered_gates}
                row={row}
                verification_id={@verification_id}
                selected?={@selected_gate_id == row.gate["id"]}
                reviews={@reviews}
                show_failure_excerpt?={true}
              />
            </div>

            <div
              :if={@blockers != [] and @failed_count == 0}
              class="-ml-4 border-t border-error-border bg-error-bg/35 py-2.5 pl-4 pr-3 text-[13px] text-error-fg"
            >
              <p :for={b <- @blockers} class="mt-1 first:mt-0">
                <b class="font-mono">{b["gateId"] || b["code"] || "BLOCKER"}:</b>
                {b["message"]}
              </p>
            </div>

            <div
              :if={@impact_notices != []}
              class="-ml-4 border-t border-hairline bg-caution-bg/40 py-2 pl-4 pr-3 text-[12.5px] text-caution-fg"
            >
              <p
                :for={notice <- Enum.take(@impact_notices, 2)}
                class="flex items-center gap-1.5"
              >
                <span class="shrink-0"><.alert_triangle_icon /></span>
                <span>
                  <b class="font-semibold">{notice.kind}:</b> {notice.text}
                </span>
              </p>
            </div>

            <%= if @show_inline_pr_form? do %>
              <.inline_pr_form
                run_id={@run_id}
                result_id={@latest_result_id}
                pr_form={@pr_form}
                primary_cta={@primary_cta}
                drafting_pr_copy?={@drafting_pr_copy?}
                utility_model_label={@utility_model_label}
              />
            <% else %>
              <div class="flex flex-wrap items-center justify-between gap-2 border-t border-hairline pt-3 pb-1">
                <div class="flex flex-wrap items-center gap-2">
                  <button
                    :if={@verification_id}
                    id={"fix-failing-gates-btn-#{@verification_id}"}
                    type="button"
                    phx-click="resume_from_verification_failure"
                    phx-value-verification_id={@verification_id}
                    disabled={@run_active? or @planner_active? or @verification_active?}
                    class={[
                      "inline-flex h-8 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control px-3.5 text-[12.5px] font-semibold disabled:opacity-50",
                      @primary_cta == :verification_fix_gates &&
                        "bg-cta text-white hover:bg-cta-hover",
                      @primary_cta != :verification_fix_gates &&
                        "border border-border-strong bg-white text-ink hover:bg-surface"
                    ]}
                  >
                    <.wrench_icon />
                    <span>Fix failing gates (Resume run)</span>
                  </button>
                  <button
                    :if={@verification_id}
                    type="button"
                    phx-click="run_verification"
                    phx-value-verification_id={@verification_id}
                    disabled={@verification_active? or @run_active?}
                    class="inline-flex h-8 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface disabled:opacity-50"
                  >
                    <.refresh_icon />
                    <span>Re-run</span>
                  </button>
                  <button
                    :if={@can_open_pr?}
                    type="button"
                    phx-click="start_open_pr"
                    phx-value-run_id={@run_id}
                    phx-value-result_id={@latest_result_id}
                    phx-value-location="verification"
                    class="inline-flex h-8 cursor-pointer items-center whitespace-nowrap rounded-control px-2.5 text-[12.5px] font-medium text-muted hover:bg-surface hover:text-ink"
                  >
                    Open PR anyway
                  </button>
                </div>
                <span class="text-[12px] text-muted">
                  Sends failing gate excerpts to Builder
                </span>
              </div>
            <% end %>
          </article>
        <% "incomplete" -> %>
          <article
            aria-label="INCOMPLETE verification verdict"
            class="border-l-[3px] border-l-waypoint bg-white pl-4"
          >
            <div class="-ml-4 flex flex-wrap items-center justify-between gap-2 border-b border-caution-border bg-caution-bg/70 py-2.5 pl-4 pr-3">
              <div class="flex flex-wrap items-center gap-2">
                <span class="inline-flex items-center gap-1 rounded-pill bg-caution-fg px-2.5 py-0.5 font-mono text-[11.5px] font-semibold text-white">
                  <.alert_triangle_icon />
                  <span>INCOMPLETE</span>
                </span>
                <span class="text-[14px] font-semibold text-ink">
                  {@passed_count}/{@total_count} automated {if @total_count == 1,
                    do: "gate",
                    else: "gates"} passed · pending checks
                </span>
              </div>
              <span
                :if={@signed?}
                class="font-mono text-[11.5px] font-semibold text-caution-fg"
              >
                Signed Ed25519
              </span>
            </div>

            <ul class="divide-y divide-hairline text-[13px]">
              <li
                :if={@passed_count > 0}
                class="flex items-center justify-between gap-2 py-2 pr-2"
              >
                <span class="flex items-center gap-2">
                  <span class="text-pine-fg"><.check_icon /></span>
                  <span class="text-ink-2">
                    {@passed_count} automated {if @passed_count == 1, do: "gate", else: "gates"} passed locally
                  </span>
                </span>
                <span class="font-mono text-[11.5px] text-pine-fg">
                  {@passed_count}/{@passed_count} exit 0
                </span>
              </li>

              <li
                :for={blocker <- @blockers}
                class="-ml-4 flex items-center justify-between gap-2 bg-caution-bg/35 py-2.5 pl-4 pr-3"
              >
                <div class="min-w-0">
                  <div class="flex flex-wrap items-center gap-2">
                    <span class="text-caution-fg"><.alert_triangle_icon /></span>
                    <span class="font-mono text-[12px] font-semibold text-caution-fg">
                      {blocker["gateId"] || blocker["code"] || "CHECK"}
                    </span>
                    <span class="font-semibold text-ink">
                      {blocker["message"] || "Manual or environment-scoped check pending"}
                    </span>
                  </div>
                </div>
                <span class="shrink-0 font-mono text-[11.5px] text-caution-fg">
                  not run locally
                </span>
              </li>

              <li
                :for={gap <- Enum.take(@gaps, 3)}
                class="-ml-4 flex items-center justify-between gap-2 bg-caution-bg/20 py-2 pl-4 pr-3"
              >
                <div class="flex min-w-0 items-center gap-2">
                  <span class="font-mono text-[12px] font-semibold text-caution-fg">
                    {gap.id}
                  </span>
                  <span class="truncate text-[12.5px] text-ink-2">{gap.label}</span>
                </div>
                <span class="shrink-0 font-mono text-[11px] text-caution-fg">capability gap</span>
              </li>
            </ul>

            <%= if @show_inline_pr_form? do %>
              <.inline_pr_form
                run_id={@run_id}
                result_id={@latest_result_id}
                pr_form={@pr_form}
                primary_cta={@primary_cta}
                drafting_pr_copy?={@drafting_pr_copy?}
                utility_model_label={@utility_model_label}
              />
            <% else %>
              <div class="flex flex-wrap items-center justify-between gap-2 border-t border-hairline pt-3 pb-1">
                <div class="flex flex-wrap items-center gap-2">
                  <button
                    :if={@can_open_pr?}
                    id={"verification-open-pr-btn-#{@verification_id}"}
                    type="button"
                    phx-click="start_open_pr"
                    phx-value-run_id={@run_id}
                    phx-value-result_id={@latest_result_id}
                    phx-value-location="verification"
                    class={[
                      "inline-flex h-8 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control px-3.5 text-[12.5px] font-semibold",
                      @primary_cta == :verification_open_pr &&
                        "bg-cta text-white hover:bg-cta-hover",
                      @primary_cta != :verification_open_pr &&
                        "border border-border-strong bg-white text-ink hover:bg-surface"
                    ]}
                  >
                    <.pr_icon />
                    <span>Open pull request</span>
                  </button>
                  <button
                    :if={@verification_id}
                    type="button"
                    phx-click="run_verification"
                    phx-value-verification_id={@verification_id}
                    disabled={@verification_active? or @run_active?}
                    class="inline-flex h-8 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface disabled:opacity-50"
                  >
                    <.refresh_icon />
                    <span>Re-run</span>
                  </button>
                  <button
                    :if={not is_nil(@verification_id) and @has_plan?}
                    type="button"
                    phx-click="open_verification_plan"
                    phx-value-verification_id={@verification_id}
                    class="inline-flex h-8 cursor-pointer items-center whitespace-nowrap rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-medium text-ink-2 hover:bg-surface"
                  >
                    Inspect plan
                  </button>
                </div>
                <span class="text-[12px] text-muted">Pending checks noted in PR body</span>
              </div>
            <% end %>
          </article>
        <% _unavailable_or_error -> %>
          <article
            aria-label="Local verification unavailable"
            class="border-l-[3px] border-l-border-strong bg-white pl-4"
          >
            <div class="-ml-4 flex flex-wrap items-center justify-between gap-2 border-b border-hairline bg-surface py-2.5 pl-4 pr-3">
              <div class="flex items-center gap-2">
                <span class="text-muted"><.alert_triangle_icon /></span>
                <span class="text-[14px] font-semibold text-ink">
                  {if @status == "unavailable",
                    do: "Local verification runner unavailable",
                    else: "Verification could not complete"}
                </span>
              </div>
              <span class="rounded-pill bg-white px-2 py-0.5 font-mono text-[11px] font-medium text-muted ring-1 ring-border">
                Non-blocking
              </span>
            </div>

            <div class="py-2.5 pr-2 text-[13px] leading-[1.5] text-ink-2">
              <p>
                {(@v && non_blank(@v.error_message)) ||
                  non_blank(@message.body) ||
                  "Install Node.js and @pathguided/verification-planning to enable local signed verdicts, or open your pull request directly."}
              </p>
            </div>

            <%= if @show_inline_pr_form? do %>
              <.inline_pr_form
                run_id={@run_id}
                result_id={@latest_result_id}
                pr_form={@pr_form}
                primary_cta={@primary_cta}
                drafting_pr_copy?={@drafting_pr_copy?}
                utility_model_label={@utility_model_label}
              />
            <% else %>
              <div class="flex flex-wrap items-center justify-between gap-2 border-t border-hairline pt-3 pb-1">
                <div class="flex flex-wrap items-center gap-2">
                  <button
                    :if={@can_open_pr?}
                    id={"verification-open-pr-btn-#{@verification_id || @message.id}"}
                    type="button"
                    phx-click="start_open_pr"
                    phx-value-run_id={@run_id}
                    phx-value-result_id={@latest_result_id}
                    phx-value-location="verification"
                    class={[
                      "inline-flex h-8 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control px-3.5 text-[12.5px] font-semibold",
                      @primary_cta == :verification_open_pr &&
                        "bg-cta text-white hover:bg-cta-hover",
                      @primary_cta != :verification_open_pr &&
                        "border border-border-strong bg-white text-ink hover:bg-surface"
                    ]}
                  >
                    <.pr_icon />
                    <span>Open pull request</span>
                  </button>
                  <button
                    :if={@run_id}
                    id={"retry-verification-btn-#{@verification_id || @message.id}"}
                    type="button"
                    phx-click="plan_verification"
                    phx-value-run_id={@run_id}
                    disabled={@verification_active?}
                    class="inline-flex h-8 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface disabled:opacity-50"
                  >
                    <.refresh_icon />
                    <span>Retry</span>
                  </button>
                  <button
                    :if={not is_nil(@verification_id) and @has_plan?}
                    type="button"
                    phx-click="open_verification_plan"
                    phx-value-verification_id={@verification_id}
                    class="inline-flex h-8 cursor-pointer items-center whitespace-nowrap rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-medium text-ink-2 hover:bg-surface"
                  >
                    Inspect plan
                  </button>
                </div>
                <span class="text-[12px] text-muted">
                  You can still open a pull request at any time.
                </span>
              </div>
            <% end %>
          </article>
      <% end %>
    </div>
    """
  end

  # --- Proof Ledger Helpers (Phase Strip, Filter Bar, Clickable Gate Row + Inline Micro-Previews) ---

  attr :phases, :map, required: true

  defp phase_strip(assigns) do
    ~H"""
    <div class="mt-2 flex flex-wrap items-center gap-1.5 font-mono text-[10.5px]">
      <.phase_chip phase={@phases.merge} />
      <.phase_chip :if={@phases.deploy} phase={@phases.deploy} />
      <.phase_chip :if={@phases.post_deploy} phase={@phases.post_deploy} />
    </div>
    """
  end

  attr :phase, :map, required: true

  defp phase_chip(assigns) do
    ~H"""
    <span class={[
      "rounded-badge px-2 py-0.5 font-semibold ring-1",
      @phase.tone == :success && "bg-white text-pine-fg ring-pine-border",
      @phase.tone == :error && "bg-white text-error-fg ring-error-border",
      @phase.tone == :active && "bg-white text-pine-fg ring-pine-border",
      @phase.tone == :neutral && "bg-white text-muted ring-border"
    ]}>
      {@phase.label}
    </span>
    """
  end

  attr :kinds, :list, required: true
  attr :active, :string, default: "all"
  attr :total_count, :integer, required: true

  defp evidence_filter_bar(assigns) do
    ~H"""
    <div class="no-scrollbar flex items-center gap-1 overflow-x-auto border-b border-hairline py-2 pr-2 text-[11.5px]">
      <button
        type="button"
        phx-click="select_verification_evidence_filter"
        phx-value-filter="all"
        class={[
          "inline-flex min-h-[32px] shrink-0 cursor-pointer items-center rounded-control px-2.5 transition-colors md:h-6 md:min-h-0 md:px-2",
          @active == "all" && "bg-pine-bg font-semibold text-pine-fg",
          @active != "all" && "text-muted hover:bg-canvas hover:text-ink"
        ]}
      >
        All Evidence ({@total_count})
      </button>
      <button
        :for={kind <- @kinds}
        type="button"
        phx-click="select_verification_evidence_filter"
        phx-value-filter={kind}
        class={[
          "inline-flex min-h-[32px] shrink-0 cursor-pointer items-center rounded-control px-2.5 transition-colors md:h-6 md:min-h-0 md:px-2",
          @active == kind && "bg-pine-bg font-semibold text-pine-fg",
          @active != kind && "text-muted hover:bg-canvas hover:text-ink"
        ]}
      >
        {evidence_kind_filter_label(kind)}
      </button>
    </div>
    """
  end

  attr :row, :map, required: true
  attr :verification_id, :integer, default: nil
  attr :selected?, :boolean, default: false
  attr :reviews, :map, default: %{}
  attr :show_failure_excerpt?, :boolean, default: false

  defp proof_ledger_row(assigns) do
    gate = assigns.row.gate
    ev = assigns.row.evidence
    failed? = gate["status"] == "failed"
    passed? = gate["status"] == "passed"
    falsified? = get_in(gate, ["falsified", "observed"]) == true

    assigns =
      assigns
      |> assign(:gate, gate)
      |> assign(:ev, ev)
      |> assign(:failed?, failed?)
      |> assign(:passed?, passed?)
      |> assign(:falsified?, falsified?)

    ~H"""
    <div class={[
      "-ml-4 py-2.5 pl-4 pr-3 transition-colors",
      @failed? && ((@selected? && "bg-error-bg/55") || "bg-error-bg/25 hover:bg-error-bg/40"),
      not @failed? && ((@selected? && "bg-pine-bg/45") || "hover:bg-canvas/70")
    ]}>
      <button
        id={"inspect-gate-row-#{@gate["id"]}"}
        type="button"
        phx-click="inspect_verification_gate"
        phx-value-verification_id={@verification_id}
        phx-value-gate_id={@gate["id"]}
        class="block w-full cursor-pointer text-left"
      >
        <div class="flex flex-wrap items-start justify-between gap-2">
          <div class="min-w-0 flex-1">
            <div class="flex flex-wrap items-center gap-1.5">
              <span class={[
                "font-mono text-[11px] font-semibold",
                @failed? && "text-error-fg",
                @passed? && "text-pine-fg",
                (not @failed? and not @passed?) && "text-muted"
              ]}>
                {if @row.claim_id, do: "#{@row.claim_id} → #{@gate["id"]}", else: @gate["id"]}
              </span>
              <span class="inline-flex items-center gap-1 rounded-badge bg-surface px-1.5 py-0.5 text-[10.5px] font-semibold text-ink-2">
                <.evidence_kind_icon kind={@ev.kind} />
                <span>{@ev.epistemic["label"]}</span>
              </span>
              <span
                :if={(@gate["phase"] || "merge") != "merge"}
                class="rounded-badge bg-caution-bg px-1.5 py-0.5 font-mono text-[10px] font-semibold uppercase text-caution-fg"
              >
                {@gate["phase"]}
              </span>
              <span
                :if={@falsified? and @passed?}
                class="rounded-badge bg-pine-bg px-1.5 py-0.5 font-mono text-[10px] font-semibold text-pine-fg"
              >
                Falsified ✓
              </span>
            </div>
            <div class="mt-1 text-[13.5px] font-semibold text-ink">
              {@row.claim_text || @gate["title"]}
            </div>
          </div>

          <div class="flex shrink-0 items-center gap-2 font-mono text-[11px] tabular-nums">
            <span :if={@passed?} class="font-semibold text-pine-fg">
              ✓ exit {@gate["exit_code"] || 0}{format_gate_duration_suffix(@gate["duration_ms"])}
            </span>
            <span :if={@failed?} class="font-semibold text-error-fg">
              ✕ exit {@gate["exit_code"] || 1}{format_gate_duration_suffix(@gate["duration_ms"])}
            </span>
            <span
              :if={@passed? and @gate["signed"] == true}
              class="hidden rounded-badge bg-surface px-1.5 py-0.5 text-[10.5px] text-ink-2 xl:inline"
            >
              Signed Ed25519
            </span>
            <span class={[
              "font-sans text-[11px] font-medium",
              @selected? && "text-pine-fg",
              not @selected? && "text-muted"
            ]}>
              {if @selected?, do: "Inspecting →", else: "Inspect"}
            </span>
          </div>
        </div>

        <.inline_evidence_preview
          gate={@gate}
          ev={@ev}
          verification_id={@verification_id}
          reviews={@reviews}
        />
      </button>

      <pre
        :if={@show_failure_excerpt? and @failed? and not is_nil(non_blank(@gate["output_tail"]))}
        class="mt-2 max-h-44 overflow-auto border-l-[3px] border-l-error bg-white px-3 py-2 font-mono text-[11.5px] leading-[1.55] text-ink-2"
      ><code>{@gate["output_tail"]}</code></pre>
    </div>
    """
  end

  attr :gate, :map, required: true
  attr :ev, :map, required: true
  attr :verification_id, :integer, default: nil
  attr :reviews, :map, default: %{}

  defp inline_evidence_preview(assigns) do
    data = assigns.ev.data || %{}
    assigns = assign(assigns, :data, data)

    ~H"""
    <%= case @ev.kind do %>
      <% "visual" when @ev.structured? -> %>
        <% captures = Map.get(@data, "captures", []) %>
        <% checks = Map.get(@data, "checks", %{}) %>
        <% approved? = Map.get(@reviews, "visual_approved:#{@gate["id"]}") == true %>
        <div class="mt-2 flex flex-wrap items-center gap-3 text-[11.5px] text-muted">
          <div class="flex items-center gap-1.5">
            <%= for cap <- Enum.take(captures, 2) do %>
              <%= if is_binary(cap["path"]) and @verification_id do %>
                <img
                  src={"/verifications/#{@verification_id}/artifacts/#{cap["path"]}"}
                  alt={cap["label"] || "App capture"}
                  class="h-[32px] w-[50px] shrink-0 rounded-[4px] border border-border bg-white object-cover"
                />
              <% else %>
                <span class="inline-flex h-[26px] items-center rounded-[4px] border border-border bg-white px-2 font-mono text-[10px] text-ink-2">
                  {cap["viewport"] || cap["label"] || "Capture"}
                </span>
              <% end %>
            <% end %>
          </div>
          <span>
            <b class="font-medium text-ink-2">{length(captures)} {if length(captures) == 1,
              do: "capture",
              else: "captures"}</b>
            · {checks["consoleErrors"] || "—"} console err · {checks["uxAuditFindings"] || "—"} UX findings
            <span :if={approved?} class="ml-1 font-semibold text-pine-fg">· Human reviewed ✓</span>
          </span>
        </div>
      <% "coverage" when @ev.structured? -> %>
        <% diff_pct = @data["diffPct"] || 0 %>
        <% delta = @data["diffDeltaPct"] %>
        <div class="mt-2 flex flex-wrap items-center gap-3 text-[11.5px]">
          <div class="flex items-center gap-2">
            <div class="w-24">
              <progress
                value={min(100, round(diff_pct))}
                max="100"
                aria-label="Diff coverage percentage"
                class="usage-meter usage-meter-ok"
              />
            </div>
            <span class="font-mono font-semibold text-pine-fg">{diff_pct}% diff</span>
            <span
              :if={is_number(delta)}
              class="rounded-badge bg-pine-bg px-1.5 py-0.5 font-mono text-[10.5px] font-semibold text-pine-fg"
            >
              {if delta >= 0, do: "+#{delta}%", else: "#{delta}%"}
            </span>
          </div>
          <span class="text-muted">
            {if @data["testsTotal"],
              do: "#{@data["testsPassed"] || "—"}/#{@data["testsTotal"]} tests passed · ",
              else: ""}{@data["changedLinesCovered"] || 0}/{@data["changedLinesTotal"] || 0} changed lines
          </span>
        </div>
      <% "security" when @ev.structured? -> %>
        <% c = Map.get(@data, "counts", %{}) %>
        <% stray = host_count(get_in(@data, ["egress", "strayHosts"])) %>
        <div class="mt-2 flex flex-wrap items-center gap-1.5 font-mono text-[11px]">
          <span class={[
            "rounded-badge px-1.5 py-0.5",
            (c["critical"] || 0) > 0 && "bg-error-bg font-semibold text-error-fg",
            c["critical"] == 0 && "bg-canvas text-muted"
          ]}>
            {c["critical"] || "—"} Crit
          </span>
          <span class={[
            "rounded-badge px-1.5 py-0.5",
            (c["high"] || 0) > 0 && "bg-error-bg font-semibold text-error-fg",
            c["high"] == 0 && "bg-canvas text-muted"
          ]}>
            {c["high"] || "—"} High
          </span>
          <span class="rounded-badge bg-canvas px-1.5 py-0.5 text-muted">
            {c["medium"] || "—"} Med
          </span>
          <span class={[
            "rounded-badge px-1.5 py-0.5",
            (c["low"] || 0) > 0 && "bg-caution-bg font-medium text-caution-fg",
            c["low"] == 0 && "bg-canvas text-muted"
          ]}>
            {c["low"] || "—"} Low
          </span>
          <span class="font-sans text-[11.5px] text-muted">
            · {stray} stray hosts{if @ev.summary && not String.contains?(@ev.summary, "stray host"),
              do: " · #{@ev.summary}",
              else: ""}
          </span>
        </div>
      <% "performance" when @ev.structured? -> %>
        <% m = Map.get(@data, "metrics", %{}) %>
        <% budget = get_in(@data, ["budget", "p95Ms"]) %>
        <% p95 = m["p95Ms"] %>
        <% over? = is_number(p95) and is_number(budget) and p95 > budget %>
        <% scale =
          max(if(is_number(budget), do: budget * 2, else: 100), if(is_number(p95), do: p95, else: 0))
          |> max(1) %>
        <% bar_pct = if is_number(p95), do: round(p95 * 100 / scale), else: 0 %>
        <% budget_pct = if is_number(budget), do: budget * 100 / scale %>
        <div class="mt-2 flex flex-wrap items-center gap-3 text-[11.5px]">
          <div :if={is_number(p95)} class="flex items-center gap-2">
            <svg
              viewBox="0 0 100 8"
              preserveAspectRatio="none"
              class="block h-2 w-24 overflow-hidden rounded-pill bg-surface"
              aria-hidden="true"
            >
              <rect
                x="0"
                y="0"
                width={bar_pct}
                height="8"
                rx="4"
                class={if over?, do: "fill-error", else: "fill-pine"}
              />
              <line
                :if={is_number(budget)}
                x1={budget_pct}
                y1="0"
                x2={budget_pct}
                y2="8"
                stroke="currentColor"
                stroke-width="2"
                class="text-ink/70"
              />
            </svg>
            <span class={[
              "font-mono font-semibold",
              over? && "text-error-fg",
              not over? && "text-pine-fg"
            ]}>
              p95 {p95}ms
            </span>
            <span :if={is_number(budget)} class="font-mono text-[10.5px] text-muted">
              / {budget}ms
            </span>
          </div>
          <span class={[
            m["nPlusOne"] && "font-semibold text-error-fg",
            m["nPlusOne"] != true && "text-muted"
          ]}>
            {if is_integer(m["sqlQueries"]),
              do: "#{m["sqlQueries"]} SQL queries#{n_plus_one_label(m["nPlusOne"])}",
              else: @ev.summary}
          </span>
        </div>
      <% "migration" when @ev.structured? -> %>
        <% steps = Map.get(@data, "steps", []) %>
        <div class="mt-2 flex flex-wrap items-center gap-1.5 font-mono text-[10.5px] text-pine-fg">
          <%= for {step, idx} <- Enum.with_index(steps, 1) do %>
            <span class={[
              "rounded-badge px-1.5 py-0.5",
              step["status"] == "failed" && "bg-error-bg text-error-fg",
              step["status"] == "passed" && "bg-pine-bg text-pine-fg"
            ]}>
              {idx}. {step["name"]} {step_marker(step["status"])}
            </span>
          <% end %>
        </div>
      <% _ -> %>
        <div
          :if={non_blank(@gate["proof"]) || non_blank(@gate["title"])}
          class="mt-1 text-[12px] text-muted"
        >
          <span class="font-medium text-ink-2">{@gate["title"]}</span>
          <span :if={non_blank(@gate["proof"])}> · {@gate["proof"]}</span>
        </div>
    <% end %>
    """
  end

  # --- Right-Hand 4-Tab Multi-Modal Evidence Inspector Drawer ---

  attr :verification, :map, required: true
  attr :tab, :atom, default: :structured
  attr :selected_gate_id, :string, default: nil
  attr :visual_capture_id, :string, default: nil
  attr :coverage_file, :string, default: nil
  attr :plan_json_text, :string, default: ""
  attr :plan_saved_json_text, :string, default: ""
  attr :plan_error, :string, default: nil
  attr :verification_active?, :boolean, default: false
  attr :primary_cta, :atom, required: true

  def verification_plan_drawer(assigns) do
    v = assigns.verification
    plan = (v && v.plan_json) || %{}
    contract = (v && v.contract_json) || %{}
    verdict = (v && v.verdict_json) || %{}
    reviews = Map.get(verdict, "reviews", %{})
    dirty? = assigns.plan_json_text != assigns.plan_saved_json_text
    json_valid? = is_nil(assigns.plan_error) and json_parseable?(assigns.plan_json_text)

    claims = extract_claims(plan)
    hypotheses = Map.get(plan, "failureHypotheses", [])
    merge_gates = extract_merge_gates(plan)
    enriched_gates = enrich_gates(EvidenceArtifacts.gates(plan, verdict), plan, v)

    selected_row =
      Enum.find(enriched_gates, &(&1.gate["id"] == assigns.selected_gate_id)) ||
        List.first(enriched_gates)

    exclusions = extract_exclusions(plan, contract)
    gaps = extract_open_gaps(plan)
    impact_notices = extract_impact_notices(contract)
    change_receipts = Map.get(plan, "changeReceipts", [])
    ai_notes = non_blank(contract["ai_notes"])
    pr_markdown = EvidenceArtifacts.format_pr_receipts_markdown(v)

    assigns =
      assigns
      |> assign(:plan, plan)
      |> assign(:contract, contract)
      |> assign(:verdict, verdict)
      |> assign(:reviews, reviews)
      |> assign(:dirty?, dirty?)
      |> assign(:json_valid?, json_valid?)
      |> assign(:claims, claims)
      |> assign(:hypotheses, hypotheses)
      |> assign(:merge_gates, merge_gates)
      |> assign(:enriched_gates, enriched_gates)
      |> assign(:selected_row, selected_row)
      |> assign(:exclusions, exclusions)
      |> assign(:gaps, gaps)
      |> assign(:impact_notices, impact_notices)
      |> assign(:change_receipts, change_receipts)
      |> assign(:ai_notes, ai_notes)
      |> assign(:pr_markdown, pr_markdown)

    ~H"""
    <div id="verification-plan-drawer" class="flex min-h-0 flex-1 flex-col">
      <header class="flex h-[52px] shrink-0 items-center justify-between gap-2 border-b border-hairline px-4">
        <div class="flex min-w-0 items-center gap-2">
          <h2 class="truncate font-mono text-[13.5px] font-semibold text-ink">
            evidence-plan.json
          </h2>
          <%= if @json_valid? do %>
            <span class="shrink-0 rounded-pill bg-pine-bg px-2 py-0.5 text-[11px] font-semibold text-pine-fg">
              Schema v2 valid
            </span>
          <% else %>
            <span class="shrink-0 rounded-pill bg-error-bg px-2 py-0.5 text-[11px] font-semibold text-error-fg">
              Invalid JSON
            </span>
          <% end %>
          <span
            :if={@dirty?}
            class="shrink-0 rounded-pill bg-caution-bg px-2 py-0.5 text-[11px] font-semibold text-caution-fg"
          >
            Unsaved
          </span>
        </div>
        <button
          type="button"
          phx-click="close_sidebar"
          aria-label="Close verification plan drawer"
          class="flex h-8 w-8 shrink-0 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-canvas hover:text-ink md:h-7 md:w-7"
        >
          <.x_icon />
        </button>
      </header>

      <div
        role="tablist"
        aria-label="Evidence inspector view mode"
        class="no-scrollbar flex h-[42px] shrink-0 items-center gap-4 overflow-x-auto border-b border-hairline bg-canvas/45 px-4 text-[12px] md:h-[40px]"
      >
        <button
          id="verification-drawer-tab-evidence"
          type="button"
          role="tab"
          phx-click="set_verification_drawer_tab"
          phx-value-tab="evidence"
          aria-selected={to_string(@tab == :evidence)}
          class={[
            "flex h-full shrink-0 cursor-pointer items-center border-b-2 transition-colors",
            @tab == :evidence && "border-pine font-semibold text-pine-fg",
            @tab != :evidence && "border-transparent font-medium text-muted hover:text-ink"
          ]}
        >
          Visual Evidence
        </button>
        <button
          id="verification-drawer-tab-structured"
          type="button"
          role="tab"
          phx-click="set_verification_drawer_tab"
          phx-value-tab="structured"
          aria-selected={to_string(@tab == :structured)}
          class={[
            "flex h-full shrink-0 cursor-pointer items-center border-b-2 transition-colors",
            @tab == :structured && "border-pine font-semibold text-pine-fg",
            @tab != :structured && "border-transparent font-medium text-muted hover:text-ink"
          ]}
        >
          Claims &amp; Gates
        </button>
        <button
          id="verification-drawer-tab-pr"
          type="button"
          role="tab"
          phx-click="set_verification_drawer_tab"
          phx-value-tab="pr"
          aria-selected={to_string(@tab == :pr)}
          class={[
            "flex h-full shrink-0 cursor-pointer items-center border-b-2 transition-colors",
            @tab == :pr && "border-pine font-semibold text-pine-fg",
            @tab != :pr && "border-transparent font-medium text-muted hover:text-ink"
          ]}
        >
          PR Receipts
        </button>
        <button
          id="verification-drawer-tab-json"
          type="button"
          role="tab"
          phx-click="set_verification_drawer_tab"
          phx-value-tab="json"
          aria-selected={to_string(@tab == :json)}
          class={[
            "flex h-full shrink-0 cursor-pointer items-center border-b-2 transition-colors",
            @tab == :json && "border-pine font-semibold text-pine-fg",
            @tab != :json && "border-transparent font-medium text-muted hover:text-ink"
          ]}
        >
          Edit JSON
        </button>
      </div>

      <%= case @tab do %>
        <% :evidence -> %>
          <div
            id="verification-evidence-viewer"
            class="min-h-0 flex-1 space-y-4 overflow-y-auto p-4 text-[12.5px]"
          >
            <%= if @selected_row do %>
              <% gate = @selected_row.gate %>
              <% ev = @selected_row.evidence %>
              <% failed? = gate["status"] == "failed" %>

              <!-- Gate Artifact Switcher Strip -->
              <div
                :if={length(@enriched_gates) > 1}
                class="flex flex-wrap items-center gap-1"
              >
                <button
                  :for={item <- @enriched_gates}
                  type="button"
                  phx-click="inspect_verification_gate"
                  phx-value-verification_id={@verification.id}
                  phx-value-gate_id={item.gate["id"]}
                  class={[
                    "inline-flex h-7 cursor-pointer items-center gap-1.5 rounded-control border px-2 text-[11px] transition-colors",
                    item.gate["id"] == gate["id"] &&
                      "border-pine-border bg-pine-bg font-semibold text-pine-fg",
                    item.gate["id"] != gate["id"] &&
                      "border-border bg-white text-ink-2 hover:bg-canvas"
                  ]}
                >
                  <span class={[
                    "h-1.5 w-1.5 shrink-0 rounded-full",
                    item.gate["status"] == "failed" && "bg-error",
                    item.gate["status"] == "passed" && "bg-pine",
                    item.gate["status"] not in ["passed", "failed"] && "bg-border-strong"
                  ]}></span>
                  <span>{item.evidence.receipt_meta.short}</span>
                </button>
              </div>

              <!-- Square-Rail Epistemic Receipt Card (Proves / Cannot prove) -->
              <div class={[
                "border-l-[3px] px-3.5 py-2.5 space-y-1.5",
                failed? && "border-l-error bg-error-bg/35",
                not failed? && "border-l-pine bg-canvas"
              ]}>
                <div class="flex flex-wrap items-center justify-between gap-2">
                  <div class="flex items-center gap-1.5">
                    <span class={[
                      "font-mono text-[11px] font-semibold",
                      failed? && "text-error-fg",
                      not failed? && "text-pine-fg"
                    ]}>
                      {if @selected_row.claim_id,
                        do: "#{@selected_row.claim_id} → #{gate["id"]}",
                        else: gate["id"]}
                    </span>
                    <span class="rounded-badge bg-white px-1.5 py-0.5 text-[10.5px] font-semibold text-ink ring-1 ring-border">
                      {ev.epistemic["label"]}
                    </span>
                  </div>
                  <span :if={ev.digest} class="font-mono text-[10.5px] text-muted">
                    sha256:{String.slice(ev.digest, 0, 10)}
                  </span>
                </div>
                <div class="text-[12.5px] font-semibold text-ink">
                  {gate["title"] || ev.epistemic["label"]}
                </div>
                <div class="space-y-0.5 pt-0.5 text-[11.5px]">
                  <div class="text-ink-2">
                    <b class="font-semibold text-pine-fg">Proves:</b> {ev.epistemic["shows"]}
                  </div>
                  <div class="text-muted">
                    <b class="font-semibold text-ink-2">Cannot prove:</b> {ev.epistemic["limit"]}
                  </div>
                </div>
              </div>

              <!-- Rich Type-Specific Visual Evidence Renderer -->
              <.evidence_detail_body
                verification={@verification}
                gate={gate}
                ev={ev}
                visual_capture_id={@visual_capture_id}
                coverage_file={@coverage_file}
                reviews={@reviews}
              />

              <!-- Re-runnable Command Footer -->
              <div :if={non_blank(gate["command"])} class="border-t border-hairline pt-2.5">
                <div class="font-mono text-[10.5px] font-semibold uppercase tracking-wide text-muted">
                  Re-runnable command<span :if={gate["signed"] == true}> · Signed Ed25519</span>
                </div>
                <code class="mt-1 block overflow-x-auto rounded bg-canvas px-2 py-1 font-mono text-[10.5px] text-ink-2">
                  {gate["command"]}
                </code>
              </div>
            <% else %>
              <p class="text-[12.5px] text-muted">
                No gates recorded yet. Run verification to collect signed evidence.
              </p>
            <% end %>
          </div>
        <% :pr -> %>
          <div
            id="verification-pr-receipts"
            class="min-h-0 flex-1 space-y-3 overflow-y-auto p-4 text-[12.5px]"
          >
            <p class="text-muted">
              Copy these receipts into the pull request for detail beyond the automatic verification summary.
            </p>
            <pre class="whitespace-pre-wrap break-words border-l-[3px] border-l-pine bg-canvas p-3 font-mono text-[11px] leading-[1.55] text-ink"><code>{@pr_markdown}</code></pre>
          </div>
        <% :json -> %>
          <form
            id="verification-plan-json-form"
            phx-change="verification_plan_json_change"
            phx-submit="save_verification_plan"
            class="flex min-h-0 flex-1 flex-col p-4"
          >
            <div
              :if={@plan_error}
              id="verification-plan-error"
              role="alert"
              class="mb-3 border-l-[3px] border-l-error bg-error-bg px-3 py-2 text-[12.5px] text-error-fg"
            >
              {@plan_error}
            </div>
            <label for="verification-plan-json-input" class="sr-only">
              Edit evidence-plan.json
            </label>
            <textarea
              id="verification-plan-json-input"
              name="plan_json"
              spellcheck="false"
              class="min-h-0 flex-1 w-full resize-none rounded-control border border-input-border bg-canvas p-3 font-mono text-[12px] leading-[1.55] text-ink focus:border-pine focus:bg-white focus:outline-none"
            >{@plan_json_text}</textarea>
          </form>
        <% _structured -> %>
          <div class="min-h-0 flex-1 space-y-4 overflow-y-auto p-4">
            <div
              :if={@plan_error}
              id="verification-plan-error"
              role="alert"
              class="border-l-[3px] border-l-error bg-error-bg px-3 py-2 text-[12.5px] text-error-fg"
            >
              {@plan_error}
            </div>

            <section :if={@claims != [] or @hypotheses != []}>
              <h3 class="mb-2 font-mono text-[11.5px] font-semibold uppercase tracking-wide text-muted">
                1. Claims → Failure Hypotheses
              </h3>
              <div class="divide-y divide-hairline border-y border-hairline text-[13px]">
                <div :for={claim <- @claims} class="py-2.5">
                  <div class="flex items-baseline gap-2">
                    <span class="shrink-0 font-mono text-[11.5px] font-semibold text-pine-fg">
                      {claim.id}
                    </span>
                    <span class="font-semibold text-ink">{claim.text}</span>
                  </div>
                  <p :if={claim.hypothesis} class="mt-1 text-[12.5px] text-ink-2">
                    <b class="font-medium text-muted">Failure hypothesis:</b> {claim.hypothesis}
                  </p>
                  <p :if={claim.gate_ids != []} class="mt-1 font-mono text-[11.5px] text-pine-fg">
                    Verified by → {Enum.join(claim.gate_ids, ", ")}
                  </p>
                </div>
                <div
                  :for={fh <- unmatched_hypotheses(@hypotheses, @claims)}
                  class="py-2.5"
                >
                  <div class="flex items-baseline gap-2">
                    <span class="shrink-0 font-mono text-[11.5px] font-semibold text-pine-fg">
                      {fh["id"] || "FH"}
                    </span>
                    <span class="font-semibold text-ink">{fh["failureMode"] || fh["hypothesis"] ||
                      fh["statement"]}</span>
                  </div>
                </div>
              </div>
            </section>

            <section>
              <h3 class="mb-2 font-mono text-[11.5px] font-semibold uppercase tracking-wide text-muted">
                {if @claims != [] or @hypotheses != [], do: "2. ", else: "1. "}Gates ({length(
                  @merge_gates
                )})
              </h3>
              <ul
                :if={@merge_gates != []}
                class="divide-y divide-hairline border-y border-hairline text-[12.5px]"
              >
                <li :for={gate <- @merge_gates} class="py-2">
                  <% ev = EvidenceArtifacts.gate_evidence(gate, gate, @verification) %>
                  <div class="flex items-center justify-between gap-2">
                    <span class="font-semibold text-ink">
                      <span class="mr-1.5 font-mono text-pine-fg">{gate["id"] || "EV"}</span>
                      {gate["title"] || gate["type"] || "Gate"}
                    </span>
                    <span class="shrink-0 rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[10.5px] text-muted">
                      {ev.epistemic["label"]} · {gate["phase"] || "merge"}
                    </span>
                  </div>
                  <p
                    :if={non_blank(gate["command"])}
                    class="mt-1 font-mono text-[11px] leading-snug text-ink-2"
                  >
                    <.slash_breakable text={gate["command"]} />
                  </p>
                </li>
              </ul>
              <p :if={@merge_gates == []} class="text-[12.5px] text-muted">
                No merge gates configured yet. Switch to Edit JSON to add a gate.
              </p>
            </section>

            <section :if={
              @change_receipts != [] or @impact_notices != [] or @exclusions != [] or @gaps != [] or
                @ai_notes != nil
            }>
              <h3 class="mb-1.5 font-mono text-[11.5px] font-semibold uppercase tracking-wide text-muted">
                {if @claims != [] or @hypotheses != [], do: "3. ", else: "2. "}Change Receipts, Impact &amp; Exclusions
              </h3>
              <div class="space-y-2 text-[12.5px]">
                <p
                  :if={@ai_notes}
                  class="border-l-[3px] border-l-pine bg-canvas px-3 py-2 text-ink-2"
                >
                  <b class="font-semibold text-ink">Utility risk summary:</b> {@ai_notes}
                </p>
                <div
                  :for={cr <- @change_receipts}
                  class="border-l-[3px] border-l-waypoint bg-caution-bg/50 px-3 py-2 text-caution-fg"
                >
                  <b class="font-mono">{cr["id"]}</b>
                  <span class="ml-1 font-semibold">{cr["category"]}:</span> {cr["summary"]}
                </div>
                <p
                  :for={notice <- @impact_notices}
                  class="border-l-[3px] border-l-waypoint bg-caution-bg/55 px-3 py-2 text-caution-fg"
                >
                  <b class="font-semibold">{notice.kind}:</b> {notice.text}
                </p>
                <div
                  :for={ex <- @exclusions}
                  class="border-l-[3px] border-l-border-strong bg-canvas px-3 py-2 text-ink-2"
                >
                  <b class="font-mono text-muted">{ex.id}</b>
                  <span class="ml-1 font-medium text-ink">Excluded:</span> {ex.label}
                </div>
                <div
                  :for={gap <- @gaps}
                  class="border-l-[3px] border-l-waypoint bg-canvas px-3 py-2 text-caution-fg"
                >
                  <b class="font-mono">{gap.id}</b>
                  <span class="ml-1 font-semibold">Capability gap:</span> {gap.label}
                </div>
              </div>
            </section>
          </div>
      <% end %>

      <div class="flex shrink-0 flex-wrap items-center justify-between gap-2 border-t border-hairline bg-canvas px-4 py-2.5">
        <button
          :if={@verification && @verification.run_id}
          type="button"
          phx-click="plan_verification"
          phx-value-run_id={@verification.run_id}
          phx-disable-with="Regenerating…"
          disabled={@verification_active?}
          class="inline-flex h-8 cursor-pointer items-center gap-1 rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface disabled:cursor-wait disabled:opacity-50"
        >
          <.refresh_icon />
          <span>{if @verification_active?, do: "Regenerating…", else: "Regenerate"}</span>
        </button>
        <div class="flex items-center gap-2">
          <button
            id="revert-verification-plan-btn"
            type="button"
            phx-click="revert_verification_plan"
            disabled={not @dirty?}
            class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface disabled:cursor-not-allowed disabled:opacity-45"
          >
            Revert
          </button>
          <button
            id="save-verification-plan-btn"
            type="button"
            phx-click="save_verification_plan"
            disabled={not @dirty?}
            phx-disable-with="Saving…"
            class={[
              "inline-flex h-8 items-center rounded-control px-3.5 text-[12.5px] font-semibold",
              @dirty? && @primary_cta == :verification_save_plan &&
                "cursor-pointer bg-cta text-white hover:bg-cta-hover",
              @dirty? && @primary_cta != :verification_save_plan &&
                "cursor-pointer border border-hairline-med bg-white text-ink hover:bg-canvas",
              not @dirty? && "cursor-default border border-hairline-med bg-white text-muted"
            ]}
          >
            {if @dirty?, do: "Save plan", else: "Saved"}
          </button>
        </div>
      </div>
    </div>
    """
  end

  # --- Type-Specific Visual Evidence Viewers inside the Drawer ---

  attr :verification, :map, required: true
  attr :gate, :map, required: true
  attr :ev, :map, required: true
  attr :visual_capture_id, :string, default: nil
  attr :coverage_file, :string, default: nil
  attr :reviews, :map, default: %{}

  defp evidence_detail_body(assigns) do
    data = assigns.ev.data || %{}

    assigns =
      assigns
      |> assign(:data, data)
      |> assign(
        :reviewable?,
        assigns.verification.status in ["safe", "unsafe", "incomplete"] and
          is_map(assigns.verification.verdict_json)
      )

    ~H"""
    <%= case @ev.kind do %>
      <% "visual" when @ev.structured? -> %>
        <% captures = Map.get(@data, "captures", []) %>
        <% active_cap =
          Enum.find(captures, &(&1["id"] == @visual_capture_id)) || List.first(captures) %>
        <% checks = Map.get(@data, "checks", %{}) %>
        <% approved? = Map.get(@reviews, "visual_approved:#{@gate["id"]}") == true %>
        <% flagged? = Map.get(@reviews, "visual_flagged:#{@gate["id"]}") == true %>

        <div class="space-y-3.5">
          <div :if={captures != []} class="flex flex-wrap items-center justify-between gap-2">
            <div class="inline-flex rounded-control border border-border bg-canvas p-0.5 text-[11px]">
              <button
                :for={cap <- captures}
                type="button"
                phx-click="select_verification_visual_capture"
                phx-value-capture_id={cap["id"]}
                class={[
                  "cursor-pointer whitespace-nowrap rounded-[6px] px-2 py-1 transition-colors",
                  active_cap && cap["id"] == active_cap["id"] &&
                    "bg-white font-semibold text-pine-fg shadow-xs",
                  not (active_cap && cap["id"] == active_cap["id"]) && "text-muted hover:text-ink"
                ]}
              >
                {cap["label"] || cap["viewport"] || cap["id"]}
              </button>
            </div>
            <span :if={active_cap && active_cap["path"]} class="font-mono text-[10.5px] text-muted">
              {Path.basename(active_cap["path"])}
            </span>
          </div>

          <div
            :if={active_cap}
            class="overflow-hidden rounded-[8px] border border-hairline-med bg-white"
          >
            <div class="flex items-center justify-between border-b border-hairline bg-surface px-3 py-1.5 font-mono text-[10.5px] text-muted">
              <span class="truncate text-ink-2">{@data["route"] || active_cap["label"]}</span>
              <span>{active_cap["viewport"] || "Capture"}</span>
            </div>
            <%= if is_binary(active_cap["path"]) and match?({:ok, _, _}, EvidenceArtifacts.resolve_artifact_file(@verification, active_cap["path"])) do %>
              <img
                src={"/verifications/#{@verification.id}/artifacts/#{active_cap["path"]}"}
                alt={active_cap["label"] || "Captured application screenshot"}
                class="block max-h-[300px] w-full bg-canvas object-contain"
              />
            <% else %>
              <div class="p-4 text-center text-[12px] text-muted">
                <div class="font-semibold text-ink">{active_cap["label"] || "Visual capture"}</div>
                <div :if={active_cap["sha256"]} class="mt-1 font-mono text-[11px]">
                  sha256:{String.slice(active_cap["sha256"], 0, 16)}
                </div>
                <div :if={active_cap["diffPct"]} class="mt-1 text-pine-fg">
                  Visual diff: {active_cap["diffPct"]}%
                </div>
              </div>
            <% end %>
          </div>

          <div class="grid grid-cols-3 divide-x divide-hairline border-y border-hairline py-2 text-center">
            <div>
              <div class={[
                "font-mono text-[13px] font-semibold",
                (checks["consoleErrors"] || 0) > 0 && "text-error-fg",
                checks["consoleErrors"] == 0 && "text-pine-fg"
              ]}>
                {checks["consoleErrors"] || "—"}
              </div>
              <div class="text-[11px] text-muted">Console errors</div>
            </div>
            <div>
              <div class={[
                "font-mono text-[13px] font-semibold",
                (checks["uxAuditFindings"] || 0) > 0 && "text-error-fg",
                checks["uxAuditFindings"] == 0 && "text-pine-fg"
              ]}>
                {checks["uxAuditFindings"] || "—"}
              </div>
              <div class="text-[11px] text-muted">DOM UX findings</div>
            </div>
            <div>
              <div class="font-mono text-[13px] font-semibold text-ink">
                {checks["a11yViolations"] || "—"}
              </div>
              <div class="text-[11px] text-muted">Accessibility violations</div>
            </div>
          </div>

          <div class="flex flex-wrap items-center justify-between gap-2">
            <button
              :if={@reviewable?}
              id={"approve-visual-btn-#{@gate["id"]}"}
              type="button"
              phx-click="record_verification_review"
              phx-value-verification_id={@verification.id}
              phx-value-action="visual_approved"
              phx-value-target={@gate["id"]}
              class={[
                "inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-control border px-3 text-[12px] font-semibold",
                approved? && "border-pine-border bg-pine-bg text-pine-fg",
                not approved? && "border-border-strong bg-white text-ink hover:bg-canvas"
              ]}
            >
              <.check_icon />
              <span>{if approved?, do: "Visual review approved ✓", else: "Approve visual review"}</span>
            </button>
            <button
              :if={@reviewable?}
              type="button"
              phx-click="record_verification_review"
              phx-value-verification_id={@verification.id}
              phx-value-action="visual_flagged"
              phx-value-target={@gate["id"]}
              class={[
                "inline-flex h-8 cursor-pointer items-center rounded-control px-2.5 text-[12px]",
                flagged? && "bg-caution-bg font-semibold text-caution-fg",
                not flagged? && "font-medium text-muted hover:bg-canvas hover:text-ink"
              ]}
            >
              {if flagged?, do: "Visual issue flagged ✓", else: "Flag visual issue →"}
            </button>
          </div>
        </div>
      <% "coverage" when @ev.structured? -> %>
        <% files = Map.get(@data, "files", []) %>
        <% active_file =
          Enum.find(files, &(&1["path"] == @coverage_file)) ||
            Enum.find(files, &(Map.get(&1, "snippets", []) != [])) ||
            List.first(files) %>
        <% cover_sent? =
          active_file &&
            Map.get(
              @reviews,
              EvidenceArtifacts.review_key("cover_lines", @gate["id"], active_file["path"])
            ) == true %>

        <div class="space-y-4">
          <div class="grid grid-cols-3 divide-x divide-hairline border-y border-hairline py-2.5 text-center">
            <div>
              <div class="font-mono text-[15px] font-semibold text-pine-fg">
                {@data["diffPct"] || 0}%
              </div>
              <div class="text-[11px] text-muted">
                Diff coverage{if is_number(@data["diffDeltaPct"]),
                  do:
                    " (#{if @data["diffDeltaPct"] >= 0, do: "+", else: ""}#{@data["diffDeltaPct"]}%)",
                  else: ""}
              </div>
            </div>
            <div>
              <div class="font-mono text-[15px] font-semibold text-ink">
                {if is_number(@data["branchPct"]), do: "#{@data["branchPct"]}%", else: "—"}
              </div>
              <div class="text-[11px] text-muted">Branch coverage</div>
            </div>
            <div>
              <div class="font-mono text-[15px] font-semibold text-ink">
                {if @data["testsTotal"],
                  do: "#{@data["testsPassed"] || "—"}/#{@data["testsTotal"]}",
                  else: "#{@data["changedLinesCovered"] || 0}/#{@data["changedLinesTotal"] || 0}"}
              </div>
              <div class="text-[11px] text-muted">
                {if @data["testsTotal"], do: "Tests passed", else: "Lines covered"}
              </div>
            </div>
          </div>

          <div :if={files != []}>
            <div class="mb-2 flex items-center justify-between text-[11px] font-semibold uppercase tracking-wide text-muted">
              <span>Changed Files ({@data["changedLinesCovered"] || 0}/{@data["changedLinesTotal"] ||
                0} lines)</span>
              <span>Click file to inspect</span>
            </div>
            <div class="divide-y divide-hairline border-y border-hairline">
              <button
                :for={f <- files}
                type="button"
                phx-click="select_verification_coverage_file"
                phx-value-path={f["path"]}
                class={[
                  "flex w-full cursor-pointer items-center justify-between gap-3 px-2 py-2 text-left transition-colors",
                  active_file && f["path"] == active_file["path"] && "bg-pine-bg/50",
                  not (active_file && f["path"] == active_file["path"]) && "hover:bg-canvas"
                ]}
              >
                <div class="min-w-0 flex-1">
                  <div class="truncate font-mono text-[11.5px] font-semibold text-ink">
                    {Path.basename(f["path"])}
                  </div>
                  <div class="text-[10.5px] text-muted">
                    {f["covered"]}/{f["total"]} changed lines{if Map.get(f, "uncoveredRanges", []) !=
                                                                   [],
                                                                 do:
                                                                   " · uncovered L#{Enum.join(f["uncoveredRanges"], ", ")}",
                                                                 else:
                                                                   if(f["pct"] == 100,
                                                                     do: " · 100% covered",
                                                                     else: ""
                                                                   )}
                  </div>
                </div>
                <div class="flex shrink-0 items-center gap-2">
                  <div class="w-16">
                    <progress
                      value={min(100, round(f["pct"] || 0))}
                      max="100"
                      aria-label={"Coverage for #{Path.basename(f["path"])}"}
                      class={[
                        "usage-meter",
                        (f["pct"] || 0) >= 95 && "usage-meter-ok",
                        ((f["pct"] || 0) >= 80 and (f["pct"] || 0) < 95) && "usage-meter-warn",
                        (f["pct"] || 0) < 80 && "usage-meter-low"
                      ]}
                    />
                  </div>
                  <span class="w-11 text-right font-mono text-[11.5px] font-semibold text-ink-2">
                    {f["pct"]}%
                  </span>
                </div>
              </button>
            </div>
          </div>

          <div :if={active_file && Map.get(active_file, "snippets", []) != []}>
            <div class="mb-1.5 flex items-center justify-between gap-2">
              <span class="truncate font-mono text-[11px] font-semibold text-ink">
                {active_file["path"]}
              </span>
              <button
                :if={@reviewable?}
                type="button"
                phx-click="record_verification_review"
                phx-value-verification_id={@verification.id}
                phx-value-action="cover_lines"
                phx-value-target={active_file["path"]}
                class={[
                  "shrink-0 cursor-pointer rounded-control border px-2 py-0.5 text-[11px] font-semibold",
                  cover_sent? && "border-pine-border bg-pine-bg text-pine-fg",
                  not cover_sent? && "border-border-strong bg-white text-ink-2 hover:bg-canvas"
                ]}
              >
                {if cover_sent?, do: "Coverage follow-up noted ✓", else: "Note coverage follow-up"}
              </button>
            </div>
            <div class="border-l-[3px] border-l-waypoint bg-canvas font-mono text-[10.5px] leading-[1.55]">
              <div
                :for={sn <- active_file["snippets"]}
                class={[
                  "flex px-2",
                  sn["hit"] && "text-ink-2",
                  sn["hit"] == false && "bg-caution-bg/75 font-medium text-caution-fg"
                ]}
              >
                <span class="w-6 shrink-0 select-none text-muted">{sn["line"]}</span>
                <span class="w-3.5 shrink-0 select-none">{if sn["hit"], do: "✓", else: "·"}</span>
                <span class="min-w-0 flex-1 whitespace-pre-wrap break-words">{sn["code"]}</span>
              </div>
            </div>
          </div>
        </div>
      <% "security" when @ev.structured? -> %>
        <% counts = Map.get(@data, "counts", %{}) %>
        <% findings = Map.get(@data, "findings", []) %>
        <% cw = Map.get(@data, "casework") %>
        <% egress = Map.get(@data, "egress", %{}) %>
        <% falsified = Map.get(@data, "falsified") || @gate["falsified"] %>
        <% failed? = @gate["status"] == "failed" %>

        <div class="space-y-4">
          <div class="grid grid-cols-4 divide-x divide-hairline border-y border-hairline py-2 text-center font-mono">
            <div>
              <div class={[
                "text-[14px] font-semibold",
                (counts["critical"] || 0) > 0 && "text-error-fg",
                counts["critical"] == 0 && "text-ink"
              ]}>
                {counts["critical"] || "—"}
              </div>
              <div class="font-sans text-[10.5px] text-muted">Critical</div>
            </div>
            <div>
              <div class={[
                "text-[14px] font-semibold",
                (counts["high"] || 0) > 0 && "text-error-fg",
                counts["high"] == 0 && "text-ink"
              ]}>
                {counts["high"] || "—"}
              </div>
              <div class="font-sans text-[10.5px] text-muted">High</div>
            </div>
            <div>
              <div class="text-[14px] font-semibold text-ink">{counts["medium"] || "—"}</div>
              <div class="font-sans text-[10.5px] text-muted">Medium</div>
            </div>
            <div>
              <div class="text-[14px] font-semibold text-caution-fg">{counts["low"] || "—"}</div>
              <div class="font-sans text-[10.5px] text-muted">Low</div>
            </div>
          </div>

          <div
            :if={cw || falsified || egress != %{}}
            class={[
              "border-l-[3px] px-3 py-2 text-[11.5px] space-y-1",
              failed? && "border-l-error bg-error-bg/45",
              not failed? && "border-l-pine bg-canvas"
            ]}
          >
            <div class={[
              "font-mono text-[10.5px] font-semibold uppercase tracking-wide",
              failed? && "text-error-fg",
              not failed? && "text-pine-fg"
            ]}>
              {if cw && cw["counterexample"],
                do: "Casework Counterexample Reproduced",
                else: "Falsification & Egress Proof"}
            </div>
            <pre
              :if={cw && cw["counterexample"]}
              class="mt-1 whitespace-pre-wrap break-words bg-white/85 px-2 py-1.5 font-mono text-[10.5px] text-error-fg"
            ><code>{cw["counterexample"]}</code></pre>
            <div :if={falsified && falsified["observed"]} class="text-ink-2">
              <b class="text-ink">Can fail?</b> {falsified["fault"]} →
              <b class="text-pine-fg">{falsified["result"]}</b>
            </div>
            <div class="text-muted">
              Egress proxy ({if egress["blocked"], do: "blocked", else: "observed"}):
              <b class="text-ink-2">{host_count(egress["strayHosts"])} stray hosts</b>
              <span :if={cw && cw["total"]}>
                · Casework: <b class="text-ink-2">{cw["passed"]}/{cw["total"]} refused</b>
              </span>
            </div>
          </div>

          <div :if={findings != []} class="divide-y divide-hairline border-y border-hairline">
            <div :for={f <- findings} class="py-2 space-y-1">
              <% sev = String.downcase(to_string(f["severity"] || "unknown")) %>
              <% accepted? =
                Map.get(
                  @reviews,
                  EvidenceArtifacts.review_key("accept_risk", @gate["id"], f["id"] || f["rule"])
                ) == true %>
              <div class="flex items-start gap-1.5">
                <span class={[
                  "mt-0.5 shrink-0 rounded-badge px-1.5 py-0.5 font-mono text-[9.5px] font-semibold uppercase",
                  sev in ["critical", "high"] && "bg-error text-white",
                  sev in ["medium", "low"] && "bg-caution-bg text-caution-fg",
                  sev == "pass" && "bg-pine-bg text-pine-fg"
                ]}>
                  {sev}
                </span>
                <div class="min-w-0 flex-1">
                  <div class="text-[12px] font-semibold leading-snug text-ink">{f["rule"]}</div>
                  <code :if={f["location"]} class="font-mono text-[10.5px] text-muted">
                    {f["location"]}
                  </code>
                </div>
              </div>
              <p class="text-[11.5px] leading-snug text-muted">{f["summary"]}</p>
              <div :if={sev in ["medium", "low"]} class="pt-0.5">
                <button
                  :if={@reviewable?}
                  type="button"
                  phx-click="record_verification_review"
                  phx-value-verification_id={@verification.id}
                  phx-value-action="accept_risk"
                  phx-value-target={f["id"] || f["rule"]}
                  class={[
                    "cursor-pointer rounded-control border px-2 py-0.5 text-[11px] font-semibold",
                    accepted? && "border-pine-border bg-pine-bg text-pine-fg",
                    not accepted? && "border-border-strong bg-white text-ink-2 hover:bg-canvas"
                  ]}
                >
                  {if accepted?, do: "Accepted as documented limit ✓", else: "Accept risk"}
                </button>
              </div>
              <div :if={failed? and sev in ["critical", "high"]} class="pt-0.5">
                <button
                  type="button"
                  phx-click="resume_from_verification_failure"
                  phx-value-verification_id={@verification.id}
                  class="cursor-pointer rounded-control border border-error-border bg-white px-2.5 py-1 text-[11px] font-semibold text-error-fg hover:bg-error-bg"
                >
                  Fix failing gates
                </button>
              </div>
            </div>
          </div>
        </div>
      <% "performance" when @ev.structured? -> %>
        <% m = Map.get(@data, "metrics", %{}) %>
        <% base = Map.get(@data, "baseline") || %{} %>
        <% budget_p95 = get_in(@data, ["budget", "p95Ms"]) %>
        <% spans = Map.get(@data, "spans", []) %>
        <% max_scale =
          [m["p99Ms"], m["p95Ms"], base["p99Ms"], budget_p95, 100]
          |> Enum.filter(&is_number/1)
          |> Enum.max() %>
        <% budget_left =
          if is_number(budget_p95) and max_scale > 0,
            do: min(100, round(budget_p95 * 100 / max_scale)),
            else: nil %>
        <% bars =
          [
            %{label: "p50", val: m["p50Ms"], base: base["p50Ms"], budget?: false},
            %{label: "p95", val: m["p95Ms"], base: base["p95Ms"], budget?: true},
            %{label: "p99", val: m["p99Ms"], base: base["p99Ms"], budget?: false}
          ]
          |> Enum.filter(&is_number(&1.val)) %>

        <div class="space-y-4">
          <div :if={bars != []}>
            <div class="mb-2 flex flex-wrap items-center justify-between gap-2 text-[11px]">
              <span class="font-semibold uppercase tracking-wide text-muted">
                Latency Percentiles{if @data["samples"],
                  do: " (#{@data["samples"]} samples)",
                  else: ""}
              </span>
              <div class="flex items-center gap-2.5">
                <span
                  :if={@data["baseline"]}
                  class="inline-flex items-center gap-1.5 text-[10.5px] text-muted"
                >
                  <span class="inline-block h-2 w-2 rounded-pill bg-border-strong"></span>Base <span class="inline-block h-2 w-2 rounded-pill bg-pine"></span>Head
                </span>
                <span
                  :if={is_number(budget_p95)}
                  class={[
                    "font-mono font-semibold",
                    (is_number(m["p95Ms"]) and m["p95Ms"] > budget_p95) && "text-error-fg",
                    not (is_number(m["p95Ms"]) and m["p95Ms"] > budget_p95) && "text-pine-fg"
                  ]}
                >
                  p95 budget: {budget_p95}ms
                </span>
              </div>
            </div>
            <div class="space-y-2.5 border-y border-hairline py-3">
              <div :for={b <- bars} class="space-y-1">
                <% w = min(100, round(b.val * 100 / max(max_scale, 1))) %>
                <% base_w =
                  if is_number(b.base),
                    do: min(100, round(b.base * 100 / max(max_scale, 1))),
                    else: nil %>
                <% delta =
                  if is_number(b.base) and b.base > 0,
                    do: round((b.val - b.base) * 100 / b.base),
                    else: nil %>
                <% over? = b.budget? and is_number(budget_p95) and b.val > budget_p95 %>
                <% regressed? = is_integer(delta) and delta > 20 %>
                <div class="flex items-center justify-between font-mono text-[11px]">
                  <span class="font-semibold text-ink">
                    {b.label}{if b.budget?, do: " (budget)", else: ""}
                  </span>
                  <span>
                    <b class={[
                      over? && "text-error-fg",
                      (not over? and regressed?) && "text-waypoint",
                      (not over? and not regressed?) && "text-ink"
                    ]}>
                      {b.val}ms
                    </b>
                    <span :if={is_number(b.base)} class="text-muted">
                      vs {b.base}ms ({if delta >= 0, do: "+#{delta}%", else: "#{delta}%"})
                    </span>
                  </span>
                </div>
                <svg
                  viewBox="0 0 100 10"
                  preserveAspectRatio="none"
                  class="block h-2.5 w-full overflow-hidden rounded-pill bg-surface"
                  aria-hidden="true"
                >
                  <rect
                    :if={base_w}
                    x="0"
                    y="0"
                    width={base_w}
                    height="10"
                    rx="5"
                    class="fill-border-strong/70"
                  />
                  <rect
                    x="0"
                    y="0"
                    width={w}
                    height="10"
                    rx="5"
                    class={[
                      over? && "fill-error",
                      (not over? and regressed?) && "fill-waypoint",
                      (not over? and not regressed?) && "fill-pine"
                    ]}
                  />
                  <line
                    :if={b.budget? and budget_left}
                    x1={budget_left}
                    y1="0"
                    x2={budget_left}
                    y2="10"
                    stroke="currentColor"
                    stroke-width="2"
                    class="text-ink/80"
                  />
                </svg>
              </div>
            </div>
          </div>

          <div class="grid grid-cols-3 divide-x divide-hairline border-b border-hairline pb-3 text-center">
            <div>
              <div class={[
                "font-mono text-[14px] font-semibold",
                m["nPlusOne"] && "text-error-fg",
                m["nPlusOne"] == false && "text-pine-fg"
              ]}>
                {if is_integer(m["sqlQueries"]),
                  do: "#{m["sqlQueries"]}#{if m["nPlusOne"], do: " (N+1!)", else: ""}",
                  else: "—"}
              </div>
              <div class="text-[11px] text-muted">SQL queries/req</div>
            </div>
            <div>
              <div class="font-mono text-[14px] font-semibold text-ink">
                {if is_number(m["rssDeltaMb"]), do: "+#{m["rssDeltaMb"]} MB", else: "—"}
              </div>
              <div class="text-[11px] text-muted">Memory RSS</div>
            </div>
            <div>
              <div class={[
                "font-mono text-[14px] font-semibold",
                (m["errorLogs"] || 0) > 0 && "text-error-fg",
                m["errorLogs"] == 0 && "text-pine-fg"
              ]}>
                {m["errorLogs"] || "—"}
              </div>
              <div class="text-[11px] text-muted">Error logs</div>
            </div>
          </div>

          <div :if={spans != []}>
            <div class="mb-1.5 flex items-center justify-between">
              <span class="font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
                Top SQL Spans Captured
              </span>
              <button
                :if={@gate["status"] == "failed"}
                type="button"
                phx-click="resume_from_verification_failure"
                phx-value-verification_id={@verification.id}
                class="cursor-pointer rounded-control border border-error-border bg-white px-2.5 py-0.5 text-[11px] font-semibold text-error-fg hover:bg-error-bg"
              >
                Fix failing gates
              </button>
            </div>
            <div class="divide-y divide-hairline border-y border-hairline font-mono text-[11px]">
              <div
                :for={sp <- spans}
                class={[
                  "flex items-center justify-between gap-2 py-2",
                  sp["anomaly"] && "-mx-2 bg-error-bg/40 px-2 font-semibold text-error-fg",
                  sp["anomaly"] != true && "text-ink-2"
                ]}
              >
                <span class="truncate">{sp["count"]} {sp["label"]}</span>
                <span class="shrink-0 font-semibold">{sp["durationMs"]}ms</span>
              </div>
            </div>
          </div>
        </div>
      <% "migration" when @ev.structured? -> %>
        <% steps = Map.get(@data, "steps", []) %>
        <% watch = Map.get(@data, "postDeployWatch") %>

        <div class="space-y-4">
          <div class="flex items-center justify-between text-[11.5px] text-muted">
            <span><b class="text-ink">Deploy Phase</b> · {@data["engine"] || "—"}</span>
            <span :if={@data["rowCount"]} class="font-mono">{@data["rowCount"]} seeded rows</span>
          </div>

          <div class="divide-y divide-hairline border-y border-hairline">
            <div
              :for={{step, idx} <- Enum.with_index(steps, 1)}
              class="flex items-start justify-between gap-3 py-2.5"
            >
              <div class="flex items-start gap-2.5">
                <span class="mt-0.5 flex h-5 w-5 shrink-0 items-center justify-center rounded-full bg-pine-bg font-mono text-[10.5px] font-semibold text-pine-fg">
                  {idx}
                </span>
                <div>
                  <div class="font-semibold text-ink">{step["name"]}</div>
                  <div :if={step["detail"]} class="text-[11.5px] text-muted">{step["detail"]}</div>
                </div>
              </div>
              <span class={[
                "shrink-0 font-mono text-[11px] font-semibold",
                step["status"] == "failed" && "text-error-fg",
                step["status"] == "passed" && "text-pine-fg"
              ]}>
                {step_marker(step["status"])}{if is_number(step["durationMs"]),
                  do: " #{format_ms(round(step["durationMs"]))}",
                  else: ""}
              </span>
            </div>
          </div>

          <div
            :if={watch}
            class="border-l-[3px] border-l-border-strong bg-canvas px-3 py-2.5 space-y-1"
          >
            <div class="flex items-center justify-between gap-2">
              <span class="font-mono text-[10.5px] font-semibold uppercase tracking-wide text-ink-2">
                Post-Deploy Watch · {watch["gateId"] || "EV-WATCH"}
              </span>
              <span class="rounded-badge bg-white px-1.5 py-0.5 font-mono text-[10px] font-semibold text-muted ring-1 ring-border">
                Queued · Watched it
              </span>
            </div>
            <div :if={watch["target"]} class="font-mono text-[11px] text-ink">{watch["target"]}</div>
            <div class="text-[11.5px] text-muted">
              {watch["window"]}{if watch["checks"], do: " · #{watch["checks"]}", else: ""}
            </div>
          </div>
        </div>
      <% _generic -> %>
        <div class="space-y-3">
          <div :if={non_blank(@gate["proof"])} class="text-[12.5px] text-ink-2">
            <b class="font-semibold text-ink">Observed:</b> {@gate["proof"]}
          </div>
          <pre
            :if={non_blank(@gate["output_tail"])}
            class="max-h-64 overflow-auto border-l-[3px] border-l-border-strong bg-canvas p-3 font-mono text-[11px] leading-[1.55] text-ink-2"
          ><code>{@gate["output_tail"]}</code></pre>
        </div>
    <% end %>
    """
  end

  # --- Inline PR Form inside Verification Card ---

  attr :run_id, :integer, default: nil
  attr :result_id, :integer, default: nil
  attr :pr_form, :map, required: true
  attr :primary_cta, :atom, required: true
  attr :drafting_pr_copy?, :boolean, default: false
  attr :utility_model_label, :string, default: "HY4.1 Flash"

  defp inline_pr_form(assigns) do
    ~H"""
    <form
      id="open-pr-form"
      phx-change="pr_form_change"
      phx-submit="confirm_open_pr"
      class="mt-2 space-y-3 border-t border-border bg-canvas p-4"
    >
      <div>
        <input type="hidden" name="pr[run_id]" value={@run_id} />
        <input type="hidden" name="pr[result_id]" value={@result_id} />
        <input
          type="hidden"
          name="pr[allow_blocked]"
          value={if @pr_form["allow_blocked"] == true, do: "true", else: "false"}
        />
        <div class="flex items-center justify-between gap-2">
          <label for="pr-title-input" class="block text-[13px] font-semibold text-ink">
            Pull request title
          </label>
          <button
            id="draft-pr-copy-btn"
            type="button"
            phx-click="draft_pr_copy"
            disabled={@drafting_pr_copy?}
            class="inline-flex h-7 cursor-pointer items-center gap-1 rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-medium text-ink-2 hover:bg-surface disabled:cursor-wait"
          >
            {if @drafting_pr_copy?,
              do: "Drafting with #{@utility_model_label}…",
              else: "Draft with #{@utility_model_label}"}
          </button>
        </div>
        <input
          id="pr-title-input"
          name="pr[title]"
          type="text"
          required
          value={@pr_form["title"]}
          class="mt-1 h-10 w-full rounded-control border border-input-border bg-white px-3 text-[14px] text-ink focus:border-pine focus:outline-none"
        />
      </div>

      <div>
        <label for="pr-body-input" class="block text-[13px] font-semibold text-ink">
          Description
        </label>
        <textarea
          id="pr-body-input"
          name="pr[body]"
          rows="5"
          class="mt-1 block w-full rounded-control border border-input-border bg-white px-3 py-2 font-mono text-[12.5px] leading-[1.5] text-ink focus:border-pine focus:outline-none"
        >{@pr_form["body"]}</textarea>
      </div>

      <div class="flex flex-wrap items-center gap-2 pt-1">
        <button
          type="submit"
          class={[
            "inline-flex h-9 cursor-pointer items-center gap-1.5 rounded-control px-4 text-[13px] font-semibold",
            @primary_cta == :confirm_open_pr && "bg-cta text-white hover:bg-cta-hover",
            @primary_cta != :confirm_open_pr &&
              "border border-border-strong bg-white text-ink hover:bg-surface"
          ]}
        >
          <.pr_icon /> Create pull request
        </button>
        <button
          type="button"
          phx-click="cancel_open_pr"
          class="inline-flex h-9 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink hover:bg-surface"
        >
          Cancel
        </button>
      </div>
    </form>
    """
  end

  # --- Helpers ---

  defp enrich_gates(gates, plan, verification) do
    claims = Map.get(plan, "claims", [])

    Enum.map(gates, fn merged ->
      ev = EvidenceArtifacts.gate_evidence(merged, nil, verification)
      claim_ids = List.wrap(merged["claimIds"] || merged["claims"])
      first_claim = Enum.find(claims, &(&1["id"] in claim_ids))

      %{
        gate: merged,
        evidence: ev,
        claim_id: first_claim && first_claim["id"],
        claim_text:
          first_claim && (first_claim["statement"] || first_claim["text"] || first_claim["title"])
      }
    end)
  end

  defp evidence_kind_filter_label("visual"), do: "Screenshots"
  defp evidence_kind_filter_label("coverage"), do: "Coverage"
  defp evidence_kind_filter_label("security"), do: "InfoSec"
  defp evidence_kind_filter_label("performance"), do: "Performance"
  defp evidence_kind_filter_label("migration"), do: "Migration"
  defp evidence_kind_filter_label(_), do: "Checks"

  attr :text, :string, required: true

  defp slash_breakable(assigns) do
    parts = String.split(assigns.text || "", "/")
    assigns = assign(assigns, :parts, parts)

    ~H"""
    <%= for {part, idx} <- Enum.with_index(@parts) do %>
      {part}
      <%= if idx < length(@parts) - 1 do %>
        /<wbr />
      <% end %>
    <% end %>
    """
  end

  defp extract_merge_gates(%{"gates" => gates}) when is_list(gates) do
    Enum.filter(gates, &(&1["phase"] in [nil, "merge"]))
  end

  defp extract_merge_gates(_), do: []

  defp extract_exclusions(plan, contract) do
    raw =
      case Map.get(plan, "excludedChecks") do
        list when is_list(list) and list != [] -> list
        _ -> Map.get(contract, "verifiedExclusions", [])
      end

    raw
    |> Enum.with_index(1)
    |> Enum.map(fn {item, idx} ->
      id = item["id"] || "EX-#{idx}"

      label =
        item["reason"] || item["explanation"] || item["title"] || item["check"] || item["name"] ||
          "Excluded check"

      %{id: id, label: label}
    end)
  end

  defp extract_open_gaps(plan) do
    plan
    |> Map.get("capabilityGaps", [])
    |> Enum.filter(fn g -> g["status"] in [nil, "open"] end)
    |> Enum.with_index(1)
    |> Enum.map(fn {gap, idx} ->
      id = gap["id"] || "CG-#{idx}"

      label =
        gap["description"] || gap["impact"] || gap["title"] || gap["reason"] || "Capability gap"

      %{id: id, label: label}
    end)
  end

  defp extract_impact_notices(%{"impact" => %{} = impact}) do
    callers =
      impact
      |> Map.get("unupdatedCallers", [])
      |> Enum.map(fn c ->
        label =
          cond do
            is_binary(c) -> c
            is_map(c) -> c["location"] || c["file"] || c["symbol"] || inspect(c)
            true -> inspect(c)
          end

        %{kind: "Untouched caller", text: label}
      end)

    schema_refs =
      impact
      |> Map.get("danglingSchemaRefs", [])
      |> Enum.map(fn s ->
        label = if is_binary(s), do: s, else: s["ref"] || s["file"] || inspect(s)
        %{kind: "Schema reference", text: label}
      end)

    untested =
      impact
      |> Map.get("untestedModules", [])
      |> Enum.map(fn m ->
        label = if is_binary(m), do: m, else: m["file"] || m["module"] || inspect(m)
        %{kind: "Untested module", text: label}
      end)

    callers ++ schema_refs ++ untested
  end

  defp extract_impact_notices(_), do: []

  defp extract_claims(%{"claims" => claims} = plan) when is_list(claims) do
    hypotheses = Map.get(plan, "failureHypotheses", [])
    gates = Map.get(plan, "gates", [])

    claims
    |> Enum.with_index(1)
    |> Enum.map(fn {c, idx} ->
      id = c["id"] || "CLM-#{idx}"
      text = c["statement"] || c["text"] || c["title"] || "Claim #{idx}"

      fh =
        Enum.find(hypotheses, fn h ->
          h["claimId"] == id or id in List.wrap(h["claimIds"] || h["claims"])
        end)

      linked_gates =
        gates
        |> Enum.filter(fn g ->
          id in List.wrap(g["claimIds"] || g["claims"]) or
            (fh && fh["id"] in List.wrap(g["hypothesisIds"] || g["rejects"]))
        end)
        |> Enum.map(& &1["id"])
        |> Enum.reject(&is_nil/1)

      %{
        id: id,
        text: text,
        hypothesis:
          fh && (fh["failureMode"] || fh["hypothesis"] || fh["statement"] || fh["description"]),
        gate_ids: linked_gates
      }
    end)
  end

  defp extract_claims(_), do: []

  defp unmatched_hypotheses(hypotheses, claims) when is_list(hypotheses) do
    matched_texts = MapSet.new(claims, & &1.hypothesis)

    Enum.reject(hypotheses, fn h ->
      text = h["failureMode"] || h["hypothesis"] || h["statement"] || h["description"]
      MapSet.member?(matched_texts, text)
    end)
  end

  defp unmatched_hypotheses(_, _), do: []

  defp gate_claim_line(gate, plan) do
    non_blank(gate["description"]) ||
      non_blank(gate["claim"]) ||
      case List.wrap(gate["claimIds"] || gate["claims"]) do
        [cid | _] ->
          plan
          |> Map.get("claims", [])
          |> Enum.find_value(fn c ->
            if c["id"] == cid, do: non_blank(c["statement"] || c["text"] || c["title"])
          end)

        _ ->
          nil
      end
  end

  defp elapsed_label(%Verification{started_at: %DateTime{} = started}, %DateTime{} = now) do
    secs = max(0, DateTime.diff(now, started, :second))
    "#{secs}s elapsed"
  end

  defp elapsed_label(_, _), do: "running"

  defp total_duration_label(gates) when is_list(gates) do
    ms =
      gates
      |> Enum.map(& &1["duration_ms"])
      |> Enum.filter(&is_integer/1)
      |> Enum.sum()

    if ms > 0, do: format_ms(ms), else: nil
  end

  defp format_gate_duration_suffix(ms) when is_integer(ms) and ms >= 0, do: " · #{format_ms(ms)}"
  defp format_gate_duration_suffix(_), do: ""

  defp format_ms(ms) when ms >= 1000 do
    "#{:erlang.float_to_binary(ms / 1000, decimals: 1)}s"
  end

  defp format_ms(ms), do: "#{ms}ms"

  defp short_sha(sha) when is_binary(sha) and byte_size(sha) >= 7, do: String.slice(sha, 0, 7)
  defp short_sha(_), do: nil

  defp telemetry_summary(gates) do
    gates
    |> Enum.filter(&is_map(&1["telemetry"]))
    |> Enum.reduce(nil, fn g, acc ->
      acc = acc || %{error_logs: 0, outbound_hosts: 0}
      tel = g["telemetry"]
      errs = if is_integer(tel["error_logs"]), do: tel["error_logs"], else: 0

      hosts =
        case tel["outbound_hosts"] do
          n when is_integer(n) -> n
          list when is_list(list) -> length(list)
          _ -> 0
        end

      %{error_logs: acc.error_logs + errs, outbound_hosts: acc.outbound_hosts + hosts}
    end)
  end

  defp step_marker("failed"), do: "✕"
  defp step_marker("passed"), do: "✓"
  defp step_marker(status), do: status || "—"

  defp host_count(hosts) when is_list(hosts), do: length(hosts)
  defp host_count(_), do: "—"

  defp n_plus_one_label(true), do: " (N+1 detected)"
  defp n_plus_one_label(false), do: " (0 N+1)"
  defp n_plus_one_label(_), do: ""

  defp first_tail_line(text) when is_binary(text) do
    text
    |> String.split("\n", trim: true)
    |> List.last()
    |> to_string()
    |> String.trim()
  end

  defp first_tail_line(_), do: ""

  defp json_parseable?(text) when is_binary(text) do
    case Jason.decode(text) do
      {:ok, %{"gates" => gates}} when is_list(gates) -> true
      {:ok, %{}} -> true
      _ -> false
    end
  end

  defp json_parseable?(_), do: false

  defp non_blank(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp non_blank(_), do: nil

  # --- Inline SVG Icons ---

  attr :kind, :string, required: true

  defp evidence_kind_icon(assigns) do
    ~H"""
    <%= case @kind do %>
      <% "visual" -> %>
        <svg
          class="h-3 w-3 shrink-0"
          viewBox="0 0 16 16"
          fill="none"
          stroke="currentColor"
          stroke-width="1.6"
          stroke-linecap="round"
          stroke-linejoin="round"
          aria-hidden="true"
        >
          <path d="M1.8 8s2.4-4 6.2-4 6.2 4 6.2 4-2.4 4-6.2 4-6.2-4-6.2-4Z" />
          <circle cx="8" cy="8" r="1.8" />
        </svg>
      <% "coverage" -> %>
        <svg
          class="h-3 w-3 shrink-0"
          viewBox="0 0 16 16"
          fill="none"
          stroke="currentColor"
          stroke-width="1.6"
          stroke-linecap="round"
          aria-hidden="true"
        >
          <path d="M3 12.5V8M8 12.5V3.5M13 12.5V6" />
        </svg>
      <% "security" -> %>
        <svg
          class="h-3 w-3 shrink-0"
          viewBox="0 0 16 16"
          fill="none"
          stroke="currentColor"
          stroke-width="1.6"
          stroke-linecap="round"
          stroke-linejoin="round"
          aria-hidden="true"
        >
          <rect x="3.2" y="7" width="9.6" height="6.5" rx="1.5" />
          <path d="M5.5 7V5a2.5 2.5 0 0 1 5 0v2" />
        </svg>
      <% "performance" -> %>
        <svg
          class="h-3 w-3 shrink-0"
          viewBox="0 0 16 16"
          fill="none"
          stroke="currentColor"
          stroke-width="1.6"
          stroke-linecap="round"
          stroke-linejoin="round"
          aria-hidden="true"
        >
          <path d="M2.5 11.5a6 6 0 1 1 11 0" />
          <path d="m8 9 3-3" />
        </svg>
      <% "migration" -> %>
        <svg
          class="h-3 w-3 shrink-0"
          viewBox="0 0 16 16"
          fill="none"
          stroke="currentColor"
          stroke-width="1.6"
          stroke-linecap="round"
          stroke-linejoin="round"
          aria-hidden="true"
        >
          <ellipse cx="8" cy="4" rx="5" ry="1.8" />
          <path d="M3 4v4c0 1 2.2 1.8 5 1.8s5-.8 5-1.8V4" />
          <path d="M3 8v4c0 1 2.2 1.8 5 1.8s5-.8 5-1.8V8" />
        </svg>
      <% _ -> %>
        <svg
          class="h-3 w-3 shrink-0"
          viewBox="0 0 16 16"
          fill="none"
          stroke="currentColor"
          stroke-width="1.6"
          stroke-linecap="round"
          stroke-linejoin="round"
          aria-hidden="true"
        >
          <path d="M8 1.8 13.2 4v3.8c0 3.2-2.2 5.4-5.2 6.4-3-1-5.2-3.2-5.2-6.4V4Z" />
        </svg>
    <% end %>
    """
  end

  defp shield_check_icon(assigns) do
    ~H"""
    <svg
      class="h-4 w-4 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.6"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M8 1.8 13.2 4v3.8c0 3.2-2.2 5.4-5.2 6.4-3-1-5.2-3.2-5.2-6.4V4Z" />
      <path d="m5.8 8.2 1.5 1.5 3.1-3.3" />
    </svg>
    """
  end

  defp play_icon(assigns) do
    ~H"""
    <svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="currentColor" aria-hidden="true">
      <path d="M4.5 3.2 12.5 8l-8 4.8Z" />
    </svg>
    """
  end

  defp stop_square_icon(assigns) do
    ~H"""
    <svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="currentColor" aria-hidden="true">
      <rect x="4" y="4" width="8" height="8" rx="1" />
    </svg>
    """
  end

  defp file_doc_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.6"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M4 2.5h5.5L12 5v8.5H4ZM9.5 2.5V5H12M6 8h4M6 10.5h4" />
    </svg>
    """
  end

  defp refresh_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.6"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M13 8a5 5 0 1 1-1.3-3.4M13 2.8v2.7h-2.7" />
    </svg>
    """
  end

  defp key_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.6"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <circle cx="5.5" cy="8" r="2.7" />
      <path d="M8.2 8h5.3M11.5 8v2.2M13.5 8v1.5" />
    </svg>
    """
  end

  defp check_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="2"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="m3.5 8.5 3 3 6-7" />
    </svg>
    """
  end

  defp x_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="m4.5 4.5 7 7M11.5 4.5l-7 7" />
    </svg>
    """
  end

  defp alert_triangle_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.6"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M8 2.2 14 13H2L8 2.2ZM8 6.2v3.3M8 11.3v.2" />
    </svg>
    """
  end

  defp wrench_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.6"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M10.4 3.1a3 3 0 0 0-3.6 4.1L3 11a1.4 1.4 0 0 0 2 2l3.8-3.8a3 3 0 0 0 4.1-3.6l-1.7 1.7-1.7-1.7Z" />
    </svg>
    """
  end

  defp pr_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.6"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <circle cx="4.5" cy="3.5" r="1.5" />
      <circle cx="4.5" cy="12.5" r="1.5" />
      <circle cx="11.5" cy="12.5" r="1.5" />
      <path d="M4.5 5v6M11.5 11V6.5a2 2 0 0 0-2-2H8M9.5 3 8 4.5 9.5 6" />
    </svg>
    """
  end
end
