defmodule FactoryHarnessUiWeb.ThreadLive.SearchComponents do
  @moduledoc """
  Search view markup for the thread sidebar shell.
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUiWeb.ThreadLive.{FileWork, Helpers}

  attr :scope, :string, default: "all"
  attr :preview, :map, default: nil
  attr :repository_notice, :atom, default: nil
  attr :settings, :boolean, default: false
  attr :workspace, :map, required: true
  attr :query, :string, required: true
  attr :results, :list, required: true
  attr :selected_index, :integer, default: 0
  attr :action_menu_open, :boolean, default: false
  attr :mode, :atom, required: true
  attr :loading, :boolean, default: false
  attr :loading_visible, :boolean, default: false
  attr :error, :any, default: nil
  attr :status, :any, default: nil
  attr :now, :any, default: nil

  def search_view(assigns) do
    now = assigns.now || DateTime.utc_now()
    trimmed_query = String.trim(assigns.query)
    notice = if assigns.scope not in ["files", "journeys"], do: model_notice_text(assigns.status)

    indexed_results = Enum.with_index(assigns.results)
    result_count = length(assigns.results)

    clamped_index =
      if result_count > 0 do
        min(max(assigns.selected_index || 0, 0), result_count - 1)
      else
        0
      end

    selected_result = Enum.at(assigns.results, clamped_index)

    grouped_results =
      [
        {"Code & Files", :code,
         Enum.filter(indexed_results, fn {r, _i} -> result_group(r) == :code end)},
        {"Journeys & Surfaces", :journeys,
         Enum.filter(indexed_results, fn {r, _i} -> result_group(r) == :journeys end)},
        {"Skills", :skills,
         Enum.filter(indexed_results, fn {r, _i} -> result_group(r) == :skills end)},
        {"Threads & Specs", :threads,
         Enum.filter(indexed_results, fn {r, _i} -> result_group(r) == :threads end)},
        {"Architecture Guides", :architecture,
         Enum.filter(indexed_results, fn {r, _i} -> result_group(r) == :architecture end)}
      ]
      |> Enum.reject(fn {_label, _key, items} -> items == [] end)

    has_start_work_cta? =
      selected_result != nil and FileWork.file_result?(selected_result) and
        is_nil(assigns.preview) and not assigns.loading and trimmed_query != ""

    assigns =
      assigns
      |> assign(:now, now)
      |> assign(:trimmed_query, trimmed_query)
      |> assign(:notice, notice)
      |> assign(:result_count, result_count)
      |> assign(:clamped_index, clamped_index)
      |> assign(:selected_result, selected_result)
      |> assign(:grouped_results, grouped_results)
      |> assign(:has_start_work_cta?, has_start_work_cta?)
      |> assign(:live_message, live_message(assigns, trimmed_query, notice))

    ~H"""
    <section
      id="search-view"
      aria-label="Search"
      class="flex min-h-0 flex-1 flex-col overflow-hidden bg-white"
    >
      <header class="shrink-0 border-b border-hairline bg-white">
        <div class="flex flex-wrap items-center justify-between gap-x-3 gap-y-2 px-4 py-2.5 sm:min-h-[52px] sm:flex-nowrap sm:px-5 sm:py-0">
          <h1 class="shrink-0 font-display text-[17px] font-semibold leading-tight tracking-[-0.015em] text-ink">
            Search
          </h1>

          <form
            id="search-form"
            phx-submit="search_submit"
            phx-change="search_query_change"
            class="order-3 flex w-full min-w-0 items-center gap-2 sm:order-none sm:max-w-[580px] sm:flex-1"
            role="search"
          >
            <div class="relative min-w-0 flex-1">
              <label for="search-input" class="sr-only">Search this workspace</label>
              <.icon
                name="hero-magnifying-glass"
                class="pointer-events-none absolute top-1/2 left-2.5 size-4 -translate-y-1/2 text-muted"
              />
              <input
                id="search-input"
                name="query"
                type="search"
                value={@query}
                autocomplete="off"
                autofocus
                phx-hook="SearchInput"
                placeholder={
                  if @scope == "files",
                    do: "Find a file by name or path…",
                    else: "Search code, files, specs, threads, or architecture…"
                }
                aria-describedby="search-limit-hint"
                class="h-9 w-full rounded-control border border-input-border bg-canvas/55 pr-3 pl-8 text-[13.5px] text-ink placeholder:text-muted focus:border-pine focus:bg-white focus:outline-none focus:ring-2 focus:ring-pine/15 sm:h-8"
              />
              <span id="search-limit-hint" class="sr-only">
                Up to 500 characters. Use the down arrow to browse results.
              </span>
            </div>
            <button
              type="submit"
              class={[
                "inline-flex h-9 shrink-0 cursor-pointer items-center rounded-control px-3.5 text-[12.5px] font-semibold transition-colors sm:h-8",
                @has_start_work_cta? &&
                  "border border-hairline-med bg-white text-ink hover:bg-canvas",
                not @has_start_work_cta? && "bg-cta text-white hover:bg-cta-hover"
              ]}
            >
              Search
            </button>
          </form>

          <div class="flex shrink-0 items-center gap-1.5 sm:gap-2">
            <span class="hidden truncate rounded-pill bg-canvas px-2 py-0.5 font-mono text-[11px] font-medium text-muted lg:inline">
              {@workspace.name}
            </span>
            <button
              type="button"
              phx-click="toggle_search_settings"
              aria-expanded={to_string(@settings)}
              class={[
                "inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-control border px-2.5 text-[12px] font-medium transition-colors",
                @settings && "border-pine-border bg-pine-bg font-semibold text-pine-fg",
                not @settings && "border-hairline-med bg-white text-ink-2 hover:bg-canvas"
              ]}
            >
              <.icon name="hero-adjustments-horizontal" class="size-3.5" />
              <span class="hidden sm:inline">Search settings</span>
              <span class="sm:hidden">Settings</span>
            </button>
            <button
              type="button"
              phx-click="close_search"
              aria-label="Close search"
              class="flex h-8 w-8 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-canvas hover:text-ink"
            >
              <span class="sr-only">Close search</span>
              <.icon name="hero-x-mark" class="size-4" />
            </button>
          </div>
        </div>

        <div class="flex h-[42px] items-center justify-between gap-3 border-t border-hairline bg-canvas/45 px-4 text-[12.5px] sm:h-[40px] sm:px-5">
          <div
            role="group"
            aria-label="Search scope"
            class="no-scrollbar flex h-full min-w-0 items-stretch gap-5 overflow-x-auto"
          >
            <button
              :for={label <- ~w(All Threads Specs Files Code Architecture Documents Journeys)}
              type="button"
              phx-click="search_scope"
              phx-value-scope={String.downcase(label)}
              aria-pressed={to_string(@scope == String.downcase(label))}
              class={[
                "relative flex h-full shrink-0 cursor-pointer items-center transition-colors",
                @scope == String.downcase(label) && "font-semibold text-pine-fg",
                @scope != String.downcase(label) && "font-medium text-muted hover:text-ink"
              ]}
            >
              <span>{label}</span>
              <span
                :if={@scope == String.downcase(label)}
                class="absolute inset-x-0 bottom-0 h-[2px] bg-pine"
              />
            </button>
          </div>

          <span
            :if={@result_count > 0 and is_nil(@preview)}
            id="search-result-count"
            class="hidden shrink-0 font-mono text-[11px] text-muted md:inline"
          >
            {result_count_label(@result_count)}
          </span>
        </div>
      </header>

      <div class="relative flex min-h-0 flex-1 overflow-hidden">
        <div class="flex min-h-0 min-w-0 flex-1 flex-col overflow-hidden">
          <div
            :if={@repository_notice}
            role="status"
            class="flex shrink-0 flex-wrap items-center justify-between gap-2 border-b border-hairline border-l-[3px] border-l-waypoint bg-caution-bg/60 px-4 py-2 text-[12.5px] text-ink-2 sm:px-5"
          >
            <span>{repository_notice(@repository_notice)}</span>
            <button
              :if={!@settings and @repository_notice not in [:threads_failed, :files_unavailable]}
              type="button"
              phx-click="toggle_search_settings"
              class="cursor-pointer font-semibold text-pine-fg hover:underline"
            >
              Search settings
            </button>
          </div>

          <div
            :if={@notice}
            id="search-model-notice"
            role="status"
            aria-live="polite"
            class="flex shrink-0 flex-wrap items-center gap-2 border-b border-hairline border-l-[3px] border-l-pine bg-canvas px-4 py-2 text-[12.5px] text-ink sm:px-5"
          >
            <span>{@notice}</span>
            <%= if @status && @status.model == :not_downloaded do %>
              <span class="font-mono text-[11.5px] text-muted">134 MB</span>
              <button
                type="button"
                phx-click="download_model"
                phx-disable-with="Starting…"
                class="inline-flex h-6 cursor-pointer items-center rounded-control border border-hairline-med bg-white px-2.5 text-[11.5px] font-semibold text-ink hover:bg-canvas disabled:opacity-60"
              >
                Download model
              </button>
            <% end %>
            <%= if @status && @status.model == :failed do %>
              <button
                type="button"
                phx-click="download_model"
                phx-disable-with="Retrying…"
                class="inline-flex h-6 cursor-pointer items-center rounded-control border border-hairline-med bg-white px-2.5 text-[11.5px] font-semibold text-ink hover:bg-canvas disabled:opacity-60"
              >
                Retry download
              </button>
            <% end %>
          </div>

          <div
            id="search-state"
            aria-busy={to_string(@loading)}
            class="flex min-h-0 flex-1 flex-col overflow-hidden"
          >
            <%= cond do %>
              <% @trimmed_query == "" -> %>
                <div class="flex min-h-0 flex-1 items-center justify-center p-8">
                  <div class="max-w-[540px] border-l-[3px] border-l-pine pl-5">
                    <h2 class="font-display text-[17px] font-semibold text-ink">
                      Search across {@workspace.name}
                    </h2>
                    <p id="search-prompt" class="mt-1.5 text-[13.5px] leading-[1.6] text-ink-2">
                      <%= if FactoryHarnessUi.LocalSearch.Settings.enabled?(@workspace) do %>
                        Type a phrase, filename, or symbol to inspect matching code, specs, threads, and architecture guides side-by-side—then read, edit, or launch a Spec, Research, or Design thread directly from any file.
                      <% else %>
                        Search thread titles, messages and spec files. Choose Files to find a path without indexing. Enable repository search to include code and documents.
                      <% end %>
                    </p>
                  </div>
                </div>
              <% String.length(@trimmed_query) > 500 -> %>
                <div class="p-6">
                  <p
                    id="search-too-long"
                    role="alert"
                    class="border-l-[3px] border-l-waypoint bg-caution-bg/65 px-4 py-2.5 text-[13px] text-ink"
                  >
                    Search queries are limited to 500 characters. Shorten this query to search.
                  </p>
                </div>
              <% @error != nil -> %>
                <div id="search-failed" class="flex flex-wrap items-center gap-3 p-6">
                  <p class="text-[14px] font-medium text-error-fg">Search failed</p>
                  <button
                    type="button"
                    phx-click="retry_search"
                    phx-disable-with="Retrying…"
                    class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface-2 disabled:opacity-60"
                  >
                    Retry search
                  </button>
                </div>
              <% @preview -> %>
                <div id="search-preview" class="min-h-0 flex-1 overflow-y-auto p-6">
                  <div class="flex flex-wrap items-center justify-between gap-2 pb-4">
                    <button
                      type="button"
                      phx-click="close_search_preview"
                      class="inline-flex cursor-pointer items-center gap-1 text-[13px] font-semibold text-pine-fg hover:underline"
                    >
                      ← Back to results
                    </button>
                  </div>
                  <p class="break-all font-mono text-[13.5px] font-semibold text-ink">
                    {location(@preview)}
                  </p>
                  <p class="my-1.5 text-[12.5px] text-muted">
                    Indexed excerpt · {@preview.revision} · Check the current file before editing.
                  </p>
                  <pre class="mt-3 overflow-x-auto border-l-[3px] border-l-pine bg-canvas/65 py-3 font-mono text-[12.5px] leading-[1.65] text-ink"><code><span :for={{line, n} <- Enum.with_index(String.split(@preview.excerpt, "\n"), @preview.start)} class="block px-3"><span class="mr-4 inline-block w-9 select-none text-right text-muted">{n}</span>{line}</span></code></pre>
                  <p :if={@preview.truncated} class="mt-2 text-[12.5px] text-muted">
                    This excerpt ends before the full match.
                  </p>
                </div>
              <% @loading and @results == [] and @loading_visible -> %>
                <div
                  id="search-loading"
                  class="flex items-center gap-2 p-6 text-[13.5px] text-ink-2"
                  role="status"
                >
                  <span class="inline-block h-4 w-4 animate-spin rounded-full border-2 border-border-strong border-t-pine"></span>
                  <span>Searching…</span>
                </div>
              <% @loading and @results == [] -> %>
                <div id="search-loading-placeholder" aria-hidden="true" class="h-4"></div>
              <% @results == [] and @repository_notice in [:pending, :disabled, :unavailable] -> %>
                <div class="p-6">
                  <p :if={@scope == "all"} class="text-[13.5px] text-muted">
                    No matches in the available sources.
                  </p>
                </div>
              <% @scope != "files" and @results == [] and @status && @status.indexing -> %>
                <div class="p-6">
                  <p id="search-no-matches-indexing" class="text-[13.5px] text-ink-2">
                    No matches yet. Indexing is still running.
                  </p>
                </div>
              <% @results == [] -> %>
                <div id="search-no-matches" class="flex flex-wrap items-center gap-3 p-6">
                  <p class="text-[13.5px] text-ink-2">
                    No matches for '{@trimmed_query}'
                  </p>
                  <button
                    type="button"
                    phx-click="clear_search"
                    class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface-2"
                  >
                    Clear search
                  </button>
                </div>
              <% true -> %>
                <div
                  :if={@loading}
                  class="flex shrink-0 items-center gap-2 border-b border-hairline bg-canvas/45 px-4 py-1.5 text-[12px] text-ink-2 sm:px-5"
                  role="status"
                >
                  <span class="inline-block h-3 w-3 animate-spin rounded-full border-2 border-border-strong border-t-pine"></span>
                  <span>Updating results…</span>
                </div>

                <div class="flex min-h-0 flex-1 flex-col overflow-hidden lg:flex-row">
                  <div class="flex max-h-[44%] min-h-0 w-full shrink-0 flex-col overflow-y-auto border-b border-hairline bg-white lg:max-h-none lg:w-[390px] lg:border-r lg:border-b-0 xl:w-[410px]">
                    <.grouped_result_list
                      grouped_results={@grouped_results}
                      selected_index={@clamped_index}
                      now={@now}
                      query={@trimmed_query}
                    />
                  </div>

                  <section
                    :if={@selected_result != nil}
                    id="search-live-preview"
                    aria-label="Selected result preview and actions"
                    class="flex min-h-0 min-w-0 flex-1 flex-col bg-white"
                  >
                    <.live_result_preview
                      result={@selected_result}
                      index={@clamped_index}
                      total={@result_count}
                      query={@trimmed_query}
                      now={@now}
                      action_menu_open={@action_menu_open}
                    />
                  </section>
                </div>
            <% end %>
          </div>

          <div
            id="search-live-region"
            class="sr-only"
            role="status"
            aria-live="polite"
            aria-atomic="true"
          >
            {@live_message}
          </div>
        </div>

        <.live_component
          :if={@settings}
          module={FactoryHarnessUiWeb.ThreadLive.SearchSettings}
          id={"search-settings-#{@workspace.id}"}
          workspace={@workspace}
          now={@now}
          model={@status && @status.model}
        />
      </div>
    </section>
    """
  end

  attr :grouped_results, :list, required: true
  attr :selected_index, :integer, required: true
  attr :now, :any, required: true
  attr :query, :string, required: true

  defp grouped_result_list(assigns) do
    assigns = assign(assigns, :pattern, Regex.compile!(Regex.escape(assigns.query), "iu"))

    ~H"""
    <ol id="search-results" class="min-h-0 flex-1">
      <li :for={{group_label, group_key, items} <- @grouped_results} class="list-none">
        <div class="border-b border-hairline bg-canvas/55 px-4 py-1.5 text-[11px] font-semibold uppercase tracking-wide text-muted">
          {group_label} · {length(items)}
        </div>
        <div class="divide-y divide-hairline border-b border-hairline">
          <div
            :for={{result, index} <- items}
            class={[
              "group relative flex items-stretch border-l-[3px] transition-colors",
              @selected_index == index && active_rail_class(group_key),
              @selected_index != index && "border-l-transparent hover:bg-canvas/75"
            ]}
          >
            <button
              type="button"
              phx-click="open_search_result"
              phx-value-index={index}
              class="min-w-0 flex-1 cursor-pointer px-4 py-3 text-left focus:bg-canvas/75 focus:outline-none"
            >
              <span class="flex items-center justify-between gap-2 text-[11.5px]">
                <span class="flex min-w-0 items-center gap-1.5">
                  <span class={[
                    "shrink-0 rounded-badge px-1.5 py-0.5 text-[10.5px] font-semibold",
                    group_key == :code && "bg-pine-bg text-pine-fg",
                    group_key == :journeys && "bg-pine-bg text-pine-fg",
                    group_key == :skills && "bg-pine-bg text-pine-fg",
                    group_key == :architecture && "bg-caution-bg text-caution-fg",
                    group_key == :threads && "bg-surface-2 text-ink-2"
                  ]}>
                    {source_label(result)}
                  </span>
                  <span
                    :if={meta = primary_meta(result)}
                    class="truncate font-mono text-[11px] text-muted"
                    title={meta}
                  >
                    {meta}
                  </span>
                </span>
                <span class="shrink-0 font-mono text-[11px] text-muted">
                  {secondary_meta(result, @now)}
                </span>
              </span>

              <span class="mt-1 block truncate text-[13.5px] font-semibold text-ink">
                {result[:title] || result.thread_title}
              </span>
              <span class="mt-0.5 line-clamp-2 text-[12.5px] leading-[1.45] break-words text-ink-2">
                {excerpt(result, @pattern)}
              </span>
            </button>

            <div class="flex shrink-0 items-center pr-2.5">
              <button
                id={"search-peek-#{index}"}
                type="button"
                phx-click="select_search_result"
                phx-value-index={index}
                aria-label={"Preview result #{index + 1}"}
                aria-pressed={to_string(@selected_index == index)}
                class={[
                  "inline-flex h-7 cursor-pointer items-center rounded-control px-2 text-[11.5px] font-medium transition-colors",
                  @selected_index == index && "bg-pine-bg font-semibold text-pine-fg",
                  @selected_index != index &&
                    "text-muted hover:bg-canvas hover:text-ink lg:opacity-0 lg:group-hover:opacity-100 lg:focus:opacity-100"
                ]}
              >
                {if @selected_index == index, do: "Viewing", else: "Peek"}
              </button>
            </div>
          </div>
        </div>
      </li>
    </ol>
    """
  end

  attr :result, :map, required: true
  attr :index, :integer, required: true
  attr :total, :integer, required: true
  attr :query, :string, required: true
  attr :now, :any, required: true
  attr :action_menu_open, :boolean, default: false

  defp live_result_preview(assigns) do
    pattern = Regex.compile!(Regex.escape(assigns.query), "iu")
    file_result? = FileWork.file_result?(assigns.result)
    lines_label = result_lines_label(assigns.result)

    assigns =
      assigns
      |> assign(:pattern, pattern)
      |> assign(:file_result?, file_result?)
      |> assign(:lines_label, lines_label)

    ~H"""
    <div class="shrink-0 space-y-2 border-b border-hairline bg-canvas/35 px-4 py-3 sm:px-5">
      <div class="flex items-center justify-between gap-2 sm:gap-3">
        <div class="flex min-w-0 flex-1 items-center gap-2">
          <span
            title={preview_heading(@result)}
            class="truncate font-mono text-[13px] font-semibold text-ink"
          >
            {preview_heading(@result)}
          </span>
          <span
            :if={@lines_label}
            class="shrink-0 rounded-pill bg-white px-2 py-0.5 font-mono text-[11px] text-muted ring-1 ring-hairline-med"
          >
            lines {@lines_label}
          </span>
        </div>

        <div
          :if={@total > 1}
          class="inline-flex shrink-0 items-center rounded-control border border-hairline-med bg-white p-0.5 text-[11.5px]"
        >
          <button
            type="button"
            phx-click="select_search_result"
            phx-value-index={max(@index - 1, 0)}
            disabled={@index == 0}
            class="h-6 cursor-pointer rounded px-2 font-medium text-ink-2 hover:bg-canvas disabled:opacity-40"
          >
            Prev
          </button>
          <span class="px-1.5 font-mono text-[11px] text-muted tabular-nums">
            {@index + 1}/{@total}
          </span>
          <button
            type="button"
            phx-click="select_search_result"
            phx-value-index={min(@index + 1, @total - 1)}
            disabled={@index >= @total - 1}
            class="h-6 cursor-pointer rounded px-2 font-medium text-ink-2 hover:bg-canvas disabled:opacity-40"
          >
            Next
          </button>
        </div>
      </div>

      <div class="flex flex-wrap items-center justify-between gap-2">
        <div class="flex items-center gap-2 text-[12px] text-muted">
          <span>{source_label(@result)}</span>
          <span :if={@result[:match]}>· {match_label(@result.match)}</span>
          <span :if={secondary_meta(@result, @now) != ""}>· {secondary_meta(@result, @now)}</span>
        </div>

        <div class="flex shrink-0 flex-wrap items-center gap-1.5">
          <button
            id="search-preview-open-btn"
            type="button"
            phx-click="open_search_result"
            phx-value-index={@index}
            class="inline-flex min-h-[36px] cursor-pointer items-center gap-1.5 rounded-control border border-hairline-med bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-canvas md:h-8 md:min-h-0"
          >
            <span>{if @file_result?, do: "Open file", else: "Open #{source_label(@result)}"}</span>
          </button>

          <button
            :if={@file_result?}
            id="search-preview-edit-btn"
            type="button"
            phx-click="edit_search_result"
            phx-value-index={@index}
            class="hidden h-8 cursor-pointer items-center gap-1.5 rounded-control border border-hairline-med bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-canvas md:inline-flex"
          >
            <.icon name="hero-pencil-square" class="size-3.5" />
            <span>Edit</span>
          </button>

          <.start_work_trigger_button
            :if={@file_result?}
            index={@index}
            menu_open={@action_menu_open}
          />
        </div>
      </div>
    </div>

    <div class="min-h-0 flex-1 overflow-y-auto p-4 sm:p-5">
      <%= cond do %>
        <% @result.source == :repository and is_binary(@result[:excerpt]) -> %>
          <% start_n = @result[:start] || 1 %>
          <pre class="overflow-x-auto border-l-[3px] border-l-pine bg-canvas/55 py-3 font-mono text-[12.5px] leading-[1.65] text-ink"><code><span :for={{line, n} <- Enum.with_index(String.split(@result.excerpt, "\n"), start_n)} class="flex pl-3 pr-5"><span class="mr-4 w-9 shrink-0 select-none text-right text-muted">{n}</span><span class="whitespace-pre">{highlight_text(line, @pattern)}</span></span></code></pre>
        <% @result.source == :filename -> %>
          <div class="border-l-[3px] border-l-pine bg-canvas/55 px-4 py-3">
            <div class="break-all font-mono text-[13px] font-semibold text-ink">
              {@result.repo} / {@result.path}
            </div>
            <p class="mt-1 text-[13px] leading-[1.55] text-ink-2">
              Matched workspace file path. Open it to inspect, or choose
              <strong class="font-semibold text-ink">Start work</strong>
              to anchor a new Spec, Research, or Design thread to this file.
            </p>
          </div>
        <% true -> %>
          <div class="max-w-[74ch] border-l-[3px] border-l-border-strong pl-4">
            <h3 class="font-display text-[15.5px] font-semibold text-ink">
              {@result[:title] || @result[:thread_title]}
            </h3>
            <p class="mt-2 whitespace-pre-wrap text-[13.5px] leading-[1.6] text-ink-2">
              {highlight_text(@result[:excerpt] || "", @pattern)}
            </p>
          </div>
      <% end %>

      <div :if={@file_result?} class="mt-4 border-t border-hairline pt-3 text-[12px] text-muted">
        Use <strong class="font-semibold text-ink-2">Start work</strong>
        to launch a new Spec, Research, or Design thread pre-anchored to this context.
        <span class="block pt-1 md:hidden">
          Side-by-side code editing is best on desktop.
        </span>
      </div>
    </div>
    """
  end

  attr :index, :integer, required: true
  attr :menu_open, :boolean, default: false

  defp start_work_trigger_button(assigns) do
    ~H"""
    <div class="relative">
      <button
        id="search-start-work-toggle"
        type="button"
        phx-click="toggle_search_action_menu"
        aria-expanded={to_string(@menu_open)}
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
        :if={@menu_open}
        id="search-start-work-menu"
        role="menu"
        class="absolute right-0 top-9 z-30 w-[240px] rounded-panel border border-border-strong bg-white p-1.5 text-[12.5px] shadow-[0_12px_28px_rgba(19,32,48,0.16)]"
      >
        <button
          type="button"
          role="menuitem"
          phx-click="open_start_work_from_file"
          phx-value-type="spec"
          phx-value-index={@index}
          class="flex w-full cursor-pointer flex-col rounded-control px-2.5 py-1.5 text-left hover:bg-pine-bg"
        >
          <span class="font-semibold text-ink">New Spec from file</span>
          <span class="text-[11px] text-muted">Plan &amp; build changes anchored here</span>
        </button>
        <button
          type="button"
          role="menuitem"
          phx-click="open_start_work_from_file"
          phx-value-type="research"
          phx-value-index={@index}
          class="flex w-full cursor-pointer flex-col rounded-control px-2.5 py-1.5 text-left hover:bg-pine-bg"
        >
          <span class="font-semibold text-ink">Start Research thread</span>
          <span class="text-[11px] text-muted">Investigate risks &amp; tradeoffs</span>
        </button>
        <button
          type="button"
          role="menuitem"
          phx-click="open_start_work_from_file"
          phx-value-type="design"
          phx-value-index={@index}
          class="flex w-full cursor-pointer flex-col rounded-control px-2.5 py-1.5 text-left hover:bg-pine-bg"
        >
          <span class="font-semibold text-ink">Start Design thread</span>
          <span class="text-[11px] text-muted">Prototype UI grounded in this file</span>
        </button>
      </div>
    </div>
    """
  end

  attr :modal, :map, required: true
  attr :workspace, :map, required: true

  def start_work_from_file_modal(assigns) do
    types = [
      {"spec", "Spec", "Plan & implement changes anchored here"},
      {"research", "Research", "Investigate behavior, risks & options"},
      {"design", "Design", "Prototype UI states grounded in this file"}
    ]

    assigns = assign(assigns, :types, types)

    ~H"""
    <div
      id="start-work-from-file-modal"
      role="dialog"
      aria-modal="true"
      aria-labelledby="start-work-modal-title"
      class="fixed inset-0 z-50 flex items-center justify-center bg-dark/30 p-4 backdrop-blur-[2px]"
    >
      <div class="w-full max-w-[560px] overflow-hidden rounded-panel border border-border-strong bg-white shadow-[0_20px_50px_rgba(19,32,48,0.22)]">
        <div class="flex h-[52px] items-center justify-between border-b border-border px-5">
          <h2 id="start-work-modal-title" class="font-display text-[16px] font-semibold text-ink">
            Start work from file
          </h2>
          <button
            type="button"
            phx-click="close_start_work_modal"
            aria-label="Close modal"
            class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-surface-2 hover:text-ink"
          >
            <.icon name="hero-x-mark" class="size-4" />
          </button>
        </div>

        <form
          id="start-work-from-file-form"
          phx-change="change_file_work"
          phx-submit="create_work_from_file"
        >
          <div class="space-y-4 p-5 text-[13px]">
            <div class="border-l-[3px] border-l-pine bg-pine-bg/45 px-3.5 py-2.5">
              <div class="text-[11px] font-semibold uppercase tracking-wide text-pine-fg">
                Anchored source context
              </div>
              <div class="mt-0.5 break-all font-mono text-[12px] font-semibold text-ink">
                {if @modal.repo != "", do: "#{@modal.repo} / ", else: ""}{@modal.path}{if @modal.lines !=
                                                                                            "",
                                                                                          do:
                                                                                            ":#{@modal.lines}",
                                                                                          else: ""}
              </div>
            </div>

            <div>
              <div class="mb-1.5 text-[12px] font-semibold text-ink">Choose thread type</div>
              <div class="grid gap-2 sm:grid-cols-3">
                <button
                  :for={{id, label, desc} <- @types}
                  id={"start-work-type-#{id}"}
                  type="button"
                  phx-click="set_start_work_type"
                  phx-value-type={id}
                  aria-pressed={to_string(@modal.type == id)}
                  class={[
                    "cursor-pointer rounded-control border p-2.5 text-left transition-colors",
                    @modal.type == id &&
                      "border-pine-border bg-pine-bg text-pine-fg ring-2 ring-pine/15",
                    @modal.type != id && "border-border bg-white text-ink-2 hover:bg-canvas"
                  ]}
                >
                  <div class="font-display text-[13.5px] font-semibold">{label}</div>
                  <div class="mt-0.5 text-[11px] leading-[1.35] opacity-80">{desc}</div>
                </button>
              </div>
            </div>

            <div>
              <label for="start-work-title" class="block text-[12px] font-semibold text-ink">
                Thread title
              </label>
              <input
                id="start-work-title"
                type="text"
                name="work[title]"
                value={@modal.title}
                required
                class="mt-1 h-9 w-full rounded-control border border-border-strong bg-white px-3 text-[13px] text-ink focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
              />
            </div>

            <div>
              <label for="start-work-prompt" class="block text-[12px] font-semibold text-ink">
                Initial context prompt
              </label>
              <textarea
                id="start-work-prompt"
                name="work[prompt]"
                rows="3"
                class="mt-1 w-full rounded-control border border-border-strong bg-white p-2.5 text-[12.5px] leading-[1.5] text-ink focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
              >{@modal.prompt}</textarea>
            </div>

            <p
              :if={@modal.error}
              role="alert"
              class="border-l-[3px] border-l-error bg-error-bg px-3 py-2 text-[12.5px] font-medium text-error-fg"
            >
              {@modal.error}
            </p>
          </div>

          <div class="flex items-center justify-between border-t border-border bg-canvas/65 px-5 py-3">
            <span class="truncate font-mono text-[11.5px] text-muted">
              Repo: {if @modal.repo != "",
                do: @modal.repo,
                else: Helpers.repo_basename(@modal.repo_path)}
            </span>
            <div class="flex shrink-0 items-center gap-2">
              <button
                type="button"
                phx-click="close_start_work_modal"
                class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border bg-white px-3 text-[12.5px] font-medium text-ink-2 hover:bg-surface-2"
              >
                Cancel
              </button>
              <button
                id="start-work-submit-btn"
                type="submit"
                phx-disable-with="Creating…"
                class="inline-flex h-8 cursor-pointer items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white transition-colors hover:bg-cta-hover disabled:opacity-60"
              >
                Create {@modal.type} thread →
              </button>
            </div>
          </div>
        </form>
      </div>
    </div>
    """
  end

  # Use one order for displayed rows, selection, arrow actions and file targets.
  def display_order(results) do
    Enum.sort_by(results, fn result ->
      case result_group(result) do
        :code -> 0
        :journeys -> 1
        :skills -> 2
        :threads -> 3
        :architecture -> 4
      end
    end)
  end

  defp result_group(%{source: source}) when source in [:journey, :qa], do: :journeys
  defp result_group(%{source: :skill}), do: :skills
  defp result_group(%{source: :guide}), do: :architecture
  defp result_group(%{source: :repository, label: "Architecture"}), do: :architecture
  defp result_group(%{source: source}) when source in [:repository, :filename], do: :code
  defp result_group(_), do: :threads

  defp active_rail_class(:code), do: "border-l-pine bg-pine-bg/40"
  defp active_rail_class(:journeys), do: "border-l-pine bg-pine-bg/40"
  defp active_rail_class(:skills), do: "border-l-pine bg-pine-bg/40"
  defp active_rail_class(:architecture), do: "border-l-waypoint bg-caution-bg/35"
  defp active_rail_class(_), do: "border-l-border-strong bg-canvas"

  defp primary_meta(%{source: source} = r) when source in [:journey, :skill],
    do: r[:badge] || r[:repo]

  defp primary_meta(%{source: source} = r) when source in [:guide, :filename, :qa], do: r.repo
  defp primary_meta(%{source: :repository} = r), do: location(r)
  defp primary_meta(%{source: :file, filename: f}), do: f
  defp primary_meta(_), do: nil

  defp secondary_meta(%{source: :guide, status: status}, _now),
    do: status |> to_string() |> String.capitalize()

  defp secondary_meta(%{source: :repository} = r, _now) do
    if r.freshness in ["stale", "partial"], do: r.freshness, else: r.revision
  end

  defp secondary_meta(%{updated_at: ts}, now) when not is_nil(ts),
    do: Helpers.relative_time(ts, now)

  defp secondary_meta(%{match: match}, _now), do: match_label(match)
  defp secondary_meta(_, _), do: ""

  defp preview_heading(%{source: :repository} = r), do: location(r)
  defp preview_heading(%{source: :filename} = r), do: "#{r.repo} / #{r.path}"
  defp preview_heading(%{source: :file, filename: f} = r), do: "#{r[:thread_title]} · #{f}"
  defp preview_heading(r), do: r[:title] || r[:thread_title] || "Result"

  defp result_lines_label(%{start: s, last: l}) when is_integer(s) and is_integer(l),
    do: "#{s}–#{l}"

  defp result_lines_label(%{start: s}) when is_integer(s), do: Integer.to_string(s)
  defp result_lines_label(_), do: nil

  defp excerpt(%{source: :repository} = result, pattern),
    do: highlight_text(result.excerpt, pattern)

  defp excerpt(result, _pattern), do: result.excerpt

  defp highlight_text(text, pattern) when is_binary(text) do
    Regex.split(pattern, text, include_captures: true)
    |> Enum.with_index(fn part, index ->
      if rem(index, 2) == 1 do
        assigns = %{part: part}

        ~H|<mark class="rounded-[2px] bg-pine-bg px-0.5 font-semibold text-pine-fg">{@part}</mark>|
        |> Phoenix.HTML.html_escape()
      else
        part
      end
    end)
  end

  defp highlight_text(_, _), do: ""

  defp location(row),
    do: Enum.join(Enum.reject([row.repo, row.path, "#{row.start}–#{row.last}"], &is_nil/1), " · ")

  defp repository_notice(:files_unavailable), do: "Some repositories could not be read."

  defp repository_notice(:disabled),
    do: "Enable repository search and select this workspace to search these files."

  defp repository_notice(:paused), do: "Indexing is paused. Resume to include recent changes."

  defp repository_notice(:pending),
    do: "Building the index. Results will update as files become searchable."

  defp repository_notice(:keyword),
    do: "Showing keyword matches for repositories while semantic search is unavailable."

  defp repository_notice(:updating), do: "Updating files. Matches may reflect an earlier version."

  defp repository_notice(:threads_failed),
    do: "Thread search failed. Submit the search again to retry."

  defp repository_notice(:unavailable),
    do: "Some repositories may be missing or out of date. Check indexing in Search settings."

  defp result_count_label(1), do: "1 result"
  defp result_count_label(count), do: "#{count} results"

  defp source_label(%{source: :journey, kind: :surface}), do: "Surface"
  defp source_label(%{source: :journey, kind: :seam}), do: "Seam"
  defp source_label(%{source: :journey}), do: "Journey"
  defp source_label(%{source: :qa}), do: "QA"
  defp source_label(%{source: :skill}), do: "Skill"
  defp source_label(%{source: :guide}), do: "Guide"
  defp source_label(%{source: :filename}), do: "File"
  defp source_label(%{source: :repository, label: label}), do: label
  defp source_label(%{source: :thread}), do: "Thread"

  defp source_label(%{source: :message, message_kind: kind}) do
    case kind do
      "decision" -> "Decision"
      "result" -> "Result"
      "pr" -> "PR"
      "error" -> "Error"
      _ -> "Message"
    end
  end

  defp source_label(%{source: :file, filename: filename}) when is_binary(filename) do
    "Spec"
  end

  defp source_label(_), do: "File"

  defp match_label(:semantic), do: "Related"
  defp match_label(:both), do: "Keyword + related"
  defp match_label(_), do: "Keyword"

  defp model_notice_text(nil), do: nil
  defp model_notice_text(%{model: :unavailable}), do: nil
  defp model_notice_text(%{model: :not_downloaded}), do: "Keyword search only"
  defp model_notice_text(%{model: :downloading}), do: "Downloading search model…"
  defp model_notice_text(%{model: :loading}), do: "Loading search model…"

  defp model_notice_text(%{model: :ready, pending: pending})
       when is_integer(pending) and pending > 0 do
    "Indexing #{pending} passages…"
  end

  defp model_notice_text(%{model: :ready}), do: nil

  defp model_notice_text(%{model: :failed}),
    do: "Search model unavailable. Keyword search still works."

  defp model_notice_text(%{model: :stopped}),
    do: "Search indexing stopped. Restart the app to update results."

  defp model_notice_text(_), do: nil

  defp live_message(assigns, trimmed_query, notice) do
    notice_part = if notice, do: notice <> " ", else: ""

    cond do
      trimmed_query == "" ->
        String.trim(notice_part)

      String.length(trimmed_query) > 500 ->
        String.trim(notice_part <> "Search queries are limited to 500 characters.")

      assigns.error != nil ->
        String.trim(notice_part <> "Search failed.")

      assigns.loading ->
        String.trim(notice_part <> "Searching.")

      (assigns.scope != "files" and assigns.results == [] and assigns.status) &&
          assigns.status.indexing ->
        String.trim(notice_part <> "No matches yet. Indexing is still running.")

      assigns.results == [] ->
        String.trim(notice_part <> "No matches for '#{trimmed_query}'.")

      true ->
        String.trim(notice_part <> result_count_label(length(assigns.results)) <> ".")
    end
  end
end
