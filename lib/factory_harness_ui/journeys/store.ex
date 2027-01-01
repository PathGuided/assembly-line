defmodule FactoryHarnessUi.Journeys.Store do
  @moduledoc """
  Path-confined local filesystem store for workspace Product Graph artifacts:
  - `surfaces/index.json` + `surfaces/<slug>/surface.json`
  - `journeys/index.json` + `journeys/<id>/journey.json`
  - `captures/...` (live captures) with explicit `design_baseline` fallback.

  All reads and writes confine paths strictly inside the canonical root via
  `DesignArtifacts` symlink checks, validate canonical IDs/slugs, cap payload
  sizes, and support optional `expected_sha256` compare-and-swap writes.
  """

  alias FactoryHarnessUi.{DesignArtifacts, SpecFiles}
  alias FactoryHarnessUi.Design.LibraryFiles
  alias FactoryHarnessUi.Journeys.State

  @max_index_bytes 1_048_576
  @max_owner_bytes 262_144
  @max_capture_bytes 10_485_760
  @slug_re ~r/\A[a-z0-9][a-z0-9-]{0,63}\z/
  @capture_exts MapSet.new(~w(.png .jpg .jpeg .webp .svg))

  @spec default_root(pos_integer()) :: String.t()
  def default_root(workspace_id) when is_integer(workspace_id) and workspace_id > 0 do
    Path.join([
      SpecFiles.state_dir(),
      "workspaces",
      Integer.to_string(workspace_id),
      "product_graph"
    ])
  end

  @spec resolve_root(pos_integer(), String.t() | nil) :: {:ok, String.t()} | {:error, term()}
  def resolve_root(workspace_id, nil), do: {:ok, default_root(workspace_id)}
  def resolve_root(workspace_id, ""), do: {:ok, default_root(workspace_id)}

  def resolve_root(_workspace_id, custom_path) when is_binary(custom_path) do
    DesignArtifacts.canonical_dir(String.trim(custom_path))
  end

  def resolve_root(_, _), do: {:error, :invalid_root}

  @spec sha256(binary()) :: String.t()
  def sha256(bytes) when is_binary(bytes) do
    :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
  end

  @spec valid_slug?(term()) :: boolean()
  def valid_slug?(slug) when is_binary(slug), do: Regex.match?(@slug_re, slug)
  def valid_slug?(_), do: false

  # --- Reading surfaces & journeys ----------------------------------------

  @spec load_all(String.t()) :: {:ok, %{surfaces: [map()], journeys: [map()], digest: String.t()}}
  def load_all(root) when is_binary(root) do
    case DesignArtifacts.canonical_dir(root) do
      {:ok, canonical_root} ->
        surfaces = load_surfaces(canonical_root)
        journeys = load_journeys(canonical_root)
        digest = compute_corpus_digest(surfaces, journeys)
        {:ok, %{surfaces: surfaces, journeys: journeys, digest: digest}}

      {:error, _} ->
        {:ok, %{surfaces: [], journeys: [], digest: sha256("empty")}}
    end
  end

  @spec read_surface_owner(String.t(), String.t()) ::
          {:ok, %{doc: map(), bytes: binary(), digest: String.t(), rel: String.t()}}
          | {:error, :invalid_id | :not_found | :invalid_document | :forbidden}
  def read_surface_owner(root, slug) when is_binary(root) and is_binary(slug) do
    if valid_slug?(slug) do
      read_json_doc(root, "surfaces/#{slug}/surface.json", @max_owner_bytes)
    else
      {:error, :invalid_id}
    end
  end

  def read_surface_owner(_, _), do: {:error, :invalid_id}

  @spec read_journey_owner(String.t(), String.t()) ::
          {:ok, %{doc: map(), bytes: binary(), digest: String.t(), rel: String.t()}}
          | {:error, :invalid_id | :not_found | :invalid_document | :forbidden}
  def read_journey_owner(root, journey_id) when is_binary(root) and is_binary(journey_id) do
    cond do
      State.canonical_journey_id?(journey_id) or valid_slug?(journey_id) ->
        read_json_doc(root, "journeys/#{journey_id}/journey.json", @max_owner_bytes)

      true ->
        {:error, :invalid_id}
    end
  end

  def read_journey_owner(_, _), do: {:error, :invalid_id}

  # --- Confined atomic CAS writes -----------------------------------------

  @spec write_surface_owner(String.t(), String.t(), map(), keyword()) ::
          {:ok, %{digest: String.t(), rel: String.t()}}
          | {:error, :invalid_id | :conflict | :too_large | File.posix() | term()}
  def write_surface_owner(root, slug, doc, opts \\ [])
      when is_binary(root) and is_binary(slug) and is_map(doc) do
    with true <- valid_slug?(slug),
         screen_id when is_binary(screen_id) <-
           Map.get(doc, "screen_id") || Map.get(doc, :screen_id),
         true <- State.canonical_surface_id?(screen_id) do
      rel = "surfaces/#{slug}/surface.json"
      write_json_cas(root, rel, doc, @max_owner_bytes, opts)
    else
      _ -> {:error, :invalid_id}
    end
  end

  @spec write_journey_owner(String.t(), String.t(), map(), keyword()) ::
          {:ok, %{digest: String.t(), rel: String.t()}}
          | {:error, :invalid_id | :conflict | :too_large | File.posix() | term()}
  def write_journey_owner(root, journey_id, doc, opts \\ [])
      when is_binary(root) and is_binary(journey_id) and is_map(doc) do
    dir = Keyword.get(opts, :owner_dir, journey_id)

    with true <- State.canonical_journey_id?(journey_id),
         true <- dir == journey_id or (valid_slug?(dir) and dir == doc["slug"]) do
      rel = "journeys/#{dir}/journey.json"
      write_json_cas(root, rel, doc, @max_owner_bytes, opts)
    else
      _ -> {:error, :invalid_id}
    end
  end

  @spec write_surfaces_index(String.t(), [map()]) ::
          {:ok, %{digest: String.t()}} | {:error, term()}
  def write_surfaces_index(root, surface_rows) when is_binary(root) and is_list(surface_rows) do
    payload = %{"version" => 1, "surfaces" => surface_rows}
    write_json_cas(root, "surfaces/index.json", payload, @max_index_bytes, [])
  end

  @spec write_journeys_index(String.t(), [map()]) ::
          {:ok, %{digest: String.t()}} | {:error, term()}
  def write_journeys_index(root, journey_rows) when is_binary(root) and is_list(journey_rows) do
    payload = %{"version" => 1, "journeys" => journey_rows}
    write_json_cas(root, "journeys/index.json", payload, @max_index_bytes, [])
  end

  # Update only the addressed summary. Imported rows may be the only copy of a journey.
  def put_indexed_owner(root, collection, summary, write_owner)
      when collection in ["surfaces", "journeys"] do
    rel = "#{collection}/index.json"

    with {:ok, index, revision} <- read_index(root, collection, rel),
         {:ok, updated} <- replace_summary(index, collection, summary),
         {:ok, owner} <- write_owner.(),
         {:ok, _} <-
           write_json_cas(root, rel, updated, @max_index_bytes, expected_sha256: revision) do
      {:ok, owner}
    end
  end

  defp read_index(root, collection, rel) do
    case read_json_doc(root, rel, @max_index_bytes) do
      {:ok, %{doc: %{^collection => rows} = doc, digest: digest}} when is_list(rows) ->
        if Enum.all?(rows, &is_map/1), do: {:ok, doc, digest}, else: {:error, :invalid_document}

      {:error, :not_found} ->
        {:ok, %{collection => [], "version" => 1}, ""}

      {:error, _} = error ->
        error

      _ ->
        {:error, :invalid_document}
    end
  end

  defp replace_summary(index, collection, summary) do
    id = if collection == "surfaces", do: "screen_id", else: "journey_id"
    rows = index[collection]
    pos = Enum.find_index(rows, fn row -> (row[id] || row["id"]) == summary[id] end)
    rows = if pos, do: List.replace_at(rows, pos, summary), else: rows ++ [summary]
    updated = Map.put(index, collection, rows)

    if byte_size(Jason.encode!(updated, pretty: true)) < @max_index_bytes,
      do: {:ok, updated},
      else: {:error, :too_large}
  end

  # --- Confined asset & capture resolution --------------------------------

  @spec resolve_asset_path(String.t(), String.t() | [String.t()]) ::
          {:ok, String.t()} | {:error, :forbidden | :not_found}
  def resolve_asset_path(root, rel_path) when is_binary(root) do
    DesignArtifacts.resolve_asset_path(root, rel_path)
  end

  def resolve_asset_path(_, _), do: {:error, :not_found}

  @doc """
  Resolves a capture image for a canonical surface with honest provenance:
  returns `{:ok, abs_path, :live}` or `{:ok, abs_path, :design_fallback}`.

  Options:
    * `:kind` — `:auto` (default, live then design fallback), `:live`, or `:design`
  """
  @spec resolve_capture(String.t(), map(), keyword()) ::
          {:ok, String.t(), :live | :design_fallback} | {:error, :not_found | :forbidden}
  def resolve_capture(root, surface, opts \\ []) when is_binary(root) and is_map(surface) do
    kind = Keyword.get(opts, :kind, :auto)

    case kind do
      :live ->
        resolve_live_capture(root, surface, opts)

      :design ->
        resolve_design_capture(root, surface, opts)

      _auto ->
        case resolve_live_capture(root, surface, opts) do
          {:ok, _, :live} = hit -> hit
          _ -> resolve_design_capture(root, surface, opts)
        end
    end
  end

  # --- Internal loading ---------------------------------------------------

  defp load_surfaces(root) do
    index_rows =
      case read_json_doc(root, "surfaces/index.json", @max_index_bytes) do
        {:ok, %{doc: %{"surfaces" => rows}}} when is_list(rows) -> Enum.filter(rows, &is_map/1)
        _ -> []
      end

    owner_slugs = discover_owner_dirs(root, "surfaces", &valid_slug?/1)

    owner_docs =
      owner_slugs
      |> Enum.flat_map(fn slug ->
        case read_surface_owner(root, slug) do
          {:ok, %{doc: doc, digest: digest}} ->
            [Map.put(doc, "__digest", digest) |> Map.put_new("slug", slug)]

          _ ->
            []
        end
      end)

    merge_surface_records(index_rows, owner_docs)
  end

  defp merge_surface_records(index_rows, owner_docs) do
    owners_by_key =
      Enum.reduce(owner_docs, %{}, fn doc, acc ->
        keys =
          [doc["screen_id"], doc["slug"], doc["id"]]
          |> Enum.filter(&(is_binary(&1) and &1 != ""))

        Enum.reduce(keys, acc, &Map.put(&2, &1, doc))
      end)

    merged_from_index =
      Enum.map(index_rows, fn row ->
        owner =
          owners_by_key[row["screen_id"]] || owners_by_key[row["slug"]] ||
            owners_by_key[row["id"]]

        # Owner document is the authority over index summaries when present.
        if owner do
          Map.put_new(owner, "screen_id", State.canonical_surface_id(row))
        else
          row
        end
      end)

    seen_ids =
      merged_from_index
      |> Enum.map(&(&1["screen_id"] || &1["id"]))
      |> MapSet.new()

    extra_owners =
      Enum.reject(owner_docs, fn doc ->
        MapSet.member?(seen_ids, doc["screen_id"] || doc["id"])
      end)

    (merged_from_index ++ extra_owners)
    |> Enum.filter(&(State.canonical_surface_id(&1) != nil))
    |> Enum.uniq_by(&State.canonical_surface_id/1)
  end

  defp load_journeys(root) do
    index_rows =
      case read_json_doc(root, "journeys/index.json", @max_index_bytes) do
        {:ok, %{doc: %{"journeys" => rows}}} when is_list(rows) -> Enum.filter(rows, &is_map/1)
        _ -> []
      end

    owner_dirs =
      discover_owner_dirs(root, "journeys", fn name ->
        State.canonical_journey_id?(name) or valid_slug?(name)
      end)

    owner_docs =
      owner_dirs
      |> Enum.flat_map(fn dir ->
        case read_journey_owner(root, dir) do
          {:ok, %{doc: doc, digest: digest}} ->
            doc =
              if valid_slug?(dir),
                do: Map.put_new(doc, "slug", dir),
                else: Map.put_new(doc, "journey_id", dir)

            [doc |> Map.put("__digest", digest) |> Map.put(:owner_dir, dir)]

          _ ->
            []
        end
      end)

    merge_journey_records(index_rows, owner_docs)
  end

  defp merge_journey_records(index_rows, owner_docs) do
    owners_by_key =
      Enum.reduce(owner_docs, %{}, fn doc, acc ->
        keys =
          [doc["journey_id"], doc["id"], doc["slug"]]
          |> Enum.filter(&(is_binary(&1) and &1 != ""))

        Enum.reduce(keys, acc, &Map.put(&2, &1, doc))
      end)

    merged_from_index =
      Enum.map(index_rows, fn row ->
        owner =
          owners_by_key[row["journey_id"]] || owners_by_key[row["id"]] ||
            owners_by_key[row["slug"]]

        if owner do
          Map.put_new(owner, "journey_id", owner["id"] || row["journey_id"] || row["id"])
        else
          row
        end
      end)

    seen_ids =
      merged_from_index
      |> Enum.map(&(&1["journey_id"] || &1["id"]))
      |> MapSet.new()

    extra_owners =
      Enum.reject(owner_docs, fn doc ->
        MapSet.member?(seen_ids, doc["journey_id"] || doc["id"])
      end)

    (merged_from_index ++ extra_owners)
    |> Enum.filter(fn doc ->
      id = doc["journey_id"] || doc["id"]
      State.canonical_journey_id?(id)
    end)
    |> Enum.uniq_by(&(&1["journey_id"] || &1["id"]))
  end

  defp discover_owner_dirs(root, subdir, validator) do
    dir = Path.join(root, subdir)

    with {:ok, canonical_dir} <- DesignArtifacts.canonical_dir(dir),
         true <- canonical_dir == root or String.starts_with?(canonical_dir, root <> "/"),
         {:ok, entries} <- File.ls(canonical_dir) do
      entries
      |> Enum.filter(validator)
      |> Enum.sort()
    else
      _ -> []
    end
  end

  defp read_json_doc(root, rel, max_bytes) do
    with {:ok, abs_path} <- DesignArtifacts.resolve_asset_path(root, rel),
         {:ok, %{size: size}} when size <= max_bytes <- File.stat(abs_path),
         {:ok, bytes} when byte_size(bytes) <= max_bytes <- File.read(abs_path),
         {:ok, doc} when is_map(doc) <- Jason.decode(bytes) do
      {:ok, %{doc: doc, bytes: bytes, digest: sha256(bytes), rel: rel}}
    else
      {:error, :forbidden} -> {:error, :forbidden}
      {:error, :not_found} -> {:error, :not_found}
      {:error, :enoent} -> {:error, :not_found}
      _ -> {:error, :invalid_document}
    end
  end

  defp write_json_cas(root, rel, doc, max_bytes, opts) do
    expected = Keyword.get(opts, :expected_sha256)
    bytes = Jason.encode!(doc, pretty: true) <> "\n"

    if byte_size(bytes) > max_bytes do
      {:error, :too_large}
    else
      :global.trans(
        {{__MODULE__, root, rel}, self()},
        fn ->
          with :ok <- File.mkdir_p(root),
               {:ok, canonical_root} <- DesignArtifacts.canonical_dir(root),
               :ok <- verify_cas(canonical_root, rel, expected),
               {:ok, dest} <- safe_write_target(canonical_root, rel),
               :ok <- atomic_write(dest, bytes) do
            {:ok, %{digest: sha256(bytes), rel: rel}}
          end
        end,
        [node()]
      )
    end
  end

  defp verify_cas(_root, _rel, nil), do: :ok

  defp verify_cas(root, rel, expected) when is_binary(expected) do
    case read_json_doc(root, rel, @max_index_bytes) do
      {:ok, %{digest: ^expected}} -> :ok
      {:error, :not_found} when expected == "" -> :ok
      _ -> {:error, :conflict}
    end
  end

  defp safe_write_target(canonical_root, rel) do
    {filename, parents} = List.pop_at(Path.split(rel), -1)

    with true <- LibraryFiles.leaf?(filename),
         {:ok, dir} <- LibraryFiles.directory({canonical_root, parents}, true) do
      dest = Path.join(dir, filename)

      case File.lstat(dest) do
        {:ok, %{type: :regular}} -> {:ok, dest}
        {:error, :enoent} -> {:ok, dest}
        _ -> {:error, :forbidden}
      end
    else
      _ -> {:error, :forbidden}
    end
  end

  defp atomic_write(dest, bytes) do
    tmp = "#{dest}.tmp.#{System.unique_integer([:positive])}"

    with :ok <- File.write(tmp, bytes, [:exclusive]),
         :ok <- File.rename(tmp, dest) do
      :ok
    else
      error ->
        File.rm(tmp)
        error
    end
  end

  defp matches_width?(rel, opts) when is_binary(rel) and rel != "" do
    case opts[:width] do
      width when width in [nil, "original"] ->
        true

      width when width in ["1280", "1440", "390"] ->
        String.ends_with?(Path.rootname(rel), ["@" <> width, "-" <> width])

      _ ->
        false
    end
  end

  defp matches_width?(_, _), do: false

  defp package_capture(screen, width, _) when width in [nil, "original"],
    do: screen.capture_1280_rel || screen.capture_1440_rel

  defp package_capture(screen, width, pkg) when width in ["1280", "1440", "390"] do
    stem = Path.basename(screen.html_rel, ".html")

    Enum.find(
      ["captures/#{stem}@#{width}.png", "captures/#{stem}-#{width}.png"],
      &match?({:ok, _}, resolve_image_under(pkg, &1))
    )
  end

  defp package_capture(_, _, _), do: nil

  defp resolve_live_capture(root, surface, opts) do
    rel = Map.get(surface, :live_capture_path) || Map.get(surface, "live_capture")

    with true <- matches_width?(rel, opts),
         {:ok, abs_path} <- resolve_image_under(root, rel) do
      {:ok, abs_path, :live}
    else
      _ -> {:error, :not_found}
    end
  end

  defp resolve_design_capture(root, surface, opts) do
    rel = Map.get(surface, :design_capture_path) || Map.get(surface, "design_capture")
    pkg_path = Map.get(surface, :design_package_path) || Map.get(surface, "design_package_path")
    screen_id = Map.get(surface, :design_screen_id) || Map.get(surface, "design_screen_id")

    cond do
      matches_width?(rel, opts) ->
        case resolve_image_under(root, rel) do
          {:ok, abs_path} -> {:ok, abs_path, :design_fallback}
          _ -> resolve_package_screen_capture(root, pkg_path, screen_id, opts)
        end

      is_binary(pkg_path) and pkg_path != "" ->
        resolve_package_screen_capture(root, pkg_path, screen_id, opts)

      true ->
        {:error, :not_found}
    end
  end

  defp resolve_package_screen_capture(root, pkg_path, screen_id, opts)
       when is_binary(pkg_path) and pkg_path != "" do
    with {:ok, canonical_pkg} <- DesignArtifacts.canonical_dir(pkg_path),
         true <- allowed_package?(root, canonical_pkg, opts),
         %{valid?: true, path: ^canonical_pkg, screens: screens} <-
           DesignArtifacts.inspect_package(canonical_pkg) do
      screen =
        if is_binary(screen_id) and screen_id != "" do
          Enum.find(screens, &(&1.id == screen_id or &1.html_rel == screen_id))
        else
          List.first(screens)
        end

      rel = screen && package_capture(screen, opts[:width], canonical_pkg)

      with true <- is_binary(rel),
           {:ok, abs_path} <- resolve_image_under(canonical_pkg, rel) do
        {:ok, abs_path, :design_fallback}
      else
        _ -> {:error, :not_found}
      end
    else
      _ -> {:error, :not_found}
    end
  end

  defp resolve_package_screen_capture(_, _, _, _), do: {:error, :not_found}

  defp allowed_package?(root, package, opts) do
    inside_graph =
      case DesignArtifacts.canonical_dir(root) do
        {:ok, dir} -> package == dir or String.starts_with?(package, dir <> "/")
        _ -> false
      end

    inside_graph or Keyword.get(opts, :linked_package?, fn _ -> false end).(package)
  end

  defp resolve_image_under(root, rel) do
    ext = rel |> Path.extname() |> String.downcase()

    if MapSet.member?(@capture_exts, ext) do
      with {:ok, abs_path} <- DesignArtifacts.resolve_asset_path(root, rel),
           {:ok, %{size: size}} when size <= @max_capture_bytes <- File.stat(abs_path) do
        {:ok, abs_path}
      end
    else
      {:error, :forbidden}
    end
  end

  defp compute_corpus_digest(surfaces, journeys) do
    parts =
      Enum.map(surfaces, &["s", &1["screen_id"], &1["__digest"] || sha256(Jason.encode!(&1))]) ++
        Enum.map(
          journeys,
          &["j", &1["journey_id"] || &1["id"], &1["__digest"] || sha256(Jason.encode!(&1))]
        )

    parts |> Enum.sort() |> Jason.encode!() |> sha256()
  end
end
