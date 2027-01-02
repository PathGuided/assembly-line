defmodule FactoryHarnessUi.Proactive.Scheduler do
  @moduledoc """
  Lightweight OTP scheduler for opted-in Per-Thread Proactive Scouts.

  Checks opted-in threads whose `cadence_hours` have elapsed since
  `last_checked_at` (skipping snoozed/archived threads) and runs Stage 0→3
  bounded asynchronously so no background job ever blocks the UI.
  """
  use GenServer

  require Logger

  alias FactoryHarnessUi.{Proactive, Threads, Workspaces}
  alias FactoryHarnessUi.Proactive.SemanticLint

  @max_concurrent 2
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
      Threads.subscribe_activity()
      Phoenix.PubSub.subscribe(FactoryHarnessUi.PubSub, "research_activity")
      Process.send_after(self(), :tick, tick_ms)
    end

    {:ok, %{tick_ms: tick_ms, enabled?: enabled?, sweep: nil, linted_merges: MapSet.new()}}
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

  def handle_info({:DOWN, ref, :process, _, _}, %{sweep: ref} = state) do
    {:noreply, %{state | sweep: nil}}
  end

  def handle_info({:workspace_activity, _ws_id, thread_id}, state) when state.enabled? do
    state =
      if MapSet.member?(state.linted_merges, thread_id) do
        state
      else
        case Threads.get_thread(thread_id) do
          %Threads.Thread{status: "merged"} = merged ->
            Task.start(fn ->
              try do
                _ = SemanticLint.lint_after_merge(merged, trigger: "event")
              rescue
                e -> Logger.warning("semantic lint failed thread_id=#{thread_id}: #{inspect(e)}")
              end
            end)

            %{state | linted_merges: MapSet.put(state.linted_merges, thread_id)}

          _ ->
            state
        end
      end

    {:noreply, state}
  end

  def handle_info({:research_updated, ws_id, slug}, state) when state.enabled? do
    if ws = Workspaces.get_workspace(ws_id) do
      Task.start(fn ->
        try do
          _ = SemanticLint.lint_after_research_update(ws, slug, trigger: "event")
        rescue
          e -> Logger.warning("research semantic lint failed slug=#{slug}: #{inspect(e)}")
        end
      end)
    end

    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp run_due_threads(%{sweep: nil} = state) do
    {_, ref} =
      spawn_monitor(fn ->
        Proactive.list_enabled_thread_ids()
        |> Task.async_stream(&check_thread/1,
          max_concurrency: @max_concurrent,
          ordered: false,
          timeout: :infinity
        )
        |> Stream.run()
      end)

    %{state | sweep: ref}
  end

  defp run_due_threads(state), do: state

  defp check_thread(thread_id) do
    if thread = Threads.get_thread(thread_id) do
      Proactive.run_for_thread(thread, trigger: "scheduled")
    end
  rescue
    e -> Logger.warning("proactive scout failed thread_id=#{thread_id}: #{inspect(e.__struct__)}")
  end

  defp enabled_by_env? do
    Application.get_env(:factory_harness_ui, :proactive_scheduler_enabled, true) and
      Phoenix.Endpoint.server?(:factory_harness_ui, FactoryHarnessUiWeb.Endpoint)
  end
end
