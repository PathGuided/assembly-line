defmodule FactoryHarnessUiWeb.ThreadLive.ActivityComponents do
  @moduledoc """
  Concept A — Split Triage Inbox + Live Context Preview for Global Activity.
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUiWeb.ThreadLive.Helpers

  attr :workspace, :map, default: nil
  attr :workspaces, :list, default: []
  attr :active_thread, :map, default: nil
  attr :activity_items, :list, default: []
  attr :unread_thread_ids, :any, default: MapSet.new()
  attr :live_working_ids, :any, default: MapSet.new()
  attr :filter, :string, default: "all"
  attr :workspace_filter_id, :integer, default: nil

  def activity_sidebar(assigns) do
    needs_count = Enum.count(assigns.activity_items, &Helpers.needs_attention?/1)

    running_count =
      Enum.count(assigns.activity_items, &Helpers.working_thread?(&1, assigns.live_working_ids))

    unread_count =
      Enum.count(assigns.activity_items, &MapSet.member?(assigns.unread_thread_ids, &1.id))

    counts_by_ws =
      Enum.frequencies_by(assigns.activity_items, & &1.workspace_id)

    ws_list =
      if assigns.workspaces != [] do
        assigns.workspaces
      else
        assigns.activity_items
        |> Enum.map(& &1.workspace)
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq_by(& &1.id)
      end

    assigns =
      assigns
      |> assign(:needs_count, needs_count)
      |> assign(:running_count, running_count)
      |> assign(:unread_count, unread_count)
      |> assign(:counts_by_ws, counts_by_ws)
      |> assign(:ws_list, ws_list)

    ~H"""
    <nav
      id="left-sidebar"
      aria-label="Global Activity"
      class="left-sidebar hidden shrink-0 flex-col overflow-hidden bg-chrome-sidebar text-[13px] text-chrome-ink md:flex"
    >
      <div class="flex h-[52px] shrink-0 items-center justify-between px-4">
        <span class="font-display text-[16px] font-bold tracking-[-0.01em] text-white">
          Activity
        </span>
        <%= if @needs_count > 0 do %>
          <span class="rounded-pill bg-waypoint px-2 py-0.5 text-[10.5px] font-bold text-white">
            {@needs_count} need you
          </span>
        <% else %>
          <span class="rounded-pill bg-white/[0.12] px-2 py-0.5 text-[10.5px] font-semibold text-[#7DE5BA]">
            All clear
          </span>
        <% end %>
      </div>

      <div class="flex-1 space-y-5 overflow-y-auto px-2.5 py-2">
        <div>
          <div class="mb-1 px-2.5 text-[11px] font-semibold uppercase tracking-wide text-chrome-muted">
            Triage Views
          </div>
          <div class="space-y-0.5">
            <button
              :for={
                {id, label, count, urgent?} <- [
                  {"all", "All activity", length(@activity_items), false},
                  {"needs", "Needs your attention", @needs_count, @needs_count > 0},
                  {"running", "Live runs", @running_count, false},
                  {"unread", "Unread", @unread_count, false}
                ]
              }
              id={"activity-side-filter-#{id}"}
              type="button"
              phx-click="set_activity_filter"
              phx-value-filter={id}
              aria-current={@filter == id && "page"}
              class={[
                "flex h-8 w-full cursor-pointer items-center justify-between rounded-[7px] px-2.5 text-left transition-colors",
                @filter == id &&
                  "bg-chrome-active-bg font-semibold text-chrome-active-fg shadow-[0_1px_4px_rgba(0,0,0,0.14)]",
                @filter != id &&
                  "font-medium text-chrome-ink/90 hover:bg-white/[0.08] hover:text-white"
              ]}
            >
              <span class="truncate">{label}</span>
              <span class={[
                "font-mono text-[11px] tabular-nums",
                (urgent? and @filter != id) && "font-bold text-[#F2C45A]",
                @filter == id && "text-pine-fg",
                (not urgent? and @filter != id) && "text-chrome-muted"
              ]}>
                {count}
              </span>
            </button>
          </div>
        </div>

        <div :if={@ws_list != []}>
          <div class="mb-1 px-2.5 text-[11px] font-semibold uppercase tracking-wide text-chrome-muted">
            Workspaces
          </div>
          <div class="space-y-0.5">
            <button
              id="activity-ws-filter-all"
              type="button"
              phx-click="set_activity_workspace"
              phx-value-workspace_id="all"
              aria-pressed={to_string(is_nil(@workspace_filter_id))}
              class={[
                "flex h-8 w-full cursor-pointer items-center justify-between rounded-[7px] px-2.5 text-left transition-colors",
                is_nil(@workspace_filter_id) &&
                  "bg-chrome-active-bg font-semibold text-chrome-active-fg shadow-[0_1px_4px_rgba(0,0,0,0.14)]",
                not is_nil(@workspace_filter_id) &&
                  "font-medium text-chrome-ink/90 hover:bg-white/[0.08] hover:text-white"
              ]}
            >
              <span class="truncate">All workspaces</span>
              <span class={[
                "font-mono text-[11px] tabular-nums",
                is_nil(@workspace_filter_id) && "text-pine-fg",
                not is_nil(@workspace_filter_id) && "text-chrome-muted"
              ]}>
                {length(@activity_items)}
              </span>
            </button>

            <button
              :for={ws <- @ws_list}
              id={"activity-ws-filter-#{ws.id}"}
              type="button"
              phx-click="set_activity_workspace"
              phx-value-workspace_id={ws.id}
              aria-pressed={to_string(@workspace_filter_id == ws.id)}
              class={[
                "flex h-8 w-full cursor-pointer items-center justify-between rounded-[7px] px-2.5 text-left transition-colors",
                @workspace_filter_id == ws.id &&
                  "bg-chrome-active-bg font-semibold text-chrome-active-fg shadow-[0_1px_4px_rgba(0,0,0,0.14)]",
                @workspace_filter_id != ws.id &&
                  "font-medium text-chrome-ink/90 hover:bg-white/[0.08] hover:text-white"
              ]}
            >
              <span class="truncate">{ws.name}</span>
              <span class={[
                "font-mono text-[11px] tabular-nums",
                @workspace_filter_id == ws.id && "text-pine-fg",
                @workspace_filter_id != ws.id && "text-chrome-muted"
              ]}>
                {Map.get(@counts_by_ws, ws.id, 0)}
              </span>
            </button>
          </div>
        </div>
      </div>

      <div :if={@workspace} class="shrink-0 p-2.5">
        <.link
          patch={
            if @active_thread,
              do: ~p"/workspaces/#{@workspace.id}/threads/#{@active_thread.id}",
              else: ~p"/workspaces/#{@workspace.id}"
          }
          class="flex h-8 w-full items-center justify-center rounded-[8px] bg-white/[0.08] px-3 text-[12px] font-semibold text-white transition-colors hover:bg-white/[0.14]"
        >
          ← Back to {@workspace.name}
        </.link>
      </div>
    </nav>
    """
  end

  attr :activity_items, :list, default: []
  attr :unread_thread_ids, :any, default: MapSet.new()
  attr :live_working_ids, :any, default: MapSet.new()
  attr :active_workspace, :map, default: nil
  attr :filter, :string, default: "all"
  attr :workspace_filter_id, :integer, default: nil
  attr :visible, :list, required: true
  attr :selected_id, :integer, default: nil
  attr :previews, :map, default: %{}
  attr :quick_reply_sent, :integer, default: nil
  attr :now, :any, default: nil

  def activity_view(assigns) do
    now = assigns.now || DateTime.utc_now()

    visible = assigns.visible

    needs_items = Enum.filter(visible, &Helpers.needs_attention?/1)

    running_items =
      Enum.filter(visible, fn t ->
        not Helpers.needs_attention?(t) and Helpers.working_thread?(t, assigns.live_working_ids)
      end)

    unread_items =
      Enum.filter(visible, fn t ->
        not Helpers.needs_attention?(t) and
          not Helpers.working_thread?(t, assigns.live_working_ids)
      end)

    groups =
      [
        {"Needs your attention", :needs, needs_items},
        {"Live runs", :running, running_items},
        {"Unread updates", :unread, unread_items}
      ]
      |> Enum.reject(fn {_label, _kind, list} -> list == [] end)

    selected = Enum.find(visible, &(&1.id == assigns.selected_id))

    visible_unread_count =
      Enum.count(visible, &MapSet.member?(assigns.unread_thread_ids, &1.id))

    scoped_items =
      if assigns.workspace_filter_id do
        Enum.filter(assigns.activity_items, &(&1.workspace_id == assigns.workspace_filter_id))
      else
        assigns.activity_items
      end

    mobile_counts = %{
      all: length(scoped_items),
      needs: Enum.count(scoped_items, &Helpers.needs_attention?/1),
      running: Enum.count(scoped_items, &Helpers.working_thread?(&1, assigns.live_working_ids)),
      unread: Enum.count(scoped_items, &MapSet.member?(assigns.unread_thread_ids, &1.id))
    }

    total_unread_count =
      Enum.count(assigns.activity_items, &MapSet.member?(assigns.unread_thread_ids, &1.id))

    alerts = Enum.filter(scoped_items, &Helpers.needs_attention?/1)

    filtered? = assigns.filter != "all" or not is_nil(assigns.workspace_filter_id)

    assigns =
      assigns
      |> assign(:now, now)
      |> assign(:groups, groups)
      |> assign(:selected, selected)
      |> assign(:needs_count, length(needs_items))
      |> assign(:running_count, length(running_items))
      |> assign(:visible_unread_count, visible_unread_count)
      |> assign(:mobile_counts, mobile_counts)
      |> assign(:scope, List.first(scoped_items))
      |> assign(:total_unread_count, total_unread_count)
      |> assign(:total_needs_count, length(alerts))
      |> assign(:alert_keys, Enum.map_join(alerts, ",", &"#{&1.id}:#{&1.alert_revision}"))
      |> assign(:filtered?, filtered?)

    ~H"""
    <section
      id="activity-view"
      aria-label="Global Activity"
      class="flex min-h-0 flex-1 flex-col overflow-hidden bg-white"
    >
      <header class="shrink-0 border-b border-hairline bg-white">
        <div class="flex h-[52px] items-center justify-between gap-3 px-4 sm:px-6">
          <div class="flex min-w-0 items-center gap-3">
            <h1 class="truncate font-display text-[17px] font-semibold tracking-[-0.015em] text-ink">
              Global Activity
            </h1>
            <span class="hidden font-mono text-[11.5px] text-muted sm:inline">
              {@needs_count} waiting · {@running_count} running · {@visible_unread_count} unread
            </span>
          </div>

          <div class="flex shrink-0 items-center gap-2">
            <button
              :if={@total_needs_count > 0}
              id="activity-clear-all-alerts-btn"
              type="button"
              phx-click="clear_all_activity_alerts"
              phx-value-alerts={@alert_keys}
              phx-disable-with="Clearing…"
              class="inline-flex min-h-[36px] cursor-pointer items-center gap-1.5 rounded-control border border-hairline-med bg-white px-3 text-[12px] font-semibold text-ink-2 transition-colors hover:bg-canvas disabled:opacity-60 md:h-8 md:min-h-0"
            >
              <.check_icon />
              <span>Clear all alerts</span>
            </button>
            <button
              :if={@total_unread_count > 0}
              id="activity-mark-all-read-btn"
              type="button"
              phx-click="mark_all_activity_read"
              phx-disable-with="Marking…"
              class="inline-flex min-h-[36px] cursor-pointer items-center gap-1.5 rounded-control border border-hairline-med bg-white px-3 text-[12px] font-semibold text-ink-2 transition-colors hover:bg-canvas disabled:opacity-60 md:h-8 md:min-h-0"
            >
              <.check_icon />
              <span>Mark all read</span>
            </button>
          </div>
        </div>

        <button
          :if={@workspace_filter_id}
          type="button"
          id="activity-mobile-clear-workspace"
          phx-click="set_activity_workspace"
          phx-value-workspace_id="all"
          class="flex min-h-10 w-full items-center justify-between gap-2 border-t border-hairline px-4 text-[12px] md:hidden"
        >
          <span class="truncate">{(@scope && @scope.workspace && @scope.workspace.name) ||
            "Filtered workspace"}</span>
          <span class="shrink-0 font-semibold text-pine-fg">Show all workspaces</span>
        </button>

        <!-- Mobile triage filter bar (sidebar is hidden on < 768px) -->
        <div
          id="activity-mobile-filters"
          class="no-scrollbar flex h-[42px] items-center gap-4 overflow-x-auto border-t border-hairline bg-canvas/45 px-4 text-[12.5px] whitespace-nowrap md:hidden"
        >
          <button
            :for={
              {id, label, count, urgent?} <- [
                {"all", "All", @mobile_counts.all, false},
                {"needs", "Needs you", @mobile_counts.needs, @mobile_counts.needs > 0},
                {"running", "Live runs", @mobile_counts.running, false},
                {"unread", "Unread", @mobile_counts.unread, false}
              ]
            }
            id={"activity-mobile-filter-#{id}"}
            type="button"
            phx-click="set_activity_filter"
            phx-value-filter={id}
            aria-pressed={to_string(@filter == id)}
            class={[
              "flex h-full shrink-0 cursor-pointer items-center gap-1.5 border-b-2 transition-colors",
              @filter == id && "border-pine font-semibold text-pine-fg",
              @filter != id && "border-transparent font-medium text-muted hover:text-ink"
            ]}
          >
            <span>{label}</span>
            <span class={[
              "font-mono text-[11px] tabular-nums",
              (urgent? and @filter != id) &&
                "rounded-pill bg-caution-bg px-1.5 font-semibold text-caution-fg",
              not (urgent? and @filter != id) && "text-muted"
            ]}>
              {count}
            </span>
          </button>
        </div>
      </header>

      <div
        :if={@quick_reply_sent}
        id="activity-quick-reply-confirmed"
        role="status"
        class="border-b border-hairline border-l-[3px] border-l-pine bg-pine-bg/65 px-4 py-2.5 text-[12.5px] font-medium text-pine-fg sm:px-6"
      >
        Reply sent and thread marked as read.
      </div>

      <%= if @visible == [] do %>
        <div
          id="activity-empty-slate"
          class="flex min-h-0 flex-1 items-center justify-center overflow-y-auto p-6 text-center sm:p-8"
        >
          <div class="max-w-[440px]">
            <div class="mx-auto flex h-10 w-10 items-center justify-center rounded-full bg-pine-bg text-pine-fg">
              <.check_icon />
            </div>
            <h2 class="mt-3.5 font-display text-[20px] font-semibold text-ink">
              <%= if @filtered? and @activity_items != [] do %>
                Nothing in this view
              <% else %>
                You're all caught up
              <% end %>
            </h2>
            <p class="mt-1.5 text-[13.5px] leading-[1.55] text-muted">
              <%= if @filtered? and @activity_items != [] do %>
                No items match the current triage filter or workspace selection.
              <% else %>
                Paused Builder decisions, failed verifiers, active runs, and unread replies across all workspaces appear here.
              <% end %>
            </p>
            <div class="mt-5 flex flex-wrap items-center justify-center gap-2">
              <button
                :if={@filtered? and @activity_items != []}
                id="activity-reset-filters-btn"
                type="button"
                phx-click="reset_activity_filters"
                class="inline-flex min-h-[38px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3.5 text-[12.5px] font-semibold text-ink hover:bg-canvas md:h-8 md:min-h-0"
              >
                Show all activity
              </button>
              <button
                :if={@active_workspace != nil and not (@filtered? and @activity_items != [])}
                type="button"
                phx-click="start_new_thread"
                class="inline-flex min-h-[38px] cursor-pointer items-center gap-1.5 rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover md:h-8 md:min-h-0"
              >
                <span>Start a thread</span>
              </button>
              <.link
                :if={@active_workspace != nil and not (@filtered? and @activity_items != [])}
                patch={~p"/workspaces/#{@active_workspace.id}"}
                class="inline-flex min-h-[38px] items-center rounded-control border border-hairline-med bg-white px-3 text-[12.5px] font-semibold text-ink-2 hover:bg-canvas md:h-8 md:min-h-0"
              >
                Back to {@active_workspace.name}
              </.link>
            </div>
          </div>
        </div>
      <% else %>
        <div class="flex min-h-0 flex-1 flex-col overflow-hidden md:flex-row">
          <%!-- Left Triage Queue --%>
          <div
            id="activity-queue"
            class="flex max-h-[34%] min-h-0 w-full shrink-0 flex-col overflow-y-auto border-b border-hairline bg-white md:max-h-none md:w-[370px] md:border-r md:border-b-0 lg:w-[390px]"
          >
            <div :for={{group_label, group_kind, items} <- @groups}>
              <div class="border-b border-hairline bg-canvas/55 px-4 py-1.5 text-[11px] font-semibold uppercase tracking-wide text-muted">
                {group_label} · {length(items)}
              </div>
              <div class="divide-y divide-hairline border-b border-hairline">
                <button
                  :for={t <- items}
                  id={"activity-item-#{t.id}"}
                  type="button"
                  phx-click="select_activity_item"
                  phx-value-id={t.id}
                  aria-current={to_string(@selected != nil and @selected.id == t.id)}
                  class={[
                    "block w-full cursor-pointer border-l-[3px] px-4 py-3 text-left transition-colors focus:outline-none",
                    row_rail_class(group_kind, @selected != nil and @selected.id == t.id)
                  ]}
                >
                  <% {prefix, name} = Helpers.display_thread_parts(t) %>
                  <% preview = Map.get(@previews, t.id) %>
                  <% row_unread? = MapSet.member?(@unread_thread_ids, t.id) %>
                  <div class="flex items-center justify-between gap-2">
                    <span class="flex min-w-0 items-center gap-1.5">
                      <span
                        :if={row_unread?}
                        class="h-2 w-2 shrink-0 rounded-pill bg-pine"
                        aria-label="Unread"
                      ></span>
                      <span class={[
                        "truncate text-[13.5px] text-ink",
                        row_unread? && "font-bold",
                        not row_unread? && "font-semibold"
                      ]}>
                        <span class="font-mono text-muted">#</span><span class="font-normal text-muted">{prefix}</span>{name}
                      </span>
                    </span>
                    <span class="shrink-0 font-mono text-[11px] tabular-nums text-muted">
                      {activity_time_label(t, group_kind, @now)}
                    </span>
                  </div>
                  <div class="mt-0.5 flex items-center gap-1.5 text-[11.5px] text-muted">
                    <span class="truncate font-medium text-ink-2">
                      {(t.workspace && t.workspace.name) || "Workspace"}
                    </span>
                    <span aria-hidden="true">·</span>
                    <span class={[
                      "shrink-0",
                      group_kind == :needs && "font-semibold text-caution-fg",
                      group_kind == :running && "font-semibold text-pine-fg"
                    ]}>
                      {status_chip_label(t, group_kind)}
                    </span>
                  </div>
                  <p class="mt-1 line-clamp-2 text-[12.5px] leading-[1.45] text-ink-2">
                    {reason_summary(t, group_kind, preview)}
                  </p>
                </button>
              </div>
            </div>
          </div>

          <%!-- Right Live Context Preview --%>
          <section
            :if={@selected != nil}
            id="activity-preview"
            aria-label="Selected activity details"
            class="flex min-h-0 min-w-0 flex-1 flex-col overflow-hidden bg-white"
          >
            <% {sel_prefix, sel_name} = Helpers.display_thread_parts(@selected) %>
            <% sel_needs? = Helpers.needs_attention?(@selected) %>
            <% sel_running? = Helpers.working_thread?(@selected, @live_working_ids) %>
            <% sel_unread? = MapSet.member?(@unread_thread_ids, @selected.id) %>
            <% sel_kind =
              cond do
                sel_needs? -> :needs
                sel_running? -> :running
                true -> :unread
              end %>
            <% sel_preview = Map.get(@previews, @selected.id) %>

            <div class="shrink-0 border-b border-hairline bg-canvas/35 px-4 py-3 sm:px-6 sm:py-4">
              <div class="flex flex-wrap items-center justify-between gap-2.5 sm:gap-3">
                <div class="min-w-0 flex-1">
                  <div class="flex flex-wrap items-center gap-2">
                    <h2 class="break-words font-display text-[16px] font-semibold text-ink md:truncate md:text-[17px]">
                      <span class="font-mono text-muted">#</span><span class="font-normal text-muted">{sel_prefix}</span>{sel_name}
                    </h2>
                    <span class={[
                      "shrink-0 rounded-pill px-2 py-0.5 text-[11px] font-semibold",
                      sel_kind == :needs && "bg-caution-bg text-caution-fg",
                      sel_kind == :running && "bg-pine-bg text-pine-fg",
                      sel_kind == :unread && "bg-surface-2 text-ink-2"
                    ]}>
                      {status_chip_label(@selected, sel_kind)}
                    </span>
                  </div>
                  <div class="mt-1 flex flex-wrap items-center gap-x-2.5 gap-y-0.5 text-[12px] text-muted sm:text-[12.5px]">
                    <span class="font-medium text-ink-2">
                      {(@selected.workspace && @selected.workspace.name) || "Workspace"}
                    </span>
                    <code
                      :if={@selected.repo_path not in [nil, ""]}
                      class="rounded-badge bg-white px-1.5 py-0.5 font-mono text-[11px] text-ink-2 ring-1 ring-hairline"
                    >
                      {Helpers.repo_basename(@selected.repo_path)}
                    </code>
                    <span :if={sel_preview && sel_preview.actor}>
                      {sel_preview.actor}
                    </span>
                  </div>
                </div>

                <div class="flex shrink-0 items-center gap-2">
                  <button
                    :if={sel_needs?}
                    id="activity-clear-alert-btn"
                    type="button"
                    phx-click="clear_activity_alert"
                    phx-value-revision={@selected.alert_revision}
                    phx-value-id={@selected.id}
                    phx-disable-with="Clearing…"
                    class="inline-flex min-h-[36px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3 text-[12px] font-semibold text-ink-2 transition-colors hover:bg-canvas disabled:opacity-60 md:h-8 md:min-h-0"
                  >
                    Clear alert
                  </button>
                  <button
                    :if={sel_unread?}
                    id="activity-mark-read-btn"
                    type="button"
                    phx-click="mark_activity_read"
                    phx-value-id={@selected.id}
                    phx-disable-with="Marking…"
                    class="inline-flex min-h-[36px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3 text-[12px] font-semibold text-ink-2 transition-colors hover:bg-canvas disabled:opacity-60 md:h-8 md:min-h-0"
                  >
                    Mark read
                  </button>
                  <.link
                    id="activity-open-thread-btn"
                    patch={~p"/workspaces/#{@selected.workspace_id}/threads/#{@selected.id}"}
                    class="inline-flex min-h-[36px] items-center gap-1.5 rounded-control bg-cta px-3.5 text-[12px] font-semibold text-white transition-colors hover:bg-cta-hover md:h-8 md:min-h-0"
                  >
                    <span>Open thread</span>
                    <span aria-hidden="true">→</span>
                  </.link>
                </div>
              </div>
            </div>

            <div class="min-h-0 flex-1 space-y-4 overflow-y-auto px-4 pt-4 pb-6 sm:space-y-5 sm:p-6">
              <div class={[
                "border-l-[3px] px-4 py-3",
                sel_kind == :needs && "border-l-waypoint bg-caution-bg/50",
                sel_kind != :needs && "border-l-pine bg-pine-bg/45"
              ]}>
                <div class={[
                  "text-[11px] font-semibold uppercase tracking-wide",
                  sel_kind == :needs && "text-caution-fg",
                  sel_kind != :needs && "text-pine-fg"
                ]}>
                  Why this surfaced
                </div>
                <p class="mt-1 text-[13.5px] leading-[1.55] text-ink">
                  {surfaced_reason(@selected, sel_kind, sel_preview)}
                </p>
              </div>

              <div>
                <div class="text-[11.5px] font-semibold uppercase tracking-wide text-muted">
                  Latest output{if sel_preview && sel_preview.actor,
                    do: " · #{sel_preview.actor}",
                    else: ""}
                </div>
                <%= if sel_preview && sel_preview.body != "" do %>
                  <pre class="mt-2 overflow-x-auto whitespace-pre-wrap break-words border-l-[3px] border-l-border-strong bg-canvas/65 px-4 py-3 font-mono text-[12.5px] leading-[1.6] text-ink">{sel_preview.body}</pre>
                <% else %>
                  <p class="mt-2 border-l-[3px] border-l-border-strong bg-canvas/55 px-4 py-3 text-[13px] text-ink-2">
                    No messages posted yet. Open the thread to inspect the spec or run status, or send a quick note below.
                  </p>
                <% end %>
              </div>
            </div>

            <form
              id="activity-quick-reply-form"
              phx-submit="send_activity_quick_reply"
              class="shrink-0 border-t border-hairline bg-canvas/45 px-4 py-3 sm:px-6"
            >
              <input type="hidden" name="reply[thread_id]" value={@selected.id} />
              <div class="flex items-center gap-2">
                <% input_id = "activity-quick-reply-#{@selected.id}-#{@quick_reply_sent || 0}" %>
                <label for={input_id} class="sr-only">
                  Reply to #{sel_prefix}{sel_name}
                </label>
                <input
                  id={input_id}
                  type="text"
                  name="reply[body]"
                  autocomplete="off"
                  required
                  placeholder={"Reply or steer ##{sel_prefix}#{sel_name}…"}
                  class="min-h-[40px] min-w-0 flex-1 rounded-control border border-input-border bg-white px-3 text-[13.5px] text-ink placeholder:text-muted focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15 md:h-9 md:min-h-0 md:text-[13px]"
                />
                <button
                  id="activity-quick-reply-send"
                  type="submit"
                  phx-disable-with="Sending…"
                  class="inline-flex min-h-[40px] shrink-0 cursor-pointer items-center rounded-control border border-pine-border bg-pine-bg px-3.5 text-[12.5px] font-semibold text-pine-fg transition-colors hover:bg-pine-bg/80 disabled:opacity-60 md:h-9 md:min-h-0"
                >
                  Send
                </button>
              </div>
            </form>
          </section>
        </div>
      <% end %>
    </section>
    """
  end

  defp row_rail_class(:needs, true), do: "border-l-waypoint bg-caution-bg/45"
  defp row_rail_class(_, true), do: "border-l-pine bg-pine-bg/55"
  defp row_rail_class(:needs, false), do: "border-l-waypoint hover:bg-canvas/75"
  defp row_rail_class(:running, false), do: "border-l-pine hover:bg-canvas/75"
  defp row_rail_class(_, false), do: "border-l-transparent hover:bg-canvas/75"

  defp status_chip_label(t, :needs), do: Helpers.status_label(t.status)
  defp status_chip_label(_t, :running), do: "Running"

  defp status_chip_label(t, :unread) do
    case t.status do
      "pr_open" -> "PR open"
      "verified" -> "Verified"
      _ -> "Unread reply"
    end
  end

  defp activity_time_label(_t, :running, _now), do: "live"

  defp activity_time_label(t, _kind, now) do
    case t.updated_at do
      %DateTime{} = dt ->
        diff = max(DateTime.diff(now, dt, :second), 0)

        cond do
          diff < 60 -> "just now"
          diff < 3600 -> "#{div(diff, 60)}m ago"
          diff < 86_400 -> "#{div(diff, 3600)}h ago"
          true -> "#{div(diff, 86_400)}d ago"
        end

      _ ->
        ""
    end
  end

  defp surfaced_reason(%{status: "waiting_decision"}, :needs, _preview),
    do: "Builder paused and is waiting for your decision before continuing."

  defp surfaced_reason(%{status: "blocked"}, :needs, _preview),
    do: "This thread is blocked and needs your input before work can resume."

  defp surfaced_reason(%{status: "review"}, :needs, _preview),
    do: "Implementation finished and is ready for your review."

  defp surfaced_reason(t, :needs, _preview),
    do:
      "Status is #{Helpers.status_label(t.status)} — review the latest output below and choose next steps."

  defp surfaced_reason(_t, :running, _preview),
    do: "A live run is actively executing in an isolated checkout."

  defp surfaced_reason(_t, :unread, %{actor: actor}) when is_binary(actor) and actor != "",
    do: "New update from #{actor} since you last viewed this thread."

  defp surfaced_reason(_t, :unread, _preview),
    do: "New activity recorded since you last viewed this thread."

  defp reason_summary(t, :needs, preview) do
    case preview do
      %{body: body} when is_binary(body) and body != "" ->
        body |> String.replace(~r/\s+/, " ") |> String.slice(0, 220)

      _ ->
        "Status is #{Helpers.status_label(t.status)} — open this thread to review and decide next steps."
    end
  end

  defp reason_summary(_t, :running, preview) do
    case preview do
      %{body: body} when is_binary(body) and body != "" ->
        body |> String.replace(~r/\s+/, " ") |> String.slice(0, 220)

      _ ->
        "Live run is actively executing in an isolated checkout."
    end
  end

  defp reason_summary(_t, :unread, preview) do
    case preview do
      %{body: body} when is_binary(body) and body != "" ->
        body |> String.replace(~r/\s+/, " ") |> String.slice(0, 220)

      _ ->
        "New activity recorded since you last viewed this thread."
    end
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
end
