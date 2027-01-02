defmodule FactoryHarnessUiWeb.JourneysLive.DetailComponents do
  @moduledoc """
  Explorable Journey Detail UI: interactive Step + Seam ribbon, Branches & Exits
  rail, 4-lens Step Inspector (Visuals & Baseline, Connections & Seams, Promises
  & Verification, Polish & Actions), dedicated Source → Seam → Target inspector,
  and repo-grouped / subset Batch Refinement modal.

  Strict CSP: zero inline `style=` attributes anywhere in this module.
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUi.FrozenData
  alias FactoryHarnessUi.Journeys.State

  attr :workspace, :map, required: true
  attr :writable?, :boolean, default: true
  attr :detail, :map, required: true
  attr :selection, :map, required: true
  attr :detail_connection, :map, default: nil
  attr :detail_lens, :atom, default: :visuals
  attr :detail_capture_mode, :atom, default: :side_by_side
  attr :detail_viewport, :string, default: "original"
  attr :surfaces_by_id, :map, default: %{}
  attr :capture_provenance, :map, default: %{}
  attr :connections, :list, default: []
  attr :graph, :map, required: true
  attr :step_surface, :map, default: nil
  attr :step_owner_doc, :map, default: nil
  attr :step_neighborhood, :map, default: nil
  attr :step_blast_radius, :map, default: nil
  attr :step_verifications, :list, default: []
  attr :step_qa_results, :list, default: []
  attr :journey_qa_suites, :list, default: []
  attr :step_live_capture?, :boolean, default: false
  attr :step_design_capture?, :boolean, default: false
  attr :flagged_targets, :map, required: true
  attr :refine_modal, :map, default: nil

  def journey_detail_view(assigns) do
    selected_step = assigns.selection && assigns.selection.step
    selected_pos = find_step_position(assigns.detail.steps, selected_step)

    step_exits =
      if is_integer(selected_pos) do
        Enum.filter(assigns.connections, fn c ->
          c.kind == "branch_or_exit" and c.step_position == selected_pos
        end)
      else
        []
      end

    frozen_fixture = parse_journey_frozen_fixture(assigns.detail)

    assigns =
      assigns
      |> assign(:selected_step, selected_step)
      |> assign(:selected_pos, selected_pos)
      |> assign(:step_exits, step_exits)
      |> assign(:frozen_fixture, frozen_fixture)

    ~H"""
    <section id="explorable-journey-detail" class="min-w-0 space-y-5">
      <%!-- Top Journey Summary & Action Bar --%>
      <div class="flex flex-wrap items-start justify-between gap-4 border-b border-hairline pb-4">
        <div class="min-w-0 flex-1">
          <div class="flex flex-wrap items-center gap-2">
            <span class="rounded-badge bg-surface px-2 py-0.5 font-mono text-[11.5px] font-semibold text-ink-2">
              {@detail.record.journey_id}
            </span>
            <span class={[
              "rounded-badge px-1.5 py-0.5 text-[11px] font-semibold capitalize",
              @detail.record.status == "live" && "bg-pine-bg text-pine-fg",
              @detail.record.status == "mixed" && "bg-caution-bg text-caution-fg",
              @detail.record.status not in ["live", "mixed"] && "bg-surface text-muted"
            ]}>
              {@detail.record.status}
            </span>
            <span
              :if={@detail.record.seam_count > 0}
              class="rounded-pill border border-pine-border bg-pine-bg px-2 py-0.5 text-[11px] font-semibold text-pine-fg"
            >
              {@detail.record.seam_count} cross-repo/external {if @detail.record.seam_count == 1,
                do: "seam",
                else: "seams"}
            </span>
            <span
              :if={@flagged_targets.count > 0}
              class="rounded-pill border border-caution-border bg-caution-bg px-2 py-0.5 text-[11px] font-semibold text-caution-fg"
            >
              {@flagged_targets.count} {if @flagged_targets.count == 1,
                do: "step needs",
                else: "steps need"} polish
            </span>
            <.link
              :if={@frozen_fixture}
              id="journey-frozen-fixture-link"
              navigate={
                "/workspaces/#{@workspace.id}/frozen-data/#{@frozen_fixture.dataset_id}?revision=#{@frozen_fixture.revision}"
              }
              class="inline-flex max-w-full items-center gap-1 rounded-pill border border-hairline-med bg-surface px-2 py-0.5 font-mono text-[11px] font-semibold text-ink-2 hover:border-pine hover:text-pine-fg"
            >
              <span>Fixture:</span>
              <span class="truncate">{@frozen_fixture.ref}</span>
            </.link>
          </div>

          <h2 class="mt-1.5 font-display text-[21px] font-semibold tracking-[-0.02em] text-ink sm:text-[22px]">
            {@detail.record.title}
          </h2>
          <p class="mt-1.5 flex flex-wrap gap-x-4 gap-y-1 text-[13px] text-muted">
            <span :if={@detail.record.actor}>
              Actor: <b class="font-semibold text-ink-2">{@detail.record.actor}</b>
            </span>
            <span :if={@detail.record.trigger}>
              Trigger: <span class="text-ink-2">{@detail.record.trigger}</span>
            </span>
            <span :if={@detail.record.outcome}>
              Outcome: <span class="text-ink-2">{@detail.record.outcome}</span>
            </span>
          </p>
        </div>

        <div class="flex w-full flex-wrap items-center gap-2 md:w-auto">
          <.link
            patch={"/workspaces/#{@workspace.id}/journeys?view=map&journey=#{@detail.record.journey_id}"}
            class="inline-flex min-h-[40px] items-center rounded-control border border-hairline-med bg-white px-3 text-[12.5px] font-semibold text-ink transition-colors hover:bg-surface md:h-8 md:min-h-0"
          >
            Connection Map
          </.link>

          <.link
            navigate={~p"/workspaces/#{@workspace.id}/design-systems"}
            class="inline-flex min-h-[40px] items-center rounded-control border border-hairline-med bg-white px-3 text-[12.5px] font-semibold text-ink-2 transition-colors hover:bg-surface hover:text-ink md:h-8 md:min-h-0"
          >
            Design Systems
          </.link>

          <button
            :if={@writable? and @flagged_targets.surface_ids != []}
            id="journey-refine-flagged-btn"
            type="button"
            phx-click="open_refine_batch"
            class="inline-flex min-h-[40px] cursor-pointer items-center gap-1 rounded-control border border-caution-border bg-caution-bg px-3 text-[12.5px] font-semibold text-caution-fg hover:border-waypoint md:h-8 md:min-h-0"
          >
            Refine flagged ({length(@flagged_targets.surface_ids)})
          </button>

          <form
            :if={@writable? and @journey_qa_suites != []}
            id="journey-run-qa"
            phx-submit="run_journey_qa"
            class="inline-flex flex-wrap items-center gap-2"
          >
            <input
              :if={length(@journey_qa_suites) == 1}
              type="hidden"
              name="suite_id"
              value={hd(@journey_qa_suites).id}
            />
            <select
              :if={length(@journey_qa_suites) > 1}
              name="suite_id"
              aria-label="QA suite"
              class="min-h-[40px] max-w-48 rounded-control border border-hairline-med bg-white px-2 text-[12.5px] text-ink md:h-8 md:min-h-0"
            >
              <option :for={suite <- @journey_qa_suites} value={suite.id}>{suite.title}</option>
            </select>
            <button
              id="journey-run-qa-btn"
              type="submit"
              class="inline-flex min-h-[40px] cursor-pointer items-center gap-1 rounded-control border border-pine-border bg-pine-bg px-3 text-[12.5px] font-semibold text-pine-fg transition-colors hover:bg-pine hover:text-white md:h-8 md:min-h-0"
            >
              Run QA
            </button>
          </form>

          <.link
            :if={@journey_qa_suites == []}
            navigate={~p"/workspaces/#{@workspace.id}/qa"}
            class="inline-flex min-h-[40px] items-center rounded-control border border-hairline-med bg-white px-3 text-[12.5px] font-semibold text-ink-2 transition-colors hover:bg-surface hover:text-ink md:h-8 md:min-h-0"
          >
            QA Workbench
          </.link>

          <button
            :if={@writable?}
            id="journey-create-epic-btn"
            type="button"
            phx-click="spawn_epic_for_journey"
            class={[
              "inline-flex min-h-[40px] cursor-pointer items-center gap-1 rounded-control px-3 text-[12.5px] font-semibold transition-colors md:h-8 md:min-h-0",
              is_nil(@refine_modal) && "bg-cta text-white hover:bg-cta-hover",
              not is_nil(@refine_modal) &&
                "border border-hairline-med bg-white text-ink hover:bg-surface"
            ]}
          >
            Create Epic →
          </button>
        </div>
      </div>

      <%!-- Positional feedback banner when URL selector was invalid/mismatched --%>
      <div
        :if={@selection && @selection.feedback != nil}
        id="journey-selection-feedback"
        role="status"
        class="border-l-[3px] border-l-caution-fg bg-caution-bg px-3.5 py-2 text-[12.5px] font-medium text-caution-fg"
      >
        {feedback_copy(@selection.feedback)}
      </div>

      <%!-- Interactive Filmstrip + Seam Ribbon (vertical stacked rail on phones, horizontal strip on desktop) --%>
      <div
        id="journey-step-seam-ribbon"
        class="border-y border-hairline bg-canvas/55 px-3.5 py-3.5 sm:px-4"
      >
        <div class="mb-2.5 flex flex-wrap items-center justify-between gap-2 text-[12px]">
          <span class="font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
            Ordered Flow ({length(@detail.steps)} steps) · Select any step or seam
          </span>
          <span :if={@detail_connection} class="font-semibold text-pine-fg">
            Inspecting seam after step {@detail_connection.step_position || 1}
          </span>
        </div>

        <div class="flex flex-col gap-2 md:flex-row md:items-stretch md:overflow-x-auto md:pb-1">
          <%= for {step, pos} <- Enum.with_index(@detail.steps, 1) do %>
            <% sid = step["screen_id"] || step["surface_id"] %>
            <% surf = Map.get(@surfaces_by_id, sid) %>
            <% active_step? = is_nil(@detail_connection) and @selected_pos == pos %>
            <% prov = Map.get(@capture_provenance, sid) %>

            <.link
              id={"detail-step-pill-#{pos}"}
              aria-current={if @selected_pos == pos, do: "step", else: nil}
              patch={"/workspaces/#{@workspace.id}/journeys/#{@detail.record.journey_id}?position=#{pos}&surface=#{sid}"}
              class={[
                "flex min-h-[44px] w-full shrink-0 flex-col rounded-control border p-2.5 transition-colors md:w-[168px]",
                active_step? && "border-pine bg-pine-bg/40 ring-1 ring-pine-border",
                not active_step? && "border-hairline-med bg-white hover:border-pine/50 md:bg-canvas"
              ]}
            >
              <div class="flex items-center justify-between gap-1 text-[10.5px]">
                <span class="font-mono font-semibold text-muted">Step {pos}</span>
                <span
                  :if={surf && surf.repository}
                  class="max-w-[120px] truncate rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[10px] text-ink-2 md:max-w-[96px] md:bg-white"
                >
                  {surf.repository}
                </span>
              </div>
              <p class="mt-1 truncate text-[13px] font-semibold text-ink md:text-[12.5px]">
                {(surf && surf.name) || sid}
              </p>
              <div class="mt-1.5 flex items-center justify-between gap-1 text-[10.5px]">
                <span class="truncate font-mono text-muted">{sid}</span>
                <span
                  :if={prov}
                  class={[
                    "rounded-badge px-1.5 py-0.5 font-semibold",
                    prov == :live && "bg-pine text-white",
                    prov == :design_fallback && "bg-caution-bg text-caution-fg"
                  ]}
                >
                  {if prov == :live, do: "Live", else: "Design"}
                </span>
              </div>
            </.link>

            <%= if pos < length(@detail.steps) do %>
              <% edge = find_transition_edge(@connections, pos) %>
              <% active_seam? =
                @detail_connection != nil and edge != nil and
                  @detail_connection.edge_key == edge.edge_key %>
              <% lost_n = if edge, do: length(edge.context_lost_json || []), else: 0 %>

              <div class="flex shrink-0 items-center pl-4 md:pl-0">
                <.link
                  id={"detail-seam-pill-#{pos}"}
                  patch={
                    if edge,
                      do:
                        "/workspaces/#{@workspace.id}/journeys/#{@detail.record.journey_id}?edge=#{URI.encode_www_form(edge.edge_key)}",
                      else:
                        "/workspaces/#{@workspace.id}/journeys/#{@detail.record.journey_id}?seam=#{pos}"
                  }
                  class={[
                    "inline-flex min-h-[40px] items-center gap-1.5 rounded-pill border px-3 py-1 text-[11px] font-semibold transition-colors md:min-h-0 md:px-2.5 md:text-[10.5px]",
                    active_seam? && "border-ink bg-ink text-white",
                    (not active_seam? and edge) && edge.kind == "cross_repo_seam" &&
                      "border-pine-border bg-pine-bg text-pine-fg hover:bg-pine hover:text-white",
                    (not active_seam? and edge) && edge.kind == "external_seam" &&
                      "border-caution-border bg-caution-bg text-caution-fg",
                    (not active_seam? and (is_nil(edge) or edge.kind == "in_app")) &&
                      "border-hairline-med bg-surface text-ink-2 hover:text-ink"
                  ]}
                >
                  <span>{seam_pill_label(edge)}</span>
                  <span
                    :if={lost_n > 0}
                    class="inline-flex h-4 min-w-[16px] items-center justify-center rounded-pill bg-error px-1 font-mono text-[9.5px] font-bold text-white"
                  >
                    !
                  </span>
                </.link>
              </div>
            <% end %>
          <% end %>
        </div>

        <%!-- Branches & Exits rail for the currently selected step --%>
        <div
          :if={@step_exits != []}
          id="journey-step-exits-rail"
          class="mt-3 flex flex-wrap items-center gap-2 border-t border-hairline pt-2.5 text-[11.5px]"
        >
          <span class="font-mono text-[10.5px] font-semibold uppercase text-muted">
            Branches &amp; Exits from step {@selected_pos}:
          </span>
          <.link
            :for={exit_edge <- @step_exits}
            patch={"/workspaces/#{@workspace.id}/journeys/#{@detail.record.journey_id}?edge=#{URI.encode_www_form(exit_edge.edge_key)}"}
            class="inline-flex min-h-[36px] items-center gap-1 rounded-pill border border-caution-border bg-caution-bg px-2.5 py-0.5 font-medium text-caution-fg hover:border-waypoint md:min-h-0 md:px-2"
          >
            <span>↳ {exit_edge.trigger_cta || "Branch"}</span>
            <span :if={exit_edge.to_surface_id} class="font-mono text-[10.5px]">
              → {exit_edge.to_surface_id}
            </span>
          </.link>
        </div>
      </div>

      <%!-- Main Inspector Area: Either Dedicated Seam Inspector OR 4-Lens Step Inspector --%>
      <%= if @detail_connection != nil do %>
        <.seam_inspector
          workspace={@workspace}
          writable?={@writable?}
          journey_id={@detail.record.journey_id}
          edge={@detail_connection}
          surfaces_by_id={@surfaces_by_id}
          capture_provenance={@capture_provenance}
        />
      <% else %>
        <.four_lens_step_inspector
          workspace={@workspace}
          writable?={@writable?}
          detail={@detail}
          step={@selected_step}
          position={@selected_pos}
          lens={@detail_lens}
          capture_mode={@detail_capture_mode}
          viewport={@detail_viewport}
          surface={@step_surface}
          owner_doc={@step_owner_doc}
          provenance={@step_surface && Map.get(@capture_provenance, @step_surface.screen_id)}
          neighborhood={@step_neighborhood}
          blast_radius={@step_blast_radius}
          verifications={@step_verifications}
          qa_results={@step_qa_results}
          live_capture?={@step_live_capture?}
          design_capture?={@step_design_capture?}
        />
      <% end %>

      <.refine_batch_modal
        :if={@refine_modal != nil}
        modal={@refine_modal}
      />
    </section>
    """
  end

  # --- Dedicated Source -> Seam -> Target Inspector -----------------------

  attr :workspace, :map, required: true
  attr :writable?, :boolean, default: true
  attr :journey_id, :string, required: true
  attr :edge, :map, required: true
  attr :surfaces_by_id, :map, default: %{}
  attr :capture_provenance, :map, default: %{}

  defp seam_inspector(assigns) do
    from_s = Map.get(assigns.surfaces_by_id, assigns.edge.from_surface_id)

    to_s =
      assigns.edge.to_surface_id && Map.get(assigns.surfaces_by_id, assigns.edge.to_surface_id)

    established = assigns.edge.context_established_json || []
    required = assigns.edge.context_required_json || []
    lost = assigns.edge.context_lost_json || []
    citations = assigns.edge.citations_json || []

    assigns =
      assigns
      |> assign(:from_s, from_s)
      |> assign(:to_s, to_s)
      |> assign(:established, established)
      |> assign(:required, required)
      |> assign(:lost, lost)
      |> assign(:citations, citations)

    ~H"""
    <div
      id="journey-seam-inspector"
      class="min-w-0 space-y-4 border-l-[3px] border-l-pine bg-canvas/45 py-4 pl-4 pr-3.5 sm:pl-5 sm:pr-4"
    >
      <div class="flex flex-wrap items-center justify-between gap-3 border-b border-hairline pb-3">
        <div class="min-w-0">
          <span class="rounded-badge bg-pine-bg px-2 py-0.5 font-mono text-[11px] font-semibold text-pine-fg">
            {@edge.kind}
          </span>
          <span
            :if={@edge.channel}
            class="ml-1.5 rounded-badge bg-caution-bg px-2 py-0.5 font-mono text-[11px] font-semibold text-caution-fg"
          >
            {@edge.channel}
          </span>
          <h3 class="mt-1.5 font-display text-[18px] font-semibold text-ink">
            Source → Seam → Target Contract
          </h3>
        </div>

        <div class="flex flex-wrap items-center gap-2">
          <.link
            patch={"/workspaces/#{@workspace.id}/journeys/#{@journey_id}?position=#{@edge.step_position || 1}&surface=#{@edge.from_surface_id}"}
            class="inline-flex min-h-[40px] items-center rounded-control border border-hairline-med bg-white px-3 text-[12px] font-semibold text-ink hover:bg-surface md:h-8 md:min-h-0"
          >
            Back to step {@edge.step_position || 1}
          </.link>
          <button
            :if={@writable?}
            id="fix-seam-btn"
            type="button"
            phx-click="spawn_spec_for_seam"
            phx-value-edge_key={@edge.edge_key}
            class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-pine-border bg-pine-bg px-3.5 text-[12px] font-semibold text-pine-fg transition-colors hover:bg-pine hover:text-white md:h-8 md:min-h-0"
          >
            Fix seam →
          </button>
        </div>
      </div>

      <div class="grid grid-cols-1 gap-3 md:grid-cols-3 md:gap-4">
        <div class="min-w-0 rounded-control border border-hairline bg-white p-3.5">
          <p class="font-mono text-[10.5px] font-semibold uppercase text-muted">Source Screen</p>
          <p class="mt-1 font-semibold text-ink">
            {(@from_s && @from_s.name) || @edge.from_surface_id}
          </p>
          <p class="break-all font-mono text-[11.5px] text-muted">
            {@edge.from_surface_id} · {(@from_s && @from_s.repository) || "unassigned"}
          </p>
          <p
            :if={@from_s && @from_s.route_pattern}
            class="mt-1 break-all font-mono text-[11px] text-ink-2"
          >
            {@from_s.route_pattern}
          </p>
        </div>

        <div class="min-w-0 rounded-control border border-pine-border bg-pine-bg/40 p-3.5">
          <p class="font-mono text-[10.5px] font-semibold uppercase text-pine-fg">
            Transition &amp; CTA
          </p>
          <p class="mt-1 break-words text-[13.5px] font-semibold text-ink">
            {if @edge.trigger_cta, do: "\"#{@edge.trigger_cta}\"", else: "Direct transition"}
          </p>
          <p :if={@edge.risk_severity} class="mt-1 text-[12px] font-semibold text-error-fg">
            Risk severity: {@edge.risk_severity}
          </p>
        </div>

        <div class="min-w-0 rounded-control border border-hairline bg-white p-3.5">
          <p class="font-mono text-[10.5px] font-semibold uppercase text-muted">Destination Screen</p>
          <p class="mt-1 font-semibold text-ink">
            {(@to_s && @to_s.name) || @edge.to_surface_id || "External / Exit"}
          </p>
          <p class="break-all font-mono text-[11.5px] text-muted">
            {@edge.to_surface_id || "exit"} · {(@to_s && @to_s.repository) || "external"}
          </p>
          <p
            :if={@to_s && @to_s.route_pattern}
            class="mt-1 break-all font-mono text-[11px] text-ink-2"
          >
            {@to_s.route_pattern}
          </p>
        </div>
      </div>

      <div class="grid grid-cols-1 gap-3 text-[12.5px] md:grid-cols-3">
        <div class="min-w-0 rounded-control border border-hairline bg-white p-3">
          <h4 class="font-mono text-[11px] font-semibold uppercase text-muted">
            Context Established
          </h4>
          <p :if={@established == []} class="mt-1.5 text-muted">None declared</p>
          <ul :if={@established != []} class="mt-1.5 space-y-1 font-mono text-[11.5px] text-pine-fg">
            <li :for={f <- @established} class="break-all">✓ {f}</li>
          </ul>
        </div>
        <div class="min-w-0 rounded-control border border-hairline bg-white p-3">
          <h4 class="font-mono text-[11px] font-semibold uppercase text-muted">Context Required</h4>
          <p :if={@required == []} class="mt-1.5 text-muted">None declared</p>
          <ul :if={@required != []} class="mt-1.5 space-y-1 font-mono text-[11.5px] text-ink-2">
            <li :for={f <- @required} class="break-all">{f}</li>
          </ul>
        </div>
        <div class={[
          "min-w-0 rounded-control border p-3",
          @lost != [] && "border-error-border bg-error-bg",
          @lost == [] && "border-hairline bg-white"
        ]}>
          <h4 class={[
            "font-mono text-[11px] font-semibold uppercase",
            @lost != [] && "text-error-fg",
            @lost == [] && "text-muted"
          ]}>
            Context Lost
          </h4>
          <p :if={@lost == []} class="mt-1.5 font-medium text-pine-fg">No continuity gaps</p>
          <ul
            :if={@lost != []}
            class="mt-1.5 space-y-1 font-mono text-[11.5px] font-semibold text-error-fg"
          >
            <li :for={f <- @lost} class="break-all">⚠ {f}</li>
          </ul>
        </div>
      </div>

      <div :if={@citations != []} class="border-t border-hairline pt-3">
        <h4 class="font-mono text-[11px] font-semibold uppercase text-muted">Code Citations</h4>
        <ul class="mt-1.5 space-y-1 font-mono text-[12px] text-pine-fg">
          <li :for={c <- @citations} class="break-all">{c}</li>
        </ul>
      </div>
    </div>
    """
  end

  # --- 4-Lens Step Inspector ----------------------------------------------

  attr :workspace, :map, required: true
  attr :writable?, :boolean, default: true
  attr :detail, :map, required: true
  attr :step, :map, default: nil
  attr :position, :integer, default: nil
  attr :lens, :atom, default: :visuals
  attr :capture_mode, :atom, default: :side_by_side
  attr :viewport, :string, default: "original"
  attr :surface, :map, default: nil
  attr :owner_doc, :map, default: nil
  attr :provenance, :atom, default: nil
  attr :neighborhood, :map, default: nil
  attr :blast_radius, :map, default: nil
  attr :verifications, :list, default: []
  attr :qa_results, :list, default: []
  attr :live_capture?, :boolean, default: false
  attr :design_capture?, :boolean, default: false

  defp four_lens_step_inspector(assigns) do
    lenses = [
      {:visuals, "Visuals & Baseline"},
      {:connections, "Connections & Seams"},
      {:promises, "Promises & Verification"},
      {:polish, "Polish & Actions"}
    ]

    triage_notes =
      case assigns.owner_doc do
        %{"polish" => %{"ai_triage_notes" => list}} when is_list(list) ->
          Enum.filter(list, &is_binary/1)

        _ ->
          []
      end

    assigns =
      assigns
      |> assign(:lenses, lenses)
      |> assign(:triage_notes, triage_notes)

    ~H"""
    <div
      id="journey-step-inspector"
      class="min-w-0 overflow-hidden border-y border-hairline bg-white"
    >
      <div class="flex flex-wrap items-center justify-between gap-3 border-b border-hairline bg-canvas/70 px-4 py-3 sm:px-5">
        <div class="flex min-w-0 flex-wrap items-center gap-2">
          <span :if={@position} class="font-mono text-[11.5px] font-semibold text-muted">
            Step {@position}
          </span>
          <h3 class="font-display text-[17px] font-semibold text-ink">
            {(@surface && @surface.name) || (@step && (@step["screen_id"] || @step["surface_id"])) ||
              "No steps"}
          </h3>
          <span
            :if={@surface}
            class="rounded-badge bg-white px-2 py-0.5 font-mono text-[11px] text-ink-2 ring-1 ring-hairline-med"
          >
            {@surface.screen_id}
          </span>
          <span
            :if={@surface && @surface.route_pattern}
            class="break-all font-mono text-[11.5px] text-muted"
          >
            {@surface.route_pattern}
          </span>
        </div>

        <div :if={@writable? and @surface != nil} class="flex flex-wrap items-center gap-2">
          <button
            id="step-design-handoff-btn"
            type="button"
            phx-click="spawn_design_for_surface"
            phx-value-surface_id={@surface.screen_id}
            class="hidden h-8 cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3 text-[12px] font-semibold text-ink transition-colors hover:bg-surface md:inline-flex"
          >
            Design / Redesign →
          </button>
          <button
            id="step-spec-handoff-btn"
            type="button"
            phx-click="spawn_spec_for_step"
            phx-value-surface_id={@surface.screen_id}
            class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-pine-border bg-pine-bg px-3 text-[12px] font-semibold text-pine-fg transition-colors hover:bg-pine hover:text-white md:h-8 md:min-h-0"
          >
            Create Spec →
          </button>
        </div>
      </div>

      <nav
        class="flex flex-wrap items-center gap-1.5 border-b border-hairline px-4 py-2 sm:px-5"
        aria-label="Step inspector lenses"
      >
        <button
          :for={{key, label} <- @lenses}
          id={"lens-tab-#{key}"}
          type="button"
          phx-click="select_detail_lens"
          phx-value-lens={key}
          aria-pressed={to_string(@lens == key)}
          class={[
            "min-h-[40px] cursor-pointer rounded-control px-3 py-1.5 text-[12.5px] font-semibold transition-colors md:min-h-0",
            @lens == key && "bg-pine-bg text-pine-fg",
            @lens != key && "text-muted hover:bg-surface hover:text-ink"
          ]}
        >
          {label}
        </button>
      </nav>

      <div class="p-4 sm:p-5">
        <%= case @lens do %>
          <% :visuals -> %>
            <div id="lens-panel-visuals" class="space-y-4">
              <div class="flex flex-wrap items-center justify-between gap-2 text-[12px]">
                <div class="inline-flex flex-wrap rounded-control border border-hairline-med bg-canvas p-0.5 font-semibold">
                  <button
                    :for={
                      {mode, label} <- [
                        {:side_by_side, "Side by side"},
                        {:live, "Live"},
                        {:design, "Design baseline"}
                      ]
                    }
                    type="button"
                    phx-click="set_detail_capture_mode"
                    phx-value-mode={mode}
                    class={[
                      "min-h-[36px] cursor-pointer rounded-badge px-2.5 py-1 md:min-h-0",
                      @capture_mode == mode && "bg-white text-ink shadow-xs",
                      @capture_mode != mode && "text-muted hover:text-ink"
                    ]}
                  >
                    {label}
                  </button>
                </div>

                <div class="inline-flex flex-wrap items-center gap-1 font-mono text-[11px]">
                  <button
                    :for={vp <- ["original", "1280", "1440", "390"]}
                    type="button"
                    phx-click="set_detail_viewport"
                    phx-value-viewport={vp}
                    class={[
                      "min-h-[36px] cursor-pointer rounded-control border px-2.5 py-1 md:min-h-0 md:px-2",
                      @viewport == vp && "border-pine bg-pine-bg font-semibold text-pine-fg",
                      @viewport != vp && "border-hairline-med bg-white text-muted hover:text-ink"
                    ]}
                  >
                    {if vp == "original", do: "Original", else: "#{vp}px"}
                  </button>
                </div>
              </div>

              <%= if @surface == nil do %>
                <p class="text-[13px] text-muted">No canonical surface linked to this step.</p>
              <% else %>
                <div class={[
                  "grid gap-4",
                  @capture_mode == :side_by_side && "grid-cols-1 md:grid-cols-2",
                  @capture_mode != :side_by_side && "grid-cols-1"
                ]}>
                  <figure
                    :if={@capture_mode in [:side_by_side, :live]}
                    class="overflow-hidden rounded-control border border-hairline bg-canvas"
                  >
                    <figcaption class="flex items-center justify-between border-b border-hairline bg-surface px-3 py-1.5 text-[11.5px] font-semibold">
                      <span>Live Capture</span>
                      <span :if={@viewport != "original"} class="font-mono text-muted">{@viewport}px</span>
                    </figcaption>
                    <%= if @live_capture? do %>
                      <img
                        src={"/workspaces/#{@workspace.id}/product-graph/surfaces/#{@surface.screen_id}/capture?kind=live&width=#{@viewport}"}
                        alt={"Live capture of #{@surface.name}"}
                        class="block w-full bg-white object-contain"
                      />
                    <% else %>
                      <div class="p-8 text-center text-[12.5px] text-muted">
                        No live capture available for this selection.
                      </div>
                    <% end %>
                  </figure>

                  <figure
                    :if={@capture_mode in [:side_by_side, :design]}
                    class="overflow-hidden rounded-control border border-hairline bg-canvas"
                  >
                    <figcaption class="flex items-center justify-between border-b border-hairline bg-surface px-3 py-1.5 text-[11.5px] font-semibold">
                      <span>Design Baseline</span>
                      <span class="font-mono text-muted">
                        {@surface.design_screen_id || "baseline"}
                      </span>
                    </figcaption>
                    <%= if @design_capture? do %>
                      <img
                        src={"/workspaces/#{@workspace.id}/product-graph/surfaces/#{@surface.screen_id}/capture?kind=design&width=#{@viewport}"}
                        alt={"Design baseline of #{@surface.name}"}
                        class="block w-full bg-white object-contain"
                      />
                    <% else %>
                      <div class="p-8 text-center text-[12.5px] text-muted">
                        No design capture available for this selection.
                      </div>
                    <% end %>
                  </figure>
                </div>
              <% end %>
            </div>
          <% :connections -> %>
            <div id="lens-panel-connections" class="space-y-4">
              <div
                :if={@blast_radius}
                class="border-l-[3px] border-l-pine bg-pine-bg/50 px-3.5 py-3 text-[12.5px]"
              >
                <p class="font-semibold text-pine-fg">
                  Shared across {length(@blast_radius.affected_journeys)}
                  {if length(@blast_radius.affected_journeys) == 1, do: "journey", else: "journeys"}
                  <span :if={@blast_radius.multi_repo?}>
                    · Touches cross-repo seams ({Enum.join(@blast_radius.touched_repositories, ", ")})
                  </span>
                </p>
                <div :if={@blast_radius.affected_journeys != []} class="mt-2 flex flex-wrap gap-1.5">
                  <.link
                    :for={jid <- @blast_radius.affected_journeys}
                    patch={"/workspaces/#{@workspace.id}/journeys/#{jid}?surface=#{@surface && @surface.screen_id}"}
                    class="rounded-pill border border-pine-border bg-white px-2.5 py-0.5 font-mono text-[11px] font-semibold text-pine-fg hover:bg-pine hover:text-white"
                  >
                    {jid}
                  </.link>
                </div>
              </div>

              <div class="grid grid-cols-1 gap-4 md:grid-cols-2">
                <div class="min-w-0 rounded-control border border-hairline bg-canvas p-3.5">
                  <h4 class="font-mono text-[11px] font-semibold uppercase text-muted">
                    Arriving From ({if @neighborhood,
                      do: length(@neighborhood.upstream_edges),
                      else: 0})
                  </h4>
                  <p
                    :if={!@neighborhood || @neighborhood.upstream_edges == []}
                    class="mt-2 text-[12.5px] text-muted"
                  >
                    Entry screen (no upstream connections).
                  </p>
                  <ul
                    :if={@neighborhood && @neighborhood.upstream_edges != []}
                    class="mt-2 space-y-2 text-[12.5px]"
                  >
                    <li
                      :for={edge <- @neighborhood.upstream_edges}
                      class="flex flex-wrap items-center justify-between gap-2 rounded-control border border-hairline bg-white px-3 py-2"
                    >
                      <span class="font-mono font-semibold text-pine-fg">← {edge.from_surface_id}</span>
                      <span class="truncate text-muted">{edge.trigger_cta || edge.kind}</span>
                    </li>
                  </ul>
                </div>

                <div class="min-w-0 rounded-control border border-hairline bg-canvas p-3.5">
                  <h4 class="font-mono text-[11px] font-semibold uppercase text-muted">
                    Continuing To ({if @neighborhood,
                      do: length(@neighborhood.downstream_edges),
                      else: 0})
                  </h4>
                  <p
                    :if={!@neighborhood || @neighborhood.downstream_edges == []}
                    class="mt-2 text-[12.5px] text-muted"
                  >
                    Terminal screen (no outgoing connections).
                  </p>
                  <ul
                    :if={@neighborhood && @neighborhood.downstream_edges != []}
                    class="mt-2 space-y-2 text-[12.5px]"
                  >
                    <li
                      :for={edge <- @neighborhood.downstream_edges}
                      class="flex flex-wrap items-center justify-between gap-2 rounded-control border border-hairline bg-white px-3 py-2"
                    >
                      <.link
                        patch={
                          if edge.journey_id,
                            do:
                              ~p"/workspaces/#{@workspace.id}/journeys/#{edge.journey_id}?#{[edge: edge.edge_key]}",
                            else:
                              ~p"/workspaces/#{@workspace.id}/journeys?#{[view: "map", edge: edge.edge_key]}"
                        }
                        class="font-mono font-semibold text-ink hover:text-pine-fg hover:underline"
                      >
                        → {edge.to_surface_id || "exit"}
                      </.link>
                      <span class="truncate text-muted">{edge.trigger_cta || edge.kind}</span>
                    </li>
                  </ul>
                </div>
              </div>

              <div
                :if={@step && is_list(@step["citations"]) && @step["citations"] != []}
                class="border-t border-hairline pt-3"
              >
                <h4 class="font-mono text-[11px] font-semibold uppercase text-muted">
                  Step Code Citations
                </h4>
                <ul class="mt-1.5 space-y-1 font-mono text-[12px] text-pine-fg">
                  <li :for={c <- @step["citations"]} class="break-all">{c}</li>
                </ul>
              </div>
            </div>
          <% :promises -> %>
            <div id="lens-panel-promises" class="space-y-4">
              <div>
                <h4 class="font-mono text-[11px] font-semibold uppercase text-muted">
                  User-Facing Promises
                </h4>
                <p
                  :if={!@surface || (@surface.promises_json || []) == []}
                  class="mt-2 text-[13px] text-muted"
                >
                  No promises documented for this screen yet.
                </p>
                <ul
                  :if={@surface && (@surface.promises_json || []) != []}
                  class="mt-2 list-disc space-y-1.5 pl-5 text-[13.5px] text-ink-2"
                >
                  <li :for={p <- @surface.promises_json}>{p}</li>
                </ul>
              </div>

              <div
                :if={@surface && (@surface.source_files_json || []) != []}
                class="border-t border-hairline pt-3"
              >
                <h4 class="font-mono text-[11px] font-semibold uppercase text-muted">Source Files</h4>
                <ul class="mt-1.5 space-y-1 font-mono text-[12px] text-ink-2">
                  <li :for={file <- @surface.source_files_json} class="break-all">{file}</li>
                </ul>
              </div>

              <div class="border-t border-hairline pt-3">
                <h4 class="font-mono text-[11px] font-semibold uppercase text-muted">
                  Recent Repository Verifications
                </h4>
                <p :if={@verifications == []} class="mt-1.5 text-[12.5px] text-muted">
                  No verification runs recorded for this repository yet.
                </p>
                <ul :if={@verifications != []} class="mt-2 space-y-1.5 text-[12.5px]">
                  <li
                    :for={v <- @verifications}
                    class="flex min-h-[44px] flex-wrap items-center justify-between gap-2 rounded-control border border-hairline bg-canvas px-3 py-2 md:min-h-0"
                  >
                    <.link
                      navigate={~p"/workspaces/#{@workspace.id}/threads/#{v.thread_id}"}
                      class="min-w-0 break-words font-medium text-ink hover:text-pine-fg hover:underline"
                    >
                      {v.thread.title}
                    </.link>
                    <span class="rounded-badge bg-white px-2 py-0.5 font-mono text-[11px] font-semibold text-ink-2 ring-1 ring-hairline-med">
                      {v.status}
                    </span>
                  </li>
                </ul>
              </div>

              <div id="journey-step-qa-results" class="border-t border-hairline pt-3">
                <div class="flex items-center justify-between gap-2">
                  <h4 class="font-mono text-[11px] font-semibold uppercase text-muted">
                    Recent QA Results
                  </h4>
                  <.link
                    navigate={~p"/workspaces/#{@workspace.id}/qa"}
                    class="inline-flex min-h-[36px] items-center text-[12px] font-semibold text-pine-fg hover:underline md:min-h-0 md:text-[11.5px]"
                  >
                    QA Workbench →
                  </.link>
                </div>
                <p :if={@qa_results == []} class="mt-1.5 text-[12.5px] text-muted">
                  No QA scenario results recorded for this screen yet.
                </p>
                <ul :if={@qa_results != []} class="mt-2 space-y-1.5 text-[12.5px]">
                  <li
                    :for={res <- @qa_results}
                    class="flex min-h-[44px] flex-wrap items-center justify-between gap-2 rounded-control border border-hairline bg-canvas px-3 py-2 md:min-h-0"
                  >
                    <.link
                      navigate={
                        ~p"/workspaces/#{@workspace.id}/qa/runs/#{res.qa_run_id}?scenario=#{res.scenario_id}"
                      }
                      class="min-w-0 break-words font-medium text-ink hover:text-pine-fg hover:underline"
                    >
                      {res.title}
                      <span
                        :if={res.qa_run && res.qa_run.suite}
                        class="ml-1 font-mono text-[11px] text-muted"
                      >
                        ({res.qa_run.suite.title})
                      </span>
                    </.link>
                    <span class={[
                      "rounded-badge px-2 py-0.5 font-mono text-[11px] font-semibold capitalize",
                      res.status == "pass" && "bg-pine-bg text-pine-fg",
                      res.status in ["fail", "error"] && "bg-error-bg text-error-fg",
                      res.status not in ["pass", "fail", "error"] && "bg-caution-bg text-caution-fg"
                    ]}>
                      {res.status}
                    </span>
                  </li>
                </ul>
              </div>
            </div>
          <% :polish -> %>
            <div id="lens-panel-polish" class="space-y-4">
              <div
                :if={@surface}
                class="flex flex-wrap items-center justify-between gap-3 rounded-control border border-hairline bg-canvas p-3.5"
              >
                <div>
                  <p class="font-mono text-[11px] font-semibold uppercase text-muted">Polish State</p>
                  <p class="mt-0.5 text-[14px] font-semibold text-ink">{@surface.polish_state}</p>
                </div>
                <div :if={@writable?} class="flex flex-wrap items-center gap-1.5">
                  <button
                    :for={
                      {st, label} <- [
                        {"polished", "Mark Polished"},
                        {"needs_polish", "Flag Needs Polish"},
                        {"in_refinement", "In Refinement"}
                      ]
                    }
                    id={"set-polish-#{st}"}
                    type="button"
                    phx-click="update_surface_polish"
                    phx-value-digest={@surface.digest}
                    phx-value-surface_id={@surface.screen_id}
                    phx-value-state={st}
                    class={[
                      "min-h-[40px] cursor-pointer rounded-control border px-2.5 text-[12px] font-semibold transition-colors md:h-7 md:min-h-0",
                      @surface.polish_state == st && "border-pine bg-pine-bg text-pine-fg",
                      @surface.polish_state != st &&
                        "border-hairline-med bg-white text-ink-2 hover:bg-surface"
                    ]}
                  >
                    {label}
                  </button>
                </div>
              </div>

              <div>
                <div class="flex flex-wrap items-center justify-between gap-2">
                  <h4 class="font-mono text-[11px] font-semibold uppercase text-muted">
                    Triage Notes ({length(@triage_notes)})
                  </h4>
                  <button
                    :if={@writable? and @surface != nil}
                    id="run-parity-check-btn"
                    type="button"
                    phx-click="run_parity_check"
                    phx-value-surface_id={@surface.screen_id}
                    disabled={not (@live_capture? and @design_capture?)}
                    title={
                      if @live_capture? and @design_capture?,
                        do: "Compare Design baseline vs Live capture with Vision model",
                        else: "Requires both Design baseline and Live captures"
                    }
                    class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-pine-border bg-pine-bg px-2.5 text-[12px] font-semibold text-pine-fg hover:bg-pine hover:text-white disabled:cursor-not-allowed disabled:opacity-50 md:h-7 md:min-h-0 md:text-[11.5px]"
                  >
                    Run visual parity check
                  </button>
                </div>
                <p :if={@triage_notes == []} class="mt-1.5 text-[13px] text-muted">
                  No open triage notes recorded for this surface.
                </p>
                <ul :if={@triage_notes != []} class="mt-2 space-y-1.5 text-[13px] text-ink-2">
                  <li
                    :for={note <- @triage_notes}
                    class="border-l-[3px] border-l-caution-fg bg-caution-bg/50 px-3 py-2"
                  >
                    {note}
                  </li>
                </ul>
              </div>
            </div>
        <% end %>
      </div>
    </div>
    """
  end

  # --- Repo-Group & Subset Batch Refinement Modal -------------------------

  attr :modal, :map, required: true

  defp refine_batch_modal(assigns) do
    ~H"""
    <div
      id="journey-refine-modal"
      role="dialog"
      aria-modal="true"
      class="fixed inset-0 z-40 flex items-center justify-center bg-dark/50 p-6 backdrop-blur-xs"
    >
      <div class="w-full max-w-lg rounded-panel border border-hairline-med bg-white p-5 shadow-2xl sm:p-6">
        <h2 class="font-display text-[19px] font-semibold text-ink">
          Refine flagged surfaces
        </h2>

        <p
          :if={@modal[:error]}
          role="alert"
          class="mt-3 border-l-[3px] border-l-error bg-error-bg px-3 py-2 text-[12.5px] text-error-fg"
        >
          {@modal.error}
        </p>

        <%= case @modal.mode do %>
          <% :choice -> %>
            <p class="mt-1.5 text-[13px] text-muted">
              Flagged surfaces span multiple repositories. Choose one repository batch to refine first:
            </p>
            <form
              id="journey-refine-choice-form"
              data-journey-refine-choice
              phx-submit="submit_refine_repo_choice"
              class="mt-4 space-y-2.5"
            >
              <label
                :for={{group, idx} <- Enum.with_index(@modal.groups)}
                class="flex cursor-pointer items-center justify-between rounded-control border border-border bg-canvas px-3 py-2.5 text-[13px]"
              >
                <span class="flex items-center gap-2">
                  <input
                    type="radio"
                    name="repository"
                    value={group.repository}
                    checked={idx == 0}
                    class="accent-pine"
                  />
                  <span class="font-mono font-semibold text-ink">{group.repository}</span>
                </span>
                <span class="font-mono text-[11.5px] text-muted">
                  {length(group.surface_ids)} screens
                </span>
              </label>

              <div class="flex justify-end gap-2 pt-2">
                <button
                  type="button"
                  phx-click="close_refine_modal"
                  class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink"
                >
                  Cancel
                </button>
                <button
                  type="submit"
                  class="inline-flex h-8 items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
                >
                  Start Spec for selected repo →
                </button>
              </div>
            </form>
          <% :subset -> %>
            <p class="mt-1.5 text-[13px] text-muted">
              Select up to {State.max_refinement_surfaces()} screens in
              <span class="font-mono font-semibold text-ink">{@modal.repository}</span>
              ({length(@modal.selected_ids)} selected):
            </p>
            <form
              id="journey-refine-subset-form"
              data-journey-refine-subset
              phx-change="refine_subset_change"
              phx-submit="submit_refine_subset"
              class="mt-3 space-y-3"
            >
              <input type="hidden" name="repository" value={@modal.repository} />
              <div class="max-h-60 space-y-1.5 overflow-y-auto rounded-control border border-border p-2.5">
                <label
                  :for={sid <- @modal.surface_ids}
                  class="flex cursor-pointer items-center gap-2 text-[12.5px]"
                >
                  <input
                    type="checkbox"
                    name="surface_ids[]"
                    value={sid}
                    checked={sid in @modal.selected_ids}
                    class="accent-pine"
                  />
                  <span class="font-mono font-medium text-ink">{sid}</span>
                </label>
              </div>

              <div class="flex justify-end gap-2">
                <button
                  type="button"
                  phx-click="close_refine_modal"
                  class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink"
                >
                  Cancel
                </button>
                <button
                  type="submit"
                  disabled={
                    @modal.selected_ids == [] or
                      length(@modal.selected_ids) > State.max_refinement_surfaces()
                  }
                  class="inline-flex h-8 items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover disabled:opacity-50"
                >
                  Refine {length(@modal.selected_ids)} selected →
                </button>
              </div>
            </form>
        <% end %>
      </div>
    </div>
    """
  end

  # --- Helpers ------------------------------------------------------------

  defp find_step_position(steps, step) when is_list(steps) and is_map(step) do
    case Enum.find_index(steps, &(&1 == step)) do
      nil -> nil
      idx -> idx + 1
    end
  end

  defp find_step_position(_, _), do: nil

  defp find_transition_edge(connections, pos) do
    Enum.find(connections, fn c ->
      c.step_position == pos and c.kind != "branch_or_exit"
    end)
  end

  defp seam_pill_label(nil), do: "→"

  defp seam_pill_label(edge) do
    cond do
      edge.kind == "external_seam" and is_binary(edge.channel) ->
        String.capitalize(edge.channel)

      edge.kind == "external_seam" ->
        "External"

      edge.kind == "cross_repo_seam" ->
        "Repo seam"

      is_binary(edge.trigger_cta) and edge.trigger_cta != "" ->
        if String.length(edge.trigger_cta) <= 24,
          do: edge.trigger_cta,
          else: String.slice(edge.trigger_cta, 0, 23) <> "…"

      true ->
        "→"
    end
  end

  defp feedback_copy(:invalid_position),
    do: "Requested step position was out of range; showing step 1."

  defp feedback_copy(:missing_position),
    do: "Surface link omitted a step position; showing step 1."

  defp feedback_copy(:missing_surface),
    do: "Position link omitted a surface hint; showing step 1."

  defp feedback_copy(:surface_mismatch),
    do: "Requested surface is no longer on this journey; showing step 1."

  defp feedback_copy(:surface_ambiguous),
    do: "Surface appears on multiple steps without a matching position; showing step 1."

  defp feedback_copy(_), do: ""

  defp parse_journey_frozen_fixture(%{doc: doc}) when is_map(doc) do
    raw = doc["frozen_dataset"] || doc["frozen_dataset_ref"]

    with true <- is_binary(raw),
         {:ok, %{dataset_id: dataset_id, revision: revision}} <- FrozenData.parse_ref(raw) do
      %{
        dataset_id: dataset_id,
        revision: revision,
        ref: FrozenData.format_ref(dataset_id, revision)
      }
    else
      _ -> nil
    end
  end

  defp parse_journey_frozen_fixture(_), do: nil
end
