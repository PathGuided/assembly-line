defmodule FactoryHarnessUiWeb.JourneysLive do
  @moduledoc """
  Workspace User Journeys Portfolio (Filmstrips, Interactive Screen Connection Map,
  and Table), Canonical Surfaces Registry (`SCRN-###`), and Journey Detail.

  Routes:
  - `/workspaces/:workspace_id/journeys`
  - `/workspaces/:workspace_id/journeys/:journey_id`
  """
  use FactoryHarnessUiWeb, :live_view

  alias FactoryHarnessUi.{Journeys, Runtime, Threads, Workspaces}
  alias FactoryHarnessUi.Journeys.{Graph, MapLayout, State}
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUiWeb.JourneysLive.Components, as: JourneyComponents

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
          page_title: "Journeys · #{workspace.name}",
          writable?: DocBridge.writable?(workspace),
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
          detail_connection: nil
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

  def handle_event("refresh_graph", _params, socket) do
    case Journeys.reindex(socket.assigns.workspace) do
      {:ok, summary} ->
        {:noreply,
         socket
         |> load_product_graph()
         |> put_flash(
           :info,
           "Refreshed Product Graph (#{summary.journeys} journeys, #{summary.surfaces} surfaces, #{summary.connections} connections)."
         )}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not refresh the Product Graph directory.")}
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
           |> put_flash(:info, "Linked Product Graph folder and refreshed index.")}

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
           |> put_flash(:info, "Reset Product Graph folder to workspace default.")}

        {:error, _} ->
          {:noreply, assign(socket, modal_error: "Could not reset the Product Graph folder.")}
      end
    end
  end

  def handle_event("map_workspace_journeys", _params, socket) do
    ws = socket.assigns.workspace

    if not socket.assigns.writable? do
      {:noreply, put_flash(socket, :error, "Workspace is currently read-only.")}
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
             put_flash(
               socket,
               :error,
               "Journey discovery did not start. Check the research thread and planner settings."
             )}
        end
      else
        {:error, :invalid_graph_output} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             "Choose a writable Product Graph folder separate from all workspace repositories."
           )}

        _ ->
          {:noreply,
           put_flash(socket, :error, "Could not start journey discovery. Check workspace repos.")}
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

        socket
        |> assign(
          detail_journey: detail,
          detail_params: params,
          detail_step_selection: selection,
          detail_connection: edge,
          page_title: "#{detail.record.title} · Journeys"
        )

      _ ->
        socket
        |> assign(detail_journey: nil, detail_params: params, detail_step_selection: nil)
        |> put_flash(:error, "Journey not found.")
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
    ~H"""
    <main id="journeys-page" class="flex min-h-screen flex-col bg-canvas text-ink">
      <Layouts.flash_group flash={@flash} />

      <header class="sticky top-0 z-20 shrink-0 border-b border-border bg-white/95 backdrop-blur-xs">
        <div class="mx-auto flex h-14 max-w-[1440px] items-center justify-between gap-4 px-6">
          <div class="flex min-w-0 items-center gap-2 text-[13px]">
            <.link
              navigate={~p"/workspaces/#{@workspace.id}"}
              class="truncate font-medium text-muted hover:text-ink"
            >
              {@workspace.name}
            </.link>
            <span class="text-border-strong" aria-hidden="true">/</span>
            <%= if @live_action == :show and @detail_journey do %>
              <.link
                patch={~p"/workspaces/#{@workspace.id}/journeys"}
                class="font-medium text-muted hover:text-ink"
              >
                Journeys
              </.link>
              <span class="text-border-strong" aria-hidden="true">/</span>
              <span class="truncate font-mono text-[12.5px] font-semibold text-ink">
                {@detail_journey.record.journey_id}
              </span>
            <% else %>
              <h1 class="font-display text-[17px] font-semibold tracking-[-0.015em] text-ink">
                Journeys &amp; Connected Screens
              </h1>
              <span
                :if={is_integer(@flagged_count) and @flagged_count > 0}
                class="rounded-pill border border-caution-border bg-caution-bg px-2 py-0.5 text-[11px] font-semibold text-caution-fg"
              >
                {@flagged_count} need polish
              </span>
              <span
                :if={@cross_repo_seam_count > 0}
                class="rounded-pill border border-pine-border bg-pine-bg px-2 py-0.5 text-[11px] font-semibold text-pine-fg"
              >
                {@cross_repo_seam_count} cross-repo {if @cross_repo_seam_count == 1,
                  do: "seam",
                  else: "seams"}
              </span>
            <% end %>
          </div>

          <div class="flex shrink-0 items-center gap-2">
            <button
              id="journeys-refresh-btn"
              type="button"
              phx-click="refresh_graph"
              class="inline-flex h-8 items-center gap-1.5 rounded-control border border-border-strong bg-white px-2.5 text-[12.5px] font-semibold text-ink hover:bg-surface"
            >
              Refresh
            </button>
            <button
              id="journeys-link-folder-btn"
              type="button"
              phx-click="open_link_modal"
              class="inline-flex h-8 items-center gap-1.5 rounded-control border border-border-strong bg-white px-2.5 text-[12.5px] font-semibold text-ink hover:bg-surface"
            >
              Link folder
            </button>
            <button
              :if={@writable?}
              id="journeys-discover-btn"
              type="button"
              phx-click="map_workspace_journeys"
              class="inline-flex h-8 items-center gap-1.5 rounded-control bg-cta px-3 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
            >
              Map journeys
            </button>
          </div>
        </div>

        <div
          :if={@live_action == :index}
          class="border-t border-border/80 bg-canvas/70"
        >
          <div class="mx-auto flex max-w-[1440px] flex-wrap items-center justify-between gap-3 px-6 py-2.5">
            <div class="flex items-center gap-4">
              <nav class="flex items-center gap-1" aria-label="Product graph section">
                <button
                  id="tab-journeys"
                  type="button"
                  phx-click="switch_tab"
                  phx-value-tab="journeys"
                  aria-current={if @tab == :journeys, do: "page", else: nil}
                  class={[
                    "rounded-control px-3 py-1.5 text-[13px] font-semibold transition-colors",
                    @tab == :journeys && "bg-white text-ink shadow-xs ring-1 ring-border",
                    @tab != :journeys && "text-muted hover:text-ink"
                  ]}
                >
                  Journeys ({length(@scoped_journeys)})
                </button>
                <button
                  id="tab-surfaces"
                  type="button"
                  phx-click="switch_tab"
                  phx-value-tab="surfaces"
                  aria-current={if @tab == :surfaces, do: "page", else: nil}
                  class={[
                    "rounded-control px-3 py-1.5 text-[13px] font-semibold transition-colors",
                    @tab == :surfaces && "bg-white text-ink shadow-xs ring-1 ring-border",
                    @tab != :surfaces && "text-muted hover:text-ink"
                  ]}
                >
                  Canonical Surfaces ({length(@scoped_surfaces)})
                </button>
              </nav>

              <div
                :if={@tab == :journeys}
                role="group"
                aria-label="Journeys view"
                class="inline-flex rounded-control border border-border bg-surface p-0.5 text-[12px] font-semibold"
              >
                <button
                  id="view-filmstrips-btn"
                  type="button"
                  phx-click="switch_view"
                  phx-value-view="filmstrips"
                  aria-pressed={to_string(@view == :filmstrips)}
                  class={[
                    "rounded-badge px-2.5 py-1 transition-colors",
                    @view == :filmstrips && "bg-white text-ink shadow-xs",
                    @view != :filmstrips && "text-muted hover:text-ink"
                  ]}
                >
                  Filmstrips
                </button>
                <button
                  id="view-map-btn"
                  type="button"
                  phx-click="switch_view"
                  phx-value-view="map"
                  aria-pressed={to_string(@view == :map)}
                  class={[
                    "rounded-badge px-2.5 py-1 transition-colors",
                    @view == :map && "bg-white text-ink shadow-xs",
                    @view != :map && "text-muted hover:text-ink"
                  ]}
                >
                  Connection Map
                </button>
                <button
                  id="view-table-btn"
                  type="button"
                  phx-click="switch_view"
                  phx-value-view="table"
                  aria-pressed={to_string(@view == :table)}
                  class={[
                    "rounded-badge px-2.5 py-1 transition-colors",
                    @view == :table && "bg-white text-ink shadow-xs",
                    @view != :table && "text-muted hover:text-ink"
                  ]}
                >
                  Table
                </button>
              </div>
            </div>

            <div class="flex flex-wrap items-center gap-2">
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
                  class="h-8 w-56 rounded-control border border-border-strong bg-white px-2.5 text-[12.5px] text-ink placeholder:text-sublabel focus:border-pine focus:outline-none"
                />
              </form>

              <form id="journeys-repo-form" phx-change="select_repo">
                <label for="journeys-repo-select" class="sr-only">Filter by repository</label>
                <select
                  id="journeys-repo-select"
                  name="repo"
                  class="h-8 rounded-control border border-border-strong bg-white px-2.5 font-mono text-[12px] text-ink focus:border-pine focus:outline-none"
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
        </div>
      </header>

      <div class="mx-auto flex w-full max-w-[1440px] flex-1 flex-col px-6 py-5">
        <%= cond do %>
          <% @live_action == :show and @detail_journey != nil -> %>
            <JourneyComponents.journey_detail_preview
              workspace={@workspace}
              detail={@detail_journey}
              selection={@detail_step_selection}
              connection={@detail_connection}
            />
          <% @all_journeys == [] and @all_surfaces == [] -> %>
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
          <% @view == :map -> %>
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

      <JourneyComponents.link_folder_modal
        :if={@modal == :link_folder}
        root_input={@root_input}
        has_custom_root?={is_binary(@settings && @settings.root_path)}
        error={@modal_error}
      />
    </main>
    """
  end
end
