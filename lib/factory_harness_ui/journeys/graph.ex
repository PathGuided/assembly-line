defmodule FactoryHarnessUi.Journeys.Graph do
  @moduledoc """
  Pure Elixir Product Graph builder & screen-connectivity analyzer.

  Builds a normalized directed graph of canonical surfaces (`SCRN-###`),
  typed screen-to-screen transitions (`in_app`, `cross_repo_seam`,
  `external_seam`, `branch_or_exit`), cross-repo seams, context-continuity
  gaps (`context_required` missing from `context_established`), dead ends,
  orphans, neighborhood subgraphs, and shared-surface journey blast radius.
  """

  alias FactoryHarnessUi.Journeys.State

  @external_channels MapSet.new(~w(email stripe oauth webhook external push sms billing))
  @valid_kinds MapSet.new(~w(in_app cross_repo_seam external_seam branch_or_exit))
  @valid_severities MapSet.new(~w(low medium high critical))

  @type edge :: %{
          edge_key: String.t(),
          from_surface_id: String.t(),
          to_surface_id: String.t() | nil,
          journey_id: String.t() | nil,
          step_position: pos_integer() | nil,
          kind: String.t(),
          channel: String.t() | nil,
          trigger_cta: String.t() | nil,
          context_established: [String.t()],
          context_required: [String.t()],
          context_lost: [String.t()],
          risk_severity: String.t() | nil,
          citations: [String.t()]
        }

  @type graph :: %{
          nodes: [map()],
          nodes_by_id: %{String.t() => map()},
          edges: [edge()],
          inbound_by_surface: %{String.t() => [edge()]},
          outbound_by_surface: %{String.t() => [edge()]},
          shared_journeys_by_surface: %{String.t() => [String.t()]},
          cross_repo_seams: [edge()],
          external_seams: [edge()],
          context_loss_edges: [edge()],
          dead_ends: [String.t()],
          orphans: [String.t()],
          repositories: [String.t()]
        }

  @doc """
  Builds the workspace Product Graph from canonical surface records and journey
  documents.
  """
  @spec build([map()], [map()]) :: graph()
  def build(surfaces, journeys) when is_list(surfaces) and is_list(journeys) do
    surface_lookup = build_surface_lookup(surfaces)
    canonical_surfaces = dedupe_surfaces(surfaces)

    journey_edges =
      journeys
      |> Enum.flat_map(&extract_journey_edges(&1, surface_lookup))

    surface_edges =
      canonical_surfaces
      |> Enum.flat_map(&extract_surface_edges(&1, surface_lookup))

    edges =
      (journey_edges ++ surface_edges)
      |> dedupe_edges()
      |> Enum.sort_by(&{&1.journey_id || "", &1.step_position || 0, &1.edge_key})

    inbound_by_surface =
      edges
      |> Enum.filter(&is_binary(&1.to_surface_id))
      |> Enum.group_by(& &1.to_surface_id)

    outbound_by_surface = Enum.group_by(edges, & &1.from_surface_id)

    shared_journeys_by_surface = build_shared_journeys(journeys, surface_lookup)

    terminal_surfaces =
      journeys
      |> Enum.flat_map(&terminal_surface_ids(&1, surface_lookup))
      |> MapSet.new()

    nodes =
      Enum.map(canonical_surfaces, fn s ->
        id = s.screen_id
        inbound = Map.get(inbound_by_surface, id, [])
        outbound = Map.get(outbound_by_surface, id, [])
        shared = Map.get(shared_journeys_by_surface, id, [])
        orphan? = shared == []
        dead_end? = not orphan? and outbound == [] and not MapSet.member?(terminal_surfaces, id)

        s
        |> Map.put(:inbound_count, length(inbound))
        |> Map.put(:outbound_count, length(outbound))
        |> Map.put(:shared_journeys, shared)
        |> Map.put(:shared_journey_count, length(shared))
        |> Map.put(:orphan?, orphan?)
        |> Map.put(:dead_end?, dead_end?)
      end)

    nodes_by_id = Map.new(nodes, &{&1.screen_id, &1})

    repositories =
      nodes
      |> Enum.map(& &1.repository)
      |> Enum.filter(&(is_binary(&1) and &1 != ""))
      |> Enum.uniq()
      |> Enum.sort()

    %{
      nodes: nodes,
      nodes_by_id: nodes_by_id,
      edges: edges,
      inbound_by_surface: inbound_by_surface,
      outbound_by_surface: outbound_by_surface,
      shared_journeys_by_surface: shared_journeys_by_surface,
      cross_repo_seams: Enum.filter(edges, &repository_crossing?(&1, nodes_by_id)),
      external_seams: Enum.filter(edges, &(&1.kind == "external_seam")),
      context_loss_edges: Enum.filter(edges, &(&1.context_lost != [])),
      dead_ends: nodes |> Enum.filter(& &1.dead_end?) |> Enum.map(& &1.screen_id),
      orphans: nodes |> Enum.filter(& &1.orphan?) |> Enum.map(& &1.screen_id),
      repositories: repositories
    }
  end

  def build(_, _), do: build([], [])

  @doc """
  Returns the immediate upstream and downstream neighborhood of one surface.
  """
  @spec surface_neighborhood(graph(), String.t()) :: %{
          surface: map() | nil,
          upstream_edges: [edge()],
          downstream_edges: [edge()],
          upstream_surfaces: [map()],
          downstream_surfaces: [map()],
          journeys: [String.t()]
        }
  def surface_neighborhood(%{nodes_by_id: nodes_by_id} = graph, screen_id)
      when is_binary(screen_id) do
    upstream_edges = Map.get(graph.inbound_by_surface, screen_id, [])
    downstream_edges = Map.get(graph.outbound_by_surface, screen_id, [])

    upstream_surfaces =
      upstream_edges
      |> Enum.map(& &1.from_surface_id)
      |> Enum.uniq()
      |> Enum.map(&Map.get(nodes_by_id, &1))
      |> Enum.reject(&is_nil/1)

    downstream_surfaces =
      downstream_edges
      |> Enum.map(& &1.to_surface_id)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.map(&Map.get(nodes_by_id, &1))
      |> Enum.reject(&is_nil/1)

    %{
      surface: Map.get(nodes_by_id, screen_id),
      upstream_edges: upstream_edges,
      downstream_edges: downstream_edges,
      upstream_surfaces: upstream_surfaces,
      downstream_surfaces: downstream_surfaces,
      journeys: Map.get(graph.shared_journeys_by_surface, screen_id, [])
    }
  end

  @doc """
  Computes the journey, edge, and multi-repository blast radius for a set of
  modified surfaces.
  """
  @spec blast_radius(graph(), [String.t()]) :: %{
          surface_ids: [String.t()],
          affected_journeys: [String.t()],
          affected_edges: [edge()],
          cross_repo_seams: [edge()],
          touched_repositories: [String.t()],
          multi_repo?: boolean()
        }
  def blast_radius(graph, surface_ids) when is_map(graph) and is_list(surface_ids) do
    ids = surface_ids |> Enum.filter(&is_binary/1) |> Enum.uniq()
    id_set = MapSet.new(ids)

    affected_journeys =
      ids
      |> Enum.flat_map(&Map.get(graph.shared_journeys_by_surface, &1, []))
      |> Enum.uniq()
      |> Enum.sort()

    affected_edges =
      Enum.filter(graph.edges, fn e ->
        MapSet.member?(id_set, e.from_surface_id) or MapSet.member?(id_set, e.to_surface_id)
      end)

    cross_repo_seams = Enum.filter(affected_edges, &repository_crossing?(&1, graph.nodes_by_id))

    edge_surface_ids =
      affected_edges
      |> Enum.flat_map(&[&1.from_surface_id, &1.to_surface_id])
      |> Enum.reject(&is_nil/1)

    touched_repositories =
      (ids ++ edge_surface_ids)
      |> Enum.uniq()
      |> Enum.map(fn id ->
        case Map.get(graph.nodes_by_id, id) do
          %{repository: repo} when is_binary(repo) and repo != "" -> repo
          _ -> nil
        end
      end)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.sort()

    %{
      surface_ids: ids,
      affected_journeys: affected_journeys,
      affected_edges: affected_edges,
      cross_repo_seams: cross_repo_seams,
      touched_repositories: touched_repositories,
      multi_repo?: length(touched_repositories) > 1 or cross_repo_seams != []
    }
  end

  def blast_radius(_graph, _surface_ids) do
    %{
      surface_ids: [],
      affected_journeys: [],
      affected_edges: [],
      cross_repo_seams: [],
      touched_repositories: [],
      multi_repo?: false
    }
  end

  # --- Extraction helpers -------------------------------------------------

  defp build_surface_lookup(surfaces) do
    Enum.reduce(surfaces, %{}, fn row, acc ->
      norm = normalize_surface(row)

      if norm do
        keys =
          [norm.screen_id, norm.slug, Map.get(row, :id), Map.get(row, "id")]
          |> Enum.filter(&(is_binary(&1) and &1 != ""))
          |> Enum.uniq()

        Enum.reduce(keys, acc, &Map.put(&2, &1, norm))
      else
        acc
      end
    end)
  end

  defp dedupe_surfaces(surfaces) do
    surfaces
    |> Enum.map(&normalize_surface/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.screen_id)
  end

  defp normalize_surface(row) when is_map(row) do
    screen_id = State.canonical_surface_id(row)

    if is_binary(screen_id) do
      %{
        screen_id: screen_id,
        slug: fetch_str(row, [:slug, "slug", :id, "id"]) || String.downcase(screen_id),
        name: fetch_str(row, [:name, "name"]) || screen_id,
        repository: fetch_str(row, [:repository, "repository"]),
        route_pattern: fetch_str(row, [:route_pattern, "route_pattern"]),
        sample_path: fetch_str(row, [:sample_path, "sample_path"]),
        shell_group: fetch_str(row, [:shell_group, "shell_group"]),
        implementation_status:
          fetch_str(row, [:implementation_status, "implementation_status"]) || "planned",
        polish_state:
          get_in_str(row, ["polish", "state"]) ||
            fetch_str(row, [:polish_state, "polish_state"]) || "planned",
        outbound_connections:
          List.wrap(Map.get(row, :outbound_connections) || Map.get(row, "outbound_connections"))
      }
    end
  end

  defp normalize_surface(_), do: nil

  defp extract_journey_edges(journey, lookup) when is_map(journey) do
    journey_id = fetch_str(journey, [:journey_id, "journey_id", :id, "id"])
    doc = Map.get(journey, :doc) || Map.get(journey, :raw) || journey
    steps = State.ordered_steps(Map.get(doc, "steps") || Map.get(journey, :steps) || [])
    seams = List.wrap(Map.get(doc, "seams") || Map.get(journey, :seams))
    exits = List.wrap(Map.get(doc, "exits") || Map.get(journey, :exits))

    step_pairs =
      steps
      |> Enum.with_index(1)
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.flat_map(fn [{from_step, pos}, {to_step, _next_pos}] ->
        from_surface = resolve_step_surface(from_step, lookup)
        to_surface = resolve_step_surface(to_step, lookup)

        if from_surface do
          seam = find_matching_seam(seams, from_step, to_step, pos, from_surface, to_surface)
          [build_step_edge(journey_id, pos, from_step, to_step, from_surface, to_surface, seam)]
        else
          []
        end
      end)

    step_exits =
      steps
      |> Enum.with_index(1)
      |> Enum.flat_map(fn {step, pos} ->
        from_surface = resolve_step_surface(step, lookup)
        branches = List.wrap(Map.get(step, "exits") || Map.get(step, "branches"))

        if from_surface do
          for branch <- branches, is_map(branch) or is_binary(branch) do
            exit = if is_binary(branch), do: %{"label" => branch}, else: branch
            build_exit_edge(journey_id, pos, from_surface, exit, lookup)
          end
        else
          []
        end
      end)

    top_exits =
      exits
      |> Enum.flat_map(fn exit_map ->
        from_sel = fetch_str(exit_map, ["from_surface_id", "from_surface", "surface_id"])
        from_surface = from_sel && Map.get(lookup, from_sel)

        if from_surface do
          [
            build_exit_edge(
              journey_id,
              Map.get(exit_map, "step_position"),
              from_surface,
              exit_map,
              lookup
            )
          ]
        else
          []
        end
      end)

    step_pairs ++ step_exits ++ top_exits
  end

  defp extract_journey_edges(_, _), do: []

  defp extract_surface_edges(surface, lookup) do
    surface.outbound_connections
    |> Enum.filter(&is_map/1)
    |> Enum.map(fn conn ->
      to_sel = fetch_str(conn, ["to_surface_id", "to_surface", "target", "screen_id"])
      to_surface = to_sel && Map.get(lookup, to_sel)
      to_id = (to_surface && to_surface.screen_id) || valid_target_id(to_sel)
      channel = normalize_channel(fetch_str(conn, ["channel", "seam_channel"]))
      raw_kind = fetch_str(conn, ["kind", "connection_kind"])
      kind = classify_kind(raw_kind, channel, surface, to_surface)
      established = string_list(Map.get(conn, "context_established"))
      required = string_list(Map.get(conn, "context_required"))

      lost =
        compute_context_lost(established, required, string_list(Map.get(conn, "context_lost")))

      cta = fetch_str(conn, ["trigger_cta", "cta", "label"])

      %{
        edge_key: edge_key(nil, nil, surface.screen_id, to_id, kind, cta),
        from_surface_id: surface.screen_id,
        to_surface_id: to_id,
        journey_id: nil,
        step_position: nil,
        kind: kind,
        channel: channel,
        trigger_cta: cta,
        context_established: established,
        context_required: required,
        context_lost: lost,
        risk_severity: normalize_severity(fetch_str(conn, ["risk_severity", "severity"]), lost),
        citations: string_list(Map.get(conn, "citations"))
      }
    end)
  end

  defp build_step_edge(journey_id, pos, from_step, to_step, from_surface, to_surface, seam) do
    to_id =
      (to_surface && to_surface.screen_id) ||
        valid_target_id(fetch_str(to_step, ["screen_id", "surface_id"]))

    channel =
      normalize_channel(
        fetch_str(seam, ["channel", "seam_channel"]) ||
          fetch_str(from_step, ["channel", "seam_channel"])
      )

    raw_kind =
      fetch_str(seam, ["kind", "connection_kind"]) ||
        fetch_str(from_step, ["transition_kind", "kind"])

    kind = classify_kind(raw_kind, channel, from_surface, to_surface)

    cta =
      fetch_str(seam, ["trigger_cta", "cta", "label"]) ||
        fetch_str(from_step, ["trigger_cta", "cta", "next_cta"])

    established =
      (string_list(Map.get(from_step, "context_established")) ++
         string_list(seam && Map.get(seam, "context_established")))
      |> Enum.uniq()

    required =
      (string_list(Map.get(to_step, "context_required")) ++
         string_list(seam && Map.get(seam, "context_required")))
      |> Enum.uniq()

    explicit_lost =
      (string_list(Map.get(from_step, "context_lost")) ++
         string_list(seam && Map.get(seam, "context_lost")))
      |> Enum.uniq()

    lost = compute_context_lost(established, required, explicit_lost)

    citations =
      (string_list(Map.get(from_step, "citations")) ++
         string_list(seam && Map.get(seam, "citations")))
      |> Enum.uniq()

    severity =
      normalize_severity(
        fetch_str(seam, ["risk_severity", "severity"]) ||
          fetch_str(from_step, ["risk_severity", "severity"]),
        lost
      )

    %{
      edge_key: edge_key(journey_id, pos, from_surface.screen_id, to_id, kind, cta),
      from_surface_id: from_surface.screen_id,
      to_surface_id: to_id,
      journey_id: journey_id,
      step_position: pos,
      kind: kind,
      channel: channel,
      trigger_cta: cta,
      context_established: established,
      context_required: required,
      context_lost: lost,
      risk_severity: severity,
      citations: citations
    }
  end

  defp build_exit_edge(journey_id, pos, from_surface, exit_map, lookup) do
    to_sel = fetch_str(exit_map, ["to_surface_id", "to_surface", "target", "surface_id"])
    to_surface = to_sel && Map.get(lookup, to_sel)
    to_id = (to_surface && to_surface.screen_id) || valid_target_id(to_sel)
    channel = normalize_channel(fetch_str(exit_map, ["channel"]))
    cta = fetch_str(exit_map, ["trigger_cta", "cta", "condition", "label"])
    established = string_list(Map.get(exit_map, "context_established"))
    required = string_list(Map.get(exit_map, "context_required"))

    lost =
      compute_context_lost(established, required, string_list(Map.get(exit_map, "context_lost")))

    kind = "branch_or_exit"

    %{
      edge_key: edge_key(journey_id, pos, from_surface.screen_id, to_id, kind, cta),
      from_surface_id: from_surface.screen_id,
      to_surface_id: to_id,
      journey_id: journey_id,
      step_position: pos,
      kind: kind,
      channel: channel,
      trigger_cta: cta,
      context_established: established,
      context_required: required,
      context_lost: lost,
      risk_severity: normalize_severity(fetch_str(exit_map, ["risk_severity", "severity"]), lost),
      citations: string_list(Map.get(exit_map, "citations"))
    }
  end

  defp find_matching_seam(seams, from_step, to_step, pos, from_surface, to_surface) do
    seam_id = fetch_str(from_step, ["seam_id", "outgoing_seam_id"])
    from_keys = step_keys(from_step, from_surface)
    to_keys = step_keys(to_step, to_surface)

    seams = Enum.filter(seams, &is_map/1)

    (seam_id && Enum.find(seams, &(&1["id"] == seam_id))) ||
      Enum.find(seams, &(&1["from_position"] == pos)) ||
      Enum.find(seams, fn seam ->
        is_nil(seam["from_position"]) and
          fetch_str(seam, ["from_surface", "from_surface_id", "from"]) in from_keys and
          fetch_str(seam, ["to_surface", "to_surface_id", "to"]) in to_keys
      end)
  end

  defp step_keys(step, surface) do
    ([
       fetch_str(step, ["id", "surface_id", "screen_id"]),
       surface && surface.screen_id,
       surface && surface.slug
     ] ++ [])
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
  end

  defp resolve_step_surface(step, lookup) when is_map(step) do
    [Map.get(step, "screen_id"), Map.get(step, "surface_id")]
    |> Enum.find_value(fn
      key when is_binary(key) -> Map.get(lookup, key)
      _ -> nil
    end)
  end

  defp resolve_step_surface(_, _), do: nil

  defp build_shared_journeys(journeys, lookup) do
    journeys
    |> Enum.reduce(%{}, fn journey, acc ->
      jid = fetch_str(journey, [:journey_id, "journey_id", :id, "id"])

      if is_binary(jid) do
        surface_ids = collect_journey_surface_ids(journey, lookup)

        Enum.reduce(surface_ids, acc, fn sid, map ->
          Map.update(map, sid, [jid], &[jid | &1])
        end)
      else
        acc
      end
    end)
    |> Map.new(fn {sid, jids} -> {sid, jids |> Enum.uniq() |> Enum.sort()} end)
  end

  defp collect_journey_surface_ids(journey, lookup) do
    doc = Map.get(journey, :doc) || Map.get(journey, :raw) || journey
    steps = State.ordered_steps(Map.get(doc, "steps") || Map.get(journey, :steps) || [])

    if steps == [] do
      (Map.get(journey, :surface_ids) || Map.get(journey, :surface_ids_json) ||
         Map.get(doc, "surface_ids"))
      |> string_list()
      |> Enum.flat_map(fn sel ->
        case Map.get(lookup, sel) do
          %{screen_id: sid} -> [sid]
          _ -> if State.canonical_surface_id?(sel), do: [sel], else: []
        end
      end)
    else
      for step <- steps, surface = resolve_step_surface(step, lookup), do: surface.screen_id
    end
    |> Enum.uniq()
  end

  defp terminal_surface_ids(journey, lookup) do
    doc = Map.get(journey, :doc) || Map.get(journey, :raw) || journey
    steps = State.ordered_steps(Map.get(doc, "steps") || Map.get(journey, :steps) || [])

    case List.last(steps) do
      nil ->
        []

      last ->
        case resolve_step_surface(last, lookup) do
          %{screen_id: sid} -> [sid]
          _ -> []
        end
    end
  end

  defp classify_kind(raw, channel, from_surface, to_surface) do
    cond do
      is_binary(raw) and MapSet.member?(@valid_kinds, raw) ->
        raw

      is_binary(channel) and MapSet.member?(@external_channels, channel) ->
        "external_seam"

      cross_repo?(from_surface, to_surface) ->
        "cross_repo_seam"

      true ->
        "in_app"
    end
  end

  # An external provider can also hand off between two workspace repositories.
  defp repository_crossing?(edge, nodes) do
    edge.kind == "cross_repo_seam" or
      (edge.kind == "external_seam" and
         cross_repo?(nodes[edge.from_surface_id], nodes[edge.to_surface_id]))
  end

  defp cross_repo?(%{repository: r1}, %{repository: r2})
       when is_binary(r1) and r1 != "" and is_binary(r2) and r2 != "" and r1 != r2,
       do: true

  defp cross_repo?(_, _), do: false

  defp compute_context_lost(established, required, explicit_lost) do
    est_set = MapSet.new(established, &String.downcase/1)
    inferred = Enum.reject(required, &MapSet.member?(est_set, String.downcase(&1)))
    (explicit_lost ++ inferred) |> Enum.uniq()
  end

  defp normalize_severity(sev, _lost) when is_binary(sev) do
    down = String.downcase(sev)
    if MapSet.member?(@valid_severities, down), do: down, else: nil
  end

  defp normalize_severity(_, [_ | _]), do: "medium"
  defp normalize_severity(_, _), do: nil

  defp normalize_channel(ch) when is_binary(ch) and ch != "", do: String.downcase(String.trim(ch))
  defp normalize_channel(_), do: nil

  defp valid_target_id(id) when is_binary(id) do
    if State.canonical_surface_id?(id), do: id, else: nil
  end

  defp valid_target_id(_), do: nil

  defp edge_key(journey_id, pos, from_id, to_id, kind, cta) do
    raw =
      "#{journey_id || "surface"}|#{pos || 0}|#{from_id}|#{to_id || "exit"}|#{kind}|#{cta || ""}"

    hash = :crypto.hash(:sha256, raw) |> Base.encode16(case: :lower) |> binary_part(0, 12)
    "#{journey_id || "surf"}-#{from_id}-#{to_id || "exit"}-#{hash}"
  end

  defp dedupe_edges(edges), do: Enum.uniq_by(edges, & &1.edge_key)

  defp fetch_str(map, keys) when is_map(map) do
    Enum.find_value(keys, fn k ->
      case Map.get(map, k) do
        v when is_binary(v) ->
          trimmed = String.trim(v)
          if trimmed != "", do: trimmed, else: nil

        _ ->
          nil
      end
    end)
  end

  defp fetch_str(_, _), do: nil

  defp get_in_str(map, [k1, k2]) when is_map(map) do
    case Map.get(map, k1) do
      %{} = inner -> fetch_str(inner, [k2])
      _ -> nil
    end
  end

  defp get_in_str(_, _), do: nil

  defp string_list(list) when is_list(list) do
    list
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp string_list(_), do: []
end
