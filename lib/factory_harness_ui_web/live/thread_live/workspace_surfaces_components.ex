defmodule FactoryHarnessUiWeb.ThreadLive.WorkspaceSurfacesComponents do
  @moduledoc """
  Workspace-level living document surfaces:
  - `#general` planning channel's collaborative `todo.md` side panel (direct edit + AI prompt + promote to Spec)
  - Workspace **Environment (`Containerfile`)** view (AI scan/generate, direct edit, AI refine, Podman build & error repair)
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUi.{ContainerGenerator, RuntimeConfig, SpecFiles, WorkspaceDocs, WorkspaceSecrets}
  alias FactoryHarnessUi.Runtime.SandboxPolicy

  attr :workspace, :map, required: true
  attr :todo_content, :string, required: true
  attr :todo_tab, :string, default: "checklist"
  attr :todo_ai_prompt, :string, default: ""
  attr :todo_ai_proposal, :map, default: nil
  attr :todo_undo_available, :boolean, default: false
  attr :threads_by_slug, :map, default: %{}

  def general_todo_panel(assigns) do
    items = WorkspaceDocs.parse_todo_items(assigns.todo_content || "")
    open_count = Enum.count(items, &(not &1.checked?))
    done_count = Enum.count(items, & &1.checked?)

    assigns =
      assigns
      |> assign(:items, items)
      |> assign(:open_count, open_count)
      |> assign(:done_count, done_count)

    ~H"""
    <aside
      id="workspace-todo-panel"
      aria-label="Workspace todo list"
      class="right-sidebar flex shrink-0 flex-col border-l border-border bg-canvas"
    >
      <div class="flex h-14 shrink-0 items-center justify-between border-b border-border bg-white px-4">
        <div class="min-w-0">
          <div class="flex items-center gap-2">
            <h2 class="text-[15px] font-semibold text-ink">Workspace Todo</h2>
            <span class="rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[11px] text-muted tabular-nums">
              {@open_count} open · {@done_count} done
            </span>
          </div>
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
          :if={@todo_undo_available}
          id="todo-undo-banner"
          class="flex items-center justify-between gap-2 rounded-control border border-border-strong bg-white px-3 py-2 text-[12.5px] text-ink-2"
        >
          <span>Applied AI update to <code class="font-mono">todo.md</code>.</span>
          <button
            type="button"
            phx-click="undo_workspace_todo"
            class="font-semibold text-pine hover:underline"
          >
            Undo update
          </button>
        </div>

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
          <form
            id="workspace-todo-quick-add-form"
            phx-submit="quick_add_workspace_todo"
            class="flex items-center gap-2"
          >
            <label for="todo-quick-add" class="sr-only">Add todo item</label>
            <input
              id="todo-quick-add"
              type="text"
              name="text"
              placeholder="Add a checklist item…"
              class="h-8 min-w-0 flex-1 rounded-control border border-input-border bg-white px-2.5 text-[13px] text-ink focus:border-pine focus:outline-none"
            />
            <button
              type="submit"
              class="inline-flex h-8 shrink-0 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12.5px] font-semibold text-ink hover:bg-surface"
            >
              Add item
            </button>
          </form>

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
                  {todo_display_text(item.text, item.linked_slug, Map.has_key?(@threads_by_slug, item.linked_slug))}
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
  attr :container_undo_available, :boolean, default: false
  attr :container_build_status, :atom, default: :idle
  attr :container_build_log, :string, default: nil
  attr :cloud_runner_orgs, :list, default: []
  attr :cloud_user_id, :string, default: nil
  attr :workspace_secrets, :list, default: nil

  def workspace_environment_view(assigns) do
    scan = ContainerGenerator.scan_workspace_manifests(assigns.workspace)
    detected_stacks = scan |> Enum.flat_map(& &1.stacks) |> Enum.uniq()
    meta = assigns.workspace.container_meta || %{}
    sandbox_policy = SandboxPolicy.from_map(assigns.workspace.sandbox_policy)
    seatbelt_available? = SandboxPolicy.seatbelt_available?()
    bwrap_available? = SandboxPolicy.bwrap_available?()
    workspace_secrets = assigns.workspace_secrets || WorkspaceSecrets.list(assigns.workspace)
    home = System.user_home() || "/Users/developer"

    seatbelt_preview =
      SandboxPolicy.compile_seatbelt(sandbox_policy, %{
        home: home,
        checkout_dir: Path.join([SpecFiles.state_dir(), "checkouts", "<run>"]),
        run_dir: Path.join([SpecFiles.state_dir(), "runs", "<run>"]),
        cache_dir: Path.join([SpecFiles.state_dir(), "caches", "workspace-#{assigns.workspace.id}"]),
        state_dir: SpecFiles.state_dir(),
        credentials_dir: RuntimeConfig.default_credentials_dir(),
        egress_port: 49_000
      })

    openshell_preview = SandboxPolicy.compile_openshell(sandbox_policy, checkout_dir: "/workspace")

    assigns =
      assigns
      |> assign(:scan, scan)
      |> assign(:detected_stacks, detected_stacks)
      |> assign(:meta, meta)
      |> assign(:sandbox_policy, sandbox_policy)
      |> assign(:seatbelt_available?, seatbelt_available?)
      |> assign(:bwrap_available?, bwrap_available?)
      |> assign(:workspace_secrets, workspace_secrets)
      |> assign(:seatbelt_preview, seatbelt_preview)
      |> assign(:openshell_preview, openshell_preview)

    ~H"""
    <div class="flex min-h-0 min-w-0 flex-1 flex-col overflow-hidden bg-white">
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
            <div
              :if={@scan != []}
              class="mt-2 flex flex-wrap items-center gap-x-4 gap-y-1 border-t border-border pt-2 font-mono text-[11.5px] text-muted"
            >
              <span :for={entry <- @scan}>
                <strong class="text-ink-2">{entry.repo}</strong>: {if entry.manifests == [], do: "no manifests", else: Enum.map_join(entry.manifests, ", ", & &1.file)}
              </span>
              <span :if={@meta["last_generated_at"]} class="ml-auto">
                Generated {@meta["last_generated_at"]}
              </span>
            </div>
          </section>

          <form
            :if={is_binary(@containerfile_content) and @cloud_runner_orgs != []}
            id="workspace-publish-form"
            phx-submit="publish_workspace_containerfile"
            class="flex flex-wrap items-center gap-2"
          >
            <input type="hidden" name="user_id" value={@cloud_user_id} />
            <label for="workspace-publish-org" class="text-[13px] font-medium text-ink">
              Organization
            </label>
            <select
              id="workspace-publish-org"
              name="org_id"
              required
              disabled={@container_build_status == :building}
              class="h-9 max-w-full rounded-control border border-input-border px-2 text-[13px]"
            >
              <option :if={length(@cloud_runner_orgs) > 1} value="">Select an organization</option>
              <option :for={org <- @cloud_runner_orgs} value={org["id"]}>
                {org["name"] || org["id"]}
              </option>
            </select>
            <button
              id="publish-workspace-container-btn"
              type="submit"
              disabled={@container_build_status == :building}
              class="inline-flex h-9 items-center rounded-control border border-pine-border bg-pine-bg px-3 text-[13px] font-semibold text-pine-fg hover:underline disabled:opacity-60"
            >
              Publish to PathGuided
            </button>
          </form>

          <div
            :if={@container_undo_available}
            id="container-undo-banner"
            class="flex items-center justify-between gap-2 rounded-control border border-border-strong bg-white px-3.5 py-2 text-[13px] text-ink-2"
          >
            <span>Applied AI refinement to <code class="font-mono">Containerfile</code>.</span>
            <button
              type="button"
              phx-click="undo_workspace_containerfile"
              class="font-semibold text-pine hover:underline"
            >
              Undo update
            </button>
          </div>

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

          <section
            id="workspace-sandbox-policy-section"
            class="rounded-panel border border-border bg-white p-5 space-y-4"
          >
            <div class="flex flex-wrap items-start justify-between gap-3">
              <div>
                <h2 class="text-[15.5px] font-semibold text-ink">Local Sandbox &amp; Egress Policy</h2>
                <p class="mt-0.5 text-[13px] text-muted">
                  Isolates local <code class="font-mono">factory-harness</code> tool execution without Docker Desktop or a background VM, and compiles to the same egress contract for Linux OpenShell and cloud runs.
                </p>
              </div>
              <div class="flex flex-wrap items-center gap-1.5 text-[11.5px] font-mono">
                <span class="inline-flex rounded-badge bg-pine-bg px-2 py-0.5 font-medium text-pine-fg">
                  Inference Proxy · Zero raw keys in harness
                </span>
                <span class={[
                  "inline-flex rounded-badge px-2 py-0.5 font-medium",
                  (@seatbelt_available? or @bwrap_available?) && "bg-surface text-ink-2",
                  not (@seatbelt_available? or @bwrap_available?) && "bg-amber-bg text-amber-fg"
                ]}>
                  {cond do
                    @seatbelt_available? -> "macOS Seatbelt ready"
                    @bwrap_available? -> "Linux bubblewrap ready"
                    true -> "OS sandbox unavailable on host"
                  end}
                </span>
              </div>
            </div>

            <form
              id="workspace-sandbox-policy-form"
              phx-submit="save_workspace_sandbox_policy"
              class="space-y-4"
            >
              <div class="grid gap-4 sm:grid-cols-2">
                <div>
                  <label for="sandbox-mode-select" class="block text-[12.5px] font-semibold text-ink">
                    Local isolation mode
                  </label>
                  <select
                    id="sandbox-mode-select"
                    name="mode"
                    class="mt-1 h-9 w-full rounded-control border border-input-border bg-white px-2.5 text-[13px] text-ink focus:border-pine focus:outline-none"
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

                <div>
                  <label for="sandbox-egress-select" class="block text-[12.5px] font-semibold text-ink">
                    Outbound network policy
                  </label>
                  <select
                    id="sandbox-egress-select"
                    name="egress_mode"
                    class="mt-1 h-9 w-full rounded-control border border-input-border bg-white px-2.5 text-[13px] text-ink focus:border-pine focus:outline-none"
                  >
                    <option value="proxy_allowlist" selected={@sandbox_policy.egress_mode == "proxy_allowlist"}>
                      Loopback allowlist proxy (recommended)
                    </option>
                    <option value="offline" selected={@sandbox_policy.egress_mode == "offline"}>
                      Offline (deny all outbound internet)
                    </option>
                    <option value="unrestricted" selected={@sandbox_policy.egress_mode == "unrestricted"}>
                      Unrestricted network
                    </option>
                  </select>
                </div>
              </div>

              <div class="flex flex-wrap items-center gap-5 text-[13px] text-ink">
                <label class="inline-flex items-center gap-2">
                  <input type="hidden" name="preset_package_registries" value="false" />
                  <input
                    type="checkbox"
                    name="preset_package_registries"
                    value="true"
                    checked={"package_registries" in @sandbox_policy.egress_presets}
                    class="h-4 w-4 rounded border-input-border"
                  />
                  <span>Package registries preset (npm, Hex, Crates, PyPI, Go)</span>
                </label>
                <label class="inline-flex items-center gap-2">
                  <input type="hidden" name="preset_github_readonly" value="false" />
                  <input
                    type="checkbox"
                    name="preset_github_readonly"
                    value="true"
                    checked={"github_readonly" in @sandbox_policy.egress_presets}
                    class="h-4 w-4 rounded border-input-border"
                  />
                  <span>GitHub tarballs preset (read-only; no GitHub API)</span>
                </label>
                <label class="inline-flex items-center gap-2">
                  <input type="hidden" name="allow_loopback_tests" value="false" />
                  <input
                    type="checkbox"
                    name="allow_loopback_tests"
                    value="true"
                    checked={@sandbox_policy.allow_loopback_tests}
                    class="h-4 w-4 rounded border-input-border"
                  />
                  <span>Allow loopback test servers (off by default: pins Seatbelt TCP strictly to egress proxy port)</span>
                </label>
              </div>

              <div>
                <button
                  type="submit"
                  class="inline-flex h-8 items-center rounded-control bg-cta px-3.5 text-[13px] font-semibold text-white hover:bg-cta-hover"
                >
                  Save sandbox policy
                </button>
              </div>
            </form>

            <div class="border-t border-border pt-4 space-y-2.5">
              <h3 class="text-[13px] font-semibold text-ink">Approved custom egress domains</h3>
              <p class="text-[12.5px] text-muted">
                Public hostnames only (e.g. <code class="font-mono">builds.example.com</code> or <code class="font-mono">*.cdn.example.org</code>). IP literals, <code class="font-mono">localhost</code>, and private/Tailscale suffixes are rejected, and DNS answers resolving to private IPs are blocked at connect time.
              </p>

              <div :if={@sandbox_policy.allowed_domains != []} class="flex flex-wrap gap-1.5">
                <span
                  :for={domain <- @sandbox_policy.allowed_domains}
                  class="inline-flex items-center gap-1.5 rounded-badge border border-border bg-canvas px-2.5 py-1 font-mono text-[12px] text-ink"
                >
                  {domain}
                  <button
                    type="button"
                    phx-click="remove_workspace_egress_domain"
                    phx-value-domain={domain}
                    aria-label={"Remove #{domain}"}
                    class="text-muted hover:text-ink"
                  >
                    ×
                  </button>
                </span>
              </div>

              <form
                id="workspace-egress-domain-form"
                phx-submit="add_workspace_egress_domain"
                class="flex items-center gap-2"
              >
                <input
                  id="workspace-egress-domain-input"
                  type="text"
                  name="domain"
                  placeholder="builds.example.com"
                  class="h-8 min-w-0 flex-1 rounded-control border border-input-border bg-white px-2.5 font-mono text-[12.5px] text-ink focus:border-pine focus:outline-none"
                />
                <button
                  type="submit"
                  class="inline-flex h-8 shrink-0 items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface"
                >
                  Add domain
                </button>
              </form>
            </div>

            <div class="grid gap-3 border-t border-border pt-4 sm:grid-cols-2">
              <details class="rounded-control border border-border bg-canvas p-3">
                <summary class="cursor-pointer text-[12.5px] font-semibold text-ink">
                  Preview compiled macOS Seatbelt (.sb)
                </summary>
                <pre class="mt-2 max-h-56 overflow-auto rounded border border-border bg-white p-2.5 font-mono text-[11px] leading-relaxed text-ink-2">{@seatbelt_preview}</pre>
              </details>
              <details class="rounded-control border border-border bg-canvas p-3">
                <summary class="cursor-pointer text-[12.5px] font-semibold text-ink">
                  Preview equivalent OpenShell YAML (Linux / Cloud)
                </summary>
                <pre class="mt-2 max-h-56 overflow-auto rounded border border-border bg-white p-2.5 font-mono text-[11px] leading-relaxed text-ink-2">{@openshell_preview}</pre>
              </details>
            </div>
          </section>

          <section
            id="workspace-encrypted-secrets-section"
            class="rounded-panel border border-border bg-white p-5 space-y-4"
          >
            <div class="flex flex-wrap items-start justify-between gap-3">
              <div>
                <h2 class="text-[15.5px] font-semibold text-ink">Encrypted Workspace Secrets</h2>
                <p class="mt-0.5 text-[13px] text-muted">
                  Encrypted at rest with AES-256-GCM (<code class="font-mono">LocalVault</code>) under Tier-2 credentials storage — never saved in SQLite or repository <code class="font-mono">.env</code> files. Write-only: values are never displayed again after saving.
                </p>
              </div>
              <span class="inline-flex rounded-badge bg-surface px-2 py-0.5 font-mono text-[11.5px] text-ink-2">
                AES-256-GCM · AAD workspace-bound
              </span>
            </div>

            <div :if={@workspace_secrets == []} class="rounded-control border border-border bg-canvas px-3.5 py-3 text-[13px] text-muted">
              No workspace secrets stored yet.
            </div>

            <ul :if={@workspace_secrets != []} class="divide-y divide-border rounded-control border border-border bg-canvas">
              <li
                :for={sec <- @workspace_secrets}
                id={"workspace-secret-#{sec.name}"}
                class="flex flex-wrap items-center justify-between gap-2 px-3.5 py-2.5 text-[13px]"
              >
                <div class="flex items-center gap-2.5">
                  <code class="font-mono font-semibold text-ink">{sec.name}</code>
                  <span class="font-mono text-[12px] text-muted">{sec.masked}</span>
                  <span class={[
                    "rounded-badge px-1.5 py-0.5 font-mono text-[11px] font-medium",
                    sec.scope == "run_env" && "bg-amber-bg text-amber-fg",
                    sec.scope != "run_env" && "bg-pine-bg text-pine-fg"
                  ]}>
                    {if sec.scope == "run_env", do: "Run env (redacted)", else: "Host only"}
                  </span>
                </div>
                <button
                  type="button"
                  phx-click="delete_workspace_secret"
                  phx-value-name={sec.name}
                  class="rounded-control border border-border-strong bg-white px-2.5 py-1 text-[12px] font-medium text-ink hover:bg-surface"
                >
                  Delete
                </button>
              </li>
            </ul>

            <form
              id="workspace-secret-form"
              phx-submit="save_workspace_secret"
              class="grid gap-2.5 sm:grid-cols-[1fr_1fr_auto_auto]"
            >
              <input
                id="workspace-secret-name-input"
                type="text"
                name="name"
                placeholder="NPM_TOKEN"
                class="h-8 rounded-control border border-input-border bg-white px-2.5 font-mono text-[12.5px] text-ink focus:border-pine focus:outline-none"
              />
              <input
                id="workspace-secret-value-input"
                type="password"
                name="secret_value"
                placeholder="Secret value (write-only)"
                autocomplete="off"
                class="h-8 rounded-control border border-input-border bg-white px-2.5 font-mono text-[12.5px] text-ink focus:border-pine focus:outline-none"
              />
              <select
                id="workspace-secret-scope-select"
                name="scope"
                class="h-8 rounded-control border border-input-border bg-white px-2 text-[12.5px] text-ink focus:border-pine focus:outline-none"
              >
                <option value="host_only">Host only</option>
                <option value="run_env">Run env (redacted)</option>
              </select>
              <button
                type="submit"
                class="inline-flex h-8 items-center rounded-control bg-cta px-3 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
              >
                Save secret
              </button>
            </form>
          </section>
        </div>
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
