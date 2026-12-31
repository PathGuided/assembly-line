defmodule FactoryHarnessUiWeb.ThreadLive.SearchComponents do
  @moduledoc """
  Search view markup for the thread sidebar shell.
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUiWeb.ThreadLive.Helpers

  attr :scope, :string, default: "all"
  attr :preview, :map, default: nil
  attr :repository_notice, :atom, default: nil
  attr :settings, :boolean, default: false
  attr :workspace, :map, required: true
  attr :query, :string, required: true
  attr :results, :list, required: true
  attr :mode, :atom, required: true
  attr :loading, :boolean, default: false
  attr :loading_visible, :boolean, default: false
  attr :error, :any, default: nil
  attr :status, :any, default: nil
  attr :now, :any, default: nil

  def search_view(assigns) do
    now = assigns.now || DateTime.utc_now()
    trimmed_query = String.trim(assigns.query)
    notice = if assigns.scope != "files", do: model_notice_text(assigns.status)

    assigns =
      assigns
      |> assign(:now, now)
      |> assign(:trimmed_query, trimmed_query)
      |> assign(:notice, notice)
      |> assign(:live_message, live_message(assigns, trimmed_query, notice))

    ~H"""
    <section
      id="search-view"
      aria-label="Search"
      class="flex min-h-0 flex-1 flex-col overflow-hidden bg-white"
    >
      <header class="flex h-14 shrink-0 items-center justify-between gap-2 border-b border-border px-7">
        <h1 class="truncate text-[18px] font-semibold">
          Search <span class="ml-2 text-[14px] font-normal text-muted">{@workspace.name}</span>
        </h1>
        <div class="flex shrink-0 items-center gap-3">
          <button
            phx-click="toggle_search_settings"
            aria-expanded={to_string(@settings)}
            class={[
              "flex h-9 items-center gap-2 rounded-control px-3 text-sm font-semibold hover:bg-surface",
              @settings && "bg-surface-2"
            ]}
          ><.icon name="hero-adjustments-horizontal" class="size-4" /> Search settings</button>
          <button phx-click="close_search" aria-label="Close search" class="size-9 text-xl text-muted"><span class="sr-only">Close search</span>×</button>
        </div>
      </header>
      <div class="relative flex min-h-0 flex-1">
        <div class="flex min-w-0 flex-1 flex-col">
          <div class="shrink-0 px-7 pt-6">
            <form
              id="search-form"
              phx-submit="search_submit"
              phx-change="search_query_change"
              class="flex items-center gap-2"
              role="search"
            >
              <div class="relative min-w-0 flex-1">
                <label for="search-input" class="sr-only">Search this workspace</label>
                <.icon name="hero-magnifying-glass" class="absolute top-3 left-3 size-5 text-muted" />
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
                      else: "Search this workspace…"
                  }
                  aria-describedby="search-limit-hint"
                  class="h-11 w-full rounded-control border border-border-strong bg-white pr-3 pl-11 text-base text-ink placeholder:text-muted focus:border-pine focus:outline-pine"
                />
                <span id="search-limit-hint" class="sr-only">Up to 500 characters. Use the down arrow to browse results.</span>
              </div>
              <button
                type="submit"
                class="h-11 rounded-control bg-ink px-5 text-sm font-semibold text-white hover:bg-pine"
              >Search</button>
            </form>
            <div
              role="group"
              aria-label="Search scope"
              class="mt-2 flex gap-5 overflow-x-auto border-b border-border"
            >
              <button
                :for={label <- ~w(All Threads Specs Files Code Architecture Documents)}
                phx-click="search_scope"
                phx-value-scope={String.downcase(label)}
                aria-pressed={to_string(@scope == String.downcase(label))}
                class={[
                  "h-12 border-b-2 text-sm font-semibold hover:text-pine-fg",
                  if(@scope == String.downcase(label),
                    do: "border-pine text-pine-fg",
                    else: "border-transparent text-muted"
                  )
                ]}
              >
                {label}
              </button>
            </div>
          </div>
          <div class="min-h-0 flex-1 overflow-y-auto px-7 py-5">
            <p :if={@repository_notice} class="mb-3 text-sm text-muted" role="status">
              {repository_notice(@repository_notice)}
              <button
                :if={!@settings and @repository_notice not in [:threads_failed, :files_unavailable]}
                phx-click="toggle_search_settings"
                class="font-semibold underline"
              >Search settings</button>
            </p>
            <%= if @notice do %>
              <div
                id="search-model-notice"
                role="status"
                aria-live="polite"
                class="mb-4 flex flex-wrap items-center gap-2 rounded-control border border-border-strong bg-surface px-3 py-2 text-[13px] text-ink"
              >
                <span>{@notice}</span>
                <%= if @status && @status.model == :not_downloaded do %>
                  <span class="font-mono text-[12px] text-ink-2">134 MB</span>
                  <button
                    type="button"
                    phx-click="download_model"
                    class="rounded-control border border-border-strong bg-white px-2.5 py-1 text-[12.5px] font-medium text-ink hover:bg-surface"
                  >
                    Download model
                  </button>
                <% end %>
                <%= if @status && @status.model == :failed do %>
                  <button
                    type="button"
                    phx-click="download_model"
                    class="rounded-control border border-border-strong bg-white px-2.5 py-1 text-[12.5px] font-medium text-ink hover:bg-surface"
                  >
                    Retry download
                  </button>
                <% end %>
              </div>
            <% end %>

            <div
              id="search-state"
              aria-busy={to_string(@loading)}
              class="space-y-3"
            >
              <%= cond do %>
                <% @trimmed_query == "" -> %>
                  <p id="search-prompt" class="text-[14px] leading-relaxed text-ink-2">
                    <%= if FactoryHarnessUi.LocalSearch.Settings.enabled?(@workspace) do %>
                      Type a phrase, filename or symbol to search this workspace.
                    <% else %>
                      Search thread titles, messages and spec files. Choose Files to find a path without indexing. Enable repository search to include code and documents.
                    <% end %>
                  </p>
                <% String.length(@trimmed_query) > 500 -> %>
                  <p
                    id="search-too-long"
                    role="alert"
                    class="rounded-control border border-border-strong bg-surface px-3 py-2 text-[13.5px] text-ink"
                  >
                    Search queries are limited to 500 characters. Shorten this query to search.
                  </p>
                <% @error != nil -> %>
                  <div id="search-failed" class="flex flex-wrap items-center gap-3">
                    <p class="text-[14px] font-medium text-error-fg">Search failed</p>
                    <button
                      type="button"
                      phx-click="retry_search"
                      class="rounded-control border border-border-strong bg-white px-3 py-1.5 text-[13px] font-medium text-ink hover:bg-surface"
                    >
                      Retry search
                    </button>
                  </div>
                <% @preview -> %>
                  <div id="search-preview">
                    <button
                      phx-click="close_search_preview"
                      class="mb-4 font-semibold text-pine-fg hover:underline"
                    >← Back to results</button>
                    <p class="font-mono text-sm break-all">{location(@preview)}</p>
                    <p class="my-2 text-sm text-muted">
                      Indexed excerpt · {@preview.revision} · Check the current file before editing.
                    </p>
                    <pre class="overflow-x-auto rounded-control bg-surface p-4 text-[13px] leading-6"><code><span :for={{line, n} <- Enum.with_index(String.split(@preview.excerpt, "\n"), @preview.start)} class="block"><span class="mr-4 inline-block w-10 text-right text-muted select-none">{n}</span>{line}</span></code></pre>
                    <p :if={@preview.truncated} class="mt-2 text-sm text-muted">
                      This excerpt ends before the full match.
                    </p>
                  </div>
                <% @loading and @results != [] -> %>
                  <div class="flex items-center gap-2 text-[13px] text-ink-2" role="status">
                    <span class="inline-block h-3.5 w-3.5 animate-spin rounded-full border-2 border-border-strong border-t-pine"></span>
                    <span>Searching…</span>
                  </div>
                  <.result_list
                    results={@results}
                    now={@now}
                    query={@trimmed_query}
                  />
                <% @loading and @results == [] and @loading_visible -> %>
                  <div
                    id="search-loading"
                    class="flex items-center gap-2 text-[14px] text-ink-2"
                    role="status"
                  >
                    <span class="inline-block h-4 w-4 animate-spin rounded-full border-2 border-border-strong border-t-pine"></span>
                    <span>Searching…</span>
                  </div>
                <% @loading and @results == [] -> %>
                  <div id="search-loading-placeholder" aria-hidden="true" class="h-4"></div>
                <% @results == [] and @repository_notice in [:pending, :disabled, :unavailable] -> %>
                  <p :if={@scope == "all"} class="text-sm text-muted">
                    No matches in the available sources.
                  </p>
                <% @scope != "files" and @results == [] and @status && @status.indexing -> %>
                  <p id="search-no-matches-indexing" class="text-[14px] text-ink-2">
                    No matches yet. Indexing is still running.
                  </p>
                <% @results == [] -> %>
                  <div id="search-no-matches" class="flex flex-wrap items-center gap-3">
                    <p class="text-[14px] text-ink-2">
                      No matches for '{@trimmed_query}'
                    </p>
                    <button
                      type="button"
                      phx-click="clear_search"
                      class="rounded-control border border-border-strong bg-white px-3 py-1.5 text-[13px] font-medium text-ink hover:bg-surface"
                    >
                      Clear search
                    </button>
                  </div>
                <% true -> %>
                  <p id="search-result-count" class="text-[13px] text-ink-2">
                    {result_count_label(length(@results))}
                  </p>
                  <.result_list
                    results={@results}
                    now={@now}
                    query={@trimmed_query}
                  />
              <% end %>
            </div>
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

  attr :results, :list, required: true
  attr :now, :any, required: true
  attr :query, :string, required: true

  defp result_list(assigns) do
    assigns = assign(assigns, :pattern, Regex.compile!(Regex.escape(assigns.query), "iu"))

    ~H"""
    <ol id="search-results" class="divide-y divide-border">
      <li :for={{result, index} <- Enum.with_index(@results)}>
        <button
          type="button"
          phx-click="open_search_result"
          phx-value-index={index}
          class="block w-full bg-white py-4 text-left hover:bg-surface focus:bg-surface"
        >
          <span class={[
            "flex items-center gap-2 text-[13px] text-muted",
            result.source != :repository && "flex-wrap"
          ]}>
            <span class="rounded-sm bg-surface px-2 py-0.5 font-semibold text-ink">{source_label(
              result
            )}</span>
            <%= cond do %>
              <% result.source in [:guide, :filename] -> %>
                <span class="truncate font-mono text-xs">{result.repo}</span>
                <span :if={result.source == :guide} class="ml-auto capitalize">{result.status}</span>
              <% result.source == :repository -> %>
                <span title={location(result)} class="min-w-0 truncate font-mono text-xs">{location(
                  result
                )}</span>
                <span class="ml-auto shrink-0 font-mono text-xs">{if result.freshness in [
                                                                       "stale",
                                                                       "partial"
                                                                     ],
                                                                     do: result.freshness,
                                                                     else: result.revision}</span>
              <% true -> %>
                <span :if={result.source == :file} class="font-mono text-xs">{result.filename}</span>
                <span>{match_label(result.match)}</span>
                <span :if={result.updated_at} class="ml-auto">{Helpers.relative_time(
                  result.updated_at,
                  @now
                )}</span>
            <% end %>
          </span>

          <span class="mt-1 block truncate text-base font-semibold text-ink">
            {result[:title] || result.thread_title}
          </span>
          <span class="mt-1 line-clamp-2 text-[14px] leading-relaxed break-words text-ink-2">
            {excerpt(result, @pattern)}
          </span>
        </button>
      </li>
    </ol>
    """
  end

  defp excerpt(%{source: :repository} = result, pattern) do
    Regex.split(pattern, result.excerpt, include_captures: true)
    |> Enum.with_index(fn part, index ->
      if rem(index, 2) == 1 do
        assigns = %{part: part}

        ~H|<mark class="bg-pine/10 text-pine-fg">{@part}</mark>|
        |> Phoenix.HTML.html_escape()
      else
        part
      end
    end)
  end

  defp excerpt(result, _pattern), do: result.excerpt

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
