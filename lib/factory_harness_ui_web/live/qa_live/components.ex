defmodule FactoryHarnessUiWeb.QaLive.Components do
  @moduledoc """
  Functional HEEx components for the PAL Unified QA Workbench.

  Strict CSP: zero inline `style=` attributes anywhere in this module.
  Verified visual pins are rendered using SVG `<svg viewBox="0 0 width height">`
  matching measured PNG IHDR dimensions.
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUi.Qa.Triage

  # --- Suites & Triage View -----------------------------------------------

  attr :workspace, :map, required: true
  attr :writable?, :boolean, default: true
  attr :sites, :list, required: true
  attr :suite_entries, :list, required: true
  attr :open_p1s, :integer, default: 0
  attr :passing_suites, :integer, default: 0
  attr :selected_suite_id, :any, default: nil
  attr :selected_run, :map, default: nil
  attr :selected_scenario_id, :string, default: nil
  attr :selected_result, :map, default: nil
  attr :verified_pins, :list, default: []
  attr :failure_groups, :list, default: []
  attr :show_pins?, :boolean, default: true
  attr :compare_baseline?, :boolean, default: false
  attr :has_design_baseline?, :boolean, default: false
  attr :inspector_tab, :atom, default: :pillars
  attr :product_context, :map, default: nil
  attr :cross_repo_fix?, :boolean, default: false

  def suites_triage_view(assigns) do
    ~H"""
    <section id="qa-suites-triage" class="space-y-5">
      <%!-- Top KPI Strip --%>
      <div id="qa-kpi-strip" class="grid grid-cols-1 gap-3 sm:grid-cols-4">
        <div class="rounded-panel border border-border bg-white p-4">
          <p class="text-[11.5px] font-semibold uppercase tracking-wide text-muted">Open P1s</p>
          <p
            id="qa-kpi-open-p1s"
            class={[
              "mt-1 font-display text-[24px] font-semibold",
              @open_p1s > 0 && "text-error-fg",
              @open_p1s == 0 && "text-pine-fg"
            ]}
          >
            {@open_p1s}
          </p>
          <p class="text-[11.5px] text-muted">Fresh completed runs only</p>
        </div>

        <div class="rounded-panel border border-border bg-white p-4">
          <p class="text-[11.5px] font-semibold uppercase tracking-wide text-muted">Suites Passing</p>
          <p id="qa-kpi-passing" class="mt-1 font-display text-[24px] font-semibold text-ink">
            {@passing_suites} / {length(@suite_entries)}
          </p>
          <p class="text-[11.5px] text-muted">Latest run status</p>
        </div>

        <div class="rounded-panel border border-border bg-white p-4 sm:col-span-2">
          <p class="text-[11.5px] font-semibold uppercase tracking-wide text-muted">
            4-Pillar Health (Selected Run)
          </p>
          <div class="mt-2 flex flex-wrap gap-2">
            <.pillar_kpi
              :for={pillar <- ~w(functional visual console a11y)}
              pillar={pillar}
              summary={(@selected_run && @selected_run.pillars_summary_json) || %{}}
            />
          </div>
        </div>
      </div>

      <%!-- Empty State when no sites or suites --%>
      <div
        :if={@suite_entries == []}
        id="qa-empty-state"
        class="rounded-panel border border-border bg-white p-10 text-center"
      >
        <p class="font-display text-[17px] font-semibold text-ink">No QA suites configured yet</p>
        <p class="mt-1.5 text-[13.5px] text-muted">
          Register a local or staging site first, then add an executable QA suite linked to your Product Graph journeys and screens.
        </p>
        <div :if={@writable?} class="mt-4 flex flex-wrap justify-center gap-2">
          <button
            :if={@sites == []}
            type="button"
            phx-click="switch_tab"
            phx-value-tab="sites"
            class="inline-flex h-8 items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
          >
            Register first site →
          </button>
          <button
            :if={@sites != []}
            type="button"
            phx-click="open_suite_modal"
            class="inline-flex h-8 items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
          >
            Create first QA suite
          </button>
        </div>
      </div>

      <%!-- Split Triage Layout --%>
      <div :if={@suite_entries != []} class="grid grid-cols-1 gap-5 lg:grid-cols-12">
        <%!-- Left Column: Suites & Scenarios --%>
        <div class="space-y-4 lg:col-span-5">
          <div id="qa-suites-list" class="rounded-panel border border-border bg-white">
            <div class="border-b border-border px-4 py-2.5">
              <h2 class="text-[12.5px] font-semibold uppercase tracking-wide text-muted">
                Suites (severity order)
              </h2>
            </div>

            <div class="divide-y divide-border">
              <div
                :for={entry <- @suite_entries}
                id={"qa-suite-row-#{entry.id}"}
                class={[
                  "p-3.5 transition-colors",
                  @selected_suite_id == entry.id && "bg-pine-bg/35"
                ]}
              >
                <div class="flex items-start justify-between gap-2">
                  <button
                    type="button"
                    phx-click="select_suite"
                    phx-value-id={entry.id}
                    class="min-w-0 flex-1 text-left"
                  >
                    <div class="flex flex-wrap items-center gap-1.5">
                      <span class="truncate text-[13.5px] font-semibold text-ink">
                        {entry.title}
                      </span>
                      <.run_status_badge status={entry.latest_run && entry.latest_run.status} />
                      <span
                        :if={entry.suite.include_in_verification}
                        class="rounded-badge border border-pine-border bg-pine-bg px-1.5 py-0.5 text-[10px] font-semibold text-pine-fg"
                      >
                        Q2 Gate
                      </span>
                    </div>
                    <div class="mt-1 flex flex-wrap items-center gap-2 font-mono text-[11px] text-muted">
                      <span>{entry.slug}</span>
                      <span :if={entry.suite.journey_id}>{entry.suite.journey_id}</span>
                      <span>{length(entry.suite.scenarios_json || [])} scenario(s)</span>
                    </div>
                  </button>

                  <div :if={@writable?} class="flex shrink-0 items-center gap-1.5">
                    <button
                      :if={entry.latest_run && entry.latest_run.status in ["queued", "running"]}
                      id={"cancel-qa-run-#{entry.latest_run.id}"}
                      type="button"
                      phx-click="cancel_run"
                      phx-value-id={entry.latest_run.id}
                      class="inline-flex h-7 items-center rounded-control border border-error-border bg-white px-2.5 text-[11.5px] font-semibold text-error-fg hover:bg-error-bg"
                    >
                      Cancel
                    </button>
                    <button
                      :if={
                        is_nil(entry.latest_run) or
                          entry.latest_run.status not in ["queued", "running"]
                      }
                      id={"run-qa-suite-#{entry.id}"}
                      type="button"
                      phx-click="run_suite"
                      phx-value-id={entry.id}
                      class="inline-flex h-7 items-center rounded-control border border-border-strong bg-white px-2.5 text-[11.5px] font-semibold text-ink hover:bg-surface"
                    >
                      Run suite
                    </button>
                  </div>
                </div>
              </div>
            </div>
          </div>

          <%!-- Failure Groups --%>
          <div
            :if={@failure_groups != []}
            id="qa-failure-groups"
            class="rounded-panel border border-error-border bg-error-bg/40 p-3.5"
          >
            <h3 class="text-[12px] font-semibold uppercase tracking-wide text-error-fg">
              Failure Groups ({length(@failure_groups)})
            </h3>
            <ul class="mt-2 space-y-2">
              <li
                :for={group <- @failure_groups}
                class="flex items-center justify-between gap-2 rounded-control border border-border bg-white px-3 py-2 text-[12px]"
              >
                <div class="min-w-0">
                  <p class="truncate font-semibold text-ink">{group.summary}</p>
                  <p class="font-mono text-[11px] text-muted">
                    {group.count} scenario(s) · {group.key}
                  </p>
                </div>
                <button
                  :if={@writable?}
                  type="button"
                  phx-click="spawn_group_fix"
                  phx-value-key={group.key}
                  class="shrink-0 rounded-control border border-border-strong bg-white px-2 py-1 text-[11.5px] font-semibold text-ink hover:bg-surface"
                >
                  Fix group →
                </button>
              </li>
            </ul>
          </div>

          <%!-- Scenarios List in Selected Run --%>
          <div
            :if={@selected_run}
            id="qa-scenarios-list"
            class="rounded-panel border border-border bg-white"
          >
            <div class="flex items-center justify-between border-b border-border px-4 py-2.5">
              <h3 class="text-[12.5px] font-semibold uppercase tracking-wide text-muted">
                Run #{@selected_run.id} Scenarios
              </h3>
              <.run_status_badge status={@selected_run.status} />
            </div>

            <div
              :if={@selected_run.error_message}
              class="border-b border-error-border bg-error-bg px-4 py-2 text-[12px] text-error-fg"
            >
              {@selected_run.error_message}
            </div>

            <p
              :if={(@selected_run.scenario_results || []) == []}
              class="p-4 text-[12.5px] text-muted"
            >
              No scenario results recorded for this run yet.
            </p>

            <div class="divide-y divide-border">
              <button
                :for={res <- @selected_run.scenario_results || []}
                id={"qa-scenario-row-#{res.scenario_id}"}
                type="button"
                phx-click="select_scenario"
                phx-value-id={res.scenario_id}
                class={[
                  "flex w-full items-center justify-between gap-2 px-4 py-3 text-left transition-colors hover:bg-surface",
                  @selected_scenario_id == res.scenario_id && "bg-pine-bg/35"
                ]}
              >
                <div class="min-w-0">
                  <div class="flex flex-wrap items-center gap-1.5">
                    <span class="truncate text-[13px] font-semibold text-ink">{res.title}</span>
                    <span
                      :if={res.screen_id}
                      class="rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[10.5px] text-ink-2"
                    >
                      {res.screen_id}
                    </span>
                  </div>
                  <p class="mt-0.5 truncate font-mono text-[11px] text-muted">{res.route || "/"}</p>
                </div>
                <.pillar_state_badge state={res.status} />
              </button>
            </div>
          </div>
        </div>

        <%!-- Right Column: Scenario Evidence Inspector --%>
        <div class="lg:col-span-7">
          <div
            :if={is_nil(@selected_result)}
            id="qa-inspector-empty"
            class="rounded-panel border border-border bg-white p-10 text-center"
          >
            <p class="font-display text-[16px] font-semibold text-ink">Select or run a QA suite</p>
            <p class="mt-1 text-[13px] text-muted">
              Scenario screenshots, 4-pillar grades, verified pins, and console errors appear here.
            </p>
          </div>

          <div
            :if={@selected_result}
            id="qa-evidence-inspector"
            class="space-y-4 rounded-panel border border-border bg-white p-5"
          >
            <div class="flex flex-wrap items-start justify-between gap-3">
              <div class="min-w-0">
                <div class="flex flex-wrap items-center gap-2">
                  <h2 class="font-display text-[18px] font-semibold text-ink">
                    {@selected_result.title}
                  </h2>
                  <.pillar_state_badge state={@selected_result.status} />
                  <span
                    :if={@selected_result.screen_id}
                    class="rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[11px] text-ink-2"
                  >
                    {@selected_result.screen_id}
                  </span>
                </div>
                <p class="mt-0.5 font-mono text-[12px] text-muted">
                  {@selected_result.route || "/"}
                  <span :if={@selected_result.duration_ms}> · {@selected_result.duration_ms} ms</span>
                </p>
              </div>

              <div class="flex flex-wrap items-center gap-2">
                <button
                  :if={@verified_pins != []}
                  id="qa-toggle-pins-btn"
                  type="button"
                  phx-click="toggle_pins"
                  class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface"
                >
                  {if @show_pins?,
                    do: "Hide pins (#{length(@verified_pins)})",
                    else: "Show pins (#{length(@verified_pins)})"}
                </button>
                <button
                  :if={@has_design_baseline?}
                  id="qa-toggle-baseline-btn"
                  type="button"
                  phx-click="toggle_baseline"
                  class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface"
                >
                  {if @compare_baseline?, do: "Single capture", else: "Compare baseline"}
                </button>
                <button
                  :if={@writable? and @selected_result.status in ["fail", "error"]}
                  id="qa-spawn-fix-btn"
                  type="button"
                  phx-click="spawn_fix"
                  class="inline-flex h-8 items-center rounded-control bg-cta px-3 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
                >
                  {if @cross_repo_fix?,
                    do: "Fix failure → Create Epic",
                    else: "Fix failure → Create Spec"}
                </button>
              </div>
            </div>

            <%!-- Capture Preview with SVG Verified Pin Overlay --%>
            <div
              :if={@selected_result.capture_rel_path}
              class={[
                "grid gap-3",
                @compare_baseline? && "grid-cols-1 md:grid-cols-2",
                !@compare_baseline? && "grid-cols-1"
              ]}
            >
              <figure class="overflow-hidden rounded-control border border-border bg-canvas">
                <figcaption class="flex items-center justify-between border-b border-border bg-surface px-3 py-1.5 text-[11.5px] font-semibold text-muted">
                  <span>Live QA Capture</span>
                  <span :if={@selected_result.capture_width} class="font-mono">
                    {@selected_result.capture_width}×{@selected_result.capture_height}
                  </span>
                </figcaption>
                <div class="relative">
                  <img
                    src={"/workspaces/#{@workspace.id}/qa-runs/#{@selected_run.id}/captures/#{Path.basename(@selected_result.capture_rel_path)}"}
                    alt={"QA capture for #{@selected_result.title}"}
                    class="block h-auto w-full"
                  />
                  <svg
                    :if={
                      @show_pins? and @verified_pins != [] and
                        is_integer(@selected_result.capture_width) and
                        is_integer(@selected_result.capture_height)
                    }
                    id="qa-verified-pins-svg"
                    viewBox={"0 0 #{@selected_result.capture_width} #{@selected_result.capture_height}"}
                    preserveAspectRatio="none"
                    class="pointer-events-none absolute inset-0 h-full w-full"
                    aria-label="Verified visual defect pins"
                  >
                    <g :for={pin <- @verified_pins}>
                      <circle
                        cx={pin.x}
                        cy={pin.y}
                        r="16"
                        class="fill-error-fg/85 stroke-white"
                        stroke-width="3"
                      />
                      <text
                        x={pin.x}
                        y={pin.y + 5}
                        text-anchor="middle"
                        class="fill-white text-[14px] font-bold"
                      >
                        {pin.number}
                      </text>
                    </g>
                  </svg>
                </div>
              </figure>

              <figure
                :if={@compare_baseline? and @selected_result.screen_id}
                id="qa-design-baseline-figure"
                class="overflow-hidden rounded-control border border-border bg-canvas"
              >
                <figcaption class="border-b border-border bg-surface px-3 py-1.5 text-[11.5px] font-semibold text-muted">
                  Design Baseline ({@selected_result.screen_id})
                </figcaption>
                <img
                  src={"/workspaces/#{@workspace.id}/product-graph/surfaces/#{@selected_result.screen_id}/capture?kind=design"}
                  alt={"Design baseline for #{@selected_result.screen_id}"}
                  class="block h-auto w-full"
                />
              </figure>
            </div>

            <%!-- Inspector Sub-Tabs --%>
            <div class="flex flex-wrap gap-1 border-b border-border" role="tablist">
              <button
                id="qa-inspector-tab-pillars"
                type="button"
                role="tab"
                aria-selected={to_string(@inspector_tab == :pillars)}
                phx-click="select_inspector_tab"
                phx-value-tab="pillars"
                class={[
                  "border-b-2 px-3 py-2 text-[12.5px] font-semibold",
                  @inspector_tab == :pillars && "border-pine text-ink",
                  @inspector_tab != :pillars && "border-transparent text-muted hover:text-ink"
                ]}
              >
                Pillars &amp; Assertions
              </button>
              <button
                id="qa-inspector-tab-console"
                type="button"
                role="tab"
                aria-selected={to_string(@inspector_tab == :console)}
                phx-click="select_inspector_tab"
                phx-value-tab="console"
                class={[
                  "border-b-2 px-3 py-2 text-[12.5px] font-semibold",
                  @inspector_tab == :console && "border-pine text-ink",
                  @inspector_tab != :console && "border-transparent text-muted hover:text-ink"
                ]}
              >
                Console &amp; Network ({length(@selected_result.console_errors_json || [])})
              </button>
              <button
                id="qa-inspector-tab-context"
                type="button"
                role="tab"
                aria-selected={to_string(@inspector_tab == :context)}
                phx-click="select_inspector_tab"
                phx-value-tab="context"
                class={[
                  "border-b-2 px-3 py-2 text-[12.5px] font-semibold",
                  @inspector_tab == :context && "border-pine text-ink",
                  @inspector_tab != :context && "border-transparent text-muted hover:text-ink"
                ]}
              >
                Product Context
              </button>
            </div>

            <%!-- Pillars Tab --%>
            <div
              :if={@inspector_tab == :pillars}
              id="qa-panel-pillars"
              class="grid grid-cols-1 gap-3 sm:grid-cols-2"
            >
              <% graded = Triage.grade_pillars(@selected_result.pillars_json) %>
              <div
                :for={pillar <- [:functional, :visual, :console, :a11y]}
                class="rounded-control border border-border bg-canvas p-3"
              >
                <div class="flex items-center justify-between gap-2">
                  <span class="text-[12.5px] font-semibold capitalize text-ink">{pillar}</span>
                  <.pillar_state_badge state={Atom.to_string(graded.pillars[pillar].state)} />
                </div>
                <p class="mt-1.5 text-[12px] text-muted">
                  {graded.pillars[pillar].reason || "No detail recorded."}
                </p>
              </div>
            </div>

            <%!-- Console & Network Tab --%>
            <div :if={@inspector_tab == :console} id="qa-panel-console" class="space-y-2">
              <p
                :if={(@selected_result.console_errors_json || []) == []}
                class="text-[13px] text-muted"
              >
                Zero console or HTTP &ge; 400 errors recorded for this scenario.
              </p>
              <div
                :for={err <- @selected_result.console_errors_json || []}
                class="rounded-control border border-error-border bg-error-bg/50 px-3 py-2 font-mono text-[12px] text-error-fg"
              >
                <span class="font-semibold uppercase">[{err["kind"] || "error"}]</span>
                <span :if={err["status"]} class="ml-1">HTTP {err["status"]}</span>
                <span class="ml-1 break-all">{err["message"] || err["url"]}</span>
              </div>
            </div>

            <%!-- Product Context Tab --%>
            <div :if={@inspector_tab == :context} id="qa-panel-context" class="space-y-3 text-[13px]">
              <%= if @product_context do %>
                <div class="flex flex-wrap items-center gap-2">
                  <span class="font-mono font-semibold text-ink">
                    {@product_context.surface.screen_id}
                  </span>
                  <span class="text-ink-2">{@product_context.surface.name}</span>
                  <span
                    :if={@product_context.surface.repository}
                    class="rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[11px] text-muted"
                  >
                    {@product_context.surface.repository}
                  </span>
                </div>
                <div>
                  <p class="text-[12px] font-semibold uppercase tracking-wide text-muted">
                    Affected Journeys
                  </p>
                  <div class="mt-1 flex flex-wrap gap-1.5">
                    <.link
                      :for={jid <- @product_context.blast_radius.affected_journeys}
                      navigate={~p"/workspaces/#{@workspace.id}/journeys/#{jid}"}
                      class="rounded-pill border border-border-strong bg-surface px-2.5 py-0.5 font-mono text-[11.5px] font-semibold text-ink hover:border-pine hover:text-pine-fg"
                    >
                      {jid} →
                    </.link>
                    <span
                      :if={@product_context.blast_radius.affected_journeys == []}
                      class="text-[12.5px] text-muted"
                    >
                      No journeys reference this surface yet.
                    </span>
                  </div>
                </div>
              <% else %>
                <p class="text-muted">
                  This scenario is not linked to a canonical <span class="font-mono">SCRN-###</span>
                  surface in the Product Graph.
                </p>
              <% end %>
            </div>
          </div>
        </div>
      </div>
    </section>
    """
  end

  # --- Sites & Sign-In View -----------------------------------------------

  attr :workspace, :map, required: true
  attr :writable?, :boolean, default: true
  attr :sites, :list, required: true

  def sites_view(assigns) do
    ~H"""
    <section id="qa-sites-view" class="space-y-4">
      <div
        :if={@sites == []}
        id="qa-sites-empty"
        class="rounded-panel border border-border bg-white p-10 text-center"
      >
        <p class="font-display text-[17px] font-semibold text-ink">No target sites registered</p>
        <p class="mt-1.5 text-[13.5px] text-muted">
          Add a local loopback server (`http://localhost:4000`) or an `https://` staging environment to run browser QA suites.
        </p>
        <button
          :if={@writable?}
          type="button"
          phx-click="open_site_modal"
          class="mt-4 inline-flex h-8 items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
        >
          Register first site
        </button>
      </div>

      <div :if={@sites != []} id="qa-sites-list" class="grid grid-cols-1 gap-4 md:grid-cols-2">
        <article
          :for={site <- @sites}
          id={"qa-site-card-#{site.id}"}
          class="flex flex-col justify-between rounded-panel border border-border bg-white p-4"
        >
          <div>
            <div class="flex items-start justify-between gap-2">
              <div>
                <h2 class="text-[15px] font-semibold text-ink">{site.name}</h2>
                <p class="font-mono text-[12px] text-muted">{site.base_url}{site.health_path}</p>
              </div>
              <.auth_status_badge status={site.auth_profile_status} />
            </div>

            <div class="mt-3 flex flex-wrap gap-1.5 font-mono text-[11px] text-ink-2">
              <span class="rounded-badge bg-surface px-1.5 py-0.5">{site.slug}</span>
              <span :if={site.repository} class="rounded-badge bg-surface px-1.5 py-0.5">
                repo: {site.repository}
              </span>
              <span
                :if={site.frozen_dataset_ref}
                class="rounded-badge border border-pine-border bg-pine-bg px-1.5 py-0.5 text-pine-fg"
              >
                {site.frozen_dataset_ref}
              </span>
            </div>
          </div>

          <div
            :if={@writable?}
            class="mt-4 flex flex-wrap items-center gap-2 border-t border-border pt-3"
          >
            <button
              id={"open-auth-modal-#{site.id}"}
              type="button"
              phx-click="open_auth_modal"
              phx-value-site_id={site.id}
              class="inline-flex h-7 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface"
            >
              Save auth session
            </button>
            <button
              id={"check-sign-in-#{site.id}"}
              type="button"
              phx-click="check_sign_in"
              phx-value-site_id={site.id}
              class="inline-flex h-7 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface"
            >
              Check sign-in
            </button>
            <button
              :if={site.auth_profile_status != "none"}
              id={"clear-auth-#{site.id}"}
              type="button"
              phx-click="delete_auth_profile"
              phx-value-site_id={site.id}
              data-confirm={"Clear the saved sign-in session for #{site.name}? You’ll need to save a new session to run signed-in checks."}
              class="inline-flex h-7 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-muted hover:text-error-fg"
            >
              Clear auth
            </button>
            <button
              id={"delete-site-#{site.id}"}
              type="button"
              phx-click="delete_site"
              phx-value-id={site.id}
              data-confirm={"Permanently delete #{site.name} (#{site.slug}), its saved sign-in session and all its QA suites, runs and scenario results?"}
              class="ml-auto inline-flex h-7 items-center rounded-control border border-error-border bg-white px-2.5 text-[12px] font-semibold text-error-fg hover:bg-error-bg"
            >
              Delete site
            </button>
          </div>
        </article>
      </div>
    </section>
    """
  end

  # --- Modals -------------------------------------------------------------

  attr :form, :map, required: true
  attr :repo_options, :list, required: true
  attr :error, :string, default: nil

  def new_site_modal(assigns) do
    ~H"""
    <div
      id="qa-new-site-modal"
      role="dialog"
      aria-modal="true"
      class="fixed inset-0 z-40 flex items-center justify-center bg-ink/40 p-4"
    >
      <div class="w-full max-w-lg rounded-panel border border-border bg-white p-5 shadow-lg">
        <h2 class="font-display text-[17px] font-semibold text-ink">Register QA Site</h2>
        <div
          :if={@error}
          id="qa-site-modal-error"
          class="mt-3 rounded-control border border-error-border bg-error-bg px-3 py-2 text-[12.5px] text-error-fg"
        >
          {@error}
        </div>
        <form id="qa-new-site-form" phx-submit="create_site" class="mt-4 space-y-3 text-[12.5px]">
          <div class="grid grid-cols-2 gap-3">
            <div>
              <label for="site-slug" class="block font-semibold text-ink-2">Slug</label>
              <input
                id="site-slug"
                type="text"
                name="site[slug]"
                value={@form["slug"]}
                required
                placeholder="local-app"
                class="mt-1 h-8 w-full rounded-control border border-border-strong px-2.5 font-mono"
              />
            </div>
            <div>
              <label for="site-name" class="block font-semibold text-ink-2">Name</label>
              <input
                id="site-name"
                type="text"
                name="site[name]"
                value={@form["name"]}
                required
                placeholder="Local Dev App"
                class="mt-1 h-8 w-full rounded-control border border-border-strong px-2.5"
              />
            </div>
          </div>
          <div>
            <label for="site-base-url" class="block font-semibold text-ink-2">Base URL (localhost http:// or https://)</label>
            <input
              id="site-base-url"
              type="text"
              name="site[base_url]"
              value={@form["base_url"]}
              required
              placeholder="http://localhost:4000"
              class="mt-1 h-8 w-full rounded-control border border-border-strong px-2.5 font-mono"
            />
          </div>
          <div class="grid grid-cols-2 gap-3">
            <div>
              <label for="site-health-path" class="block font-semibold text-ink-2">Health Path</label>
              <input
                id="site-health-path"
                type="text"
                name="site[health_path]"
                value={@form["health_path"]}
                placeholder="/"
                class="mt-1 h-8 w-full rounded-control border border-border-strong px-2.5 font-mono"
              />
            </div>
            <div>
              <label for="site-repo" class="block font-semibold text-ink-2">Repository (optional)</label>
              <select
                id="site-repo"
                name="site[repository]"
                class="mt-1 h-8 w-full rounded-control border border-border-strong bg-white px-2"
              >
                <option value="">None</option>
                <option :for={r <- @repo_options} value={r} selected={@form["repository"] == r}>
                  {r}
                </option>
              </select>
            </div>
          </div>
          <div>
            <label for="site-frozen-ref" class="block font-semibold text-ink-2">Frozen Dataset Ref (optional)</label>
            <input
              id="site-frozen-ref"
              type="text"
              name="site[frozen_dataset_ref]"
              value={@form["frozen_dataset_ref"]}
              placeholder="frozen:orders-seed@0123456789abcdef"
              class="mt-1 h-8 w-full rounded-control border border-border-strong px-2.5 font-mono"
            />
          </div>
          <div class="flex justify-end gap-2 pt-2">
            <button
              type="button"
              phx-click="close_modal"
              class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 font-semibold text-ink"
            >Cancel</button>
            <button
              id="submit-new-site-btn"
              type="submit"
              class="inline-flex h-8 items-center rounded-control bg-cta px-3.5 font-semibold text-white"
            >Save site</button>
          </div>
        </form>
      </div>
    </div>
    """
  end

  attr :form, :map, required: true
  attr :sites, :list, required: true
  attr :error, :string, default: nil

  def new_suite_modal(assigns) do
    ~H"""
    <div
      id="qa-new-suite-modal"
      role="dialog"
      aria-modal="true"
      class="fixed inset-0 z-40 flex items-center justify-center bg-ink/40 p-4"
    >
      <div class="max-h-full w-full max-w-lg overflow-y-auto rounded-panel border border-border bg-white p-5 shadow-lg">
        <h2 class="font-display text-[17px] font-semibold text-ink">New QA Suite</h2>
        <div
          :if={@error}
          id="qa-suite-modal-error"
          class="mt-3 rounded-control border border-error-border bg-error-bg px-3 py-2 text-[12.5px] text-error-fg"
        >
          {@error}
        </div>
        <form id="qa-new-suite-form" phx-submit="create_suite" class="mt-4 space-y-3 text-[12.5px]">
          <div class="grid grid-cols-2 gap-3">
            <div>
              <label for="suite-site" class="block font-semibold text-ink-2">Target Site</label>
              <select
                id="suite-site"
                name="suite[site_id]"
                required
                class="mt-1 h-8 w-full rounded-control border border-border-strong bg-white px-2"
              >
                <option
                  :for={s <- @sites}
                  value={s.id}
                  selected={to_string(s.id) == to_string(@form["site_id"])}
                >
                  {s.name}
                </option>
              </select>
            </div>
            <div>
              <label for="suite-slug" class="block font-semibold text-ink-2">Slug</label>
              <input
                id="suite-slug"
                type="text"
                name="suite[slug]"
                value={@form["slug"]}
                required
                placeholder="checkout-e2e"
                class="mt-1 h-8 w-full rounded-control border border-border-strong px-2.5 font-mono"
              />
            </div>
          </div>
          <div>
            <label for="suite-title" class="block font-semibold text-ink-2">Title</label>
            <input
              id="suite-title"
              type="text"
              name="suite[title]"
              value={@form["title"]}
              required
              placeholder="Checkout E2E"
              class="mt-1 h-8 w-full rounded-control border border-border-strong px-2.5"
            />
          </div>
          <div class="grid grid-cols-2 gap-3">
            <div>
              <label for="suite-journey" class="block font-semibold text-ink-2">Journey ID (optional)</label>
              <input
                id="suite-journey"
                type="text"
                name="suite[journey_id]"
                value={@form["journey_id"]}
                placeholder="JRNY-001"
                class="mt-1 h-8 w-full rounded-control border border-border-strong px-2.5 font-mono"
              />
            </div>
            <div>
              <label for="suite-surfaces" class="block font-semibold text-ink-2">Other surface IDs (comma-separated)</label>
              <input
                id="suite-surfaces"
                type="text"
                name="suite[surface_ids]"
                value={@form["surface_ids"]}
                placeholder="SCRN-001, SCRN-002"
                class="mt-1 h-8 w-full rounded-control border border-border-strong px-2.5 font-mono"
              />
            </div>
          </div>
          <div class="grid grid-cols-3 gap-2">
            <div>
              <label for="suite-scen-id" class="block font-semibold text-ink-2">Scenario ID</label>
              <input
                id="suite-scen-id"
                type="text"
                name="suite[scenario_id]"
                value={@form["scenario_id"]}
                required
                class="mt-1 h-8 w-full rounded-control border border-border-strong px-2 font-mono"
              />
            </div>
            <div>
              <label for="suite-scen-name" class="block font-semibold text-ink-2">Scenario Name</label>
              <input
                id="suite-scen-name"
                type="text"
                name="suite[scenario_name]"
                value={@form["scenario_name"]}
                required
                class="mt-1 h-8 w-full rounded-control border border-border-strong px-2"
              />
            </div>
            <div>
              <label for="suite-scen-route" class="block font-semibold text-ink-2">Route</label>
              <input
                id="suite-scen-route"
                type="text"
                name="suite[scenario_route]"
                value={@form["scenario_route"]}
                required
                class="mt-1 h-8 w-full rounded-control border border-border-strong px-2 font-mono"
              />
            </div>
          </div>
          <div>
            <label for="suite-scen-screen" class="block font-semibold text-ink-2">
              Scenario screen ID (optional)
            </label>
            <input
              id="suite-scen-screen"
              type="text"
              name="suite[scenario_screen_id]"
              value={@form["scenario_screen_id"]}
              placeholder="SCRN-003"
              aria-describedby="suite-scen-screen-help"
              class="mt-1 h-8 w-full rounded-control border border-border-strong px-2.5 font-mono"
            />
            <p id="suite-scen-screen-help" class="mt-1 text-muted">
              Links the capture to the screen’s design and adds it to suite coverage.
            </p>
          </div>
          <label class="flex items-center gap-2 pt-1">
            <input
              type="checkbox"
              name="suite[include_in_verification]"
              value="true"
              checked={@form["include_in_verification"] == "true"}
            />
            <span class="font-medium text-ink-2">Run as Q2 merge gate in VerificationServer when covered surfaces change</span>
          </label>
          <div class="flex justify-end gap-2 pt-2">
            <button
              type="button"
              phx-click="close_modal"
              class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 font-semibold text-ink"
            >Cancel</button>
            <button
              id="submit-new-suite-btn"
              type="submit"
              class="inline-flex h-8 items-center rounded-control bg-cta px-3.5 font-semibold text-white"
            >Create suite</button>
          </div>
        </form>
      </div>
    </div>
    """
  end

  attr :site, :map, required: true
  attr :auth_json, :string, default: ""
  attr :error, :string, default: nil

  def auth_session_modal(assigns) do
    ~H"""
    <div
      id="qa-auth-modal"
      role="dialog"
      aria-modal="true"
      class="fixed inset-0 z-40 flex items-center justify-center bg-ink/40 p-4"
    >
      <div class="w-full max-w-lg rounded-panel border border-border bg-white p-5 shadow-lg">
        <h2 class="font-display text-[17px] font-semibold text-ink">
          Encrypted Auth Session · {@site.name}
        </h2>
        <p class="mt-1 text-[12.5px] text-muted">
          Paste Playwright <span class="font-mono">storageState.json</span>
          captured from a local browser sign-in. Encrypted with AES-256-GCM in LocalVault (never stored in SQLite).
        </p>
        <div
          :if={@error}
          id="qa-auth-modal-error"
          class="mt-3 rounded-control border border-error-border bg-error-bg px-3 py-2 text-[12.5px] text-error-fg"
        >
          {@error}
        </div>
        <form id="qa-auth-session-form" phx-submit="save_auth_profile" class="mt-4 space-y-3">
          <label for="qa-auth-json-input" class="sr-only">Playwright storageState JSON</label>
          <textarea
            id="qa-auth-json-input"
            name="storage_state"
            rows="6"
            placeholder={~s({"cookies": [], "origins": []})}
            class="w-full rounded-control border border-border-strong p-2.5 font-mono text-[12px] text-ink"
          >{@auth_json}</textarea>
          <div class="flex justify-end gap-2">
            <button
              type="button"
              phx-click="close_modal"
              class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink"
            >Cancel</button>
            <button
              id="submit-auth-session-btn"
              type="submit"
              class="inline-flex h-8 items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white"
            >Encrypt &amp; Save</button>
          </div>
        </form>
      </div>
    </div>
    """
  end

  # --- Badges -------------------------------------------------------------

  attr :pillar, :string, required: true
  attr :summary, :map, required: true

  defp pillar_kpi(assigns) do
    counts = Map.get(assigns.summary, assigns.pillar, %{})
    fail = Map.get(counts, "fail", 0) + Map.get(counts, "error", 0)
    pass = Map.get(counts, "pass", 0)
    unassessed = Map.get(counts, "unassessed", 0)

    assigns = assign(assigns, fail: fail, pass: pass, unassessed: unassessed)

    ~H"""
    <div class="inline-flex items-center gap-1.5 rounded-pill border border-border bg-canvas px-2.5 py-1 text-[11.5px]">
      <span class="font-semibold capitalize text-ink">{@pillar}</span>
      <span :if={@fail > 0} class="font-mono font-semibold text-error-fg">{@fail} fail</span>
      <span
        :if={@fail == 0 and @pass > 0 and @unassessed == 0}
        class="font-mono font-semibold text-pine-fg"
      >{@pass} pass</span>
      <span :if={@fail == 0 and (@unassessed > 0 or @pass == 0)} class="font-mono text-muted">
        {if @unassessed > 0, do: "#{@unassessed} unassessed", else: "—"}
      </span>
    </div>
    """
  end

  attr :status, :string, default: nil

  defp run_status_badge(assigns) do
    ~H"""
    <span class={[
      "rounded-badge px-1.5 py-0.5 text-[10.5px] font-semibold capitalize",
      @status == "passed" && "bg-pine-bg text-pine-fg",
      @status in ["failed", "error"] && "bg-error-bg text-error-fg",
      @status in ["queued", "running", "unassessed"] && "bg-caution-bg text-caution-fg",
      (is_nil(@status) or @status == "cancelled") && "bg-surface text-muted"
    ]}>
      {@status || "never run"}
    </span>
    """
  end

  attr :state, :string, required: true

  defp pillar_state_badge(assigns) do
    ~H"""
    <span class={[
      "rounded-badge px-1.5 py-0.5 text-[10.5px] font-semibold capitalize",
      @state == "pass" && "bg-pine-bg text-pine-fg",
      @state in ["fail", "error"] && "bg-error-bg text-error-fg",
      @state not in ["pass", "fail", "error"] && "bg-caution-bg text-caution-fg"
    ]}>
      {@state}
    </span>
    """
  end

  attr :status, :string, required: true

  defp auth_status_badge(assigns) do
    ~H"""
    <span class={[
      "rounded-badge px-2 py-0.5 text-[11px] font-semibold capitalize",
      @status == "valid" && "bg-pine-bg text-pine-fg",
      @status == "expired" && "bg-error-bg text-error-fg",
      @status == "unverified" && "bg-caution-bg text-caution-fg",
      @status == "none" && "bg-surface text-muted"
    ]}>
      auth: {@status}
    </span>
    """
  end
end
