defmodule FactoryHarnessUiWeb.ProviderUsageCapsule do
  @moduledoc """
  Ultra-minimal top-right Connected Provider Usage Capsule and detailed
  hover/focus/click popover rendered inside `WorkspaceShell`.

  Design & safety invariants:
  - Never fabricates providers or fake usage numbers; shows a quiet link to
    Accounts & Credentials when 0 providers are connected.
  - Zero inline `style=` attributes (strict CSP); percentage bars use semantic
    `<progress>` elements styled purely via `assets/css/app.css`.
  - Zero floating toasts; the popover Refresh button provides inline stateful
    feedback (`Refresh` / `Refreshing…`).
  - Opens on hover/focus on desktop and toggles cleanly on click/tap (with
    Escape and click-away dismissal) on both desktop and `390px` mobile.
  """

  use FactoryHarnessUiWeb, :html

  attr :id, :string, default: "provider-usage-capsule"
  attr :usage, :map, required: true
  attr :accounts_path, :string, default: "/accounts"
  attr :patch_navigation?, :boolean, default: false
  attr :now, :any, default: nil

  def provider_usage_capsule(assigns) do
    providers = Map.get(assigns.usage, :providers) || []
    visible_providers = Enum.take(providers, 4)
    refreshing? = Map.get(assigns.usage, :refreshing) == true
    updated_at = Map.get(assigns.usage, :updated_at)
    now = assigns.now || DateTime.utc_now()
    popover_id = "#{assigns.id}-popover"
    trigger_id = "#{assigns.id}-trigger"

    assigns =
      assigns
      |> assign(:providers, providers)
      |> assign(:visible_providers, visible_providers)
      |> assign(:refreshing?, refreshing?)
      |> assign(:updated_label, format_updated_at(updated_at, refreshing?, now))
      |> assign(:popover_id, popover_id)
      |> assign(:trigger_id, trigger_id)

    ~H"""
    <div
      id={@id}
      phx-hook="ProviderUsageCapsule"
      class="pal-usage-wrap relative inline-flex shrink-0 items-center"
      data-usage-capsule
    >
      <%= if @providers == [] do %>
        <%= if @patch_navigation? do %>
          <.link
            id={@trigger_id}
            patch={@accounts_path}
            aria-label="Connect an inference provider in Accounts and Credentials"
            class="inline-flex h-10 items-center gap-1.5 rounded-[6px] bg-white/[0.07] px-2.5 text-[11.5px] font-medium text-chrome-muted transition-colors hover:bg-white/[0.13] hover:text-chrome-ink md:h-[28px]"
          >
            <span class="h-1.5 w-1.5 rounded-pill bg-[#94A3B8]" aria-hidden="true"></span>
            <span class="md:hidden">Accounts</span>
            <span class="hidden md:inline">Connect provider</span>
          </.link>
        <% else %>
          <.link
            id={@trigger_id}
            navigate={@accounts_path}
            aria-label="Connect an inference provider in Accounts and Credentials"
            class="inline-flex h-10 items-center gap-1.5 rounded-[6px] bg-white/[0.07] px-2.5 text-[11.5px] font-medium text-chrome-muted transition-colors hover:bg-white/[0.13] hover:text-chrome-ink md:h-[28px]"
          >
            <span class="h-1.5 w-1.5 rounded-pill bg-[#94A3B8]" aria-hidden="true"></span>
            <span class="md:hidden">Accounts</span>
            <span class="hidden md:inline">Connect provider</span>
          </.link>
        <% end %>
      <% else %>
        <button
          id={@trigger_id}
          type="button"
          data-usage-trigger
          aria-haspopup="dialog"
          aria-expanded="false"
          aria-controls={@popover_id}
          aria-label={capsule_aria_label(@visible_providers)}
          class="pal-usage-trigger inline-flex h-10 cursor-pointer items-center gap-2 rounded-[6px] bg-white/[0.07] px-2.5 text-[11.5px] text-chrome-ink transition-colors hover:bg-white/[0.13] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-white/40 md:h-[28px] md:gap-2.5 md:px-[11px]"
        >
          <!-- Compact Mobile View (< 768px): Health Dots + Usage label -->
          <span class="inline-flex items-center gap-1.5 md:hidden">
            <span class="inline-flex items-center gap-1" aria-hidden="true">
              <span
                :for={entry <- @visible_providers}
                class={["h-[7px] w-[7px] shrink-0 rounded-pill", dot_class(entry.health)]}
              ></span>
            </span>
            <span class="font-semibold tracking-[-0.01em] text-chrome-ink/90">Usage</span>
          </span>

          <!-- Desktop View (>= 768px): ● Claude | ● Codex | ● OpenRouter -->
          <span class="hidden items-center gap-2.5 md:inline-flex">
            <%= for {entry, idx} <- Enum.with_index(@visible_providers) do %>
              <span
                :if={idx > 0}
                class="h-[11px] w-px bg-white/[0.14]"
                aria-hidden="true"
              ></span>
              <span class="inline-flex items-center gap-[5px]" data-usage-chip={entry.id}>
                <span
                  class={["h-[6px] w-[6px] shrink-0 rounded-pill", dot_class(entry.health)]}
                  aria-hidden="true"
                ></span>
                <span class="font-semibold tracking-[-0.01em] text-[#F2F6FB]/[0.88]">
                  {entry.short_label}
                </span>
              </span>
            <% end %>
          </span>
        </button>

        <!-- Detailed Hover / Focus / Click Popover (Viewport-safe on 390px mobile) -->
        <div
          id={@popover_id}
          role="dialog"
          aria-label="Connected provider usage details"
          data-usage-popover
          class="pal-usage-popover fixed left-3 right-3 top-[54px] z-50 rounded-[10px] bg-white p-3.5 text-ink shadow-[0_14px_34px_rgba(12,21,34,0.28),0_2px_8px_rgba(12,21,34,0.12)] md:absolute md:left-auto md:right-0 md:top-[36px] md:w-[320px]"
        >
          <div class="flex items-center justify-between gap-2 pb-2.5">
            <div class="flex items-center gap-2">
              <span class="font-mono text-[11px] font-semibold uppercase tracking-[0.05em] text-muted">
                Connected usage
              </span>
              <span class="rounded-pill bg-surface px-1.5 py-0.5 font-mono text-[10px] font-medium text-ink-2">
                {length(@providers)}
              </span>
            </div>

            <%= if @patch_navigation? do %>
              <.link
                patch={@accounts_path}
                data-usage-accounts-link
                class="text-[11.5px] font-semibold text-pine-fg transition-colors hover:text-pine-hover hover:underline"
              >
                Accounts &amp; keys →
              </.link>
            <% else %>
              <.link
                navigate={@accounts_path}
                data-usage-accounts-link
                class="text-[11.5px] font-semibold text-pine-fg transition-colors hover:text-pine-hover hover:underline"
              >
                Accounts &amp; keys →
              </.link>
            <% end %>
          </div>

          <ul class="divide-y divide-hairline">
            <li
              :for={entry <- @providers}
              data-usage-row={entry.id}
              class="flex flex-col gap-1.5 py-2.5 first:pt-1 last:pb-1"
            >
              <div class="flex items-baseline justify-between gap-2">
                <span class="inline-flex min-w-0 items-center gap-2">
                  <span
                    class={["h-[7px] w-[7px] shrink-0 rounded-pill", dot_class(entry.health)]}
                    aria-hidden="true"
                  ></span>
                  <strong class="truncate text-[13px] font-semibold text-ink">
                    {entry.label}
                  </strong>
                </span>
                <span class={[
                  "shrink-0 font-mono text-[11.5px] font-semibold",
                  headline_class(entry.health)
                ]}>
                  {entry.headline}
                </span>
              </div>

              <progress
                :if={is_integer(entry.percent_remaining)}
                value={entry.percent_remaining}
                max="100"
                aria-label={"#{entry.label} remaining quota"}
                class={["usage-meter", meter_class(entry.health)]}
              >
                {entry.percent_remaining}%
              </progress>

              <p
                :if={is_binary(entry.detail) and entry.detail != ""}
                class="m-0 font-mono text-[11.5px] leading-[1.45] text-ink-2/80"
              >
                {entry.detail}
              </p>
            </li>
          </ul>

          <div class="mt-2.5 flex items-center justify-between gap-2 border-t border-hairline pt-2.5">
            <span class="font-mono text-[11px] text-muted" data-usage-updated>
              {@updated_label}
            </span>
            <button
              type="button"
              phx-click="refresh_provider_usage"
              disabled={@refreshing?}
              aria-label="Refresh provider usage"
              data-usage-refresh-btn
              class="inline-flex h-7 cursor-pointer items-center rounded-[6px] bg-canvas px-2.5 text-[11.5px] font-semibold text-ink-2 transition-colors hover:bg-surface hover:text-ink disabled:cursor-wait disabled:opacity-60"
            >
              {if @refreshing?, do: "Refreshing…", else: "Refresh"}
            </button>
          </div>
        </div>
      <% end %>
    </div>
    """
  end

  defp dot_class(:ok), do: "bg-[#34D399]"
  defp dot_class(:warn), do: "bg-[#F59E0B]"
  defp dot_class(:low), do: "bg-[#F87171]"
  defp dot_class(_), do: "bg-[#94A3B8]"

  defp headline_class(:ok), do: "text-[#0F6E4E]"
  defp headline_class(:warn), do: "text-[#9A5508]"
  defp headline_class(:low), do: "text-[#B42828]"
  defp headline_class(_), do: "text-muted"

  defp meter_class(:ok), do: "usage-meter-ok"
  defp meter_class(:warn), do: "usage-meter-warn"
  defp meter_class(:low), do: "usage-meter-low"
  defp meter_class(_), do: "usage-meter-neutral"

  defp capsule_aria_label(providers) do
    summary = Enum.map_join(providers, ", ", fn p -> "#{p.label} #{p.headline}" end)
    "Connected provider usage: #{summary}"
  end

  defp format_updated_at(_dt, true, _now), do: "Refreshing…"

  defp format_updated_at(%DateTime{} = updated_at, false, %DateTime{} = now) do
    diff_sec = max(DateTime.diff(now, updated_at, :second), 0)

    cond do
      diff_sec < 45 -> "Updated just now"
      diff_sec < 3_600 -> "Updated #{div(diff_sec, 60)}m ago"
      diff_sec < 86_400 -> "Updated #{div(diff_sec, 3_600)}h ago"
      true -> "Updated #{div(diff_sec, 86_400)}d ago"
    end
  end

  defp format_updated_at(_, false, _), do: "Live telemetry"
end
