defmodule FactoryHarnessUi.Proactive.Scheduler do
  @moduledoc """
  Lightweight OTP scheduler for opted-in Per-Thread Proactive Scouts.

  Checks opted-in threads whose `cadence_hours` have elapsed since
  `last_checked_at` (skipping snoozed/archived threads) and runs Stage 0→3
  bounded asynchronously so no background job ever blocks the UI.
  """
  use GenServer

  require Logger

  alias FactoryHarnessUi.{Proactive, Threads}

  @default_tick_ms :timer.minutes(15)

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "Triggers an immediate sweep of due opted-in threads (useful for tests/ops)."
  def sweep_now do
    GenServer.cast(__MODULE__, :sweep)
  catch
    :exit, _ -> :ok
  end

  @impl true
  def init(opts) do
    tick_ms = Keyword.get(opts, :tick_ms, @default_tick_ms)
    enabled? = Keyword.get(opts, :enabled, enabled_by_env?())

    if enabled? do
      Process.send_after(self(), :tick, tick_ms)
    end

    {:ok, %{tick_ms: tick_ms, enabled?: enabled?, in_flight: MapSet.new()}}
  end

  @impl true
  def handle_cast(:sweep, state) do
    {:noreply, run_due_threads(state)}
  end

  @impl true
  def handle_info(:tick, state) do
    next = if state.enabled?, do: run_due_threads(state), else: state
    if state.enabled?, do: Process.send_after(self(), :tick, state.tick_ms)
    {:noreply, next}
  end

  def handle_info({:scout_done, thread_id}, state) do
    {:noreply, %{state | in_flight: MapSet.delete(state.in_flight, thread_id)}}
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp run_due_threads(state) do
    now = DateTime.utc_now()
    parent = self()

    Proactive.list_enabled_thread_ids()
    |> Enum.reject(&MapSet.member?(state.in_flight, &1))
    |> Enum.reduce(state, fn thread_id, acc ->
      cfg = Proactive.get_or_default_config(thread_id)

      if due_for_check?(cfg, now) do
        Task.start(fn ->
          try do
            if thread = Threads.get_thread(thread_id) do
              _ = Proactive.run_for_thread(thread, trigger: "scheduled")
            end
          rescue
            e -> Logger.warning("proactive scout failed thread_id=#{thread_id}: #{inspect(e)}")
          after
            send(parent, {:scout_done, thread_id})
          end
        end)

        %{acc | in_flight: MapSet.put(acc.in_flight, thread_id)}
      else
        acc
      end
    end)
  end

  defp due_for_check?(cfg, now) do
    not_snoozed? =
      is_nil(cfg.snoozed_until) or DateTime.compare(cfg.snoozed_until, now) != :gt

    cadence_sec = (cfg.cadence_hours || 24) * 3600

    cadence_elapsed? =
      case cfg.last_checked_at do
        nil -> true
        %DateTime{} = last -> DateTime.diff(now, last, :second) >= cadence_sec
      end

    cfg.enabled and not_snoozed? and cadence_elapsed?
  end

  defp enabled_by_env? do
    Application.get_env(:factory_harness_ui, :proactive_scheduler_enabled, true) and
      Phoenix.Endpoint.server?(:factory_harness_ui, FactoryHarnessUiWeb.Endpoint)
  end
end
