defmodule FactoryHarnessUiWeb.SkillsLive.Components do
  @moduledoc """
  Functional HEEx components for PAL Skills (Concept C — Prompt Hero & Editorial
  Docs Workbench).

  Strict CSP: zero inline `style=` attributes anywhere in this module.
  Zero single-border rounded boxes: left/top accent rails use square corners.
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUi.Skills
  alias FactoryHarnessUiWeb.Markdown

  @create_starters [
    {"Migration safety audit",
     "Audit Ecto migrations for table locks, backfill batching, missing indexes, and safe rollback steps"},
    {"Release notes writer",
     "Draft crisp customer-facing release notes from merged PRs without leaking internal ticket numbers"},
    {"QA failure triage",
     "Group failing browser QA scenarios by root cause and propose minimal targeted fixes"},
    {"Plain-English copy polish",
     "Review UI labels and copy for jargon, synthetic phrasing, clarity, and accessibility"}
  ]

  @remix_starters [
    {"+ Pre-flight checklist",
     "Add a concise pre-flight verification checklist before running the main steps"},
    {"+ Tighter output",
     "Tighten the final output to a scannable summary with clear pass/fail callouts"},
    {"+ Security guardrails",
     "Add explicit checks for auth boundaries, secret leakage, and read-only safety"}
  ]

  # --- Catalog View: Two-Mode Prompt Hero + Hairline Skills Table ---------

  attr :workspace, :map, required: true
  attr :writable?, :boolean, default: true
  attr :modal_open?, :boolean, default: false
  attr :all_skills, :list, default: []
  attr :skills, :list, required: true
  attr :counts, :map, required: true
  attr :scope_filter, :string, default: "all"
  attr :query, :string, default: ""
  attr :hero_mode, :atom, default: :create
  attr :hero_base, :string, default: ""
  attr :hero_prompt, :string, default: ""
  attr :hero_error, :string, default: nil

  def catalog_view(assigns) do
    pills = [
      {"all", "All", assigns.counts.all},
      {"workspace", "Workspace", assigns.counts.workspace},
      {"repos", "Repositories", assigns.counts.repos},
      {"builtin", "Built-in", assigns.counts.builtin}
    ]

    starters = if assigns.hero_mode == :remix, do: @remix_starters, else: @create_starters
    hero_primary? = assigns.writable? and not assigns.modal_open?

    assigns =
      assigns
      |> assign(:pills, pills)
      |> assign(:starters, starters)
      |> assign(:hero_primary?, hero_primary?)

    ~H"""
    <section id="skills-catalog" class="space-y-6">
      <%!-- Two-Mode Prompt Hero (Create new skill | Remix existing skill) --%>
      <div
        id="skills-prompt-hero"
        class="border-t-2 border-t-pine border-b border-border bg-canvas px-5 py-4"
      >
        <div class="flex flex-wrap items-center justify-between gap-3">
          <div
            class="inline-flex rounded-control border border-border-strong bg-white p-0.5"
            role="tablist"
            aria-label="Prompt authoring mode"
          >
            <button
              id="hero-mode-create"
              type="button"
              role="tab"
              aria-selected={to_string(@hero_mode == :create)}
              phx-click="set_hero_mode"
              phx-value-mode="create"
              class={[
                "h-7 cursor-pointer rounded-[4px] px-3 text-[12px] font-semibold transition-colors",
                @hero_mode == :create && "bg-pine-bg text-pine-fg",
                @hero_mode != :create && "text-muted hover:text-ink"
              ]}
            >
              Create new skill
            </button>
            <button
              id="hero-mode-remix"
              type="button"
              role="tab"
              aria-selected={to_string(@hero_mode == :remix)}
              phx-click="set_hero_mode"
              phx-value-mode="remix"
              class={[
                "h-7 cursor-pointer rounded-[4px] px-3 text-[12px] font-semibold transition-colors",
                @hero_mode == :remix && "bg-pine-bg text-pine-fg",
                @hero_mode != :remix && "text-muted hover:text-ink"
              ]}
            >
              Remix existing skill
            </button>
          </div>

          <span class="font-mono text-[11px] text-muted">
            <%= if @writable? do %>
              Prompt generates validated SKILL.md · Edit raw markdown any time
            <% else %>
              Read-only workspace · Viewing available skills
            <% end %>
          </span>
        </div>

        <form
          id="skills-hero-form"
          phx-change="hero_form_change"
          phx-submit="submit_prompt_hero"
          class="mt-3 space-y-2.5"
        >
          <div
            :if={@hero_mode == :remix}
            id="hero-remix-selector"
            class="flex flex-wrap items-center gap-2.5 text-[12.5px] text-ink-2"
          >
            <label for="hero-remix-base" class="font-medium text-ink">Start from:</label>
            <select
              id="hero-remix-base"
              name="base"
              disabled={not @writable? or @all_skills == []}
              class="h-8 rounded-control border border-border-strong bg-white px-2.5 font-mono text-[12px] text-ink focus:border-pine focus:outline-none"
            >
              <option
                :for={item <- @all_skills}
                value={"#{item.scope_key}|#{item.slug}"}
                selected={@hero_base == "#{item.scope_key}|#{item.slug}"}
              >
                /{item.slug} ({item.scope_label})
              </option>
            </select>
            <span class="font-mono text-[11px] text-muted">
              Forks into Workspace without modifying the original
            </span>
          </div>

          <div class="flex flex-col gap-2.5 rounded-panel border border-border-strong bg-white p-2.5 focus-within:border-pine focus-within:ring-2 focus-within:ring-pine/15 sm:flex-row sm:items-end">
            <label for="hero-prompt-input" class="sr-only">
              {if @hero_mode == :remix,
                do: "Describe how to remix this skill",
                else: "Describe the skill to create"}
            </label>
            <textarea
              id="hero-prompt-input"
              name="prompt"
              rows="2"
              disabled={not @writable?}
              placeholder={
                if @hero_mode == :remix,
                  do: "How should your remixed skill differ from the original?",
                  else:
                    "Describe the workflow, guardrails, or output format you want as a /skill command…"
              }
              class="min-h-[44px] w-full flex-1 resize-none border-0 bg-transparent px-1 py-0.5 text-[13.5px] leading-relaxed text-ink placeholder:text-muted focus:outline-none disabled:opacity-60"
            >{@hero_prompt}</textarea>
            <button
              id="hero-submit-btn"
              type="submit"
              disabled={not @writable?}
              phx-disable-with={if @hero_mode == :remix, do: "Remixing…", else: "Creating…"}
              class={[
                "inline-flex h-8 shrink-0 cursor-pointer items-center justify-center rounded-control px-3.5 text-[12.5px] font-semibold transition-colors disabled:cursor-not-allowed disabled:opacity-50",
                @hero_primary? && "bg-cta text-white hover:bg-cta-hover",
                not @hero_primary? &&
                  "border border-border-strong bg-white text-ink-2 hover:bg-canvas"
              ]}
            >
              {if @hero_mode == :remix, do: "Fork & Remix →", else: "Create skill →"}
            </button>
          </div>
        </form>

        <div :if={@writable?} class="mt-2.5 flex flex-wrap items-center gap-1.5">
          <span class="font-mono text-[10.5px] text-muted">
            {if @hero_mode == :remix, do: "Quick remix:", else: "Try a starter:"}
          </span>
          <button
            :for={{label, starter_prompt} <- @starters}
            type="button"
            phx-click="pick_starter_prompt"
            phx-value-prompt={starter_prompt}
            class="inline-flex h-6 cursor-pointer items-center rounded-pill border border-border-strong bg-white px-2.5 text-[11px] font-medium text-ink-2 transition-colors hover:border-pine-border hover:bg-pine-bg hover:text-pine-fg"
          >
            {label}
          </button>
        </div>

        <div
          :if={@hero_error}
          id="hero-error"
          role="alert"
          class="mt-3 border-l-[3px] border-l-error bg-error-bg px-3.5 py-2 text-[12.5px] font-medium text-error-fg"
        >
          {@hero_error}
        </div>
      </div>

      <%!-- Scope Filter Pills + Search Input --%>
      <div class="flex flex-wrap items-center justify-between gap-3">
        <div
          class="flex flex-wrap items-center gap-1.5"
          role="group"
          aria-label="Skill scope filter"
        >
          <button
            :for={{key, label, count} <- @pills}
            id={"skills-filter-#{key}"}
            type="button"
            phx-click="filter_scope"
            phx-value-scope={key}
            aria-pressed={to_string(@scope_filter == key)}
            class={[
              "inline-flex h-7 cursor-pointer items-center gap-1.5 rounded-pill border px-3 text-[12px] font-semibold transition-colors",
              @scope_filter == key && "border-pine-border bg-pine-bg text-pine-fg",
              @scope_filter != key && "border-border bg-white text-ink-2 hover:bg-canvas"
            ]}
          >
            <span>{label}</span>
            <span class="font-mono text-[11px] opacity-80">{count}</span>
          </button>
        </div>

        <form id="skills-search-form" phx-change="search_skills" class="w-full sm:w-64">
          <label for="skills-search-input" class="sr-only">Filter skills</label>
          <input
            id="skills-search-input"
            type="search"
            name="q"
            value={@query}
            placeholder="Search /slug, purpose, or secret…"
            class="h-8 w-full rounded-control border border-border-strong bg-white px-3 text-[12.5px] text-ink placeholder:text-muted focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
          />
        </form>
      </div>

      <%!-- Empty State --%>
      <div
        :if={@skills == []}
        id="skills-empty-state"
        class="border-l-[3px] border-l-border-strong bg-canvas px-6 py-8"
      >
        <p class="text-[15px] font-semibold text-ink">No matching skills</p>
        <p class="mt-1 max-w-xl text-[13px] text-muted">
          Try clearing your search filter, describe a new skill in the prompt bar above, or create a blank manual bundle.
        </p>
      </div>

      <%!-- High-Density Hairline Skills Table --%>
      <div :if={@skills != []} class="overflow-x-auto border-t border-border">
        <table id="skills-table" class="w-full border-collapse text-left text-[13px]">
          <thead>
            <tr class="border-b border-border bg-canvas font-mono text-[10.5px] font-semibold uppercase tracking-[0.04em] text-muted">
              <th class="w-[195px] px-3 py-2.5">Command</th>
              <th class="w-[155px] px-3 py-2.5">Scope</th>
              <th class="px-3 py-2.5">Purpose</th>
              <th class="w-[175px] px-3 py-2.5">Bundle &amp; Secrets</th>
              <th class="w-[205px] px-3 py-2.5 text-right">Actions</th>
            </tr>
          </thead>
          <tbody class="divide-y divide-border">
            <tr
              :for={item <- @skills}
              id={"skill-row-#{item.scope_key}-#{item.slug}"}
              class="transition-colors hover:bg-canvas/70"
            >
              <td class="px-3 py-3 align-middle">
                <.link
                  patch={~p"/workspaces/#{@workspace.id}/skills/#{item.scope_key}/#{item.slug}"}
                  class="font-mono text-[13px] font-bold text-ink hover:text-pine-fg hover:underline"
                >
                  /{item.slug}
                </.link>
                <p
                  :if={item.argument_hint}
                  class="mt-0.5 truncate font-mono text-[11px] text-muted"
                >
                  {item.argument_hint}
                </p>
              </td>

              <td class="px-3 py-3 align-middle">
                <span class={[
                  "inline-flex whitespace-nowrap rounded-pill border px-2 py-0.5 font-mono text-[10.5px] font-semibold",
                  item.scope == :workspace && "border-pine-border bg-pine-bg text-pine-fg",
                  match?({:repo, _}, item.scope) && "border-border-strong bg-surface text-ink-2",
                  item.scope == :builtin && "border-border bg-canvas text-muted"
                ]}>
                  {item.scope_label}
                </span>
              </td>

              <td class="px-3 py-3 align-middle text-ink-2">
                <p class="line-clamp-2 leading-relaxed">{item.description}</p>
              </td>

              <td class="px-3 py-3 align-middle">
                <%= cond do %>
                  <% not item.valid? and item.scope != :builtin -> %>
                    <span class="inline-flex whitespace-nowrap rounded-pill border border-error-border bg-error-bg px-2 py-0.5 font-mono text-[10.5px] font-semibold text-error-fg">
                      Invalid frontmatter
                    </span>
                  <% item.declared_secrets != [] and not item.secret_readiness.ready? -> %>
                    <span class="inline-flex whitespace-nowrap rounded-pill border border-caution-border bg-caution-bg px-2 py-0.5 font-mono text-[10.5px] font-semibold text-caution-fg">
                      {length(item.secret_readiness.missing)} missing {if length(
                                                                            item.secret_readiness.missing
                                                                          ) == 1,
                                                                          do: "secret",
                                                                          else: "secrets"}
                    </span>
                  <% item.declared_secrets != [] -> %>
                    <span class="whitespace-nowrap font-mono text-[11.5px] text-pine-fg">
                      {item.files_count} {if item.files_count == 1, do: "file", else: "files"} · {length(
                        item.declared_secrets
                      )} ready ✓
                    </span>
                  <% true -> %>
                    <span class="whitespace-nowrap font-mono text-[11.5px] text-muted">
                      {item.files_count} {if item.files_count == 1, do: "file", else: "files"} · {if item.scope ==
                                                                                                       :builtin,
                                                                                                     do:
                                                                                                       "Read-only",
                                                                                                     else:
                                                                                                       "0 secrets"}
                    </span>
                <% end %>
              </td>

              <td class="px-3 py-3 text-right align-middle">
                <div class="inline-flex items-center justify-end gap-1.5">
                  <%= if item.scope == :workspace do %>
                    <.link
                      patch={~p"/workspaces/#{@workspace.id}/skills/#{item.scope_key}/#{item.slug}"}
                      class="inline-flex h-7 items-center rounded-control border border-pine-border bg-pine-bg px-2.5 text-[11.5px] font-semibold text-pine-fg hover:bg-pine hover:text-white"
                    >
                      Refine
                    </.link>
                  <% else %>
                    <button
                      :if={@writable?}
                      id={"remix-skill-#{item.scope_key}-#{item.slug}"}
                      type="button"
                      phx-click="start_remix"
                      phx-value-scope={item.scope_key}
                      phx-value-slug={item.slug}
                      class="inline-flex h-7 cursor-pointer items-center rounded-control border border-pine-border bg-pine-bg px-2.5 text-[11.5px] font-semibold text-pine-fg hover:bg-pine hover:text-white"
                    >
                      Remix
                    </button>
                    <button
                      :if={item.scope == :builtin and @writable?}
                      id={"fork-builtin-#{item.slug}"}
                      type="button"
                      phx-click="fork_builtin"
                      phx-value-slug={item.slug}
                      class="inline-flex h-7 cursor-pointer items-center rounded-control px-2 text-[11.5px] font-medium text-muted hover:bg-canvas hover:text-ink"
                    >
                      Fork
                    </button>
                  <% end %>
                  <.link
                    patch={~p"/workspaces/#{@workspace.id}/skills/#{item.scope_key}/#{item.slug}"}
                    class="inline-flex h-7 items-center rounded-control border border-border-strong bg-white px-2.5 text-[11.5px] font-semibold text-ink-2 hover:bg-canvas hover:text-ink"
                  >
                    {if item.scope == :builtin, do: "Inspect", else: "Open"}
                  </.link>
                </div>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </section>
    """
  end

  # --- Editorial Docs Workbench (Concept C) -------------------------------

  attr :workspace, :map, required: true
  attr :writable?, :boolean, default: true
  attr :skill, :map, required: true
  attr :selected_file, :string, required: true
  attr :file_content, :string, required: true
  attr :file_saved_content, :string, required: true
  attr :file_text?, :boolean, default: true
  attr :editor_tab, :atom, required: true
  attr :drawer_open?, :boolean, default: true
  attr :modal_open?, :boolean, default: false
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
    builtin_remixable? = assigns.skill.scope == :builtin and assigns.writable?

    can_prompt? =
      assigns.selected_file == "SKILL.md" and (assigns.skill.editable? or builtin_remixable?)

    save_primary? = not assigns.modal_open? and assigns.editor_tab == :edit and can_save?

    refine_primary? =
      not assigns.modal_open? and assigns.editor_tab != :dry_run and can_prompt? and
        not save_primary?

    dry_run_primary? = not assigns.modal_open? and assigns.editor_tab == :dry_run

    assigns =
      assigns
      |> assign(:dirty?, dirty?)
      |> assign(:invalid_skill?, invalid_skill?)
      |> assign(:can_save?, can_save?)
      |> assign(:builtin_remixable?, builtin_remixable?)
      |> assign(:can_prompt?, can_prompt?)
      |> assign(:save_primary?, save_primary?)
      |> assign(:refine_primary?, refine_primary?)
      |> assign(:dry_run_primary?, dry_run_primary?)

    ~H"""
    <section id="skill-studio-workbench" class="flex min-h-0 min-w-0 flex-1 overflow-hidden">
      <%!-- Left/Center Editorial Main Column --%>
      <div class="flex min-h-0 min-w-0 flex-1 flex-col bg-white">
        <%!-- 42px Seam-Aligned Underline Tab Bar --%>
        <div class="flex h-[42px] shrink-0 items-center justify-between gap-4 border-b border-border bg-canvas/60 px-6">
          <div class="flex h-full items-stretch gap-5" role="tablist" aria-label="Skill views">
            <button
              id="skill-tab-preview"
              type="button"
              role="tab"
              aria-selected={to_string(@editor_tab == :preview)}
              phx-click="select_editor_tab"
              phx-value-tab="preview"
              class={[
                "flex h-full cursor-pointer items-center border-b-2 text-[12.5px] transition-colors",
                @editor_tab == :preview && "border-pine font-semibold text-pine-fg",
                @editor_tab != :preview && "border-transparent font-medium text-muted hover:text-ink"
              ]}
            >
              Readable Guide
            </button>
            <button
              id="skill-tab-edit"
              type="button"
              role="tab"
              aria-selected={to_string(@editor_tab == :edit)}
              phx-click="select_editor_tab"
              phx-value-tab="edit"
              class={[
                "flex h-full cursor-pointer items-center border-b-2 text-[12.5px] transition-colors",
                @editor_tab == :edit && "border-pine font-semibold text-pine-fg",
                @editor_tab != :edit && "border-transparent font-medium text-muted hover:text-ink"
              ]}
            >
              Edit {@selected_file}
            </button>
            <button
              id="skill-tab-diff"
              type="button"
              role="tab"
              aria-selected={to_string(@editor_tab == :diff)}
              phx-click="select_editor_tab"
              phx-value-tab="diff"
              class={[
                "flex h-full cursor-pointer items-center gap-1.5 border-b-2 text-[12.5px] transition-colors",
                @editor_tab == :diff && "border-pine font-semibold text-pine-fg",
                @editor_tab != :diff && "border-transparent font-medium text-muted hover:text-ink"
              ]}
            >
              <span>Diff</span>
              <span :if={@dirty?} class="h-1.5 w-1.5 rounded-full bg-pine" aria-hidden="true"></span>
            </button>
            <button
              id="assistant-tab-dryrun"
              type="button"
              role="tab"
              aria-selected={to_string(@editor_tab == :dry_run)}
              phx-click="select_assistant_tab"
              phx-value-tab="dry_run"
              class={[
                "flex h-full cursor-pointer items-center border-b-2 text-[12.5px] transition-colors",
                @editor_tab == :dry_run && "border-pine font-semibold text-pine-fg",
                @editor_tab != :dry_run && "border-transparent font-medium text-muted hover:text-ink"
              ]}
            >
              Dry-Run Test
            </button>
          </div>

          <div class="flex shrink-0 items-center gap-2">
            <%= if @invalid_skill? do %>
              <span class="rounded-pill border border-error-border bg-error-bg px-2 py-0.5 font-mono text-[10.5px] font-semibold text-error-fg">
                Invalid frontmatter
              </span>
            <% else %>
              <span class="hidden rounded-pill border border-pine-border bg-pine-bg px-2 py-0.5 font-mono text-[10.5px] font-semibold text-pine-fg sm:inline">
                Contract valid ✓
              </span>
            <% end %>

            <button
              :if={@dirty?}
              id="revert-draft-btn"
              type="button"
              phx-click="revert_draft"
              class="inline-flex h-7 cursor-pointer items-center rounded-control border border-border-strong bg-white px-2.5 text-[11.5px] font-semibold text-ink hover:bg-canvas"
            >
              Revert
            </button>

            <button
              :if={@skill.editable?}
              id="save-skill-btn"
              type="button"
              phx-click="save_file"
              disabled={not @can_save?}
              class={[
                "inline-flex h-7 cursor-pointer items-center rounded-control px-3 text-[11.5px] font-semibold transition-colors disabled:cursor-not-allowed disabled:opacity-45",
                @save_primary? && "bg-cta text-white hover:bg-cta-hover",
                not @save_primary? &&
                  "border border-pine-border bg-pine-bg text-pine-fg hover:bg-pine hover:text-white"
              ]}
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
          class="shrink-0 border-b border-error-border border-l-[3px] border-l-error bg-error-bg px-6 py-3 text-[12.5px] text-error-fg"
        >
          <div class="mx-auto max-w-[740px]">
            <div class="flex flex-wrap items-center justify-between gap-2">
              <p class="font-semibold">
                Frontmatter validation failed ({length(@live_problems)} {if length(@live_problems) ==
                                                                              1,
                                                                            do: "issue",
                                                                            else: "issues"})
              </p>
              <button
                :if={@skill.editable?}
                id="fix-with-ai-btn"
                type="button"
                phx-click="fix_with_ai"
                phx-disable-with="Fixing…"
                class="inline-flex h-7 cursor-pointer items-center rounded-control border border-error-border bg-white px-2.5 text-[11.5px] font-semibold text-error-fg hover:bg-canvas"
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
        </div>

        <%!-- AI Authoring Error Rail --%>
        <div
          :if={@ai_error}
          id="ai-author-error"
          role="alert"
          class="shrink-0 border-b border-error-border border-l-[3px] border-l-error bg-error-bg px-6 py-2.5 text-[12.5px] font-medium text-error-fg"
        >
          <div class="mx-auto max-w-[740px]">{@ai_error}</div>
        </div>

        <%!-- Centered Scrollable Editorial Canvas --%>
        <div class="min-h-0 flex-1 overflow-y-auto px-6 py-7">
          <%= cond do %>
            <% @editor_tab == :dry_run -> %>
              <div class="mx-auto max-w-[720px] space-y-5">
                <div class="border-l-[3px] border-l-pine bg-canvas px-4 py-3">
                  <p class="text-[13.5px] font-semibold text-ink">
                    Test /{@skill.slug} in a read-only sandbox
                  </p>
                  <p class="mt-0.5 text-[12.5px] text-muted">
                    Runs your current draft with read-only tools only. No files are edited and no secret values are exposed.
                  </p>
                </div>

                <form
                  id="dry-run-form"
                  phx-change="dry_run_form_change"
                  phx-submit="run_dry_run"
                  class="space-y-3"
                >
                  <div>
                    <label for="dry-run-prompt" class="block text-[12.5px] font-semibold text-ink">
                      Sample task prompt
                    </label>
                    <textarea
                      id="dry-run-prompt"
                      name="prompt"
                      rows="3"
                      placeholder="Draft release notes for v1.4.0 focusing on breaking changes…"
                      class="mt-1.5 w-full resize-y rounded-control border border-border-strong bg-white p-3 text-[13px] text-ink placeholder:text-muted focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
                    >{@dry_run_prompt}</textarea>
                  </div>

                  <div class="flex flex-wrap items-end justify-between gap-3">
                    <div :if={@repo_options != []} class="w-full sm:w-64">
                      <label
                        for="dry-run-repo"
                        class="block text-[11.5px] font-semibold text-muted"
                      >
                        Focus repository (optional)
                      </label>
                      <select
                        id="dry-run-repo"
                        name="repo"
                        class="mt-1 h-8 w-full rounded-control border border-border-strong bg-white px-2.5 text-[12.5px] text-ink"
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
                      class={[
                        "inline-flex h-8 cursor-pointer items-center justify-center rounded-control px-4 text-[12.5px] font-semibold transition-colors",
                        @dry_run_primary? && "bg-cta text-white hover:bg-cta-hover",
                        not @dry_run_primary? &&
                          "border border-border-strong bg-white text-ink hover:bg-canvas"
                      ]}
                    >
                      Run read-only dry-run
                    </button>
                  </div>
                </form>

                <div
                  :if={@dry_run_error}
                  id="dry-run-error"
                  role="alert"
                  class="border-l-[3px] border-l-error bg-error-bg px-4 py-2.5 text-[12.5px] font-medium text-error-fg"
                >
                  {@dry_run_error}
                </div>

                <div
                  :if={@dry_run_result != nil}
                  id="dry-run-result"
                  class="space-y-3 border-l-[3px] border-l-pine bg-canvas px-4 py-4"
                >
                  <div class="flex flex-wrap items-center gap-1.5 text-[11px]">
                    <span class="rounded-pill border border-pine-border bg-pine-bg px-2 py-0.5 font-mono font-semibold text-pine-fg">
                      {@dry_run_result.model}
                    </span>
                    <span class="rounded-pill border border-border bg-white px-2 py-0.5 font-mono text-muted">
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
                    class="border-l-[3px] border-l-caution-fg bg-caution-bg px-3 py-1.5 text-[12px] text-caution-fg"
                  >
                    Missing declared secrets: {Enum.join(
                      @dry_run_result.secret_readiness.missing,
                      ", "
                    )}
                  </div>

                  <div class="prose max-w-none text-[13.5px] leading-relaxed text-ink">
                    <Markdown.markdown content={@dry_run_result.output} />
                  </div>
                </div>
              </div>
            <% not @file_text? -> %>
              <div class="mx-auto max-w-[720px] border-l-[3px] border-l-border-strong bg-canvas px-4 py-4 text-[13px] text-muted">
                Binary file preview is not supported in the text editor.
              </div>
            <% @editor_tab == :preview -> %>
              <article
                id="skill-markdown-preview"
                class="mx-auto max-w-[720px] text-[14px] leading-7 text-ink-2"
              >
                <%= if @selected_file == "SKILL.md" do %>
                  <% readiness = @live_secret_readiness || @skill.secret_readiness %>
                  <div class="mb-5 flex flex-wrap items-center gap-2 border-b border-border pb-4">
                    <span class="rounded-pill border border-pine-border bg-pine-bg px-2.5 py-0.5 font-mono text-[11px] font-semibold text-pine-fg">
                      {@skill.scope_label}
                    </span>
                    <span
                      :if={@live_document && @live_document.argument_hint}
                      class="rounded-pill border border-border bg-canvas px-2.5 py-0.5 font-mono text-[11px] text-ink-2"
                    >
                      Usage: /{@skill.slug} {@live_document.argument_hint}
                    </span>
                    <%= cond do %>
                      <% readiness.declared == [] -> %>
                        <span class="rounded-pill border border-border bg-canvas px-2.5 py-0.5 font-mono text-[11px] text-muted">
                          No secrets required
                        </span>
                      <% readiness.ready? -> %>
                        <span class="rounded-pill border border-pine-border bg-pine-bg px-2.5 py-0.5 font-mono text-[11px] font-semibold text-pine-fg">
                          {length(readiness.declared)} {if length(readiness.declared) == 1,
                            do: "secret",
                            else: "secrets"} ready ✓
                        </span>
                      <% true -> %>
                        <span class="rounded-pill border border-caution-border bg-caution-bg px-2.5 py-0.5 font-mono text-[11px] font-semibold text-caution-fg">
                          {length(readiness.missing)} missing {if length(readiness.missing) == 1,
                            do: "secret",
                            else: "secrets"}
                        </span>
                    <% end %>
                  </div>

                  <p
                    :if={@live_document}
                    class="mb-5 text-[14.5px] leading-relaxed font-medium text-ink"
                  >
                    {@live_document.description}
                  </p>

                  <div class="prose max-w-none text-[14px] leading-7 text-ink">
                    <%= if @live_document != nil do %>
                      <Markdown.markdown content={@live_document.body} />
                    <% else %>
                      <Markdown.markdown content={@file_content} />
                    <% end %>
                  </div>
                <% else %>
                  <div class="prose max-w-none text-[14px] leading-7 text-ink">
                    <Markdown.markdown content={@file_content} />
                  </div>
                <% end %>
              </article>
            <% @editor_tab == :diff -> %>
              <div class="mx-auto max-w-[780px] space-y-3">
                <div class="flex items-center justify-between text-[12px] text-muted">
                  <span class="font-mono">
                    Comparing unsaved draft against last saved {@selected_file}
                  </span>
                  <span :if={not @dirty?} class="font-mono text-pine-fg">
                    No unsaved changes
                  </span>
                </div>
                <div
                  id="skill-diff-view"
                  class="overflow-x-auto border-l-[3px] border-l-pine bg-canvas font-mono text-[12px] leading-6"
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
              </div>
            <% true -> %>
              <div class="mx-auto flex h-full max-w-[780px] flex-col">
                <form
                  id="skill-editor-form"
                  phx-change="draft_changed"
                  class="flex flex-1 flex-col"
                >
                  <label for="skill-editor-textarea" class="sr-only">
                    Edit {@selected_file}
                  </label>
                  <textarea
                    id="skill-editor-textarea"
                    name="content"
                    rows="22"
                    readonly={not @skill.editable?}
                    class="min-h-[440px] w-full flex-1 resize-y rounded-control border border-border-strong bg-canvas/40 p-4 font-mono text-[12.5px] leading-6 text-ink focus:border-pine focus:bg-white focus:outline-none focus:ring-2 focus:ring-pine/15"
                  >{@file_content}</textarea>
                </form>
              </div>
          <% end %>
        </div>

        <%!-- Sticky Bottom Refine / Fork-and-Remix Bar --%>
        <footer
          :if={@editor_tab != :dry_run}
          class="shrink-0 border-t border-border bg-canvas px-6 py-3"
        >
          <form
            id="ai-author-form"
            phx-change="ai_prompt_change"
            phx-submit="run_ai_revise"
            class="mx-auto flex max-w-[740px] items-center gap-2.5"
          >
            <label for="ai-author-prompt" class="sr-only">
              {if @builtin_remixable?,
                do: "Fork and remix /#{@skill.slug} with a prompt",
                else: "Refine /#{@skill.slug} with AI"}
            </label>
            <input
              id="ai-author-prompt"
              type="text"
              name="prompt"
              value={@ai_prompt}
              disabled={not @can_prompt?}
              placeholder={
                cond do
                  @selected_file != "SKILL.md" ->
                    "Select SKILL.md in Bundle Files to refine with AI…"

                  @builtin_remixable? ->
                    "Fork & remix /#{@skill.slug} into your workspace with a prompt…"

                  not @skill.editable? ->
                    "Workspace is read-only — AI refinement disabled."

                  true ->
                    "Ask AI to refine /#{@skill.slug} (e.g. add a rollback check or tighten output)…"
                end
              }
              class="h-9 min-w-0 flex-1 rounded-control border border-border-strong bg-white px-3 text-[13px] text-ink placeholder:text-muted focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15 disabled:bg-canvas disabled:opacity-60"
            />
            <button
              id="ai-author-submit-btn"
              type="submit"
              disabled={not @can_prompt?}
              phx-disable-with={if @builtin_remixable?, do: "Remixing…", else: "Refining…"}
              class={[
                "inline-flex h-9 shrink-0 cursor-pointer items-center justify-center rounded-control px-4 text-[12.5px] font-semibold transition-colors disabled:cursor-not-allowed disabled:opacity-50",
                @refine_primary? && "bg-cta text-white hover:bg-cta-hover",
                not @refine_primary? &&
                  "border border-pine-border bg-pine-bg text-pine-fg hover:bg-pine hover:text-white"
              ]}
            >
              {if @builtin_remixable?, do: "Fork & Remix →", else: "Refine with AI →"}
            </button>
          </form>
        </footer>
      </div>

      <%!-- Right Slide-Over Drawer: AI Diff, Bundle Files & Declared Secrets --%>
      <aside
        :if={@drawer_open?}
        id="skill-assistant-drawer"
        aria-label="AI diff, bundle files, and declared secrets"
        class="flex w-[360px] shrink-0 flex-col border-l border-border bg-canvas/40"
      >
        <div class="flex h-[42px] shrink-0 items-center justify-between border-b border-border bg-canvas px-4">
          <span class="text-[12px] font-bold text-ink">AI Diff &amp; Bundle Files</span>
          <button
            id="close-drawer-btn"
            type="button"
            phx-click="toggle_drawer"
            class="inline-flex h-6 cursor-pointer items-center rounded-control border border-border-strong bg-white px-2 text-[11px] font-semibold text-ink-2 hover:bg-canvas hover:text-ink"
          >
            Close
          </button>
        </div>

        <div class="min-h-0 flex-1 space-y-5 overflow-y-auto p-4 text-[12.5px]">
          <%!-- Validated AI Candidate Diff (when generated) --%>
          <div :if={@ai_candidate != nil} id="ai-candidate-diff" class="space-y-2.5">
            <div class="flex flex-wrap items-center justify-between gap-2">
              <span class="font-mono text-[10.5px] font-bold uppercase tracking-wide text-pine-fg">
                Validated Diff · {@ai_candidate.model}
              </span>
              <div class="flex items-center gap-1.5">
                <button
                  id="discard-ai-candidate-btn"
                  type="button"
                  phx-click="discard_ai_candidate"
                  class="inline-flex h-6 cursor-pointer items-center rounded-control border border-border-strong bg-white px-2 text-[11px] font-semibold text-ink hover:bg-canvas"
                >
                  Discard
                </button>
                <button
                  id="apply-ai-candidate-btn"
                  type="button"
                  phx-click="apply_ai_candidate"
                  class="inline-flex h-6 cursor-pointer items-center rounded-control border border-pine-border bg-pine-bg px-2.5 text-[11px] font-semibold text-pine-fg hover:bg-pine hover:text-white"
                >
                  Apply to draft ✓
                </button>
              </div>
            </div>

            <div class="max-h-72 overflow-auto border-l-[3px] border-l-pine bg-white font-mono text-[11.5px] leading-5">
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

          <%!-- Bundle Files --%>
          <div class="space-y-2.5">
            <div class="flex items-center justify-between">
              <h2 class="font-mono text-[10.5px] font-semibold uppercase tracking-wide text-muted">
                Bundle Files ({@skill.files_count})
              </h2>
              <span class="font-mono text-[10.5px] text-muted">
                {format_bytes(@skill.total_bytes)}
              </span>
            </div>

            <ul
              id="skill-file-tree"
              class="divide-y divide-border border-t border-b border-border bg-white"
            >
              <li :for={f <- @skill.files} class="flex items-center justify-between gap-1.5 px-2 py-1">
                <button
                  type="button"
                  phx-click="select_file"
                  phx-value-rel={f.rel}
                  aria-current={if @selected_file == f.rel, do: "true", else: nil}
                  class={[
                    "min-w-0 flex-1 cursor-pointer truncate rounded-control px-1.5 py-1 text-left font-mono text-[12px] transition-colors",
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
                  class="flex h-6 w-6 shrink-0 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-error-bg hover:text-error-fg"
                >
                  ×
                </button>
              </li>
            </ul>

            <div :if={@skill.editable?} class="space-y-3 pt-1">
              <form
                id="create-support-file-form"
                phx-change="support_form_change"
                phx-submit="create_support_file"
                class="space-y-2"
              >
                <label class="block font-mono text-[10px] font-semibold uppercase text-muted">
                  Add supporting file
                </label>
                <div class="flex gap-1.5">
                  <select
                    name="dir"
                    class="h-7 rounded-control border border-border-strong bg-white px-2 text-[11.5px] text-ink"
                  >
                    <option value="templates" selected={@support_dir == "templates"}>
                      templates/
                    </option>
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
                    class="h-7 min-w-0 flex-1 rounded-control border border-border-strong bg-white px-2 font-mono text-[11.5px] text-ink"
                  />
                </div>
                <button
                  type="submit"
                  class="inline-flex h-7 w-full cursor-pointer items-center justify-center rounded-control border border-border-strong bg-white px-2.5 text-[11.5px] font-semibold text-ink hover:bg-canvas"
                >
                  + Add file
                </button>
              </form>

              <form
                id="upload-support-file-form"
                phx-change="validate_upload"
                phx-submit="upload_support_file"
                class="space-y-1.5 border-t border-border pt-2.5"
              >
                <input type="hidden" name="dir" value={@support_dir} />
                <label class="block font-mono text-[10px] font-semibold uppercase text-muted">
                  Or upload into {@support_dir}/
                </label>
                <.live_file_input
                  upload={@uploads.support_file}
                  class="block w-full text-[11.5px] text-muted"
                />
                <button
                  :if={@uploads.support_file.entries != []}
                  type="submit"
                  class="inline-flex h-7 w-full cursor-pointer items-center justify-center rounded-control border border-pine-border bg-pine-bg px-2.5 text-[11.5px] font-semibold text-pine-fg hover:bg-pine hover:text-white"
                >
                  Upload file
                </button>
              </form>

              <p :if={@support_error} role="alert" class="text-[12px] text-error-fg">
                {@support_error}
              </p>
            </div>
          </div>

          <%!-- Declared Secrets --%>
          <div id="skill-secrets-panel" class="space-y-2.5 border-t border-border pt-4">
            <div class="flex items-center justify-between gap-2">
              <h2 class="font-mono text-[10.5px] font-semibold uppercase tracking-wide text-muted">
                Declared Secrets
              </h2>
              <.link
                navigate={~p"/workspaces/#{@workspace.id}/environment"}
                class="text-[11.5px] font-semibold text-pine-fg hover:underline"
              >
                Workspace Secrets →
              </.link>
            </div>

            <% readiness = @live_secret_readiness || @skill.secret_readiness %>

            <p :if={readiness.declared == []} class="text-[12px] text-muted">
              No secrets declared in frontmatter.
            </p>

            <ul :if={readiness.declared != []} class="space-y-1.5 text-[12px]">
              <li
                :for={name <- readiness.declared}
                class={[
                  "flex items-center justify-between gap-2 border-l-[3px] bg-white px-2.5 py-1.5",
                  name in readiness.run_env && "border-l-pine",
                  name not in readiness.run_env && "border-l-caution-fg"
                ]}
              >
                <div class="min-w-0">
                  <p class="truncate font-mono font-semibold text-ink">{name}</p>
                  <%= cond do %>
                    <% name in readiness.run_env -> %>
                      <span class="text-[11px] font-medium text-pine-fg">Configured (run_env)</span>
                    <% name in readiness.host_only -> %>
                      <span class="text-[11px] font-medium text-caution-fg">
                        Configured (host_only)
                      </span>
                    <% true -> %>
                      <span class="text-[11px] font-medium text-caution-fg">
                        Missing in Workspace Secrets
                      </span>
                  <% end %>
                </div>
                <button
                  :if={@skill.editable? and @selected_file == "SKILL.md"}
                  type="button"
                  phx-click="remove_declared_secret"
                  phx-value-name={name}
                  aria-label={"Remove secret #{name}"}
                  class="flex h-6 w-6 shrink-0 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-error-bg hover:text-error-fg"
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
              class="space-y-1.5 pt-1"
            >
              <label for="declare-secret-input" class="sr-only">Declare secret name</label>
              <div class="flex gap-1.5">
                <input
                  id="declare-secret-input"
                  type="text"
                  name="secret_name"
                  value={@secret_input}
                  placeholder="STRIPE_API_KEY"
                  class="h-7 min-w-0 flex-1 rounded-control border border-border-strong bg-white px-2 font-mono text-[11.5px] text-ink"
                />
                <button
                  type="submit"
                  class="inline-flex h-7 shrink-0 cursor-pointer items-center rounded-control border border-pine-border bg-pine-bg px-2.5 text-[11.5px] font-semibold text-pine-fg hover:bg-pine hover:text-white"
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
        <h2 class="font-display text-[19px] font-semibold text-ink">Create blank manual skill</h2>
        <p class="mt-1 text-[13px] text-muted">
          Scaffolds a valid <span class="font-mono">SKILL.md</span>
          bundle directly without using an AI prompt.
        </p>

        <p
          :if={@error}
          role="alert"
          class="mt-3 border-l-[3px] border-l-error bg-error-bg px-3 py-2 text-[12.5px] text-error-fg"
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
              class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink"
            >
              Cancel
            </button>
            <button
              id="create-skill-submit-btn"
              type="submit"
              class="inline-flex h-8 cursor-pointer items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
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
          class="mt-3 border-l-[3px] border-l-error bg-error-bg px-3 py-2 text-[12.5px] text-error-fg"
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
              class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink"
            >
              Cancel
            </button>
            <button
              id="confirm-promote-btn"
              type="submit"
              class="inline-flex h-8 cursor-pointer items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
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
          class="mt-3 border-l-[3px] border-l-error bg-error-bg px-3 py-2 text-[12.5px] text-error-fg"
        >
          {@error}
        </p>

        <div class="mt-5 flex justify-end gap-2">
          <button
            type="button"
            phx-click="close_modal"
            class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink"
          >
            Cancel
          </button>
          <button
            id="confirm-delete-skill-btn"
            type="button"
            phx-click="confirm_delete_skill"
            class="inline-flex h-8 cursor-pointer items-center rounded-control bg-error px-3.5 text-[12.5px] font-semibold text-white"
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
