defmodule FactoryHarnessUiWeb.FrozenDataLive.Components do
  @moduledoc """
  Functional HEEx components for PAL Frozen Data (Concept C — Prompt-to-Freeze
  Hero & Editorial Integrity Workbench).

  Strict CSP: zero inline `style=` attributes anywhere in this module.
  Zero single-border rounded boxes: left/top accent rails use square corners.
  All Markdown usage documentation is rendered through `FactoryHarnessUiWeb.Markdown`.
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUiWeb.Markdown

  @freeze_starters [
    {"Stripe checkout & billing",
     "Seed 12 accounts across free, team, and past-due enterprise plans with 48 historical Stripe invoices"},
    {"Multi-tenant RBAC",
     "Create 3 isolated tenant organizations with owner, admin, member, and viewer roles plus pending invites"},
    {"Blank onboarding state",
     "Minimal post-signup database with zero projects for empty-state and first-run onboarding QA"},
    {"High-volume search",
     "Seed 500 records across 10 categories to verify pagination, filtering, and query latency"}
  ]

  # --- Active Ephemeral Leases Rail ---------------------------------------

  attr :runs, :list, required: true
  attr :writable?, :boolean, default: true
  attr :compact?, :boolean, default: false

  def active_runs_strip(assigns) do
    ~H"""
    <section
      :if={@runs != []}
      id="frozen-active-runs"
      class={[
        "border-l-[3px] border-l-pine bg-pine-bg/45",
        @compact? && "space-y-2.5 px-3 py-2.5",
        not @compact? && "space-y-2.5 px-4 py-3"
      ]}
    >
      <div class="flex flex-wrap items-center justify-between gap-2">
        <div class="flex items-center gap-2">
          <span class="inline-block h-2 w-2 rounded-full bg-pine" aria-hidden="true"></span>
          <h2 class="text-[12.5px] font-semibold text-ink">
            <%= if @compact? do %>
              Active workspace {if length(@runs) == 1, do: "lease", else: "leases"} ({length(@runs)})
            <% else %>
              Active ephemeral {if length(@runs) == 1, do: "lease", else: "leases"} ({length(@runs)})
            <% end %>
          </h2>
        </div>
        <span :if={not @compact?} class="font-mono text-[10.5px] text-muted">
          Loopback-only · Passwords never persisted
        </span>
      </div>

      <div class="space-y-2">
        <div
          :for={run <- @runs}
          id={"frozen-run-#{run.id}"}
          class={[
            "min-w-0 overflow-hidden rounded-control border border-border bg-white text-[12px]",
            @compact? && "flex flex-col gap-2 p-2.5",
            not @compact? && "flex flex-wrap items-center justify-between gap-2.5 px-3 py-2"
          ]}
        >
          <div class="min-w-0 flex-1 space-y-1">
            <div class="flex flex-wrap items-center gap-1.5">
              <span class="max-w-full truncate font-mono text-[11.5px] font-semibold text-ink">
                frozen:{run.dataset_id}@{run.revision}
              </span>
              <span class="rounded-pill border border-border bg-canvas px-1.5 py-0.5 font-mono text-[10px] text-ink-2">
                {run.engine}
              </span>
              <span class={[
                "rounded-pill px-1.5 py-0.5 font-mono text-[10px] font-semibold capitalize",
                run.status == "ready" && "border border-pine-border bg-pine-bg text-pine-fg",
                run.status != "ready" && "border border-caution-border bg-caution-bg text-caution-fg"
              ]}>
                {run.status}
              </span>
              <span class="font-mono text-[10.5px] text-muted">owner: {run.owner_kind}</span>
            </div>
            <p
              title={run.database_url_redacted || "Preparing database…"}
              class="max-w-full truncate font-mono text-[11px] text-muted"
            >
              {run.database_url_redacted || "Preparing database…"}
            </p>
          </div>

          <button
            :if={@writable?}
            id={"stop-frozen-run-#{run.id}"}
            type="button"
            phx-click="release_run"
            phx-value-id={run.id}
            class={[
              "inline-flex h-7 shrink-0 cursor-pointer items-center justify-center rounded-control border border-error-border bg-white px-2.5 text-[11.5px] font-semibold text-error-fg hover:bg-error-bg",
              @compact? && "w-full"
            ]}
          >
            Stop &amp; clean up
          </button>
        </div>
      </div>
    </section>
    """
  end

  # --- Catalog View: Prompt-to-Freeze Hero + Leases + Hairline Table ------

  attr :workspace, :map, required: true
  attr :writable?, :boolean, default: true
  attr :modal_open?, :boolean, default: false
  attr :freeze_brief, :string, default: ""
  attr :datasets, :list, required: true
  attr :diagnostics, :list, required: true
  attr :capped?, :boolean, default: false
  attr :active_runs, :list, required: true
  attr :settings, :map, default: nil
  attr :resolved_root, :string, required: true
  attr :query, :string, default: ""

  def catalog_view(assigns) do
    default_ref = assigns.settings && assigns.settings.default_dataset_ref
    hero_primary? = assigns.writable? and not assigns.modal_open?

    assigns =
      assigns
      |> assign(:default_ref, default_ref)
      |> assign(:hero_primary?, hero_primary?)
      |> assign(:starters, @freeze_starters)

    ~H"""
    <section id="frozen-catalog" class="space-y-5">
      <%!-- Prompt-to-Freeze Hero --%>
      <div
        id="frozen-prompt-hero"
        class="border-t-2 border-t-pine border-b border-border bg-canvas px-5 py-4"
      >
        <div class="flex flex-wrap items-center justify-between gap-2">
          <strong class="text-[14px] font-semibold text-ink">
            Freeze a new reproducible test dataset
          </strong>
          <span class="font-mono text-[11px] text-muted">
            <%= if @writable? do %>
              Launches /frozen-data-create Research thread · Stored outside Git repos
            <% else %>
              Read-only workspace · Viewing frozen datasets
            <% end %>
          </span>
        </div>

        <form
          id="frozen-hero-form"
          phx-change="freeze_brief_change"
          phx-submit="freeze_new_dataset"
          class="mt-3"
        >
          <div class="flex flex-col gap-2.5 rounded-panel border border-border-strong bg-white p-2.5 focus-within:border-pine focus-within:ring-2 focus-within:ring-pine/15 sm:flex-row sm:items-end">
            <label for="freeze-prompt-input" class="sr-only">
              Describe the dataset state to freeze
            </label>
            <textarea
              id="freeze-prompt-input"
              name="brief"
              rows="2"
              disabled={not @writable?}
              placeholder="Describe the seeded accounts, billing states, or edge cases you want captured into an immutable test database…"
              class="min-h-[42px] w-full flex-1 resize-none border-0 bg-transparent px-1 py-0.5 text-[13.5px] leading-relaxed text-ink placeholder:text-muted focus:outline-none disabled:opacity-60"
            >{@freeze_brief}</textarea>
            <button
              :if={@writable?}
              id="freeze-new-dataset-btn"
              type="button"
              phx-click="freeze_new_dataset"
              phx-disable-with="Starting…"
              class={[
                "inline-flex h-8 shrink-0 cursor-pointer items-center justify-center rounded-control px-3.5 text-[12.5px] font-semibold transition-colors",
                @hero_primary? && "bg-cta text-white hover:bg-cta-hover",
                not @hero_primary? &&
                  "border border-border-strong bg-white text-ink-2 hover:bg-canvas"
              ]}
            >
              Freeze dataset →
            </button>
          </div>
        </form>

        <div :if={@writable?} class="mt-2.5 flex flex-wrap items-center gap-1.5">
          <span class="font-mono text-[10.5px] text-muted">Common fixtures:</span>
          <button
            :for={{label, starter_brief} <- @starters}
            type="button"
            phx-click="pick_freeze_starter"
            phx-value-brief={starter_brief}
            class="inline-flex h-6 cursor-pointer items-center rounded-pill border border-border-strong bg-white px-2.5 text-[11px] font-medium text-ink-2 transition-colors hover:border-pine-border hover:bg-pine-bg hover:text-pine-fg"
          >
            {label}
          </button>
        </div>
      </div>

      <%!-- Active Ephemeral Leases Rail --%>
      <.active_runs_strip runs={@active_runs} writable?={@writable?} />

      <%!-- Store Root, Default Fixture & Search Strip --%>
      <div class="flex flex-wrap items-center justify-between gap-3">
        <div class="flex min-w-0 flex-wrap items-center gap-2.5 text-[12px]">
          <div class="min-w-0 truncate">
            <span class="text-muted">Store root:</span>
            <span id="frozen-root-path" class="ml-1 font-mono text-[11.5px] text-ink">
              {@resolved_root}
            </span>
          </div>

          <div
            :if={@default_ref}
            id="frozen-default-pill"
            class="inline-flex items-center gap-1.5 rounded-pill border border-pine-border bg-pine-bg px-2.5 py-0.5 text-[11px] font-semibold text-pine-fg"
          >
            <span>Default:</span>
            <span class="font-mono">{@default_ref}</span>
            <button
              :if={@writable?}
              id="clear-default-fixture-btn"
              type="button"
              phx-click="clear_default"
              class="ml-0.5 cursor-pointer rounded px-1 text-[11px] hover:bg-white/60"
              aria-label="Clear default fixture"
            >
              ×
            </button>
          </div>
        </div>

        <form id="frozen-search-form" phx-change="search_datasets" class="w-full sm:w-64">
          <label for="frozen-search-input" class="sr-only">Filter frozen datasets</label>
          <input
            id="frozen-search-input"
            type="search"
            name="q"
            value={@query}
            placeholder="Search ID, tag, format, or summary…"
            class="h-8 w-full rounded-control border border-border-strong bg-white px-3 text-[12.5px] text-ink placeholder:text-muted focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
          />
        </form>
      </div>

      <%!-- Honest Diagnostics Banner --%>
      <div
        :if={@diagnostics != [] or @capped?}
        id="frozen-diagnostics-banner"
        role="status"
        class="border-l-[3px] border-l-caution-fg bg-caution-bg px-4 py-3 text-[12.5px] text-caution-fg"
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
        class="border-l-[3px] border-l-border-strong bg-canvas px-6 py-8"
      >
        <p class="text-[15px] font-semibold text-ink">
          {if @query != "", do: "No matching frozen datasets", else: "No frozen datasets yet"}
        </p>
        <p class="mt-1 max-w-xl text-[13px] text-muted">
          <%= if @query != "" do %>
            Try clearing your search filter or describe a new fixture in the prompt bar above.
          <% else %>
            Describe the seeded database state you want above to launch a Research capture thread, or link an existing Frozen Data folder outside your Git repositories.
          <% end %>
        </p>
      </div>

      <%!-- High-Density Hairline Datasets Table --%>
      <div :if={@datasets != []} class="overflow-x-auto border-t border-border">
        <table id="frozen-datasets-table" class="w-full border-collapse text-left text-[13px]">
          <thead>
            <tr class="border-b border-border bg-canvas font-mono text-[10.5px] font-semibold uppercase tracking-[0.04em] text-muted">
              <th class="w-[215px] px-3 py-2.5">Dataset</th>
              <th class="w-[175px] px-3 py-2.5">Status &amp; Engine</th>
              <th class="px-3 py-2.5">Seeded State</th>
              <th class="w-[150px] px-3 py-2.5">Size &amp; Revs</th>
              <th class="w-[175px] px-3 py-2.5 text-right">Actions</th>
            </tr>
          </thead>
          <tbody class="divide-y divide-border">
            <tr
              :for={item <- @datasets}
              id={"frozen-card-#{item.id}"}
              class="transition-colors hover:bg-canvas/70"
            >
              <td class="px-3 py-3 align-middle">
                <.link
                  patch={~p"/workspaces/#{@workspace.id}/frozen-data/#{item.id}"}
                  class="font-mono text-[13px] font-bold text-ink hover:text-pine-fg hover:underline"
                >
                  {item.id}
                </.link>
                <div class="mt-0.5 flex items-center gap-1.5 font-mono text-[11px] text-muted">
                  <span>@{item.latest_revision}</span>
                  <span
                    :if={@default_ref == item.latest_ref}
                    class="font-semibold text-pine-fg"
                  >
                    · Default
                  </span>
                </div>
              </td>

              <td class="px-3 py-3 align-middle">
                <div class="flex flex-wrap items-center gap-1.5">
                  <.verification_badge status={item.verification_status} />
                  <span
                    :for={fmt <- Enum.take(item.formats, 2)}
                    class="whitespace-nowrap rounded-pill border border-border bg-canvas px-2 py-0.5 font-mono text-[10.5px] text-ink-2"
                  >
                    {fmt}
                  </span>
                </div>
              </td>

              <td class="px-3 py-3 align-middle text-ink-2">
                <p :if={item.description} class="line-clamp-2 leading-relaxed">
                  {item.description}
                </p>
                <div
                  :if={item.tags != []}
                  class="mt-1 flex flex-wrap gap-1.5 font-mono text-[10.5px] text-muted"
                >
                  <span :for={tag <- Enum.take(item.tags, 4)}>#{tag}</span>
                </div>
              </td>

              <td class="whitespace-nowrap px-3 py-3 align-middle font-mono text-[11.5px] text-muted">
                {format_bytes(item.total_bytes)} · {item.revision_count} {if item.revision_count ==
                                                                               1,
                                                                             do: "rev",
                                                                             else: "revs"}
              </td>

              <td class="px-3 py-3 text-right align-middle">
                <div class="inline-flex items-center justify-end gap-1.5">
                  <% bootable? = item.verification_status not in ["tampered", "incomplete"] %>
                  <button
                    :if={@writable?}
                    id={"boot-catalog-db-#{item.id}"}
                    type="button"
                    phx-click="boot_catalog_db"
                    phx-value-ref={item.latest_ref}
                    disabled={not bootable?}
                    phx-disable-with="Booting…"
                    class={[
                      "inline-flex h-7 items-center rounded-control border px-2.5 text-[11.5px] font-semibold transition-colors",
                      bootable? &&
                        "cursor-pointer border-pine-border bg-pine-bg text-pine-fg hover:bg-pine hover:text-white",
                      not bootable? &&
                        "cursor-not-allowed border-border bg-canvas text-muted opacity-50"
                    ]}
                  >
                    Boot DB
                  </button>
                  <.link
                    patch={~p"/workspaces/#{@workspace.id}/frozen-data/#{item.id}"}
                    class="inline-flex h-7 items-center rounded-control border border-border-strong bg-white px-2.5 text-[11.5px] font-semibold text-ink-2 hover:bg-canvas hover:text-ink"
                  >
                    Inspect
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

  # --- Editorial Integrity Workbench (Concept C Detail) -------------------

  attr :workspace, :map, required: true
  attr :writable?, :boolean, default: true
  attr :modal_open?, :boolean, default: false
  attr :drawer_open?, :boolean, default: true
  attr :dataset, :map, required: true
  attr :revision, :map, required: true
  attr :active_runs, :list, required: true
  attr :settings, :map, default: nil
  attr :detail_tab, :atom, default: :docs
  attr :selected_doc_path, :string, default: nil
  attr :selected_doc, :map, default: nil
  attr :doc_error, :string, default: nil
  attr :checksum_report, :map, default: nil
  attr :dry_boot_report, :map, default: nil
  attr :last_booted_run, :map, default: nil

  def detail_view(assigns) do
    default_ref = assigns.settings && assigns.settings.default_dataset_ref
    is_default? = default_ref == assigns.revision.ref
    bootable? = assigns.revision.verification_status not in ["tampered", "incomplete"]
    boot_primary? = assigns.writable? and bootable? and not assigns.modal_open?

    assigns =
      assigns
      |> assign(:is_default?, is_default?)
      |> assign(:bootable?, bootable?)
      |> assign(:boot_primary?, boot_primary?)

    ~H"""
    <section id="frozen-detail" class="flex min-h-0 min-w-0 flex-1 overflow-hidden">
      <%!-- Left/Center Editorial Reading & Inspection Column --%>
      <div class="flex min-h-0 min-w-0 flex-1 flex-col bg-white">
        <%!-- 42px Seam-Aligned Underline Tab Bar --%>
        <div class="flex h-[42px] shrink-0 items-center justify-between gap-4 border-b border-border bg-canvas/60 px-6">
          <div class="flex h-full items-stretch gap-5" role="tablist" aria-label="Revision views">
            <.detail_tab_button
              tab={:docs}
              active={@detail_tab}
              label={"Usage & Accounts (#{length(@revision.usage_docs)})"}
            />
            <.detail_tab_button
              tab={:lineage}
              active={@detail_tab}
              label="Lineage & Params"
            />
            <.detail_tab_button
              tab={:files}
              active={@detail_tab}
              label={"Files & SHA-256 (#{length(@revision.files)})"}
            />
            <.detail_tab_button
              tab={:revisions}
              active={@detail_tab}
              label={"Revisions (#{length(@dataset.revisions)})"}
            />
          </div>

          <div class="hidden shrink-0 items-center gap-2 sm:flex">
            <.verification_badge status={@revision.verification_status} />
            <span class="font-mono text-[11px] text-muted">
              {format_bytes(@revision.total_bytes)}
            </span>
          </div>
        </div>

        <%!-- Scrollable Centered Content --%>
        <div class="min-h-0 flex-1 overflow-y-auto px-6 py-7">
          <%!-- Tab 1: Usage & Accounts (USAGE.md first) --%>
          <div :if={@detail_tab == :docs} id="frozen-tab-docs" class="mx-auto max-w-[740px] space-y-5">
            <div class="flex flex-wrap items-center gap-2 border-b border-border pb-4">
              <span class="rounded-pill border border-border bg-canvas px-2.5 py-0.5 font-mono text-[11px] font-semibold text-ink">
                {@revision.ref}
              </span>
              <span
                :for={fmt <- @revision.formats}
                class="rounded-pill border border-border bg-canvas px-2.5 py-0.5 font-mono text-[11px] text-ink-2"
              >
                {fmt}
              </span>
              <span
                :if={@revision.parameters["service_date"]}
                class="rounded-pill border border-border bg-canvas px-2.5 py-0.5 font-mono text-[11px] text-muted"
              >
                service_date: {@revision.parameters["service_date"]}
              </span>
            </div>

            <p :if={@revision.description} class="text-[14.5px] font-medium leading-relaxed text-ink">
              {@revision.description}
            </p>

            <div
              :if={length(@revision.usage_docs) > 1}
              class="flex flex-wrap items-center gap-1.5 border-b border-border pb-3"
            >
              <button
                :for={doc <- @revision.usage_docs}
                type="button"
                phx-click="select_doc"
                phx-value-path={doc["path"]}
                class={[
                  "inline-flex h-7 cursor-pointer items-center rounded-control border px-2.5 font-mono text-[11.5px] transition-colors",
                  @selected_doc_path == doc["path"] &&
                    "border-pine-border bg-pine-bg font-semibold text-pine-fg",
                  @selected_doc_path != doc["path"] &&
                    "border-border bg-white text-ink-2 hover:bg-canvas"
                ]}
              >
                {doc["path"]}
              </button>
            </div>

            <div
              :if={@doc_error}
              role="alert"
              class="border-l-[3px] border-l-error bg-error-bg px-4 py-2.5 text-[12.5px] text-error-fg"
            >
              {@doc_error}
            </div>

            <article
              :if={@selected_doc}
              id="frozen-usage-doc-body"
              class="prose max-w-none text-[14px] leading-7 text-ink"
            >
              <Markdown.markdown content={@selected_doc.content} />
            </article>

            <div
              :if={is_nil(@selected_doc) and is_nil(@doc_error)}
              class="border-l-[3px] border-l-border-strong bg-canvas px-4 py-4 text-[13px] text-muted"
            >
              No Markdown usage documents declared in this revision. Switch to
              <button
                type="button"
                phx-click="select_tab"
                phx-value-tab="lineage"
                class="cursor-pointer font-semibold text-pine-fg underline"
              >
                Lineage &amp; Params
              </button>
              to inspect parameters and provenance.
            </div>
          </div>

          <%!-- Tab 2: Lineage & Parameters (Borderless Hairline KV Sections) --%>
          <div
            :if={@detail_tab == :lineage}
            id="frozen-tab-lineage"
            class="mx-auto max-w-[780px] space-y-6"
          >
            <div class="flex flex-wrap items-center gap-2 border-b border-border pb-4">
              <span class="rounded-pill border border-border bg-canvas px-2.5 py-0.5 font-mono text-[11px] font-semibold text-ink">
                {@revision.ref}
              </span>
              <span class="font-mono text-[11.5px] text-muted">
                Generator: {@revision.generator_kind}
              </span>
              <span :if={@revision.verified_at} class="font-mono text-[11.5px] text-muted">
                · Verified {@revision.verified_at}
              </span>
            </div>

            <div class="grid grid-cols-1 gap-x-8 gap-y-6 md:grid-cols-2">
              <.kv_section
                title="Parameters"
                data={@revision.parameters}
                empty="No declared parameters."
              />
              <.kv_section
                title="Source & Lineage"
                data={@revision.source}
                empty="No source metadata."
              />
              <.kv_section
                title="Requirements"
                data={@revision.requirements}
                empty="No runtime requirements."
              />
              <.kv_section
                title="Provenance & Validation"
                data={Map.merge(@revision.provenance || %{}, @revision.validation || %{})}
                empty="No provenance or validation notes."
              />
            </div>
          </div>

          <%!-- Tab 3: Files & SHA-256 Checksums --%>
          <div
            :if={@detail_tab == :files}
            id="frozen-tab-files"
            class="mx-auto max-w-[820px] space-y-4"
          >
            <div
              :if={@checksum_report}
              id="frozen-checksum-report"
              class={[
                "border-l-[3px] px-4 py-2.5 text-[12.5px]",
                @checksum_report.status == :verified && "border-l-pine bg-pine-bg/60 text-pine-fg",
                @checksum_report.status != :verified && "border-l-error bg-error-bg text-error-fg"
              ]}
            >
              Last streaming verification: <b class="uppercase">{@checksum_report.status}</b>
              <span class="ml-2 font-mono text-[11.5px]">({@checksum_report.verified_at})</span>
            </div>

            <div class="overflow-x-auto border-t border-border">
              <table class="w-full border-collapse text-left text-[12.5px]">
                <thead>
                  <tr class="border-b border-border bg-canvas font-mono text-[10.5px] font-semibold uppercase tracking-[0.04em] text-muted">
                    <th class="px-3 py-2.5">Path</th>
                    <th class="px-3 py-2.5">Role</th>
                    <th class="px-3 py-2.5">Format</th>
                    <th class="px-3 py-2.5">Size</th>
                    <th class="px-3 py-2.5">SHA-256</th>
                  </tr>
                </thead>
                <tbody class="divide-y divide-border">
                  <tr :for={file <- @revision.files} class="hover:bg-canvas/70">
                    <td class="px-3 py-2.5 font-mono text-ink">{file["path"]}</td>
                    <td class="px-3 py-2.5 font-mono text-[11.5px] text-ink-2">{file["role"]}</td>
                    <td class="px-3 py-2.5 font-mono text-[11.5px] text-ink-2">{file["format"]}</td>
                    <td class="whitespace-nowrap px-3 py-2.5 font-mono text-muted">
                      {format_bytes(file["bytes"])}
                    </td>
                    <td class="px-3 py-2.5 font-mono text-[11px] text-muted">
                      {String.slice(file["sha256"] || "", 0, 16)}…
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>

            <p class="font-mono text-[11.5px] text-muted">
              Payload data files are metadata-only in the browser and never exposed over HTTP.
            </p>
          </div>

          <%!-- Tab 4: Revisions History --%>
          <div
            :if={@detail_tab == :revisions}
            id="frozen-tab-revisions"
            class="mx-auto max-w-[820px]"
          >
            <div class="overflow-x-auto border-t border-border">
              <table class="w-full border-collapse text-left text-[12.5px]">
                <thead>
                  <tr class="border-b border-border bg-canvas font-mono text-[10.5px] font-semibold uppercase tracking-[0.04em] text-muted">
                    <th class="px-3 py-2.5">Revision</th>
                    <th class="px-3 py-2.5">Status</th>
                    <th class="px-3 py-2.5">Formats</th>
                    <th class="px-3 py-2.5">Size</th>
                    <th class="px-3 py-2.5 text-right">Action</th>
                  </tr>
                </thead>
                <tbody class="divide-y divide-border">
                  <tr
                    :for={rev <- @dataset.revisions}
                    id={"revision-row-#{rev.revision}"}
                    class="hover:bg-canvas/70"
                  >
                    <td class="px-3 py-2.5 font-mono font-semibold text-ink">@{rev.revision}</td>
                    <td class="px-3 py-2.5">
                      <.verification_badge status={rev.verification_status} />
                    </td>
                    <td class="px-3 py-2.5 font-mono text-[12px] text-ink-2">
                      {Enum.join(rev.formats, ", ")}
                    </td>
                    <td class="whitespace-nowrap px-3 py-2.5 font-mono text-muted">
                      {format_bytes(rev.total_bytes)}
                    </td>
                    <td class="px-3 py-2.5 text-right">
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
          </div>
        </div>
      </div>

      <%!-- Right Slide-Over Integrity & Ephemeral Boot Drawer --%>
      <aside
        :if={@drawer_open?}
        id="frozen-integrity-drawer"
        aria-label="Integrity verification and ephemeral database controls"
        class="flex w-[350px] shrink-0 flex-col border-l border-border bg-canvas/40"
      >
        <div class="flex h-[42px] shrink-0 items-center justify-between border-b border-border bg-canvas px-4">
          <span class="text-[12px] font-bold text-ink">Integrity &amp; Ephemeral Boot</span>
          <button
            id="close-drawer-btn"
            type="button"
            phx-click="toggle_drawer"
            class="inline-flex h-6 cursor-pointer items-center rounded-control border border-border-strong bg-white px-2 text-[11px] font-semibold text-ink-2 hover:bg-canvas hover:text-ink"
          >
            Close
          </button>
        </div>

        <div class="min-h-0 flex-1 space-y-5 overflow-x-hidden overflow-y-auto p-4 text-[12.5px]">
          <%!-- Boot & Verification Controls --%>
          <div class="space-y-2">
            <button
              :if={@writable?}
              id="boot-temp-db-btn"
              type="button"
              phx-click="boot_temp_db"
              disabled={not @bootable?}
              phx-disable-with="Booting DB…"
              class={[
                "inline-flex h-9 w-full items-center justify-center rounded-control px-3 text-[12.5px] font-semibold transition-colors",
                @boot_primary? && "cursor-pointer bg-cta text-white hover:bg-cta-hover",
                not @boot_primary? &&
                  "cursor-not-allowed border border-border bg-canvas text-muted opacity-55"
              ]}
            >
              Boot temporary DB
            </button>

            <div class="grid grid-cols-2 gap-1.5">
              <button
                id="verify-checksums-btn"
                type="button"
                phx-click="verify_checksums"
                disabled={not @writable?}
                phx-disable-with="Checking…"
                class="inline-flex h-8 cursor-pointer items-center justify-center rounded-control border border-border-strong bg-white px-2.5 text-[11.5px] font-semibold text-ink hover:bg-canvas disabled:cursor-not-allowed disabled:opacity-50"
              >
                Verify SHA-256
              </button>
              <button
                id="dry-boot-verify-btn"
                type="button"
                phx-click="dry_boot_verify"
                disabled={not @writable?}
                phx-disable-with="Testing…"
                class="inline-flex h-8 cursor-pointer items-center justify-center rounded-control border border-border-strong bg-white px-2.5 text-[11.5px] font-semibold text-ink hover:bg-canvas disabled:cursor-not-allowed disabled:opacity-50"
              >
                Dry-boot check
              </button>
            </div>

            <button
              :if={@writable?}
              id="set-default-fixture-btn"
              type="button"
              phx-click="set_default"
              phx-value-ref={@revision.ref}
              class={[
                "inline-flex h-8 w-full cursor-pointer items-center justify-center rounded-control border px-3 text-[12px] font-semibold transition-colors",
                @is_default? && "border-pine-border bg-pine-bg text-pine-fg",
                not @is_default? &&
                  "border-border-strong bg-white text-ink-2 hover:bg-canvas hover:text-ink"
              ]}
            >
              {if @is_default?, do: "Workspace default ✓", else: "Set as workspace default"}
            </button>
          </div>

          <%!-- Booted Lease Notice --%>
          <div
            :if={@last_booted_run}
            id="frozen-boot-notice"
            class="border-l-[3px] border-l-pine bg-white px-3 py-2.5 text-[12px] text-pine-fg"
          >
            <p class="font-semibold">
              Booted temporary {@last_booted_run.engine} lease #{@last_booted_run.id}
            </p>
            <p class="mt-0.5 break-all font-mono text-[11px] text-ink-2">
              {@last_booted_run.database_url_redacted}
            </p>
          </div>

          <%!-- Dry-Boot Verification Report --%>
          <div
            :if={@dry_boot_report}
            id="frozen-dry-boot-report"
            class={[
              "border-l-[3px] px-3 py-2.5 text-[12px]",
              @dry_boot_report[:error] && "border-l-error bg-error-bg text-error-fg",
              !@dry_boot_report[:error] && "border-l-pine bg-white text-pine-fg"
            ]}
          >
            <%= if @dry_boot_report[:error] do %>
              <p class="font-semibold">Dry-boot verification failed</p>
              <p class="mt-0.5 text-ink-2">{@dry_boot_report[:error]}</p>
            <% else %>
              <p class="font-semibold">
                Dry-boot passed ({@dry_boot_report[:boot]}
                <span :if={@dry_boot_report[:engine]}>on {@dry_boot_report[:engine]}</span>)
              </p>
            <% end %>
          </div>

          <%!-- Active Ephemeral Leases inside Drawer --%>
          <.active_runs_strip runs={@active_runs} writable?={@writable?} compact?={true} />

          <%!-- Quick Reference Metadata --%>
          <div class="space-y-2 border-t border-border pt-4">
            <h3 class="font-mono text-[10.5px] font-semibold uppercase tracking-wide text-muted">
              Revision Summary
            </h3>
            <dl class="divide-y divide-border font-mono text-[11.5px]">
              <div class="flex flex-col gap-0.5 py-1.5">
                <dt class="text-[10.5px] text-muted">ref</dt>
                <dd class="truncate font-semibold text-ink" title={@revision.ref}>
                  {@revision.ref}
                </dd>
              </div>
              <div class="flex items-start justify-between gap-3 py-1.5">
                <dt class="text-muted">generator</dt>
                <dd class="text-right text-ink">{@revision.generator_kind}</dd>
              </div>
              <div class="flex items-start justify-between gap-3 py-1.5">
                <dt class="text-muted">size</dt>
                <dd class="text-right text-ink">{format_bytes(@revision.total_bytes)}</dd>
              </div>
              <div class="flex items-start justify-between gap-3 py-1.5">
                <dt class="text-muted">files</dt>
                <dd class="text-right text-ink">{length(@revision.files)}</dd>
              </div>
              <div :if={@revision.verified_at} class="flex items-start justify-between gap-3 py-1.5">
                <dt class="text-muted">verified</dt>
                <dd class="text-right text-ink">{@revision.verified_at}</dd>
              </div>
            </dl>
          </div>
        </div>
      </aside>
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
      class="fixed inset-0 z-40 flex items-center justify-center bg-dark/50 p-6 backdrop-blur-xs"
    >
      <div class="w-full max-w-lg rounded-panel border border-border-strong bg-white p-6 shadow-2xl">
        <h2 id="frozen-root-modal-title" class="font-display text-[18px] font-semibold text-ink">
          Link Frozen Data folder
        </h2>
        <p class="mt-1 text-[13px] text-muted">
          Choose an existing directory outside all Git repositories in this workspace.
        </p>

        <div
          :if={@error}
          id="frozen-root-modal-error"
          role="alert"
          class="mt-3 border-l-[3px] border-l-error bg-error-bg px-3 py-2 text-[12.5px] text-error-fg"
        >
          {@error}
        </div>

        <form id="frozen-root-form" phx-submit="save_root" class="mt-4 space-y-3">
          <div>
            <label for="frozen-root-input" class="block text-[12.5px] font-semibold text-ink">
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
              class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[12px] font-semibold text-ink hover:bg-canvas"
            >
              Reset to default
            </button>
            <div class="ml-auto flex items-center gap-2">
              <button
                type="button"
                phx-click="close_modal"
                class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[12px] font-semibold text-ink hover:bg-canvas"
              >
                Cancel
              </button>
              <button
                id="save-root-btn"
                type="submit"
                class="inline-flex h-8 cursor-pointer items-center rounded-control bg-cta px-3.5 text-[12px] font-semibold text-white hover:bg-cta-hover"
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
      "inline-flex whitespace-nowrap rounded-pill border px-2 py-0.5 font-mono text-[10.5px] font-semibold capitalize",
      @status == "verified" && "border-pine-border bg-pine-bg text-pine-fg",
      @status == "tampered" && "border-error-border bg-error-bg text-error-fg",
      @status == "incomplete" && "border-caution-border bg-caution-bg text-caution-fg",
      @status not in ~w(verified tampered incomplete) &&
        "border-border bg-canvas text-muted"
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
        "flex h-full cursor-pointer items-center border-b-2 text-[12.5px] transition-colors",
        @tab == @active && "border-pine font-semibold text-pine-fg",
        @tab != @active && "border-transparent font-medium text-muted hover:text-ink"
      ]}
    >
      {@label}
    </button>
    """
  end

  attr :title, :string, required: true
  attr :data, :map, required: true
  attr :empty, :string, required: true

  defp kv_section(assigns) do
    entries =
      (assigns.data || %{})
      |> Enum.sort_by(fn {k, _} -> to_string(k) end)

    assigns = assign(assigns, :entries, entries)

    ~H"""
    <div>
      <h3 class="font-mono text-[10.5px] font-semibold uppercase tracking-[0.05em] text-muted">
        {@title}
      </h3>
      <p :if={@entries == []} class="mt-2 text-[12.5px] text-muted">{@empty}</p>
      <dl :if={@entries != []} class="mt-2 divide-y divide-border border-t border-border text-[12px]">
        <div
          :for={{k, v} <- @entries}
          class="flex items-start justify-between gap-4 py-2"
        >
          <dt class="font-mono text-muted">{to_string(k)}</dt>
          <dd class="break-all text-right font-mono font-medium text-ink">{format_value(v)}</dd>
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
