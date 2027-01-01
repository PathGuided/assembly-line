defmodule FactoryHarnessUi.Qa.Handoffs do
  @moduledoc """
  Turns failing QA scenarios or failure groups into context-rich PAL Spec
  threads (single repository) or multi-repo Epics (when a failing `SCRN-###`
  surface sits on a cross-repo seam or a failure group spans multiple bound
  repositories).

  Every handoff checks fresh workspace write permissions (`DocBridge.writable?/1`)
  and embeds capture links, failing 4-pillar reasons, console/network errors,
  Product Graph journey/surface context, and `frozen:<id>@<16-hex>` refs.
  """

  alias FactoryHarnessUi.{Epics, Journeys, Qa, Repo, SpecFiles, Threads, Workspaces}
  alias FactoryHarnessUi.Journeys.Graph
  alias FactoryHarnessUi.Qa.{Run, ScenarioResult, Triage, Write}
  alias FactoryHarnessUi.Workspaces.Workspace

  @doc """
  Creates a scoped Spec thread (single repo) or multi-repo Epic for one failing
  `Qa.ScenarioResult`.
  """
  @spec spawn_fix_for_result(Workspace.t(), Run.t(), ScenarioResult.t(), keyword()) ::
          {:ok, %{kind: :spec, thread: Threads.Thread.t()}}
          | {:ok, %{kind: :epic, epic: Epics.Epic.t(), threads: [Threads.Thread.t()]}}
          | {:error, term()}
  def spawn_fix_for_result(
        %Workspace{} = ws,
        %Run{} = run,
        %ScenarioResult{} = result,
        opts \\ []
      ) do
    with :ok <- Write.writable(ws.id),
         %Workspace{} = fresh_ws <- Workspaces.get_workspace(ws.id),
         %Run{} = loaded_run <- Qa.get_run(fresh_ws.id, run.id),
         true <- result.qa_run_id == loaded_run.id do
      dispatch_handoff(fresh_ws, loaded_run, [result], nil, opts)
    else
      false -> {:error, :result_mismatch}
      nil -> {:error, :not_found}
      err -> err
    end
  end

  @doc """
  Creates a scoped Spec thread or multi-repo Epic for all failing scenarios in
  `run` sharing `group_key`.
  """
  @spec spawn_fix_for_group(Workspace.t(), Run.t(), String.t(), keyword()) ::
          {:ok, %{kind: :spec, thread: Threads.Thread.t()}}
          | {:ok, %{kind: :epic, epic: Epics.Epic.t(), threads: [Threads.Thread.t()]}}
          | {:error, term()}
  def spawn_fix_for_group(%Workspace{} = ws, %Run{} = run, group_key, opts \\ [])
      when is_binary(group_key) and group_key != "" do
    with :ok <- Write.writable(ws.id),
         %Workspace{} = fresh_ws <- Workspaces.get_workspace(ws.id),
         %Run{} = loaded_run <- Qa.get_run(fresh_ws.id, run.id) do
      matching =
        (loaded_run.scenario_results || [])
        |> Enum.filter(&(&1.status == "fail" and &1.failure_group_key == group_key))

      case matching do
        [] -> {:error, :not_found}
        results -> dispatch_handoff(fresh_ws, loaded_run, results, group_key, opts)
      end
    else
      nil -> {:error, :not_found}
      err -> err
    end
  end

  # --- Dispatch Logic -----------------------------------------------------

  defp dispatch_handoff(ws, run, results, group_key, opts) do
    graph = load_graph(ws.id)
    surface_ids = results |> Enum.map(& &1.screen_id) |> Enum.filter(&is_binary/1) |> Enum.uniq()
    repo_targets = resolve_target_repos(ws, run, graph, surface_ids, opts)

    case repo_targets do
      [] ->
        {:error, :no_bound_repository}

      [{repo_name, repo_path}] ->
        brief = build_brief(ws, run, results, graph, surface_ids, group_key, repo_name)
        title = build_title(run, results, group_key, nil)
        meta = build_metadata(run, results, surface_ids, group_key)

        with {:ok, thread} <- create_spec_thread(ws, repo_path, title, brief, meta, nil) do
          {:ok, %{kind: :spec, thread: thread}}
        end

      many ->
        epic_title = build_title(run, results, group_key, "Cross-Repo QA Fix")
        epic_goal = build_brief(ws, run, results, graph, surface_ids, group_key, nil)

        Repo.transact(fn ->
          with {:ok, epic} <-
                 Epics.create_epic(ws, %{
                   title: String.slice(epic_title, 0, 140),
                   goal: String.slice(epic_goal, 0, 500)
                 }),
               {:ok, threads} <-
                 create_epic_threads(
                   ws,
                   run,
                   results,
                   graph,
                   surface_ids,
                   group_key,
                   many,
                   epic.id
                 ) do
            {:ok, %{kind: :epic, epic: epic, threads: threads}}
          end
        end)
    end
  end

  defp create_epic_threads(ws, run, results, graph, surface_ids, group_key, targets, epic_id) do
    Enum.reduce_while(targets, {:ok, []}, fn {repo_name, repo_path}, {:ok, acc} ->
      brief = build_brief(ws, run, results, graph, surface_ids, group_key, repo_name)
      title = build_title(run, results, group_key, repo_name)
      meta = build_metadata(run, results, surface_ids, group_key)

      case create_spec_thread(ws, repo_path, title, brief, meta, epic_id) do
        {:ok, thread} -> {:cont, {:ok, acc ++ [thread]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp create_spec_thread(ws, repo_path, title, brief, meta, epic_id) do
    attrs =
      %{
        title: String.slice(title, 0, 140),
        thread_type: "spec",
        repo_path: repo_path
      }
      |> then(fn m -> if epic_id, do: Map.put(m, :epic_id, epic_id), else: m end)

    with {:ok, thread} <- Threads.create_thread(ws, attrs),
         {:ok, _msg} <-
           Threads.create_message(thread, %{
             role: "system",
             author: "QA Workbench",
             kind: "chat",
             body: brief,
             metadata: meta
           }) do
      _ = SpecFiles.write_file(thread, "qa-context.md", brief)
      {:ok, thread}
    end
  end

  # --- Target Repository Resolution (Single Repo vs Cross-Repo Seam) ------

  defp resolve_target_repos(ws, run, graph, surface_ids, opts) do
    bound_map =
      (ws.repo_paths || [])
      |> Enum.map(fn path -> {Path.basename(path), path} end)
      |> Map.new()

    explicit_repo = Keyword.get(opts, :repository)

    cond do
      is_binary(explicit_repo) and Map.has_key?(bound_map, explicit_repo) ->
        [{explicit_repo, Map.fetch!(bound_map, explicit_repo)}]

      graph != nil and surface_ids != [] ->
        direct_repos =
          surface_ids
          |> Enum.map(&get_in(graph.nodes_by_id, [&1, :repository]))
          |> Enum.filter(&is_binary/1)

        seam_repos =
          graph.edges
          |> Enum.filter(fn edge ->
            edge.kind == "cross_repo_seam" and
              (edge.from_surface_id in surface_ids or edge.to_surface_id in surface_ids)
          end)
          |> Enum.flat_map(fn edge ->
            [
              get_in(graph.nodes_by_id, [edge.from_surface_id, :repository]),
              edge.to_surface_id && get_in(graph.nodes_by_id, [edge.to_surface_id, :repository])
            ]
          end)
          |> Enum.filter(&is_binary/1)

        resolved =
          (direct_repos ++ seam_repos)
          |> Enum.uniq()
          |> Enum.filter(&Map.has_key?(bound_map, &1))
          |> Enum.map(&{&1, Map.fetch!(bound_map, &1)})

        if resolved != [], do: resolved, else: fallback_site_repo(ws, run, bound_map)

      true ->
        fallback_site_repo(ws, run, bound_map)
    end
  end

  defp fallback_site_repo(ws, run, bound_map) do
    site_repo = run.site && run.site.repository

    cond do
      is_binary(site_repo) and Map.has_key?(bound_map, site_repo) ->
        [{site_repo, Map.fetch!(bound_map, site_repo)}]

      is_list(ws.repo_paths) and ws.repo_paths != [] ->
        first = hd(ws.repo_paths)
        [{Path.basename(first), first}]

      true ->
        []
    end
  end

  defp load_graph(workspace_id) do
    case Journeys.workspace_graph(workspace_id) do
      {:ok, graph} -> graph
      _ -> nil
    end
  end

  # --- Markdown Brief Builder ---------------------------------------------

  defp build_title(run, [single], nil, nil) do
    suite_title = (run.suite && run.suite.title) || "QA"
    "Fix QA: #{single.title} (#{suite_title})"
  end

  defp build_title(run, [single], nil, repo_name) do
    suite_title = (run.suite && run.suite.title) || "QA"
    "Fix QA (#{repo_name}): #{single.title} (#{suite_title})"
  end

  defp build_title(run, _results, group_key, nil) do
    suite_title = (run.suite && run.suite.title) || "QA"
    "Fix QA Group: #{group_key} (#{suite_title})"
  end

  defp build_title(run, _results, group_key, repo_name) do
    suite_title = (run.suite && run.suite.title) || "QA"
    "Fix QA (#{repo_name}): #{group_key} (#{suite_title})"
  end

  defp build_metadata(run, results, surface_ids, group_key) do
    %{
      "kind" => "qa_handoff",
      "qa_run_id" => run.id,
      "suite_id" => run.suite_id,
      "journey_id" => run.suite && run.suite.journey_id,
      "surface_ids" => surface_ids,
      "scenario_ids" => Enum.map(results, & &1.scenario_id),
      "failure_group_key" => group_key
    }
  end

  defp build_brief(ws, run, results, graph, surface_ids, group_key, repo_focus) do
    suite = run.suite
    site = run.site
    frozen_ref = (suite && suite.frozen_dataset_ref) || (site && site.frozen_dataset_ref)

    blast_lines =
      if graph != nil and surface_ids != [] do
        radius = Graph.blast_radius(graph, surface_ids)
        journeys = Enum.join(radius.affected_journeys, ", ")

        [
          "- **Affected Surfaces:** #{Enum.join(surface_ids, ", ")}",
          "- **Affected Journeys:** #{if journeys == "", do: "none", else: journeys}"
        ]
      else
        []
      end

    scenario_sections =
      Enum.map(results, fn res ->
        graded = Triage.grade_pillars(res.pillars_json)

        failing_details =
          graded.failing_pillars
          |> Enum.map(fn p ->
            reason = get_in(graded.pillars, [p, :reason]) || "failed"
            "  - `#{p}`: #{reason}"
          end)
          |> Enum.join("\n")

        capture_line =
          if is_binary(res.capture_rel_path) do
            "- **Capture Preview:** `/workspaces/#{ws.id}/qa-runs/#{run.id}/captures/#{Path.basename(res.capture_rel_path)}`"
          else
            "- **Capture Preview:** unavailable"
          end

        console_lines =
          (res.console_errors_json || [])
          |> Enum.take(8)
          |> Enum.map(fn err ->
            "  - #{err["kind"] || "error"}: #{err["message"] || err["url"] || inspect(err)}"
          end)
          |> Enum.join("\n")

        """
        ### Scenario: #{res.title} (`#{res.scenario_id}`)
        - **Route:** `#{res.route || "/"}`#{if res.screen_id, do: " (`#{res.screen_id}`)", else: ""}
        #{capture_line}
        - **Failing Pillars:**
        #{if failing_details == "", do: "  - (status: #{res.status})", else: failing_details}
        #{if console_lines != "", do: "- **Console / Network Errors:**\n#{console_lines}", else: ""}
        """
        |> String.trim()
      end)
      |> Enum.join("\n\n")

    header_lines =
      [
        "# QA Failure Fix Context",
        "",
        "- **Suite:** #{(suite && suite.title) || "Suite ##{run.suite_id}"}",
        "- **QA Run:** `##{run.id}` (`/workspaces/#{ws.id}/qa/runs/#{run.id}`)",
        if(site, do: "- **Site:** #{site.name} (`#{site.base_url}`)", else: nil),
        if(suite && suite.journey_id, do: "- **Journey:** `#{suite.journey_id}`", else: nil),
        if(group_key, do: "- **Failure Group:** `#{group_key}`", else: nil),
        if(frozen_ref, do: "- **Frozen Dataset Ref:** `#{frozen_ref}`", else: nil),
        if(repo_focus, do: "- **Target Repository:** `#{repo_focus}`", else: nil)
      ]
      |> Enum.reject(&is_nil/1)

    (header_lines ++ blast_lines ++ ["", scenario_sections])
    |> Enum.join("\n")
    |> String.trim()
  end
end
