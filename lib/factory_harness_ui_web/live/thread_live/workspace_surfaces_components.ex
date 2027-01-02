defmodule FactoryHarnessUiWeb.ThreadLive.WorkspaceSurfacesComponents do
  @moduledoc """
  Workspace-level living document surfaces:
  - `#general` planning channel's collaborative `todo.md` side panel (direct edit + AI prompt + promote to Spec)
  - Workspace **Environment (`Containerfile`)** view (AI scan/generate, direct edit, AI refine, Podman build & error repair)
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUi.{
    ContainerGenerator,
    RuntimeConfig,
    SpecFiles,
    WorkspaceDocs,
    WorkspaceSecrets
  }

  alias FactoryHarnessUi.Runtime.SandboxPolicy

  attr :workspace, :map, required: true
  attr :workspace_doc_active, :string, default: "todo"
  attr :todo_content, :string, required: true
  attr :todo_tab, :string, default: "checklist"
  attr :todo_ai_open, :boolean, default: false
  attr :todo_ai_error, :string, default: nil
  attr :todo_completed_open, :boolean, default: nil
  attr :todo_status_label, :string, default: nil
  attr :todo_ai_prompt, :string, default: ""
  attr :todo_ai_proposal, :map, default: nil
  attr :todo_undo_available, :boolean, default: false
  attr :initiatives_content, :string, default: ""
  attr :initiatives_tab, :string, default: "overview"
  attr :initiatives_ai_open, :boolean, default: false
  attr :initiatives_ai_error, :string, default: nil
  attr :initiatives_status_label, :string, default: nil
  attr :initiatives_ai_prompt, :string, default: ""
  attr :initiatives_ai_proposal, :map, default: nil
  attr :initiatives_undo_available, :boolean, default: false
  attr :threads_by_slug, :map, default: %{}

  def general_todo_panel(assigns) do
    items = WorkspaceDocs.parse_todo_items(assigns.todo_content || "")
    open_items = Enum.reject(items, & &1.checked?)
    done_items = Enum.filter(items, & &1.checked?)
    open_groups = group_todo_sections(open_items)

    initiatives = WorkspaceDocs.parse_initiatives(assigns.initiatives_content || "")
    active_initiatives_count = Enum.count(initiatives, &(&1.status in ["active", "exploring"]))

    completed_visible? =
      if is_nil(assigns.todo_completed_open),
        do: open_items == [],
        else: assigns.todo_completed_open

    proposal_diff =
      case assigns.todo_ai_proposal do
        %{previous: previous, proposed: proposed} ->
          WorkspaceDocs.diff_todo_lines(previous, proposed)

        _ ->
          []
      end

    initiatives_proposal_diff =
      case assigns.initiatives_ai_proposal do
        %{previous: previous, proposed: proposed} ->
          WorkspaceDocs.diff_lines(previous || "", proposed)

        _ ->
          []
      end

    assigns =
      assigns
      |> assign(:items, items)
      |> assign(:open_items, open_items)
      |> assign(:done_items, done_items)
      |> assign(:open_groups, open_groups)
      |> assign(:open_count, length(open_items))
      |> assign(:done_count, length(done_items))
      |> assign(:completed_visible?, completed_visible?)
      |> assign(:proposal_diff, proposal_diff)
      |> assign(:initiatives, initiatives)
      |> assign(:active_initiatives_count, active_initiatives_count)
      |> assign(:initiatives_proposal_diff, initiatives_proposal_diff)

    ~H"""
    <aside
      id="workspace-todo-panel"
      aria-label={
        if @workspace_doc_active == "initiatives", do: "Workspace Initiatives", else: "Workspace Todo"
      }
      class="right-sidebar flex min-h-0 shrink-0 flex-col border-l border-border bg-white"
    >
      <header class="shrink-0 border-b border-border bg-white">
        <div class="flex h-[52px] items-center justify-between gap-2 px-4">
          <div
            class="flex min-w-0 items-center gap-1.5"
            role="tablist"
            aria-label="Workspace documents"
          >
            <button
              id="workspace-doc-tab-todo"
              type="button"
              role="tab"
              aria-selected={to_string(@workspace_doc_active != "initiatives")}
              phx-click="switch_workspace_doc"
              phx-value-doc="todo"
              class={[
                "inline-flex h-7 cursor-pointer items-center gap-1.5 rounded-control px-2 font-display text-[13.5px] font-semibold transition-colors",
                @workspace_doc_active != "initiatives" && "bg-pine-bg text-pine-fg",
                @workspace_doc_active == "initiatives" && "text-muted hover:bg-canvas hover:text-ink"
              ]}
            >
              <span>todo.md</span>
              <span class="font-mono text-[10.5px] font-medium tabular-nums opacity-80">
                {@open_count}
              </span>
            </button>
            <button
              id="workspace-doc-tab-initiatives"
              type="button"
              role="tab"
              aria-selected={to_string(@workspace_doc_active == "initiatives")}
              phx-click="switch_workspace_doc"
              phx-value-doc="initiatives"
              class={[
                "inline-flex h-7 cursor-pointer items-center gap-1.5 rounded-control px-2 font-display text-[13.5px] font-semibold transition-colors",
                @workspace_doc_active == "initiatives" && "bg-pine-bg text-pine-fg",
                @workspace_doc_active != "initiatives" && "text-muted hover:bg-canvas hover:text-ink"
              ]}
            >
              <span>initiatives.md</span>
              <span
                :if={@active_initiatives_count > 0}
                class="font-mono text-[10.5px] font-medium tabular-nums opacity-80"
              >
                {@active_initiatives_count}
              </span>
            </button>
          </div>
          <span
            :if={@workspace_doc_active != "initiatives"}
            class="shrink-0 font-mono text-[11px] tabular-nums text-muted"
          >
            {@open_count} open · {@done_count} done
          </span>
          <span
            :if={@workspace_doc_active == "initiatives"}
            class="truncate font-mono text-[11px] text-muted"
            title={@workspace.name}
          >
            {@workspace.name}
          </span>
        </div>

        <%= if @workspace_doc_active == "initiatives" do %>
          <div class="flex h-[40px] items-center justify-between border-t border-border/80 bg-canvas/55 px-4 text-[12.5px]">
            <nav class="flex h-full items-stretch gap-4" aria-label="Initiatives view mode">
              <button
                type="button"
                phx-click="switch_initiatives_tab"
                phx-value-tab="overview"
                class={[
                  "relative flex h-full cursor-pointer items-center gap-1.5 transition-colors",
                  @initiatives_tab == "overview" && "font-semibold text-pine-fg",
                  @initiatives_tab != "overview" && "font-medium text-muted hover:text-ink"
                ]}
              >
                <span>Overview</span>
                <span
                  :if={@initiatives_tab == "overview"}
                  class="absolute inset-x-0 bottom-0 h-[2px] bg-pine"
                />
              </button>
              <button
                type="button"
                phx-click="switch_initiatives_tab"
                phx-value-tab="markdown"
                class={[
                  "relative flex h-full cursor-pointer items-center gap-1.5 transition-colors",
                  @initiatives_tab == "markdown" && "font-semibold text-pine-fg",
                  @initiatives_tab != "markdown" && "font-medium text-muted hover:text-ink"
                ]}
              >
                <span>Edit Markdown</span>
                <span
                  :if={@initiatives_tab == "markdown"}
                  class="absolute inset-x-0 bottom-0 h-[2px] bg-pine"
                />
              </button>
            </nav>

            <button
              id="initiatives-organize-toggle"
              type="button"
              phx-click="toggle_initiatives_ai_drawer"
              aria-expanded={to_string(@initiatives_ai_open)}
              class={[
                "inline-flex h-7 cursor-pointer items-center gap-1 rounded-control px-2 text-[12px] font-semibold transition-colors",
                @initiatives_ai_open && "bg-pine-bg text-pine-fg",
                not @initiatives_ai_open && "text-ink-2 hover:bg-surface-2"
              ]}
            >
              <span>Propose edit</span>
            </button>
          </div>
        <% else %>
          <div class="flex h-[40px] items-center justify-between border-t border-border/80 bg-canvas/55 px-4 text-[12.5px]">
            <nav class="flex h-full items-stretch gap-4" aria-label="Todo view mode">
              <button
                type="button"
                phx-click="switch_todo_tab"
                phx-value-tab="checklist"
                class={[
                  "relative flex h-full cursor-pointer items-center gap-1.5 transition-colors",
                  @todo_tab == "checklist" && "font-semibold text-pine-fg",
                  @todo_tab != "checklist" && "font-medium text-muted hover:text-ink"
                ]}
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
                  <path d="m2.5 5 1.5 1.5L6.5 4M8.5 5.2h5M2.5 10.8 4 12.3l2.5-2.5M8.5 11h5" />
                </svg>
                <span>Checklist</span>
                <span
                  :if={@todo_tab == "checklist"}
                  class="absolute inset-x-0 bottom-0 h-[2px] bg-pine"
                />
              </button>
              <button
                type="button"
                phx-click="switch_todo_tab"
                phx-value-tab="markdown"
                class={[
                  "relative flex h-full cursor-pointer items-center gap-1.5 transition-colors",
                  @todo_tab == "markdown" && "font-semibold text-pine-fg",
                  @todo_tab != "markdown" && "font-medium text-muted hover:text-ink"
                ]}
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
                  <path d="M4 2.5h5.5L12 5v8.5H4ZM9.5 2.5V5H12M6 8h4M6 10.5h4" />
                </svg>
                <span>Edit Markdown</span>
                <span
                  :if={@todo_tab == "markdown"}
                  class="absolute inset-x-0 bottom-0 h-[2px] bg-pine"
                />
              </button>
            </nav>

            <button
              id="todo-organize-toggle"
              type="button"
              phx-click="toggle_todo_ai_drawer"
              aria-expanded={to_string(@todo_ai_open)}
              class={[
                "inline-flex h-7 cursor-pointer items-center gap-1 rounded-control px-2 text-[12px] font-semibold transition-colors",
                @todo_ai_open && "bg-pine-bg text-pine-fg",
                not @todo_ai_open && "text-ink-2 hover:bg-surface-2"
              ]}
            >
              <svg
                class="h-3.5 w-3.5 shrink-0"
                viewBox="0 0 16 16"
                fill="none"
                stroke="currentColor"
                stroke-width="1.55"
                stroke-linecap="round"
                stroke-linejoin="round"
                aria-hidden="true"
              >
                <path d="M8 2.2 9.4 6 13.2 7.4 9.4 8.8 8 12.6 6.6 8.8 2.8 7.4 6.6 6Z" />
                <path d="M12.5 2.5v2M11.5 3.5h2" />
              </svg>
              <span>Organize</span>
            </button>
          </div>
        <% end %>
      </header>

      <%= if @workspace_doc_active == "initiatives" do %>
        <.initiatives_panel_body
          workspace={@workspace}
          initiatives={@initiatives}
          initiatives_content={@initiatives_content}
          initiatives_tab={@initiatives_tab}
          initiatives_ai_open={@initiatives_ai_open}
          initiatives_ai_error={@initiatives_ai_error}
          initiatives_status_label={@initiatives_status_label}
          initiatives_ai_prompt={@initiatives_ai_prompt}
          initiatives_ai_proposal={@initiatives_ai_proposal}
          initiatives_proposal_diff={@initiatives_proposal_diff}
          initiatives_undo_available={@initiatives_undo_available}
          threads_by_slug={@threads_by_slug}
        />
      <% else %>
        <section
          :if={@todo_ai_open}
          id="todo-ai-organizer-drawer"
          aria-label="AI todo organizer"
          class="shrink-0 border-b border-border border-l-[3px] border-l-pine bg-canvas px-4 py-3"
        >
          <div class="flex items-center justify-between gap-2">
            <span class="text-[12px] font-semibold text-ink">AI todo organizer</span>
            <button
              type="button"
              phx-click="toggle_todo_ai_drawer"
              class="cursor-pointer text-[11.5px] font-medium text-muted hover:text-ink"
            >
              Hide
            </button>
          </div>
          <p :if={@todo_ai_error} role="alert" class="mt-2 text-[12px] text-error-fg">
            {@todo_ai_error}
          </p>
          <div class="mt-2 flex flex-wrap gap-1.5">
            <button
              type="button"
              phx-click="ai_preset_workspace_todo"
              phx-value-preset="group"
              phx-disable-with="Drafting…"
              class="h-6 cursor-pointer rounded-pill border border-border bg-white px-2.5 text-[11.5px] font-medium text-ink-2 transition-colors hover:border-pine-border hover:text-pine-fg disabled:opacity-60"
            >
              Group by priority
            </button>
            <button
              type="button"
              phx-click="ai_preset_workspace_todo"
              phx-value-preset="archive"
              phx-disable-with="Drafting…"
              class="h-6 cursor-pointer rounded-pill border border-border bg-white px-2.5 text-[11.5px] font-medium text-ink-2 transition-colors hover:border-pine-border hover:text-pine-fg disabled:opacity-60"
            >
              Archive done
            </button>
            <button
              type="button"
              phx-click="ai_preset_workspace_todo"
              phx-value-preset="tighten"
              phx-disable-with="Drafting…"
              class="h-6 cursor-pointer rounded-pill border border-border bg-white px-2.5 text-[11.5px] font-medium text-ink-2 transition-colors hover:border-pine-border hover:text-pine-fg disabled:opacity-60"
            >
              Tighten wording
            </button>
          </div>
          <form
            id="workspace-todo-ai-form"
            phx-submit="ai_edit_workspace_todo"
            class="mt-2 flex items-center gap-1.5"
          >
            <label for="todo-ai-prompt" class="sr-only">Ask AI to reshape todo.md</label>
            <input
              id="todo-ai-prompt"
              type="text"
              name="instruction"
              value={@todo_ai_prompt}
              placeholder="Or tell AI how to reshape todo.md…"
              class="h-7 min-w-0 flex-1 rounded-control border border-border-strong bg-white px-2.5 text-[12px] text-ink placeholder:text-muted/80 focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
            />
            <button
              type="submit"
              phx-disable-with="Drafting…"
              class="h-7 shrink-0 cursor-pointer rounded-control bg-cta px-2.5 text-[12px] font-semibold text-white hover:bg-cta-hover disabled:opacity-60"
            >
              Propose
            </button>
          </form>
        </section>

        <section
          :if={@todo_ai_proposal != nil}
          id="todo-ai-proposal-card"
          aria-label="AI proposed update to todo.md"
          class="shrink-0 border-b border-border border-l-[3px] border-l-pine bg-pine-bg/45 px-4 py-3 text-[12.5px]"
        >
          <div class="flex items-center justify-between gap-2">
            <span class="font-semibold text-pine-fg">AI proposed update to todo.md</span>
            <span class="font-mono text-[11px] text-muted">{@todo_ai_proposal.model}</span>
          </div>

          <%= if @proposal_diff != [] do %>
            <div class="mt-2 max-h-48 space-y-1 overflow-y-auto font-mono text-[12px] leading-[1.45]">
              <div
                :for={line <- @proposal_diff}
                class={[
                  "flex items-start gap-1.5 px-1.5 py-0.5",
                  line.kind == :add && "bg-pine-bg/85 text-pine-fg",
                  line.kind == :del && "bg-error-bg/85 text-error-fg line-through"
                ]}
              >
                <span class="w-3 shrink-0 select-none font-bold">{line.badge}</span>
                <span class="min-w-0 flex-1 break-words">{line.text}</span>
              </div>
            </div>
          <% else %>
            <pre class="mt-2 max-h-48 overflow-auto whitespace-pre-wrap font-mono text-[12px] text-ink-2">{@todo_ai_proposal.proposed}</pre>
          <% end %>

          <div class="mt-2.5 flex items-center gap-2">
            <button
              type="button"
              phx-click="apply_todo_ai_proposal"
              phx-disable-with="Applying…"
              class="inline-flex h-7 cursor-pointer items-center rounded-control bg-cta px-3 text-[12px] font-semibold text-white hover:bg-cta-hover disabled:opacity-60"
            >
              Apply update
            </button>
            <button
              type="button"
              phx-click="discard_todo_ai_proposal"
              class="inline-flex h-7 cursor-pointer items-center rounded-control border border-border bg-white px-2.5 text-[12px] font-medium text-ink-2 hover:bg-surface-2"
            >
              Discard
            </button>
          </div>
        </section>

        <div
          :if={@todo_undo_available and is_nil(@todo_ai_proposal)}
          id="todo-undo-banner"
          class="flex shrink-0 items-center justify-between gap-2 border-b border-border border-l-[3px] border-l-border-strong bg-canvas px-4 py-2 text-[12.5px] text-ink-2"
        >
          <span>Updated <code class="font-mono text-[11.5px]">todo.md</code></span>
          <button
            type="button"
            phx-click="undo_workspace_todo"
            phx-disable-with="Reverting…"
            class="inline-flex h-6 cursor-pointer items-center gap-1 rounded-control border border-border bg-white px-2 text-[11.5px] font-semibold text-ink hover:bg-surface-2 disabled:opacity-60"
          >
            Undo update
          </button>
        </div>

        <%= if @todo_tab == "markdown" do %>
          <form
            id="workspace-todo-form"
            phx-submit="save_workspace_todo"
            class="flex min-h-0 flex-1 flex-col"
          >
            <label for="workspace-todo-editor" class="sr-only">Edit todo.md directly</label>
            <textarea
              id="workspace-todo-editor"
              name="content"
              spellcheck="false"
              class="min-h-0 flex-1 resize-none border-0 bg-white px-4 py-3.5 font-mono text-[12.5px] leading-[1.6] text-ink focus:outline-none"
            >{@todo_content}</textarea>
            <div class="flex shrink-0 items-center justify-between border-t border-border bg-canvas/65 px-4 py-2.5">
              <span class="font-mono text-[11.5px] text-muted">
                {@todo_status_label || "Workspace todo.md"}
              </span>
              <button
                type="submit"
                phx-disable-with="Saving…"
                class="inline-flex h-7 cursor-pointer items-center rounded-control bg-cta px-3 text-[12px] font-semibold text-white hover:bg-cta-hover disabled:opacity-60"
              >
                Save todo.md
              </button>
            </div>
          </form>
        <% else %>
          <form
            id="workspace-todo-quick-add-form"
            phx-submit="quick_add_workspace_todo"
            class="flex shrink-0 items-center gap-2 border-b border-border px-4 py-2.5"
          >
            <svg
              class="h-3.5 w-3.5 shrink-0 text-muted"
              viewBox="0 0 16 16"
              fill="none"
              stroke="currentColor"
              stroke-width="1.75"
              stroke-linecap="round"
              aria-hidden="true"
            >
              <path d="M8 3.5v9M3.5 8h9" />
            </svg>
            <label for="todo-quick-add" class="sr-only">Add todo item</label>
            <input
              id="todo-quick-add"
              type="text"
              name="text"
              placeholder="Add a todo and press Enter…"
              class="min-w-0 flex-1 border-0 bg-transparent text-[13.5px] text-ink placeholder:text-muted/80 focus:outline-none"
            />
            <button
              type="submit"
              phx-disable-with="Adding…"
              class="inline-flex h-7 shrink-0 cursor-pointer items-center rounded-control border border-border bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface-2 disabled:opacity-60"
            >
              Add
            </button>
          </form>

          <div id="workspace-todo-checklist" class="min-h-0 flex-1 overflow-y-auto">
            <div :if={@items == []} class="px-4 py-6 text-[13px] text-muted">
              No checklist items yet. Add one above, switch to Edit Markdown, or ask in <strong class="font-semibold text-ink-2">#general</strong>.
            </div>

            <div :for={{section_label, group_items} <- @open_groups}>
              <div
                :if={section_label != nil}
                class="border-b border-border/80 bg-canvas/45 px-4 py-1.5 text-[11px] font-semibold uppercase tracking-wide text-muted"
              >
                {section_label} · {length(group_items)}
              </div>
              <ul class="divide-y divide-border/75 border-b border-border/75">
                <.todo_checklist_row
                  :for={item <- group_items}
                  item={item}
                  workspace={@workspace}
                  threads_by_slug={@threads_by_slug}
                />
              </ul>
            </div>

            <div :if={@done_items != []}>
              <button
                id="todo-completed-toggle"
                type="button"
                phx-click="toggle_todo_completed"
                phx-value-open={to_string(not @completed_visible?)}
                aria-expanded={to_string(@completed_visible?)}
                class="flex w-full cursor-pointer items-center justify-between border-b border-border/75 bg-canvas/35 px-4 py-2 text-[11.5px] font-semibold uppercase tracking-wide text-muted hover:bg-canvas"
              >
                <span class="flex items-center gap-1.5">
                  <svg
                    class={[
                      "h-3.5 w-3.5 shrink-0 transition-transform",
                      @completed_visible? && "rotate-90"
                    ]}
                    viewBox="0 0 16 16"
                    fill="none"
                    stroke="currentColor"
                    stroke-width="1.7"
                    stroke-linecap="round"
                    stroke-linejoin="round"
                    aria-hidden="true"
                  >
                    <path d="m6 4 4 4-4 4" />
                  </svg>
                  <span>Completed · {@done_count}</span>
                </span>
                <span class="text-[11px] font-normal normal-case">
                  {if @completed_visible?, do: "Hide", else: "Show"}
                </span>
              </button>
              <ul
                :if={@completed_visible?}
                id="workspace-todo-completed-list"
                class="divide-y divide-border/75 border-b border-border/75"
              >
                <.todo_checklist_row
                  :for={item <- @done_items}
                  item={item}
                  workspace={@workspace}
                  threads_by_slug={@threads_by_slug}
                />
              </ul>
            </div>
          </div>

          <div class="flex shrink-0 items-center justify-between border-t border-border bg-canvas/45 px-4 py-2 text-[11.5px] text-muted">
            <span>
              Chat in <strong class="font-semibold text-ink-2">#general</strong>
              to plan or update with AI
            </span>
            <span class="font-mono">{@todo_status_label || "todo.md"}</span>
          </div>
        <% end %>
      <% end %>
    </aside>
    """
  end

  attr :workspace, :map, required: true
  attr :initiatives, :list, default: []
  attr :initiatives_content, :string, default: ""
  attr :initiatives_tab, :string, default: "overview"
  attr :initiatives_ai_open, :boolean, default: false
  attr :initiatives_ai_error, :string, default: nil
  attr :initiatives_status_label, :string, default: nil
  attr :initiatives_ai_prompt, :string, default: ""
  attr :initiatives_ai_proposal, :map, default: nil
  attr :initiatives_proposal_diff, :list, default: []
  attr :initiatives_undo_available, :boolean, default: false
  attr :threads_by_slug, :map, default: %{}

  defp initiatives_panel_body(assigns) do
    ~H"""
    <section
      :if={@initiatives_ai_open}
      id="initiatives-ai-organizer-drawer"
      aria-label="Propose edit to initiatives.md"
      class="shrink-0 border-b border-border border-l-[3px] border-l-pine bg-canvas px-4 py-3"
    >
      <div class="flex items-center justify-between gap-2">
        <span class="text-[12px] font-semibold text-ink">Propose update to initiatives.md</span>
        <button
          type="button"
          phx-click="toggle_initiatives_ai_drawer"
          class="cursor-pointer text-[11.5px] font-medium text-muted hover:text-ink"
        >
          Hide
        </button>
      </div>
      <p :if={@initiatives_ai_error} role="alert" class="mt-2 text-[12px] text-error-fg">
        {@initiatives_ai_error}
      </p>
      <form
        id="workspace-initiatives-ai-form"
        phx-submit="ai_edit_workspace_initiatives"
        class="mt-2 flex items-center gap-1.5"
      >
        <label for="initiatives-ai-prompt" class="sr-only">Describe update to initiatives.md</label>
        <input
          id="initiatives-ai-prompt"
          type="text"
          name="instruction"
          value={@initiatives_ai_prompt}
          placeholder="Add an initiative, update status, or link a #thread…"
          class="h-7 min-w-0 flex-1 rounded-control border border-border-strong bg-white px-2.5 text-[12px] text-ink placeholder:text-muted/80 focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
        />
        <button
          type="submit"
          phx-disable-with="Drafting…"
          class="h-7 shrink-0 cursor-pointer rounded-control bg-cta px-2.5 text-[12px] font-semibold text-white hover:bg-cta-hover disabled:opacity-60"
        >
          Propose
        </button>
      </form>
    </section>

    <section
      :if={@initiatives_ai_proposal != nil}
      id="initiatives-ai-proposal-card"
      aria-label="AI proposed update to initiatives.md"
      class="shrink-0 border-b border-border border-l-[3px] border-l-pine bg-pine-bg/45 px-4 py-3 text-[12.5px]"
    >
      <div class="flex items-center justify-between gap-2">
        <span class="font-semibold text-pine-fg">Proposed update to initiatives.md</span>
        <span class="font-mono text-[11px] text-muted">{@initiatives_ai_proposal.model}</span>
      </div>

      <%= if @initiatives_proposal_diff != [] do %>
        <div class="mt-2 max-h-48 space-y-1 overflow-y-auto font-mono text-[12px] leading-[1.45]">
          <div
            :for={line <- @initiatives_proposal_diff}
            class={[
              "flex items-start gap-1.5 px-1.5 py-0.5",
              line.kind == :add && "bg-pine-bg/85 text-pine-fg",
              line.kind == :del && "bg-error-bg/85 text-error-fg line-through"
            ]}
          >
            <span class="w-3 shrink-0 select-none font-bold">{line.badge}</span>
            <span class="min-w-0 flex-1 break-words">{line.text}</span>
          </div>
        </div>
      <% else %>
        <pre class="mt-2 max-h-48 overflow-auto whitespace-pre-wrap font-mono text-[12px] text-ink-2">{@initiatives_ai_proposal.proposed}</pre>
      <% end %>

      <div class="mt-2.5 flex items-center gap-2">
        <button
          type="button"
          phx-click="apply_initiatives_ai_proposal"
          phx-disable-with="Applying…"
          class="inline-flex h-7 cursor-pointer items-center rounded-control bg-cta px-3 text-[12px] font-semibold text-white hover:bg-cta-hover disabled:opacity-60"
        >
          Apply update
        </button>
        <button
          type="button"
          phx-click="discard_initiatives_ai_proposal"
          class="inline-flex h-7 cursor-pointer items-center rounded-control border border-border bg-white px-2.5 text-[12px] font-medium text-ink-2 hover:bg-surface-2"
        >
          Discard
        </button>
      </div>
    </section>

    <div
      :if={@initiatives_undo_available and is_nil(@initiatives_ai_proposal)}
      id="initiatives-undo-banner"
      class="flex shrink-0 items-center justify-between gap-2 border-b border-border border-l-[3px] border-l-border-strong bg-canvas px-4 py-2 text-[12.5px] text-ink-2"
    >
      <span>Updated <code class="font-mono text-[11.5px]">initiatives.md</code></span>
      <button
        type="button"
        phx-click="undo_workspace_initiatives"
        phx-disable-with="Reverting…"
        class="inline-flex h-6 cursor-pointer items-center gap-1 rounded-control border border-border bg-white px-2 text-[11.5px] font-semibold text-ink hover:bg-surface-2 disabled:opacity-60"
      >
        Undo update
      </button>
    </div>

    <%= if @initiatives_tab == "markdown" do %>
      <form
        id="workspace-initiatives-form"
        phx-submit="save_workspace_initiatives"
        class="flex min-h-0 flex-1 flex-col"
      >
        <label for="workspace-initiatives-editor" class="sr-only">
          Edit initiatives.md directly
        </label>
        <textarea
          id="workspace-initiatives-editor"
          name="content"
          spellcheck="false"
          placeholder="# Workspace Initiatives…"
          class="min-h-0 flex-1 resize-none border-0 bg-white px-4 py-3.5 font-mono text-[12.5px] leading-[1.6] text-ink focus:outline-none"
        >{@initiatives_content}</textarea>
        <div class="flex shrink-0 items-center justify-between border-t border-border bg-canvas/65 px-4 py-2.5">
          <span class="font-mono text-[11.5px] text-muted">
            {@initiatives_status_label || "Workspace initiatives.md"}
          </span>
          <button
            type="submit"
            phx-disable-with="Saving…"
            class="inline-flex h-7 cursor-pointer items-center rounded-control bg-cta px-3 text-[12px] font-semibold text-white hover:bg-cta-hover disabled:opacity-60"
          >
            Save initiatives.md
          </button>
        </div>
      </form>
    <% else %>
      <div id="workspace-initiatives-overview" class="min-h-0 flex-1 overflow-y-auto">
        <div :if={@initiatives == []} class="space-y-3 px-4 py-6 text-[13px] text-muted">
          <p class="font-semibold text-ink">No initiatives captured yet</p>
          <p class="leading-[1.5]">
            Keep <code class="font-mono text-[12px]">initiatives.md</code>
            short and human-owned: the 3–7 active or parked bets this workspace is aiming toward, plus what would change priority.
          </p>
          <div class="flex flex-wrap items-center gap-2">
            <button
              :if={is_nil(@initiatives_content)}
              id="create-starter-initiatives-btn"
              type="button"
              phx-click="create_starter_initiatives"
              class="inline-flex h-7 cursor-pointer items-center rounded-control border border-pine-border bg-pine-bg px-2.5 text-[12px] font-semibold text-pine-fg hover:underline"
            >
              Create starter initiatives.md
            </button>
            <button
              type="button"
              phx-click="switch_initiatives_tab"
              phx-value-tab="markdown"
              class="inline-flex h-7 cursor-pointer items-center rounded-control border border-border bg-white px-2.5 text-[12px] font-medium text-ink-2 hover:bg-surface-2"
            >
              Edit Markdown
            </button>
          </div>
        </div>

        <ul :if={@initiatives != []} class="divide-y divide-border/80">
          <li
            :for={item <- @initiatives}
            id={"initiative-item-#{item.line_index}"}
            class="space-y-1.5 px-4 py-3 hover:bg-canvas/60"
          >
            <div class="flex items-start justify-between gap-2">
              <p class="min-w-0 flex-1 text-[13.5px] font-semibold leading-snug text-ink">
                {item.title}
              </p>
              <span class={[
                "shrink-0 rounded-badge px-1.5 py-0.5 font-mono text-[10.5px] font-semibold uppercase",
                initiative_status_badge_class(item.status)
              ]}>
                {item.status}
              </span>
            </div>
            <p :if={item.summary != ""} class="text-[12.5px] leading-[1.45] text-ink-2">
              {item.summary}
            </p>
            <ul :if={item.details != []} class="space-y-0.5 pl-3 text-[12px] text-muted">
              <li :for={detail <- item.details} class="list-disc">
                {detail}
              </li>
            </ul>
            <div :if={item.linked_slugs != []} class="flex flex-wrap items-center gap-1.5 pt-0.5">
              <%= for slug <- item.linked_slugs do %>
                <%= if target = Map.get(@threads_by_slug, slug) do %>
                  <.link
                    patch={~p"/workspaces/#{@workspace.id}/threads/#{target.id}"}
                    class="inline-flex items-center rounded-badge border border-pine-border bg-pine-bg px-1.5 py-0.5 font-mono text-[11px] font-semibold text-pine-fg hover:underline"
                  >
                    #{slug}
                  </.link>
                <% else %>
                  <span class="inline-flex items-center rounded-badge border border-border bg-canvas px-1.5 py-0.5 font-mono text-[11px] text-muted">
                    #{slug}
                  </span>
                <% end %>
              <% end %>
            </div>
          </li>
        </ul>
      </div>

      <div class="flex shrink-0 items-center justify-between border-t border-border bg-canvas/45 px-4 py-2 text-[11.5px] text-muted">
        <span>Human-owned strategic bets</span>
        <span class="font-mono">{@initiatives_status_label || "initiatives.md"}</span>
      </div>
    <% end %>
    """
  end

  defp initiative_status_badge_class("active"), do: "bg-pine-bg text-pine-fg"
  defp initiative_status_badge_class("exploring"), do: "bg-caution-bg text-caution-fg"
  defp initiative_status_badge_class("done"), do: "bg-surface-2 text-muted"
  defp initiative_status_badge_class(_), do: "bg-canvas text-muted ring-1 ring-border"

  attr :item, :map, required: true
  attr :workspace, :map, required: true
  attr :threads_by_slug, :map, required: true

  defp todo_checklist_row(assigns) do
    linked? =
      is_binary(assigns.item.linked_slug) and
        Map.has_key?(assigns.threads_by_slug, assigns.item.linked_slug)

    assigns = assign(assigns, :linked?, linked?)

    ~H"""
    <li
      id={"todo-item-#{@item.line_index}"}
      class="group flex items-start gap-2.5 px-4 py-2.5 transition-colors hover:bg-canvas/75"
    >
      <button
        type="button"
        phx-click="toggle_workspace_todo_item"
        phx-value-line={@item.line_index}
        aria-pressed={to_string(@item.checked?)}
        aria-label={if @item.checked?, do: "Mark incomplete", else: "Mark complete"}
        class={[
          "mt-0.5 flex h-4 w-4 shrink-0 cursor-pointer items-center justify-center rounded-[4px] border transition-colors",
          @item.checked? && "border-pine bg-pine text-white",
          not @item.checked? && "border-border-strong bg-white text-transparent hover:border-pine"
        ]}
      >
        <svg
          class="h-3 w-3 shrink-0"
          viewBox="0 0 16 16"
          fill="none"
          stroke="currentColor"
          stroke-width="2.2"
          stroke-linecap="round"
          stroke-linejoin="round"
          aria-hidden="true"
        >
          <path d="m3.5 8.5 3 3 6-7" />
        </svg>
      </button>
      <div class="min-w-0 flex-1">
        <div class="flex items-start justify-between gap-2">
          <div class={[
            "min-w-0 flex-1 break-words text-[13.5px] leading-[1.45]",
            @item.checked? && "text-muted line-through",
            not @item.checked? && "text-ink"
          ]}>
            {todo_display_text(@item.text, @item.linked_slug, @linked?)}
          </div>
          <button
            :if={not @linked? and not @item.checked?}
            type="button"
            phx-click="promote_todo_to_spec"
            phx-value-line={@item.line_index}
            phx-disable-with="Creating…"
            class="mt-0.5 inline-flex shrink-0 cursor-pointer items-center gap-1 text-[11.5px] font-semibold text-pine-fg opacity-0 transition-opacity hover:underline focus:opacity-100 focus-visible:opacity-100 group-hover:opacity-100 disabled:opacity-100"
          >
            <span>Create spec</span>
            <svg
              class="h-3 w-3 shrink-0"
              viewBox="0 0 16 16"
              fill="none"
              stroke="currentColor"
              stroke-width="1.7"
              stroke-linecap="round"
              stroke-linejoin="round"
              aria-hidden="true"
            >
              <path d="M3.5 8h9M9 4.5 12.5 8 9 11.5" />
            </svg>
          </button>
        </div>
        <div :if={@linked?} class="mt-1 flex flex-wrap items-center gap-2">
          <.link
            patch={~p"/workspaces/#{@workspace.id}/threads/#{@threads_by_slug[@item.linked_slug].id}"}
            class="inline-flex items-center rounded-pill bg-pine-bg px-2 py-0.5 font-mono text-[11px] font-medium text-pine-fg hover:underline"
          >
            #{@item.linked_slug}
          </.link>
        </div>
      </div>
    </li>
    """
  end

  defp group_todo_sections(items) do
    items
    |> Enum.chunk_by(& &1.section)
    |> Enum.map(fn [first | _] = group -> {first.section, group} end)
  end

  attr :workspace, :map, required: true
  attr :container_revision, :string, default: nil
  attr :sandbox_draft, :map, default: nil
  attr :env_refine_error, :string, default: nil
  attr :env_tab, :string, default: "containerfile"
  attr :env_refine_open, :boolean, default: false
  attr :env_preview_format, :string, default: "seatbelt"
  attr :env_status_label, :string, default: nil
  attr :sandbox_status_label, :string, default: nil
  attr :containerfile_content, :string, default: nil
  attr :container_prompt, :string, default: ""
  attr :container_proposal, :map, default: nil
  attr :container_undo_available, :boolean, default: false
  attr :container_build_status, :atom, default: :idle
  attr :container_build_log, :string, default: nil
  attr :cloud_runner_orgs, :list, default: []
  attr :cloud_user_id, :string, default: nil
  attr :workspace_secrets, :list, default: nil

  def workspace_environment_view(assigns) do
    sandbox_policy = SandboxPolicy.from_map(assigns.workspace.sandbox_policy)

    sandbox_policy =
      if assigns.sandbox_draft do
        %{
          SandboxPolicy.from_map(assigns.sandbox_draft)
          | allowed_domains: sandbox_policy.allowed_domains
        }
      else
        sandbox_policy
      end

    seatbelt_available? = SandboxPolicy.seatbelt_available?()
    bwrap_available? = SandboxPolicy.bwrap_available?()
    workspace_secrets = assigns.workspace_secrets || WorkspaceSecrets.list(assigns.workspace)
    home = System.user_home() || "/Users/developer"

    seatbelt_preview =
      SandboxPolicy.compile_seatbelt(sandbox_policy, %{
        home: home,
        checkout_dir: Path.join([SpecFiles.state_dir(), "checkouts", "<run>"]),
        run_dir: Path.join([SpecFiles.state_dir(), "runs", "<run>"]),
        cache_dir:
          Path.join([SpecFiles.state_dir(), "caches", "workspace-#{assigns.workspace.id}"]),
        state_dir: SpecFiles.state_dir(),
        credentials_dir: RuntimeConfig.default_credentials_dir(),
        egress_port: 49_000
      })

    openshell_preview =
      SandboxPolicy.compile_openshell(sandbox_policy, checkout_dir: "/workspace")

    proposal_diff =
      case assigns.container_proposal do
        %{previous: previous, proposed: proposed} ->
          WorkspaceDocs.diff_todo_lines(previous, proposed)

        _ ->
          []
      end

    header_build_primary? =
      assigns.env_tab == "containerfile" and is_binary(assigns.containerfile_content) and
        is_nil(assigns.container_proposal) and not assigns.env_refine_open

    assigns =
      assigns
      |> assign(:sandbox_policy, sandbox_policy)
      |> assign(:seatbelt_available?, seatbelt_available?)
      |> assign(:bwrap_available?, bwrap_available?)
      |> assign(:workspace_secrets, workspace_secrets)
      |> assign(:seatbelt_preview, seatbelt_preview)
      |> assign(:openshell_preview, openshell_preview)
      |> assign(:proposal_diff, proposal_diff)
      |> assign(:header_build_primary?, header_build_primary?)

    ~H"""
    <div class="flex min-h-0 min-w-0 flex-1 flex-col overflow-hidden bg-white">
      <header class="shrink-0 border-b border-hairline bg-white">
        <div class="flex min-h-[54px] flex-wrap items-center justify-between gap-2.5 px-4 py-2.5 sm:px-6">
          <div class="flex min-w-0 items-center gap-2.5">
            <h1 class="font-display text-[17px] font-semibold leading-tight tracking-[-0.015em] text-ink sm:text-[18px]">
              Environment
            </h1>
            <span class="truncate rounded-pill bg-canvas px-2.5 py-0.5 font-mono text-[11.5px] font-medium text-muted">
              {@workspace.name}
            </span>
          </div>

          <div class="flex w-full shrink-0 flex-wrap items-center gap-2 sm:w-auto">
            <.link
              id="env-models-link"
              patch={~p"/models?workspace_id=#{@workspace.id}"}
              class="inline-flex min-h-[40px] items-center gap-1 rounded-control border border-hairline-med bg-white px-2.5 text-[12.5px] font-medium text-ink-2 transition-colors hover:border-border-strong hover:bg-surface hover:text-ink sm:px-3 md:min-h-0 md:h-8"
            >
              <span>Models</span>
            </.link>
            <.link
              id="env-accounts-link"
              patch={~p"/accounts?workspace_id=#{@workspace.id}"}
              class="inline-flex min-h-[40px] items-center gap-1 rounded-control border border-hairline-med bg-white px-2.5 text-[12.5px] font-medium text-ink-2 transition-colors hover:border-border-strong hover:bg-surface hover:text-ink sm:px-3 md:min-h-0 md:h-8"
            >
              <span class="hidden sm:inline">Accounts &amp; keys</span>
              <span class="sm:hidden">Accounts</span>
            </.link>
            <button
              :if={@env_tab == "containerfile" and is_binary(@containerfile_content)}
              id="build-workspace-container-btn"
              type="button"
              phx-click="build_workspace_containerfile"
              disabled={@container_build_status == :building}
              class={[
                "inline-flex min-h-[40px] cursor-pointer items-center gap-1.5 rounded-control px-3 text-[12.5px] font-semibold transition-colors disabled:opacity-60 sm:px-3.5 md:min-h-0 md:h-8",
                @header_build_primary? && "bg-cta text-white hover:bg-cta-hover",
                not @header_build_primary? &&
                  "border border-hairline-med bg-white text-ink hover:border-border-strong hover:bg-surface"
              ]}
            >
              <svg
                class="h-3.5 w-3.5 shrink-0"
                viewBox="0 0 16 16"
                fill="currentColor"
                aria-hidden="true"
              >
                <path d="M4.5 3.3c0-.5.55-.82.98-.57l7.5 4.42c.44.26.44.88 0 1.14l-7.5 4.42a.66.66 0 0 1-.98-.57V3.3Z" />
              </svg>
              <span>
                {if @container_build_status == :building, do: "Building…", else: "Build local image"}
              </span>
            </button>
          </div>
        </div>

        <div class="no-scrollbar flex min-h-[44px] items-center justify-between gap-3 overflow-x-auto border-t border-hairline bg-canvas/50 px-4 text-[13px] sm:px-6 md:h-[42px] md:min-h-0">
          <nav class="flex h-full shrink-0 items-stretch gap-5" aria-label="Environment sections">
            <.link
              id="env-tab-containerfile"
              patch={~p"/workspaces/#{@workspace.id}/environment?tab=containerfile"}
              aria-current={@env_tab == "containerfile" && "page"}
              class={[
                "relative flex min-h-[44px] shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap transition-colors md:min-h-0 md:h-full",
                @env_tab == "containerfile" && "font-semibold text-pine-fg",
                @env_tab != "containerfile" && "font-medium text-muted hover:text-ink"
              ]}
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
                <path d="M8 1.8 13.5 5v6L8 14.2 2.5 11V5Z" />
                <path d="M8 8.2 13.5 5M8 8.2 2.5 5M8 8.2v6" />
              </svg>
              <span>Containerfile</span>
              <span
                :if={@env_tab == "containerfile"}
                class="absolute inset-x-0 bottom-0 h-[2px] bg-pine"
              />
            </.link>

            <.link
              id="env-tab-sandbox"
              patch={~p"/workspaces/#{@workspace.id}/environment?tab=sandbox"}
              aria-current={@env_tab == "sandbox" && "page"}
              class={[
                "relative flex min-h-[44px] shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap transition-colors md:min-h-0 md:h-full",
                @env_tab == "sandbox" && "font-semibold text-pine-fg",
                @env_tab != "sandbox" && "font-medium text-muted hover:text-ink"
              ]}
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
                <path d="M8 2 13 4v4c0 3-2 4.8-5 6-3-1.2-5-3-5-6V4Z" />
                <path d="m5.8 8 1.5 1.5 3-3.2" />
              </svg>
              <span>Sandbox &amp; Egress</span>
              <span
                :if={@env_tab == "sandbox"}
                class="absolute inset-x-0 bottom-0 h-[2px] bg-pine"
              />
            </.link>

            <.link
              id="env-tab-secrets"
              patch={~p"/workspaces/#{@workspace.id}/environment?tab=secrets"}
              aria-current={@env_tab == "secrets" && "page"}
              class={[
                "relative flex min-h-[44px] shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap transition-colors md:min-h-0 md:h-full",
                @env_tab == "secrets" && "font-semibold text-pine-fg",
                @env_tab != "secrets" && "font-medium text-muted hover:text-ink"
              ]}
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
                <circle cx="5.5" cy="10.5" r="2.7" />
                <path d="m7.5 8.5 5.8-5.8M11 5l1.8 1.8M12.3 3.7l1.5 1.5" />
              </svg>
              <span>Secrets</span>
              <span class="rounded-pill bg-surface px-1.5 py-0.5 font-mono text-[10.5px] font-medium text-ink-2 tabular-nums">
                {length(@workspace_secrets)}
              </span>
              <span
                :if={@env_tab == "secrets"}
                class="absolute inset-x-0 bottom-0 h-[2px] bg-pine"
              />
            </.link>
          </nav>
        </div>
      </header>

      <%= cond do %>
        <% @env_tab == "sandbox" -> %>
          <section
            id="workspace-sandbox-policy-section"
            aria-label="Local Sandbox & Egress Policy"
            class="min-h-0 flex-1 overflow-y-auto"
          >
            <div class="flex flex-wrap items-center justify-between gap-2 border-b border-hairline bg-canvas/50 px-4 py-3 text-[13px] sm:px-6">
              <div class="flex flex-wrap items-center gap-2">
                <span class="sr-only">Local Sandbox &amp; Egress Policy</span>
                <span class="inline-flex rounded-pill bg-pine-bg px-2.5 py-0.5 font-mono text-[11px] font-semibold text-pine-fg">
                  Inference Proxy · Zero raw keys in harness
                </span>
                <span class={[
                  "inline-flex rounded-pill px-2.5 py-0.5 font-mono text-[11px] font-semibold",
                  (@seatbelt_available? or @bwrap_available?) && "bg-pine-bg/70 text-pine-fg",
                  not (@seatbelt_available? or @bwrap_available?) && "bg-caution-bg text-caution-fg"
                ]}>
                  {cond do
                    @seatbelt_available? -> "macOS Seatbelt ready"
                    @bwrap_available? -> "Linux bubblewrap ready"
                    true -> "OS sandbox unavailable on host"
                  end}
                </span>
              </div>
              <span class="text-[12.5px] text-muted">
                Compiles identically for macOS Seatbelt, Linux bubblewrap, and OpenShell cloud runs
              </span>
            </div>

            <div class="divide-y divide-hairline">
              <form
                id="workspace-sandbox-policy-form"
                phx-change="edit_workspace_sandbox_policy"
                phx-submit="save_workspace_sandbox_policy"
                class="divide-y divide-hairline"
              >
                <div class="grid gap-4 px-4 py-5 sm:px-6 lg:grid-cols-[260px_minmax(0,1fr)]">
                  <div class="min-w-0">
                    <h2 class="font-display text-[15.5px] font-semibold text-ink">
                      Execution isolation
                    </h2>
                    <p class="mt-1 text-[13.5px] leading-[1.55] text-muted">
                      Isolates local <code class="font-mono text-[12.5px]">factory-harness</code>
                      tool execution without Docker Desktop or a background VM.
                    </p>
                  </div>

                  <div class="grid min-w-0 max-w-[680px] gap-4 sm:grid-cols-2">
                    <div class="min-w-0">
                      <label
                        for="sandbox-mode-select"
                        class="block text-[13px] font-semibold text-ink"
                      >
                        Local isolation mode
                      </label>
                      <select
                        id="sandbox-mode-select"
                        name="mode"
                        class="mt-1.5 h-10 w-full rounded-control border border-hairline-med bg-white px-3 text-[13.5px] text-ink focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15 md:h-9 md:text-[13px]"
                      >
                        <option value="auto" selected={@sandbox_policy.mode == "auto"}>
                          Auto (Seatbelt on macOS, bubblewrap on Linux)
                        </option>
                        <option value="seatbelt" selected={@sandbox_policy.mode == "seatbelt"}>
                          macOS Seatbelt required (fail closed if unavailable)
                        </option>
                        <option value="bwrap" selected={@sandbox_policy.mode == "bwrap"}>
                          Linux bubblewrap required (fail closed if unavailable)
                        </option>
                        <option value="disabled" selected={@sandbox_policy.mode == "disabled"}>
                          Disabled (host process only)
                        </option>
                      </select>
                    </div>

                    <div class="min-w-0">
                      <label
                        for="sandbox-egress-select"
                        class="block text-[13px] font-semibold text-ink"
                      >
                        Outbound network policy
                      </label>
                      <select
                        id="sandbox-egress-select"
                        name="egress_mode"
                        class="mt-1.5 h-10 w-full rounded-control border border-hairline-med bg-white px-3 text-[13.5px] text-ink focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15 md:h-9 md:text-[13px]"
                      >
                        <option
                          value="proxy_allowlist"
                          selected={@sandbox_policy.egress_mode == "proxy_allowlist"}
                        >
                          Loopback allowlist proxy (recommended)
                        </option>
                        <option value="offline" selected={@sandbox_policy.egress_mode == "offline"}>
                          Offline (deny all outbound internet)
                        </option>
                        <option
                          value="unrestricted"
                          selected={@sandbox_policy.egress_mode == "unrestricted"}
                        >
                          Unrestricted network
                        </option>
                      </select>
                    </div>
                  </div>
                </div>

                <div class="grid gap-4 px-4 py-5 sm:px-6 lg:grid-cols-[260px_minmax(0,1fr)]">
                  <div class="min-w-0">
                    <h2 class="font-display text-[15.5px] font-semibold text-ink">Egress presets</h2>
                    <p class="mt-1 text-[13.5px] leading-[1.55] text-muted">
                      Curated host groups allowed through the loopback proxy when allowlist mode is active.
                    </p>
                  </div>

                  <div class="min-w-0 max-w-[680px] space-y-3 text-[14px]">
                    <label class="flex min-h-[40px] cursor-pointer items-start gap-3">
                      <input type="hidden" name="preset_package_registries" value="false" />
                      <input
                        type="checkbox"
                        name="preset_package_registries"
                        value="true"
                        checked={"package_registries" in @sandbox_policy.egress_presets}
                        class="mt-1 h-4 w-4 shrink-0 rounded accent-pine"
                      />
                      <span>
                        <strong class="font-semibold text-ink">Package registries preset</strong>
                        <span class="block text-[13px] text-muted">
                          Allows npm, Hex, Crates, PyPI, and Go module proxies.
                        </span>
                      </span>
                    </label>

                    <label class="flex min-h-[40px] cursor-pointer items-start gap-3">
                      <input type="hidden" name="preset_github_readonly" value="false" />
                      <input
                        type="checkbox"
                        name="preset_github_readonly"
                        value="true"
                        checked={"github_readonly" in @sandbox_policy.egress_presets}
                        class="mt-1 h-4 w-4 shrink-0 rounded accent-pine"
                      />
                      <span>
                        <strong class="font-semibold text-ink">GitHub tarballs preset</strong>
                        <span class="block text-[13px] text-muted">
                          Read-only release archive downloads without exposing the GitHub API.
                        </span>
                      </span>
                    </label>

                    <label class="flex min-h-[40px] cursor-pointer items-start gap-3">
                      <input type="hidden" name="allow_loopback_tests" value="false" />
                      <input
                        type="checkbox"
                        name="allow_loopback_tests"
                        value="true"
                        checked={@sandbox_policy.allow_loopback_tests}
                        class="mt-1 h-4 w-4 shrink-0 rounded accent-pine"
                      />
                      <span>
                        <strong class="font-semibold text-ink">Allow loopback test servers</strong>
                        <span class="block text-[13px] text-muted">
                          Off by default: pins Seatbelt TCP strictly to the egress proxy port.
                        </span>
                      </span>
                    </label>

                    <div class="flex flex-wrap items-center gap-3 pt-2">
                      <button
                        type="submit"
                        phx-disable-with="Saving…"
                        class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control bg-cta px-4 text-[13px] font-semibold text-white transition-colors hover:bg-cta-hover disabled:opacity-60 md:min-h-0 md:h-8 md:px-3.5 md:text-[12.5px]"
                      >
                        Save sandbox policy
                      </button>
                      <span
                        :if={@sandbox_status_label}
                        role="status"
                        class="border-l-[2px] border-l-pine bg-pine-bg/65 px-2.5 py-1 text-[12px] font-semibold text-pine-fg"
                      >
                        {@sandbox_status_label}
                      </span>
                    </div>
                  </div>
                </div>
              </form>

              <div class="grid gap-4 px-4 py-5 sm:px-6 lg:grid-cols-[260px_minmax(0,1fr)]">
                <div class="min-w-0">
                  <h2 class="font-display text-[15.5px] font-semibold text-ink">
                    Approved custom egress domains
                  </h2>
                  <p class="mt-1 text-[13.5px] leading-[1.55] text-muted">
                    Public hostnames only (e.g.
                    <code class="font-mono text-[12.5px]">builds.example.com</code>
                    or <code class="font-mono text-[12.5px]">*.cdn.example.org</code>). Private IPs, <code class="font-mono text-[12.5px]">localhost</code>, and Tailscale suffixes are blocked at connect time.
                  </p>
                </div>

                <div class="min-w-0 max-w-[680px] space-y-3">
                  <div :if={@sandbox_policy.allowed_domains != []} class="flex flex-wrap gap-2">
                    <span
                      :for={domain <- @sandbox_policy.allowed_domains}
                      class="inline-flex items-center gap-1.5 rounded-pill border border-hairline-med bg-canvas px-3 py-1 font-mono text-[12px] text-ink"
                    >
                      <span class="break-all">{domain}</span>
                      <button
                        type="button"
                        phx-click="remove_workspace_egress_domain"
                        phx-value-domain={domain}
                        aria-label={"Remove #{domain}"}
                        class="inline-flex h-5 w-5 cursor-pointer items-center justify-center rounded-full text-muted hover:bg-surface hover:text-ink"
                      >
                        ×
                      </button>
                    </span>
                  </div>

                  <form
                    id="workspace-egress-domain-form"
                    phx-submit="add_workspace_egress_domain"
                    class="flex flex-col gap-2 sm:flex-row sm:items-center"
                  >
                    <label for="workspace-egress-domain-input" class="sr-only">
                      Add approved egress domain
                    </label>
                    <input
                      id="workspace-egress-domain-input"
                      type="text"
                      name="domain"
                      placeholder="builds.example.com"
                      class="h-10 min-w-0 flex-1 rounded-control border border-hairline-med bg-white px-3 font-mono text-[13px] text-ink placeholder:text-muted focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15 md:h-8 md:text-[12.5px]"
                    />
                    <button
                      type="submit"
                      phx-disable-with="Adding…"
                      class="inline-flex min-h-[40px] shrink-0 cursor-pointer items-center justify-center rounded-control border border-hairline-med bg-white px-3.5 text-[13px] font-semibold text-ink transition-colors hover:border-border-strong hover:bg-surface disabled:opacity-60 md:min-h-0 md:h-8 md:px-3 md:text-[12.5px]"
                    >
                      Add domain
                    </button>
                  </form>
                </div>
              </div>

              <div class="grid gap-4 px-4 py-5 sm:px-6 lg:grid-cols-[260px_minmax(0,1fr)]">
                <div class="min-w-0">
                  <h2 class="font-display text-[15.5px] font-semibold text-ink">
                    Compiled policy preview
                  </h2>
                  <p class="mt-1 text-[13.5px] leading-[1.55] text-muted">
                    Inspect the exact macOS Seatbelt or Linux/Cloud OpenShell contract generated from this policy.
                  </p>
                  <div class="mt-3 inline-flex flex-wrap gap-1.5">
                    <button
                      id="env-preview-seatbelt-btn"
                      type="button"
                      phx-click="switch_env_preview_format"
                      phx-value-format="seatbelt"
                      class={[
                        "min-h-[38px] cursor-pointer rounded-control px-3 text-[12.5px] font-semibold transition-colors md:min-h-0 md:h-7 md:px-2.5 md:text-[12px]",
                        @env_preview_format == "seatbelt" && "bg-pine-bg text-pine-fg",
                        @env_preview_format != "seatbelt" &&
                          "text-muted hover:bg-surface hover:text-ink"
                      ]}
                    >
                      Seatbelt (.sb)
                    </button>
                    <button
                      id="env-preview-openshell-btn"
                      type="button"
                      phx-click="switch_env_preview_format"
                      phx-value-format="openshell"
                      class={[
                        "min-h-[38px] cursor-pointer rounded-control px-3 text-[12.5px] font-semibold transition-colors md:min-h-0 md:h-7 md:px-2.5 md:text-[12px]",
                        @env_preview_format == "openshell" && "bg-pine-bg text-pine-fg",
                        @env_preview_format != "openshell" &&
                          "text-muted hover:bg-surface hover:text-ink"
                      ]}
                    >
                      OpenShell YAML
                    </button>
                  </div>
                </div>

                <div class="min-w-0">
                  <pre
                    id="workspace-policy-preview-code"
                    class="max-h-64 w-full overflow-auto border-l-[3px] border-l-border-strong bg-canvas px-4 py-3 font-mono text-[12px] leading-[1.6] text-ink-2"
                  >{if @env_preview_format == "openshell", do: @openshell_preview, else: @seatbelt_preview}</pre>
                </div>
              </div>
            </div>
          </section>
        <% @env_tab == "secrets" -> %>
          <section
            id="workspace-encrypted-secrets-section"
            aria-label="Encrypted Workspace Secrets"
            class="flex min-h-0 flex-1 flex-col overflow-hidden"
          >
            <div class="flex shrink-0 flex-wrap items-center justify-between gap-2.5 border-b border-hairline bg-canvas/50 px-4 py-3 text-[13px] sm:px-6">
              <div class="min-w-0 space-y-1">
                <p class="leading-[1.5] text-ink-2">
                  Encrypted at rest with <strong class="font-semibold text-ink">AES-256-GCM</strong>
                  (<code class="font-mono text-[12px]">LocalVault</code>) under Tier-2 credentials storage — write-only, never stored in SQLite or repo
                  <code class="font-mono text-[12px]">.env</code> files.
                </p>
                <p class="text-[13px] text-ink-2">
                  Looking for OpenRouter, OpenCode Go, SubQ, or local CLI credentials?
                  <.link
                    id="env-secrets-accounts-link"
                    patch={~p"/accounts?workspace_id=#{@workspace.id}"}
                    class="ml-1 inline-flex min-h-[36px] items-center font-semibold text-pine-fg hover:underline md:min-h-0"
                  >
                    Manage provider keys in Accounts →
                  </.link>
                </p>
              </div>
              <span class="shrink-0 rounded-pill bg-pine-bg px-2.5 py-0.5 font-mono text-[11px] font-semibold text-pine-fg">
                AAD workspace-bound
              </span>
            </div>

            <form
              id="workspace-secret-form"
              phx-submit="save_workspace_secret"
              class="grid shrink-0 grid-cols-1 gap-3 border-b border-hairline bg-white px-4 py-4 sm:grid-cols-[minmax(160px,220px)_1fr_auto_auto] sm:items-end sm:px-6"
            >
              <div>
                <label
                  for="workspace-secret-name-input"
                  class="mb-1 block text-[12px] font-semibold text-ink"
                >
                  Secret name
                </label>
                <input
                  id="workspace-secret-name-input"
                  type="text"
                  name="name"
                  placeholder="NPM_TOKEN"
                  class="h-10 w-full rounded-control border border-hairline-med bg-white px-3 font-mono text-[13px] text-ink placeholder:text-muted focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15 md:h-9 md:text-[12.5px]"
                />
              </div>
              <div class="min-w-0">
                <label
                  for="workspace-secret-value-input"
                  class="mb-1 block text-[12px] font-semibold text-ink"
                >
                  Secret value
                </label>
                <input
                  id="workspace-secret-value-input"
                  type="password"
                  name="secret_value"
                  placeholder="Write-only secret value"
                  autocomplete="off"
                  class="h-10 min-w-0 w-full rounded-control border border-hairline-med bg-white px-3 font-mono text-[13px] text-ink placeholder:text-muted focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15 md:h-9 md:text-[12.5px]"
                />
              </div>
              <div>
                <label
                  for="workspace-secret-scope-select"
                  class="mb-1 block text-[12px] font-semibold text-ink"
                >
                  Scope
                </label>
                <select
                  id="workspace-secret-scope-select"
                  name="scope"
                  class="h-10 w-full rounded-control border border-hairline-med bg-white px-3 text-[13px] text-ink focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15 sm:w-auto md:h-9 md:text-[12.5px]"
                >
                  <option value="host_only">Host only</option>
                  <option value="run_env">Run env (redacted)</option>
                </select>
              </div>
              <button
                type="submit"
                phx-disable-with="Encrypting…"
                class="inline-flex min-h-[40px] w-full cursor-pointer items-center justify-center rounded-control bg-cta px-4 text-[13px] font-semibold text-white transition-colors hover:bg-cta-hover disabled:opacity-60 sm:w-auto md:min-h-0 md:h-9 md:px-3.5 md:text-[12.5px]"
              >
                Save secret
              </button>
            </form>

            <div class="min-h-0 flex-1 overflow-y-auto">
              <div
                :if={@workspace_secrets == []}
                class="px-4 py-8 text-[14px] leading-[1.55] text-muted sm:px-6"
              >
                No workspace secrets stored yet. Add an uppercase environment key above to encrypt it locally.
              </div>

              <ul :if={@workspace_secrets != []} class="divide-y divide-hairline">
                <li
                  :for={sec <- @workspace_secrets}
                  id={"workspace-secret-#{sec.name}"}
                  class={[
                    "flex flex-wrap items-center justify-between gap-3 border-l-[3px] px-4 py-3.5 text-[13.5px] transition-colors hover:bg-canvas/65 sm:px-6",
                    sec.scope == "run_env" && "border-l-waypoint",
                    sec.scope != "run_env" && "border-l-pine"
                  ]}
                >
                  <div class="flex min-w-0 flex-wrap items-center gap-2.5 sm:gap-3">
                    <code class="break-all font-mono text-[13.5px] font-semibold text-ink">
                      {sec.name}
                    </code>
                    <span class="font-mono text-[12px] text-muted">{sec.masked}</span>
                    <span class={[
                      "rounded-pill px-2 py-0.5 font-mono text-[11px] font-semibold",
                      sec.scope == "run_env" && "bg-caution-bg text-caution-fg",
                      sec.scope != "run_env" && "bg-pine-bg text-pine-fg"
                    ]}>
                      {if sec.scope == "run_env", do: "Run env (redacted)", else: "Host only"}
                    </span>
                  </div>
                  <button
                    type="button"
                    phx-click="delete_workspace_secret"
                    phx-value-name={sec.name}
                    phx-disable-with="Deleting…"
                    class="inline-flex min-h-[38px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3 text-[12.5px] font-medium text-ink-2 transition-colors hover:border-error-border hover:bg-error-bg/50 hover:text-error-fg disabled:opacity-60 md:min-h-0 md:h-7 md:px-2.5 md:text-[12px]"
                  >
                    Delete
                  </button>
                </li>
              </ul>
            </div>
          </section>
        <% true -> %>
          <.manifest_strip workspace={@workspace} />

          <section
            :if={@env_refine_open and is_binary(@containerfile_content)}
            id="env-ai-refine-drawer"
            aria-label="AI Containerfile refiner"
            class="shrink-0 border-b border-hairline border-l-[3px] border-l-pine bg-canvas px-4 py-3.5 sm:px-6"
          >
            <div class="flex items-center justify-between gap-2">
              <span class="text-[13px] font-semibold text-ink">AI Containerfile refiner</span>
              <button
                type="button"
                phx-click="toggle_env_refine_drawer"
                class="min-h-[32px] cursor-pointer px-1 text-[12.5px] font-medium text-muted hover:text-ink md:min-h-0"
              >
                Hide
              </button>
            </div>
            <div class="mt-2.5 flex flex-wrap gap-2">
              <button
                type="button"
                phx-click="refine_preset_workspace_containerfile"
                phx-value-preset="postgres"
                phx-disable-with="Drafting…"
                class="min-h-[36px] cursor-pointer rounded-pill border border-hairline-med bg-white px-3 text-[12px] font-medium text-ink-2 transition-colors hover:border-pine-border hover:text-pine-fg disabled:opacity-60 md:min-h-0 md:h-7 md:px-2.5"
              >
                Add Postgres 16 client
              </button>
              <button
                type="button"
                phx-click="refine_preset_workspace_containerfile"
                phx-value-preset="playwright"
                phx-disable-with="Drafting…"
                class="min-h-[36px] cursor-pointer rounded-pill border border-hairline-med bg-white px-3 text-[12px] font-medium text-ink-2 transition-colors hover:border-pine-border hover:text-pine-fg disabled:opacity-60 md:min-h-0 md:h-7 md:px-2.5"
              >
                Add Playwright Chromium libs
              </button>
              <button
                type="button"
                phx-click="refine_preset_workspace_containerfile"
                phx-value-preset="trim"
                phx-disable-with="Drafting…"
                class="min-h-[36px] cursor-pointer rounded-pill border border-hairline-med bg-white px-3 text-[12px] font-medium text-ink-2 transition-colors hover:border-pine-border hover:text-pine-fg disabled:opacity-60 md:min-h-0 md:h-7 md:px-2.5"
              >
                Trim image layers
              </button>
            </div>
            <p
              :if={@env_refine_error}
              role="alert"
              class="mt-2.5 border-l-[3px] border-l-error bg-error-bg/75 px-3 py-1.5 text-[12.5px] font-medium text-error-fg"
            >
              {@env_refine_error}
            </p>
            <form
              id="workspace-container-refine-form"
              phx-submit="refine_workspace_containerfile"
              class="mt-3 flex max-w-[760px] flex-col gap-2 sm:flex-row sm:items-center"
            >
              <label for="container-refine-input" class="sr-only">
                Refine Containerfile with AI
              </label>
              <input
                id="container-refine-input"
                type="text"
                name="instruction"
                value={@container_prompt}
                placeholder="Describe packages, system libraries, or toolchain adjustments…"
                class="h-10 min-w-0 flex-1 rounded-control border border-hairline-med bg-white px-3 text-[13.5px] text-ink placeholder:text-muted focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15 md:h-8 md:text-[13px]"
              />
              <button
                type="submit"
                phx-disable-with="Drafting…"
                class={[
                  "inline-flex min-h-[40px] shrink-0 cursor-pointer items-center justify-center rounded-control px-3.5 text-[13px] font-semibold transition-colors disabled:opacity-60 md:min-h-0 md:h-8 md:px-3 md:text-[12.5px]",
                  is_nil(@container_proposal) && "bg-cta text-white hover:bg-cta-hover",
                  not is_nil(@container_proposal) &&
                    "border border-hairline-med bg-white text-ink hover:border-border-strong hover:bg-surface"
                ]}
              >
                Propose update
              </button>
            </form>
          </section>

          <section
            :if={@container_proposal != nil and is_binary(@containerfile_content)}
            id="container-ai-proposal-card"
            aria-label="AI proposed Containerfile update"
            class="shrink-0 border-b border-hairline border-l-[3px] border-l-pine bg-pine-bg/45 px-4 py-3.5 text-[13px] sm:px-6"
          >
            <div class="flex flex-wrap items-center justify-between gap-2">
              <span class="font-semibold text-pine-fg">AI proposed Containerfile update</span>
              <span class="font-mono text-[11.5px] text-muted">{@container_proposal.model}</span>
            </div>

            <%= if @proposal_diff != [] do %>
              <div class="mt-2 max-h-48 max-w-[920px] space-y-1 overflow-y-auto font-mono text-[12px] leading-[1.45]">
                <div
                  :for={line <- @proposal_diff}
                  class={[
                    "flex items-start gap-1.5 px-1.5 py-0.5",
                    line.kind == :add && "bg-pine-bg/85 text-pine-fg",
                    line.kind == :del && "bg-error-bg/85 text-error-fg line-through"
                  ]}
                >
                  <span class="w-3 shrink-0 select-none font-bold">{line.badge}</span>
                  <span class="min-w-0 flex-1 whitespace-pre-wrap break-words">{line.text}</span>
                </div>
              </div>
            <% end %>
            <details open={@proposal_diff == []} class="mt-2">
              <summary class="cursor-pointer font-medium text-ink-2">
                Full proposed Containerfile
              </summary>
              <pre class="mt-2 max-h-48 overflow-auto font-mono text-[12px] text-ink-2">{@container_proposal.proposed}</pre>
            </details>

            <div class="mt-3 flex flex-wrap items-center gap-2">
              <button
                type="button"
                phx-click="apply_containerfile_proposal"
                phx-disable-with="Applying…"
                class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white transition-colors hover:bg-cta-hover disabled:opacity-60 md:min-h-0 md:h-8 md:px-3"
              >
                Apply Containerfile
              </button>
              <button
                type="button"
                phx-click="discard_containerfile_proposal"
                class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3 text-[12.5px] font-medium text-ink-2 transition-colors hover:border-border-strong hover:bg-surface hover:text-ink md:min-h-0 md:h-8"
              >
                Discard
              </button>
            </div>
          </section>

          <div
            :if={@container_undo_available and is_nil(@container_proposal)}
            id="container-undo-banner"
            role="status"
            class="flex shrink-0 flex-wrap items-center justify-between gap-2 border-b border-hairline border-l-[3px] border-l-border-strong bg-canvas px-4 py-2.5 text-[13px] text-ink-2 sm:px-6"
          >
            <span>Applied AI refinement to <code class="font-mono text-[12px]">Containerfile</code>.</span>
            <button
              type="button"
              phx-click="undo_workspace_containerfile"
              phx-disable-with="Reverting…"
              class="inline-flex min-h-[36px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-2.5 text-[12px] font-semibold text-ink transition-colors hover:border-border-strong hover:bg-surface disabled:opacity-60 md:min-h-0 md:h-7"
            >
              Undo update
            </button>
          </div>

          <%= if is_nil(@containerfile_content) do %>
            <div class="flex min-h-0 flex-1 items-center justify-center overflow-y-auto px-4 py-10 sm:px-6 sm:py-12">
              <section
                id="workspace-container-empty"
                class="max-w-[540px] border-l-[3px] border-l-pine pl-5"
              >
                <h2 class="font-display text-[18px] font-semibold text-ink sm:text-[19px]">
                  No workspace Containerfile yet
                </h2>
                <p class="mt-2 text-[14px] leading-[1.6] text-ink-2">
                  Let AI inspect manifests across all repositories in {@workspace.name} and synthesize a reproducible, toolchain-only Podman
                  <code class="rounded bg-canvas px-1 font-mono text-[12.5px]">Containerfile</code>
                  that you can edit directly or refine via prompts.
                </p>
                <button
                  id="generate-containerfile-btn"
                  type="button"
                  phx-click="generate_workspace_containerfile"
                  phx-disable-with="Generating…"
                  class="mt-4 inline-flex min-h-[40px] cursor-pointer items-center rounded-control bg-cta px-4 text-[13.5px] font-semibold text-white transition-colors hover:bg-cta-hover disabled:opacity-60 md:min-h-0 md:h-9 md:text-[13px]"
                >
                  Generate Containerfile
                </button>
              </section>
            </div>
          <% else %>
            <div class="flex min-h-0 flex-1 flex-col overflow-hidden">
              <form
                id="workspace-containerfile-form"
                phx-change="edit_workspace_containerfile"
                phx-submit="save_workspace_containerfile"
                class="flex min-h-0 flex-1 flex-col"
              >
                <input type="hidden" name="revision" value={@container_revision} />
                <label for="workspace-containerfile-editor" class="sr-only">Containerfile</label>
                <textarea
                  id="workspace-containerfile-editor"
                  name="content"
                  spellcheck="false"
                  wrap="off"
                  class="min-h-0 flex-1 resize-none overflow-x-auto whitespace-pre border-0 bg-white px-4 py-4 font-mono text-[13px] leading-[1.65] text-ink focus:outline-none sm:px-6"
                >{@containerfile_content}</textarea>

                <div class="flex shrink-0 flex-wrap items-center justify-between gap-3 border-t border-hairline bg-canvas/60 px-4 py-2.5 sm:px-6">
                  <span class="font-mono text-[12px] text-ink-2" role="status">
                    {@env_status_label || "Containerfile"}
                  </span>

                  <div class="flex flex-wrap items-center gap-2">
                    <button
                      id="env-refine-toggle"
                      type="button"
                      phx-click="toggle_env_refine_drawer"
                      aria-expanded={to_string(@env_refine_open)}
                      class={[
                        "inline-flex min-h-[40px] cursor-pointer items-center gap-1.5 rounded-control border px-3 text-[12.5px] font-semibold transition-colors md:min-h-0 md:h-8 md:px-2.5 md:text-[12px]",
                        @env_refine_open && "border-pine-border bg-pine-bg text-pine-fg",
                        not @env_refine_open &&
                          "border-hairline-med bg-white text-ink-2 hover:border-border-strong hover:bg-surface hover:text-ink"
                      ]}
                    >
                      <svg
                        class="h-3.5 w-3.5 shrink-0"
                        viewBox="0 0 16 16"
                        fill="none"
                        stroke="currentColor"
                        stroke-width="1.55"
                        stroke-linecap="round"
                        stroke-linejoin="round"
                        aria-hidden="true"
                      >
                        <path d="M8 2.2 9.4 6 13.2 7.4 9.4 8.8 8 12.6 6.6 8.8 2.8 7.4 6.6 6Z" />
                        <path d="M12.5 2.5v2M11.5 3.5h2" />
                      </svg>
                      <span>Refine with AI</span>
                    </button>
                    <button
                      type="button"
                      phx-click="generate_workspace_containerfile"
                      phx-disable-with="Regenerating…"
                      class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3 text-[12.5px] font-medium text-ink-2 transition-colors hover:border-border-strong hover:bg-surface hover:text-ink disabled:opacity-60 md:min-h-0 md:h-8 md:px-2.5 md:text-[12px]"
                    >
                      Regenerate from repos
                    </button>
                    <button
                      type="submit"
                      phx-disable-with="Saving…"
                      class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3.5 text-[12.5px] font-semibold text-ink transition-colors hover:border-border-strong hover:bg-surface disabled:opacity-60 md:min-h-0 md:h-8 md:px-3 md:text-[12px]"
                    >
                      Save Containerfile
                    </button>
                  </div>
                </div>
              </form>

              <form
                :if={@cloud_runner_orgs != []}
                id="workspace-publish-form"
                phx-submit="publish_workspace_containerfile"
                class="flex shrink-0 flex-wrap items-center justify-between gap-2.5 border-t border-hairline bg-canvas/45 px-4 py-2.5 text-[13px] sm:px-6"
              >
                <input type="hidden" name="user_id" value={@cloud_user_id} />
                <div class="flex min-w-0 flex-wrap items-center gap-2">
                  <label for="workspace-publish-org" class="font-medium text-ink-2">
                    Cloud runner organization
                  </label>
                  <select
                    id="workspace-publish-org"
                    name="org_id"
                    required
                    disabled={@container_build_status == :building}
                    class="h-10 max-w-full rounded-control border border-hairline-med bg-white px-2.5 text-[12.5px] text-ink focus:border-pine focus:outline-none md:h-8 md:text-[12px]"
                  >
                    <option :if={length(@cloud_runner_orgs) > 1} value="">
                      Select an organization
                    </option>
                    <option :for={org <- @cloud_runner_orgs} value={org["id"]}>
                      {org["name"] || org["id"]}
                    </option>
                  </select>
                </div>
                <button
                  id="publish-workspace-container-btn"
                  type="submit"
                  disabled={@container_build_status == :building}
                  phx-disable-with="Publishing…"
                  class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-pine-border bg-pine-bg px-3 text-[12.5px] font-semibold text-pine-fg hover:underline disabled:opacity-60 md:min-h-0 md:h-8 md:text-[12px]"
                >
                  Publish to PathGuided
                </button>
              </form>

              <section
                :if={@container_build_log != nil}
                id="workspace-container-build-log"
                aria-label="Podman build output"
                class="shrink-0 border-t border-term-border bg-term-bg text-term-ink"
              >
                <div class="flex min-h-[40px] flex-wrap items-center justify-between gap-2 border-b border-term-border bg-term-bar px-4 py-1.5 font-mono text-[12px] sm:px-5">
                  <div class="flex items-center gap-2">
                    <span class={[
                      "h-2 w-2 rounded-full",
                      @container_build_status == :error && "bg-term-coral",
                      @container_build_status != :error && "bg-term-green"
                    ]} />
                    <span class="font-medium text-term-ink">
                      Podman build · {Atom.to_string(@container_build_status)}
                    </span>
                  </div>
                  <div class="flex items-center gap-2.5">
                    <button
                      :if={@container_build_status == :error}
                      type="button"
                      phx-click="repair_workspace_containerfile"
                      phx-disable-with="Diagnosing…"
                      class="inline-flex min-h-[34px] cursor-pointer items-center rounded-[6px] bg-pine px-2.5 font-sans text-[12px] font-semibold text-white hover:bg-pine-hover disabled:opacity-60 md:min-h-0 md:h-6 md:text-[11.5px]"
                    >
                      Ask AI to fix error
                    </button>
                    <button
                      :if={@container_build_status != :building}
                      type="button"
                      phx-click="dismiss_container_build_log"
                      class="cursor-pointer font-sans text-[12px] text-term-muted hover:text-term-ink md:text-[11.5px]"
                    >
                      Hide log
                    </button>
                  </div>
                </div>
                <pre class="max-h-48 max-w-full overflow-auto px-4 py-3 font-mono text-[12px] leading-[1.55] text-term-ink sm:px-5">{@container_build_log}</pre>
              </section>
            </div>
          <% end %>
      <% end %>
    </div>
    """
  end

  defp manifest_strip(assigns) do
    scan = ContainerGenerator.scan_workspace_manifests(assigns.workspace)
    detected_stacks = scan |> Enum.flat_map(& &1.stacks) |> Enum.uniq()
    meta = assigns.workspace.container_meta || %{}

    assigns =
      assigns
      |> assign(:scan, scan)
      |> assign(:detected_stacks, detected_stacks)
      |> assign(:meta, meta)

    ~H"""
    <div class="shrink-0 border-b border-hairline bg-canvas/50 px-4 py-2.5 text-[12.5px] sm:px-6">
      <div class="flex flex-wrap items-center justify-between gap-2">
        <div class="flex min-w-0 flex-wrap items-center gap-1.5">
          <span class="font-semibold text-ink">Detected stacks</span>
          <span :if={@detected_stacks == []} class="text-muted">Standard Linux toolchain</span>
          <span
            :for={stack <- @detected_stacks}
            class="rounded-pill bg-pine-bg px-2 py-0.5 font-mono text-[11px] font-medium text-pine-fg"
          >
            {stack}
          </span>
          <span :if={@scan != []} class="mx-1 text-border">·</span>
          <span
            :for={entry <- @scan}
            class="break-words font-mono text-[11.5px] text-muted"
          >
            <strong class="font-medium text-ink-2">{entry.repo}</strong>: {if entry.manifests == [],
              do: "no manifests",
              else: Enum.map_join(entry.manifests, ", ", & &1.file)}
          </span>
        </div>
        <span class="font-mono text-[11.5px] text-muted">
          {length(@workspace.repo_paths)} {if length(@workspace.repo_paths) == 1,
            do: "repo",
            else: "repos"} · toolchain-only{if @meta["last_generated_at"],
            do: " · Generated #{@meta["last_generated_at"]}",
            else: ""}
        </span>
      </div>
    </div>
    """
  end

  defp todo_display_text(text, slug, true) when is_binary(text) and is_binary(slug) do
    cleaned =
      text
      |> String.replace(~r/\s*\(##{Regex.escape(slug)}\)\s*$/, "")
      |> String.trim()

    if cleaned == "", do: text, else: cleaned
  end

  defp todo_display_text(text, _slug, _linked?), do: text
end
