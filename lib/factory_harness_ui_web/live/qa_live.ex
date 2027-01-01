defmodule FactoryHarnessUiWeb.QaLive do
  @moduledoc """
  Unified QA Workbench LiveView (`/workspaces/:workspace_id/qa` and
  `/workspaces/:workspace_id/qa/runs/:run_id`).

  Two-tab Borderless Cool Mist workbench:
  - **Suites & Triage** (`?tab=suites`, default): Open P1s KPI (strictly from
    fresh completed runs), 4-pillar health strip, severity-ordered suites,
    scenario evidence inspector with SVG verified-pin overlays + Side-by-Side
    vs Design Baseline toggle, and one-click Spec/Epic handoffs.
  - **Sites & Sign-In** (`?tab=sites`): target site registry, optional Frozen
    Data binding, encrypted LocalVault `storageState` auth management, and
    non-destructive sign-in freshness checks.
  """
  use FactoryHarnessUiWeb, :live_view

  alias FactoryHarnessUi.{Journeys, Qa, Workspaces}
  alias FactoryHarnessUi.Journeys.Graph
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUiWeb.QaLive.Components, as: QaComponents

  @write_events ~w(
    run_suite
    cancel_run
    create_site
    delete_site
    save_auth_profile
    check_sign_in
    delete_auth_profile
    create_suite
    delete_suite
    spawn_fix
    spawn_group_fix
  )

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
          writable?: DocBridge.writable?(workspace),
          page_title: "QA Workbench · #{workspace.name}",
          notice: nil,
          error: Phoenix.Flash.get(socket.assigns.flash, :error),
          active_tab: :suites,
          repo_options: unique_repo_names(workspace),
          sites: [],
          suite_entries: [],
          open_p1s: 0,
          passing_suites: 0,
          # Triage selection
          selected_suite_id: nil,
          selected_run: nil,
          selected_scenario_id: nil,
          selected_result: nil,
          verified_pins: [],
          failure_groups: [],
          show_pins?: true,
          compare_baseline?: false,
          has_design_baseline?: false,
          inspector_tab: :pillars,
          product_context: nil,
          cross_repo_fix?: false,
          # Modals
          modal: nil,
          modal_error: nil,
          auth_site: nil,
          site_form: default_site_form(),
          suite_form: default_suite_form(),
          auth_json_input: ""
        )
        |> attach_hook(:qa_write_guard, :handle_event, &check_write_access/3)
        |> reload_all()

      {:ok, socket}
    else
      _ -> raise Ecto.NoResultsError, queryable: FactoryHarnessUi.Workspaces.Workspace
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tab = if params["tab"] == "sites", do: :sites, else: :suites

    socket =
      socket
      |> assign(active_tab: tab, modal: nil, modal_error: nil)
      |> reload_all()

    socket =
      case {socket.assigns.live_action, params["run_id"]} do
        {:show, raw_run_id} ->
          select_explicit_run(socket, raw_run_id, params["scenario"])

        _ ->
          select_default_or_requested(socket, params["suite"], params["scenario"])
      end

    {:noreply, socket}
  end

  @impl true
  def handle_info({:qa_updated, ws_id}, socket) do
    if ws_id == socket.assigns.workspace.id do
      socket =
        socket
        |> reload_all()
        |> refresh_selection()

      {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  # --- Navigation & View Events -------------------------------------------

  @impl true
  def handle_event("dismiss_notice", _params, socket) do
    {:noreply, assign(socket, notice: nil, error: nil)}
  end

  def handle_event("switch_tab", %{"tab" => tab}, socket) do
    ws_id = socket.assigns.workspace.id

    to =
      if tab == "sites",
        do: ~p"/workspaces/#{ws_id}/qa?tab=sites",
        else: ~p"/workspaces/#{ws_id}/qa"

    {:noreply, push_patch(socket, to: to)}
  end

  def handle_event("select_suite", %{"id" => raw_id}, socket) do
    case parse_positive_int(raw_id) do
      {:ok, suite_id} ->
        entry = Enum.find(socket.assigns.suite_entries, &(&1.id == suite_id))

        socket =
          if entry do
            run = entry.latest_run && Qa.get_run(socket.assigns.workspace.id, entry.latest_run.id)
            bind_selection(socket, suite_id, run, nil)
          else
            socket
          end

        {:noreply, socket}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("select_scenario", %{"id" => scenario_id}, socket) do
    {:noreply,
     bind_selection(
       socket,
       socket.assigns.selected_suite_id,
       socket.assigns.selected_run,
       scenario_id
     )}
  end

  def handle_event("select_inspector_tab", %{"tab" => tab}, socket) do
    parsed =
      case tab do
        "console" -> :console
        "context" -> :context
        _ -> :pillars
      end

    {:noreply, assign(socket, :inspector_tab, parsed)}
  end

  def handle_event("toggle_pins", _params, socket) do
    {:noreply, assign(socket, :show_pins?, not socket.assigns.show_pins?)}
  end

  def handle_event("toggle_baseline", _params, socket) do
    {:noreply, assign(socket, :compare_baseline?, not socket.assigns.compare_baseline?)}
  end

  # --- Modal Controls -----------------------------------------------------

  def handle_event("open_site_modal", _params, socket) do
    {:noreply, assign(socket, modal: :new_site, modal_error: nil, site_form: default_site_form())}
  end

  def handle_event("open_suite_modal", _params, socket) do
    first_site = List.first(socket.assigns.sites)

    form =
      default_suite_form()
      |> Map.put("site_id", if(first_site, do: to_string(first_site.id), else: ""))

    {:noreply, assign(socket, modal: :new_suite, modal_error: nil, suite_form: form)}
  end

  def handle_event("open_auth_modal", %{"site_id" => raw_id}, socket) do
    with {:ok, site_id} <- parse_positive_int(raw_id),
         %{} = site <- Qa.get_site(socket.assigns.workspace.id, site_id) do
      {:noreply,
       assign(socket,
         modal: :auth_session,
         auth_site: site,
         auth_json_input: "",
         modal_error: nil
       )}
    else
      _ -> {:noreply, set_error(socket, "Site not found.")}
    end
  end

  def handle_event("close_modal", _params, socket) do
    {:noreply, assign(socket, modal: nil, modal_error: nil, auth_site: nil, auth_json_input: "")}
  end

  # --- Site & Auth Mutations ----------------------------------------------

  def handle_event("create_site", %{"site" => params}, socket) do
    case Qa.create_site(socket.assigns.workspace, params) do
      {:ok, site} ->
        {:noreply,
         socket
         |> assign(modal: nil, modal_error: nil, site_form: default_site_form())
         |> reload_all()
         |> set_notice( "Registered site #{site.name}.")}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, site_form: params, modal_error: format_changeset(cs))}

      {:error, reason} ->
        {:noreply, assign(socket, site_form: params, modal_error: format_error(reason))}
    end
  end

  def handle_event("delete_site", %{"id" => raw_id}, socket) do
    with {:ok, site_id} <- parse_positive_int(raw_id),
         %{} = site <- Qa.get_site(socket.assigns.workspace.id, site_id),
         {:ok, _} <- Qa.delete_site(socket.assigns.workspace, site) do
      {:noreply,
       socket
       |> reload_all()
       |> refresh_selection()
       |> set_notice( "Deleted site #{site.name}.")}
    else
      {:error, reason} -> {:noreply, set_error(socket, format_error(reason))}
      _ -> {:noreply, set_error(socket, "Site not found.")}
    end
  end

  def handle_event("save_auth_profile", %{"storage_state" => raw_json}, socket) do
    case socket.assigns.auth_site do
      %{} = site ->
        case Qa.put_auth_profile(socket.assigns.workspace, site, String.trim(raw_json || "")) do
          {:ok, updated} ->
            {:noreply,
             socket
             |> assign(modal: nil, modal_error: nil, auth_site: nil, auth_json_input: "")
             |> reload_all()
             |> set_notice( "Encrypted auth session saved for #{updated.name}.")}

          {:error, reason} ->
            {:noreply, assign(socket, modal_error: format_error(reason))}
        end

      _ ->
        {:noreply, assign(socket, modal: nil, modal_error: nil)}
    end
  end

  def handle_event("check_sign_in", %{"site_id" => raw_id}, socket) do
    with {:ok, site_id} <- parse_positive_int(raw_id),
         %{} = site <- Qa.get_site(socket.assigns.workspace.id, site_id) do
      probe_opts = Application.get_env(:factory_harness_ui, :qa_sign_in_probe_opts, [])

      case Qa.check_site_sign_in(socket.assigns.workspace, site, probe_opts) do
        {:ok, %{status: status, detail: detail}} ->
          {:noreply,
           socket
           |> reload_all()
           |> set_notice( "Sign-in check (#{status}): #{detail}")}

        {:error, reason} ->
          {:noreply, set_error(socket, format_error(reason))}
      end
    else
      _ -> {:noreply, set_error(socket, "Site not found.")}
    end
  end

  def handle_event("delete_auth_profile", %{"site_id" => raw_id}, socket) do
    with {:ok, site_id} <- parse_positive_int(raw_id),
         %{} = site <- Qa.get_site(socket.assigns.workspace.id, site_id),
         {:ok, _} <- Qa.delete_auth_profile(socket.assigns.workspace, site) do
      {:noreply,
       socket
       |> reload_all()
       |> set_notice( "Cleared saved auth session for #{site.name}.")}
    else
      {:error, reason} -> {:noreply, set_error(socket, format_error(reason))}
      _ -> {:noreply, set_error(socket, "Site not found.")}
    end
  end

  # --- Suite, Run & Handoff Mutations -------------------------------------

  def handle_event("create_suite", %{"suite" => params}, socket) do
    scenario_id = String.trim(params["scenario_id"] || "home")
    scenario_name = String.trim(params["scenario_name"] || "Primary screen")
    scenario_route = String.trim(params["scenario_route"] || "/")
    scenario_screen = blank_to_nil(params["scenario_screen_id"])

    surface_ids =
      (params["surface_ids"] || "")
      |> String.split([",", " "], trim: true)
      |> then(fn list ->
        if scenario_screen, do: Enum.uniq(list ++ [scenario_screen]), else: list
      end)

    scenario =
      %{"id" => scenario_id, "name" => scenario_name, "route" => scenario_route}
      |> then(fn m ->
        if scenario_screen, do: Map.put(m, "screen_id", scenario_screen), else: m
      end)

    attrs = %{
      "site_id" => params["site_id"],
      "slug" => params["slug"],
      "title" => params["title"],
      "journey_id" => blank_to_nil(params["journey_id"]),
      "surface_ids_json" => surface_ids,
      "frozen_dataset_ref" => blank_to_nil(params["frozen_dataset_ref"]),
      "include_in_verification" => params["include_in_verification"] == "true",
      "scenarios_json" => [scenario]
    }

    case Qa.create_suite(socket.assigns.workspace, attrs) do
      {:ok, suite} ->
        {:noreply,
         socket
         |> assign(modal: nil, modal_error: nil, suite_form: default_suite_form())
         |> reload_all()
         |> bind_selection(suite.id, nil, nil)
         |> set_notice( "Created QA suite #{suite.title}.")}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, suite_form: params, modal_error: format_changeset(cs))}

      {:error, reason} ->
        {:noreply, assign(socket, suite_form: params, modal_error: format_error(reason))}
    end
  end

  def handle_event("delete_suite", %{"id" => raw_id}, socket) do
    with {:ok, suite_id} <- parse_positive_int(raw_id),
         %{} = suite <- Qa.get_suite(socket.assigns.workspace.id, suite_id),
         {:ok, _} <- Qa.delete_suite(socket.assigns.workspace, suite) do
      {:noreply,
       socket
       |> reload_all()
       |> refresh_selection()
       |> set_notice( "Deleted QA suite #{suite.title}.")}
    else
      {:error, reason} -> {:noreply, set_error(socket, format_error(reason))}
      _ -> {:noreply, set_error(socket, "Suite not found.")}
    end
  end

  def handle_event("run_suite", %{"id" => raw_id}, socket) do
    with {:ok, suite_id} <- parse_positive_int(raw_id),
         %{} = suite <- Qa.get_suite(socket.assigns.workspace.id, suite_id) do
      runner_opts = Application.get_env(:factory_harness_ui, :qa_runner_opts, [])

      case Qa.start_run(socket.assigns.workspace, suite, runner_opts) do
        {:ok, run} ->
          loaded = Qa.get_run(socket.assigns.workspace.id, run.id)

          {:noreply,
           socket
           |> reload_all()
           |> bind_selection(suite.id, loaded, nil)
           |> set_notice( "Started QA run ##{run.id} for #{suite.title}.")}

        {:error, reason} ->
          {:noreply, set_error(socket, format_error(reason))}
      end
    else
      _ -> {:noreply, set_error(socket, "Suite not found.")}
    end
  end

  def handle_event("cancel_run", %{"id" => raw_id}, socket) do
    with {:ok, run_id} <- parse_positive_int(raw_id),
         %{} = run <- Qa.get_run(socket.assigns.workspace.id, run_id),
         :ok <- Qa.cancel_run(run.id) do
      {:noreply,
       socket
       |> reload_all()
       |> refresh_selection()
       |> set_notice( "Cancelled QA run ##{run.id}.")}
    else
      {:error, reason} -> {:noreply, set_error(socket, format_error(reason))}
      _ -> {:noreply, set_error(socket, "QA run not found.")}
    end
  end

  def handle_event("spawn_fix", _params, socket) do
    case {socket.assigns.selected_run, socket.assigns.selected_result} do
      {%{} = run, %{} = res} ->
        case Qa.spawn_fix_for_result(socket.assigns.workspace, run, res) do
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

          {:error, reason} ->
            {:noreply, set_error(socket, format_error(reason))}
        end

      _ ->
        {:noreply, set_error(socket, "Select a failing scenario first.")}
    end
  end

  def handle_event("spawn_group_fix", %{"key" => group_key}, socket) do
    case socket.assigns.selected_run do
      %{} = run ->
        case Qa.spawn_fix_for_group(socket.assigns.workspace, run, group_key) do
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

          {:error, reason} ->
            {:noreply, set_error(socket, format_error(reason))}
        end

      _ ->
        {:noreply, set_error(socket, "No QA run selected.")}
    end
  end

  # --- State Reload & Selection Helpers -----------------------------------

  defp check_write_access(event, _params, socket) do
    if event in @write_events do
      case Workspaces.get_workspace(socket.assigns.workspace.id) do
        %{} = fresh ->
          writable? = DocBridge.writable?(fresh)
          socket = assign(socket, workspace: fresh, writable?: writable?)

          if writable? do
            {:cont, socket}
          else
            {:halt,
             deny_write(socket,
               "This workspace is read-only. Enable writes in workspace settings to modify QA."
             )}
          end

        nil ->
          {:halt, deny_write(socket, "Workspace not found.")}
      end
    else
      {:cont, socket}
    end
  end

  defp deny_write(socket, message) do
    socket
    |> assign(
      writable?: false,
      modal: nil,
      modal_error: nil,
      auth_site: nil,
      auth_json_input: "",
      site_form: default_site_form(),
      suite_form: default_suite_form()
    )
    |> set_error(message)
  end

  defp reload_all(socket) do
    ws = Workspaces.get_workspace(socket.assigns.workspace.id) || socket.assigns.workspace
    sites = Qa.list_sites(ws.id)
    entries = Qa.list_suite_triage_entries(ws.id)
    latest_runs = entries |> Enum.map(& &1.latest_run) |> Enum.reject(&is_nil/1)
    open_p1s = Qa.open_p1_count(latest_runs)
    passing_suites = Enum.count(latest_runs, &(&1.status == "passed"))

    assign(socket,
      workspace: ws,
      writable?: DocBridge.writable?(ws),
      sites: sites,
      suite_entries: entries,
      open_p1s: open_p1s,
      passing_suites: passing_suites
    )
  end

  defp select_explicit_run(socket, raw_run_id, scenario_param) do
    with {:ok, run_id} <- parse_positive_int(raw_run_id),
         %{} = run <- Qa.get_run(socket.assigns.workspace.id, run_id) do
      bind_selection(socket, run.suite_id, run, scenario_param)
    else
      _ ->
        # A direct request redirects before the LiveView connects. Only flash survives
        # that redirect, while a connected patch keeps the inline notice on this socket.
        message = "QA run was not found in this workspace."
        socket =
          if connected?(socket),
            do: set_error(socket, message),
            else: put_flash(socket, :error, message)

        push_patch(socket, to: ~p"/workspaces/#{socket.assigns.workspace.id}/qa")
    end
  end

  defp select_default_or_requested(socket, suite_param, scenario_param) do
    entries = socket.assigns.suite_entries

    chosen_entry =
      case parse_positive_int(suite_param) do
        {:ok, sid} -> Enum.find(entries, &(&1.id == sid))
        _ -> nil
      end ||
        case Qa.focal_selection(entries) do
          %{suite_id: sid} -> Enum.find(entries, &(&1.id == sid))
          _ -> List.first(entries)
        end

    case chosen_entry do
      nil ->
        bind_selection(socket, nil, nil, nil)

      entry ->
        run = entry.latest_run && Qa.get_run(socket.assigns.workspace.id, entry.latest_run.id)
        bind_selection(socket, entry.id, run, scenario_param)
    end
  end

  defp refresh_selection(socket) do
    ws_id = socket.assigns.workspace.id
    cur_run = socket.assigns.selected_run
    cur_suite = socket.assigns.selected_suite_id
    cur_scenario = socket.assigns.selected_scenario_id

    cond do
      cur_run != nil ->
        case Qa.get_run(ws_id, cur_run.id) do
          %{} = fresh_run -> bind_selection(socket, fresh_run.suite_id, fresh_run, cur_scenario)
          nil -> select_default_or_requested(socket, nil, nil)
        end

      cur_suite != nil ->
        entry = Enum.find(socket.assigns.suite_entries, &(&1.id == cur_suite))

        if entry do
          run = entry.latest_run && Qa.get_run(ws_id, entry.latest_run.id)
          bind_selection(socket, entry.id, run, cur_scenario)
        else
          select_default_or_requested(socket, nil, nil)
        end

      true ->
        select_default_or_requested(socket, nil, nil)
    end
  end

  defp bind_selection(socket, suite_id, run, requested_scenario_id) do
    results = (run && run.scenario_results) || []
    groups = Qa.group_failures(results)

    selection =
      Qa.scenario_selection(results, %{
        suite_id: suite_id,
        run_id: run && run.id,
        scenario_id: requested_scenario_id
      })

    selected_id = selection && selection.scenario_id
    selected_result = Enum.find(results, &(&1.scenario_id == selected_id))

    pins = compute_verified_pins(selected_result)

    {product_context, has_design_baseline?, cross_repo_fix?} =
      resolve_product_context(socket.assigns.workspace, selected_result)

    assign(socket,
      selected_suite_id: suite_id,
      selected_run: run,
      selected_scenario_id: selected_id,
      selected_result: selected_result,
      verified_pins: pins,
      failure_groups: groups,
      product_context: product_context,
      has_design_baseline?: has_design_baseline?,
      cross_repo_fix?: cross_repo_fix?,
      compare_baseline?:
        if(has_design_baseline?, do: socket.assigns.compare_baseline?, else: false)
    )
  end

  defp compute_verified_pins(nil), do: []

  defp compute_verified_pins(res) do
    if is_binary(res.capture_rel_path) and is_integer(res.capture_width) and
         is_integer(res.capture_height) do
      detail = %{
        selected_capture: res.capture_rel_path,
        capture_selection: :full,
        pillars: res.pillars_json || %{},
        pins: res.pins_json || []
      }

      preview = %{
        name: res.capture_rel_path,
        width: res.capture_width,
        height: res.capture_height
      }

      Qa.verified_pins(detail, preview)
    else
      []
    end
  end

  defp resolve_product_context(_ws, nil), do: {nil, false, false}
  defp resolve_product_context(_ws, %{screen_id: nil}), do: {nil, false, false}

  defp resolve_product_context(ws, %{screen_id: screen_id}) when is_binary(screen_id) do
    with {:ok, graph} <- Journeys.workspace_graph(ws.id),
         %{} = surface <- Map.get(graph.nodes_by_id, screen_id) do
      neighborhood = Graph.surface_neighborhood(graph, screen_id)
      radius = Graph.blast_radius(graph, [screen_id])

      has_design? =
        match?({:ok, _, _}, Journeys.resolve_capture(ws.id, screen_id, kind: :design))

      seam_repos =
        graph.edges
        |> Enum.filter(fn e ->
          e.kind == "cross_repo_seam" and
            (e.from_surface_id == screen_id or e.to_surface_id == screen_id)
        end)
        |> Enum.flat_map(fn e ->
          [
            get_in(graph.nodes_by_id, [e.from_surface_id, :repository]),
            e.to_surface_id && get_in(graph.nodes_by_id, [e.to_surface_id, :repository])
          ]
        end)
        |> Enum.filter(&is_binary/1)

      bound_names = MapSet.new(Enum.map(ws.repo_paths || [], &Path.basename/1))

      distinct_repos =
        ([surface.repository] ++ seam_repos)
        |> Enum.filter(&(is_binary(&1) and MapSet.member?(bound_names, &1)))
        |> Enum.uniq()

      ctx = %{
        surface: surface,
        neighborhood: neighborhood,
        blast_radius: radius
      }

      {ctx, has_design?, length(distinct_repos) > 1}
    else
      _ -> {nil, false, false}
    end
  end

  defp unique_repo_names(workspace) do
    (workspace.repo_paths || [])
    |> Enum.map(&Path.basename/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp default_site_form do
    %{
      "slug" => "",
      "name" => "",
      "base_url" => "http://localhost:4000",
      "health_path" => "/",
      "repository" => "",
      "frozen_dataset_ref" => ""
    }
  end

  defp default_suite_form do
    %{
      "site_id" => "",
      "slug" => "",
      "title" => "",
      "journey_id" => "",
      "surface_ids" => "",
      "frozen_dataset_ref" => "",
      "include_in_verification" => "false",
      "scenario_id" => "home",
      "scenario_name" => "Home loads",
      "scenario_route" => "/",
      "scenario_screen_id" => ""
    }
  end

  defp parse_positive_int(raw) when is_binary(raw) do
    case Integer.parse(raw) do
      {n, ""} when n > 0 -> {:ok, n}
      _ -> :error
    end
  end

  defp parse_positive_int(n) when is_integer(n) and n > 0, do: {:ok, n}
  defp parse_positive_int(_), do: :error

  defp blank_to_nil(val) when is_binary(val) do
    case String.trim(val) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_), do: nil

  defp format_changeset(cs) do
    Ecto.Changeset.traverse_errors(cs, fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {k, v}, acc ->
        String.replace(acc, "%{#{k}}", to_string(v))
      end)
    end)
    |> Enum.map(fn {field, msgs} -> "#{field}: #{Enum.join(msgs, ", ")}" end)
    |> Enum.join(" · ")
  end

  defp format_error(:read_only), do: "This workspace is read-only."
  defp format_error(:invalid_storage_state_json), do: "Auth session must be valid JSON."

  defp format_error(:invalid_storage_state_shape),
    do: "Auth session JSON must include a `cookies` array."

  defp format_error(:empty_storage_state), do: "Paste a Playwright storageState JSON payload."
  defp format_error(:site_not_found), do: "Select a valid site belonging to this workspace."

  defp format_error(:no_bound_repository),
    do: "Bind a repository to this workspace before creating a Spec/Epic."

  defp format_error(reason) when is_binary(reason), do: reason
  defp format_error(reason), do: "Operation failed: #{inspect(reason)}"

  @impl true
  def render(assigns) do
    failure_cta_active? =
      assigns.active_tab == :suites and assigns.writable? and not is_nil(assigns.selected_result) and
        assigns.selected_result.status in ["fail", "error"]

    header_primary? =
      is_nil(assigns.modal) and
        ((assigns.active_tab == :sites and assigns.sites != []) or
           (assigns.active_tab == :suites and assigns.suite_entries != [] and
              not failure_cta_active?))

    assigns =
      assigns
      |> assign(:failure_cta_active?, failure_cta_active?)
      |> assign(:header_primary?, header_primary?)

    ~H"""
    <div id="qa-page" class="flex h-screen w-screen overflow-hidden bg-white text-ink antialiased">
      <!-- 52px Workspace Rail -->
      <nav
        aria-label="Workspaces"
        class="flex w-[52px] shrink-0 flex-col items-center justify-between border-r border-border bg-surface py-3"
      >
        <div class="flex min-h-0 w-full flex-col items-center gap-2 overflow-y-auto pb-2">
          <.link
            navigate={~p"/"}
            title="Home"
            class="mb-1 flex h-8 w-8 shrink-0 items-center justify-center rounded-[9px]"
          >
            <.pal_brand_mark />
          </.link>
          <div :for={ws <- @workspaces} class="relative flex shrink-0 items-center justify-center">
            <span
              :if={ws.id == @workspace.id}
              class="absolute -left-[10px] h-4 w-[3px] rounded-r-full bg-pine"
              aria-hidden="true"
            >
            </span>
            <.link
              navigate={~p"/workspaces/#{ws.id}/qa"}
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
        <div class="flex shrink-0 flex-col items-center gap-1.5">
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
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              Journeys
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
              class="flex h-8 items-center justify-between rounded-control border border-pine-border bg-pine-bg px-2.5 font-semibold text-pine-fg"
            >
              <span>QA Suites</span>
              <span class="font-mono text-[10.5px]">{length(@suite_entries)}</span>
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
          <div class="flex min-w-0 items-center gap-2.5">
            <h1 class="truncate text-[17px] font-semibold tracking-[-0.02em] text-ink">
              QA Workbench
            </h1>
            <span
              :if={@open_p1s > 0}
              class="shrink-0 rounded-pill border border-error-border bg-error-bg px-2 py-0.5 font-mono text-[10.5px] font-semibold text-error-fg"
            >
              {@open_p1s} Open {if @open_p1s == 1, do: "P1", else: "P1s"}
            </span>
            <span
              :if={@suite_entries != []}
              class="hidden shrink-0 rounded-pill bg-canvas px-2 py-0.5 font-mono text-[10.5px] text-muted ring-1 ring-border sm:inline"
            >
              {@passing_suites} / {length(@suite_entries)} passing
            </span>
          </div>

          <div class="flex shrink-0 items-center gap-2">
            <button
              :if={@active_tab == :sites and @writable?}
              id="open-new-site-btn"
              type="button"
              phx-click="open_site_modal"
              class={[
                "inline-flex h-8 cursor-pointer items-center rounded-control px-3.5 text-[12.5px] font-semibold",
                @header_primary? && "bg-cta text-white hover:bg-cta-hover",
                !@header_primary? &&
                  "border border-border-strong bg-white text-ink hover:bg-canvas"
              ]}
            >
              Register site
            </button>
            <button
              :if={@active_tab == :suites and @writable? and @sites != []}
              id="open-new-suite-btn"
              type="button"
              phx-click="open_suite_modal"
              class={[
                "inline-flex h-8 cursor-pointer items-center rounded-control px-3.5 text-[12.5px] font-semibold",
                @header_primary? && "bg-cta text-white hover:bg-cta-hover",
                !@header_primary? &&
                  "border border-border-strong bg-white text-ink hover:bg-canvas"
              ]}
            >
              New suite
            </button>
          </div>
        </header>

        <!-- Seam-aligned 42px Underline Tab Bar -->
        <div class="flex h-[42px] shrink-0 items-center justify-between gap-4 border-b border-border bg-canvas/55 px-6">
          <div class="flex h-full items-stretch gap-5" role="tablist" aria-label="QA workbench views">
            <button
              id="qa-tab-suites"
              type="button"
              role="tab"
              aria-selected={to_string(@active_tab == :suites)}
              phx-click="switch_tab"
              phx-value-tab="suites"
              class={[
                "flex h-full cursor-pointer items-center border-b-2 text-[12.5px] transition-colors",
                @active_tab == :suites && "border-pine font-semibold text-pine-fg",
                @active_tab != :suites && "border-transparent font-medium text-muted hover:text-ink"
              ]}
            >
              Suites &amp; Triage ({length(@suite_entries)})
            </button>
            <button
              id="qa-tab-sites"
              type="button"
              role="tab"
              aria-selected={to_string(@active_tab == :sites)}
              phx-click="switch_tab"
              phx-value-tab="sites"
              class={[
                "flex h-full cursor-pointer items-center border-b-2 text-[12.5px] transition-colors",
                @active_tab == :sites && "border-pine font-semibold text-pine-fg",
                @active_tab != :sites && "border-transparent font-medium text-muted hover:text-ink"
              ]}
            >
              Sites &amp; Sign-In ({length(@sites)})
            </button>
          </div>
          <span
            :if={@active_tab == :suites and not is_nil(@selected_run)}
            class="hidden truncate font-mono text-[11px] text-muted sm:inline"
          >
            Run #{@selected_run.id} · {@selected_run.status}
          </span>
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

        <!-- Main Body -->
        <%= if @active_tab == :sites do %>
          <div class="min-h-0 flex-1 overflow-y-auto px-6 py-5">
            <div class="mx-auto max-w-[1040px]">
              <QaComponents.sites_view
                workspace={@workspace}
                writable?={@writable?}
                sites={@sites}
                modal_open?={not is_nil(@modal)}
              />
            </div>
          </div>
        <% else %>
          <div class="flex min-h-0 flex-1 flex-col overflow-hidden">
            <QaComponents.suites_triage_view
              workspace={@workspace}
              writable?={@writable?}
              sites={@sites}
              suite_entries={@suite_entries}
              open_p1s={@open_p1s}
              passing_suites={@passing_suites}
              selected_suite_id={@selected_suite_id}
              selected_run={@selected_run}
              selected_scenario_id={@selected_scenario_id}
              selected_result={@selected_result}
              verified_pins={@verified_pins}
              failure_groups={@failure_groups}
              show_pins?={@show_pins?}
              compare_baseline?={@compare_baseline?}
              has_design_baseline?={@has_design_baseline?}
              inspector_tab={@inspector_tab}
              product_context={@product_context}
              cross_repo_fix?={@cross_repo_fix?}
              modal_open?={not is_nil(@modal)}
            />
          </div>
        <% end %>

        <QaComponents.new_site_modal
          :if={@modal == :new_site}
          form={@site_form}
          repo_options={@repo_options}
          error={@modal_error}
        />

        <QaComponents.new_suite_modal
          :if={@modal == :new_suite}
          form={@suite_form}
          sites={@sites}
          error={@modal_error}
        />

        <QaComponents.auth_session_modal
          :if={@modal == :auth_session and not is_nil(@auth_site)}
          site={@auth_site}
          auth_json={@auth_json_input}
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
end
