defmodule FactoryHarnessUiWeb.ThreadLive.Components do
  @moduledoc """
  PathGuided Marketing editorial UI components for `FactoryHarnessUiWeb.ThreadLive`.
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUi.Models
  alias FactoryHarnessUiWeb.Markdown

  alias FactoryHarnessUiWeb.ThreadLive.{
    EpicComponents,
    Helpers,
    ModelComponents,
    RunThreadComponents,
    ThreadTypeComponents,
    VerificationComponents
  }

  # --- SVG Icons ---

  attr :class, :string, default: "h-8 w-8 shrink-0"

  def brand_mark(assigns) do
    ~H"""
    <svg
      class={@class}
      viewBox="0 0 128 128"
      fill="none"
      aria-hidden="true"
    >
      <rect width="128" height="128" rx="28" fill="#196456" />
      <g
        fill="none"
        stroke="#F4F1EA"
        stroke-width="9.5"
        stroke-linecap="round"
        stroke-linejoin="round"
      >
        <path d="M28 62 V26 H43 C55 26 55 46 43 46 H28" />
        <path d="M74 62 L84 31 C86 25 90 25 92 31 L102 62" />
        <path d="M78 50 H98" />
        <path d="M28 76 V91 C28 100 35 104 47 104 H88 C96 104 100 99 102 92" />
      </g>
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

  defp chevron_down_icon(assigns) do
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
      <path d="M4.5 6.5 8 10l3.5-3.5" />
    </svg>
    """
  end

  defp file_icon(assigns) do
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
      <path d="M4 2.5h5.5L12 5v8.5H4ZM9.5 2.5V5H12M6 8h4M6 10.5h4" />
    </svg>
    """
  end

  defp pin_icon(assigns) do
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
      <path d="M9.8 2.2 13.8 6.2 11 7.4 9.6 11 5 6.4 8.6 5ZM7.2 8.8 3 13" />
    </svg>
    """
  end

  defp edit_icon(assigns) do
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
      <path d="M11.2 2.8a1.5 1.5 0 0 1 2.1 2.1L5.8 12.4l-2.8.8.8-2.8Z" />
    </svg>
    """
  end

  defp close_icon(assigns) do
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
      <path d="m4.5 4.5 7 7M11.5 4.5l-7 7" />
    </svg>
    """
  end

  defp pr_icon(assigns) do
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
      <circle cx="4.5" cy="4" r="1.5" />
      <circle cx="4.5" cy="12" r="1.5" />
      <circle cx="11.5" cy="12" r="1.5" />
      <path d="M4.5 5.5v5M11.5 10.5V6a2 2 0 0 0-2-2H8" />
      <path d="M9.5 2.5 8 4l1.5 1.5" />
    </svg>
    """
  end

  defp at_icon(assigns) do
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
      <circle cx="8" cy="8" r="2.5" />
      <path d="M10.5 8v.75a1.75 1.75 0 0 0 3.5 0V8a6 6 0 1 0-2.4 4.8" />
    </svg>
    """
  end

  defp slash_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.7"
      stroke-linecap="round"
      aria-hidden="true"
    >
      <path d="M10.5 3 5.5 13" />
    </svg>
    """
  end

  defp send_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.7"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M13.5 2.5 7 9M13.5 2.5 9.3 13.5 7 9 2.5 6.7Z" />
    </svg>
    """
  end

  defp play_icon(assigns) do
    ~H"""
    <svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="currentColor" aria-hidden="true">
      <path d="M5 3.8v8.4L12.2 8Z" />
    </svg>
    """
  end

  defp check_icon(assigns) do
    ~H"""
    <svg
      class="h-4 w-4 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.7"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="m3.5 8.5 3 3 6-7" />
    </svg>
    """
  end

  defp github_icon(assigns) do
    ~H"""
    <svg class="h-4 w-4 shrink-0" viewBox="0 0 16 16" fill="currentColor" aria-hidden="true">
      <path
        fill-rule="evenodd"
        d="M8 1.5a6.5 6.5 0 0 0-2.05 12.67c.32.06.44-.14.44-.31v-1.1c-1.8.39-2.18-.87-2.18-.87-.3-.75-.72-.95-.72-.95-.59-.4.04-.39.04-.39.65.04 1 .67 1 .67.58 1 1.52.71 1.9.54.05-.42.22-.71.41-.87-1.44-.16-2.96-.72-2.96-3.2 0-.71.25-1.29.67-1.74-.07-.16-.29-.82.06-1.71 0 0 .55-.18 1.79.66a6.2 6.2 0 0 1 3.26 0c1.24-.84 1.79-.66 1.79-.66.35.89.13 1.55.06 1.71.42.45.67 1.03.67 1.74 0 2.49-1.52 3.04-2.97 3.2.23.2.44.6.44 1.21v1.79c0 .17.12.37.44.31A6.5 6.5 0 0 0 8 1.5Z"
      />
    </svg>
    """
  end

  defp gear_icon(assigns) do
    ~H"""
    <svg
      class="h-[17px] w-[17px] shrink-0"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.75"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z" />
      <circle cx="12" cy="12" r="3" />
    </svg>
    """
  end

  defp bell_icon(assigns) do
    ~H"""
    <svg
      class="h-[16px] w-[16px] shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.6"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M4.5 6.5a3.5 3.5 0 0 1 7 0c0 3 1.5 4 1.5 4H3s1.5-1 1.5-4Z" />
      <path d="M6.7 13a1.5 1.5 0 0 0 2.6 0" />
    </svg>
    """
  end

  defp search_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.7"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <circle cx="7" cy="7" r="4.5" />
      <path d="m10.5 10.5 3 3" />
    </svg>
    """
  end

  defp folder_icon(assigns) do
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
      <path d="M2.5 4.5a1 1 0 0 1 1-1H6l1.5 1.5h5a1 1 0 0 1 1 1v6a1 1 0 0 1-1 1h-9a1 1 0 0 1-1-1Z" />
    </svg>
    """
  end

  defp swatch_icon(assigns) do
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
      <rect x="2.5" y="3" width="11" height="10" rx="1.5" />
      <path d="M6.5 3v10" />
    </svg>
    """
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
      <path d="M13 8a5 5 0 1 1-1.4-3.5M13 2.5v2.8h-2.8" />
    </svg>
    """
  end

  defp branch_icon(assigns) do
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
      <circle cx="4.5" cy="3.5" r="1.5" />
      <circle cx="4.5" cy="12.5" r="1.5" />
      <circle cx="11.5" cy="6.5" r="1.5" />
      <path d="M4.5 5v6M11.5 8v1a2.5 2.5 0 0 1-2.5 2.5H6" />
    </svg>
    """
  end

  defp dots_icon(assigns) do
    ~H"""
    <svg class="h-4 w-4 shrink-0" viewBox="0 0 16 16" fill="currentColor" aria-hidden="true">
      <circle cx="3.5" cy="8" r="1.25" />
      <circle cx="8" cy="8" r="1.25" />
      <circle cx="12.5" cy="8" r="1.25" />
    </svg>
    """
  end

  defp lineage_icon(assigns) do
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
      <circle cx="3.5" cy="8" r="1.5" />
      <circle cx="12.5" cy="4.5" r="1.5" />
      <circle cx="12.5" cy="11.5" r="1.5" />
      <path d="M5 7.4 11 5M5 8.6 11 11" />
    </svg>
    """
  end

  defp terminal_icon(assigns) do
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
      <rect x="2" y="3" width="12" height="10" rx="1.75" />
      <path d="m4.8 6.5 2 1.8-2 1.8M8.5 10.1h2.7" />
    </svg>
    """
  end

  defp diff_icon(assigns) do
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
      <path d="M5 3.5v9M11 3.5v9M3 6h4M9 10h4M9 6h4" />
    </svg>
    """
  end

  defp copy_icon(assigns) do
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
      <rect x="5.5" y="5.5" width="8" height="8" rx="1.5" />
      <path d="M10.5 5.5V3.75A1.25 1.25 0 0 0 9.25 2.5h-5.5A1.25 1.25 0 0 0 2.5 3.75v5.5c0 .69.56 1.25 1.25 1.25H5.5" />
    </svg>
    """
  end

  defp archive_icon(assigns) do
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
      <rect x="2" y="3" width="12" height="3" rx="1" />
      <path d="M3.5 6v6.5A1.5 1.5 0 0 0 5 14h6a1.5 1.5 0 0 0 1.5-1.5V6M6.5 9h3" />
    </svg>
    """
  end

  defp undo_icon(assigns) do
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
      <path d="M4.5 6.5H10a3 3 0 1 1 0 6H7.5M4.5 6.5 7 4M4.5 6.5 7 9" />
    </svg>
    """
  end

  # --- Flash Notices (PathGuided tokens, zero daisyUI) ---

  attr :flash, :map, required: true

  def flash_notices(assigns) do
    ~H"""
    <div id="fh-status-announcer" aria-live="polite" class="sr-only">
      <p :if={info = Phoenix.Flash.get(@flash, :info)} role="status">{info}</p>
    </div>
    <div
      :if={err = Phoenix.Flash.get(@flash, :error)}
      id="inline-error-banner"
      role="alert"
      class="flex shrink-0 items-center justify-between gap-3 border-b border-error-border border-l-[3px] border-l-error-fg bg-error-bg px-5 py-2 text-[13px] text-error-fg"
    >
      <p class="min-w-0 flex-1 font-medium">{err}</p>
      <button
        type="button"
        phx-click="lv:clear-flash"
        phx-value-key="error"
        aria-label="Dismiss error"
        class="inline-flex h-6 shrink-0 cursor-pointer items-center gap-1 rounded-badge px-2 text-[12px] font-semibold text-error-fg hover:bg-white/60"
      >
        <span>Dismiss</span>
        <.close_icon />
      </button>
    </div>
    """
  end

  # --- First-Use Empty State (0 Workspaces) ---

  attr :github_user, :map, required: true
  attr :workspace_form, :map, required: true
  attr :workspace_error, :string, default: nil
  attr :credential_statuses, :list, default: []

  def empty_workspace_onboarding(assigns) do
    connected_count = Enum.count(assigns.credential_statuses, & &1.connected)
    assigns = assign(assigns, :connected_count, connected_count)

    ~H"""
    <div class="min-h-screen w-full overflow-y-auto bg-canvas">
      <header class="border-b border-border bg-white">
        <div class="mx-auto flex h-14 max-w-[920px] items-center justify-between px-6">
          <.link patch={~p"/"} class="flex items-center gap-2.5 text-ink">
            <.brand_mark />
            <span class="font-mono text-[17px] font-semibold tracking-[-0.035em]">
              PathGuided Assembly Line <span class="font-medium text-muted">(PAL)</span>
            </span>
          </.link>
          <div class="flex items-center gap-3 text-[13.5px] text-muted">
            <button
              type="button"
              phx-click="open_accounts"
              class="inline-flex h-8 items-center gap-1.5 rounded-control border border-border-strong bg-white px-2.5 text-[13px] font-medium text-ink-2 hover:bg-surface"
            >
              <.gear_icon />
              <span>
                Accounts{if @connected_count > 0, do: " · #{@connected_count} connected", else: ""}
              </span>
            </button>
            <%= if @github_user.authenticated and @github_user.login do %>
              <span class="inline-flex items-center gap-1.5 font-medium text-ink">
                <.github_icon />
                <span>@{@github_user.login}</span>
              </span>
              <span class="rounded-badge bg-pine-bg px-2 py-0.5 text-[12px] font-medium text-pine-fg">
                Local GitHub recognized
              </span>
            <% else %>
              <span class="rounded-badge bg-surface px-2 py-0.5 text-[12px] font-medium text-muted">
                Local mode
              </span>
            <% end %>
          </div>
        </div>
      </header>

      <main class="mx-auto max-w-[680px] px-6 py-7">
        <div class="space-y-5">
          <div>
            <h1 class="font-display text-[30px] leading-[1.12] tracking-[-0.015em] text-ink">
              Plan with a frontier CLI. Build with a workhorse.
            </h1>
            <p class="mt-2 text-[15px] leading-[1.55] text-ink-2">
              Spec-driven development keeps your requirements, code changes, and proof in one place instead of scattered across terminals. Every task becomes a thread where you shape the spec, hand implementation to Factory Harness, and ship verified pull requests.
            </p>
          </div>

          <ol class="grid grid-cols-3 gap-5 border-y border-border py-3.5 text-[13.5px]">
            <li>
              <p class="font-mono text-[12px] font-semibold text-pine">1 · Plan</p>
              <p class="mt-1 font-semibold text-ink">Write and edit pinned specs</p>
              <p class="mt-1 leading-[1.45] text-muted">
                Use your local <code class="font-mono text-[12px]">claude</code>, <code class="font-mono text-[12px]">codex</code>, or
                <code class="font-mono text-[12px]">agy</code>
                CLI, or click any pinned spec file to edit it directly.
              </p>
            </li>
            <li>
              <p class="font-mono text-[12px] font-semibold text-pine">2 · Build &amp; review</p>
              <p class="mt-1 font-semibold text-ink">Run Factory Harness locally</p>
              <p class="mt-1 leading-[1.45] text-muted">
                Workhorse models implement and review in isolated checkouts while you keep working across threads.
              </p>
            </li>
            <li>
              <p class="font-mono text-[12px] font-semibold text-pine">3 · Prove &amp; PR</p>
              <p class="mt-1 font-semibold text-ink">Inspect diff and open PRs</p>
              <p class="mt-1 leading-[1.45] text-muted">
                Inspect structured run results, unified diffs, and open GitHub pull requests directly from the thread.
              </p>
            </li>
          </ol>

          <form
            id="onboarding-workspace-form"
            phx-submit="create_workspace"
            class="space-y-4 rounded-panel border border-border-strong bg-white p-5"
          >
            <div>
              <h2 class="text-[17px] font-semibold text-ink">Create your first workspace</h2>
              <p class="mt-0.5 text-[14px] text-muted">
                A workspace groups one or more local Git repositories under one name so specs and threads stay organized.
              </p>
            </div>

            <div
              :if={@workspace_error}
              role="alert"
              class="rounded-control border border-error-border bg-error-bg px-3 py-2 text-[13.5px] font-medium text-error-fg"
            >
              {@workspace_error}
            </div>

            <div>
              <label for="onboarding-ws-name" class="block text-[13.5px] font-semibold text-ink">
                Workspace name
              </label>
              <input
                id="onboarding-ws-name"
                name="workspace[name]"
                type="text"
                required
                value={@workspace_form["name"]}
                placeholder="e.g. Harbor Billing"
                class="mt-1.5 h-10 w-full rounded-control border border-input-border bg-white px-3 text-[14.5px] text-ink placeholder:text-sublabel focus:border-pine focus:outline-none"
              />
            </div>

            <div>
              <label for="onboarding-ws-repo" class="block text-[13.5px] font-semibold text-ink">
                Local Git repository path
              </label>
              <input
                id="onboarding-ws-repo"
                name="workspace[repo_path]"
                type="text"
                required
                value={@workspace_form["repo_path"]}
                placeholder="~/code/your-repository"
                class="mt-1.5 h-10 w-full rounded-control border border-input-border bg-white px-3 font-mono text-[13.5px] text-ink placeholder:text-sublabel focus:border-pine focus:outline-none"
              />
              <p class="mt-1 text-[12.5px] text-muted">
                You can enter multiple paths separated by commas. Local working trees are never modified during runs.
              </p>
            </div>

            <div class="flex items-center gap-3 pt-1">
              <button
                type="submit"
                phx-disable-with="Creating…"
                class="inline-flex h-10 cursor-pointer items-center justify-center rounded-control bg-cta px-5 text-[14.5px] font-semibold text-white hover:bg-cta-hover disabled:cursor-wait disabled:opacity-60"
              >
                Create workspace
              </button>
              <span class="text-[13.5px] text-muted">
                Your workspace and threads stay stored locally in SQLite.
              </span>
            </div>
          </form>
        </div>
      </main>
    </div>
    """
  end

  # --- Left Borderless Cool Mist Workspace Rail (52px, cross-workspace & global only) ---

  attr :workspaces, :list, required: true
  attr :active_workspace, :map, default: nil
  attr :active_thread, :map, default: nil
  attr :github_user, :map, required: true
  attr :cloud_account, :map, default: nil
  attr :view_mode, :atom, default: :thread
  attr :freshness_count, :integer, default: 0
  attr :global_needs_count, :integer, default: 0
  attr :unread_workspace_ids, :any, default: MapSet.new()
  attr :profile_popover_open?, :boolean, default: false

  def workspace_rail(assigns) do
    settings_active? = assigns.view_mode in [:models, :accounts, :environment]
    activity_active? = assigns.view_mode == :activity
    assigns = assign(assigns, settings_active?: settings_active?, activity_active?: activity_active?)

    ~H"""
    <nav
      aria-label="Workspaces"
      class="relative z-20 flex w-[52px] shrink-0 flex-col items-center justify-between border-r border-border bg-surface py-3 text-ink"
    >
      <div class="flex flex-col items-center gap-2">
        <.link
          patch={~p"/"}
          aria-label="PathGuided Assembly Line (PAL) home"
          title="PathGuided Assembly Line (PAL)"
          class="mb-1.5 flex h-8 w-8 items-center justify-center rounded-[9px] shadow-[0_1px_3px_rgba(25,100,86,0.14)] transition-transform hover:scale-[1.03]"
        >
          <.brand_mark class="h-8 w-8 shrink-0" />
        </.link>

        <ul class="flex flex-col items-center gap-1.5">
          <li :for={{ws, idx} <- Enum.with_index(@workspaces, 1)} class="relative flex items-center justify-center">
            <% active? =
              not @settings_active? and not @activity_active? and not is_nil(@active_workspace) and
                @active_workspace.id == ws.id %>
            <% unread? = not active? and MapSet.member?(@unread_workspace_ids, ws.id) %>
            <span
              :if={active?}
              class="absolute -left-[10px] h-4 w-[3px] rounded-r-full bg-pine"
              aria-hidden="true"
            >
            </span>
            <.link
              patch={~p"/workspaces/#{ws.id}"}
              data-workspace-tile={ws.id}
              aria-label={ws.name}
              aria-current={if active?, do: "true", else: nil}
              title={"#{ws.name} (⌘#{idx})"}
              class={[
                "relative flex h-8 w-8 items-center justify-center rounded-[8px] font-sans text-[11.5px] tracking-tight transition-colors",
                active? &&
                  "border border-pine-border bg-white font-semibold text-pine-fg shadow-[0_1px_2px_rgba(19,32,48,0.06)]",
                !active? &&
                  "border border-border/80 bg-white/65 font-medium text-muted hover:bg-white hover:text-ink"
              ]}
            >
              {Helpers.monogram(ws.name)}
              <span
                :if={unread?}
                class="absolute -right-0.5 -top-0.5 h-2 w-2 rounded-pill border-[1.5px] border-surface bg-pine"
                title="Unread activity"
              >
              </span>
            </.link>
          </li>
        </ul>

        <button
          type="button"
          phx-click="open_workspace_modal"
          aria-label="Add workspace"
          title="Add workspace"
          class="flex h-7 w-7 items-center justify-center rounded-control text-muted transition-colors hover:bg-surface-2 hover:text-ink"
        >
          <.plus_icon />
        </button>
      </div>

      <div class="flex flex-col items-center gap-1.5">
        <button
          id="rail-activity-btn"
          type="button"
          phx-click="open_activity"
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
            "relative flex h-8 w-8 items-center justify-center rounded-[8px] transition-colors",
            @activity_active? && "border border-border bg-white text-pine-fg shadow-xs",
            !@activity_active? && "text-muted hover:bg-surface-2 hover:text-ink"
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

        <%= if @active_workspace do %>
          <.link
            id="rail-settings-link"
            patch={Helpers.models_path(@active_workspace, @active_thread)}
            aria-label={
              if @freshness_count > 0,
                do: "Settings (#{@freshness_count} model updates available)",
                else: "Settings"
            }
            aria-current={if @settings_active?, do: "page", else: nil}
            title={
              if @freshness_count > 0,
                do: "Settings · #{@freshness_count} model update(s) available",
                else: "Settings: Workspace & Local Machine"
            }
            class={[
              "relative flex h-8 w-8 items-center justify-center rounded-[8px] transition-colors",
              @settings_active? && "border border-border bg-white text-pine-fg shadow-xs",
              !@settings_active? && "text-muted hover:bg-surface-2 hover:text-ink"
            ]}
          >
            <.gear_icon />
            <span
              :if={@freshness_count > 0}
              id="rail-models-freshness-badge"
              class="absolute right-0.5 top-0.5 flex h-[14px] min-w-[14px] items-center justify-center rounded-pill bg-pine px-1 font-mono text-[9px] font-bold text-white"
            >
              {@freshness_count}
            </span>
          </.link>
        <% else %>
          <button
            id="rail-settings-link"
            type="button"
            phx-click="open_accounts"
            aria-label="Settings"
            aria-current={if @settings_active?, do: "page", else: nil}
            title="Settings"
            class={[
              "relative flex h-8 w-8 items-center justify-center rounded-[8px] transition-colors",
              @settings_active? && "border border-border bg-white text-pine-fg shadow-xs",
              !@settings_active? && "text-muted hover:bg-surface-2 hover:text-ink"
            ]}
          >
            <.gear_icon />
          </button>
        <% end %>

        <div class="relative">
          <button
            id="rail-profile-btn"
            type="button"
            phx-click="toggle_profile_popover"
            aria-expanded={to_string(@profile_popover_open?)}
            aria-label={
              if @github_user.authenticated and @github_user.login,
                do: "Account menu (@#{@github_user.login})",
                else: "Account menu (Local mode)"
            }
            title={
              if @github_user.authenticated and @github_user.login,
                do: "@#{@github_user.login} · Local engine",
                else: "Local mode"
            }
            class="flex h-8 w-8 items-center justify-center rounded-[8px] border border-border bg-white font-display text-[11.5px] font-semibold text-pine-fg shadow-xs transition-colors hover:bg-canvas"
          >
            {if @github_user.authenticated and @github_user.login,
              do: Helpers.monogram(@github_user.login),
              else: "LO"}
          </button>

          <div
            :if={@profile_popover_open?}
            id="rail-profile-popover"
            role="dialog"
            aria-label="Account and engine status"
            class="fixed bottom-4 left-[60px] z-50 w-[252px] rounded-panel border border-border bg-white p-3 text-left shadow-[0_10px_30px_rgba(19,32,48,0.16)]"
          >
            <div class="flex items-center gap-2.5 border-b border-border pb-2.5">
              <div class="flex h-8 w-8 shrink-0 items-center justify-center rounded-[8px] bg-pine-bg font-display text-[12px] font-semibold text-pine-fg">
                {if @github_user.authenticated and @github_user.login,
                  do: Helpers.monogram(@github_user.login),
                  else: "LO"}
              </div>
              <div class="min-w-0">
                <div class="truncate text-[13px] font-semibold text-ink">
                  {if @github_user.authenticated and @github_user.login,
                    do: "@" <> @github_user.login,
                    else: "Local mode"}
                </div>
                <div class="truncate font-mono text-[11px] text-muted">
                  {if @github_user.authenticated, do: "GitHub CLI detected", else: "No GitHub CLI session"}
                </div>
              </div>
            </div>
            <div class="mt-2 space-y-1.5 text-[12px]">
              <div class="flex items-center justify-between">
                <span class="text-muted">Local engine</span>
                <span class="font-medium text-pine-fg">● Healthy</span>
              </div>
              <div class="flex items-center justify-between">
                <span class="text-muted">PathGuided Cloud</span>
                <span class="font-medium text-ink-2">
                  {if is_map(@cloud_account) and is_map(@cloud_account["user"]),
                    do: "Connected",
                    else: "Local only"}
                </span>
              </div>
            </div>
            <div class="mt-2.5 flex flex-col gap-0.5 border-t border-border pt-2">
              <button
                type="button"
                phx-click="open_accounts"
                class="w-full rounded-control px-2.5 py-1.5 text-left text-[12.5px] font-medium text-ink hover:bg-canvas"
              >
                Accounts &amp; API keys
              </button>
              <.link
                :if={@active_workspace}
                patch={Helpers.models_path(@active_workspace, @active_thread)}
                class="block w-full rounded-control px-2.5 py-1.5 text-left text-[12.5px] font-medium text-ink hover:bg-canvas"
              >
                Models &amp; role defaults
              </.link>
            </div>
          </div>
        </div>
      </div>
    </nav>
    """
  end

  # --- Unified Settings Sidebar (Workspace + Local Machine behind one Gear) ---

  attr :workspace, :map, default: nil
  attr :active_thread, :map, default: nil
  attr :github_user, :map, required: true
  attr :view_mode, :atom, required: true
  attr :preferred_models, :list, default: []
  attr :freshness_count, :integer, default: 0

  def settings_sidebar(assigns) do
    back_path =
      cond do
        assigns.workspace && assigns.active_thread ->
          ~p"/workspaces/#{assigns.workspace.id}/threads/#{assigns.active_thread.id}"

        assigns.workspace ->
          ~p"/workspaces/#{assigns.workspace.id}"

        true ->
          ~p"/"
      end

    assigns = assign(assigns, :back_path, back_path)

    ~H"""
    <nav
      id="left-sidebar"
      aria-label="Settings"
      class="left-sidebar flex shrink-0 flex-col overflow-hidden border-r border-border bg-canvas text-[13.5px] text-ink"
    >
      <div class="flex h-[52px] shrink-0 items-center justify-between border-b border-border px-4">
        <h2 class="font-display text-[15.5px] font-semibold tracking-[-0.02em] text-ink">
          Settings
        </h2>
        <.link patch={@back_path} class="text-[12.5px] font-semibold text-pine-fg hover:underline">
          Done
        </.link>
      </div>

      <div class="flex-1 space-y-5 overflow-y-auto p-2.5">
        <section :if={@workspace}>
          <div class="mb-1 px-2.5 text-[11px] font-semibold uppercase tracking-wide text-muted">
            Workspace · {@workspace.name}
          </div>
          <ul class="space-y-0.5">
            <li>
              <.link
                id="sidebar-environment-link"
                patch={~p"/workspaces/#{@workspace.id}/environment"}
                aria-current={if @view_mode == :environment, do: "page", else: nil}
                class={[
                  "flex h-[34px] items-center justify-between rounded-control px-2.5 transition-colors",
                  @view_mode == :environment &&
                    "border border-pine-border bg-pine-bg font-semibold text-pine-fg",
                  @view_mode != :environment && "text-ink-2 hover:bg-surface-2 hover:text-ink"
                ]}
              >
                <span class="truncate">Environment &amp; Sandbox</span>
                <span class="font-mono text-[11px] text-muted">Podman</span>
              </.link>
            </li>
            <li>
              <.link
                id="settings-design-systems-link"
                navigate={~p"/workspaces/#{@workspace.id}/design-systems"}
                class="flex h-[34px] items-center justify-between rounded-control px-2.5 text-ink-2 transition-colors hover:bg-surface-2 hover:text-ink"
              >
                <span class="truncate">Design Systems</span>
                <span class="font-mono text-[11px] text-muted">↗</span>
              </.link>
            </li>
            <li>
              <.link
                id="settings-journeys-link"
                navigate={~p"/workspaces/#{@workspace.id}/journeys"}
                class="flex h-[34px] items-center justify-between rounded-control px-2.5 text-ink-2 transition-colors hover:bg-surface-2 hover:text-ink"
              >
                <span class="truncate">Journeys &amp; Screens</span>
                <span class="font-mono text-[11px] text-muted">↗</span>
              </.link>
            </li>
          </ul>
        </section>

        <section class={[@workspace && "border-t border-border/80 pt-4"]}>
          <div class="mb-1 px-2.5 text-[11px] font-semibold uppercase tracking-wide text-muted">
            Local Machine (Global)
          </div>
          <ul class="space-y-0.5">
            <li :if={@workspace}>
              <.link
                id="settings-models-link"
                patch={Helpers.models_path(@workspace, @active_thread)}
                aria-current={if @view_mode == :models, do: "page", else: nil}
                class={[
                  "flex h-[34px] items-center justify-between rounded-control px-2.5 transition-colors",
                  @view_mode == :models &&
                    "border border-pine-border bg-pine-bg font-semibold text-pine-fg",
                  @view_mode != :models && "text-ink-2 hover:bg-surface-2 hover:text-ink"
                ]}
              >
                <span class="truncate">Models &amp; Role Defaults</span>
                <span class="flex shrink-0 items-center gap-1.5">
                  <span
                    :if={@freshness_count > 0}
                    class="h-1.5 w-1.5 rounded-pill bg-pine"
                    title={"#{@freshness_count} update(s)"}
                  >
                  </span>
                  <span class="font-mono text-[11px] text-muted">
                    {length(@preferred_models)}
                  </span>
                </span>
              </.link>
            </li>
            <li>
              <button
                id="settings-accounts-btn"
                type="button"
                phx-click="open_accounts"
                aria-current={if @view_mode == :accounts, do: "page", else: nil}
                class={[
                  "flex h-[34px] w-full items-center justify-between rounded-control px-2.5 text-left transition-colors",
                  @view_mode == :accounts &&
                    "border border-pine-border bg-pine-bg font-semibold text-pine-fg",
                  @view_mode != :accounts && "text-ink-2 hover:bg-surface-2 hover:text-ink"
                ]}
              >
                <span class="truncate">Accounts &amp; API Keys</span>
                <span class="font-mono text-[11px] text-muted">Keys</span>
              </button>
            </li>
          </ul>
        </section>
      </div>

      <div class="shrink-0 border-t border-border bg-white/70 px-4 py-2.5 text-[12px] text-muted">
        <div class="font-semibold text-ink">
          {if @github_user.authenticated and @github_user.login,
            do: "@" <> @github_user.login <> " · Local engine",
            else: "Local mode"}
        </div>
        <div class="mt-0.5 font-mono text-[11px]">
          {if @workspace, do: "#{@workspace.name} · #{length(@workspace.repo_paths)} repos", else: "Local machine"}
        </div>
      </div>
    </nav>
    """
  end

  # --- Global Activity Inbox Sidebar & Stage ---

  attr :workspace, :map, default: nil
  attr :active_thread, :map, default: nil
  attr :activity_items, :list, default: []
  attr :unread_thread_ids, :any, default: MapSet.new()
  attr :live_working_ids, :any, default: MapSet.new()

  def activity_sidebar(assigns) do
    needs_items = Enum.filter(assigns.activity_items, &Helpers.needs_attention?/1)
    assigns = assign(assigns, :needs_count, length(needs_items))

    ~H"""
    <nav
      id="left-sidebar"
      aria-label="Global Activity"
      class="left-sidebar flex shrink-0 flex-col overflow-hidden border-r border-border bg-canvas text-[13.5px] text-ink"
    >
      <div class="flex h-[52px] shrink-0 items-center justify-between border-b border-border px-4">
        <span class="font-display text-[15.5px] font-semibold tracking-[-0.02em] text-ink">
          Global Activity
        </span>
        <span
          :if={@needs_count > 0}
          class="rounded-pill bg-waypoint px-2 py-0.5 text-[11px] font-bold text-white"
        >
          {@needs_count} need you
        </span>
      </div>

      <div class="flex-1 space-y-1.5 overflow-y-auto p-2.5">
        <p :if={@activity_items == []} class="px-2 py-4 text-[13px] text-muted">
          All clear across your workspaces — nothing waiting on you right now.
        </p>
        <ul :if={@activity_items != []} class="space-y-1.5">
          <li :for={t <- @activity_items}>
            <% {prefix, name} = Helpers.display_thread_parts(t) %>
            <% needs? = Helpers.needs_attention?(t) %>
            <% working? = Helpers.working_thread?(t, @live_working_ids) %>
            <% unread? = MapSet.member?(@unread_thread_ids, t.id) %>
            <.link
              patch={~p"/workspaces/#{t.workspace_id}/threads/#{t.id}"}
              class="block rounded-panel border border-border bg-white p-2.5 transition-colors hover:border-pine-border hover:bg-pine-bg/40"
            >
              <div class="flex items-center justify-between gap-2">
                <span class="truncate font-semibold text-ink">
                  <span class="font-mono text-muted">#</span>
                  <span class="font-normal text-muted">{prefix}</span><span>{name}</span>
                </span>
                <%= cond do %>
                  <% needs? -> %>
                    <span class="shrink-0 rounded-pill bg-waypoint px-1.5 py-0.5 text-[10px] font-bold text-white">
                      {Helpers.status_label(t.status)}
                    </span>
                  <% working? -> %>
                    <span class="shrink-0 rounded-pill bg-pine-bg px-1.5 py-0.5 text-[10px] font-semibold text-pine-fg">
                      Run
                    </span>
                  <% unread? -> %>
                    <span class="h-2 w-2 shrink-0 rounded-pill bg-pine" title="Unread"></span>
                  <% true -> %>
                <% end %>
              </div>
              <div class="mt-0.5 truncate text-[12px] text-muted">
                {t.workspace && t.workspace.name}
              </div>
            </.link>
          </li>
        </ul>
      </div>

      <div :if={@workspace} class="shrink-0 border-t border-border bg-white/70 p-2.5">
        <.link
          patch={
            if @active_thread,
              do: ~p"/workspaces/#{@workspace.id}/threads/#{@active_thread.id}",
              else: ~p"/workspaces/#{@workspace.id}"
          }
          class="flex h-8 w-full items-center justify-center rounded-control border border-border bg-white px-3 text-[12.5px] font-medium text-ink-2 hover:bg-surface"
        >
          ← Back to {@workspace.name}
        </.link>
      </div>
    </nav>
    """
  end

  attr :activity_items, :list, default: []
  attr :unread_thread_ids, :any, default: MapSet.new()
  attr :live_working_ids, :any, default: MapSet.new()

  def activity_view(assigns) do
    needs_items = Enum.filter(assigns.activity_items, &Helpers.needs_attention?/1)
    other_items = Enum.reject(assigns.activity_items, &Helpers.needs_attention?/1)
    assigns = assign(assigns, needs_items: needs_items, other_items: other_items)

    ~H"""
    <div class="flex min-h-0 flex-1 flex-col bg-white">
      <header class="flex h-[52px] shrink-0 items-center justify-between border-b border-border px-6">
        <h1 class="font-display text-[17.5px] font-semibold tracking-[-0.02em] text-ink">
          Global Activity
        </h1>
        <span class="text-[12.5px] text-muted">
          {length(@needs_items)} waiting · {length(@other_items)} active / unread
        </span>
      </header>
      <div class="flex-1 overflow-y-auto px-6 py-6">
        <div class="mx-auto max-w-[760px] space-y-6">
          <div
            :if={@activity_items == []}
            class="rounded-panel border border-border bg-canvas p-8 text-center"
          >
            <h2 class="font-display text-[17px] font-semibold text-ink">You're all caught up</h2>
            <p class="mt-1 text-[13.5px] text-muted">
              Paused Builder decisions, failed verifiers, active runs, and unread replies across all workspaces appear here.
            </p>
          </div>

          <section :if={@needs_items != []} class="space-y-2.5">
            <h2 class="text-[12px] font-semibold uppercase tracking-wide text-muted">
              Needs your attention ({length(@needs_items)})
            </h2>
            <div class="space-y-2">
              <.link
                :for={t <- @needs_items}
                patch={~p"/workspaces/#{t.workspace_id}/threads/#{t.id}"}
                class="flex items-center justify-between gap-4 rounded-panel border border-border bg-white p-4 shadow-[0_1px_4px_rgba(19,32,48,0.04)] transition-colors hover:border-pine-border hover:bg-pine-bg/30"
              >
                <% {prefix, name} = Helpers.display_thread_parts(t) %>
                <div class="min-w-0">
                  <div class="flex items-center gap-2">
                    <span class="truncate font-display text-[15px] font-semibold text-ink">
                      <span class="font-mono text-muted">#</span>
                      <span class="font-normal text-muted">{prefix}</span>{name}
                    </span>
                    <span class="rounded-pill bg-waypoint px-2 py-0.5 text-[11px] font-semibold text-white">
                      {Helpers.status_label(t.status)}
                    </span>
                  </div>
                  <div class="mt-1 text-[13px] text-muted">
                    {t.workspace && t.workspace.name} · {Helpers.repo_basename(t.repo_path)}
                  </div>
                </div>
                <span class="shrink-0 text-[13px] font-semibold text-pine-fg">Open →</span>
              </.link>
            </div>
          </section>

          <section :if={@other_items != []} class="space-y-2.5">
            <h2 class="text-[12px] font-semibold uppercase tracking-wide text-muted">
              Unread &amp; live runs ({length(@other_items)})
            </h2>
            <div class="space-y-2">
              <.link
                :for={t <- @other_items}
                patch={~p"/workspaces/#{t.workspace_id}/threads/#{t.id}"}
                class="flex items-center justify-between gap-4 rounded-panel border border-border bg-canvas/60 p-3.5 transition-colors hover:border-pine-border hover:bg-white"
              >
                <% {prefix, name} = Helpers.display_thread_parts(t) %>
                <div class="min-w-0">
                  <div class="flex items-center gap-2">
                    <span class="truncate text-[14px] font-semibold text-ink">
                      <span class="font-mono text-muted">#</span>
                      <span class="font-normal text-muted">{prefix}</span>{name}
                    </span>
                    <span
                      :if={Helpers.working_thread?(t, @live_working_ids)}
                      class="rounded-pill bg-pine-bg px-2 py-0.5 text-[11px] font-semibold text-pine-fg"
                    >
                      Running
                    </span>
                    <span
                      :if={MapSet.member?(@unread_thread_ids, t.id)}
                      class="inline-flex items-center gap-1 text-[11.5px] font-medium text-pine-fg"
                    >
                      <span class="h-1.5 w-1.5 rounded-pill bg-pine"></span>Unread
                    </span>
                  </div>
                  <div class="mt-0.5 text-[12.5px] text-muted">
                    {t.workspace && t.workspace.name}
                  </div>
                </div>
                <span class="shrink-0 text-[12.5px] font-medium text-ink-2">Open →</span>
              </.link>
            </div>
          </section>
        </div>
      </div>
    </div>
    """
  end

  # --- Shared resizable pane separator ---

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :controls, :string, required: true
  attr :side, :string, required: true

  def separator(assigns) do
    ~H"""
    <div
      id={@id}
      role="separator"
      tabindex="0"
      aria-orientation="vertical"
      aria-label={@label}
      aria-controls={@controls}
      data-side={@side}
      phx-hook="PaneResizer"
      phx-update="ignore"
      class="pane-separator"
    >
      <div class="pane-separator-hit"></div>
    </div>
    """
  end

  # --- Borderless Cool Mist Scoped Workspace Sidebar + Slide-Up Git Changes ---

  attr :workspace, :map, required: true
  attr :threads, :list, required: true
  attr :archived_threads, :list, default: []
  attr :show_archived_threads, :boolean, default: false
  attr :show_finished_threads, :boolean, default: false
  attr :active_thread, :map, default: nil
  attr :live_working_ids, :any, default: MapSet.new()
  attr :unread_thread_ids, :any, default: MapSet.new()
  attr :view_mode, :atom, required: true
  attr :needs_filter, :boolean, default: false
  attr :unread_filter, :boolean, default: false
  attr :type_filter, :string, default: "all"
  attr :thread_filter_menu_open?, :boolean, default: false
  attr :epics_count, :integer, default: 0
  attr :epic_rollups, :list, default: []
  attr :active_epic_slug, :string, default: nil
  attr :git_panel_open?, :boolean, default: false
  attr :sidebar_git_changes, :map, default: nil
  attr :sidebar_mode, :atom, default: nil
  attr :selected_diff_path, :string, default: nil

  def thread_sidebar(assigns) do
    needs_count = Enum.count(assigns.threads, &Helpers.needs_attention?/1)

    working_threads =
      Enum.filter(assigns.threads, &Helpers.working_thread?(&1, assigns.live_working_ids))

    working_count = length(working_threads)
    first_working_thread = List.first(working_threads)

    non_general_threads = Enum.reject(assigns.threads, &Helpers.general_thread?/1)
    active_threads = Enum.reject(non_general_threads, &Helpers.finished_thread?/1)
    finished_threads = Enum.filter(non_general_threads, &Helpers.finished_thread?/1)

    active_is_finished? =
      not is_nil(assigns.active_thread) and Helpers.finished_thread?(assigns.active_thread)

    finished_expanded? = assigns.show_finished_threads or active_is_finished?

    filtered =
      active_threads
      |> then(fn list ->
        case assigns.type_filter do
          type when type in ["spec", "research", "design"] ->
            Enum.filter(list, &(Helpers.thread_type(&1) == type))

          _ ->
            list
        end
      end)
      |> then(fn list ->
        if assigns.needs_filter, do: Enum.filter(list, &Helpers.needs_attention?/1), else: list
      end)
      |> then(fn list ->
        if assigns.unread_filter,
          do: Enum.filter(list, &MapSet.member?(assigns.unread_thread_ids, &1.id)),
          else: list
      end)

    filter_active? =
      assigns.needs_filter or assigns.unread_filter or assigns.type_filter != "all"

    filter_label =
      cond do
        assigns.needs_filter -> "Needs you"
        assigns.unread_filter -> "Unread"
        assigns.type_filter == "spec" -> "Specs"
        assigns.type_filter == "research" -> "Research"
        assigns.type_filter == "design" -> "Design"
        true -> "All"
      end

    git_changes = assigns.sidebar_git_changes || %{files: [], count: 0, branch: nil, total_add: 0, total_del: 0, source: nil}
    git_count = Map.get(git_changes, :count, length(Map.get(git_changes, :files, [])))

    assigns =
      assigns
      |> assign(:needs_count, needs_count)
      |> assign(:working_count, working_count)
      |> assign(:first_working_thread, first_working_thread)
      |> assign(:visible_active, filtered)
      |> assign(:finished_threads, finished_threads)
      |> assign(:finished_expanded?, finished_expanded?)
      |> assign(:filter_active?, filter_active?)
      |> assign(:filter_label, filter_label)
      |> assign(:git_changes, git_changes)
      |> assign(:git_count, git_count)

    ~H"""
    <nav
      id="left-sidebar"
      aria-label="Threads"
      class="left-sidebar relative flex shrink-0 flex-col overflow-hidden border-r border-border bg-canvas text-[13.5px] text-ink"
    >
      <!-- Zone 1: Clean Workspace Name + New Thread ONLY -->
      <div class="flex h-[52px] shrink-0 items-center justify-between gap-2 px-3.5">
        <span
          class="truncate font-display text-[15.5px] font-semibold tracking-[-0.02em] text-ink"
          title={@workspace.name}
        >
          {@workspace.name}
        </span>
        <button
          type="button"
          phx-click="start_new_thread"
          aria-label="New spec thread"
          title="New thread"
          class={[
            "flex h-7 w-7 shrink-0 items-center justify-center rounded-control border border-border bg-white text-ink shadow-xs transition-colors hover:bg-surface-2",
            @view_mode == :new_thread && "border-pine-border bg-pine-bg text-pine-fg"
          ]}
        >
          <.plus_icon />
        </button>
      </div>

      <!-- Integrated Search Trigger (⌘K) -->
      <div class="shrink-0 px-3 pb-3">
        <button
          type="button"
          phx-click="open_search"
          aria-current={if @view_mode == :search, do: "page", else: nil}
          class={[
            "flex h-[32px] w-full items-center justify-between rounded-control border px-2.5 text-[13px] shadow-xs transition-colors",
            @view_mode == :search &&
              "border-pine-border bg-pine-bg font-semibold text-pine-fg",
            @view_mode != :search &&
              "border-border bg-white text-muted hover:border-border-strong hover:text-ink"
          ]}
        >
          <span class="flex items-center gap-2">
            <.search_icon />
            <span>Search workspace…</span>
          </span>
          <kbd class="rounded border border-border bg-canvas px-1 py-0.5 font-mono text-[10.5px] text-muted">
            ⌘K
          </kbd>
        </button>
      </div>

      <!-- Zone 2: Scrollable Daily Work (Pinned #general, Active Threads, Inline Epics, Disclosures) -->
      <div class="min-h-0 flex-1 space-y-4 overflow-y-auto px-2.5 pb-3">
        <ul class="space-y-0.5">
          <li>
            <.link
              id="sidebar-general-link"
              patch={~p"/workspaces/#{@workspace.id}/general"}
              aria-current={
                if @active_thread && @active_thread.thread_type == "general" && @view_mode == :thread,
                  do: "page",
                  else: nil
              }
              class={[
                "flex h-[32px] items-center justify-between rounded-control px-2.5 transition-colors",
                @active_thread && @active_thread.thread_type == "general" && @view_mode == :thread &&
                  "border border-pine-border bg-pine-bg font-semibold text-pine-fg",
                !(@active_thread && @active_thread.thread_type == "general" && @view_mode == :thread) &&
                  "text-ink-2 hover:bg-surface-2 hover:text-ink"
              ]}
            >
              <span class="flex items-center gap-1.5">
                <span class="font-mono text-muted">#</span>
                <span>general</span>
              </span>
              <span class="text-[11.5px] text-muted">Plan</span>
            </.link>
          </li>
        </ul>

        <!-- Active Threads with Inline Filter Menu + Uniform '#' Automatic Type Prefixes -->
        <section class="relative">
          <div class="mb-1.5 flex items-center justify-between gap-1 px-2">
            <h3 class="text-[12px] font-semibold text-muted">Active threads</h3>
            <div class="flex items-center gap-1">
              <span
                id="sidebar-needs-count"
                class={[
                  @needs_count == 0 && "sr-only",
                  @needs_count > 0 &&
                    "inline-flex h-4 min-w-4 items-center justify-center rounded-pill bg-waypoint px-1 font-mono text-[10px] font-bold leading-none text-white"
                ]}
                title={"#{@needs_count} thread(s) need attention"}
              >
                {@needs_count}
              </span>
              <button
                id="sidebar-thread-filter-btn"
                type="button"
                phx-click="toggle_thread_filter_menu"
                aria-expanded={to_string(@thread_filter_menu_open?)}
                aria-haspopup="menu"
                class={[
                  "inline-flex h-5 items-center gap-0.5 rounded px-1.5 text-[11.5px] font-medium transition-colors",
                  @filter_active? && "border border-pine-border bg-pine-bg text-pine-fg",
                  !@filter_active? && "text-muted hover:bg-surface-2 hover:text-ink"
                ]}
              >
                <span>{@filter_label}</span>
                <svg
                  class="h-2.5 w-2.5"
                  viewBox="0 0 16 16"
                  fill="none"
                  stroke="currentColor"
                  stroke-width="2"
                  aria-hidden="true"
                >
                  <path d="M4.5 6.5 8 10l3.5-3.5" />
                </svg>
              </button>
              <button
                :if={@filter_active?}
                id="sidebar-clear-filter-btn"
                type="button"
                phx-click="clear_sidebar_filter"
                title="Clear filter"
                aria-label="Clear filter"
                class="flex h-5 w-5 items-center justify-center rounded text-[11px] text-muted hover:bg-surface-2 hover:text-ink"
              >
                ×
              </button>
            </div>
          </div>

          <!-- Inline Filter Popover -->
          <div
            :if={@thread_filter_menu_open?}
            id="thread-type-filter-bar"
            role="menu"
            aria-label="Filter threads"
            class="absolute right-1 top-6 z-40 w-[196px] rounded-panel border border-border bg-white p-1.5 shadow-[0_10px_30px_rgba(19,32,48,0.14)]"
          >
            <div class="px-2.5 py-1 text-[10.5px] font-semibold uppercase tracking-wide text-muted">
              Filter threads
            </div>
            <button
              type="button"
              phx-click="set_sidebar_filter"
              phx-value-filter="all"
              class={[
                "flex w-full items-center justify-between rounded-control px-2.5 py-1.5 text-left text-[12.5px] hover:bg-canvas",
                not @filter_active? && "bg-pine-bg/60 font-semibold text-pine-fg"
              ]}
            >
              <span>All</span>
            </button>
            <button
              type="button"
              phx-click="set_sidebar_filter"
              phx-value-filter="unread"
              class={[
                "flex w-full items-center justify-between rounded-control px-2.5 py-1.5 text-left text-[12.5px] hover:bg-canvas",
                @unread_filter && "bg-pine-bg/60 font-semibold text-pine-fg"
              ]}
            >
              <span>Unread only</span>
              <span class="h-2 w-2 rounded-pill bg-pine"></span>
            </button>
            <button
              type="button"
              phx-click="set_sidebar_filter"
              phx-value-filter="needs"
              class={[
                "flex w-full items-center justify-between rounded-control px-2.5 py-1.5 text-left text-[12.5px] hover:bg-canvas",
                @needs_filter && "bg-pine-bg/60 font-semibold text-pine-fg"
              ]}
            >
              <span>Needs you</span>
              <span class="font-mono text-[11px] text-waypoint">{@needs_count}</span>
            </button>
            <div class="my-1 border-t border-border"></div>
            <button
              :for={
                {val, label, pfx} <- [
                  {"spec", "Specs", "spec-"},
                  {"research", "Research", "research-"},
                  {"design", "Design", "design-"}
                ]
              }
              type="button"
              phx-click="set_sidebar_filter"
              phx-value-filter={val}
              class={[
                "flex w-full items-center justify-between rounded-control px-2.5 py-1.5 text-left text-[12.5px] hover:bg-canvas",
                @type_filter == val && "bg-pine-bg/60 font-semibold text-pine-fg"
              ]}
            >
              <span>{label}</span>
              <span class="font-mono text-[11px] text-muted">{pfx}</span>
            </button>
          </div>

          <%= if @threads == [] do %>
            <p class="px-2.5 text-[12.5px] leading-snug text-muted">
              No threads yet. Start one with + above.
            </p>
          <% else %>
            <p :if={@visible_active == []} class="px-2.5 py-1 text-[12.5px] text-muted">
              {cond do
                @needs_filter -> "Nothing waiting on you right now."
                @unread_filter -> "No unread threads."
                true -> "No matching threads."
              end}
            </p>
            <ul :if={@visible_active != []} class="space-y-0.5">
              <li :for={t <- @visible_active}>
                <% current? =
                  not is_nil(@active_thread) and @view_mode == :thread and
                    @active_thread.id == t.id %>
                <% {prefix, name} = Helpers.display_thread_parts(t) %>
                <% effective_status = Helpers.effective_thread_status(t, @live_working_ids) %>
                <% needs? = Helpers.needs_attention?(t) %>
                <% working? = Helpers.working_thread?(t, @live_working_ids) %>
                <% unread? = not current? and MapSet.member?(@unread_thread_ids, t.id) %>
                <.link
                  patch={~p"/workspaces/#{@workspace.id}/threads/#{t.id}"}
                  aria-current={if current?, do: "page", else: nil}
                  title={"##{prefix}#{name} · #{Helpers.repo_basename(t.repo_path)}"}
                  class={[
                    "flex h-[34px] items-center justify-between gap-2 rounded-control px-2.5 -outline-offset-2 transition-colors",
                    current? && "border border-pine-border bg-pine-bg font-semibold text-pine-fg",
                    !current? && (unread? or needs?) && "font-semibold text-ink hover:bg-surface-2",
                    !current? && not unread? and not needs? &&
                      "text-ink-2 hover:bg-surface-2 hover:text-ink"
                  ]}
                >
                  <span class="flex min-w-0 items-center gap-1.5">
                    <span class={[
                      "shrink-0 font-mono",
                      current? && "text-pine-fg/70",
                      !current? && "text-muted"
                    ]}>
                      #
                    </span>
                    <span class="truncate">
                      <span class={[
                        current? && "font-medium text-pine-fg/75",
                        !current? && "font-normal text-muted"
                      ]}>{prefix}</span>{name}
                    </span>
                  </span>

                  <%= cond do %>
                    <% needs? -> %>
                      <span class="shrink-0 rounded-pill bg-waypoint px-1.5 py-0.5 text-[10.5px] font-bold leading-none text-white">
                        {Helpers.status_label(effective_status)}
                      </span>
                    <% working? -> %>
                      <span class={[
                        "inline-flex shrink-0 items-center gap-1 rounded-pill px-1.5 py-0.5 text-[10.5px] font-semibold leading-none",
                        current? && "bg-white text-pine-fg",
                        !current? && "bg-pine-bg text-pine-fg"
                      ]}>
                        <span class="h-1.5 w-1.5 rounded-pill bg-pine"></span>Run
                      </span>
                    <% unread? -> %>
                      <span
                        data-unread-dot={t.id}
                        class="h-2 w-2 shrink-0 rounded-pill bg-pine"
                        title="New activity since you last viewed"
                      >
                      </span>
                    <% effective_status == "pr_open" -> %>
                      <span class={[
                        "shrink-0 rounded-[4px] px-1.5 py-0.5 text-[10.5px] font-semibold leading-none",
                        current? && "bg-white text-pine-fg",
                        !current? && "bg-pine-bg text-pine-fg"
                      ]}>
                        PR
                      </span>
                    <% true -> %>
                  <% end %>
                </.link>
              </li>
            </ul>
          <% end %>
        </section>

        <!-- Inline Epics Section (Single Home — No Separate Epics Sidebar Swap) -->
        <section>
          <div class="mb-1 flex items-center justify-between px-2">
            <.link
              id="sidebar-epics-link"
              patch={~p"/workspaces/#{@workspace.id}/epics"}
              aria-current={if @view_mode == :epics, do: "page", else: nil}
              class={[
                "text-[12px] font-semibold transition-colors",
                @view_mode == :epics && "text-pine-fg underline",
                @view_mode != :epics && "text-muted hover:text-ink"
              ]}
            >
              Epics
            </.link>
            <div class="flex items-center gap-1">
              <span class="font-mono text-[11px] text-muted">{@epics_count}</span>
              <button
                type="button"
                phx-click="open_new_epic_modal"
                aria-label="New epic"
                title="New epic"
                class="flex h-5 w-5 items-center justify-center rounded text-muted hover:bg-surface-2 hover:text-ink"
              >
                +
              </button>
            </div>
          </div>
          <ul :if={@epic_rollups != []} class="space-y-0.5 text-[13px]">
            <li :for={r <- @epic_rollups}>
              <% ep_active? = @view_mode == :epic and @active_epic_slug == r.epic.slug %>
              <.link
                patch={~p"/workspaces/#{@workspace.id}/epics/#{r.epic.slug}"}
                aria-current={if ep_active?, do: "page", else: nil}
                class={[
                  "flex h-[30px] items-center justify-between gap-2 rounded-control px-2.5 transition-colors",
                  ep_active? && "border border-pine-border bg-pine-bg font-semibold text-pine-fg",
                  !ep_active? && "text-ink-2 hover:bg-surface-2 hover:text-ink"
                ]}
              >
                <span class="truncate">{r.epic.title || r.epic.slug}</span>
                <%= cond do %>
                  <% r.needs_you_count > 0 -> %>
                    <span class="shrink-0 rounded-pill bg-waypoint px-1.5 text-[10.5px] font-bold leading-4 text-white">
                      {r.needs_you_count}
                    </span>
                  <% r.specs_total_count > 0 -> %>
                    <span class={[
                      "shrink-0 font-mono text-[11px]",
                      ep_active? && "text-pine-fg",
                      !ep_active? && "text-muted"
                    ]}>
                      {r.specs_merged_count}/{r.specs_total_count}
                    </span>
                  <% true -> %>
                <% end %>
              </.link>
            </li>
          </ul>
        </section>

        <!-- Collapsible Finished & Archived Disclosures -->
        <section
          :if={@finished_threads != [] or @archived_threads != []}
          class="space-y-1 border-t border-border/80 pt-2.5"
        >
          <div :if={@finished_threads != []}>
            <button
              id="toggle-finished-threads"
              type="button"
              phx-click="toggle_finished_threads"
              aria-expanded={to_string(@finished_expanded?)}
              class="flex h-[28px] w-full items-center justify-between rounded-control px-2 text-[12px] font-medium text-muted hover:bg-surface-2 hover:text-ink"
            >
              <span>{if @finished_expanded?, do: "▾", else: "▸"} Finished</span>
              <span class="font-mono text-[11px]">{length(@finished_threads)}</span>
            </button>
            <ul :if={@finished_expanded?} id="finished-threads-list" class="mt-0.5 space-y-0.5">
              <li :for={t <- @finished_threads}>
                <% current? =
                  not is_nil(@active_thread) and @view_mode == :thread and
                    @active_thread.id == t.id %>
                <% {prefix, name} = Helpers.display_thread_parts(t) %>
                <.link
                  patch={~p"/workspaces/#{@workspace.id}/threads/#{t.id}"}
                  aria-current={if current?, do: "page", else: nil}
                  class={[
                    "flex h-[30px] items-center justify-between gap-2 rounded-control px-2.5 text-[12.5px] transition-colors",
                    current? && "border border-pine-border bg-pine-bg font-semibold text-pine-fg",
                    !current? && "text-muted hover:bg-surface-2 hover:text-ink"
                  ]}
                >
                  <span class="truncate">
                    <span class="font-mono opacity-75">#</span>
                    <span class="opacity-80">{prefix}</span>{name}
                  </span>
                  <span class={["shrink-0", Helpers.status_badge_class(t.status, current?)]}>
                    {Helpers.status_label(t.status)}
                  </span>
                </.link>
              </li>
            </ul>
          </div>

          <div :if={@archived_threads != []}>
            <button
              id="toggle-archived-threads"
              type="button"
              phx-click="toggle_archived_threads"
              aria-expanded={to_string(@show_archived_threads)}
              class="flex h-[28px] w-full items-center justify-between rounded-control px-2 text-[12px] font-medium text-muted hover:bg-surface-2 hover:text-ink"
            >
              <span>{if @show_archived_threads, do: "▾", else: "▸"} Archived</span>
              <span class="font-mono text-[11px]">{length(@archived_threads)}</span>
            </button>
            <ul :if={@show_archived_threads} id="archived-threads-list" class="mt-0.5 space-y-0.5">
              <li
                :for={t <- @archived_threads}
                class="flex items-center gap-1 rounded-control px-2 py-1 text-muted hover:bg-surface-2"
              >
                <.link
                  patch={~p"/workspaces/#{@workspace.id}/threads/#{t.id}"}
                  class="min-w-0 flex-1 truncate text-[12.5px] hover:text-ink"
                >
                  #{t.slug}
                </.link>
                <button
                  type="button"
                  phx-click="unarchive_thread"
                  phx-value-id={t.id}
                  class="shrink-0 rounded-badge px-1.5 py-0.5 text-[11px] font-medium text-pine-fg hover:underline"
                >
                  Restore
                </button>
              </li>
            </ul>
          </div>
        </section>
      </div>

      <!-- Zone 3: VS Code-Style Slide-Up Git Changes Drawer Panel -->
      <section
        id="sidebar-git-changes"
        aria-label="Git changes"
        class="shrink-0 border-t border-border bg-white/90"
      >
        <button
          id="sidebar-git-changes-toggle"
          type="button"
          phx-click="toggle_git_changes_panel"
          aria-expanded={to_string(@git_panel_open?)}
          class="flex h-[36px] w-full items-center justify-between gap-2 px-3 text-left text-[12.5px] font-semibold text-ink transition-colors hover:bg-surface-2/70"
        >
          <span class="flex min-w-0 items-center gap-1.5">
            <svg
              class={[
                "h-3.5 w-3.5 shrink-0 text-muted transition-transform duration-200",
                @git_panel_open? && "rotate-180"
              ]}
              viewBox="0 0 16 16"
              fill="none"
              stroke="currentColor"
              stroke-width="1.8"
              aria-hidden="true"
            >
              <path d="M4.5 9.5 8 6l3.5 3.5" />
            </svg>
            <span class="truncate">Git Changes</span>
            <%= if @git_count > 0 do %>
              <span class="rounded-pill bg-pine-bg px-1.5 py-0.5 font-mono text-[10.5px] font-semibold leading-none text-pine-fg">
                {@git_count}
              </span>
            <% else %>
              <span class="font-mono text-[11px] font-normal text-muted">Clean</span>
            <% end %>
          </span>
          <span
            :if={@git_count > 0 and (@git_changes.total_add > 0 or @git_changes.total_del > 0)}
            class="shrink-0 font-mono text-[11px] font-medium"
          >
            <span class="text-pine-fg">+{@git_changes.total_add}</span>
            <span :if={@git_changes.total_del > 0} class="ml-1 text-error-fg">
              −{@git_changes.total_del}
            </span>
          </span>
        </button>

        <div class={[
          "overflow-hidden transition-[max-height] duration-200 ease-out",
          @git_panel_open? && "max-h-[248px] border-t border-border/80",
          !@git_panel_open? && "max-h-0"
        ]}>
          <div class="flex items-center justify-between gap-2 bg-canvas/80 px-3 py-1.5 font-mono text-[11px] text-muted">
            <span class="truncate" title={@git_changes.branch || "Working tree"}>
              {@git_changes.branch || "Working tree"}
            </span>
            <button
              :if={@sidebar_mode == :diff}
              type="button"
              phx-click="close_sidebar"
              class="shrink-0 font-sans font-semibold text-pine-fg hover:underline"
            >
              Close diff
            </button>
          </div>
          <%= if @git_count == 0 do %>
            <div class="px-3 py-3 text-[12px] text-muted">
              No uncommitted changes detected.
            </div>
          <% else %>
            <ul
              id="sidebar-git-changes-list"
              class="max-h-[202px] space-y-0.5 overflow-y-auto p-1.5 font-mono text-[11.5px]"
            >
              <li :for={file <- Enum.take(@git_changes.files, 40)}>
                <% active_file? = @sidebar_mode == :diff and @selected_diff_path == file.path %>
                <% letter = Helpers.git_change_letter(file[:status]) %>
                <button
                  type="button"
                  phx-click="open_sidebar_git_file"
                  phx-value-path={file.path}
                  phx-value-group={file[:change] && file.change.group}
                  title={file.path}
                  class={[
                    "flex w-full items-center justify-between gap-1.5 rounded-[6px] px-2 py-1.5 text-left transition-colors",
                    active_file? && "border border-pine-border bg-pine-bg font-semibold text-pine-fg",
                    !active_file? && "text-ink-2 hover:bg-surface-2 hover:text-ink"
                  ]}
                >
                  <span class="flex min-w-0 items-center gap-1.5">
                    <span class={[
                      "w-3 shrink-0 font-bold",
                      letter == "A" && "text-pine-fg",
                      letter == "D" && "text-error-fg",
                      letter not in ["A", "D"] && "text-caution-fg"
                    ]}>
                      {letter}
                    </span>
                    <span class="truncate">{Path.basename(file.path)}</span>
                    <span :if={file[:change] && file.change.group == :staged} class="text-muted">
                      Staged
                    </span>
                  </span>
                  <span
                    :if={(file[:additions] || 0) > 0 or (file[:deletions] || 0) > 0}
                    class="shrink-0 text-[10.5px]"
                  >
                    <span :if={(file[:additions] || 0) > 0} class="text-pine-fg">
                      +{file[:additions]}
                    </span>
                    <span :if={(file[:deletions] || 0) > 0} class="ml-0.5 text-error-fg">
                      −{file[:deletions]}
                    </span>
                  </span>
                </button>
              </li>
            </ul>
          <% end %>
        </div>
      </section>

      <!-- Zone 4: Quiet Workspace Utility Strip + Engine Status Footer -->
      <div class="shrink-0 space-y-2 border-t border-border bg-white/75 px-3 py-2.5">
        <div class="grid grid-cols-3 gap-1.5 text-[11.5px] font-medium">
          <button
            id="sidebar-files-arch-btn"
            type="button"
            phx-click="open_workspace_view"
            phx-value-view="files"
            aria-current={if @view_mode in [:files, :architecture, :changes], do: "page", else: nil}
            class={[
              "flex h-7 items-center justify-center gap-1 rounded-control border transition-colors",
              @view_mode in [:files, :architecture, :changes] &&
                "border-pine-border bg-pine-bg font-semibold text-pine-fg",
              @view_mode not in [:files, :architecture, :changes] &&
                "border-border bg-white text-ink-2 hover:bg-surface hover:text-ink"
            ]}
          >
            <.folder_icon />
            <span class="truncate">Files</span>
          </button>
          <.link
            id="rail-design-systems"
            navigate={~p"/workspaces/#{@workspace.id}/design-systems"}
            class="flex h-7 items-center justify-center gap-1 rounded-control border border-border bg-white text-ink-2 transition-colors hover:bg-surface hover:text-ink"
          >
            <.swatch_icon />
            <span class="truncate">Systems</span>
          </.link>
          <.link
            id="rail-journeys"
            navigate={~p"/workspaces/#{@workspace.id}/journeys"}
            class="flex h-7 items-center justify-center gap-1 rounded-control border border-border bg-white text-ink-2 transition-colors hover:bg-surface hover:text-ink"
          >
            <span class="truncate">Journeys</span>
          </.link>
        </div>

        <div class="flex items-center justify-between text-[11.5px] text-muted">
          <%= if @working_count > 0 and @first_working_thread do %>
            <.link
              patch={~p"/workspaces/#{@workspace.id}/threads/#{@first_working_thread.id}"}
              class="flex items-center gap-1.5 font-medium text-pine-fg hover:underline"
              title="Jump to active run"
            >
              <span class="h-1.5 w-1.5 rounded-pill bg-pine"></span>
              <span>Local · <span id="sidebar-working-count">{@working_count}</span> running</span>
            </.link>
          <% else %>
            <span class="flex items-center gap-1.5 font-medium text-ink-2">
              <span class="h-1.5 w-1.5 rounded-pill bg-pine"></span>
              <span>Local engine</span>
              <span id="sidebar-working-count" class="sr-only">0</span>
            </span>
          <% end %>
          <.link
            id="sidebar-environment-link"
            patch={~p"/workspaces/#{@workspace.id}/environment"}
            class="hover:text-ink hover:underline"
            title="Open Environment & Containerfile in Settings"
          >
            Podman
          </.link>
        </div>
      </div>
    </nav>
    """
  end

  # --- Workspace Ready, 0 Threads ---

  attr :workspace, :map, required: true
  attr :primary_cta, :atom, required: true
  attr :model_catalog, :map, default: %{}

  def empty_threads_state(assigns) do
    ~H"""
    <header class="shrink-0 border-b border-border">
      <div class="flex h-14 items-center justify-between gap-4 px-6">
        <h1 class="truncate text-[17.5px] font-semibold text-ink">{@workspace.name}</h1>
        <div class="flex shrink-0 items-center gap-1.5">
          <span
            :for={repo <- @workspace.repo_paths}
            class="rounded-badge bg-surface px-2 py-0.5 font-mono text-[12px] text-ink-2"
          >
            {Helpers.repo_basename(repo)}
          </span>
        </div>
      </div>
    </header>

    <div class="flex min-h-0 flex-1 items-center justify-center overflow-y-auto px-6 py-10">
      <div class="w-full max-w-[540px] space-y-5">
        <div>
          <h2 class="font-display text-[28px] leading-tight text-ink">
            Start your first spec thread
          </h2>
          <p class="mt-2 text-[15px] leading-[1.55] text-ink-2">
            {@workspace.name} is tracking {Enum.map_join(
              @workspace.repo_paths,
              ", ",
              &Helpers.repo_basename/1
            )}. Open a spec thread to draft or edit <code class="font-mono text-[13px]">spec.md</code>
            and run Factory Harness in an isolated checkout.
          </p>
        </div>

        <dl class="divide-y divide-border rounded-panel border border-border-strong bg-white text-[14px]">
          <div class="flex items-center justify-between px-4 py-2.5">
            <dt class="text-muted">Planner</dt>
            <dd class="font-semibold text-ink">
              {Helpers.planner_label_with_harness(@workspace.default_planner, @model_catalog)}
            </dd>
          </div>
          <div class="flex items-center justify-between px-4 py-2.5">
            <dt class="text-muted">Builder (workhorse)</dt>
            <dd class="text-right">
              <span class="font-semibold text-ink">
                {Helpers.model_display_name(@workspace.default_builder)}
              </span>
              <span class="ml-1.5 font-mono text-[12px] text-muted">
                {@workspace.default_builder}
              </span>
            </dd>
          </div>
          <div class="flex items-center justify-between px-4 py-2.5">
            <dt class="text-muted">Reviewer (workhorse)</dt>
            <dd class="text-right">
              <span class="font-semibold text-ink">
                {Helpers.model_display_name(@workspace.default_reviewer)}
              </span>
              <span class="ml-1.5 font-mono text-[12px] text-muted">
                {@workspace.default_reviewer}
              </span>
            </dd>
          </div>
        </dl>

        <div class="flex flex-wrap items-center gap-2.5">
          <button
            type="button"
            phx-click="start_new_thread"
            class={[
              "inline-flex h-10 items-center gap-2 rounded-control px-5 text-[14.5px] font-semibold",
              @primary_cta == :empty_start_thread && "bg-cta text-white hover:bg-cta-hover",
              @primary_cta != :empty_start_thread &&
                "border border-border-strong bg-white text-ink hover:bg-surface"
            ]}
          >
            <.plus_icon /> Start spec thread
          </button>
        </div>
      </div>
    </div>
    """
  end

  # --- New Thread Form (01-new-thread-type-picker & 04-thread-new.html) ---

  attr :workspace, :map, required: true
  attr :new_thread_form, :map, required: true
  attr :new_thread_error, :string, default: nil
  attr :has_existing_threads, :boolean, default: false
  attr :primary_cta, :atom, required: true
  attr :model_catalog, :map, default: %{}
  attr :planner_other_open?, :boolean, default: false
  attr :planner_other_value, :string, default: ""
  attr :planner_other_error, :string, default: nil
  attr :planner_other_location, :string, default: nil

  def new_thread_form(assigns) do
    selected_type =
      case assigns.new_thread_form["thread_type"] do
        t when t in ["spec", "research", "design"] -> t
        _ -> "spec"
      end

    heading =
      case selected_type do
        "research" -> "New research thread"
        "design" -> "New design thread"
        _ -> "New spec thread"
      end

    assigns =
      assigns
      |> assign(:selected_type, selected_type)
      |> assign(:heading, heading)

    ~H"""
    <header class="shrink-0 border-b border-border">
      <div class="flex h-14 items-center justify-between gap-4 px-6">
        <h1 class="text-[17.5px] font-semibold leading-tight text-ink">{@heading}</h1>
        <button
          :if={@has_existing_threads}
          type="button"
          phx-click="cancel_new_thread"
          class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink hover:bg-surface"
        >
          Cancel
        </button>
      </div>
    </header>

    <div class="min-h-0 flex-1 overflow-y-auto px-6 py-7">
      <form
        id="new-thread-form"
        phx-submit="create_thread"
        phx-change="new_thread_change"
        class="mx-auto max-w-[640px] space-y-5"
      >
        <div
          :if={@new_thread_error}
          role="alert"
          class="rounded-control border border-error-border bg-error-bg px-3 py-2 text-[13.5px] font-medium text-error-fg"
        >
          {@new_thread_error}
        </div>

        <fieldset>
          <legend class="mb-2 text-[14px] font-semibold text-ink">Thread type</legend>
          <div class="grid grid-cols-3 gap-2.5">
            <label
              :for={
                {val, label, desc} <- [
                  {"spec", "Spec", "Draft a spec, run Builder + Reviewer, and open a PR."},
                  {"research", "Research", "Explore code, save findings, and spin off specs later."},
                  {"design", "Design", "Iterate on HTML screens, visual captures, and UX flows."}
                ]
              }
              id={"new-thread-type-#{val}"}
              class={[
                "flex cursor-pointer flex-col rounded-control p-3 transition-colors",
                @selected_type == val && "border-2 border-pine bg-pine-bg/45",
                @selected_type != val &&
                  "border border-border-strong bg-white hover:border-input-border"
              ]}
            >
              <span class="flex items-center justify-between gap-2">
                <span class={[
                  "inline-flex items-center gap-1.5 text-[14px] font-semibold",
                  @selected_type == val && "text-pine-fg",
                  @selected_type != val && "text-ink"
                ]}>
                  <ThreadTypeComponents.thread_type_icon type={val} />
                  <span>{label}</span>
                </span>
                <input
                  type="radio"
                  name="thread[thread_type]"
                  value={val}
                  checked={@selected_type == val}
                  class="accent-pine"
                />
              </span>
              <span class={[
                "mt-1.5 text-[12.5px] leading-snug",
                @selected_type == val && "text-ink-2",
                @selected_type != val && "text-muted"
              ]}>
                {desc}
              </span>
            </label>
          </div>
        </fieldset>

        <div class="grid grid-cols-2 gap-3">
          <div>
            <label for="new-thread-title" class="block text-[13.5px] font-semibold text-ink">
              {if @selected_type == "spec", do: "Spec title", else: "Title or slug"}
            </label>
            <input
              id="new-thread-title"
              name="thread[title]"
              type="text"
              required
              value={@new_thread_form["title"]}
              placeholder={
                case @selected_type do
                  "research" -> "e.g. auth-token-lifecycle"
                  "design" -> "e.g. thread-types-ux"
                  _ -> "e.g. Add usage alerts"
                end
              }
              class="mt-1.5 h-10 w-full rounded-control border border-input-border bg-white px-3 text-[14px] text-ink placeholder:text-sublabel focus:border-pine focus:outline-none"
            />
          </div>

          <div>
            <label for="new-thread-repo" class="block text-[13.5px] font-semibold text-ink">
              Target repository
            </label>
            <div class="relative mt-1.5">
              <select
                id="new-thread-repo"
                name="thread[repo_path]"
                class="h-10 w-full appearance-none rounded-control border border-input-border bg-white pl-3 pr-9 font-mono text-[13px] text-ink focus:border-pine focus:outline-none"
              >
                <option
                  :for={repo <- @workspace.repo_paths}
                  value={repo}
                  selected={@new_thread_form["repo_path"] == repo}
                >
                  {Helpers.repo_basename(repo)}
                </option>
              </select>
              <span class="pointer-events-none absolute right-3 top-1/2 -translate-y-1/2 text-muted">
                <.chevron_down_icon />
              </span>
            </div>
          </div>
        </div>

        <div :if={@selected_type == "design"}>
          <label for="new-thread-design-path" class="block text-[13.5px] font-semibold text-ink">
            Design package path <span class="font-normal text-muted">(optional)</span>
          </label>
          <p class="mt-0.5 text-[12.5px] text-muted">
            Link a local folder containing <code class="font-mono text-[12px]">brief.md</code>
            and <code class="font-mono text-[12px]">screens/*.html</code>. Leave blank to create a package.
          </p>
          <input
            id="new-thread-design-path"
            name="thread[design_package_path]"
            type="text"
            value={@new_thread_form["design_package_path"]}
            placeholder="/path/to/designs/package"
            class="mt-1.5 h-10 w-full rounded-control border border-input-border bg-white px-3 font-mono text-[13px] text-ink placeholder:text-sublabel focus:border-pine focus:outline-none"
          />
          <details class="mt-3 text-[13px]" open={@new_thread_form["design_url"] not in [nil, ""]}>
            <summary class="cursor-pointer font-semibold text-pine-fg">Start from URL</summary>
            <label class="mt-2 block">
              Page URL
              <input
                type="url"
                class="mt-1 block h-10 w-full rounded-control border border-input-border px-3"
                name="thread[design_url]"
                placeholder="https://example.com"
                value={@new_thread_form["design_url"]}
              />
            </label>
            <div class="studio-row">
              <label>Viewport
              <select name="thread[design_width]">
                <option
                  :for={width <- ~w(1440 1024 768 390)}
                  value={width}
                  selected={@new_thread_form["design_width"] == width}
                >
                  {width}
                </option>
              </select></label>
              <label><input
                type="checkbox"
                name="thread[design_local]"
                value="true"
                checked={@new_thread_form["design_local"] == "true"}
              /> Capture local app</label>
            </div>
          </details>
        </div>

        <div>
          <div class="flex items-center justify-between gap-2">
            <label for="new-thread-prompt" class="text-[13.5px] font-semibold text-ink">
              <%= case @selected_type do %>
                <% "research" -> %>
                  Starting question <span class="font-normal text-muted">(optional)</span>
                <% "design" -> %>
                  Design direction or brief <span class="font-normal text-muted">(optional)</span>
                <% _ -> %>
                  What do you want to plan?
              <% end %>
            </label>
            <.dictation_control
              id={"dictation-new-thread-#{@workspace.id}"}
              editor="new-thread-prompt"
            />
          </div>
          <p class="mt-0.5 text-[13px] text-muted">
            <%= case @selected_type do %>
              <% "research" -> %>
                Your Researcher inspects the repo read-only, cites exact
                <code class="font-mono text-[12px]">file:line</code> paths, and saves Markdown notes.
              <% "design" -> %>
                Iterate on UX flows, screens, and captures before spawning a linked Spec thread.
              <% _ -> %>
                Describe the outcome, constraints, and edge cases. Your Planner inspects the repo read-only and writes <code class="font-mono text-[12.5px]">spec.md</code>.
            <% end %>
          </p>
          <textarea
            id="new-thread-prompt"
            name="thread[prompt]"
            rows="3"
            placeholder={
              case @selected_type do
                "research" ->
                  "e.g. Trace how refresh tokens are rotated and where 401 bursts originate..."

                "design" ->
                  "e.g. Explore navigation and drawer states for multi-type threads..."

                _ ->
                  "Describe the outcome, constraints, and edge cases you already know..."
              end
            }
            class="mt-1.5 block w-full rounded-control border border-input-border bg-white px-3.5 py-2.5 text-[14.5px] leading-[1.5] text-ink placeholder:text-sublabel focus:border-pine focus:outline-none"
          >{@new_thread_form["prompt"]}</textarea>
        </div>

        <%= if @selected_type == "spec" do %>
          <fieldset>
            <legend class="text-[14px] font-semibold text-ink">
              Channel models
              <span class="font-normal text-muted">(inherited from workspace defaults)</span>
            </legend>
            <div class="mt-2.5 grid grid-cols-[minmax(0,1.35fr)_repeat(2,minmax(0,1fr))] gap-3">
              <div>
                <label for="new-thread-planner" class="block text-[13px] font-medium text-muted">
                  Planner
                </label>
                <div class="mt-1">
                  <.planner_select
                    id="new-thread-planner"
                    name="thread[planner]"
                    selected={@new_thread_form["planner"]}
                    model_catalog={@model_catalog}
                    other_open?={@planner_other_open? and @planner_other_location == "new-thread"}
                    other_value={@planner_other_value}
                    other_error={@planner_other_error}
                    location="new-thread"
                    class="h-10 w-full appearance-none rounded-control border border-input-border bg-white pl-3 pr-9 text-[14px] font-medium text-ink focus:border-pine focus:outline-none"
                  />
                </div>
              </div>

              <div>
                <label for="new-thread-builder" class="block text-[13px] font-medium text-muted">
                  Builder (workhorse)
                </label>
                <div class="relative mt-1">
                  <select
                    id="new-thread-builder"
                    name="thread[builder]"
                    class="h-10 w-full appearance-none rounded-control border border-input-border bg-white pl-3 pr-9 text-[14px] font-medium text-ink focus:border-pine focus:outline-none"
                  >
                    <option
                      :for={{label, val} <- Helpers.builder_options(@new_thread_form["builder"])}
                      disabled={not Models.harness_supported?(val)}
                      value={val}
                      selected={@new_thread_form["builder"] == val}
                    >
                      {if Models.harness_supported?(val), do: label, else: label <> " (unavailable)"}
                    </option>
                  </select>
                  <span class="pointer-events-none absolute right-3 top-1/2 -translate-y-1/2 text-muted">
                    <.chevron_down_icon />
                  </span>
                </div>
              </div>

              <div>
                <label for="new-thread-reviewer" class="block text-[13px] font-medium text-muted">
                  Reviewer (workhorse)
                </label>
                <div class="relative mt-1">
                  <select
                    id="new-thread-reviewer"
                    name="thread[reviewer]"
                    class="h-10 w-full appearance-none rounded-control border border-input-border bg-white pl-3 pr-9 text-[14px] font-medium text-ink focus:border-pine focus:outline-none"
                  >
                    <option
                      :for={{label, val} <- Helpers.reviewer_options(@new_thread_form["reviewer"])}
                      disabled={not Models.harness_supported?(val)}
                      value={val}
                      selected={@new_thread_form["reviewer"] == val}
                    >
                      {if Models.harness_supported?(val), do: label, else: label <> " (unavailable)"}
                    </option>
                  </select>
                  <span class="pointer-events-none absolute right-3 top-1/2 -translate-y-1/2 text-muted">
                    <.chevron_down_icon />
                  </span>
                </div>
              </div>
            </div>
          </fieldset>

          <div class="space-y-2.5 pt-2">
            <div class="flex flex-wrap items-center gap-2.5">
              <button
                type="submit"
                name="planning_mode"
                value="full"
                class={[
                  "inline-flex h-10 items-center justify-center rounded-control px-5 text-[14.5px] font-semibold",
                  @primary_cta == :write_spec_new_thread && "bg-cta text-white hover:bg-cta-hover",
                  @primary_cta != :write_spec_new_thread &&
                    "border border-border-strong bg-white text-ink hover:bg-surface"
                ]}
              >
                Write spec
              </button>
              <button
                type="submit"
                name="planning_mode"
                value="fast"
                class="inline-flex h-10 items-center justify-center rounded-control border border-border-strong bg-white px-4 text-[14px] font-semibold text-ink hover:border-input-border hover:bg-surface"
              >
                Fast spec
              </button>
            </div>
            <p class="text-[13px] leading-[1.45] text-ink-2">
              Write spec runs Scout &amp; propose → Critic → Write spec (best for real features). Fast spec writes
              <code class="font-mono text-[12px]">spec.md</code> in one pass for small tasks.
            </p>
          </div>
        <% else %>
          <div class="space-y-3 border-t border-border pt-4">
            <div class="flex flex-wrap items-center justify-between gap-3">
              <div class="min-w-0 flex-1">
                <p class="text-[13.5px] font-semibold text-ink">
                  Default {Helpers.thread_type_label(@selected_type)} setup
                </p>
                <p class="mt-0.5 text-[12.5px] text-muted">
                  <%= if @selected_type == "research" do %>
                    Single model with read-only repo access and editable Markdown notes. No Builder/Reviewer run queue.
                  <% else %>
                    Single model with Design Artifacts drawer and browser previews. No Builder/Reviewer run queue.
                  <% end %>
                </p>
              </div>
              <div class="w-[240px] shrink-0">
                <label for="new-thread-planner" class="sr-only">Model</label>
                <.planner_select
                  id="new-thread-planner"
                  name="thread[planner]"
                  selected={@new_thread_form["planner"]}
                  model_catalog={@model_catalog}
                  other_open?={@planner_other_open? and @planner_other_location == "new-thread"}
                  other_value={@planner_other_value}
                  other_error={@planner_other_error}
                  location="new-thread"
                  class="h-10 w-full appearance-none rounded-control border border-input-border bg-white pl-3 pr-9 text-[13.5px] font-medium text-ink focus:border-pine focus:outline-none"
                />
              </div>
            </div>

            <div class="flex flex-wrap items-center gap-2.5 pt-1">
              <button
                type="submit"
                class={[
                  "inline-flex h-10 items-center justify-center rounded-control px-5 text-[14.5px] font-semibold",
                  @primary_cta == :write_spec_new_thread && "bg-cta text-white hover:bg-cta-hover",
                  @primary_cta != :write_spec_new_thread &&
                    "border border-border-strong bg-white text-ink hover:bg-surface"
                ]}
              >
                Create thread
              </button>
            </div>
          </div>
        <% end %>
      </form>
    </div>
    """
  end

  # --- Shared Concept A Header Primitives ---

  attr :thread, :map, required: true

  def header_thread_title(assigns) do
    {prefix, name} = Helpers.display_thread_parts(assigns.thread)
    assigns = assigns |> assign(:prefix, prefix) |> assign(:name, name)

    ~H"""
    <h1 class="flex min-w-0 items-baseline gap-1 font-display text-[17px] font-semibold leading-tight tracking-[-0.015em] text-ink">
      <span class="shrink-0 font-mono text-[14.5px] font-medium text-muted" aria-hidden="true">#</span>
      <span class="truncate"><span :if={@prefix != ""} class="font-medium text-muted">{@prefix}</span>{@name}</span>
    </h1>
    """
  end

  attr :people, :list, default: []
  attr :status, :atom, default: :syncing
  attr :queued, :integer, default: 0

  def header_shared_avatars(assigns) do
    ~H"""
    <div
      :if={@people != []}
      class="mr-0.5 hidden items-center -space-x-1.5 @3xl:flex"
      title={"#{Enum.map_join(@people, ", ", & &1["name"])} viewing · #{shared_sync_label(@status, @queued)}"}
      aria-label="Teammates viewing this thread"
    >
      <span
        :for={person <- Enum.take(@people, 4)}
        class="flex h-6 w-6 items-center justify-center rounded-full border-2 border-white bg-pine-bg text-[10px] font-bold text-pine-fg"
      >
        {(person["name"] || "?") |> String.first() |> String.upcase()}
      </span>
    </div>
    """
  end

  attr :thread, :map, required: true
  attr :checkout_info, :map, default: nil
  attr :latest_run, :map, default: nil
  attr :header_popover, :atom, default: nil
  attr :shared_linked?, :boolean, default: false
  attr :shared_people, :list, default: []
  attr :shared_status, :atom, default: :syncing
  attr :shared_queued, :integer, default: 0
  attr :shared_policy, :map, default: %{}

  def header_checkout_popover(assigns) do
    open? = assigns.header_popover == :checkout
    repo = Helpers.repo_basename(assigns.thread.repo_path)
    branch = assigns.checkout_info && assigns.checkout_info.branch

    trigger_title =
      if is_binary(branch) and branch != "", do: "#{repo} · #{branch}", else: repo

    assigns =
      assigns
      |> assign(:open?, open?)
      |> assign(:repo, repo)
      |> assign(:branch, branch)
      |> assign(:trigger_title, trigger_title)

    ~H"""
    <div
      class="shrink-0 @2xl:relative"
      phx-click-away={if @open?, do: JS.push("close_header_popover"), else: nil}
    >
      <button
        id="header-checkout-trigger"
        type="button"
        phx-click="toggle_header_popover"
        phx-value-name="checkout"
        aria-expanded={to_string(@open?)}
        aria-haspopup="dialog"
        title={@trigger_title}
        class={[
          "inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-control border px-2 font-mono text-[12px] transition-colors",
          @open? && "border-pine-border bg-pine-bg text-pine-fg",
          !@open? && "border-border bg-white text-ink-2 hover:bg-canvas hover:text-ink"
        ]}
      >
        <.branch_icon />
        <span class="hidden max-w-[140px] truncate @2xl:inline">
          {@branch || @repo}
        </span>
        <span class="hidden max-w-[110px] truncate @lg:inline @2xl:hidden">
          {@repo}
        </span>
        <.chevron_down_icon />
      </button>

      <div
        :if={@open?}
        id="run-checkout-info"
        data-header-popover-panel="checkout"
        role="dialog"
        aria-label="Run checkout and branch info"
        class="absolute right-0 top-9 z-40 w-[328px] max-w-[calc(100cqw-2.5rem)] rounded-panel border border-border-strong bg-white p-3.5 shadow-[0_12px_32px_rgba(19,32,48,0.16)]"
      >
        <div class="flex items-center justify-between border-b border-border pb-2">
          <span class="text-[11.5px] font-semibold uppercase tracking-wide text-muted">
            Repository &amp; Checkout
          </span>
          <%= if @checkout_info do %>
            <span class={[
              "rounded-badge px-1.5 py-0.5 font-mono text-[11px] font-semibold",
              @checkout_info.exists? && "bg-surface text-ink",
              not @checkout_info.exists? && "bg-caution-bg text-caution-fg"
            ]}>
              {Helpers.isolation_label(@checkout_info.isolation)}
            </span>
          <% else %>
            <span class="rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[11px] text-muted">
              Main repo
            </span>
          <% end %>
        </div>

        <dl class="mt-2.5 space-y-2 text-[12.5px]">
          <div class="flex items-center justify-between gap-2">
            <dt class="text-muted">Repository</dt>
            <dd class="truncate font-mono font-medium text-ink">{@repo}</dd>
          </div>

          <%= if @checkout_info do %>
            <div
              :if={@checkout_info.branch || @checkout_info.target_pr_branch}
              class="flex items-center justify-between gap-2"
            >
              <dt class="text-muted">Branch</dt>
              <dd class="min-w-0 truncate font-mono font-medium text-ink">
                <span :if={@checkout_info.branch}>{@checkout_info.branch}</span>
                <span :if={@checkout_info.target_pr_branch} class="text-muted">
                  → <span class="text-pine-fg">{@checkout_info.target_pr_branch}</span>
                </span>
              </dd>
            </div>
            <div :if={@checkout_info.start_commit} class="flex items-center justify-between gap-2">
              <dt class="text-muted">Base commit</dt>
              <dd class="font-mono text-ink-2">@ {@checkout_info.start_commit}</dd>
            </div>
            <div
              :if={is_binary(@checkout_info.checkout_dir) and @checkout_info.checkout_dir != ""}
              class="pt-1"
            >
              <dt class="mb-1 text-[11.5px] text-muted">Checkout path</dt>
              <dd class="flex items-center justify-between gap-1.5 rounded-control border border-border bg-canvas px-2 py-1.5 font-mono text-[11px] text-ink-2">
                <span title={@checkout_info.checkout_dir} class="select-all truncate">
                  {@checkout_info.checkout_dir}
                </span>
                <button
                  type="button"
                  id="checkout-copy-path"
                  data-copy-text={@checkout_info.checkout_dir}
                  phx-hook="CopyCheckoutPath"
                  title="Copy checkout path"
                  aria-label="Copy checkout path"
                  class="flex h-6 w-6 shrink-0 cursor-pointer items-center justify-center rounded text-muted hover:bg-white hover:text-ink"
                >
                  <.copy_icon />
                </button>
              </dd>
            </div>
          <% else %>
            <p class="text-[12px] leading-relaxed text-muted">
              No isolated run checkout yet. Runs create a clean worktree automatically.
            </p>
          <% end %>

          <div
            :if={@latest_run && is_number(@latest_run.cost_usd) && @latest_run.cost_usd > 0}
            class="flex items-center justify-between border-t border-border pt-2"
          >
            <dt class="text-muted">Run spend</dt>
            <dd class="font-mono tabular-nums text-ink-2">
              {Helpers.format_cost(@latest_run.cost_usd)}
              <span :if={is_number(@latest_run.budget_usd)} class="text-muted">
                of {Helpers.format_cost(@latest_run.budget_usd)}
              </span>
            </dd>
          </div>

          <div :if={@shared_linked?} class="space-y-1 border-t border-border pt-2 text-[12px]">
            <div class="flex items-center justify-between gap-2">
              <dt class="text-muted">Cloud sync</dt>
              <dd role="status" class="font-medium text-pine-fg">
                {shared_sync_label(@shared_status, @shared_queued)}
              </dd>
            </div>
            <div :if={@shared_people != []} class="flex items-center justify-between gap-2">
              <dt class="text-muted">Viewing</dt>
              <dd class="truncate text-ink-2">
                {Enum.map_join(@shared_people, ", ", & &1["name"])}
              </dd>
            </div>
            <div
              :if={@shared_policy["zdr_only"] || @shared_policy["us_only"]}
              class="flex flex-wrap gap-1.5 pt-0.5 text-[11px] text-muted"
            >
              <span :if={@shared_policy["zdr_only"]} class="rounded-badge bg-canvas px-1.5 py-0.5">
                Zero data retention
              </span>
              <span :if={@shared_policy["us_only"]} class="rounded-badge bg-canvas px-1.5 py-0.5">
                US only
              </span>
            </div>
          </div>
        </dl>
      </div>
    </div>
    """
  end

  attr :thread, :map, required: true
  attr :source_thread, :map, default: nil
  attr :spawned_threads, :list, default: []
  attr :lineage_chain, :list, default: []
  attr :header_popover, :atom, default: nil

  def header_lineage_popover(assigns) do
    epic = Map.get(assigns.thread, :epic)
    open? = assigns.header_popover == :lineage

    show? =
      length(assigns.lineage_chain) > 1 or
        not is_nil(assigns.source_thread) or
        assigns.spawned_threads != [] or
        not is_nil(epic)

    count =
      max(
        length(assigns.lineage_chain),
        1 + if(assigns.source_thread, do: 1, else: 0) + length(assigns.spawned_threads)
      )

    assigns =
      assigns
      |> assign(:epic, epic)
      |> assign(:open?, open?)
      |> assign(:show?, show?)
      |> assign(:count, count)

    ~H"""
    <div
      :if={@show?}
      class="shrink-0 @2xl:relative"
      phx-click-away={if @open?, do: JS.push("close_header_popover"), else: nil}
    >
      <button
        id="thread-lineage-trigger"
        type="button"
        phx-click="toggle_header_popover"
        phx-value-name="lineage"
        aria-expanded={to_string(@open?)}
        aria-haspopup="dialog"
        title={"Thread lineage (#{@count})"}
        class={[
          "inline-flex h-6 cursor-pointer items-center gap-1 whitespace-nowrap rounded-pill border px-2 text-[11.5px] font-medium transition-colors",
          @open? && "border-pine-border bg-pine-bg text-pine-fg",
          !@open? && "border-border bg-white text-ink-2 hover:bg-surface"
        ]}
      >
        <.lineage_icon />
        <span class="hidden @xl:inline">Lineage</span>
        <span class="font-mono text-[11px]">{@count}</span>
      </button>

      <div
        :if={@open?}
        id="thread-lineage-popover"
        data-header-popover-panel="lineage"
        role="dialog"
        aria-label="Entity lineage"
        class="absolute right-0 top-8 z-40 w-[300px] max-w-[calc(100cqw-2.5rem)] rounded-panel border border-border-strong bg-white p-3 shadow-[0_12px_32px_rgba(19,32,48,0.16)]"
      >
        <div class="mb-2 flex items-center justify-between gap-2">
          <span class="text-[11.5px] font-semibold uppercase tracking-wide text-muted">
            Thread Lineage ({@count})
          </span>
          <.link
            :if={@epic}
            id="lineage-view-epic-link"
            patch={~p"/workspaces/#{@thread.workspace_id}/epics/#{@epic.slug}?tab=lineage"}
            class="shrink-0 whitespace-nowrap text-[11.5px] font-semibold text-pine-fg hover:underline"
          >
            View epic →
          </.link>
        </div>

        <div :if={@source_thread} class="mb-2">
          <.link
            id="provenance-backlink"
            patch={~p"/workspaces/#{@thread.workspace_id}/threads/#{@source_thread.id}"}
            class="flex w-full items-center justify-between gap-2 rounded-control border border-pine-border bg-pine-bg/70 px-2.5 py-1.5 text-[12px] font-medium text-pine-fg hover:bg-pine-bg"
          >
            <span class="truncate">
              ← {provenance_label(@source_thread)}: <b class="font-mono font-semibold">{@source_thread.slug}</b>
            </span>
          </.link>
        </div>

        <div :if={length(@lineage_chain) > 1} class="space-y-1">
          <%= for {node, idx} <- Enum.with_index(@lineage_chain) do %>
            <% {n_prefix, n_name} = Helpers.display_thread_parts(node) %>
            <%= if node.id == @thread.id do %>
              <div class="flex items-center gap-2 rounded-control border border-pine-border bg-pine-bg px-2 py-1.5 text-[12.5px] font-semibold text-pine-fg">
                <span class="font-mono text-[11px] opacity-75">{idx + 1}.</span>
                <span class="truncate font-mono"><span :if={n_prefix != ""} class="opacity-70">{n_prefix}</span>{n_name}</span>
                <span class="ml-auto text-[10.5px]">Current</span>
              </div>
            <% else %>
              <.link
                patch={~p"/workspaces/#{@thread.workspace_id}/threads/#{node.id}"}
                class="flex items-center gap-2 rounded-control px-2 py-1.5 text-[12.5px] text-ink-2 hover:bg-canvas hover:text-ink"
              >
                <span class="font-mono text-[11px] text-muted">{idx + 1}.</span>
                <span class="truncate font-mono"><span :if={n_prefix != ""} class="text-muted">{n_prefix}</span>{n_name}</span>
              </.link>
            <% end %>
          <% end %>
        </div>

        <div :if={@spawned_threads != []} class="mt-2 border-t border-border pt-2">
          <div class="mb-1 text-[11px] font-semibold uppercase tracking-wide text-muted">
            Spawned threads
          </div>
          <div class="space-y-1">
            <.link
              :for={spawned <- @spawned_threads}
              id={"spawned-backlink-#{spawned.id}"}
              patch={~p"/workspaces/#{@thread.workspace_id}/threads/#{spawned.id}"}
              class="flex items-center justify-between gap-2 rounded-control px-2 py-1.5 text-[12px] font-medium text-pine-fg hover:bg-pine-bg/60"
            >
              <span class="truncate">
                Spawned {Helpers.thread_type(spawned)}: <b class="font-mono font-semibold">#{spawned.slug}</b>
              </span>
            </.link>
          </div>
        </div>
      </div>
    </div>
    """
  end

  attr :thread, :map, required: true
  attr :header_popover, :atom, default: nil
  attr :has_pr?, :boolean, default: false
  attr :checkout_info, :map, default: nil
  attr :design_linked?, :boolean, default: false
  attr :design_undo, :any, default: nil

  def header_more_menu(assigns) do
    open? = assigns.header_popover == :more
    is_design? = Helpers.design_thread?(assigns.thread)
    is_general? = Helpers.general_thread?(assigns.thread)

    checkout_dir =
      assigns.checkout_info &&
        is_binary(assigns.checkout_info.checkout_dir) &&
        assigns.checkout_info.checkout_dir != "" &&
        assigns.checkout_info.checkout_dir

    assigns =
      assigns
      |> assign(:open?, open?)
      |> assign(:is_design?, is_design?)
      |> assign(:is_general?, is_general?)
      |> assign(:checkout_dir, checkout_dir)

    ~H"""
    <div
      class="relative shrink-0"
      phx-click-away={if @open?, do: JS.push("close_header_popover"), else: nil}
    >
      <button
        id="header-more-btn"
        type="button"
        phx-click="toggle_header_popover"
        phx-value-name="more"
        aria-expanded={to_string(@open?)}
        aria-haspopup="menu"
        aria-label="More thread actions"
        class={[
          "flex h-8 w-8 cursor-pointer items-center justify-center rounded-control border transition-colors",
          @open? && "border-pine-border bg-pine-bg text-pine-fg",
          !@open? && "border-border bg-white text-muted hover:bg-canvas hover:text-ink"
        ]}
      >
        <.dots_icon />
      </button>

      <div
        :if={@open?}
        id="header-more-menu"
        data-header-popover-panel="more"
        role="menu"
        aria-label="Thread actions"
        class="absolute right-0 top-9 z-40 w-[236px] rounded-panel border border-border-strong bg-white p-1.5 text-[13px] shadow-[0_12px_32px_rgba(19,32,48,0.16)]"
      >
        <button
          :if={@has_pr? and @thread.status != "merged"}
          id="header-sync-pr-btn"
          type="button"
          phx-click="sync_pr_status"
          class="flex w-full cursor-pointer items-center gap-2 rounded-control px-2.5 py-1.5 text-left font-medium text-ink-2 hover:bg-canvas hover:text-ink"
        >
          <.rescan_icon />
          <span>Refresh PR status</span>
        </button>

        <%= if @is_design? and @design_linked? do %>
          <button
            id="header-studio-reload-btn"
            type="button"
            phx-click="studio_reload"
            class="flex w-full cursor-pointer items-center gap-2 rounded-control px-2.5 py-1.5 text-left font-medium text-ink-2 hover:bg-canvas hover:text-ink"
          >
            <.rescan_icon />
            <span>Reload package</span>
          </button>
          <button
            id="header-studio-readiness-btn"
            type="button"
            phx-click="studio_readiness"
            class="flex w-full cursor-pointer items-center gap-2 rounded-control px-2.5 py-1.5 text-left font-medium text-ink-2 hover:bg-canvas hover:text-ink"
          >
            <.check_icon />
            <span>Handoff readiness</span>
          </button>
          <button
            :if={@design_undo}
            id="header-studio-undo-btn"
            type="button"
            phx-click="studio_undo"
            class="flex w-full cursor-pointer items-center gap-2 rounded-control px-2.5 py-1.5 text-left font-medium text-ink-2 hover:bg-canvas hover:text-ink"
          >
            <.undo_icon />
            <span>{if elem(@design_undo, 0), do: "Undo batch snap", else: "Undo studio change"}</span>
          </button>
          <button
            id="header-change-package-btn"
            type="button"
            phx-click="toggle_design_path_editor"
            class="flex w-full cursor-pointer items-center gap-2 rounded-control px-2.5 py-1.5 text-left font-medium text-ink-2 hover:bg-canvas hover:text-ink"
          >
            <.file_icon />
            <span>Change package path…</span>
          </button>
        <% end %>

        <button
          :if={@checkout_dir}
          type="button"
          id="header-copy-path"
          data-copy-text={@checkout_dir}
          phx-hook="CopyCheckoutPath"
          class="flex w-full cursor-pointer items-center gap-2 rounded-control px-2.5 py-1.5 text-left font-medium text-ink-2 hover:bg-canvas hover:text-ink"
        >
          <.copy_icon />
          <span>Copy worktree path</span>
        </button>

        <%= if not @is_general? do %>
          <button
            id="header-compact-thread-btn"
            type="button"
            phx-click="compact_thread_now"
            class="flex w-full cursor-pointer items-center gap-2 rounded-control px-2.5 py-1.5 text-left font-medium text-ink-2 hover:bg-canvas hover:text-ink"
          >
            <.file_icon />
            <span>Compact thread context</span>
          </button>

          <div :if={is_nil(@thread.archived_at)} class="my-1 border-t border-border"></div>
          <button
            :if={is_nil(@thread.archived_at)}
            id="archive-thread-btn"
            type="button"
            phx-click="archive_thread"
            phx-value-id={@thread.id}
            class="flex w-full cursor-pointer items-center gap-2 rounded-control px-2.5 py-1.5 text-left font-medium text-error-fg hover:bg-error-bg/60"
          >
            <.archive_icon />
            <span>Archive channel</span>
          </button>
        <% else %>
          <.link
            id="header-environment-link"
            patch={~p"/workspaces/#{@thread.workspace_id}/environment"}
            class="flex w-full cursor-pointer items-center gap-2 rounded-control px-2.5 py-1.5 text-left font-medium text-ink-2 hover:bg-canvas hover:text-ink"
          >
            <.gear_icon />
            <span>Workspace environment</span>
          </.link>
        <% end %>
      </div>
    </div>
    """
  end

  defp provenance_label(source_thread) do
    case Helpers.thread_type(source_thread) do
      "research" -> "From research"
      "design" -> "From design"
      _ -> "From spec"
    end
  end

  defp shared_sync_label(:synced, _), do: "Synced"
  defp shared_sync_label(:offline, 0), do: "Offline"
  defp shared_sync_label(:offline, n), do: "Offline · #{n} queued"
  defp shared_sync_label(:syncing, 0), do: "Syncing"
  defp shared_sync_label(:syncing, n), do: "Syncing · #{n} queued"
  defp shared_sync_label(_, _), do: "Local"

  defp latest_run_cost_text(%{cost_usd: cost, budget_usd: budget}, true)
       when is_number(cost) and is_number(budget) do
    "#{Helpers.format_cost(cost)} of #{Helpers.format_cost(budget)}"
  end

  defp latest_run_cost_text(%{cost_usd: cost}, _live?) when is_number(cost) and cost > 0 do
    "#{Helpers.format_cost(cost)} total"
  end

  defp latest_run_cost_text(_, _), do: nil

  defp verification_pass_badge(%{status: "passed", verdict: %{"gates" => gates}})
       when is_list(gates) and gates != [] do
    passed = Enum.count(gates, &(&1["status"] == "passed"))
    "#{passed}/#{length(gates)}"
  end

  defp verification_pass_badge(_), do: nil

  # --- Channel Header + Pinned Bookmarks Strip (Concept A) ---

  attr :planner_active?, :boolean, default: false
  attr :run_active?, :boolean, default: false

  attr :thread, :map, required: true
  attr :source_thread, :map, default: nil
  attr :spawned_threads, :list, default: []
  attr :latest_run, :map, default: nil
  attr :latest_verification, :map, default: nil
  attr :checkout_info, :map, default: nil
  attr :spec_files, :list, required: true
  attr :spec_ready?, :boolean, default: false
  attr :sidebar_mode, :atom, default: nil
  attr :sidebar_file, :string, default: nil
  attr :sidebar_run_id, :integer, default: nil
  attr :diff_data, :map, default: nil
  attr :model_catalog, :map, default: %{}
  attr :epics, :list, default: []
  attr :epic_picker_open?, :boolean, default: false
  attr :epic_picker_query, :string, default: ""
  attr :lineage_chain, :list, default: []
  attr :header_popover, :atom, default: nil
  attr :shared_linked?, :boolean, default: false
  attr :shared_people, :list, default: []
  attr :shared_status, :atom, default: :syncing
  attr :shared_queued, :integer, default: 0
  attr :shared_policy, :map, default: %{}
  attr :system, :map, default: nil

  def thread_header(assigns) do
    has_pr? =
      (is_binary(assigns.thread.pr_url) and assigns.thread.pr_url != "") or
        not is_nil(assigns.thread.pr_number)

    general? = Helpers.general_thread?(assigns.thread)
    live_active? = assigns.run_active? or assigns.planner_active?
    cost_text = latest_run_cost_text(assigns.latest_run, live_active?)

    run_pane_open? =
      assigns.sidebar_mode == :run_thread and
        not is_nil(assigns.latest_run) and
        assigns.sidebar_run_id == assigns.latest_run.id

    verifier_badge = verification_pass_badge(assigns.latest_verification)

    assigns =
      assigns
      |> assign(:has_pr?, has_pr?)
      |> assign(:general?, general?)
      |> assign(:live_active?, live_active?)
      |> assign(:cost_text, cost_text)
      |> assign(:run_pane_open?, run_pane_open?)
      |> assign(:verifier_badge, verifier_badge)

    ~H"""
    <header class="shrink-0 border-b border-border bg-white">
      <div class="flex h-[52px] items-center justify-between gap-3 px-5">
        <div class="flex min-w-0 items-center gap-2">
          <.header_thread_title thread={@thread} />

          <%= cond do %>
            <% @general? -> %>
              <span class="hidden text-[12.5px] text-muted @md:inline">Workspace planning</span>
            <% @thread.archived_at != nil -> %>
              <span
                id="header-archived-pill"
                class="inline-flex h-5 shrink-0 items-center rounded-pill bg-caution-bg px-2 text-[11.5px] font-semibold text-caution-fg"
              >
                Archived
              </span>
            <% @thread.status == "merged" -> %>
              <span
                id="header-pr-status-pill"
                class="inline-flex h-5 shrink-0 items-center rounded-pill bg-pine-bg px-2 text-[11.5px] font-semibold text-pine-fg"
              >
                {if @thread.pr_number, do: "Merged · PR ##{@thread.pr_number}", else: "Merged"}
              </span>
            <% @thread.status == "closed" -> %>
              <span
                id="header-pr-status-pill"
                class="inline-flex h-5 shrink-0 items-center rounded-pill bg-surface-2 px-2 text-[11.5px] font-medium text-muted"
              >
                {if @thread.pr_number, do: "Closed · PR ##{@thread.pr_number}", else: "Closed"}
              </span>
            <% @thread.status == "working" and @run_active? -> %>
              <span class="inline-flex h-5 shrink-0 items-center gap-1.5 rounded-pill bg-pine-bg px-2 text-[11.5px] font-semibold text-pine-fg">
                <span class="h-1.5 w-1.5 animate-pulse rounded-full bg-pine"></span>
                <span>Running</span>
                <span :if={@cost_text} class="hidden font-mono font-normal @lg:inline">
                  · {@cost_text}
                </span>
              </span>
            <% @thread.status == "planning" or @planner_active? -> %>
              <span class="inline-flex h-5 shrink-0 items-center gap-1.5 rounded-pill bg-pine-bg px-2 text-[11.5px] font-semibold text-pine-fg">
                <span class="h-1.5 w-1.5 animate-pulse rounded-full bg-pine"></span>
                <span>Planning</span>
              </span>
            <% @thread.status in ["blocked", "waiting_decision"] -> %>
              <span class="inline-flex h-5 shrink-0 items-center rounded-pill bg-caution-bg px-2 text-[11.5px] font-semibold text-caution-fg">
                {if @thread.status == "waiting_decision", do: "Needs answer", else: "Blocked"}
              </span>
            <% @thread.status == "pr_open" -> %>
              <span class="inline-flex h-5 shrink-0 items-center rounded-pill bg-pine-bg px-2 text-[11.5px] font-semibold text-pine-fg">
                PR #{@thread.pr_number || "open"} open
              </span>
            <% @thread.status == "review" -> %>
              <span class="inline-flex h-5 shrink-0 items-center gap-1 rounded-pill bg-pine-bg px-2 text-[11.5px] font-semibold text-pine-fg">
                <span>Ready to review</span>
                <span :if={@cost_text} class="hidden font-mono font-normal @2xl:inline">
                  · {@cost_text}
                </span>
              </span>
            <% true -> %>
              <span class="hidden h-5 shrink-0 items-center rounded-pill bg-surface px-2 text-[11.5px] font-medium text-muted @md:inline-flex">
                {Helpers.header_status_text(
                  @thread,
                  @latest_run,
                  @sidebar_mode,
                  @spec_ready?,
                  @model_catalog,
                  @run_active?
                )}
              </span>
          <% end %>
        </div>

        <div class="relative flex shrink-0 items-center gap-1.5">
          <.header_shared_avatars
            :if={@shared_linked?}
            people={@shared_people}
            status={@shared_status}
            queued={@shared_queued}
          />

          <button
            :if={@thread.archived_at != nil}
            id="unarchive-thread-btn"
            type="button"
            phx-click="unarchive_thread"
            phx-value-id={@thread.id}
            class="inline-flex h-8 shrink-0 cursor-pointer items-center rounded-control border border-pine-border bg-pine-bg px-2.5 text-[12.5px] font-semibold text-pine-fg hover:underline"
          >
            Restore channel
          </button>

          <.header_checkout_popover
            thread={@thread}
            checkout_info={@checkout_info}
            latest_run={@latest_run}
            header_popover={@header_popover}
            shared_linked?={@shared_linked?}
            shared_people={@shared_people}
            shared_status={@shared_status}
            shared_queued={@shared_queued}
            shared_policy={@shared_policy}
          />

          <button
            :if={
              not @general? and @spec_ready? and not @run_active? and not @planner_active? and
                is_nil(@latest_run) and is_nil(@thread.archived_at) and
                @thread.status not in ["pr_open", "merged", "closed"]
            }
            id="header-run-spec-btn"
            type="button"
            phx-click="run_spec"
            class="inline-flex h-8 shrink-0 cursor-pointer items-center gap-1.5 rounded-control border border-pine-border bg-pine-bg px-3 text-[12.5px] font-semibold text-pine-fg transition-colors hover:bg-pine-bg/80"
          >
            <.play_icon />
            <span>Run spec</span>
          </button>

          <button
            :if={@general?}
            id="header-new-thread-btn"
            type="button"
            phx-click="start_new_thread"
            class="inline-flex h-8 shrink-0 cursor-pointer items-center rounded-control border border-border-strong bg-white px-2.5 text-[12.5px] font-semibold text-ink hover:bg-canvas"
          >
            New thread
          </button>

          <.header_more_menu
            thread={@thread}
            header_popover={@header_popover}
            has_pr?={@has_pr?}
            checkout_info={@checkout_info}
          />
        </div>
      </div>

      <div
        :if={not @general?}
        role="group"
        aria-label="Pinned to thread"
        class="flex h-[40px] items-center justify-between gap-2 border-t border-border/80 bg-canvas/55 px-5"
      >
        <div class="no-scrollbar bookmarks-fade flex min-w-0 flex-1 items-center gap-1 overflow-x-auto pr-3">
          <span class="mr-0.5 shrink-0 text-muted" title="Pinned to channel"><.pin_icon /></span>

          <button
            :for={file <- @spec_files}
            type="button"
            phx-click="open_file"
            phx-value-filename={file.name}
            aria-pressed={
              to_string(@sidebar_mode in [:file_view, :file_edit] and @sidebar_file == file.name)
            }
            class={[
              "inline-flex h-7 shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control px-2 text-[12.5px] transition-colors",
              (@sidebar_mode in [:file_view, :file_edit] and @sidebar_file == file.name) &&
                "bg-pine-bg font-semibold text-pine-fg",
              not (@sidebar_mode in [:file_view, :file_edit] and @sidebar_file == file.name) &&
                "font-medium text-ink-2 hover:bg-surface-2 hover:text-ink"
            ]}
          >
            <.file_icon />
            <span class="max-w-[180px] truncate">{file.name}</span>
          </button>

          <button
            :if={not @planner_active? and not Helpers.has_spec_file?(@spec_files)}
            type="button"
            phx-click="create_starter_spec"
            class="inline-flex h-7 shrink-0 cursor-pointer items-center gap-1 whitespace-nowrap rounded-control px-2 text-[12.5px] font-medium text-pine-fg hover:bg-pine-bg"
          >
            <.plus_icon />
            <span>Create spec.md</span>
          </button>

          <button
            :if={@latest_run != nil}
            type="button"
            phx-click="open_diff"
            aria-pressed={to_string(@sidebar_mode == :diff)}
            class={[
              "inline-flex h-7 shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control px-2 text-[12.5px] transition-colors",
              @sidebar_mode == :diff && "bg-pine-bg font-semibold text-pine-fg",
              @sidebar_mode != :diff && "font-medium text-ink-2 hover:bg-surface-2 hover:text-ink"
            ]}
          >
            <.diff_icon />
            <span>Changes</span>
            <span
              :if={@diff_data && @diff_data.files != []}
              class={[
                "shrink-0 rounded-badge px-1.5 font-mono text-[11px]",
                @sidebar_mode == :diff && "bg-white text-pine-fg",
                @sidebar_mode != :diff && "bg-white text-muted ring-1 ring-border"
              ]}
            >
              {length(@diff_data.files)}
            </span>
          </button>

          <%= if @latest_run != nil do %>
            <%= if @run_pane_open? do %>
              <button
                id="header-run-stream-toggle"
                type="button"
                phx-click="close_sidebar"
                aria-pressed="true"
                class="inline-flex h-7 shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control bg-pine-bg px-2 text-[12.5px] font-semibold text-pine-fg transition-colors"
              >
                <.terminal_icon />
                <span>Run #{@latest_run.id}</span>
                <span
                  :if={@verifier_badge}
                  class="hidden text-[11.5px] font-semibold text-pine-fg @3xl:inline"
                >
                  · {@verifier_badge}
                </span>
              </button>
            <% else %>
              <.link
                id="header-run-stream-toggle"
                patch={"/workspaces/#{@thread.workspace_id}/threads/#{@thread.id}?run=#{@latest_run.id}"}
                class="inline-flex h-7 shrink-0 items-center gap-1.5 whitespace-nowrap rounded-control px-2 text-[12.5px] font-medium text-ink-2 transition-colors hover:bg-surface-2 hover:text-ink"
              >
                <.terminal_icon />
                <span>Run #{@latest_run.id}</span>
                <span
                  :if={@verifier_badge}
                  class="hidden text-[11.5px] font-semibold text-pine-fg @3xl:inline"
                >
                  · {@verifier_badge}
                </span>
              </.link>
            <% end %>
          <% end %>

          <a
            :if={is_binary(@thread.pr_url) and @thread.pr_url != ""}
            href={@thread.pr_url}
            target="_blank"
            rel="noopener noreferrer"
            class={[
              "inline-flex h-7 shrink-0 items-center gap-1.5 whitespace-nowrap rounded-control px-2 text-[12.5px] font-semibold hover:underline",
              @thread.status == "closed" && "bg-surface-2 text-muted",
              @thread.status != "closed" && "bg-pine-bg text-pine-fg"
            ]}
          >
            <.pr_icon />
            <span>
              PR #{@thread.pr_number || "open"}{cond do
                @thread.status == "merged" -> " · Merged"
                @thread.status == "closed" -> " · Closed"
                true -> ""
              end}
            </span>
          </a>

          <.link
            :if={@system}
            navigate={~p"/workspaces/#{@thread.workspace_id}/design-systems/#{@system.slug}"}
            class="hidden h-7 shrink-0 items-center whitespace-nowrap rounded-control px-2 text-[12px] font-medium text-muted hover:bg-surface-2 hover:text-ink @2xl:inline-flex"
          >
            System: {@system.name}
          </.link>
        </div>

        <div class="relative flex shrink-0 items-center gap-1.5 border-l border-border/80 pl-2">
          <.header_lineage_popover
            thread={@thread}
            source_thread={@source_thread}
            spawned_threads={@spawned_threads}
            lineage_chain={@lineage_chain}
            header_popover={@header_popover}
          />
          <EpicComponents.thread_epic_picker
            thread={@thread}
            epics={@epics}
            picker_open?={@epic_picker_open?}
            filter_query={@epic_picker_query}
          />
        </div>
      </div>
    </header>
    """
  end

  # --- Blocked / Needs-Attention Run Top Notice ---

  attr :thread, :map, default: nil
  attr :latest_run, :map, default: nil
  attr :messages, :list, default: []
  attr :diff_data, :map, default: nil
  attr :diff_run_id, :integer, default: nil
  attr :sidebar_mode, :atom, default: nil
  attr :sidebar_run_id, :integer, default: nil
  attr :run_active?, :boolean, default: false
  attr :planner_active?, :boolean, default: false
  attr :primary_cta, :atom, default: nil
  attr :pr_form_open, :boolean, default: false
  attr :verification_pr_form_open, :boolean, default: false
  attr :pr_form, :map, default: %{}
  attr :drafting_pr_copy?, :boolean, default: false
  attr :utility_model_label, :string, default: "HY4.1 Flash"
  attr :verifications_by_id, :map, default: %{}
  attr :verifications_by_run_id, :map, default: %{}
  attr :latest_verification_id, :integer, default: nil
  attr :verification_active?, :boolean, default: false
  attr :now, :any, default: nil

  def blocked_run_banner(assigns) do
    notice =
      if not assigns.run_active? and not assigns.planner_active? do
        Helpers.blocked_run_notice(assigns.thread, assigns.latest_run, assigns.messages)
      else
        nil
      end

    latest_result_id = Helpers.latest_result_id(assigns.latest_run, assigns.messages)
    banner_primary? = assigns.primary_cta == :resume_run

    pr_already_open? =
      not is_nil(assigns.thread) and
        ((is_binary(assigns.thread.pr_url) and assigns.thread.pr_url != "") or
           assigns.thread.status in ["pr_open", "merged", "closed"])

    has_diff? =
      notice != nil and
        (notice.files != [] or
           (not is_nil(assigns.latest_run) and assigns.diff_run_id == assigns.latest_run.id and
              not is_nil(assigns.diff_data) and assigns.diff_data.files != []))

    can_resume? =
      not pr_already_open? and
        Helpers.resumable_run?(assigns.latest_run, assigns.run_active?, assigns.planner_active?)

    can_open_pr_anyway? =
      not pr_already_open? and
        not assigns.run_active? and
        not assigns.planner_active? and
        match?(%{status: "blocked"}, assigns.latest_run) and
        has_diff?

    run_drawer_open? =
      assigns.sidebar_mode == :run_thread and
        not is_nil(assigns.latest_run) and
        assigns.sidebar_run_id == assigns.latest_run.id

    assigns =
      assigns
      |> assign(:notice, notice)
      |> assign(:latest_result_id, latest_result_id)
      |> assign(:banner_primary?, banner_primary?)
      |> assign(:can_resume?, can_resume?)
      |> assign(:can_open_pr_anyway?, can_open_pr_anyway?)
      |> assign(:run_drawer_open?, run_drawer_open?)

    ~H"""
    <div
      :if={@notice != nil}
      id="blocked-run-banner"
      role="status"
      class="shrink-0 border-b border-caution-border bg-caution-bg px-6 py-2.5 text-[13.5px] text-ink"
    >
      <div class="flex flex-wrap items-start justify-between gap-x-4 gap-y-2">
        <div class="min-w-0 flex-1 space-y-1">
          <div class="flex flex-wrap items-center gap-2">
            <span class="font-semibold text-caution-fg">
              Needs you · {@notice.outcome_label}
            </span>
            <span class={[
              "rounded-badge px-2 py-0.5 font-mono text-[11.5px] font-semibold",
              @notice.review_pill.tone == :pine && "border border-pine-border bg-pine-bg text-pine-fg",
              @notice.review_pill.tone != :pine &&
                "border border-caution-border bg-white text-caution-fg"
            ]}>
              {@notice.review_pill.label}
            </span>
            <span :if={is_integer(@notice.turns)} class="font-mono text-[12px] text-ink-2">
              · {@notice.turns} {if @notice.turns == 1, do: "turn", else: "turns"}
            </span>
          </div>
          <%= if @notice.reason_format == :plain do %>
            <p
              class="whitespace-pre-wrap break-words text-[13.5px] leading-[1.45] text-ink"
              phx-no-format
            >{@notice.reason}</p>
          <% else %>
            <div class="text-[13.5px] leading-[1.45] text-ink">
              <Markdown.markdown content={@notice.reason} />
            </div>
          <% end %>
        </div>

        <div class="flex shrink-0 flex-wrap items-center gap-2">
          <.link
            :if={@thread != nil and @latest_run != nil and not @run_drawer_open?}
            id="blocked-banner-open-thread"
            patch={"/workspaces/#{@thread.workspace_id}/threads/#{@thread.id}?run=#{@latest_run.id}"}
            class="inline-flex h-8 items-center rounded-control border border-caution-border bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface"
          >
            Open thread
          </.link>
          <button
            :if={@can_resume?}
            type="button"
            phx-click="resume_run"
            phx-value-run_id={@latest_run.id}
            phx-value-result_id={@latest_result_id}
            class={[
              "inline-flex h-8 items-center rounded-control px-3 text-[12.5px] font-semibold",
              @banner_primary? && "bg-cta text-white hover:bg-cta-hover",
              not @banner_primary? &&
                "border border-caution-border bg-white text-ink hover:bg-surface"
            ]}
          >
            Resume run
          </button>
          <button
            :if={@can_open_pr_anyway?}
            type="button"
            phx-click="start_open_pr"
            phx-value-run_id={@latest_run.id}
            phx-value-result_id={@latest_result_id}
            phx-value-allow_blocked="true"
            phx-value-location="banner"
            class="inline-flex h-8 items-center rounded-control border border-caution-border bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface"
          >
            Open PR anyway
          </button>
        </div>
      </div>

      <form
        :if={@pr_form_open and @can_open_pr_anyway?}
        id="open-pr-form"
        phx-change="pr_form_change"
        phx-submit="confirm_open_pr"
        class="mt-3 space-y-2.5 rounded-panel border border-border-strong bg-white p-3.5"
      >
        <div
          role="status"
          class="rounded-control border border-caution-border bg-caution-bg px-3 py-2 text-[12.5px] text-caution-fg"
        >
          Opening a pull request from a blocked run{if not @notice.reviewed?,
            do: " (not reviewed yet)",
            else: ""}. Verify the diff before merging.
        </div>
        <input type="hidden" name="pr[run_id]" value={@pr_form["run_id"] || @latest_run.id} />
        <input type="hidden" name="pr[result_id]" value={@pr_form["result_id"]} />
        <input
          type="hidden"
          name="pr[allow_blocked]"
          value={if @pr_form["allow_blocked"] == true, do: "true", else: "false"}
        />
        <div>
          <div class="flex items-center justify-between gap-2">
            <label for="pr-title-input" class="block text-[12.5px] font-semibold text-ink">
              Pull request title
            </label>
            <button
              id="draft-pr-copy-btn"
              type="button"
              phx-click="draft_pr_copy"
              disabled={@drafting_pr_copy?}
              class="inline-flex h-7 items-center gap-1 rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-medium text-ink-2 hover:bg-surface disabled:cursor-wait"
            >
              {if @drafting_pr_copy?,
                do: "Drafting with #{@utility_model_label}…",
                else: "Draft with #{@utility_model_label}"}
            </button>
          </div>
          <input
            id="pr-title-input"
            name="pr[title]"
            type="text"
            required
            value={@pr_form["title"]}
            class="mt-1 h-9 w-full rounded-control border border-input-border bg-white px-3 text-[13.5px] text-ink focus:border-pine focus:outline-none"
          />
        </div>
        <div>
          <label for="pr-body-input" class="block text-[12.5px] font-semibold text-ink">
            Description
          </label>
          <textarea
            id="pr-body-input"
            name="pr[body]"
            rows="3"
            class="mt-1 block w-full rounded-control border border-input-border bg-white px-3 py-2 font-mono text-[12px] leading-[1.5] text-ink focus:border-pine focus:outline-none"
          >{@pr_form["body"]}</textarea>
        </div>
        <div class="flex flex-wrap items-center gap-2 pt-0.5">
          <button
            type="submit"
            class={[
              "inline-flex h-9 items-center gap-2 rounded-control px-3.5 text-[13px] font-semibold",
              @primary_cta == :confirm_open_pr && "bg-cta text-white hover:bg-cta-hover",
              @primary_cta != :confirm_open_pr &&
                "border border-border-strong bg-white text-ink hover:bg-surface"
            ]}
          >
            <.pr_icon /> Create pull request
          </button>
          <button
            type="button"
            phx-click="cancel_open_pr"
            class="inline-flex h-9 items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink hover:bg-surface"
          >
            Cancel
          </button>
        </div>
      </form>
    </div>
    """
  end

  # --- Live Run Status Banner (11-run-working.html) ---

  attr :thread, :map, required: true
  attr :latest_run, :map, default: nil
  attr :run_active?, :boolean, default: false
  attr :planner_active?, :boolean, default: false
  attr :model_catalog, :map, default: %{}

  def live_status_banner(assigns) do
    show_banner? =
      assigns.run_active? or assigns.planner_active? or
        assigns.thread.status == "waiting_decision"

    assigns = assign(assigns, :show_banner?, show_banner?)

    ~H"""
    <div
      :if={@show_banner?}
      id="live-status-banner"
      class="shrink-0 border-b border-border bg-canvas px-6 py-2.5"
    >
      <div class="flex flex-wrap items-center justify-between gap-2 text-[13.5px]">
        <div class="flex flex-wrap items-center gap-x-3 gap-y-1">
          <span class="inline-flex items-center gap-1.5 font-semibold text-ink">
            <span class="font-mono text-[12px] text-pine">
              {Helpers.repo_basename(@thread.repo_path)}
            </span>
            <%= cond do %>
              <% @planner_active? and Helpers.research_thread?(@thread) -> %>
                Researching · {Helpers.planner_label_with_harness(@thread.planner, @model_catalog)}
              <% @planner_active? and Helpers.design_thread?(@thread) -> %>
                Designing · {Helpers.planner_label_with_harness(@thread.planner, @model_catalog)}
              <% @planner_active? -> %>
                Planning · {Helpers.planner_label_with_harness(@thread.planner, @model_catalog)}
              <% @thread.status == "waiting_decision" -> %>
                Waiting for your decision · {Helpers.short_model_name(@thread.builder)}
              <% true -> %>
                Building &amp; reviewing · {Helpers.short_model_name(@thread.builder)}
            <% end %>
          </span>
        </div>

        <div class="flex items-center gap-3 text-[13px] text-ink-2">
          <span :if={@latest_run} class="font-mono tabular-nums">
            {Helpers.format_cost(@latest_run.cost_usd)} of {Helpers.format_cost(
              @latest_run.budget_usd
            )}
          </span>
          <button
            :if={@planner_active?}
            type="button"
            phx-click="stop_planning"
            class="font-semibold text-error-fg hover:underline"
          >
            {Helpers.lifecycle_stop_label(Helpers.thread_type(@thread))}
          </button>
          <button
            :if={@run_active? or @thread.status == "waiting_decision"}
            type="button"
            phx-click="stop_run"
            class="font-semibold text-error-fg hover:underline"
          >
            Stop run
          </button>
        </div>
      </div>
    </div>
    """
  end

  # --- Blurb-Only / No Spec Ready Card ---

  attr :thread, :map, required: true
  attr :primary_cta, :atom, required: true

  def spec_needed_card(assigns) do
    ~H"""
    <section
      id="spec-not-ready-card"
      aria-label="Generate a spec before running"
      class="mt-1 border-l-[3px] border-border-strong bg-canvas/50 py-2.5 pl-4 pr-3.5"
    >
      <div class="text-[12px] font-semibold uppercase tracking-wide text-muted">
        Spec required before running Factory Harness
      </div>
      <p class="mt-1 max-w-[82ch] text-[14px] leading-[1.5] text-ink-2">
        A description isn't a runnable spec yet. Use
        <b class="font-semibold text-ink">Write spec</b>
        or <b class="font-semibold text-ink">Fast spec</b>
        (or edit <code class="font-mono text-[12.5px] text-ink">spec.md</code>) first.
      </p>
      <p class="mt-1 max-w-[82ch] text-[12.5px] leading-[1.45] text-muted">
        Write spec runs Scout &amp; propose → Critic → Write spec (best for real features). Fast spec writes
        <code class="font-mono text-[12px]">spec.md</code> in one pass for small tasks.
      </p>
      <div class="mt-2.5 flex flex-wrap items-center gap-2">
        <button
          type="button"
          phx-click="launch_spec_plan"
          phx-value-mode="full"
          class={[
            "inline-flex h-8 items-center justify-center rounded-control px-3.5 text-[13px] font-semibold",
            @primary_cta == :thread_write_spec && "bg-cta text-white hover:bg-cta-hover",
            @primary_cta != :thread_write_spec &&
              "border border-border-strong bg-white text-ink hover:bg-surface"
          ]}
        >
          Write spec
        </button>
        <button
          type="button"
          phx-click="launch_spec_plan"
          phx-value-mode="fast"
          class="inline-flex h-8 items-center justify-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink hover:border-input-border hover:bg-surface"
        >
          Fast spec
        </button>
        <button
          type="button"
          phx-click="create_starter_spec"
          class="inline-flex h-8 items-center justify-center gap-1.5 rounded-control px-2.5 text-[13px] font-medium text-ink-2 hover:bg-surface"
        >
          <.edit_icon /> Create spec.md manually
        </button>
        <button
          :if={not is_nil(@thread.source_thread_id)}
          type="button"
          disabled
          aria-describedby="run-spec-gate"
          class="inline-flex h-8 cursor-not-allowed items-center justify-center gap-1.5 whitespace-nowrap rounded-control border border-border bg-surface px-3 text-[13px] font-semibold text-muted"
        >
          Run spec
        </button>
        <span
          :if={not is_nil(@thread.source_thread_id)}
          id="run-spec-gate"
          class="text-[12.5px] font-medium text-ink-2"
        >
          Write spec.md before running
        </span>
      </div>
    </section>
    """
  end

  # --- Spec Lifecycle Progress Card (kind: "progress", metadata.kind: "spec_lifecycle") ---

  attr :message, :map, required: true
  attr :spec_files, :list, default: []

  def spec_lifecycle_card(assigns) do
    meta = assigns.message.metadata || %{}
    mode = meta["mode"] || "full"
    state = meta["state"] || "running"
    steps = if is_list(meta["steps"]), do: meta["steps"], else: []
    error = meta["error"]
    existing_names = MapSet.new(assigns.spec_files, & &1.name)

    tool_activities =
      if is_list(meta["tool_activities"]),
        do: Enum.filter(meta["tool_activities"], &is_map/1),
        else: []

    active_activity =
      case meta["active_activity"] do
        val when is_binary(val) ->
          trimmed = String.trim(val)
          if trimmed == "", do: nil, else: trimmed

        _ ->
          nil
      end

    live_preview =
      case meta["live_preview"] do
        val when is_binary(val) ->
          trimmed = String.trim(val)
          if trimmed == "", do: nil, else: trimmed

        _ ->
          nil
      end

    failed_tool_count = Enum.count(tool_activities, &(&1["status"] == "failed"))

    assigns =
      assigns
      |> assign(:mode, mode)
      |> assign(:state, state)
      |> assign(:steps, steps)
      |> assign(:error, error)
      |> assign(:existing_names, existing_names)
      |> assign(:tool_activities, tool_activities)
      |> assign(:active_activity, active_activity)
      |> assign(:live_preview, live_preview)
      |> assign(:failed_tool_count, failed_tool_count)
      |> assign(:title, Helpers.lifecycle_mode_title(mode))
      |> assign(:stop_label, Helpers.lifecycle_stop_label(mode))

    ~H"""
    <section
      id={"spec-lifecycle-#{@message.id}"}
      aria-label={"#{@title} progress"}
      class="mt-2 border-l-[3px] border-pine bg-canvas/45 pl-4 pr-3.5 py-2.5 text-[14px]"
    >
      <div class="flex flex-wrap items-center justify-between gap-2 pb-2">
        <div class="flex flex-wrap items-center gap-2">
          <h4 class="text-[14.5px] font-semibold text-ink">
            {@title}
          </h4>
          <span class={[
            "rounded-badge px-2 py-0.5 font-mono text-[12px] font-semibold",
            Helpers.lifecycle_state_badge_class(@state)
          ]}>
            {Helpers.lifecycle_state_label(@state)}
          </span>
        </div>

        <button
          :if={@state == "running"}
          type="button"
          phx-click="stop_planning"
          class="text-[13px] font-semibold text-error-fg hover:underline"
        >
          {@stop_label}
        </button>
      </div>

      <ol class="divide-y divide-border border-t border-border">
        <li
          :for={step <- @steps}
          class={[
            "flex items-center gap-3 px-4 py-2.5",
            step["status"] == "running" && "bg-pine-bg/40"
          ]}
        >
          <.lifecycle_step_icon status={step["status"]} />
          <div class="min-w-0 flex-1">
            <p class="leading-snug text-ink">
              <span class="mr-1 font-mono text-[12px] text-muted">{step["index"]}.</span>
              <span class="font-semibold">{step["label"]}</span>
            </p>
            <p :if={step["description"]} class="text-[12.5px] text-muted">
              {step["description"]}
            </p>
          </div>
          <div class="ml-auto flex shrink-0 items-center gap-2">
            <span
              :if={dur = Helpers.format_duration_ms(step["duration_ms"])}
              class="font-mono text-[12px] tabular-nums text-muted"
            >
              {dur}
            </span>
            <button
              :if={
                is_binary(step["output_file"]) and
                  (step["file_written"] == true or
                     MapSet.member?(@existing_names, step["output_file"]))
              }
              type="button"
              phx-click="open_file"
              phx-value-filename={step["output_file"]}
              class="inline-flex h-7 items-center gap-1 rounded-control border border-pine-border bg-pine-bg px-2 font-mono text-[12px] font-semibold text-pine-fg hover:underline"
            >
              {step["output_file"]}
            </button>
          </div>
        </li>
      </ol>

      <div
        :if={@state == "running" and @active_activity != nil}
        id={"spec-lifecycle-active-#{@message.id}"}
        class="flex items-center gap-2 border-t border-border bg-canvas px-4 py-2 text-[12.5px]"
      >
        <span class="shrink-0 font-mono font-bold text-caution-fg" aria-hidden="true">●</span>
        <span
          :if={@active_activity not in ["Thinking...", "Drafting reply..."]}
          class="shrink-0 font-medium text-muted"
        >
          Running:
        </span>
        <span class="min-w-0 flex-1 truncate font-mono text-[12px] text-ink">
          {@active_activity}
        </span>
      </div>

      <div
        :if={@tool_activities != []}
        id={"spec-lifecycle-tools-#{@message.id}"}
        class="border-t border-border bg-white"
      >
        <details
          id={"spec-lifecycle-tools-details-#{@message.id}-#{if @state == "running", do: "live", else: "done"}"}
          open={@state == "running"}
          phx-mounted={JS.ignore_attributes("open")}
        >
          <summary class="flex cursor-pointer items-center justify-between gap-2 bg-canvas px-4 py-2 text-[12.5px] font-medium text-ink-2 hover:bg-surface">
            <span class="flex min-w-0 items-center gap-2">
              <span class="font-mono text-muted" aria-hidden="true">✱</span>
              <span>
                {if @state == "running", do: "Ran", else: "Used"} {length(@tool_activities)} tool {if length(
                                                                                                        @tool_activities
                                                                                                      ) ==
                                                                                                        1,
                                                                                                      do:
                                                                                                        "step",
                                                                                                      else:
                                                                                                        "steps"}
              </span>
              <span
                :if={@failed_tool_count > 0}
                class="rounded-badge bg-error-bg px-1.5 py-0.5 font-mono text-[11px] font-semibold text-error-fg"
              >
                {@failed_tool_count} failed
              </span>
            </span>
            <span class="shrink-0 font-mono text-[11.5px] text-pine-fg">Details</span>
          </summary>

          <ul class="max-h-56 divide-y divide-border overflow-y-auto border-t border-border bg-white">
            <li
              :for={activity <- @tool_activities}
              class="flex items-start gap-2 px-4 py-2 text-[12.5px]"
            >
              <.tool_activity_glyph status={activity["status"]} kind={activity["kind"]} />
              <span class="mt-0.5 shrink-0 rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[10.5px] font-medium text-muted">
                {Helpers.tool_activity_kind_label(activity["kind"])}
              </span>
              <div class="min-w-0 flex-1">
                <p class="truncate font-mono text-[12px] text-ink" title={activity["label"]}>
                  {activity["label"]}
                </p>
                <p
                  :if={
                    is_binary(activity["summary"]) and String.trim(activity["summary"]) != "" and
                      String.trim(activity["summary"]) != String.trim(activity["label"] || "")
                  }
                  class="mt-0.5 truncate text-[11.5px] text-muted"
                >
                  {activity["summary"]}
                </p>
              </div>
              <.tool_activity_status
                status={activity["status"]}
                exit_code={activity["exit_code"]}
              />
            </li>
          </ul>
        </details>
      </div>

      <div
        :if={@state == "running" and @live_preview != nil}
        id={"spec-lifecycle-preview-#{@message.id}"}
        class="border-t border-border bg-canvas px-4 py-2.5"
      >
        <p class="font-mono text-[11px] font-medium text-muted">Live preview</p>
        <p
          class="mt-1 whitespace-pre-wrap break-words text-[13px] leading-[1.5] text-ink-2"
          phx-no-format
        >{@live_preview}</p>
      </div>

      <div
        :if={is_binary(@error) and String.trim(@error) != ""}
        role="alert"
        class="border-t border-border bg-error-bg px-4 py-2.5 text-[13px] font-medium text-error-fg"
      >
        {@error}
      </div>
    </section>
    """
  end

  defp tool_activity_glyph(assigns) do
    ~H"""
    <%= cond do %>
      <% @status == "running" -> %>
        <span
          class="mt-0.5 w-3.5 shrink-0 text-center font-mono text-[12px] font-bold text-caution-fg"
          aria-label="Running"
        >
          ●
        </span>
      <% @status == "failed" -> %>
        <span
          class="mt-0.5 w-3.5 shrink-0 text-center font-mono text-[12px] font-bold text-error-fg"
          aria-label="Failed"
        >
          ✕
        </span>
      <% @kind == "edit" -> %>
        <span
          class="mt-0.5 w-3.5 shrink-0 text-center font-mono text-[12px] font-bold text-pine-fg"
          aria-label="Edited"
        >
          +
        </span>
      <% true -> %>
        <span
          class="mt-0.5 w-3.5 shrink-0 text-center font-mono text-[12px] font-bold text-pine-fg"
          aria-label="Completed"
        >
          ✓
        </span>
    <% end %>
    """
  end

  defp tool_activity_status(assigns) do
    ~H"""
    <%= case @status do %>
      <% "running" -> %>
        <span class="shrink-0 rounded-badge bg-caution-bg px-1.5 py-0.5 font-mono text-[11px] font-semibold text-caution-fg">
          running
        </span>
      <% "failed" -> %>
        <span class="shrink-0 rounded-badge bg-error-bg px-1.5 py-0.5 font-mono text-[11px] font-semibold text-error-fg">
          {if is_integer(@exit_code) and @exit_code != 0, do: "exit #{@exit_code}", else: "failed"}
        </span>
      <% _ -> %>
        <span class="shrink-0 font-mono text-[11px] font-medium text-pine-fg">done</span>
    <% end %>
    """
  end

  defp lifecycle_step_icon(assigns) do
    ~H"""
    <%= case @status do %>
      <% "completed" -> %>
        <span
          class="flex h-5 w-5 shrink-0 items-center justify-center text-pine"
          aria-label="Completed"
        >
          <.check_icon />
        </span>
      <% "running" -> %>
        <span
          class="flex h-5 w-5 shrink-0 items-center justify-center"
          aria-label="Running"
        >
          <span class="h-2.5 w-2.5 rounded-full border-2 border-pine bg-pine-bg"></span>
        </span>
      <% "failed" -> %>
        <span
          class="flex h-5 w-5 shrink-0 items-center justify-center font-mono text-[13px] font-bold text-error-fg"
          aria-label="Failed"
        >
          !
        </span>
      <% "cancelled" -> %>
        <span
          class="flex h-5 w-5 shrink-0 items-center justify-center font-mono text-[13px] text-muted"
          aria-label="Stopped"
        >
          –
        </span>
      <% _ -> %>
        <span class="flex h-5 w-5 shrink-0 items-center justify-center" aria-label="Pending">
          <span class="h-2 w-2 rounded-full bg-border-strong"></span>
        </span>
    <% end %>
    """
  end

  # --- Spec Document Card (Inline or Collapsed) ---

  attr :thread, :map, required: true
  attr :spec_content, :string, default: nil
  attr :spec_files, :list, required: true
  attr :spec_ready?, :boolean, default: false
  attr :planner_active?, :boolean, default: false
  attr :sidebar_mode, :atom, default: nil
  attr :sidebar_file, :string, default: nil
  attr :primary_cta, :atom, required: true

  def spec_document_card(assigns) do
    summary = Helpers.parse_spec_summary(assigns.spec_content, assigns.thread.title)
    other_files = Enum.reject(assigns.spec_files, &(&1.name == "spec.md"))

    spec_open? =
      assigns.sidebar_mode in [:file_view, :file_edit] and assigns.sidebar_file == "spec.md"

    can_run? = assigns.spec_ready? and not assigns.planner_active?

    assigns =
      assigns
      |> assign(:summary, summary)
      |> assign(:other_files, other_files)
      |> assign(:spec_open?, spec_open?)
      |> assign(:can_run?, can_run?)

    ~H"""
    <%= if @spec_open? do %>
      <button
        type="button"
        phx-click="open_file"
        phx-value-filename="spec.md"
        class="mt-1.5 flex w-full cursor-pointer items-center gap-2.5 border-l-[3px] border-pine bg-pine-bg/65 py-2 pl-4 pr-3 text-left text-pine-fg"
      >
        <.file_icon />
        <span class="min-w-0 truncate font-display text-[15.5px] font-semibold text-ink">{@summary.title}</span>
        <span class="ml-auto shrink-0 text-[12.5px] font-medium">
          {if @sidebar_mode == :file_edit, do: "Editing on the right", else: "Open on the right"}
        </span>
      </button>
    <% else %>
      <article
        aria-label={"Spec: #{@summary.title}"}
        class="mt-2 border-l-[3px] border-border-strong pl-4 py-0.5"
      >
        <div class="flex flex-wrap items-center justify-between gap-2">
          <div class="flex items-center gap-2 text-[12.5px] text-muted">
            <span class="text-pine-fg"><.file_icon /></span>
            <b class="font-mono font-semibold text-ink">spec.md</b>
            <span class="inline-flex items-center gap-1 rounded-pill bg-pine-bg px-2 py-0.5 text-[11px] font-semibold text-pine-fg">
              <.pin_icon /> Pinned to thread
            </span>
          </div>
          <div class="flex flex-wrap items-center gap-1.5">
            <button
              :if={@can_run?}
              type="button"
              phx-click="run_spec"
              class={[
                "inline-flex h-8 cursor-pointer items-center justify-center gap-1.5 whitespace-nowrap rounded-control px-3 text-[12.5px] font-semibold",
                @primary_cta == :spec_card_run && "bg-cta text-white hover:bg-cta-hover",
                @primary_cta != :spec_card_run &&
                  "border border-border-strong bg-white text-ink hover:border-input-border hover:bg-surface"
              ]}
            >
              Run spec
            </button>
            <button
              type="button"
              phx-click="open_file"
              phx-value-filename="spec.md"
              class="inline-flex h-8 cursor-pointer items-center justify-center gap-1.5 whitespace-nowrap rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:border-input-border hover:bg-surface"
            >
              Open spec
            </button>
            <button
              type="button"
              phx-click="edit_file"
              phx-value-filename="spec.md"
              class="inline-flex h-8 cursor-pointer items-center justify-center gap-1.5 whitespace-nowrap rounded-control px-2.5 text-[12.5px] font-medium text-ink-2 hover:bg-surface"
            >
              <.edit_icon /> Edit file
            </button>
          </div>
        </div>

        <h4 class="mt-1.5 font-display text-[17px] font-semibold leading-snug tracking-[-0.015em] text-ink">
          {@summary.title}
        </h4>
        <div :if={@summary.summary} class="mt-1 max-w-[82ch] text-[14px] leading-[1.5] text-ink-2">
          <Markdown.markdown content={@summary.summary} />
        </div>

        <ol :if={@summary.requirements != []} class="mt-2 divide-y divide-border/70 border-t border-border/70 text-[13.5px] leading-[1.5]">
          <li
            :for={req <- @summary.requirements}
            class="flex items-start gap-2.5 py-1.5"
          >
            <span class="w-14 shrink-0 font-mono text-[12px] leading-[1.6] text-pine">
              {req.id}
            </span>
            <div class="min-w-0 max-w-[78ch] flex-1 text-ink-2">
              <Markdown.markdown content={req.text} />
            </div>
          </li>
        </ol>
      </article>

      <div
        :for={extra <- @other_files}
        class="mt-1.5 flex items-center gap-2.5 border-l-[3px] border-border bg-canvas/55 py-1.5 pl-4 pr-3 text-[13px]"
      >
        <span class="text-muted"><.file_icon /></span>
        <span class="font-mono text-[12.5px] font-medium text-ink">{extra.name}</span>
        <button
          type="button"
          phx-click="open_file"
          phx-value-filename={extra.name}
          class="ml-auto cursor-pointer font-semibold text-pine underline-offset-4 hover:text-pine-hover hover:underline"
        >
          Open or edit
        </button>
      </div>
    <% end %>
    """
  end

  # --- Thread Message Feed Item ---

  attr :message, :map, required: true
  attr :thread, :map, required: true
  attr :latest_run, :map, default: nil
  attr :latest_result_id, :integer, default: nil
  attr :checkout_info, :map, default: nil
  attr :spec_content, :string, default: nil
  attr :spec_files, :list, required: true
  attr :spec_ready?, :boolean, default: false
  attr :run_active?, :boolean, default: false
  attr :planner_active?, :boolean, default: false
  attr :sidebar_mode, :atom, default: nil
  attr :sidebar_file, :string, default: nil
  attr :sidebar_message_id, :integer, default: nil
  attr :primary_cta, :atom, required: true
  attr :pr_form_open, :boolean, default: false
  attr :verification_pr_form_open, :boolean, default: false
  attr :pr_form, :map, default: %{}
  attr :drafting_pr_copy?, :boolean, default: false
  attr :utility_model_label, :string, default: "HY4.1 Flash"
  attr :verifications_by_id, :map, default: %{}
  attr :verifications_by_run_id, :map, default: %{}
  attr :latest_verification_id, :integer, default: nil
  attr :verification_active?, :boolean, default: false
  attr :shared_reactions, :list, default: []
  attr :linked?, :boolean, default: false
  attr :shared_user_id, :string, default: nil
  attr :shared_can_write, :boolean, default: true
  attr :reaction_picker_open?, :boolean, default: false
  attr :thread_replies, :list, default: []
  attr :own_comment, :boolean, default: false
  attr :editing_message_id, :integer, default: nil
  attr :editing_message_body, :string, default: ""
  attr :attachments, :list, default: []
  attr :now, :any, default: nil

  def message_item(assigns) do
    assigns =
      assigns
      |> assign(:reactions, Helpers.message_reactions(assigns.message, assigns.shared_reactions))
      |> assign(
        :thread_open?,
        assigns.sidebar_mode == :message_thread and
          assigns.sidebar_message_id == assigns.message.id
      )

    ~H"""
    <li
      id={"message-#{@message.id}"}
      class="group/message relative flex gap-3 px-6 py-2 transition-colors hover:bg-canvas/75"
    >
      <!-- Slack Floating Top-Right Action Pill Toolbar -->
      <div
        :if={is_nil(@message.deleted_at) and @editing_message_id != @message.id}
        class="pointer-events-auto absolute -top-3 right-6 z-10 flex items-center gap-0.5 rounded-[8px] border border-border bg-white p-0.5 opacity-0 shadow-[0_2px_8px_rgba(19,32,48,0.08)] transition-opacity group-hover/message:opacity-100 group-focus-within/message:opacity-100"
      >
        <button
          :if={@shared_can_write}
          type="button"
          phx-click="toggle_reaction_picker"
          phx-value-message={@message.id}
          title="Add reaction"
          aria-label="Add reaction"
          class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-[6px] text-muted hover:bg-canvas hover:text-ink"
        >
          <.smile_plus_icon />
        </button>
        <button
          type="button"
          phx-click="open_message_thread"
          phx-value-id={@message.id}
          title="Reply in thread"
          class="flex h-7 cursor-pointer items-center gap-1 rounded-[6px] px-2 text-[11.5px] font-medium text-ink-2 hover:bg-canvas hover:text-pine-fg"
        >
          <.thread_reply_icon />
          <span>Reply</span>
        </button>
        <button
          :if={@own_comment}
          type="button"
          phx-click="ask_ai_reply"
          phx-value-id={@message.id}
          title="Ask AI to reply"
          class="flex h-7 cursor-pointer items-center gap-1 rounded-[6px] px-2 text-[11.5px] font-medium text-pine-fg hover:bg-pine-bg"
        >
          <span>Ask AI</span>
        </button>
        <button
          :if={@own_comment}
          type="button"
          phx-click="start_edit_message"
          phx-value-id={@message.id}
          title="Edit message"
          aria-label="Edit message"
          class="flex h-7 cursor-pointer items-center rounded-[6px] px-2 text-[11.5px] font-medium text-muted hover:bg-canvas hover:text-ink"
        >
          Edit
        </button>
        <button
          :if={@own_comment}
          type="button"
          phx-click="soft_delete_message"
          phx-value-id={@message.id}
          title="Delete message"
          aria-label="Delete message"
          class="flex h-7 cursor-pointer items-center rounded-[6px] px-2 text-[11.5px] font-medium text-error-fg hover:bg-error-bg"
        >
          Delete
        </button>
      </div>

      <.avatar_badge role={@message.role} author={@message.author} />
      <div class="min-w-0 flex-1">
        <h3 class="flex flex-wrap items-center gap-2 text-[14px] font-semibold text-ink">
          <span>{@message.author}</span>
          <span
            :if={@message.role != "user"}
            class="rounded-badge bg-pine-bg px-1.5 font-mono text-[10.5px] font-medium leading-5 text-pine-fg"
          >
            {role_badge_label(@message.role, @message.kind, @thread)}
          </span>
          <span
            :if={is_binary((@message.metadata || %{})["summoned_alias"])}
            class="rounded-badge bg-ink px-1.5 font-mono text-[11px] font-medium leading-5 text-white"
          >
            @{@message.metadata["summoned_alias"]} · Second opinion
          </span>
          <time class="text-[11.5px] font-normal tabular-nums text-muted">
            {Helpers.format_time(@message.inserted_at)}
          </time>
          <span
            :if={@message.edited_at != nil and is_nil(@message.deleted_at)}
            class="text-[11.5px] font-normal text-muted"
          >
            (edited)
          </span>
          <.readback :if={@message.kind == "chat" and is_nil(@message.deleted_at)} message={@message} />
        </h3>

        <%= if @message.deleted_at != nil do %>
          <div class="mt-1 flex items-center gap-2 text-[13.5px] italic text-muted">
            <span>Message deleted.</span>
            <button
              :if={@own_comment}
              type="button"
              phx-click="restore_message"
              phx-value-id={@message.id}
              class="not-italic font-semibold text-pine hover:underline"
            >
              Undo
            </button>
          </div>
        <% else %>
          <%= if @own_comment and @editing_message_id == @message.id do %>
            <form
              id={"edit-message-form-#{@message.id}"}
              phx-submit="save_edit_message"
              class="mt-1.5 space-y-2"
            >
              <input type="hidden" name="message_id" value={@message.id} />
              <textarea
                name="body"
                rows="3"
                class="w-full rounded-control border border-input-border bg-white px-3 py-2 text-[14px] text-ink focus:border-pine focus:outline-none"
              >{@editing_message_body}</textarea>
              <div class="flex items-center gap-2">
                <button
                  type="submit"
                  phx-disable-with="Saving…"
                  class="inline-flex h-8 cursor-pointer items-center rounded-control bg-cta px-3 text-[13px] font-semibold text-white hover:bg-cta-hover disabled:cursor-wait disabled:opacity-60"
                >
                  Save edit
                </button>
                <button
                  type="button"
                  phx-click="cancel_edit_message"
                  class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-medium text-ink hover:bg-surface"
                >
                  Cancel
                </button>
              </div>
            </form>
          <% else %>
            <%= case @message.kind do %>
              <% "spec_card" -> %>
                <p :if={@message.body != ""} class="mt-0.5 text-[14.5px] leading-[1.5] text-ink-2">
                  {@message.body}
                </p>
                <.spec_document_card
                  thread={@thread}
                  spec_content={@spec_content}
                  spec_files={@spec_files}
                  spec_ready?={@spec_ready?}
                  planner_active?={@planner_active?}
                  sidebar_mode={@sidebar_mode}
                  sidebar_file={@sidebar_file}
                  primary_cta={@primary_cta}
                />
              <% "decision" -> %>
                <.decision_card
                  message={@message}
                  latest_run={@latest_run}
                  thread={@thread}
                  primary_cta={@primary_cta}
                />
              <% "result" -> %>
                <.result_card
                  message={@message}
                  thread={@thread}
                  latest_run={@latest_run}
                  latest_result_id={@latest_result_id}
                  checkout_info={@checkout_info}
                  run_active?={@run_active?}
                  planner_active?={@planner_active?}
                  verification_active?={@verification_active?}
                  has_verification?={
                    Map.has_key?(@verifications_by_run_id, @message.metadata["run_id"])
                  }
                  primary_cta={@primary_cta}
                  pr_form_open={@pr_form_open}
                  pr_form={@pr_form}
                  drafting_pr_copy?={@drafting_pr_copy?}
                  utility_model_label={@utility_model_label}
                />
              <% "verification" -> %>
                <VerificationComponents.verification_card
                  message={@message}
                  thread={@thread}
                  verification={
                    Map.get(@verifications_by_id, (@message.metadata || %{})["verification_id"])
                  }
                  latest_verification_id={@latest_verification_id}
                  latest_run={@latest_run}
                  latest_result_id={@latest_result_id}
                  run_active?={@run_active?}
                  planner_active?={@planner_active?}
                  verification_active?={@verification_active?}
                  primary_cta={@primary_cta}
                  pr_form_open={@verification_pr_form_open}
                  pr_form={@pr_form}
                  drafting_pr_copy?={@drafting_pr_copy?}
                  utility_model_label={@utility_model_label}
                  now={@now}
                />
              <% "pr" -> %>
                <.pr_opened_card message={@message} thread={@thread} />
              <% "action_proposal" -> %>
                <% proposal = @message.metadata || %{} %>
                <% status = proposal["proposal_status"] || "pending" %>
                <% plan = @latest_run && @verifications_by_run_id[@latest_run.id] %>
                <div
                  id={"action-proposal-#{@message.id}"}
                  class="mt-2 border-l-[3px] border-pine bg-canvas/55 py-2.5 pl-4 pr-3.5"
                >
                  <div class="flex flex-wrap items-center justify-between gap-2">
                    <span class="font-mono text-[11.5px] font-semibold uppercase tracking-wide text-pine-fg">
                      Decision Router · {proposal["kind"] || "action"}
                    </span>
                    <span
                      :if={proposal["repo_alias"]}
                      class="rounded-badge bg-surface-2 px-1.5 py-0.5 font-mono text-[11.5px] text-ink-2"
                    >
                      @{proposal["repo_alias"]}
                    </span>
                  </div>
                  <p class="mt-1 text-[14.5px] font-semibold text-ink">
                    {proposal["title"] || @message.body}
                  </p>
                  <p
                    :if={is_binary(proposal["summary"]) and proposal["summary"] != ""}
                    class="mt-0.5 text-[13.5px] text-ink-2"
                  >
                    {proposal["summary"]}
                  </p>
                  <%= cond do %>
                    <% status == "accepted" -> %>
                      <div class="mt-2.5 flex items-center gap-2 text-[13px] text-pine-fg">
                        <span class="font-semibold">
                          {case proposal["started_action"] || proposal["kind"] do
                            "start_run" -> "Build started"
                            "plan_verification" -> "Verification planning started"
                            "run_verification" -> "Verification started"
                            "archive_thread" -> "Channel archived"
                            _ -> "Created"
                          end}
                        </span>
                        <.link
                          :if={is_integer(proposal["created_thread_id"])}
                          patch={
                            ~p"/workspaces/#{@thread.workspace_id}/threads/#{proposal["created_thread_id"]}"
                          }
                          class="font-mono font-semibold underline"
                        >
                          Open #{proposal["created_slug"]} →
                        </.link>
                        <.link
                          :if={is_binary(proposal["created_epic_slug"])}
                          patch={
                            ~p"/workspaces/#{@thread.workspace_id}/epics/#{proposal["created_epic_slug"]}"
                          }
                          class="font-mono font-semibold underline"
                        >
                          Open epic →
                        </.link>
                      </div>
                    <% status == "dispatching" -> %>
                      <p class="mt-2 text-[12.5px] text-muted">Starting…</p>
                    <% status == "dismissed" -> %>
                      <p class="mt-2 text-[12.5px] italic text-muted">Dismissed</p>
                    <% true -> %>
                      <div class="mt-3 flex flex-wrap items-center gap-2">
                        <button
                          type="button"
                          phx-click="accept_action_proposal"
                          phx-value-run_id={@latest_run && @latest_run.id}
                          phx-value-verification_id={plan && plan.id}
                          phx-value-id={@message.id}
                          class="inline-flex h-8 items-center rounded-control bg-cta px-3 text-[13px] font-semibold text-white hover:bg-cta-hover"
                        >
                          {case proposal["kind"] do
                            "create_design" ->
                              "Create design thread"

                            "create_epic" ->
                              "Create epic"

                            "edit_todo" ->
                              "Stage todo.md update"

                            "edit_containerfile" ->
                              "Stage Containerfile update"

                            "start_run" ->
                              "Start build run"

                            "run_verification" ->
                              if(plan, do: "Run verification", else: "Plan verification")

                            "archive_thread" ->
                              "Archive channel"

                            _ ->
                              "Create spec thread"
                          end}
                        </button>
                        <button
                          :if={
                            proposal["kind"] not in [
                              "edit_todo",
                              "edit_containerfile",
                              "start_run",
                              "run_verification",
                              "archive_thread"
                            ]
                          }
                          type="button"
                          phx-click="customize_action_proposal"
                          phx-value-id={@message.id}
                          class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-medium text-ink hover:bg-surface"
                        >
                          Customize…
                        </button>
                        <button
                          type="button"
                          phx-click="dismiss_action_proposal"
                          phx-value-id={@message.id}
                          class="inline-flex h-8 items-center rounded-control px-2.5 text-[13px] font-medium text-muted hover:bg-surface hover:text-ink"
                        >
                          Dismiss
                        </button>
                      </div>
                  <% end %>
                </div>
              <% "error" -> %>
                <div
                  role="alert"
                  class="mt-1.5 border-l-[3px] border-error-fg bg-error-bg/70 py-2 pl-4 pr-3.5 text-[14px] text-error-fg"
                >
                  {@message.body}
                </div>
              <% "progress" -> %>
                <%= if Helpers.spec_lifecycle_card?(@message) do %>
                  <.spec_lifecycle_card message={@message} spec_files={@spec_files} />
                <% else %>
                  <div class="mt-0.5 text-[14px] leading-[1.5] text-ink-2">
                    <p>{@message.body}</p>
                    <details
                      :if={
                        is_binary(@message.metadata["details"]) and @message.metadata["details"] != ""
                      }
                      class="mt-1 text-[13px] text-muted"
                    >
                      <summary class="cursor-pointer font-semibold text-pine hover:underline">
                        View step details
                      </summary>
                      <pre class="mt-1.5 overflow-x-auto rounded-control border border-border bg-canvas p-2.5 font-mono text-[12px] text-ink-2">{@message.metadata["details"]}</pre>
                    </details>
                  </div>
                <% end %>
              <% _ -> %>
                <%= if @message.kind == "chat" do %>
                  <div class="mt-0.5 max-w-[84ch] text-[14px] leading-[1.55] text-ink-2">
                    <RunThreadComponents.chat_body message={@message} />
                  </div>
                  <% refs =
                    case (@message.metadata || %{})["references"] do
                      map when is_map(map) -> map
                      _ -> %{}
                    end %>
                  <div
                    :if={
                      Enum.any?(
                        [refs["repos"] || [], refs["threads"] || [], refs["skills"] || []],
                        &(&1 != [])
                      )
                    }
                    class="mt-1.5 flex flex-wrap items-center gap-1.5 text-[11.5px]"
                  >
                    <span
                      :for={repo <- refs["repos"] || []}
                      class="inline-flex items-center rounded-badge border border-border bg-surface px-1.5 py-0.5 font-mono text-ink-2"
                    >
                      @{repo}
                    </span>
                    <span
                      :for={slug <- refs["threads"] || []}
                      class="inline-flex items-center rounded-badge border border-pine-border bg-pine-bg px-1.5 py-0.5 font-mono text-pine-fg"
                    >
                      #{slug}
                    </span>
                    <span
                      :for={skill <- refs["skills"] || []}
                      class="inline-flex items-center rounded-badge border border-caution-border bg-caution-bg px-1.5 py-0.5 font-mono text-caution-fg"
                    >
                      /{skill}
                    </span>
                  </div>
                  <div
                    :if={
                      is_list((@message.metadata || %{})["recalled_sources"]) and
                        @message.metadata["recalled_sources"] != []
                    }
                    class="mt-1.5 flex flex-wrap items-center gap-1.5 text-[11.5px] text-muted"
                  >
                    <span class="font-medium">Recalled via RAG:</span>
                    <span
                      :for={src <- Enum.take(@message.metadata["recalled_sources"], 4)}
                      class="rounded-badge bg-surface px-1.5 py-0.5 font-mono text-ink-2"
                    >
                      {src}
                    </span>
                  </div>
                  <div
                    :if={(@message.metadata || %{})["router_disposition"] == "stay_quiet"}
                    class="mt-1 flex items-center gap-2 text-[11.5px] text-muted"
                  >
                    <span>Context noted</span>
                    <span aria-hidden="true">·</span>
                    <button
                      type="button"
                      phx-click="ask_ai_reply"
                      phx-value-id={@message.id}
                      class="cursor-pointer font-medium text-ink-2 hover:text-pine-fg hover:underline"
                    >
                      Ask AI to weigh in
                    </button>
                  </div>
                  <.link
                    :if={
                      is_map(@message.metadata) and @message.metadata["event"] == "handoff" and
                        is_integer(@message.metadata["spawned_thread_id"])
                    }
                    patch={
                      ~p"/workspaces/#{@thread.workspace_id}/threads/#{@message.metadata["spawned_thread_id"]}"
                    }
                    class="mt-2 inline-flex h-7 items-center gap-1.5 rounded-pill border border-pine-border bg-pine-bg px-2.5 text-[12px] font-semibold text-pine-fg hover:underline"
                  >
                    Open #{@message.metadata["spawned_slug"]} →
                  </.link>
                  <ThreadTypeComponents.research_message_actions
                    :if={Helpers.research_thread?(@thread) and @message.role == "planner"}
                    message={@message}
                    thread={@thread}
                  />
                <% else %>
                  <div
                    class="mt-0.5 whitespace-pre-wrap text-[14.5px] leading-[1.5] text-ink-2"
                    phx-no-format
                  >{@message.body}</div>
                <% end %>
            <% end %>
          <% end %>
        <% end %>
        <div
          :if={@attachments != [] and is_nil(@message.deleted_at)}
          class="mt-2 flex flex-wrap gap-2"
        >
          <div
            :for={att <- @attachments}
            class="flex max-w-[340px] flex-col gap-1 rounded-control border border-border bg-canvas p-2 text-[12.5px]"
          >
            <div class="flex items-center gap-2">
              <a
                href={~p"/chat-attachments/#{att.id}"}
                target="_blank"
                rel="noopener"
                class="truncate font-mono font-medium text-pine hover:underline"
              >
                {att.filename}
              </a>
              <span class="shrink-0 font-mono text-[11px] text-muted">
                {Float.round(att.byte_size / 1024, 1)} KB
              </span>
            </div>
            <a
              :if={FactoryHarnessUi.ChatAttachments.image?(att)}
              href={~p"/chat-attachments/#{att.id}"}
              target="_blank"
              rel="noopener"
              class="block overflow-hidden rounded border border-border"
            >
              <img
                src={~p"/chat-attachments/#{att.id}"}
                alt={att.filename}
                class="max-h-36 w-auto object-contain"
              />
            </a>
            <details
              :if={is_binary(att.vision_summary) and att.vision_summary != ""}
              class="text-[12px] text-ink-2"
            >
              <summary class="cursor-pointer font-medium text-pine hover:underline">
                Vision summary ({att.vision_model || "Vision"})
              </summary>
              <p class="mt-1 whitespace-pre-wrap text-ink-2">{att.vision_summary}</p>
            </details>
          </div>
        </div>
        <FactoryHarnessUiWeb.ThreadLive.SharedComponents.reactions
          :if={is_nil(@message.deleted_at)}
          message={@message}
          reactions={@reactions}
          linked?={@linked?}
          user_id={@shared_user_id}
          can_write={@shared_can_write}
          picker_open?={@reaction_picker_open?}
        />
        <button
          :if={@thread_replies != []}
          id={"message-thread-bar-#{@message.id}"}
          type="button"
          phx-click="open_message_thread"
          phx-value-id={@message.id}
          class={[
            "mt-1.5 -ml-2 inline-flex cursor-pointer items-center gap-2 rounded-[6px] px-2 py-1 text-[12px] transition-colors",
            @thread_open? && "bg-pine-bg text-pine-fg",
            !@thread_open? && "text-pine-fg hover:bg-canvas"
          ]}
        >
          <span class="flex -space-x-1">
            <span
              :for={reply <- Enum.take(@thread_replies, 2)}
              class="flex h-5 w-5 items-center justify-center rounded-[5px] border border-border bg-white font-mono text-[9.5px] font-semibold text-ink-2"
            >
              {Helpers.monogram(reply.author)}
            </span>
          </span>
          <span class="font-semibold">
            {length(@thread_replies)} {if length(@thread_replies) == 1, do: "reply", else: "replies"}
          </span>
          <span class="text-muted">
            Last reply {Helpers.format_time(List.last(@thread_replies).inserted_at)}
          </span>
          <span class="text-[11.5px] font-medium">
            {if @thread_open?, do: "Viewing ←", else: "View thread →"}
          </span>
        </button>
      </div>
    </li>
    """
  end

  # Isolate Markdown parsing from the feed's once-per-second clock updates.
  attr :message, :any, required: true

  defp readback(assigns) do
    assigns = assign(assigns, :summary, Helpers.readback_summary(assigns.message))

    ~H"""
    <span
      :if={@summary}
      id={"readback-#{@message.id}"}
      phx-hook="Readback"
      phx-update="ignore"
      data-summary={@summary}
      data-summary-graphemes={String.length(@summary)}
      class="inline-flex items-center"
    >
    </span>
    """
  end

  defp avatar_badge(assigns) do
    classes =
      case assigns.role do
        "user" -> "border border-pine-border bg-pine-bg text-pine-fg"
        "planner" -> "bg-pine text-white"
        "reviewer" -> "bg-pine text-white"
        _ -> "border border-border bg-surface text-ink-2"
      end

    assigns = assign(assigns, :classes, classes)

    ~H"""
    <span
      aria-hidden="true"
      class={[
        "mt-0.5 flex h-8 w-8 shrink-0 items-center justify-center rounded-[8px] font-display text-[11.5px] font-semibold",
        @classes
      ]}
    >
      {Helpers.monogram(@author)}
    </span>
    """
  end

  defp role_badge_label("planner", _, %FactoryHarnessUi.Threads.Thread{thread_type: "research"}),
    do: "Researcher"

  defp role_badge_label("planner", _, %FactoryHarnessUi.Threads.Thread{thread_type: "design"}),
    do: "Designer"

  defp role_badge_label("planner", _, _), do: "Planner"
  defp role_badge_label("builder", _, _), do: "Builder"
  defp role_badge_label("reviewer", _, _), do: "Reviewer"
  defp role_badge_label("system", "result", _), do: "Run result"
  defp role_badge_label("system", "verification", _), do: "Verification"
  defp role_badge_label("system", "pr", _), do: "Pull request"
  defp role_badge_label("system", _, _), do: "Factory Harness"
  defp role_badge_label(other, _, _), do: String.capitalize(to_string(other))

  # --- Inline Decision Request Card (13-run-decision.html) ---

  attr :message, :map, required: true
  attr :latest_run, :map, default: nil
  attr :thread, :map, default: nil
  attr :primary_cta, :atom, required: true
  attr :pane?, :boolean, default: false

  def decision_card(assigns) do
    data = Helpers.decision_data(assigns.message, assigns.latest_run)
    pending? = Helpers.pending_decision?(assigns.message, assigns.latest_run)

    assigns =
      assigns
      |> assign(:data, data)
      |> assign(:pending?, pending?)

    ~H"""
    <div class="mt-1.5 border-l-[3px] border-waypoint pl-4 py-0.5">
      <div class="flex flex-wrap items-center gap-2 text-[11px] font-semibold uppercase tracking-wide text-caution-fg">
        <span class="h-1.5 w-1.5 rounded-full bg-waypoint" aria-hidden="true"></span>
        <span>Builder needs a decision</span>
      </div>
      <p class="mt-0.5 font-display text-[15.5px] font-semibold leading-snug text-ink">{@data.headline}</p>
      <div :if={@data.situation} class="mt-1 max-w-[80ch] text-[13.5px] leading-[1.5] text-ink-2">
        <Markdown.markdown content={@data.situation} />
      </div>

      <%= cond do %>
        <% @data.answered? -> %>
          <div class="mt-2 inline-flex items-center gap-2 rounded-control border border-pine-border bg-pine-bg px-3 py-1.5 text-[13px] font-medium text-pine-fg">
            <.check_icon />
            <span>Answered: {@data.answer_summary || "Submitted"}</span>
          </div>
        <% not @pending? -> %>
          <p class="mt-1.5 text-[12.5px] text-muted">No longer pending</p>
        <% not @pane? and not is_nil(@thread) -> %>
          <.link
            patch={"/workspaces/#{@thread.workspace_id}/threads/#{@thread.id}?run=#{@message.metadata["run_id"]}"}
            class="mt-2 inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface"
          >
            Open Run Thread →
          </.link>
        <% true -> %>
          <form
            id={"decision-form-#{@message.id}"}
            phx-submit="submit_decision"
            class="mt-2.5 max-w-[780px] text-[14px]"
          >
            <input type="hidden" name="decision[message_id]" value={@message.id} />
            <input type="hidden" name="decision[request_id]" value={@data.request_id} />

            <fieldset class="space-y-2 border-0 p-0">
              <legend class="sr-only">{@data.headline}</legend>

              <div :if={@data.alternatives != []} class="space-y-2">
                <label
                  :for={alt <- @data.alternatives}
                  class="group flex w-full cursor-pointer items-start gap-2.5 rounded-[10px] border border-border bg-white px-3.5 py-2.5 text-left transition-all hover:border-border-strong hover:bg-canvas/70 has-[:checked]:border-pine-border has-[:checked]:bg-pine-bg/70"
                >
                  <input
                    type="radio"
                    name="decision[choice]"
                    value={alt.index}
                    checked={@data.default_choice == alt.index}
                    class="peer sr-only"
                  />
                  <span
                    aria-hidden="true"
                    class="mt-0.5 flex h-4 w-4 shrink-0 items-center justify-center rounded-full border-2 border-border-strong bg-white transition-colors group-hover:border-muted peer-checked:border-pine peer-checked:bg-pine"
                  >
                    <span class="h-1.5 w-1.5 rounded-full bg-white"></span>
                  </span>
                  <span class="min-w-0 flex-1">
                    <span class="flex flex-wrap items-center gap-1.5">
                      <span class="text-[13.5px] font-semibold leading-snug text-ink">{alt.label}</span>
                      <span
                        :if={alt.recommended?}
                        class="rounded-pill bg-pine-bg px-2 py-0.5 text-[10.5px] font-semibold text-pine-fg ring-1 ring-pine-border/70"
                      >
                        Recommended
                      </span>
                      <span
                        :if={is_binary(alt.reversible) and alt.reversible != ""}
                        class={[
                          "rounded-badge px-1.5 py-0.5 font-mono text-[10.5px]",
                          alt.reversible == "No" && "bg-caution-bg font-medium text-caution-fg",
                          alt.reversible != "No" && "bg-canvas text-muted"
                        ]}
                      >
                        {if alt.reversible == "No", do: "Not reversible", else: "Reversible: #{alt.reversible}"}
                      </span>
                    </span>
                    <span
                      :if={is_binary(alt.detail) and alt.detail != ""}
                      class="mt-0.5 block text-[12.5px] leading-[1.45] text-ink-2"
                    >
                      {alt.detail}
                    </span>
                  </span>
                </label>
              </div>

              <div class="flex flex-wrap items-center gap-2 pt-0.5">
                <label for={"decision-note-#{@message.id}"} class="sr-only">
                  Optional note with your decision
                </label>
                <input
                  id={"decision-note-#{@message.id}"}
                  name="decision[text]"
                  type="text"
                  placeholder="Optional note or custom instruction…"
                  class="h-8 min-w-[200px] flex-1 rounded-control border border-input-border bg-white px-3 text-[13px] text-ink placeholder:text-sublabel focus:border-pine focus:outline-none"
                />
                <button
                  type="submit"
                  phx-disable-with="Sending…"
                  class={[
                    "inline-flex h-8 shrink-0 cursor-pointer items-center justify-center rounded-control px-3.5 text-[13px] font-semibold disabled:cursor-wait disabled:opacity-60",
                    @primary_cta == :decision_answer && "bg-cta text-white hover:bg-cta-hover",
                    @primary_cta != :decision_answer &&
                      "border border-border-strong bg-white text-ink hover:bg-surface"
                  ]}
                >
                  Send answer
                </button>
              </div>
              <p class="text-[12px] text-muted">
                Your choice is sent immediately to the waiting Factory Harness run.
              </p>
            </fieldset>
          </form>
      <% end %>
    </div>
    """
  end

  # --- Finished / Blocked Run Result Card (18-review-merge-proof.html) ---

  attr :message, :map, required: true
  attr :thread, :map, required: true
  attr :latest_run, :map, default: nil
  attr :latest_result_id, :integer, default: nil
  attr :checkout_info, :map, default: nil
  attr :run_active?, :boolean, default: false
  attr :planner_active?, :boolean, default: false
  attr :verification_active?, :boolean, default: false
  attr :has_verification?, :boolean, default: false
  attr :primary_cta, :atom, required: true
  attr :pr_form_open, :boolean, default: false
  attr :pr_form, :map, default: %{}
  attr :drafting_pr_copy?, :boolean, default: false
  attr :utility_model_label, :string, default: "HY4.1 Flash"

  def result_card(assigns) do
    run_id = assigns.message.metadata["run_id"]
    run = Enum.find(assigns.thread.runs, &(&1.id == run_id))

    pr_already_open? =
      (is_binary(assigns.thread.pr_url) and assigns.thread.pr_url != "") or
        assigns.thread.status in ["pr_open", "merged"]

    latest_run? = not is_nil(run) and run == assigns.latest_run
    latest_match? = latest_run? and assigns.message.id == assigns.latest_result_id
    # A previous stop on this same run must keep its own result snapshot.
    data =
      Helpers.result_data(assigns.message, unless(latest_run? and not latest_match?, do: run))

    can_publish_finished? =
      not pr_already_open? and latest_match? and not assigns.run_active? and
        match?(%{status: "finished"}, run)

    can_resume? =
      latest_match? and Helpers.resumable_run?(run, assigns.run_active?, assigns.planner_active?)

    can_publish_blocked? =
      not pr_already_open? and latest_match? and not assigns.run_active? and
        not assigns.planner_active? and match?(%{status: "blocked"}, run) and
        data.files != []

    can_open_pr_form? = can_publish_finished? or can_publish_blocked?

    can_plan_verification? =
      Helpers.spec_thread?(assigns.thread) and latest_match? and not assigns.run_active? and
        not assigns.planner_active? and not assigns.has_verification? and
        match?(%{status: "finished"}, run)

    card_checkout = if latest_match?, do: assigns.checkout_info, else: nil

    pill = Helpers.review_status_pill(data.reviewed, data.reviews, data.verdict)

    review_pill = %{
      label: pill.label,
      class:
        if(pill.tone == :pine,
          do: "bg-pine-bg text-pine-fg",
          else: "border border-caution-border bg-caution-bg text-caution-fg"
        )
    }

    assigns =
      assigns
      |> assign(:data, data)
      |> assign(:run_id, run_id)
      |> assign(:can_publish_finished?, can_publish_finished?)
      |> assign(:can_publish_blocked?, can_publish_blocked?)
      |> assign(:can_open_pr_form?, can_open_pr_form?)
      |> assign(:can_plan_verification?, can_plan_verification?)
      |> assign(:can_resume?, can_resume?)
      |> assign(:card_checkout, card_checkout)
      |> assign(:review_pill, review_pill)

    ~H"""
    <div class="mt-1">
      <%= if @data.report && @data.report != "" do %>
        <%= if @data.report_format == :plain do %>
          <p
            class="whitespace-pre-wrap break-words text-[14.5px] leading-[1.5] text-ink-2"
            phx-no-format
          >{@data.report}</p>
        <% else %>
          <div class="text-[14.5px] leading-[1.5] text-ink-2">
            <Markdown.markdown content={@data.report} />
          </div>
        <% end %>
      <% end %>

      <section
        aria-label={"Run result for #{@thread.slug}"}
        class={[
          "mt-2 border-l-[3px] pl-4 py-0.5 text-[14px]",
          @data.blocked_or_incomplete? && "border-waypoint",
          !@data.blocked_or_incomplete? && "border-pine"
        ]}
      >
        <div class="flex flex-wrap items-center justify-between gap-2 pb-2">
          <div>
            <h4 class="flex flex-wrap items-center gap-2 font-display text-[15px] font-semibold text-ink">
              <span>Run {@data.outcome_label} · {Helpers.format_cost(@data.cost_usd)}</span>
              <span class={[
                "rounded-pill px-2 py-0.5 font-mono text-[11px] font-semibold",
                @review_pill.class
              ]}>
                {@review_pill.label}
              </span>
              <span :if={@message.metadata["run_id"]} class="font-sans text-[11.5px] font-normal text-muted">
                Also posted to channel
              </span>
            </h4>
            <p class="mt-0.5 font-mono text-[12px] text-muted">
              {Helpers.repo_basename(@thread.repo_path)}
              <span :if={@data.files != []}>
                · {length(@data.files)} changed {if length(@data.files) == 1,
                  do: "file",
                  else: "files"}
              </span>
              <span :if={is_integer(@data.turns)}>
                · {@data.turns} {if @data.turns == 1, do: "turn", else: "turns"}
              </span>
              <span :if={is_integer(@data.reviews) and @data.reviews > 0}>
                · {@data.reviews} {if @data.reviews == 1, do: "review", else: "reviews"}
              </span>
            </p>
          </div>
          <div :if={not (@pr_form_open and @can_open_pr_form?)} class="flex flex-wrap items-center gap-1.5">
            <button
              :if={@can_publish_finished?}
              type="button"
              phx-click="start_open_pr"
              phx-value-run_id={@run_id}
              phx-value-result_id={@message.id}
              class={[
                "inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-control px-3 text-[12.5px] font-semibold",
                @primary_cta == :open_pr && "bg-cta text-white hover:bg-cta-hover",
                @primary_cta != :open_pr &&
                  "border border-border-strong bg-white text-ink hover:bg-surface"
              ]}
            >
              <.pr_icon /> Open pull request
            </button>
            <button
              :if={@can_publish_blocked?}
              type="button"
              phx-click="start_open_pr"
              phx-value-run_id={@run_id}
              phx-value-result_id={@message.id}
              phx-value-allow_blocked="true"
              class="inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface"
            >
              <.pr_icon /> Open PR anyway
            </button>
            <button
              :if={@can_plan_verification?}
              id={"plan-verification-btn-#{@run_id}"}
              type="button"
              phx-click="plan_verification"
              phx-value-run_id={@run_id}
              disabled={@verification_active?}
              class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface disabled:opacity-50"
            >
              Plan verification
            </button>
            <button
              type="button"
              phx-click="open_diff"
              phx-value-run_id={@run_id}
              disabled={is_nil(@run_id)}
              class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface"
            >
              View diff
            </button>
          </div>
        </div>

        <div
          :if={@data.blocked_or_incomplete?}
          id={"result-blocked-callout-#{@message.id}"}
          class="mb-2 bg-caution-bg/65 px-3.5 py-2.5 text-[13.5px] text-ink"
        >
          <p class="font-semibold text-caution-fg">
            Why it stopped ({@data.outcome_label})
          </p>
          <%= if @data.reason_format == :plain do %>
            <p class="mt-0.5 whitespace-pre-wrap break-words text-ink" phx-no-format>{@data.reason}</p>
          <% else %>
            <div class="mt-0.5 text-ink">
              <Markdown.markdown content={@data.reason} />
            </div>
          <% end %>
          <p class="mt-1 text-[12.5px] text-ink-2">
            <%= cond do %>
              <% @can_resume? and @can_publish_blocked? -> %>
                Resume the saved run in place to finish and review, or open a PR anyway with the current diff.
              <% @can_resume? -> %>
                Resume the saved run in place to continue from the last checkpoint.
              <% @can_publish_blocked? -> %>
                Inspect the diff below or open a PR anyway with the current unreviewed changes.
              <% true -> %>
                Inspect the diff or adjust the spec before starting a new run.
            <% end %>
          </p>
        </div>

        <ul :if={@data.findings != []} class="divide-y divide-border/70 border-t border-border/70">
          <li
            :for={f <- @data.findings}
            class="flex items-start gap-2.5 bg-caution-bg/50 px-3 py-2 text-[13px]"
          >
            <span class="shrink-0 font-mono text-[11.5px] font-semibold uppercase text-caution-fg">
              {f.severity}
            </span>
            <div class="min-w-0 flex-1 text-ink">
              <Markdown.markdown content={f.summary} />
              <code :if={f.path} class="ml-1 font-mono text-[12px] text-muted">
                {f.path}{if f.line, do: ":#{f.line}", else: ""}
              </code>
            </div>
          </li>
        </ul>

        <ul :if={@data.files != []} class="divide-y divide-border/70 border-t border-b border-border/70">
          <li :for={file <- @data.files}>
            <button
              type="button"
              phx-click="open_diff"
              phx-value-run_id={@run_id}
              disabled={is_nil(@run_id)}
              phx-value-path={file.path}
              class="flex w-full cursor-pointer items-center justify-between gap-2 py-1.5 text-left text-[13px] hover:bg-canvas/70"
            >
              <span class="truncate font-mono text-[12.5px] font-medium text-pine hover:underline">
                {file.path}
              </span>
              <span class="shrink-0 font-mono text-[12px] tabular-nums">
                <span class="text-pine-fg">+{file.additions}</span>
                <span class="ml-1 text-error-fg">−{file.deletions}</span>
              </span>
            </button>
          </li>
        </ul>

        <form
          :if={@pr_form_open and @can_open_pr_form?}
          id="open-pr-form"
          phx-change="pr_form_change"
          phx-submit="confirm_open_pr"
          class="mt-2.5 space-y-3 bg-canvas/70 p-3.5"
        >
          <div
            :if={@pr_form["allow_blocked"] == true}
            role="status"
            class="border-l-[3px] border-waypoint bg-caution-bg px-3 py-2 text-[13px] text-caution-fg"
          >
            Opening a pull request from a blocked run {if not @data.reviewed,
              do: " (not reviewed yet)",
              else: ""}. Verify the diff before merging.
          </div>
          <div>
            <input type="hidden" name="pr[run_id]" value={@run_id} />
            <input type="hidden" name="pr[result_id]" value={@message.id} />
            <input
              type="hidden"
              name="pr[allow_blocked]"
              value={if @pr_form["allow_blocked"] == true, do: "true", else: "false"}
            />
            <div class="flex items-center justify-between gap-2">
              <label for="pr-title-input" class="block text-[13px] font-semibold text-ink">
                Pull request title
              </label>
              <button
                id="draft-pr-copy-btn"
                type="button"
                phx-click="draft_pr_copy"
                disabled={@drafting_pr_copy?}
                class="inline-flex h-7 cursor-pointer items-center gap-1 rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-medium text-ink-2 hover:bg-surface disabled:cursor-wait"
              >
                {if @drafting_pr_copy?,
                  do: "Drafting with #{@utility_model_label}…",
                  else: "Draft with #{@utility_model_label}"}
              </button>
            </div>
            <input
              id="pr-title-input"
              name="pr[title]"
              type="text"
              required
              value={@pr_form["title"]}
              class="mt-1 h-9 w-full rounded-control border border-input-border bg-white px-3 text-[13.5px] text-ink focus:border-pine focus:outline-none"
            />
          </div>

          <div>
            <label for="pr-body-input" class="block text-[13px] font-semibold text-ink">
              Description
            </label>
            <textarea
              id="pr-body-input"
              name="pr[body]"
              rows="4"
              class="mt-1 block w-full rounded-control border border-input-border bg-white px-3 py-2 font-mono text-[12.5px] leading-[1.5] text-ink focus:border-pine focus:outline-none"
            >{@pr_form["body"]}</textarea>
          </div>

          <div class="flex flex-wrap items-center gap-2 pt-1">
            <button
              type="submit"
              phx-disable-with="Creating PR…"
              class={[
                "inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-control px-3.5 text-[13px] font-semibold disabled:cursor-wait disabled:opacity-60",
                @primary_cta == :confirm_open_pr && "bg-cta text-white hover:bg-cta-hover",
                @primary_cta != :confirm_open_pr &&
                  "border border-border-strong bg-white text-ink hover:bg-surface"
              ]}
            >
              <.pr_icon /> Create pull request
            </button>
            <button
              type="button"
              phx-click="cancel_open_pr"
              class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink hover:bg-surface"
            >
              Cancel
            </button>
          </div>
        </form>
      </section>
    </div>
    """
  end

  # --- PR Opened Card (22-pr-active-in-chat.html) ---

  attr :message, :map, required: true
  attr :thread, :map, required: true

  def pr_opened_card(assigns) do
    meta = assigns.message.metadata || %{}
    pr_url = meta["url"] || assigns.thread.pr_url
    pr_number = meta["number"] || assigns.thread.pr_number
    branch = meta["branch"] || "spec/#{assigns.thread.slug}"

    pr_state =
      cond do
        assigns.thread.status == "merged" or meta["event"] == "merged" -> :merged
        assigns.thread.status == "closed" or meta["event"] == "closed" -> :closed
        true -> :open
      end

    assigns =
      assigns
      |> assign(:pr_url, pr_url)
      |> assign(:pr_number, pr_number)
      |> assign(:branch, branch)
      |> assign(:pr_state, pr_state)

    ~H"""
    <div class="mt-1">
      <p :if={@message.body != ""} class="text-[14.5px] leading-[1.5] text-ink-2">
        {@message.body}
      </p>
      <section
        aria-label={
          case @pr_state do
            :merged -> "Pull request merged"
            :closed -> "Pull request closed"
            :open -> "Pull request opened"
          end
        }
        class={[
          "mt-2 border-l-[3px] bg-canvas/50 py-2.5 pl-4 pr-3.5 text-[14px]",
          @pr_state == :closed && "border-border-strong",
          @pr_state != :closed && "border-pine"
        ]}
      >
        <div class="flex flex-wrap items-center gap-3">
          <span class={[
            @pr_state == :closed && "text-muted",
            @pr_state != :closed && "text-pine"
          ]}>
            <.pr_icon />
          </span>
          <div class="min-w-0 flex-1">
            <p class="flex flex-wrap items-center gap-1.5 font-semibold text-ink">
              <span class="font-mono text-[13px] text-muted">
                {Helpers.repo_basename(@thread.repo_path)}
              </span>
              <span :if={@pr_number} class="font-mono text-pine">#{@pr_number}</span>
              <span>{@thread.title}</span>
              <span
                :if={@pr_state == :merged}
                class="rounded-badge bg-pine-bg px-2 py-0.5 font-mono text-[11.5px] font-semibold text-pine-fg"
              >
                Merged
              </span>
              <span
                :if={@pr_state == :closed}
                class="rounded-badge bg-surface-2 px-2 py-0.5 font-mono text-[11.5px] font-medium text-muted"
              >
                Closed
              </span>
              <span
                :if={@pr_state == :open}
                class="rounded-badge bg-surface px-2 py-0.5 font-mono text-[11.5px] font-medium text-ink-2"
              >
                PR open
              </span>
            </p>
            <p class="mt-0.5 text-[13px] text-muted">
              Branch <code class="font-mono text-[12px] text-ink">{@branch}</code>
            </p>
          </div>
          <div class="flex shrink-0 items-center gap-2">
            <button
              :if={@pr_state != :merged}
              type="button"
              phx-click="sync_pr_status"
              class="inline-flex h-9 items-center gap-1.5 rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink hover:bg-surface"
            >
              <.rescan_icon /> Refresh PR status
            </button>
            <a
              :if={is_binary(@pr_url) and @pr_url != ""}
              href={@pr_url}
              target="_blank"
              rel="noopener noreferrer"
              class="inline-flex h-9 shrink-0 items-center gap-1.5 rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-pine hover:bg-surface"
            >
              View on GitHub
            </a>
          </div>
        </div>
      </section>
    </div>
    """
  end

  # --- Shared planner model select (new-thread form, composer, drawer) ---

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :selected, :string, default: nil
  attr :model_catalog, :map, default: %{}
  attr :other_open?, :boolean, default: false
  attr :other_value, :string, default: ""
  attr :other_error, :string, default: nil
  attr :location, :string, required: true

  attr :class, :string,
    default:
      "h-8 w-full appearance-none rounded-control border border-input-border bg-white pl-3 pr-9 text-[12.5px] font-medium text-ink focus:border-pine focus:outline-none"

  def planner_select(assigns) do
    groups = Helpers.planner_menu_groups(assigns.selected, assigns.model_catalog)

    effective_selected =
      if assigns.other_open?,
        do: FactoryHarnessUi.PlannerSelection.other_workhorse_sentinel(),
        else: assigns.selected

    assigns =
      assigns
      |> assign(:planner_groups, groups)
      |> assign(:effective_selected, effective_selected)

    ~H"""
    <div>
      <div class="relative">
        <select id={@id} name={@name} class={@class} aria-label="Planner">
          <optgroup :for={group <- @planner_groups} label={group.heading} disabled={group.disabled}>
            <option
              :for={option <- group.options}
              value={option.value}
              selected={@effective_selected == option.value}
            >
              {option.label}
            </option>
          </optgroup>
        </select>
        <span class="pointer-events-none absolute right-2.5 top-1/2 -translate-y-1/2 text-muted">
          <.chevron_down_icon />
        </span>
      </div>

      <div
        :if={@other_open?}
        class="mt-2 rounded-control border border-border bg-canvas px-2.5 py-2"
      >
        <label for={"#{@id}-workhorse-model"} class="block text-[12px] font-medium text-muted">
          OpenRouter model ID
        </label>
        <input
          id={"#{@id}-workhorse-model"}
          name="workhorse_model"
          type="text"
          value={@other_value}
          placeholder="vendor/model"
          autocomplete="off"
          spellcheck="false"
          phx-keyup="workhorse_model_input"
          class="mt-1 h-8 w-full rounded-control border border-input-border bg-white px-2.5 text-[12.5px] text-ink focus:border-pine focus:outline-none"
        />
        <p :if={@other_error} role="alert" class="mt-1 text-[12px] font-medium text-error-fg">
          {@other_error}
        </p>
        <div class="mt-2 flex items-center gap-1.5">
          <button
            type="button"
            phx-click="use_workhorse_model"
            phx-value-location={@location}
            phx-value-value={@other_value}
            class="inline-flex h-7 items-center rounded-control bg-cta px-2.5 text-[12px] font-semibold text-white hover:bg-cta-hover"
          >
            Use model
          </button>
          <button
            type="button"
            phx-click="cancel_workhorse_model"
            phx-value-location={@location}
            class="inline-flex h-7 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface"
          >
            Cancel
          </button>
        </div>
      </div>
    </div>
    """
  end

  # --- 3-Model Composer (01/02/11-run-working.html) ---

  # --- Shared Channel Models Popover (Used by Main Channel Composer across all thread types) ---

  attr :thread, :map, required: true
  attr :workspace, :map, default: nil
  attr :roles, :list, required: true
  attr :composer_roles_open?, :boolean, default: false
  attr :model_catalog, :map, default: %{}
  attr :preferred_models, :list, default: []
  attr :credential_statuses, :list, default: []
  attr :open_role, :atom, default: nil
  attr :control_view, :string, default: "preferred"
  attr :control_search, :string, default: ""
  attr :clamp_notice, :map, default: nil
  attr :latest_run, :map, default: nil
  attr :run_active?, :boolean, default: false
  attr :planner_active?, :boolean, default: false
  attr :planner_other_open?, :boolean, default: false
  attr :planner_other_value, :string, default: ""
  attr :planner_other_error, :string, default: nil
  attr :planner_other_location, :string, default: nil
  attr :sidebar_open?, :boolean, default: false

  def composer_roles_control(assigns) do
    conv_value =
      assigns.thread.conversation_model ||
        FactoryHarnessUi.Workspaces.effective_conversation_model(assigns.workspace)

    conv_label = Helpers.model_display_name(conv_value)
    role_count = length(assigns.roles)
    role_count_label = if role_count > 1, do: "#{role_count} roles", else: nil
    open? = assigns.composer_roles_open? or not is_nil(assigns.open_role)
    models_href = Helpers.models_path(assigns.workspace, assigns.thread)

    assigns =
      assigns
      |> assign(:conv_label, conv_label)
      |> assign(:role_count_label, role_count_label)
      |> assign(:open?, open?)
      |> assign(:models_href, models_href)

    ~H"""
    <div
      class="relative min-w-0"
      phx-click-away={
        if @open? and is_nil(@open_role), do: JS.push("close_composer_roles"), else: nil
      }
    >
      <button
        id="composer-roles-trigger"
        type="button"
        phx-click="toggle_composer_roles"
        aria-expanded={to_string(@open?)}
        aria-haspopup="dialog"
        aria-controls={if @open?, do: "composer-roles-popover", else: nil}
        title="Default Conversation model and channel role assignments"
        class={[
          "inline-flex h-7 min-w-0 cursor-pointer items-center gap-1.5 rounded-control border px-2 text-[12px] transition-colors",
          @open? && "border-pine-border bg-pine-bg text-pine-fg",
          !@open? && "border-border bg-white text-ink-2 hover:bg-canvas hover:text-ink"
        ]}
      >
        <span class="max-w-[136px] truncate font-semibold text-ink">{@conv_label}</span>
        <span :if={@role_count_label} class="hidden shrink-0 text-[11px] text-muted @md:inline">
          · {@role_count_label}
        </span>
        <.chevron_down_icon />
      </button>

      <div
        :if={@open?}
        id="composer-roles-popover"
        role="dialog"
        aria-label="Channel models"
        class="absolute right-0 bottom-10 z-40 w-[356px] max-w-[90vw] rounded-panel border border-border-strong bg-white p-3.5 shadow-[0_14px_38px_rgba(19,32,48,0.18)]"
      >
        <div class="flex items-center justify-between gap-2 border-b border-border pb-2">
          <span class="text-[11.5px] font-semibold uppercase tracking-wide text-muted">
            Channel Models
          </span>
          <.link
            patch={@models_href}
            class="shrink-0 text-[11.5px] font-semibold text-pine-fg hover:underline"
          >
            Workspace defaults →
          </.link>
        </div>

        <div class="mt-2 divide-y divide-border/70">
          <div
            :for={role <- @roles}
            class={[
              "flex items-center justify-between gap-2.5 py-2 first:pt-1 last:pb-0.5",
              role == :conversation && "-mx-1.5 rounded-control bg-pine-bg/55 px-1.5"
            ]}
          >
            <div class="min-w-0">
              <div class="flex items-center gap-1.5 text-[12.5px] font-semibold text-ink">
                <span>{composer_role_title(role, @thread)}</span>
                <span
                  :if={role == :conversation}
                  class="rounded-pill bg-pine-bg px-1.5 text-[10px] font-semibold text-pine-fg"
                >
                  Default
                </span>
              </div>
              <p class="text-[11px] leading-snug text-muted">
                {composer_role_description(role, @thread)}
              </p>
            </div>
            <ModelComponents.role_model_control
              role={role}
              label_override={
                if role == :planner and not Helpers.spec_thread?(@thread), do: "Model", else: nil
              }
              in_popover?={true}
              thread={@thread}
              model_catalog={@model_catalog}
              preferred_models={@preferred_models}
              credential_statuses={@credential_statuses}
              open_role={@open_role}
              control_view={@control_view}
              control_search={@control_search}
              clamp_notice={@clamp_notice}
              latest_run={@latest_run}
              run_active?={@run_active?}
              planner_active?={@planner_active?}
              planner_other_open?={@planner_other_open?}
              planner_other_value={@planner_other_value}
              planner_other_error={@planner_other_error}
              planner_other_location={@planner_other_location}
              workspace={@workspace}
              sidebar_open?={@sidebar_open?}
            />
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp composer_role_title(:conversation, _thread), do: "Conversation"

  defp composer_role_title(:planner, thread) do
    cond do
      Helpers.research_thread?(thread) -> "Research Model"
      Helpers.design_thread?(thread) -> "Design Model"
      true -> "Planner"
    end
  end

  defp composer_role_title(:builder, _thread), do: "Builder"
  defp composer_role_title(:reviewer, _thread), do: "Reviewer"

  defp composer_role_description(:conversation, thread) do
    if Helpers.general_thread?(thread),
      do: "Default replies when a channel turn expects AI",
      else: "Default channel replies (AI stays quiet for team notes)"
  end

  defp composer_role_description(:planner, thread) do
    cond do
      Helpers.research_thread?(thread) -> "Traces codebase and writes findings.md"
      Helpers.design_thread?(thread) -> "Explores screens and visual critiques"
      true -> "Triggered automatically when planning or /skills run"
    end
  end

  defp composer_role_description(:builder, _thread),
    do: "Used when you launch a build in the Run Thread"

  defp composer_role_description(:reviewer, _thread),
    do: "Checks the diff after Builder finishes"

  # --- Unified Main Channel Discussion Composer (Zero Plan/Build toggle) ---

  attr :thread, :map, required: true
  attr :composer_body, :string, default: ""
  attr :composer_mode, :atom, default: :plan
  attr :run_active?, :boolean, default: false
  attr :spec_ready?, :boolean, default: false
  attr :planner_active?, :boolean, default: false
  attr :sidebar_open?, :boolean, default: false
  attr :show_compact_models, :boolean, default: false
  attr :composer_roles_open?, :boolean, default: false
  attr :primary_cta, :atom, required: true
  attr :model_catalog, :map, default: %{}
  attr :planner_other_open?, :boolean, default: false
  attr :planner_other_value, :string, default: ""
  attr :planner_other_error, :string, default: nil
  attr :planner_other_location, :string, default: nil
  attr :workspace, :map, default: nil
  attr :preferred_models, :list, default: []
  attr :credential_statuses, :list, default: []
  attr :open_role, :atom, default: nil
  attr :control_view, :string, default: "preferred"
  attr :control_search, :string, default: ""
  attr :clamp_notice, :map, default: nil
  attr :latest_run, :map, default: nil
  attr :composer_catalog_json, :string, default: "{}"
  attr :chat_uploads, :any, default: nil
  attr :staged_attachments, :list, default: []

  def composer(assigns) do
    {prefix, name} = Helpers.display_thread_parts(assigns.thread)
    channel_display = "##{prefix}#{name}"
    general? = Helpers.general_thread?(assigns.thread)
    roles = if general?, do: [:conversation], else: [:conversation, :planner, :builder, :reviewer]
    has_attachments? =
      (assigns.chat_uploads != nil and assigns.chat_uploads.entries != []) or
        assigns.staged_attachments != []

    assigns =
      assigns
      |> assign(:channel_display, channel_display)
      |> assign(:roles, roles)
      |> assign(:has_attachments?, has_attachments?)

    ~H"""
    <div class="shrink-0 bg-white px-6 pb-4 pt-1">
      <div
        data-composer-root="true"
        class="relative grid w-full grid-cols-[auto_minmax(0,1fr)] rounded-[12px] border border-border-strong bg-white shadow-[0_1px_3px_rgba(19,32,48,0.04)] transition-all focus-within:border-pine focus-within:ring-2 focus-within:ring-pine/15"
      >
        <form
          id="thread-composer-form"
          class="contents"
          phx-submit="send_message"
          phx-change="composer_change"
        >
          <div
            :if={@has_attachments?}
            id="composer-attachments-strip"
            class="col-span-2 flex flex-wrap items-center gap-1.5 rounded-t-[11px] border-b border-border/80 bg-canvas/70 px-3 py-2 text-[12px]"
          >
            <span
              :for={entry <- (@chat_uploads && @chat_uploads.entries) || []}
              class="inline-flex h-6 items-center gap-1.5 rounded-badge border border-pine-border bg-pine-bg px-2 font-mono text-[11.5px] text-pine-fg"
            >
              <span class="max-w-[180px] truncate">{entry.client_name}</span>
              <span class="text-[10.5px] opacity-75">{entry.progress}%</span>
              <button
                type="button"
                phx-click="cancel_chat_upload"
                phx-value-ref={entry.ref}
                aria-label={"Remove #{entry.client_name}"}
                class="cursor-pointer font-sans font-bold hover:text-error-fg"
              >
                ×
              </button>
            </span>
            <span
              :for={att <- @staged_attachments}
              class="inline-flex h-6 items-center gap-1.5 rounded-badge border border-border-strong bg-white px-2 font-mono text-[11.5px] text-ink-2"
            >
              <span class="max-w-[180px] truncate">{att.filename}</span>
              <button
                type="button"
                phx-click="remove_staged_attachment"
                phx-value-id={att.id}
                aria-label={"Remove #{att.filename}"}
                class="cursor-pointer font-sans font-bold text-muted hover:text-error-fg"
              >
                ×
              </button>
            </span>
          </div>

          <div
            id={"chat-composer-tiptap-#{@thread.id}"}
            phx-hook="ChatComposer"
            phx-update="ignore"
            data-thread-id={@thread.id}
            data-textarea-id="thread-composer"
            data-entities-id="thread-composer-entities"
            data-catalog={@composer_catalog_json}
            class="relative col-span-2 px-3.5 pt-2.5 pb-1.5"
          >
            <label for="thread-composer" class="sr-only">Message {@channel_display}</label>
            <div id={"chat-composer-tiptap-mount-#{@thread.id}"} data-tiptap-mount phx-update="ignore">
            </div>
            <input id="thread-composer-entities" type="hidden" name="composer[entities]" value="[]" />
            <textarea
              id="thread-composer"
              name="composer[body]"
              rows="2"
              placeholder={"Message #{@channel_display}… (@ tag model or teammate, # channel, / skill)"}
              class="block w-full resize-none border-0 bg-transparent text-[14px] leading-[1.5] text-ink placeholder:text-muted/80 outline-none"
            >{@composer_body}</textarea>
          </div>

          <div class="flex h-[42px] items-center gap-0.5 border-t border-border/70 pr-2 pl-2.5">
            <label
              :if={@chat_uploads}
              class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted transition-colors hover:bg-surface-2 hover:text-ink"
              title="Attach files or screenshots"
              aria-label="Attach files or screenshots"
            >
              <.plus_icon />
              <.live_file_input upload={@chat_uploads} class="sr-only" />
            </label>
            <button
              type="button"
              data-composer-trigger="@"
              title="Tag @model, @teammate, or @repo"
              aria-label="Mention"
              class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted transition-colors hover:bg-surface-2 hover:text-ink"
            >
              <.at_icon />
            </button>
            <button
              type="button"
              data-composer-trigger="/"
              title="Insert /skill command"
              aria-label="Slash skills"
              class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted transition-colors hover:bg-surface-2 hover:text-ink"
            >
              <.slash_icon />
            </button>
            <span class="mx-1 h-4 w-px bg-border" aria-hidden="true"></span>
            <.dictation_control
              id={"dictation-thread-#{@thread.id}"}
              editor="thread-composer"
              compact={true}
            />
          </div>
        </form>

        <div class="flex h-[42px] min-w-0 items-center justify-end gap-1.5 border-t border-border/70 pr-2.5">
          <.composer_roles_control
            thread={@thread}
            workspace={@workspace}
            roles={@roles}
            composer_roles_open?={@composer_roles_open?}
            model_catalog={@model_catalog}
            preferred_models={@preferred_models}
            credential_statuses={@credential_statuses}
            open_role={@open_role}
            control_view={@control_view}
            control_search={@control_search}
            clamp_notice={@clamp_notice}
            latest_run={@latest_run}
            run_active?={@run_active?}
            planner_active?={@planner_active?}
            planner_other_open?={@planner_other_open?}
            planner_other_value={@planner_other_value}
            planner_other_error={@planner_other_error}
            planner_other_location={@planner_other_location}
            sidebar_open?={@sidebar_open?}
          />

          <button
            type="submit"
            form="thread-composer-form"
            phx-disable-with="Sending…"
            class={[
              "inline-flex h-7 shrink-0 cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-control px-3 text-[12.5px] font-semibold transition-colors disabled:cursor-wait disabled:opacity-60",
              @primary_cta == :composer_send && "bg-cta text-white hover:bg-cta-hover",
              @primary_cta != :composer_send &&
                "border border-border-strong bg-white text-ink hover:bg-canvas"
            ]}
          >
            <span>Send</span>
            <.send_icon />
          </button>
        </div>
      </div>
    </div>
    """
  end

  # --- Right Sidebar (File Preview / Direct Markdown Editor / Daylight Unified Diff) ---

  attr :thread, :map, required: true
  attr :sidebar_mode, :atom, required: true
  attr :sidebar_file, :string, default: nil
  attr :editor_new?, :boolean, default: false
  attr :editor_content, :string, default: ""
  attr :editor_saved_content, :string, default: ""
  attr :editor_revision, :integer, default: 0
  attr :editor_conflict, :atom, default: nil
  attr :diff_data, :map, default: nil
  attr :diff_error, :string, default: nil
  attr :selected_diff_path, :string, default: nil
  attr :spec_ready?, :boolean, default: false
  attr :planner_active?, :boolean, default: false
  attr :primary_cta, :atom, required: true
  attr :run, :map, default: nil
  attr :messages, :list, default: []
  attr :latest_run, :map, default: nil
  attr :run_active?, :boolean, default: false
  attr :now, :any, default: nil
  attr :checkout_info, :map, default: nil
  attr :pane_checkout_info, :map, default: nil
  attr :sidebar_run_id, :integer, default: nil
  attr :pr_form_open, :boolean, default: false
  attr :pr_form_location, :atom, default: :channel
  attr :pr_form, :map, default: %{}
  attr :follow_up_form_open, :boolean, default: false
  attr :follow_up_prompt, :string, default: ""
  attr :drafting_pr_copy?, :boolean, default: false
  attr :utility_model_label, :string, default: "HY4.1 Flash"
  attr :builder_body, :string, default: ""
  attr :builder_mode, :string, default: "steer"
  attr :builder_error, :string, default: nil
  attr :focus_on_open, :boolean, default: false
  attr :spec_files, :list, default: []
  attr :publish_new_note?, :boolean, default: false
  attr :new_note_open?, :boolean, default: false
  attr :new_note_name, :string, default: ""
  attr :new_note_error, :string, default: nil
  attr :design_package, :map, default: nil
  attr :design_preview_screen_id, :string, default: nil
  attr :design_preview_viewport, :string, default: "1280"
  attr :design_brief_open?, :boolean, default: false
  attr :sidebar_verification, :map, default: nil
  attr :verification_drawer_tab, :atom, default: :structured
  attr :verification_plan_json, :string, default: ""
  attr :verification_plan_saved_json, :string, default: ""
  attr :verification_plan_error, :string, default: nil
  attr :shared_trace, :list, default: []
  attr :workspace, :map, default: nil
  attr :shared_doc, :map, default: nil
  attr :verification_active?, :boolean, default: false
  attr :sidebar_message_id, :integer, default: nil
  attr :thread_reply_body, :string, default: ""
  attr :thread_reply_broadcast, :boolean, default: false

  def right_sidebar(assigns) do
    grant =
      FactoryHarnessUi.Sync.DocBridge.grant(
        assigns.workspace,
        assigns.thread,
        assigns.sidebar_file
      )

    assigns =
      assigns
      |> assign(:shared_doc, grant)
      |> assign(
        :document_writable?,
        is_nil(assigns.workspace) or FactoryHarnessUi.Sync.DocBridge.writable?(assigns.workspace)
      )

    ~H"""
    <aside
      id="right-sidebar"
      aria-label={sidebar_aria_label(@sidebar_mode, @sidebar_file)}
      class="right-sidebar flex shrink-0 flex-col border-l border-border bg-white"
    >
      <%= cond do %>
        <% @sidebar_mode in [:design_artifacts, :design_preview] -> %>
          <ThreadTypeComponents.design_artifacts_drawer
            thread={@thread}
            mode={@sidebar_mode}
            design_package={@design_package}
            selected_screen_id={@design_preview_screen_id}
            preview_viewport={@design_preview_viewport}
            design_brief_open?={@design_brief_open?}
            primary_cta={@primary_cta}
          />
        <% Helpers.research_thread?(@thread) and @sidebar_mode in [:file_view, :file_edit, :research_notes] -> %>
          <ThreadTypeComponents.research_notes_drawer
            thread={@thread}
            spec_files={@spec_files}
            messages={@messages}
            mode={if @sidebar_mode == :research_notes, do: :file_view, else: @sidebar_mode}
            filename={@sidebar_file}
            content={@editor_content}
            saved_content={@editor_saved_content}
            new?={@editor_new?}
            shared_doc={@shared_doc}
            writable?={@document_writable?}
            revision={@editor_revision}
            conflict={@editor_conflict}
            publish_new_note?={@publish_new_note?}
            new_note_open?={@new_note_open?}
            new_note_name={@new_note_name}
            new_note_error={@new_note_error}
            primary_cta={@primary_cta}
          />
        <% @sidebar_mode in [:file_view, :file_edit] -> %>
          <.sidebar_file
            filename={@sidebar_file}
            mode={@sidebar_mode}
            content={@editor_content}
            saved_content={@editor_saved_content}
            new?={@editor_new?}
            shared_doc={@shared_doc}
            writable?={@document_writable?}
            revision={@editor_revision}
            conflict={@editor_conflict}
            spec_ready?={@spec_ready? and not @editor_new?}
            planner_active?={@planner_active?}
            primary_cta={@primary_cta}
          />
        <% @sidebar_mode == :diff -> %>
          <.sidebar_diff_view
            thread={@thread}
            diff_data={@diff_data}
            diff_error={@diff_error}
            selected_diff_path={@selected_diff_path}
          />
        <% @sidebar_mode == :verification_plan -> %>
          <VerificationComponents.verification_plan_drawer
            :if={@sidebar_verification}
            verification={@sidebar_verification}
            tab={@verification_drawer_tab}
            plan_json_text={@verification_plan_json}
            plan_saved_json_text={@verification_plan_saved_json}
            plan_error={@verification_plan_error}
            verification_active?={@verification_active?}
            primary_cta={@primary_cta}
          />
        <% @sidebar_mode == :message_thread -> %>
          <.message_thread_pane
            thread={@thread}
            messages={@messages}
            parent_message_id={@sidebar_message_id}
            reply_body={@thread_reply_body}
            reply_broadcast={@thread_reply_broadcast}
          />
        <% @sidebar_mode == :run_thread -> %>
          <RunThreadComponents.run_thread_pane
            :if={@run}
            shared_trace={@shared_trace}
            shared_control={@workspace && @workspace.cloud_role in ["admin", "editor"]}
            thread={@thread}
            run={@run}
            messages={@messages}
            latest_run={@latest_run}
            run_active?={@run_active?}
            planner_active?={@planner_active?}
            now={@now}
            checkout_info={@checkout_info}
            pane_checkout_info={@pane_checkout_info}
            primary_cta={@primary_cta}
            pr_form_open={@pr_form_open}
            pr_form_location={@pr_form_location}
            pr_form={@pr_form}
            follow_up_form_open={@follow_up_form_open}
            follow_up_prompt={@follow_up_prompt}
            drafting_pr_copy?={@drafting_pr_copy?}
            utility_model_label={@utility_model_label}
            builder_body={@builder_body}
            builder_mode={@builder_mode}
            builder_error={@builder_error}
            focus_on_open={@focus_on_open}
          />
        <% true -> %>
      <% end %>
    </aside>
    """
  end

  defp sidebar_aria_label(:file_view, file), do: "Pinned file: #{file}"
  defp sidebar_aria_label(:file_edit, file), do: "Edit file: #{file}"
  defp sidebar_aria_label(:research_notes, _), do: "Research notes drawer"
  defp sidebar_aria_label(:design_artifacts, _), do: "Design artifacts drawer"
  defp sidebar_aria_label(:design_preview, _), do: "Design artifact preview"
  defp sidebar_aria_label(:diff, _), do: "Diff viewer"
  defp sidebar_aria_label(:verification_plan, _), do: "Verification plan drawer"
  defp sidebar_aria_label(:message_thread, _), do: "Message Thread"
  defp sidebar_aria_label(:run_thread, _), do: "Run Thread"

  attr :thread, :map, required: true
  attr :messages, :list, default: []
  attr :parent_message_id, :integer, default: nil
  attr :reply_body, :string, default: ""
  attr :reply_broadcast, :boolean, default: false

  defp message_thread_pane(assigns) do
    parent = Enum.find(assigns.messages, &(&1.id == assigns.parent_message_id))
    replies = Helpers.message_thread_replies(assigns.messages, assigns.parent_message_id)
    {prefix, name} = Helpers.display_thread_parts(assigns.thread)

    assigns =
      assigns
      |> assign(:parent, parent)
      |> assign(:replies, replies)
      |> assign(:channel_label, "##{prefix}#{name}")

    ~H"""
    <section
      id="message-thread-pane"
      aria-label="Message Thread"
      class="flex min-h-0 flex-1 flex-col bg-white"
    >
      <header class="flex h-[52px] shrink-0 items-center justify-between border-b border-border px-4">
        <div class="flex min-w-0 items-center gap-2">
          <h2 class="font-display text-[15px] font-semibold text-ink">Thread</h2>
          <span class="truncate font-mono text-[11.5px] text-muted">{@channel_label}</span>
        </div>
        <button
          type="button"
          phx-click="close_sidebar"
          aria-label="Close thread"
          class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-canvas hover:text-ink"
        >
          <.close_icon />
        </button>
      </header>

      <div class="min-h-0 flex-1 overflow-y-auto px-4 py-3">
        <%= if @parent do %>
          <div class="flex items-start gap-2.5 pb-3">
            <.avatar_badge role={@parent.role} author={@parent.author} />
            <div class="min-w-0 flex-1">
              <div class="flex items-center gap-2">
                <span class="text-[13.5px] font-semibold text-ink">{@parent.author}</span>
                <time class="text-[11px] tabular-nums text-muted">
                  {Helpers.format_time(@parent.inserted_at)}
                </time>
              </div>
              <%= if @parent.deleted_at do %>
                <p class="mt-1 text-[13px] italic text-muted">Message deleted.</p>
              <% else %>
                <div class="mt-0.5 text-[13.5px] leading-[1.5] text-ink-2">
                  <RunThreadComponents.chat_body message={@parent} />
                </div>
              <% end %>
            </div>
          </div>

          <div class="my-2 flex items-center gap-2.5">
            <span class="text-[11px] font-semibold text-muted">
              {length(@replies)} {if length(@replies) == 1, do: "reply", else: "replies"}
            </span>
            <div class="h-px flex-1 bg-border"></div>
          </div>

          <ol :if={@replies != []} id="message-thread-replies" class="space-y-3 py-1">
            <li :for={reply <- @replies} id={"thread-reply-#{reply.id}"} class="group/reply flex items-start gap-2.5">
              <.avatar_badge role={reply.role} author={reply.author} />
              <div class="min-w-0 flex-1">
                <div class="flex items-center gap-2">
                  <span class="text-[13.5px] font-semibold text-ink">{reply.author}</span>
                  <time class="text-[11px] tabular-nums text-muted">
                    {Helpers.format_time(reply.inserted_at)}
                  </time>
                  <.readback :if={reply.kind == "chat"} message={reply} />
                  <button
                    :if={reply.role == "user"}
                    type="button"
                    phx-click="ask_ai_reply"
                    phx-value-id={reply.id}
                    class="ml-auto cursor-pointer rounded px-1.5 py-0.5 text-[11px] font-medium text-pine-fg opacity-0 hover:bg-pine-bg group-hover/reply:opacity-100 focus:opacity-100"
                  >
                    Ask AI
                  </button>
                </div>
                <div class="mt-0.5 text-[13.5px] leading-[1.5] text-ink-2">
                  <RunThreadComponents.chat_body message={reply} />
                </div>
              </div>
            </li>
          </ol>

          <p :if={@replies == [] and is_nil(@parent.deleted_at)} class="py-3 text-[12.5px] text-muted">
            Start a focused thread on this message — teammates and the channel model share full context.
          </p>
        <% else %>
          <p class="py-4 text-[13px] text-muted">This message is no longer available.</p>
        <% end %>
      </div>

      <form
        :if={@parent && is_nil(@parent.deleted_at)}
        id="message-thread-reply-form"
        phx-change="thread_reply_change"
        phx-submit="send_thread_reply"
        class="shrink-0 border-t border-border bg-white p-3"
      >
        <input type="hidden" name="reply[parent_id]" value={@parent.id} />
        <div class="rounded-[10px] border border-border-strong bg-white transition-all focus-within:border-pine focus-within:ring-2 focus-within:ring-pine/15">
          <label for="message-thread-reply-input" class="sr-only">Reply in thread</label>
          <textarea
            id="message-thread-reply-input"
            name="reply[body]"
            rows="2"
            placeholder="Reply in thread… (@ tag model or teammate)"
            class="block w-full resize-none border-0 bg-transparent px-3 pt-2.5 pb-1.5 text-[13px] leading-[1.45] text-ink placeholder:text-muted/80 outline-none"
          >{@reply_body}</textarea>
          <div class="flex h-9 items-center justify-between gap-2 border-t border-border/70 px-2.5">
            <label class="inline-flex cursor-pointer items-center gap-1.5 text-[11.5px] text-muted">
              <input
                type="checkbox"
                name="reply[broadcast]"
                value="true"
                checked={@reply_broadcast}
                class="h-3.5 w-3.5 rounded border-border-strong accent-pine"
              />
              <span>Also send to {@channel_label}</span>
            </label>
            <button
              type="submit"
              phx-disable-with="Posting…"
              class="inline-flex h-7 cursor-pointer items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-canvas disabled:cursor-wait disabled:opacity-60"
            >
              Reply
            </button>
          </div>
        </div>
      </form>
    </section>
    """
  end

  defp smile_plus_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.5"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M13.5 8.6A5.6 5.6 0 1 1 7.4 2.5" />
      <path d="M5.6 9.5a2.8 2.8 0 0 0 4.5 0" />
      <circle cx="6" cy="6.8" r="0.6" fill="currentColor" />
      <circle cx="9.7" cy="6.8" r="0.6" fill="currentColor" />
      <path d="M12.2 2v3.6M10.4 3.8H14" />
    </svg>
    """
  end

  defp thread_reply_icon(assigns) do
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
      <path d="M2.8 4.2A1.7 1.7 0 0 1 4.5 2.5h7A1.7 1.7 0 0 1 13.2 4.2v5.3a1.7 1.7 0 0 1-1.7 1.7H6.6L3.4 13.5v-2.3H4.5a1.7 1.7 0 0 1-1.7-1.7Z" />
    </svg>
    """
  end

  defp sidebar_file(assigns) do
    dirty? = assigns.writable? and (assigns.new? or assigns.content != assigns.saved_content)
    lines = Helpers.line_count(assigns.content)
    placeholder = if assigns.filename == "spec.md", do: "Write the spec…", else: "Start writing…"

    conflict_message =
      case assigns.conflict do
        :new -> "#{assigns.filename} was created on disk before you saved."
        :opened -> "#{assigns.filename} changed on disk after you opened it."
        _ -> nil
      end

    assigns =
      assigns
      |> assign(:dirty?, dirty?)
      |> assign(:mode, if(assigns.writable?, do: assigns.mode, else: :file_view))
      |> assign(:lines, lines)
      |> assign(:placeholder, placeholder)
      |> assign(:conflict_message, conflict_message)

    ~H"""
    <div class="flex min-h-0 flex-1 flex-col">
      <!-- Row 1: Seam-aligned 52px header matching main thread header & sidebar -->
      <header class="flex h-[52px] shrink-0 items-center justify-between gap-2 border-b border-border px-4">
        <div class="flex min-w-0 items-center gap-2">
          <span class="shrink-0 text-pine-fg"><.file_icon /></span>
          <h2 class="truncate font-mono text-[14px] font-semibold text-ink">{@filename}</h2>
          <span
            id="sidebar-file-save-state"
            class={[
              "shrink-0 rounded-pill px-2 py-0.5 text-[11px] font-semibold",
              @dirty? && "bg-caution-bg text-caution-fg",
              !@dirty? && "bg-pine-bg/70 text-pine-fg"
            ]}
          >
            {if @dirty?, do: "Unsaved changes", else: "Saved"}
          </span>
        </div>
        <div class="flex shrink-0 items-center gap-1.5">
          <button
            :if={
              @mode == :file_view and @filename == "spec.md" and @spec_ready? and
                not @planner_active? and not @dirty?
            }
            type="button"
            phx-click="run_spec"
            phx-disable-with="Starting…"
            class={[
              "inline-flex h-8 cursor-pointer items-center whitespace-nowrap rounded-control px-3 text-[12.5px] font-semibold disabled:cursor-wait disabled:opacity-60",
              @primary_cta == :sidebar_run_spec && "bg-cta text-white hover:bg-cta-hover",
              @primary_cta != :sidebar_run_spec &&
                "border border-border-strong bg-white text-ink hover:bg-surface"
            ]}
          >
            Run spec
          </button>
          <button
            type="button"
            phx-click="close_sidebar"
            aria-label={if @mode == :file_view, do: "Close sidebar", else: "Close editor"}
            class="flex h-7 w-7 shrink-0 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-canvas hover:text-ink"
          >
            <.close_icon />
          </button>
        </div>
      </header>

      <!-- Row 2: Seam-aligned 40px sub-bar matching main channel bookmarks bar -->
      <div class="flex h-[40px] shrink-0 items-center justify-between border-b border-border bg-canvas/55 px-4 text-[12.5px]">
        <div role="tablist" aria-label="File view mode" class="flex h-full items-center gap-4">
          <button
            type="button"
            role="tab"
            aria-selected={to_string(@mode == :file_view)}
            phx-click="switch_to_preview"
            class={[
              "flex h-full cursor-pointer items-center border-b-2 transition-colors",
              @mode == :file_view && "border-pine font-semibold text-pine-fg",
              @mode != :file_view && "border-transparent font-medium text-muted hover:text-ink"
            ]}
          >
            Document
          </button>
          <button
            :if={@writable?}
            type="button"
            role="tab"
            aria-selected={to_string(@mode == :file_edit)}
            phx-click="switch_to_edit"
            class={[
              "flex h-full cursor-pointer items-center border-b-2 transition-colors",
              @mode == :file_edit && "border-pine font-semibold text-pine-fg",
              @mode != :file_edit && "border-transparent font-medium text-muted hover:text-ink"
            ]}
          >
            Edit Markdown
          </button>
        </div>
        <span class="font-mono text-[11.5px] text-muted">{@lines} {if @lines == 1,
          do: "line",
          else: "lines"}</span>
      </div>

      <!-- Square left-accent disk conflict alert (single border -> no rounded-*) -->
      <div
        :if={@writable? and @conflict}
        id="file-conflict-banner"
        role="alert"
        class="shrink-0 space-y-2 border-b border-border border-l-[3px] border-l-waypoint bg-caution-bg/70 px-4 py-2.5 text-[12.5px] text-caution-fg"
      >
        <p class="font-semibold">{@conflict_message}</p>
        <div class="flex flex-wrap items-center gap-2">
          <button
            type="button"
            phx-click="load_disk_file"
            phx-disable-with="Loading…"
            class="inline-flex h-7 cursor-pointer items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-canvas disabled:cursor-wait disabled:opacity-60"
          >
            Load disk version
          </button>
          <button
            type="button"
            phx-click="overwrite_file"
            phx-disable-with="Overwriting…"
            class="inline-flex h-7 cursor-pointer items-center rounded-control border border-caution-border bg-white/80 px-2.5 text-[12px] font-semibold text-caution-fg hover:bg-white disabled:cursor-wait disabled:opacity-60"
          >
            Overwrite file
          </button>
        </div>
      </div>

      <%= if @mode == :file_view do %>
        <div class="min-h-0 flex-1 overflow-y-auto">
          <div
            id="markdown-document-editor"
            phx-hook="MarkdownEditor"
            phx-update="ignore"
            data-writable={to_string(@writable?)}
            data-sync-topic={@shared_doc && @shared_doc.topic}
            data-sync-ticket={@shared_doc && @shared_doc.token}
            data-revision={@revision}
            data-content={Jason.encode!(@content)}
            data-filename={@filename}
            data-placeholder={@placeholder}
            class="markdown-document min-h-full px-5 pb-8 pt-4 text-[14px] leading-[1.55] text-ink-2"
          >
            <div id="markdown-document-fallback">
              <p class="text-[13.5px] font-medium text-caution-fg">
                The document editor could not load.{if @writable?, do: " Use Edit Markdown."}
              </p>
              <pre class="mt-3 whitespace-pre-wrap font-mono text-[13px] leading-[1.55] text-ink">{@content}</pre>
            </div>
          </div>
        </div>
      <% else %>
        <form
          id="spec-file-editor-form"
          phx-change="editor_change"
          phx-submit="save_file"
          class="flex min-h-0 flex-1 flex-col bg-white"
        >
          <label for="spec-file-editor-textarea" class="sr-only">
            Edit {@filename} Markdown content
          </label>
          <div class="flex min-h-0 flex-1 overflow-y-auto">
            <div
              aria-hidden="true"
              class="w-9 shrink-0 select-none border-r border-border bg-canvas py-3 pr-2 text-right font-mono text-[12px] leading-[1.55] text-sublabel"
            >
              <div :for={n <- 1..max(@lines, 1)}>{n}</div>
            </div>
            <textarea
              id="spec-file-editor-textarea"
              name="file[content]"
              spellcheck="false"
              class="min-h-full w-full flex-1 resize-none bg-white px-3.5 py-3 font-mono text-[12.5px] leading-[1.55] text-ink outline-none"
            >{Phoenix.HTML.Form.normalize_value("textarea", @content)}</textarea>
          </div>
        </form>
      <% end %>

      <!-- Sticky bottom Save footer appears only when dirty — keeps 52px header uncluttered -->
      <footer
        :if={@dirty?}
        id="sidebar-file-save-footer"
        class="flex shrink-0 items-center justify-between gap-2 border-t border-border bg-canvas px-4 py-2.5"
      >
        <span class="truncate text-[12px] text-muted">
          Saves directly to <code class="font-mono text-ink">{@filename}</code>
        </span>
        <div class="flex shrink-0 items-center gap-1.5">
          <button
            type="button"
            phx-click="discard_file_edits"
            class="inline-flex h-8 cursor-pointer items-center whitespace-nowrap rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-medium text-ink-2 hover:bg-canvas"
          >
            Discard
          </button>
          <button
            :if={@mode == :file_view}
            type="button"
            phx-click="save_file"
            phx-disable-with="Saving…"
            data-markdown-save="true"
            class={[
              "inline-flex h-8 cursor-pointer items-center whitespace-nowrap rounded-control px-3.5 text-[12.5px] font-semibold disabled:cursor-wait disabled:opacity-60",
              @primary_cta == :sidebar_save_file && "bg-cta text-white hover:bg-cta-hover",
              @primary_cta != :sidebar_save_file &&
                "border border-border-strong bg-white text-ink hover:bg-surface"
            ]}
          >
            Save changes
          </button>
          <button
            :if={@mode == :file_edit}
            type="submit"
            form="spec-file-editor-form"
            phx-disable-with="Saving…"
            class={[
              "inline-flex h-8 cursor-pointer items-center whitespace-nowrap rounded-control px-3.5 text-[12.5px] font-semibold disabled:cursor-wait disabled:opacity-60",
              @primary_cta == :sidebar_save_file && "bg-cta text-white hover:bg-cta-hover",
              @primary_cta != :sidebar_save_file &&
                "border border-border-strong bg-white text-ink hover:bg-surface"
            ]}
          >
            Save changes
          </button>
        </div>
      </footer>
    </div>
    """
  end

  defp sidebar_diff_view(assigns) do
    sections =
      if assigns.diff_data && is_binary(assigns.diff_data.raw) do
        Helpers.parse_unified_diff(assigns.diff_data.raw)
      else
        []
      end

    visible_sections =
      if assigns.selected_diff_path do
        case Enum.filter(sections, &(&1.path == assigns.selected_diff_path)) do
          [] -> sections
          matched -> matched
        end
      else
        sections
      end

    total_add =
      if assigns.diff_data,
        do: Enum.reduce(assigns.diff_data.files, 0, &(&1.additions + &2)),
        else: 0

    total_del =
      if assigns.diff_data,
        do: Enum.reduce(assigns.diff_data.files, 0, &(&1.deletions + &2)),
        else: 0

    assigns =
      assigns
      |> assign(:sections, sections)
      |> assign(:visible_sections, visible_sections)
      |> assign(:total_add, total_add)
      |> assign(:total_del, total_del)

    ~H"""
    <header class="flex h-[52px] shrink-0 items-center justify-between gap-2 border-b border-border px-4">
      <div class="flex min-w-0 items-center gap-2">
        <h2 class="truncate font-display text-[15px] font-semibold text-ink">Changes</h2>
        <span :if={@diff_data} class="shrink-0 font-mono text-[11.5px] text-muted">
          {length(@diff_data.files)} {if length(@diff_data.files) == 1, do: "file", else: "files"} ·
          <span class="text-pine-fg">+{@total_add}</span>
          <span class="ml-1 text-error-fg">−{@total_del}</span>
        </span>
      </div>
      <button
        type="button"
        phx-click="close_sidebar"
        aria-label="Close sidebar"
        class="flex h-7 w-7 shrink-0 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-canvas hover:text-ink"
      >
        <.close_icon />
      </button>
    </header>

    <div
      :if={@diff_data && length(@diff_data.files) > 1}
      class="flex h-[40px] shrink-0 items-center gap-1 overflow-x-auto border-b border-border bg-canvas/55 px-4 text-[12px]"
    >
      <button
        type="button"
        phx-click="select_diff_file"
        phx-value-path=""
        class={[
          "h-7 shrink-0 cursor-pointer rounded-control px-2.5 font-mono font-medium transition-colors",
          is_nil(@selected_diff_path) && "bg-pine-bg font-semibold text-pine-fg",
          not is_nil(@selected_diff_path) && "text-ink-2 hover:bg-surface"
        ]}
      >
        All files
      </button>
      <button
        :for={f <- @diff_data.files}
        type="button"
        phx-click="select_diff_file"
        phx-value-path={f.path}
        class={[
          "h-7 shrink-0 cursor-pointer rounded-control px-2.5 font-mono font-medium transition-colors",
          @selected_diff_path == f.path && "bg-pine-bg font-semibold text-pine-fg",
          @selected_diff_path != f.path && "text-ink-2 hover:bg-surface"
        ]}
      >
        {Path.basename(f.path)}
      </button>
    </div>

    <div class="min-h-0 flex-1 overflow-y-auto">
      <%= cond do %>
        <% @diff_error -> %>
          <div class="p-6">
            <div class="rounded-control border border-border bg-canvas p-4 text-[13.5px] text-muted">
              {@diff_error}
            </div>
          </div>
        <% @visible_sections == [] -> %>
          <div class="p-6 text-[13.5px] text-muted">
            No file changes recorded for this run yet.
          </div>
        <% true -> %>
          <section :for={sec <- @visible_sections} class="border-b border-border">
            <h3 class="flex h-10 items-center gap-2 border-b border-border bg-surface pl-6 pr-4 font-mono text-[12.5px] font-medium">
              <span class="shrink-0 whitespace-nowrap rounded-badge bg-white px-1.5 py-0.5 text-[11.5px] text-muted">
                {Helpers.repo_basename(@thread.repo_path)}
              </span>
              <span class="truncate text-ink">{sec.path}</span>
              <span class="ml-auto shrink-0 font-normal">
                <span class="text-pine-fg">+{sec.additions}</span>
                <span class="ml-1 text-error-fg">−{sec.deletions}</span>
              </span>
            </h3>
            <div class="overflow-x-auto bg-white py-2 font-mono text-[13px] leading-[1.55]">
              <div class="min-w-max">
                <div
                  :for={line <- sec.lines}
                  class={[
                    "flex",
                    line.kind == :add && "bg-pine-bg",
                    line.kind == :del && "bg-error-bg",
                    line.kind == :hunk && "bg-surface text-pine-fg"
                  ]}
                >
                  <span class="w-9 shrink-0 select-none pr-2 text-right text-sublabel">
                    {line.line_no}
                  </span>
                  <span
                    class={[
                      "w-4 shrink-0 font-semibold",
                      line.kind == :add && "text-pine-fg",
                      line.kind == :del && "text-error-fg"
                    ]}
                    aria-hidden="true"
                  >
                    {line.prefix}
                  </span>
                  <code class="whitespace-pre pr-4 text-ink">{line.text}</code>
                </div>
              </div>
            </div>
          </section>
      <% end %>
    </div>
    """
  end

  # --- Create Workspace Modal (triggered by `+` on workspace rail) ---

  attr :workspace_form, :map, required: true
  attr :workspace_error, :string, default: nil
  attr :primary_cta, :atom, required: true

  def create_workspace_modal(assigns) do
    ~H"""
    <div
      id="create-workspace-modal"
      role="dialog"
      aria-modal="true"
      aria-labelledby="create-workspace-modal-title"
      class="fixed inset-0 z-40 flex items-center justify-center bg-ink/35 px-4 backdrop-blur-[2px]"
    >
      <div class="w-full max-w-[480px] overflow-hidden rounded-[14px] border border-border-strong bg-white shadow-[0_20px_50px_rgba(19,32,48,0.18)]">
        <div class="flex h-[52px] items-center justify-between border-b border-border px-5">
          <h2 id="create-workspace-modal-title" class="font-display text-[16px] font-semibold text-ink">
            Create workspace
          </h2>
          <button
            type="button"
            phx-click="close_workspace_modal"
            aria-label="Close modal"
            class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-canvas hover:text-ink"
          >
            <.close_icon />
          </button>
        </div>

        <form id="modal-workspace-form" phx-submit="create_workspace" class="space-y-4 p-5">
          <div
            :if={@workspace_error}
            role="alert"
            class="border-l-[3px] border-error-fg bg-error-bg px-3.5 py-2 text-[13px] font-medium text-error-fg"
          >
            {@workspace_error}
          </div>

          <div>
            <label for="modal-ws-name" class="block text-[13px] font-semibold text-ink">
              Workspace name
            </label>
            <input
              id="modal-ws-name"
              name="workspace[name]"
              type="text"
              required
              value={@workspace_form["name"]}
              placeholder="e.g. Harbor Billing"
              class="mt-1.5 h-9 w-full rounded-control border border-input-border bg-white px-3 text-[13.5px] text-ink placeholder:text-sublabel transition-shadow focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
            />
          </div>

          <div>
            <label for="modal-ws-repo" class="block text-[13px] font-semibold text-ink">
              Local Git repository path
            </label>
            <input
              id="modal-ws-repo"
              name="workspace[repo_path]"
              type="text"
              required
              value={@workspace_form["repo_path"]}
              placeholder="~/code/your-repository"
              class="mt-1.5 h-9 w-full rounded-control border border-input-border bg-white px-3 font-mono text-[13px] text-ink placeholder:text-sublabel transition-shadow focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
            />
            <p class="mt-1 text-[12px] text-muted">
              Separate multiple repository paths with commas.
            </p>
          </div>

          <div class="flex items-center justify-end gap-2 border-t border-border pt-4">
            <button
              type="button"
              phx-click="close_workspace_modal"
              class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3.5 text-[13px] font-medium text-ink-2 hover:bg-canvas"
            >
              Cancel
            </button>
            <button
              type="submit"
              phx-disable-with="Creating…"
              class={[
                "inline-flex h-8 cursor-pointer items-center rounded-control px-4 text-[13px] font-semibold disabled:cursor-wait disabled:opacity-60",
                @primary_cta == :modal_create_workspace && "bg-cta text-white hover:bg-cta-hover",
                @primary_cta != :modal_create_workspace &&
                  "border border-border-strong bg-white text-ink hover:bg-surface"
              ]}
            >
              Create workspace
            </button>
          </div>
        </form>
      </div>
    </div>
    """
  end

  attr :filename, :string, required: true

  def discard_confirmation(assigns) do
    ~H"""
    <div
      id="discard-confirmation"
      role="alertdialog"
      aria-modal="true"
      aria-labelledby="discard-confirmation-title"
      phx-hook="DiscardDialog"
      class="fixed inset-0 z-50 flex items-center justify-center bg-ink/35 px-4 backdrop-blur-[2px]"
    >
      <div class="w-full max-w-[420px] overflow-hidden rounded-[14px] border border-border-strong bg-white shadow-[0_20px_50px_rgba(19,32,48,0.18)]">
        <div class="px-5 pt-5 pb-4">
          <h2 id="discard-confirmation-title" class="font-display text-[16px] font-semibold text-ink">
            Discard unsaved changes to {@filename}?
          </h2>
          <p class="mt-1.5 text-[13.5px] leading-[1.5] text-ink-2">
            Your local edits have not been written to disk yet and cannot be undone once discarded.
          </p>
        </div>
        <div class="flex flex-wrap items-center justify-end gap-2 border-t border-border bg-canvas/60 px-5 py-3">
          <button
            id="discard-cancel"
            type="button"
            phx-click="cancel_discard"
            class="inline-flex h-8 cursor-pointer items-center whitespace-nowrap rounded-control border border-border-strong bg-white px-3.5 text-[13px] font-semibold text-ink hover:bg-canvas"
          >
            Keep editing
          </button>
          <button
            id="discard-confirm"
            type="button"
            phx-click="confirm_discard"
            phx-disable-with="Discarding…"
            class="inline-flex h-8 cursor-pointer items-center whitespace-nowrap rounded-control border border-error-border bg-error-bg px-3.5 text-[13px] font-semibold text-error-fg transition-colors hover:bg-error-fg hover:text-white disabled:cursor-wait disabled:opacity-60"
          >
            Discard changes
          </button>
        </div>
      </div>
    </div>
    """
  end

  # --- Accounts & Local Credentials View (33 & 35) ---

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
  attr :cloud_busy, :boolean, default: false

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
            |> Map.put(:catalog_entry, entry)
            |> Map.put(:catalog_status, Helpers.catalog_status_text(entry))
        end
      end)
      |> Enum.reject(&is_nil/1)

    assigns = assign(assigns, :cli_list, cli_list)

    ~H"""
    <header class="shrink-0 border-b border-border bg-white">
      <div class="flex h-14 items-center justify-between gap-4 px-6">
        <h1 class="text-[17.5px] font-semibold leading-tight text-ink">
          Accounts &amp; credentials
        </h1>
        <div class="flex shrink-0 items-center gap-2">
          <button
            type="button"
            phx-click="rescan_accounts"
            class="inline-flex h-8 items-center gap-1.5 rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink hover:bg-surface"
          >
            <.rescan_icon /> Rescan
          </button>
          <button
            type="button"
            phx-click="close_accounts"
            class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink hover:bg-surface"
          >
            {@back_label}
          </button>
        </div>
      </div>
    </header>

    <div class="min-h-0 flex-1 overflow-y-auto px-6 py-7">
      <div class="mx-auto max-w-[760px] space-y-8">
        <FactoryHarnessUiWeb.ThreadLive.SharedComponents.account
          account={@cloud_account}
          workspaces={@cloud_workspaces}
          busy={@cloud_busy}
        />
        <.live_component
          :if={
            @cloud_account &&
              Enum.any?(@cloud_account["orgs"] || [], &(&1["runner_images_enabled"] == true))
          }
          module={FactoryHarnessUiWeb.ThreadLive.RunnerImagesComponent}
          id="pathguided-runner-images"
          account={@cloud_account}
          workspaces={@cloud_workspaces}
        />
        <%!-- GitHub Identity --%>
        <section aria-labelledby="accounts-github-heading">
          <h2 id="accounts-github-heading" class="text-[15px] font-semibold text-ink">
            GitHub identity
          </h2>
          <p class="mt-0.5 text-[13.5px] text-muted">
            Detected automatically from your local GitHub CLI session for opening pull requests.
          </p>
          <div class="mt-3 rounded-panel border border-border-strong bg-white px-4 py-3 text-[14px]">
            <%= if @github_user.authenticated and @github_user.login do %>
              <div class="flex flex-wrap items-center justify-between gap-3">
                <div class="min-w-0">
                  <p class="flex items-center gap-2 font-semibold text-ink">
                    <.github_icon />
                    <span>@{@github_user.login}</span>
                    <span class="rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[12px] font-normal text-ink-2">
                      local gh
                    </span>
                  </p>
                  <p class="mt-0.5 text-[13px] text-muted">
                    Ready to push branches and open pull requests from any thread.
                  </p>
                </div>
                <span class="inline-flex shrink-0 items-center gap-1 rounded-badge bg-pine-bg px-2 py-0.5 text-[12px] font-medium text-pine-fg">
                  <.check_icon /> Connected
                </span>
              </div>
            <% else %>
              <div class="flex flex-wrap items-center justify-between gap-3">
                <div class="min-w-0">
                  <p class="font-semibold text-ink">Local mode</p>
                  <p class="mt-0.5 text-[13px] text-muted">
                    GitHub CLI is not signed in. Run
                    <code class="rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[12px] text-ink">
                      gh auth login
                    </code>
                    in your terminal to open pull requests directly.
                  </p>
                </div>
                <span class="shrink-0 text-[13px] text-muted">Not signed in</span>
              </div>
            <% end %>
          </div>
        </section>

        <%!-- Planning CLIs --%>
        <section aria-labelledby="accounts-clis-heading">
          <div class="flex items-center justify-between gap-4">
            <div>
              <h2 id="accounts-clis-heading" class="text-[15px] font-semibold text-ink">
                Planning CLIs (local subscriptions)
              </h2>
              <p class="mt-0.5 text-[13.5px] text-muted">
                Invoked locally when thread messages draft or revise pinned spec files.
              </p>
            </div>
            <button
              type="button"
              phx-click="rescan_accounts"
              class="inline-flex h-8 shrink-0 items-center gap-1.5 rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink hover:bg-surface"
            >
              <.rescan_icon /> Rescan CLIs
            </button>
          </div>

          <ul class="mt-3 divide-y divide-border rounded-panel border border-border-strong bg-white text-[14px]">
            <li
              :for={cli <- @cli_list}
              class="flex items-center justify-between gap-4 px-4 py-2.5"
            >
              <div class="min-w-0">
                <b class="font-semibold text-ink">{cli.name}</b>
                <code class="ml-1.5 font-mono text-[12px] text-muted">
                  {cli.path || cli.command}
                </code>
                <div :if={cli.installed} class="mt-0.5 text-[12.5px] text-muted">
                  {cli.catalog_status}
                </div>
              </div>
              <%= if cli.installed do %>
                <span class="inline-flex shrink-0 items-center gap-1 rounded-badge bg-pine-bg px-2 py-0.5 text-[12px] font-medium text-pine-fg">
                  <.check_icon /> Connected
                </span>
              <% else %>
                <span class="shrink-0 text-[13px] text-muted">Not installed</span>
              <% end %>
            </li>
          </ul>
        </section>

        <%!-- Implementation & Review Accounts --%>
        <section aria-labelledby="accounts-providers-heading">
          <h2 id="accounts-providers-heading" class="text-[15px] font-semibold text-ink">
            Implementation &amp; review accounts
          </h2>
          <p class="mt-0.5 text-[13.5px] text-muted">
            Automatically detects keys from Pi settings (<code class="font-mono text-[12px]">~/.pi/agent/</code>) and local environment. Keys saved here go to {@storage_description} — never SQLite, and never shown in full again.
          </p>

          <ul class="mt-3 divide-y divide-border rounded-panel border border-border-strong bg-white text-[14px]">
            <li :for={cred <- @credential_statuses} id={"credential-row-#{cred.provider}"}>
              <div class="flex flex-wrap items-center justify-between gap-4 px-4 py-3">
                <div class="min-w-0 flex-1">
                  <div class="flex flex-wrap items-center gap-2">
                    <b class="font-semibold text-ink">{cred.name}</b>
                    <span
                      :if={cred.provider == :openrouter}
                      class="rounded-badge bg-pine-bg px-1.5 py-0.5 text-[11px] font-medium text-pine-fg"
                    >
                      Primary gateway
                    </span>
                    <span
                      :if={cred.provider == :opencode_go}
                      class="rounded-badge bg-surface px-1.5 py-0.5 text-[11px] font-medium text-ink-2"
                    >
                      Low-cost gateway
                    </span>
                    <%= if cred.connected do %>
                      <span class="inline-flex items-center gap-1 rounded-badge bg-pine-bg px-2 py-0.5 text-[12px] font-medium text-pine-fg">
                        <.check_icon /> Connected
                      </span>
                      <span class="rounded-badge bg-surface px-2 py-0.5 font-mono text-[12px] text-ink-2">
                        {cred.source_label}
                      </span>
                    <% else %>
                      <span class="text-[13px] text-muted">Not connected</span>
                    <% end %>
                  </div>

                  <p class="mt-1 text-[13px] text-muted">
                    <%= if cred.connected do %>
                      Key ending in
                      <code class="font-mono text-[12.5px] font-medium text-ink">{cred.masked}</code>
                      <%= if cred.stored_in_app do %>
                        · Saved in {@storage_description}
                      <% else %>
                        · Auto-discovered locally (no manual entry needed)
                      <% end %>
                    <% else %>
                      Optional — save a key to {@storage_description} or configure Pi settings.
                    <% end %>
                  </p>
                </div>

                <div class="flex shrink-0 items-center gap-2">
                  <%= if @editing_credential_provider == cred.provider do %>
                    <button
                      type="button"
                      phx-click="cancel_edit_credential"
                      class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink hover:bg-surface"
                    >
                      Cancel
                    </button>
                  <% else %>
                    <%= if cred.connected do %>
                      <button
                        type="button"
                        phx-click="edit_credential"
                        phx-value-provider={cred.provider}
                        class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink hover:bg-surface"
                      >
                        Replace key
                      </button>
                      <button
                        :if={cred.stored_in_app}
                        type="button"
                        phx-click="delete_credential"
                        phx-value-provider={cred.provider}
                        class="inline-flex h-8 items-center rounded-control px-2.5 text-[13px] font-medium text-error-fg hover:bg-error-bg"
                      >
                        Remove saved key
                      </button>
                    <% else %>
                      <button
                        type="button"
                        phx-click="edit_credential"
                        phx-value-provider={cred.provider}
                        class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink hover:bg-surface"
                      >
                        Connect {cred.name}
                      </button>
                    <% end %>
                  <% end %>
                </div>
              </div>

              <form
                :if={@editing_credential_provider == cred.provider}
                id={"credential-form-#{cred.provider}"}
                phx-submit="save_credential"
                class="space-y-3 border-t border-border bg-canvas px-4 py-3.5"
              >
                <input type="hidden" name="credential[provider]" value={cred.provider} />

                <div
                  :if={@credential_error}
                  role="alert"
                  class="rounded-control border border-error-border bg-error-bg px-3 py-2 text-[13px] font-medium text-error-fg"
                >
                  {@credential_error}
                </div>

                <div>
                  <label
                    for={"credential-secret-#{cred.provider}"}
                    class="block text-[13px] font-semibold text-ink"
                  >
                    {cred.name} API key
                  </label>
                  <input
                    id={"credential-secret-#{cred.provider}"}
                    name="credential[secret]"
                    type="password"
                    autocomplete="off"
                    required
                    placeholder={"Paste your #{cred.name} API key"}
                    class="mt-1 h-10 w-full rounded-control border border-input-border bg-white px-3 font-mono text-[13.5px] text-ink placeholder:text-sublabel focus:border-pine focus:outline-none"
                  />
                  <p class="mt-1 text-[12.5px] text-muted">
                    Saved directly to {@storage_description}. Never stored in SQLite or displayed in full after saving.
                  </p>
                </div>

                <div class="flex items-center gap-2">
                  <button
                    type="submit"
                    class={[
                      "inline-flex h-9 items-center rounded-control px-4 text-[13.5px] font-semibold",
                      @primary_cta == :save_credential && "bg-cta text-white hover:bg-cta-hover",
                      @primary_cta != :save_credential &&
                        "border border-border-strong bg-white text-ink hover:bg-surface"
                    ]}
                  >
                    Save key
                  </button>
                  <button
                    type="button"
                    phx-click="cancel_edit_credential"
                    class="inline-flex h-9 items-center rounded-control border border-border-strong bg-white px-3.5 text-[13.5px] font-semibold text-ink hover:bg-surface"
                  >
                    Cancel
                  </button>
                </div>
              </form>
            </li>
          </ul>
        </section>
      </div>
    </div>
    """
  end
end
