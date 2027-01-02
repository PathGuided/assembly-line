defmodule FactoryHarnessUi.Epics do
  @moduledoc """
  Context for lightweight workspace Epics, status lane rollups, multi-hop
  entity lineage chains, deterministic SVG DAG layouts, and Design/Research ->
  Epic + multiple Specs fan-out handoffs.
  """

  import Ecto.Query, warn: false

  alias FactoryHarnessUi.Sync.Events
  alias FactoryHarnessUi.Epics.Epic
  alias FactoryHarnessUi.Repo
  alias FactoryHarnessUi.Runtime.{PlannerRunner, RunServer}
  alias FactoryHarnessUi.Threads
  alias FactoryHarnessUi.Threads.{Run, Thread, Verification}
  alias FactoryHarnessUi.Workspaces
  alias FactoryHarnessUi.Workspaces.Workspace

  @max_lineage_depth 12
  @lanes [:explore_draft, :working, :needs_you, :pr_open, :merged]

  # Deterministic DAG canvas geometry (fits cleanly inside 1280px & 1440px).
  @node_width 248
  @node_height 108
  @col_x %{0 => 24, 1 => 344, 2 => 664}
  @top_pad 56
  @row_step 132
  @canvas_width 936
  @min_canvas_height 320

  @type lane :: :explore_draft | :working | :needs_you | :pr_open | :merged

  # --- CRUD ---

  @spec list_epics(integer()) :: [Epic.t()]
  def list_epics(workspace_id) do
    Epic
    |> where([e], e.workspace_id == ^workspace_id)
    |> preload([:source_thread])
    |> order_by([e], desc: e.updated_at, desc: e.id)
    |> Repo.all()
  end

  @spec get_epic(integer()) :: Epic.t() | nil
  def get_epic(id), do: Epic |> preload([:source_thread]) |> Repo.get(id)

  @spec get_epic!(integer()) :: Epic.t()
  def get_epic!(id), do: Epic |> preload([:source_thread]) |> Repo.get!(id)

  @spec get_epic_by_slug(integer(), String.t()) :: Epic.t() | nil
  def get_epic_by_slug(workspace_id, slug) when is_binary(slug) do
    Epic
    |> where([e], e.workspace_id == ^workspace_id and e.slug == ^slug)
    |> preload([:source_thread])
    |> Repo.one()
  end

  def get_epic_by_slug(_, _), do: nil

  @spec change_epic(Epic.t(), map()) :: Ecto.Changeset.t()
  def change_epic(%Epic{} = epic, attrs \\ %{}) do
    Epic.changeset(epic, attrs)
  end

  @spec create_epic(Workspace.t() | integer(), map()) ::
          {:ok, Epic.t()} | {:error, Ecto.Changeset.t()}
  def create_epic(%Workspace{} = workspace, attrs) when is_map(attrs) do
    attrs = stringify_keys(attrs)
    title = present_string(attrs["title"])
    base_slug = slugify(present_string(attrs["slug"]) || title || "epic")
    slug = unique_slug(workspace.id, base_slug)

    merged =
      attrs
      |> Map.put("workspace_id", workspace.id)
      |> Map.put("slug", slug)
      |> then(fn m -> if title, do: Map.put(m, "title", title), else: m end)

    with {:ok, epic} <- %Epic{} |> Epic.changeset(merged) |> Events.insert() do
      Workspaces.broadcast(workspace.id, {:workspace_updated, workspace.id})
      {:ok, Repo.preload(epic, :source_thread)}
    end
  end

  def create_epic(workspace_id, attrs) when is_integer(workspace_id) or is_binary(workspace_id) do
    workspace_id
    |> Workspaces.get_workspace!()
    |> create_epic(attrs)
  end

  @spec update_epic(Epic.t(), map()) :: {:ok, Epic.t()} | {:error, Ecto.Changeset.t()}
  def update_epic(%Epic{} = epic, attrs) when is_map(attrs) do
    attrs = stringify_keys(attrs)

    attrs =
      case present_string(attrs["slug"]) do
        nil -> Map.delete(attrs, "slug")
        raw -> Map.put(attrs, "slug", slugify(raw))
      end

    with {:ok, updated} <- epic |> Epic.changeset(attrs) |> Events.update() do
      Workspaces.broadcast(updated.workspace_id, {:workspace_updated, updated.workspace_id})
      {:ok, Repo.preload(updated, :source_thread, force: true)}
    end
  end

  @spec delete_epic(Epic.t()) :: {:ok, Epic.t()} | {:error, Ecto.Changeset.t()}
  def delete_epic(%Epic{} = epic) do
    affected_ids =
      Thread
      |> where([t], t.epic_id == ^epic.id)
      |> select([t], t.id)
      |> Repo.all()

    with {:ok, deleted} <- Events.delete(epic) do
      Enum.each(affected_ids, fn tid ->
        Threads.broadcast_thread_updated({tid, deleted.workspace_id})
      end)

      Workspaces.broadcast(deleted.workspace_id, {:workspace_updated, deleted.workspace_id})
      {:ok, deleted}
    end
  end

  # --- Thread <-> Epic attachment ---

  @spec set_thread_epic(Thread.t(), Epic.t() | nil) ::
          {:ok, Thread.t()} | {:error, Ecto.Changeset.t() | :workspace_mismatch}
  def set_thread_epic(%Thread{} = thread, nil) do
    with {:ok, updated} <- Threads.update_thread(thread, %{"epic_id" => nil}) do
      Workspaces.broadcast(updated.workspace_id, {:workspace_updated, updated.workspace_id})
      {:ok, updated}
    end
  end

  def set_thread_epic(%Thread{workspace_id: ws_id} = thread, %Epic{workspace_id: ws_id} = epic) do
    with {:ok, updated} <- Threads.update_thread(thread, %{"epic_id" => epic.id}) do
      touch_epic(epic.id)
      Workspaces.broadcast(ws_id, {:workspace_updated, ws_id})
      {:ok, updated}
    end
  end

  def set_thread_epic(%Thread{}, %Epic{}), do: {:error, :workspace_mismatch}

  @spec attach_thread_to_epic(Epic.t(), Thread.t()) ::
          {:ok, Thread.t()} | {:error, Ecto.Changeset.t() | :workspace_mismatch}
  def attach_thread_to_epic(%Epic{} = epic, %Thread{} = thread) do
    set_thread_epic(thread, epic)
  end

  @spec detach_thread_from_epic(Thread.t()) :: {:ok, Thread.t()} | {:error, Ecto.Changeset.t()}
  def detach_thread_from_epic(%Thread{} = thread) do
    set_thread_epic(thread, nil)
  end

  @spec create_and_attach_epic(Workspace.t(), Thread.t(), map()) ::
          {:ok, %{epic: Epic.t(), thread: Thread.t()}} | {:error, term()}
  def create_and_attach_epic(%Workspace{} = workspace, %Thread{} = thread, attrs)
      when is_map(attrs) do
    attrs =
      attrs
      |> stringify_keys()
      |> Map.put_new("source_thread_id", thread.id)

    with {:ok, epic} <- create_epic(workspace, attrs),
         {:ok, updated_thread} <- set_thread_epic(thread, epic) do
      {:ok, %{epic: epic, thread: updated_thread}}
    end
  end

  @spec list_unassigned_threads(integer()) :: [Thread.t()]
  def list_unassigned_threads(workspace_id) do
    Thread
    |> where([t], t.workspace_id == ^workspace_id and is_nil(t.epic_id))
    |> order_by([t], desc: t.updated_at, desc: t.id)
    |> Repo.all()
  end

  # --- Status lane classification ---

  @doc """
  Maps any thread into one of the 5 canonical Epic Status Board lanes:
  `:explore_draft | :working | :needs_you | :pr_open | :merged`.
  """
  @spec status_lane(Thread.t(), keyword()) :: lane()
  def status_lane(%Thread{} = thread, opts \\ []) do
    latest_run = Keyword.get(opts, :latest_run)
    latest_verification = Keyword.get(opts, :latest_verification)

    live_active? =
      case Keyword.fetch(opts, :active?) do
        {:ok, bool} ->
          bool == true

        :error ->
          if Keyword.get(opts, :check_live, true) and is_integer(thread.id) do
            RunServer.active?(thread.id) or PlannerRunner.active?(thread.id)
          else
            false
          end
      end

    is_spec? = thread.thread_type in ["spec", nil]
    run_status = latest_run && latest_run.status
    ver_status = latest_verification && latest_verification.status

    cond do
      thread.status == "merged" ->
        :merged

      thread.status == "pr_open" or
          (is_spec? and ver_status == "safe" and thread.status == "review") ->
        :pr_open

      is_nil(thread.alert_cleared_at) and
          (thread.status in ["blocked", "waiting_decision"] or
             (is_spec? and run_status in ["blocked", "error"] and
                thread.status not in ["merged", "pr_open"]) or
             (is_spec? and ver_status == "unsafe" and thread.status not in ["merged", "pr_open"])) ->
        :needs_you

      thread.status in ["working", "planning"] or live_active? ->
        :working

      true ->
        :explore_draft
    end
  end

  # --- Rollups ---

  @doc """
  Lists all epics in `workspace_id` with live thread counts, spec merge progress,
  status lane distribution, and cumulative run cost rollups.
  """
  @spec list_epics_with_rollups(integer()) :: [map()]
  def list_epics_with_rollups(workspace_id) do
    epics = list_epics(workspace_id)

    case epics do
      [] ->
        []

      list ->
        epic_ids = Enum.map(list, & &1.id)

        threads =
          Thread
          |> where([t], t.epic_id in ^epic_ids)
          |> order_by([t], desc: t.updated_at, desc: t.id)
          |> Repo.all()

        thread_ids = Enum.map(threads, & &1.id)
        {latest_runs, costs_by_thread} = load_run_summaries(thread_ids)
        latest_verifications = load_latest_verifications(latest_runs)
        threads_by_epic = Enum.group_by(threads, & &1.epic_id)

        Enum.map(list, fn epic ->
          epic_threads = Map.get(threads_by_epic, epic.id, [])
          build_rollup(epic, epic_threads, latest_runs, costs_by_thread, latest_verifications)
        end)
    end
  end

  # --- Multi-hop lineage chain ---

  @doc """
  Walks `source_thread_id` upwards (cycle-safe, max depth #{@max_lineage_depth})
  and returns the ordered lineage list `[root_ancestor, ..., thread]`.
  """
  @spec thread_lineage_chain(Thread.t() | nil) :: [Thread.t()]
  def thread_lineage_chain(nil), do: []

  def thread_lineage_chain(%Thread{} = thread) do
    walk_lineage_up(thread, MapSet.new([thread.id]), [thread], 1)
  end

  defp walk_lineage_up(%Thread{source_thread_id: nil}, _visited, acc, _depth), do: acc
  defp walk_lineage_up(_thread, _visited, acc, depth) when depth >= @max_lineage_depth, do: acc

  defp walk_lineage_up(%Thread{source_thread_id: parent_id}, visited, acc, depth) do
    if MapSet.member?(visited, parent_id) do
      acc
    else
      case Threads.get_thread(parent_id) do
        %Thread{} = parent ->
          walk_lineage_up(parent, MapSet.put(visited, parent.id), [parent | acc], depth + 1)

        nil ->
          acc
      end
    end
  end

  # --- Single Epic Status Board & DAG View Builder ---

  @doc """
  Builds the complete UI-ready view model for a single Epic, including:
  - `epic`, `rollup`
  - `lanes`: `%{explore_draft, working, needs_you, pr_open, merged}`
  - `items`: flat list of all epic thread items
  - `graph`: deterministic left-to-right SVG DAG (`width`, `height`, `columns`, `nodes`, `edges`)
  """
  @spec build_epic_view(Epic.t() | integer()) :: map()
  def build_epic_view(epic_id) when is_integer(epic_id) do
    epic_id |> get_epic!() |> build_epic_view()
  end

  def build_epic_view(%Epic{} = epic) do
    epic = Repo.preload(epic, :source_thread)

    epic_threads =
      Thread
      |> where([t], t.epic_id == ^epic.id)
      |> order_by([t], asc: t.inserted_at, asc: t.id)
      |> Repo.all()

    epic_thread_ids = MapSet.new(epic_threads, & &1.id)

    # Pull any direct upstream source_thread outside this epic so provenance edges remain intact.
    external_parent_ids =
      epic_threads
      |> Enum.map(& &1.source_thread_id)
      |> Enum.reject(&(is_nil(&1) or MapSet.member?(epic_thread_ids, &1)))
      |> Enum.uniq()

    external_parents =
      if external_parent_ids == [] do
        []
      else
        Thread
        |> where([t], t.id in ^external_parent_ids)
        |> Repo.all()
      end

    all_threads = epic_threads ++ external_parents
    all_ids = Enum.map(all_threads, & &1.id)
    thread_map = Map.new(all_threads, &{&1.id, &1})

    {latest_runs, costs_by_thread} = load_run_summaries(all_ids)
    latest_verifications = load_latest_verifications(latest_runs)
    spawned_counts = load_spawned_counts(all_ids)

    rollup =
      build_rollup(epic, epic_threads, latest_runs, costs_by_thread, latest_verifications)

    build_item = fn thread, external? ->
      latest_run = Map.get(latest_runs, thread.id)
      latest_ver = Map.get(latest_verifications, thread.id)
      lane = status_lane(thread, latest_run: latest_run, latest_verification: latest_ver)
      parent_thread = thread.source_thread_id && Map.get(thread_map, thread.source_thread_id)

      %{
        thread: thread,
        lane: lane,
        latest_run: latest_run,
        latest_verification: latest_ver,
        parent_thread: parent_thread,
        spawned_count: Map.get(spawned_counts, thread.id, 0),
        cost_usd: Map.get(costs_by_thread, thread.id, 0.0),
        stop_reason: extract_stop_reason(thread, latest_run, latest_ver),
        is_external_ancestor?: external?
      }
    end

    epic_items = Enum.map(epic_threads, &build_item.(&1, false))
    external_items = Enum.map(external_parents, &build_item.(&1, true))

    lanes =
      Enum.reduce(@lanes, %{}, fn lane_key, acc ->
        lane_items =
          epic_items
          |> Enum.filter(&(&1.lane == lane_key))
          |> Enum.sort_by(fn item ->
            {-DateTime.to_unix(item.thread.updated_at || DateTime.utc_now()), -item.thread.id}
          end)

        Map.put(acc, lane_key, lane_items)
      end)

    graph = build_lineage_graph(epic_items ++ external_items)

    %{
      epic: epic,
      rollup: rollup,
      lanes: lanes,
      items: epic_items,
      graph: graph
    }
  end

  # --- Fan-out Handoff: Research/Design -> Epic + Multiple Specs ---

  @doc """
  Creates (or reuses) an Epic from `source_thread`, optionally attaches
  `source_thread` and its unassigned upstream lineage ancestors to the Epic,
  and spawns multiple linked Spec threads in one non-destructive action.

  Returns `{:ok, %{epic: %Epic{}, specs: [%Thread{}]}}` or `{:error, reason}`.
  """
  @spec spawn_epic_and_specs_from_thread(Thread.t(), map()) ::
          {:ok, %{epic: Epic.t(), specs: [Thread.t()]}} | {:error, term()}
  def spawn_epic_and_specs_from_thread(%Thread{} = source_thread, attrs \\ %{})
      when is_map(attrs) do
    attrs = stringify_keys(attrs)
    workspace = Workspaces.get_workspace!(source_thread.workspace_id)

    spec_rows =
      attrs
      |> Map.get("specs", [])
      |> List.wrap()
      |> Enum.map(&stringify_keys/1)
      |> Enum.filter(fn row ->
        present_string(row["title"]) != nil or present_string(row["slug"]) != nil
      end)

    if spec_rows == [] do
      {:error, :no_specs_requested}
    else
      attach_source? = Map.get(attrs, "attach_source", true) != false
      attach_ancestors? = Map.get(attrs, "attach_ancestors", true) != false

      with {:ok, epic} <- resolve_or_create_target_epic(workspace, source_thread, attrs) do
        source_thread =
          if attach_source? do
            case set_thread_epic(source_thread, epic) do
              {:ok, updated} -> updated
              _ -> source_thread
            end
          else
            source_thread
          end

        if attach_ancestors? do
          source_thread
          |> thread_lineage_chain()
          |> Enum.reject(&(&1.id == source_thread.id))
          |> Enum.each(fn ancestor ->
            if is_nil(ancestor.epic_id) do
              _ = set_thread_epic(ancestor, epic)
            end
          end)
        end

        spawned_result =
          Enum.reduce_while(spec_rows, {:ok, []}, fn spec_row, {:ok, acc} ->
            spec_attrs = Map.put(spec_row, "epic_id", epic.id)

            case Threads.spawn_spec_from_thread(source_thread, spec_attrs) do
              {:ok, new_spec} -> {:cont, {:ok, [new_spec | acc]}}
              {:error, reason} -> {:halt, {:error, reason}}
            end
          end)

        case spawned_result do
          {:ok, reversed_specs} ->
            touch_epic(epic.id)
            Workspaces.broadcast(workspace.id, {:workspace_updated, workspace.id})
            {:ok, %{epic: get_epic!(epic.id), specs: Enum.reverse(reversed_specs)}}

          {:error, reason} ->
            {:error, reason}
        end
      end
    end
  end

  defp resolve_or_create_target_epic(workspace, source_thread, attrs) do
    case parse_optional_id(attrs["epic_id"]) do
      id when is_integer(id) ->
        case get_epic(id) do
          %Epic{workspace_id: ws_id} = existing when ws_id == workspace.id -> {:ok, existing}
          _ -> {:error, :epic_not_found}
        end

      nil ->
        title = present_string(attrs["epic_title"]) || source_thread.title

        epic_attrs =
          %{
            "title" => title,
            "goal" => attrs["epic_goal"],
            "source_thread_id" => source_thread.id
          }
          |> then(fn m ->
            case present_string(attrs["epic_slug"]) do
              nil -> m
              s -> Map.put(m, "slug", s)
            end
          end)

        create_epic(workspace, epic_attrs)
    end
  end

  # --- DAG Layout Engine ---

  defp build_lineage_graph(items) do
    columns = [
      %{key: "research", label: "Research", x: @col_x[0]},
      %{key: "design", label: "Design", x: @col_x[1]},
      %{key: "spec", label: "Specs", x: @col_x[2]}
    ]

    by_col = Enum.group_by(items, &thread_type_col(&1.thread.thread_type))
    item_by_id = Map.new(items, &{&1.thread.id, &1})

    # Column 0: Research (oldest first)
    col0 =
      by_col
      |> Map.get(0, [])
      |> Enum.sort_by(&sort_key_oldest/1)

    row_index_0 = index_rows(col0)

    # Column 1: Design (grouped by parent row in col 0)
    col1 =
      by_col
      |> Map.get(1, [])
      |> Enum.sort_by(fn item ->
        parent_row = Map.get(row_index_0, item.thread.source_thread_id, 999_999)
        {parent_row, sort_key_oldest(item)}
      end)

    row_index_1 = index_rows(col1)
    combined_parent_rows = Map.merge(row_index_0, row_index_1)

    # Column 2: Specs (grouped by parent column desc then parent row, keeping Design children clustered)
    col2 =
      by_col
      |> Map.get(2, [])
      |> Enum.sort_by(fn item ->
        parent_id = item.thread.source_thread_id
        parent = parent_id && Map.get(item_by_id, parent_id)
        parent_col = if parent, do: thread_type_col(parent.thread.thread_type), else: 99
        parent_row = Map.get(combined_parent_rows, parent_id, 999_999)
        {parent_col, parent_row, sort_key_oldest(item)}
      end)

    placed_raw =
      place_column(col0, 0) ++ place_column(col1, 1) ++ place_column(col2, 2)

    node_map = Map.new(placed_raw, &{&1.id, &1})

    # Build directed edges for every parent->child pair present in the graph
    parent_to_children =
      Enum.reduce(placed_raw, %{}, fn node, acc ->
        case node.parent_id do
          pid when is_integer(pid) ->
            if Map.has_key?(node_map, pid) do
              Map.update(acc, pid, [node.id], &[node.id | &1])
            else
              acc
            end

          _ ->
            acc
        end
      end)

    col1_nodes = Enum.filter(placed_raw, &(&1.col == 1))

    edges =
      placed_raw
      |> Enum.flat_map(fn child ->
        case child.parent_id && Map.get(node_map, child.parent_id) do
          %{} = parent ->
            [build_edge(parent, child, col1_nodes)]

          nil ->
            []
        end
      end)

    nodes =
      Enum.map(placed_raw, fn node ->
        ancestors = collect_ancestors(node.id, node_map, MapSet.new(), [])
        descendants = collect_descendants(node.id, parent_to_children, MapSet.new())

        node
        |> Map.put(:ancestor_ids, ancestors)
        |> Map.put(:descendant_ids, descendants)
      end)

    max_rows = Enum.max([length(col0), length(col1), length(col2), 1])
    max_edge_y = Enum.reduce(edges, 0, fn e, acc -> max(acc, round(e.max_y || 0)) end)
    height = max(@min_canvas_height, max(@top_pad + max_rows * @row_step + 24, max_edge_y + 40))

    %{
      width: @canvas_width,
      height: height,
      columns: columns,
      nodes: nodes,
      edges: Enum.map(edges, &Map.delete(&1, :max_y))
    }
  end

  defp place_column(items, col) do
    x = @col_x[col]

    items
    |> Enum.with_index()
    |> Enum.map(fn {item, row} ->
      y = @top_pad + row * @row_step
      t = item.thread

      %{
        id: t.id,
        thread: t,
        lane: item.lane,
        col: col,
        row: row,
        x: x,
        y: y,
        width: @node_width,
        height: @node_height,
        external?: item.is_external_ancestor?,
        parent_id: t.source_thread_id,
        latest_run: item.latest_run,
        latest_verification: item.latest_verification,
        spawned_count: item.spawned_count,
        cost_usd: item.cost_usd,
        stop_reason: item.stop_reason
      }
    end)
  end

  defp build_edge(parent, child, col1_nodes) do
    direct_handoff? = parent.col == 0 and child.col == 2

    cond do
      parent.col < child.col ->
        x1 = parent.x + parent.width
        y1 = parent.y + div(parent.height, 2)
        x2 = child.x
        y2 = child.y + div(child.height, 2)

        if direct_handoff? and col1_blocks_line?(col1_nodes, y1, y2) do
          # Route gracefully below the Design column so dashed direct-handoff lines
          # and their floating pill label never collide with Design card edges.
          lowest_col1 =
            col1_nodes
            |> Enum.map(&(&1.y + &1.height))
            |> Enum.max(fn -> max(y1, y2) end)

          # Solve arch_y so the cubic Bézier midpoint (t=0.5) clears lowest_col1 + 38
          # and the curve clears the Design column corners around t=0.25 / t=0.75.
          target_mid_y = max(lowest_col1 + 38, round((y1 + y2) / 2))
          arch_for_mid = ceil((target_mid_y - 0.125 * (y1 + y2)) / 0.75)
          arch_for_left = ceil((lowest_col1 + 4 - 0.421875 * y1 - 0.015625 * y2) / 0.5625)
          arch_for_right = ceil((lowest_col1 + 4 - 0.015625 * y1 - 0.421875 * y2) / 0.5625)
          arch_y = Enum.max([target_mid_y, arch_for_mid, arch_for_left, arch_for_right])

          cx1 = x1 + round((x2 - x1) * 0.20)
          cx2 = x2 - round((x2 - x1) * 0.20)
          path = "M #{x1} #{y1} C #{cx1} #{arch_y}, #{cx2} #{arch_y}, #{x2} #{y2}"
          {lx, ly} = cubic_midpoint(x1, y1, cx1, arch_y, cx2, arch_y, x2, y2)
          curve_max_y = cubic_curve_max_y(y1, arch_y, arch_y, y2)

          %{
            id: "#{parent.id}-#{child.id}",
            from_id: parent.id,
            to_id: child.id,
            direct_handoff?: true,
            path: path,
            label_x: round(lx),
            label_y: round(ly),
            max_y: max(curve_max_y, ly)
          }
        else
          dx = round((x2 - x1) * 0.45)
          cx1 = x1 + dx
          cx2 = x2 - dx
          path = "M #{x1} #{y1} C #{cx1} #{y1}, #{cx2} #{y2}, #{x2} #{y2}"
          {lx, ly} = cubic_midpoint(x1, y1, cx1, y1, cx2, y2, x2, y2)

          %{
            id: "#{parent.id}-#{child.id}",
            from_id: parent.id,
            to_id: child.id,
            direct_handoff?: direct_handoff?,
            path: path,
            label_x: round(lx),
            label_y: round(ly),
            max_y: max(y1, y2)
          }
        end

      true ->
        # Same-column or reverse-column handoff: crisp right-margin arc
        x1 = parent.x + parent.width
        y1 = parent.y + div(parent.height, 2)
        x2 = child.x + child.width
        y2 = child.y + div(child.height, 2)
        cx = max(x1, x2) + 36
        path = "M #{x1} #{y1} C #{cx} #{y1}, #{cx} #{y2}, #{x2} #{y2}"
        {lx, ly} = cubic_midpoint(x1, y1, cx, y1, cx, y2, x2, y2)

        %{
          id: "#{parent.id}-#{child.id}",
          from_id: parent.id,
          to_id: child.id,
          direct_handoff?: false,
          path: path,
          label_x: round(lx),
          label_y: round(ly),
          max_y: max(y1, y2)
        }
    end
  end

  defp col1_blocks_line?([], _y1, _y2), do: false

  defp col1_blocks_line?(col1_nodes, y1, y2) do
    mid_y = (y1 + y2) / 2.0
    min_y = min(y1, y2)
    max_y = max(y1, y2)

    Enum.any?(col1_nodes, fn n ->
      top = n.y - 12
      bottom = n.y + n.height + 12
      (mid_y >= top and mid_y <= bottom) or (min_y <= bottom and max_y >= top)
    end)
  end

  defp cubic_midpoint(x0, y0, x1, y1, x2, y2, x3, y3) do
    # B(0.5) = 1/8 * P0 + 3/8 * P1 + 3/8 * P2 + 1/8 * P3
    x = 0.125 * x0 + 0.375 * x1 + 0.375 * x2 + 0.125 * x3
    y = 0.125 * y0 + 0.375 * y1 + 0.375 * y2 + 0.125 * y3
    {x, y}
  end

  defp cubic_curve_max_y(y0, y1, y2, y3) do
    [0.0, 0.2, 0.35, 0.5, 0.65, 0.8, 1.0]
    |> Enum.map(fn t ->
      mt = 1.0 - t
      mt * mt * mt * y0 + 3 * mt * mt * t * y1 + 3 * mt * t * t * y2 + t * t * t * y3
    end)
    |> Enum.max()
  end

  defp collect_ancestors(node_id, node_map, visited, acc) do
    case Map.get(node_map, node_id) do
      %{parent_id: pid} when is_integer(pid) ->
        if Map.has_key?(node_map, pid) and not MapSet.member?(visited, pid) do
          collect_ancestors(pid, node_map, MapSet.put(visited, pid), [pid | acc])
        else
          Enum.reverse(acc)
        end

      _ ->
        Enum.reverse(acc)
    end
  end

  defp collect_descendants(node_id, parent_to_children, visited) do
    children = Map.get(parent_to_children, node_id, [])

    Enum.reduce(children, [], fn child_id, acc ->
      if MapSet.member?(visited, child_id) do
        acc
      else
        nested = collect_descendants(child_id, parent_to_children, MapSet.put(visited, child_id))
        [child_id | nested] ++ acc
      end
    end)
    |> Enum.uniq()
  end

  defp thread_type_col("research"), do: 0
  defp thread_type_col("design"), do: 1
  defp thread_type_col(_), do: 2

  defp index_rows(items) do
    items
    |> Enum.with_index()
    |> Map.new(fn {item, idx} -> {item.thread.id, idx} end)
  end

  defp sort_key_oldest(%{thread: t}) do
    ts = if t.inserted_at, do: DateTime.to_unix(t.inserted_at), else: 0
    {ts, t.id}
  end

  # --- Rollup & query helpers ---

  defp build_rollup(epic, threads, latest_runs, costs_by_thread, latest_verifications) do
    init_lanes = %{explore_draft: 0, working: 0, needs_you: 0, pr_open: 0, merged: 0}

    stats =
      Enum.reduce(
        threads,
        %{
          total_threads: 0,
          research_count: 0,
          design_count: 0,
          spec_count: 0,
          specs_merged_count: 0,
          specs_total_count: 0,
          needs_you_count: 0,
          working_count: 0,
          total_cost_usd: 0.0,
          lane_counts: init_lanes
        },
        fn thread, acc ->
          latest_run = Map.get(latest_runs, thread.id)
          latest_ver = Map.get(latest_verifications, thread.id)
          lane = status_lane(thread, latest_run: latest_run, latest_verification: latest_ver)
          cost = Map.get(costs_by_thread, thread.id, 0.0)
          is_spec? = thread.thread_type in ["spec", nil]

          %{
            total_threads: acc.total_threads + 1,
            research_count:
              acc.research_count + if(thread.thread_type == "research", do: 1, else: 0),
            design_count: acc.design_count + if(thread.thread_type == "design", do: 1, else: 0),
            spec_count: acc.spec_count + if(is_spec?, do: 1, else: 0),
            specs_merged_count:
              acc.specs_merged_count + if(is_spec? and thread.status == "merged", do: 1, else: 0),
            specs_total_count: acc.specs_total_count + if(is_spec?, do: 1, else: 0),
            needs_you_count: acc.needs_you_count + if(lane == :needs_you, do: 1, else: 0),
            working_count: acc.working_count + if(lane == :working, do: 1, else: 0),
            total_cost_usd: Float.round(acc.total_cost_usd + cost, 6),
            lane_counts: Map.update!(acc.lane_counts, lane, &(&1 + 1))
          }
        end
      )

    stats
    |> Map.put(:epic, epic)
    |> Map.put(:source_thread, epic.source_thread)
  end

  defp load_run_summaries([]), do: {%{}, %{}}

  defp load_run_summaries(thread_ids) do
    runs =
      Run
      |> where([r], r.thread_id in ^thread_ids)
      |> order_by([r], desc: r.inserted_at, desc: r.id)
      |> Repo.all()

    latest_by_thread =
      Enum.reduce(runs, %{}, fn run, acc ->
        Map.put_new(acc, run.thread_id, run)
      end)

    costs_by_thread =
      Enum.reduce(runs, %{}, fn run, acc ->
        cost = if is_number(run.cost_usd), do: run.cost_usd * 1.0, else: 0.0
        Map.update(acc, run.thread_id, cost, &Float.round(&1 + cost, 6))
      end)

    {latest_by_thread, costs_by_thread}
  end

  defp load_latest_verifications(latest_runs) do
    run_ids = Enum.map(latest_runs, fn {_, run} -> run.id end)

    Verification
    |> where([v], v.run_id in ^run_ids)
    |> order_by([v], desc: v.inserted_at, desc: v.id)
    |> Repo.all()
    |> Enum.reduce(%{}, fn v, acc ->
      case latest_runs[v.thread_id] do
        %Run{id: id} when id == v.run_id -> Map.put_new(acc, v.thread_id, v)
        _ -> acc
      end
    end)
  end

  defp load_spawned_counts([]), do: %{}

  defp load_spawned_counts(thread_ids) do
    Thread
    |> where([t], t.source_thread_id in ^thread_ids)
    |> group_by([t], t.source_thread_id)
    |> select([t], {t.source_thread_id, count(t.id)})
    |> Repo.all()
    |> Map.new()
  end

  defp extract_stop_reason(%Thread{status: "waiting_decision"}, latest_run, _latest_ver) do
    get_in((latest_run && latest_run.decision_json) || %{}, ["request", "headline"]) ||
      "Waiting on decision"
  end

  defp extract_stop_reason(_thread, _latest_run, %Verification{status: "unsafe", verdict_json: v}) do
    failed = Enum.count((v && v["gates"]) || [], &(&1["status"] == "failed"))

    if failed > 0 do
      "Verification UNSAFE (#{failed} failing #{if failed == 1, do: "gate", else: "gates"})"
    else
      "Verification UNSAFE"
    end
  end

  defp extract_stop_reason(_thread, %Run{status: status} = run, _latest_ver)
       when status in ["blocked", "error"] do
    present_string(run.error_message) ||
      present_string(run.result_json && run.result_json["reason"]) ||
      "Run #{status}"
  end

  defp extract_stop_reason(_, _, _), do: nil

  defp touch_epic(epic_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    from(e in Epic, where: e.id == ^epic_id)
    |> Repo.update_all(set: [updated_at: now])
  end

  defp stringify_keys(map) when is_map(map) do
    Map.new(map, fn
      {k, v} when is_atom(k) -> {Atom.to_string(k), v}
      {k, v} -> {to_string(k), v}
    end)
  end

  defp present_string(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp present_string(_), do: nil

  defp parse_optional_id(val) when is_integer(val) and val > 0, do: val

  defp parse_optional_id(val) when is_binary(val) do
    case Integer.parse(String.trim(val)) do
      {id, ""} when id > 0 -> id
      _ -> nil
    end
  end

  defp parse_optional_id(_), do: nil

  defp slugify(text) do
    slug =
      text
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/u, "-")
      |> String.trim("-")
      |> String.slice(0, 60)
      |> String.trim_trailing("-")

    if slug == "", do: "epic", else: slug
  end

  defp unique_slug(workspace_id, base_slug) do
    existing =
      Epic
      |> where([e], e.workspace_id == ^workspace_id)
      |> select([e], e.slug)
      |> Repo.all()
      |> MapSet.new()

    if MapSet.member?(existing, base_slug) do
      Stream.iterate(2, &(&1 + 1))
      |> Enum.find_value(fn n ->
        candidate = "#{base_slug}-#{n}"
        if not MapSet.member?(existing, candidate), do: candidate
      end)
    else
      base_slug
    end
  end
end
