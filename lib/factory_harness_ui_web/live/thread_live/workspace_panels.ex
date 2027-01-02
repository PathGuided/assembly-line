defmodule FactoryHarnessUiWeb.ThreadLive.WorkspacePanels do
  @moduledoc false
  use FactoryHarnessUiWeb, :html

  alias Phoenix.LiveView.JS
  alias FactoryHarnessUiWeb.Markdown
  alias FactoryHarnessUiWeb.ThreadLive.FileReader

  def browser(assigns) do
    assigns =
      assigns
      |> assign(:busy, assigns.editing || !is_nil(assigns.generating))
      |> assign(:start_work_menu, Map.get(assigns, :start_work_menu, false))

    ~H"""
    <div
      id={@id}
      phx-hook="WorkspaceGuard"
      data-editing={to_string(@editing)}
      class="workspace-browser flex min-h-0 flex-1 flex-col bg-white text-sm text-ink"
    >
      <header class="shrink-0 border-b border-hairline bg-white">
        <div class="flex h-[52px] items-center justify-between gap-2 px-3 sm:gap-3 sm:px-5">
          <div class="flex min-w-0 flex-1 items-center gap-2">
            <button
              type="button"
              class="flex h-8 w-8 shrink-0 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-canvas hover:text-ink"
              title="Toggle explorer"
              aria-label="Toggle explorer"
              aria-expanded={to_string(!@collapsed)}
              phx-click="collapse"
              phx-target={@myself}
            >
              <.icon name="hero-bars-3" class="size-4" />
            </button>

            <button
              :if={@request.target}
              id="wb-back-to-search"
              type="button"
              phx-click="open_search"
              disabled={@busy}
              class="inline-flex h-8 shrink-0 cursor-pointer items-center gap-1 rounded-control border border-hairline-med bg-white px-2 text-[12px] font-semibold text-ink-2 transition-colors hover:bg-canvas disabled:opacity-50 sm:px-2.5"
              aria-label="Back to search"
            >
              <span aria-hidden="true">←</span>
              <span class="hidden sm:inline">Search</span>
            </button>

            <%= if @path do %>
              <h1
                title={@path}
                class="min-w-0 truncate font-mono text-[13px] font-semibold text-ink sm:text-[13.5px]"
              >
                <span class="sm:hidden">{Path.basename(@path)}</span>
                <span class="hidden sm:inline">{@path}</span>
              </h1>
            <% else %>
              <h1 class="truncate font-display text-[17px] font-semibold leading-tight tracking-[-0.015em] text-ink">
                {label(@mode)}
              </h1>
              <span class="hidden max-w-44 truncate text-[12.5px] text-muted lg:inline">
                / {@workspace.name}
              </span>
            <% end %>

            <span
              :if={@checkout}
              class="hidden shrink-0 items-center gap-1.5 rounded-pill bg-canvas px-2.5 py-0.5 font-mono text-[11px] font-medium text-muted xl:inline-flex"
              title={"#{@checkout.name} · #{@checkout.branch}"}
            >
              <span class="truncate max-w-[140px]">{@checkout.name}</span>
              <span aria-hidden="true">·</span>
              <span class="truncate max-w-[140px]">{@checkout.branch}</span>
            </span>
          </div>

          <div class="flex shrink-0 items-center gap-1.5">
            <%= if @path do %>
              <%= if @editing do %>
                <button
                  type="button"
                  phx-click="discard"
                  phx-target={@myself}
                  data-confirm="Discard your draft and reload from disk?"
                  class="inline-flex h-8 cursor-pointer items-center rounded-control border border-hairline-med bg-white px-2.5 text-[12px] font-semibold text-ink-2 hover:bg-canvas"
                >
                  <span class="md:hidden">Exit edit</span>
                  <span class="hidden md:inline">{if @conflict, do: "Reload disk", else: "Discard"}</span>
                </button>
                <button
                  id="file-save"
                  type="button"
                  data-reviewed={@conflict && @conflict.hash}
                  class="hidden h-8 cursor-pointer items-center rounded-control bg-cta px-3 text-[12px] font-semibold text-white hover:bg-cta-hover md:inline-flex"
                >
                  {if @conflict, do: "Replace disk file", else: "Save"}
                </button>
              <% else %>
                <button
                  :if={@mode == :files && @file && @file.kind == :text}
                  id="wb-edit-file-btn"
                  type="button"
                  phx-click="edit"
                  phx-target={@myself}
                  class="hidden h-8 cursor-pointer items-center gap-1.5 rounded-control border border-hairline-med bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-canvas md:inline-flex"
                >
                  <.icon name="hero-pencil-square" class="size-3.5" />
                  <span>Edit</span>
                </button>

                <div :if={@checkout && @file} class="relative">
                  <button
                    id="wb-start-work-toggle"
                    type="button"
                    phx-click="toggle_start_work_menu"
                    phx-target={@myself}
                    aria-expanded={to_string(@start_work_menu)}
                    aria-haspopup="menu"
                    class="inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-control bg-cta px-3 text-[12px] font-semibold text-white transition-colors hover:bg-cta-hover"
                  >
                    <span>Start work</span>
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
                      <path d="m4.5 6.5 3.5 3.5 3.5-3.5" />
                    </svg>
                  </button>

                  <div
                    :if={@start_work_menu}
                    id="wb-start-work-menu"
                    role="menu"
                    class="absolute right-0 top-9 z-30 w-[240px] rounded-panel border border-border-strong bg-white p-1.5 text-[12.5px] shadow-[0_12px_28px_rgba(19,32,48,0.16)]"
                  >
                    <button
                      :for={
                        {work_type, title, desc} <- [
                          {"spec", "New Spec from file", "Plan & build changes anchored here"},
                          {"research", "Start Research thread", "Investigate risks & tradeoffs"},
                          {"design", "Start Design thread", "Prototype UI grounded in this file"}
                        ]
                      }
                      type="button"
                      role="menuitem"
                      phx-click={
                        JS.push("close_start_work_menu", target: @myself)
                        |> JS.push("open_start_work_from_file",
                          value: %{
                            type: work_type,
                            checkout_id: @checkout.id,
                            hash: @file.hash,
                            path: @path,
                            lines: wb_lines(@line, @last)
                          }
                        )
                      }
                      class="flex w-full cursor-pointer flex-col rounded-control px-2.5 py-1.5 text-left hover:bg-pine-bg"
                    >
                      <span class="font-semibold text-ink">{title}</span>
                      <span class="text-[11px] text-muted">{desc}</span>
                    </button>
                  </div>
                </div>
              <% end %>
            <% end %>

            <button
              type="button"
              phx-click="close_search"
              disabled={@busy}
              aria-label="Close workspace view"
              title="Close"
              class="flex h-8 w-8 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-surface-2 hover:text-ink disabled:opacity-50"
            >
              <.icon name="hero-x-mark" class="size-4" />
            </button>
          </div>
        </div>

        <nav
          aria-label="Workspace views"
          class="flex h-[40px] items-center justify-between gap-3 border-t border-hairline bg-canvas/45 px-4 text-[12.5px] sm:px-5"
        >
          <div class="flex h-full min-w-0 items-stretch gap-5 overflow-x-auto">
            <button
              :for={mode <- [:files, :architecture, :changes]}
              type="button"
              phx-click={if mode != @mode, do: "open_workspace_view"}
              phx-value-view={mode}
              aria-current={@mode == mode && "page"}
              disabled={@busy && mode != @mode}
              class={[
                "relative flex h-full shrink-0 cursor-pointer items-center transition-colors disabled:opacity-50",
                @mode == mode && "font-semibold text-pine-fg",
                @mode != mode && "font-medium text-muted hover:text-ink"
              ]}
            >
              <span>{mode_tab_label(mode)}</span>
              <span
                :if={@mode == mode}
                class="absolute inset-x-0 bottom-0 h-[2px] bg-pine"
              />
            </button>
          </div>

          <div class="flex shrink-0 items-center gap-2">
            <button
              :if={@path && (@change || @entry)}
              type="button"
              phx-click="back"
              phx-target={@myself}
              disabled={@busy}
              class="inline-flex h-7 cursor-pointer items-center gap-1 rounded-control px-2 text-[12px] font-semibold text-pine-fg hover:bg-pine-bg disabled:opacity-50"
            >
              ← {if @change, do: "Diff", else: "Guide"}
            </button>
            <button
              type="button"
              phx-click="reload"
              phx-target={@myself}
              disabled={@busy || @loading != nil}
              aria-label="Refresh checkout"
              title="Refresh checkout"
              class="inline-flex h-7 cursor-pointer items-center gap-1 rounded-control px-2 text-[12px] font-medium text-ink-2 hover:bg-surface-2 hover:text-ink disabled:opacity-50"
            >
              <.icon name="hero-arrow-path" class="size-3.5" />
              <span class="hidden sm:inline">Refresh</span>
            </button>
          </div>
        </nav>
      </header>
      <div class="relative flex min-h-0 flex-1">
        <aside
          :if={!@collapsed}
          class={[
            "wb-panel flex min-h-0 shrink-0 flex-col border-r border-hairline bg-canvas",
            (@path || @entry || @change) && "wb-selected",
            @mode == :architecture && @guides == [] && "max-[660px]:h-auto max-[660px]:max-h-[42%]"
          ]}
          aria-label={label(@mode)}
        >
          <div :if={@checkouts != []} class="border-b border-hairline p-3">
            <form id="wb-checkout-form" phx-change="checkout" phx-target={@myself}>
              <label
                for="checkout"
                class="mb-1 flex items-center gap-2 text-xs font-medium text-muted"
              >
                {if @checkout && @checkout.run_id,
                  do: "Isolated run checkout",
                  else: "Workspace repository"}
              </label>
              <select
                id="checkout"
                name="checkout"
                class="w-full truncate rounded-control border border-border-strong bg-white px-2 py-1.5 font-semibold"
                disabled={@busy}
              >
                <option :if={!@checkout} value="">Select a repository</option>
                <option :for={c <- @checkouts} selected={@checkout == c} value={c.id}>
                  {c.name}
                </option>
              </select>
              <div :if={@checkout} class="mt-2 flex items-center gap-1.5 text-xs text-muted">
                <.icon name="hero-share" class="size-3.5 shrink-0" />
                <span class="truncate font-mono" title={@checkout.branch}>{@checkout.branch}</span>
              </div>
            </form>
          </div>
          <div
            :if={@status_error}
            class="border-b border-border border-l-[3px] border-l-waypoint bg-caution-bg/60 px-3 py-2 text-xs text-caution-fg"
          >
            Git status unavailable.
          </div>
          <%= cond do %>
            <% @loading -> %>
              <p role="status" class="p-4 text-muted">Loading repositories…</p>
            <% !@checkout -> %>
              <p class="p-4 text-muted">No checkout selected.</p>
            <% @mode == :files -> %>
              {files(assigns)}
            <% @mode == :changes -> %>
              {changes(assigns)}
            <% true -> %>
              {guides(assigns)}
          <% end %>
        </aside>
        <section class="flex min-h-0 min-w-0 flex-1 flex-col bg-white" aria-label="Details">
          <p
            :if={@error}
            role="alert"
            class="border-b border-border border-l-[3px] border-l-error bg-error-bg/70 px-4 py-2 text-[13px] font-medium text-error-fg"
          >
            {error(@error)}
          </p>
          <p
            :if={@note}
            role="status"
            class="border-b border-border border-l-[3px] border-l-pine bg-pine-bg/70 px-4 py-2 text-[13px] font-medium text-pine-fg"
          >
            {@note}
          </p>
          <details
            :if={@excerpt}
            class="max-h-48 overflow-auto border-b border-border bg-canvas px-4 py-2"
          >
            <summary class="cursor-pointer text-[12.5px] font-medium text-ink-2">
              Indexed excerpt
            </summary>
            <pre class="mt-1 font-mono text-xs text-ink">{@excerpt}</pre>
          </details>
          <%= cond do %>
            <% @path -> %>
              {reader(assigns)}
            <% @entry -> %>
              {guide(assigns)}
            <% @change -> %>
              {diff(assigns)}
            <% @loading -> %>
            <% @mode == :architecture && @checkout -> %>
              {architecture_state_panel(assigns)}
            <% @error -> %>
            <% true -> %>
              <div class="m-auto max-w-sm p-5 text-center">
                <.icon name={mode_icon(@mode)} class="mx-auto mb-3 size-8 text-muted" />
                <p class="font-display text-base font-semibold text-ink">{prompt(@mode)}</p>
                <p :if={@checkout} class="mt-1 break-words font-mono text-xs text-muted">
                  {@checkout.name} · {@checkout.branch}
                </p>
                <button :if={@collapsed} phx-click="collapse" phx-target={@myself} class="wb-btn mt-3">Show explorer</button>
              </div>
          <% end %>
        </section>
      </div>
    </div>
    """
  end

  defp files(assigns) do
    assigns = assign(assigns, :filtering, String.trim(assigns.filter) != "")

    ~H"""
    <form
      id="wb-filter-form"
      phx-change="filter"
      phx-submit="filter"
      phx-target={@myself}
      class="px-3 pt-3"
    >
      <input
        name="term"
        type="search"
        value={@filter}
        phx-debounce="160"
        disabled={@busy}
        class="h-8 w-full rounded-control border border-border-strong bg-white px-2.5 text-[13px]"
        placeholder="Find a file…"
        aria-label="Filter by filename"
        maxlength="500"
      />
    </form>
    <nav class="min-h-0 flex-1 overflow-auto p-2" aria-label="File tree">
      <%= if @filtering do %>
        <p :if={@matches == []} class="p-2 text-muted">
          {if @paths == :loading, do: "Finding files…", else: "No matching files."}
        </p>
        <button
          :for={path <- @matches}
          class="wb-row"
          aria-current={to_string(@path == path)}
          disabled={@busy}
          title={path}
          phx-click="read_file"
          phx-target={@myself}
          phx-value-path={path}
        >
          <.location path={path} status={@statuses[path]} />
        </button>
        <p :if={length(@matches) == 100} class="p-2 text-xs text-muted">
          Showing the first 100 matches.
        </p>
      <% else %>
        <p :if={@directories[""] == []} class="p-2 text-muted">No visible files.</p>
        <button
          :for={{depth, item} <- tree(@directories, "", 0)}
          class={["wb-row", tree_indent_class(depth)]}
          title={item.path}
          disabled={@busy}
          phx-click={if item.directory?, do: "folder", else: "read_file"}
          phx-value-path={item.path}
          phx-target={@myself}
          aria-current={to_string(@path == item.path)}
          aria-expanded={if item.directory?, do: to_string(Map.has_key?(@directories, item.path))}
        >
          <.icon name={file_icon(item, @directories)} class="size-4 shrink-0 text-muted" />
          <span class="truncate">{item.name}</span>
          <.badge :if={@statuses[item.path]} status={@statuses[item.path]} />
        </button>
      <% end %>
    </nav>
    """
  end

  defp tree(dirs, path, depth) do
    Enum.flat_map(dirs[path] || [], fn item ->
      [{depth, item} | if(item.directory?, do: tree(dirs, item.path, depth + 1), else: [])]
    end)
  end

  defp file_icon(%{directory?: true, path: path}, dirs),
    do: if(dirs[path], do: "hero-folder-open", else: "hero-folder")

  defp file_icon(_, _), do: "hero-document"

  defp badge(assigns) do
    ~H"""
    <span
      title={label(@status)}
      aria-label={label(@status)}
      class={[
        "ml-auto shrink-0 font-mono text-xs font-semibold",
        if(@status in [:deleted, :conflicted], do: "text-error-fg", else: "text-pine-fg")
      ]}
    >{if @status == :untracked, do: "?", else: String.first(label(@status))}</span>
    """
  end

  defp location(assigns) do
    ~H"""
    <span class="min-w-0">
      <span class="block truncate">{Path.basename(@path)}</span>
      <span :if={Path.dirname(@path) != "."} class="block truncate text-xs font-normal text-muted">{Path.dirname(
        @path
      )}</span>
    </span>
    <.badge :if={@status} status={@status} />
    """
  end

  defp changes(assigns) do
    ~H"""
    <nav aria-label="Git changes" class="min-h-0 flex-1 overflow-auto p-2">
      <p :if={!@status_error && @changes == []} class="p-2 text-muted">No visible changes.</p>
      <section :for={group <- [:staged, :unstaged, :untracked]}>
        <% items = Enum.filter(@changes, &(&1.group == group)) %>
        <h2
          :if={items != []}
          class="flex justify-between px-2 pb-1 pt-3 text-xs font-semibold text-muted"
        >
          {label(group)} <span>{length(items)}</span>
        </h2>
        <button
          :for={item <- items}
          class="wb-row"
          aria-current={to_string(@change == item)}
          title={item.path}
          phx-click="diff"
          phx-target={@myself}
          phx-value-group={group}
          phx-value-path={item.path}
        >
          <.location path={item.path} status={item.status} />
        </button>
      </section>
    </nav>
    """
  end

  defp diff(assigns) do
    ~H"""
    <header class="flex flex-wrap items-center gap-2 border-b border-hairline px-4 py-3">
      <span class="text-[12.5px] text-muted">{label(@change.group)} · {label(@change.status)}</span>
      <strong class="min-w-0 flex-1 break-words font-mono text-[13px] text-ink"><span :if={
        @change.old_path
      }><.breakable_path path={@change.old_path} /> → </span><.breakable_path path={@change.path} /></strong>
      <button
        :if={@change.status != :deleted}
        phx-click="working_file"
        phx-target={@myself}
        class="wb-btn"
      >Open current file</button>
    </header>
    <div
      id="wb-mobile-diff-notice"
      class="shrink-0 border-b border-hairline border-l-[3px] border-l-pine bg-canvas/70 px-4 py-2 text-[12px] text-ink-2 md:hidden"
    >
      Side-by-side diff editing is best on desktop — showing stacked readable diff below (scroll horizontally for long lines).
    </div>
    <p :if={@diff == ""} class="p-4 text-muted">No text differences.</p>
    <pre
      :if={@diff}
      class="min-h-0 min-w-0 w-full flex-1 overflow-auto py-3 font-mono text-[12.5px] leading-5"
    ><code class="block min-w-max"><span :for={line <- String.split(@diff,"\n")} class={["block min-h-5 px-4",line_class(line)]}>{line}</span></code></pre>
    """
  end

  defp breakable_path(assigns) do
    parts = String.split(assigns.path || "", "/")
    assigns = assign(assigns, :parts, parts)

    ~H"""
    <%= for {part, idx} <- Enum.with_index(@parts) do %>
      <span class="whitespace-nowrap">{part}{if idx < length(@parts) - 1, do: "/"}</span><wbr />
    <% end %>
    """
  end

  defp line_class("+" <> _), do: "bg-pine-bg text-pine-fg"
  defp line_class("-" <> _), do: "bg-error-bg text-error-fg"
  defp line_class("@@" <> _), do: "bg-surface text-muted"
  defp line_class(_), do: nil

  defp maintenance(assigns) do
    pub = assigns.maintenance && assigns.maintenance.publication
    state = assigns.maintenance && assigns.maintenance.state
    running? = analysis_running?(state)
    error? = match?({:error, _}, state)

    assigns =
      assigns
      |> assign(:pub, pub)
      |> assign(:mstate, state)
      |> assign(:running?, running?)
      |> assign(:error?, error?)

    ~H"""
    <section
      id="arch-sidebar-status"
      class={[
        "mx-1 mb-2 space-y-2 border-b border-hairline pb-3 pt-1 text-[12px] leading-[1.45]",
        @guides == [] && "max-[660px]:hidden"
      ]}
    >
      <div class="flex items-center justify-between gap-2">
        <span class="font-semibold text-ink">Architecture analysis</span>
        <span class={[
          "inline-flex items-center gap-1.5 font-medium",
          @maintenance.enabled && !@error? && "text-pine-fg",
          @error? && "text-error-fg",
          !@maintenance.enabled && "text-muted"
        ]}>
          <span
            aria-hidden="true"
            class={[
              "h-1.5 w-1.5 rounded-pill",
              @maintenance.enabled && !@error? && "bg-pine",
              @error? && "bg-error-fg",
              !@maintenance.enabled && "bg-muted/70"
            ]}
          ></span>
          {sidebar_analysis_status(@maintenance)}
        </span>
      </div>

      <div :if={@pub} class="space-y-0.5 text-[11.5px] text-muted">
        <div class="truncate font-mono" title={"#{@pub["branch"]} @ #{@pub["commit"]}"}>
          {@pub["branch"]} · {String.slice(@pub["commit"], 0, 9)} · {length(@guides)} {if length(
                                                                                            @guides
                                                                                          ) == 1,
                                                                                          do: "doc",
                                                                                          else: "docs"}
        </div>
        <div class="max-[660px]:hidden">
          Updated {format_published(@pub["published"])}
        </div>
      </div>

      <div
        :if={@search_index}
        class="flex items-center justify-between gap-2 text-[11.5px] text-muted"
      >
        <span>Search index</span>
        <%= if @search_index.status in [:off, :repo_excluded] do %>
          <button
            type="button"
            phx-click="open_search_settings"
            class="inline-flex min-h-[28px] cursor-pointer items-center rounded-control px-1.5 font-medium text-pine-fg hover:bg-pine-bg hover:underline"
          >
            {search_index_label(@search_index)} · Enable
          </button>
        <% else %>
          <span class={
            if @search_index.status == :ready, do: "font-medium text-pine-fg", else: "text-ink-2"
          }>
            {search_index_label(@search_index)}
          </span>
        <% end %>
      </div>

      <p
        :if={@maintenance.enabled && (@running? || @error?) && is_nil(@pub)}
        role="status"
        class="text-[11.5px] text-ink-2"
      >
        {activity(@mstate)}
      </p>

      <div :if={@pub && is_nil(@approval)} class="flex flex-wrap gap-1 pt-0.5">
        <%= if @maintenance.enabled do %>
          <button
            :if={@mstate != {:error, :scope_changed}}
            type="button"
            class="wb-btn"
            phx-target={@myself}
            phx-click="check_analysis"
          >Check now</button>
          <button
            type="button"
            class="wb-btn"
            phx-target={@myself}
            phx-click="stop_analysis"
          >Turn off</button>
        <% else %>
          <button
            type="button"
            class="wb-btn"
            phx-target={@myself}
            phx-click="review_analysis"
          >Enable updates</button>
        <% end %>
      </div>
    </section>
    """
  end

  defp analysis_running?(state),
    do: state in [:queued, :checking, :mapping] or match?({:analyzing, _, _}, state)

  defp sidebar_analysis_status(%{enabled: true, state: {:error, :scope_changed}}),
    do: "Needs review"

  defp sidebar_analysis_status(%{enabled: true, state: {:error, _}}), do: "Error"

  defp sidebar_analysis_status(%{enabled: true, state: state}) do
    if analysis_running?(state), do: "Analyzing", else: "On"
  end

  defp sidebar_analysis_status(%{enabled: false, publication: %{}}), do: "Saved locally"
  defp sidebar_analysis_status(_), do: "Off"

  defp search_index_label(%{status: :ready}), do: "Ready"
  defp search_index_label(%{status: :running}), do: "Indexing…"
  defp search_index_label(%{status: :keyword_only}), do: "Keywords ready"
  defp search_index_label(%{status: :queued}), do: "Queued"
  defp search_index_label(%{status: :paused}), do: "Paused"
  defp search_index_label(%{status: :error}), do: "Failed"
  defp search_index_label(%{status: :repo_excluded}), do: "Repo not selected"
  defp search_index_label(_), do: "Off"

  defp format_published(ts) when is_binary(ts) do
    (String.slice(ts, 0, 16) |> String.replace("T", " ")) <> " UTC"
  end

  defp format_published(_), do: ""

  defp activity(:queued), do: "Queued for analysis"
  defp activity(:checking), do: "Checking the default branch…"
  defp activity(:mapping), do: "Mapping source files to components…"
  defp activity({:analyzing, i, n}), do: "Generating guide #{i} of #{n}…"

  defp activity({:error, :scope_changed}),
    do: "Repository or model changed. Review before resuming."

  defp activity({:error, :no_sources}), do: "No eligible source files on the default branch yet."
  defp activity({:error, :too_large}), do: "This repository exceeds the analysis limits."
  defp activity({:error, reason}), do: error(reason)
  defp activity(_), do: "Up to date · checks every five minutes"

  defp guides(assigns) do
    term = String.trim(assigns[:guide_filter] || "") |> String.downcase()

    overview = Enum.find(assigns.guides, &(&1.id == "component:index"))

    components =
      assigns.guides
      |> Enum.reject(&(&1.id == "component:index"))
      |> Enum.filter(fn item ->
        term == "" or
          String.contains?(String.downcase(item.title || ""), term) or
          String.contains?(String.downcase(item[:file] || ""), term)
      end)

    assigns =
      assigns
      |> assign(:overview, overview)
      |> assign(:components, components)
      |> assign(:guide_term, term)

    ~H"""
    <nav aria-label="Architecture documents" class="min-h-0 flex-1 overflow-auto p-2">
      <%= if @maintenance do %>
        {maintenance(assigns)}
      <% else %>
        <div
          id="arch-sidebar-run-note"
          class="mx-1 mb-2 border-b border-hairline pb-3 pt-1 text-[12px] leading-[1.45] text-muted"
        >
          Architecture docs are generated from the main workspace repository.
        </div>
      <% end %>

      <%= if @guides == [] do %>
        <p
          id="arch-sidebar-empty"
          class="px-2 py-2 text-[12.5px] leading-[1.5] text-muted max-[660px]:hidden"
        >
          <%= cond do %>
            <% is_nil(@maintenance) -> %>
              Switch to a workspace repository to view or generate architecture docs.
            <% @maintenance.enabled && analysis_running?(@maintenance.state) -> %>
              Generating Markdown architecture files…
            <% @maintenance.enabled && match?({:error, _}, @maintenance.state) -> %>
              No Markdown guides generated yet. Review the error in the main panel.
            <% true -> %>
              No generated architecture docs yet. Enable analysis to generate Markdown guides.
          <% end %>
        </p>
      <% else %>
        <form
          :if={length(@guides) > 6}
          id="arch-guide-filter-form"
          phx-change="filter_guides"
          phx-submit="filter_guides"
          phx-target={@myself}
          class="mb-2 px-1"
        >
          <input
            name="term"
            type="search"
            value={@guide_filter}
            phx-debounce="120"
            disabled={@busy}
            placeholder="Filter architecture docs…"
            aria-label="Filter architecture documents"
            class="h-8 w-full rounded-control border border-hairline-med bg-white px-2.5 text-[12.5px] text-ink focus:border-pine focus:outline-none"
          />
        </form>

        <section :if={@overview && @guide_term == ""}>
          <h2 class="px-2 pb-1 pt-1 text-[11px] font-semibold uppercase tracking-[0.04em] text-muted">
            Overview
          </h2>
          <button
            id="arch-doc-index"
            type="button"
            class="wb-row items-start py-1.5"
            title={@overview[:file] || "index.md"}
            phx-click="guide"
            phx-value-id={@overview.id}
            phx-target={@myself}
            aria-current={to_string(@entry == @overview)}
            disabled={@busy}
          >
            <.icon name="hero-document-text" class="mt-0.5 size-4 shrink-0 text-pine-fg" />
            <span class="min-w-0 flex-1">
              <span class="block truncate text-[13px] font-medium text-ink">{@overview.title}</span>
              <span class="block truncate font-mono text-[11px] font-normal text-muted">
                {@overview[:file] || "index.md"}
              </span>
            </span>
          </button>
        </section>

        <section class="mt-1">
          <h2 class="flex items-center justify-between px-2 pb-1 pt-2 text-[11px] font-semibold uppercase tracking-[0.04em] text-muted">
            <span>Generated Markdown</span>
            <span class="font-mono tabular-nums">{length(@components)}</span>
          </h2>
          <p :if={@components == [] && @guide_term != ""} class="px-2 py-2 text-[12.5px] text-muted">
            No matching architecture docs.
          </p>
          <button
            :for={item <- @components}
            id={"arch-doc-#{item[:slug] || item.id}"}
            type="button"
            class="wb-row items-start py-1.5"
            title={item[:file] || item.title}
            phx-click="guide"
            phx-value-id={item.id}
            phx-target={@myself}
            aria-current={to_string(@entry == item)}
            disabled={@busy}
          >
            <.icon name="hero-document-text" class="mt-0.5 size-4 shrink-0 text-muted" />
            <span class="min-w-0 flex-1">
              <span class="block truncate text-[13px]">{item.title}</span>
              <span class="block truncate font-mono text-[11px] font-normal text-muted">
                {item[:file] || item.id}
                <span :if={(item[:file_count] || 0) > 0}>
                  · {item.file_count} {if item.file_count == 1, do: "file", else: "files"}
                </span>
              </span>
            </span>
          </button>
        </section>
      <% end %>
    </nav>
    """
  end

  defp architecture_state_panel(assigns) do
    m = assigns.maintenance
    state = m && m.state
    running? = analysis_running?(state)

    error_reason =
      case state do
        {:error, reason} -> reason
        _ -> nil
      end

    accounts_path =
      case assigns[:workspace] do
        %{id: id} when not is_nil(id) -> ~p"/accounts?workspace_id=#{id}"
        _ -> ~p"/accounts"
      end

    main_repo_checkout =
      if assigns.checkout && assigns.checkout.run_id do
        Enum.find(assigns.checkouts, &(is_nil(&1.run_id) and &1.repo == assigns.checkout.repo)) ||
          Enum.find(assigns.checkouts, &is_nil(&1.run_id))
      end

    assigns =
      assigns
      |> assign(:mstate, state)
      |> assign(:running?, running?)
      |> assign(:error_reason, error_reason)
      |> assign(:accounts_path, accounts_path)
      |> assign(:main_repo_checkout, main_repo_checkout)

    ~H"""
    <div id="arch-state-panel" class="min-h-0 flex-1 overflow-auto px-5 py-6 sm:px-8 sm:py-10">
      <div class="mx-auto max-w-2xl space-y-6">
        <%= cond do %>
          <% @checkout.run_id != nil -> %>
            <div id="arch-state-run-checkout" class="space-y-4">
              <div class="flex items-center gap-3">
                <div class="flex h-10 w-10 shrink-0 items-center justify-center rounded-control bg-canvas text-muted">
                  <.icon name="hero-book-open" class="size-5" />
                </div>
                <div class="min-w-0">
                  <h2 class="font-display text-[18px] font-semibold tracking-[-0.015em] text-ink">
                    Architecture docs live on the workspace repository
                  </h2>
                  <p class="mt-0.5 font-mono text-[12px] text-muted">
                    Viewing isolated run checkout · {@checkout.name}
                  </p>
                </div>
              </div>
              <p class="text-[14px] leading-[1.6] text-ink-2">
                Automatic architecture analysis tracks the default branch of your workspace repository and publishes generated Markdown guides there. Isolated build run checkouts aren’t analyzed separately.
              </p>
              <div :if={@main_repo_checkout} class="flex flex-wrap items-center gap-2 pt-1">
                <button
                  id="arch-switch-main-repo-btn"
                  type="button"
                  phx-click="switch_to_workspace_repo"
                  phx-target={@myself}
                  class="inline-flex min-h-[40px] cursor-pointer items-center gap-1.5 rounded-control bg-cta px-4 text-[13px] font-semibold text-white transition-colors hover:bg-cta-hover"
                >
                  Switch to {@main_repo_checkout.name}
                </button>
              </div>
            </div>
          <% @approval != nil -> %>
            {analysis_approval_card(assigns)}
          <% @maintenance && @maintenance.enabled && @running? -> %>
            <div id="arch-state-running" class="space-y-5">
              <div class="flex items-center gap-3">
                <div class="flex h-10 w-10 shrink-0 items-center justify-center rounded-control bg-pine-bg text-pine-fg">
                  <.icon name="hero-arrow-path" class="size-5 animate-spin" />
                </div>
                <div class="min-w-0">
                  <h2 class="font-display text-[18px] font-semibold tracking-[-0.015em] text-ink">
                    Analyzing {@checkout.name}…
                  </h2>
                  <p role="status" class="mt-0.5 text-[13.5px] text-ink-2">
                    {activity(@mstate)}
                  </p>
                </div>
              </div>

              <%= case @mstate do %>
                <% {:analyzing, i, n} when is_integer(i) and is_integer(n) and n > 0 -> %>
                  <div class="space-y-1.5">
                    <progress
                      id="arch-analysis-progress"
                      class="usage-meter usage-meter-ok h-2 w-full"
                      value={i}
                      max={n}
                      aria-label="Architecture analysis progress"
                    ></progress>
                    <div class="flex items-center justify-between font-mono text-[12px] text-muted">
                      <span>Component {i} of {n}</span>
                      <span>{round(i * 100 / n)}%</span>
                    </div>
                  </div>
                <% _ -> %>
                  <progress
                    id="arch-analysis-progress"
                    class="usage-meter usage-meter-ok h-2 w-full"
                    aria-label="Architecture analysis in progress"
                  ></progress>
              <% end %>

              <p class="text-[13.5px] leading-[1.55] text-muted">
                Generated Markdown files (<code class="font-mono text-[12.5px] text-ink-2">index.md</code>
                and <code class="font-mono text-[12.5px] text-ink-2">analysis/*.md</code>) will open automatically as soon as the first pass finishes.
              </p>

              <dl class="grid grid-cols-1 gap-3 border-y border-hairline py-4 text-[13px] sm:grid-cols-2">
                <div :if={match?({:ok, _}, @source_status)}>
                  <dt class="text-[11.5px] font-medium text-muted">Source</dt>
                  <dd class="mt-0.5 break-words font-mono text-[12.5px] text-ink">
                    {elem(@source_status, 1).label}
                  </dd>
                </div>
                <div :if={@arch_model}>
                  <dt class="text-[11.5px] font-medium text-muted">Utility model</dt>
                  <dd class="mt-0.5 break-words font-mono text-[12.5px] text-ink">{@arch_model}</dd>
                </div>
              </dl>

              <div class="flex flex-wrap items-center gap-2">
                <button
                  type="button"
                  phx-click="stop_analysis"
                  phx-target={@myself}
                  class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3.5 text-[13px] font-semibold text-ink-2 hover:bg-canvas"
                >
                  Turn off analysis
                </button>
              </div>
            </div>
          <% @maintenance && @maintenance.enabled && @error_reason != nil -> %>
            <div id="arch-state-error" class="space-y-5">
              <div class="space-y-2">
                <h2 class="font-display text-[18px] font-semibold tracking-[-0.015em] text-ink">
                  Architecture analysis couldn’t complete
                </h2>
                <p class="font-mono text-[12px] text-muted">
                  {@checkout.name} · {@checkout.branch}
                </p>
              </div>

              <div
                role="alert"
                class="border-l-[3px] border-l-error bg-error-bg/65 px-4 py-3 text-[13.5px] leading-[1.55] text-error-fg"
              >
                <p class="font-semibold">{activity(@mstate)}</p>
                <p :if={@error_reason == :missing_api_key} class="mt-1 text-ink-2">
                  Add a key for the workspace utility model (<span class="font-mono">{@arch_model}</span>) in Accounts &amp; Credentials, then retry.
                </p>
              </div>

              <div class="flex flex-wrap items-center gap-2">
                <%= cond do %>
                  <% @error_reason == :scope_changed -> %>
                    <button
                      id="arch-review-changes-btn"
                      type="button"
                      phx-click="review_analysis"
                      phx-target={@myself}
                      class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control bg-cta px-4 text-[13px] font-semibold text-white transition-colors hover:bg-cta-hover"
                    >
                      Review &amp; re-approve
                    </button>
                  <% @error_reason == :missing_api_key -> %>
                    <.link
                      id="arch-accounts-link"
                      patch={@accounts_path}
                      class="inline-flex min-h-[40px] items-center rounded-control bg-cta px-4 text-[13px] font-semibold text-white transition-colors hover:bg-cta-hover"
                    >
                      Open Accounts &amp; keys →
                    </.link>
                    <button
                      type="button"
                      phx-click="check_analysis"
                      phx-target={@myself}
                      class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3.5 text-[13px] font-semibold text-ink hover:bg-canvas"
                    >
                      Check again
                    </button>
                  <% true -> %>
                    <button
                      id="arch-retry-check-btn"
                      type="button"
                      phx-click="check_analysis"
                      phx-target={@myself}
                      class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control bg-cta px-4 text-[13px] font-semibold text-white transition-colors hover:bg-cta-hover"
                    >
                      Check again
                    </button>
                <% end %>
                <button
                  type="button"
                  phx-click="stop_analysis"
                  phx-target={@myself}
                  class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3.5 text-[13px] font-semibold text-ink-2 hover:bg-canvas"
                >
                  Turn off
                </button>
              </div>
            </div>
          <% true -> %>
            <div id="arch-state-off" class="space-y-5">
              <div class="flex items-start gap-3">
                <div class="flex h-10 w-10 shrink-0 items-center justify-center rounded-control bg-canvas text-muted">
                  <.icon name="hero-book-open" class="size-5" />
                </div>
                <div class="min-w-0">
                  <h2 class="font-display text-[19px] font-semibold tracking-[-0.015em] text-ink">
                    Architecture analysis is off for {@checkout.name}
                  </h2>
                  <p class="mt-1 text-[14px] leading-[1.6] text-ink-2">
                    No generated architecture documentation exists yet. Turn on automatic analysis to map committed source files on the default branch into a versioned collection of Markdown guides (<code class="font-mono text-[12.5px] text-ink">index.md</code>
                    and <code class="font-mono text-[12.5px] text-ink">analysis/&lt;component&gt;.md</code>) with clickable source citations.
                  </p>
                </div>
              </div>

              <%= case @source_status do %>
                <% {:error, reason} -> %>
                  <div
                    id="arch-prereq-notice"
                    role="status"
                    class="border-l-[3px] border-l-caution-fg bg-caution-bg/75 px-4 py-3 text-[13.5px] leading-[1.55] text-caution-fg"
                  >
                    <p class="font-semibold">Default branch required before analysis can start</p>
                    <p class="mt-1 text-ink-2">{error(reason)}</p>
                  </div>
                <% _ -> %>
              <% end %>

              <dl class="grid grid-cols-1 gap-3 border-y border-hairline py-4 text-[13px] sm:grid-cols-[minmax(0,1fr)_minmax(0,1.35fr)_minmax(0,1fr)]">
                <div>
                  <dt class="text-[11.5px] font-medium text-muted">Default source</dt>
                  <dd class="mt-0.5 break-words font-mono text-[12px] text-ink">
                    <%= case @source_status do %>
                      <% {:ok, %{label: lbl}} -> %>
                        {lbl}
                      <% _ -> %>
                        Not configured
                    <% end %>
                  </dd>
                </div>
                <div>
                  <dt class="text-[11.5px] font-medium text-muted">Utility model</dt>
                  <dd class="mt-0.5 break-words font-mono text-[12px] text-ink">
                    {@arch_model || "Default utility model"}
                  </dd>
                </div>
                <div>
                  <dt class="text-[11.5px] font-medium text-muted">Architecture search</dt>
                  <dd class="mt-0.5 flex flex-wrap items-center gap-1 text-[12.5px] text-ink">
                    <%= if @search_index && @search_index.status in [:off, :repo_excluded] do %>
                      <span>{search_index_label(@search_index)}</span>
                      <span aria-hidden="true" class="text-muted">·</span>
                      <button
                        type="button"
                        phx-click="open_search_settings"
                        class="inline-flex min-h-[32px] cursor-pointer items-center rounded-control px-1.5 font-medium text-pine-fg hover:bg-pine-bg hover:underline"
                      >
                        Search settings
                      </button>
                    <% else %>
                      <span>{search_index_label(@search_index)}</span>
                    <% end %>
                  </dd>
                </div>
              </dl>

              <div class="flex flex-wrap items-center gap-3">
                <button
                  :if={match?({:ok, _}, @source_status)}
                  id="arch-enable-btn"
                  type="button"
                  phx-click="review_analysis"
                  phx-target={@myself}
                  class="inline-flex min-h-[40px] cursor-pointer items-center gap-1.5 rounded-control bg-cta px-4 text-[13px] font-semibold text-white transition-colors hover:bg-cta-hover"
                >
                  Enable architecture analysis
                </button>
                <button
                  type="button"
                  phx-click="open_workspace_view"
                  phx-value-view="files"
                  class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3.5 text-[13px] font-semibold text-ink-2 hover:bg-canvas"
                >
                  Browse repository files
                </button>
              </div>
            </div>
        <% end %>
      </div>
    </div>
    """
  end

  defp analysis_approval_card(assigns) do
    ~H"""
    <section
      id="arch-approval-panel"
      aria-labelledby="arch-approval-heading"
      class="border-l-[3px] border-l-pine bg-canvas/75 px-5 py-4 text-[13.5px] leading-[1.55] text-ink"
    >
      <h3 id="arch-approval-heading" class="font-display text-[16px] font-semibold text-ink">
        Review automatic architecture analysis
      </h3>
      <p class="mt-1.5 text-ink-2">
        Send eligible committed source paths and up to 48 KB per file from
        <strong class="font-mono text-[12.5px] text-ink">{@approval.source}</strong>
        to <strong class="font-mono text-[12.5px] text-ink">{@approval.model}</strong>
        now and after future default-branch merges?
      </p>
      <ul class="mt-3 list-disc space-y-1 pl-5 text-[13px] text-ink-2">
        <li>
          Generates a local Markdown collection (<code class="font-mono text-[12px]">index.md</code>
          and <code class="font-mono text-[12px]">analysis/&lt;component&gt;.md</code>) with verified source citations.
        </li>
        <li>
          Ignores uncommitted local edits, <code class="font-mono text-[12px]">.gitignore</code>
          paths, binaries, and generated files.
        </li>
        <li>
          Checks every five minutes while PAL runs. Provider charges may apply. Generated guides stay readable locally if you turn updates off later.
        </li>
      </ul>
      <div class="mt-4 flex flex-wrap items-center gap-2">
        <button
          id="arch-start-analysis-btn"
          type="button"
          phx-click="start_analysis"
          phx-target={@myself}
          class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control bg-cta px-4 text-[13px] font-semibold text-white transition-colors hover:bg-cta-hover"
        >
          Enable analysis
        </button>
        <button
          id="arch-cancel-approval-btn"
          type="button"
          phx-click="dismiss_analysis"
          phx-target={@myself}
          class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3.5 text-[13px] font-semibold text-ink-2 hover:bg-canvas"
        >
          Cancel
        </button>
      </div>
    </section>
    """
  end

  defp guide(assigns) do
    m = assigns.maintenance
    mstate = m && m.state
    bg_running? = m && m.enabled && analysis_running?(mstate)
    bg_error? = m && m.enabled && match?({:error, _}, mstate)

    accounts_path =
      case assigns[:workspace] do
        %{id: id} when not is_nil(id) -> ~p"/accounts?workspace_id=#{id}"
        _ -> ~p"/accounts"
      end

    assigns =
      assigns
      |> assign(:mstate, mstate)
      |> assign(:bg_running?, bg_running?)
      |> assign(:bg_error?, bg_error?)
      |> assign(:accounts_path, accounts_path)

    ~H"""
    <article class="min-h-0 flex-1 overflow-auto px-5 py-6 sm:px-8">
      <div class="mx-auto max-w-4xl space-y-5">
        <div :if={@approval} class="mb-2">
          {analysis_approval_card(assigns)}
        </div>

        <div
          :if={@bg_running? && is_nil(@approval)}
          role="status"
          class="flex flex-wrap items-center justify-between gap-2 border-l-[3px] border-l-pine bg-pine-bg/55 px-4 py-2.5 text-[13px] text-pine-fg"
        >
          <span>Updating architecture guides from latest default branch — {activity(@mstate)}</span>
          <button
            type="button"
            phx-click="stop_analysis"
            phx-target={@myself}
            class="cursor-pointer font-semibold underline"
          >Turn off</button>
        </div>

        <div
          :if={@bg_error? && is_nil(@approval)}
          role="alert"
          class="flex flex-wrap items-center justify-between gap-3 border-l-[3px] border-l-caution-fg bg-caution-bg/85 px-4 py-2.5 text-[13px] text-ink"
        >
          <span class="min-w-0 flex-1">
            <strong class="font-semibold text-caution-fg">Showing last published guide:</strong>
            {activity(@mstate)}
          </span>
          <div class="flex shrink-0 items-center gap-2">
            <%= cond do %>
              <% @mstate == {:error, :scope_changed} -> %>
                <button
                  type="button"
                  phx-click="review_analysis"
                  phx-target={@myself}
                  class="inline-flex min-h-[34px] cursor-pointer items-center rounded-control bg-cta px-3 text-[12.5px] font-semibold text-white transition-colors hover:bg-cta-hover"
                >Review changes</button>
              <% @mstate == {:error, :missing_api_key} -> %>
                <.link
                  patch={@accounts_path}
                  class="inline-flex min-h-[34px] items-center rounded-control bg-cta px-3 text-[12.5px] font-semibold text-white transition-colors hover:bg-cta-hover"
                >
                  Open Accounts →
                </.link>
              <% true -> %>
                <button
                  type="button"
                  phx-click="check_analysis"
                  phx-target={@myself}
                  class="inline-flex min-h-[34px] cursor-pointer items-center rounded-control bg-cta px-3 text-[12.5px] font-semibold text-white transition-colors hover:bg-cta-hover"
                >Check again</button>
            <% end %>
          </div>
        </div>

        <header class="flex flex-wrap items-start justify-between gap-3 border-b border-hairline pb-4">
          <div class="min-w-0 flex-1 space-y-1">
            <div class="flex flex-wrap items-center gap-2">
              <h2 class="min-w-0 break-words font-display text-[20px] font-semibold tracking-[-0.015em] text-ink">
                {@entry.title}
              </h2>
              <span
                :if={(@guide && @guide[:file]) || @entry[:file]}
                class="rounded-badge bg-canvas px-2 py-0.5 font-mono text-[11.5px] font-medium text-ink-2"
              >
                {(@guide && @guide[:file]) || @entry[:file]}
              </span>
            </div>
            <div
              :if={@entry.status == :published && @guide}
              class="flex flex-wrap items-center gap-x-2 gap-y-0.5 text-[12.5px] text-muted"
            >
              <span>
                Analyzed <span class="font-mono text-ink-2">{@guide.revision["branch"]}</span>
                at
                <code class="font-mono text-ink-2">{String.slice(@guide.revision["commit"], 0, 9)}</code>
              </span>
              <span :if={@guide.revision["published"]} aria-hidden="true">·</span>
              <span :if={@guide.revision["published"]}>
                {format_published(@guide.revision["published"])}
              </span>
              <span
                :if={@entry.id != "component:index" && (@guide[:owned_files] || []) != []}
                aria-hidden="true"
              >·</span>
              <span :if={@entry.id != "component:index" && (@guide[:owned_files] || []) != []}>
                {length(@guide.owned_files)} source {if length(@guide.owned_files) == 1,
                  do: "file",
                  else: "files"}
              </span>
              <span :if={@maintenance && !@maintenance.enabled} aria-hidden="true">·</span>
              <span :if={@maintenance && !@maintenance.enabled} class="text-ink-2">
                Saved locally (automatic updates off)
              </span>
            </div>
          </div>

          <button :if={@entry.path} class="wb-btn" phx-click="working_doc" phx-target={@myself}>Open source</button>
          <button
            :if={
              Map.has_key?(@entry, :consent) && @entry.status != :current && !@review && !@generating
            }
            class="wb-primary"
            phx-click="review"
            phx-target={@myself}
          >{if @guide, do: "Refresh guide", else: "Generate guide"}</button>
        </header>

        <div :if={@entry.status == :published && @guide} class="space-y-3 text-[12.5px] text-muted">
          <p :if={@guide.trimmed > 0}>
            Analysis used the first 48 KB of {@guide.trimmed} large source {if @guide.trimmed == 1,
              do: "file",
              else: "files"}.
          </p>
          <div :if={@guide.dependencies != []} class="flex flex-wrap items-center gap-1.5">
            <span class="font-medium text-ink-2">Depends on:</span>
            <button
              :for={dep <- @guide.dependencies}
              type="button"
              phx-click="guide"
              phx-target={@myself}
              phx-value-id={dep.id}
              class="inline-flex h-7 cursor-pointer items-center rounded-control bg-canvas px-2.5 text-[12px] font-semibold text-pine-fg transition-colors hover:bg-pine-bg"
            >{dep.name} →</button>
          </div>
        </div>

        <section
          :if={@entry.id == "component:index" && @guide && (@guide[:components] || []) != []}
          id="arch-overview-components"
          aria-label="Generated component guides"
          class="space-y-2.5 border-b border-hairline pb-5"
        >
          <h3 class="text-[12px] font-semibold uppercase tracking-[0.04em] text-muted">
            Generated component guides ({length(@guide.components)})
          </h3>
          <div class="grid grid-cols-1 gap-2 sm:grid-cols-2">
            <button
              :for={comp <- @guide.components}
              type="button"
              phx-click="guide"
              phx-target={@myself}
              phx-value-id={comp.id}
              class="flex min-h-[52px] cursor-pointer flex-col items-start justify-center border border-hairline bg-canvas/55 px-3.5 py-2.5 text-left transition-colors hover:border-border-strong hover:bg-canvas"
            >
              <div class="flex w-full items-baseline justify-between gap-2">
                <span class="truncate text-[13.5px] font-semibold text-ink">{comp.name}</span>
                <span class="shrink-0 font-mono text-[11px] text-muted">
                  {comp.file_count} {if comp.file_count == 1, do: "file", else: "files"}
                </span>
              </div>
              <span class="mt-0.5 truncate font-mono text-[11.5px] text-pine-fg">{comp.file}</span>
              <span :if={comp.dependencies != []} class="mt-1 truncate text-[11.5px] text-muted">
                Depends on {Enum.join(comp.dependencies, ", ")}
              </span>
            </button>
          </div>
        </section>

        <div :if={@generating} role="status" class="text-muted">Generating guide…</div>
        <div
          :if={@review && !@entry.path}
          class="border-l-[3px] border-l-caution-fg bg-caution-bg p-4 text-caution-fg"
        >
          <h3 class="font-semibold">Send source excerpts to {@entry.model}?</h3>
          <p class="mt-1">{@entry.scope}</p>
          <ul class="my-2 space-y-1 font-mono text-xs">
            <li :for={path <- @entry.paths} class="break-all">{path}</li>
          </ul>
          <p class="mt-1">
            File paths and excerpts leave this checkout. Provider charges may apply. The guide is stored locally.
          </p>
          <div class="mt-3 flex flex-wrap gap-2">
            <button phx-click="generate" phx-target={@myself} class="wb-primary">Send and generate</button>
            <button phx-click="review" phx-target={@myself} class="wb-btn">Cancel</button>
          </div>
        </div>
        <p :if={@entry.status in [:changed, :failed] && @guide} class="text-caution-fg">
          Showing the last successful guide. Source references may have moved.
        </p>
        <p
          :if={!@guide && !@review && !@generating && Map.has_key?(@entry, :consent)}
          class="text-muted"
        >
          Generate a guide to see how this module works, where it starts and which files to read.
        </p>
        <%= if @guide do %>
          <div class="text-[14.5px] leading-[1.6] text-ink">
            <Markdown.markdown
              content={published_markdown_body(@entry, @guide)}
              breaks={false}
            />
          </div>
          <section :if={@guide.citations != []} class="border-t border-hairline pt-4">
            <h3 class="mb-2 text-[12px] font-semibold uppercase tracking-[0.04em] text-muted">
              Source citations ({length(@guide.citations)})
            </h3>
            <div class="space-y-0.5">
              <button
                :for={cite <- @guide.citations}
                type="button"
                class="wb-row font-mono text-[12.5px] text-pine-fg"
                disabled={@busy}
                phx-click="cite"
                phx-target={@myself}
                phx-value-path={cite.path}
                phx-value-line={cite.line}
              >
                <.icon name="hero-arrow-up-right" class="size-4 shrink-0" /><span class="break-all">{cite.path}:{cite.line}</span>
              </button>
            </div>
          </section>
        <% end %>
      </div>
    </article>
    """
  end

  defp reader(assigns) do
    ~H"""
    <%= if @conflict do %>
      <div class="hidden max-h-[38%] overflow-auto border-b border-hairline border-l-[3px] border-l-waypoint bg-caution-bg/75 text-caution-fg md:block">
        <p role="alert" class="sticky top-0 bg-caution-bg px-4 py-2 font-semibold">
          The file changed on disk. Review the external changes before saving.
        </p>
        <.comparison original={@file.content} disk={@conflict.content} />
      </div>
      <p
        role="alert"
        class="border-b border-hairline border-l-[3px] border-l-waypoint bg-caution-bg/75 px-4 py-2 text-[12.5px] font-medium text-caution-fg md:hidden"
      >
        This file changed on disk. Switch to desktop to review and merge conflicts.
      </p>
    <% end %>
    <FileReader.reader
      :if={@file}
      file={@file}
      path={@path}
      line={@line}
      last={@last}
      editing={@editing}
      draft={@draft}
      target={@myself}
      identity={@checkout.id}
      version={@version}
    />
    """
  end

  defp comparison(assigns) do
    disk = String.split(assigns.disk, "\n")
    original = String.split(assigns.original, "\n")
    pairs = Enum.zip(disk, original)
    first = Enum.find_index(pairs, fn {a, b} -> a != b end) || length(pairs)

    assigns =
      assign(assigns,
        start: first + 1,
        disk_lines: Enum.slice(disk, first, 20),
        original_lines: Enum.slice(original, first, 20)
      )

    ~H"""
    <p class="px-4 text-xs">First external change at line {@start} · up to 20 lines</p>
    <pre class="my-2 min-w-max bg-error-bg px-4 text-xs text-error-fg">Originally opened
    {Enum.join(@original_lines,"\n")}</pre>
    <pre class="min-w-max bg-pine-bg px-4 text-xs text-pine-fg">Now on disk
    {Enum.join(@disk_lines,"\n")}</pre>
    <details class="p-3">
      <summary class="cursor-pointer">Full file on disk</summary><pre class="text-xs">{@disk}</pre>
    </details>
    """
  end

  defp label(value), do: value |> to_string() |> String.replace("_", " ") |> String.capitalize()
  defp tree_indent_class(0), do: "pl-2"
  defp tree_indent_class(1), do: "pl-5"
  defp tree_indent_class(2), do: "pl-8"
  defp tree_indent_class(3), do: "pl-11"
  defp tree_indent_class(4), do: "pl-14"
  defp tree_indent_class(5), do: "pl-16"
  defp tree_indent_class(_), do: "pl-20"
  defp mode_tab_label(:files), do: "Files"
  defp mode_tab_label(:architecture), do: "Architecture"
  defp mode_tab_label(:changes), do: "Git Changes"

  defp wb_lines(line, last) when is_integer(line) and is_integer(last) and last > line,
    do: "#{line}-#{last}"

  defp wb_lines(line, _) when is_integer(line), do: "#{line}"
  defp wb_lines(_, _), do: ""

  defp published_markdown_body(%{status: :published, id: "component:index", title: title}, guide) do
    body = String.replace_prefix(guide.content, "# " <> title <> "\n\n", "")

    case guide[:revision] do
      %{"branch" => branch, "commit" => commit} when is_binary(branch) and is_binary(commit) ->
        String.replace_prefix(body, "#{branch} · #{commit}\n", "") |> String.trim_leading()

      _ ->
        body
    end
  end

  defp published_markdown_body(%{status: :published, title: title}, guide),
    do: String.replace_prefix(guide.content, "# " <> title <> "\n\n", "")

  defp published_markdown_body(_, guide), do: guide.content
  defp mode_icon(:files), do: "hero-folder-open"
  defp mode_icon(:architecture), do: "hero-book-open"
  defp mode_icon(:changes), do: "hero-document-duplicate"
  defp prompt(:files), do: "Choose a file to preview"
  defp prompt(:changes), do: "Select a change to see its diff"
  defp prompt(:architecture), do: "Select an architecture guide"

  defp error(:checkout_unavailable),
    do: "Checkout unavailable. Check the workspace repositories and refresh."

  defp error(:enoent), do: "This path no longer exists. Refresh to update the file list."
  defp error(:editing), do: "Save or discard your draft before leaving this file."
  defp error(:conflict), do: "The file was removed or replaced. Copy your draft before reloading."
  defp error(:eacces), do: "Permission denied. Check file permissions and try again."
  defp error(:invalid_content), do: "Save requires valid text up to 1 MiB."
  defp error(:scope_changed), do: "The module or model changed. Review the source scope again."
  defp error(:invalid_guide), do: "The response had no valid source references. Try again."
  defp error(:no_sources), do: "This module has no readable source excerpts."

  defp error(:provider_unavailable),
    do: "Generation failed. Check the utility model and try again."

  defp error(:missing_api_key), do: "Configure credentials for the workspace utility model first."
  defp error(:unsupported_origin), do: "Use a credential-free HTTPS or SSH origin."
  defp error(:no_default), do: "Configure an origin or create a local main or master branch."
  defp error(:remote), do: "Cannot reach origin. Check Git access. Will retry automatically."
  defp error(:snapshot), do: "Cannot read the default branch. Will retry automatically."
  defp error(:invalid_map), do: "The component map was incomplete. Check again to retry."
  defp error(:invalid_response), do: "The model returned invalid data. Check again to retry."
  defp error(:timeout), do: "The utility model timed out before finishing. Check again to retry."

  defp error(:analysis_failed),
    do: "Analysis failed. Check storage and repository access, then retry."

  defp error(:storage), do: "Could not save the guide locally."
  defp error(:too_large), do: "This selection exceeds the display limit."
  defp error(:change_unavailable), do: "The change is no longer available. Refresh Git status."
  defp error(_), do: "Unable to load or update this item. Check access and try again."
end
