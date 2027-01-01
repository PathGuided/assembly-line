defmodule FactoryHarnessUiWeb.ThreadLive.AccountsComponents do
  @moduledoc """
  Concept B — Unified Connections Ledger + Right-Hand Setup Inspector for `/accounts`.
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUiWeb.ThreadLive.{Helpers, RunnerImagesComponent, SharedComponents}

  attr :github_user, :map, required: true
  attr :planning_clis, :map, required: true
  attr :credential_statuses, :list, required: true
  attr :storage_description, :string, required: true
  attr :editing_credential_provider, :atom, default: nil
  attr :credential_error, :string, default: nil
  attr :primary_cta, :atom, required: true
  attr :back_label, :string, default: "Back"
  attr :model_catalog, :map, default: %{}
  attr :cloud_account, :map, default: nil
  attr :cloud_workspaces, :list, default: []
  attr :cloud_busy, :atom, default: false
  attr :selected_id, :string, default: "key:openrouter"
  attr :filter, :string, default: "all"
  attr :has_workspace, :boolean, default: false
  attr :scan, :any, default: :idle

  def accounts_view(assigns) do
    catalog = Map.get(assigns, :model_catalog) || %{}

    cli_list =
      [:claude, :codex, :agy]
      |> Enum.map(fn key ->
        case Map.get(assigns.planning_clis, key) do
          nil ->
            nil

          cli ->
            entry = Helpers.model_catalog_entry(catalog, cli.command)

            cli
            |> Map.put(:key, key)
            |> Map.put(:catalog_entry, entry)
            |> Map.put(:catalog_status, Helpers.catalog_status_text(entry))
        end
      end)
      |> Enum.reject(&is_nil/1)

    runner_images_enabled? =
      assigns.cloud_account != nil and
        Enum.any?(
          assigns.cloud_account["orgs"] || [],
          &(&1["runner_images_enabled"] == true)
        )

    all_entries =
      build_entries(
        assigns.credential_statuses,
        cli_list,
        assigns.github_user,
        assigns.cloud_account,
        runner_images_enabled?
      )

    flat_entries = Enum.flat_map(all_entries, & &1.items)
    connected_count = Enum.count(flat_entries, & &1.connected?)
    not_connected_count = length(flat_entries) - connected_count

    filtered_groups =
      all_entries
      |> Enum.map(fn group ->
        items =
          Enum.filter(group.items, fn item ->
            case assigns.filter do
              "connected" -> item.connected?
              "needs_setup" -> not item.connected?
              _ -> true
            end
          end)

        %{group | items: items}
      end)
      |> Enum.reject(&(&1.items == []))

    visible_flat = Enum.flat_map(filtered_groups, & &1.items)

    selected_entry =
      Enum.find(visible_flat, &(&1.id == assigns.selected_id)) || List.first(visible_flat)

    assigns =
      assigns
      |> assign(:cli_list, cli_list)
      |> assign(:runner_images_enabled?, runner_images_enabled?)
      |> assign(:filtered_groups, filtered_groups)
      |> assign(:selected_entry, selected_entry)
      |> assign(:total_count, length(flat_entries))
      |> assign(:connected_count, connected_count)
      |> assign(:not_connected_count, not_connected_count)

    ~H"""
    <section
      id="accounts-view"
      aria-label="Accounts and credentials"
      class="@container flex min-h-0 min-w-0 flex-1 flex-col overflow-hidden bg-white"
    >
      <header class="shrink-0 border-b border-border bg-white">
        <div class="flex min-h-[52px] flex-wrap items-center justify-between gap-2 px-5 py-2 sm:px-6">
          <div class="flex min-w-0 items-center gap-2.5">
            <h1 class="truncate font-display text-[17px] font-semibold leading-tight tracking-[-0.015em] text-ink">
              Accounts &amp; credentials
            </h1>
            <span
              :if={@scan == :done}
              id="accounts-rescanned-badge"
              class="hidden rounded-pill bg-pine-bg px-2 py-0.5 text-[11px] font-medium text-pine-fg sm:inline"
            >
              Rescanned
            </span>
          </div>

          <div class="flex shrink-0 items-center gap-2">
            <button
              id="accounts-rescan-btn"
              type="button"
              phx-click="rescan_accounts"
              disabled={is_list(@scan)}
              aria-busy={to_string(is_list(@scan))}
              class="inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-control border border-border bg-white px-3 text-[12px] font-semibold text-ink transition-colors hover:bg-surface-2 disabled:opacity-60"
            >
              <.rescan_icon />
              <span>{if is_list(@scan), do: "Scanning…", else: "Rescan CLIs"}</span>
            </button>
            <.link
              :if={@has_workspace}
              patch={~p"/models"}
              class="hidden h-8 items-center gap-1 rounded-control border border-border bg-white px-3 text-[12px] font-semibold text-pine-fg transition-colors hover:bg-pine-bg sm:inline-flex"
            >
              <span>Models</span>
              <span aria-hidden="true">→</span>
            </.link>
            <button
              type="button"
              phx-click="close_accounts"
              class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border bg-white px-3 text-[12px] font-semibold text-ink-2 transition-colors hover:bg-surface-2"
            >
              {@back_label}
            </button>
          </div>
        </div>

        <nav
          aria-label="Filter connections"
          class="flex h-[40px] items-center justify-between gap-4 overflow-x-auto border-t border-border/80 bg-canvas/55 px-5 text-[12.5px] sm:px-6"
        >
          <div class="flex h-full shrink-0 items-stretch gap-5">
            <button
              :for={
                {id, label} <- [
                  {"all", "All connections (#{@total_count})"},
                  {"connected", "Connected (#{@connected_count})"},
                  {"needs_setup", "Not connected (#{@not_connected_count})"}
                ]
              }
              id={"accounts-filter-#{id}"}
              type="button"
              phx-click="set_accounts_filter"
              phx-value-filter={id}
              aria-current={@filter == id && "page"}
              class={[
                "relative flex h-full shrink-0 cursor-pointer items-center whitespace-nowrap transition-colors",
                @filter == id && "font-semibold text-pine-fg",
                @filter != id && "font-medium text-muted hover:text-ink"
              ]}
            >
              <span>{label}</span>
              <span
                :if={@filter == id}
                class="absolute inset-x-0 bottom-0 h-[2px] bg-pine"
              />
            </button>
          </div>

          <span
            title={@storage_description}
            class="hidden min-w-0 max-w-[320px] truncate font-mono text-[11px] text-muted lg:inline"
          >
            {@storage_description}
          </span>
        </nav>
      </header>

      <div
        :if={@connected_count == 0}
        id="accounts-onboarding-banner"
        class="shrink-0 border-b border-border border-l-[3px] border-l-pine bg-pine-bg/45 px-5 py-2.5 text-[12.5px] text-ink sm:px-6"
      >
        <span class="font-semibold text-pine-fg">Getting started:</span>
        <span>
          Connect <strong class="font-semibold">OpenRouter</strong>
          for workhorse builders and reviewers, or install a local planning CLI (<code class="font-mono text-[11.5px]">claude</code>, <code class="font-mono text-[11.5px]">codex</code>, <code class="font-mono text-[11.5px]">agy</code>) and click <strong class="font-semibold">Rescan CLIs</strong>.
        </span>
      </div>

      <div class="flex min-h-0 flex-1 flex-col overflow-hidden @min-[770px]:flex-row">
        <%!-- Left Connections Ledger --%>
        <div
          id="accounts-ledger"
          class="flex max-h-[45%] min-h-0 w-full shrink-0 flex-col overflow-y-auto border-b border-border bg-white @min-[770px]:max-h-none @min-[770px]:w-[370px] @min-[770px]:border-r @min-[770px]:border-b-0 @min-[920px]:w-[410px]"
        >
          <div :if={@filtered_groups == []} id="accounts-ledger-empty" class="p-6">
            <div class="border-l-[3px] border-l-pine bg-canvas/70 px-4 py-3.5">
              <div class="font-display text-[14.5px] font-semibold text-ink">
                <%= if @filter == "connected" do %>
                  No connections active yet
                <% else %>
                  Every connection is ready
                <% end %>
              </div>
              <p class="mt-1 text-[12.5px] leading-[1.5] text-ink-2">
                <%= if @filter == "connected" do %>
                  Add a provider API key or sign into your local CLIs to start planning, building, and opening pull requests.
                <% else %>
                  All available providers, local CLIs, GitHub identity, and cloud services are connected.
                <% end %>
              </p>
              <button
                id="accounts-reset-filter-btn"
                type="button"
                phx-click="set_accounts_filter"
                phx-value-filter="all"
                class="mt-3 inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[12px] font-semibold text-ink hover:bg-surface-2"
              >
                Show all connections
              </button>
            </div>
          </div>

          <div :for={group <- @filtered_groups}>
            <div class="border-b border-border/80 bg-canvas/45 px-4 py-1.5 text-[11px] font-semibold uppercase tracking-wide text-muted">
              {group.label}
            </div>
            <div class="divide-y divide-border/80 border-b border-border/80">
              <div
                :for={item <- group.items}
                id={item.dom_id}
                class={[
                  "border-l-[3px] transition-colors",
                  @selected_entry && @selected_entry.id == item.id &&
                    "border-l-pine bg-pine-bg/55",
                  ((@selected_entry == nil or @selected_entry.id != item.id) and item.warn?) &&
                    "border-l-waypoint hover:bg-canvas/75",
                  ((@selected_entry == nil or @selected_entry.id != item.id) and not item.warn?) &&
                    "border-l-transparent hover:bg-canvas/75"
                ]}
              >
                <div class="flex items-center justify-between gap-2 px-4 py-2">
                  <button
                    type="button"
                    phx-click="select_account_connection"
                    phx-value-id={item.id}
                    aria-current={to_string(@selected_entry != nil and @selected_entry.id == item.id)}
                    class="min-w-0 flex-1 cursor-pointer text-left rounded-control focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-pine"
                  >
                    <div class="flex flex-wrap items-center gap-1.5">
                      <span class="truncate text-[13px] font-semibold text-ink">
                        {item.title}
                      </span>
                      <span
                        :if={item.badge}
                        class={[
                          "rounded-badge px-1.5 py-0.5 text-[10px] font-semibold",
                          item.badge_tone == :pine && "bg-pine-bg text-pine-fg",
                          item.badge_tone != :pine && "bg-surface-2 text-ink-2"
                        ]}
                      >
                        {item.badge}
                      </span>
                    </div>
                    <div class="mt-0.5 truncate font-mono text-[11px] text-muted">
                      {item.meta}
                    </div>
                    <div
                      :if={item.submeta && item.submeta != ""}
                      class="mt-0.5 truncate text-[11px] text-muted"
                    >
                      {item.submeta}
                    </div>
                  </button>

                  <div class="flex shrink-0 items-center gap-1.5">
                    <%= if item.kind == :key do %>
                      <%= if item.raw.connected do %>
                        <button
                          type="button"
                          phx-click="edit_credential"
                          phx-value-provider={item.raw.provider}
                          class="inline-flex h-6 cursor-pointer items-center rounded-control border border-border bg-white px-2 text-[11px] font-medium text-ink-2 transition-colors hover:bg-surface-2 hover:text-ink"
                        >
                          Replace key
                        </button>
                        <button
                          :if={item.raw.stored_in_app}
                          type="button"
                          phx-click="delete_credential"
                          data-confirm={"Remove the saved #{item.raw.name} key from this device?"}
                          phx-value-provider={item.raw.provider}
                          class="inline-flex h-6 cursor-pointer items-center rounded-control px-1.5 text-[11px] font-medium text-error-fg transition-colors hover:bg-error-bg"
                        >
                          Remove saved key
                        </button>
                      <% else %>
                        <button
                          type="button"
                          phx-click="edit_credential"
                          phx-value-provider={item.raw.provider}
                          class="inline-flex h-6 cursor-pointer items-center rounded-control border border-border bg-white px-2 text-[11px] font-medium text-ink-2 transition-colors hover:bg-surface-2 hover:text-ink"
                        >
                          Connect {item.raw.name}
                        </button>
                      <% end %>
                    <% end %>
                    <span
                      class={[
                        "h-2 w-2 shrink-0 rounded-full",
                        item.connected? && "bg-pine",
                        (not item.connected? and item.warn?) && "bg-waypoint",
                        (not item.connected? and not item.warn?) && "bg-border-strong"
                      ]}
                      title={if item.connected?, do: "Connected", else: "Not connected"}
                    />
                  </div>
                </div>
              </div>
            </div>
          </div>
        </div>

        <%!-- Right-Hand Setup Inspector --%>
        <section
          id="accounts-inspector"
          aria-label="Connection setup and details"
          class="min-h-0 min-w-0 flex-1 overflow-y-auto bg-white [overflow-wrap:anywhere]"
        >
          <%= if @selected_entry do %>
            <.inspector
              entry={@selected_entry}
              storage_description={@storage_description}
              editing_credential_provider={@editing_credential_provider}
              credential_error={@credential_error}
              primary_cta={@primary_cta}
              github_user={@github_user}
              cloud_account={@cloud_account}
              cloud_workspaces={@cloud_workspaces}
              cloud_busy={@cloud_busy}
            />
          <% end %>
          <div
            :if={@runner_images_enabled?}
            hidden={is_nil(@selected_entry) or @selected_entry.kind != :runners}
            class="max-w-[640px] p-6"
          >
            <.live_component
              module={RunnerImagesComponent}
              id="pathguided-runner-images"
              account={@cloud_account}
              workspaces={@cloud_workspaces}
            />
          </div>
        </section>
      </div>
    </section>
    """
  end

  attr :entry, :map, required: true
  attr :storage_description, :string, required: true
  attr :editing_credential_provider, :atom, default: nil
  attr :credential_error, :string, default: nil
  attr :primary_cta, :atom, required: true
  attr :github_user, :map, required: true
  attr :cloud_account, :map, default: nil
  attr :cloud_workspaces, :list, default: []
  attr :cloud_busy, :atom, default: false

  defp inspector(%{entry: %{kind: :key}} = assigns) do
    cred = assigns.entry.raw
    editing? = assigns.editing_credential_provider == cred.provider

    assigns =
      assigns
      |> assign(:cred, cred)
      |> assign(:editing?, editing?)
      |> assign(:guidance, provider_guidance(cred.provider))

    ~H"""
    <div class="border-b border-border bg-canvas/35 px-6 py-4">
      <div class="flex flex-wrap items-center justify-between gap-3">
        <div class="flex flex-wrap items-center gap-2">
          <h2 class="font-display text-[17px] font-semibold text-ink">{@cred.name}</h2>
          <span
            :if={@entry.badge}
            class={[
              "rounded-badge px-2 py-0.5 text-[11px] font-semibold",
              @entry.badge_tone == :pine && "bg-pine-bg text-pine-fg",
              @entry.badge_tone != :pine && "bg-surface-2 text-ink-2"
            ]}
          >
            {@entry.badge}
          </span>
        </div>
        <span class={[
          "inline-flex items-center gap-1.5 text-[12px] font-semibold",
          @cred.connected && "text-pine-fg",
          not @cred.connected && "text-muted"
        ]}>
          <span class={[
            "h-1.5 w-1.5 rounded-full",
            @cred.connected && "bg-pine",
            not @cred.connected && "bg-border-strong"
          ]} />
          {if @cred.connected, do: "Connected", else: "Not connected"}
        </span>
      </div>
      <p class="mt-1 text-[13px] text-ink-2">{@guidance.summary}</p>
    </div>

    <div class="max-w-[620px] space-y-6 p-6">
      <div class={[
        "border-l-[3px] px-4 py-3 text-[13px]",
        @cred.connected && "border-l-pine bg-pine-bg/45",
        not @cred.connected && "border-l-waypoint bg-caution-bg/50"
      ]}>
        <div class={[
          "text-[11px] font-semibold uppercase tracking-wide",
          @cred.connected && "text-pine-fg",
          not @cred.connected && "text-caution-fg"
        ]}>
          Credential provenance
        </div>
        <%= if @cred.connected do %>
          <div class="mt-1 flex flex-wrap items-baseline gap-2">
            <code class="font-mono text-[13px] font-semibold text-ink">{@cred.masked}</code>
            <span class="text-[12.5px] text-muted">via {@cred.source_label}</span>
          </div>
          <p class="mt-1 text-[12.5px] text-muted">
            <%= if @cred.stored_in_app do %>
              Saved in {@storage_description}. Never stored in SQLite or displayed in full again.
            <% else %>
              Auto-discovered locally from Pi settings or your environment — no manual entry needed unless you want to override it.
            <% end %>
          </p>
        <% else %>
          <p class="mt-1 text-[13px] text-ink">
            No key detected in {@storage_description}, <code class="font-mono text-[12px]">~/.pi/agent/</code>, or environment variables.
          </p>
        <% end %>
      </div>

      <div>
        <div class="text-[11.5px] font-semibold uppercase tracking-wide text-muted">
          What this unlocks
        </div>
        <p class="mt-1 text-[13px] text-ink">{@guidance.unlocks}</p>
      </div>

      <div class="border-t border-border pt-5">
        <%= if @editing? do %>
          <form
            id={"credential-form-#{@cred.provider}"}
            phx-submit="save_credential"
            class="space-y-3"
          >
            <input type="hidden" name="credential[provider]" value={@cred.provider} />

            <div
              :if={@credential_error}
              role="alert"
              class="border-l-[3px] border-l-error bg-error-bg/75 px-3 py-2 text-[13px] font-medium text-error-fg"
            >
              {@credential_error}
            </div>

            <div>
              <label
                for={"credential-secret-#{@cred.provider}"}
                class="block text-[13px] font-semibold text-ink"
              >
                {@cred.name} API key
              </label>
              <input
                id={"credential-secret-#{@cred.provider}"}
                name="credential[secret]"
                type="password"
                autocomplete="off"
                required
                placeholder={"Paste your #{@cred.name} API key"}
                class="mt-1 h-9 w-full rounded-control border border-border-strong bg-white px-3 font-mono text-[13px] text-ink placeholder:text-muted focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
              />
              <p class="mt-1 text-[12px] text-muted">
                Saved directly to {@storage_description}. Never stored in SQLite or displayed in full after saving.
              </p>
            </div>

            <div class="flex flex-wrap items-center gap-2">
              <button
                type="submit"
                phx-disable-with="Saving…"
                class={[
                  "inline-flex h-8 cursor-pointer items-center rounded-control px-3.5 text-[12.5px] font-semibold disabled:opacity-60",
                  @primary_cta == :save_credential && "bg-cta text-white hover:bg-cta-hover",
                  @primary_cta != :save_credential &&
                    "border border-border-strong bg-white text-ink hover:bg-surface-2"
                ]}
              >
                Save key
              </button>
              <button
                type="button"
                phx-click="cancel_edit_credential"
                class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border bg-white px-3 text-[12.5px] font-semibold text-ink-2 hover:bg-surface-2"
              >
                Cancel
              </button>
            </div>
          </form>
        <% else %>
          <div class="flex flex-wrap items-center gap-2">
            <button
              id="inspector-edit-cred-btn"
              type="button"
              phx-click="edit_credential"
              phx-value-provider={@cred.provider}
              class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3.5 text-[12.5px] font-semibold text-ink hover:bg-surface-2"
            >
              {if @cred.connected, do: "Replace saved key", else: "Enter #{@cred.name} key"}
            </button>
            <button
              :if={@cred.connected and @cred.stored_in_app}
              id="inspector-delete-cred-btn"
              type="button"
              phx-click="delete_credential"
              data-confirm={"Remove the saved #{@cred.name} key from this device?"}
              phx-value-provider={@cred.provider}
              class="inline-flex h-8 cursor-pointer items-center rounded-control px-3 text-[12.5px] font-medium text-error-fg hover:bg-error-bg"
            >
              Remove saved key
            </button>
          </div>
        <% end %>
      </div>
    </div>
    """
  end

  defp inspector(%{entry: %{kind: :cli}} = assigns) do
    assigns = assign(assigns, :cli, assigns.entry.raw)

    ~H"""
    <div class="border-b border-border bg-canvas/35 px-6 py-4">
      <div class="flex items-center justify-between gap-3">
        <h2 class="font-display text-[17px] font-semibold text-ink">{@cli.name}</h2>
        <span class={[
          "inline-flex items-center gap-1.5 text-[12px] font-semibold",
          @cli.installed && "text-pine-fg",
          not @cli.installed && "text-muted"
        ]}>
          <span class={[
            "h-1.5 w-1.5 rounded-full",
            @cli.installed && "bg-pine",
            not @cli.installed && "bg-border-strong"
          ]} />
          {if @cli.installed, do: "Connected", else: "Not installed"}
        </span>
      </div>
      <p class="mt-1 text-[13px] text-ink-2">
        Invoked locally when thread messages draft or revise pinned spec files using your subscription.
      </p>
    </div>

    <div class="max-w-[620px] space-y-5 p-6 text-[13px]">
      <div class={[
        "border-l-[3px] px-4 py-3",
        @cli.installed && "border-l-pine bg-pine-bg/45",
        not @cli.installed && "border-l-border-strong bg-canvas"
      ]}>
        <div class="text-[11px] font-semibold uppercase tracking-wide text-muted">
          Executable &amp; catalog status
        </div>
        <code class="mt-1 block break-all font-mono text-[13px] font-semibold text-ink">
          {@cli.path || "#{@cli.command} (not found on PATH)"}
        </code>
        <p :if={@cli.installed and @cli.catalog_status != ""} class="mt-1 text-[12.5px] text-muted">
          {@cli.catalog_status}
        </p>
      </div>

      <p class="text-[12.5px] text-muted">
        Install or update <code class="font-mono text-ink">{@cli.command}</code>
        on your machine, then use <strong class="font-semibold text-ink-2">Rescan CLIs</strong>
        in the header to refresh detection and available models.
      </p>
    </div>
    """
  end

  defp inspector(%{entry: %{kind: :github}} = assigns) do
    ~H"""
    <div class="border-b border-border bg-canvas/35 px-6 py-4">
      <div class="flex items-center justify-between gap-3">
        <h2 id="accounts-github-heading" class="font-display text-[17px] font-semibold text-ink">
          GitHub identity
        </h2>
        <span class={[
          "inline-flex items-center gap-1.5 text-[12px] font-semibold",
          (@github_user.authenticated and @github_user.login != nil) && "text-pine-fg",
          not (@github_user.authenticated and @github_user.login != nil) && "text-caution-fg"
        ]}>
          <span class={[
            "h-1.5 w-1.5 rounded-full",
            (@github_user.authenticated and @github_user.login != nil) && "bg-pine",
            not (@github_user.authenticated and @github_user.login != nil) && "bg-waypoint"
          ]} />
          {if @github_user.authenticated and @github_user.login,
            do: "Connected",
            else: "Local mode"}
        </span>
      </div>
      <p class="mt-1 text-[13px] text-ink-2">
        Detected automatically from your local GitHub CLI session for pushing branches and opening pull requests.
      </p>
    </div>

    <div class="max-w-[620px] space-y-5 p-6 text-[13px]">
      <%= if @github_user.authenticated and @github_user.login do %>
        <div class="border-l-[3px] border-l-pine bg-pine-bg/45 px-4 py-3">
          <div class="flex items-center gap-2 font-semibold text-ink">
            <span>@{@github_user.login}</span>
            <span class="rounded-badge bg-white px-1.5 py-0.5 font-mono text-[11px] font-normal text-muted">
              local gh
            </span>
          </div>
          <p class="mt-1 text-[12.5px] text-muted">
            Ready to push branches and open pull requests directly from any thread.
          </p>
        </div>
      <% else %>
        <div class="border-l-[3px] border-l-waypoint bg-caution-bg/50 px-4 py-3">
          <div class="font-semibold text-ink">GitHub CLI is not signed in</div>
          <p class="mt-1 text-[12.5px] text-ink-2">
            Run
            <code class="rounded-badge bg-white px-1.5 py-0.5 font-mono text-[12px] text-ink">
              gh auth login
            </code>
            in your terminal, then click <strong class="font-semibold text-ink">Rescan CLIs</strong>
            to enable one-click pull requests.
          </p>
        </div>
      <% end %>
    </div>
    """
  end

  defp inspector(%{entry: %{kind: :cloud}} = assigns) do
    ~H"""
    <div class="border-b border-border bg-canvas/35 px-6 py-4">
      <div class="flex items-center justify-between gap-3">
        <h2 class="font-display text-[17px] font-semibold text-ink">PathGuided Cloud</h2>
        <span class={[
          "inline-flex items-center gap-1.5 text-[12px] font-semibold",
          @cloud_account != nil && "text-pine-fg",
          is_nil(@cloud_account) && "text-muted"
        ]}>
          <span class={[
            "h-1.5 w-1.5 rounded-full",
            @cloud_account != nil && "bg-pine",
            is_nil(@cloud_account) && "bg-border-strong"
          ]} />
          {if @cloud_account, do: "Signed in", else: "Signed out"}
        </span>
      </div>
      <p class="mt-1 text-[13px] text-ink-2">
        Optional team sync for sharing workspaces, threads, reactions, and organization runner images.
      </p>
    </div>

    <div class="max-w-[640px] p-6">
      <SharedComponents.account
        account={@cloud_account}
        workspaces={@cloud_workspaces}
        busy={@cloud_busy}
      />
    </div>
    """
  end

  defp inspector(%{entry: %{kind: :runners}} = assigns) do
    ~H"""
    <div class="border-b border-border bg-canvas/35 px-6 py-4">
      <h2 class="font-display text-[17px] font-semibold text-ink">Runner images</h2>
      <p class="mt-1 text-[13px] text-ink-2">
        Build local checkout Containerfiles with Podman and publish them to your PathGuided organization.
      </p>
    </div>
    """
  end

  defp build_entries(credentials, clis, github_user, cloud_account, runner_images_enabled?) do
    key_items =
      Enum.map(credentials, fn cred ->
        {badge, tone} =
          case cred.provider do
            :openrouter -> {"Primary gateway", :pine}
            :opencode_go -> {"Low-cost gateway", :neutral}
            _ -> {nil, :neutral}
          end

        meta =
          if cred.connected do
            "#{cred.masked} · #{cred.source_label}"
          else
            "Not connected"
          end

        %{
          id: "key:#{cred.provider}",
          dom_id: "credential-row-#{cred.provider}",
          kind: :key,
          title: cred.name,
          badge: badge,
          badge_tone: tone,
          meta: meta,
          submeta: nil,
          connected?: cred.connected,
          warn?: cred.provider == :openrouter and not cred.connected,
          raw: cred
        }
      end)

    cli_items =
      Enum.map(clis, fn cli ->
        %{
          id: "cli:#{cli.command}",
          dom_id: "cli-row-#{cli.command}",
          kind: :cli,
          title: cli.name,
          badge: nil,
          badge_tone: :neutral,
          meta: cli.path || cli.command,
          submeta: if(cli.installed, do: cli.catalog_status, else: "Not installed"),
          connected?: cli.installed,
          warn?: false,
          raw: cli
        }
      end)

    gh_connected? = github_user.authenticated and not is_nil(github_user.login)

    ship_items =
      [
        %{
          id: "gh:identity",
          dom_id: "account-row-github",
          kind: :github,
          title: "GitHub CLI",
          badge: nil,
          badge_tone: :neutral,
          meta:
            if(gh_connected?,
              do: "@#{github_user.login} · local gh",
              else: "Local mode · Not signed in"
            ),
          submeta: nil,
          connected?: gh_connected?,
          warn?: not gh_connected?,
          raw: github_user
        },
        %{
          id: "cloud:account",
          dom_id: "account-row-cloud",
          kind: :cloud,
          title: "PathGuided Cloud",
          badge: nil,
          badge_tone: :neutral,
          meta:
            if(cloud_account,
              do:
                "#{get_in(cloud_account, ["user", "name"]) || "Signed in"} · #{length(cloud_account["orgs"] || [])} orgs",
              else: "Signed out · Local only"
            ),
          submeta: nil,
          connected?: cloud_account != nil,
          warn?: false,
          raw: cloud_account
        }
      ] ++
        if runner_images_enabled? do
          [
            %{
              id: "cloud:runners",
              dom_id: "account-row-runners",
              kind: :runners,
              title: "Runner Images",
              badge: nil,
              badge_tone: :neutral,
              meta: "Podman organization images",
              submeta: nil,
              connected?: true,
              warn?: false,
              raw: cloud_account
            }
          ]
        else
          []
        end

    [
      %{label: "Build & Review (API Keys)", items: key_items},
      %{label: "Plan (Local CLIs)", items: cli_items},
      %{label: "Ship & Team Sync", items: ship_items}
    ]
  end

  defp provider_guidance(:openrouter) do
    %{
      summary:
        "Primary gateway routing workhorse builders, reviewers, vision, and decision models through a single key.",
      unlocks:
        "OpenRouter workhorse & frontier catalog, Decision routing, Vision, and Utility roles."
    }
  end

  defp provider_guidance(:opencode_go) do
    %{
      summary:
        "Low-cost flat-rate gateway for high-volume coding workhorses. Auto-discovered from ~/.pi/agent/.",
      unlocks: "Flat-rate OpenCode Go builder and reviewer models."
    }
  end

  defp provider_guidance(:subq) do
    %{
      summary: "Direct SubQ provider endpoint for specialized workhorse coding models.",
      unlocks: "SubQ builder and reviewer models."
    }
  end

  defp provider_guidance(_) do
    %{
      summary:
        "Optional direct provider key. Auto-discovers from ~/.pi/agent/ and local environment variables.",
      unlocks: "Direct models hosted by this provider."
    }
  end

  defp rescan_icon(assigns) do
    ~H"""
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
      <path d="M13 8a5 5 0 1 1-1.3-3.3M13 2.8v2.7h-2.7" />
    </svg>
    """
  end
end
