defmodule FactoryHarnessUiWeb.ThreadLive.ThreadTypeComponents do
  @moduledoc """
  Multi-Type Thread UI components (`Research`, `Design`, `Spec` provenance,
  Research Notes drawer, Design Artifacts & Preview drawer, and Linked Handoff modal).
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUiWeb.Markdown
  alias FactoryHarnessUiWeb.ThreadLive.{Components, EpicComponents, Helpers}

  # --- Type & Utility Icons ---

  attr :type, :string, default: "spec"
  attr :class, :string, default: "h-3.5 w-3.5 shrink-0"

  def thread_type_icon(assigns) do
    ~H"""
    <%= case @type do %>
      <% "research" -> %>
        <svg
          class={@class}
          viewBox="0 0 16 16"
          fill="none"
          stroke="currentColor"
          stroke-width="1.6"
          stroke-linecap="round"
          stroke-linejoin="round"
          aria-hidden="true"
        >
          <circle cx="7" cy="7" r="4.25" />
          <path d="m10.2 10.2 3.1 3.1" />
        </svg>
      <% "design" -> %>
        <svg
          class={@class}
          viewBox="0 0 16 16"
          fill="none"
          stroke="currentColor"
          stroke-width="1.6"
          stroke-linecap="round"
          stroke-linejoin="round"
          aria-hidden="true"
        >
          <rect x="2.25" y="2.75" width="11.5" height="10.5" rx="1.5" />
          <path d="M2.25 6h11.5M6.25 6v7.25" />
        </svg>
      <% _ -> %>
        <svg
          class={@class}
          viewBox="0 0 16 16"
          fill="none"
          stroke="currentColor"
          stroke-width="1.6"
          stroke-linecap="round"
          stroke-linejoin="round"
          aria-hidden="true"
        >
          <path d="M6.2 2.5 4.8 13.5M11.2 2.5 9.8 13.5M2.7 6h10.8M2.3 10h10.8" />
        </svg>
    <% end %>
    """
  end

  defp arrow_right_icon(assigns) do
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
      <path d="M3.5 8h9M9 4.5 12.5 8 9 11.5" />
    </svg>
    """
  end

  defp arrow_left_icon(assigns) do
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
      <path d="M12.5 8h-9M7 4.5 3.5 8 7 11.5" />
    </svg>
    """
  end

  defp external_icon(assigns) do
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
      <path d="M9.5 2.5h4v4M13.5 2.5 7.5 8.5M12 9.2v4.3H2.5V4h4.3" />
    </svg>
    """
  end

  defp link_icon(assigns) do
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
      <path d="M6.5 9.5 9.5 6.5M7 4.8l1.3-1.3a2.6 2.6 0 1 1 3.7 3.7L10.7 8.5M9 11.2l-1.3 1.3a2.6 2.6 0 1 1-3.7-3.7L5.3 7.5" />
    </svg>
    """
  end

  defp file_icon(assigns) do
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

  defp pin_icon(assigns) do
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
      <path d="M9.8 2.2 13.8 6.2 11 7.4 9.6 11 5 6.4 8.6 5ZM7.2 8.8 3 13" />
    </svg>
    """
  end

  defp code_icon(assigns) do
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
      <path d="m5.5 4.5-3 3.5 3 3.5M10.5 4.5l3 3.5-3 3.5" />
    </svg>
    """
  end

  defp plus_icon(assigns) do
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
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="m4.5 4.5 7 7M11.5 4.5l-7 7" />
    </svg>
    """
  end

  defp knowledge_actions(assigns) do
    assigns =
      assigns
      |> assign_new(:proactive_pending_count, fn -> 0 end)
      |> assign_new(:sidebar_mode, fn -> nil end)

    ~H"""
    <button
      :for={std_file <- FactoryHarnessUi.ThreadKnowledge.missing_standard_files(@spec_files)}
      id={"#{@kind}-create-knowledge-#{String.replace(std_file, ".", "-")}"}
      type="button"
      phx-click="ensure_thread_knowledge_file"
      phx-value-filename={std_file}
      class="inline-flex h-7 shrink-0 cursor-pointer items-center gap-1 whitespace-nowrap rounded-control px-2 text-[12px] font-medium text-muted transition-colors hover:bg-surface-2 hover:text-pine-fg"
    >
      <span>+ {std_file}</span>
    </button>
    <button
      id="thread-proactive-toggle"
      type="button"
      phx-click="toggle_proactive_tray"
      aria-pressed={to_string(@sidebar_mode == :proactive_tray)}
      class={[
        "inline-flex h-7 shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control px-2 text-[12px] transition-colors",
        @sidebar_mode == :proactive_tray && "bg-pine-bg font-semibold text-pine-fg",
        @sidebar_mode != :proactive_tray && "font-medium text-muted hover:bg-surface-2 hover:text-ink"
      ]}
    >
      <span>Scout</span>
      <span
        :if={@proactive_pending_count > 0}
        id="thread-proactive-badge"
        class="rounded-pill bg-pine-bg px-1.5 py-0.5 font-mono text-[10px] font-bold leading-none text-pine-fg"
      >
        {@proactive_pending_count}
      </span>
    </button>
    """
  end

  defp chevron_down_icon(assigns) do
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
      <path d="M4.5 6.5 8 10l3.5-3.5" />
    </svg>
    """
  end

  defp expand_icon(assigns) do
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
      <path d="M9.5 2.5h4v4M6.5 13.5h-4v-4M13.5 2.5 9 7M2.5 13.5 7 9" />
    </svg>
    """
  end

  # --- Shared Provenance Backlink Pill (← From research/design: slug) ---

  attr :thread, :map, required: true
  attr :source_thread, :map, required: true

  def provenance_pill(assigns) do
    source_label =
      case Helpers.thread_type(assigns.source_thread) do
        "research" -> "From research"
        "design" -> "From design"
        _ -> "From spec"
      end

    assigns = assign(assigns, :source_label, source_label)

    ~H"""
    <.link
      id="provenance-backlink"
      patch={~p"/workspaces/#{@thread.workspace_id}/threads/#{@source_thread.id}"}
      class="inline-flex h-7 shrink-0 items-center gap-1.5 whitespace-nowrap rounded-pill border border-pine-border bg-pine-bg px-2.5 text-[12px] font-medium text-pine-fg hover:bg-pine-bg/80"
    >
      <.arrow_left_icon />
      <span>
        {@source_label}: <b class="font-mono font-semibold">{@source_thread.slug}</b>
      </span>
    </.link>
    """
  end

  # --- Shared Spawned Thread Backlink Pills ---

  attr :thread, :map, required: true
  attr :spawned_threads, :list, default: []

  def spawned_pills(assigns) do
    ~H"""
    <span
      :if={@spawned_threads != []}
      class="mx-1 h-4 w-px shrink-0 bg-border"
      aria-hidden="true"
    ></span>
    <.link
      :for={spawned <- @spawned_threads}
      id={"spawned-backlink-#{spawned.id}"}
      patch={~p"/workspaces/#{@thread.workspace_id}/threads/#{spawned.id}"}
      class="inline-flex h-7 shrink-0 items-center gap-1.5 whitespace-nowrap rounded-pill border border-pine-border bg-pine-bg px-2.5 text-[12px] font-medium text-pine-fg hover:bg-pine-bg/80"
    >
      <.link_icon />
      <span>
        Spawned {Helpers.thread_type(spawned)}: <b class="font-mono font-semibold">#{spawned.slug}</b>
      </span>
    </.link>
    """
  end

  # --- Research Thread Header (Concept A: Unified 2-Row Slack Header) ---

  attr :thread, :map, required: true
  attr :source_thread, :map, default: nil
  attr :spawned_threads, :list, default: []
  attr :spec_files, :list, default: []
  attr :sidebar_mode, :atom, default: nil
  attr :sidebar_file, :string, default: nil
  attr :planner_active?, :boolean, default: false
  attr :primary_cta, :atom, required: true
  attr :epics, :list, default: []
  attr :epic_picker_open?, :boolean, default: false
  attr :epic_picker_query, :string, default: ""
  attr :lineage_chain, :list, default: []
  attr :header_popover, :atom, default: nil
  attr :shared_linked?, :boolean, default: false
  attr :shared_people, :list, default: []
  attr :shared_status, :atom, default: :syncing
  attr :shared_queued, :integer, default: 0
  attr :shared_policy, :map, default: %{}
  attr :proactive_pending_count, :integer, default: 0
  attr :proactive_enabled?, :boolean, default: false

  def research_header(assigns) do
    notes_open? = assigns.sidebar_mode in [:file_view, :file_edit, :research_notes]
    notes_count = length(assigns.spec_files)
    handoff_open? = assigns.header_popover == :handoff

    assigns =
      assigns
      |> assign(:notes_open?, notes_open?)
      |> assign(:notes_count, notes_count)
      |> assign(:handoff_open?, handoff_open?)

    ~H"""
    <header class="shrink-0 border-b border-border bg-white">
      <div class="flex h-[52px] items-center justify-between gap-3 px-5">
        <div class="flex min-w-0 items-center gap-2">
          <Components.header_thread_title thread={@thread} />
          <%= cond do %>
            <% @thread.archived_at != nil -> %>
              <span
                id="header-archived-pill"
                class="inline-flex h-5 shrink-0 items-center rounded-pill bg-caution-bg px-2 text-[11.5px] font-semibold text-caution-fg"
              >
                Archived
              </span>
            <% @planner_active? -> %>
              <span class="inline-flex h-5 shrink-0 items-center gap-1.5 rounded-pill bg-pine-bg px-2 text-[11.5px] font-semibold text-pine-fg">
                <span class="h-1.5 w-1.5 animate-pulse rounded-full bg-pine"></span>
                <span>Researching</span>
              </span>
            <% true -> %>
              <span class="inline-flex h-5 shrink-0 items-center rounded-pill bg-surface px-2 text-[11.5px] font-medium text-muted">
                Research
              </span>
          <% end %>
        </div>

        <div class="relative flex shrink-0 items-center gap-1.5">
          <Components.header_shared_avatars
            :if={@shared_linked?}
            people={@shared_people}
            status={@shared_status}
            queued={@shared_queued}
          />

          <button
            :if={@thread.archived_at != nil}
            id="unarchive-thread-btn"
            type="button"
            phx-click="unarchive_thread"
            phx-value-id={@thread.id}
            class="inline-flex h-8 shrink-0 cursor-pointer items-center rounded-control border border-pine-border bg-pine-bg px-2.5 text-[12.5px] font-semibold text-pine-fg hover:underline"
          >
            Restore channel
          </button>

          <Components.header_checkout_popover
            thread={@thread}
            header_popover={@header_popover}
            shared_linked?={@shared_linked?}
            shared_people={@shared_people}
            shared_status={@shared_status}
            shared_queued={@shared_queued}
            shared_policy={@shared_policy}
          />

          <div
            class="relative shrink-0"
            phx-click-away={if @handoff_open?, do: JS.push("close_header_popover"), else: nil}
          >
            <div class={[
              "inline-flex h-8 shrink-0 items-stretch overflow-hidden rounded-control",
              @primary_cta == :handoff_create_spec && "bg-cta text-white",
              @primary_cta != :handoff_create_spec && "border border-border-strong bg-white text-ink"
            ]}>
              <button
                id="research-create-spec-btn"
                type="button"
                phx-click="open_handoff_modal"
                phx-value-target="spec"
                class={[
                  "inline-flex h-full cursor-pointer items-center gap-1 whitespace-nowrap px-3 text-[12.5px] font-semibold transition-colors",
                  @primary_cta == :handoff_create_spec && "hover:bg-cta-hover",
                  @primary_cta != :handoff_create_spec && "hover:bg-surface"
                ]}
              >
                <span>Create spec</span>
              </button>
              <button
                id="research-handoff-menu-btn"
                type="button"
                phx-click="toggle_header_popover"
                phx-value-name="handoff"
                aria-expanded={to_string(@handoff_open?)}
                aria-haspopup="menu"
                aria-label="More handoff targets"
                class={[
                  "inline-flex h-full w-7 cursor-pointer items-center justify-center border-l transition-colors",
                  @primary_cta == :handoff_create_spec && "border-white/25 hover:bg-cta-hover",
                  @primary_cta != :handoff_create_spec && "border-border hover:bg-surface"
                ]}
              >
                <.chevron_down_icon />
              </button>
            </div>

            <div
              :if={@handoff_open?}
              id="research-handoff-menu"
              data-header-popover-panel="handoff"
              role="menu"
              aria-label="Handoff targets"
              class="absolute right-0 top-9 z-40 w-[256px] rounded-panel border border-border-strong bg-white p-1.5 shadow-[0_12px_32px_rgba(19,32,48,0.16)]"
            >
              <div class="px-2.5 py-1 text-[11px] font-semibold uppercase tracking-wide text-muted">
                Hand off thread to
              </div>
              <button
                type="button"
                phx-click="open_handoff_modal"
                phx-value-target="spec"
                class="flex w-full cursor-pointer flex-col rounded-control px-2.5 py-2 text-left hover:bg-canvas"
              >
                <span class="text-[13px] font-semibold text-ink">Create spec →</span>
                <span class="text-[11.5px] text-muted">Carry findings into a runnable spec thread</span>
              </button>
              <button
                id="research-start-design-btn"
                type="button"
                phx-click="open_handoff_modal"
                phx-value-target="design"
                class="flex w-full cursor-pointer flex-col rounded-control px-2.5 py-2 text-left hover:bg-canvas"
              >
                <span class="text-[13px] font-semibold text-ink">Start design →</span>
                <span class="text-[11.5px] text-muted">Explore UI prototypes from this research</span>
              </button>
              <button
                id="research-create-epic-btn"
                type="button"
                phx-click="open_spawn_epic_modal"
                class="flex w-full cursor-pointer flex-col rounded-control px-2.5 py-2 text-left hover:bg-canvas"
              >
                <span class="text-[13px] font-semibold text-ink">Create epic →</span>
                <span class="text-[11.5px] text-muted">Fan out into an epic with multiple specs</span>
              </button>
            </div>
          </div>

          <Components.header_more_menu thread={@thread} header_popover={@header_popover} />
        </div>
      </div>

      <div
        role="group"
        aria-label="Pinned research context"
        class="flex h-[40px] items-center justify-between gap-2 border-t border-border/80 bg-canvas/55 px-5"
      >
        <div class="no-scrollbar bookmarks-fade flex min-w-0 flex-1 items-center gap-1 overflow-x-auto pr-3">
          <span class="mr-0.5 shrink-0 text-muted" title="Pinned to channel"><.pin_icon /></span>

          <button
            :for={file <- @spec_files}
            type="button"
            phx-click="open_file"
            phx-value-filename={file.name}
            aria-pressed={to_string(@notes_open? and @sidebar_file == file.name)}
            class={[
              "inline-flex h-7 shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control px-2 text-[12.5px] transition-colors",
              (@notes_open? and @sidebar_file == file.name) && "bg-pine-bg font-semibold text-pine-fg",
              not (@notes_open? and @sidebar_file == file.name) &&
                "font-medium text-ink-2 hover:bg-surface-2 hover:text-ink"
            ]}
          >
            <.file_icon />
            <span class="max-w-[180px] truncate">{file.name}</span>
          </button>

          <button
            :if={@spec_files == []}
            type="button"
            phx-click="create_research_note"
            phx-value-filename="findings.md"
            class="inline-flex h-7 shrink-0 cursor-pointer items-center gap-1 whitespace-nowrap rounded-control px-2 text-[12.5px] font-medium text-pine-fg hover:bg-pine-bg"
          >
            <.plus_icon />
            <span>New findings.md</span>
          </button>

          <.knowledge_actions
            spec_files={@spec_files}
            kind="research"
            proactive_pending_count={@proactive_pending_count}
            sidebar_mode={@sidebar_mode}
          />

          <button
            id="research-notes-toggle"
            type="button"
            phx-click="toggle_research_notes"
            aria-pressed={to_string(@notes_open?)}
            class={[
              "inline-flex h-7 shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control px-2 text-[12.5px] transition-colors",
              @notes_open? && "bg-pine-bg font-semibold text-pine-fg",
              !@notes_open? && "font-medium text-ink-2 hover:bg-surface-2 hover:text-ink"
            ]}
          >
            <.file_icon />
            <span>Notes</span>
            <span class="rounded-badge bg-white px-1.5 font-mono text-[11px] text-muted ring-1 ring-border">
              {@notes_count}
            </span>
          </button>
        </div>

        <div class="relative flex shrink-0 items-center gap-1.5 border-l border-border/80 pl-2">
          <Components.header_lineage_popover
            thread={@thread}
            source_thread={@source_thread}
            spawned_threads={@spawned_threads}
            lineage_chain={@lineage_chain}
            header_popover={@header_popover}
          />
          <EpicComponents.thread_epic_picker
            thread={@thread}
            epics={@epics}
            picker_open?={@epic_picker_open?}
            filter_query={@epic_picker_query}
          />
        </div>
      </div>
    </header>
    """
  end

  # --- Design Thread Header (Concept A: Unified 2-Row Slack Header) ---

  attr :thread, :map, required: true
  attr :source_thread, :map, default: nil
  attr :spawned_threads, :list, default: []
  attr :spec_files, :list, default: []
  attr :design_package, :map, default: nil
  attr :design_path_input, :string, default: ""
  attr :editing_design_path?, :boolean, default: false
  attr :sidebar_mode, :atom, default: nil
  attr :sidebar_file, :string, default: nil
  attr :planner_active?, :boolean, default: false
  attr :primary_cta, :atom, required: true
  attr :epics, :list, default: []
  attr :epic_picker_open?, :boolean, default: false
  attr :epic_picker_query, :string, default: ""
  attr :lineage_chain, :list, default: []
  attr :header_popover, :atom, default: nil
  attr :shared_linked?, :boolean, default: false
  attr :shared_people, :list, default: []
  attr :shared_status, :atom, default: :syncing
  attr :shared_queued, :integer, default: 0
  attr :shared_policy, :map, default: %{}

  attr :system, :map, default: nil
  attr :systems, :list, default: []
  attr :expanded, :boolean, default: false
  attr :audit, :map, default: nil
  attr :readiness_open?, :boolean, default: false
  attr :undo, :any, default: nil
  attr :proactive_pending_count, :integer, default: 0
  attr :proactive_enabled?, :boolean, default: false

  def design_header(assigns) do
    artifacts_open? = assigns.sidebar_mode in [:design_artifacts, :design_preview]
    screens = (assigns.design_package && assigns.design_package.screens) || []
    screen_count = length(screens)
    has_brief? = assigns.design_package != nil and not is_nil(assigns.design_package.brief_path)
    handoff_open? = assigns.header_popover == :handoff

    linked? =
      is_binary(assigns.thread.design_package_path) and assigns.thread.design_package_path != ""

    show_path_bar? = not linked? or assigns.editing_design_path?

    assigns =
      assigns
      |> assign(:artifacts_open?, artifacts_open?)
      |> assign(:screen_count, screen_count)
      |> assign(:has_brief?, has_brief?)
      |> assign(:linked?, linked?)
      |> assign(:show_path_bar?, show_path_bar?)
      |> assign(:handoff_open?, handoff_open?)

    ~H"""
    <header class="shrink-0 border-b border-border bg-white">
      <div class="flex h-[52px] items-center justify-between gap-2.5 px-4 sm:gap-3 sm:px-5">
        <div class="flex min-w-0 items-center gap-2">
          <Components.header_thread_title thread={@thread} />
          <%= cond do %>
            <% @thread.archived_at != nil -> %>
              <span
                id="header-archived-pill"
                class="inline-flex h-5 shrink-0 items-center rounded-pill bg-caution-bg px-2 text-[11.5px] font-semibold text-caution-fg"
              >
                Archived
              </span>
            <% @planner_active? -> %>
              <span class="inline-flex h-5 shrink-0 items-center gap-1.5 rounded-pill bg-pine-bg px-2 text-[11.5px] font-semibold text-pine-fg">
                <span class="h-1.5 w-1.5 animate-pulse rounded-full bg-pine"></span>
                <span>Designing</span>
              </span>
            <% true -> %>
              <span class="hidden h-5 shrink-0 items-center rounded-pill bg-surface px-2 text-[11.5px] font-medium text-muted md:inline-flex">
                Design studio
              </span>
          <% end %>
        </div>

        <div class="relative flex shrink-0 items-center gap-1.5">
          <Components.header_shared_avatars
            :if={@shared_linked?}
            people={@shared_people}
            status={@shared_status}
            queued={@shared_queued}
          />

          <button
            :if={@thread.archived_at != nil}
            id="unarchive-thread-btn"
            type="button"
            phx-click="unarchive_thread"
            phx-value-id={@thread.id}
            class="inline-flex h-8 shrink-0 cursor-pointer items-center rounded-control border border-pine-border bg-pine-bg px-2.5 text-[12.5px] font-semibold text-pine-fg hover:underline"
          >
            Restore channel
          </button>

          <div class={if @expanded, do: "hidden md:contents", else: "contents"}>
            <Components.header_checkout_popover
              thread={@thread}
              header_popover={@header_popover}
              shared_linked?={@shared_linked?}
              shared_people={@shared_people}
              shared_status={@shared_status}
              shared_queued={@shared_queued}
              shared_policy={@shared_policy}
            />
          </div>

          <div
            class={["relative shrink-0", @expanded && "hidden md:block"]}
            phx-click-away={if @handoff_open?, do: JS.push("close_header_popover"), else: nil}
          >
            <div class={[
              "inline-flex h-8 shrink-0 items-stretch overflow-hidden rounded-control",
              @primary_cta == :handoff_create_spec && "bg-cta text-white",
              @primary_cta != :handoff_create_spec && "border border-border-strong bg-white text-ink"
            ]}>
              <button
                id="design-create-spec-btn"
                type="button"
                phx-click="open_handoff_modal"
                phx-value-target="spec"
                class={[
                  "inline-flex h-full cursor-pointer items-center gap-1 whitespace-nowrap px-3 text-[12.5px] font-semibold transition-colors",
                  @primary_cta == :handoff_create_spec && "hover:bg-cta-hover",
                  @primary_cta != :handoff_create_spec && "hover:bg-surface"
                ]}
              >
                <span>Create spec</span>
              </button>
              <button
                id="design-handoff-menu-btn"
                type="button"
                phx-click="toggle_header_popover"
                phx-value-name="handoff"
                aria-expanded={to_string(@handoff_open?)}
                aria-haspopup="menu"
                aria-label="More handoff targets"
                class={[
                  "inline-flex h-full w-7 cursor-pointer items-center justify-center border-l transition-colors",
                  @primary_cta == :handoff_create_spec && "border-white/25 hover:bg-cta-hover",
                  @primary_cta != :handoff_create_spec && "border-border hover:bg-surface"
                ]}
              >
                <.chevron_down_icon />
              </button>
            </div>

            <div
              :if={@handoff_open?}
              id="design-handoff-menu"
              data-header-popover-panel="handoff"
              role="menu"
              aria-label="Handoff targets"
              class="absolute right-0 top-9 z-40 w-[256px] rounded-panel border border-border-strong bg-white p-1.5 shadow-[0_12px_32px_rgba(19,32,48,0.16)]"
            >
              <div class="px-2.5 py-1 text-[11px] font-semibold uppercase tracking-wide text-muted">
                Hand off thread to
              </div>
              <button
                type="button"
                phx-click="open_handoff_modal"
                phx-value-target="spec"
                class="flex w-full cursor-pointer flex-col rounded-control px-2.5 py-2 text-left hover:bg-canvas"
              >
                <span class="text-[13px] font-semibold text-ink">Create spec →</span>
                <span class="text-[11.5px] text-muted">Hand off verified screens to a runnable spec</span>
              </button>
              <button
                id="design-create-epic-btn"
                type="button"
                phx-click="open_spawn_epic_modal"
                class="flex w-full cursor-pointer flex-col rounded-control px-2.5 py-2 text-left hover:bg-canvas"
              >
                <span class="text-[13px] font-semibold text-ink">Create epic →</span>
                <span class="text-[11.5px] text-muted">Fan out screens into an epic + multi-spec plan</span>
              </button>
            </div>
          </div>

          <Components.header_more_menu
            thread={@thread}
            header_popover={@header_popover}
            design_linked?={@linked?}
            design_undo={@undo}
          />
        </div>
      </div>

      <div
        role="group"
        aria-label="Pinned design package"
        class={[
          "h-[40px] items-center justify-between gap-2 border-t border-border/80 bg-canvas/55 px-4 sm:px-5",
          @expanded && "hidden md:flex",
          not @expanded && "flex"
        ]}
      >
        <div class="no-scrollbar bookmarks-fade flex min-w-0 flex-1 items-center gap-1 overflow-x-auto pr-3">
          <span class="mr-0.5 shrink-0 text-muted" title="Pinned to channel"><.pin_icon /></span>

          <button
            :if={@has_brief?}
            type="button"
            phx-click="open_design_brief"
            class="inline-flex h-7 shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control px-2 text-[12.5px] font-medium text-ink-2 hover:bg-surface-2 hover:text-ink"
          >
            <.file_icon />
            <span>{Path.basename(@design_package.brief_path)}</span>
          </button>

          <button
            id="design-artifacts-toggle"
            type="button"
            phx-click="toggle_design_artifacts"
            aria-pressed={to_string(@artifacts_open?)}
            class={[
              "inline-flex h-7 shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control px-2 text-[12.5px] transition-colors",
              @artifacts_open? && "bg-pine-bg font-semibold text-pine-fg",
              !@artifacts_open? && "font-medium text-ink-2 hover:bg-surface-2 hover:text-ink"
            ]}
          >
            <.thread_type_icon type="design" />
            <span>{@screen_count} {if @screen_count == 1, do: "screen", else: "screens"}</span>
          </button>

          <button
            :if={!@linked?}
            type="button"
            phx-click="studio_create"
            class="inline-flex h-7 shrink-0 cursor-pointer items-center gap-1 whitespace-nowrap rounded-control px-2 text-[12.5px] font-medium text-pine-fg hover:bg-pine-bg"
          >
            <.plus_icon />
            <span>Create package</span>
          </button>

          <button
            :if={@linked?}
            type="button"
            phx-click="studio_expand"
            aria-pressed={to_string(@expanded)}
            class={[
              "inline-flex h-7 shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control px-2 text-[12.5px] transition-colors",
              @expanded && "bg-pine-bg font-semibold text-pine-fg",
              !@expanded && "font-medium text-ink-2 hover:bg-surface-2 hover:text-ink"
            ]}
          >
            <.expand_icon />
            <span>{if @expanded, do: "Collapse stage", else: "Expand stage"}</span>
          </button>

          <button
            :if={@linked? && @audit}
            id="design-readiness-toggle"
            type="button"
            phx-click="studio_readiness"
            aria-pressed={to_string(@readiness_open?)}
            class={[
              "inline-flex h-7 shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control px-2 text-[12.5px] transition-colors",
              @readiness_open? && "bg-pine-bg font-semibold text-pine-fg",
              !@readiness_open? && "font-medium text-ink-2 hover:bg-surface-2 hover:text-ink"
            ]}
          >
            <span
              :if={@audit.unavailable > 0 || @audit.drift_count > 0}
              class="h-1.5 w-1.5 rounded-full bg-caution-fg"
              aria-hidden="true"
            ></span>
            <span>
              {cond do
                @audit.unavailable > 0 -> "Readiness · Incomplete"
                @audit.screens == [] -> "Readiness · No screens"
                @audit.drift_count > 0 -> "Readiness · #{@audit.drift_count} drift"
                true -> "Readiness · Clean"
              end}
            </span>
          </button>

          <button
            :for={file <- @spec_files}
            type="button"
            phx-click="open_file"
            phx-value-filename={file.name}
            class={[
              "inline-flex h-7 shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control px-2 text-[12.5px] transition-colors",
              (@sidebar_mode in [:file_view, :file_edit] and @sidebar_file == file.name) &&
                "bg-pine-bg font-semibold text-pine-fg",
              not (@sidebar_mode in [:file_view, :file_edit] and @sidebar_file == file.name) &&
                "font-medium text-ink-2 hover:bg-surface-2 hover:text-ink"
            ]}
          >
            <.file_icon />
            <span class="max-w-[160px] truncate">{file.name}</span>
          </button>

          <span class="mx-1 h-3.5 w-px shrink-0 bg-border" aria-hidden="true"></span>

          <.knowledge_actions
            spec_files={@spec_files}
            kind="design"
            proactive_pending_count={@proactive_pending_count}
            sidebar_mode={@sidebar_mode}
          />

          <form id="studio-bind" phx-change="studio_bind" class="relative shrink-0">
            <select
              name="system"
              aria-label="Design system"
              class="h-7 cursor-pointer appearance-none rounded-control border border-border bg-white pl-2.5 pr-7 text-[12px] font-medium text-ink-2 transition-colors hover:bg-surface focus:border-pine focus:outline-none"
            >
              <option value="" selected={!@thread.design_system_id}>
                {if !@thread.design_system_id && @system,
                  do: "#{@system.name} (default)",
                  else: "Default system"}
              </option>
              <option
                :for={system <- @systems}
                value={system.id}
                selected={system.id == @thread.design_system_id}
              >
                {system.name}
              </option>
            </select>
            <span
              class="pointer-events-none absolute right-2 top-1/2 -translate-y-1/2 text-muted"
              aria-hidden="true"
            >
              <.chevron_down_icon />
            </span>
          </form>
        </div>

        <div class="relative flex shrink-0 items-center gap-1.5 border-l border-border/80 pl-2">
          <Components.header_lineage_popover
            thread={@thread}
            source_thread={@source_thread}
            spawned_threads={@spawned_threads}
            lineage_chain={@lineage_chain}
            header_popover={@header_popover}
          />
          <EpicComponents.thread_epic_picker
            thread={@thread}
            epics={@epics}
            picker_open?={@epic_picker_open?}
            filter_query={@epic_picker_query}
          />
        </div>
      </div>

      <div
        :if={@show_path_bar?}
        id="design-package-link-bar"
        class="border-t border-border bg-canvas px-5 py-2"
      >
        <form
          id="design-package-path-form"
          phx-submit="update_design_package_path"
          class="flex flex-wrap items-center gap-2"
        >
          <label
            for="design-package-path-input"
            class="shrink-0 text-[12.5px] font-semibold text-ink-2"
          >
            Design package path
          </label>
          <input
            id="design-package-path-input"
            name="design_package_path"
            type="text"
            value={@design_path_input}
            placeholder="/path/to/designs/package"
            class="h-8 min-w-[220px] flex-1 rounded-control border border-input-border bg-white px-2.5 font-mono text-[12px] text-ink placeholder:text-sublabel focus:border-pine focus:outline-none"
          />
          <button
            type="submit"
            phx-disable-with="Linking…"
            class="inline-flex h-8 shrink-0 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface disabled:cursor-wait disabled:opacity-60"
          >
            Link package
          </button>
          <button
            :if={@linked?}
            type="button"
            phx-click="toggle_design_path_editor"
            class="inline-flex h-8 shrink-0 items-center rounded-control px-2 text-[12.5px] font-medium text-muted hover:bg-surface hover:text-ink"
          >
            Cancel
          </button>
        </form>
        <p
          :if={@linked? and @design_package != nil and not @design_package.valid?}
          class="mt-1 text-[12px] font-medium text-caution-fg"
        >
          {@design_package.error}
        </p>
      </div>
    </header>
    """
  end

  # --- Unified Exploration Composer for Research & Design (Sibling Main Channel Composer) ---

  attr :thread, :map, required: true
  attr :composer_body, :string, default: ""
  attr :planner_active?, :boolean, default: false
  attr :sidebar_open?, :boolean, default: false
  attr :composer_roles_open?, :boolean, default: false
  attr :model_catalog, :map, default: %{}
  attr :preferred_models, :list, default: []
  attr :credential_statuses, :list, default: []
  attr :open_role, :atom, default: nil
  attr :control_view, :string, default: "preferred"
  attr :control_search, :string, default: ""
  attr :clamp_notice, :map, default: nil
  attr :planner_other_open?, :boolean, default: false
  attr :planner_other_value, :string, default: ""
  attr :planner_other_error, :string, default: nil
  attr :planner_other_location, :string, default: nil
  attr :workspace, :map, default: nil
  attr :composer_catalog_json, :string, default: "{}"
  attr :chat_uploads, :any, default: nil
  attr :staged_attachments, :list, default: []
  attr :design_chips, :list, default: []

  def exploration_composer(assigns) do
    design? = Helpers.design_thread?(assigns.thread)
    {prefix, name} = Helpers.display_thread_parts(assigns.thread)
    channel_display = "##{prefix}#{name}"

    has_chips? =
      (assigns.chat_uploads != nil and assigns.chat_uploads.entries != []) or
        assigns.staged_attachments != [] or
        assigns.design_chips != []

    assigns =
      assigns
      |> assign(:design?, design?)
      |> assign(:channel_display, channel_display)
      |> assign(:has_chips?, has_chips?)
      |> assign(
        :placeholder,
        if(design?,
          do: "Share feedback or iterate on screens… (@ tag model or teammate, / skill)",
          else: "Message #{channel_display}… (@ tag model or teammate, # channel, / skill)"
        )
      )

    ~H"""
    <div class="shrink-0 bg-white px-6 pb-4 pt-1">
      <div
        data-composer-root="true"
        class="relative grid w-full grid-cols-[auto_minmax(0,1fr)] rounded-[12px] border border-border-strong bg-white shadow-[0_1px_3px_rgba(19,32,48,0.04)] transition-all focus-within:border-pine focus-within:ring-2 focus-within:ring-pine/15"
      >
        <form
          id="thread-composer-form"
          class="contents"
          phx-submit="send_message"
          phx-change="composer_change"
        >
          <div
            :if={@has_chips?}
            id="composer-attachments-strip"
            aria-label={if @design_chips != [], do: "Design attachments", else: "Attachments"}
            class="col-span-2 flex flex-wrap items-center gap-1.5 rounded-t-[11px] border-b border-border/80 bg-canvas/70 px-3 py-2 text-[12px]"
          >
            <span
              :for={entry <- (@chat_uploads && @chat_uploads.entries) || []}
              class="inline-flex h-6 items-center gap-1.5 rounded-badge border border-pine-border bg-pine-bg px-2 font-mono text-[11.5px] text-pine-fg"
            >
              <span class="max-w-[180px] truncate">{entry.client_name}</span>
              <span class="text-[10.5px] opacity-75">{entry.progress}%</span>
              <button
                type="button"
                phx-click="cancel_chat_upload"
                phx-value-ref={entry.ref}
                aria-label={"Remove #{entry.client_name}"}
                class="cursor-pointer font-sans font-bold hover:text-error-fg"
              >
                ×
              </button>
            </span>
            <span
              :for={att <- @staged_attachments}
              class="inline-flex h-6 items-center gap-1.5 rounded-badge border border-border-strong bg-white px-2 font-mono text-[11.5px] text-ink-2"
            >
              <span class="max-w-[180px] truncate">{att.filename}</span>
              <button
                type="button"
                phx-click="remove_staged_attachment"
                phx-value-id={att.id}
                aria-label={"Remove #{att.filename}"}
                class="cursor-pointer font-sans font-bold text-muted hover:text-error-fg"
              >
                ×
              </button>
            </span>
            <span
              :for={chip <- @design_chips}
              class="inline-flex h-6 items-center gap-1.5 rounded-badge border border-border bg-white px-2 text-[11.5px] font-medium text-ink-2"
            >
              <span class="h-1.5 w-1.5 rounded-full bg-pine" aria-hidden="true"></span>
              <span>{chip.label}</span>
              <button
                type="button"
                phx-click="studio_remove"
                phx-value-id={chip.id}
                aria-label={"Remove #{chip.label}"}
                class="cursor-pointer font-bold text-muted hover:text-error-fg"
              >
                ×
              </button>
            </span>
          </div>

          <div
            id={"chat-composer-tiptap-#{@thread.id}"}
            phx-hook="ChatComposer"
            phx-update="ignore"
            data-thread-id={@thread.id}
            data-textarea-id="thread-composer"
            data-entities-id="thread-composer-entities"
            data-catalog={@composer_catalog_json}
            class="relative col-span-2 px-3.5 pt-2.5 pb-1.5"
          >
            <label for="thread-composer" class="sr-only">Message {@channel_display}</label>
            <div id={"chat-composer-tiptap-mount-#{@thread.id}"} data-tiptap-mount phx-update="ignore">
            </div>
            <input id="thread-composer-entities" type="hidden" name="composer[entities]" value="[]" />
            <textarea
              id="thread-composer"
              name="composer[body]"
              rows="2"
              placeholder={@placeholder}
              class="block w-full resize-none border-0 bg-transparent text-[14px] leading-[1.5] text-ink placeholder:text-muted/80 outline-none"
            >{@composer_body}</textarea>
          </div>

          <div class="flex h-[42px] items-center gap-0.5 border-t border-border/70 pr-2 pl-2.5">
            <label
              :if={@chat_uploads}
              class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted transition-colors hover:bg-surface-2 hover:text-ink"
              title="Attach files or screenshots"
              aria-label="Attach files or screenshots"
            >
              <.plus_icon />
              <.live_file_input upload={@chat_uploads} class="sr-only" />
            </label>
            <button
              type="button"
              data-composer-trigger="@"
              title="Tag @model, @teammate, or @repo"
              aria-label="Mention"
              class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted transition-colors hover:bg-surface-2 hover:text-ink"
            >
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
                <circle cx="8" cy="8" r="2.5" />
                <path d="M10.5 8v.75a1.75 1.75 0 0 0 3.5 0V8a6 6 0 1 0-2.4 4.8" />
              </svg>
            </button>
            <button
              type="button"
              data-composer-trigger="/"
              title="Insert /skill command"
              aria-label="Slash skills"
              class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted transition-colors hover:bg-surface-2 hover:text-ink"
            >
              <svg
                class="h-3.5 w-3.5 shrink-0"
                viewBox="0 0 16 16"
                fill="none"
                stroke="currentColor"
                stroke-width="1.7"
                stroke-linecap="round"
                aria-hidden="true"
              >
                <path d="M10.5 3 5.5 13" />
              </svg>
            </button>
            <button
              type="button"
              data-composer-emoji-trigger="true"
              title="Insert emoji"
              aria-label="Insert emoji"
              aria-haspopup="dialog"
              aria-expanded="false"
              class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted transition-colors hover:bg-surface-2 hover:text-ink"
            >
              <svg
                class="h-3.5 w-3.5 shrink-0"
                viewBox="0 0 16 16"
                fill="none"
                stroke="currentColor"
                stroke-width="1.5"
                stroke-linecap="round"
                stroke-linejoin="round"
                aria-hidden="true"
              >
                <circle cx="8" cy="8" r="5.8" />
                <path d="M5.7 9.4a2.7 2.7 0 0 0 4.6 0" />
                <circle cx="6.2" cy="6.8" r="0.6" fill="currentColor" />
                <circle cx="9.8" cy="6.8" r="0.6" fill="currentColor" />
              </svg>
            </button>
            <span class="mx-1 h-4 w-px bg-border" aria-hidden="true"></span>
            <.dictation_control
              id={"dictation-thread-#{@thread.id}"}
              editor="thread-composer"
              compact={true}
            />
          </div>
        </form>

        <div class="flex h-[42px] min-w-0 items-center justify-end gap-1.5 border-t border-border/70 pr-2.5">
          <Components.composer_roles_control
            thread={@thread}
            workspace={@workspace}
            roles={[:conversation, :planner]}
            composer_roles_open?={@composer_roles_open?}
            model_catalog={@model_catalog}
            preferred_models={@preferred_models}
            credential_statuses={@credential_statuses}
            open_role={@open_role}
            control_view={@control_view}
            control_search={@control_search}
            clamp_notice={@clamp_notice}
            run_active?={false}
            planner_active?={@planner_active?}
            planner_other_open?={@planner_other_open?}
            planner_other_value={@planner_other_value}
            planner_other_error={@planner_other_error}
            planner_other_location={@planner_other_location}
            sidebar_open?={@sidebar_open?}
          />

          <button
            type="submit"
            form="thread-composer-form"
            phx-disable-with="Sending…"
            class="inline-flex h-7 shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink transition-colors hover:bg-canvas disabled:cursor-wait disabled:opacity-60"
          >
            <span>Send</span>
            <svg
              class="h-3.5 w-3.5 shrink-0"
              viewBox="0 0 16 16"
              fill="none"
              stroke="currentColor"
              stroke-width="1.7"
              stroke-linecap="round"
              stroke-linejoin="round"
              aria-hidden="true"
            >
              <path d="M13.5 2.5 7 9M13.5 2.5 9.3 13.5 7 9 2.5 6.7Z" />
            </svg>
          </button>
        </div>
      </div>
    </div>
    """
  end

  # --- Research Notes Drawer (04-research-thread-notes-drawer) ---

  attr :thread, :map, required: true
  attr :spec_files, :list, default: []
  attr :messages, :list, default: []
  attr :mode, :atom, required: true
  attr :filename, :string, default: nil
  attr :content, :string, default: ""
  attr :saved_content, :string, default: ""
  attr :new?, :boolean, default: false
  attr :revision, :integer, default: 0
  attr :conflict, :atom, default: nil
  attr :publish_new_note?, :boolean, default: false
  attr :new_note_open?, :boolean, default: false
  attr :new_note_name, :string, default: ""
  attr :new_note_error, :string, default: nil
  attr :shared_doc, :map, default: nil
  attr :writable?, :boolean, default: true
  attr :primary_cta, :atom, required: true

  def research_notes_drawer(assigns) do
    dirty? =
      assigns.writable? and assigns.filename != nil and
        (assigns.new? or assigns.content != assigns.saved_content)

    lines = Helpers.line_count(assigns.content)

    code_refs =
      assigns.messages
      |> Enum.flat_map(&Helpers.extract_code_refs(&1.body))
      |> Enum.uniq()
      |> Enum.take(8)

    conflict_message =
      case assigns.conflict do
        :new -> "#{assigns.filename} was created on disk before you saved."
        :opened -> "#{assigns.filename} changed on disk after you opened it."
        _ -> nil
      end

    assigns =
      assigns
      |> assign(:dirty?, dirty?)
      |> assign(:mode, if(assigns.writable?, do: assigns.mode, else: :file_view))
      |> assign(:lines, lines)
      |> assign(:code_refs, code_refs)
      |> assign(:conflict_message, conflict_message)

    ~H"""
    <div id="research-notes-drawer" class="flex min-h-0 flex-1 flex-col">
      <header class="flex h-[52px] shrink-0 items-center justify-between gap-2 border-b border-border px-4">
        <div class="flex min-w-0 items-center gap-2">
          <h2 class="truncate font-display text-[15px] font-semibold text-ink">Research notes</h2>
          <span
            :if={@filename != nil}
            class={[
              "shrink-0 rounded-pill px-2 py-0.5 text-[11px] font-semibold",
              @dirty? && "bg-caution-bg text-caution-fg",
              !@dirty? && "bg-pine-bg/70 text-pine-fg"
            ]}
          >
            {if @dirty?, do: "Unsaved", else: "Saved"}
          </span>
        </div>
        <div class="flex shrink-0 items-center gap-1.5">
          <button
            :if={@writable?}
            id="research-new-note-btn"
            type="button"
            phx-click="toggle_new_note_form"
            class="inline-flex h-7 cursor-pointer items-center gap-1 whitespace-nowrap rounded-control border border-border-strong bg-white px-2 text-[12px] font-medium text-ink hover:bg-canvas"
          >
            <.plus_icon />
            <span>New note</span>
          </button>
          <button
            type="button"
            phx-click="close_sidebar"
            aria-label="Close notes drawer"
            class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-canvas hover:text-ink"
          >
            <.close_icon />
          </button>
        </div>
      </header>

      <form
        :if={@writable? and @new_note_open?}
        id="new-research-note-form"
        phx-submit="create_research_note"
        class="shrink-0 space-y-2 border-b border-border bg-canvas px-4 py-2.5"
      >
        <div class="flex items-center gap-2">
          <label for="new-note-filename" class="sr-only">New note filename</label>
          <input
            id="new-note-filename"
            name="note[filename]"
            type="text"
            required
            value={@new_note_name}
            placeholder="e.g. notes.md or code-refs.md"
            class="h-8 min-w-0 flex-1 rounded-control border border-input-border bg-white px-2.5 font-mono text-[12px] text-ink focus:border-pine focus:outline-none"
          />
          <button
            type="submit"
            phx-disable-with="Creating…"
            class="inline-flex h-8 shrink-0 cursor-pointer items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface disabled:cursor-wait disabled:opacity-60"
          >
            Create
          </button>
          <button
            type="button"
            phx-click="toggle_new_note_form"
            class="inline-flex h-8 shrink-0 items-center rounded-control px-2 text-[12px] font-medium text-muted hover:bg-surface"
          >
            Cancel
          </button>
        </div>
        <p :if={@new_note_error} role="alert" class="text-[12px] font-medium text-error-fg">
          {@new_note_error}
        </p>
      </form>

      <div
        :if={@spec_files != []}
        role="tablist"
        aria-label="Note files"
        class="flex h-[40px] shrink-0 items-center gap-1 overflow-x-auto border-b border-border bg-canvas/55 px-4"
      >
        <button
          :for={file <- @spec_files}
          type="button"
          role="tab"
          aria-selected={to_string(@filename == file.name)}
          phx-click="open_file"
          phx-value-filename={file.name}
          class={[
            "flex h-8 shrink-0 items-center gap-1.5 whitespace-nowrap rounded-control px-2.5 text-[12.5px]",
            @filename == file.name && "bg-white font-semibold text-ink shadow-xs ring-1 ring-border",
            @filename != file.name && "font-medium text-muted hover:bg-surface hover:text-ink"
          ]}
        >
          <.file_icon />
          <span>{file.name}</span>
        </button>
      </div>

      <%= if @filename == nil do %>
        <div class="flex min-h-0 flex-1 flex-col items-start justify-center gap-3 p-6 text-[13.5px] text-ink-2">
          <p class="font-semibold text-ink">No research notes yet</p>
          <p class="text-[13px] leading-[1.5] text-muted">
            Capture root causes, file references, and trade-offs in Markdown notes. Selected notes carry straight into any linked Spec thread you spawn later.
          </p>
          <button
            :if={@writable?}
            type="button"
            phx-click="create_research_note"
            phx-value-filename="findings.md"
            class="inline-flex h-8 items-center gap-1.5 rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface"
          >
            <.plus_icon />
            <span>Create findings.md</span>
          </button>
        </div>
      <% else %>
        <div class="flex h-10 shrink-0 items-center justify-between border-b border-border bg-white px-4 text-[12.5px]">
          <button
            :if={
              @filename == "summary.md" and @writable? and @content == @saved_content and not @new?
            }
            id="research-refresh-summary-btn"
            type="button"
            phx-click="refresh_thread_summary"
            phx-disable-with="Refreshing…"
            class="mr-2 inline-flex h-7 shrink-0 cursor-pointer items-center rounded-control border border-border-strong bg-white px-2 text-[11.5px] font-semibold text-ink hover:bg-surface disabled:opacity-60"
          >
            Refresh summary
          </button>
          <div role="tablist" aria-label="Note view mode" class="flex items-center gap-3">
            <button
              type="button"
              role="tab"
              aria-selected={to_string(@mode == :file_view)}
              phx-click="switch_to_preview"
              class={[
                "py-2",
                @mode == :file_view && "border-b-2 border-pine font-semibold text-pine",
                @mode != :file_view && "font-medium text-muted hover:text-ink"
              ]}
            >
              Document
            </button>
            <button
              :if={@writable?}
              type="button"
              role="tab"
              aria-selected={to_string(@mode == :file_edit)}
              phx-click="switch_to_edit"
              class={[
                "py-2",
                @mode == :file_edit && "border-b-2 border-pine font-semibold text-pine",
                @mode != :file_edit && "font-medium text-muted hover:text-ink"
              ]}
            >
              Edit Markdown
            </button>
          </div>
          <span class="font-mono text-[11.5px] text-muted">
            {@lines} {if @lines == 1, do: "line", else: "lines"}
          </span>
        </div>

        <div
          :if={@writable? and @conflict}
          id="file-conflict-banner"
          role="alert"
          class="shrink-0 space-y-2 border-b border-border border-l-[3px] border-l-waypoint bg-caution-bg/70 px-4 py-2.5 text-[12.5px] text-caution-fg"
        >
          <p class="font-medium">{@conflict_message}</p>
          <div class="flex flex-wrap items-center gap-2">
            <button
              type="button"
              phx-click="overwrite_file"
              class="inline-flex h-7 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface"
            >
              Overwrite file
            </button>
            <button
              type="button"
              phx-click="load_disk_file"
              class="inline-flex h-7 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface"
            >
              Load disk version
            </button>
          </div>
        </div>

        <div class="flex min-h-0 flex-1 flex-col overflow-y-auto">
          <%= if @mode == :file_view do %>
            <div class="min-h-[220px] flex-1">
              <div
                id="markdown-document-editor"
                phx-hook="MarkdownEditor"
                phx-update="ignore"
                data-publish-new-note={to_string(@publish_new_note?)}
                data-writable={to_string(@writable?)}
                data-sync-topic={@shared_doc && @shared_doc.topic}
                data-sync-ticket={@shared_doc && @shared_doc.token}
                data-revision={@revision}
                data-content={Jason.encode!(@content)}
                data-filename={@filename}
                data-placeholder="Write research notes…"
                class="markdown-document min-h-full px-4 pb-6 pt-4 text-[13.5px] leading-[1.55] text-ink-2"
              >
                <div id="markdown-document-fallback">
                  <pre class="whitespace-pre-wrap font-mono text-[12px] leading-[1.6] text-ink">{@content}</pre>
                </div>
              </div>
            </div>
          <% else %>
            <form
              id="spec-file-editor-form"
              phx-change="editor_change"
              phx-submit="save_file"
              class="flex min-h-[220px] flex-1 flex-col p-4"
            >
              <label
                for="spec-file-editor-textarea"
                class="mb-1.5 flex items-center justify-between text-[12px] font-medium text-muted"
              >
                <span class="font-mono text-ink-2">{@filename}</span>
                <span>Markdown · carries into linked specs</span>
              </label>
              <textarea
                id="spec-file-editor-textarea"
                name="file[content]"
                rows="12"
                spellcheck="false"
                class="min-h-[220px] w-full flex-1 resize-none rounded-control border border-input-border bg-canvas p-3 font-mono text-[12px] leading-[1.6] text-ink focus:border-pine focus:bg-white focus:outline-none"
              >{Phoenix.HTML.Form.normalize_value("textarea", @content)}</textarea>
            </form>
          <% end %>

          <section :if={@code_refs != []} class="shrink-0 border-t border-border px-4 py-3.5">
            <div class="mb-2 flex items-center justify-between">
              <h3 class="text-[12.5px] font-semibold text-ink">Code references</h3>
              <span class="font-mono text-[11.5px] text-muted">
                {length(@code_refs)} {if length(@code_refs) == 1, do: "ref", else: "refs"}
              </span>
            </div>
            <ul class="divide-y divide-border border-y border-border text-[12px]">
              <li
                :for={ref <- @code_refs}
                class="flex items-center justify-between gap-2 py-1.5"
              >
                <span class="min-w-0 break-all font-mono text-pine-fg">{ref}</span>
                <button
                  :if={@writable?}
                  type="button"
                  phx-click="pin_ref_to_findings"
                  phx-value-ref={ref}
                  class="shrink-0 text-[11.5px] font-medium text-muted hover:text-pine-fg hover:underline"
                >
                  Pin
                </button>
              </li>
            </ul>
          </section>
        </div>

        <div class="flex shrink-0 items-center justify-between gap-2 border-t border-border bg-canvas px-4 py-3">
          <span class="truncate font-mono text-[11.5px] text-muted">
            {if @dirty?, do: "Unsaved changes", else: "Saved · #{@filename}"}
          </span>
          <div class="flex shrink-0 items-center gap-2">
            <button
              :if={@dirty?}
              type="button"
              phx-click="discard_file_edits"
              class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface"
            >
              Revert
            </button>
            <button
              :if={@dirty? and @mode == :file_view}
              type="button"
              phx-click="save_file"
              phx-disable-with="Saving…"
              data-markdown-save="true"
              class={[
                "inline-flex h-8 cursor-pointer items-center rounded-control px-3.5 text-[12.5px] font-semibold disabled:cursor-wait disabled:opacity-60",
                @primary_cta == :sidebar_save_file && "bg-cta text-white hover:bg-cta-hover",
                @primary_cta != :sidebar_save_file &&
                  "border border-border-strong bg-white text-ink hover:bg-surface"
              ]}
            >
              Save note
            </button>
            <button
              :if={@dirty? and @mode == :file_edit}
              type="submit"
              form="spec-file-editor-form"
              phx-disable-with="Saving…"
              class={[
                "inline-flex h-8 cursor-pointer items-center rounded-control px-3.5 text-[12.5px] font-semibold disabled:cursor-wait disabled:opacity-60",
                @primary_cta == :sidebar_save_file && "bg-cta text-white hover:bg-cta-hover",
                @primary_cta != :sidebar_save_file &&
                  "border border-border-strong bg-white text-ink hover:bg-surface"
              ]}
            >
              Save note
            </button>
          </div>
        </div>
      <% end %>
    </div>
    """
  end

  # --- Design Artifacts & Screen Preview Drawer (05 & 06) ---

  attr :thread, :map, required: true
  attr :mode, :atom, required: true
  attr :design_package, :map, default: nil
  attr :selected_screen_id, :string, default: nil
  attr :preview_viewport, :string, default: "1280"
  attr :design_brief_open?, :boolean, default: false
  attr :primary_cta, :atom, required: true

  def design_artifacts_drawer(assigns) do
    screens = (assigns.design_package && assigns.design_package.screens) || []

    selected_screen =
      if assigns.mode == :design_preview do
        Enum.find(screens, &(&1.id == assigns.selected_screen_id)) || List.first(screens)
      else
        nil
      end

    assigns =
      assigns
      |> assign(:screens, screens)
      |> assign(:selected_screen, selected_screen)

    ~H"""
    <%= if @mode == :design_preview and @selected_screen != nil do %>
      <.design_screen_preview
        thread={@thread}
        screen={@selected_screen}
        design_package={@design_package}
        preview_viewport={@preview_viewport}
        primary_cta={@primary_cta}
      />
    <% else %>
      <.design_artifacts_list
        thread={@thread}
        design_package={@design_package}
        screens={@screens}
        design_brief_open?={@design_brief_open?}
      />
    <% end %>
    """
  end

  defp design_artifacts_list(assigns) do
    valid? = assigns.design_package != nil and assigns.design_package.valid?

    brief_content =
      if assigns.design_package && is_binary(assigns.design_package.brief_content) do
        String.trim(assigns.design_package.brief_content)
      else
        ""
      end

    brief_summary =
      if brief_content != "" do
        brief_content
        |> String.split("\n")
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))
        |> List.first()
      else
        nil
      end

    package_tail =
      if is_binary(assigns.thread.design_package_path) and
           assigns.thread.design_package_path != "" do
        parts = Path.split(assigns.thread.design_package_path)
        parts |> Enum.take(-2) |> Path.join()
      else
        nil
      end

    assigns =
      assigns
      |> assign(:valid?, valid?)
      |> assign(:brief_content, brief_content)
      |> assign(:brief_summary, brief_summary)
      |> assign(:package_tail, package_tail)

    ~H"""
    <div id="design-artifacts-drawer" class="flex min-h-0 flex-1 flex-col">
      <header class="flex h-[52px] shrink-0 items-center justify-between gap-2 border-b border-border px-4">
        <div class="flex min-w-0 items-center gap-2">
          <h2 class="truncate font-display text-[15px] font-semibold text-ink">Design artifacts</h2>
          <span
            :if={@valid?}
            class="shrink-0 rounded-pill bg-pine-bg px-2 py-0.5 text-[11px] font-semibold text-pine-fg"
          >
            Linked
          </span>
        </div>
        <button
          type="button"
          phx-click="close_sidebar"
          aria-label="Close artifacts drawer"
          class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-canvas hover:text-ink"
        >
          <.close_icon />
        </button>
      </header>

      <div class="min-h-0 flex-1 space-y-4 overflow-y-auto p-4">
        <%= if not @valid? do %>
          <div class="rounded-control border border-border bg-canvas p-4 text-[13px] text-ink-2">
            <p class="font-semibold text-ink">No design package linked yet</p>
            <p class="mt-1 text-muted">
              {(@design_package && @design_package.error) ||
                "Link a local design package directory containing brief.md and screens/*.html above."}
            </p>
          </div>
        <% else %>
          <section :if={@design_package.brief_path}>
            <h3 class="mb-1.5 font-mono text-[11.5px] font-medium text-muted">Package brief</h3>
            <div class="rounded-control border border-border bg-canvas px-3 py-2.5">
              <div class="flex items-center justify-between gap-2">
                <div class="min-w-0">
                  <p class="flex items-center gap-1.5 text-[13px] font-semibold text-ink">
                    <.file_icon />
                    <span>{Path.basename(@design_package.brief_path)}</span>
                  </p>
                  <p :if={@brief_summary} class="mt-0.5 truncate text-[12px] text-muted">
                    {@brief_summary}
                  </p>
                </div>
                <button
                  id="design-read-brief-btn"
                  type="button"
                  phx-click="toggle_design_brief"
                  class="inline-flex h-7 shrink-0 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface"
                >
                  {if @design_brief_open?, do: "Hide brief", else: "Read brief"}
                </button>
              </div>
              <div
                :if={@design_brief_open? and @brief_content != ""}
                id="design-brief-preview"
                class="mt-3 space-y-2 border-t border-border pt-3 text-[12.5px] leading-[1.55] text-ink-2"
              >
                <Markdown.markdown content={@brief_content} />
              </div>
            </div>
          </section>

          <section :if={@screens != []}>
            <div class="mb-2 flex items-center justify-between">
              <h3 class="font-mono text-[11.5px] font-medium text-muted">
                HTML screens ({length(@screens)})
              </h3>
              <span class="text-[11.5px] text-muted">Click Preview or Browser</span>
            </div>

            <div class="grid grid-cols-2 gap-2.5">
              <article
                :for={screen <- @screens}
                id={"design-screen-card-#{screen.id}"}
                class="flex flex-col overflow-hidden rounded-control border border-border bg-white hover:border-border-strong"
              >
                <div class="flex h-24 items-center justify-center overflow-hidden border-b border-border bg-surface">
                  <FactoryHarnessUiWeb.DesignStage.frame
                    id={"drawer-#{screen.id}"}
                    title={screen.title}
                    url={Helpers.design_asset_url(@thread, screen.html_rel)}
                    digest={screen.sha256}
                    thumbnail
                  />
                </div>

                <div class="flex flex-1 flex-col p-2.5">
                  <p class="truncate text-[12.5px] font-semibold text-ink" title={screen.title}>
                    {screen.title}
                  </p>
                  <p class="mt-0.5 truncate font-mono text-[11px] text-muted">
                    {Path.basename(screen.html_rel)}
                  </p>
                  <div class="mt-2 flex items-center justify-between gap-1 border-t border-border pt-2">
                    <button
                      type="button"
                      phx-click="preview_design_screen"
                      phx-value-screen_id={screen.id}
                      class="text-[11.5px] font-semibold text-pine-fg hover:underline"
                    >
                      Preview
                    </button>
                    <a
                      href={Helpers.design_asset_url(@thread, screen.html_rel)}
                      target="_blank"
                      rel="noopener noreferrer"
                      class="inline-flex items-center gap-1 text-[11.5px] font-medium text-ink-2 hover:text-ink"
                    >
                      <span>Browser</span>
                      <.external_icon />
                    </a>
                  </div>
                </div>
              </article>
            </div>
          </section>
        <% end %>
      </div>

      <div
        :if={@package_tail}
        class="flex shrink-0 items-center justify-between gap-2 border-t border-border bg-canvas px-4 py-3 text-[12px]"
      >
        <span class="truncate font-mono text-muted" title={@thread.design_package_path}>
          {@package_tail}
        </span>
        <button
          type="button"
          phx-click="toggle_design_path_editor"
          class="inline-flex h-7 shrink-0 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface"
        >
          Change
        </button>
      </div>
    </div>
    """
  end

  defp design_screen_preview(assigns) do
    screen = assigns.screen
    has_1280? = is_binary(screen.capture_1280_rel)
    has_1440? = is_binary(screen.capture_1440_rel)

    active_capture_rel =
      cond do
        assigns.preview_viewport == "1440" and has_1440? -> screen.capture_1440_rel
        has_1280? -> screen.capture_1280_rel
        has_1440? -> screen.capture_1440_rel
        true -> nil
      end

    active_viewport =
      if active_capture_rel == screen.capture_1440_rel and has_1440?, do: "1440", else: "1280"

    guide_content =
      if is_binary(screen.md_content), do: String.trim(screen.md_content), else: ""

    html_url = Helpers.design_asset_url(assigns.thread, screen.html_rel)
    capture_url = Helpers.design_asset_url(assigns.thread, active_capture_rel)

    assigns =
      assigns
      |> assign(:has_1280?, has_1280?)
      |> assign(:has_1440?, has_1440?)
      |> assign(:active_capture_rel, active_capture_rel)
      |> assign(:active_viewport, active_viewport)
      |> assign(:guide_content, guide_content)
      |> assign(:html_url, html_url)
      |> assign(:capture_url, capture_url)

    ~H"""
    <div id="design-artifact-preview" class="flex min-h-0 flex-1 flex-col">
      <header class="flex h-[52px] shrink-0 items-center justify-between gap-2 border-b border-border px-4">
        <button
          id="design-back-to-artifacts"
          type="button"
          phx-click="back_to_design_artifacts"
          class="inline-flex shrink-0 items-center gap-1 rounded-control px-1.5 py-1 text-[12.5px] font-semibold text-pine-fg hover:bg-pine-bg/60"
        >
          <.arrow_left_icon />
          <span>Artifacts</span>
        </button>
        <h2 class="min-w-0 truncate font-mono text-[12.5px] font-semibold text-ink">
          {Path.basename(@screen.html_rel)}
        </h2>
        <button
          type="button"
          phx-click="close_sidebar"
          aria-label="Close preview drawer"
          class="flex h-7 w-7 shrink-0 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-canvas hover:text-ink"
        >
          <.close_icon />
        </button>
      </header>

      <div class="min-h-0 flex-1 space-y-4 overflow-y-auto p-4">
        <.live_component
          module={FactoryHarnessUiWeb.DesignStage}
          id="drawer-stage"
          thread={@thread}
          package={@design_package}
          system={nil}
          compact={true}
          focus_id={@screen.id}
        />
        <details :if={@capture_url}>
          <summary class="cursor-pointer text-[13px] font-semibold text-ink">Saved captures</summary>
          <div class="flex items-center justify-between gap-2">
            <div
              :if={@has_1280? or @has_1440?}
              role="group"
              aria-label="Capture viewport"
              class="inline-flex rounded-control border border-border bg-canvas p-0.5 text-[11.5px]"
            >
              <button
                :if={@has_1280?}
                type="button"
                phx-click="set_design_preview_viewport"
                phx-value-viewport="1280"
                aria-pressed={to_string(@active_viewport == "1280")}
                class={[
                  "rounded-badge px-2 py-0.5 font-mono",
                  @active_viewport == "1280" && "bg-white font-semibold text-ink shadow-xs",
                  @active_viewport != "1280" && "text-muted hover:text-ink"
                ]}
              >
                1280×900
              </button>
              <button
                :if={@has_1440?}
                type="button"
                phx-click="set_design_preview_viewport"
                phx-value-viewport="1440"
                aria-pressed={to_string(@active_viewport == "1440")}
                class={[
                  "rounded-badge px-2 py-0.5 font-mono",
                  @active_viewport == "1440" && "bg-white font-semibold text-ink shadow-xs",
                  @active_viewport != "1440" && "text-muted hover:text-ink"
                ]}
              >
                1440×900
              </button>
            </div>
            <span class="truncate text-[12px] font-medium text-muted">{@screen.title}</span>
          </div>

          <figure
            :if={@capture_url}
            class="overflow-hidden rounded-control border border-border-strong bg-white"
          >
            <div class="flex items-center justify-between border-b border-border bg-surface px-2.5 py-1.5 font-mono text-[11px] text-muted">
              <span class="truncate">{@active_capture_rel}</span>
              <span class="shrink-0">{@active_viewport}×900</span>
            </div>
            <img
              src={@capture_url}
              alt={"Rendered preview of #{@screen.title}"}
              class="block w-full bg-white object-contain"
            />
          </figure>
        </details>
        <section :if={@guide_content != ""} class="border-t border-border pt-3.5">
          <div class="mb-2 flex items-center justify-between">
            <h3 class="text-[13px] font-semibold text-ink">Interaction guide</h3>
            <span :if={@screen.md_rel} class="font-mono text-[11.5px] text-muted">
              {Path.basename(@screen.md_rel)}
            </span>
          </div>
          <div class="space-y-2 text-[13px] leading-[1.55] text-ink-2">
            <Markdown.markdown content={@guide_content} />
          </div>
        </section>
      </div>

      <div class="flex shrink-0 items-center justify-between gap-2 border-t border-border bg-canvas px-4 py-3">
        <span class="truncate font-mono text-[11.5px] text-muted">{@screen.html_rel}</span>
        <a
          :if={@html_url}
          href={@html_url}
          target="_blank"
          rel="noopener noreferrer"
          class={[
            "inline-flex h-8 shrink-0 items-center gap-1.5 whitespace-nowrap rounded-control px-3.5 text-[12.5px] font-semibold",
            @primary_cta == :design_open_browser && "bg-cta text-white hover:bg-cta-hover",
            @primary_cta != :design_open_browser &&
              "border border-border-strong bg-white text-ink hover:bg-surface"
          ]}
        >
          <.external_icon />
          <span>Open in browser</span>
        </a>
      </div>
    </div>
    """
  end

  # --- Linked Spec / Design Handoff Modal (07-create-spec-from-thread-modal) ---

  attr :workspace, :map, required: true
  attr :source_thread, :map, required: true
  attr :target_type, :string, default: "spec"
  attr :handoff_form, :map, required: true
  attr :handoff_artifacts, :list, default: []
  attr :handoff_error, :string, default: nil
  attr :synthesis_status, :atom, default: :idle
  attr :synthesis_model, :string, default: nil
  attr :synthesis_fallback_reason, :string, default: nil
  attr :pending_summary, :string, default: nil
  attr :primary_cta, :atom, required: true

  attr :audit, :map, default: nil
  attr :undo, :any, default: nil

  def handoff_modal(assigns) do
    source_type_label =
      case Helpers.thread_type(assigns.source_thread) do
        "research" -> "From research"
        "design" -> "From design"
        _ -> "From spec"
      end

    target_design? = assigns.target_type == "design"
    selected_set = MapSet.new(assigns.handoff_form["selected_artifacts"] || [])

    model_label =
      if is_binary(assigns.synthesis_model) and assigns.synthesis_model != "" do
        Helpers.model_display_name(assigns.synthesis_model)
      else
        "Utility model"
      end

    assigns =
      assigns
      |> assign(:source_type_label, source_type_label)
      |> assign(:target_design?, target_design?)
      |> assign(:selected_set, selected_set)
      |> assign(:model_label, model_label)

    ~H"""
    <div
      id="handoff-modal"
      role="dialog"
      aria-modal="true"
      aria-labelledby="handoff-modal-title"
      class="fixed inset-0 z-40 flex items-center justify-center bg-ink/35 p-6 backdrop-blur-[2px]"
    >
      <div class="w-full max-w-[580px] overflow-hidden rounded-[14px] border border-border-strong bg-white shadow-[0_20px_50px_rgba(19,32,48,0.18)]">
        <div class="flex items-start justify-between gap-3 border-b border-border px-5 py-3.5">
          <div>
            <div class="mb-0.5 flex items-center gap-1.5 text-[11.5px] font-medium text-pine-fg">
              <.link_icon />
              <span>
                {@source_type_label}: <b class="font-mono font-semibold">{@source_thread.slug}</b>
              </span>
            </div>
            <h2
              id="handoff-modal-title"
              class="font-display text-[18px] font-semibold leading-tight text-ink"
            >
              {if @target_design?,
                do: "Create linked design thread",
                else: "Create linked spec thread"}
            </h2>
          </div>
          <button
            type="button"
            phx-click="close_handoff_modal"
            aria-label="Close modal"
            class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-canvas hover:text-ink"
          >
            <.close_icon />
          </button>
        </div>

        <FactoryHarnessUiWeb.ThreadLive.DesignStudio.status audit={@audit} undo={@undo} />
        <form
          id="handoff-modal-form"
          phx-submit="submit_handoff"
          phx-change="handoff_form_change"
        >
          <input type="hidden" name="handoff[target_type]" value={@target_type} />
          <div class="max-h-[65vh] space-y-4 overflow-y-auto px-5 py-4">
            <div
              :if={@handoff_error}
              role="alert"
              class="border-l-[3px] border-error-fg bg-error-bg px-3.5 py-2 text-[13px] font-medium text-error-fg"
            >
              {@handoff_error}
            </div>

            <div class="flex items-start gap-2.5 border-l-[3px] border-pine bg-canvas/65 py-2 pl-3.5 pr-3 text-[12.5px] text-ink-2">
              <span class="mt-0.5 shrink-0 text-pine-fg"><.link_icon /></span>
              <span>
                <b class="font-semibold text-ink">{@source_thread.slug}</b>
                stays intact. You can spawn additional threads from it later, and both threads stay bidirectionally linked.
              </span>
            </div>

            <div class="grid grid-cols-2 gap-3">
              <div>
                <label
                  for="handoff-title-input"
                  class="mb-1 block text-[12.5px] font-semibold text-ink-2"
                >
                  {if @target_design?, do: "New Design title or slug", else: "New Spec title or slug"}
                </label>
                <input
                  id="handoff-title-input"
                  name="handoff[title]"
                  type="text"
                  required
                  value={@handoff_form["title"]}
                  class="h-9 w-full rounded-control border border-input-border bg-white px-3 font-mono text-[13px] text-ink focus:border-pine focus:outline-none"
                />
              </div>
              <div>
                <label
                  for="handoff-repo-select"
                  class="mb-1 block text-[12.5px] font-semibold text-ink-2"
                >
                  Target repository
                </label>
                <div class="relative">
                  <select
                    id="handoff-repo-select"
                    name="handoff[repo_path]"
                    class="h-9 w-full appearance-none rounded-control border border-input-border bg-white pl-3 pr-9 font-mono text-[13px] text-ink focus:border-pine focus:outline-none"
                  >
                    <option
                      :for={repo <- @workspace.repo_paths}
                      value={repo}
                      selected={@handoff_form["repo_path"] == repo}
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

            <div>
              <div class="mb-1 flex flex-wrap items-center justify-between gap-2 text-[12.5px]">
                <label for="handoff-summary-input" class="font-semibold text-ink-2">
                  Handoff summary
                </label>

                <div class="flex flex-wrap items-center gap-2">
                  <%= cond do %>
                    <% @synthesis_status == :loading -> %>
                      <span
                        id="handoff-synthesis-status"
                        class="inline-flex items-center gap-1.5 rounded-badge bg-pine-bg px-2 py-0.5 text-[11.5px] font-medium text-pine-fg"
                      >
                        <span
                          class="h-1.5 w-1.5 animate-pulse rounded-pill bg-pine"
                          aria-hidden="true"
                        ></span>
                        <span>Synthesizing with {@model_label}…</span>
                      </span>
                    <% @synthesis_status == :ready and is_binary(@pending_summary) -> %>
                      <span
                        id="handoff-synthesis-status"
                        class="rounded-badge bg-caution-bg px-2 py-0.5 text-[11.5px] font-medium text-caution-fg"
                      >
                        Synthesized draft ready
                      </span>
                      <button
                        id="handoff-apply-synthesis-btn"
                        type="button"
                        phx-click="apply_handoff_synthesis"
                        class="text-[12px] font-semibold text-pine-fg hover:underline"
                      >
                        Apply
                      </button>
                    <% @synthesis_status == :ready -> %>
                      <span
                        id="handoff-synthesis-status"
                        class="rounded-badge bg-pine-bg px-2 py-0.5 text-[11.5px] font-medium text-pine-fg"
                      >
                        Synthesized with {@model_label}
                      </span>
                      <button
                        id="handoff-regenerate-btn"
                        type="button"
                        phx-click="regenerate_handoff_summary"
                        class="text-[12px] font-semibold text-pine-fg hover:underline"
                      >
                        Regenerate
                      </button>
                    <% @synthesis_status == :fallback -> %>
                      <span
                        id="handoff-synthesis-status"
                        title={@synthesis_fallback_reason}
                        class="text-[11.5px] text-muted"
                      >
                        Draft unavailable
                      </span>
                      <button
                        id="handoff-regenerate-btn"
                        type="button"
                        phx-click="regenerate_handoff_summary"
                        class="text-[12px] font-semibold text-pine-fg hover:underline"
                      >
                        Retry
                      </button>
                    <% true -> %>
                      <button
                        id="handoff-regenerate-btn"
                        type="button"
                        phx-click="regenerate_handoff_summary"
                        class="text-[12px] font-semibold text-pine-fg hover:underline"
                      >
                        Draft with {@model_label}
                      </button>
                  <% end %>
                </div>
              </div>
              <p
                :if={
                  @synthesis_status == :fallback and is_binary(@synthesis_fallback_reason) and
                    @synthesis_fallback_reason != ""
                }
                id="handoff-synthesis-fallback-hint"
                class="mb-1.5 text-[12px] text-muted"
              >
                {@synthesis_fallback_reason}
              </p>
              <p class="mb-1.5 text-[12px] text-muted">
                Drafting sends conversation excerpts, repository paths and selected context to {@model_label}.
              </p>
              <textarea
                id="handoff-summary-input"
                name="handoff[summary]"
                rows="4"
                class="w-full resize-none rounded-control border border-input-border bg-canvas px-3 py-2 text-[13px] leading-[1.5] text-ink focus:border-pine focus:bg-white focus:outline-none"
              >{@handoff_form["summary"]}</textarea>
            </div>

            <fieldset :if={@handoff_artifacts != []}>
              <legend class="mb-1.5 text-[12.5px] font-semibold text-ink-2">
                Carry over context into the new {if @target_design?, do: "Design", else: "Spec"} thread
              </legend>
              <div class="divide-y divide-border border-y border-border text-[13px]">
                <label
                  :for={artifact <- @handoff_artifacts}
                  class="flex cursor-pointer items-center justify-between gap-3 py-2"
                >
                  <span class="flex min-w-0 items-center gap-2.5">
                    <input
                      type="checkbox"
                      name="handoff[selected_artifacts][]"
                      value={artifact.id}
                      checked={MapSet.member?(@selected_set, artifact.id)}
                      class="accent-pine"
                    />
                    <span class="truncate font-mono text-[12.5px] font-medium text-ink">
                      {artifact.label}
                    </span>
                    <span class="shrink-0 rounded-badge bg-surface px-1.5 py-0.5 text-[11px] text-muted">
                      {artifact_kind_label(artifact.kind)}
                    </span>
                  </span>
                  <span
                    :if={size_label = Helpers.format_bytes(artifact[:size])}
                    class="shrink-0 font-mono text-[11.5px] text-muted"
                  >
                    {size_label}
                  </span>
                </label>
              </div>
            </fieldset>
          </div>

          <div class="flex items-center justify-between gap-3 border-t border-border bg-canvas px-6 py-3.5">
            <span class="text-[12px] text-muted">
              <%= if @target_design? do %>
                Opens as a linked <b class="font-semibold text-ink">Design</b> thread
              <% else %>
                Starts in <b class="font-semibold text-ink">Draft</b>
                · ready for Write spec or Fast spec
              <% end %>
            </span>
            <div class="flex items-center gap-2">
              <button
                type="button"
                phx-click="close_handoff_modal"
                class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3.5 text-[13px] font-medium text-ink-2 hover:bg-canvas"
              >
                Cancel
              </button>
              <button
                id="handoff-submit-btn"
                type="submit"
                phx-disable-with="Creating…"
                class={[
                  "inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-control px-4 text-[13px] font-semibold disabled:cursor-wait disabled:opacity-60",
                  @primary_cta == :handoff_modal_submit && "bg-cta text-white hover:bg-cta-hover",
                  @primary_cta != :handoff_modal_submit &&
                    "border border-border-strong bg-white text-ink hover:bg-surface"
                ]}
              >
                <span>
                  {if @target_design?, do: "Create linked design", else: "Create linked spec"}
                </span>
                <.arrow_right_icon />
              </button>
            </div>
          </div>
        </form>
      </div>
    </div>
    """
  end

  defp artifact_kind_label("note"), do: "Note"
  defp artifact_kind_label("design_brief"), do: "Brief"
  defp artifact_kind_label("design_screen"), do: "Screen"
  defp artifact_kind_label(other), do: to_string(other)

  # --- Research Message Extras (code refs + Pin to findings.md) ---

  attr :message, :map, required: true
  attr :thread, :map, required: true

  def research_message_actions(assigns) do
    refs = Helpers.extract_code_refs(assigns.message.body)
    assigns = assign(assigns, :refs, refs)

    ~H"""
    <div :if={@refs != []} class="mt-2 flex flex-wrap gap-1.5">
      <button
        :for={ref <- @refs}
        type="button"
        phx-click="pin_ref_to_findings"
        phx-value-ref={ref}
        title={"Pin #{ref} to findings.md"}
        class="inline-flex items-center gap-1 rounded-control border border-border bg-canvas px-2 py-1 font-mono text-[11.5px] text-pine-fg hover:border-pine hover:bg-pine-bg/50"
      >
        <.code_icon />
        <span class="break-all">{ref}</span>
      </button>
    </div>
    <div class="mt-2 flex items-center gap-2">
      <button
        id={"pin-to-findings-#{@message.id}"}
        type="button"
        phx-click="pin_to_findings"
        phx-value-message_id={@message.id}
        class="inline-flex h-7 items-center gap-1 rounded-control border border-border bg-canvas px-2 text-[12px] font-medium text-pine-fg hover:border-pine hover:bg-pine-bg/50"
      >
        <.pin_icon />
        <span>Pin to findings.md</span>
      </button>
    </div>
    """
  end
end
