defmodule FactoryHarnessUiWeb.JourneysLive do
  @moduledoc """
  Workspace User Journeys Portfolio (Filmstrips, Interactive Screen Connection Map,
  and Table), Canonical Surfaces Registry (`SCRN-###`), and Journey Detail.

  Routes:
  - `/workspaces/:workspace_id/journeys`
  - `/workspaces/:workspace_id/journeys/:journey_id`
  """
  use FactoryHarnessUiWeb, :live_view

  alias FactoryHarnessUi.{Journeys, Qa, Runtime, Threads, Workspaces}
  alias FactoryHarnessUi.Journeys.{Graph, Handoffs, Maintenance, MapLayout, Parity, State}
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUiWeb.JourneysLive.Components, as: JourneyComponents
  alias FactoryHarnessUiWeb.JourneysLive.DetailComponents

  @journey_map_skill Path.expand("../../../priv/skills/journey-map/SKILL.md", __DIR__)
  @external_resource @journey_map_skill
  @journey_map_instructions File.read!(@journey_map_skill)

  @impl true
  def mount(%{"workspace_id" => raw_id}, _session, socket) do
    with {id, ""} when id in 1..9_223_372_036_854_775_807 <- Integer.parse(raw_id),
         %{} = workspace <- Workspaces.get_workspace(id) do
      if connected?(socket), do: Workspaces.subscribe(workspace.id)

      socket =
        socket
        |> assign(
          workspace: workspace,
          workspaces: Workspaces.list_workspaces(),
          page_title: "Journeys · #{workspace.name}",
          writable?: DocBridge.writable?(workspace),
          notice: nil,
          error: nil,
          refreshed?: false,
          drift_checked?: false,
          tab: :journeys,
          view: :filmstrips,
          filter: "all",
          query: "",
          repo_filter: "all",
          map_journey_filter: "all",
          map_show_exits?: false,
          map_only_cross_repo?: false,
          map_only_context_loss?: false,
          selected_surface_id: nil,
          selected_edge_key: nil,
          modal: nil,
          root_input: "",
          modal_error: nil,
          detail_journey: nil,
          detail_step_selection: nil,
          detail_connection: nil,
          detail_lens: :visuals,
          detail_capture_mode: :side_by_side,
          detail_viewport: "original",
          step_surface: nil,
          step_owner_doc: nil,
          step_neighborhood: nil,
          step_blast_radius: nil,
          step_verifications: [],
          step_qa_results: [],
          journey_qa_suites: [],
          step_live_capture?: false,
          step_design_capture?: false,
          flagged_targets: %{count: 0, step_ids: [], surface_ids: []},
          refine_modal: nil
        )
        |> load_product_graph(:mount)

      {:ok, socket}
    else
      _ -> raise Ecto.NoResultsError, queryable: FactoryHarnessUi.Workspaces.Workspace
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    case socket.assigns.live_action do
      :show ->
        {:noreply, apply_show_params(socket, params)}

      _index ->
        {:noreply, apply_index_params(socket, params)}
    end
  end

  def handle_info({:qa_updated, workspace_id}, socket)
      when workspace_id == socket.assigns.workspace.id do
    socket =
      if socket.assigns.live_action == :show and socket.assigns.detail_journey do
        load_detail_journey(
          socket,
          socket.assigns.detail_journey.record.journey_id,
          socket.assigns.detail_params || %{}
        )
      else
        socket
      end

    {:noreply, socket}
  end

  @impl true
  def handle_info({:product_graph_updated, workspace_id}, socket)
      when workspace_id == socket.assigns.workspace.id do
    socket = load_product_graph(socket)

    socket =
      if socket.assigns.live_action == :show and socket.assigns.detail_journey do
        load_detail_journey(
          socket,
          socket.assigns.detail_journey.record.journey_id,
          socket.assigns.detail_params || %{}
        )
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_info(_msg, socket), do: {:noreply, socket}

  # --- Navigation & Filtering Events --------------------------------------

  @impl true
  def handle_event("switch_tab", %{"tab" => raw_tab}, socket) do
    tab = if raw_tab == "surfaces", do: :surfaces, else: :journeys

    next_filter =
      if tab == :surfaces,
        do: "all",
        else: State.translate_filter(socket.assigns.view, socket.assigns.filter)

    {:noreply,
     push_patch(socket,
       to:
         index_path(socket.assigns.workspace.id, %{
           tab: tab,
           view: socket.assigns.view,
           filter: next_filter,
           q: socket.assigns.query,
           repo: socket.assigns.repo_filter
         })
     )}
  end

  def handle_event("switch_view", %{"view" => raw_view}, socket) do
    view = State.filmstrip_view(raw_view)
    next_filter = State.translate_filter(view, socket.assigns.filter)

    {:noreply,
     push_patch(socket,
       to:
         index_path(socket.assigns.workspace.id, %{
           tab: :journeys,
           view: view,
           filter: next_filter,
           q: socket.assigns.query,
           repo: socket.assigns.repo_filter,
           journey: socket.assigns.map_journey_filter
         })
     )}
  end

  def handle_event("select_filter", %{"filter" => filter}, socket) when is_binary(filter) do
    {:noreply,
     push_patch(socket,
       to:
         index_path(socket.assigns.workspace.id, %{
           tab: socket.assigns.tab,
           view: socket.assigns.view,
           filter: filter,
           q: socket.assigns.query,
           repo: socket.assigns.repo_filter,
           journey: socket.assigns.map_journey_filter
         })
     )}
  end

  def handle_event("search", %{"q" => q}, socket) when is_binary(q) do
    socket =
      socket
      |> assign(:query, q)
      |> recompute_views()

    {:noreply, socket}
  end

  def handle_event("select_repo", %{"repo" => repo}, socket) when is_binary(repo) do
    {:noreply,
     push_patch(socket,
       to:
         index_path(socket.assigns.workspace.id, %{
           tab: socket.assigns.tab,
           view: socket.assigns.view,
           filter: socket.assigns.filter,
           q: socket.assigns.query,
           repo: repo
         })
     )}
  end

  def handle_event("dismiss_notice", _params, socket) do
    {:noreply, assign(socket, notice: nil, error: nil)}
  end

  def handle_event("refresh_graph", _params, socket) do
    case Journeys.reindex(socket.assigns.workspace) do
      {:ok, summary} ->
        {:noreply,
         socket
         |> load_product_graph()
         |> assign(:refreshed?, true)
         |> set_notice(
           "Refreshed Product Graph (#{summary.journeys} journeys, #{summary.surfaces} surfaces, #{summary.connections} connections)."
         )}

      {:error, _} ->
        {:noreply,
         socket
         |> assign(:refreshed?, false)
         |> set_error("Could not refresh the Product Graph directory.")}
    end
  end

  def handle_event("check_drift", _params, socket) do
    socket = assign(socket, :drift_checked?, false)

    case Maintenance.check_workspace(socket.assigns.workspace) do
      {:ok, %{flagged_surfaces: [], affected_journeys: []}} ->
        {:noreply,
         socket
         |> load_product_graph()
         |> assign(:drift_checked?, true)
         |> set_notice("No mapped surfaces were touched by recent repository commits.")}

      {:ok, %{flagged_surfaces: flagged, affected_journeys: journeys}} ->
        {:noreply,
         socket
         |> load_product_graph()
         |> reload_active_detail()
         |> assign(:drift_checked?, true)
         |> set_notice(
           "Flagged #{length(flagged)} surface(s) for polish across #{length(journeys)} journey(s)."
         )}

      {:error, :read_only} ->
        {:noreply, set_error(socket, "Workspace is currently read-only.")}

      {:error, _} ->
        {:noreply, set_error(socket, "Could not run drift check.")}
    end
  end

  def handle_event("run_parity_check", %{"surface_id" => sid}, socket) when is_binary(sid) do
    case Parity.analyze_surface(socket.assigns.workspace, sid,
           viewport: socket.assigns.detail_viewport
         ) do
      {:ok, %{notes: []}} ->
        {:noreply,
         socket
         |> load_product_graph()
         |> reload_active_detail()
         |> set_notice( "Visual parity check for #{sid}: no issues observed.")}

      {:ok, %{notes: notes}} ->
        {:noreply,
         socket
         |> load_product_graph()
         |> reload_active_detail()
         |> set_notice(
           "Visual parity check recorded #{length(notes)} triage note(s) for #{sid}."
         )}

      {:error, :missing_captures} ->
        {:noreply,
         set_error(socket,
           "Both a Design baseline capture and a Live capture are required for visual parity triage."
         )}

      {:error, :read_only} ->
        {:noreply, set_error(socket, "Workspace is currently read-only.")}

      {:error, _} ->
        {:noreply, set_error(socket, "Could not complete visual parity check.")}
    end
  end

  # --- Interactive Screen Connection Map Events ---------------------------

  def handle_event("toggle_map_overlay", %{"overlay" => overlay}, socket) do
    socket =
      case overlay do
        "exits" ->
          assign(socket, :map_show_exits?, !socket.assigns.map_show_exits?)

        "cross_repo" ->
          assign(socket, :map_only_cross_repo?, !socket.assigns.map_only_cross_repo?)

        "context_loss" ->
          assign(socket, :map_only_context_loss?, !socket.assigns.map_only_context_loss?)

        _ ->
          socket
      end
      |> recompute_map()

    {:noreply, socket}
  end

  def handle_event("select_map_journey", %{"journey" => journey}, socket)
      when is_binary(journey) do
    socket =
      socket
      |> assign(:map_journey_filter, journey)
      |> assign(:selected_surface_id, nil)
      |> assign(:selected_edge_key, nil)
      |> recompute_map()

    {:noreply, socket}
  end

  def handle_event("select_map_surface", %{"surface_id" => id}, socket) when is_binary(id) do
    if Map.has_key?(socket.assigns.graph.nodes_by_id, id) do
      {:noreply,
       socket
       |> assign(:selected_surface_id, id)
       |> assign(:selected_edge_key, nil)
       |> recompute_map_selection()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("select_map_edge", %{"edge_key" => key}, socket) when is_binary(key) do
    if Enum.any?(socket.assigns.map_layout.edges, &(&1.edge_key == key)) do
      {:noreply,
       socket
       |> assign(:selected_edge_key, key)
       |> assign(:selected_surface_id, nil)
       |> recompute_map_selection()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("clear_map_selection", _params, socket) do
    {:noreply,
     socket
     |> assign(:selected_surface_id, nil)
     |> assign(:selected_edge_key, nil)
     |> recompute_map_selection()}
  end

  def handle_event("inspect_surface_on_map", %{"surface_id" => id}, socket) when is_binary(id) do
    {:noreply,
     push_patch(socket,
       to:
         index_path(socket.assigns.workspace.id, %{
           tab: :journeys,
           view: :map,
           repo: socket.assigns.repo_filter,
           surface: id
         })
     )}
  end

  # --- Link Folder & Discovery Actions ------------------------------------

  def handle_event("open_link_modal", _params, socket) do
    current = (socket.assigns.settings && socket.assigns.settings.root_path) || ""
    {:noreply, assign(socket, modal: :link_folder, root_input: current, modal_error: nil)}
  end

  def handle_event("close_modal", _params, socket) do
    {:noreply, assign(socket, modal: nil, modal_error: nil)}
  end

  # --- Stage 3: Explorable Journey Detail & Factory Handoff Events --------

  def handle_event("select_detail_lens", %{"lens" => raw_lens}, socket) do
    lens =
      case raw_lens do
        "connections" -> :connections
        "promises" -> :promises
        "polish" -> :polish
        _ -> :visuals
      end

    {:noreply, assign(socket, :detail_lens, lens)}
  end

  def handle_event("set_detail_capture_mode", %{"mode" => raw_mode}, socket) do
    mode =
      case raw_mode do
        "live" -> :live
        "design" -> :design
        _ -> :side_by_side
      end

    {:noreply, assign(socket, :detail_capture_mode, mode)}
  end

  def handle_event("set_detail_viewport", %{"viewport" => vp}, socket)
      when vp in ["original", "1280", "1440", "390"] do
    {:noreply, socket |> assign(:detail_viewport, vp) |> reload_active_detail()}
  end

  def handle_event(
        "update_surface_polish",
        %{"surface_id" => sid, "state" => new_state} = params,
        socket
      ) do
    hash = params["digest"]

    result =
      case socket.assigns.step_surface do
        %{screen_id: ^sid, digest: ^hash} when is_binary(hash) ->
          Handoffs.update_surface_polish(socket.assigns.workspace, sid, new_state,
            expected_sha256: hash
          )

        _ ->
          {:error, :conflict}
      end

    case result do
      {:ok, _} ->
        socket =
          socket
          |> load_product_graph()
          |> reload_active_detail()
          |> set_notice( "Updated #{sid} polish state to #{new_state}.")

        {:noreply, socket}

      {:error, :read_only} ->
        {:noreply, set_error(socket, "Workspace is currently read-only.")}

      {:error, :conflict} ->
        {:noreply, set_error(socket, "Surface changed on disk. Refresh and try again.")}

      {:error, _} ->
        {:noreply, set_error(socket, "Could not update surface polish state.")}
    end
  end

  def handle_event("spawn_design_for_surface", %{"surface_id" => sid}, socket) do
    jid = socket.assigns.detail_journey && socket.assigns.detail_journey.record.journey_id

    case Handoffs.spawn_design_for_surface(socket.assigns.workspace, sid, journey_id: jid) do
      {:ok, thread} ->
        {:noreply,
         push_navigate(socket,
           to: ~p"/workspaces/#{socket.assigns.workspace.id}/threads/#{thread.id}"
         )}

      {:error, :stale_graph} ->
        {:noreply,
         set_error(socket, "The Product Graph changed. Refresh before creating work.")}

      {:error, :read_only} ->
        {:noreply, set_error(socket, "Workspace is currently read-only.")}

      {:error, :unbound_repository} ->
        {:noreply,
         set_error(socket, "Bind this screen to a unique workspace repository first.")}

      {:error, _} ->
        {:noreply, set_error(socket, "Could not create linked Design thread for #{sid}.")}
    end
  end

  def handle_event("spawn_spec_for_step", %{"surface_id" => sid}, socket) do
    jid = socket.assigns.detail_journey && socket.assigns.detail_journey.record.journey_id

    case Handoffs.spawn_spec_for_step(socket.assigns.workspace, jid, sid) do
      {:ok, thread} ->
        {:noreply,
         push_navigate(socket,
           to: ~p"/workspaces/#{socket.assigns.workspace.id}/threads/#{thread.id}"
         )}

      {:error, :stale_graph} ->
        {:noreply,
         set_error(socket, "The Product Graph changed. Refresh before creating work.")}

      {:error, :unbound_repository} ->
        {:noreply,
         set_error(socket,
           "Bind this surface's repository in the workspace before creating a Spec thread."
         )}

      {:error, :read_only} ->
        {:noreply, set_error(socket, "Workspace is currently read-only.")}

      {:error, _} ->
        {:noreply, set_error(socket, "Could not create Spec thread for #{sid}.")}
    end
  end

  def handle_event("spawn_spec_for_seam", %{"edge_key" => edge_key}, socket) do
    jid = socket.assigns.detail_journey && socket.assigns.detail_journey.record.journey_id

    case Handoffs.spawn_spec_for_seam(socket.assigns.workspace, jid || "", edge_key) do
      {:ok, %{kind: :spec, thread: thread}} ->
        {:noreply,
         push_navigate(socket,
           to: ~p"/workspaces/#{socket.assigns.workspace.id}/threads/#{thread.id}"
         )}

      {:ok, %{kind: :epic, epic: epic}} ->
        {:noreply,
         push_navigate(socket,
           to: ~p"/workspaces/#{socket.assigns.workspace.id}/epics/#{epic.slug}"
         )}

      {:error, :stale_graph} ->
        {:noreply,
         set_error(socket, "The Product Graph changed. Refresh before creating work.")}

      {:error, :unbound_repository} ->
        {:noreply,
         set_error(socket,
           "Bind the touched repository before launching a seam Spec or Epic."
         )}

      {:error, :read_only} ->
        {:noreply, set_error(socket, "Workspace is currently read-only.")}

      {:error, _} ->
        {:noreply, set_error(socket, "Could not create handoff for this seam.")}
    end
  end

  def handle_event("spawn_epic_for_journey", _params, socket) do
    jid = socket.assigns.detail_journey && socket.assigns.detail_journey.record.journey_id

    case Handoffs.spawn_epic_for_journey(socket.assigns.workspace, jid || "") do
      {:ok, %{epic: epic}} ->
        {:noreply,
         push_navigate(socket,
           to: ~p"/workspaces/#{socket.assigns.workspace.id}/epics/#{epic.slug}"
         )}

      {:error, :stale_graph} ->
        {:noreply,
         set_error(socket, "The Product Graph changed. Refresh before creating work.")}

      {:error, :no_bound_repositories} ->
        {:noreply,
         set_error(socket,
           "Bind each repository used by this journey to a unique checkout before creating an Epic."
         )}

      {:error, :read_only} ->
        {:noreply, set_error(socket, "Workspace is currently read-only.")}

      {:error, _} ->
        {:noreply, set_error(socket, "Could not create Epic for this journey.")}
    end
  end

  def handle_event("open_refine_batch", _params, socket) do
    jid = socket.assigns.detail_journey && socket.assigns.detail_journey.record.journey_id
    ids = socket.assigns.flagged_targets.surface_ids
    dispatch_refine_batch(socket, jid, ids, [])
  end

  def handle_event("submit_refine_repo_choice", %{"repository" => repo}, socket) do
    jid = socket.assigns.detail_journey && socket.assigns.detail_journey.record.journey_id

    with %{mode: :choice, groups: groups} <- socket.assigns.refine_modal,
         %{surface_ids: ids} <- Enum.find(groups, &(&1.repository == repo)) do
      dispatch_refine_batch(socket, jid, ids, repository: repo)
    else
      _ ->
        {:noreply,
         set_error(socket, "Reopen Refine flagged to choose a current repository.")}
    end
  end

  def handle_event("refine_subset_change", params, socket) do
    case socket.assigns.refine_modal do
      %{mode: :subset, surface_ids: allowed} = modal ->
        selected =
          params
          |> Map.get("surface_ids", [])
          |> List.wrap()
          |> Enum.filter(&(&1 in allowed))
          |> Enum.uniq()

        {:noreply, assign(socket, :refine_modal, %{modal | selected_ids: selected, error: nil})}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("submit_refine_subset", %{"repository" => repo} = params, socket) do
    jid = socket.assigns.detail_journey && socket.assigns.detail_journey.record.journey_id
    selected = params |> Map.get("surface_ids", []) |> List.wrap() |> Enum.uniq()

    with %{mode: :subset, repository: ^repo, surface_ids: allowed} <- socket.assigns.refine_modal,
         true <- selected != [] and Enum.all?(selected, &(&1 in allowed)) do
      dispatch_refine_batch(socket, jid, selected, repository: repo)
    else
      _ ->
        {:noreply, set_error(socket, "Choose screens from the current refinement list.")}
    end
  end

  def handle_event("close_refine_modal", _params, socket) do
    {:noreply, assign(socket, :refine_modal, nil)}
  end

  def handle_event("save_graph_root", %{"graph" => %{"root_path" => raw_path}}, socket) do
    if not socket.assigns.writable? do
      {:noreply, assign(socket, modal_error: "Workspace is currently read-only.")}
    else
      case Journeys.configure_root(socket.assigns.workspace, raw_path) do
        {:ok, _settings} ->
          {:noreply,
           socket
           |> assign(modal: nil, modal_error: nil)
           |> load_product_graph()
           |> set_notice( "Linked Product Graph folder and refreshed index.")}

        {:error, _reason} ->
          {:noreply,
           assign(socket,
             root_input: raw_path,
             modal_error: "Directory not found. Enter an existing local folder path."
           )}
      end
    end
  end

  def handle_event("clear_graph_root", _params, socket) do
    if not socket.assigns.writable? do
      {:noreply, assign(socket, modal_error: "Workspace is currently read-only.")}
    else
      case Journeys.configure_root(socket.assigns.workspace, nil) do
        {:ok, _} ->
          {:noreply,
           socket
           |> assign(modal: nil, modal_error: nil)
           |> load_product_graph()
           |> set_notice( "Reset Product Graph folder to workspace default.")}

        {:error, _} ->
          {:noreply, assign(socket, modal_error: "Could not reset the Product Graph folder.")}
      end
    end
  end

  def handle_event("run_journey_qa", %{"suite_id" => raw_id}, socket) do
    with %{} = fresh_ws <- Workspaces.get_workspace(socket.assigns.workspace.id),
         true <- DocBridge.writable?(fresh_ws),
         {suite_id, ""} when suite_id > 0 <- Integer.parse(raw_id),
         %{record: journey} <- socket.assigns.detail_journey,
         %{} = suite <-
           Enum.find(matching_journey_qa_suites(fresh_ws, journey), &(&1.id == suite_id)) do
      runner_opts = Application.get_env(:factory_harness_ui, :qa_runner_opts, [])

      case Qa.start_run(fresh_ws, suite, runner_opts) do
        {:ok, run} ->
          {:noreply, push_navigate(socket, to: ~p"/workspaces/#{fresh_ws.id}/qa/runs/#{run.id}")}

        {:error, reason} ->
          {:noreply, set_error(socket, "Could not start QA run: #{inspect(reason)}")}
      end
    else
      false ->
        {:noreply, set_error(socket, "Workspace is currently read-only.")}

      _ ->
        {:noreply, set_error(socket, "QA suite was not found in this workspace.")}
    end
  end

  def handle_event("map_workspace_journeys", _params, socket) do
    ws = socket.assigns.workspace

    if not socket.assigns.writable? do
      {:noreply, set_error(socket, "Workspace is currently read-only.")}
    else
      with {:ok, pg_root} <- Journeys.prepare_discovery(ws),
           repo <- List.first(ws.repo_paths),
           true <- is_binary(repo),
           {:ok, thread} <-
             Threads.create_thread(ws, %{
               title: "Map workspace user journeys",
               thread_type: "research",
               repo_path: repo
             }) do
        prompt = build_discovery_prompt(ws, pg_root)
        runtime = Application.get_env(:factory_harness_ui, :runtime_module, Runtime)

        with {:ok, _} <-
               Threads.create_message(thread, %{
                 role: "user",
                 author: "You",
                 kind: "chat",
                 body: prompt
               }),
             {:ok, _} <-
               runtime.run_planner(thread, prompt, mode: :research, journey_root: pg_root) do
          {:noreply, push_navigate(socket, to: ~p"/workspaces/#{ws.id}/threads/#{thread.id}")}
        else
          _ ->
            {:noreply,
             set_error(socket,
               "Journey discovery did not start. Check the research thread and planner settings."
             )}
        end
      else
        {:error, :invalid_graph_output} ->
          {:noreply,
           set_error(socket,
             "Choose a writable Product Graph folder separate from all workspace repositories."
           )}

        _ ->
          {:noreply,
           set_error(socket, "Could not start journey discovery. Check workspace repos.")}
      end
    end
  end

  # --- Private state loaders ----------------------------------------------

  defp load_product_graph(socket, reason \\ :refresh) do
    ws = socket.assigns.workspace
    settings = Journeys.get_settings(ws)
    surfaces = Journeys.list_surfaces(ws)
    journeys = Journeys.list_journeys(ws)

    # First-visit auto-reindex when disk already holds a corpus not yet in SQLite
    {surfaces, journeys, settings} =
      if reason == :mount and connected?(socket) and surfaces == [] and journeys == [] do
        case Journeys.reindex(ws) do
          {:ok, _} ->
            {Journeys.list_surfaces(ws), Journeys.list_journeys(ws), Journeys.get_settings(ws)}

          _ ->
            {surfaces, journeys, settings}
        end
      else
        {surfaces, journeys, settings}
      end

    connections = Journeys.list_connections(ws)

    graph =
      case Journeys.workspace_graph(ws) do
        {:ok, g} -> g
        _ -> Graph.build([], [])
      end

    repo_options =
      (Enum.map(ws.repo_paths, &Path.basename/1) ++ graph.repositories)
      |> Enum.uniq()
      |> Enum.sort()

    capture_provenance =
      Map.new(surfaces, fn s ->
        prov =
          case Journeys.resolve_capture(ws, s.screen_id) do
            {:ok, _path, :live} -> :live
            {:ok, _path, :design_fallback} -> :design_fallback
            _ -> nil
          end

        {s.screen_id, prov}
      end)

    previous = socket.assigns[:settings]

    socket =
      if (previous && previous.root_path) != (settings && settings.root_path) do
        assign(socket, refreshed?: false, drift_checked?: false, notice: nil, error: nil)
      else
        socket
      end

    socket
    |> assign(
      settings: settings,
      all_surfaces: surfaces,
      all_journeys: journeys,
      all_connections: connections,
      connections_by_journey: Enum.group_by(connections, & &1.journey_id),
      surfaces_by_id: Map.new(surfaces, &{&1.screen_id, &1}),
      capture_provenance: capture_provenance,
      graph: graph,
      repo_options: repo_options,
      flagged_count: State.flagged_count(surfaces, :ok),
      cross_repo_seam_count: length(graph.cross_repo_seams),
      context_loss_count: length(graph.context_loss_edges)
    )
    |> recompute_views()
  end

  defp apply_index_params(socket, params) do
    tab = if params["tab"] == "surfaces", do: :surfaces, else: :journeys
    view = State.filmstrip_view(params["view"])
    filter = normalize_param(params["filter"], "all")
    query = normalize_param(params["q"], "")
    repo = normalize_param(params["repo"], "all")
    journey = normalize_param(params["journey"], "all")
    surface_sel = params["surface"]
    edge_sel = params["edge"]

    socket =
      if view == :map and is_binary(edge_sel) do
        edge = Enum.find(socket.assigns.graph.edges, &(&1.edge_key == edge_sel))

        assign(socket,
          map_only_cross_repo?: false,
          map_only_context_loss?: false,
          map_show_exits?:
            socket.assigns.map_show_exits? or match?(%{kind: "branch_or_exit"}, edge)
        )
      else
        socket
      end

    socket
    |> assign(
      tab: tab,
      view: view,
      filter: filter,
      query: query,
      repo_filter: repo,
      map_journey_filter: journey,
      selected_surface_id:
        if(is_binary(surface_sel) and Map.has_key?(socket.assigns.graph.nodes_by_id, surface_sel),
          do: surface_sel,
          else: nil
        ),
      selected_edge_key: if(is_binary(edge_sel), do: edge_sel, else: nil),
      detail_journey: nil,
      detail_step_selection: nil,
      detail_connection: nil,
      page_title: "Journeys · #{socket.assigns.workspace.name}"
    )
    |> recompute_views()
    |> then(fn socket ->
      if view == :map and is_binary(edge_sel) and is_nil(socket.assigns.selected_edge),
        do: set_error(socket, "The linked connection is unavailable in this map."),
        else: socket
    end)
  end

  defp apply_show_params(socket, %{"journey_id" => jid} = params) do
    load_detail_journey(socket, jid, params)
  end

  defp load_detail_journey(socket, jid, params) do
    case Journeys.get_journey(socket.assigns.workspace, jid) do
      {:ok, detail} ->
        ids = Map.new(socket.assigns.all_surfaces, &{&1.slug, &1.screen_id})

        steps =
          Enum.map(detail.steps, fn step ->
            selector = step["screen_id"] || step["surface_id"]

            case Map.fetch(ids, selector) do
              {:ok, id} -> Map.put(step, "screen_id", id)
              :error -> step
            end
          end)

        detail = %{detail | steps: steps}
        connections = Map.get(socket.assigns.connections_by_journey, detail.record.journey_id, [])
        seam = parse_pos_int(params["seam"])

        edge =
          Enum.find(connections, fn edge ->
            if is_binary(params["edge"]) do
              edge.edge_key == params["edge"]
            else
              not is_nil(seam) and edge.step_position == seam and edge.kind != "branch_or_exit"
            end
          end)

        selection =
          if edge do
            State.select_step(detail.steps, %{
              position: edge.step_position,
              surface: edge.from_surface_id
            })
          else
            State.select_step(detail.steps, %{
              step: params["step"],
              position: params["position"],
              surface: params["surface"]
            })
          end

        selected_step = selection && selection.step
        step_sid = selected_step && (selected_step["screen_id"] || selected_step["surface_id"])
        step_surface = step_sid && Map.get(socket.assigns.surfaces_by_id, step_sid)

        step_owner_doc =
          if step_surface do
            case Journeys.get_surface(socket.assigns.workspace, step_surface.screen_id) do
              {:ok, %{doc: doc}} -> doc
              _ -> nil
            end
          end

        step_neighborhood =
          step_surface && Graph.surface_neighborhood(socket.assigns.graph, step_surface.screen_id)

        step_blast_radius =
          step_surface && Graph.blast_radius(socket.assigns.graph, [step_surface.screen_id])

        step_verifications =
          if step_surface,
            do: Handoffs.surface_verifications(socket.assigns.workspace, step_surface),
            else: []

        step_qa_results =
          if step_surface,
            do:
              Qa.recent_results_for_surface(socket.assigns.workspace, step_surface.screen_id,
                limit: 5
              ),
            else: []

        journey_qa_suites =
          matching_journey_qa_suites(socket.assigns.workspace, detail.record)

        step_live_capture? =
          step_surface != nil and
            match?(
              {:ok, _, :live},
              Journeys.resolve_capture(socket.assigns.workspace, step_surface.screen_id,
                kind: :live,
                width: socket.assigns.detail_viewport
              )
            )

        step_design_capture? =
          step_surface != nil and
            match?(
              {:ok, _, :design_fallback},
              Journeys.resolve_capture(socket.assigns.workspace, step_surface.screen_id,
                kind: :design,
                width: socket.assigns.detail_viewport
              )
            )

        flagged_targets = State.flagged_step_targets(detail.steps, socket.assigns.all_surfaces)

        socket
        |> assign(
          detail_journey: detail,
          detail_params: params,
          detail_step_selection: selection,
          detail_connection: edge,
          step_surface: step_surface,
          step_owner_doc: step_owner_doc,
          step_neighborhood: step_neighborhood,
          step_blast_radius: step_blast_radius,
          step_verifications: step_verifications,
          step_qa_results: step_qa_results,
          journey_qa_suites: journey_qa_suites,
          step_live_capture?: step_live_capture?,
          step_design_capture?: step_design_capture?,
          flagged_targets: flagged_targets,
          refine_modal: nil,
          page_title: "#{detail.record.title} · Journeys"
        )

      _ ->
        socket
        |> assign(detail_journey: nil, detail_params: params, detail_step_selection: nil)
        |> set_error( "Journey not found.")
        |> push_patch(to: ~p"/workspaces/#{socket.assigns.workspace.id}/journeys")
    end
  end

  defp recompute_views(socket) do
    repo = socket.assigns.repo_filter
    all_surfaces = socket.assigns.all_surfaces
    all_journeys = socket.assigns.all_journeys

    scoped_surfaces =
      if repo == "all" do
        all_surfaces
      else
        Enum.filter(all_surfaces, &(&1.repository == repo))
      end

    scoped_surface_ids = MapSet.new(scoped_surfaces, & &1.screen_id)

    scoped_journeys =
      if repo == "all" do
        all_journeys
      else
        Enum.filter(all_journeys, fn j ->
          Enum.any?(j.surface_ids_json || [], &MapSet.member?(scoped_surface_ids, &1))
        end)
      end

    filmstrip =
      State.filmstrip(scoped_journeys, all_surfaces, %{
        query: socket.assigns.query,
        filter: socket.assigns.filter
      })

    visible_journeys =
      State.filter_items(scoped_journeys, :journeys, %{
        query: socket.assigns.query,
        filter: socket.assigns.filter
      })

    visible_surfaces =
      State.filter_items(scoped_surfaces, :surfaces, %{
        query: socket.assigns.query,
        filter: socket.assigns.filter
      })

    journey_counts = State.primary_filter_counts(scoped_journeys, :journeys)
    surface_counts = State.primary_filter_counts(scoped_surfaces, :surfaces)

    list_state =
      if socket.assigns.tab == :surfaces do
        State.list_state(%{
          load: :ok,
          total: length(all_surfaces),
          scoped: length(scoped_surfaces),
          visible: length(visible_surfaces)
        })
      else
        vis_count =
          if socket.assigns.view == :filmstrips,
            do: filmstrip.visible,
            else: length(visible_journeys)

        State.list_state(%{
          load: :ok,
          total: length(all_journeys),
          scoped: length(scoped_journeys),
          visible: vis_count
        })
      end

    socket
    |> assign(
      scoped_surfaces: scoped_surfaces,
      scoped_journeys: scoped_journeys,
      visible_journeys: visible_journeys,
      visible_surfaces: visible_surfaces,
      filmstrip: filmstrip,
      journey_counts: journey_counts,
      surface_counts: surface_counts,
      list_state: list_state
    )
    |> recompute_map()
  end

  defp recompute_map(socket) do
    query = String.trim(socket.assigns.query)
    journeys = State.filter_items(socket.assigns.scoped_journeys, :journeys, %{query: query})
    ids = MapSet.new(journeys, & &1.journey_id)
    selected = socket.assigns.map_journey_filter
    selected = if MapSet.member?(ids, selected), do: selected, else: "all"

    layout =
      MapLayout.build(socket.assigns.graph,
        matching_journeys: if(query != "", do: ids),
        repository:
          if(socket.assigns.repo_filter == "all", do: nil, else: socket.assigns.repo_filter),
        journey_id: selected,
        show_exits?: socket.assigns.map_show_exits?,
        only_cross_repo?: socket.assigns.map_only_cross_repo?,
        only_context_loss?: socket.assigns.map_only_context_loss?
      )

    socket
    |> assign(map_layout: layout, map_journeys: journeys, map_journey_filter: selected)
    |> recompute_map_selection()
  end

  defp recompute_map_selection(socket) do
    graph = socket.assigns.graph
    layout = socket.assigns.map_layout
    sel_surface = socket.assigns.selected_surface_id
    sel_edge_key = socket.assigns.selected_edge_key

    selected_edge =
      if is_binary(sel_edge_key),
        do: Enum.find(layout.edges, &(&1.edge_key == sel_edge_key)),
        else: nil

    {neighborhood, blast_radius, highlighted_nodes, highlighted_edges} =
      cond do
        is_binary(sel_surface) and Map.has_key?(layout.nodes_by_id, sel_surface) ->
          visible_graph = %{
            graph
            | nodes_by_id: layout.nodes_by_id,
              inbound_by_surface: Enum.group_by(layout.edges, & &1.to_surface_id),
              outbound_by_surface: Enum.group_by(layout.edges, & &1.from_surface_id)
          }

          hood = Graph.surface_neighborhood(visible_graph, sel_surface)
          radius = Graph.blast_radius(graph, [sel_surface])

          node_ids =
            ([sel_surface] ++
               Enum.map(hood.upstream_surfaces, & &1.screen_id) ++
               Enum.map(hood.downstream_surfaces, & &1.screen_id))
            |> MapSet.new()

          edge_keys =
            (hood.upstream_edges ++ hood.downstream_edges)
            |> Enum.map(& &1.edge_key)
            |> MapSet.new()

          {hood, radius, node_ids, edge_keys}

        selected_edge != nil ->
          node_ids =
            [selected_edge.from_surface_id, selected_edge.to_surface_id]
            |> Enum.reject(&is_nil/1)
            |> MapSet.new()

          {nil, nil, node_ids, MapSet.new([selected_edge.edge_key])}

        true ->
          {nil, nil, nil, nil}
      end

    assign(socket,
      selected_surface_id: if(neighborhood, do: sel_surface),
      selected_edge_key: if(selected_edge, do: sel_edge_key),
      selected_edge: selected_edge,
      selected_neighborhood: neighborhood,
      selected_blast_radius: blast_radius,
      highlighted_nodes: highlighted_nodes,
      highlighted_edges: highlighted_edges
    )
  end

  defp index_path(workspace_id, opts) do
    query =
      []
      |> maybe_param("tab", if(opts[:tab] == :surfaces, do: "surfaces", else: nil))
      |> maybe_param(
        "view",
        if(opts[:tab] != :surfaces and opts[:view] in [:map, :table],
          do: Atom.to_string(opts[:view]),
          else: nil
        )
      )
      |> maybe_param("filter", if(opts[:filter] not in [nil, "", "all"], do: opts[:filter]))
      |> maybe_param("q", if(is_binary(opts[:q]) and String.trim(opts[:q]) != "", do: opts[:q]))
      |> maybe_param("repo", if(opts[:repo] not in [nil, "", "all"], do: opts[:repo]))
      |> maybe_param("journey", if(opts[:journey] not in [nil, "", "all"], do: opts[:journey]))
      |> maybe_param("surface", opts[:surface])
      |> maybe_param("edge", opts[:edge])

    base = "/workspaces/#{workspace_id}/journeys"
    if query == [], do: base, else: base <> "?" <> URI.encode_query(query)
  end

  defp maybe_param(acc, _k, nil), do: acc
  defp maybe_param(acc, _k, ""), do: acc
  defp maybe_param(acc, k, v), do: acc ++ [{k, v}]

  defp normalize_param(v, default) when is_binary(v) do
    trimmed = String.trim(v)
    if trimmed == "", do: default, else: trimmed
  end

  defp normalize_param(_, default), do: default

  defp parse_pos_int(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, ""} when n > 0 -> n
      _ -> nil
    end
  end

  defp parse_pos_int(_), do: nil

  defp reload_active_detail(socket) do
    if socket.assigns.live_action == :show and socket.assigns.detail_journey do
      load_detail_journey(
        socket,
        socket.assigns.detail_journey.record.journey_id,
        socket.assigns.detail_params || %{}
      )
    else
      socket
    end
  end

  defp dispatch_refine_batch(socket, jid, surface_ids, opts) do
    case Handoffs.spawn_refine_batch(socket.assigns.workspace, jid, surface_ids, opts) do
      {:ok, %{thread: thread}} ->
        {:noreply,
         push_navigate(socket,
           to: ~p"/workspaces/#{socket.assigns.workspace.id}/threads/#{thread.id}"
         )}

      {:error, :stale_graph} ->
        {:noreply,
         set_error(socket, "The Product Graph changed. Refresh before creating work.")}

      {:error, {:choice_required, %{groups: groups}}} ->
        {:noreply, assign(socket, :refine_modal, %{mode: :choice, groups: groups, error: nil})}

      {:error, {:subset_required, %{repository: repo, surface_ids: ids}}} ->
        {:noreply,
         assign(socket, :refine_modal, %{
           mode: :subset,
           repository: repo,
           surface_ids: ids,
           selected_ids: [],
           error: nil
         })}

      {:error, {:no_targets, _excluded}} ->
        {:noreply,
         socket
         |> assign(:refine_modal, nil)
         |> set_error(
           "No flagged surfaces belong to a bound repository in this workspace."
         )}

      {:error, :read_only} ->
        {:noreply,
         socket
         |> assign(:refine_modal, nil)
         |> set_error( "Workspace is currently read-only.")}

      {:error, _} ->
        {:noreply,
         socket
         |> assign(:refine_modal, nil)
         |> set_error( "Could not start batch refinement.")}
    end
  end

  defp build_discovery_prompt(ws, pg_root) do
    repos = Enum.map_join(ws.repo_paths, "\n", &"- `#{&1}`")

    """
    Map the canonical user-facing screens (`SCRN-###`), typed screen-to-screen connections/seams, and end-to-end User Journeys (`JRNY-###`) across this workspace.

    **Workspace:** #{ws.name}
    **Product Graph output directory:** `#{pg_root}`
    **Repositories (inspect read-only):**
    #{repos}

    #{String.trim(@journey_map_instructions)}

    When finished, remind the user to refresh the Product Graph on the Journeys page.
    """
  end

  @impl true
  def render(assigns) do
    empty? = assigns.all_journeys == [] and assigns.all_surfaces == []
    full_bleed_map? =
      assigns.live_action == :index and not empty? and assigns.tab == :journeys and
        assigns.view == :map

    header_primary? =
      assigns.live_action == :index and not empty? and is_nil(assigns.modal)

    assigns =
      assigns
      |> assign(:empty?, empty?)
      |> assign(:full_bleed_map?, full_bleed_map?)
      |> assign(:header_primary?, header_primary?)

    ~H"""
    <div id="journeys-page" class="flex h-screen w-screen overflow-hidden bg-white text-ink antialiased">
      <!-- 52px Workspace Rail -->
      <nav
        aria-label="Workspaces"
        class="flex w-[52px] shrink-0 flex-col items-center justify-between border-r border-border bg-surface py-3"
      >
        <div class="flex flex-col items-center gap-2">
          <.link
            navigate={~p"/"}
            title="Home"
            class="mb-1 flex h-8 w-8 items-center justify-center rounded-[9px]"
          >
            <.pal_brand_mark />
          </.link>
          <div :for={ws <- @workspaces} class="relative flex items-center justify-center">
            <span
              :if={ws.id == @workspace.id}
              class="absolute -left-[10px] h-4 w-[3px] rounded-r-full bg-pine"
              aria-hidden="true"
            >
            </span>
            <.link
              navigate={~p"/workspaces/#{ws.id}/journeys"}
              title={ws.name}
              class={[
                "flex h-8 w-8 items-center justify-center rounded-[8px] border text-[11.5px] font-semibold transition-colors",
                ws.id == @workspace.id && "border-pine-border bg-white text-pine-fg",
                ws.id != @workspace.id &&
                  "border-border bg-canvas text-ink-2 hover:bg-white hover:text-ink"
              ]}
            >
              {workspace_initials(ws.name)}
            </.link>
          </div>
        </div>
        <div class="flex flex-col items-center gap-1.5">
          <.link
            navigate={~p"/models"}
            title="Models"
            class="flex h-8 w-8 items-center justify-center rounded-[8px] border border-border bg-white text-muted hover:bg-canvas hover:text-ink"
          >
            <.sliders_icon />
          </.link>
          <.link
            navigate={~p"/accounts"}
            title="Accounts & credentials"
            class="flex h-8 w-8 items-center justify-center rounded-[8px] border border-border bg-white text-muted hover:bg-canvas hover:text-ink"
          >
            <.key_icon />
          </.link>
        </div>
      </nav>

      <!-- 224px Workspace Sidebar -->
      <aside
        aria-label="Workspace navigation"
        class="hidden w-[224px] shrink-0 flex-col border-r border-border bg-canvas md:flex"
      >
        <div class="flex h-[52px] shrink-0 items-center justify-between gap-2 border-b border-border px-3.5">
          <.link
            navigate={~p"/workspaces/#{@workspace.id}"}
            class="truncate text-[15px] font-semibold tracking-[-0.02em] text-ink hover:text-pine-fg"
          >
            {@workspace.name}
          </.link>
          <span class="shrink-0 rounded-pill bg-white px-2 py-0.5 font-mono text-[10px] text-muted ring-1 ring-border">
            {length(@workspace.repo_paths)} {if length(@workspace.repo_paths) == 1, do: "repo", else: "repos"}
          </span>
        </div>

        <div class="min-h-0 flex-1 space-y-4 overflow-y-auto px-2 py-2.5 text-[13px]">
          <div class="space-y-0.5">
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/general"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              <span class="mr-1.5 font-mono text-muted">#</span>general
            </.link>
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/epics"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              Epics
            </.link>
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/journeys"}
              class="flex h-8 items-center justify-between rounded-control border border-pine-border bg-pine-bg px-2.5 font-semibold text-pine-fg"
            >
              <span>Journeys</span>
              <span class="font-mono text-[10.5px]">{length(@all_journeys)}</span>
            </.link>
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/design-systems"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              Design Systems
            </.link>
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/skills"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              Skills
            </.link>
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/frozen-data"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              Frozen Data
            </.link>
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/qa"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              QA Suites
            </.link>
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/environment"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              Environment
            </.link>
          </div>
        </div>
      </aside>

      <!-- Main Column -->
      <main class="relative flex min-h-0 min-w-0 flex-1 flex-col overflow-hidden bg-white">
        <header class="flex h-[52px] shrink-0 items-center justify-between gap-3 border-b border-border px-6">
          <div class="flex min-w-0 items-center gap-2">
            <%= if @live_action == :show and @detail_journey do %>
              <.link
                patch={~p"/workspaces/#{@workspace.id}/journeys"}
                class="inline-flex h-7 shrink-0 items-center gap-1 rounded-control px-2 text-[12.5px] font-medium text-muted hover:bg-canvas hover:text-ink"
              >
                <span>← Journeys</span>
              </.link>
              <span class="text-border-strong" aria-hidden="true">/</span>
              <h1 class="truncate text-[16px] font-semibold tracking-[-0.02em] text-ink">
                <span class="mr-1.5 font-mono text-[13px] text-pine-fg">
                  {@detail_journey.record.journey_id}
                </span>
                {@detail_journey.record.title}
              </h1>
            <% else %>
              <h1 class="truncate text-[17px] font-semibold tracking-[-0.02em] text-ink">
                Journeys
              </h1>
              <span
                :if={is_integer(@flagged_count) and @flagged_count > 0}
                class="shrink-0 rounded-pill border border-caution-border bg-caution-bg px-2 py-0.5 text-[11px] font-semibold text-caution-fg"
              >
                {@flagged_count} need polish
              </span>
              <span
                :if={@cross_repo_seam_count > 0}
                class="hidden shrink-0 rounded-pill border border-pine-border bg-pine-bg px-2 py-0.5 text-[11px] font-semibold text-pine-fg sm:inline-flex"
              >
                {@cross_repo_seam_count} cross-repo {if @cross_repo_seam_count == 1,
                  do: "seam",
                  else: "seams"}
              </span>
            <% end %>
          </div>

          <div class="flex shrink-0 items-center gap-1.5">
            <button
              :if={@writable? and @all_surfaces != []}
              id="check-drift-btn"
              type="button"
              phx-click="check_drift"
              class={[
                "inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-control border px-2.5 text-[12px] font-semibold transition-colors",
                @drift_checked? && "border-pine-border bg-pine-bg text-pine-fg",
                !@drift_checked? && "border-border-strong bg-white text-ink-2 hover:bg-canvas"
              ]}
            >
              {if @drift_checked?, do: "Drift checked ✓", else: "Check drift"}
            </button>
            <button
              id="journeys-refresh-btn"
              type="button"
              phx-click="refresh_graph"
              class={[
                "inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-control border px-2.5 text-[12px] font-semibold transition-colors",
                @refreshed? && "border-pine-border bg-pine-bg text-pine-fg",
                !@refreshed? && "border-border-strong bg-white text-ink-2 hover:bg-canvas"
              ]}
            >
              {if @refreshed?, do: "Refreshed ✓", else: "Refresh"}
            </button>
            <button
              id="journeys-link-folder-btn"
              type="button"
              phx-click="open_link_modal"
              class="inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink-2 hover:bg-canvas"
            >
              Link folder
            </button>
            <button
              :if={@writable?}
              id="journeys-discover-btn"
              type="button"
              phx-click="map_workspace_journeys"
              class={[
                "inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-control px-3 text-[12.5px] font-semibold",
                @header_primary? && "bg-cta text-white hover:bg-cta-hover",
                !@header_primary? &&
                  "border border-border-strong bg-white text-ink hover:bg-surface"
              ]}
            >
              Map journeys
            </button>
          </div>
        </header>

        <!-- Single Flat 42px Underline Tab Bar + Search / Repo Filters -->
        <div
          :if={@live_action == :index and not @empty?}
          class="flex min-h-[42px] shrink-0 flex-wrap items-center justify-between gap-3 border-b border-border bg-canvas/55 px-6"
        >
          <nav class="flex h-[42px] items-stretch gap-5" aria-label="Product graph section">
            <button
              id="view-filmstrips-btn"
              type="button"
              phx-click="switch_view"
              phx-value-view="filmstrips"
              aria-pressed={to_string(@tab == :journeys and @view == :filmstrips)}
              class={[
                "flex h-full cursor-pointer items-center border-b-2 text-[12.5px] transition-colors",
                @tab == :journeys and @view == :filmstrips &&
                  "border-pine font-semibold text-pine-fg",
                !(@tab == :journeys and @view == :filmstrips) &&
                  "border-transparent font-medium text-muted hover:text-ink"
              ]}
            >
              Filmstrips ({length(@scoped_journeys)})
            </button>
            <button
              id="view-map-btn"
              type="button"
              phx-click="switch_view"
              phx-value-view="map"
              aria-pressed={to_string(@tab == :journeys and @view == :map)}
              class={[
                "flex h-full cursor-pointer items-center border-b-2 text-[12.5px] transition-colors",
                @tab == :journeys and @view == :map && "border-pine font-semibold text-pine-fg",
                !(@tab == :journeys and @view == :map) &&
                  "border-transparent font-medium text-muted hover:text-ink"
              ]}
            >
              Connection Map
            </button>
            <button
              id="view-table-btn"
              type="button"
              phx-click="switch_view"
              phx-value-view="table"
              aria-pressed={to_string(@tab == :journeys and @view == :table)}
              class={[
                "flex h-full cursor-pointer items-center border-b-2 text-[12.5px] transition-colors",
                @tab == :journeys and @view == :table && "border-pine font-semibold text-pine-fg",
                !(@tab == :journeys and @view == :table) &&
                  "border-transparent font-medium text-muted hover:text-ink"
              ]}
            >
              Table
            </button>
            <button
              id="tab-surfaces"
              type="button"
              phx-click="switch_tab"
              phx-value-tab="surfaces"
              aria-current={if @tab == :surfaces, do: "page", else: nil}
              class={[
                "flex h-full cursor-pointer items-center border-b-2 text-[12.5px] transition-colors",
                @tab == :surfaces && "border-pine font-semibold text-pine-fg",
                @tab != :surfaces && "border-transparent font-medium text-muted hover:text-ink"
              ]}
            >
              Canonical Surfaces ({length(@scoped_surfaces)})
            </button>
          </nav>

          <div class="flex flex-wrap items-center gap-2 py-1.5">
            <form id="journeys-search-form" phx-change="search" phx-submit="search">
              <label for="journeys-search-input" class="sr-only">Search journeys or screens</label>
              <input
                id="journeys-search-input"
                name="q"
                type="search"
                value={@query}
                placeholder={
                  if @tab == :surfaces,
                    do: "Filter screens, routes, SCRN-…",
                    else: "Filter journeys, actors, JRNY-…"
                }
                class="h-7 w-52 rounded-control border border-border-strong bg-white px-2.5 text-[12px] text-ink placeholder:text-sublabel focus:border-pine focus:outline-none"
              />
            </form>

            <form id="journeys-repo-form" phx-change="select_repo">
              <label for="journeys-repo-select" class="sr-only">Filter by repository</label>
              <select
                id="journeys-repo-select"
                name="repo"
                class="h-7 rounded-control border border-border-strong bg-white px-2 font-mono text-[11.5px] text-ink focus:border-pine focus:outline-none"
              >
                <option value="all" selected={@repo_filter == "all"}>All repositories</option>
                <option
                  :for={repo <- @repo_options}
                  value={repo}
                  selected={@repo_filter == repo}
                >
                  {repo}
                </option>
              </select>
            </form>
          </div>
        </div>

        <!-- Inline Square-Rail Notices (Zero Floating Toasts) -->
        <div
          :if={@error}
          role="alert"
          class="flex shrink-0 items-center justify-between gap-2 border-b border-border border-l-[3px] border-l-error bg-error-bg/75 px-6 py-2 text-[12.5px] font-medium text-error-fg"
        >
          <span>{@error}</span>
          <button
            type="button"
            phx-click="dismiss_notice"
            class="shrink-0 cursor-pointer text-[11.5px] font-semibold underline"
          >
            Dismiss
          </button>
        </div>
        <div
          :if={@notice && !@error}
          role="status"
          class="flex shrink-0 items-center justify-between gap-2 border-b border-border border-l-[3px] border-l-pine bg-pine-bg/60 px-6 py-2 text-[12.5px] font-medium text-pine-fg"
        >
          <span>{@notice}</span>
          <button
            type="button"
            phx-click="dismiss_notice"
            class="shrink-0 cursor-pointer text-[11.5px] font-semibold underline"
          >
            Dismiss
          </button>
        </div>

        <!-- Main Stage Body (Full-Bleed Connection Map OR Editorial Scroll Stage) -->
        <%= if @full_bleed_map? do %>
          <div class="flex min-h-0 flex-1 flex-col overflow-hidden">
            <JourneyComponents.connection_map_view
              workspace={@workspace}
              map_layout={@map_layout}
              graph={@graph}
              journeys={@map_journeys}
              surfaces_by_id={@surfaces_by_id}
              map_journey_filter={@map_journey_filter}
              show_exits?={@map_show_exits?}
              only_cross_repo?={@map_only_cross_repo?}
              only_context_loss?={@map_only_context_loss?}
              selected_surface_id={@selected_surface_id}
              selected_edge={@selected_edge}
              selected_neighborhood={@selected_neighborhood}
              selected_blast_radius={@selected_blast_radius}
              highlighted_nodes={@highlighted_nodes}
              highlighted_edges={@highlighted_edges}
            />
          </div>
        <% else %>
          <div class="min-h-0 flex-1 overflow-y-auto px-6 py-5">
            <div class="mx-auto max-w-[1160px]">
              <%= cond do %>
                <% @live_action == :show and @detail_journey != nil -> %>
                  <DetailComponents.journey_detail_view
                    workspace={@workspace}
                    writable?={@writable?}
                    detail={@detail_journey}
                    selection={@detail_step_selection}
                    detail_connection={@detail_connection}
                    detail_lens={@detail_lens}
                    detail_capture_mode={@detail_capture_mode}
                    detail_viewport={@detail_viewport}
                    surfaces_by_id={@surfaces_by_id}
                    capture_provenance={@capture_provenance}
                    connections={Map.get(@connections_by_journey, @detail_journey.record.journey_id, [])}
                    graph={@graph}
                    step_surface={@step_surface}
                    step_owner_doc={@step_owner_doc}
                    step_neighborhood={@step_neighborhood}
                    step_blast_radius={@step_blast_radius}
                    step_verifications={@step_verifications}
                    step_qa_results={@step_qa_results}
                    journey_qa_suites={@journey_qa_suites}
                    step_live_capture?={@step_live_capture?}
                    step_design_capture?={@step_design_capture?}
                    flagged_targets={@flagged_targets}
                    refine_modal={@refine_modal}
                  />
                <% @empty? -> %>
                  <JourneyComponents.empty_onboarding
                    workspace={@workspace}
                    writable?={@writable?}
                  />
                <% @tab == :surfaces -> %>
                  <JourneyComponents.surfaces_registry_view
                    workspace={@workspace}
                    surfaces={@visible_surfaces}
                    filter={@filter}
                    counts={@surface_counts}
                    graph={@graph}
                  />
                <% @view == :table -> %>
                  <JourneyComponents.table_view
                    workspace={@workspace}
                    journeys={@visible_journeys}
                    filter={@filter}
                    counts={@journey_counts}
                    connections_by_journey={@connections_by_journey}
                  />
                <% true -> %>
                  <JourneyComponents.filmstrips_view
                    workspace={@workspace}
                    filmstrip={@filmstrip}
                    filter={@filter}
                    list_state={@list_state}
                    connections_by_journey={@connections_by_journey}
                    capture_provenance={@capture_provenance}
                  />
              <% end %>
            </div>
          </div>
        <% end %>

        <JourneyComponents.link_folder_modal
          :if={@modal == :link_folder}
          root_input={@root_input}
          has_custom_root?={is_binary(@settings && @settings.root_path)}
          error={@modal_error}
        />
      </main>
    </div>
    """
  end

  defp set_notice(socket, msg), do: assign(socket, notice: msg, error: nil)
  defp set_error(socket, msg), do: assign(socket, error: msg, notice: nil)

  defp workspace_initials(name) when is_binary(name) do
    name
    |> String.split(~r/[\s_-]+/, trim: true)
    |> Enum.take(2)
    |> Enum.map_join("", &String.first/1)
    |> String.upcase()
    |> case do
      "" -> "WS"
      abbr -> abbr
    end
  end

  defp workspace_initials(_), do: "WS"

  defp pal_brand_mark(assigns) do
    ~H"""
    <svg class="h-8 w-8 shrink-0 rounded-[9px]" viewBox="0 0 128 128" fill="none" aria-hidden="true">
      <rect width="128" height="128" rx="28" fill="#196456" />
      <g fill="none" stroke="#F4F1EA" stroke-width="9.5" stroke-linecap="round" stroke-linejoin="round">
        <path d="M28 62 V26 H43 C55 26 55 46 43 46 H28" />
        <path d="M74 62 L84 31 C86 25 90 25 92 31 L102 62" />
        <path d="M78 50 H98" />
        <path d="M28 76 V91 C28 100 35 104 47 104 H88 C96 104 100 99 102 92" />
      </g>
    </svg>
    """
  end

  defp sliders_icon(assigns) do
    ~H"""
    <svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" aria-hidden="true">
      <path d="M2.5 4.5h11M2.5 8h11M2.5 11.5h11" />
      <circle cx="5.5" cy="4.5" r="1.4" fill="white" />
      <circle cx="10.5" cy="8" r="1.4" fill="white" />
      <circle cx="6.5" cy="11.5" r="1.4" fill="white" />
    </svg>
    """
  end

  defp key_icon(assigns) do
    ~H"""
    <svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <circle cx="5.5" cy="8" r="2.7" />
      <path d="M8.2 8h5.3M11.5 8v2.2M13.5 8v1.5" />
    </svg>
    """
  end

  defp matching_journey_qa_suites(workspace, journey_record) do
    surface_set = MapSet.new(journey_record.surface_ids_json || [])

    workspace.id
    |> Qa.list_suites()
    |> Enum.filter(fn suite ->
      suite.journey_id == journey_record.journey_id or
        (is_nil(suite.journey_id) and
           Enum.any?(Qa.suite_surface_ids(suite), &MapSet.member?(surface_set, &1)))
    end)
    |> Enum.sort_by(&is_nil(&1.journey_id))
  end
end
