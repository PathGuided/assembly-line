defmodule FactoryHarnessUi.Journeys.MapLayout do
  @moduledoc """
  Pure deterministic layout engine for the workspace Screen Connection Map.

  Arranges canonical surfaces (`SCRN-###`) into horizontal repository swimlanes,
  orders nodes left-to-right by topological flow depth, and computes smooth
  cubic Bézier SVG paths for every visible connection edge (`in_app`,
  `cross_repo_seam`, `external_seam`, `branch_or_exit`).
  """

  alias FactoryHarnessUi.Journeys.Graph

  @node_w 216
  @node_h 88
  @col_gap 92
  @row_gap 34
  @lane_pad_x 28
  @lane_pad_top 44
  @lane_pad_bottom 24
  @lane_gap 24
  @canvas_pad 24

  @type options :: [
          repository: String.t() | nil,
          journey_id: String.t() | nil,
          matching_journeys: MapSet.t() | nil,
          show_exits?: boolean(),
          only_cross_repo?: boolean(),
          only_context_loss?: boolean()
        ]

  @spec build(Graph.graph(), options()) :: map()
  def build(graph, opts \\ [])

  def build(%{nodes: all_nodes, edges: all_edges} = graph, opts) do
    repo_filter = normalize_filter(Keyword.get(opts, :repository))
    journey_filter = normalize_filter(Keyword.get(opts, :journey_id))
    matching = Keyword.get(opts, :matching_journeys)
    journey_ids = if journey_filter, do: MapSet.new([journey_filter]), else: matching
    show_exits? = Keyword.get(opts, :show_exits?, false)
    only_cross_repo? = Keyword.get(opts, :only_cross_repo?, false)
    only_context_loss? = Keyword.get(opts, :only_context_loss?, false)

    visible_edges =
      all_edges
      |> Enum.filter(fn e ->
        (is_nil(journey_ids) or MapSet.member?(journey_ids, e.journey_id)) and
          (show_exits? or e.kind != "branch_or_exit") and
          (not only_cross_repo? or e.kind in ["cross_repo_seam", "external_seam"]) and
          (not only_context_loss? or e.context_lost != [])
      end)

    journey_node_ids =
      if journey_ids do
        from_shared =
          all_nodes
          |> Enum.filter(fn node ->
            Enum.any?(node.shared_journeys, &MapSet.member?(journey_ids, &1))
          end)
          |> Enum.map(& &1.screen_id)

        from_edges =
          visible_edges
          |> Enum.flat_map(&[&1.from_surface_id, &1.to_surface_id])
          |> Enum.reject(&is_nil/1)

        MapSet.new(from_shared ++ from_edges)
      else
        nil
      end

    visible_nodes =
      all_nodes
      |> Enum.filter(fn n ->
        repo_ok? = is_nil(repo_filter) or (n.repository || "unassigned") == repo_filter
        journey_ok? = is_nil(journey_node_ids) or MapSet.member?(journey_node_ids, n.screen_id)
        repo_ok? and journey_ok?
      end)

    visible_id_set = MapSet.new(visible_nodes, & &1.screen_id)

    drawable_edges =
      Enum.filter(visible_edges, fn e ->
        MapSet.member?(visible_id_set, e.from_surface_id) and
          ((e.kind == "branch_or_exit" and is_nil(e.to_surface_id)) or
             MapSet.member?(visible_id_set, e.to_surface_id))
      end)

    depths = compute_depths(visible_nodes, drawable_edges)

    lanes_grouped =
      visible_nodes
      |> Enum.group_by(&(&1.repository || "unassigned"))
      |> Enum.sort_by(fn {repo, _} -> {if(repo == "unassigned", do: 1, else: 0), repo} end)

    {lanes, positioned_nodes, max_x, final_y} = layout_lanes(lanes_grouped, depths)
    nodes_by_id = Map.new(positioned_nodes, &{&1.screen_id, &1})

    positioned_edges =
      drawable_edges
      |> Enum.with_index()
      |> Enum.map(fn {edge, idx} -> position_edge(edge, nodes_by_id, idx) end)
      |> Enum.reject(&is_nil/1)

    canvas_width = max(max_x + @canvas_pad, 760)
    canvas_height = max(final_y + @canvas_pad, 360)

    %{
      lanes: lanes,
      nodes: positioned_nodes,
      nodes_by_id: nodes_by_id,
      edges: positioned_edges,
      canvas_width: canvas_width,
      canvas_height: canvas_height,
      stats: %{
        total_surfaces: length(positioned_nodes),
        total_edges: length(positioned_edges),
        cross_repo_count: Enum.count(positioned_edges, &(&1.kind == "cross_repo_seam")),
        external_seam_count: Enum.count(positioned_edges, &(&1.kind == "external_seam")),
        context_loss_count: Enum.count(positioned_edges, &(&1.context_lost != [])),
        dead_end_count: length(graph.dead_ends),
        orphan_count: length(graph.orphans)
      }
    }
  end

  def build(_, _), do: build(Graph.build([], []), [])

  # --- Topological depth & swimlane packing -------------------------------

  defp compute_depths(nodes, edges) do
    ids = Enum.map(nodes, & &1.screen_id)
    id_set = MapSet.new(ids)

    incoming =
      Enum.reduce(edges, Map.new(ids, &{&1, 0}), fn e, acc ->
        if e.from_surface_id != e.to_surface_id and MapSet.member?(id_set, e.to_surface_id) do
          Map.update(acc, e.to_surface_id, 1, &(&1 + 1))
        else
          acc
        end
      end)

    outgoing =
      Enum.reduce(edges, %{}, fn e, acc ->
        if e.from_surface_id != e.to_surface_id and MapSet.member?(id_set, e.to_surface_id) do
          Map.update(acc, e.from_surface_id, [e.to_surface_id], &[e.to_surface_id | &1])
        else
          acc
        end
      end)

    roots =
      ids
      |> Enum.filter(&(Map.get(incoming, &1, 0) == 0))
      |> case do
        [] -> Enum.take(ids, 1)
        list -> list
      end

    bfs(roots, outgoing, Map.new(roots, &{&1, 0}), MapSet.new(roots))
    |> then(fn depths ->
      Enum.reduce(ids, depths, fn id, acc -> Map.put_new(acc, id, 0) end)
    end)
  end

  defp bfs([], _outgoing, depths, _visited), do: depths

  defp bfs([curr | rest], outgoing, depths, visited) do
    curr_depth = Map.get(depths, curr, 0)
    neighbors = outgoing |> Map.get(curr, []) |> Enum.uniq()

    {next_queue, next_depths, next_visited} =
      Enum.reduce(neighbors, {rest, depths, visited}, fn nb, {q, d, v} ->
        if MapSet.member?(v, nb) do
          {q, d, v}
        else
          {q ++ [nb], Map.put(d, nb, curr_depth + 1), MapSet.put(v, nb)}
        end
      end)

    bfs(next_queue, outgoing, next_depths, next_visited)
  end

  defp layout_lanes(lanes_grouped, depths) do
    Enum.reduce(lanes_grouped, {[], [], 0, @canvas_pad}, fn {repo, lane_nodes},
                                                            {lanes_acc, nodes_acc, max_x,
                                                             y_cursor} ->
      by_col =
        lane_nodes
        |> Enum.sort_by(&{Map.get(depths, &1.screen_id, 0), &1.screen_id})
        |> Enum.group_by(&Map.get(depths, &1.screen_id, 0))
        |> Enum.sort_by(fn {col, _} -> col end)

      max_rows =
        by_col
        |> Enum.map(fn {_col, list} -> length(list) end)
        |> Enum.max(fn -> 1 end)

      num_cols = max(length(by_col), 1)
      lane_w = @lane_pad_x * 2 + num_cols * @node_w + max(num_cols - 1, 0) * @col_gap

      lane_h =
        @lane_pad_top + max_rows * @node_h + max(max_rows - 1, 0) * @row_gap + @lane_pad_bottom

      positioned =
        by_col
        |> Enum.with_index()
        |> Enum.flat_map(fn {{_depth, col_nodes}, col_idx} ->
          x = @canvas_pad + @lane_pad_x + col_idx * (@node_w + @col_gap)

          col_nodes
          |> Enum.with_index()
          |> Enum.map(fn {node, row_idx} ->
            y = y_cursor + @lane_pad_top + row_idx * (@node_h + @row_gap)

            node
            |> Map.put(:x, x)
            |> Map.put(:y, y)
            |> Map.put(:width, @node_w)
            |> Map.put(:height, @node_h)
            |> Map.put(:cx, x + div(@node_w, 2))
            |> Map.put(:cy, y + div(@node_h, 2))
          end)
        end)

      lane = %{
        repository: repo,
        label: if(repo == "unassigned", do: "Unassigned repo", else: repo),
        x: @canvas_pad,
        y: y_cursor,
        width: lane_w,
        height: lane_h,
        node_count: length(positioned)
      }

      next_max_x = max(max_x, @canvas_pad + lane_w)
      next_y = y_cursor + lane_h + @lane_gap

      {lanes_acc ++ [lane], nodes_acc ++ positioned, next_max_x, next_y}
    end)
    |> then(fn {lanes, nodes, max_x, final_y} ->
      # Normalize all swimlane widths so lanes align neatly on the right edge
      normalized_w = max(max_x - @canvas_pad, 700)
      aligned_lanes = Enum.map(lanes, &%{&1 | width: normalized_w})
      {aligned_lanes, nodes, @canvas_pad + normalized_w, final_y}
    end)
  end

  defp position_edge(%{to_surface_id: nil} = edge, nodes_by_id, _idx) do
    node = Map.fetch!(nodes_by_id, edge.from_surface_id)
    x = node.x + node.width
    y = node.y + node.height - 12

    Map.merge(edge, %{
      x1: x,
      y1: y,
      x2: x + 46,
      y2: y + 20,
      path_d: "M #{x} #{y} l 46 20",
      label_x: x + 46,
      label_y: y + 32,
      cross_repo?: false,
      has_context_loss?: edge.context_lost != []
    })
  end

  defp position_edge(edge, nodes_by_id, idx) do
    with %{x: fx, y: fy, width: fw, height: fh} <- Map.get(nodes_by_id, edge.from_surface_id),
         %{x: tx, y: ty, width: tw, height: th} <- Map.get(nodes_by_id, edge.to_surface_id) do
      offset = rem(idx, 3) * 8 - 8

      {x1, y1, x2, y2, path_d, lx, ly} =
        cond do
          edge.from_surface_id == edge.to_surface_id ->
            sx = fx + fw - 24
            sy = fy
            ex = fx + 24
            ey = fy
            d = "M #{sx} #{sy} C #{sx + 28} #{sy - 46}, #{ex - 28} #{ey - 46}, #{ex} #{ey}"
            {sx, sy, ex, ey, d, fx + div(fw, 2), fy - 36}

          tx >= fx + fw ->
            sx = fx + fw
            sy = fy + div(fh, 2) + offset
            ex = tx
            ey = ty + div(th, 2) + offset
            dx = max(div(ex - sx, 2), 36)
            d = "M #{sx} #{sy} C #{sx + dx} #{sy}, #{ex - dx} #{ey}, #{ex} #{ey}"
            {sx, sy, ex, ey, d, div(sx + ex, 2), div(sy + ey, 2) - 8}

          fx >= tx + tw ->
            # Backwards/return arc curves gently below/above
            sx = fx
            sy = fy + div(fh, 2) + offset
            ex = tx + tw
            ey = ty + div(th, 2) + offset
            bend = if sy <= ey, do: -48, else: 48
            mx = div(sx + ex, 2)
            my = div(sy + ey, 2) + bend
            d = "M #{sx} #{sy} Q #{mx} #{my}, #{ex} #{ey}"
            {sx, sy, ex, ey, d, mx, my - 6}

          true ->
            # Vertical / cross-lane transition
            going_down? = ty >= fy
            sx = fx + div(fw, 2) + offset
            sy = if going_down?, do: fy + fh, else: fy
            ex = tx + div(tw, 2) + offset
            ey = if going_down?, do: ty, else: ty + th
            dy = max(div(abs(ey - sy), 2), 32)
            c1y = if going_down?, do: sy + dy, else: sy - dy
            c2y = if going_down?, do: ey - dy, else: ey + dy
            d = "M #{sx} #{sy} C #{sx} #{c1y}, #{ex} #{c2y}, #{ex} #{ey}"
            {sx, sy, ex, ey, d, div(sx + ex, 2) + 12, div(sy + ey, 2)}
        end

      edge
      |> Map.put(:x1, x1)
      |> Map.put(:y1, y1)
      |> Map.put(:x2, x2)
      |> Map.put(:y2, y2)
      |> Map.put(:path_d, path_d)
      |> Map.put(:label_x, lx)
      |> Map.put(:label_y, ly)
      |> Map.put(:cross_repo?, edge.kind == "cross_repo_seam")
      |> Map.put(:has_context_loss?, edge.context_lost != [])
    else
      _ -> nil
    end
  end

  defp normalize_filter(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "" or trimmed == "all", do: nil, else: trimmed
  end

  defp normalize_filter(_), do: nil
end
