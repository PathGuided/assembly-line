defmodule FactoryHarnessUiWeb.ThreadLive.ProactiveComponents do
  @moduledoc """
  Quiet per-thread Proactive Scout Review Tray (`:proactive_tray` sidebar mode).

  Keeps unreviewed insights & offers strictly out of the main channel feed until
  a human explicitly accepts, snoozes, or dismisses them.
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUi.Proactive.{Draft, Offers}
  alias FactoryHarnessUiWeb.Markdown

  attr :thread, :map, required: true
  attr :config, :map, required: true
  attr :drafts, :list, default: []
  attr :runs, :list, default: []
  attr :running?, :boolean, default: false
  attr :writable?, :boolean, default: true

  def proactive_tray_pane(assigns) do
    ~H"""
    <section
      id="proactive-scout-tray"
      aria-label="Proactive Scout Review Tray"
      class="flex min-h-0 flex-1 flex-col bg-white"
    >
      <header class="flex h-[52px] shrink-0 items-center justify-between border-b border-border px-4">
        <div class="flex min-w-0 items-center gap-2">
          <h2 class="font-display text-[15px] font-semibold text-ink">Proactive Scout</h2>
          <span
            :if={@drafts != []}
            class="rounded-pill bg-pine-bg px-2 py-0.5 font-mono text-[11px] font-semibold text-pine-fg"
          >
            {length(@drafts)} pending
          </span>
        </div>
        <button
          type="button"
          phx-click="close_sidebar"
          aria-label="Close scout tray"
          class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-canvas hover:text-ink"
        >
          ×
        </button>
      </header>

      <div class="min-h-0 flex-1 space-y-4 overflow-y-auto px-4 py-3.5">
        <!-- Opt-In & Standing Brief Controls -->
        <section class="rounded-[10px] border border-border bg-canvas/45 p-3">
          <div class="flex items-center justify-between gap-2">
            <div>
              <div class="text-[12.5px] font-semibold text-ink">
                Read-only thread scout
              </div>
              <div class="text-[11.5px] text-muted">
                Researches &amp; offers next steps; never edits repos or builds unilaterally.
              </div>
            </div>
            <button
              :if={@writable?}
              id="proactive-toggle-enabled-btn"
              type="button"
              phx-click="toggle_proactive_enabled"
              aria-pressed={to_string(@config.enabled)}
              class={[
                "inline-flex h-7 shrink-0 cursor-pointer items-center rounded-control border px-2.5 text-[11.5px] font-semibold transition-colors",
                @config.enabled && "border-pine bg-pine-bg text-pine-fg",
                not @config.enabled && "border-border-strong bg-white text-muted hover:text-ink"
              ]}
            >
              {if @config.enabled, do: "Active", else: "Enable"}
            </button>
          </div>

          <form
            :if={@writable?}
            id="proactive-brief-form"
            phx-submit="save_proactive_brief"
            class="mt-3 space-y-2 border-t border-border/70 pt-2.5"
          >
            <label for="proactive-standing-brief" class="block text-[11px] font-semibold text-muted">
              Standing brief (optional focus for this thread)
            </label>
            <textarea
              id="proactive-standing-brief"
              name="standing_brief"
              rows="2"
              placeholder="e.g. Watch for webhook retry latency regressions or new Oban patterns"
              class="w-full rounded-control border border-border-strong bg-white px-2.5 py-1.5 text-[12px] text-ink focus:border-pine focus:outline-none"
            ><%= @config.standing_brief || "" %></textarea>
            <div class="flex items-center justify-between gap-2">
              <div class="flex items-center gap-1.5 text-[11.5px] text-muted">
                <label for="proactive-cadence-input">Cadence (h):</label>
                <input
                  id="proactive-cadence-input"
                  type="number"
                  min="1"
                  max="168"
                  name="cadence_hours"
                  value={@config.cadence_hours || 24}
                  class="h-7 w-16 rounded-control border border-border-strong bg-white px-2 font-mono text-[11.5px] text-ink"
                />
              </div>
              <div class="flex items-center gap-1.5">
                <button
                  type="submit"
                  class="h-7 cursor-pointer rounded-control border border-border-strong bg-white px-2.5 text-[11.5px] font-semibold text-ink hover:bg-canvas"
                >
                  Save
                </button>
                <button
                  id="proactive-run-now-btn"
                  type="button"
                  phx-click="run_proactive_scout_now"
                  disabled={@running?}
                  class="h-7 cursor-pointer rounded-control bg-pine px-2.5 text-[11.5px] font-semibold text-white hover:bg-pine-hover disabled:opacity-60"
                >
                  {if @running?, do: "Scouting…", else: "Scout now"}
                </button>
              </div>
            </div>
          </form>
        </section>

        <!-- Pending Insight & Offer Cards -->
        <section class="space-y-3">
          <div class="text-[11px] font-semibold uppercase tracking-wide text-muted">
            Review Tray ({length(@drafts)})
          </div>

          <%= if @drafts == [] do %>
            <div class="rounded-[10px] border border-dashed border-border-strong bg-canvas/30 px-4 py-6 text-center text-[12.5px] text-muted">
              No pending insights right now. High-signal findings verified by the cross-model skeptic land quietly here.
            </div>
          <% else %>
            <article
              :for={draft <- @drafts}
              id={"proactive-draft-#{draft.id}"}
              class="rounded-[10px] border border-border bg-white p-3.5 shadow-2xs"
            >
              <div class="flex items-start justify-between gap-2">
                <h3 class="font-display text-[14px] font-bold text-ink">{draft.title}</h3>
                <span class="shrink-0 rounded-pill border border-pine-border bg-pine-bg px-1.5 py-0.5 font-mono text-[10px] font-semibold text-pine-fg">
                  verified
                </span>
              </div>

              <p class="mt-1 text-[12px] text-ink-2">
                <strong class="font-semibold text-ink">Why now:</strong> {draft.why_now}
              </p>

              <p
                :if={draft.affected_item && draft.affected_item != ""}
                class="mt-1 font-mono text-[11px] text-muted"
              >
                Affects: {draft.affected_item}
              </p>

              <div class="mt-2 rounded-control bg-canvas/55 p-2.5 text-[12.5px]">
                <Markdown.markdown content={draft.insight_markdown} class="prose prose-xs max-w-none" />
              </div>

              <!-- Cited Evidence -->
              <% evidence = Draft.evidence_list(draft) %>
              <div :if={evidence != []} class="mt-2.5 space-y-1">
                <div class="text-[10.5px] font-semibold uppercase tracking-wide text-muted">
                  Cited Evidence
                </div>
                <ul class="space-y-1">
                  <li
                    :for={ev <- evidence}
                    class="rounded border border-border/70 bg-canvas/30 px-2 py-1 text-[11px] text-ink-2"
                  >
                    <span class="font-mono font-semibold text-pine-fg">{ev["ref"]}</span>
                    <span :if={ev["excerpt"] && ev["excerpt"] != ""}> — {ev["excerpt"]}</span>
                  </li>
                </ul>
              </div>

              <p
                :if={draft.uncertainty && draft.uncertainty != ""}
                class="mt-2 text-[11.5px] italic text-muted"
              >
                Caveat: {draft.uncertainty}
              </p>

              <!-- Concrete Offers -->
              <% offers = Draft.offers_list(draft) %>
              <div
                :if={@writable? and offers != []}
                class="mt-3 space-y-1.5 border-t border-border/80 pt-2.5"
              >
                <div class="text-[10.5px] font-semibold uppercase tracking-wide text-muted">
                  Offers (Accept to act)
                </div>
                <div :for={{offer, idx} <- Enum.with_index(offers)} class="space-y-1.5">
                  <% info = Offers.details(draft, offer) %>
                  <p
                    :if={info}
                    class="whitespace-pre-wrap break-words text-[12px] text-ink-2"
                    phx-no-format
                  >{info.preview}</p>
                  <button
                    :if={info}
                    id={"proactive-accept-#{draft.id}-#{idx}"}
                    type="button"
                    phx-click="accept_proactive_offer"
                    phx-value-draft_id={draft.id}
                    phx-value-offer_index={idx}
                    class="flex w-full cursor-pointer items-center justify-between rounded-control border border-pine-border bg-pine-bg/60 px-2.5 py-1.5 text-left text-[12px] font-semibold text-pine-fg transition-colors hover:bg-pine-bg"
                  >
                    <span>{info.label}</span>
                    <span class="font-mono text-[10px] opacity-80">→</span>
                  </button>
                </div>
              </div>

              <!-- Snooze & 1-Click Dismiss Reasons -->
              <div
                :if={@writable?}
                class="mt-3 flex flex-wrap items-center justify-between gap-1.5 border-t border-border/70 pt-2"
              >
                <button
                  id={"proactive-snooze-#{draft.id}"}
                  type="button"
                  phx-click="snooze_proactive_draft"
                  phx-value-draft_id={draft.id}
                  phx-value-days="7"
                  class="cursor-pointer rounded-control border border-border bg-white px-2 py-0.5 text-[11px] font-medium text-muted hover:text-ink"
                >
                  Snooze 7d
                </button>
                <div class="flex flex-wrap items-center gap-1">
                  <button
                    :for={
                      {code, label} <- [
                        {"already_done", "Already done"},
                        {"stale", "Stale"},
                        {"wrong", "Wrong"},
                        {"not_useful", "Not useful"}
                      ]
                    }
                    id={"proactive-dismiss-#{draft.id}-#{code}"}
                    type="button"
                    phx-click="dismiss_proactive_draft"
                    phx-value-draft_id={draft.id}
                    phx-value-reason={code}
                    class="cursor-pointer rounded-control px-1.5 py-0.5 text-[10.5px] font-medium text-muted hover:bg-error-bg hover:text-error-fg"
                  >
                    {label}
                  </button>
                </div>
              </div>
            </article>
          <% end %>
        </section>

        <!-- Recent Resolved Offer Attribution -->
        <% resolved = FactoryHarnessUi.Proactive.list_recent_resolved_drafts(@thread.id, limit: 5) %>
        <section :if={resolved != []} class="border-t border-border pt-3">
          <div class="mb-1.5 text-[11px] font-semibold uppercase tracking-wide text-muted">
            Recent Decisions ({length(resolved)})
          </div>
          <ul class="space-y-1 text-[11.5px]">
            <li
              :for={d <- resolved}
              class="flex items-center justify-between gap-2 rounded bg-canvas/45 px-2 py-1 text-ink-2"
            >
              <span class="truncate font-medium text-ink">{d.title}</span>
              <span class="shrink-0 font-mono text-[10.5px] text-muted">
                {d.status}{if d.resolved_by_name, do: " · #{d.resolved_by_name}", else: ""}
              </span>
            </li>
          </ul>
        </section>

        <!-- Private Run Ledger -->
        <section :if={@runs != []} class="border-t border-border pt-3">
          <div class="mb-1.5 text-[11px] font-semibold uppercase tracking-wide text-muted">
            Recent Scout Runs ({length(@runs)})
          </div>
          <ul class="space-y-1 font-mono text-[11px]">
            <li
              :for={r <- @runs}
              class="flex items-center justify-between gap-2 rounded bg-canvas/50 px-2 py-1 text-muted"
            >
              <span class="truncate">
                <strong class="text-ink">S{r.stage_reached}</strong> · {r.outcome}
              </span>
              <span class="shrink-0">{r.duration_ms}ms</span>
            </li>
          </ul>
        </section>
      </div>
    </section>
    """
  end
end
