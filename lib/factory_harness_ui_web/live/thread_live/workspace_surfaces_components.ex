defmodule FactoryHarnessUiWeb.ThreadLive.WorkspaceSurfacesComponents do
  @moduledoc """
  Workspace-level living document surfaces:
  - `#general` planning channel's collaborative `todo.md` side panel (direct edit + AI prompt + promote to Spec)
  - Workspace **Environment (`Containerfile`)** view (AI scan/generate, direct edit, AI refine, Podman build & error repair)
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUi.{ContainerGenerator, WorkspaceDocs}

  attr :workspace, :map, required: true
  attr :todo_content, :string, required: true
  attr :todo_tab, :string, default: "checklist"
  attr :todo_ai_prompt, :string, default: ""
  attr :todo_ai_proposal, :map, default: nil
  attr :threads_by_slug, :map, default: %{}

  def general_todo_panel(assigns) do
    items = WorkspaceDocs.parse_todo_items(assigns.todo_content || "")
    assigns = assign(assigns, :items, items)

    ~H"""
    <aside
      id="workspace-todo-panel"
      aria-label="Workspace todo list"
      class="right-sidebar flex shrink-0 flex-col border-l border-border bg-canvas"
    >
      <div class="flex h-14 shrink-0 items-center justify-between border-b border-border bg-white px-4">
        <div class="min-w-0">
          <h2 class="text-[15px] font-semibold text-ink">Workspace Todo</h2>
          <p class="font-mono text-[11.5px] text-muted">todo.md · {@workspace.name}</p>
        </div>
        <div class="flex items-center gap-1 rounded-control border border-border bg-surface p-0.5 text-[12px]">
          <button
            type="button"
            phx-click="switch_todo_tab"
            phx-value-tab="checklist"
            class={[
              "rounded px-2 py-1 font-medium",
              @todo_tab == "checklist" && "bg-white text-ink shadow-xs",
              @todo_tab != "checklist" && "text-muted hover:text-ink"
            ]}
          >
            Checklist
          </button>
          <button
            type="button"
            phx-click="switch_todo_tab"
            phx-value-tab="markdown"
            class={[
              "rounded px-2 py-1 font-medium",
              @todo_tab == "markdown" && "bg-white text-ink shadow-xs",
              @todo_tab != "markdown" && "text-muted hover:text-ink"
            ]}
          >
            Edit Markdown
          </button>
        </div>
      </div>

      <div class="min-h-0 flex-1 overflow-y-auto p-4 space-y-4">
        <div
          :if={@todo_ai_proposal != nil}
          id="todo-ai-proposal-card"
          class="rounded-panel border border-pine-border bg-pine-bg/60 p-3 text-[13px]"
        >
          <div class="flex items-center justify-between gap-2">
            <span class="font-semibold text-pine-fg">AI proposed update to todo.md</span>
            <span class="font-mono text-[11px] text-muted">{@todo_ai_proposal.model}</span>
          </div>
          <pre class="mt-2 max-h-48 overflow-auto rounded-control border border-pine-border bg-white p-2.5 font-mono text-[12px] text-ink-2">{@todo_ai_proposal.proposed}</pre>
          <div class="mt-2.5 flex items-center gap-2">
            <button
              type="button"
              phx-click="apply_todo_ai_proposal"
              class="inline-flex h-8 items-center rounded-control bg-cta px-3 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
            >
              Apply update
            </button>
            <button
              type="button"
              phx-click="discard_todo_ai_proposal"
              class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12.5px] font-medium text-ink hover:bg-surface"
            >
              Discard
            </button>
          </div>
        </div>

        <%= if @todo_tab == "markdown" do %>
          <form id="workspace-todo-form" phx-submit="save_workspace_todo" class="space-y-2.5">
            <label for="workspace-todo-editor" class="block text-[12.5px] font-medium text-muted">
              Edit <code class="font-mono">todo.md</code> directly
            </label>
            <textarea
              id="workspace-todo-editor"
              name="content"
              rows="14"
              class="w-full rounded-control border border-input-border bg-white p-3 font-mono text-[13px] leading-relaxed text-ink focus:border-pine focus:outline-none"
            >{@todo_content}</textarea>
            <button
              type="submit"
              class="inline-flex h-8 items-center rounded-control bg-cta px-3 text-[13px] font-semibold text-white hover:bg-cta-hover"
            >
              Save todo.md
            </button>
          </form>
        <% else %>
          <ul id="workspace-todo-checklist" class="divide-y divide-border rounded-panel border border-border bg-white">
            <li :if={@items == []} class="px-3.5 py-4 text-[13px] text-muted">
              No checklist items yet. Switch to Edit Markdown or ask the AI below to add tasks.
            </li>
            <li
              :for={item <- @items}
              id={"todo-item-#{item.line_index}"}
              class="flex items-start justify-between gap-2 px-3 py-2.5 text-[13.5px]"
            >
              <div class="flex min-w-0 flex-1 items-start gap-2.5">
                <button
                  type="button"
                  phx-click="toggle_workspace_todo_item"
                  phx-value-line={item.line_index}
                  aria-pressed={to_string(item.checked?)}
                  class={[
                    "mt-0.5 flex h-4 w-4 shrink-0 items-center justify-center rounded border text-[11px]",
                    item.checked? && "border-pine bg-pine text-white",
                    not item.checked? && "border-input-border bg-white text-transparent hover:border-pine"
                  ]}
                >
                  ✓
                </button>
                <span class={["min-w-0 break-words", item.checked? && "text-muted line-through", not item.checked? && "text-ink"]}>
                  {item.text}
                </span>
              </div>
              <div class="flex shrink-0 items-center gap-1.5">
                <%= if item.linked_slug && Map.has_key?(@threads_by_slug, item.linked_slug) do %>
                  <.link
                    patch={~p"/workspaces/#{@workspace.id}/threads/#{@threads_by_slug[item.linked_slug].id}"}
                    class="rounded-badge bg-pine-bg px-1.5 py-0.5 font-mono text-[11px] font-medium text-pine-fg hover:underline"
                  >
                    #{item.linked_slug}
                  </.link>
                <% else %>
                  <button
                    :if={not item.checked?}
                    type="button"
                    phx-click="promote_todo_to_spec"
                    phx-value-line={item.line_index}
                    class="rounded-control border border-border-strong bg-white px-2 py-0.5 text-[11.5px] font-medium text-ink-2 hover:bg-surface"
                  >
                    Create spec
                  </button>
                <% end %>
              </div>
            </li>
          </ul>
        <% end %>
      </div>

      <form
        id="workspace-todo-ai-form"
        phx-submit="ai_edit_workspace_todo"
        class="shrink-0 border-t border-border bg-white p-3"
      >
        <label for="todo-ai-prompt" class="block text-[12px] font-medium text-muted">
          Ask AI to organize, add, or update todo.md
        </label>
        <div class="mt-1.5 flex items-center gap-2">
          <input
            id="todo-ai-prompt"
            type="text"
            name="instruction"
            value={@todo_ai_prompt}
            placeholder="e.g. Add OAuth PKCE to Next up and reprioritize…"
            class="h-8 min-w-0 flex-1 rounded-control border border-input-border bg-white px-2.5 text-[13px] text-ink focus:border-pine focus:outline-none"
          />
          <button
            type="submit"
            class="inline-flex h-8 shrink-0 items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface"
          >
            Update with AI
          </button>
        </div>
      </form>
    </aside>
    """
  end

  attr :workspace, :map, required: true
  attr :containerfile_content, :string, default: nil
  attr :container_prompt, :string, default: ""
  attr :container_proposal, :map, default: nil
  attr :container_build_status, :atom, default: :idle
  attr :container_build_log, :string, default: nil

  def workspace_environment_view(assigns) do
    scan = ContainerGenerator.scan_workspace_manifests(assigns.workspace)
    detected_stacks = scan |> Enum.flat_map(& &1.stacks) |> Enum.uniq()
    meta = assigns.workspace.container_meta || %{}

    assigns =
      assigns
      |> assign(:scan, scan)
      |> assign(:detected_stacks, detected_stacks)
      |> assign(:meta, meta)

    ~H"""
    <div class="flex min-w-0 flex-1 flex-col bg-white">
      <header class="shrink-0 border-b border-border">
        <div class="flex h-14 items-center justify-between gap-4 px-6">
          <div class="flex min-w-0 items-baseline gap-2.5">
            <h1 class="text-[17.5px] font-semibold text-ink">Environment</h1>
            <span class="rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[12px] text-ink-2">
              Containerfile
            </span>
            <span class="truncate text-[13px] text-muted">
              Workspace-scoped Podman base image for {@workspace.name}
            </span>
          </div>
          <div class="flex shrink-0 items-center gap-2">
            <button
              :if={is_binary(@containerfile_content)}
              type="button"
              phx-click="generate_workspace_containerfile"
              class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-medium text-ink hover:bg-surface"
            >
              Regenerate from repos
            </button>
            <button
              :if={is_binary(@containerfile_content)}
              id="build-workspace-container-btn"
              type="button"
              phx-click="build_workspace_containerfile"
              disabled={@container_build_status == :building}
              class="inline-flex h-8 items-center rounded-control bg-cta px-3.5 text-[13px] font-semibold text-white hover:bg-cta-hover disabled:opacity-60"
            >
              {if @container_build_status == :building, do: "Building…", else: "Build local image"}
            </button>
          </div>
        </div>
      </header>

      <div class="min-h-0 flex-1 overflow-y-auto px-6 py-6">
        <div class="max-w-[920px] space-y-5">
          <section class="rounded-panel border border-border bg-canvas px-4 py-3 text-[13px]">
            <div class="flex flex-wrap items-center justify-between gap-2">
              <div>
                <span class="font-semibold text-ink">Detected workspace stacks:</span>
                <span :if={@detected_stacks == []} class="ml-1 text-muted">Standard Linux toolchain</span>
                <span
                  :for={stack <- @detected_stacks}
                  class="ml-1.5 inline-flex rounded-badge bg-pine-bg px-2 py-0.5 font-mono text-[11.5px] font-medium text-pine-fg"
                >
                  {stack}
                </span>
              </div>
              <span class="font-mono text-[11.5px] text-muted">
                {length(@workspace.repo_paths)} {if length(@workspace.repo_paths) == 1, do: "repo", else: "repos"} · toolchain-only (repos mounted at run time)
              </span>
            </div>
          </section>

          <%= if is_nil(@containerfile_content) do %>
            <section
              id="workspace-container-empty"
              class="rounded-panel border border-border-strong bg-white px-6 py-8 text-center"
            >
              <h2 class="text-[16px] font-semibold text-ink">No workspace Containerfile yet</h2>
              <p class="mx-auto mt-1.5 max-w-[520px] text-[13.5px] text-muted">
                Let AI inspect manifests across all repositories in {@workspace.name} and synthesize a reproducible, toolchain-only Podman <code class="font-mono">Containerfile</code> that you can edit directly or refine via prompts.
              </p>
              <button
                id="generate-containerfile-btn"
                type="button"
                phx-click="generate_workspace_containerfile"
                class="mt-4 inline-flex h-9 items-center rounded-control bg-cta px-4 text-[13.5px] font-semibold text-white hover:bg-cta-hover"
              >
                Generate Containerfile
              </button>
            </section>
          <% else %>
            <div
              :if={@container_proposal != nil}
              id="container-ai-proposal-card"
              class="rounded-panel border border-pine-border bg-pine-bg/60 p-4 text-[13px]"
            >
              <div class="flex items-center justify-between gap-2">
                <span class="font-semibold text-pine-fg">AI proposed Containerfile update</span>
                <span class="font-mono text-[11px] text-muted">{@container_proposal.model}</span>
              </div>
              <pre class="mt-2 max-h-60 overflow-auto rounded-control border border-pine-border bg-white p-3 font-mono text-[12px] text-ink-2">{@container_proposal.proposed}</pre>
              <div class="mt-3 flex items-center gap-2">
                <button
                  type="button"
                  phx-click="apply_containerfile_proposal"
                  class="inline-flex h-8 items-center rounded-control bg-cta px-3 text-[13px] font-semibold text-white hover:bg-cta-hover"
                >
                  Apply Containerfile
                </button>
                <button
                  type="button"
                  phx-click="discard_containerfile_proposal"
                  class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-medium text-ink hover:bg-surface"
                >
                  Discard
                </button>
              </div>
            </div>

            <form
              id="workspace-containerfile-form"
              phx-submit="save_workspace_containerfile"
              class="space-y-2.5"
            >
              <div class="flex items-center justify-between">
                <label for="workspace-containerfile-editor" class="text-[13.5px] font-semibold text-ink">
                  Containerfile
                </label>
                <button
                  type="submit"
                  class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface"
                >
                  Save Containerfile
                </button>
              </div>
              <textarea
                id="workspace-containerfile-editor"
                name="content"
                rows="16"
                class="w-full rounded-panel border border-input-border bg-canvas p-3.5 font-mono text-[13px] leading-relaxed text-ink focus:border-pine focus:bg-white focus:outline-none"
              >{@containerfile_content}</textarea>
            </form>

            <form
              id="workspace-container-refine-form"
              phx-submit="refine_workspace_containerfile"
              class="rounded-panel border border-border bg-canvas p-3.5"
            >
              <label for="container-refine-input" class="block text-[13px] font-semibold text-ink">
                Refine Containerfile with AI
              </label>
              <div class="mt-2 flex items-center gap-2">
                <input
                  id="container-refine-input"
                  type="text"
                  name="instruction"
                  value={@container_prompt}
                  placeholder="e.g. Add Playwright Chromium system libraries and Postgres 16 client…"
                  class="h-9 min-w-0 flex-1 rounded-control border border-input-border bg-white px-3 text-[13.5px] text-ink focus:border-pine focus:outline-none"
                />
                <button
                  type="submit"
                  class="inline-flex h-9 shrink-0 items-center rounded-control border border-border-strong bg-white px-3.5 text-[13px] font-semibold text-ink hover:bg-surface"
                >
                  Refine with AI
                </button>
              </div>
            </form>

            <section
              :if={@container_build_log != nil}
              id="workspace-container-build-log"
              class="overflow-hidden rounded-panel border border-term-border bg-term-bg text-term-ink"
            >
              <div class="flex items-center justify-between border-b border-term-border bg-term-bar px-4 py-2 text-[12.5px]">
                <span class="font-mono font-medium">
                  Podman build · {Atom.to_string(@container_build_status)}
                </span>
                <button
                  :if={@container_build_status == :error}
                  type="button"
                  phx-click="repair_workspace_containerfile"
                  class="inline-flex h-7 items-center rounded-control bg-pine px-2.5 text-[12px] font-semibold text-white hover:bg-pine-hover"
                >
                  Ask AI to fix error
                </button>
              </div>
              <pre class="max-h-64 overflow-auto p-3.5 font-mono text-[12px] leading-relaxed text-term-ink">{@container_build_log}</pre>
            </section>
          <% end %>
        </div>
      </div>
    </div>
    """
  end
end
