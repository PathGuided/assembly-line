defmodule FactoryHarnessUi.FrozenData.Store do
  @moduledoc """
  Confined local catalog, streaming SHA-256 payload verifier, and atomic
  publisher for Frozen Data bundles (`<root>/<dataset-id>/<16-hex-rev>/`).

  Security & reliability guarantees:
  - Symlink-free path confinement at every segment beneath the canonical root.
  - Bounded directory scans (at most 200 datasets, 256 revision entries per
    dataset, newest 50 revisions detailed, 4 MiB max `manifest.json`).
  - Raw `role: "data"` payload bytes are NEVER served by `read_usage_doc/4`;
    only declared `recipe` / `evidence` Markdown/text documents (<= 64 KiB)
    may be read as text.
  - `verify_payload_checksums/4` streams payload files in 64 KiB chunks through
    `:crypto.hash_init(:sha256)` so large dumps never exhaust memory.
  - All writes gate on `Sync.DocBridge.writable?/1`, acquire `LibraryFiles.lock/2`,
    and publish atomically.
  """

  alias FactoryHarnessUi.{DesignArtifacts, SpecFiles, Workspaces}
  alias FactoryHarnessUi.Design.LibraryFiles
  alias FactoryHarnessUi.FrozenData.Canonical
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUi.Workspaces.Workspace

  @max_datasets 200
  @max_dataset_entries 256
  @max_detailed_revisions 50
  @max_manifest_bytes 4 * 1024 * 1024
  @max_usage_doc_bytes 65_536
  @max_receipt_bytes 65_536
  @stream_chunk_bytes 65_536
  @usage_formats ~w(markdown text)
  @usage_extensions ~w(.md .txt)

  @spec default_root(pos_integer()) :: String.t()
  def default_root(workspace_id) when is_integer(workspace_id) and workspace_id > 0 do
    Path.join([SpecFiles.state_dir() | root_segments(workspace_id)])
  end

  defp root_segments(id), do: ["workspaces", Integer.to_string(id), "frozen_data"]

  @spec resolve_root(Workspace.t() | pos_integer(), String.t() | nil) ::
          {:ok, String.t()} | {:error, term()}
  def resolve_root(%Workspace{id: id}, custom), do: resolve_root(id, custom)

  def resolve_root(id, custom) when is_integer(id) and id > 0 and custom in [nil, ""] do
    case walk_dir_no_symlinks(SpecFiles.state_dir(), root_segments(id)) do
      {:error, :not_found} -> {:ok, default_root(id)}
      result -> result
    end
  end

  def resolve_root(id, custom) when is_integer(id) and id > 0 and is_binary(custom) do
    case String.trim(custom) do
      "" -> resolve_root(id, nil)
      path -> canonical_existing_dir(path)
    end
  end

  def resolve_root(_, _), do: {:error, :invalid_workspace}

  # --- Catalog Listing & Detail -------------------------------------------

  @doc """
  Lists all verified frozen datasets under `root`.

  Returns `%{items: [dataset_summary], diagnostics: [map()], capped?: boolean()}`.
  Tampered or mis-filed revisions are excluded from verified rows and reported in
  `diagnostics`.
  """
  @spec list_datasets(String.t(), keyword()) :: %{
          items: [map()],
          diagnostics: [map()],
          capped?: boolean()
        }
  def list_datasets(root, opts \\ []) when is_binary(root) do
    search = opts |> Keyword.get(:search, "") |> to_string() |> String.trim() |> String.downcase()

    case canonical_existing_dir(root) do
      {:error, :not_found} ->
        %{items: [], diagnostics: [], capped?: false}

      {:error, reason} ->
        %{
          items: [],
          diagnostics: [%{code: :unavailable, detail: "Root unreadable: #{inspect(reason)}"}],
          capped?: false
        }

      {:ok, canonical_root} ->
        case File.ls(canonical_root) do
          {:ok, names} ->
            valid_ids =
              names
              |> Enum.reject(&String.starts_with?(&1, "."))
              |> Enum.filter(&Canonical.dataset_id?/1)
              |> Enum.sort()

            {selected_ids, overflow} = Enum.split(valid_ids, @max_datasets)
            ds_capped? = overflow != []

            {items, diagnostics, rev_capped?} =
              Enum.reduce(selected_ids, {[], [], false}, fn id, {acc, diag_acc, capped_acc} ->
                case inspect_dataset(canonical_root, id) do
                  {:ok, %{revisions: []} = res} ->
                    {acc, diag_acc ++ res.diagnostics, capped_acc or res.capped?}

                  {:ok, res} ->
                    {[summarize_dataset(res) | acc], diag_acc ++ res.diagnostics,
                     capped_acc or res.capped?}

                  {:error, diag} ->
                    {acc, [diag | diag_acc], capped_acc}
                end
              end)

            filtered =
              items
              |> filter_search(search)
              |> Enum.sort_by(fn row -> {-row.latest_mtime, row.id} end)

            %{
              items: filtered,
              diagnostics: Enum.take(diagnostics, 20),
              capped?: ds_capped? or rev_capped?
            }

          {:error, reason} ->
            %{
              items: [],
              diagnostics: [%{code: :unavailable, detail: inspect(reason)}],
              capped?: false
            }
        end
    end
  end

  @spec get_dataset(String.t(), String.t()) :: {:ok, map()} | {:error, term()}
  def get_dataset(root, dataset_id) when is_binary(root) and is_binary(dataset_id) do
    with true <- Canonical.dataset_id?(dataset_id),
         {:ok, canonical_root} <- canonical_existing_dir(root),
         {:ok, %{revisions: [_ | _]} = res} <- inspect_dataset(canonical_root, dataset_id) do
      {:ok, Map.put(summarize_dataset(res), :revisions, res.revisions)}
    else
      false -> {:error, :invalid_id}
      {:ok, %{revisions: []}} -> {:error, :not_found}
      {:error, %{code: :not_found}} -> {:error, :not_found}
      {:error, _} = err -> err
    end
  end

  @spec get_revision(String.t(), String.t(), String.t()) :: {:ok, map()} | {:error, term()}
  def get_revision(root, dataset_id, revision)
      when is_binary(root) and is_binary(dataset_id) and is_binary(revision) do
    with true <- Canonical.dataset_id?(dataset_id) and Canonical.revision?(revision),
         {:ok, canonical_root} <- canonical_existing_dir(root),
         {:ok, rev_dir} <- walk_dir_no_symlinks(canonical_root, [dataset_id, revision]) do
      case read_verified_revision(rev_dir, dataset_id, revision) do
        {:ok, entry} -> {:ok, entry}
        {:error, reason} -> {:error, reason}
      end
    else
      false -> {:error, :invalid_id}
      err -> err
    end
  end

  @doc """
  Reads a declared `recipe` or `evidence` Markdown/text usage document inside a
  verified revision. Refuses `role: "data"` payload files with `{:error, :forbidden}`.
  """
  @spec read_usage_doc(String.t(), String.t(), String.t(), String.t()) ::
          {:ok,
           %{path: String.t(), format: String.t(), content: String.t(), bytes: non_neg_integer()}}
          | {:error, term()}
  def read_usage_doc(root, dataset_id, revision, rel_path)
      when is_binary(root) and is_binary(dataset_id) and is_binary(revision) and
             is_binary(rel_path) do
    with {:ok, entry} <- get_revision(root, dataset_id, revision),
         true <- Canonical.safe_rel_path?(rel_path),
         %{} = file_meta <- Enum.find(entry.manifest["files"], &(&1["path"] == rel_path)),
         true <- usage_doc_allowed?(file_meta),
         {:ok, full} <- walk_file_no_symlinks(entry.dir, String.split(rel_path, "/")),
         {:ok, %{type: :regular, size: size}} when size <= @max_usage_doc_bytes <-
           File.lstat(full),
         {:ok, bytes} when byte_size(bytes) <= @max_usage_doc_bytes <- File.read(full),
         true <-
           byte_size(bytes) == file_meta["bytes"] and
             LibraryFiles.sha(bytes) == file_meta["sha256"],
         true <- String.valid?(bytes) and not String.contains?(bytes, <<0>>) do
      {:ok, %{path: rel_path, format: file_meta["format"], content: bytes, bytes: size}}
    else
      nil -> {:error, :not_found}
      false -> {:error, :forbidden}
      {:ok, %{type: :regular}} -> {:error, :file_too_large}
      {:ok, _} -> {:error, :forbidden}
      err -> err
    end
  end

  @doc """
  Resolves the confined local filesystem path for a verified `role: "data"`
  payload file (for internal runtime execution like `FrozenData.Runtime`, never
  HTTP exposure).
  """
  @spec resolve_data_file(String.t(), String.t(), String.t(), String.t()) ::
          {:ok, String.t(), map()} | {:error, term()}
  def resolve_data_file(root, dataset_id, revision, rel_path)
      when is_binary(root) and is_binary(dataset_id) and is_binary(revision) and
             is_binary(rel_path) do
    with {:ok, entry} <- get_revision(root, dataset_id, revision),
         true <- Canonical.safe_rel_path?(rel_path),
         %{"role" => "data"} = meta <-
           Enum.find(entry.manifest["files"], &(&1["path"] == rel_path)),
         {:ok, full} <- walk_file_no_symlinks(entry.dir, String.split(rel_path, "/")),
         {:ok, %{type: :regular}} <- File.lstat(full) do
      {:ok, full, meta}
    else
      nil -> {:error, :not_found}
      false -> {:error, :forbidden}
      {:ok, _} -> {:error, :forbidden}
      err -> err
    end
  end

  # --- Streaming SHA-256 Payload Verification -----------------------------

  @doc """
  Streams every file declared in `manifest.json` in 64 KiB chunks to verify both
  byte size and SHA-256 digest on disk.

  Options:
  - `:workspace` — when provided and `DocBridge.writable?(ws)`, persists a
    local `verification.json` receipt atomically inside the revision directory.
  """
  @spec verify_payload_checksums(String.t(), String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def verify_payload_checksums(root, dataset_id, revision, opts \\ [])
      when is_binary(root) and is_binary(dataset_id) and is_binary(revision) do
    with {:ok, entry} <- get_revision(root, dataset_id, revision) do
      file_results =
        Enum.map(entry.manifest["files"], fn meta ->
          verify_single_file(entry.dir, meta)
        end)

      status =
        cond do
          Enum.any?(file_results, &(&1.status == :tampered)) -> :tampered
          Enum.any?(file_results, &(&1.status == :missing)) -> :incomplete
          true -> :verified
        end

      now_iso = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

      receipt = %{
        "status" => Atom.to_string(status),
        "verified_at" => now_iso,
        "dataset_id" => dataset_id,
        "revision" => revision,
        "file_count" => length(file_results),
        "files" =>
          Enum.map(file_results, fn r ->
            %{
              "path" => r.path,
              "status" => Atom.to_string(r.status),
              "expected_bytes" => r.expected_bytes,
              "actual_bytes" => r.actual_bytes,
              "expected_sha256" => r.expected_sha256,
              "actual_sha256" => r.actual_sha256
            }
          end)
      }

      maybe_persist_receipt(entry.dir, receipt, Keyword.get(opts, :workspace))

      {:ok,
       %{
         status: status,
         verified_at: now_iso,
         dataset_id: dataset_id,
         revision: revision,
         files: file_results
       }}
    end
  end

  # --- Atomic Publisher ---------------------------------------------------

  @doc """
  Publishes a new immutable frozen dataset revision atomically under `root`.

  `files` is a list of maps:
  `%{path: "payload/seed.sql", role: "data", format: "postgresql-sql", bytes: <<...>>}`
  (or `source_path: "/abs/path/to/file"` instead of inline `:bytes`).
  SHA-256 digests and byte lengths are computed automatically from the actual
  file contents before computing `Canonical.build_manifest/1`.
  """
  @spec publish_revision(Workspace.t(), String.t(), map(), [map()]) ::
          {:ok, map()} | {:error, term()}
  def publish_revision(%Workspace{} = ws, root, manifest_attrs, files)
      when is_binary(root) and is_map(manifest_attrs) and is_list(files) and files != [] do
    with {:ok, current} <- writable_workspace(ws),
         id when is_binary(id) <- manifest_attrs["id"] || manifest_attrs[:id],
         true <- Canonical.dataset_id?(id),
         {:ok, canonical_root} <- publication_root(current, root),
         :ok <- check_separation(current, canonical_root),
         {:ok, staged_entries} <- prepare_staged_files(files),
         file_metas = Enum.map(staged_entries, & &1.meta),
         {:ok, manifest, manifest_json} <-
           Canonical.build_manifest(Map.put(manifest_attrs, "files", file_metas)),
         :ok <- check_manifest_size(manifest_json) do
      revision = manifest["revision"]

      LibraryFiles.lock({__MODULE__, canonical_root, id}, fn ->
        dataset_dir = Path.join(canonical_root, id)
        final_dir = Path.join(dataset_dir, revision)

        with :ok <- ensure_non_symlink_dir(dataset_dir),
             {:error, :enoent} <- File.lstat(final_dir) do
          tmp_dir =
            Path.join(dataset_dir, ".tmp-#{revision}-#{System.unique_integer([:positive])}")

          with :ok <- File.mkdir(tmp_dir) do
            try do
              with :ok <- write_staged_files(tmp_dir, staged_entries),
                   :ok <-
                     File.write(Path.join(tmp_dir, "manifest.json"), manifest_json, [:exclusive]),
                   {:ok, latest} <- writable_workspace(ws),
                   :ok <- check_separation(latest, canonical_root),
                   :ok <- File.rename(tmp_dir, final_dir) do
                get_revision(canonical_root, id, revision)
              end
            after
              File.rm_rf(tmp_dir)
            end
          end
        else
          {:ok, %{type: :directory}} ->
            case verify_payload_checksums(canonical_root, id, revision) do
              {:ok, %{status: :verified}} -> get_revision(canonical_root, id, revision)
              {:ok, _} -> {:error, :revision_conflict}
              err -> err
            end

          {:ok, _} ->
            {:error, :forbidden}

          err ->
            err
        end
      end)
    else
      false -> {:error, :invalid_id}
      nil -> {:error, :invalid_id}
      err -> err
    end
  end

  def publish_revision(_, _, _, _), do: {:error, :invalid_manifest}

  # --- Internal Helpers ---------------------------------------------------

  defp inspect_dataset(canonical_root, id) do
    case walk_dir_no_symlinks(canonical_root, [id]) do
      {:ok, ds_dir} ->
        case File.ls(ds_dir) do
          {:ok, names} ->
            if length(Enum.take(names, @max_dataset_entries + 1)) > @max_dataset_entries do
              {:ok,
               %{
                 id: id,
                 revisions: [],
                 diagnostics: [
                   %{
                     code: :entry_cap,
                     dataset_id: id,
                     detail: "Dataset exceeds #{@max_dataset_entries} revision entries"
                   }
                 ],
                 capped?: true
               }}
            else
              valid_revs =
                names
                |> Enum.reject(&String.starts_with?(&1, "."))
                |> Enum.filter(&Canonical.revision?/1)
                |> Enum.sort()

              {entries, diags} =
                Enum.reduce(valid_revs, {[], []}, fn rev, {acc, d_acc} ->
                  case walk_dir_no_symlinks(ds_dir, [rev]) do
                    {:ok, rev_dir} ->
                      case read_verified_revision(rev_dir, id, rev) do
                        {:ok, entry} ->
                          {[entry | acc], d_acc}

                        {:error, code} ->
                          {acc, [%{code: code, dataset_id: id, revision: rev} | d_acc]}
                      end

                    {:error, reason} ->
                      {acc, [%{code: reason, dataset_id: id, revision: rev} | d_acc]}
                  end
                end)

              sorted = Enum.sort_by(entries, fn e -> {-e.mtime, e.revision} end)
              {kept, rest} = Enum.split(sorted, @max_detailed_revisions)

              {:ok, %{id: id, revisions: kept, diagnostics: diags, capped?: rest != []}}
            end

          {:error, reason} ->
            {:error, %{code: :unavailable, dataset_id: id, detail: inspect(reason)}}
        end

      {:error, reason} ->
        {:error, %{code: reason, dataset_id: id}}
    end
  end

  defp read_verified_revision(rev_dir, id, revision) do
    with {:ok, manifest_path} <- walk_file_no_symlinks(rev_dir, ["manifest.json"]),
         {:ok, %{type: :regular, size: size}} when size <= @max_manifest_bytes <-
           File.lstat(manifest_path),
         {:ok, json} when byte_size(json) <= @max_manifest_bytes <- File.read(manifest_path),
         {:ok, manifest} <- Canonical.verify_manifest(json, %{id: id, revision: revision}),
         {:ok, manifest_stat} <- File.stat(manifest_path, time: :posix) do
      receipt = read_receipt(rev_dir, id, revision)
      files = manifest["files"] || []

      total_bytes =
        Enum.reduce(files, 0, fn f, acc -> acc + (f["bytes"] || 0) end)

      formats =
        files
        |> Enum.filter(&(&1["role"] == "data"))
        |> Enum.map(& &1["format"])
        |> Enum.uniq()

      usage_docs =
        files
        |> Enum.filter(&usage_doc_allowed?/1)
        |> Enum.map(&Map.take(&1, ["path", "role", "format", "bytes", "summary"]))

      {:ok,
       %{
         id: id,
         revision: revision,
         ref: Canonical.format_ref(id, revision),
         dir: rev_dir,
         mtime: manifest_stat.mtime,
         published_at: DateTime.from_unix!(manifest_stat.mtime),
         description: manifest["description"],
         tags: manifest["tags"] || [],
         consumer: manifest["consumer"],
         generator_kind: get_in(manifest, ["generator", "kind"]) || "deterministic",
         parameters: manifest["parameters"] || %{},
         requirements: manifest["requirements"] || %{},
         source: manifest["source"] || %{},
         provenance: manifest["provenance"] || %{},
         validation: manifest["validation"] || %{},
         formats: formats,
         files: files,
         usage_docs: usage_docs,
         total_bytes: total_bytes,
         verification_status: (receipt && receipt["status"]) || "unverified",
         verified_at: receipt && receipt["verified_at"],
         manifest: manifest
       }}
    else
      {:ok, %{type: :regular}} -> {:error, :file_too_large}
      {:ok, _} -> {:error, :forbidden}
      {:error, reason} -> {:error, reason}
    end
  end

  defp read_receipt(rev_dir, id, revision) do
    with {:ok, path} <- walk_file_no_symlinks(rev_dir, ["verification.json"]),
         {:ok, %{type: :regular, size: size}} when size <= @max_receipt_bytes <- File.lstat(path),
         {:ok, bytes} when byte_size(bytes) <= @max_receipt_bytes <- File.read(path),
         {:ok, %{"dataset_id" => ^id, "revision" => ^revision, "status" => status} = map}
         when status in ~w(verified tampered incomplete) <- Jason.decode(bytes) do
      map
    else
      _ -> nil
    end
  end

  defp maybe_persist_receipt(_rev_dir, _receipt, nil), do: :ok

  defp maybe_persist_receipt(rev_dir, receipt, %Workspace{} = ws) do
    root = rev_dir |> Path.dirname() |> Path.dirname()
    id = receipt["dataset_id"]

    LibraryFiles.lock({__MODULE__, root, id}, fn ->
      with {:ok, current} <- writable_workspace(ws),
           :ok <- check_separation(current, root),
           {:ok, ^rev_dir} <- walk_dir_no_symlinks(root, [id, receipt["revision"]]) do
        path = Path.join(rev_dir, "verification.json")

        case File.lstat(path) do
          {:error, :enoent} -> write_atomic_json(path, receipt)
          {:ok, %{type: :regular}} -> write_atomic_json(path, receipt)
          _ -> :ok
        end
      end
    end)
  end

  defp write_atomic_json(path, map) do
    bytes = Jason.encode!(map, pretty: true) <> "\n"
    tmp = Path.join(Path.dirname(path), ".verification-#{System.unique_integer([:positive])}")

    with :ok <- File.write(tmp, bytes, [:exclusive]) do
      case File.rename(tmp, path) do
        :ok -> :ok
        _ -> File.rm(tmp)
      end
    end
  end

  defp verify_single_file(rev_dir, meta) do
    path = meta["path"]
    expected_sha = meta["sha256"]
    expected_bytes = meta["bytes"]

    case walk_file_no_symlinks(rev_dir, String.split(path, "/")) do
      {:ok, full} ->
        case stream_file_sha256(full) do
          {:ok, actual_sha, actual_bytes} ->
            status =
              if actual_sha == expected_sha and actual_bytes == expected_bytes,
                do: :verified,
                else: :tampered

            %{
              path: path,
              status: status,
              expected_bytes: expected_bytes,
              actual_bytes: actual_bytes,
              expected_sha256: expected_sha,
              actual_sha256: actual_sha
            }

          _ ->
            %{
              path: path,
              status: :missing,
              expected_bytes: expected_bytes,
              actual_bytes: nil,
              expected_sha256: expected_sha,
              actual_sha256: nil
            }
        end

      _ ->
        %{
          path: path,
          status: :missing,
          expected_bytes: expected_bytes,
          actual_bytes: nil,
          expected_sha256: expected_sha,
          actual_sha256: nil
        }
    end
  end

  defp stream_file_sha256(path) do
    with {:ok, %{type: :regular}} <- File.lstat(path) do
      File.open(path, [:read, :binary, :raw], fn io ->
        hash_stream(io, :crypto.hash_init(:sha256), 0)
      end)
      |> case do
        {:ok, {:ok, sha, total}} -> {:ok, sha, total}
        {:ok, err} -> err
        err -> err
      end
    else
      _ -> {:error, :unreadable}
    end
  end

  defp hash_stream(io, ctx, total) do
    case :file.read(io, @stream_chunk_bytes) do
      {:ok, chunk} ->
        hash_stream(io, :crypto.hash_update(ctx, chunk), total + byte_size(chunk))

      :eof ->
        digest = ctx |> :crypto.hash_final() |> Base.encode16(case: :lower)
        {:ok, digest, total}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp prepare_staged_files(files) do
    Enum.reduce_while(files, {:ok, []}, fn entry, {:ok, acc} ->
      path = entry[:path] || entry["path"]
      role = entry[:role] || entry["role"]
      format = entry[:format] || entry["format"]
      summary = entry[:summary] || entry["summary"]

      with true <- Canonical.safe_rel_path?(path),
           {:ok, sha, size, source} <- staged_source_digest(entry) do
        meta =
          %{
            "path" => path,
            "role" => role,
            "format" => format,
            "sha256" => sha,
            "bytes" => size
          }
          |> then(fn m -> if is_map(summary), do: Map.put(m, "summary", summary), else: m end)

        {:cont, {:ok, [%{path: path, source: source, meta: meta} | acc]}}
      else
        false -> {:halt, {:error, :unsafe_path}}
        err -> {:halt, err}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      err -> err
    end
  end

  defp staged_source_digest(%{bytes: bytes}) when is_binary(bytes) do
    sha = :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
    {:ok, sha, byte_size(bytes), {:bytes, bytes}}
  end

  defp staged_source_digest(%{"bytes" => bytes}) when is_binary(bytes) do
    sha = :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
    {:ok, sha, byte_size(bytes), {:bytes, bytes}}
  end

  defp staged_source_digest(entry) do
    src = entry[:source_path] || entry["source_path"]

    if is_binary(src) do
      case stream_file_sha256(src) do
        {:ok, sha, size} -> {:ok, sha, size, {:file, src}}
        err -> err
      end
    else
      {:error, :invalid_manifest}
    end
  end

  defp write_staged_files(tmp_dir, entries) do
    Enum.reduce_while(entries, :ok, fn %{path: rel, source: source, meta: meta}, :ok ->
      dest = Path.join(tmp_dir, rel)
      parent = Path.dirname(dest)

      with :ok <- File.mkdir_p(parent),
           :ok <- write_source(source, dest, meta) do
        {:cont, :ok}
      else
        err -> {:halt, err}
      end
    end)
  end

  defp write_source({:bytes, bytes}, dest, _meta), do: File.write(dest, bytes, [:exclusive])

  defp write_source({:file, src}, dest, meta) do
    with {:ok, %{type: :regular}} <- File.lstat(src),
         {:ok, input} <- File.open(src, [:read, :binary, :raw]) do
      try do
        with {:ok, output} <- File.open(dest, [:write, :exclusive, :binary, :raw]) do
          try do
            copy_stream(input, output, :crypto.hash_init(:sha256), 0, meta)
          after
            File.close(output)
          end
        end
      after
        File.close(input)
      end
    else
      {:ok, _} -> {:error, :forbidden}
      err -> err
    end
  end

  defp copy_stream(input, output, hash, size, meta) do
    case :file.read(input, @stream_chunk_bytes) do
      {:ok, chunk} ->
        with :ok <- :file.write(output, chunk) do
          copy_stream(
            input,
            output,
            :crypto.hash_update(hash, chunk),
            size + byte_size(chunk),
            meta
          )
        end

      :eof ->
        digest = hash |> :crypto.hash_final() |> Base.encode16(case: :lower)

        if size == meta["bytes"] and digest == meta["sha256"],
          do: :ok,
          else: {:error, :source_changed}

      err ->
        err
    end
  end

  defp check_manifest_size(json) when byte_size(json) <= @max_manifest_bytes, do: :ok
  defp check_manifest_size(_), do: {:error, :file_too_large}

  defp publication_root(ws, root) do
    if root == default_root(ws.id) do
      with {:ok, path} <-
             LibraryFiles.directory({SpecFiles.state_dir(), root_segments(ws.id)}, true) do
        canonical_existing_dir(path)
      end
    else
      canonical_existing_dir(root)
    end
  end

  defp check_separation(ws, root) do
    if separate_from_repos?(ws, root), do: :ok, else: {:error, :forbidden}
  end

  @doc false
  def separate_from_repos?(%Workspace{repo_paths: repos}, canonical_root)
      when is_list(repos) do
    Enum.all?(repos, fn repo ->
      case DesignArtifacts.canonical_dir(repo) do
        {:ok, target} ->
          not DesignArtifacts.inside_repo?(canonical_root, [target]) and
            not DesignArtifacts.inside_repo?(target, [canonical_root])

        _ ->
          true
      end
    end)
  end

  def separate_from_repos?(_, _), do: true

  defp summarize_dataset(%{id: id, revisions: [latest | _] = revs}) do
    %{
      id: id,
      latest_revision: latest.revision,
      latest_ref: latest.ref,
      latest_mtime: latest.mtime,
      published_at: latest.published_at,
      revision_count: length(revs),
      description: latest.description,
      tags: latest.tags,
      formats: latest.formats,
      generator_kind: latest.generator_kind,
      parameters: latest.parameters,
      requirements: latest.requirements,
      total_bytes: latest.total_bytes,
      verification_status: latest.verification_status,
      verified_at: latest.verified_at,
      usage_docs: latest.usage_docs
    }
  end

  defp filter_search(items, ""), do: items

  defp filter_search(items, q) do
    Enum.filter(items, fn item ->
      hay =
        [
          item.id,
          item.latest_revision,
          item.description,
          Enum.join(item.tags || [], " "),
          Enum.join(item.formats || [], " ")
        ]
        |> Enum.reject(&is_nil/1)
        |> Enum.join(" ")
        |> String.downcase()

      String.contains?(hay, q)
    end)
  end

  defp usage_doc_allowed?(%{"role" => role, "format" => fmt, "path" => path}) do
    ext = path |> Path.extname() |> String.downcase()
    role in ~w(recipe evidence) and fmt in @usage_formats and ext in @usage_extensions
  end

  defp usage_doc_allowed?(_), do: false

  defp canonical_existing_dir(root) do
    case File.lstat(root) do
      {:error, :enoent} -> {:error, :not_found}
      {:ok, %{type: :directory}} -> DesignArtifacts.canonical_dir(root)
      _ -> {:error, :forbidden}
    end
  end

  defp ensure_non_symlink_dir(dir) do
    case File.lstat(dir) do
      {:ok, %{type: :directory}} -> :ok
      {:error, :enoent} -> File.mkdir(dir)
      _ -> {:error, :forbidden}
    end
  end

  defp walk_dir_no_symlinks(base, segments) do
    with {:ok, path} <- walk_no_symlinks(base, segments),
         {:ok, %{type: :directory}} <- File.lstat(path) do
      {:ok, path}
    else
      {:ok, _} -> {:error, :forbidden}
      err -> err
    end
  end

  defp walk_file_no_symlinks(base, segments) do
    with {:ok, path} <- walk_no_symlinks(base, segments),
         {:ok, %{type: :regular}} <- File.lstat(path) do
      {:ok, path}
    else
      {:ok, _} -> {:error, :forbidden}
      err -> err
    end
  end

  defp walk_no_symlinks(base, segments) do
    Enum.reduce_while(segments, {:ok, base}, fn seg, {:ok, acc} ->
      next = Path.join(acc, seg)

      case File.lstat(next) do
        {:ok, %{type: :symlink}} -> {:halt, {:error, :forbidden}}
        {:ok, _} -> {:cont, {:ok, next}}
        {:error, :enoent} -> {:halt, {:error, :not_found}}
        err -> {:halt, err}
      end
    end)
  end

  @doc false
  def writable_workspace(%Workspace{id: id}) do
    case Workspaces.get_workspace(id) do
      %Workspace{} = current ->
        if DocBridge.writable?(current), do: {:ok, current}, else: {:error, :read_only}

      nil ->
        {:error, :invalid_workspace}
    end
  end
end
