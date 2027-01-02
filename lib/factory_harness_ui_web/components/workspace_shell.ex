defmodule FactoryHarnessUiWeb.WorkspaceShell do
  @moduledoc """
  Canonical Maritime Slate Ink workspace shell and responsive mobile frame
  shared across `ThreadLive` and standalone workspace LiveViews
  (`DesignSystemsLive`, `JourneysLive`, `SkillsLive`, `FrozenDataLive`, `QaLive`).

  Provides:
  - Full-height `60px` far-left Maritime Slate Ink rail (`#182332`) on desktop (`md:flex`):
    PAL brand mark anchored at top-left (`pt-[6px]`), workspace switcher tiles with
    `#EEF4F8` active tile + left pill indicator, optional `+` add workspace action,
    6 workspace tool icons with accessible pure-CSS tooltips (`Files`, `Design Systems`,
    `Journeys`, `Skills`, `Frozen Data`, `QA Suites`), subtle divider, optional Global
    Activity bell, silvery-ivory duotone Models & Settings gear, warm brass-gold
    Accounts key (`#F2C45A`), and optional profile popover slot.
  - Flush-aligned `48px` top command bar (`Search <Workspace>… ⌘K`) + `:topbar_right`
    slot for the Provider Usage Capsule.
  - Responsive mobile top bar + client-side slide-over navigation drawer (`< 768px`)
    hiding desktop-only tools cleanly without requiring per-LiveView server events.
  - Softly elevated rounded white workspace sheet (`md:rounded-[12px]`) housing the
    borderless `240px` Slate Ink sidebar (`#263547`) and main white paper canvas.
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUiWeb.ProviderUsageCapsule
  alias FactoryHarnessUiWeb.ThreadLive.Helpers

  attr :id, :string, required: true
  attr :hook, :string, default: nil
  attr :file_dirty, :string, default: nil
  attr :workspaces, :list, required: true
  attr :workspace, :map, default: nil

  attr :active_nav, :atom,
    default: :threads,
    values: [
      :threads,
      :files,
      :design_systems,
      :journeys,
      :research,
      :skills,
      :tools,
      :frozen_data,
      :qa,
      :settings,
      :activity,
      :models,
      :accounts,
      :environment
    ]

  attr :workspace_switch_suffix, :string, default: nil
  attr :patch_navigation?, :boolean, default: false
  attr :on_add_workspace, :string, default: nil
  attr :on_open_search, :string, default: nil
  attr :on_open_files, :string, default: nil
  attr :on_open_activity, :string, default: nil
  attr :settings_path, :string, default: nil
  attr :accounts_path, :string, default: nil
  attr :freshness_count, :integer, default: 0
  attr :global_needs_count, :integer, default: 0
  attr :unread_workspace_ids, :any, default: MapSet.new()
  attr :sidebar_counts, :map, default: %{}
  attr :workspace_sidebar, :map, default: nil
  attr :search_active?, :boolean, default: false
  attr :provider_usage, :map, default: nil

  slot :topbar_right
  slot :rail_profile
  slot :sidebar
  slot :sidebar_extra
  slot :mobile_drawer_extra
  slot :inner_block, required: true

  def workspace_shell(assigns) do
    settings_active? = assigns.active_nav in [:settings, :models, :environment]
    accounts_active? = assigns.active_nav == :accounts
    activity_active? = assigns.active_nav == :activity
    settings_path = assigns.settings_path || default_settings_path(assigns.workspace)
    accounts_path = assigns.accounts_path || default_accounts_path(assigns.workspace)
    workspace_name = (assigns.workspace && assigns.workspace.name) || "workspace"
    drawer_id = "#{assigns.id}-mobile-drawer"
    menu_btn_id = "#{assigns.id}-mobile-menu-btn"
    sidebar_state = build_sidebar_state(assigns.workspace_sidebar)

    assigns =
      assigns
      |> assign(:settings_active?, settings_active?)
      |> assign(:accounts_active?, accounts_active?)
      |> assign(:activity_active?, activity_active?)
      |> assign(:settings_path, settings_path)
      |> assign(:accounts_path, accounts_path)
      |> assign(:workspace_name, workspace_name)
      |> assign(:drawer_id, drawer_id)
      |> assign(:menu_btn_id, menu_btn_id)
      |> assign(:sidebar_state, sidebar_state)

    ~H"""
    <div
      id={@id}
      phx-hook={@hook}
      data-file-dirty={@file_dirty}
      class="relative flex h-screen w-screen overflow-hidden bg-chrome-rail text-ink antialiased"
    >
      <!-- Desktop 60px Full-Height Maritime Slate Ink Rail -->
      <.rail
        workspaces={@workspaces}
        workspace={@workspace}
        active_nav={@active_nav}
        workspace_switch_suffix={@workspace_switch_suffix}
        patch_navigation?={@patch_navigation?}
        on_add_workspace={@on_add_workspace}
        on_open_files={@on_open_files}
        on_open_activity={@on_open_activity}
        settings_path={@settings_path}
        accounts_path={@accounts_path}
        freshness_count={@freshness_count}
        global_needs_count={@global_needs_count}
        unread_workspace_ids={@unread_workspace_ids}
      >
        <:rail_profile :if={@rail_profile != []}>
          {render_slot(@rail_profile)}
        </:rail_profile>
      </.rail>

      <!-- Right Shell: Top Command Bar + Inset Rounded Workspace Frame -->
      <div class="flex min-h-0 min-w-0 flex-1 flex-col bg-chrome-rail md:pr-2 md:pb-2">
        <!-- Unified Responsive 48px Topbar (Compact Mobile Bar < 768px | Flush Command Bar >= 768px) -->
        <header class="flex h-12 min-w-0 shrink-0 items-center justify-between gap-2 bg-chrome-rail px-2.5 text-chrome-ink md:gap-3.5 md:pl-0 md:pr-1">
          <!-- Mobile-only Menu Toggle + PAL Mark + Workspace Title -->
          <div class="flex min-w-0 flex-1 items-center gap-2 md:hidden">
            <button
              id={@menu_btn_id}
              type="button"
              phx-click={
                JS.remove_class("hidden", to: "##{@drawer_id}")
                |> JS.set_attribute({"aria-expanded", "true"}, to: "##{@menu_btn_id}")
              }
              aria-controls={@drawer_id}
              aria-expanded="false"
              aria-label="Open workspace navigation"
              class="inline-flex h-10 w-10 shrink-0 cursor-pointer items-center justify-center rounded-[8px] text-chrome-ink transition-colors hover:bg-white/10"
            >
              <.menu_icon />
            </button>
            <.link
              navigate={~p"/"}
              aria-label="PathGuided Assembly Line home"
              class="grid h-7 w-7 shrink-0 place-items-center rounded-[7px] bg-pine font-display text-[10.5px] font-bold tracking-[-0.01em] text-[#F4F1EA]"
            >
              PAL
            </.link>
            <span class="truncate font-display text-[15px] font-bold tracking-[-0.01em] text-white">
              {@workspace_name}
            </span>
          </div>

          <!-- Flush-Aligned Search Bar (Desktop shrinkable up to 480px | Mobile 40px quick search icon) -->
          <%= if @workspace do %>
            <%= if @on_open_search do %>
              <button
                id="topbar-search-btn"
                type="button"
                phx-click={@on_open_search}
                aria-label={"Search #{@workspace_name}"}
                aria-current={if @search_active?, do: "page", else: nil}
                class={[
                  "flex h-10 w-10 shrink-0 cursor-pointer items-center justify-center rounded-[8px] transition-colors md:h-[29px] md:min-w-0 md:w-auto md:flex-1 md:shrink md:max-w-[480px] md:justify-between md:gap-2 md:rounded-[7px] md:px-3 md:text-[13px]",
                  @search_active? && "bg-white/[0.22] text-white",
                  !@search_active? &&
                    "bg-white/10 text-chrome-ink hover:bg-white/[0.16] md:bg-white/[0.13] md:hover:bg-white/[0.19]"
                ]}
              >
                <span class="flex items-center md:hidden">
                  <.search_icon />
                </span>
                <span class="hidden truncate text-chrome-ink/90 md:inline">
                  Search {@workspace_name}…
                </span>
                <kbd class="hidden shrink-0 font-mono text-[10.5px] text-chrome-muted md:inline">⌘K</kbd>
              </button>
            <% else %>
              <.link
                id="topbar-search-btn"
                navigate={~p"/workspaces/#{@workspace.id}?view=search"}
                aria-label={"Search #{@workspace_name}"}
                class="flex h-10 w-10 shrink-0 items-center justify-center rounded-[8px] bg-white/10 text-chrome-ink transition-colors hover:bg-white/[0.16] md:h-[29px] md:min-w-0 md:w-auto md:flex-1 md:shrink md:max-w-[480px] md:justify-between md:gap-2 md:rounded-[7px] md:bg-white/[0.13] md:px-3 md:text-[13px] md:hover:bg-white/[0.19]"
              >
                <span class="flex items-center md:hidden">
                  <.search_icon />
                </span>
                <span class="hidden truncate text-chrome-ink/90 md:inline">
                  Search {@workspace_name}…
                </span>
                <kbd class="hidden shrink-0 font-mono text-[10.5px] text-chrome-muted md:inline">⌘K</kbd>
              </.link>
            <% end %>
          <% else %>
            <div class="hidden md:block"></div>
          <% end %>

          <!-- Right-Hand Topbar Slot (Connected Provider Usage Capsule or explicit override) -->
          <div
            :if={@topbar_right != [] or is_map(@provider_usage)}
            class="inline-flex shrink-0 items-center"
          >
            <%= if @topbar_right != [] do %>
              {render_slot(@topbar_right)}
            <% else %>
              <ProviderUsageCapsule.provider_usage_capsule
                id={"#{@id}-provider-usage"}
                usage={@provider_usage}
                accounts_path={@accounts_path}
                patch_navigation?={@patch_navigation?}
              />
            <% end %>
          </div>
        </header>

        <!-- Inset Rounded White Workspace Sheet -->
        <div class="workspace-sheet flex min-h-0 min-w-0 flex-1 overflow-hidden bg-white md:rounded-[12px] md:shadow-[0_4px_20px_rgba(0,0,0,0.22),0_0_0_1px_rgba(255,255,255,0.06)]">
          <%= if @sidebar != [] do %>
            {render_slot(@sidebar)}
          <% else %>
            <.default_sidebar
              :if={@workspace}
              workspace={@workspace}
              active_nav={@active_nav}
              sidebar_state={@sidebar_state}
              sidebar_extra={@sidebar_extra}
            />
          <% end %>

          {render_slot(@inner_block)}
        </div>
      </div>

      <!-- Mobile Slide-Over Navigation Drawer (< 768px, zero server roundtrip via Phoenix.LiveView.JS) -->
      <div
        id={@drawer_id}
        role="dialog"
        aria-modal="true"
        aria-label="Mobile navigation"
        class="fixed inset-0 z-50 hidden md:hidden"
      >
        <div
          phx-click={close_drawer_js(@drawer_id, @menu_btn_id)}
          class="fixed inset-0 bg-black/55 backdrop-blur-[2px]"
          aria-hidden="true"
        >
        </div>

        <nav
          aria-label="Mobile workspace navigation"
          class="relative z-10 flex h-full w-[292px] max-w-[85vw] flex-col bg-chrome-sidebar text-chrome-ink shadow-2xl"
        >
          <div class="flex h-12 shrink-0 items-center justify-between gap-2 bg-chrome-rail px-3.5">
            <div class="flex min-w-0 items-center gap-2">
              <span class="grid h-7 w-7 shrink-0 place-items-center rounded-[7px] bg-pine font-display text-[10.5px] font-bold text-[#F4F1EA]">
                PAL
              </span>
              <span class="truncate font-display text-[15px] font-bold text-white">
                {@workspace_name}
              </span>
            </div>
            <button
              type="button"
              phx-click={close_drawer_js(@drawer_id, @menu_btn_id)}
              aria-label="Close navigation drawer"
              class="inline-flex h-10 w-10 shrink-0 cursor-pointer items-center justify-center rounded-[8px] text-chrome-muted hover:bg-white/10 hover:text-white"
            >
              <.close_icon />
            </button>
          </div>

          <div class="min-h-0 flex-1 space-y-5 overflow-y-auto px-3 py-4">
            <!-- Workspace Switcher Strip -->
            <section :if={@workspaces != []}>
              <div class="mb-2 px-2 text-[11px] font-semibold uppercase tracking-wide text-chrome-muted">
                Workspaces
              </div>
              <div class="flex flex-wrap gap-2 px-1">
                <.link
                  :for={ws <- @workspaces}
                  navigate={workspace_tile_path(ws.id, @workspace_switch_suffix)}
                  phx-click={close_drawer_js(@drawer_id, @menu_btn_id)}
                  class={[
                    "inline-flex min-h-[40px] items-center gap-2 rounded-[8px] px-3 text-[13px] font-semibold transition-colors",
                    @workspace && @workspace.id == ws.id &&
                      "bg-chrome-active-bg text-chrome-active-fg",
                    !(@workspace && @workspace.id == ws.id) &&
                      "bg-white/10 text-chrome-ink hover:bg-white/[0.16]"
                  ]}
                >
                  <span class="font-mono text-[11px] opacity-75">
                    {workspace_initials(ws.name)}
                  </span>
                  <span class="max-w-[140px] truncate">{ws.name}</span>
                </.link>
              </div>
            </section>

            <!-- Mobile Channels & Threads Slot (ThreadLive) or Canonical Sidebar Snapshot -->
            <div :if={@mobile_drawer_extra != []}>
              {render_slot(@mobile_drawer_extra)}
            </div>

            <section :if={@workspace && @mobile_drawer_extra == []} class="space-y-4">
              <div>
                <div class="mb-1.5 px-2 text-[11px] font-semibold uppercase tracking-wide text-chrome-muted">
                  Channels
                </div>
                <div class="space-y-1">
                  <.link
                    navigate={~p"/workspaces/#{@workspace.id}/general"}
                    phx-click={close_drawer_js(@drawer_id, @menu_btn_id)}
                    class="flex min-h-[40px] items-center justify-between rounded-[8px] px-3 text-[14px] text-chrome-ink/90 hover:bg-white/[0.08] hover:text-white"
                  >
                    <span><span class="mr-1.5 font-mono text-chrome-muted">#</span>general</span>
                    <span class="font-mono text-[11px] text-chrome-muted">Plan</span>
                  </.link>
                  <.link
                    navigate={~p"/workspaces/#{@workspace.id}/epics"}
                    phx-click={close_drawer_js(@drawer_id, @menu_btn_id)}
                    class="flex min-h-[40px] items-center justify-between rounded-[8px] px-3 text-[14px] text-chrome-ink/90 hover:bg-white/[0.08] hover:text-white"
                  >
                    <span>Epics</span>
                    <span
                      :if={@sidebar_state.epics_count > 0}
                      class="font-mono text-[11px] text-chrome-muted"
                    >
                      {@sidebar_state.epics_count}
                    </span>
                  </.link>
                </div>
              </div>

              <div :if={@sidebar_state.active_threads != []}>
                <div class="mb-1.5 px-2 text-[11px] font-semibold uppercase tracking-wide text-chrome-muted">
                  Active threads ({length(@sidebar_state.active_threads)})
                </div>
                <div class="space-y-1">
                  <.link
                    :for={t <- @sidebar_state.active_threads}
                    navigate={~p"/workspaces/#{@workspace.id}/threads/#{t.id}"}
                    phx-click={close_drawer_js(@drawer_id, @menu_btn_id)}
                    class={[
                      "flex min-h-[40px] items-center justify-between gap-2 rounded-[8px] px-3 text-[14px] transition-colors",
                      Helpers.needs_attention?(t) &&
                        "font-semibold text-white hover:bg-white/[0.08]",
                      !Helpers.needs_attention?(t) &&
                        "text-chrome-ink/90 hover:bg-white/[0.08] hover:text-white"
                    ]}
                  >
                    <% {prefix, name} = Helpers.display_thread_parts(t) %>
                    <span class="flex min-w-0 items-center gap-1.5">
                      <span class="shrink-0 font-mono text-[12px] opacity-65">#</span>
                      <span class="truncate">
                        <span class="font-normal opacity-75">{prefix}</span>{name}
                      </span>
                    </span>
                    <span
                      :if={Helpers.needs_attention?(t)}
                      class="shrink-0 rounded-pill bg-waypoint px-1.5 py-0.5 text-[10.5px] font-bold leading-none text-white"
                    >
                      {Helpers.status_label(
                        Helpers.effective_thread_status(t, @sidebar_state.live_working_ids)
                      )}
                    </span>
                  </.link>
                </div>
              </div>

              <div :if={@sidebar_state.finished_threads != []}>
                <div class="mb-1.5 px-2 text-[11px] font-semibold uppercase tracking-wide text-chrome-muted">
                  Finished ({length(@sidebar_state.finished_threads)})
                </div>
                <div class="space-y-1">
                  <.link
                    :for={t <- @sidebar_state.finished_threads}
                    navigate={~p"/workspaces/#{@workspace.id}/threads/#{t.id}"}
                    phx-click={close_drawer_js(@drawer_id, @menu_btn_id)}
                    title={"#{t.slug || t.title} · #{Helpers.status_label(t.status)}"}
                    aria-label={"#{t.slug || t.title} (#{Helpers.status_label(t.status)})"}
                    class="flex min-h-[40px] items-center truncate rounded-[8px] px-3 text-[13.5px] text-chrome-muted transition-colors hover:bg-white/[0.08] hover:text-white"
                  >
                    <% {prefix, name} = Helpers.display_thread_parts(t) %>
                    <span class="mr-1.5 font-mono text-[12px] opacity-70" aria-hidden="true">
                      {if t.status == "merged", do: "✓", else: "#"}
                    </span>
                    <span class="truncate">
                      <span class="opacity-80">{prefix}</span>{name}
                    </span>
                  </.link>
                </div>
              </div>
            </section>

            <%!-- Mobile-Friendly Tools (Desktop-only Files/Diff & Design Studio omitted on mobile) --%>
            <section :if={@workspace}>
              <div class="mb-1.5 px-2 text-[11px] font-semibold uppercase tracking-wide text-chrome-muted">
                Tools
              </div>
              <div class="space-y-1">
                <.link
                  :for={
                    {nav_key, label, path} <- [
                      {:journeys, "Journeys", ~p"/workspaces/#{@workspace.id}/journeys"},
                      {:research, "Research", ~p"/workspaces/#{@workspace.id}/research"},
                      {:design_systems, "Design Systems",
                       ~p"/workspaces/#{@workspace.id}/design-systems"},
                      {:skills, "Skills", ~p"/workspaces/#{@workspace.id}/skills"},
                      {:tools, "User Tools", ~p"/workspaces/#{@workspace.id}/tools"},
                      {:frozen_data, "Frozen Data", ~p"/workspaces/#{@workspace.id}/frozen-data"},
                      {:qa, "QA Suites", ~p"/workspaces/#{@workspace.id}/qa"},
                      {:environment, "Environment", ~p"/workspaces/#{@workspace.id}/environment"}
                    ]
                  }
                  navigate={path}
                  phx-click={close_drawer_js(@drawer_id, @menu_btn_id)}
                  class={[
                    "flex min-h-[40px] items-center justify-between rounded-[8px] px-3 text-[14px] transition-colors",
                    @active_nav == nav_key &&
                      "bg-chrome-active-bg font-semibold text-chrome-active-fg",
                    @active_nav != nav_key &&
                      "text-chrome-ink/90 hover:bg-white/[0.08] hover:text-white"
                  ]}
                >
                  <span>{label}</span>
                  <span
                    :if={is_integer(Map.get(@sidebar_counts, nav_key))}
                    class={[
                      "font-mono text-[11px]",
                      @active_nav == nav_key && "text-pine-fg",
                      @active_nav != nav_key && "text-chrome-muted"
                    ]}
                  >
                    {Map.get(@sidebar_counts, nav_key)}
                  </span>
                </.link>
              </div>
            </section>

            <!-- Global Settings & Accounts -->
            <section class="border-t border-white/[0.08] pt-3">
              <div class="mb-1.5 px-2 text-[11px] font-semibold uppercase tracking-wide text-chrome-muted">
                Settings
              </div>
              <div class="space-y-1">
                <.link
                  navigate={@settings_path}
                  phx-click={close_drawer_js(@drawer_id, @menu_btn_id)}
                  class={[
                    "flex min-h-[40px] items-center gap-2.5 rounded-[8px] px-3 text-[14px] transition-colors",
                    @settings_active? &&
                      "bg-chrome-active-bg font-semibold text-chrome-active-fg",
                    !@settings_active? &&
                      "text-chrome-ink/90 hover:bg-white/[0.08] hover:text-white"
                  ]}
                >
                  <.settings_gear_icon />
                  <span>Models &amp; Settings</span>
                </.link>
                <.link
                  navigate={@accounts_path}
                  phx-click={close_drawer_js(@drawer_id, @menu_btn_id)}
                  class={[
                    "flex min-h-[40px] items-center gap-2.5 rounded-[8px] px-3 text-[14px] transition-colors",
                    @accounts_active? &&
                      "bg-chrome-active-bg font-semibold text-chrome-active-fg",
                    !@accounts_active? &&
                      "text-[#F2C45A] hover:bg-white/[0.08]"
                  ]}
                >
                  <.accounts_key_icon />
                  <span>Accounts &amp; Credentials</span>
                </.link>
              </div>
            </section>
          </div>
        </nav>
      </div>
    </div>
    """
  end

  # --- Standalone Reusable 60px Maritime Slate Ink Rail ---

  attr :workspaces, :list, required: true
  attr :workspace, :map, default: nil
  attr :active_nav, :atom, default: :threads
  attr :workspace_switch_suffix, :string, default: nil
  attr :patch_navigation?, :boolean, default: false
  attr :on_add_workspace, :string, default: nil
  attr :on_open_files, :string, default: nil
  attr :on_open_activity, :string, default: nil
  attr :settings_path, :string, default: nil
  attr :accounts_path, :string, default: nil
  attr :freshness_count, :integer, default: 0
  attr :global_needs_count, :integer, default: 0
  attr :unread_workspace_ids, :any, default: MapSet.new()

  slot :rail_profile

  def rail(assigns) do
    settings_active? = assigns.active_nav in [:settings, :models, :environment]
    accounts_active? = assigns.active_nav == :accounts
    activity_active? = assigns.active_nav == :activity
    settings_path = assigns.settings_path || default_settings_path(assigns.workspace)
    accounts_path = assigns.accounts_path || default_accounts_path(assigns.workspace)

    assigns =
      assigns
      |> assign(:settings_active?, settings_active?)
      |> assign(:accounts_active?, accounts_active?)
      |> assign(:activity_active?, activity_active?)
      |> assign(:settings_path, settings_path)
      |> assign(:accounts_path, accounts_path)

    ~H"""
    <nav
      aria-label="Workspaces"
      class="relative z-20 hidden w-[60px] shrink-0 flex-col items-center justify-between gap-2 bg-chrome-rail [@media(max-height:560px)]:overflow-y-auto pt-[6px] pb-[14px] text-chrome-ink md:flex"
    >
      <!-- Top: PAL Brand Mark + Workspaces + Add Workspace -->
      <div class="flex min-h-[126px] w-full flex-col items-center gap-[10px]">
        <%= if @patch_navigation? do %>
          <.link
            patch={~p"/"}
            aria-label="PathGuided Assembly Line (PAL) home"
            title="PathGuided Assembly Line (PAL)"
            class="grid h-9 w-9 shrink-0 place-items-center rounded-[10px] bg-pine font-display text-[12px] font-bold tracking-[-0.01em] text-[#F4F1EA] shadow-[0_2px_8px_rgba(0,0,0,0.22)] transition-transform hover:scale-[1.03]"
          >
            PAL
          </.link>
        <% else %>
          <.link
            navigate={~p"/"}
            aria-label="PathGuided Assembly Line (PAL) home"
            title="PathGuided Assembly Line (PAL)"
            class="grid h-9 w-9 shrink-0 place-items-center rounded-[10px] bg-pine font-display text-[12px] font-bold tracking-[-0.01em] text-[#F4F1EA] shadow-[0_2px_8px_rgba(0,0,0,0.22)] transition-transform hover:scale-[1.03]"
          >
            PAL
          </.link>
        <% end %>

        <ul class="no-scrollbar flex min-h-9 w-full flex-col items-center gap-[10px] overflow-y-auto">
          <li
            :for={{ws, idx} <- Enum.with_index(@workspaces, 1)}
            class="relative flex shrink-0 items-center justify-center"
          >
            <% ws_active? =
              not @settings_active? and not @accounts_active? and not @activity_active? and
                not is_nil(@workspace) and @workspace.id == ws.id %>
            <% unread? = not ws_active? and MapSet.member?(@unread_workspace_ids, ws.id) %>
            <% tile_path = workspace_tile_path(ws.id, @workspace_switch_suffix) %>
            <%= if @patch_navigation? do %>
              <.link
                patch={tile_path}
                data-workspace-tile={ws.id}
                aria-label={ws.name}
                aria-current={if ws_active?, do: "true", else: nil}
                title={"#{ws.name} (⌘#{idx})"}
                class={[
                  "relative grid h-9 w-9 place-items-center rounded-[10px] text-[12px] font-bold tracking-tight transition-colors",
                  ws_active? &&
                    "pal-ws-tile-active bg-chrome-active-bg text-chrome-active-fg shadow-[0_2px_8px_rgba(0,0,0,0.18)]",
                  !ws_active? &&
                    "bg-white/10 text-chrome-ink/90 hover:bg-white/[0.16] hover:text-white"
                ]}
              >
                {workspace_initials(ws.name)}
                <span
                  :if={unread?}
                  class="absolute -right-0.5 -top-0.5 h-2.5 w-2.5 rounded-pill border-[1.5px] border-chrome-rail bg-[#52D19A]"
                  title="Unread activity"
                ></span>
              </.link>
            <% else %>
              <.link
                navigate={tile_path}
                data-workspace-tile={ws.id}
                aria-label={ws.name}
                aria-current={if ws_active?, do: "true", else: nil}
                title={ws.name}
                class={[
                  "relative grid h-9 w-9 place-items-center rounded-[10px] text-[12px] font-bold tracking-tight transition-colors",
                  ws_active? &&
                    "pal-ws-tile-active bg-chrome-active-bg text-chrome-active-fg shadow-[0_2px_8px_rgba(0,0,0,0.18)]",
                  !ws_active? &&
                    "bg-white/10 text-chrome-ink/90 hover:bg-white/[0.16] hover:text-white"
                ]}
              >
                {workspace_initials(ws.name)}
              </.link>
            <% end %>
          </li>
        </ul>

        <button
          :if={@on_add_workspace}
          type="button"
          phx-click={@on_add_workspace}
          data-tip="Add workspace"
          aria-label="Add workspace"
          title="Add workspace"
          class="pal-rail-ico grid h-[34px] w-[34px] shrink-0 cursor-pointer place-items-center rounded-[8px] text-[17px] leading-none text-[#EBF2F9]/[0.86] transition-colors hover:bg-white/[0.08] hover:text-white"
        >
          +
        </button>
      </div>

      <!-- Lower-Middle: 6 Workspace Tool Icons + Divider + Global Settings & Accounts -->
      <div class="flex shrink-0 flex-col items-center gap-1">
        <div :if={@workspace} class="flex flex-col items-center gap-1">
          <!-- 1. Files & Code -->
          <%= if @on_open_files do %>
            <button
              id="sidebar-files-arch-btn"
              type="button"
              phx-click={@on_open_files}
              phx-value-view="files"
              data-tip="Files & Code"
              title="Files & Code"
              aria-label="Files and Code"
              aria-current={if @active_nav == :files, do: "page", else: nil}
              class={[
                "pal-rail-ico grid h-[34px] w-[34px] cursor-pointer place-items-center rounded-[8px] transition-colors",
                @active_nav == :files && "bg-white/[0.15] text-white",
                @active_nav != :files &&
                  "text-[#EBF2F9]/[0.86] hover:bg-white/[0.08] hover:text-white"
              ]}
            >
              <.files_tool_icon />
            </button>
          <% else %>
            <.link
              id="sidebar-files-arch-btn"
              navigate={~p"/workspaces/#{@workspace.id}?view=files"}
              data-tip="Files & Code"
              title="Files & Code"
              aria-label="Files and Code"
              aria-current={if @active_nav == :files, do: "page", else: nil}
              class={[
                "pal-rail-ico grid h-[34px] w-[34px] place-items-center rounded-[8px] transition-colors",
                @active_nav == :files && "bg-white/[0.15] text-white",
                @active_nav != :files &&
                  "text-[#EBF2F9]/[0.86] hover:bg-white/[0.08] hover:text-white"
              ]}
            >
              <.files_tool_icon />
            </.link>
          <% end %>

          <!-- 2. Design Systems -->
          <.link
            id="rail-design-systems"
            navigate={~p"/workspaces/#{@workspace.id}/design-systems"}
            data-tip="Design Systems"
            title="Design Systems"
            aria-label="Design Systems"
            aria-current={if @active_nav == :design_systems, do: "page", else: nil}
            class={[
              "pal-rail-ico grid h-[34px] w-[34px] place-items-center rounded-[8px] transition-colors",
              @active_nav == :design_systems && "bg-white/[0.15] text-white",
              @active_nav != :design_systems &&
                "text-[#EBF2F9]/[0.86] hover:bg-white/[0.08] hover:text-white"
            ]}
          >
            <.design_systems_tool_icon />
          </.link>

          <!-- 3. Journeys -->
          <.link
            id="rail-journeys"
            navigate={~p"/workspaces/#{@workspace.id}/journeys"}
            data-tip="Journeys"
            title="Journeys"
            aria-label="Journeys"
            aria-current={if @active_nav == :journeys, do: "page", else: nil}
            class={[
              "pal-rail-ico grid h-[34px] w-[34px] place-items-center rounded-[8px] transition-colors",
              @active_nav == :journeys && "bg-white/[0.15] text-white",
              @active_nav != :journeys &&
                "text-[#EBF2F9]/[0.86] hover:bg-white/[0.08] hover:text-white"
            ]}
          >
            <.journeys_tool_icon />
          </.link>

          <!-- 3b. Research Topics -->
          <.link
            id="rail-research"
            navigate={~p"/workspaces/#{@workspace.id}/research"}
            data-tip="Research Topics"
            title="Research Topics"
            aria-label="Research Topics"
            aria-current={if @active_nav == :research, do: "page", else: nil}
            class={[
              "pal-rail-ico grid h-[34px] w-[34px] place-items-center rounded-[8px] transition-colors",
              @active_nav == :research && "bg-white/[0.15] text-white",
              @active_nav != :research &&
                "text-[#EBF2F9]/[0.86] hover:bg-white/[0.08] hover:text-white"
            ]}
          >
            <.research_tool_icon />
          </.link>

          <!-- 4. Skills -->
          <.link
            id="rail-skills"
            navigate={~p"/workspaces/#{@workspace.id}/skills"}
            data-tip="Skills"
            title="Skills"
            aria-label="Skills"
            aria-current={if @active_nav == :skills, do: "page", else: nil}
            class={[
              "pal-rail-ico grid h-[34px] w-[34px] place-items-center rounded-[8px] transition-colors",
              @active_nav == :skills && "bg-white/[0.15] text-white",
              @active_nav != :skills &&
                "text-[#EBF2F9]/[0.86] hover:bg-white/[0.08] hover:text-white"
            ]}
          >
            <.skills_tool_icon />
          </.link>

          <!-- 4b. Secret-Safe User Tools -->
          <.link
            id="rail-tools"
            navigate={~p"/workspaces/#{@workspace.id}/tools"}
            data-tip="User Tools"
            title="User Tools"
            aria-label="User Tools"
            aria-current={if @active_nav == :tools, do: "page", else: nil}
            class={[
              "pal-rail-ico grid h-[34px] w-[34px] place-items-center rounded-[8px] transition-colors",
              @active_nav == :tools && "bg-white/[0.15] text-white",
              @active_nav != :tools &&
                "text-[#EBF2F9]/[0.86] hover:bg-white/[0.08] hover:text-white"
            ]}
          >
            <.user_tools_icon />
          </.link>

          <!-- 5. Frozen Data -->
          <.link
            id="rail-frozen-data"
            navigate={~p"/workspaces/#{@workspace.id}/frozen-data"}
            data-tip="Frozen Data"
            title="Frozen Data"
            aria-label="Frozen Data"
            aria-current={if @active_nav == :frozen_data, do: "page", else: nil}
            class={[
              "pal-rail-ico grid h-[34px] w-[34px] place-items-center rounded-[8px] transition-colors",
              @active_nav == :frozen_data && "bg-white/[0.15] text-white",
              @active_nav != :frozen_data &&
                "text-[#EBF2F9]/[0.86] hover:bg-white/[0.08] hover:text-white"
            ]}
          >
            <.frozen_data_tool_icon />
          </.link>

          <!-- 6. QA Suites -->
          <.link
            id="rail-qa"
            navigate={~p"/workspaces/#{@workspace.id}/qa"}
            data-tip="QA Suites"
            title="QA Suites"
            aria-label="QA Suites"
            aria-current={if @active_nav == :qa, do: "page", else: nil}
            class={[
              "pal-rail-ico grid h-[34px] w-[34px] place-items-center rounded-[8px] transition-colors",
              @active_nav == :qa && "bg-white/[0.15] text-white",
              @active_nav != :qa &&
                "text-[#EBF2F9]/[0.86] hover:bg-white/[0.08] hover:text-white"
            ]}
          >
            <.qa_tool_icon />
          </.link>
        </div>

        <div :if={@workspace} class="my-[5px] h-px w-[22px] bg-white/[0.12]" aria-hidden="true"></div>

        <!-- Optional Global Activity Bell (ThreadLive) -->
        <button
          :if={@on_open_activity}
          id="rail-activity-btn"
          type="button"
          phx-click={@on_open_activity}
          data-tip={
            if @global_needs_count > 0,
              do: "Global Activity (#{@global_needs_count} need you)",
              else: "Global Activity"
          }
          aria-label={
            if @global_needs_count > 0,
              do: "Global Activity (#{@global_needs_count} need you)",
              else: "Global Activity"
          }
          aria-current={if @activity_active?, do: "page", else: nil}
          title={
            if @global_needs_count > 0,
              do: "Global Activity · #{@global_needs_count} need you",
              else: "Global Activity"
          }
          class={[
            "pal-rail-ico relative grid h-[34px] w-[34px] cursor-pointer place-items-center rounded-[8px] transition-colors",
            @activity_active? && "bg-white/[0.15] text-white",
            !@activity_active? &&
              "text-[#E4ECF5]/[0.88] hover:bg-white/[0.08] hover:text-white"
          ]}
        >
          <.bell_icon />
          <span
            :if={@global_needs_count > 0}
            id="rail-needs-badge"
            class="absolute right-0 top-0 flex h-[14px] min-w-[14px] items-center justify-center rounded-pill bg-waypoint px-1 font-mono text-[9px] font-bold text-white"
          >
            {@global_needs_count}
          </span>
        </button>

        <!-- Models & Settings Gear (Crisp Silvery-Ivory Duotone) -->
        <%= if @patch_navigation? do %>
          <.link
            id="rail-settings-link"
            patch={@settings_path}
            data-tip="Models & Settings"
            aria-label={
              if @freshness_count > 0,
                do: "Settings (#{@freshness_count} model updates available)",
                else: "Models and Settings"
            }
            aria-current={if @settings_active?, do: "page", else: nil}
            title={
              if @freshness_count > 0,
                do: "Models & Settings · #{@freshness_count} model update(s) available",
                else: "Models & Settings"
            }
            class={[
              "pal-rail-ico relative grid h-[34px] w-[34px] place-items-center rounded-[8px] transition-colors",
              @settings_active? && "bg-white/[0.15] text-white",
              !@settings_active? &&
                "text-[#E4ECF5]/[0.88] hover:bg-white/[0.08] hover:text-white"
            ]}
          >
            <.settings_gear_icon />
            <span
              :if={@freshness_count > 0}
              id="rail-models-freshness-badge"
              class="absolute right-0.5 top-0.5 flex h-[14px] min-w-[14px] items-center justify-center rounded-pill bg-pine px-1 font-mono text-[9px] font-bold text-white"
            >
              {@freshness_count}
            </span>
          </.link>
        <% else %>
          <.link
            id="rail-settings-link"
            navigate={@settings_path}
            data-tip="Models & Settings"
            aria-label="Models and Settings"
            aria-current={if @settings_active?, do: "page", else: nil}
            title="Models & Settings"
            class={[
              "pal-rail-ico relative grid h-[34px] w-[34px] place-items-center rounded-[8px] transition-colors",
              @settings_active? && "bg-white/[0.15] text-white",
              !@settings_active? &&
                "text-[#E4ECF5]/[0.88] hover:bg-white/[0.08] hover:text-white"
            ]}
          >
            <.settings_gear_icon />
          </.link>
        <% end %>

        <!-- Accounts & Credentials Key (Warm Brass-Gold #F2C45A) -->
        <%= if @patch_navigation? do %>
          <.link
            id="rail-accounts-link"
            patch={@accounts_path}
            data-tip="Accounts & Credentials"
            aria-label="Accounts and Credentials"
            aria-current={if @accounts_active?, do: "page", else: nil}
            title="Accounts & Credentials"
            class={[
              "pal-rail-ico grid h-[34px] w-[34px] place-items-center rounded-[8px] text-[#F2C45A] transition-colors",
              @accounts_active? && "bg-white/[0.15]",
              !@accounts_active? && "hover:bg-white/[0.08]"
            ]}
          >
            <.accounts_key_icon />
          </.link>
        <% else %>
          <.link
            id="rail-accounts-link"
            navigate={@accounts_path}
            data-tip="Accounts & Credentials"
            aria-label="Accounts and Credentials"
            aria-current={if @accounts_active?, do: "page", else: nil}
            title="Accounts & Credentials"
            class={[
              "pal-rail-ico grid h-[34px] w-[34px] place-items-center rounded-[8px] text-[#F2C45A] transition-colors",
              @accounts_active? && "bg-white/[0.15]",
              !@accounts_active? && "hover:bg-white/[0.08]"
            ]}
          >
            <.accounts_key_icon />
          </.link>
        <% end %>

        <!-- Optional Profile Monogram / Popover Slot (ThreadLive) -->
        <div :if={@rail_profile != []} class="mt-0.5">
          {render_slot(@rail_profile)}
        </div>
      </div>
    </nav>
    """
  end

  # --- Canonical 240px Borderless Slate Ink Sidebar (for Standalone Workspace LiveViews) ---

  attr :workspace, :map, required: true
  attr :active_nav, :atom, required: true
  attr :sidebar_state, :map, required: true
  attr :sidebar_extra, :list, default: []

  defp default_sidebar(assigns) do
    ~H"""
    <aside
      id="left-sidebar"
      aria-label="Workspace navigation"
      class="relative hidden w-[240px] shrink-0 flex-col overflow-hidden bg-chrome-sidebar text-[13.5px] text-chrome-ink md:flex"
    >
      <!-- Zone 1: Workspace Name + New Thread -->
      <div class="flex h-[52px] shrink-0 items-center justify-between gap-2 px-4">
        <.link
          navigate={~p"/workspaces/#{@workspace.id}"}
          title={@workspace.name}
          class="truncate font-display text-[16.5px] font-bold tracking-[-0.01em] text-white hover:text-chrome-ink"
        >
          {@workspace.name}
        </.link>
        <.link
          id="sidebar-new-thread-link"
          navigate={~p"/workspaces/#{@workspace.id}?view=new-thread"}
          aria-label="New spec thread"
          title="New thread"
          class="grid h-[30px] w-[30px] shrink-0 place-items-center rounded-[8px] bg-white/[0.11] text-white transition-colors hover:bg-white/[0.18]"
        >
          <.plus_icon />
        </.link>
      </div>

      <!-- Zone 2: Scrollable Channels, Active Threads, Inline Epics & Finished Disclosure -->
      <div class="min-h-0 flex-1 space-y-4 overflow-y-auto px-2.5 pb-3 pt-0.5">
        <ul class="space-y-0.5">
          <li>
            <.link
              id="sidebar-general-link"
              navigate={~p"/workspaces/#{@workspace.id}/general"}
              class="flex h-[31px] items-center justify-between rounded-[7px] px-2.5 text-chrome-ink/90 transition-colors hover:bg-white/[0.08] hover:text-white"
            >
              <span class="flex items-center gap-1.5">
                <span class="font-mono text-[12px] opacity-65">#</span>
                <span>general</span>
              </span>
              <span class="font-mono text-[11px] text-chrome-muted">Plan</span>
            </.link>
          </li>
        </ul>

        <!-- Active Threads -->
        <section>
          <div class="mb-1 flex items-center justify-between gap-1 px-2.5">
            <h3 class="text-[12px] font-semibold text-chrome-muted">Active threads</h3>
            <span
              :if={@sidebar_state.needs_count > 0}
              id="sidebar-needs-count"
              class="inline-flex h-4 min-w-4 items-center justify-center rounded-pill bg-waypoint px-1 font-mono text-[10px] font-bold leading-none text-white"
              title={"#{@sidebar_state.needs_count} thread(s) need attention"}
            >
              {@sidebar_state.needs_count}
            </span>
          </div>

          <%= if @sidebar_state.threads == [] do %>
            <div class="mx-1 border-l-[3px] border-l-white/25 bg-white/[0.06] px-3 py-2 text-[12px] leading-[1.45] text-chrome-muted">
              No threads yet. Start one with <span class="font-semibold text-white">+</span> above.
            </div>
          <% else %>
            <p
              :if={@sidebar_state.active_threads == []}
              class="px-2.5 py-1 text-[12.5px] text-chrome-muted"
            >
              No active threads.
            </p>
            <ul :if={@sidebar_state.active_threads != []} class="space-y-0.5">
              <li :for={t <- @sidebar_state.active_threads}>
                <% {prefix, name} = Helpers.display_thread_parts(t) %>
                <% effective_status =
                  Helpers.effective_thread_status(t, @sidebar_state.live_working_ids) %>
                <% needs? = Helpers.needs_attention?(t) %>
                <% working? = Helpers.working_thread?(t, @sidebar_state.live_working_ids) %>
                <.link
                  navigate={~p"/workspaces/#{@workspace.id}/threads/#{t.id}"}
                  title={"##{prefix}#{name} · #{Helpers.repo_basename(t.repo_path)}"}
                  class={[
                    "flex h-[31px] items-center justify-between gap-2 rounded-[7px] px-2.5 -outline-offset-2 transition-colors",
                    needs? && "font-semibold text-white hover:bg-white/[0.08]",
                    !needs? && "text-chrome-ink/90 hover:bg-white/[0.08] hover:text-white"
                  ]}
                >
                  <span class="flex min-w-0 items-center gap-1.5">
                    <span class="shrink-0 font-mono text-[12px] opacity-65">#</span>
                    <span class="truncate">
                      <span class="font-normal opacity-75">{prefix}</span>{name}
                    </span>
                  </span>

                  <%= cond do %>
                    <% needs? -> %>
                      <span class="shrink-0 rounded-pill bg-waypoint px-1.5 py-0.5 text-[10.5px] font-bold leading-none text-white">
                        {Helpers.status_label(effective_status)}
                      </span>
                    <% working? -> %>
                      <span class="inline-flex shrink-0 items-center gap-1 rounded-pill bg-white/[0.12] px-1.5 py-0.5 text-[10.5px] font-semibold leading-none text-[#7DE5BA]">
                        <span class="h-1.5 w-1.5 rounded-pill bg-[#52D19A]"></span>Run
                      </span>
                    <% effective_status == "pr_open" -> %>
                      <span class="shrink-0 rounded-[4px] bg-white/[0.12] px-1.5 py-0.5 text-[10.5px] font-semibold leading-none text-chrome-ink">
                        PR
                      </span>
                    <% true -> %>
                  <% end %>
                </.link>
              </li>
            </ul>
          <% end %>
        </section>

        <!-- Inline Epics Section -->
        <section>
          <div class="mb-1 flex items-center justify-between px-2.5">
            <.link
              id="sidebar-epics-link"
              navigate={~p"/workspaces/#{@workspace.id}/epics"}
              class="text-[12px] font-semibold text-chrome-muted transition-colors hover:text-white"
            >
              Epics
            </.link>
            <span
              :if={@sidebar_state.epics_count > 0}
              id="sidebar-epics-count"
              class="font-mono text-[11px] text-chrome-muted"
            >
              {@sidebar_state.epics_count}
            </span>
          </div>
          <ul :if={@sidebar_state.epic_rollups != []} class="space-y-0.5 text-[13px]">
            <li :for={r <- @sidebar_state.epic_rollups}>
              <.link
                navigate={~p"/workspaces/#{@workspace.id}/epics/#{r.epic.slug}"}
                class="flex h-[30px] items-center justify-between gap-2 rounded-[7px] px-2.5 text-chrome-ink/90 transition-colors hover:bg-white/[0.08] hover:text-white"
              >
                <span class="truncate">{r.epic.title || r.epic.slug}</span>
                <%= cond do %>
                  <% r.needs_you_count > 0 -> %>
                    <span class="shrink-0 rounded-pill bg-waypoint px-1.5 text-[10.5px] font-bold leading-4 text-white">
                      {r.needs_you_count}
                    </span>
                  <% r.specs_total_count > 0 -> %>
                    <span class="shrink-0 font-mono text-[11px] text-chrome-muted">
                      {r.specs_merged_count}/{r.specs_total_count}
                    </span>
                  <% true -> %>
                <% end %>
              </.link>
            </li>
          </ul>
        </section>

        <!-- Collapsible Finished Threads Disclosure (Native HTML <details>, Quiet Checkmarks) -->
        <section
          :if={@sidebar_state.finished_threads != []}
          class="space-y-1 border-t border-white/[0.08] pt-2.5"
        >
          <details id="sidebar-finished-threads" class="group">
            <summary class="flex h-[28px] w-full cursor-pointer list-none items-center justify-between rounded-[7px] px-2.5 text-[12px] font-semibold text-chrome-muted transition-colors hover:bg-white/[0.08] hover:text-white [&::-webkit-details-marker]:hidden">
              <span class="flex items-center gap-1">
                <span class="group-open:hidden" aria-hidden="true">▸</span>
                <span class="hidden group-open:inline" aria-hidden="true">▾</span>
                <span>Finished</span>
              </span>
              <span class="font-mono text-[11px]">
                {length(@sidebar_state.finished_threads)}
              </span>
            </summary>
            <ul id="finished-threads-list" class="mt-0.5 space-y-0.5">
              <li :for={t <- @sidebar_state.finished_threads}>
                <% {prefix, name} = Helpers.display_thread_parts(t) %>
                <.link
                  navigate={~p"/workspaces/#{@workspace.id}/threads/#{t.id}"}
                  title={"##{prefix}#{name} · #{Helpers.status_label(t.status)}"}
                  aria-label={"#{prefix}#{name} (#{Helpers.status_label(t.status)})"}
                  class="flex h-[30px] items-center justify-between gap-2 rounded-[7px] px-2.5 text-[13px] text-chrome-muted transition-colors hover:bg-white/[0.08] hover:text-white"
                >
                  <span class="truncate">
                    <span class="mr-1 font-mono text-[12px] opacity-70" aria-hidden="true">
                      {if t.status == "merged", do: "✓", else: "#"}
                    </span>
                    <span class="opacity-80">{prefix}</span>{name}
                  </span>
                  <%= if t.status == "merged" do %>
                    <span class="sr-only">Merged</span>
                  <% else %>
                    <span class="shrink-0 font-mono text-[10.5px] opacity-75">
                      {Helpers.status_label(t.status)}
                    </span>
                  <% end %>
                </.link>
              </li>
            </ul>
          </details>
        </section>

        <div :if={@sidebar_extra != []} class="border-t border-white/[0.08] pt-3">
          {render_slot(@sidebar_extra)}
        </div>
      </div>

      <!-- Zone 3: Quiet Translucent Footer (Git Changes + Active-Only Builds Running) -->
      <div class="shrink-0 space-y-1.5 p-2.5">
        <section
          id="sidebar-git-changes"
          aria-label="Git changes"
          class="overflow-hidden rounded-[8px] bg-white/[0.10]"
        >
          <.link
            id="sidebar-git-changes-link"
            navigate={~p"/workspaces/#{@workspace.id}?view=changes"}
            class="flex h-[34px] w-full items-center justify-between gap-1.5 px-2.5 text-left text-[12px] font-semibold text-white transition-colors hover:bg-white/[0.06]"
          >
            <span class="flex min-w-0 items-center gap-1.5 whitespace-nowrap">
              <svg
                class="h-3.5 w-3.5 shrink-0 text-chrome-ink/80"
                viewBox="0 0 16 16"
                fill="none"
                stroke="currentColor"
                stroke-width="1.8"
                aria-hidden="true"
              >
                <path d="M4.5 9.5 8 6l3.5 3.5" />
              </svg>
              <span class="shrink-0">Git Changes</span>
              <%= if @sidebar_state.git_count > 0 do %>
                <span class="shrink-0 font-mono text-[11px] font-semibold text-chrome-ink/90">
                  · {@sidebar_state.git_count}
                </span>
              <% else %>
                <span class="shrink-0 font-mono text-[11px] font-normal text-chrome-ink/80">
                  Clean
                </span>
              <% end %>
            </span>
            <span
              :if={
                @sidebar_state.git_count > 0 and
                  (@sidebar_state.git_changes.total_add > 0 or
                     @sidebar_state.git_changes.total_del > 0)
              }
              class="shrink-0 whitespace-nowrap font-mono text-[10.5px] font-medium"
            >
              <span class="text-[#6AD1A3]">+{@sidebar_state.git_changes.total_add}</span>
              <span
                :if={@sidebar_state.git_changes.total_del > 0}
                class="ml-0.5 text-[#F08A7E]"
              >
                −{@sidebar_state.git_changes.total_del}
              </span>
            </span>
          </.link>
        </section>

        <%= if @sidebar_state.working_count > 0 and @sidebar_state.first_working_thread do %>
          <.link
            id="sidebar-working-link"
            navigate={
              ~p"/workspaces/#{@workspace.id}/threads/#{@sidebar_state.first_working_thread.id}"
            }
            class="flex items-center justify-between rounded-[7px] px-2.5 py-1 text-[11.5px] font-medium text-[#7DE5BA] transition-colors hover:bg-white/[0.08]"
            title="Jump to active run"
          >
            <span class="flex items-center gap-1.5">
              <span class="h-1.5 w-1.5 rounded-pill bg-[#52D19A]"></span>
              <span>
                <span id="sidebar-working-count">{@sidebar_state.working_count}</span>
                {if @sidebar_state.working_count == 1, do: "build running", else: "builds running"}
              </span>
            </span>
            <span aria-hidden="true">→</span>
          </.link>
        <% end %>
      </div>
    </aside>
    """
  end

  # --- Helpers ---

  defp close_drawer_js(drawer_id, menu_btn_id) do
    JS.add_class("hidden", to: "##{drawer_id}")
    |> JS.set_attribute({"aria-expanded", "false"}, to: "##{menu_btn_id}")
  end

  defp build_sidebar_state(nil), do: build_sidebar_state(%{})

  defp build_sidebar_state(%{} = raw) do
    threads = Map.get(raw, :threads, [])
    epic_rollups = Map.get(raw, :epic_rollups, [])
    epics_count = Map.get(raw, :epics_count, length(epic_rollups))
    live_working_ids = Map.get(raw, :live_working_ids, MapSet.new())

    non_general_threads = Enum.reject(threads, &Helpers.general_thread?/1)
    active_threads = Enum.reject(non_general_threads, &Helpers.finished_thread?/1)
    finished_threads = Enum.filter(non_general_threads, &Helpers.finished_thread?/1)
    needs_count = Enum.count(threads, &Helpers.needs_attention?/1)

    working_threads =
      Enum.filter(threads, &Helpers.working_thread?(&1, live_working_ids))

    git_changes =
      case Map.get(raw, :git_changes) do
        %{} = gc ->
          Map.merge(
            %{files: [], count: 0, branch: nil, total_add: 0, total_del: 0, source: nil},
            gc
          )

        _ ->
          %{files: [], count: 0, branch: nil, total_add: 0, total_del: 0, source: nil}
      end

    git_count = Map.get(git_changes, :count, length(Map.get(git_changes, :files, [])))

    %{
      threads: threads,
      active_threads: active_threads,
      finished_threads: finished_threads,
      epic_rollups: epic_rollups,
      epics_count: epics_count,
      live_working_ids: live_working_ids,
      needs_count: needs_count,
      working_count: length(working_threads),
      first_working_thread: List.first(working_threads),
      git_changes: git_changes,
      git_count: git_count
    }
  end

  def workspace_initials(name) when is_binary(name) do
    words =
      name
      |> String.replace(~r/(?<=[a-z0-9])(?=[A-Z])/, " ")
      |> String.split(~r/[\s_-]+/, trim: true)

    case words do
      [first, second | _] ->
        String.upcase((String.first(first) || "") <> (String.first(second) || ""))

      [single] ->
        single |> String.slice(0, 2) |> String.upcase()

      _ ->
        "WS"
    end
  end

  def workspace_initials(_), do: "WS"

  defp workspace_tile_path(ws_id, nil), do: "/workspaces/#{ws_id}"
  defp workspace_tile_path(ws_id, suffix), do: "/workspaces/#{ws_id}#{suffix}"

  # --- Crisp Rail & Topbar SVG Icons (matching approved Maritime Slate Ink prototype) ---

  defp files_tool_icon(assigns) do
    ~H"""
    <svg
      width="17"
      height="17"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.93a2 2 0 0 1-1.66-.9l-.82-1.2A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13c0 1.1.9 2 2 2Z" />
    </svg>
    """
  end

  defp design_systems_tool_icon(assigns) do
    ~H"""
    <svg
      width="17"
      height="17"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <rect width="7" height="7" x="3" y="3" rx="1.5" />
      <rect width="7" height="7" x="14" y="3" rx="1.5" />
      <rect width="7" height="7" x="14" y="14" rx="1.5" />
      <rect width="7" height="7" x="3" y="14" rx="1.5" />
    </svg>
    """
  end

  defp journeys_tool_icon(assigns) do
    ~H"""
    <svg
      width="17"
      height="17"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <circle cx="6" cy="19" r="2.5" />
      <circle cx="18" cy="5" r="2.5" />
      <path d="M8.5 19h5a3.5 3.5 0 0 0 0-7h-3a3.5 3.5 0 0 1 0-7h5" />
    </svg>
    """
  end

  defp research_tool_icon(assigns) do
    ~H"""
    <svg
      width="17"
      height="17"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M4 19.5v-15A2.5 2.5 0 0 1 6.5 2H20v20H6.5a2.5 2.5 0 0 1 0-5H20" />
      <path d="M8 7h8" />
      <path d="M8 11h6" />
    </svg>
    """
  end

  defp skills_tool_icon(assigns) do
    ~H"""
    <svg
      width="17"
      height="17"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="m12 3-1.9 5.8a2 2 0 0 1-1.3 1.3L3 12l5.8 1.9a2 2 0 0 1 1.3 1.3L12 21l1.9-5.8a2 2 0 0 1 1.3-1.3L21 12l-5.8-1.9a2 2 0 0 1-1.3-1.3Z" />
    </svg>
    """
  end

  defp user_tools_icon(assigns) do
    ~H"""
    <svg
      width="17"
      height="17"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M14.7 6.3a1 1 0 0 0 0 1.4l1.6 1.6a1 1 0 0 0 1.4 0l3.77-3.77a6 6 0 0 1-7.94 7.94l-6.91 6.91a2.12 2.12 0 0 1-3-3l6.91-6.91a6 6 0 0 1 7.94-7.94l-3.76 3.76z" />
    </svg>
    """
  end

  defp frozen_data_tool_icon(assigns) do
    ~H"""
    <svg
      width="17"
      height="17"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <ellipse cx="12" cy="5" rx="8" ry="3" />
      <path d="M4 5v14c0 1.66 3.58 3 8 3s8-1.34 8-3V5" />
      <path d="M4 12c0 1.66 3.58 3 8 3s8-1.34 8-3" />
    </svg>
    """
  end

  defp qa_tool_icon(assigns) do
    ~H"""
    <svg
      width="17"
      height="17"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z" />
      <path d="m9 12 2 2 4-4" />
    </svg>
    """
  end

  defp bell_icon(assigns) do
    ~H"""
    <svg
      width="17"
      height="17"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M6 8a6 6 0 0 1 12 0c0 7 3 9 3 9H3s3-2 3-9" />
      <path d="M10.3 21a1.94 1.94 0 0 0 3.4 0" />
    </svg>
    """
  end

  defp settings_gear_icon(assigns) do
    ~H"""
    <svg
      width="18"
      height="18"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <circle cx="12" cy="12" r="3" fill="rgba(228,236,245,0.16)" />
      <path d="M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 1 1-4 0v-.09A1.65 1.65 0 0 0 9 19.4a1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06a1.65 1.65 0 0 0 .33-1.82 1.65 1.65 0 0 0-1.51-1H3a2 2 0 1 1 0-4h.09A1.65 1.65 0 0 0 4.6 9a1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06a1.65 1.65 0 0 0 1.82.33H9a1.65 1.65 0 0 0 1-1.51V3a2 2 0 1 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.65 1.65 0 0 0-.33 1.82V9a1.65 1.65 0 0 0 1.51 1H21a2 2 0 1 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z" />
    </svg>
    """
  end

  defp accounts_key_icon(assigns) do
    ~H"""
    <svg
      width="18"
      height="18"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.9"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <circle cx="7.5" cy="15.5" r="4.5" fill="rgba(242,196,90,0.22)" />
      <path d="M10.8 12.2 20 3" />
      <path d="M17 6l3 3" />
      <path d="M14.5 8.5l2.5 2.5" />
    </svg>
    """
  end

  defp menu_icon(assigns) do
    ~H"""
    <svg
      width="20"
      height="20"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.9"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M4 7h16M4 12h16M4 17h16" />
    </svg>
    """
  end

  defp search_icon(assigns) do
    ~H"""
    <svg
      width="17"
      height="17"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="2"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <circle cx="11" cy="11" r="7" />
      <path d="m20 20-3.5-3.5" />
    </svg>
    """
  end

  defp default_settings_path(%{id: id}) when is_integer(id), do: ~p"/models?workspace_id=#{id}"
  defp default_settings_path(_), do: ~p"/models"

  defp default_accounts_path(%{id: id}) when is_integer(id), do: ~p"/accounts?workspace_id=#{id}"
  defp default_accounts_path(_), do: ~p"/accounts"

  defp close_icon(assigns) do
    ~H"""
    <svg
      width="18"
      height="18"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="2"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M18 6 6 18M6 6l12 12" />
    </svg>
    """
  end

  defp plus_icon(assigns) do
    ~H"""
    <svg
      class="h-4 w-4 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.6"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M8 3.5v9M3.5 8h9" />
    </svg>
    """
  end
end
