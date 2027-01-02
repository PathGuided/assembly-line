defmodule FactoryHarnessUiWeb.ProviderUsageHook do
  @moduledoc """
  Shared LiveView `on_mount` hook that supplies non-blocking `@provider_usage`
  telemetry across all workspace LiveViews without per-LiveView duplication.

  - Reads `FactoryHarnessUi.ProviderUsage.snapshot/0` directly from ETS (0ms).
  - Opportunistically triggers `ProviderUsage.refresh_async/0` (TTL-gated) when
    enabled so stale telemetry refreshes in the background.
  - Subscribes connected sockets to `{:provider_usage_updated, snapshot}` PubSub
    updates via `attach_hook/4`.
  - Handles the `"refresh_provider_usage"` event globally so the popover's
    Refresh action works on every LiveView automatically.
  """

  import Phoenix.Component, only: [assign: 3, update: 3]
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]

  alias FactoryHarnessUi.ProviderUsage

  def on_mount(:default, _params, _session, socket) do
    snapshot = ProviderUsage.snapshot()

    if ProviderUsage.refresh_on_mount?() do
      ProviderUsage.refresh_async()
    end

    socket = assign(socket, :provider_usage, snapshot)

    socket =
      if connected?(socket) do
        ProviderUsage.subscribe()

        socket
        |> attach_hook(:provider_usage_info, :handle_info, &handle_info/2)
        |> attach_hook(:provider_usage_event, :handle_event, &handle_event/3)
      else
        socket
      end

    {:cont, socket}
  end

  defp handle_info({:provider_usage_updated, snapshot}, socket) when is_map(snapshot) do
    {:halt, assign(socket, :provider_usage, snapshot)}
  end

  defp handle_info(_message, socket), do: {:cont, socket}

  defp handle_event("refresh_provider_usage", _params, socket) do
    ProviderUsage.refresh_async(force: true)

    socket =
      update(socket, :provider_usage, fn
        %{} = snap -> Map.put(snap, :refreshing, true)
        _ -> %{ProviderUsage.default_snapshot() | refreshing: true}
      end)

    {:halt, socket}
  end

  defp handle_event(_event, _params, socket), do: {:cont, socket}
end
