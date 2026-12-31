defmodule FactoryHarnessUiWeb.ThreadLive.WorkspacePanels do
  @moduledoc false
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUiWeb.Markdown
  alias FactoryHarnessUiWeb.ThreadLive.FileReader

  def browser(assigns) do
    assigns = assign(assigns, :busy, assigns.editing || !is_nil(assigns.generating))

    ~H"""
    <div
      id={@id}
      phx-hook="WorkspaceGuard"
      data-editing={to_string(@editing)}
      class="workspace-browser flex min-h-0 flex-1 flex-col text-sm text-ink"
    >
      <header class="flex min-h-14 shrink-0 flex-wrap items-center gap-2 border-b border-border px-3 py-2">
        <button
          class="wb-btn"
          title="Toggle explorer"
          aria-label="Toggle explorer"
          aria-expanded={to_string(!@collapsed)}
          phx-click="collapse"
          phx-target={@myself}
        ><.icon name="hero-bars-3" class="size-4" /></button>
        <h1 class="text-base font-semibold">{label(@mode)}</h1>
        <span class="hidden max-w-44 truncate text-muted lg:inline">/ &nbsp;{@workspace.name}</span>
        <nav aria-label="Workspace views" class="flex items-center gap-1">
          <button
            :for={mode <- [:files, :architecture, :changes] -- [@mode]}
            type="button"
            class="wb-btn"
            phx-click="open_workspace_view"
            phx-value-view={mode}
            disabled={@busy}
          >{label(mode)}</button>
        </nav>
        <div class="ml-auto flex items-center gap-1">
          <button :if={@request.target} phx-click="open_search" class="wb-btn" disabled={@busy}>← Search</button>
          <button
            phx-click="reload"
            phx-target={@myself}
            disabled={@busy || @loading != nil}
            class="wb-btn"
            aria-label="Refresh checkout"
            title="Refresh checkout"
          ><.icon name="hero-arrow-path" class="size-4" />
          <span class="hidden sm:inline">Refresh</span></button>
          <button
            phx-click="close_search"
            class="wb-btn"
            disabled={@busy}
            aria-label="Close workspace view"
            title="Close"
          ><.icon name="hero-x-mark" class="size-4" /></button>
        </div>
      </header>
      <div class="relative flex min-h-0 flex-1">
        <aside
          :if={!@collapsed}
          class={[
            "wb-panel flex min-h-0 shrink-0 flex-col border-r border-border bg-canvas",
            (@path || @entry || @change) && "wb-selected"
          ]}
          aria-label={label(@mode)}
        >
          <div :if={@checkouts != []} class="border-b border-border p-3">
            <form phx-change="checkout" phx-target={@myself}>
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
          <div :if={@status_error} class="p-3 text-caution-fg">Git status unavailable.</div>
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
        <section class="flex min-h-0 min-w-0 flex-1 flex-col" aria-label="Details">
          <p :if={@error} role="alert" class="bg-error-bg px-4 py-2 text-error-fg">{error(@error)}</p>
          <p :if={@note} role="status" class="bg-pine-bg px-4 py-2 text-pine-fg">{@note}</p>
          <details :if={@excerpt} class="max-h-48 overflow-auto bg-canvas px-4 py-2">
            <summary class="cursor-pointer">Indexed excerpt</summary><pre class="text-xs">{@excerpt}</pre>
          </details>
          <%= cond do %>
            <% @path -> %>
              {reader(assigns)}
            <% @entry -> %>
              {guide(assigns)}
            <% @change -> %>
              {diff(assigns)}
            <% @loading || @error -> %>
            <% true -> %>
              <div class="m-auto max-w-sm p-5 text-center">
                <.icon name={mode_icon(@mode)} class="mb-3 size-8 text-muted" />
                <p class="text-base font-semibold">{prompt(@mode)}</p>
                <p :if={@checkout} class="mt-1 break-words text-muted">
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
    <form phx-change="filter" phx-submit="filter" phx-target={@myself} class="px-3 pt-3">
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
          class="wb-row"
          style={"padding-left: #{depth * 14 + 8}px"}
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
    <header class="flex flex-wrap items-center gap-2 border-b border-border p-3">
      <span class="text-muted">{label(@change.group)} · {label(@change.status)}</span>
      <strong class="min-w-0 flex-1 break-all font-mono text-[13px]"><span :if={@change.old_path}>{@change.old_path} → </span>{@change.path}</strong>
      <button
        :if={@change.status != :deleted}
        phx-click="working_file"
        phx-target={@myself}
        class="wb-btn"
      >Open current file</button>
    </header>
    <p :if={@diff == ""} class="p-4 text-muted">No text differences.</p>
    <pre :if={@diff} class="min-h-0 flex-1 overflow-auto py-3 text-[13px] leading-5"><code class="block min-w-max"><span :for={line <- String.split(@diff,"\n")} class={["block min-h-5 px-4",line_class(line)]}>{line}</span></code></pre>
    """
  end

  defp line_class("+" <> _), do: "bg-pine-bg text-pine-fg"
  defp line_class("-" <> _), do: "bg-error-bg text-error-fg"
  defp line_class("@@" <> _), do: "bg-surface text-muted"
  defp line_class(_), do: nil

  defp maintenance(assigns) do
    ~H"""
    <section class="mx-1 mb-2 space-y-2 border-b border-border pb-3 pt-1 text-xs leading-5">
      <div class="flex items-center justify-between gap-2">
        <h2 class="font-semibold">Automatic analysis</h2>
        <span class="text-muted">{if @maintenance.enabled, do: "On", else: "Off"}</span>
      </div>
      <div :if={pub = @maintenance.publication} class="text-muted">
        <div class="truncate">{pub["branch"]} · <code>{String.slice(pub["commit"], 0, 9)}</code></div>
        <div>
          {pub["count"]} {if pub["count"] == 1, do: "component", else: "components"} · {String.slice(
            pub["published"],
            0,
            16
          )
          |> String.replace("T", " ")} UTC
        </div>
      </div>
      <%= if @approval do %>
        <p class="break-words">{@approval.source}</p>
        <p>
          Send eligible committed source paths and up to 48 KB per file to
          <strong>{@approval.model}</strong> now and on future changes?
        </p>
        <p class="text-muted">
          Checks every five minutes while the app runs. Provider charges may apply. Guides stay available locally after you turn this off.
        </p>
        <div class="flex flex-wrap gap-1">
          <button class="wb-primary" phx-target={@myself} phx-click="start_analysis">Enable analysis</button>
          <button class="wb-btn" phx-target={@myself} phx-click="dismiss_analysis">Cancel</button>
        </div>
      <% else %>
        <%= if @maintenance.enabled do %>
          <p role="status" class="text-muted">{activity(@maintenance.state)}</p>
          <div class="flex flex-wrap gap-1">
            <button
              :if={@maintenance.state == {:error, :scope_changed}}
              class="wb-btn"
              phx-target={@myself}
              phx-click="review_analysis"
            >Review changes</button>
            <button
              :if={@maintenance.state != {:error, :scope_changed}}
              class="wb-btn"
              phx-target={@myself}
              phx-click="check_analysis"
            >Check now</button>
            <button class="wb-btn" phx-target={@myself} phx-click="stop_analysis">Turn off</button>
          </div>
        <% else %>
          <p class="text-muted">Map components and keep guides up to date after merges.</p>
          <button class="wb-btn" phx-target={@myself} phx-click="review_analysis">Set up analysis</button>
        <% end %>
      <% end %>
    </section>
    """
  end

  defp activity(:queued), do: "Queued for analysis"
  defp activity(:checking), do: "Checking the default branch…"
  defp activity(:mapping), do: "Mapping source files to components…"
  defp activity({:analyzing, i, n}), do: "Reviewing component #{i} of #{n}"

  defp activity({:error, :scope_changed}),
    do: "Repository or model changed. Review before resuming."

  defp activity({:error, :no_sources}), do: "No eligible source files on the default branch yet."
  defp activity({:error, :too_large}), do: "This repository exceeds the analysis limits."
  defp activity({:error, reason}), do: error(reason)
  defp activity(_), do: "Checks every five minutes"

  defp guides(assigns) do
    ~H"""
    <nav aria-label="Architecture" class="min-h-0 flex-1 overflow-auto p-2">
      <%= if @maintenance do %>
        {maintenance(assigns)}
      <% end %>
      <p :if={@guides == []} class="p-2 text-muted">
        No architecture documents or supported source files.
      </p>
      <section :for={
        {heading, kind} <- [
          {"Components", :published},
          {"Documents", :existing},
          {"Module guides", :manual}
        ]
      }>
        <% entries =
          Enum.filter(
            @guides,
            &if(kind == :manual,
              do: &1.status not in [:existing, :published],
              else: &1.status == kind
            )
          ) %>
        <h2 :if={entries != []} class="px-2 pb-1 pt-3 text-xs font-semibold text-muted">{heading}</h2>
        <button
          :for={item <- entries}
          class="wb-row"
          title={item.title}
          phx-click="guide"
          phx-value-id={item.id}
          phx-target={@myself}
          aria-current={to_string(@entry == item)}
          disabled={@busy}
        >
          <.icon :if={kind == :existing} name="hero-document-text" class="size-4 shrink-0 text-muted" />
          <span class="truncate">{item.title}</span>
          <span
            :if={kind == :manual}
            class={[
              "ml-auto text-xs",
              if(item.status == :current, do: "text-pine-fg", else: "text-muted")
            ]}
          >{label(item.status)}</span>
        </button>
      </section>
    </nav>
    """
  end

  defp guide(assigns) do
    ~H"""
    <article class="min-h-0 flex-1 overflow-auto px-5 py-6 sm:px-8">
      <div class="mx-auto max-w-3xl">
        <header class="mb-5 flex flex-wrap items-center gap-3 border-b border-border pb-4">
          <h2 class="min-w-0 flex-1 break-words text-lg font-semibold">{@entry.title}</h2>
          <button :if={@entry.path} class="wb-btn" phx-click="working_doc" phx-target={@myself}>Open source</button>
          <span :if={!@entry.path} class="text-muted">{label(@entry.status)}</span>
          <button
            :if={
              Map.has_key?(@entry, :consent) && @entry.status != :current && !@review && !@generating
            }
            class="wb-primary"
            phx-click="review"
            phx-target={@myself}
          >{if @guide, do: "Refresh guide", else: "Generate guide"}</button>
        </header>
        <div :if={@entry.status == :published && @guide} class="mb-4 text-xs text-muted">
          Analyzed {@guide.revision["branch"]} at <code>{String.slice(@guide.revision["commit"], 0, 9)}</code>. References open the current checkout.
          <p :if={@guide.trimmed > 0} class="mt-1">
            Analysis used the first 48 KB of {@guide.trimmed} large source {if @guide.trimmed == 1,
              do: "file",
              else: "files"}.
          </p>
          <div :if={@guide.dependencies != []} class="mt-2 flex flex-wrap items-center gap-1">
            Depends on
            <button
              :for={dep <- @guide.dependencies}
              phx-click="guide"
              phx-target={@myself}
              phx-value-id={dep.id}
              class="wb-btn"
            >{dep.name}</button>
          </div>
        </div>
        <div :if={@generating} role="status" class="mb-4 text-muted">Generating guide…</div>
        <div
          :if={@review && !@entry.path}
          class="mb-5 rounded-control border border-caution-border bg-caution-bg p-4 text-caution-fg"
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
        <p :if={@entry.status in [:changed, :failed] && @guide} class="mb-4 text-caution-fg">
          Showing the last successful guide. Source references may have moved.
        </p>
        <p
          :if={!@guide && !@review && !@generating && Map.has_key?(@entry, :consent)}
          class="text-muted"
        >
          Generate a guide to see how this module works, where it starts and which files to read.
        </p>
        <%= if @guide do %>
          <Markdown.markdown
            content={
              if @entry.status == :published,
                do: String.replace_prefix(@guide.content, "# " <> @entry.title <> "\n\n", ""),
                else: @guide.content
            }
            breaks={false}
          />
          <section :if={@guide.citations != []} class="mt-6 border-t border-border pt-4">
            <h3 class="mb-2 font-semibold">Source files</h3>
            <button
              :for={cite <- @guide.citations}
              class="wb-row font-mono text-pine-fg"
              disabled={@busy}
              phx-click="cite"
              phx-target={@myself}
              phx-value-path={cite.path}
              phx-value-line={cite.line}
            >
              <.icon name="hero-arrow-up-right" class="size-4 shrink-0" /><span class="break-all">{cite.path}:{cite.line}</span>
            </button>
          </section>
        <% end %>
      </div>
    </article>
    """
  end

  defp reader(assigns) do
    ~H"""
    <header class="flex flex-wrap items-center gap-2 border-b border-border px-3 py-2">
      <button :if={@change || @entry} phx-click="back" phx-target={@myself} class="wb-btn">← {if @change,
        do: "Diff",
        else: "Guide"}</button>
      <div class="min-w-0 flex-1">
        <span :if={@collapsed || @checkout.run_id} class="block truncate text-xs text-muted">{@checkout.name} · {@checkout.branch}</span>
        <h2 title={@path} class="truncate font-mono text-[13px] font-semibold">{@path}</h2>
      </div>
      <%= if @editing do %>
        <button
          phx-click="discard"
          phx-target={@myself}
          class="wb-btn"
          data-confirm="Discard your draft and reload from disk?"
        >{if @conflict, do: "Reload disk", else: "Discard"}</button>
        <button
          id="file-save"
          type="button"
          class="wb-primary"
          data-reviewed={@conflict && @conflict.hash}
        >{if @conflict, do: "Replace disk file", else: "Save"}</button>
      <% else %>
        <button
          :if={@mode == :files && @file && @file.kind == :text}
          phx-click="edit"
          phx-target={@myself}
          class="wb-btn"
        ><.icon name="hero-pencil-square" class="size-4" />Edit</button>
      <% end %>
    </header>
    <%= if @conflict do %>
      <div class="max-h-[38%] overflow-auto border-b border-caution-border bg-caution-bg text-caution-fg">
        <p role="alert" class="sticky top-0 bg-caution-bg px-4 py-2 font-semibold">
          The file changed on disk. Review the external changes before saving.
        </p>
        <.comparison original={@file.content} disk={@conflict.content} />
      </div>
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
  defp mode_icon(:files), do: "hero-folder-open"
  defp mode_icon(:architecture), do: "hero-book-open"
  defp mode_icon(:changes), do: "hero-document-duplicate"
  defp prompt(:files), do: "Choose a file to preview"
  defp prompt(:changes), do: "Select a change to see its diff"
  defp prompt(:architecture), do: "Choose a component, document or module"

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

  defp error(:analysis_failed),
    do: "Analysis failed. Check storage and repository access, then retry."

  defp error(:storage), do: "Could not save the guide locally."
  defp error(:too_large), do: "This selection exceeds the display limit."
  defp error(:change_unavailable), do: "The change is no longer available. Refresh Git status."
  defp error(_), do: "Unable to load or update this item. Check access and try again."
end
