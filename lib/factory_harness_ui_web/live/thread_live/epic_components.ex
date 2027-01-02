defmodule FactoryHarnessUiWeb.ThreadLive.EpicComponents do
  @moduledoc """
  Pure Tailwind v4 components for Lightweight Epics, Status Board, Interactive
  Multi-Hop Lineage DAG & Inspector, In-Thread Epic Label Picker & Lineage
  Breadcrumb, and Design/Research → Epic + Multi-Spec Fan-Out Modal.
  """

  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUiWeb.ThreadLive.Helpers

  # --- Epics Index View (01-epics-index) ---

  attr :workspace, :map, required: true
  attr :epic_rollups, :list, default: []
  attr :filter, :string, default: "all"
  attr :primary_cta, :atom, required: true

  def epics_index_view(assigns) do
    filtered = filter_epic_rollups(assigns.epic_rollups, assigns.filter)
    needs_total = Enum.count(assigns.epic_rollups, &(&1.needs_you_count > 0))
    shipped_total = Enum.count(assigns.epic_rollups, &epic_shipped?/1)
    active_total = length(assigns.epic_rollups) - shipped_total

    total_cost =
      assigns.epic_rollups
      |> Enum.map(& &1.total_cost_usd)
      |> Enum.sum()

    assigns =
      assigns
      |> assign(:filtered, filtered)
      |> assign(:needs_total, needs_total)
      |> assign(:shipped_total, shipped_total)
      |> assign(:active_total, active_total)
      |> assign(:total_cost, total_cost)

    ~H"""
    <div id="epics-index-view" class="flex min-h-0 flex-1 flex-col bg-white">
      <header class="shrink-0 border-b border-hairline bg-white">
        <div class="flex h-[52px] items-center justify-between gap-3 px-4 sm:px-6">
          <div class="flex min-w-0 items-baseline gap-3">
            <h1 class="font-display text-[17.5px] font-semibold tracking-[-0.015em] text-ink">
              Epics
            </h1>
            <p class="hidden truncate text-[13px] text-muted md:block">
              Lightweight labels grouping Research, Design, and Spec threads with live lineage
            </p>
          </div>
          <div class="flex shrink-0 items-center gap-3">
            <span
              :if={@epic_rollups != []}
              class="hidden font-mono text-[12px] tabular-nums text-muted sm:inline"
            >
              {length(@epic_rollups)} {if length(@epic_rollups) == 1, do: "epic", else: "epics"} · {Helpers.format_cost(
                @total_cost
              )} total
            </span>
            <button
              id="new-epic-btn"
              type="button"
              phx-click="open_new_epic_modal"
              class={[
                "inline-flex min-h-[36px] cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control px-3.5 text-[12.5px] font-semibold transition-colors md:h-8 md:min-h-0",
                @primary_cta == :new_epic && "bg-cta text-white hover:bg-cta-hover",
                @primary_cta != :new_epic &&
                  "border border-hairline-med bg-white text-ink hover:bg-canvas"
              ]}
            >
              <.plus_icon />
              <span>New epic</span>
            </button>
          </div>
        </div>

        <div
          :if={@epic_rollups != []}
          class="flex h-[42px] items-center justify-between gap-4 border-t border-hairline bg-canvas/45 px-4 text-[12.5px] sm:px-6 md:h-[40px]"
        >
          <div
            role="tablist"
            aria-label="Filter epics"
            class="no-scrollbar flex h-full min-w-0 items-center gap-4 overflow-x-auto whitespace-nowrap"
          >
            <button
              :for={
                {key, label, count} <- [
                  {"all", "All", length(@epic_rollups)},
                  {"needs_you", "Needs you", @needs_total},
                  {"active", "Active", @active_total},
                  {"shipped", "Shipped", @shipped_total}
                ]
              }
              id={"epics-filter-#{key}"}
              type="button"
              role="tab"
              phx-click="set_epics_filter"
              phx-value-filter={key}
              aria-selected={to_string(@filter == key)}
              class={[
                "flex h-full shrink-0 cursor-pointer items-center gap-1.5 border-b-2 transition-colors",
                @filter == key && "border-pine font-semibold text-pine-fg",
                @filter != key && "border-transparent font-medium text-muted hover:text-ink"
              ]}
            >
              <span>{label}</span>
              <span class={[
                "font-mono text-[11px]",
                (key == "needs_you" and count > 0) &&
                  "rounded-pill bg-caution-bg px-1.5 font-semibold text-caution-fg",
                not (key == "needs_you" and count > 0) && "text-muted"
              ]}>
                {count}
              </span>
            </button>
          </div>

          <div class="hidden items-center gap-4 text-[11.5px] text-muted min-[1180px]:flex">
            <span class="inline-flex items-center gap-1.5">
              <span class="h-2 w-2 rounded-pill bg-pine"></span>Merged
            </span>
            <span class="inline-flex items-center gap-1.5">
              <span class="h-2 w-2 rounded-pill bg-pine-border"></span>PR open
            </span>
            <span class="inline-flex items-center gap-1.5">
              <span class="h-2 w-2 rounded-pill bg-ink-2"></span>Working
            </span>
            <span class="inline-flex items-center gap-1.5">
              <span class="h-2 w-2 rounded-pill bg-waypoint"></span>Needs you
            </span>
            <span class="inline-flex items-center gap-1.5">
              <span class="h-2 w-2 rounded-pill bg-[#9CA3AF]"></span>Draft
            </span>
          </div>
        </div>
      </header>

      <div class="min-h-0 flex-1 overflow-y-auto">
        <%= if @epic_rollups == [] do %>
          <div class="px-4 py-8 sm:px-6 sm:py-10">
            <div class="max-w-[560px] border-l-[3px] border-l-pine bg-canvas/55 py-5 pl-5 pr-4">
              <p class="font-mono text-[11px] font-semibold uppercase tracking-wide text-pine-fg">
                Lightweight labels · Zero ticket bloat
              </p>
              <h2 class="mt-1.5 font-display text-[20px] font-semibold text-ink">
                No epics in {@workspace.name} yet
              </h2>
              <p class="mt-1.5 text-[13.5px] leading-[1.55] text-ink-2">
                An epic is just a lightweight label on related Research, Design, and Spec threads. Group threads to track delivery status and trace multi-hop provenance across your workspace.
              </p>
              <button
                id="new-epic-empty-btn"
                type="button"
                phx-click="open_new_epic_modal"
                class="mt-4 inline-flex min-h-[36px] cursor-pointer items-center gap-1.5 rounded-control border border-hairline-med bg-white px-3.5 text-[12.5px] font-semibold text-ink hover:bg-canvas md:h-8 md:min-h-0"
              >
                <.plus_icon />
                <span>Create first epic</span>
              </button>
            </div>
          </div>
        <% else %>
          <%= if @filtered == [] do %>
            <div class="px-4 py-8 sm:px-6">
              <div class="max-w-[460px] border-l-[3px] border-l-border-strong bg-canvas/55 py-4 pl-4 pr-3">
                <p class="text-[14px] font-semibold text-ink">No epics match this filter</p>
                <button
                  type="button"
                  phx-click="set_epics_filter"
                  phx-value-filter="all"
                  class="mt-2.5 inline-flex min-h-[36px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-canvas md:h-8 md:min-h-0"
                >
                  Show all epics
                </button>
              </div>
            </div>
          <% else %>
            <div class="w-full divide-y divide-hairline">
              <article
                :for={r <- @filtered}
                id={"epic-card-#{r.epic.slug}"}
                aria-label={"#{r.epic.title} epic"}
                class={[
                  "flex flex-wrap items-center justify-between gap-3 border-l-[3px] px-4 py-4 transition-colors hover:bg-canvas/75 sm:gap-4 sm:px-6",
                  r.needs_you_count > 0 && "border-l-waypoint",
                  (r.needs_you_count == 0 and epic_shipped?(r)) &&
                    "border-l-border-strong bg-canvas/35",
                  (r.needs_you_count == 0 and not epic_shipped?(r)) && "border-l-pine bg-white"
                ]}
              >
                <div class="min-w-0 flex-1">
                  <div class="flex flex-wrap items-center gap-2">
                    <.link
                      patch={~p"/workspaces/#{@workspace.id}/epics/#{r.epic.slug}"}
                      class="font-display text-[16px] font-semibold text-ink hover:text-pine-fg"
                    >
                      {r.epic.title}
                    </.link>
                    <span class="rounded-badge bg-pine-bg px-1.5 py-0.5 font-mono text-[11px] font-medium text-pine-fg">
                      epic: {r.epic.slug}
                    </span>
                    <span
                      :if={r.needs_you_count > 0}
                      class="rounded-pill bg-caution-bg px-2 py-0.5 text-[11px] font-semibold text-caution-fg"
                    >
                      Needs you · {r.needs_you_count}
                    </span>
                    <span
                      :if={epic_shipped?(r)}
                      class="rounded-pill bg-pine-bg px-2 py-0.5 text-[11px] font-semibold text-pine-fg"
                    >
                      Shipped
                    </span>
                  </div>
                  <p
                    :if={is_binary(r.epic.goal) and String.trim(r.epic.goal) != ""}
                    class="mt-1 max-w-[84ch] text-[13.5px] leading-[1.55] text-ink-2"
                  >
                    {r.epic.goal}
                  </p>
                  <div class="mt-2.5 flex flex-wrap items-center gap-x-3 gap-y-1.5 text-[12px]">
                    <div class="w-32 shrink-0 sm:w-36">
                      <.status_progress_bar rollup={r} />
                    </div>
                    <span class="font-semibold text-ink">
                      {r.specs_merged_count} of {r.specs_total_count} specs merged
                    </span>
                    <span :if={r.lane_counts.pr_open > 0} class="text-ink-2">
                      {r.lane_counts.pr_open} PR open
                    </span>
                    <span :if={r.lane_counts.working > 0} class="text-ink-2">
                      {r.lane_counts.working} working
                    </span>
                    <span :if={r.lane_counts.needs_you > 0} class="font-semibold text-caution-fg">
                      {r.lane_counts.needs_you} needs you
                    </span>
                    <span class="font-mono text-muted">{thread_mix_summary(r)}</span>
                    <span class="font-mono font-semibold tabular-nums text-ink-2">
                      {Helpers.format_cost(r.total_cost_usd)}
                    </span>
                  </div>
                </div>

                <div class="flex shrink-0 items-center gap-1.5">
                  <.link
                    patch={~p"/workspaces/#{@workspace.id}/epics/#{r.epic.slug}?tab=status"}
                    class="inline-flex min-h-[36px] items-center rounded-control border border-hairline-med bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-canvas md:h-8 md:min-h-0"
                  >
                    By status
                  </.link>
                  <.link
                    patch={~p"/workspaces/#{@workspace.id}/epics/#{r.epic.slug}?tab=lineage"}
                    class="hidden h-8 items-center gap-1 rounded-control px-2.5 text-[12.5px] font-semibold text-pine-fg hover:bg-pine-bg/60 md:inline-flex"
                  >
                    <span>Lineage</span>
                    <span aria-hidden="true">→</span>
                  </.link>
                </div>
              </article>
            </div>
          <% end %>
        <% end %>
      </div>
    </div>
    """
  end

  # --- Single Epic View (02-status, 03-lineage, 04-selected, plus List tab) ---

  attr :workspace, :map, required: true
  attr :epic_view, :map, required: true
  attr :tab, :atom, default: :status
  attr :selected_node_id, :integer, default: nil
  attr :editing_goal?, :boolean, default: false
  attr :goal_input, :string, default: ""
  attr :attach_menu_open?, :boolean, default: false
  attr :unassigned_threads, :list, default: []
  attr :primary_cta, :atom, required: true

  def epic_detail_view(assigns) do
    epic = assigns.epic_view.epic
    rollup = assigns.epic_view.rollup
    graph = assigns.epic_view.graph

    selected_node =
      if assigns.tab == :lineage and not is_nil(assigns.selected_node_id) do
        Enum.find(graph.nodes, &(&1.id == assigns.selected_node_id))
      else
        nil
      end

    active_path_ids =
      if selected_node do
        MapSet.new([
          selected_node.id | selected_node.ancestor_ids ++ selected_node.descendant_ids
        ])
      else
        nil
      end

    nodes_by_id = Map.new(graph.nodes, &{&1.id, &1})

    assigns =
      assigns
      |> assign(:epic, epic)
      |> assign(:rollup, rollup)
      |> assign(:graph, graph)
      |> assign(:selected_node, selected_node)
      |> assign(:active_path_ids, active_path_ids)
      |> assign(:nodes_by_id, nodes_by_id)

    ~H"""
    <div id="epic-detail-view" class="flex min-h-0 flex-1 overflow-hidden bg-white">
      <div class="flex min-h-0 min-w-0 flex-1 flex-col">
        <header class="@container shrink-0 border-b border-hairline bg-white">
          <!-- Row 1: Exact 52px header matching sidebar & right inspector -->
          <div class="flex h-[52px] items-center justify-between gap-2 px-4 sm:gap-3 sm:px-6">
            <div class="flex min-w-0 items-center gap-2">
              <.link
                patch={~p"/workspaces/#{@workspace.id}/epics"}
                class="hidden shrink-0 text-[13px] font-medium text-muted hover:text-ink @lg:inline"
              >
                Epics
              </.link>
              <span class="hidden text-muted @lg:inline" aria-hidden="true">/</span>
              <h1
                title={@epic.title}
                class="truncate font-display text-[17px] font-semibold tracking-[-0.015em] text-ink"
              >
                {@epic.title}
              </h1>
              <span
                title={@epic.slug}
                class="hidden max-w-40 shrink-0 truncate rounded-badge bg-pine-bg px-1.5 py-0.5 font-mono text-[11px] font-medium text-pine-fg @2xl:inline"
              >
                {@epic.slug}
              </span>
            </div>

            <div class="flex shrink-0 items-center gap-1.5">
              <!-- Attach existing unassigned thread -->
              <div class="relative">
                <button
                  id="attach-thread-toggle"
                  type="button"
                  phx-click="toggle_attach_thread_menu"
                  aria-expanded={to_string(@attach_menu_open?)}
                  aria-haspopup="dialog"
                  class="inline-flex min-h-[36px] cursor-pointer items-center gap-1 rounded-control border border-hairline-med bg-white px-2.5 text-[12.5px] font-medium text-ink-2 hover:bg-canvas hover:text-ink md:h-8 md:min-h-0"
                >
                  <span class="sm:hidden">Attach</span>
                  <span class="hidden sm:inline">Attach thread</span>
                </button>

                <div
                  :if={@attach_menu_open?}
                  id="attach-thread-popover"
                  role="dialog"
                  aria-label="Attach thread to epic"
                  class="absolute right-0 top-10 z-30 w-[264px] max-w-[calc(100vw-2rem)] rounded-panel border border-hairline-med bg-white p-2 shadow-[0_12px_32px_rgba(19,32,48,0.16)] md:top-9 md:w-[280px]"
                >
                  <p class="px-2 py-1 font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
                    Unassigned threads
                  </p>
                  <%= if @unassigned_threads == [] do %>
                    <p class="px-2 py-2 text-[12.5px] text-muted">
                      All threads in this workspace already belong to an epic.
                    </p>
                  <% else %>
                    <ul class="max-h-56 space-y-0.5 overflow-y-auto text-[12.5px]">
                      <li :for={t <- @unassigned_threads}>
                        <button
                          id={"attach-thread-option-#{t.id}"}
                          type="button"
                          phx-click="attach_thread_to_epic"
                          phx-value-thread_id={t.id}
                          class="flex min-h-[36px] w-full cursor-pointer items-center justify-between gap-2 rounded-control px-2 py-1.5 text-left hover:bg-canvas md:min-h-0"
                        >
                          <span class="truncate font-mono text-ink">
                            <.prefixed_member_slug thread={t} compact?={true} />
                          </span>
                        </button>
                      </li>
                    </ul>
                  <% end %>
                </div>
              </div>

              <button
                id="epic-add-spec-btn"
                type="button"
                phx-click="start_new_spec_in_epic"
                class={[
                  "inline-flex min-h-[36px] cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control px-3 text-[12.5px] font-semibold transition-colors md:h-8 md:min-h-0",
                  @primary_cta == :epic_add_spec && "bg-cta text-white hover:bg-cta-hover",
                  @primary_cta != :epic_add_spec &&
                    "border border-hairline-med bg-white text-ink hover:bg-canvas"
                ]}
              >
                <.plus_icon />
                <span class="sm:hidden">Add spec</span>
                <span class="hidden sm:inline">Add spec to epic</span>
              </button>
            </div>
          </div>

          <!-- Row 2: Exact 40px underline tabs + inline progress rollup -->
          <div class="flex h-[42px] items-center justify-between gap-4 border-t border-hairline bg-canvas/45 px-4 text-[12.5px] sm:px-6 md:h-[40px]">
            <div
              role="tablist"
              aria-label="Epic view mode"
              class="flex h-full shrink-0 items-center gap-4 whitespace-nowrap"
            >
              <button
                id="epic-tab-status"
                type="button"
                role="tab"
                phx-click="set_epic_tab"
                phx-value-tab="status"
                aria-selected={to_string(@tab == :status)}
                class={[
                  "flex h-full cursor-pointer items-center border-b-2 transition-colors",
                  @tab == :status && "border-pine font-semibold text-pine-fg",
                  @tab != :status && "border-transparent font-medium text-muted hover:text-ink"
                ]}
              >
                By status
              </button>
              <button
                id="epic-tab-lineage"
                type="button"
                role="tab"
                phx-click="set_epic_tab"
                phx-value-tab="lineage"
                aria-selected={to_string(@tab == :lineage)}
                class={[
                  "hidden h-full cursor-pointer items-center border-b-2 transition-colors md:flex",
                  @tab == :lineage && "border-pine font-semibold text-pine-fg",
                  @tab != :lineage && "border-transparent font-medium text-muted hover:text-ink"
                ]}
              >
                Lineage
              </button>
              <button
                id="epic-tab-list"
                type="button"
                role="tab"
                phx-click="set_epic_tab"
                phx-value-tab="list"
                aria-selected={to_string(@tab == :list)}
                class={[
                  "flex h-full cursor-pointer items-center border-b-2 transition-colors",
                  @tab == :list && "border-pine font-semibold text-pine-fg",
                  @tab != :list && "border-transparent font-medium text-muted hover:text-ink"
                ]}
              >
                List
              </button>
            </div>

            <div class="flex min-w-0 items-center gap-3">
              <div class={[
                "hidden w-28 shrink-0",
                if(@tab == :lineage, do: "@2xl:block", else: "@lg:block")
              ]}>
                <.status_progress_bar rollup={@rollup} />
              </div>
              <span class="shrink-0 whitespace-nowrap text-[12px] font-semibold text-ink sm:text-[12.5px]">
                {@rollup.specs_merged_count}/{@rollup.specs_total_count}
                <span class="hidden sm:inline">specs merged</span>
                <span class="sm:hidden">merged</span>
              </span>
              <span class={[
                "hidden truncate font-mono text-[11.5px] text-muted",
                if(@tab == :lineage, do: "@5xl:inline", else: "@3xl:inline")
              ]}>
                · {thread_mix_summary(@rollup)} ·
                <b class="font-semibold text-ink-2">
                  {Helpers.format_cost(@rollup.total_cost_usd)}
                </b>
              </span>
              <div
                :if={@tab == :lineage}
                class="hidden shrink-0 items-center gap-3 border-l border-hairline pl-3 text-[11.5px] text-muted @xl:flex"
              >
                <span class="inline-flex items-center gap-1 whitespace-nowrap">
                  <svg
                    class="h-2 w-4 shrink-0 text-pine"
                    viewBox="0 0 20 8"
                    fill="none"
                    stroke="currentColor"
                    stroke-width="1.8"
                    aria-hidden="true"
                  >
                    <path d="M1 4h18" />
                  </svg>
                  Derived
                </span>
                <span class="inline-flex items-center gap-1 whitespace-nowrap">
                  <svg
                    class="h-2 w-4 shrink-0 text-muted"
                    viewBox="0 0 20 8"
                    fill="none"
                    stroke="currentColor"
                    stroke-width="1.6"
                    stroke-dasharray="4 3"
                    aria-hidden="true"
                  >
                    <path d="M1 4h18" />
                  </svg>
                  Direct
                </span>
              </div>
            </div>
          </div>
        </header>

        <!-- Quiet 1-line inline editable goal strip -->
        <div class="shrink-0 border-b border-hairline bg-white px-4 py-2 text-[13px] sm:px-6">
          <%= if @editing_goal? do %>
            <form
              id="edit-epic-goal-form"
              phx-submit="save_epic_goal"
              class="flex flex-wrap items-center gap-2 sm:flex-nowrap"
            >
              <label for="epic-goal-edit-input" class="sr-only">Epic goal</label>
              <input
                id="epic-goal-edit-input"
                name="goal"
                type="text"
                value={@goal_input}
                placeholder="Add a 1-line goal for this epic…"
                class="h-9 min-w-0 flex-1 rounded-control border border-input-border bg-white px-3 text-[13px] text-ink transition-shadow focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15 md:h-8"
              />
              <button
                type="submit"
                phx-disable-with="Saving…"
                class="inline-flex h-9 cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3 text-[12px] font-semibold text-ink hover:bg-canvas disabled:cursor-wait disabled:opacity-60 md:h-8"
              >
                Save goal
              </button>
              <button
                type="button"
                phx-click="cancel_edit_epic_goal"
                class="inline-flex h-9 cursor-pointer items-center rounded-control px-2 text-[12px] text-muted hover:text-ink md:h-8"
              >
                Cancel
              </button>
            </form>
          <% else %>
            <div class="flex items-center justify-between gap-3">
              <p class="truncate text-ink-2">
                {if is_binary(@epic.goal) and String.trim(@epic.goal) != "",
                  do: @epic.goal,
                  else: "No 1-line goal set yet."}
              </p>
              <button
                id="edit-epic-goal-btn"
                type="button"
                phx-click="start_edit_epic_goal"
                class="shrink-0 cursor-pointer text-[12px] font-medium text-pine-fg hover:underline"
              >
                Edit goal
              </button>
            </div>
          <% end %>
        </div>

        <%= case @tab do %>
          <% :status -> %>
            <.epic_status_board workspace={@workspace} epic_view={@epic_view} />
          <% :lineage -> %>
            <.epic_lineage_canvas
              workspace={@workspace}
              graph={@graph}
              selected_node={@selected_node}
              active_path_ids={@active_path_ids}
            />
          <% :list -> %>
            <.epic_list_view workspace={@workspace} epic_view={@epic_view} />
        <% end %>
      </div>

      <!-- Right-Hand Lineage Inspector (desktop only, hidden on < 768px) -->
      <aside
        :if={@selected_node}
        id="lineage-inspector"
        aria-label="Lineage inspector"
        class="hidden w-[336px] shrink-0 flex-col border-l border-hairline bg-white md:flex min-[1400px]:w-[380px]"
      >
        <.lineage_inspector_body
          workspace={@workspace}
          epic={@epic}
          node={@selected_node}
          nodes_by_id={@nodes_by_id}
          items={@epic_view.items}
          primary_cta={@primary_cta}
        />
      </aside>
    </div>
    """
  end

  # --- Status Swimlanes Tab (Full-Width Open Linear-Style Grouped Rows) ---

  attr :workspace, :map, required: true
  attr :epic_view, :map, required: true

  defp epic_status_board(assigns) do
    lanes = [
      %{
        key: :needs_you,
        label: "Needs you",
        rail: "border-l-waypoint",
        badge: "bg-caution-bg text-caution-fg",
        heading: "text-caution-fg"
      },
      %{
        key: :working,
        label: "Working",
        rail: "border-l-ink-2",
        badge: "bg-surface text-ink",
        heading: "text-ink"
      },
      %{
        key: :pr_open,
        label: "PR open",
        rail: "border-l-pine-border",
        badge: "bg-pine-bg text-pine-fg",
        heading: "text-pine-fg"
      },
      %{
        key: :explore_draft,
        label: "Explore & Draft",
        rail: "border-l-border-strong",
        badge: "bg-canvas text-muted",
        heading: "text-ink-2"
      },
      %{
        key: :merged,
        label: "Merged",
        rail: "border-l-pine",
        badge: "bg-pine-bg text-pine-fg",
        heading: "text-pine-fg"
      }
    ]

    {populated_lanes, empty_lanes} =
      Enum.split_with(lanes, fn lane ->
        Map.get(assigns.epic_view.lanes, lane.key, []) != []
      end)

    assigns =
      assigns
      |> assign(:populated_lanes, populated_lanes)
      |> assign(:empty_lanes, empty_lanes)

    ~H"""
    <div id="epic-status-board" class="min-h-0 flex-1 overflow-y-auto px-4 py-4 sm:px-6">
      <%= if @populated_lanes == [] do %>
        <div class="max-w-[480px] border-l-[3px] border-l-pine bg-canvas/55 py-4 pl-4 pr-3">
          <p class="text-[14px] font-semibold text-ink">No threads attached to this epic yet</p>
          <p class="mt-1 text-[13px] leading-[1.5] text-ink-2">
            Attach an existing Research, Design, or Spec thread above, or add a new spec to start tracking delivery lanes.
          </p>
        </div>
      <% else %>
        <div class="space-y-5">
          <section
            :for={lane <- @populated_lanes}
            id={"epic-lane-#{lane.key}"}
            aria-label={lane.label}
          >
            <% lane_items = Map.get(@epic_view.lanes, lane.key, []) %>
            <div class="mb-2 flex items-center gap-2">
              <h2 class={["text-[11.5px] font-semibold uppercase tracking-wide", lane.heading]}>
                {lane.label}
              </h2>
              <span class={[
                "rounded-pill px-1.5 py-0.5 font-mono text-[11px] font-semibold leading-none",
                lane.badge
              ]}>
                {length(lane_items)}
              </span>
            </div>

            <div class="divide-y divide-hairline border-y border-hairline">
              <div
                :for={item <- lane_items}
                class={[
                  "flex flex-wrap items-center justify-between gap-2.5 border-l-[3px] py-2.5 pl-3.5 pr-3 transition-colors hover:bg-canvas/75 sm:gap-3 sm:pl-4",
                  lane.rail
                ]}
              >
                <.link
                  id={"status-card-#{item.thread.id}"}
                  patch={~p"/workspaces/#{@workspace.id}/threads/#{item.thread.id}"}
                  class="min-w-0 flex-1"
                >
                  <div class="flex flex-wrap items-center gap-2">
                    <.prefixed_member_slug thread={item.thread} />
                    <.item_status_pill item={item} />
                    <.member_proof_badge verification={item.latest_verification} />
                  </div>
                  <p
                    :if={item.stop_reason}
                    class="mt-1 max-w-[82ch] text-[12.5px] leading-snug text-ink-2"
                  >
                    {item.stop_reason}
                  </p>
                </.link>

                <div class="flex shrink-0 flex-wrap items-center gap-x-2.5 gap-y-1 font-mono text-[11.5px] text-muted">
                  <.member_pr_badge thread={item.thread} />
                  <span :if={item.parent_thread} class="hidden truncate md:inline">
                    ← {item.parent_thread.slug}
                  </span>
                  <span :if={item.spawned_count > 0} class="font-medium text-pine-fg">
                    ↳ {item.spawned_count} spawned
                  </span>
                  <span class="hidden sm:inline">{Helpers.repo_basename(item.thread.repo_path)}</span>
                  <span :if={item.cost_usd > 0} class="font-semibold tabular-nums text-ink-2">
                    {Helpers.format_cost(item.cost_usd)}
                  </span>
                  <.link
                    patch={~p"/workspaces/#{@workspace.id}/threads/#{item.thread.id}"}
                    class="font-sans text-[12px] font-semibold text-pine-fg hover:underline"
                  >
                    Open →
                  </.link>
                </div>
              </div>
            </div>
          </section>
        </div>
      <% end %>

      <div
        :if={@empty_lanes != []}
        id="epic-empty-lanes-summary"
        class="mt-5 flex flex-wrap items-center gap-x-2 gap-y-1.5 border-t border-hairline pt-3 text-[11.5px] text-muted"
      >
        <span class="font-medium">No threads in:</span>
        <span
          :for={lane <- @empty_lanes}
          id={"epic-lane-#{lane.key}"}
          data-empty-lane="true"
          class="inline-flex items-center gap-1 rounded-badge bg-canvas px-2 py-0.5 font-mono text-[11px] text-muted"
        >
          <span>{lane.label}</span>
          <span class="opacity-70">0</span>
        </span>
      </div>
    </div>
    """
  end

  # --- Lineage Graph Tab (SVG Bezier DAG + Positioned Tailwind Node Cards) ---

  attr :workspace, :map, required: true
  attr :graph, :map, required: true
  attr :selected_node, :map, default: nil
  attr :active_path_ids, :any, default: nil

  defp epic_lineage_canvas(assigns) do
    ~H"""
    <div
      id="epic-lineage-canvas"
      class="min-h-0 flex-1 overflow-auto bg-canvas bg-[radial-gradient(#D8DCE3_1px,transparent_1px)] [background-size:20px_20px] px-4 py-5 sm:px-6"
    >
      <!-- Calm mobile (< 768px) desktop-recommended notice with one-tap switch -->
      <div
        id="epic-lineage-mobile-notice"
        class="border-l-[3px] border-l-pine bg-white px-4 py-4 md:hidden"
      >
        <p class="font-mono text-[11px] font-semibold uppercase tracking-wide text-pine-fg">
          Best on desktop
        </p>
        <h2 class="mt-1 font-display text-[16px] font-semibold text-ink">
          Multi-hop Lineage DAG requires a wider screen
        </h2>
        <p class="mt-1 text-[13px] leading-[1.55] text-ink-2">
          Switch to a wider viewport to inspect the interactive provenance graph, or triage this epic cleanly on mobile using By status or List.
        </p>
        <div class="mt-3.5 flex flex-wrap items-center gap-2">
          <button
            id="epic-lineage-mobile-switch-status"
            type="button"
            phx-click="set_epic_tab"
            phx-value-tab="status"
            class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-pine-border bg-pine-bg px-3.5 text-[13px] font-semibold text-pine-fg hover:bg-pine-bg/80"
          >
            Switch to By status
          </button>
          <button
            type="button"
            phx-click="set_epic_tab"
            phx-value-tab="list"
            class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3.5 text-[13px] font-semibold text-ink hover:bg-canvas"
          >
            View as list
          </button>
        </div>
      </div>

      <div class="hidden md:block">
        <%= if @graph.nodes == [] do %>
          <div class="mx-auto mt-10 max-w-[460px] rounded-panel border border-hairline-med bg-white px-6 py-7 text-center">
            <p class="text-[14.5px] font-semibold text-ink">No threads in this epic yet</p>
            <p class="mt-1 text-[13px] text-muted">
              Add a spec or attach existing Research, Design, and Spec threads to visualize their multi-hop lineage.
            </p>
          </div>
        <% else %>
          <div class="mx-auto w-fit">
            <svg
              id="epic-lineage-svg"
              width={@graph.width}
              height={@graph.height}
              viewBox={"0 0 #{@graph.width} #{@graph.height}"}
              fill="none"
              class="block overflow-visible"
            >
              <defs>
                <marker
                  id="ep-arrow-pine"
                  viewBox="0 0 10 10"
                  refX="8"
                  refY="5"
                  markerWidth="6"
                  markerHeight="6"
                  orient="auto-start-reverse"
                >
                  <path
                    d="M1 2 8 5 1 8"
                    fill="none"
                    stroke="#196456"
                    stroke-width="1.9"
                    stroke-linecap="round"
                    stroke-linejoin="round"
                  />
                </marker>
                <marker
                  id="ep-arrow-muted"
                  viewBox="0 0 10 10"
                  refX="8"
                  refY="5"
                  markerWidth="6"
                  markerHeight="6"
                  orient="auto-start-reverse"
                >
                  <path
                    d="M1 2 8 5 1 8"
                    fill="none"
                    stroke="#5A6878"
                    stroke-width="1.7"
                    stroke-linecap="round"
                    stroke-linejoin="round"
                  />
                </marker>
                <marker
                  id="ep-arrow-dim"
                  viewBox="0 0 10 10"
                  refX="8"
                  refY="5"
                  markerWidth="5"
                  markerHeight="5"
                  orient="auto-start-reverse"
                >
                  <path
                    d="M1 2 8 5 1 8"
                    fill="none"
                    stroke="#CBD0D8"
                    stroke-width="1.5"
                    stroke-linecap="round"
                    stroke-linejoin="round"
                  />
                </marker>
              </defs>

              <!-- Column Stage Labels -->
              <text
                :for={{col, idx} <- Enum.with_index(@graph.columns, 1)}
                x={col.x}
                y="24"
                fill="#5A6878"
                font-family="JetBrains Mono, ui-monospace, monospace"
                font-size="11"
                font-weight="600"
              >
                {idx} · {String.upcase(col.label)} ({Enum.count(@graph.nodes, &(&1.col == idx - 1))})
              </text>

              <%= for edge <- @graph.edges do %>
                <% edge_active? =
                  is_nil(@active_path_ids) or
                    (MapSet.member?(@active_path_ids, edge.from_id) and
                       MapSet.member?(@active_path_ids, edge.to_id)) %>
                <% stroke_color =
                  cond do
                    not edge_active? -> "#CBD0D8"
                    not is_nil(@active_path_ids) -> "#196456"
                    edge.direct_handoff? -> "#5A6878"
                    true -> "#196456"
                  end %>
                <% stroke_width =
                  cond do
                    not edge_active? -> "1.4"
                    not is_nil(@active_path_ids) -> "2.5"
                    edge.direct_handoff? -> "1.6"
                    true -> "1.9"
                  end %>
                <% marker =
                  cond do
                    not edge_active? -> "url(#ep-arrow-dim)"
                    not is_nil(@active_path_ids) -> "url(#ep-arrow-pine)"
                    edge.direct_handoff? -> "url(#ep-arrow-muted)"
                    true -> "url(#ep-arrow-pine)"
                  end %>
                <path
                  data-edge-id={edge.id}
                  data-active={to_string(edge_active?)}
                  d={edge.path}
                  stroke={stroke_color}
                  stroke-width={stroke_width}
                  stroke-dasharray={if edge.direct_handoff?, do: "5 4", else: nil}
                  marker-end={marker}
                />
                <g :if={edge.direct_handoff? and edge_active?}>
                  <rect
                    x={edge.label_x - 52}
                    y={edge.label_y - 24}
                    width="104"
                    height="20"
                    rx="10"
                    fill="#FFFFFF"
                    stroke="#CBD0D8"
                    stroke-width="1"
                  />
                  <text
                    x={edge.label_x}
                    y={edge.label_y - 10}
                    text-anchor="middle"
                    fill="#5A6878"
                    font-family="JetBrains Mono, ui-monospace, monospace"
                    font-size="10.5"
                  >
                    direct handoff
                  </text>
                </g>
              <% end %>

              <!-- Positioned Node Cards via strict-CSP SVG foreignObject -->
              <foreignObject
                :for={node <- @graph.nodes}
                x={node.x}
                y={node.y}
                width={node.width}
                height={node.height}
                class="overflow-visible"
              >
                <button
                  xmlns="http://www.w3.org/1999/xhtml"
                  id={"lineage-node-#{node.id}"}
                  type="button"
                  phx-click="select_lineage_node"
                  phx-value-thread_id={node.id}
                  aria-pressed={to_string(@selected_node != nil and @selected_node.id == node.id)}
                  data-on-path={
                    to_string(is_nil(@active_path_ids) or MapSet.member?(@active_path_ids, node.id))
                  }
                  class={lineage_node_class(node, @selected_node, @active_path_ids)}
                >
                  <div class="flex w-full items-center justify-between gap-1.5">
                    <.node_status_pill node={node} />
                    <.member_proof_badge verification={node.latest_verification} compact?={true} />
                  </div>

                  <p class="mt-1.5 w-full truncate text-left font-mono text-[12px] font-semibold text-ink">
                    <.prefixed_member_slug thread={node.thread} compact?={true} />
                  </p>

                  <div class="mt-auto flex w-full items-center justify-between gap-2 border-t border-hairline pt-1.5 font-mono text-[10.5px] text-muted">
                    <span class="truncate">
                      <%= cond do %>
                        <% node.external? -> %>
                          External ancestor
                        <% node.stop_reason -> %>
                          {node.stop_reason}
                        <% node.thread.pr_number -> %>
                          PR #{node.thread.pr_number}
                        <% node.spawned_count > 0 -> %>
                          → {node.spawned_count} spawned
                        <% true -> %>
                          {Helpers.repo_basename(node.thread.repo_path)}
                      <% end %>
                    </span>
                    <span :if={node.cost_usd > 0} class="shrink-0 text-ink-2">
                      {Helpers.format_cost(node.cost_usd)}
                    </span>
                  </div>
                </button>
              </foreignObject>
            </svg>
          </div>
        <% end %>
      </div>
    </div>
    """
  end

  # --- Right-Hand Lineage Inspector ---

  attr :workspace, :map, required: true
  attr :epic, :map, required: true
  attr :node, :map, required: true
  attr :nodes_by_id, :map, required: true
  attr :items, :list, required: true
  attr :primary_cta, :atom, required: true

  defp lineage_inspector_body(assigns) do
    upstream =
      assigns.node.ancestor_ids
      |> Enum.map(&Map.get(assigns.nodes_by_id, &1))
      |> Enum.reject(&is_nil/1)

    downstream =
      assigns.node.descendant_ids
      |> Enum.map(&Map.get(assigns.nodes_by_id, &1))
      |> Enum.reject(&is_nil/1)

    siblings =
      assigns.items
      |> Enum.filter(fn item ->
        item.thread.id != assigns.node.id and
          item.thread.thread_type in ["spec", nil] and
          item.thread.id not in assigns.node.ancestor_ids and
          item.thread.id not in assigns.node.descendant_ids
      end)

    assigns =
      assigns
      |> assign(:upstream, upstream)
      |> assign(:downstream, downstream)
      |> assign(:siblings, siblings)

    ~H"""
    <header class="flex h-[52px] shrink-0 items-center justify-between border-b border-hairline px-4">
      <div class="flex min-w-0 items-center gap-2">
        <h2 class="truncate font-mono text-[13.5px] font-semibold text-ink">
          <.prefixed_member_slug thread={@node.thread} compact?={true} />
        </h2>
      </div>
      <button
        id="close-lineage-inspector-btn"
        type="button"
        phx-click="close_lineage_inspector"
        aria-label="Close lineage inspector"
        class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-canvas hover:text-ink"
      >
        <.close_icon />
      </button>
    </header>

    <div class="min-h-0 flex-1 space-y-5 overflow-y-auto p-4">
      <!-- Status / Attention Rail (single border -> square, no rounded-*) -->
      <section
        aria-label="Thread status"
        class={[
          "border-l-[3px] px-3.5 py-2.5",
          @node.lane == :needs_you && "border-l-waypoint bg-caution-bg/50",
          @node.lane in [:pr_open, :merged] && "border-l-pine bg-pine-bg/45",
          @node.lane not in [:needs_you, :pr_open, :merged] && "border-l-border-strong bg-canvas"
        ]}
      >
        <div class="flex flex-wrap items-center justify-between gap-2 text-[12.5px]">
          <div class="flex flex-wrap items-center gap-1.5">
            <span class="font-semibold text-ink">{lane_label(@node.lane)}</span>
            <.member_pr_badge thread={@node.thread} />
            <.member_proof_badge verification={@node.latest_verification} />
          </div>
          <span :if={@node.cost_usd > 0} class="font-mono text-[11.5px] text-muted">
            {Helpers.format_cost(@node.cost_usd)}
          </span>
        </div>
        <p :if={@node.stop_reason} class="mt-1 text-[12.5px] leading-snug text-ink-2">
          {@node.stop_reason}
        </p>
        <p
          :if={is_nil(@node.stop_reason)}
          class="mt-1 font-mono text-[11.5px] text-muted"
        >
          {Helpers.repo_basename(@node.thread.repo_path)} · {Helpers.status_label(@node.thread.status)}
        </p>
      </section>

      <!-- Upstream Provenance -->
      <section :if={@upstream != []} aria-label="Upstream provenance">
        <h3 class="mb-2 font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
          Upstream provenance ({length(@upstream)} {if length(@upstream) == 1, do: "hop", else: "hops"})
        </h3>
        <ol class="divide-y divide-hairline border-y border-hairline text-[13px]">
          <li :for={anc <- @upstream} class="flex items-center justify-between gap-2 py-2">
            <div class="min-w-0 truncate">
              <.prefixed_member_slug thread={anc.thread} compact?={true} />
            </div>
            <.link
              patch={~p"/workspaces/#{@workspace.id}/threads/#{anc.thread.id}"}
              class="shrink-0 text-[12px] font-semibold text-pine-fg hover:underline"
            >
              Open
            </.link>
          </li>
        </ol>
      </section>

      <!-- Downstream Spawned Threads -->
      <section :if={@downstream != []} aria-label="Downstream threads">
        <h3 class="mb-2 font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
          Downstream threads ({length(@downstream)})
        </h3>
        <ul class="divide-y divide-hairline border-y border-hairline text-[12.5px]">
          <li :for={desc <- @downstream} class="flex items-center justify-between gap-2 py-2">
            <.link
              patch={~p"/workspaces/#{@workspace.id}/threads/#{desc.thread.id}"}
              class="truncate font-mono text-ink hover:text-pine-fg"
            >
              <.prefixed_member_slug thread={desc.thread} compact?={true} />
            </.link>
            <.node_status_pill node={desc} />
          </li>
        </ul>
      </section>

      <!-- Sibling Specs in Epic -->
      <section :if={@siblings != []} aria-label="Sibling specs in epic">
        <div class="mb-2 flex items-center justify-between">
          <h3 class="font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
            Sibling specs ({length(@siblings)})
          </h3>
          <span class="font-mono text-[11px] text-pine-fg">{@epic.slug}</span>
        </div>
        <ul class="divide-y divide-hairline border-y border-hairline text-[12.5px]">
          <li :for={sib <- @siblings} class="flex items-center justify-between gap-2 py-2">
            <.link
              patch={~p"/workspaces/#{@workspace.id}/threads/#{sib.thread.id}"}
              class="truncate font-mono text-ink-2 hover:text-pine-fg"
            >
              <.prefixed_member_slug thread={sib.thread} compact?={true} />
            </.link>
            <.item_status_pill item={sib} />
          </li>
        </ul>
      </section>
    </div>

    <div class="flex shrink-0 flex-col gap-2 border-t border-hairline bg-canvas px-4 py-3">
      <.link
        id="inspector-open-thread-btn"
        patch={~p"/workspaces/#{@workspace.id}/threads/#{@node.thread.id}"}
        class={[
          "inline-flex h-9 w-full items-center justify-center gap-1.5 rounded-control px-4 text-[13px] font-semibold",
          @primary_cta == :epic_open_selected_thread && "bg-cta text-white hover:bg-cta-hover",
          @primary_cta != :epic_open_selected_thread &&
            "border border-hairline-med bg-white text-ink hover:bg-canvas"
        ]}
      >
        <span>Open thread</span>
        <span aria-hidden="true">→</span>
      </.link>
      <button
        :if={@node.thread.thread_type in ["research", "design"]}
        id="inspector-spawn-child-btn"
        type="button"
        phx-click="spawn_child_spec_from_inspector"
        phx-value-thread_id={@node.thread.id}
        phx-disable-with="Opening…"
        class="inline-flex h-8 w-full cursor-pointer items-center justify-center gap-1 rounded-control border border-hairline-med bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-canvas disabled:cursor-wait disabled:opacity-60"
      >
        <span>Spawn child spec</span>
        <span aria-hidden="true">→</span>
      </button>
    </div>
    """
  end

  # --- List Tab ---

  attr :workspace, :map, required: true
  attr :epic_view, :map, required: true

  defp epic_list_view(assigns) do
    ~H"""
    <div id="epic-list-view" class="min-h-0 flex-1 overflow-y-auto px-4 py-4 sm:px-6">
      <%= if @epic_view.items == [] do %>
        <div class="max-w-[460px] border-l-[3px] border-l-border-strong bg-canvas/55 py-4 pl-4 pr-3 text-[13.5px] text-muted">
          No threads attached to this epic yet.
        </div>
      <% else %>
        <div class="w-full overflow-x-auto">
          <table class="w-full border-collapse text-[13px]">
            <thead class="border-b border-hairline text-left text-[11px] uppercase tracking-wide text-muted">
              <tr>
                <th scope="col" class="py-2 pr-3 font-semibold">Member</th>
                <th scope="col" class="px-2.5 py-2 font-semibold">Status &amp; Proof</th>
                <th scope="col" class="hidden px-3 py-2 font-semibold md:table-cell">
                  Parent lineage
                </th>
                <th scope="col" class="hidden px-3 py-2 font-semibold text-right sm:table-cell">
                  Cost
                </th>
                <th scope="col" class="py-2 pl-2 text-right font-semibold">Epic</th>
              </tr>
            </thead>
            <tbody class="divide-y divide-hairline">
              <tr
                :for={item <- @epic_view.items}
                id={"epic-list-row-#{item.thread.id}"}
                class="transition-colors hover:bg-canvas/75"
              >
                <th scope="row" class="py-2.5 pr-3 text-left font-normal">
                  <div class="flex flex-wrap items-center gap-x-2 gap-y-1">
                    <.link
                      patch={~p"/workspaces/#{@workspace.id}/threads/#{item.thread.id}"}
                      class="hover:text-pine-fg"
                    >
                      <.prefixed_member_slug thread={item.thread} />
                    </.link>
                    <.member_pr_badge thread={item.thread} />
                  </div>
                </th>
                <td class="px-2.5 py-2.5">
                  <div class="flex flex-wrap items-center gap-1.5">
                    <.item_status_pill item={item} />
                    <.member_proof_badge verification={item.latest_verification} />
                  </div>
                </td>
                <td class="hidden px-3 py-2.5 font-mono text-[12px] text-muted md:table-cell">
                  <%= if item.parent_thread do %>
                    <.link
                      patch={~p"/workspaces/#{@workspace.id}/threads/#{item.parent_thread.id}"}
                      class="hover:text-pine-fg hover:underline"
                    >
                      ← {item.parent_thread.slug}
                    </.link>
                  <% else %>
                    —
                  <% end %>
                </td>
                <td class="hidden px-3 py-2.5 text-right font-mono text-[12px] tabular-nums text-ink-2 sm:table-cell">
                  {if item.cost_usd > 0, do: Helpers.format_cost(item.cost_usd), else: "—"}
                </td>
                <td class="py-2.5 pl-2 text-right">
                  <button
                    id={"detach-thread-btn-#{item.thread.id}"}
                    type="button"
                    phx-click="detach_thread_from_epic"
                    phx-value-thread_id={item.thread.id}
                    phx-disable-with="…"
                    aria-label={"Remove #{item.thread.slug} from epic"}
                    title="Remove from epic"
                    class="inline-flex h-8 w-8 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-error-bg hover:text-error-fg disabled:cursor-wait disabled:opacity-50 md:h-7 md:w-7"
                  >
                    <.close_icon />
                  </button>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      <% end %>
    </div>
    """
  end

  # --- In-Thread Epic Label Pill & Right-Aligned Popover (05-thread-epic-label) ---

  def exact_epic_matches(epics, query) do
    down = String.downcase(query)

    Enum.filter(epics, fn e ->
      String.downcase(e.slug) == down or String.downcase(e.title) == down
    end)
  end

  attr :thread, :map, required: true
  attr :epics, :list, default: []
  attr :picker_open?, :boolean, default: false
  attr :filter_query, :string, default: ""

  def thread_epic_picker(assigns) do
    trimmed = String.trim(assigns.filter_query || "")
    down = String.downcase(trimmed)

    filtered_epics =
      if down == "" do
        assigns.epics
      else
        Enum.filter(assigns.epics, fn e ->
          String.contains?(String.downcase(e.slug), down) or
            String.contains?(String.downcase(e.title), down)
        end)
      end

    exact_match? = exact_epic_matches(assigns.epics, trimmed) != []

    assigns =
      assigns
      |> assign(:trimmed, trimmed)
      |> assign(:filtered_epics, filtered_epics)
      |> assign(:exact_match?, exact_match?)
      |> assign(:current_epic, Map.get(assigns.thread, :epic))

    ~H"""
    <div
      class="relative shrink-0"
      phx-click-away={if @picker_open?, do: JS.push("close_epic_picker"), else: nil}
      phx-keydown={if @picker_open?, do: JS.push("close_epic_picker"), else: nil}
      phx-key="Escape"
    >
      <button
        id="thread-epic-pill"
        type="button"
        phx-click="toggle_epic_picker"
        aria-expanded={to_string(@picker_open?)}
        aria-haspopup="dialog"
        class={[
          "inline-flex h-[36px] cursor-pointer items-center gap-1 whitespace-nowrap border-b-2 text-[13px] transition-colors",
          @picker_open? && "border-b-pine font-semibold text-ink",
          !@picker_open? && @current_epic &&
            "border-b-transparent font-medium text-pine-fg hover:text-ink",
          !@picker_open? && is_nil(@current_epic) &&
            "border-b-transparent font-medium text-muted hover:text-ink"
        ]}
      >
        <span class="max-w-[min(32cqw,12rem)] truncate" title={@current_epic && @current_epic.slug}>
          <%= if @current_epic do %>
            epic: {@current_epic.slug}
          <% else %>
            <span class="sm:hidden">+ Epic</span>
            <span class="hidden sm:inline">+ Add to epic</span>
          <% end %>
        </span>
        <.chevron_down_icon />
      </button>

      <div
        :if={@picker_open?}
        id="epic-picker-popover"
        role="dialog"
        aria-label="Choose epic label"
        class="absolute right-0 top-8 z-40 w-[256px] rounded-panel border border-border-strong bg-white p-2 shadow-lg"
      >
        <form
          id="epic-picker-filter-form"
          phx-change="epic_picker_filter_change"
          phx-submit="create_and_attach_thread_epic"
          class="px-1 pb-1.5 pt-0.5"
        >
          <label for="epic-picker-input" class="sr-only">Filter or create epic label</label>
          <input
            id="epic-picker-input"
            name="query"
            type="text"
            value={@filter_query}
            placeholder="Filter or add epic…"
            autocomplete="off"
            class="h-8 w-full rounded-control border border-input-border bg-white px-2.5 font-mono text-[12px] text-ink placeholder:text-muted focus:border-pine focus:outline-none"
          />
        </form>

        <ul :if={@filtered_epics != []} class="max-h-48 space-y-0.5 overflow-y-auto text-[12.5px]">
          <li :for={epic <- @filtered_epics}>
            <% selected? = @current_epic && @current_epic.id == epic.id %>
            <button
              type="button"
              phx-click="set_thread_epic"
              phx-value-epic_id={epic.id}
              class={[
                "flex w-full items-center justify-between gap-2 rounded-control px-2 py-1.5 text-left font-mono",
                selected? && "bg-pine-bg font-semibold text-pine-fg",
                !selected? && "text-ink-2 hover:bg-surface"
              ]}
            >
              <span class="truncate">{epic.slug}</span>
              <span :if={selected?} aria-hidden="true">✓</span>
            </button>
          </li>
        </ul>

        <p
          :if={@filtered_epics == [] and @trimmed == ""}
          class="px-2 py-2 text-[12px] text-muted"
        >
          Type a name above to create your first epic label.
        </p>

        <div class="mt-1.5 flex items-center justify-between gap-2 border-t border-border px-1 pt-1.5 text-[12px]">
          <button
            :if={@trimmed != "" and not @exact_match?}
            id="epic-picker-create-btn"
            type="button"
            phx-click="create_and_attach_thread_epic"
            phx-value-query={@trimmed}
            class="truncate font-semibold text-pine-fg hover:underline"
          >
            + Create "{@trimmed}"
          </button>
          <span :if={@trimmed == "" or @exact_match?} class="text-[11.5px] text-muted">
            Type to add new
          </span>
          <button
            :if={@current_epic}
            id="epic-picker-remove-btn"
            type="button"
            phx-click="set_thread_epic"
            phx-value-epic_id=""
            class="shrink-0 font-medium text-muted hover:text-error-fg"
          >
            Remove label
          </button>
        </div>
      </div>
    </div>
    """
  end

  # --- Quiet Clickable Multi-Hop Lineage Breadcrumb Strip (05) ---

  attr :thread, :map, required: true
  attr :lineage_chain, :list, default: []

  def thread_lineage_strip(assigns) do
    epic = Map.get(assigns.thread, :epic)
    show? = length(assigns.lineage_chain) > 1 or not is_nil(epic)

    assigns =
      assigns
      |> assign(:epic, epic)
      |> assign(:show?, show?)

    ~H"""
    <div
      :if={@show?}
      id="thread-lineage-strip"
      aria-label="Entity lineage"
      class="flex h-10 items-center gap-2 border-b border-border bg-canvas px-6 text-[12px]"
    >
      <div class="flex min-w-0 items-center gap-1.5 overflow-x-auto whitespace-nowrap">
        <span class="font-mono text-[10.5px] font-semibold uppercase tracking-wide text-muted">
          Lineage
        </span>

        <%= for {node, idx} <- Enum.with_index(@lineage_chain) do %>
          <span :if={idx > 0} class="text-muted" aria-hidden="true">→</span>
          <%= if node.id == @thread.id do %>
            <span class="font-mono text-[11.5px] font-semibold text-ink">
              {thread_display_slug(node)}
            </span>
          <% else %>
            <.link
              patch={~p"/workspaces/#{@thread.workspace_id}/threads/#{node.id}"}
              class={[
                "inline-flex items-center gap-1 rounded-badge px-1.5 py-0.5 font-mono text-[11px] ring-1",
                node.thread_type == "design" &&
                  "bg-pine-bg/60 text-pine-fg ring-pine-border/60 hover:bg-pine-bg",
                node.thread_type != "design" &&
                  "bg-white text-ink-2 ring-border hover:text-pine-fg"
              ]}
            >
              <span class={if node.thread_type == "design", do: "", else: "text-muted"}>
                {Helpers.thread_type_label(node.thread_type)}:
              </span>
              <span>{node.slug}</span>
            </.link>
          <% end %>
        <% end %>

        <%= if @epic do %>
          <span class="text-muted" aria-hidden="true">·</span>
          <.link
            id="lineage-view-epic-link"
            patch={~p"/workspaces/#{@thread.workspace_id}/epics/#{@epic.slug}?tab=lineage"}
            class="shrink-0 whitespace-nowrap font-semibold text-pine-fg hover:underline"
          >
            View epic →
          </.link>
        <% end %>
      </div>
    </div>
    """
  end

  # --- New Epic Modal ---

  attr :form, :map, required: true
  attr :error, :string, default: nil
  attr :primary_cta, :atom, required: true

  def new_epic_modal(assigns) do
    ~H"""
    <div
      id="new-epic-modal"
      role="dialog"
      aria-modal="true"
      aria-labelledby="new-epic-modal-title"
      class="fixed inset-0 z-50 flex items-center justify-center bg-ink/35 p-4 backdrop-blur-[2px]"
    >
      <div class="max-h-full w-full max-w-[460px] overflow-y-auto rounded-[14px] border border-border-strong bg-white shadow-[0_20px_50px_rgba(19,32,48,0.18)]">
        <div class="flex h-[52px] items-center justify-between gap-4 border-b border-border px-5">
          <h2 id="new-epic-modal-title" class="font-display text-[16px] font-semibold text-ink">
            New epic
          </h2>
          <button
            type="button"
            phx-click="close_new_epic_modal"
            aria-label="Close modal"
            class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-canvas hover:text-ink"
          >
            <.close_icon />
          </button>
        </div>

        <form id="new-epic-form" phx-change="new_epic_form_change" phx-submit="submit_new_epic">
          <div class="space-y-4 px-5 py-4">
            <div
              :if={@error}
              role="alert"
              class="border-l-[3px] border-l-error-fg bg-error-bg px-3.5 py-2 text-[13px] font-medium text-error-fg"
            >
              {@error}
            </div>

            <div>
              <label for="new-epic-title" class="mb-1.5 block text-[13px] font-semibold text-ink">
                Epic title
              </label>
              <input
                id="new-epic-title"
                name="epic[title]"
                type="text"
                required
                value={@form["title"]}
                placeholder="e.g. Session Reliability"
                class="h-9 w-full rounded-control border border-input-border bg-white px-3 text-[13.5px] text-ink transition-shadow focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
              />
            </div>

            <div>
              <label for="new-epic-slug" class="mb-1.5 flex items-center justify-between text-[13px]">
                <span class="font-semibold text-ink">Label slug</span>
                <span class="text-[12px] text-muted">Optional · auto-generated</span>
              </label>
              <input
                id="new-epic-slug"
                name="epic[slug]"
                type="text"
                value={@form["slug"]}
                placeholder="e.g. session-reliability"
                class="h-9 w-full rounded-control border border-input-border bg-white px-3 font-mono text-[13px] text-ink transition-shadow focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
              />
            </div>

            <div>
              <label for="new-epic-goal" class="mb-1.5 flex items-center justify-between text-[13px]">
                <span class="font-semibold text-ink">1-line goal</span>
                <span class="text-[12px] text-muted">Optional</span>
              </label>
              <input
                id="new-epic-goal"
                name="epic[goal]"
                type="text"
                value={@form["goal"]}
                placeholder="Harden token rotation, device revocation, and session recovery."
                class="h-9 w-full rounded-control border border-input-border bg-white px-3 text-[13.5px] text-ink transition-shadow focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
              />
            </div>
          </div>

          <div class="flex items-center justify-end gap-2 border-t border-border bg-canvas/60 px-5 py-3">
            <button
              type="button"
              phx-click="close_new_epic_modal"
              class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3.5 text-[13px] font-medium text-ink-2 hover:bg-canvas"
            >
              Cancel
            </button>
            <button
              id="create-epic-submit-btn"
              type="submit"
              phx-disable-with="Creating…"
              class={[
                "inline-flex h-8 cursor-pointer items-center rounded-control px-4 text-[13px] font-semibold disabled:cursor-wait disabled:opacity-60",
                @primary_cta == :create_epic_submit && "bg-cta text-white hover:bg-cta-hover",
                @primary_cta != :create_epic_submit &&
                  "border border-border-strong bg-white text-ink hover:bg-surface"
              ]}
            >
              Create epic
            </button>
          </div>
        </form>
      </div>
    </div>
    """
  end

  # --- Design / Research -> Create Epic & Multiple Specs Fan-Out Modal (06) ---

  attr :workspace, :map, required: true
  attr :source_thread, :map, required: true
  attr :epics, :list, default: []
  attr :form, :map, required: true
  attr :error, :string, default: nil
  attr :primary_cta, :atom, required: true

  attr :audit, :map, default: nil
  attr :undo, :any, default: nil

  def spawn_epic_modal(assigns) do
    rows = assigns.form["specs"] || []

    selected_count =
      Enum.count(rows, &(&1["selected"] != false and String.trim(&1["title"] || "") != ""))

    source_type_label = Helpers.thread_type_label(assigns.source_thread.thread_type)
    existing_epic_id = String.trim(to_string(assigns.form["epic_id"] || ""))
    adding_to_existing? = existing_epic_id != ""

    selected_epic =
      if adding_to_existing? do
        Enum.find(assigns.epics, &(to_string(&1.id) == existing_epic_id))
      else
        nil
      end

    assigns =
      assigns
      |> assign(:rows, rows)
      |> assign(:selected_count, selected_count)
      |> assign(:source_type_label, source_type_label)
      |> assign(:adding_to_existing?, adding_to_existing?)
      |> assign(:selected_epic, selected_epic)

    ~H"""
    <div
      id="spawn-epic-modal"
      role="dialog"
      aria-modal="true"
      aria-labelledby="spawn-epic-modal-title"
      class="fixed inset-0 z-50 flex items-center justify-center bg-ink/35 p-4 backdrop-blur-[2px]"
    >
      <div class="flex max-h-[min(850px,100%)] w-full max-w-[640px] flex-col overflow-hidden rounded-[14px] border border-border-strong bg-white shadow-[0_20px_50px_rgba(19,32,48,0.18)]">
        <div class="flex shrink-0 items-start justify-between gap-4 border-b border-border px-5 py-3.5">
          <div>
            <p class="font-mono text-[11px] font-semibold uppercase tracking-wide text-pine-fg">
              {@source_type_label} handoff · Fan-out to Epic
            </p>
            <h2
              id="spawn-epic-modal-title"
              class="mt-0.5 font-display text-[18px] font-semibold leading-tight text-ink"
            >
              <%= if @adding_to_existing? do %>
                Add specs to {if @selected_epic, do: @selected_epic.title, else: "epic"}
              <% else %>
                Create epic &amp; specs from {String.downcase(@source_type_label)}
              <% end %>
            </h2>
          </div>
          <button
            type="button"
            phx-click="close_spawn_epic_modal"
            aria-label="Close modal"
            class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-canvas hover:text-ink"
          >
            <.close_icon />
          </button>
        </div>

        <FactoryHarnessUiWeb.ThreadLive.DesignStudio.status audit={@audit} undo={@undo} />
        <form
          id="spawn-epic-form"
          phx-change="spawn_epic_form_change"
          phx-submit="submit_spawn_epic"
          class="flex min-h-0 flex-1 flex-col"
        >
          <div class="min-h-0 flex-1 space-y-4 overflow-y-auto px-5 py-4">
            <div
              :if={@error}
              role="alert"
              class="border-l-[3px] border-l-error-fg bg-error-bg px-3.5 py-2 text-[13px] font-medium text-error-fg"
            >
              {@error}
            </div>

            <div class="flex items-start gap-2.5 border-l-[3px] border-l-pine bg-canvas/65 py-2 pl-3.5 pr-3 text-[12.5px] text-ink-2">
              <span>
                <b class="font-semibold text-ink">{@source_thread.slug}</b>
                stays intact. Every spawned Spec inherits its lineage and shares this epic label.
              </span>
            </div>

            <div :if={@epics != []}>
              <label
                for="spawn-existing-epic"
                class="mb-1 block text-[12.5px] font-semibold text-ink-2"
              >
                Target epic
              </label>
              <div class="relative">
                <select
                  id="spawn-existing-epic"
                  name="spawn[epic_id]"
                  class="h-9 w-full appearance-none rounded-control border border-input-border bg-white pl-3 pr-9 text-[13px] text-ink focus:border-pine focus:outline-none"
                >
                  <option value="" selected={not @adding_to_existing?}>
                    + Create a new epic…
                  </option>
                  <option
                    :for={epic <- @epics}
                    value={epic.id}
                    selected={to_string(epic.id) == to_string(@form["epic_id"] || "")}
                  >
                    {epic.title} (epic: {epic.slug})
                  </option>
                </select>
                <span class="pointer-events-none absolute inset-y-0 right-3 flex items-center text-muted">
                  <.chevron_down_icon />
                </span>
              </div>
            </div>

            <div class={["grid gap-3", not @adding_to_existing? && "sm:grid-cols-2"]}>
              <div :if={not @adding_to_existing?}>
                <label
                  for="spawn-epic-title"
                  class="mb-1 block text-[12.5px] font-semibold text-ink-2"
                >
                  New epic label / title
                </label>
                <input
                  id="spawn-epic-title"
                  name="spawn[epic_title]"
                  type="text"
                  required
                  value={@form["epic_title"]}
                  placeholder="e.g. Session Reliability"
                  class="h-9 w-full rounded-control border border-input-border bg-white px-3 font-mono text-[13px] text-ink focus:border-pine focus:outline-none"
                />
              </div>

              <div>
                <label for="spawn-epic-repo" class="mb-1 block text-[12.5px] font-semibold text-ink-2">
                  Target repository
                </label>
                <div class="relative">
                  <select
                    id="spawn-epic-repo"
                    name="spawn[repo_path]"
                    class="h-9 w-full appearance-none rounded-control border border-input-border bg-white pl-3 pr-9 font-mono text-[13px] text-ink focus:border-pine focus:outline-none"
                  >
                    <option
                      :for={repo <- @workspace.repo_paths}
                      value={repo}
                      selected={@form["repo_path"] == repo}
                    >
                      {Helpers.repo_basename(repo)}
                    </option>
                  </select>
                  <span class="pointer-events-none absolute inset-y-0 right-3 flex items-center text-muted">
                    <.chevron_down_icon />
                  </span>
                </div>
              </div>
            </div>

            <div :if={not @adding_to_existing?}>
              <label
                for="spawn-epic-goal"
                class="mb-1 flex items-center justify-between text-[12.5px]"
              >
                <span class="font-semibold text-ink-2">Epic goal</span>
                <span class="text-muted">Optional · 1 line</span>
              </label>
              <input
                id="spawn-epic-goal"
                name="spawn[epic_goal]"
                type="text"
                value={@form["epic_goal"]}
                placeholder="1-line summary of what this epic delivers"
                class="h-9 w-full rounded-control border border-input-border bg-white px-3 text-[13.5px] text-ink focus:border-pine focus:outline-none"
              />
            </div>

            <!-- Multi-Spec Checklist -->
            <div>
              <div class="mb-1.5 flex items-center justify-between text-[12.5px]">
                <span class="font-semibold text-ink-2">
                  Specs to spawn ({@selected_count} selected)
                </span>
                <span class="font-mono text-[11.5px] text-pine-fg">
                  Linked to {@source_thread.slug}
                </span>
              </div>
              <ul class="divide-y divide-border rounded-control border border-border bg-white">
                <li
                  :for={{row, idx} <- Enum.with_index(@rows)}
                  class="flex items-start gap-2.5 px-3 py-2.5"
                >
                  <input
                    type="hidden"
                    name={"spawn[specs][#{idx}][selected]"}
                    value="false"
                  />
                  <input
                    type="checkbox"
                    name={"spawn[specs][#{idx}][selected]"}
                    value="true"
                    checked={row["selected"] != false}
                    aria-label={"Include spec #{idx + 1}"}
                    class="mt-2 h-4 w-4 accent-pine"
                  />
                  <div class="min-w-0 flex-1 space-y-1.5">
                    <div class="flex items-center gap-2">
                      <input
                        id={"spawn-spec-title-#{idx}"}
                        name={"spawn[specs][#{idx}][title]"}
                        type="text"
                        value={row["title"]}
                        placeholder="Spec title or slug…"
                        class="h-8 flex-1 rounded-control border border-border-strong bg-white px-2.5 font-mono text-[12.5px] font-semibold text-ink focus:border-pine focus:outline-none"
                      />
                      <span
                        :if={is_binary(row["screen_file"]) and row["screen_file"] != ""}
                        class="shrink-0 rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[11px] text-muted"
                      >
                        {row["screen_file"]}
                      </span>
                      <button
                        :if={length(@rows) > 1}
                        type="button"
                        phx-click="remove_spawn_epic_spec_row"
                        phx-value-index={idx}
                        aria-label={"Remove spec row #{idx + 1}"}
                        class="flex h-7 w-7 shrink-0 items-center justify-center rounded-control text-muted hover:bg-surface hover:text-error-fg"
                      >
                        <.close_icon />
                      </button>
                    </div>
                    <input
                      name={"spawn[specs][#{idx}][summary]"}
                      type="text"
                      value={row["summary"]}
                      placeholder="Optional 1-line scope note…"
                      class="h-7 w-full rounded-control border border-border bg-canvas px-2.5 text-[12px] text-ink-2 focus:border-pine focus:bg-white focus:outline-none"
                    />
                  </div>
                </li>
                <li class="bg-canvas px-3 py-2">
                  <button
                    id="add-spawn-epic-spec-row-btn"
                    type="button"
                    phx-click="add_spawn_epic_spec_row"
                    class="text-[12.5px] font-semibold text-pine-fg hover:underline"
                  >
                    + Add another spec to this epic
                  </button>
                </li>
              </ul>
            </div>
          </div>

          <div class="flex shrink-0 items-center justify-between gap-3 border-t border-border bg-canvas/60 px-5 py-3">
            <span class="min-w-0 [overflow-wrap:anywhere] text-[12px] text-muted">
              Spawns {@selected_count} Draft Spec {if @selected_count == 1,
                do: "thread",
                else: "threads"} linked to <b class="font-semibold text-ink">{@source_thread.slug}</b>
            </span>
            <div class="flex shrink-0 items-center gap-2">
              <button
                type="button"
                phx-click="close_spawn_epic_modal"
                class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3.5 text-[13px] font-medium text-ink-2 hover:bg-canvas"
              >
                Cancel
              </button>
              <button
                id="spawn-epic-submit-btn"
                type="submit"
                phx-disable-with="Creating…"
                disabled={@selected_count == 0}
                class={[
                  "inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-control px-4 text-[13px] font-semibold disabled:cursor-not-allowed disabled:opacity-50",
                  @primary_cta == :spawn_epic_submit && "bg-cta text-white hover:bg-cta-hover",
                  @primary_cta != :spawn_epic_submit &&
                    "border border-border-strong bg-white text-ink hover:bg-surface"
                ]}
              >
                <span>
                  <%= if @adding_to_existing? do %>
                    Add {@selected_count} {if @selected_count == 1, do: "spec", else: "specs"} to epic
                  <% else %>
                    Create epic &amp; {@selected_count} {if @selected_count == 1,
                      do: "spec",
                      else: "specs"}
                  <% end %>
                </span>
                <span aria-hidden="true">→</span>
              </button>
            </div>
          </div>
        </form>
      </div>
    </div>
    """
  end

  # --- Shared Visual Helpers ---

  attr :thread, :map, required: true
  attr :compact?, :boolean, default: false

  defp prefixed_member_slug(assigns) do
    {prefix, tone} =
      case assigns.thread.thread_type do
        "research" -> {"research/", "text-muted font-medium"}
        "design" -> {"design/", "text-pine-fg font-medium"}
        _ -> {"spec/", "text-muted font-medium"}
      end

    assigns =
      assigns
      |> assign(:prefix, prefix)
      |> assign(:tone, tone)

    ~H"""
    <span class={[
      "font-mono font-semibold tracking-tight text-ink",
      if(@compact?, do: "text-[12px]", else: "text-[13px]")
    ]}>
      <span class={@tone}>{@prefix}</span>{@thread.slug}
    </span>
    """
  end

  attr :thread, :map, required: true

  defp member_pr_badge(assigns) do
    has_url? = is_binary(assigns.thread.pr_url) and String.trim(assigns.thread.pr_url) != ""
    pr_num = assigns.thread.pr_number

    assigns =
      assigns
      |> assign(:has_url?, has_url?)
      |> assign(:pr_num, pr_num)

    ~H"""
    <%= cond do %>
      <% @has_url? -> %>
        <a
          href={@thread.pr_url}
          target="_blank"
          rel="noopener noreferrer"
          class="inline-flex shrink-0 items-center gap-0.5 rounded-badge bg-pine-bg px-1.5 py-0.5 font-mono text-[11px] font-semibold text-pine-fg transition-colors hover:bg-pine-bg/80 hover:underline"
        >
          <span>{if @pr_num, do: "PR ##{@pr_num}", else: "PR"}</span>
          <span aria-hidden="true">↗</span>
        </a>
      <% not is_nil(@pr_num) -> %>
        <span class="inline-flex shrink-0 items-center rounded-badge bg-pine-bg px-1.5 py-0.5 font-mono text-[11px] font-semibold text-pine-fg">
          PR #{@pr_num}
        </span>
      <% true -> %>
    <% end %>
    """
  end

  attr :verification, :map, default: nil
  attr :compact?, :boolean, default: false

  defp member_proof_badge(assigns) do
    status = assigns.verification && assigns.verification.status
    assigns = assign(assigns, :status, status)

    ~H"""
    <%= case @status do %>
      <% "safe" -> %>
        <span class={[
          "inline-flex shrink-0 items-center gap-1 rounded-badge bg-pine-bg px-1.5 py-0.5 font-mono font-semibold text-pine-fg",
          if(@compact?, do: "text-[10px]", else: "text-[10.5px]")
        ]}>
          <span>✓</span>
          <span>SAFE</span>
        </span>
      <% "unsafe" -> %>
        <span class={[
          "inline-flex shrink-0 items-center gap-1 rounded-badge bg-error-bg px-1.5 py-0.5 font-mono font-semibold text-error-fg",
          if(@compact?, do: "text-[10px]", else: "text-[10.5px]")
        ]}>
          <span>✕</span>
          <span>UNSAFE</span>
        </span>
      <% "incomplete" -> %>
        <span class={[
          "inline-flex shrink-0 items-center gap-1 rounded-badge bg-caution-bg px-1.5 py-0.5 font-mono font-semibold text-caution-fg",
          if(@compact?, do: "text-[10px]", else: "text-[10.5px]")
        ]}>
          <span>!</span>
          <span>INCOMPLETE</span>
        </span>
      <% "running" -> %>
        <span class={[
          "inline-flex shrink-0 items-center gap-1 rounded-badge bg-pine-bg/70 px-1.5 py-0.5 font-mono font-medium text-pine-fg",
          if(@compact?, do: "text-[10px]", else: "text-[10.5px]")
        ]}>
          <span>Verifying</span>
        </span>
      <% "planned" -> %>
        <span class={[
          "inline-flex shrink-0 items-center rounded-badge bg-canvas px-1.5 py-0.5 font-mono font-medium text-ink-2 ring-1 ring-hairline-med",
          if(@compact?, do: "text-[10px]", else: "text-[10.5px]")
        ]}>
          Plan ready
        </span>
      <% _ -> %>
    <% end %>
    """
  end

  attr :rollup, :map, required: true

  defp status_progress_bar(assigns) do
    lanes = assigns.rollup.lane_counts
    total = Enum.sum(Map.values(lanes))

    {segments, _offset} =
      if total == 0 do
        {[], 0.0}
      else
        [
          {lanes.merged, "fill-pine"},
          {lanes.pr_open, "fill-pine-border"},
          {lanes.working, "fill-ink-2"},
          {lanes.needs_you, "fill-[#C98A1A]"},
          {lanes.explore_draft, "fill-[#9CA3AF]"}
        ]
        |> Enum.filter(fn {count, _} -> count > 0 end)
        |> Enum.map_reduce(0.0, fn {count, cls}, acc ->
          w = Float.round(count * 100.0 / total, 2)
          {{Float.round(acc, 2), w, cls}, acc + w}
        end)
      end

    assigns = assign(assigns, :segments, segments)

    ~H"""
    <svg
      viewBox="0 0 100 8"
      preserveAspectRatio="none"
      class="block h-2 w-full overflow-hidden rounded-pill bg-surface"
      aria-hidden="true"
    >
      <rect
        :for={{x, w, cls} <- @segments}
        x={x}
        y="0"
        width={w}
        height="8"
        class={cls}
      />
    </svg>
    """
  end

  attr :item, :map, required: true

  defp item_status_pill(assigns) do
    ~H"""
    <%= cond do %>
      <% @item.lane == :merged -> %>
        <span class="shrink-0 rounded-pill bg-pine-bg px-1.5 py-0.5 text-[10.5px] font-semibold text-pine-fg">
          Merged
        </span>
      <% @item.lane == :pr_open -> %>
        <span class="shrink-0 rounded-pill bg-pine-bg px-1.5 py-0.5 text-[10.5px] font-semibold text-pine-fg">
          PR open
        </span>
      <% @item.lane == :needs_you -> %>
        <span class="shrink-0 rounded-pill bg-caution-bg px-1.5 py-0.5 text-[10.5px] font-semibold text-caution-fg">
          {if @item.thread.status == "waiting_decision", do: "Decision", else: "Needs you"}
        </span>
      <% @item.lane == :working -> %>
        <span class="inline-flex shrink-0 items-center gap-1 rounded-pill bg-pine-bg px-1.5 py-0.5 text-[10.5px] font-semibold text-pine-fg">
          <span class="h-1.5 w-1.5 rounded-pill bg-pine"></span>Working
        </span>
      <% true -> %>
        <span class="shrink-0 rounded-pill bg-surface px-1.5 py-0.5 text-[10.5px] font-medium text-muted">
          {Helpers.status_label(@item.thread.status)}
        </span>
    <% end %>
    """
  end

  attr :node, :map, required: true

  defp node_status_pill(assigns) do
    ~H"""
    <.item_status_pill item={@node} />
    """
  end

  defp lineage_node_class(node, selected_node, active_path_ids) do
    selected? = selected_node != nil and selected_node.id == node.id
    on_path? = is_nil(active_path_ids) or MapSet.member?(active_path_ids, node.id)

    base =
      "flex h-full w-full cursor-pointer flex-col justify-between rounded-panel p-3 text-left transition-colors"

    cond do
      selected? ->
        base <> " border-2 border-pine bg-white shadow-sm ring-4 ring-pine-bg"

      not on_path? ->
        base <> " border border-hairline-med bg-canvas text-muted hover:border-border-strong"

      not is_nil(active_path_ids) ->
        base <> " border-2 border-pine bg-white shadow-xs"

      node.lane == :needs_you ->
        base <> " border border-caution-border bg-white shadow-xs hover:border-pine"

      node.lane in [:pr_open, :merged] or node.thread.thread_type == "design" ->
        base <> " border border-pine-border bg-white shadow-xs hover:border-pine"

      true ->
        base <> " border border-hairline-med bg-white shadow-xs hover:border-pine"
    end
  end

  defp thread_display_slug(%{thread_type: t, slug: slug}) when t in ["spec", nil], do: "##{slug}"
  defp thread_display_slug(%{slug: slug}), do: slug

  defp lane_label(:explore_draft), do: "Explore & Draft"
  defp lane_label(:working), do: "Working"
  defp lane_label(:needs_you), do: "Needs you"
  defp lane_label(:pr_open), do: "PR open"
  defp lane_label(:merged), do: "Merged"
  defp lane_label(_), do: "Active"

  defp epic_shipped?(r),
    do: r.specs_total_count > 0 and r.specs_merged_count == r.specs_total_count

  defp filter_epic_rollups(rollups, "needs_you"),
    do: Enum.filter(rollups, &(&1.needs_you_count > 0))

  defp filter_epic_rollups(rollups, "shipped"),
    do: Enum.filter(rollups, &epic_shipped?/1)

  defp filter_epic_rollups(rollups, "active"),
    do: Enum.reject(rollups, &epic_shipped?/1)

  defp filter_epic_rollups(rollups, _), do: rollups

  defp thread_mix_summary(r) do
    parts =
      [
        if(r.research_count > 0, do: "#{r.research_count} Research"),
        if(r.design_count > 0, do: "#{r.design_count} Design"),
        if(r.spec_count > 0,
          do: "#{r.spec_count} #{if r.spec_count == 1, do: "Spec", else: "Specs"}"
        )
      ]
      |> Enum.reject(&is_nil/1)

    case parts do
      [] -> "0 threads"
      list -> Enum.join(list, " · ")
    end
  end

  # --- Inline SVG Icons ---

  defp plus_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      aria-hidden="true"
    >
      <path d="M8 3.5v9M3.5 8h9" />
    </svg>
    """
  end

  defp close_icon(assigns) do
    ~H"""
    <svg
      class="h-4 w-4 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.6"
      stroke-linecap="round"
      aria-hidden="true"
    >
      <path d="m4.5 4.5 7 7M11.5 4.5l-7 7" />
    </svg>
    """
  end

  defp chevron_down_icon(assigns) do
    ~H"""
    <svg
      class="h-3 w-3 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M4.5 6.5 8 10l3.5-3.5" />
    </svg>
    """
  end
end
