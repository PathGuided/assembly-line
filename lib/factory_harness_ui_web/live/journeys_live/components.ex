defmodule FactoryHarnessUiWeb.JourneysLive.Components do
  @moduledoc """
  Functional HEEx components for Journeys Filmstrips, Interactive Screen
  Connection Map, Table view, Canonical Surfaces Registry, and Link Folder modal.

  Strict CSP: zero inline `style=` attributes anywhere in this module.
  """
  use FactoryHarnessUiWeb, :html

  # --- Empty Onboarding ---------------------------------------------------

  attr :workspace, :map, required: true
  attr :writable?, :boolean, default: true

  def empty_onboarding(assigns) do
    ~H"""
    <section
      id="journeys-empty-state"
      class="mx-auto max-w-[660px] space-y-6 py-10"
    >
      <div class="space-y-2">
        <p class="font-mono text-[11px] font-semibold uppercase tracking-wide text-pine-fg">
          Product Graph
        </p>
        <h2 class="font-display text-[22px] font-semibold tracking-[-0.02em] text-ink">
          Map your screens and how they connect
        </h2>
        <p class="text-[13.5px] leading-[1.65] text-muted">
          Track canonical screens (<span class="font-mono text-ink-2">SCRN-###</span>), cross-repo seams,
          context handoffs, and end-to-end User Journeys (<span class="font-mono text-ink-2">JRNY-###</span>)
          across all repositories in <b class="font-semibold text-ink">{@workspace.name}</b>.
        </p>
      </div>
      <div class="flex flex-wrap items-center gap-2.5 border-t border-hairline pt-5">
        <button
          :if={@writable?}
          id="empty-map-journeys-btn"
          type="button"
          phx-click="map_workspace_journeys"
          class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control bg-cta px-4 text-[13px] font-semibold text-white hover:bg-cta-hover md:h-9 md:min-h-0"
        >
          Map journeys across workspace
        </button>
        <button
          id="empty-link-folder-btn"
          type="button"
          phx-click="open_link_modal"
          class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-4 text-[13px] font-semibold text-ink hover:bg-canvas md:h-9 md:min-h-0"
        >
          Link product graph folder
        </button>
      </div>
    </section>
    """
  end

  # --- View 1: Filmstrips (Default) ---------------------------------------

  attr :workspace, :map, required: true
  attr :filmstrip, :map, required: true
  attr :filter, :string, default: "all"
  attr :list_state, :atom, required: true
  attr :connections_by_journey, :map, default: %{}
  attr :capture_provenance, :map, default: %{}

  def filmstrips_view(assigns) do
    pills = [
      {"all", "All"},
      {"live_mixed", "Live & mixed"},
      {"needs_polish", "Needs polish"},
      {"cross_repo", "Cross-repo seams"}
    ]

    assigns = assign(assigns, :pills, pills)

    ~H"""
    <section id="journeys-filmstrips" class="min-w-0 space-y-6">
      <div class="flex flex-wrap items-center gap-1.5" role="group" aria-label="Filmstrip filters">
        <button
          :for={{key, label} <- @pills}
          type="button"
          phx-click="select_filter"
          phx-value-filter={key}
          aria-pressed={to_string(@filter == key)}
          class={[
            "inline-flex min-h-[40px] cursor-pointer items-center gap-1.5 rounded-pill border px-3 text-[12px] font-semibold transition-colors md:h-7 md:min-h-0",
            @filter == key && "border-pine-border bg-pine-bg text-pine-fg",
            @filter != key && "border-hairline-med bg-white text-ink-2 hover:bg-surface"
          ]}
        >
          <span>{label}</span>
          <span class="font-mono text-[11px] opacity-80">{Map.get(@filmstrip.counts, key, 0) || 0}</span>
        </button>
      </div>

      <div
        :if={@filmstrip.groups == []}
        class="border-y border-hairline py-10 text-center text-[13.5px] text-muted"
      >
        No journeys match the current filter.
      </div>

      <div
        :for={group <- @filmstrip.groups}
        class="min-w-0 space-y-2"
        data-filmstrip-group={group.key}
      >
        <div class="flex flex-wrap items-baseline justify-between gap-2 pb-1">
          <div class="flex items-baseline gap-2">
            <h2 class="font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
              {group.title} ({group.count})
            </h2>
          </div>
          <p class="text-[12px] text-muted">{group.description}</p>
        </div>

        <div class="divide-y divide-hairline border-y border-hairline">
          <article
            :for={entry <- group.entries}
            id={"filmstrip-#{entry.id}"}
            class={[
              "min-w-0 border-l-[3px] py-4 pl-3.5 pr-2 transition-colors hover:bg-canvas/70 sm:pl-4",
              (entry.flagged_count || 0) > 0 && "border-l-caution-fg",
              (entry.flagged_count || 0) == 0 && "border-l-pine"
            ]}
          >
            <div class="flex flex-wrap items-center justify-between gap-2">
              <div class="flex min-w-0 flex-wrap items-center gap-2">
                <span class="font-mono text-[11.5px] font-semibold text-pine-fg">
                  {entry.id}
                </span>
                <.link
                  patch={~p"/workspaces/#{@workspace.id}/journeys/#{entry.id}"}
                  class="truncate font-display text-[15.5px] font-semibold text-ink hover:text-pine-fg hover:underline"
                >
                  {entry.title}
                </.link>
                <span :if={entry.actor} class="text-[12px] text-muted">· {entry.actor}</span>
                <.status_pill status={entry.status} />
                <span
                  :if={entry.seam_count > 0}
                  class="rounded-pill border border-pine-border bg-pine-bg px-2 py-0.5 text-[11px] font-semibold text-pine-fg"
                >
                  {entry.seam_count} {if entry.seam_count == 1, do: "seam", else: "seams"}
                </span>
              </div>

              <div class="flex shrink-0 items-center gap-3 text-[12px]">
                <.link
                  patch={"/workspaces/#{@workspace.id}/journeys?view=map&journey=#{entry.id}"}
                  class="hidden font-medium text-muted hover:text-pine-fg hover:underline md:inline-flex"
                >
                  View on map
                </.link>
                <.link
                  patch={~p"/workspaces/#{@workspace.id}/journeys/#{entry.id}"}
                  class="inline-flex min-h-[40px] items-center rounded-control border border-pine-border bg-pine-bg px-3 font-semibold text-pine-fg transition-colors hover:bg-pine hover:text-white md:min-h-0 md:border-0 md:bg-transparent md:px-0 md:hover:bg-transparent md:hover:text-pine-fg md:hover:underline"
                >
                  Inspect →
                </.link>
              </div>
            </div>

            <div class="mt-3 flex max-w-full items-stretch gap-2 overflow-x-auto pb-1">
              <%= for {frame, idx} <- Enum.with_index(entry.frames) do %>
                <.filmstrip_card
                  workspace={@workspace}
                  journey_id={entry.id}
                  frame={frame}
                  provenance={Map.get(@capture_provenance, frame.surface_id)}
                />

                <%= if idx + 1 < length(entry.frames) do %>
                  <.inline_seam_connector
                    workspace={@workspace}
                    journey_id={entry.id}
                    position={frame.position}
                    edge={
                      find_step_edge(Map.get(@connections_by_journey, entry.id, []), frame.position)
                    }
                  />
                <% end %>
              <% end %>
            </div>
          </article>
        </div>
      </div>
    </section>
    """
  end

  attr :workspace, :map, required: true
  attr :journey_id, :string, required: true
  attr :frame, :map, required: true
  attr :provenance, :atom, default: nil

  defp filmstrip_card(assigns) do
    provenance_label =
      case assigns.provenance do
        :live -> "Live"
        :design_fallback -> "Design baseline"
        _ -> nil
      end

    has_img? = assigns.frame.capture? and provenance_label != nil

    assigns =
      assigns
      |> assign(:provenance_label, provenance_label)
      |> assign(:has_img?, has_img?)

    ~H"""
    <.link
      patch={
        if @frame.link?,
          do:
            "/workspaces/#{@workspace.id}/journeys/#{@journey_id}?position=#{@frame.position}&surface=#{@frame.surface_id}",
          else: "/workspaces/#{@workspace.id}/journeys/#{@journey_id}"
      }
      class="group flex w-[178px] shrink-0 flex-col overflow-hidden rounded-control border border-hairline-med bg-canvas transition-colors hover:border-pine sm:w-[186px]"
    >
      <div class="relative flex h-24 items-center justify-center overflow-hidden border-b border-hairline bg-surface">
        <%= if @has_img? do %>
          <img
            src={"/workspaces/#{@workspace.id}/product-graph/surfaces/#{@frame.surface_id}/capture"}
            alt={@frame.name}
            loading="lazy"
            class="h-full w-full object-cover object-top"
          />
          <span
            data-capture-badge={@provenance_label}
            class={[
              "absolute right-1.5 top-1.5 rounded-badge px-1.5 py-0.5 text-[10px] font-semibold",
              @provenance_label == "Live" && "bg-pine text-white",
              @provenance_label == "Design baseline" &&
                "border border-caution-border bg-caution-bg text-caution-fg"
            ]}
          >
            {@provenance_label}
          </span>
        <% else %>
          <div class="flex h-full w-full flex-col justify-between p-2.5 text-[10.5px] text-muted">
            <span class="font-mono font-semibold text-ink-2">{@frame.surface_id || @frame.source}</span>
            <span class="truncate font-mono text-[10px]">{@frame.route || "No capture yet"}</span>
          </div>
        <% end %>
      </div>

      <div class="flex flex-1 flex-col gap-1 bg-white p-2.5">
        <div class="flex items-center justify-between gap-1">
          <span class="font-mono text-[10.5px] text-muted">#{@frame.position}</span>
          <span
            :if={@frame.repository}
            class="max-w-[115px] truncate rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[10px] text-ink-2"
          >
            {@frame.repository}
          </span>
        </div>
        <p class="truncate text-[12.5px] font-semibold text-ink group-hover:text-pine-fg">
          {@frame.name}
        </p>
        <div class="mt-auto flex flex-wrap items-center gap-1 pt-1">
          <.polish_pill polish={@frame.polish} />
          <span
            :if={@frame.shared != []}
            class="rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[10px] text-muted"
            title={"Also in: #{Enum.join(@frame.shared, ", ")}"}
          >
            +{length(@frame.shared)} {if length(@frame.shared) == 1, do: "journey", else: "journeys"}
          </span>
        </div>
      </div>
    </.link>
    """
  end

  attr :workspace, :map, required: true
  attr :journey_id, :string, required: true
  attr :position, :integer, required: true
  attr :edge, :map, default: nil

  defp inline_seam_connector(assigns) do
    edge = assigns.edge
    kind = (edge && edge.kind) || "in_app"
    channel = edge && edge.channel
    lost_count = if edge, do: length(edge.context_lost_json || []), else: 0

    label =
      cond do
        kind == "external_seam" and is_binary(channel) -> String.capitalize(channel)
        kind == "external_seam" -> "External"
        kind == "cross_repo_seam" -> "Repo seam"
        edge && is_binary(edge.trigger_cta) -> truncate(edge.trigger_cta, 24)
        true -> "→"
      end

    assigns =
      assigns
      |> assign(:kind, kind)
      |> assign(:lost_count, lost_count)
      |> assign(:label, label)

    ~H"""
    <div class="flex shrink-0 flex-col items-center justify-center px-0.5">
      <.link
        patch={"/workspaces/#{@workspace.id}/journeys/#{@journey_id}?seam=#{@position}"}
        data-seam-connector={@kind}
        title={(@edge && @edge.trigger_cta) || "Inspect transition"}
        class={[
          "inline-flex items-center gap-1 rounded-pill border px-2 py-1 text-[10.5px] font-semibold transition-colors",
          @kind == "cross_repo_seam" &&
            "border-pine-border bg-pine-bg text-pine-fg hover:bg-pine hover:text-white",
          @kind == "external_seam" &&
            "border-caution-border bg-caution-bg text-caution-fg hover:border-waypoint",
          @kind not in ["cross_repo_seam", "external_seam"] &&
            "border-hairline-med bg-surface text-ink-2 hover:border-pine hover:text-ink"
        ]}
      >
        <span>{@label}</span>
        <span
          :if={@lost_count > 0}
          class="inline-flex h-4 min-w-[16px] items-center justify-center rounded-pill bg-error px-1 font-mono text-[9.5px] font-bold text-white"
          title={"#{@lost_count} context fact(s) lost across seam"}
        >
          !
        </span>
      </.link>
    </div>
    """
  end

  # --- View 2: Interactive Screen Connection Map --------------------------

  attr :workspace, :map, required: true
  attr :map_layout, :map, required: true
  attr :graph, :map, required: true
  attr :journeys, :list, default: []
  attr :surfaces_by_id, :map, default: %{}
  attr :map_journey_filter, :string, default: "all"
  attr :show_exits?, :boolean, default: false
  attr :only_cross_repo?, :boolean, default: false
  attr :only_context_loss?, :boolean, default: false
  attr :selected_surface_id, :string, default: nil
  attr :selected_edge, :map, default: nil
  attr :selected_neighborhood, :map, default: nil
  attr :selected_blast_radius, :map, default: nil
  attr :highlighted_nodes, :any, default: nil
  attr :highlighted_edges, :any, default: nil

  def connection_map_view(assigns) do
    ~H"""
    <section
      id="screen-connection-map"
      phx-hook="JourneyGraph"
      tabindex="0"
      class="flex min-h-0 flex-1 flex-col overflow-y-auto outline-none"
    >
      <div class="flex shrink-0 flex-wrap items-center justify-between gap-2 border-b border-hairline bg-white px-4 py-2 sm:px-5">
        <div class="flex flex-wrap items-center gap-2 text-[12px]">
          <form id="map-journey-filter-form" phx-change="select_map_journey">
            <label for="map-journey-select" class="sr-only">Filter map by journey</label>
            <select
              id="map-journey-select"
              name="journey"
              class="min-h-[40px] rounded-control border border-hairline-med bg-canvas px-2.5 font-medium text-ink focus:border-pine focus:outline-none md:h-7 md:min-h-0 md:px-2"
            >
              <option value="all" selected={@map_journey_filter == "all"}>All journeys</option>
              <option
                :for={j <- @journeys}
                value={j.journey_id}
                selected={@map_journey_filter == j.journey_id}
              >
                {j.journey_id} · {j.title}
              </option>
            </select>
          </form>

          <button
            id="toggle-cross-repo-btn"
            type="button"
            phx-click="toggle_map_overlay"
            phx-value-overlay="cross_repo"
            aria-pressed={to_string(@only_cross_repo?)}
            class={[
              "min-h-[40px] cursor-pointer rounded-pill border px-2.5 font-semibold transition-colors md:h-7 md:min-h-0",
              @only_cross_repo? && "border-pine-border bg-pine-bg text-pine-fg",
              not @only_cross_repo? && "border-hairline-med bg-white text-ink-2 hover:bg-surface"
            ]}
          >
            Cross-repo &amp; external ({@map_layout.stats.cross_repo_count +
              @map_layout.stats.external_seam_count})
          </button>

          <button
            id="toggle-context-loss-btn"
            type="button"
            phx-click="toggle_map_overlay"
            phx-value-overlay="context_loss"
            aria-pressed={to_string(@only_context_loss?)}
            class={[
              "min-h-[40px] cursor-pointer rounded-pill border px-2.5 font-semibold transition-colors md:h-7 md:min-h-0",
              @only_context_loss? && "border-error-border bg-error-bg text-error-fg",
              not @only_context_loss? && "border-hairline-med bg-white text-ink-2 hover:bg-surface"
            ]}
          >
            Context-loss risks ({@map_layout.stats.context_loss_count})
          </button>

          <button
            id="toggle-exits-btn"
            type="button"
            phx-click="toggle_map_overlay"
            phx-value-overlay="exits"
            aria-pressed={to_string(@show_exits?)}
            class={[
              "min-h-[40px] cursor-pointer rounded-pill border px-2.5 font-semibold transition-colors md:h-7 md:min-h-0",
              @show_exits? && "border-caution-border bg-caution-bg text-caution-fg",
              not @show_exits? && "border-hairline-med bg-white text-ink-2 hover:bg-surface"
            ]}
          >
            Branches &amp; exits
          </button>
        </div>

        <div class="flex items-center gap-1 font-mono text-[12px]">
          <button
            type="button"
            data-map-zoom="out"
            aria-label="Zoom out"
            class="h-8 w-8 cursor-pointer rounded-control border border-hairline-med bg-white text-ink hover:bg-surface md:h-7 md:w-7"
          >
            −
          </button>
          <span data-journey-map-zoom class="w-12 text-center text-[11.5px] text-muted">100%</span>
          <button
            type="button"
            data-map-zoom="in"
            aria-label="Zoom in"
            class="h-8 w-8 cursor-pointer rounded-control border border-hairline-med bg-white text-ink hover:bg-surface md:h-7 md:w-7"
          >
            +
          </button>
          <button
            type="button"
            data-map-zoom="fit"
            class="h-8 cursor-pointer rounded-control border border-hairline-med bg-white px-2 font-sans text-[11.5px] font-semibold text-ink hover:bg-surface md:h-7"
          >
            Fit
          </button>
        </div>
      </div>

      <div class="grid shrink-0 grid-cols-1 grid-rows-[480px_auto] lg:min-h-[320px] lg:flex-1 lg:grid-cols-[minmax(0,1fr)_350px] lg:grid-rows-1">
        <div
          data-journey-map-viewport
          class="relative overflow-hidden bg-canvas"
        >
          <%= if @map_layout.nodes == [] do %>
            <div class="flex h-full items-center justify-center p-8 text-[13.5px] text-muted">
              No screens match the current map filters.
            </div>
          <% else %>
            <div
              data-journey-map-stage
              data-canvas-width={@map_layout.canvas_width}
              data-canvas-height={@map_layout.canvas_height}
              class="origin-top-left"
            >
              <svg
                width={@map_layout.canvas_width}
                height={@map_layout.canvas_height}
                viewBox={"0 0 #{@map_layout.canvas_width} #{@map_layout.canvas_height}"}
                role="img"
                aria-label="Workspace Screen Connection Map"
                class="block select-none"
              >
                <defs>
                  <marker
                    id="arrow-in-app"
                    viewBox="0 0 10 10"
                    refX="9"
                    refY="5"
                    markerWidth="6"
                    markerHeight="6"
                    orient="auto-start-reverse"
                  >
                    <path d="M 0 1 L 10 5 L 0 9 z" fill="#758598" />
                  </marker>
                  <marker
                    id="arrow-seam"
                    viewBox="0 0 10 10"
                    refX="9"
                    refY="5"
                    markerWidth="7"
                    markerHeight="7"
                    orient="auto-start-reverse"
                  >
                    <path d="M 0 1 L 10 5 L 0 9 z" fill="#196456" />
                  </marker>
                  <marker
                    id="arrow-external"
                    viewBox="0 0 10 10"
                    refX="9"
                    refY="5"
                    markerWidth="7"
                    markerHeight="7"
                    orient="auto-start-reverse"
                  >
                    <path d="M 0 1 L 10 5 L 0 9 z" fill="#C45B2C" />
                  </marker>
                </defs>

                <%!-- Repository Swimlanes --%>
                <g :for={lane <- @map_layout.lanes} data-map-lane={lane.repository}>
                  <rect
                    x={lane.x}
                    y={lane.y}
                    width={lane.width}
                    height={lane.height}
                    rx="12"
                    fill="#F6F8FB"
                    stroke="#DCE3EC"
                    stroke-width="1"
                  />
                  <text
                    x={lane.x + 16}
                    y={lane.y + 24}
                    fill="#5A6878"
                    font-size="11.5"
                    font-weight="600"
                    font-family="JetBrains Mono, monospace"
                  >
                    {lane.label} ({lane.node_count})
                  </text>
                </g>

                <%!-- Typed Connection & Seam Edges --%>
                <g
                  :for={edge <- @map_layout.edges}
                  data-map-edge={edge.edge_key}
                  data-edge-kind={edge.kind}
                  phx-click="select_map_edge"
                  phx-value-edge_key={edge.edge_key}
                  tabindex="0"
                  role="button"
                  aria-label={"Transition #{edge.from_surface_id} to #{edge.to_surface_id}"}
                  class={[
                    "cursor-pointer transition-opacity",
                    edge_dimmed?(@highlighted_edges, edge.edge_key) && "opacity-20"
                  ]}
                >
                  <path
                    d={edge.path_d}
                    fill="none"
                    stroke="transparent"
                    stroke-width="14"
                  />
                  <path
                    d={edge.path_d}
                    fill="none"
                    stroke={edge_stroke(edge, @selected_edge)}
                    stroke-width={
                      if @selected_edge && @selected_edge.edge_key == edge.edge_key,
                        do: "3",
                        else: "2"
                    }
                    stroke-dasharray={edge_dash(edge.kind)}
                    marker-end={edge_marker(edge.kind)}
                  />
                  <text
                    :if={edge_label(edge)}
                    x={edge.label_x}
                    y={edge.label_y}
                    text-anchor="middle"
                    fill={if edge.has_context_loss?, do: "#9B1C1C", else: "#1A2421"}
                    stroke="#F8F9FA"
                    stroke-width="5"
                    stroke-linejoin="round"
                    paint-order="stroke"
                    font-size="10.5"
                    font-weight="600"
                    font-family="Plus Jakarta Sans, Figtree, sans-serif"
                  >
                    {edge_label(edge)}
                  </text>
                </g>

                <%!-- Canonical Surface Nodes --%>
                <g
                  :for={node <- @map_layout.nodes}
                  id={"map-node-#{node.screen_id}"}
                  data-map-node={node.screen_id}
                  phx-click="select_map_surface"
                  phx-value-surface_id={node.screen_id}
                  tabindex="0"
                  role="button"
                  aria-label={"Surface #{node.screen_id} #{node.name}"}
                  class={[
                    "cursor-pointer transition-opacity",
                    node_dimmed?(@highlighted_nodes, node.screen_id) && "opacity-50"
                  ]}
                >
                  <rect
                    x={node.x}
                    y={node.y}
                    width={node.width}
                    height={node.height}
                    rx="10"
                    fill="#FFFFFF"
                    stroke={node_stroke(node, @selected_surface_id)}
                    stroke-width={if @selected_surface_id == node.screen_id, do: "2.5", else: "1.25"}
                  />
                  <text
                    x={node.x + 12}
                    y={node.y + 21}
                    fill="#5A6878"
                    font-size="10.5"
                    font-weight="600"
                    font-family="JetBrains Mono, monospace"
                  >
                    {node.screen_id}
                  </text>
                  <text
                    x={node.x + node.width - 12}
                    y={node.y + 21}
                    text-anchor="end"
                    fill={if node.polish_state == "needs_polish", do: "#7A4C08", else: "#135447"}
                    font-size="10"
                    font-weight="600"
                    font-family="Figtree, sans-serif"
                  >
                    {polish_short(node.polish_state)}
                  </text>
                  <text
                    x={node.x + 12}
                    y={node.y + 44}
                    fill="#132030"
                    font-size="13"
                    font-weight="600"
                    font-family="Figtree, sans-serif"
                  >
                    {truncate(node.name, 24)}
                  </text>
                  <text
                    x={node.x + 12}
                    y={node.y + 62}
                    fill="#647384"
                    font-size="10.5"
                    font-family="JetBrains Mono, monospace"
                  >
                    {truncate(node.route_pattern || node.slug, 28)}
                  </text>
                  <text
                    x={node.x + 12}
                    y={node.y + 79}
                    fill="#5A6878"
                    font-size="10"
                    font-family="JetBrains Mono, monospace"
                  >
                    {"in #{node.inbound_count} · out #{node.outbound_count} · #{node.shared_journey_count}j"}
                  </text>
                </g>
              </svg>
            </div>
          <% end %>
        </div>

        <aside
          id="map-inspector-panel"
          aria-label="Selection inspector"
          class="flex flex-col border-t border-hairline bg-white p-4 sm:p-5 lg:overflow-y-auto lg:border-l lg:border-t-0"
        >
          <%= cond do %>
            <% @selected_neighborhood != nil and @selected_neighborhood.surface != nil -> %>
              <.surface_map_inspector
                workspace={@workspace}
                surface={@selected_neighborhood.surface}
                record={Map.get(@surfaces_by_id, @selected_neighborhood.surface.screen_id)}
                neighborhood={@selected_neighborhood}
                blast_radius={@selected_blast_radius}
              />
            <% @selected_edge != nil -> %>
              <.edge_map_inspector
                workspace={@workspace}
                edge={@selected_edge}
                nodes_by_id={@graph.nodes_by_id}
              />
            <% true -> %>
              <div class="space-y-4">
                <div>
                  <p class="font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
                    Workspace Connectivity
                  </p>
                  <h2 class="mt-1 font-display text-[16px] font-semibold text-ink">
                    Select a screen or seam
                  </h2>
                  <p class="mt-1 text-[12.5px] leading-relaxed text-muted">
                    Click any screen node to inspect its incoming/outgoing neighbors and journey
                    blast radius, or click a transition line to inspect its CTA and context handoff.
                  </p>
                </div>

                <dl class="grid grid-cols-2 gap-2 text-[12px]">
                  <div class="rounded-control border border-hairline bg-canvas p-2.5">
                    <dt class="text-muted">Surfaces</dt>
                    <dd class="mt-0.5 font-mono text-[16px] font-semibold text-ink">
                      {@map_layout.stats.total_surfaces}
                    </dd>
                  </div>
                  <div class="rounded-control border border-hairline bg-canvas p-2.5">
                    <dt class="text-muted">Connections</dt>
                    <dd class="mt-0.5 font-mono text-[16px] font-semibold text-ink">
                      {@map_layout.stats.total_edges}
                    </dd>
                  </div>
                  <div class="rounded-control border border-hairline bg-canvas p-2.5">
                    <dt class="text-muted">Cross-repo seams</dt>
                    <dd class="mt-0.5 font-mono text-[16px] font-semibold text-pine-fg">
                      {@map_layout.stats.cross_repo_count}
                    </dd>
                  </div>
                  <div class="rounded-control border border-hairline bg-canvas p-2.5">
                    <dt class="text-muted">Context-loss risks</dt>
                    <dd class="mt-0.5 font-mono text-[16px] font-semibold text-error-fg">
                      {@map_layout.stats.context_loss_count}
                    </dd>
                  </div>
                </dl>

                <div class="space-y-1.5 border-t border-hairline pt-3 text-[12px] text-muted">
                  <p class="font-semibold text-ink-2">Legend</p>
                  <p>— Solid line: in-app navigation</p>
                  <p>- - Dashed pine: cross-repository seam</p>
                  <p>··· Dotted amber: external channel (Email / Stripe / OAuth)</p>
                </div>
              </div>
          <% end %>
        </aside>
      </div>
    </section>
    """
  end

  defp surface_map_inspector(assigns) do
    ~H"""
    <div id="surface-map-inspector" class="space-y-4">
      <div class="flex items-start justify-between gap-2">
        <div class="min-w-0">
          <span class="font-mono text-[11px] font-semibold text-pine-fg">{@surface.screen_id}</span>
          <h2 class="truncate font-display text-[17px] font-semibold text-ink">{@surface.name}</h2>
          <p class="truncate font-mono text-[11.5px] text-muted">
            {@surface.repository || "unassigned"} · {@surface.route_pattern || @surface.slug}
          </p>
        </div>
        <button
          type="button"
          phx-click="clear_map_selection"
          class="rounded-control px-2 py-1 text-[11.5px] font-medium text-muted hover:bg-surface hover:text-ink"
        >
          Clear
        </button>
      </div>

      <div
        :if={@blast_radius}
        class="rounded-control border border-pine-border bg-pine-bg/60 p-3 text-[12px]"
      >
        <p class="font-semibold text-pine-fg">
          Blast radius: {length(@blast_radius.affected_journeys)}
          {if length(@blast_radius.affected_journeys) == 1, do: "journey", else: "journeys"}
          <span :if={@blast_radius.multi_repo?}> · Multi-repo seam</span>
        </p>
        <div :if={@blast_radius.affected_journeys != []} class="mt-2 flex flex-wrap gap-1.5">
          <.link
            :for={jid <- @blast_radius.affected_journeys}
            patch={"/workspaces/#{@workspace.id}/journeys/#{jid}?surface=#{@surface.screen_id}"}
            class="rounded-pill border border-pine-border bg-white px-2 py-0.5 font-mono text-[11px] font-semibold text-pine-fg hover:bg-pine hover:text-white"
          >
            {jid}
          </.link>
        </div>
      </div>

      <div class="space-y-2">
        <h3 class="font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
          Arriving from ({length(@neighborhood.upstream_edges)})
        </h3>
        <p :if={@neighborhood.upstream_edges == []} class="text-[12px] text-muted">
          Entry screen (no upstream connections).
        </p>
        <ul :if={@neighborhood.upstream_edges != []} class="space-y-1.5 text-[12px]">
          <li
            :for={edge <- @neighborhood.upstream_edges}
            class="flex items-center justify-between gap-2 rounded-control border border-border bg-canvas px-2.5 py-1.5"
          >
            <button
              type="button"
              phx-click="select_map_surface"
              phx-value-surface_id={edge.from_surface_id}
              class="truncate font-mono font-semibold text-pine-fg hover:underline"
            >
              ← {edge.from_surface_id}
            </button>
            <span class="truncate text-muted">{edge.trigger_cta || edge.kind}</span>
          </li>
        </ul>
      </div>

      <div class="space-y-2">
        <h3 class="font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
          Continuing to ({length(@neighborhood.downstream_edges)})
        </h3>
        <p :if={@neighborhood.downstream_edges == []} class="text-[12px] text-muted">
          No outgoing connections recorded.
        </p>
        <ul :if={@neighborhood.downstream_edges != []} class="space-y-1.5 text-[12px]">
          <li
            :for={edge <- @neighborhood.downstream_edges}
            class="flex items-center justify-between gap-2 rounded-control border border-border bg-canvas px-2.5 py-1.5"
          >
            <button
              type="button"
              phx-click="select_map_edge"
              phx-value-edge_key={edge.edge_key}
              class="truncate font-mono font-semibold text-ink hover:text-pine-fg hover:underline"
            >
              → {edge.to_surface_id || "exit"}
            </button>
            <span class="truncate text-muted">{edge.trigger_cta || edge.kind}</span>
          </li>
        </ul>
      </div>

      <div
        :if={@record && @record.promises_json != []}
        class="space-y-1.5 border-t border-border pt-3"
      >
        <h3 class="font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
          Promises
        </h3>
        <ul class="list-disc space-y-1 pl-4 text-[12px] text-ink-2">
          <li :for={promise <- @record.promises_json}>{promise}</li>
        </ul>
      </div>
    </div>
    """
  end

  defp edge_map_inspector(assigns) do
    from_node = Map.get(assigns.nodes_by_id, assigns.edge.from_surface_id)
    to_node = Map.get(assigns.nodes_by_id, assigns.edge.to_surface_id)

    assigns =
      assigns
      |> assign(:from_node, from_node)
      |> assign(:to_node, to_node)

    ~H"""
    <div id="edge-map-inspector" class="space-y-4">
      <div class="flex items-start justify-between gap-2">
        <div>
          <span class="rounded-badge bg-pine-bg px-1.5 py-0.5 font-mono text-[10.5px] font-semibold text-pine-fg">
            {@edge.kind}
          </span>
          <h2 class="mt-1 font-display text-[16px] font-semibold text-ink">
            {(@from_node && @from_node.name) || @edge.from_surface_id} → {(@to_node && @to_node.name) ||
              @edge.to_surface_id || "Exit"}
          </h2>
          <p :if={@edge.trigger_cta} class="mt-0.5 text-[12.5px] text-ink-2">
            CTA: <b class="font-semibold">"{@edge.trigger_cta}"</b>
          </p>
        </div>
        <button
          type="button"
          phx-click="clear_map_selection"
          class="rounded-control px-2 py-1 text-[11.5px] font-medium text-muted hover:bg-surface hover:text-ink"
        >
          Clear
        </button>
      </div>

      <div
        :if={@edge.context_lost != []}
        class="rounded-control border border-error-border bg-error-bg p-3 text-[12px]"
      >
        <p class="font-semibold text-error-fg">Context lost across seam</p>
        <div class="mt-1.5 flex flex-wrap gap-1">
          <span
            :for={fact <- @edge.context_lost}
            class="rounded-badge bg-white px-1.5 py-0.5 font-mono text-[11px] font-semibold text-error-fg"
          >
            {fact}
          </span>
        </div>
      </div>

      <div class="grid grid-cols-2 gap-2 text-[12px]">
        <div class="rounded-control border border-border bg-canvas p-2.5">
          <p class="font-mono text-[10.5px] font-semibold uppercase text-muted">Established</p>
          <p :if={@edge.context_established == []} class="mt-1 text-muted">None listed</p>
          <ul
            :if={@edge.context_established != []}
            class="mt-1 space-y-0.5 font-mono text-[11px] text-ink-2"
          >
            <li :for={fact <- @edge.context_established}>{fact}</li>
          </ul>
        </div>
        <div class="rounded-control border border-border bg-canvas p-2.5">
          <p class="font-mono text-[10.5px] font-semibold uppercase text-muted">Required</p>
          <p :if={@edge.context_required == []} class="mt-1 text-muted">None listed</p>
          <ul
            :if={@edge.context_required != []}
            class="mt-1 space-y-0.5 font-mono text-[11px] text-ink-2"
          >
            <li :for={fact <- @edge.context_required}>{fact}</li>
          </ul>
        </div>
      </div>

      <div :if={@edge.citations != []} class="space-y-1 border-t border-border pt-3">
        <p class="font-mono text-[10.5px] font-semibold uppercase text-muted">Code citations</p>
        <ul class="space-y-1 font-mono text-[11px] text-pine-fg">
          <li :for={cite <- @edge.citations} class="break-all">{cite}</li>
        </ul>
      </div>

      <div :if={@edge.journey_id} class="border-t border-border pt-3">
        <.link
          patch={"/workspaces/#{@workspace.id}/journeys/#{@edge.journey_id}?edge=#{@edge.edge_key}"}
          class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[12px] font-semibold text-ink hover:bg-surface"
        >
          Inspect in {@edge.journey_id} →
        </.link>
      </div>
    </div>
    """
  end

  # --- View 3: Journeys Table ---------------------------------------------

  attr :workspace, :map, required: true
  attr :journeys, :list, default: []
  attr :filter, :string, default: "all"
  attr :counts, :map, default: %{}
  attr :connections_by_journey, :map, default: %{}

  def table_view(assigns) do
    pills = [
      {"all", "All"},
      {"live_mixed", "Live & mixed"},
      {"needs_polish", "Needs polish"},
      {"cross_repo", "Cross-repo seams"}
    ]

    assigns = assign(assigns, :pills, pills)

    ~H"""
    <section id="journeys-table-section" class="space-y-4">
      <div class="flex flex-wrap items-center gap-1.5" role="group" aria-label="Journey table filters">
        <button
          :for={{key, label} <- @pills}
          type="button"
          phx-click="select_filter"
          phx-value-filter={key}
          aria-pressed={to_string(@filter == key)}
          class={[
            "inline-flex min-h-[40px] cursor-pointer items-center gap-1.5 rounded-pill border px-3 text-[12px] font-semibold transition-colors md:h-7 md:min-h-0",
            @filter == key && "border-pine-border bg-pine-bg text-pine-fg",
            @filter != key && "border-hairline-med bg-white text-ink-2 hover:bg-surface"
          ]}
        >
          <span>{label}</span>
          <span class="font-mono text-[11px] opacity-80">{Map.get(@counts, key, 0) || 0}</span>
        </button>
      </div>

      <div class="max-w-full overflow-x-auto border-y border-hairline bg-white">
        <table data-journeys-table class="w-full border-collapse text-left text-[13px]">
          <thead>
            <tr class="border-b border-hairline bg-canvas text-[11.5px] font-semibold uppercase tracking-wide text-muted">
              <th class="px-3 py-2.5 sm:px-4">Journey</th>
              <th class="px-3 py-2.5 sm:px-4">Steps &amp; Seams</th>
              <th class="px-3 py-2.5 sm:px-4">Polish</th>
              <th class="px-3 py-2.5 text-right sm:px-4">Actions</th>
            </tr>
          </thead>
          <tbody class="divide-y divide-hairline">
            <tr :if={@journeys == []}>
              <td colspan="4" class="px-4 py-8 text-center text-muted">
                No journeys match the current filter.
              </td>
            </tr>
            <tr :for={journey <- @journeys} class="hover:bg-canvas/60">
              <td class="px-3 py-3 sm:px-4">
                <div class="flex flex-wrap items-center gap-2">
                  <span class="font-mono text-[11.5px] font-semibold text-muted">
                    {journey.journey_id}
                  </span>
                  <.link
                    patch={~p"/workspaces/#{@workspace.id}/journeys/#{journey.journey_id}"}
                    class="font-semibold text-ink hover:text-pine-fg hover:underline"
                  >
                    {journey.title}
                  </.link>
                  <.status_pill status={journey.status} />
                </div>
                <p :if={journey.actor} class="mt-0.5 text-[12px] text-muted">{journey.actor}</p>
              </td>
              <td class="px-3 py-3 font-mono text-[12px] text-ink-2 sm:px-4">
                <span>{journey.step_count} steps</span>
                <span
                  :if={journey.seam_count > 0}
                  class="ml-2 rounded-pill border border-pine-border bg-pine-bg px-2 py-0.5 font-sans text-[11px] font-semibold text-pine-fg"
                >
                  {journey.seam_count} {if journey.seam_count == 1, do: "seam", else: "seams"}
                </span>
              </td>
              <td class="px-3 py-3 text-[12px] sm:px-4">
                <%= if journey.needs_polish_count > 0 do %>
                  <span class="rounded-pill border border-caution-border bg-caution-bg px-2 py-0.5 font-semibold text-caution-fg">
                    {journey.needs_polish_count} need polish
                  </span>
                <% else %>
                  <span class="text-muted">Clear</span>
                <% end %>
              </td>
              <td class="px-3 py-3 text-right sm:px-4">
                <.link
                  patch={~p"/workspaces/#{@workspace.id}/journeys/#{journey.journey_id}"}
                  class="inline-flex min-h-[40px] items-center font-semibold text-pine-fg hover:underline md:min-h-0"
                >
                  Open →
                </.link>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </section>
    """
  end

  # --- Tab 2: Canonical Surfaces Registry ---------------------------------

  attr :workspace, :map, required: true
  attr :surfaces, :list, default: []
  attr :filter, :string, default: "all"
  attr :counts, :map, default: %{}
  attr :graph, :map, required: true

  def surfaces_registry_view(assigns) do
    pills = [
      {"all", "All"},
      {"needs_polish", "Needs polish"},
      {"live", "Live"},
      {"merged", "Merged"},
      {"planned", "Planned"}
    ]

    assigns = assign(assigns, :pills, pills)

    ~H"""
    <section id="canonical-surfaces-registry" class="space-y-4">
      <div class="flex flex-wrap items-center gap-1.5" role="group" aria-label="Surface filters">
        <button
          :for={{key, label} <- @pills}
          type="button"
          phx-click="select_filter"
          phx-value-filter={key}
          aria-pressed={to_string(@filter == key)}
          class={[
            "inline-flex min-h-[40px] cursor-pointer items-center gap-1.5 rounded-pill border px-3 text-[12px] font-semibold transition-colors md:h-7 md:min-h-0",
            @filter == key && "border-pine-border bg-pine-bg text-pine-fg",
            @filter != key && "border-hairline-med bg-white text-ink-2 hover:bg-surface"
          ]}
        >
          <span>{label}</span>
          <span class="font-mono text-[11px] opacity-80">{Map.get(@counts, key, 0) || 0}</span>
        </button>
      </div>

      <div class="max-w-full overflow-x-auto border-y border-hairline bg-white">
        <table data-surfaces-table class="w-full border-collapse text-left text-[13px]">
          <thead>
            <tr class="border-b border-hairline bg-canvas text-[11.5px] font-semibold uppercase tracking-wide text-muted">
              <th class="px-3 py-2.5 sm:px-4">Surface</th>
              <th class="px-3 py-2.5 sm:px-4">Repository &amp; Route</th>
              <th class="px-3 py-2.5 sm:px-4">Connections</th>
              <th class="px-3 py-2.5 sm:px-4">Shared by Journeys</th>
              <th class="px-3 py-2.5 sm:px-4">Polish</th>
            </tr>
          </thead>
          <tbody class="divide-y divide-hairline">
            <tr :if={@surfaces == []}>
              <td colspan="5" class="px-4 py-8 text-center text-muted">
                No canonical surfaces match the current filter.
              </td>
            </tr>
            <tr :for={surface <- @surfaces} class="hover:bg-canvas/60">
              <td class="px-3 py-3 sm:px-4">
                <div class="flex flex-wrap items-center gap-2">
                  <span class="font-mono text-[11.5px] font-semibold text-muted">
                    {surface.screen_id}
                  </span>
                  <span class="font-semibold text-ink">{surface.name}</span>
                  <.status_pill status={surface.implementation_status} />
                </div>
              </td>
              <td class="px-3 py-3 font-mono text-[12px] text-ink-2 sm:px-4">
                <span>{surface.repository || "—"}</span>
                <span :if={surface.route_pattern} class="ml-1.5 text-muted">
                  {shorten_route(surface.route_pattern)}
                </span>
              </td>
              <td class="px-3 py-3 sm:px-4">
                <button
                  type="button"
                  phx-click="inspect_surface_on_map"
                  phx-value-surface_id={surface.screen_id}
                  class="inline-flex min-h-[36px] cursor-pointer items-center gap-1 rounded-control border border-hairline-med bg-canvas px-2 py-0.5 font-mono text-[11.5px] font-medium text-pine-fg transition-colors hover:border-pine hover:bg-pine-bg md:min-h-0"
                >
                  <span>in {surface.inbound_count}</span>
                  <span>·</span>
                  <span>out {surface.outbound_count}</span>
                </button>
              </td>
              <td class="px-3 py-3 sm:px-4">
                <div class="flex flex-wrap gap-1">
                  <.link
                    :for={jid <- Map.get(@graph.shared_journeys_by_surface, surface.screen_id, [])}
                    patch={"/workspaces/#{@workspace.id}/journeys/#{jid}?surface=#{surface.screen_id}"}
                    class="rounded-pill border border-hairline-med bg-surface px-2 py-0.5 font-mono text-[11px] font-medium text-ink-2 hover:border-pine hover:text-pine-fg"
                  >
                    {jid}
                  </.link>
                  <span
                    :if={Map.get(@graph.shared_journeys_by_surface, surface.screen_id, []) == []}
                    class="text-[12px] text-muted"
                  >
                    Orphan
                  </span>
                </div>
              </td>
              <td class="px-3 py-3 sm:px-4">
                <.polish_pill polish={polish_atom(surface.polish_state)} />
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </section>
    """
  end

  # --- Stage 2 Detail Route Preview (expanded into 4-lens inspector in Stage 3) ---

  attr :workspace, :map, required: true
  attr :detail, :map, required: true
  attr :selection, :map, default: nil
  attr :connection, :map, default: nil

  def journey_detail_preview(assigns) do
    ~H"""
    <section id="journey-detail-preview" class="space-y-5">
      <div class="flex flex-wrap items-start justify-between gap-3 rounded-panel border border-border bg-white p-5">
        <div>
          <div class="flex items-center gap-2">
            <span class="rounded-badge bg-surface px-2 py-0.5 font-mono text-[11.5px] font-semibold text-ink-2">
              {@detail.record.journey_id}
            </span>
            <.status_pill status={@detail.record.status} />
          </div>
          <h2 class="mt-1.5 font-display text-[22px] font-semibold text-ink">
            {@detail.record.title}
          </h2>
          <p :if={@detail.record.actor} class="mt-1 text-[13px] text-muted">
            Actor: <b class="font-semibold text-ink-2">{@detail.record.actor}</b>
          </p>
        </div>
        <.link
          patch={"/workspaces/#{@workspace.id}/journeys?view=map&journey=#{@detail.record.journey_id}"}
          class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface"
        >
          Open in Connection Map
        </.link>
      </div>

      <p :if={@selection && @selection.feedback} role="status" class="text-[13px] text-muted">
        {if @selection.feedback == :surface_ambiguous,
          do: "This screen appears more than once. Showing the first step.",
          else: "The linked step could not be identified. Showing the first step."}
      </p>
      <div
        :if={@connection}
        class="rounded-control border border-pine-border bg-pine-bg p-4 text-[13px]"
      >
        <strong>{@connection.from_surface_id} → {@connection.to_surface_id || "Exit"}</strong>
        <span :if={@connection.trigger_cta}> · {@connection.trigger_cta}</span>
        <p :if={@connection.context_lost_json != []} class="mt-1 text-error-fg">
          Context lost: {Enum.join(@connection.context_lost_json, ", ")}
        </p>
      </div>
      <ol class="space-y-2.5">
        <li
          :for={{step, pos} <- Enum.with_index(@detail.steps, 1)}
          aria-current={if @selection && @selection.step == step, do: "step"}
          class={[
            "rounded-control border bg-white p-4",
            @selection && @selection.step == step && "border-pine ring-1 ring-pine-border",
            !(@selection && @selection.step == step) && "border-border"
          ]}
        >
          <div class="flex items-center justify-between gap-2">
            <div class="flex items-center gap-2">
              <span class="font-mono text-[11.5px] font-semibold text-muted">Step {pos}</span>
              <span class="font-mono text-[12px] font-semibold text-pine-fg">
                {step["screen_id"] || step["surface_id"]}
              </span>
            </div>
            <span :if={step["trigger_cta"]} class="text-[12px] text-muted">
              CTA: "{step["trigger_cta"]}"
            </span>
          </div>
        </li>
      </ol>
    </section>
    """
  end

  # --- Link Folder Modal --------------------------------------------------

  attr :root_input, :string, default: ""
  attr :has_custom_root?, :boolean, default: false
  attr :error, :string, default: nil

  def link_folder_modal(assigns) do
    ~H"""
    <div
      id="link-product-graph-modal"
      role="dialog"
      aria-modal="true"
      aria-labelledby="link-pg-title"
      class="fixed inset-0 z-40 flex items-center justify-center bg-dark/50 p-6 backdrop-blur-xs"
    >
      <div class="w-full max-w-lg rounded-panel border border-hairline-med bg-white p-5 shadow-2xl sm:p-6">
        <h2 id="link-pg-title" class="font-display text-[19px] font-semibold text-ink">
          Link Product Graph folder
        </h2>
        <p class="mt-1 text-[13px] text-muted">
          Point this workspace at a local folder containing <span class="font-mono">surfaces/</span>
          and <span class="font-mono">journeys/</span> JSON files.
        </p>

        <p
          :if={@error}
          role="alert"
          class="mt-3 border-l-[3px] border-l-error bg-error-bg px-3 py-2 text-[12.5px] font-medium text-error-fg"
        >
          {@error}
        </p>

        <form id="link-graph-root-form" phx-submit="save_graph_root" class="mt-4 space-y-4">
          <div>
            <label for="graph-root-path" class="mb-1 block text-[12.5px] font-semibold text-ink-2">
              Local directory path
            </label>
            <input
              id="graph-root-path"
              name="graph[root_path]"
              type="text"
              value={@root_input}
              placeholder="/path/to/workspace/product-graph"
              class="min-h-[40px] w-full rounded-control border border-input-border bg-white px-3 font-mono text-[12.5px] text-ink focus:border-pine focus:outline-none md:h-9 md:min-h-0"
            />
          </div>

          <div class="flex flex-wrap items-center justify-between gap-2 pt-2">
            <button
              :if={@has_custom_root?}
              type="button"
              phx-click="clear_graph_root"
              class="min-h-[40px] cursor-pointer text-[12.5px] font-medium text-error-fg hover:underline md:min-h-0"
            >
              Reset to default
            </button>
            <span :if={!@has_custom_root?}></span>
            <div class="flex items-center gap-2">
              <button
                type="button"
                phx-click="close_modal"
                class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface md:h-8 md:min-h-0"
              >
                Cancel
              </button>
              <button
                type="submit"
                class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover md:h-8 md:min-h-0"
              >
                Link &amp; index
              </button>
            </div>
          </div>
        </form>
      </div>
    </div>
    """
  end

  # --- Shared Small Badges & Helpers --------------------------------------

  attr :status, :string, default: "planned"

  defp status_pill(assigns) do
    ~H"""
    <span class={[
      "rounded-badge px-1.5 py-0.5 text-[10.5px] font-semibold capitalize",
      @status == "live" && "bg-pine-bg text-pine-fg",
      @status == "mixed" && "bg-caution-bg text-caution-fg",
      @status not in ["live", "mixed"] && "bg-surface text-muted"
    ]}>
      {@status}
    </span>
    """
  end

  attr :polish, :atom, default: :planned

  defp polish_pill(assigns) do
    label =
      case assigns.polish do
        :needs_polish -> "Needs polish"
        :polished -> "Polished"
        :in_refinement -> "In refinement"
        :not_needed -> "Not needed"
        _ -> "Planned"
      end

    assigns = assign(assigns, :label, label)

    ~H"""
    <span class={[
      "rounded-badge px-1.5 py-0.5 text-[10px] font-semibold",
      @polish == :needs_polish && "border border-caution-border bg-caution-bg text-caution-fg",
      @polish == :polished && "bg-pine-bg text-pine-fg",
      @polish not in [:needs_polish, :polished] && "bg-surface text-muted"
    ]}>
      {@label}
    </span>
    """
  end

  defp find_step_edge(connections, pos) do
    Enum.find(connections, fn c ->
      c.step_position == pos and c.kind != "branch_or_exit"
    end)
  end

  defp edge_dimmed?(nil, _key), do: false
  defp edge_dimmed?(highlighted, key), do: not MapSet.member?(highlighted, key)

  defp node_dimmed?(nil, _id), do: false
  defp node_dimmed?(highlighted, id), do: not MapSet.member?(highlighted, id)

  defp edge_stroke(edge, selected) do
    cond do
      selected && selected.edge_key == edge.edge_key -> "#132030"
      edge.has_context_loss? -> "#B42828"
      edge.kind == "cross_repo_seam" -> "#196456"
      edge.kind == "external_seam" -> "#C45B2C"
      edge.kind == "branch_or_exit" -> "#94A3B8"
      true -> "#758598"
    end
  end

  defp edge_dash("cross_repo_seam"), do: "6 4"
  defp edge_dash("external_seam"), do: "3 3"
  defp edge_dash("branch_or_exit"), do: "2 4"
  defp edge_dash(_), do: nil

  defp edge_marker("cross_repo_seam"), do: "url(#arrow-seam)"
  defp edge_marker("external_seam"), do: "url(#arrow-external)"
  defp edge_marker(_), do: "url(#arrow-in-app)"

  defp edge_label(edge) do
    base =
      cond do
        edge.kind == "external_seam" and is_binary(edge.channel) ->
          String.capitalize(edge.channel)

        is_binary(edge.trigger_cta) and edge.trigger_cta != "" ->
          truncate(edge.trigger_cta, 22)

        edge.kind == "cross_repo_seam" ->
          "cross-repo"

        true ->
          nil
      end

    cond do
      is_binary(base) and edge.has_context_loss? -> "⚠ " <> base
      edge.has_context_loss? -> "⚠ context lost"
      true -> base
    end
  end

  defp node_stroke(node, selected_id) do
    cond do
      node.screen_id == selected_id -> "#196456"
      node.polish_state == "needs_polish" -> "#E5D49A"
      true -> "#C5D0DE"
    end
  end

  defp polish_short("needs_polish"), do: "Polish"
  defp polish_short("polished"), do: "Clean"
  defp polish_short("in_refinement"), do: "Refining"
  defp polish_short(_), do: "Planned"

  defp polish_atom("needs_polish"), do: :needs_polish
  defp polish_atom("polished"), do: :polished
  defp polish_atom("in_refinement"), do: :in_refinement
  defp polish_atom("not_needed"), do: :not_needed
  defp polish_atom(_), do: :planned

  defp shorten_route(route) when is_binary(route) do
    route
    |> String.replace("/orgs/:org_id/workspaces/:workspace_id", "/…")
    |> String.replace("/workspaces/:workspace_id", "/…")
  end

  defp shorten_route(_), do: ""

  defp truncate(str, max) when is_binary(str) do
    if String.length(str) <= max, do: str, else: String.slice(str, 0, max - 1) <> "…"
  end

  defp truncate(_, _), do: ""
end
