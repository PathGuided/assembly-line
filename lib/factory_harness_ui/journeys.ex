defmodule FactoryHarnessUi.Journeys do
  @moduledoc """
  Workspace Product Graph context owning Canonical Surfaces (`SCRN-###`),
  User Journeys (`JRNY-###`), and typed Screen-to-Screen Connections & Seams.

  Canonical JSON documents live on disk under the workspace's confined Product
  Graph root (`surfaces/`, `journeys/`, `captures/`), while SQLite mirrors the
  indexed catalog and normalized connection edges for fast workspace queries,
  blast-radius lookups, and UI rendering.
  """

  import Ecto.Query

  alias FactoryHarnessUi.{DesignArtifacts, Repo, SpecFiles, Workspaces}
  alias FactoryHarnessUi.Design.LibraryFiles
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUi.Threads.Thread

  alias FactoryHarnessUi.Journeys.{
    Connection,
    Graph,
    Journey,
    ProductGraph,
    State,
    Store,
    Surface
  }

  alias FactoryHarnessUi.Workspaces.Workspace

  # --- Configuration & Root Resolution ------------------------------------

  @spec get_settings(Workspace.t() | pos_integer()) :: ProductGraph.t() | nil
  def get_settings(%Workspace{id: id}), do: get_settings(id)

  def get_settings(workspace_id) when is_integer(workspace_id) and workspace_id > 0 do
    Repo.get_by(ProductGraph, workspace_id: workspace_id)
  end

  def get_settings(_), do: nil

  @spec root_dir(Workspace.t() | pos_integer()) :: {:ok, String.t()} | {:error, term()}
  def root_dir(%Workspace{id: id}), do: root_dir(id)

  def root_dir(workspace_id) when is_integer(workspace_id) and workspace_id > 0 do
    custom =
      case get_settings(workspace_id) do
        %ProductGraph{root_path: path} -> path
        _ -> nil
      end

    Store.resolve_root(workspace_id, custom)
  end

  def root_dir(_), do: {:error, :invalid_workspace}

  @doc "Prepare only the two graph collections for a discovery run, outside all bound repositories."
  def prepare_discovery(%Workspace{} = ws) do
    with {:ok, ws} <- writable_workspace(ws.id),
         {:ok, path} <- root_dir(ws),
         :ok <- ensure_graph_dir(path, ws),
         {:ok, root} <- DesignArtifacts.canonical_dir(path),
         true <- root != Path.dirname(root),
         true <- Enum.all?(ws.repo_paths, &separate_from_graph?(&1, root)),
         :ok <- ensure_collection(root, "surfaces"),
         :ok <- ensure_collection(root, "journeys") do
      {:ok, root}
    else
      {:error, :read_only} -> {:error, :read_only}
      _ -> {:error, :invalid_graph_output}
    end
  end

  defp ensure_graph_dir(path, ws) do
    if path == Store.default_root(ws.id) do
      with :ok <- File.mkdir_p(Path.dirname(path)),
           {:ok, parent} <- DesignArtifacts.canonical_dir(Path.dirname(path)) do
        ensure_collection(parent, "product_graph")
      end
    else
      :ok
    end
  end

  defp ensure_collection(root, name) do
    path = Path.join(root, name)
    with :ok <- File.mkdir_p(path), {:ok, ^path} <- DesignArtifacts.canonical_dir(path), do: :ok
  end

  defp separate_from_graph?(repo, root) do
    case DesignArtifacts.canonical_dir(repo) do
      {:ok, target} ->
        not DesignArtifacts.inside_repo?(root, [target]) and
          not DesignArtifacts.inside_repo?(target, [root])

      _ ->
        false
    end
  end

  @spec configure_root(Workspace.t() | pos_integer(), String.t() | nil) ::
          {:ok, ProductGraph.t()} | {:error, term()}
  def configure_root(%Workspace{id: id}, path), do: configure_root(id, path)

  def configure_root(workspace_id, nil) when is_integer(workspace_id) do
    with :ok <- ensure_writable(workspace_id) do
      upsert_settings(workspace_id, %{root_path: nil})
      |> after_settings_change(workspace_id)
    end
  end

  def configure_root(workspace_id, "") when is_integer(workspace_id) do
    configure_root(workspace_id, nil)
  end

  def configure_root(workspace_id, path) when is_integer(workspace_id) and is_binary(path) do
    with :ok <- ensure_writable(workspace_id),
         {:ok, canonical} <- DesignArtifacts.canonical_dir(String.trim(path)),
         {:ok, record} <- upsert_settings(workspace_id, %{root_path: canonical}) do
      after_settings_change({:ok, record}, workspace_id)
    end
  end

  def configure_root(_, _), do: {:error, :invalid_root}

  # --- Reindexing On-Disk Corpus -> SQLite --------------------------------

  @doc """
  Reads canonical `surfaces/` and `journeys/` from disk, computes the Product
  Graph (`Graph.build/2`), and atomically refreshes SQLite index tables.
  """
  @spec reindex(Workspace.t() | pos_integer()) ::
          {:ok,
           %{
             surfaces: non_neg_integer(),
             journeys: non_neg_integer(),
             connections: non_neg_integer(),
             digest: String.t()
           }}
          | {:error, term()}
  def reindex(%Workspace{id: id}), do: reindex(id)

  def reindex(workspace_id) when is_integer(workspace_id) and workspace_id > 0 do
    with {:ok, root} <- root_dir(workspace_id),
         {:ok, %{surfaces: raw_surfaces, journeys: raw_journeys, digest: digest}} <-
           Store.load_all(root) do
      graph = Graph.build(raw_surfaces, raw_journeys)
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      surface_rows = build_surface_db_rows(workspace_id, raw_surfaces, graph, now)
      journey_rows = build_journey_db_rows(workspace_id, raw_journeys, graph, surface_rows, now)
      connection_rows = build_connection_db_rows(workspace_id, graph.edges, now)

      result =
        Repo.transaction(
          fn ->
            Repo.delete_all(from c in Connection, where: c.workspace_id == ^workspace_id)
            Repo.delete_all(from j in Journey, where: j.workspace_id == ^workspace_id)
            Repo.delete_all(from s in Surface, where: s.workspace_id == ^workspace_id)

            if surface_rows != [], do: Repo.insert_all(Surface, surface_rows)
            if journey_rows != [], do: Repo.insert_all(Journey, journey_rows)
            if connection_rows != [], do: Repo.insert_all(Connection, connection_rows)

            upsert_settings!(workspace_id, %{last_indexed_at: now, digest: digest})

            %{
              surfaces: length(surface_rows),
              journeys: length(journey_rows),
              connections: length(connection_rows),
              digest: digest
            }
          end,
          mode: :immediate
        )

      case result do
        {:ok, summary} ->
          Workspaces.broadcast(workspace_id, {:product_graph_updated, workspace_id})
          {:ok, summary}

        error ->
          error
      end
    end
  end

  def reindex(_), do: {:error, :invalid_workspace}

  # --- Querying Indexed Surfaces, Journeys & Connections ------------------

  @spec list_surfaces(Workspace.t() | pos_integer(), keyword()) :: [Surface.t()]
  def list_surfaces(ws_or_id, opts \\ [])

  def list_surfaces(%Workspace{id: id}, opts), do: list_surfaces(id, opts)

  def list_surfaces(workspace_id, opts) when is_integer(workspace_id) and workspace_id > 0 do
    query =
      from s in Surface,
        where: s.workspace_id == ^workspace_id,
        order_by: [asc: s.screen_id]

    query =
      case Keyword.get(opts, :repository) do
        repo when is_binary(repo) and repo != "" -> where(query, [s], s.repository == ^repo)
        _ -> query
      end

    Repo.all(query)
  end

  def list_surfaces(_, _), do: []

  @spec list_journeys(Workspace.t() | pos_integer(), keyword()) :: [Journey.t()]
  def list_journeys(ws_or_id, opts \\ [])

  def list_journeys(%Workspace{id: id}, opts), do: list_journeys(id, opts)

  def list_journeys(workspace_id, _opts) when is_integer(workspace_id) and workspace_id > 0 do
    Repo.all(
      from j in Journey,
        where: j.workspace_id == ^workspace_id,
        order_by: [asc: j.journey_id]
    )
  end

  def list_journeys(_, _), do: []

  @spec list_connections(Workspace.t() | pos_integer(), keyword()) :: [Connection.t()]
  def list_connections(ws_or_id, opts \\ [])

  def list_connections(%Workspace{id: id}, opts), do: list_connections(id, opts)

  def list_connections(workspace_id, opts) when is_integer(workspace_id) and workspace_id > 0 do
    query =
      from c in Connection,
        where: c.workspace_id == ^workspace_id,
        order_by: [asc: c.journey_id, asc: c.step_position, asc: c.edge_key]

    query =
      case Keyword.get(opts, :journey_id) do
        jid when is_binary(jid) and jid != "" -> where(query, [c], c.journey_id == ^jid)
        _ -> query
      end

    Repo.all(query)
  end

  def list_connections(_, _), do: []

  @spec get_surface(Workspace.t() | pos_integer(), String.t()) ::
          {:ok, %{record: Surface.t(), doc: map() | nil, digest: String.t() | nil}}
          | {:error, :not_found | :invalid_id}
  def get_surface(%Workspace{id: id}, selector), do: get_surface(id, selector)

  def get_surface(workspace_id, selector)
      when is_integer(workspace_id) and workspace_id > 0 and is_binary(selector) do
    record =
      cond do
        State.canonical_surface_id?(selector) ->
          Repo.get_by(Surface, workspace_id: workspace_id, screen_id: selector)

        Store.valid_slug?(selector) ->
          Repo.get_by(Surface, workspace_id: workspace_id, slug: selector)

        true ->
          nil
      end

    case record do
      nil ->
        {:error, :not_found}

      %Surface{} = surface ->
        {doc, digest} =
          with {:ok, root} <- root_dir(workspace_id),
               {:ok, %{doc: owner_doc, digest: d}} <- Store.read_surface_owner(root, surface.slug) do
            {owner_doc, d}
          else
            _ -> {nil, surface.digest}
          end

        {:ok, %{record: surface, doc: doc, digest: digest}}
    end
  end

  def get_surface(_, _), do: {:error, :invalid_id}

  @spec get_journey(Workspace.t() | pos_integer(), String.t()) ::
          {:ok,
           %{record: Journey.t(), doc: map() | nil, steps: [map()], digest: String.t() | nil}}
          | {:error, :not_found | :invalid_id}
  def get_journey(%Workspace{id: id}, selector), do: get_journey(id, selector)

  def get_journey(workspace_id, selector)
      when is_integer(workspace_id) and workspace_id > 0 and is_binary(selector) do
    record =
      cond do
        State.canonical_journey_id?(selector) ->
          Repo.get_by(Journey, workspace_id: workspace_id, journey_id: selector)

        Store.valid_slug?(selector) ->
          Repo.get_by(Journey, workspace_id: workspace_id, slug: selector)

        true ->
          nil
      end

    case record do
      nil ->
        {:error, :not_found}

      %Journey{} = journey ->
        {doc, steps, digest} =
          with {:ok, root} <- root_dir(workspace_id),
               {:ok, %{doc: owner_doc, digest: d}} <- read_journey_by_record(root, journey) do
            {owner_doc, State.ordered_steps(owner_doc["steps"]), d}
          else
            _ -> {nil, [], journey.digest}
          end

        {:ok, %{record: journey, doc: doc, steps: steps, digest: digest}}
    end
  end

  def get_journey(_, _), do: {:error, :invalid_id}

  # --- Graph, Neighborhood & Blast Radius ---------------------------------

  @spec workspace_graph(Workspace.t() | pos_integer()) :: {:ok, Graph.graph()} | {:error, term()}
  def workspace_graph(%Workspace{id: id}), do: workspace_graph(id)

  def workspace_graph(workspace_id) when is_integer(workspace_id) and workspace_id > 0 do
    with {:ok, root} <- root_dir(workspace_id),
         {:ok, %{surfaces: raw_surfaces, journeys: raw_journeys}} <- Store.load_all(root) do
      {:ok, Graph.build(raw_surfaces, raw_journeys)}
    end
  end

  def workspace_graph(_), do: {:error, :invalid_workspace}

  @spec surface_neighborhood(Workspace.t() | pos_integer(), String.t()) ::
          {:ok, map()} | {:error, term()}
  def surface_neighborhood(ws_or_id, screen_id) when is_binary(screen_id) do
    with {:ok, graph} <- workspace_graph(ws_or_id) do
      {:ok, Graph.surface_neighborhood(graph, screen_id)}
    end
  end

  @spec blast_radius(Workspace.t() | pos_integer(), [String.t()]) ::
          {:ok, map()} | {:error, term()}
  def blast_radius(ws_or_id, surface_ids) when is_list(surface_ids) do
    with {:ok, graph} <- workspace_graph(ws_or_id) do
      {:ok, Graph.blast_radius(graph, surface_ids)}
    end
  end

  # --- Canonical Upserts (Disk First + Reindex) ---------------------------

  @spec upsert_surface(Workspace.t() | pos_integer(), map(), keyword()) ::
          {:ok, %{surface: Surface.t(), digest: String.t()}} | {:error, term()}
  def upsert_surface(ws_or_id, doc, opts \\ [])

  def upsert_surface(%Workspace{id: id}, doc, opts), do: upsert_surface(id, doc, opts)

  def upsert_surface(workspace_id, doc, opts)
      when is_integer(workspace_id) and workspace_id > 0 and is_map(doc) do
    doc = stringify_keys(doc)
    slug = doc["slug"] || doc["id"]

    if Store.valid_slug?(slug) and State.canonical_surface_id?(doc["screen_id"]) do
      update_graph(workspace_id, fn root, corpus ->
        conflict =
          Enum.any?(corpus.surfaces, fn row ->
            id = State.canonical_surface_id(row)
            other_slug = normalize_slug(row["slug"] || row["id"], id)

            (id == doc["screen_id"] and other_slug != slug) or
              (id != doc["screen_id"] and other_slug == slug)
          end)

        with false <- conflict,
             {:ok, %{digest: digest}} <-
               Store.put_indexed_owner(root, "surfaces", surface_summary(doc), fn ->
                 Store.write_surface_owner(root, slug, doc, opts)
               end),
             {:ok, _} <- reindex(workspace_id),
             %Surface{} = record <- Repo.get_by(Surface, workspace_id: workspace_id, slug: slug) do
          {:ok, %{surface: record, digest: digest}}
        else
          true -> {:error, :conflict}
          nil -> {:error, :invalid_document}
          error -> error
        end
      end)
    else
      {:error, :invalid_id}
    end
  end

  @spec upsert_journey(Workspace.t() | pos_integer(), map(), keyword()) ::
          {:ok, %{journey: Journey.t(), digest: String.t()}} | {:error, term()}
  def upsert_journey(ws_or_id, doc, opts \\ [])

  def upsert_journey(%Workspace{id: id}, doc, opts), do: upsert_journey(id, doc, opts)

  def upsert_journey(workspace_id, doc, opts)
      when is_integer(workspace_id) and workspace_id > 0 and is_map(doc) do
    doc = stringify_keys(doc)
    journey_id = doc["journey_id"] || doc["id"]

    if State.canonical_journey_id?(journey_id) and
         (is_nil(doc["slug"]) or Store.valid_slug?(doc["slug"])) do
      update_graph(workspace_id, fn root, corpus ->
        existing = Enum.find(corpus.journeys, &((&1["journey_id"] || &1["id"]) == journey_id))
        owner_dir = (existing && existing[:owner_dir]) || journey_id
        doc = if owner_dir != journey_id, do: Map.put_new(doc, "slug", owner_dir), else: doc
        slug = normalize_slug(doc["slug"], journey_id)

        conflict =
          Enum.any?(corpus.journeys, fn row ->
            id = row["journey_id"] || row["id"]
            id != journey_id and normalize_slug(row["slug"], id) == slug
          end)

        with false <- conflict,
             {:ok, %{digest: digest}} <-
               Store.put_indexed_owner(root, "journeys", journey_summary(doc), fn ->
                 Store.write_journey_owner(
                   root,
                   journey_id,
                   doc,
                   Keyword.put(opts, :owner_dir, owner_dir)
                 )
               end),
             {:ok, _} <- reindex(workspace_id),
             %Journey{} = record <-
               Repo.get_by(Journey, workspace_id: workspace_id, journey_id: journey_id) do
          {:ok, %{journey: record, digest: digest}}
        else
          true -> {:error, :conflict}
          nil -> {:error, :invalid_document}
          error -> error
        end
      end)
    else
      {:error, :invalid_id}
    end
  end

  defp update_graph(workspace_id, fun) do
    with :ok <- ensure_writable(workspace_id),
         {:ok, root} <- root_dir(workspace_id) do
      LibraryFiles.lock({__MODULE__, root}, fn ->
        with {:ok, corpus} <- Store.load_all(root), do: fun.(root, corpus)
      end)
    end
  end

  defp ensure_writable(id) do
    with {:ok, _} <- writable_workspace(id), do: :ok
  end

  @doc false
  def writable_workspace(id) do
    case Workspaces.get_workspace(id) do
      %Workspace{} = ws -> if DocBridge.writable?(ws), do: {:ok, ws}, else: {:error, :read_only}
      nil -> {:error, :invalid_workspace}
    end
  end

  @doc false
  def surface_owner(id, selector) do
    with {:ok, %{record: record, doc: doc, digest: digest} = owner} <- get_surface(id, selector),
         true <-
           is_map(doc) and record.screen_id == doc["screen_id"] and
             record.slug == (doc["slug"] || doc["id"]) and record.digest == digest do
      {:ok, owner}
    else
      {:error, _} = error -> error
      _ -> {:error, :stale}
    end
  end

  # --- Confined Capture Resolution ----------------------------------------

  @spec resolve_capture(Workspace.t() | pos_integer(), String.t(), keyword()) ::
          {:ok, String.t(), :live | :design_fallback}
          | {:error, :not_found | :forbidden | :invalid_id}
  def resolve_capture(ws_or_id, selector, opts \\ [])

  def resolve_capture(%Workspace{id: id}, selector, opts),
    do: resolve_capture(id, selector, opts)

  def resolve_capture(workspace_id, selector, opts)
      when is_integer(workspace_id) and workspace_id > 0 and is_binary(selector) do
    with {:ok, root} <- root_dir(workspace_id),
         {:ok, %{record: surface}} <- get_surface(workspace_id, selector) do
      allowed = &workspace_design?(workspace_id, &1)
      Store.resolve_capture(root, surface, Keyword.put(opts, :linked_package?, allowed))
    else
      {:error, :not_found} -> {:error, :not_found}
      {:error, :invalid_id} -> {:error, :invalid_id}
      _ -> {:error, :not_found}
    end
  end

  def resolve_capture(_, _, _), do: {:error, :invalid_id}

  @spec resolve_asset_path(Workspace.t() | pos_integer(), String.t() | [String.t()]) ::
          {:ok, String.t()} | {:error, :forbidden | :not_found}
  def resolve_asset_path(%Workspace{id: id}, rel_path), do: resolve_asset_path(id, rel_path)

  def resolve_asset_path(workspace_id, rel_path)
      when is_integer(workspace_id) and workspace_id > 0 do
    with {:ok, root} <- root_dir(workspace_id) do
      Store.resolve_asset_path(root, rel_path)
    else
      _ -> {:error, :not_found}
    end
  end

  def resolve_asset_path(_, _), do: {:error, :not_found}

  # --- Private projection helpers -----------------------------------------

  defp workspace_design?(workspace_id, package) do
    store = {SpecFiles.state_dir(), ["workspaces", to_string(workspace_id), "designs"]}

    owned =
      with {:ok, dir} <- LibraryFiles.directory(store),
           {:ok, canonical} <- DesignArtifacts.canonical_dir(dir) do
        String.starts_with?(package, canonical <> "/")
      else
        _ -> false
      end

    owned or
      from(t in Thread,
        where:
          t.workspace_id == ^workspace_id and t.thread_type == "design" and
            not is_nil(t.design_package_path),
        select: t.design_package_path
      )
      |> Repo.all()
      |> Enum.any?(&(DesignArtifacts.canonical_dir(&1) == {:ok, package}))
  end

  defp upsert_settings(workspace_id, attrs) do
    existing = get_settings(workspace_id) || %ProductGraph{workspace_id: workspace_id}
    attrs = Map.put(attrs, :workspace_id, workspace_id)

    existing
    |> ProductGraph.changeset(attrs)
    |> Repo.insert_or_update()
  end

  defp upsert_settings!(workspace_id, attrs) do
    case upsert_settings(workspace_id, attrs) do
      {:ok, record} -> record
      {:error, cs} -> Repo.rollback(cs)
    end
  end

  defp after_settings_change({:ok, record}, workspace_id) do
    _ = reindex(workspace_id)
    {:ok, record}
  end

  defp after_settings_change(error, _workspace_id), do: error

  defp read_journey_by_record(root, %Journey{journey_id: jid, slug: slug}) do
    case Store.read_journey_owner(root, jid) do
      {:ok, _} = hit -> hit
      _ -> Store.read_journey_owner(root, slug)
    end
  end

  defp surface_summary(doc) do
    %{
      "screen_id" => doc["screen_id"],
      "id" => doc["slug"] || doc["id"],
      "slug" => doc["slug"] || doc["id"],
      "name" => doc["name"] || doc["screen_id"],
      "repository" => doc["repository"],
      "route_pattern" => doc["route_pattern"],
      "shell_group" => doc["shell_group"],
      "implementation_status" => doc["implementation_status"] || "planned",
      "polish_state" => extract_polish_state(doc),
      "ai_triage_count" => extract_triage_count(doc),
      "has_live_capture" => present?(doc["live_capture"]),
      "has_design_capture" => present?(doc["design_capture"])
    }
  end

  defp journey_summary(doc) do
    steps = State.ordered_steps(doc["steps"])
    surface_ids = journey_surfaces(doc, steps)

    %{
      "id" => doc["journey_id"] || doc["id"],
      "journey_id" => doc["journey_id"] || doc["id"],
      "slug" => doc["slug"] || String.downcase(doc["journey_id"] || doc["id"]),
      "title" => doc["title"] || doc["journey_id"] || doc["id"],
      "actor" => doc["actor"],
      "implementation_status" => doc["implementation_status"] || doc["status"] || "planned",
      "steps_count" => step_count(doc, steps, surface_ids),
      "surface_ids" => surface_ids,
      "continues_in" => List.wrap(doc["continues_in"])
    }
  end

  defp journey_surfaces(doc, []), do: string_list(doc["surface_ids"])

  defp journey_surfaces(_doc, steps) do
    steps
    |> Enum.map(&(&1["screen_id"] || &1["surface_id"]))
    |> Enum.filter(&is_binary/1)
  end

  defp step_count(%{"steps_count" => count}, [], ids) when is_integer(count),
    do: max(count, length(ids))

  defp step_count(_, steps, ids), do: max(length(steps), length(ids))

  defp build_surface_db_rows(workspace_id, raw_surfaces, graph, now) do
    Enum.map(raw_surfaces, fn doc ->
      screen_id = State.canonical_surface_id(doc)
      node = Map.get(graph.nodes_by_id, screen_id, %{})
      slug = normalize_slug(doc["slug"] || doc["id"], screen_id)
      {design_pkg, design_screen} = extract_design_baseline(doc)

      %{
        workspace_id: workspace_id,
        screen_id: screen_id,
        slug: slug,
        name: non_empty(doc["name"]) || screen_id,
        repository: non_empty(doc["repository"]),
        route_pattern: non_empty(doc["route_pattern"]),
        sample_path: non_empty(doc["sample_path"]),
        shell_group: non_empty(doc["shell_group"]),
        implementation_status:
          valid_in(doc["implementation_status"], Surface.statuses(), "planned"),
        polish_state: valid_in(extract_polish_state(doc), Surface.polish_states(), "planned"),
        ai_triage_count: extract_triage_count(doc),
        design_package_path: design_pkg,
        design_screen_id: design_screen,
        live_capture_path: non_empty(doc["live_capture"]),
        design_capture_path: non_empty(doc["design_capture"]),
        shared_journey_count: Map.get(node, :shared_journey_count, 0),
        inbound_count: Map.get(node, :inbound_count, 0),
        outbound_count: Map.get(node, :outbound_count, 0),
        promises_json: string_list(doc["promises"]),
        source_files_json: string_list(doc["source_files"]),
        digest: doc["__digest"] || Store.sha256(Jason.encode!(doc)),
        inserted_at: now,
        updated_at: now
      }
    end)
    |> Enum.uniq_by(& &1.slug)
  end

  defp build_journey_db_rows(workspace_id, raw_journeys, graph, surface_rows, now) do
    surface_by_key =
      Enum.reduce(surface_rows, %{}, fn row, acc ->
        acc
        |> Map.put(row.screen_id, row)
        |> Map.put(row.slug, row)
      end)

    crossings = Enum.frequencies_by(graph.cross_repo_seams, & &1.journey_id)

    Enum.map(raw_journeys, fn doc ->
      jid = doc["journey_id"] || doc["id"]
      slug = normalize_slug(doc["slug"], jid)
      steps = State.ordered_steps(doc["steps"])

      step_surfaces = journey_surfaces(doc, steps)

      canonical_ids =
        Enum.map(step_surfaces, fn sel ->
          case Map.get(surface_by_key, sel) do
            %{screen_id: sid} -> sid
            _ -> sel
          end
        end)

      needs_polish =
        canonical_ids
        |> Enum.uniq()
        |> Enum.count(fn sid ->
          match?(%{polish_state: "needs_polish"}, Map.get(surface_by_key, sid))
        end)

      %{
        workspace_id: workspace_id,
        journey_id: jid,
        slug: slug,
        title: non_empty(doc["title"]) || jid,
        actor: non_empty(doc["actor"]),
        trigger: non_empty(doc["trigger"]),
        outcome: non_empty(doc["outcome"]),
        status:
          valid_in(doc["implementation_status"] || doc["status"], Journey.statuses(), "planned"),
        step_count: step_count(doc, steps, canonical_ids),
        seam_count: Map.get(crossings, jid, 0),
        needs_polish_count: needs_polish,
        surface_ids_json: canonical_ids,
        continues_in_json: string_list(doc["continues_in"]),
        digest: doc["__digest"] || Store.sha256(Jason.encode!(doc)),
        inserted_at: now,
        updated_at: now
      }
    end)
    |> Enum.uniq_by(& &1.slug)
  end

  defp build_connection_db_rows(workspace_id, edges, now) do
    Enum.map(edges, fn e ->
      %{
        workspace_id: workspace_id,
        edge_key: e.edge_key,
        from_surface_id: e.from_surface_id,
        to_surface_id: e.to_surface_id,
        journey_id: e.journey_id,
        step_position: e.step_position,
        kind: e.kind,
        channel: e.channel,
        trigger_cta: e.trigger_cta,
        context_established_json: e.context_established,
        context_required_json: e.context_required,
        context_lost_json: e.context_lost,
        risk_severity: e.risk_severity,
        citations_json: e.citations,
        inserted_at: now,
        updated_at: now
      }
    end)
  end

  defp extract_polish_state(doc) do
    case doc["polish"] do
      %{"state" => state} when is_binary(state) -> state
      _ -> doc["polish_state"] || "planned"
    end
  end

  defp extract_triage_count(doc) do
    cond do
      is_integer(doc["ai_triage_count"]) and doc["ai_triage_count"] >= 0 ->
        doc["ai_triage_count"]

      is_map(doc["polish"]) and is_list(doc["polish"]["ai_triage_notes"]) ->
        length(doc["polish"]["ai_triage_notes"])

      true ->
        0
    end
  end

  defp extract_design_baseline(doc) do
    case doc["design_baseline"] do
      %{"package_path" => pkg} = b ->
        {non_empty(pkg), non_empty(to_str_opt(b["screen_id"] || b["screen"]))}

      %{"design" => design} = b ->
        {non_empty(design), non_empty(to_str_opt(b["screen_id"] || b["screen"]))}

      _ ->
        {non_empty(doc["design_package_path"]), non_empty(doc["design_screen_id"])}
    end
  end

  defp normalize_slug(raw, fallback) do
    candidate =
      (raw || fallback || "")
      |> to_string()
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9-]+/, "-")
      |> String.trim("-")
      |> String.slice(0, 64)

    if Store.valid_slug?(candidate), do: candidate, else: String.downcase(fallback)
  end

  defp valid_in(value, allowed, default) do
    if is_binary(value) and value in allowed, do: value, else: default
  end

  defp stringify_keys(map) when is_map(map) do
    Map.new(map, fn
      {k, v} when is_atom(k) -> {Atom.to_string(k), v}
      {k, v} -> {k, v}
    end)
  end

  defp to_str_opt(nil), do: nil
  defp to_str_opt(v) when is_binary(v), do: v
  defp to_str_opt(v) when is_integer(v), do: Integer.to_string(v)
  defp to_str_opt(_), do: nil

  defp non_empty(v) when is_binary(v) do
    trimmed = String.trim(v)
    if trimmed == "", do: nil, else: trimmed
  end

  defp non_empty(_), do: nil

  defp present?(v), do: non_empty(v) != nil

  defp string_list(list) when is_list(list) do
    list |> Enum.filter(&is_binary/1) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
  end

  defp string_list(_), do: []
end
