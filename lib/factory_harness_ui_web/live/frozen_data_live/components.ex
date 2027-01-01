defmodule FactoryHarnessUiWeb.FrozenDataLive.Components do
  @moduledoc """
  Functional HEEx components for the Frozen Data Catalog and Revision Inspector.

  Strict CSP: zero inline `style=` attributes anywhere in this module.
  All Markdown usage documentation is rendered through `FactoryHarnessUiWeb.Markdown`.
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUiWeb.Markdown

  # --- Active Runs Strip --------------------------------------------------

  attr :runs, :list, required: true
  attr :writable?, :boolean, default: true

  def active_runs_strip(assigns) do
    ~H"""
    <section
      :if={@runs != []}
      id="frozen-active-runs"
      class="rounded-panel border border-pine-border bg-pine-bg/40 p-4"
    >
      <div class="flex flex-wrap items-center justify-between gap-2">
        <div class="flex items-center gap-2">
          <span class="inline-block h-2 w-2 rounded-full bg-pine"></span>
          <h2 class="text-[13px] font-semibold text-ink">
            Active ephemeral databases ({length(@runs)})
          </h2>
        </div>
        <span class="text-[11.5px] text-muted">
          Loopback-only leases · passwords never persisted
        </span>
      </div>

      <div class="mt-3 space-y-2">
        <div
          :for={run <- @runs}
          id={"frozen-run-#{run.id}"}
          class="flex flex-wrap items-center justify-between gap-3 rounded-control border border-border bg-white px-3 py-2 text-[12.5px]"
        >
          <div class="min-w-0 flex-1 space-y-0.5">
            <div class="flex flex-wrap items-center gap-2">
              <span class="font-mono text-[12px] font-semibold text-ink">
                frozen:{run.dataset_id}@{run.revision}
              </span>
              <span class="rounded-badge border border-border bg-surface px-1.5 py-0.5 font-mono text-[10.5px] text-ink-2">
                {run.engine}
              </span>
              <span class={[
                "rounded-badge px-1.5 py-0.5 text-[10.5px] font-semibold capitalize",
                run.status == "ready" && "bg-pine-bg text-pine-fg",
                run.status != "ready" && "bg-caution-bg text-caution-fg"
              ]}>
                {run.status}
              </span>
              <span class="text-[11.5px] text-muted">owner: {run.owner_kind}</span>
            </div>
            <p class="truncate font-mono text-[11.5px] text-muted">
              {run.database_url_redacted || "Preparing database…"}
            </p>
          </div>

          <button
            :if={@writable?}
            id={"stop-frozen-run-#{run.id}"}
            type="button"
            phx-click="release_run"
            phx-value-id={run.id}
            class="inline-flex h-7 items-center rounded-control border border-error-border bg-white px-2.5 text-[12px] font-semibold text-error-fg hover:bg-error-bg"
          >
            Stop &amp; clean up
          </button>
        </div>
      </div>
    </section>
    """
  end

  # --- Catalog View -------------------------------------------------------

  attr :workspace, :map, required: true
  attr :writable?, :boolean, default: true
  attr :datasets, :list, required: true
  attr :diagnostics, :list, required: true
  attr :capped?, :boolean, default: false
  attr :active_runs, :list, required: true
  attr :settings, :map, default: nil
  attr :resolved_root, :string, required: true
  attr :query, :string, default: ""

  def catalog_view(assigns) do
    default_ref = assigns.settings && assigns.settings.default_dataset_ref
    assigns = assign(assigns, :default_ref, default_ref)

    ~H"""
    <section id="frozen-catalog" class="space-y-5">
      <.active_runs_strip runs={@active_runs} writable?={@writable?} />

      <%!-- Storage & Default Fixture Summary Bar --%>
      <div class="flex flex-wrap items-center justify-between gap-3 rounded-panel border border-border bg-white px-4 py-3 text-[12.5px]">
        <div class="flex min-w-0 flex-wrap items-center gap-3">
          <div class="min-w-0">
            <span class="text-muted">Store root:</span>
            <span id="frozen-root-path" class="ml-1.5 font-mono text-[12px] text-ink">
              {@resolved_root}
            </span>
          </div>

          <div
            :if={@default_ref}
            id="frozen-default-pill"
            class="inline-flex items-center gap-1.5 rounded-pill border border-pine-border bg-pine-bg px-2.5 py-0.5 text-[11.5px] font-semibold text-pine-fg"
          >
            <span>Default fixture:</span>
            <span class="font-mono">{@default_ref}</span>
            <button
              :if={@writable?}
              id="clear-default-fixture-btn"
              type="button"
              phx-click="clear_default"
              class="ml-1 rounded px-1 text-[11px] hover:bg-white/60"
              aria-label="Clear default fixture"
            >
              ×
            </button>
          </div>
        </div>

        <form id="frozen-search-form" phx-change="search_datasets" class="w-full sm:w-72">
          <label for="frozen-search-input" class="sr-only">Filter frozen datasets</label>
          <input
            id="frozen-search-input"
            type="search"
            name="q"
            value={@query}
            placeholder="Filter by ID, tag, format, or summary…"
            class="h-8 w-full rounded-control border border-border-strong bg-white px-3 text-[13px] text-ink placeholder:text-muted focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
          />
        </form>
      </div>

      <%!-- Honest Diagnostics Banner --%>
      <div
        :if={@diagnostics != [] or @capped?}
        id="frozen-diagnostics-banner"
        role="status"
        class="rounded-panel border border-caution-border bg-caution-bg px-4 py-3 text-[12.5px] text-caution-fg"
      >
        <p class="font-semibold">
          Catalog notices
          <span :if={@capped?} class="font-normal">
            · Some datasets or revisions were omitted by scan caps.
          </span>
        </p>
        <ul :if={@diagnostics != []} class="mt-1.5 list-disc space-y-0.5 pl-5 text-[12px]">
          <li :for={diag <- @diagnostics}>
            <span class="font-mono font-semibold">{diag[:dataset_id] || "store"}</span>
            <span :if={diag[:revision]} class="font-mono">@{diag[:revision]}</span>:
            <span>{diag[:code]}</span>
            <span :if={diag[:detail]}> ({diag[:detail]})</span>
          </li>
        </ul>
      </div>

      <%!-- Empty State --%>
      <div
        :if={@datasets == []}
        id="frozen-empty-state"
        class="rounded-panel border border-border bg-white p-10 text-center"
      >
        <p class="font-display text-[17px] font-semibold text-ink">No frozen datasets yet</p>
        <p class="mt-1.5 text-[13.5px] text-muted">
          Publish an immutable dataset revision or link an existing Frozen Data folder outside your Git repositories.
        </p>
        <div :if={@writable?} class="mt-4 flex flex-wrap justify-center gap-2">
          <button
            type="button"
            phx-click="open_root_modal"
            class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface"
          >
            Link folder
          </button>
          <button
            type="button"
            phx-click="freeze_new_dataset"
            class="inline-flex h-8 items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
          >
            Freeze new dataset
          </button>
        </div>
      </div>

      <%!-- Dataset Grid --%>
      <div :if={@datasets != []} class="grid grid-cols-1 gap-4 md:grid-cols-2 xl:grid-cols-3">
        <article
          :for={item <- @datasets}
          id={"frozen-card-#{item.id}"}
          class="flex flex-col justify-between rounded-panel border border-border bg-white p-4 shadow-2xs transition-colors hover:border-border-strong"
        >
          <div>
            <div class="flex items-start justify-between gap-2">
              <.link
                patch={~p"/workspaces/#{@workspace.id}/frozen-data/#{item.id}"}
                class="truncate font-mono text-[14px] font-semibold text-ink hover:text-pine-fg"
              >
                {item.id}
              </.link>
              <.verification_badge status={item.verification_status} />
            </div>

            <p :if={item.description} class="mt-1.5 line-clamp-2 text-[13px] text-ink-2">
              {item.description}
            </p>

            <div class="mt-3 flex flex-wrap items-center gap-1.5">
              <span class="rounded-badge border border-border bg-canvas px-1.5 py-0.5 font-mono text-[11px] text-ink-2">
                @{item.latest_revision}
              </span>
              <span
                :for={fmt <- item.formats}
                class="rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[11px] text-ink-2"
              >
                {fmt}
              </span>
              <span class="rounded-badge bg-surface px-1.5 py-0.5 text-[11px] text-muted">
                {item.revision_count} {if item.revision_count == 1, do: "rev", else: "revs"}
              </span>
              <span class="rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[11px] text-muted">
                {format_bytes(item.total_bytes)}
              </span>
            </div>

            <div :if={item.tags != []} class="mt-2.5 flex flex-wrap gap-1">
              <span
                :for={tag <- item.tags}
                class="rounded-pill border border-border px-2 py-0.5 text-[11px] text-muted"
              >
                #{tag}
              </span>
            </div>
          </div>

          <div class="mt-4 flex items-center justify-between border-t border-border pt-3 text-[12px]">
            <span class="font-mono text-[11px] text-muted">
              {if @default_ref == item.latest_ref, do: "Workspace default", else: item.generator_kind}
            </span>
            <.link
              patch={~p"/workspaces/#{@workspace.id}/frozen-data/#{item.id}"}
              class="font-semibold text-pine-fg hover:underline"
            >
              Inspect →
            </.link>
          </div>
        </article>
      </div>
    </section>
    """
  end

  # --- Detail View --------------------------------------------------------

  attr :workspace, :map, required: true
  attr :writable?, :boolean, default: true
  attr :dataset, :map, required: true
  attr :revision, :map, required: true
  attr :active_runs, :list, required: true
  attr :settings, :map, default: nil
  attr :detail_tab, :atom, default: :lineage
  attr :selected_doc_path, :string, default: nil
  attr :selected_doc, :map, default: nil
  attr :doc_error, :string, default: nil
  attr :checksum_report, :map, default: nil
  attr :dry_boot_report, :map, default: nil
  attr :last_booted_run, :map, default: nil

  def detail_view(assigns) do
    default_ref = assigns.settings && assigns.settings.default_dataset_ref
    is_default? = default_ref == assigns.revision.ref
    assigns = assign(assigns, :is_default?, is_default?)

    ~H"""
    <section id="frozen-detail" class="space-y-5">
      <.active_runs_strip runs={@active_runs} writable?={@writable?} />

      <%!-- Revision Header Card --%>
      <div class="rounded-panel border border-border bg-white p-5">
        <div class="flex flex-wrap items-start justify-between gap-4">
          <div class="min-w-0 flex-1 space-y-1.5">
            <div class="flex flex-wrap items-center gap-2">
              <span class="rounded-badge bg-surface px-2 py-0.5 font-mono text-[12px] font-semibold text-ink">
                {@revision.ref}
              </span>
              <.verification_badge status={@revision.verification_status} />
              <span
                :if={@is_default?}
                id="revision-default-badge"
                class="rounded-pill border border-pine-border bg-pine-bg px-2 py-0.5 text-[11px] font-semibold text-pine-fg"
              >
                Workspace default
              </span>
            </div>

            <p :if={@revision.description} class="text-[14px] text-ink-2">
              {@revision.description}
            </p>

            <div class="flex flex-wrap items-center gap-3 text-[12px] text-muted">
              <span>Generator: <b class="text-ink-2">{@revision.generator_kind}</b></span>
              <span>Size: <b class="font-mono text-ink-2">{format_bytes(@revision.total_bytes)}</b></span>
              <span>Files: <b class="text-ink-2">{length(@revision.files)}</b></span>
              <span :if={@revision.verified_at}>
                Verified: <b class="font-mono text-ink-2">{@revision.verified_at}</b>
              </span>
            </div>
          </div>

          <form id="frozen-revision-form" phx-change="select_revision" class="flex items-center gap-2">
            <label for="revision-select" class="text-[12px] font-semibold text-muted">
              Revision
            </label>
            <select
              id="revision-select"
              name="revision"
              class="h-8 rounded-control border border-border-strong bg-white px-2.5 font-mono text-[12px] text-ink"
            >
              <option
                :for={rev <- @dataset.revisions}
                value={rev.revision}
                selected={rev.revision == @revision.revision}
              >
                @{rev.revision} ({rev.verification_status})
              </option>
            </select>
          </form>
        </div>

        <div
          :if={@last_booted_run}
          id="frozen-boot-notice"
          class="mt-4 rounded-control border border-pine-border bg-pine-bg/60 px-3 py-2 text-[12.5px] text-pine-fg"
        >
          Booted temporary <b>{@last_booted_run.engine}</b>
          lease <span class="font-mono">#{@last_booted_run.id}</span>:
          <span class="font-mono">{@last_booted_run.database_url_redacted}</span>
        </div>

        <div
          :if={@dry_boot_report}
          id="frozen-dry-boot-report"
          class={[
            "mt-4 rounded-control border px-3 py-2 text-[12.5px]",
            @dry_boot_report[:error] && "border-error-border bg-error-bg text-error-fg",
            !@dry_boot_report[:error] && "border-pine-border bg-pine-bg text-pine-fg"
          ]}
        >
          <%= if @dry_boot_report[:error] do %>
            Dry-boot verification failed: {@dry_boot_report[:error]}
          <% else %>
            Dry-boot verification passed ({@dry_boot_report[:boot]}
            <span :if={@dry_boot_report[:engine]}>on {@dry_boot_report[:engine]}</span>).
          <% end %>
        </div>
      </div>

      <%!-- 4-Tab Bar --%>
      <div class="flex flex-wrap items-center gap-1 border-b border-border" role="tablist">
        <.detail_tab_button tab={:lineage} active={@detail_tab} label="Lineage & Parameters" />
        <.detail_tab_button
          tab={:revisions}
          active={@detail_tab}
          label={"Revisions (#{length(@dataset.revisions)})"}
        />
        <.detail_tab_button
          tab={:files}
          active={@detail_tab}
          label={"Files & Checksums (#{length(@revision.files)})"}
        />
        <.detail_tab_button
          tab={:docs}
          active={@detail_tab}
          label={"Usage Docs (#{length(@revision.usage_docs)})"}
        />
      </div>

      <%!-- Tab Panels --%>
      <div
        :if={@detail_tab == :lineage}
        id="frozen-tab-lineage"
        class="grid grid-cols-1 gap-4 lg:grid-cols-2"
      >
        <.kv_panel title="Parameters" data={@revision.parameters} empty="No declared parameters." />
        <.kv_panel title="Source & Lineage" data={@revision.source} empty="No source metadata." />
        <.kv_panel
          title="Requirements"
          data={@revision.requirements}
          empty="No runtime requirements."
        />
        <.kv_panel
          title="Provenance & Validation"
          data={Map.merge(@revision.provenance || %{}, @revision.validation || %{})}
          empty="No provenance or validation notes."
        />
      </div>

      <div
        :if={@detail_tab == :revisions}
        id="frozen-tab-revisions"
        class="rounded-panel border border-border bg-white"
      >
        <table class="w-full text-left text-[12.5px]">
          <thead class="border-b border-border bg-surface text-[11.5px] font-semibold uppercase tracking-wide text-muted">
            <tr>
              <th class="px-4 py-2.5">Revision</th>
              <th class="px-4 py-2.5">Status</th>
              <th class="px-4 py-2.5">Formats</th>
              <th class="px-4 py-2.5">Size</th>
              <th class="px-4 py-2.5 text-right">Action</th>
            </tr>
          </thead>
          <tbody class="divide-y divide-border">
            <tr :for={rev <- @dataset.revisions} id={"revision-row-#{rev.revision}"}>
              <td class="px-4 py-2.5 font-mono font-semibold text-ink">@{rev.revision}</td>
              <td class="px-4 py-2.5"><.verification_badge status={rev.verification_status} /></td>
              <td class="px-4 py-2.5 font-mono text-[12px] text-ink-2">
                {Enum.join(rev.formats, ", ")}
              </td>
              <td class="px-4 py-2.5 font-mono text-muted">{format_bytes(rev.total_bytes)}</td>
              <td class="px-4 py-2.5 text-right">
                <.link
                  patch={
                    ~p"/workspaces/#{@workspace.id}/frozen-data/#{@dataset.id}?revision=#{rev.revision}"
                  }
                  class="font-semibold text-pine-fg hover:underline"
                >
                  {if rev.revision == @revision.revision, do: "Viewing", else: "Select"}
                </.link>
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <div :if={@detail_tab == :files} id="frozen-tab-files" class="space-y-3">
        <div
          :if={@checksum_report}
          id="frozen-checksum-report"
          class={[
            "rounded-control border px-3.5 py-2.5 text-[12.5px]",
            @checksum_report.status == :verified && "border-pine-border bg-pine-bg text-pine-fg",
            @checksum_report.status != :verified && "border-error-border bg-error-bg text-error-fg"
          ]}
        >
          Last streaming verification: <b class="uppercase">{@checksum_report.status}</b>
          <span class="ml-2 font-mono text-[11.5px]">({@checksum_report.verified_at})</span>
        </div>

        <div class="rounded-panel border border-border bg-white">
          <table class="w-full text-left text-[12.5px]">
            <thead class="border-b border-border bg-surface text-[11.5px] font-semibold uppercase tracking-wide text-muted">
              <tr>
                <th class="px-4 py-2.5">Path</th>
                <th class="px-4 py-2.5">Role</th>
                <th class="px-4 py-2.5">Format</th>
                <th class="px-4 py-2.5">Bytes</th>
                <th class="px-4 py-2.5">SHA-256</th>
              </tr>
            </thead>
            <tbody class="divide-y divide-border">
              <tr :for={file <- @revision.files}>
                <td class="px-4 py-2.5 font-mono text-ink">{file["path"]}</td>
                <td class="px-4 py-2.5 font-mono text-[11.5px] text-ink-2">{file["role"]}</td>
                <td class="px-4 py-2.5 font-mono text-[11.5px] text-ink-2">{file["format"]}</td>
                <td class="px-4 py-2.5 font-mono text-muted">{format_bytes(file["bytes"])}</td>
                <td class="px-4 py-2.5 font-mono text-[11px] text-muted">
                  {String.slice(file["sha256"] || "", 0, 16)}…
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <p class="text-[12px] text-muted">
          Payload data files are metadata-only in the browser and never exposed over HTTP.
        </p>
      </div>

      <div
        :if={@detail_tab == :docs}
        id="frozen-tab-docs"
        class="grid grid-cols-1 gap-4 lg:grid-cols-4"
      >
        <div class="rounded-panel border border-border bg-white p-3">
          <h3 class="text-[12px] font-semibold uppercase tracking-wide text-muted">
            Usage &amp; Evidence Docs
          </h3>
          <p :if={@revision.usage_docs == []} class="mt-2 text-[12.5px] text-muted">
            No Markdown usage documents declared in this revision.
          </p>
          <ul :if={@revision.usage_docs != []} class="mt-2 space-y-1">
            <li :for={doc <- @revision.usage_docs}>
              <button
                type="button"
                phx-click="select_doc"
                phx-value-path={doc["path"]}
                class={[
                  "w-full rounded-control px-2.5 py-1.5 text-left font-mono text-[12px]",
                  @selected_doc_path == doc["path"] && "bg-pine-bg font-semibold text-pine-fg",
                  @selected_doc_path != doc["path"] && "text-ink-2 hover:bg-surface"
                ]}
              >
                {doc["path"]}
              </button>
            </li>
          </ul>
        </div>

        <div class="rounded-panel border border-border bg-white p-5 lg:col-span-3">
          <div
            :if={@doc_error}
            class="rounded-control border border-error-border bg-error-bg px-3 py-2 text-[12.5px] text-error-fg"
          >
            {@doc_error}
          </div>
          <div :if={@selected_doc} id="frozen-usage-doc-body" class="prose prose-sm max-w-none">
            <Markdown.markdown content={@selected_doc.content} />
          </div>
          <p :if={is_nil(@selected_doc) and is_nil(@doc_error)} class="text-[13px] text-muted">
            Select a usage or evidence document to preview its contents.
          </p>
        </div>
      </div>
    </section>
    """
  end

  # --- Link Folder Modal --------------------------------------------------

  attr :root_input, :string, default: ""
  attr :resolved_root, :string, required: true
  attr :custom_set?, :boolean, default: false
  attr :error, :string, default: nil

  def root_modal(assigns) do
    ~H"""
    <div
      id="frozen-root-modal"
      role="dialog"
      aria-modal="true"
      aria-labelledby="frozen-root-modal-title"
      class="fixed inset-0 z-40 flex items-center justify-center bg-ink/40 p-4"
    >
      <div class="w-full max-w-lg rounded-panel border border-border bg-white p-5 shadow-lg">
        <h2 id="frozen-root-modal-title" class="font-display text-[17px] font-semibold text-ink">
          Link Frozen Data folder
        </h2>
        <p class="mt-1 text-[13px] text-muted">
          Choose an existing directory outside all Git repositories in this workspace.
        </p>

        <div
          :if={@error}
          id="frozen-root-modal-error"
          class="mt-3 rounded-control border border-error-border bg-error-bg px-3 py-2 text-[12.5px] text-error-fg"
        >
          {@error}
        </div>

        <form id="frozen-root-form" phx-submit="save_root" class="mt-4 space-y-3">
          <div>
            <label for="frozen-root-input" class="block text-[12px] font-semibold text-ink-2">
              Absolute directory path
            </label>
            <input
              id="frozen-root-input"
              type="text"
              name="root_path"
              value={@root_input}
              placeholder={@resolved_root}
              class="mt-1 h-9 w-full rounded-control border border-border-strong bg-white px-3 font-mono text-[12.5px] text-ink focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
            />
          </div>

          <div class="flex flex-wrap items-center justify-between gap-2 pt-2">
            <button
              :if={@custom_set?}
              id="reset-root-btn"
              type="button"
              phx-click="reset_root"
              class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface"
            >
              Reset to default
            </button>
            <div class="ml-auto flex items-center gap-2">
              <button
                type="button"
                phx-click="close_modal"
                class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface"
              >
                Cancel
              </button>
              <button
                id="save-root-btn"
                type="submit"
                class="inline-flex h-8 items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
              >
                Save folder
              </button>
            </div>
          </div>
        </form>
      </div>
    </div>
    """
  end

  # --- Private Subcomponents & Formatters ---------------------------------

  attr :status, :string, required: true

  defp verification_badge(assigns) do
    ~H"""
    <span class={[
      "rounded-badge px-1.5 py-0.5 text-[10.5px] font-semibold capitalize",
      @status == "verified" && "bg-pine-bg text-pine-fg",
      @status == "tampered" && "bg-error-bg text-error-fg",
      @status == "incomplete" && "bg-caution-bg text-caution-fg",
      @status not in ~w(verified tampered incomplete) && "bg-surface text-muted"
    ]}>
      {@status}
    </span>
    """
  end

  attr :tab, :atom, required: true
  attr :active, :atom, required: true
  attr :label, :string, required: true

  defp detail_tab_button(assigns) do
    ~H"""
    <button
      id={"frozen-tab-btn-#{@tab}"}
      type="button"
      role="tab"
      aria-selected={to_string(@tab == @active)}
      phx-click="select_tab"
      phx-value-tab={Atom.to_string(@tab)}
      class={[
        "border-b-2 px-3.5 py-2 text-[13px] font-semibold transition-colors",
        @tab == @active && "border-pine text-ink",
        @tab != @active && "border-transparent text-muted hover:text-ink"
      ]}
    >
      {@label}
    </button>
    """
  end

  attr :title, :string, required: true
  attr :data, :map, required: true
  attr :empty, :string, required: true

  defp kv_panel(assigns) do
    entries =
      (assigns.data || %{})
      |> Enum.sort_by(fn {k, _} -> to_string(k) end)

    assigns = assign(assigns, :entries, entries)

    ~H"""
    <div class="rounded-panel border border-border bg-white p-4">
      <h3 class="text-[12.5px] font-semibold uppercase tracking-wide text-muted">{@title}</h3>
      <p :if={@entries == []} class="mt-2 text-[13px] text-muted">{@empty}</p>
      <dl :if={@entries != []} class="mt-3 space-y-2 text-[12.5px]">
        <div
          :for={{k, v} <- @entries}
          class="flex items-start justify-between gap-4 border-b border-border/60 pb-1.5 last:border-0"
        >
          <dt class="font-mono text-muted">{to_string(k)}</dt>
          <dd class="break-all text-right font-mono text-ink">{format_value(v)}</dd>
        </div>
      </dl>
    </div>
    """
  end

  defp format_value(v) when is_binary(v), do: v
  defp format_value(v) when is_number(v) or is_boolean(v), do: to_string(v)
  defp format_value(v), do: Jason.encode!(v)

  defp format_bytes(bytes) when is_integer(bytes) and bytes >= 1_048_576 do
    "#{Float.round(bytes / 1_048_576, 1)} MB"
  end

  defp format_bytes(bytes) when is_integer(bytes) and bytes >= 1_024 do
    "#{Float.round(bytes / 1_024, 1)} KB"
  end

  defp format_bytes(bytes) when is_integer(bytes), do: "#{bytes} B"
  defp format_bytes(_), do: "0 B"
end
