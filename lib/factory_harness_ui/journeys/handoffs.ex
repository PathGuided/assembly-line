defmodule FactoryHarnessUi.Journeys.Handoffs do
  @moduledoc """
  Context-rich factory handoffs from User Journeys, Steps, Seams, and Canonical
  Surfaces into Design threads, Spec threads, Batch Refinement, and multi-repo
  Epics.

  Every mutating action checks `Sync.DocBridge.writable?/1` and resolves target
  repositories strictly against the workspace's bound `repo_paths`.
  """

  import Ecto.Query

  alias FactoryHarnessUi.{
    DesignArtifacts,
    DesignSystems,
    Epics,
    Journeys,
    Repo,
    SpecFiles,
    Threads,
    WorkspaceFiles,
    Workspaces
  }

  alias FactoryHarnessUi.Journeys.{Graph, State, Store, Surface}
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUi.Threads.{Thread, Verification}
  alias FactoryHarnessUi.Workspaces.Workspace

  # --- Surface Polish Update (CAS-guarded) --------------------------------

  @spec update_surface_polish(Workspace.t() | pos_integer(), String.t(), String.t(), keyword()) ::
          {:ok, %{surface: Surface.t(), digest: String.t()}} | {:error, term()}
  def update_surface_polish(%Workspace{} = ws, surface_id, new_state, opts \\ [])
      when is_binary(surface_id) and is_binary(new_state) do
    with {:ok, ws} <- writable_workspace(ws),
         true <- new_state in Surface.polish_states(),
         {:ok, %{record: record, doc: doc, digest: digest}} <-
           Journeys.get_surface(ws, surface_id),
         %{"screen_id" => id} when id == record.screen_id <- doc,
         slug when slug == record.slug <- doc["slug"] || record.slug,
         ^digest <- Keyword.get(opts, :expected_sha256, digest) do
      polish = if is_map(doc["polish"]), do: doc["polish"], else: %{}

      updated_doc =
        Map.merge(doc, %{
          "slug" => record.slug,
          "polish" => Map.put(polish, "state", new_state),
          "polish_state" => new_state
        })

      Journeys.upsert_surface(ws, updated_doc, expected_sha256: digest)
    else
      false -> {:error, :invalid_polish_state}
      {:error, _} = error -> error
      _ -> {:error, :conflict}
    end
  end

  # --- 1. Design / Redesign Surface (Connected Context) -------------------

  @spec spawn_design_for_surface(Workspace.t(), String.t(), keyword()) ::
          {:ok, Thread.t()} | {:error, term()}
  def spawn_design_for_surface(%Workspace{} = ws, surface_id, opts \\ [])
      when is_binary(surface_id) do
    with {:ok, ws} <- writable_workspace(ws),
         :ok <- check_member(ws, Keyword.get(opts, :journey_id), surface_id),
         {:ok, %{record: surface, doc: owner_doc}} <- Journeys.get_surface(ws, surface_id),
         {:ok, graph} <- current_graph(ws),
         {:ok, repo_path} <- resolve_repo_path(ws, surface.repository) do
      neighborhood = Graph.surface_neighborhood(graph, surface.screen_id)
      radius = Graph.blast_radius(graph, [surface.screen_id])
      journey_id = Keyword.get(opts, :journey_id)
      brief = build_surface_design_brief(surface, owner_doc, neighborhood, radius, journey_id)

      design_system = resolve_design_system(ws, repo_path)
      slug = unique_design_slug(surface.slug)

      with {:ok, pkg_path} <-
             DesignArtifacts.scaffold_package(ws, %{
               slug: slug,
               title: "#{surface.name} (#{surface.screen_id})",
               design_type: :screens,
               design_system: design_system && design_system.slug,
               brief: brief
             }) do
        attrs = %{
          title: "Design: #{surface.name} (#{surface.screen_id})",
          thread_type: "design",
          repo_path: repo_path,
          design_system_id: design_system && design_system.id,
          design_package_path: pkg_path
        }

        meta = %{
          "kind" => "journey_handoff",
          "surface_id" => surface.screen_id,
          "journey_id" => journey_id,
          "affected_journeys" => radius.affected_journeys
        }

        case create_one(ws, {attrs, brief, meta}) do
          {:ok, thread} ->
            {:ok, thread}

          {:error, _} = error ->
            # scaffold_package created this fresh directory exclusively for this attempt.
            File.rm_rf(pkg_path)
            error
        end
      end
    end
  end

  # --- 2. Create Spec for Journey Step / Surface --------------------------

  @spec spawn_spec_for_step(Workspace.t(), String.t() | nil, String.t(), keyword()) ::
          {:ok, Thread.t()} | {:error, term()}
  def spawn_spec_for_step(%Workspace{} = ws, journey_id, surface_id, opts \\ [])
      when is_binary(surface_id) do
    with {:ok, ws} <- writable_workspace(ws),
         {:ok, %{record: surface, doc: owner_doc}} <- Journeys.get_surface(ws, surface_id),
         {:ok, repo_path} <- resolve_repo_path(ws, surface.repository),
         :ok <- check_member(ws, journey_id, surface_id),
         {:ok, graph} <- current_graph(ws) do
      neighborhood = Graph.surface_neighborhood(graph, surface.screen_id)
      radius = Graph.blast_radius(graph, [surface.screen_id])
      journey_ctx = journey_id && load_journey_opt(ws, journey_id)
      epic_id = Keyword.get(opts, :epic_id)

      body =
        build_step_spec_brief(surface, owner_doc, journey_ctx, neighborhood, radius)

      meta = %{
        "kind" => "journey_handoff",
        "surface_id" => surface.screen_id,
        "journey_id" => journey_id,
        "affected_journeys" => radius.affected_journeys
      }

      title = "Spec: #{surface.name} (#{surface.screen_id})"
      create_one(ws, spec_plan(ws, repo_path, title, body, meta, epic_id))
    end
  end

  # --- 3. Fix Seam (Single-Repo Spec OR Cross-Repo Epic) ------------------

  @spec spawn_spec_for_seam(Workspace.t(), String.t(), String.t(), keyword()) ::
          {:ok, %{kind: :spec, thread: Thread.t()}}
          | {:ok, %{kind: :epic, epic: Epics.Epic.t(), threads: [Thread.t()]}}
          | {:error, term()}
  def spawn_spec_for_seam(%Workspace{} = ws, journey_id, edge_key, opts \\ [])
      when is_binary(journey_id) and is_binary(edge_key) do
    with {:ok, ws} <- writable_workspace(ws),
         {:ok, graph} <- current_graph(ws),
         %{} = edge <-
           Enum.find(graph.edges, &(&1.edge_key == edge_key and &1.journey_id == journey_id)) do
      from_node = Map.get(graph.nodes_by_id, edge.from_surface_id)
      to_node = edge.to_surface_id && Map.get(graph.nodes_by_id, edge.to_surface_id)

      repos =
        [from_node && from_node.repository, to_node && to_node.repository]
        |> Enum.filter(&(is_binary(&1) and &1 != ""))
        |> Enum.uniq()

      bound_pairs =
        repos
        |> Enum.flat_map(fn alias_name ->
          case resolve_repo_path(ws, alias_name) do
            {:ok, path} -> [{alias_name, path}]
            _ -> []
          end
        end)

      chosen_repo = Keyword.get(opts, :repository)

      targets =
        Enum.filter(bound_pairs, fn {name, _} -> is_nil(chosen_repo) or name == chosen_repo end)

      missing? =
        is_nil(from_node) or (not is_nil(edge.to_surface_id) and is_nil(to_node)) or
          Enum.any?([from_node, to_node], &(&1 && &1.repository in [nil, ""]))

      if missing? or targets == [] or length(bound_pairs) != length(repos) do
        {:error, :unbound_repository}
      else
        plans =
          Enum.map(targets, fn {name, path} ->
            body = build_seam_brief(journey_id, edge, from_node, to_node, name)
            title = "Seam (#{name}): #{edge.from_surface_id} → #{edge.to_surface_id || "exit"}"

            meta = %{
              "kind" => "journey_seam_handoff",
              "journey_id" => journey_id,
              "edge_key" => edge.edge_key,
              "from_surface_id" => edge.from_surface_id,
              "to_surface_id" => edge.to_surface_id
            }

            spec_plan(ws, path, title, body, meta)
          end)

        case plans do
          [plan] ->
            with {:ok, thread} <- create_one(ws, plan), do: {:ok, %{kind: :spec, thread: thread}}

          _ ->
            title = "Seam: #{from_node.name} → #{to_node.name}"
            goal = build_seam_brief(journey_id, edge, from_node, to_node, nil)
            create_epic_specs(ws, title, goal, plans)
        end
      end
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  # --- 4. Batch Refinement (Repo-Grouped, Cap 16) -------------------------

  @spec spawn_refine_batch(Workspace.t(), String.t() | nil, [String.t()], keyword()) ::
          {:ok, %{thread: Thread.t(), plan: map()}} | {:error, term()}
  def spawn_refine_batch(%Workspace{} = ws, journey_id, surface_ids, opts \\ [])
      when is_list(surface_ids) do
    with {:ok, ws} <- writable_workspace(ws),
         surfaces = Journeys.list_surfaces(ws),
         :ok <- check_flagged(ws, journey_id, surfaces, surface_ids),
         bound_aliases =
           surfaces
           |> Enum.map(& &1.repository)
           |> Enum.uniq()
           |> Enum.filter(&match?({:ok, _}, resolve_repo_path(ws, &1))),
         {:ok, plan} <-
           State.refinement_plan(
             surfaces,
             surface_ids,
             bound_repositories: bound_aliases,
             journey_id: journey_id,
             repository: Keyword.get(opts, :repository)
           ),
         {:ok, repo_path} <- resolve_repo_path(ws, plan.repository),
         {:ok, graph} <- current_graph(ws) do
      selected_surfaces =
        Enum.filter(surfaces, &(&1.screen_id in plan.surface_ids))

      radius = Graph.blast_radius(graph, plan.surface_ids)
      body = build_batch_refine_brief(plan, selected_surfaces, radius)

      title =
        if journey_id do
          "Refine #{journey_id} (#{plan.repository} · #{length(plan.surface_ids)} screens)"
        else
          "Refine #{plan.repository} (#{length(plan.surface_ids)} screens)"
        end

      meta = %{
        "kind" => "journey_refine_batch",
        "journey_id" => journey_id,
        "repository" => plan.repository,
        "surface_ids" => plan.surface_ids
      }

      with {:ok, thread} <- create_one(ws, spec_plan(ws, repo_path, title, body, meta)) do
        {:ok, %{thread: thread, plan: plan}}
      end
    end
  end

  # --- 5. Create Multi-Repo Epic for Entire Journey -----------------------

  @spec spawn_epic_for_journey(Workspace.t(), String.t(), keyword()) ::
          {:ok, %{epic: Epics.Epic.t(), threads: [Thread.t()], excluded_repos: [String.t()]}}
          | {:error, term()}
  def spawn_epic_for_journey(%Workspace{} = ws, journey_id, _opts \\ [])
      when is_binary(journey_id) do
    with {:ok, ws} <- writable_workspace(ws),
         {:ok, detail} <- Journeys.get_journey(ws, journey_id),
         {:ok, graph} <- current_graph(ws) do
      surfaces = Journeys.list_surfaces(ws)
      surfaces_by_id = Map.new(surfaces, &{&1.screen_id, &1})

      journey_surfaces =
        (detail.record.surface_ids_json || [])
        |> Enum.uniq()
        |> Enum.map(&Map.get(surfaces_by_id, &1))
        |> Enum.reject(&is_nil/1)

      grouped = Enum.group_by(journey_surfaces, &(&1.repository || "unassigned"))

      {bound_groups, excluded_repos} =
        Enum.reduce(grouped, {[], []}, fn {repo_name, repo_surfaces}, {bound, excl} ->
          case resolve_repo_path(ws, repo_name) do
            {:ok, repo_path} -> {[{repo_name, repo_path, repo_surfaces} | bound], excl}
            _ -> {bound, [repo_name | excl]}
          end
        end)

      bound_groups = Enum.sort_by(bound_groups, &elem(&1, 0))

      if bound_groups == [] or excluded_repos != [] or
           length(journey_surfaces) != length(Enum.uniq(detail.record.surface_ids_json || [])) do
        {:error, :no_bound_repositories}
      else
        journey_edges = Enum.filter(graph.edges, &(&1.journey_id == detail.record.journey_id))
        goal = build_journey_epic_goal(detail, journey_edges)

        plans =
          Enum.map(bound_groups, fn {repo_name, repo_path, repo_surfaces} ->
            body = build_journey_repo_spec_brief(detail, repo_name, repo_surfaces, journey_edges)

            meta = %{
              "kind" => "journey_handoff",
              "journey_id" => detail.record.journey_id,
              "repository" => repo_name,
              "surface_ids" => Enum.map(repo_surfaces, & &1.screen_id)
            }

            spec_plan(ws, repo_path, "#{detail.record.journey_id} · #{repo_name}", body, meta)
          end)

        create_epic_specs(ws, "#{detail.record.journey_id}: #{detail.record.title}", goal, plans)
      end
    end
  end

  # --- Linked Verification Receipts Lookup --------------------------------

  @spec surface_verifications(Workspace.t() | pos_integer(), Surface.t()) :: [Verification.t()]
  def surface_verifications(%Workspace{id: id}, surface), do: surface_verifications(id, surface)

  def surface_verifications(workspace_id, %Surface{repository: repo})
      when is_integer(workspace_id) and is_binary(repo) and repo != "" do
    ws = Workspaces.get_workspace(workspace_id)

    matching_paths =
      case ws && resolve_repo_path(ws, repo) do
        {:ok, path} -> [path]
        _ -> []
      end

    if matching_paths == [] do
      []
    else
      from(v in Verification,
        join: t in Thread,
        on: t.id == v.thread_id,
        where: t.workspace_id == ^workspace_id and t.repo_path in ^matching_paths,
        order_by: [desc: v.inserted_at],
        limit: 5,
        preload: [:thread]
      )
      |> Repo.all()
    end
  end

  def surface_verifications(_, _), do: []

  # --- Private helpers & Markdown brief compilers -------------------------

  defp writable_workspace(ws) do
    case Workspaces.get_workspace(ws.id) do
      nil -> {:error, :not_found}
      current -> if DocBridge.writable?(current), do: {:ok, current}, else: {:error, :read_only}
    end
  end

  # Never combine a fresh connection graph with repository bindings from a stale index.
  @doc false
  def current_graph(ws) do
    with %{digest: digest} <- Journeys.get_settings(ws),
         {:ok, root} <- Journeys.root_dir(ws),
         {:ok, %{digest: ^digest} = corpus} <- Store.load_all(root) do
      {:ok, Graph.build(corpus.surfaces, corpus.journeys)}
    else
      _ -> {:error, :stale_graph}
    end
  end

  defp check_member(_ws, nil, _sid), do: :ok

  defp check_member(ws, jid, sid) do
    with {:ok, detail} <- Journeys.get_journey(ws, jid) do
      if sid in detail.record.surface_ids_json, do: :ok, else: {:error, :not_found}
    end
  end

  defp check_flagged(ws, jid, surfaces, ids) do
    with {:ok, detail} <- Journeys.get_journey(ws, jid) do
      eligible = State.flagged_step_targets(detail.steps, surfaces).surface_ids

      if ids != [] and Enum.all?(ids, &(&1 in eligible)),
        do: :ok,
        else: {:error, :stale_selection}
    end
  end

  @doc false
  def resolve_repo_path(ws, name) do
    aliases =
      for checkout <- WorkspaceFiles.workspace_checkouts(ws.id),
          checkout.repo == name,
          do: checkout.root

    paths =
      Enum.filter(ws.repo_paths, fn path ->
        path == name or Path.basename(path) == name or Path.expand(path) in aliases
      end)

    case Enum.uniq(paths) do
      [path] -> if File.dir?(path), do: {:ok, path}, else: {:error, :unbound_repository}
      _ -> {:error, :unbound_repository}
    end
  end

  defp resolve_design_system(%Workspace{} = ws, repo_path) do
    id = Map.get(ws.repo_design_system_map || %{}, repo_path) || ws.default_design_system_id
    if is_integer(id), do: Enum.find(DesignSystems.list(ws), &(&1.id == id)), else: nil
  end

  defp load_journey_opt(ws, jid) do
    case Journeys.get_journey(ws, jid) do
      {:ok, detail} -> detail
      _ -> nil
    end
  end

  defp unique_design_slug(base) do
    clean =
      (base || "surface")
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9-]+/, "-")
      |> String.trim("-")
      |> String.slice(0, 36)

    "#{clean}-#{System.unique_integer([:positive])}"
  end

  defp spec_plan(ws, path, title, body, meta, epic_id \\ nil) do
    design = resolve_design_system(ws, path)

    attrs = %{
      title: title,
      thread_type: "spec",
      repo_path: path,
      epic_id: epic_id,
      design_system_id: design && design.id
    }

    {attrs, body, meta}
  end

  defp create_one(ws, plan) do
    Repo.transact(fn ->
      with {:ok, [thread]} <- create_threads(ws, [plan], nil), do: {:ok, thread}
    end)
  end

  defp create_epic_specs(ws, title, goal, plans) do
    Repo.transact(fn ->
      with {:ok, epic} <-
             Epics.create_epic(ws, %{
               title: String.slice(title, 0, 140),
               goal: String.slice(goal, 0, 500)
             }),
           {:ok, threads} <- create_threads(ws, plans, epic.id) do
        {:ok, %{kind: :epic, epic: epic, threads: threads, excluded_repos: []}}
      end
    end)
  end

  # SQLite rolls back the rows. Unwind only files created in new thread directories.
  defp create_threads(_, [], _), do: {:ok, []}

  defp create_threads(ws, [{attrs, body, meta} | rest], epic_id) do
    attrs = if epic_id, do: Map.put(attrs, :epic_id, epic_id), else: attrs

    with {:ok, thread} <- Threads.create_thread(ws, attrs) do
      with {:ok, _} <-
             Threads.create_message(thread, %{
               role: "system",
               author: "Product Graph",
               kind: "chat",
               body: body,
               metadata: meta
             }),
           :ok <- write_context(thread, body) do
        case create_threads(ws, rest, epic_id) do
          {:ok, others} ->
            {:ok, [thread | others]}

          {:error, _} = error ->
            if thread.thread_type == "spec",
              do: SpecFiles.delete_file(thread, "journey-context.md")

            File.rmdir(thread.spec_dir)
            error
        end
      else
        {:error, _} = error ->
          File.rmdir(thread.spec_dir)
          error
      end
    end
  end

  defp write_context(%Thread{thread_type: "design"}, _), do: :ok

  defp write_context(thread, body) do
    with {:ok, _} <- SpecFiles.write_file(thread, "journey-context.md", body, :create), do: :ok
  end

  defp build_surface_design_brief(surface, owner_doc, neighborhood, radius, journey_id) do
    triage = triage_notes(owner_doc)

    """
    # Connected Design Brief: #{surface.name} (`#{surface.screen_id}`)

    - **Repository:** `#{surface.repository || "unassigned"}`
    - **Route:** `#{surface.route_pattern || surface.slug}`
    - **Implementation status:** `#{surface.implementation_status}` · **Polish:** `#{surface.polish_state}`
    #{if journey_id, do: "- **Originating journey:** `#{journey_id}`\n", else: ""}- **Affected journeys (blast radius):** #{format_list(radius.affected_journeys, "none")}
    #{if radius.multi_repo?, do: "- **Multi-repo seam warning:** Changes here touch cross-repository transitions across #{Enum.join(radius.touched_repositories, ", ")}.\n", else: ""}
    ## Arriving From (Upstream Screens & CTAs)
    #{format_edges_md(neighborhood.upstream_edges, :upstream)}

    ## Continuing To (Downstream Screens & Seams)
    #{format_edges_md(neighborhood.downstream_edges, :downstream)}

    ## User-Facing Promises
    #{format_bullets(surface.promises_json || [], "No promises recorded yet.")}

    ## Polish & Triage Notes
    #{format_bullets(triage, "No triage notes.")}
    """
    |> String.trim()
  end

  defp build_step_spec_brief(surface, owner_doc, journey_ctx, neighborhood, radius) do
    triage = triage_notes(owner_doc)

    journey_header =
      if journey_ctx do
        "- **Journey:** `#{journey_ctx.record.journey_id}` — #{journey_ctx.record.title} (Actor: #{journey_ctx.record.actor || "unspecified"})\n"
      else
        ""
      end

    """
    # Surface Implementation Brief: #{surface.name} (`#{surface.screen_id}`)

    #{journey_header}- **Repository:** `#{surface.repository || "unassigned"}`
    - **Route:** `#{surface.route_pattern || surface.slug}`
    - **Design baseline:** `#{surface.design_package_path || "none"}` #{if surface.design_screen_id, do: "(screen `#{surface.design_screen_id}`)", else: ""}
    - **Shared by journeys:** #{format_list(radius.affected_journeys, "none")}

    ## Promises
    #{format_bullets(surface.promises_json || [], "No promises recorded.")}

    ## Source Files
    #{format_bullets(surface.source_files_json || [], "Inspect repository routes for this screen.")}

    ## Upstream & Downstream Connections
    ### Arriving from
    #{format_edges_md(neighborhood.upstream_edges, :upstream)}

    ### Continuing to
    #{format_edges_md(neighborhood.downstream_edges, :downstream)}

    ## Polish & Triage Notes
    #{format_bullets(triage, "No open triage notes.")}
    """
    |> String.trim()
  end

  defp build_seam_brief(journey_id, edge, from_node, to_node, scoped_repo) do
    """
    # Cross-Screen Seam Brief (`#{journey_id}`)

    - **Transition:** `#{(from_node && from_node.name) || edge.from_surface_id}` (`#{edge.from_surface_id}`, repo `#{from_node && from_node.repository}`) → `#{(to_node && to_node.name) || edge.to_surface_id || "Exit"}` (`#{edge.to_surface_id || "exit"}`, repo `#{to_node && to_node.repository}`)
    - **Connection kind:** `#{edge.kind}`#{if edge.channel, do: " (`#{edge.channel}`)", else: ""}
    - **Trigger CTA:** #{if edge.trigger_cta, do: "\"#{edge.trigger_cta}\"", else: "unspecified"}
    #{if scoped_repo, do: "- **Scoped repository:** `#{scoped_repo}`\n", else: ""}
    ## Context Continuity
    - **Established:** #{format_list(edge.context_established, "none")}
    - **Required by destination:** #{format_list(edge.context_required, "none")}
    - **Context lost / risks:** #{format_list(edge.context_lost, "none")}

    ## Code Citations
    #{format_bullets(edge.citations, "Trace both sides of this transition in repository code.")}
    """
    |> String.trim()
  end

  defp build_batch_refine_brief(plan, surfaces, radius) do
    rows =
      Enum.map_join(surfaces, "\n", fn s ->
        "- **`#{s.screen_id}` #{s.name}** (`#{s.route_pattern || s.slug}`) — promises: #{length(s.promises_json || [])}, triage notes: #{s.ai_triage_count}"
      end)

    """
    # Batch Surface Refinement (`#{plan.repository}`)

    - **Journey:** `#{plan.journey_id || "workspace"}`
    - **Repository:** `#{plan.repository}`
    - **Target surfaces (#{length(plan.surface_ids)}):** #{Enum.join(plan.surface_ids, ", ")}
    - **Affected journeys:** #{format_list(radius.affected_journeys, "none")}

    ## Surfaces to Refine
    #{rows}
    """
    |> String.trim()
  end

  defp build_journey_epic_goal(detail, edges) do
    seams = Enum.filter(edges, &(&1.kind in ["cross_repo_seam", "external_seam"]))

    """
    End-to-end journey `#{detail.record.journey_id}` (#{detail.record.title}).
    Actor: #{detail.record.actor || "unspecified"}.
    Steps: #{detail.record.step_count}, Cross-repo/external seams: #{length(seams)}.
    #{if detail.record.outcome, do: "Outcome: #{detail.record.outcome}", else: ""}
    """
    |> String.trim()
  end

  defp build_journey_repo_spec_brief(detail, repo_name, repo_surfaces, journey_edges) do
    ids = MapSet.new(repo_surfaces, & &1.screen_id)

    relevant_edges =
      Enum.filter(journey_edges, fn e ->
        MapSet.member?(ids, e.from_surface_id) or MapSet.member?(ids, e.to_surface_id)
      end)

    surface_lines =
      Enum.map_join(repo_surfaces, "\n", fn s ->
        "- `#{s.screen_id}` **#{s.name}** (`#{s.route_pattern || s.slug}`) — polish: `#{s.polish_state}`"
      end)

    """
    # Journey Segment Spec: #{detail.record.journey_id} · `#{repo_name}`

    - **Journey:** #{detail.record.title}
    - **Actor:** #{detail.record.actor || "unspecified"}
    - **Outcome:** #{detail.record.outcome || "unspecified"}
    - **Repository:** `#{repo_name}`

    ## Surfaces in This Repository
    #{surface_lines}

    ## Connected Seams & Transitions
    #{format_edges_md(relevant_edges, :both)}
    """
    |> String.trim()
  end

  defp triage_notes(%{"polish" => %{"ai_triage_notes" => notes}}) when is_list(notes) do
    Enum.filter(notes, &is_binary/1)
  end

  defp triage_notes(_), do: []

  defp format_edges_md([], _dir), do: "- None recorded."

  defp format_edges_md(edges, dir) do
    Enum.map_join(edges, "\n", fn e ->
      arrow =
        case dir do
          :upstream -> "`#{e.from_surface_id}` → this screen"
          :downstream -> "this screen → `#{e.to_surface_id || "exit"}`"
          :both -> "`#{e.from_surface_id}` → `#{e.to_surface_id || "exit"}`"
        end

      cta = if e.trigger_cta, do: " via \"#{e.trigger_cta}\"", else: ""

      lost =
        if e.context_lost != [],
          do: " (**context lost:** #{Enum.join(e.context_lost, ", ")})",
          else: ""

      "- #{arrow} (`#{e.kind}`)#{cta}#{lost}"
    end)
  end

  defp format_bullets([], empty), do: "- #{empty}"
  defp format_bullets(items, _empty), do: Enum.map_join(items, "\n", &"- #{&1}")

  defp format_list([], empty), do: empty
  defp format_list(items, _empty), do: Enum.map_join(items, ", ", &"`#{&1}`")
end
