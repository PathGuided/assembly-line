defmodule FactoryHarnessUiWeb.SkillsLive.Components do
  @moduledoc """
  Functional HEEx components for the PAL Skills Catalog and Skill Studio Workbench.

  Strict CSP: zero inline `style=` attributes anywhere in this module.
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUi.Skills
  alias FactoryHarnessUiWeb.Markdown

  # --- Catalog View -------------------------------------------------------

  attr :workspace, :map, required: true
  attr :writable?, :boolean, default: true
  attr :skills, :list, required: true
  attr :counts, :map, required: true
  attr :scope_filter, :string, default: "all"
  attr :query, :string, default: ""

  def catalog_view(assigns) do
    pills = [
      {"all", "All", assigns.counts.all},
      {"workspace", "Workspace", assigns.counts.workspace},
      {"repos", "Repositories", assigns.counts.repos},
      {"builtin", "Built-in", assigns.counts.builtin}
    ]

    assigns = assign(assigns, :pills, pills)

    ~H"""
    <section id="skills-catalog" class="space-y-5">
      <div class="flex flex-wrap items-center justify-between gap-3">
        <div class="flex flex-wrap items-center gap-1.5" role="group" aria-label="Skill scope filter">
          <button
            :for={{key, label, count} <- @pills}
            id={"skills-filter-#{key}"}
            type="button"
            phx-click="filter_scope"
            phx-value-scope={key}
            aria-pressed={to_string(@scope_filter == key)}
            class={[
              "inline-flex h-7 items-center gap-1.5 rounded-pill border px-3 text-[12px] font-semibold transition-colors",
              @scope_filter == key && "border-pine-border bg-pine-bg text-pine-fg",
              @scope_filter != key && "border-border bg-white text-ink-2 hover:bg-surface"
            ]}
          >
            <span>{label}</span>
            <span class="font-mono text-[11px] opacity-80">{count}</span>
          </button>
        </div>

        <form id="skills-search-form" phx-change="search_skills" class="w-full sm:w-72">
          <label for="skills-search-input" class="sr-only">Filter skills</label>
          <input
            id="skills-search-input"
            type="search"
            name="q"
            value={@query}
            placeholder="Filter by slug, description, or secret…"
            class="h-8 w-full rounded-control border border-border-strong bg-white px-3 text-[13px] text-ink placeholder:text-muted focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
          />
        </form>
      </div>

      <div
        :if={@skills == []}
        id="skills-empty-state"
        class="rounded-panel border border-border bg-white p-10 text-center"
      >
        <p class="font-display text-[17px] font-semibold text-ink">No matching skills</p>
        <p class="mt-1.5 text-[13.5px] text-muted">
          Create a workspace skill or fork a built-in PAL skill to customize instructions and supporting templates.
        </p>
        <button
          :if={@writable?}
          type="button"
          phx-click="open_new_modal"
          class="mt-4 inline-flex h-8 items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
        >
          Create your first skill
        </button>
      </div>

      <div :if={@skills != []} class="grid grid-cols-1 gap-4 md:grid-cols-2 xl:grid-cols-3">
        <article
          :for={item <- @skills}
          id={"skill-card-#{item.scope_key}-#{item.slug}"}
          class="flex flex-col justify-between rounded-panel border border-border bg-white p-4 shadow-2xs transition-colors hover:border-border-strong"
        >
          <div>
            <div class="flex items-start justify-between gap-2">
              <.link
                patch={~p"/workspaces/#{@workspace.id}/skills/#{item.scope_key}/#{item.slug}"}
                class="font-mono text-[14px] font-semibold text-ink hover:text-pine-fg hover:underline"
              >
                /{item.slug}
              </.link>
              <span class={[
                "shrink-0 rounded-badge border px-1.5 py-0.5 font-mono text-[10.5px] font-semibold",
                item.scope == :workspace && "border-pine-border bg-pine-bg text-pine-fg",
                match?({:repo, _}, item.scope) && "border-border-strong bg-surface text-ink-2",
                item.scope == :builtin && "border-border bg-canvas text-muted"
              ]}>
                {item.scope_label}
              </span>
            </div>

            <p class="mt-2 line-clamp-2 text-[13px] leading-relaxed text-ink-2">
              {item.description}
            </p>

            <p
              :if={item.argument_hint}
              class="mt-1.5 font-mono text-[11.5px] text-muted"
            >
              Usage: /{item.slug} {item.argument_hint}
            </p>
          </div>

          <div class="mt-4 flex flex-wrap items-center justify-between gap-2 border-t border-border pt-3 text-[11.5px]">
            <div class="flex flex-wrap items-center gap-1.5">
              <span class="rounded-pill bg-canvas px-2 py-0.5 font-mono text-[11px] text-muted">
                {item.files_count} {if item.files_count == 1, do: "file", else: "files"}
              </span>

              <%= cond do %>
                <% not item.valid? and item.scope != :builtin -> %>
                  <span class="rounded-pill border border-error-border bg-error-bg px-2 py-0.5 font-semibold text-error-fg">
                    Invalid frontmatter
                  </span>
                <% item.declared_secrets == [] -> %>
                  <span class="rounded-pill bg-canvas px-2 py-0.5 text-muted">
                    No secrets
                  </span>
                <% item.secret_readiness.ready? -> %>
                  <span class="rounded-pill border border-pine-border bg-pine-bg px-2 py-0.5 font-semibold text-pine-fg">
                    Secrets ready ({length(item.declared_secrets)})
                  </span>
                <% true -> %>
                  <span class="rounded-pill border border-caution-border bg-caution-bg px-2 py-0.5 font-semibold text-caution-fg">
                    {length(item.secret_readiness.missing)} missing {if length(
                                                                          item.secret_readiness.missing
                                                                        ) == 1,
                                                                        do: "secret",
                                                                        else: "secrets"}
                  </span>
              <% end %>
            </div>

            <div class="flex items-center gap-1.5">
              <button
                :if={item.scope == :builtin and @writable?}
                id={"fork-builtin-#{item.slug}"}
                type="button"
                phx-click="fork_builtin"
                phx-value-slug={item.slug}
                class="inline-flex h-7 items-center rounded-control border border-border-strong bg-white px-2.5 text-[11.5px] font-semibold text-ink hover:bg-surface"
              >
                Fork
              </button>
              <.link
                patch={~p"/workspaces/#{@workspace.id}/skills/#{item.scope_key}/#{item.slug}"}
                class="inline-flex h-7 items-center rounded-control border border-pine-border bg-pine-bg px-2.5 text-[11.5px] font-semibold text-pine-fg hover:bg-pine hover:text-white"
              >
                {if item.scope == :builtin, do: "Inspect", else: "Open"}
              </.link>
            </div>
          </div>
        </article>
      </div>
    </section>
    """
  end

  # --- Studio Workbench ---------------------------------------------------

  attr :workspace, :map, required: true
  attr :skill, :map, required: true
  attr :selected_file, :string, required: true
  attr :file_content, :string, required: true
  attr :file_saved_content, :string, required: true
  attr :file_text?, :boolean, default: true
  attr :editor_tab, :atom, required: true
  attr :live_problems, :list, default: []
  attr :live_document, :map, default: nil
  attr :live_secret_readiness, :map, default: nil
  attr :secret_input, :string, default: ""
  attr :secret_error, :string, default: nil
  attr :support_dir, :string, default: "templates"
  attr :support_name, :string, default: ""
  attr :support_error, :string, default: nil
  attr :uploads, :map, required: true
  attr :repo_options, :list, default: []
  attr :assistant_tab, :atom, default: :author
  attr :ai_prompt, :string, default: ""
  attr :ai_error, :string, default: nil
  attr :ai_candidate, :map, default: nil
  attr :dry_run_prompt, :string, default: ""
  attr :dry_run_repo, :string, default: ""
  attr :dry_run_error, :string, default: nil
  attr :dry_run_result, :map, default: nil

  def studio_workbench(assigns) do
    dirty? = assigns.file_content != assigns.file_saved_content
    invalid_skill? = assigns.selected_file == "SKILL.md" and assigns.live_problems != []
    can_save? = assigns.skill.editable? and dirty? and not invalid_skill? and assigns.file_text?

    assigns =
      assigns
      |> assign(:dirty?, dirty?)
      |> assign(:invalid_skill?, invalid_skill?)
      |> assign(:can_save?, can_save?)

    ~H"""
    <section id="skill-studio-workbench" class="grid flex-1 grid-cols-1 gap-5 lg:grid-cols-12">
      <%!-- Left Rail: Bundle Files + Declared Secrets --%>
      <aside class="space-y-4 lg:col-span-3">
        <div class="rounded-panel border border-border bg-white p-4">
          <div class="flex items-center justify-between">
            <h2 class="font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
              Bundle Files ({@skill.files_count})
            </h2>
            <span class="font-mono text-[11px] text-muted">
              {format_bytes(@skill.total_bytes)}
            </span>
          </div>

          <ul id="skill-file-tree" class="mt-2.5 space-y-1 text-[12.5px]">
            <li :for={f <- @skill.files} class="flex items-center justify-between gap-1.5">
              <button
                type="button"
                phx-click="select_file"
                phx-value-rel={f.rel}
                aria-current={if @selected_file == f.rel, do: "true", else: nil}
                class={[
                  "min-w-0 flex-1 truncate rounded-control px-2.5 py-1.5 text-left font-mono transition-colors",
                  @selected_file == f.rel && "bg-pine-bg font-semibold text-pine-fg",
                  @selected_file != f.rel && "text-ink-2 hover:bg-canvas hover:text-ink"
                ]}
              >
                {f.rel}
              </button>
              <button
                :if={@skill.editable? and f.rel != "SKILL.md"}
                type="button"
                phx-click="delete_support_file"
                data-confirm={"Delete #{f.rel}?"}
                phx-value-rel={f.rel}
                phx-value-sha256={f.sha256}
                aria-label={"Delete #{f.rel}"}
                class="flex h-6 w-6 shrink-0 items-center justify-center rounded-control text-muted hover:bg-error-bg hover:text-error-fg"
              >
                ×
              </button>
            </li>
          </ul>

          <div :if={@skill.editable?} class="mt-4 space-y-3 border-t border-border pt-3">
            <form
              id="create-support-file-form"
              phx-change="support_form_change"
              phx-submit="create_support_file"
              class="space-y-2"
            >
              <label class="block font-mono text-[10.5px] font-semibold uppercase text-muted">
                Add supporting file
              </label>
              <div class="flex gap-1.5">
                <select
                  name="dir"
                  class="h-7 rounded-control border border-border-strong bg-white px-2 text-[12px] text-ink"
                >
                  <option value="templates" selected={@support_dir == "templates"}>templates/</option>
                  <option value="scripts" selected={@support_dir == "scripts"}>scripts/</option>
                  <option value="references" selected={@support_dir == "references"}>
                    references/
                  </option>
                </select>
                <input
                  type="text"
                  name="name"
                  value={@support_name}
                  placeholder="checklist.md"
                  class="h-7 min-w-0 flex-1 rounded-control border border-border-strong bg-white px-2 font-mono text-[12px] text-ink"
                />
              </div>
              <button
                type="submit"
                class="inline-flex h-7 w-full items-center justify-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface"
              >
                + Add file
              </button>
            </form>

            <form
              id="upload-support-file-form"
              phx-change="validate_upload"
              phx-submit="upload_support_file"
              class="space-y-1.5 border-t border-border/70 pt-2.5"
            >
              <input type="hidden" name="dir" value={@support_dir} />
              <label class="block font-mono text-[10.5px] font-semibold uppercase text-muted">
                Or upload into {@support_dir}/
              </label>
              <.live_file_input
                upload={@uploads.support_file}
                class="block w-full text-[11.5px] text-muted"
              />
              <button
                :if={@uploads.support_file.entries != []}
                type="submit"
                class="inline-flex h-7 w-full items-center justify-center rounded-control bg-cta px-2.5 text-[12px] font-semibold text-white hover:bg-cta-hover"
              >
                Upload file
              </button>
            </form>

            <p :if={@support_error} role="alert" class="text-[12px] text-error-fg">
              {@support_error}
            </p>
          </div>
        </div>

        <%!-- Declared Secrets Checklist --%>
        <div id="skill-secrets-panel" class="rounded-panel border border-border bg-white p-4">
          <div class="flex items-center justify-between gap-2">
            <h2 class="font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
              Declared Secrets
            </h2>
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/environment"}
              class="text-[11.5px] font-semibold text-pine-fg hover:underline"
            >
              Secrets →
            </.link>
          </div>

          <% readiness = @live_secret_readiness || @skill.secret_readiness %>

          <p :if={readiness.declared == []} class="mt-2 text-[12.5px] text-muted">
            No secrets declared in frontmatter.
          </p>

          <ul :if={readiness.declared != []} class="mt-2.5 space-y-1.5 text-[12px]">
            <li
              :for={name <- readiness.declared}
              class="flex items-center justify-between gap-2 rounded-control border border-border bg-canvas px-2.5 py-1.5"
            >
              <div class="min-w-0">
                <p class="truncate font-mono font-semibold text-ink">{name}</p>
                <%= cond do %>
                  <% name in readiness.run_env -> %>
                    <span class="text-[11px] font-medium text-pine-fg">Configured (run_env)</span>
                  <% name in readiness.host_only -> %>
                    <span class="text-[11px] font-medium text-caution-fg">Configured (host_only)</span>
                  <% true -> %>
                    <span class="text-[11px] font-medium text-error-fg">Missing in Workspace Secrets</span>
                <% end %>
              </div>
              <button
                :if={@skill.editable? and @selected_file == "SKILL.md"}
                type="button"
                phx-click="remove_declared_secret"
                phx-value-name={name}
                aria-label={"Remove secret #{name}"}
                class="flex h-6 w-6 shrink-0 items-center justify-center rounded-control text-muted hover:bg-error-bg hover:text-error-fg"
              >
                ×
              </button>
            </li>
          </ul>

          <form
            :if={@skill.editable? and @selected_file == "SKILL.md"}
            id="declare-secret-form"
            phx-change="secret_input_change"
            phx-submit="declare_secret"
            class="mt-3 space-y-1.5 border-t border-border pt-3"
          >
            <label for="declare-secret-input" class="sr-only">Declare secret name</label>
            <div class="flex gap-1.5">
              <input
                id="declare-secret-input"
                type="text"
                name="secret_name"
                value={@secret_input}
                placeholder="STRIPE_API_KEY"
                class="h-7 min-w-0 flex-1 rounded-control border border-border-strong bg-white px-2 font-mono text-[12px] text-ink"
              />
              <button
                type="submit"
                class="inline-flex h-7 shrink-0 items-center rounded-control border border-pine-border bg-pine-bg px-2.5 text-[11.5px] font-semibold text-pine-fg hover:bg-pine hover:text-white"
              >
                + Declare
              </button>
            </div>
            <p class="text-[11px] text-muted">
              Names only — never put secret values in SKILL.md.
            </p>
            <p :if={@secret_error} role="alert" class="text-[12px] text-error-fg">
              {@secret_error}
            </p>
          </form>
        </div>
      </aside>

      <%!-- Center Editor / Preview / Diff Workbench --%>
      <div class="flex min-w-0 flex-col rounded-panel border border-border bg-white lg:col-span-5">
        <div class="flex flex-wrap items-center justify-between gap-3 border-b border-border px-4 py-2.5">
          <div class="flex items-center gap-1.5">
            <span class="font-mono text-[13px] font-semibold text-ink">{@selected_file}</span>
            <span
              :if={@dirty?}
              id="skill-dirty-badge"
              class="rounded-pill border border-caution-border bg-caution-bg px-2 py-0.5 text-[11px] font-semibold text-caution-fg"
            >
              Unsaved changes
            </span>
          </div>

          <div class="flex flex-wrap items-center gap-2">
            <div class="inline-flex rounded-control border border-border bg-canvas p-0.5 text-[12px]">
              <button
                :for={{tab, label} <- [{:edit, "Edit"}, {:preview, "Preview"}, {:diff, "Diff"}]}
                id={"skill-tab-#{tab}"}
                type="button"
                phx-click="select_editor_tab"
                phx-value-tab={Atom.to_string(tab)}
                aria-pressed={to_string(@editor_tab == tab)}
                class={[
                  "h-7 rounded-control px-2.5 font-semibold transition-colors",
                  @editor_tab == tab && "bg-white text-ink shadow-2xs",
                  @editor_tab != tab && "text-muted hover:text-ink"
                ]}
              >
                {label}
              </button>
            </div>

            <button
              :if={@dirty?}
              id="revert-draft-btn"
              type="button"
              phx-click="revert_draft"
              class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface"
            >
              Revert
            </button>

            <button
              :if={@skill.editable?}
              id="save-skill-btn"
              type="button"
              phx-click="save_file"
              disabled={not @can_save?}
              class="inline-flex h-8 items-center rounded-control bg-cta px-3.5 text-[12px] font-semibold text-white hover:bg-cta-hover disabled:cursor-not-allowed disabled:opacity-50"
            >
              Save
            </button>
          </div>
        </div>

        <%!-- Live Frontmatter Validation Diagnostics Banner --%>
        <div
          :if={@invalid_skill?}
          id="skill-validation-banner"
          role="alert"
          class="border-b border-error-border bg-error-bg px-4 py-3 text-[12.5px] text-error-fg"
        >
          <div class="flex flex-wrap items-center justify-between gap-2">
            <p class="font-semibold">
              Frontmatter validation failed ({length(@live_problems)} {if length(@live_problems) == 1,
                do: "issue",
                else: "issues"})
            </p>
            <button
              :if={@skill.editable?}
              id="fix-with-ai-btn"
              type="button"
              phx-click="fix_with_ai"
              phx-disable-with="Fixing…"
              class="inline-flex h-7 items-center rounded-control border border-error-border bg-white px-2.5 text-[11.5px] font-semibold text-error-fg hover:bg-canvas"
            >
              Fix with AI
            </button>
          </div>
          <ul class="mt-1.5 space-y-1 font-mono text-[12px]">
            <li :for={p <- @live_problems}>
              Line {p.line || 1} [{p.code}]: {p.message}
            </li>
          </ul>
        </div>

        <div class="flex flex-1 flex-col p-4">
          <%= cond do %>
            <% not @file_text? -> %>
              <p class="text-[13px] text-muted">
                Binary file preview is not supported in the text editor.
              </p>
            <% @editor_tab == :preview -> %>
              <div id="skill-markdown-preview" class="prose max-w-none text-[13.5px] text-ink">
                <%= if @selected_file == "SKILL.md" and @live_document != nil do %>
                  <div class="mb-4 rounded-control border border-border bg-canvas px-4 py-3 text-[12.5px]">
                    <p class="font-mono font-semibold text-ink">/{@live_document.name}</p>
                    <p class="mt-0.5 text-ink-2">{@live_document.description}</p>
                    <p
                      :if={@live_document.argument_hint}
                      class="mt-1 font-mono text-[11.5px] text-muted"
                    >
                      Hint: {@live_document.argument_hint}
                    </p>
                  </div>
                  <Markdown.markdown content={@live_document.body} />
                <% else %>
                  <Markdown.markdown content={@file_content} />
                <% end %>
              </div>
            <% @editor_tab == :diff -> %>
              <div
                id="skill-diff-view"
                class="overflow-x-auto rounded-control border border-border bg-canvas font-mono text-[12px] leading-6"
              >
                <div
                  :for={entry <- Skills.diff_lines(@file_saved_content, @file_content)}
                  class={[
                    "whitespace-pre px-3",
                    entry.kind == :add && "bg-pine-bg text-pine-fg",
                    entry.kind == :del && "bg-error-bg text-error-fg",
                    entry.kind == :eq && "text-ink-2"
                  ]}
                >
                  <span>{case entry.kind do
                    :add -> "+ "
                    :del -> "- "
                    :eq -> "  "
                  end}{entry.line}</span>
                </div>
              </div>
            <% true -> %>
              <form id="skill-editor-form" phx-change="draft_changed" class="flex flex-1 flex-col">
                <label for="skill-editor-textarea" class="sr-only">Edit {@selected_file}</label>
                <textarea
                  id="skill-editor-textarea"
                  name="content"
                  rows="24"
                  readonly={not @skill.editable?}
                  class="min-h-[520px] w-full flex-1 resize-y rounded-control border border-border-strong bg-canvas/40 p-3.5 font-mono text-[13px] leading-6 text-ink focus:border-pine focus:bg-white focus:outline-none focus:ring-2 focus:ring-pine/15"
                >{@file_content}</textarea>
              </form>
          <% end %>
        </div>
      </div>

      <%!-- Right Drawer: AI Authoring Assistant & Read-Only Dry-Run Sandbox --%>
      <aside
        id="skill-assistant-drawer"
        class="flex min-w-0 flex-col rounded-panel border border-border bg-white lg:col-span-4"
      >
        <div class="flex items-center justify-between gap-2 border-b border-border px-4 py-2.5">
          <div class="inline-flex rounded-control border border-border bg-canvas p-0.5 text-[12px]">
            <button
              id="assistant-tab-author"
              type="button"
              phx-click="select_assistant_tab"
              phx-value-tab="author"
              aria-pressed={to_string(@assistant_tab == :author)}
              class={[
                "h-7 rounded-control px-2.5 font-semibold transition-colors",
                @assistant_tab == :author && "bg-white text-ink shadow-2xs",
                @assistant_tab != :author && "text-muted hover:text-ink"
              ]}
            >
              Refine with AI
            </button>
            <button
              id="assistant-tab-dryrun"
              type="button"
              phx-click="select_assistant_tab"
              phx-value-tab="dry_run"
              aria-pressed={to_string(@assistant_tab == :dry_run)}
              class={[
                "h-7 rounded-control px-2.5 font-semibold transition-colors",
                @assistant_tab == :dry_run && "bg-white text-ink shadow-2xs",
                @assistant_tab != :dry_run && "text-muted hover:text-ink"
              ]}
            >
              Dry-Run
            </button>
          </div>
          <span class="rounded-pill bg-canvas px-2 py-0.5 font-mono text-[10.5px] text-muted">
            {if @assistant_tab == :dry_run, do: "Read-only sandbox", else: "Validated diff"}
          </span>
        </div>

        <div class="flex flex-1 flex-col space-y-4 p-4 text-[13px]">
          <%= if @assistant_tab == :author do %>
            <form
              id="ai-author-form"
              phx-change="ai_prompt_change"
              phx-submit="run_ai_revise"
              class="space-y-2.5"
            >
              <label for="ai-author-prompt" class="block text-[12px] font-semibold text-ink">
                Describe how to improve /{@skill.slug}
              </label>
              <textarea
                id="ai-author-prompt"
                name="prompt"
                rows="4"
                disabled={not (@skill.editable? and @selected_file == "SKILL.md")}
                placeholder="Add a pre-flight verification checklist, declare STRIPE_KEY, and tighten output formatting…"
                class="w-full resize-y rounded-control border border-border-strong bg-white p-2.5 text-[12.5px] text-ink placeholder:text-muted focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15 disabled:bg-canvas disabled:opacity-60"
              >{@ai_prompt}</textarea>
              <button
                id="ai-author-submit-btn"
                type="submit"
                disabled={not (@skill.editable? and @selected_file == "SKILL.md")}
                phx-disable-with="Generating…"
                class="inline-flex h-8 w-full items-center justify-center rounded-control bg-cta px-3 text-[12.5px] font-semibold text-white hover:bg-cta-hover disabled:cursor-not-allowed disabled:opacity-50"
              >
                Generate validated draft
              </button>
            </form>

            <p
              :if={@ai_error}
              id="ai-author-error"
              role="alert"
              class="rounded-control border border-error-border bg-error-bg px-3 py-2 text-[12px] text-error-fg"
            >
              {@ai_error}
            </p>

            <div
              :if={@ai_candidate != nil}
              id="ai-candidate-diff"
              class="space-y-2.5 border-t border-border pt-3"
            >
              <div class="flex flex-wrap items-center justify-between gap-2">
                <span class="font-mono text-[11px] font-semibold uppercase text-pine-fg">
                  Validated candidate ({@ai_candidate.model})
                </span>
                <div class="flex items-center gap-1.5">
                  <button
                    id="discard-ai-candidate-btn"
                    type="button"
                    phx-click="discard_ai_candidate"
                    class="inline-flex h-7 items-center rounded-control border border-border-strong bg-white px-2.5 text-[11.5px] font-semibold text-ink hover:bg-surface"
                  >
                    Discard
                  </button>
                  <button
                    id="apply-ai-candidate-btn"
                    type="button"
                    phx-click="apply_ai_candidate"
                    class="inline-flex h-7 items-center rounded-control bg-cta px-2.5 text-[11.5px] font-semibold text-white hover:bg-cta-hover"
                  >
                    Apply to draft
                  </button>
                </div>
              </div>

              <div class="max-h-72 overflow-auto rounded-control border border-border bg-canvas font-mono text-[11.5px] leading-5">
                <div
                  :for={entry <- @ai_candidate.diff}
                  class={[
                    "whitespace-pre px-2.5",
                    entry.kind == :add && "bg-pine-bg text-pine-fg",
                    entry.kind == :del && "bg-error-bg text-error-fg",
                    entry.kind == :eq && "text-ink-2"
                  ]}
                >
                  <span>{case entry.kind do
                    :add -> "+ "
                    :del -> "- "
                    :eq -> "  "
                  end}{entry.line}</span>
                </div>
              </div>
            </div>
          <% else %>
            <form
              id="dry-run-form"
              phx-change="dry_run_form_change"
              phx-submit="run_dry_run"
              class="space-y-2.5"
            >
              <label for="dry-run-prompt" class="block text-[12px] font-semibold text-ink">
                Sample task prompt
              </label>
              <textarea
                id="dry-run-prompt"
                name="prompt"
                rows="3"
                placeholder="Draft release notes for v1.4.0 focusing on breaking changes…"
                class="w-full resize-y rounded-control border border-border-strong bg-white p-2.5 text-[12.5px] text-ink placeholder:text-muted focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
              >{@dry_run_prompt}</textarea>

              <div :if={@repo_options != []}>
                <label for="dry-run-repo" class="block text-[11.5px] font-semibold text-muted">
                  Focus repository (optional)
                </label>
                <select
                  id="dry-run-repo"
                  name="repo"
                  class="mt-1 h-8 w-full rounded-control border border-border-strong bg-white px-2.5 text-[12px] text-ink"
                >
                  <option value="">All workspace repositories</option>
                  <option
                    :for={repo <- @repo_options}
                    value={repo}
                    selected={@dry_run_repo == repo}
                  >
                    {repo}
                  </option>
                </select>
              </div>

              <button
                id="run-dry-run-btn"
                type="submit"
                phx-disable-with="Running dry-run…"
                class="inline-flex h-8 w-full items-center justify-center rounded-control bg-cta px-3 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
              >
                Run read-only dry-run
              </button>
              <p class="text-[11px] text-muted">
                Executes with read-only tools only. No files are edited and no secret values are exposed.
              </p>
            </form>

            <p
              :if={@dry_run_error}
              id="dry-run-error"
              role="alert"
              class="rounded-control border border-error-border bg-error-bg px-3 py-2 text-[12px] text-error-fg"
            >
              {@dry_run_error}
            </p>

            <div
              :if={@dry_run_result != nil}
              id="dry-run-result"
              class="space-y-3 border-t border-border pt-3"
            >
              <div class="flex flex-wrap items-center gap-1.5 text-[11px]">
                <span class="rounded-pill border border-pine-border bg-pine-bg px-2 py-0.5 font-mono font-semibold text-pine-fg">
                  {@dry_run_result.model}
                </span>
                <span class="rounded-pill bg-canvas px-2 py-0.5 font-mono text-muted">
                  ~{@dry_run_result.estimated_tokens} tokens
                </span>
                <span
                  :for={tool <- @dry_run_result.tools_used}
                  class="rounded-pill border border-border bg-white px-2 py-0.5 font-mono text-ink-2"
                >
                  tool: {tool}
                </span>
              </div>

              <div
                :if={@dry_run_result.secret_readiness.missing != []}
                class="rounded-control border border-caution-border bg-caution-bg px-2.5 py-1.5 text-[11.5px] text-caution-fg"
              >
                Missing declared secrets: {Enum.join(@dry_run_result.secret_readiness.missing, ", ")}
              </div>

              <div class="max-h-80 overflow-y-auto rounded-control border border-border bg-canvas/50 p-3 text-[12.5px]">
                <Markdown.markdown content={@dry_run_result.output} />
              </div>
            </div>
          <% end %>
        </div>
      </aside>
    </section>
    """
  end

  # --- Modals -------------------------------------------------------------

  attr :form, :map, required: true
  attr :repo_options, :list, default: []
  attr :error, :string, default: nil

  def new_skill_modal(assigns) do
    ~H"""
    <div
      id="new-skill-modal"
      role="dialog"
      aria-modal="true"
      class="fixed inset-0 z-40 flex items-center justify-center bg-dark/50 p-6 backdrop-blur-xs"
    >
      <div class="w-full max-w-lg rounded-panel border border-border-strong bg-white p-6 shadow-2xl">
        <h2 class="font-display text-[19px] font-semibold text-ink">Create new skill</h2>
        <p class="mt-1 text-[13px] text-muted">
          Skills use a strict <span class="font-mono">SKILL.md</span>
          frontmatter contract and appear immediately in <span class="font-mono">/</span>
          slash commands.
        </p>

        <p
          :if={@error}
          role="alert"
          class="mt-3 rounded-control border border-error-border bg-error-bg px-3 py-2 text-[12.5px] text-error-fg"
        >
          {@error}
        </p>

        <form
          id="new-skill-form"
          phx-change="change_new_skill"
          phx-submit="create_skill"
          class="mt-4 space-y-3 text-[13px]"
        >
          <div>
            <label for="new-skill-slug" class="block font-semibold text-ink">Slug</label>
            <input
              id="new-skill-slug"
              type="text"
              name="skill[slug]"
              value={@form["slug"]}
              placeholder="release-notes"
              required
              class="mt-1 h-9 w-full rounded-control border border-border-strong bg-white px-3 font-mono text-[13px] text-ink"
            />
          </div>

          <div>
            <label for="new-skill-scope" class="block font-semibold text-ink">Storage scope</label>
            <select
              id="new-skill-scope"
              name="skill[scope]"
              class="mt-1 h-9 w-full rounded-control border border-border-strong bg-white px-3 text-[13px] text-ink"
            >
              <option value="workspace" selected={@form["scope"] == "workspace"}>
                Workspace (shared across all repos here)
              </option>
              <option
                :for={repo <- @repo_options}
                value={"repo:#{repo}"}
                selected={@form["scope"] == "repo:#{repo}"}
              >
                Repository: {repo} (.agents/skills/)
              </option>
            </select>
          </div>

          <div>
            <label for="new-skill-description" class="block font-semibold text-ink">Description</label>
            <input
              id="new-skill-description"
              type="text"
              name="skill[description]"
              value={@form["description"]}
              placeholder="Draft customer-facing release notes from merged PRs"
              required
              class="mt-1 h-9 w-full rounded-control border border-border-strong bg-white px-3 text-[13px] text-ink"
            />
          </div>

          <div>
            <label for="new-skill-hint" class="block font-semibold text-ink">
              Argument hint <span class="font-normal text-muted">(optional)</span>
            </label>
            <input
              id="new-skill-hint"
              type="text"
              name="skill[argument_hint]"
              value={@form["argument_hint"]}
              placeholder="<tag-or-range>"
              class="mt-1 h-9 w-full rounded-control border border-border-strong bg-white px-3 font-mono text-[13px] text-ink"
            />
          </div>

          <div>
            <label for="new-skill-secrets" class="block font-semibold text-ink">
              Declared secret names
              <span class="font-normal text-muted">(optional, comma-separated)</span>
            </label>
            <input
              id="new-skill-secrets"
              type="text"
              name="skill[secrets]"
              value={@form["secrets"]}
              placeholder="STRIPE_TEST_KEY, SENTRY_AUTH_TOKEN"
              class="mt-1 h-9 w-full rounded-control border border-border-strong bg-white px-3 font-mono text-[13px] text-ink"
            />
          </div>

          <div class="flex justify-end gap-2 pt-2">
            <button
              type="button"
              phx-click="close_modal"
              class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink"
            >
              Cancel
            </button>
            <button
              id="create-skill-submit-btn"
              type="submit"
              class="inline-flex h-8 items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
            >
              Create skill →
            </button>
          </div>
        </form>
      </div>
    </div>
    """
  end

  attr :skill, :map, required: true
  attr :repo_options, :list, default: []
  attr :selected_repo, :string, default: ""
  attr :overwrite?, :boolean, default: false
  attr :error, :string, default: nil

  def promote_modal(assigns) do
    ~H"""
    <div
      id="promote-skill-modal"
      role="dialog"
      aria-modal="true"
      class="fixed inset-0 z-40 flex items-center justify-center bg-dark/50 p-6 backdrop-blur-xs"
    >
      <div class="w-full max-w-md rounded-panel border border-border-strong bg-white p-6 shadow-2xl">
        <h2 class="font-display text-[18px] font-semibold text-ink">
          Promote /{@skill.slug} to repository
        </h2>
        <p class="mt-1 text-[13px] text-muted">
          Copies this bundle into <span class="font-mono">.agents/skills/{@skill.slug}/</span>
          so it can be committed and shared via Git.
        </p>

        <p
          :if={@error}
          role="alert"
          class="mt-3 rounded-control border border-error-border bg-error-bg px-3 py-2 text-[12.5px] text-error-fg"
        >
          {@error}
        </p>

        <form
          id="promote-skill-form"
          phx-change="change_promote"
          phx-submit="confirm_promote"
          class="mt-4 space-y-3 text-[13px]"
        >
          <div>
            <label for="promote-repo-select" class="block font-semibold text-ink">Repository</label>
            <select
              id="promote-repo-select"
              name="repo"
              class="mt-1 h-9 w-full rounded-control border border-border-strong bg-white px-3 text-[13px] text-ink"
            >
              <option :for={repo <- @repo_options} value={repo} selected={@selected_repo == repo}>
                {repo}
              </option>
            </select>
          </div>

          <label class="flex items-center gap-2 text-[12.5px] text-ink-2">
            <input
              type="checkbox"
              name="overwrite"
              value="true"
              checked={@overwrite?}
              class="accent-pine"
            />
            <span>Overwrite if already present in repository</span>
          </label>

          <div class="flex justify-end gap-2 pt-2">
            <button
              type="button"
              phx-click="close_modal"
              class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink"
            >
              Cancel
            </button>
            <button
              id="confirm-promote-btn"
              type="submit"
              class="inline-flex h-8 items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
            >
              Promote →
            </button>
          </div>
        </form>
      </div>
    </div>
    """
  end

  attr :skill, :map, required: true
  attr :error, :string, default: nil

  def delete_modal(assigns) do
    ~H"""
    <div
      id="delete-skill-modal"
      role="dialog"
      aria-modal="true"
      class="fixed inset-0 z-40 flex items-center justify-center bg-dark/50 p-6 backdrop-blur-xs"
    >
      <div class="w-full max-w-md rounded-panel border border-border-strong bg-white p-6 shadow-2xl">
        <h2 class="font-display text-[18px] font-semibold text-ink">
          Delete /{@skill.slug}?
        </h2>
        <p class="mt-1.5 text-[13px] text-muted">
          This removes <span class="font-mono">SKILL.md</span>
          and all supporting files in this bundle from disk.
        </p>

        <p
          :if={@error}
          role="alert"
          class="mt-3 rounded-control border border-error-border bg-error-bg px-3 py-2 text-[12.5px] text-error-fg"
        >
          {@error}
        </p>

        <div class="mt-5 flex justify-end gap-2">
          <button
            type="button"
            phx-click="close_modal"
            class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink"
          >
            Cancel
          </button>
          <button
            id="confirm-delete-skill-btn"
            type="button"
            phx-click="confirm_delete_skill"
            class="inline-flex h-8 items-center rounded-control bg-error px-3.5 text-[12.5px] font-semibold text-white"
          >
            Delete skill
          </button>
        </div>
      </div>
    </div>
    """
  end

  defp format_bytes(n) when is_integer(n) and n >= 1_048_576,
    do: "#{Float.round(n / 1_048_576, 1)} MB"

  defp format_bytes(n) when is_integer(n) and n >= 1024,
    do: "#{Float.round(n / 1024, 1)} KB"

  defp format_bytes(n) when is_integer(n), do: "#{n} B"
  defp format_bytes(_), do: "0 B"
end
