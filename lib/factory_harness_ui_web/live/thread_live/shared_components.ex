defmodule FactoryHarnessUiWeb.ThreadLive.SharedComponents do
  @moduledoc false
  use FactoryHarnessUiWeb, :html

  attr :account, :map, default: nil
  attr :workspaces, :list, default: []
  attr :busy, :boolean, default: false

  def account(assigns) do
    linked = MapSet.new(assigns.workspaces, & &1.cloud_workspace_id)

    available =
      Enum.reject((assigns.account || %{})["workspaces"] || [], &MapSet.member?(linked, &1["id"]))

    assigns = assign(assigns, :available_workspaces, available)

    ~H"""
    <section aria-labelledby="pathguided-account-heading" class="space-y-3">
      <div class="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h2 id="pathguided-account-heading" class="text-[15px] font-semibold text-ink">
            PathGuided account
          </h2>
          <p :if={@account} class="mt-1 text-sm text-muted">{@account["user"]["name"]}</p>
        </div>
        <form :if={is_nil(@account)} action={~p"/auth/pathguided"} method="post">
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <button
            type="submit"
            class="min-h-11 rounded-control border border-border-strong px-3 text-sm font-semibold hover:bg-surface"
          >
            Sign in
          </button>
        </form>
        <div :if={@account} class="flex flex-wrap gap-2">
          <button
            type="button"
            phx-click="refresh_pathguided"
            disabled={@busy}
            class="min-h-11 rounded-control border border-border-strong px-3 text-sm font-semibold hover:bg-surface"
          >
            Refresh workspaces
          </button>
          <button
            type="button"
            phx-click="sign_out_pathguided"
            disabled={@busy}
            class="min-h-11 rounded-control border border-border-strong px-3 text-sm font-semibold hover:bg-surface"
          >
            Sign out
          </button>
        </div>
      </div>
      <ul :if={@account && @account["orgs"] != []} class="space-y-1 text-sm">
        <li :for={org <- @account["orgs"]} class="flex flex-wrap items-baseline gap-2">
          <span class="font-medium text-ink">{org["name"]}</span>
          <span class="text-muted">{if org["subscription_status"] == "active",
            do: "Active subscription",
            else: "Subscription inactive"}</span>
        </li>
      </ul>
      <p :if={@account && @account["workspaces"] == []} class="text-sm text-muted">
        No shared workspaces are available for this account.
      </p>
      <form
        :if={
          @account && @available_workspaces != [] &&
            Enum.any?(@workspaces, &(&1.sync_mode == "local"))
        }
        phx-submit="link_cloud_workspace"
        class="max-w-xl space-y-3 rounded-control border border-border p-4"
      >
        <div>
          <label for="local-cloud-workspace" class="block text-sm font-medium text-ink">Local workspace</label>
          <select
            id="local-cloud-workspace"
            name="local_id"
            required
            class="mt-1 min-h-11 w-full rounded-control border border-border-strong px-2 text-sm"
          >
            <option value="">Select a local workspace</option>
            <option
              :for={workspace <- Enum.filter(@workspaces, &(&1.sync_mode == "local"))}
              value={workspace.id}
            >
              {workspace.name}
            </option>
          </select>
        </div>
        <div>
          <label for="shared-cloud-workspace" class="block text-sm font-medium text-ink">PathGuided workspace</label>
          <select
            id="shared-cloud-workspace"
            name="cloud_id"
            required
            class="mt-1 min-h-11 w-full rounded-control border border-border-strong px-2 text-sm"
          >
            <option value="">Select a shared workspace</option>
            <option :for={workspace <- @available_workspaces} value={workspace["id"]}>
              {workspace["name"]}
            </option>
          </select>
        </div>
        <p class="text-sm text-muted">
          Linking shares this workspace’s existing threads and messages. Match each shared repository to a local checkout by Git origin.
        </p>
        <button
          type="submit"
          class="min-h-11 rounded-control bg-pine px-3 text-sm font-semibold text-white hover:bg-pine-hover"
        >
          Link workspace
        </button>
      </form>
    </section>
    """
  end

  attr :people, :list, default: []
  attr :status, :atom, default: :syncing
  attr :queued, :integer, default: 0
  attr :policy, :map, default: %{}

  def workspace_status(assigns) do
    ~H"""
    <div class="flex flex-wrap items-center justify-between gap-x-4 gap-y-1 border-b border-border px-6 py-1.5 text-xs text-muted">
      <div :if={@people != []} class="flex items-center gap-2">
        <ul class="flex -space-x-1" aria-label="Teammates viewing this thread">
          <li
            :for={person <- Enum.take(@people, 5)}
            title={person["name"]}
            class="flex size-6 items-center justify-center rounded-full border border-white bg-pine-bg font-semibold text-pine-fg"
          >
            {person["name"] |> String.first() |> String.upcase()}
          </li>
        </ul>
        <span>{Enum.map_join(@people, ", ", & &1["name"])} viewing</span>
      </div>
      <div class="ml-auto flex flex-wrap items-center gap-3">
        <span :if={@policy["zdr_only"]}>Zero data retention</span>
        <span :if={@policy["us_only"]}>US only</span>
        <span role="status">{status_label(@status, @queued)}</span>
      </div>
    </div>
    """
  end

  attr :message, :map, required: true
  attr :reactions, :list, default: []
  attr :can_write, :boolean, default: true
  attr :user_id, :string, default: nil
  attr :linked?, :boolean, default: false
  attr :picker_open?, :boolean, default: false

  def reactions(assigns) do
    effective_user_id = assigns.user_id || "local"
    emojis = FactoryHarnessUi.Sync.Events.emojis()

    grouped =
      assigns.reactions
      |> Enum.group_by(& &1.emoji)
      |> Enum.map(fn {emoji, entries} ->
        %{
          emoji: emoji,
          entries: entries,
          count: length(entries),
          active?: Enum.any?(entries, &(&1.actor_user_id == effective_user_id))
        }
      end)
      |> Enum.sort_by(& &1.emoji)

    assigns =
      assigns
      |> assign(:grouped, grouped)
      |> assign(:quick_emojis, if(assigns.linked?, do: emojis, else: emojis ++ ["🚀", "✅"]))

    ~H"""
    <div
      :if={@grouped != [] or @picker_open?}
      class="mt-1.5 flex flex-wrap items-center gap-1.5"
      aria-label="Message reactions"
    >
      <button
        :for={item <- @grouped}
        type="button"
        disabled={not @can_write}
        phx-click="toggle_reaction"
        phx-value-message={@message.id}
        phx-value-emoji={item.emoji}
        aria-label={"React #{item.emoji}"}
        aria-pressed={to_string(item.active?)}
        title={Enum.map_join(item.entries, ", ", & &1.actor_name)}
        class={[
          "inline-flex h-6 cursor-pointer items-center justify-center gap-1 rounded-pill border px-2 text-[11.5px] font-medium transition-colors disabled:cursor-default",
          item.active? && "border-pine-border bg-pine-bg text-pine-fg",
          !item.active? && "border-border bg-white text-muted hover:border-border-strong hover:bg-canvas"
        ]}
      >
        <span>{item.emoji}</span>
        <span class="tabular-nums">{item.count}</span>
      </button>

      <button
        :if={@can_write}
        type="button"
        phx-click="toggle_reaction_picker"
        phx-value-message={@message.id}
        aria-label="Add reaction"
        title="Add reaction"
        class="inline-flex h-6 w-6 cursor-pointer items-center justify-center rounded-pill border border-border/80 bg-white text-muted transition-colors hover:border-border-strong hover:bg-canvas hover:text-ink"
      >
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
      </button>

      <div
        :if={@picker_open? and @can_write}
        id={"reaction-picker-#{@message.id}"}
        class="inline-flex items-center gap-0.5 rounded-pill border border-border bg-white px-1.5 py-0.5 shadow-[0_2px_8px_rgba(19,32,48,0.1)]"
      >
        <button
          :for={emoji <- Enum.uniq(@quick_emojis)}
          type="button"
          phx-click="toggle_reaction"
          phx-value-message={@message.id}
          phx-value-emoji={emoji}
          aria-label={"React #{emoji}"}
          class="flex h-6 w-6 cursor-pointer items-center justify-center rounded-pill text-[13px] hover:bg-pine-bg"
        >
          {emoji}
        </button>
      </div>
    </div>
    """
  end

  attr :files, :list, default: []
  attr :candidates, :list, default: []
  attr :writable, :boolean, default: false

  def attachments(assigns) do
    ~H"""
    <details class="border-b border-border px-6 py-2 text-sm text-ink">
      <summary class="cursor-pointer font-medium">Shared files</summary>
      <ul :if={@files != []} class="mt-2 space-y-1">
        <li :for={file <- @files}>
          <a
            class="text-pine underline-offset-4 hover:underline"
            href={~p"/shared-attachments/#{file.id}"}
          >
            {file.filename}
          </a>
        </li>
      </ul>
      <form
        :if={@writable and @candidates != []}
        phx-submit="share_thread_attachment"
        class="mt-3 flex flex-wrap items-end gap-2"
      >
        <div>
          <label for="shared-attachment" class="block text-xs text-muted">Thread artifact</label>
          <select
            id="shared-attachment"
            name="filename"
            required
            class="mt-1 min-h-10 rounded-control border border-border px-2"
          >
            <option value="">Select a file</option>
            <option :for={name <- @candidates} value={name}>{name}</option>
          </select>
        </div>
        <button
          type="submit"
          class="min-h-10 rounded-control border border-border-strong px-3 font-semibold hover:bg-surface"
        >
          Share file
        </button>
      </form>
    </details>
    """
  end

  defp status_label(:synced, _), do: "Synced"
  defp status_label(:syncing, _), do: "Syncing…"
  defp status_label(:access_denied, _), do: "Access unavailable"
  defp status_label(:offline, 0), do: "Offline"
  defp status_label(:offline, queued), do: "Offline (#{queued} queued)"
end
