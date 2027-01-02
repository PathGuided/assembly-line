defmodule FactoryHarnessUiWeb.QaLive.Components do
  @moduledoc """
  Functional HEEx components for the PAL Unified QA Workbench.

  Strict CSP: zero inline `style=` attributes anywhere in this module.
  Verified visual pins are rendered using SVG `<svg viewBox="0 0 width height">`
  matching measured PNG IHDR dimensions.
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUi.FrozenData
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
  attr :modal_open?, :boolean, default: false

  def suites_triage_view(assigns) do
    sites_by_id = Map.new(assigns.sites, &{&1.id, &1})

    selected_entry =
      Enum.find(assigns.suite_entries, &(&1.id == assigns.selected_suite_id))

    selected_site = selected_entry && Map.get(sites_by_id, selected_entry.suite.site_id)

    selected_frozen_ref =
      (selected_entry && selected_entry.suite.frozen_dataset_ref) ||
        (selected_site && selected_site.frozen_dataset_ref)

    failing_pillars =
      if assigns.selected_result do
        graded = Triage.grade_pillars(assigns.selected_result.pillars_json)

        [:functional, :visual, :console, :a11y]
        |> Enum.filter(&(graded.pillars[&1].state in [:fail, :error]))
        |> Enum.map(&{&1, graded.pillars[&1]})
      else
        []
      end

    assigns =
      assigns
      |> assign(:sites_by_id, sites_by_id)
      |> assign(:selected_entry, selected_entry)
      |> assign(:selected_frozen_ref, selected_frozen_ref)
      |> assign(:failing_pillars, failing_pillars)

    ~H"""
    <section id="qa-suites-triage" class="flex min-w-0 flex-col lg:min-h-0 lg:flex-1">
      <%!-- Inline Health Ribbon --%>
      <div
        id="qa-kpi-strip"
        class="flex shrink-0 flex-wrap items-center justify-between gap-x-4 gap-y-2 border-b border-hairline bg-white px-4 py-2.5 text-[12px] sm:px-6 md:py-2"
      >
        <div class="flex flex-wrap items-center gap-x-5 gap-y-1.5">
          <div class="flex items-baseline gap-2">
            <span class="font-mono text-[10.5px] font-semibold uppercase tracking-wide text-muted">
              Open P1s
            </span>
            <span
              id="qa-kpi-open-p1s"
              class={[
                "font-mono text-[14px] font-bold tabular-nums",
                @open_p1s > 0 && "text-error-fg",
                @open_p1s == 0 && "text-pine-fg"
              ]}
            >
              {@open_p1s}
            </span>
          </div>

          <div class="flex items-baseline gap-2 sm:border-l sm:border-hairline sm:pl-5">
            <span class="font-mono text-[10.5px] font-semibold uppercase tracking-wide text-muted">
              Suites Passing
            </span>
            <span id="qa-kpi-passing" class="font-mono text-[14px] font-bold tabular-nums text-ink">
              {@passing_suites} / {length(@suite_entries)}
            </span>
          </div>
        </div>

        <div class="flex flex-wrap items-center gap-1.5">
          <span class="mr-1 font-mono text-[10.5px] font-semibold uppercase tracking-wide text-muted">
            4-Pillar:
          </span>
          <.pillar_kpi
            :for={pillar <- ~w(functional visual console a11y)}
            pillar={pillar}
            summary={(@selected_run && @selected_run.pillars_summary_json) || %{}}
          />
        </div>
      </div>

      <%!-- Calm Blank Slate when no suites configured --%>
      <div
        :if={@suite_entries == []}
        id="qa-empty-state"
        class="min-h-0 flex-1 overflow-y-auto px-4 py-10 sm:px-6"
      >
        <div class="mx-auto max-w-[620px] space-y-5">
          <div class="space-y-1.5">
            <p class="font-mono text-[11px] font-semibold uppercase tracking-wide text-pine-fg">
              Automated Browser QA
            </p>
            <h2 class="font-display text-[21px] font-semibold tracking-[-0.02em] text-ink">
              No QA suites configured yet
            </h2>
            <p class="text-[13.5px] leading-[1.6] text-ink-2">
              Register a local or staging site first, then add an executable QA suite linked to your Product Graph journeys and screens.
            </p>
          </div>
          <div :if={@writable?} class="flex flex-wrap gap-2.5 border-t border-hairline pt-4">
            <button
              :if={@sites == []}
              type="button"
              phx-click="switch_tab"
              phx-value-tab="sites"
              class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control bg-cta px-4 text-[13px] font-semibold text-white hover:bg-cta-hover md:h-9 md:min-h-0"
            >
              Register first site →
            </button>
            <button
              :if={@sites != []}
              type="button"
              phx-click="open_suite_modal"
              class={[
                "inline-flex min-h-[40px] cursor-pointer items-center rounded-control px-4 text-[13px] font-semibold md:h-9 md:min-h-0",
                !@modal_open? && "bg-cta text-white hover:bg-cta-hover",
                @modal_open? && "border border-hairline-med bg-white text-ink hover:bg-surface"
              ]}
            >
              Create first QA suite
            </button>
          </div>
        </div>
      </div>

      <%!-- Single-Column Flow on Phones/Tablets | Full-Height Split Cockpit on Desktop (lg:) --%>
      <div
        :if={@suite_entries != []}
        class="flex min-w-0 flex-col lg:grid lg:min-h-0 lg:flex-1 lg:grid-cols-[380px_minmax(0,1fr)]"
      >
        <%!-- Left Triage Rail: Suites -> Failure Groups -> Scenarios --%>
        <div class="min-w-0 border-b border-hairline bg-white lg:min-h-0 lg:overflow-y-auto lg:border-b-0 lg:border-r">
          <div id="qa-suites-list">
            <div class="flex items-center justify-between border-b border-hairline bg-canvas px-4 py-2">
              <h2 class="font-mono text-[10.5px] font-semibold uppercase tracking-wide text-muted">
                Suites (severity order)
              </h2>
              <span class="font-mono text-[10.5px] text-muted">{length(@suite_entries)}</span>
            </div>

            <div class="divide-y divide-hairline border-b border-hairline">
              <div
                :for={entry <- @suite_entries}
                id={"qa-suite-row-#{entry.id}"}
                class={[
                  "border-l-[3px] px-3.5 py-3 transition-colors hover:bg-canvas/70 lg:py-2.5",
                  @selected_suite_id == entry.id && "border-l-pine bg-pine-bg/35",
                  @selected_suite_id != entry.id && "border-l-transparent"
                ]}
              >
                <div class="flex items-start justify-between gap-2">
                  <button
                    type="button"
                    phx-click="select_suite"
                    phx-value-id={entry.id}
                    class="min-h-[40px] min-w-0 flex-1 cursor-pointer text-left md:min-h-0"
                  >
                    <div class="flex flex-wrap items-center gap-1.5">
                      <span class="truncate text-[13.5px] font-semibold text-ink lg:text-[13px]">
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
                    <div class="mt-1 flex flex-wrap items-center gap-x-2 gap-y-0.5 font-mono text-[11px] text-muted lg:text-[10.5px]">
                      <span>{entry.slug}</span>
                      <span :if={entry.suite.journey_id}>{entry.suite.journey_id}</span>
                      <span>{length(entry.suite.scenarios_json || [])} scenario(s)</span>
                    </div>
                  </button>

                  <div :if={@writable?} class="flex shrink-0 items-center gap-1">
                    <button
                      :if={entry.latest_run && entry.latest_run.status in ["queued", "running"]}
                      id={"cancel-qa-run-#{entry.latest_run.id}"}
                      type="button"
                      phx-click="cancel_run"
                      phx-value-id={entry.latest_run.id}
                      class="inline-flex min-h-[36px] cursor-pointer items-center rounded-control border border-error-border bg-white px-2.5 text-[11.5px] font-semibold text-error-fg hover:bg-error-bg lg:h-6 lg:min-h-0 lg:px-2 lg:text-[11px]"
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
                      class="inline-flex min-h-[36px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-2.5 text-[11.5px] font-semibold text-ink hover:bg-surface lg:h-6 lg:min-h-0 lg:px-2 lg:text-[11px]"
                    >
                      Run suite
                    </button>
                  </div>
                </div>
                <% row_site = Map.get(@sites_by_id, entry.suite.site_id) %>
                <% row_frozen_ref =
                  entry.suite.frozen_dataset_ref || (row_site && row_site.frozen_dataset_ref) %>
                <div
                  :if={row_frozen_ref}
                  class="mt-1.5 flex flex-wrap items-center gap-1.5 font-mono text-[10.5px]"
                >
                  <.link
                    id={"qa-suite-row-frozen-link-#{entry.id}"}
                    navigate={frozen_data_href(@workspace.id, row_frozen_ref)}
                    class="inline-flex max-w-full items-center rounded-badge border border-hairline-med bg-canvas px-1.5 py-0.5 font-semibold text-ink-2 transition-colors hover:border-pine hover:text-pine-fg"
                  >
                    <span class="truncate">Fixture: {row_frozen_ref} →</span>
                  </.link>
                </div>
              </div>
            </div>
          </div>

          <%!-- Failure Groups Square-Rail Alert Band --%>
          <div
            :if={@failure_groups != []}
            id="qa-failure-groups"
            class="border-b border-hairline border-l-[3px] border-l-error bg-error-bg/55 px-3.5 py-2.5"
          >
            <h3 class="font-mono text-[10.5px] font-semibold uppercase tracking-wide text-error-fg">
              Failure Groups ({length(@failure_groups)})
            </h3>
            <ul class="mt-2 divide-y divide-error-border/50">
              <li
                :for={group <- @failure_groups}
                class="flex flex-wrap items-center justify-between gap-2 py-2 text-[12px] first:pt-0 last:pb-0"
              >
                <div class="min-w-0 flex-1">
                  <p class="truncate font-semibold text-ink">{group.summary}</p>
                  <p class="truncate font-mono text-[10.5px] text-ink-2">
                    {group.count} scenario(s) · {group.key}
                  </p>
                </div>
                <button
                  :if={@writable?}
                  type="button"
                  phx-click="spawn_group_fix"
                  phx-value-key={group.key}
                  class="inline-flex min-h-[36px] shrink-0 cursor-pointer items-center rounded-control border border-hairline-med bg-white px-2.5 py-1 text-[11.5px] font-semibold text-ink hover:bg-canvas lg:min-h-0 lg:px-2 lg:text-[11px]"
                >
                  Fix group →
                </button>
              </li>
            </ul>
          </div>

          <%!-- Scenarios List in Selected Run --%>
          <div :if={@selected_run} id="qa-scenarios-list">
            <div class="flex items-center justify-between border-b border-hairline bg-canvas px-4 py-2">
              <h3 class="font-mono text-[10.5px] font-semibold uppercase tracking-wide text-muted">
                Run #{@selected_run.id} Scenarios ({length(@selected_run.scenario_results || [])})
              </h3>
              <.run_status_badge status={@selected_run.status} />
            </div>

            <div
              :if={@selected_run.error_message}
              class="border-b border-hairline border-l-[3px] border-l-error bg-error-bg px-4 py-2 text-[12px] text-error-fg"
            >
              {@selected_run.error_message}
            </div>

            <p
              :if={(@selected_run.scenario_results || []) == []}
              class="p-4 text-[12.5px] text-muted"
            >
              No scenario results recorded for this run yet.
            </p>

            <div class="divide-y divide-hairline">
              <button
                :for={res <- @selected_run.scenario_results || []}
                id={"qa-scenario-row-#{res.scenario_id}"}
                type="button"
                phx-click="select_scenario"
                phx-value-id={res.scenario_id}
                class={[
                  "flex min-h-[48px] w-full cursor-pointer items-center justify-between gap-2 border-l-[3px] px-3.5 py-2.5 text-left transition-colors hover:bg-canvas lg:min-h-0",
                  res.status in ["fail", "error"] && "border-l-error",
                  res.status not in ["fail", "error"] && "border-l-pine",
                  @selected_scenario_id == res.scenario_id && "bg-canvas"
                ]}
              >
                <div class="min-w-0">
                  <div class="flex flex-wrap items-center gap-1.5">
                    <span class="truncate text-[13px] font-semibold text-ink">{res.title}</span>
                    <span
                      :if={res.screen_id}
                      class="rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[10px] text-ink-2"
                    >
                      {res.screen_id}
                    </span>
                  </div>
                  <p class="mt-0.5 truncate font-mono text-[10.5px] text-muted">{res.route || "/"}</p>
                </div>
                <.pillar_state_badge state={res.status} />
              </button>
            </div>
          </div>
        </div>

        <%!-- Right Evidence Theater --%>
        <div class="min-w-0 bg-white lg:min-h-0 lg:overflow-y-auto">
          <div
            :if={is_nil(@selected_result)}
            id="qa-inspector-empty"
            class="mx-auto max-w-[460px] space-y-3 px-6 py-16 text-center"
          >
            <p class="font-display text-[16px] font-semibold text-ink">Select or run a QA suite</p>
            <p class="text-[13px] text-muted">
              Scenario screenshots, 4-pillar grades, verified pins, and console errors appear here.
            </p>
            <div
              :if={@selected_frozen_ref || (@selected_entry && @selected_entry.suite.journey_id)}
              class="flex flex-wrap items-center justify-center gap-2 pt-1 font-mono text-[11.5px]"
            >
              <.link
                :if={@selected_entry && @selected_entry.suite.journey_id}
                navigate={
                  ~p"/workspaces/#{@workspace.id}/journeys/#{@selected_entry.suite.journey_id}"
                }
                class="inline-flex min-h-[36px] items-center rounded-badge border border-pine-border bg-pine-bg px-2.5 py-1 text-[11px] font-semibold text-pine-fg transition-colors hover:bg-pine hover:text-white md:min-h-0"
              >
                {@selected_entry.suite.journey_id} →
              </.link>
              <.link
                :if={@selected_frozen_ref}
                id="qa-suite-frozen-link"
                navigate={frozen_data_href(@workspace.id, @selected_frozen_ref)}
                class="inline-flex min-h-[36px] max-w-full items-center rounded-badge border border-hairline-med bg-canvas px-2.5 py-1 text-[11px] font-semibold text-ink-2 transition-colors hover:border-pine hover:text-pine-fg md:min-h-0"
              >
                <span class="truncate">Fixture: {@selected_frozen_ref} →</span>
              </.link>
            </div>
          </div>

          <div
            :if={@selected_result}
            id="qa-evidence-inspector"
            class="flex min-w-0 flex-col"
          >
            <div class="flex flex-wrap items-start justify-between gap-3 border-b border-hairline px-4 py-4 sm:px-6">
              <div class="min-w-0">
                <div class="flex flex-wrap items-center gap-2">
                  <h2 class="font-display text-[17px] font-semibold text-ink">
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
                <div class="mt-1.5 flex flex-wrap items-center gap-1.5 font-mono text-[11.5px] text-muted">
                  <span class="break-all">{@selected_result.route || "/"}</span>
                  <span :if={@selected_result.duration_ms}>· {@selected_result.duration_ms} ms</span>
                  <.link
                    :if={@selected_entry && @selected_entry.suite.journey_id}
                    navigate={
                      ~p"/workspaces/#{@workspace.id}/journeys/#{@selected_entry.suite.journey_id}"
                    }
                    class="inline-flex items-center rounded-badge border border-pine-border bg-pine-bg px-1.5 py-0.5 text-[11px] font-semibold text-pine-fg transition-colors hover:bg-pine hover:text-white"
                  >
                    {@selected_entry.suite.journey_id} →
                  </.link>
                  <.link
                    :if={@selected_frozen_ref}
                    id="qa-suite-frozen-link"
                    navigate={frozen_data_href(@workspace.id, @selected_frozen_ref)}
                    class="inline-flex max-w-full items-center rounded-badge border border-hairline-med bg-canvas px-1.5 py-0.5 text-[11px] font-semibold text-ink-2 transition-colors hover:border-pine hover:text-pine-fg"
                  >
                    <span class="truncate">Fixture: {@selected_frozen_ref} →</span>
                  </.link>
                </div>
              </div>

              <div class="flex flex-wrap items-center gap-2">
                <button
                  :if={@verified_pins != []}
                  id="qa-toggle-pins-btn"
                  type="button"
                  phx-click="toggle_pins"
                  class={[
                    "inline-flex min-h-[40px] cursor-pointer items-center rounded-control border px-2.5 text-[12px] font-semibold transition-colors md:h-8 md:min-h-0",
                    @show_pins? && "border-pine-border bg-pine-bg text-pine-fg",
                    !@show_pins? && "border-hairline-med bg-white text-ink hover:bg-canvas"
                  ]}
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
                  class={[
                    "inline-flex min-h-[40px] cursor-pointer items-center rounded-control border px-2.5 text-[12px] font-semibold transition-colors md:h-8 md:min-h-0",
                    @compare_baseline? && "border-pine-border bg-pine-bg text-pine-fg",
                    !@compare_baseline? && "border-hairline-med bg-white text-ink hover:bg-canvas"
                  ]}
                >
                  {if @compare_baseline?, do: "Single capture", else: "Compare baseline"}
                </button>
                <button
                  :if={@writable? and @selected_result.status in ["fail", "error"]}
                  id="qa-spawn-fix-btn"
                  type="button"
                  phx-click="spawn_fix"
                  class={[
                    "inline-flex min-h-[40px] cursor-pointer items-center rounded-control px-3 text-[12.5px] font-semibold transition-colors md:h-8 md:min-h-0",
                    !@modal_open? && "bg-cta text-white hover:bg-cta-hover",
                    @modal_open? && "border border-hairline-med bg-white text-ink hover:bg-surface"
                  ]}
                >
                  {if @cross_repo_fix?,
                    do: "Fix failure → Create Epic",
                    else: "Fix failure → Create Spec"}
                </button>
              </div>
            </div>

            <div class="space-y-5 px-4 py-4 sm:px-6 sm:py-5">
              <%!-- Immediate Failure Triage Summary (failing assertion + error right above capture) --%>
              <div
                :if={
                  @selected_result.status in ["fail", "error"] and
                    (@failing_pillars != [] or (@selected_result.console_errors_json || []) != [])
                }
                id="qa-failure-triage-summary"
                class="space-y-1.5 border-l-[3px] border-l-error bg-error-bg/50 px-3.5 py-3 text-[12.5px]"
              >
                <div class="font-mono text-[10.5px] font-semibold uppercase tracking-wide text-error-fg">
                  Failure Summary
                </div>
                <ul :if={@failing_pillars != []} class="space-y-1 text-ink">
                  <li :for={{pillar, detail} <- @failing_pillars} class="break-words">
                    <span class="font-semibold capitalize text-error-fg">{pillar}:</span>
                    <span class="ml-1 text-ink-2">{detail.reason || "Check failed"}</span>
                  </li>
                </ul>
                <p
                  :if={(@selected_result.console_errors_json || []) != []}
                  class="break-all font-mono text-[11.5px] text-error-fg"
                >
                  {hd(@selected_result.console_errors_json)["message"] ||
                    hd(@selected_result.console_errors_json)["url"]}
                </p>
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
                <figure class="overflow-hidden rounded-control border border-hairline bg-canvas">
                  <figcaption class="flex items-center justify-between border-b border-hairline bg-surface px-3 py-1.5 text-[11.5px] font-semibold text-muted">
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
                  class="overflow-hidden rounded-control border border-hairline bg-canvas"
                >
                  <figcaption class="border-b border-hairline bg-surface px-3 py-1.5 text-[11.5px] font-semibold text-muted">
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
              <div class="flex flex-wrap gap-1 border-b border-hairline" role="tablist">
                <button
                  id="qa-inspector-tab-pillars"
                  type="button"
                  role="tab"
                  aria-selected={to_string(@inspector_tab == :pillars)}
                  phx-click="select_inspector_tab"
                  phx-value-tab="pillars"
                  class={[
                    "min-h-[40px] cursor-pointer border-b-2 px-3 py-2 text-[12.5px] font-semibold transition-colors md:min-h-0",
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
                    "min-h-[40px] cursor-pointer border-b-2 px-3 py-2 text-[12.5px] font-semibold transition-colors md:min-h-0",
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
                    "min-h-[40px] cursor-pointer border-b-2 px-3 py-2 text-[12.5px] font-semibold transition-colors md:min-h-0",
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
                  class={[
                    "border-l-[3px] px-3.5 py-2.5",
                    graded.pillars[pillar].state in [:fail, :error] && "border-l-error bg-error-bg/50",
                    graded.pillars[pillar].state == :pass && "border-l-pine bg-canvas",
                    graded.pillars[pillar].state not in [:pass, :fail, :error] &&
                      "border-l-caution-border bg-canvas"
                  ]}
                >
                  <div class="flex items-center justify-between gap-2">
                    <span class="text-[12.5px] font-semibold capitalize text-ink">{pillar}</span>
                    <.pillar_state_badge state={Atom.to_string(graded.pillars[pillar].state)} />
                  </div>
                  <p class="mt-1 text-[12px] text-ink-2">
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
                  class="border-l-[3px] border-l-error bg-error-bg/55 px-3 py-2 font-mono text-[12px] text-error-fg"
                >
                  <span class="font-semibold uppercase">[{err["kind"] || "error"}]</span>
                  <span :if={err["status"]} class="ml-1">HTTP {err["status"]}</span>
                  <span class="ml-1 break-all">{err["message"] || err["url"]}</span>
                </div>
              </div>

              <%!-- Product Context Tab --%>
              <div
                :if={@inspector_tab == :context}
                id="qa-panel-context"
                class="space-y-3 text-[13px]"
              >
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
                    <p class="font-mono text-[10.5px] font-semibold uppercase tracking-wide text-muted">
                      Affected Journeys
                    </p>
                    <div class="mt-1.5 flex flex-wrap gap-1.5">
                      <.link
                        :for={jid <- @product_context.blast_radius.affected_journeys}
                        navigate={~p"/workspaces/#{@workspace.id}/journeys/#{jid}"}
                        class="rounded-pill border border-pine-border bg-pine-bg px-2.5 py-0.5 font-mono text-[11px] font-semibold text-pine-fg hover:bg-pine hover:text-white"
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
                  <div class="flex flex-wrap items-center gap-2 border-t border-hairline pt-3 text-[12px]">
                    <.link
                      navigate={~p"/workspaces/#{@workspace.id}/design-systems"}
                      class="inline-flex min-h-[36px] items-center rounded-control border border-hairline-med bg-white px-2.5 font-semibold text-ink-2 hover:bg-canvas hover:text-ink md:h-7 md:min-h-0"
                    >
                      Design Systems →
                    </.link>
                    <.link
                      :if={@selected_frozen_ref}
                      navigate={frozen_data_href(@workspace.id, @selected_frozen_ref)}
                      class="inline-flex min-h-[36px] items-center rounded-control border border-pine-border bg-pine-bg px-2.5 font-mono text-[11px] font-semibold text-pine-fg hover:bg-pine hover:text-white md:h-7 md:min-h-0"
                    >
                      Frozen Data: {@selected_frozen_ref} →
                    </.link>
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
      </div>
    </section>
    """
  end

  # --- Sites & Sign-In View -----------------------------------------------

  attr :workspace, :map, required: true
  attr :writable?, :boolean, default: true
  attr :sites, :list, required: true
  attr :modal_open?, :boolean, default: false

  def sites_view(assigns) do
    ~H"""
    <section id="qa-sites-view" class="space-y-4">
      <div
        :if={@sites == []}
        id="qa-sites-empty"
        class="mx-auto max-w-[620px] space-y-5 py-10"
      >
        <div class="space-y-1.5">
          <p class="font-mono text-[11px] font-semibold uppercase tracking-wide text-pine-fg">
            Target Environments
          </p>
          <h2 class="font-display text-[21px] font-semibold tracking-[-0.02em] text-ink">
            No target sites registered
          </h2>
          <p class="text-[13.5px] leading-[1.6] text-ink-2">
            Add a local loopback server (<span class="font-mono text-ink-2">http://localhost:4000</span>)
            or an <span class="font-mono text-ink-2">https://</span>
            staging environment to run browser QA suites.
          </p>
        </div>
        <div :if={@writable?} class="border-t border-hairline pt-4">
          <button
            type="button"
            phx-click="open_site_modal"
            class={[
              "inline-flex min-h-[40px] cursor-pointer items-center rounded-control px-4 text-[13px] font-semibold md:h-9 md:min-h-0",
              !@modal_open? && "bg-cta text-white hover:bg-cta-hover",
              @modal_open? && "border border-hairline-med bg-white text-ink hover:bg-surface"
            ]}
          >
            Register first site
          </button>
        </div>
      </div>

      <div
        :if={@sites != []}
        id="qa-sites-list"
        class="divide-y divide-hairline border-y border-hairline"
      >
        <article
          :for={site <- @sites}
          id={"qa-site-card-#{site.id}"}
          class={[
            "flex flex-wrap items-center justify-between gap-4 border-l-[3px] py-4 pl-3.5 pr-2 transition-colors hover:bg-canvas/70 sm:pl-4",
            site.auth_profile_status == "valid" && "border-l-pine",
            site.auth_profile_status in ["expired", "invalid"] && "border-l-caution-fg",
            site.auth_profile_status not in ["valid", "expired", "invalid"] && "border-l-hairline-med"
          ]}
        >
          <div class="min-w-0 flex-1">
            <div class="flex flex-wrap items-center gap-2">
              <h2 class="font-display text-[15.5px] font-semibold text-ink">{site.name}</h2>
              <.auth_status_badge status={site.auth_profile_status} />
            </div>
            <p class="mt-0.5 break-all font-mono text-[12px] text-muted">
              {site.base_url}{site.health_path}
            </p>
            <div class="mt-2 flex flex-wrap items-center gap-1.5 font-mono text-[11px] text-ink-2">
              <span class="rounded-badge bg-surface px-1.5 py-0.5">{site.slug}</span>
              <span :if={site.repository} class="rounded-badge bg-surface px-1.5 py-0.5">
                repo: {site.repository}
              </span>
              <%= if site.frozen_dataset_ref do %>
                <.link
                  navigate={frozen_data_href(@workspace.id, site.frozen_dataset_ref)}
                  class="rounded-badge border border-pine-border bg-pine-bg px-1.5 py-0.5 font-semibold text-pine-fg hover:bg-pine hover:text-white"
                >
                  {site.frozen_dataset_ref} →
                </.link>
              <% else %>
                <.link
                  navigate={~p"/workspaces/#{@workspace.id}/frozen-data"}
                  class="rounded-badge border border-hairline-med bg-white px-1.5 py-0.5 text-muted hover:border-pine hover:text-pine-fg"
                >
                  Frozen Data →
                </.link>
              <% end %>
            </div>
          </div>

          <div :if={@writable?} class="flex shrink-0 flex-wrap items-center gap-2">
            <button
              id={"open-auth-modal-#{site.id}"}
              type="button"
              phx-click="open_auth_modal"
              phx-value-site_id={site.id}
              class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface md:h-7 md:min-h-0"
            >
              Save auth session
            </button>
            <button
              id={"check-sign-in-#{site.id}"}
              type="button"
              phx-click="check_sign_in"
              phx-value-site_id={site.id}
              class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface md:h-7 md:min-h-0"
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
              class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-2.5 text-[12px] font-semibold text-muted hover:text-error-fg md:h-7 md:min-h-0"
            >
              Clear auth
            </button>
            <button
              id={"delete-site-#{site.id}"}
              type="button"
              phx-click="delete_site"
              phx-value-id={site.id}
              data-confirm={"Permanently delete #{site.name} (#{site.slug}), its saved sign-in session and all its QA suites, runs and scenario results?"}
              class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-error-border bg-white px-2.5 text-[12px] font-semibold text-error-fg hover:bg-error-bg md:h-7 md:min-h-0"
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
      <div class="max-h-full w-full max-w-lg overflow-y-auto rounded-panel border border-hairline-med bg-white p-5 shadow-lg">
        <h2 class="font-display text-[17px] font-semibold text-ink">Register QA Site</h2>
        <div
          :if={@error}
          id="qa-site-modal-error"
          class="mt-3 border-l-[3px] border-l-error bg-error-bg px-3 py-2 text-[12.5px] text-error-fg"
        >
          {@error}
        </div>
        <form id="qa-new-site-form" phx-submit="create_site" class="mt-4 space-y-3 text-[12.5px]">
          <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div>
              <label for="site-slug" class="block font-semibold text-ink-2">Slug</label>
              <input
                id="site-slug"
                type="text"
                name="site[slug]"
                value={@form["slug"]}
                required
                placeholder="local-app"
                class="mt-1 min-h-[40px] w-full rounded-control border border-input-border px-2.5 font-mono md:h-8 md:min-h-0"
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
                class="mt-1 min-h-[40px] w-full rounded-control border border-input-border px-2.5 md:h-8 md:min-h-0"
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
              class="mt-1 min-h-[40px] w-full rounded-control border border-input-border px-2.5 font-mono md:h-8 md:min-h-0"
            />
          </div>
          <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div>
              <label for="site-health-path" class="block font-semibold text-ink-2">Health Path</label>
              <input
                id="site-health-path"
                type="text"
                name="site[health_path]"
                value={@form["health_path"]}
                placeholder="/"
                class="mt-1 min-h-[40px] w-full rounded-control border border-input-border px-2.5 font-mono md:h-8 md:min-h-0"
              />
            </div>
            <div>
              <label for="site-repo" class="block font-semibold text-ink-2">Repository (optional)</label>
              <select
                id="site-repo"
                name="site[repository]"
                class="mt-1 min-h-[40px] w-full rounded-control border border-input-border bg-white px-2 md:h-8 md:min-h-0"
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
              class="mt-1 min-h-[40px] w-full rounded-control border border-input-border px-2.5 font-mono md:h-8 md:min-h-0"
            />
          </div>
          <div class="flex justify-end gap-2 pt-2">
            <button
              type="button"
              phx-click="close_modal"
              class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3 font-semibold text-ink md:h-8 md:min-h-0"
            >Cancel</button>
            <button
              id="submit-new-site-btn"
              type="submit"
              class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control bg-cta px-3.5 font-semibold text-white hover:bg-cta-hover md:h-8 md:min-h-0"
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
      <div class="max-h-full w-full max-w-lg overflow-y-auto rounded-panel border border-hairline-med bg-white p-5 shadow-lg">
        <h2 class="font-display text-[17px] font-semibold text-ink">New QA Suite</h2>
        <div
          :if={@error}
          id="qa-suite-modal-error"
          class="mt-3 border-l-[3px] border-l-error bg-error-bg px-3 py-2 text-[12.5px] text-error-fg"
        >
          {@error}
        </div>
        <form id="qa-new-suite-form" phx-submit="create_suite" class="mt-4 space-y-3 text-[12.5px]">
          <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div>
              <label for="suite-site" class="block font-semibold text-ink-2">Target Site</label>
              <select
                id="suite-site"
                name="suite[site_id]"
                required
                class="mt-1 min-h-[40px] w-full rounded-control border border-input-border bg-white px-2 md:h-8 md:min-h-0"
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
                class="mt-1 min-h-[40px] w-full rounded-control border border-input-border px-2.5 font-mono md:h-8 md:min-h-0"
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
              class="mt-1 min-h-[40px] w-full rounded-control border border-input-border px-2.5 md:h-8 md:min-h-0"
            />
          </div>
          <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div>
              <label for="suite-journey" class="block font-semibold text-ink-2">Journey ID (optional)</label>
              <input
                id="suite-journey"
                type="text"
                name="suite[journey_id]"
                value={@form["journey_id"]}
                placeholder="JRNY-001"
                class="mt-1 min-h-[40px] w-full rounded-control border border-input-border px-2.5 font-mono md:h-8 md:min-h-0"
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
                class="mt-1 min-h-[40px] w-full rounded-control border border-input-border px-2.5 font-mono md:h-8 md:min-h-0"
              />
            </div>
          </div>
          <div class="grid grid-cols-1 gap-2 sm:grid-cols-3">
            <div>
              <label for="suite-scen-id" class="block font-semibold text-ink-2">Scenario ID</label>
              <input
                id="suite-scen-id"
                type="text"
                name="suite[scenario_id]"
                value={@form["scenario_id"]}
                required
                class="mt-1 min-h-[40px] w-full rounded-control border border-input-border px-2 font-mono md:h-8 md:min-h-0"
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
                class="mt-1 min-h-[40px] w-full rounded-control border border-input-border px-2 md:h-8 md:min-h-0"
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
                class="mt-1 min-h-[40px] w-full rounded-control border border-input-border px-2 font-mono md:h-8 md:min-h-0"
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
              class="mt-1 min-h-[40px] w-full rounded-control border border-input-border px-2.5 font-mono md:h-8 md:min-h-0"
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
              class="h-4 w-4 accent-pine"
            />
            <span class="font-medium text-ink-2">Run as Q2 merge gate in VerificationServer when covered surfaces change</span>
          </label>
          <div class="flex justify-end gap-2 pt-2">
            <button
              type="button"
              phx-click="close_modal"
              class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3 font-semibold text-ink md:h-8 md:min-h-0"
            >Cancel</button>
            <button
              id="submit-new-suite-btn"
              type="submit"
              class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control bg-cta px-3.5 font-semibold text-white hover:bg-cta-hover md:h-8 md:min-h-0"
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
      <div class="max-h-full w-full max-w-lg overflow-y-auto rounded-panel border border-hairline-med bg-white p-5 shadow-lg">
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
          class="mt-3 border-l-[3px] border-l-error bg-error-bg px-3 py-2 text-[12.5px] text-error-fg"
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
            class="w-full rounded-control border border-input-border p-2.5 font-mono text-[12px] text-ink"
          >{@auth_json}</textarea>
          <div class="flex justify-end gap-2">
            <button
              type="button"
              phx-click="close_modal"
              class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3 text-[12.5px] font-semibold text-ink md:h-8 md:min-h-0"
            >Cancel</button>
            <button
              id="submit-auth-session-btn"
              type="submit"
              class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover md:h-8 md:min-h-0"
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
    <div class="inline-flex items-center gap-1.5 rounded-pill border border-hairline-med bg-canvas px-2.5 py-1 text-[11.5px]">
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

  defp frozen_data_href(workspace_id, ref) when is_binary(ref) do
    case FrozenData.parse_ref(ref) do
      {:ok, %{dataset_id: dataset_id, revision: revision}} ->
        "/workspaces/#{workspace_id}/frozen-data/#{dataset_id}?revision=#{revision}"

      _ ->
        "/workspaces/#{workspace_id}/frozen-data"
    end
  end

  defp frozen_data_href(workspace_id, _), do: "/workspaces/#{workspace_id}/frozen-data"
end
