defmodule FactoryHarnessUiWeb.WorkspaceSidebarHook do
  @moduledoc """
  Shared LiveView `on_mount` hook supplying the canonical workspace sidebar
  snapshot (`@workspace_sidebar`) across standalone workspace LiveViews
  (`DesignSystemsLive`, `JourneysLive`, `SkillsLive`, `FrozenDataLive`, `QaLive`).

  - Loads workspace threads, epic rollups/count, and live working thread IDs
    synchronously on mount so the `240px` Slate Ink sidebar matches `ThreadLive`.
  - Computes Git Changes counts/diff stats asynchronously when connected using
    pre-fetched checkouts (pure Git/filesystem inspection; zero Ecto access in
    background tasks) so standalone LiveView mounts never stall.
  - Subscribes connected sockets to `Workspaces.subscribe/1` (shared workspace
    PubSub topic) and refreshes `@workspace_sidebar` live when threads or epics
    are created, updated, or deleted.
  """

  import Phoenix.Component, only: [assign: 3, update: 3]
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]

  alias FactoryHarnessUi.{Epics, Threads, WorkspaceFiles, Workspaces}

  def on_mount(:default, params, _session, socket) do
    case parse_workspace(params) do
      %{} = workspace ->
        snapshot = load_snapshot(workspace)
        socket = assign(socket, :workspace_sidebar, snapshot)

        socket =
          if connected?(socket) do
            Workspaces.subscribe(workspace.id)
            maybe_start_git_changes_async(workspace)

            attach_hook(socket, :workspace_sidebar_info, :handle_info, &handle_info/2)
          else
            socket
          end

        {:cont, socket}

      nil ->
        {:cont, assign(socket, :workspace_sidebar, default_snapshot())}
    end
  end

  @doc "Builds a synchronous sidebar snapshot for a workspace."
  def load_snapshot(%{} = workspace, existing_git_changes \\ nil) do
    threads = Threads.list_threads(workspace.id)
    epic_rollups = Epics.list_epics_with_rollups(workspace.id)
    live_working_ids = compute_live_working_ids(threads)

    %{
      workspace_id: workspace.id,
      threads: threads,
      epic_rollups: epic_rollups,
      epics_count: length(epic_rollups),
      live_working_ids: live_working_ids,
      git_changes: existing_git_changes || empty_git_changes()
    }
  end

  @doc "Returns an empty canonical sidebar snapshot."
  def default_snapshot do
    %{
      workspace_id: nil,
      threads: [],
      epic_rollups: [],
      epics_count: 0,
      live_working_ids: MapSet.new(),
      git_changes: empty_git_changes()
    }
  end

  @doc false
  def empty_git_changes do
    %{files: [], count: 0, branch: nil, total_add: 0, total_del: 0, source: nil}
  end

  defp handle_info({:thread_updated, _thread_id}, socket) do
    {:halt, refresh_sidebar(socket)}
  end

  defp handle_info({:thread_alert_cleared, _thread_id}, socket) do
    {:halt, refresh_sidebar(socket)}
  end

  defp handle_info({:thread_deleted, _thread_id}, socket) do
    {:halt, refresh_sidebar(socket)}
  end

  defp handle_info({:planner_status, _thread_id, _status}, socket) do
    {:halt, refresh_sidebar(socket)}
  end

  defp handle_info({:verification_updated, _thread_id, _verification_id}, socket) do
    {:halt, refresh_sidebar(socket)}
  end

  defp handle_info({:workspace_updated, ws_id}, socket) do
    sidebar = socket.assigns[:workspace_sidebar]

    if is_map(sidebar) and sidebar[:workspace_id] == ws_id do
      {:halt, refresh_sidebar(socket)}
    else
      {:halt, socket}
    end
  end

  defp handle_info({:workspace_sidebar_git_changes, ws_id, %{} = git_changes}, socket) do
    sidebar = socket.assigns[:workspace_sidebar]

    socket =
      if is_map(sidebar) and sidebar[:workspace_id] == ws_id do
        update(socket, :workspace_sidebar, fn
          %{} = s -> Map.put(s, :git_changes, git_changes)
          _ -> Map.put(default_snapshot(), :git_changes, git_changes)
        end)
      else
        socket
      end

    {:halt, socket}
  end

  defp handle_info(_message, socket), do: {:cont, socket}

  defp refresh_sidebar(socket) do
    sidebar = socket.assigns[:workspace_sidebar] || default_snapshot()

    ws_id =
      sidebar[:workspace_id] || (socket.assigns[:workspace] && socket.assigns[:workspace].id)

    case ws_id && Workspaces.get_workspace(ws_id) do
      %{} = workspace ->
        assign(socket, :workspace_sidebar, load_snapshot(workspace, sidebar[:git_changes]))

      _ ->
        socket
    end
  end

  defp parse_workspace(%{"workspace_id" => raw}) when is_binary(raw) do
    with {id, ""} when id in 1..9_223_372_036_854_775_807 <- Integer.parse(raw),
         %{} = workspace <- Workspaces.get_workspace(id) do
      workspace
    else
      _ -> nil
    end
  end

  defp parse_workspace(_), do: nil

  defp maybe_start_git_changes_async(workspace) do
    case WorkspaceFiles.workspace_checkouts(workspace.id) do
      [checkout | _] ->
        parent = self()
        ws_id = workspace.id

        Task.start(fn ->
          changes = compute_checkout_git_changes(checkout)
          send(parent, {:workspace_sidebar_git_changes, ws_id, changes})
        end)

        :ok

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  defp compute_checkout_git_changes(checkout) do
    branch =
      case WorkspaceFiles.Git.branch(checkout.root) do
        {:ok, b} -> b
        _ -> checkout.repo
      end

    case WorkspaceFiles.change_summary(checkout) do
      {:ok, files} ->
        %{
          source: :workspace,
          branch: branch,
          files: files,
          count: length(Enum.uniq_by(files, & &1.path)),
          total_add: Enum.reduce(files, 0, &(&1.additions + &2)),
          total_del: Enum.reduce(files, 0, &(&1.deletions + &2))
        }

      _ ->
        empty_git_changes()
    end
  rescue
    _ -> empty_git_changes()
  end

  defp compute_live_working_ids(threads) do
    mod = Application.get_env(:factory_harness_ui, :runtime_module, FactoryHarnessUi.Runtime)
    _ = Code.ensure_loaded?(mod)
    has_run_active? = function_exported?(mod, :run_active?, 1)
    has_planner_active? = function_exported?(mod, :planner_active?, 1)

    threads
    |> Enum.filter(fn t ->
      t.status == "working" and
        ((has_run_active? and mod.run_active?(t.id)) or
           (has_planner_active? and mod.planner_active?(t.id)))
    end)
    |> MapSet.new(& &1.id)
  rescue
    _ -> MapSet.new()
  end
end
