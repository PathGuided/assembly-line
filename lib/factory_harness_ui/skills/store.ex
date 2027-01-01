defmodule FactoryHarnessUi.Skills.Store do
  @moduledoc """
  Confined local storage, CAS writes, supporting-file bundles, and secret
  readiness evaluation for PAL skills.

  Supports three scopes:
  - `:workspace` — `<state_dir>/workspaces/<id>/skills/<slug>/`
  - `{:repo, repo_basename}` — `<repo>/.agents/skills/<slug>/` (bound repos only)
  - `:builtin` — read-only bundled `priv/skills/<slug>/`

  Every write checks `Sync.DocBridge.writable?/1`, acquires `LibraryFiles.lock/2`,
  refuses symlinks at every path segment, enforces bundle byte/file/depth caps,
  and writes atomically via exclusive temp file + rename.
  """

  alias FactoryHarnessUi.{DesignArtifacts, SpecFiles, WorkspaceSecrets}
  alias FactoryHarnessUi.Design.LibraryFiles
  alias FactoryHarnessUi.Skills.Frontmatter
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUi.Workspaces.Workspace

  @max_skill_md_bytes 262_144
  @max_file_bytes 2_097_152
  @max_bundle_bytes 8_388_608
  @max_files_per_bundle 128
  @max_depth 8
  @allowed_support_dirs ~w(templates scripts references)
  @reserved_files MapSet.new(["SKILL.md", "skill.json"])
  @segment_re ~r/\A[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z/

  @type scope :: :workspace | {:repo, String.t()} | :builtin

  @spec limits() :: map()
  def limits do
    %{
      max_skill_md_bytes: @max_skill_md_bytes,
      max_file_bytes: @max_file_bytes,
      max_bundle_bytes: @max_bundle_bytes,
      max_files_per_bundle: @max_files_per_bundle,
      max_depth: @max_depth,
      allowed_support_dirs: @allowed_support_dirs
    }
  end

  # --- Scope Encoding / Resolution ----------------------------------------

  @spec encode_scope(scope()) :: String.t()
  def encode_scope(:workspace), do: "workspace"
  def encode_scope(:builtin), do: "builtin"
  def encode_scope({:repo, name}) when is_binary(name), do: "repo:" <> name

  @spec parse_scope(Workspace.t(), String.t()) :: {:ok, scope()} | {:error, :invalid_scope}
  def parse_scope(_ws, "workspace"), do: {:ok, :workspace}
  def parse_scope(_ws, "builtin"), do: {:ok, :builtin}

  def parse_scope(%Workspace{} = ws, "repo:" <> repo_name) when repo_name != "" do
    case resolve_repo_root(ws, repo_name) do
      {:ok, _path} -> {:ok, {:repo, repo_name}}
      _ -> {:error, :invalid_scope}
    end
  end

  def parse_scope(_, _), do: {:error, :invalid_scope}

  @spec secret_readiness(Workspace.t(), [String.t()]) :: map()
  def secret_readiness(%Workspace{} = ws, declared) when is_list(declared) do
    stored = WorkspaceSecrets.list(ws)
    by_name = Map.new(stored, &{&1.name, &1})

    {configured, missing} = Enum.split_with(declared, &Map.has_key?(by_name, &1))

    run_env = Enum.filter(configured, &(by_name[&1].scope == "run_env"))
    host_only = Enum.filter(configured, &(by_name[&1].scope != "run_env"))

    %{
      declared: declared,
      configured: configured,
      missing: missing,
      run_env: run_env,
      host_only: host_only,
      ready?: missing == []
    }
  end

  # --- Listing & Detail ---------------------------------------------------

  @spec list(Workspace.t(), keyword()) :: [map()]
  def list(%Workspace{} = ws, opts \\ []) do
    include_builtin? = Keyword.get(opts, :include_builtin, true)
    scope_filter = Keyword.get(opts, :scope, :all)
    search = opts |> Keyword.get(:search, "") |> to_string() |> String.trim() |> String.downcase()

    workspace_items =
      if scope_filter in [:all, :workspace],
        do: scan_scope(ws, :workspace),
        else: []

    repo_items =
      ws
      |> unique_repo_names()
      |> Enum.flat_map(fn repo_name ->
        scope = {:repo, repo_name}

        if scope_filter in [:all, :repos, scope] do
          scan_scope(ws, scope)
        else
          []
        end
      end)

    builtin_items =
      if include_builtin? and scope_filter in [:all, :builtin],
        do: scan_scope(ws, :builtin),
        else: []

    (workspace_items ++ repo_items ++ builtin_items)
    |> filter_search(search)
    |> Enum.sort_by(&{scope_sort_key(&1.scope), &1.slug})
  end

  @spec detail(Workspace.t(), scope(), String.t()) :: {:ok, map()} | {:error, term()}
  def detail(%Workspace{} = ws, scope, slug) when is_binary(slug) do
    with true <- Frontmatter.valid_slug?(slug),
         {:ok, root} <- scope_root(ws, scope, false),
         {:ok, bundle_dir} <- existing_bundle_dir(root, slug),
         {:ok, skill_path} <- confined_regular_file(bundle_dir, ["SKILL.md"], @max_skill_md_bytes),
         {:ok, content} <- read_capped(skill_path, @max_skill_md_bytes),
         {:ok, stat} <- File.stat(skill_path, time: :posix),
         {:ok, files, total_bytes} <- walk_bundle_files(bundle_dir) do
      sha = sha256(content)
      validation = Frontmatter.validate_document(slug, content)

      {doc, problems} =
        case validation do
          {:ok, parsed} -> {parsed, []}
          {:error, {:validation, errs}} -> {nil, errs}
        end

      declared_secrets = (doc && doc.declared_secrets) || []
      readiness = secret_readiness(ws, declared_secrets)

      {:ok,
       %{
         slug: slug,
         scope: scope,
         scope_key: encode_scope(scope),
         scope_label: scope_label(scope),
         editable?: scope != :builtin and DocBridge.writable?(ws),
         content: content,
         sha256: sha,
         valid?: problems == [],
         problems: problems,
         document: doc,
         name: (doc && doc.name) || slug,
         description: (doc && doc.description) || fallback_description(scope),
         argument_hint: doc && doc.argument_hint,
         declared_secrets: declared_secrets,
         secret_readiness: readiness,
         files: files,
         files_count: length(files),
         total_bytes: total_bytes,
         source_path: skill_path,
         updated_at: DateTime.from_unix!(stat.mtime)
       }}
    else
      false -> {:error, :invalid_slug}
      error -> error
    end
  end

  @spec read_file(Workspace.t(), scope(), String.t(), String.t()) ::
          {:ok,
           %{
             rel: String.t(),
             content: binary(),
             sha256: String.t(),
             size: non_neg_integer(),
             text?: boolean()
           }}
          | {:error, term()}
  def read_file(%Workspace{} = ws, scope, slug, rel_path)
      when is_binary(slug) and is_binary(rel_path) do
    with true <- Frontmatter.valid_slug?(slug),
         {:ok, segments} <- normalize_read_segments(rel_path),
         {:ok, root} <- scope_root(ws, scope, false),
         {:ok, bundle_dir} <- existing_bundle_dir(root, slug),
         cap = if(segments == ["SKILL.md"], do: @max_skill_md_bytes, else: @max_file_bytes),
         {:ok, full} <- confined_regular_file(bundle_dir, segments, cap),
         {:ok, bytes} <- read_capped(full, cap) do
      text? = String.valid?(bytes) and not String.contains?(bytes, <<0>>)

      {:ok,
       %{
         rel: Enum.join(segments, "/"),
         content: bytes,
         sha256: sha256(bytes),
         size: byte_size(bytes),
         text?: text?
       }}
    else
      false -> {:error, :invalid_slug}
      error -> error
    end
  end

  # --- Mutations (Locked, Writable-Gated, CAS) ----------------------------

  @spec create(Workspace.t(), scope(), String.t(), binary()) ::
          {:ok, map()} | {:error, term()}
  def create(%Workspace{} = ws, scope, slug, content)
      when scope != :builtin and is_binary(slug) and is_binary(content) do
    with :ok <- ensure_writable(ws),
         true <- Frontmatter.valid_slug?(slug),
         true <- byte_size(content) <= @max_skill_md_bytes,
         {:ok, _parsed} <- Frontmatter.validate_document(slug, content),
         {:ok, root} <- scope_root(ws, scope, true) do
      LibraryFiles.lock({__MODULE__, root, slug}, fn ->
        bundle_dir = Path.join(root, slug)

        case File.lstat(bundle_dir) do
          {:error, :enoent} ->
            with :ok <- File.mkdir(bundle_dir),
                 :ok <- atomic_write_exclusive(Path.join(bundle_dir, "SKILL.md"), content) do
              detail(ws, scope, slug)
            else
              err ->
                File.rm_rf(bundle_dir)
                err
            end

          {:ok, _} ->
            {:error, :already_exists}

          err ->
            err
        end
      end)
    else
      false -> {:error, :invalid_input}
      error -> error
    end
  end

  def create(_, :builtin, _, _), do: {:error, :forbidden}
  def create(_, _, _, _), do: {:error, :invalid_input}

  @spec save_skill(Workspace.t(), scope(), String.t(), binary(), String.t()) ::
          {:ok, map()} | {:error, term()}
  def save_skill(%Workspace{} = ws, scope, slug, content, expected_sha256)
      when scope != :builtin and is_binary(slug) and is_binary(content) and
             is_binary(expected_sha256) do
    with :ok <- ensure_writable(ws),
         true <- Frontmatter.valid_slug?(slug),
         true <- byte_size(content) <= @max_skill_md_bytes,
         {:ok, _parsed} <- Frontmatter.validate_document(slug, content),
         {:ok, root} <- scope_root(ws, scope, false) do
      LibraryFiles.lock({__MODULE__, root, slug}, fn ->
        with {:ok, bundle_dir} <- existing_bundle_dir(root, slug),
             {:ok, skill_path} <-
               confined_regular_file(bundle_dir, ["SKILL.md"], @max_skill_md_bytes),
             {:ok, current} <- read_capped(skill_path, @max_skill_md_bytes),
             true <- sha256(current) == expected_sha256,
             {:ok, files, total} <- walk_bundle_files(bundle_dir),
             :ok <- check_caps(length(files), total - byte_size(current) + byte_size(content)),
             :ok <- atomic_replace(skill_path, content) do
          detail(ws, scope, slug)
        else
          false -> {:error, :conflict}
          error -> error
        end
      end)
    else
      false -> {:error, :invalid_input}
      error -> error
    end
  end

  def save_skill(_, :builtin, _, _, _), do: {:error, :forbidden}
  def save_skill(_, _, _, _, _), do: {:error, :invalid_input}

  @doc """
  Pass `expected_sha256: :absent` to create a supporting file without replacing
  an existing one, or the previously read digest to edit it.
  """
  @spec put_file(Workspace.t(), scope(), String.t(), String.t(), binary(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def put_file(ws, scope, slug, rel_path, bytes, opts \\ [])

  def put_file(%Workspace{} = ws, scope, slug, rel_path, bytes, opts)
      when scope != :builtin and is_binary(slug) and is_binary(rel_path) and is_binary(bytes) do
    expected = Keyword.get(opts, :expected_sha256)

    with :ok <- ensure_writable(ws),
         true <- Frontmatter.valid_slug?(slug),
         true <- byte_size(bytes) <= @max_file_bytes,
         {:ok, segments} <- normalize_support_segments(rel_path),
         {:ok, root} <- scope_root(ws, scope, false) do
      LibraryFiles.lock({__MODULE__, root, slug}, fn ->
        with {:ok, bundle_dir} <- existing_bundle_dir(root, slug),
             {:ok, files, total_bytes} <- walk_bundle_files(bundle_dir),
             rel = Enum.join(segments, "/"),
             existing = Enum.find(files, &(&1.rel == rel)),
             :ok <- check_support_caps(files, total_bytes, existing, byte_size(bytes)),
             :ok <- check_cas(bundle_dir, segments, existing, expected),
             {:ok, dest} <- ensure_support_parent(bundle_dir, segments),
             :ok <- write_support_file(dest, bytes, expected) do
          detail(ws, scope, slug)
        end
      end)
    else
      false -> {:error, :invalid_input}
      error -> error
    end
  end

  def put_file(_, :builtin, _, _, _, _), do: {:error, :forbidden}

  @spec delete_file(Workspace.t(), scope(), String.t(), String.t(), String.t()) ::
          {:ok, map()} | {:error, term()}
  def delete_file(%Workspace{} = ws, scope, slug, rel_path, expected_sha256)
      when scope != :builtin and is_binary(slug) and is_binary(rel_path) and
             is_binary(expected_sha256) do
    with :ok <- ensure_writable(ws),
         true <- Frontmatter.valid_slug?(slug),
         {:ok, segments} <- normalize_support_segments(rel_path),
         {:ok, root} <- scope_root(ws, scope, false) do
      LibraryFiles.lock({__MODULE__, root, slug}, fn ->
        with {:ok, bundle_dir} <- existing_bundle_dir(root, slug),
             {:ok, target} <- confined_regular_file(bundle_dir, segments, @max_file_bytes),
             {:ok, current} <- read_capped(target, @max_file_bytes),
             true <- sha256(current) == expected_sha256,
             :ok <- File.rm(target) do
          prune_empty_parents(Path.dirname(target), bundle_dir)
          detail(ws, scope, slug)
        else
          false -> {:error, :conflict}
          error -> error
        end
      end)
    else
      false -> {:error, :invalid_input}
      error -> error
    end
  end

  def delete_file(_, :builtin, _, _, _), do: {:error, :forbidden}

  @spec delete_skill(Workspace.t(), scope(), String.t(), String.t()) :: :ok | {:error, term()}
  def delete_skill(%Workspace{} = ws, scope, slug, expected_skill_sha256)
      when scope != :builtin and is_binary(slug) and is_binary(expected_skill_sha256) do
    with :ok <- ensure_writable(ws),
         true <- Frontmatter.valid_slug?(slug),
         {:ok, root} <- scope_root(ws, scope, false) do
      LibraryFiles.lock({__MODULE__, root, slug}, fn ->
        with {:ok, bundle_dir} <- existing_bundle_dir(root, slug),
             {:ok, skill_path} <-
               confined_regular_file(bundle_dir, ["SKILL.md"], @max_skill_md_bytes),
             {:ok, current} <- read_capped(skill_path, @max_skill_md_bytes),
             true <- sha256(current) == expected_skill_sha256,
             {:ok, _} <- File.rm_rf(bundle_dir) do
          :ok
        else
          false -> {:error, :conflict}
          error -> error
        end
      end)
    else
      false -> {:error, :invalid_input}
      error -> error
    end
  end

  def delete_skill(_, :builtin, _, _), do: {:error, :forbidden}

  @doc """
  Forks a read-only bundled skill from `priv/skills/<builtin_slug>/` into `:workspace`
  scope, normalizing `SKILL.md` frontmatter to pass strict validation under `target_slug`.
  """
  @spec fork_builtin(Workspace.t(), String.t(), String.t() | nil) ::
          {:ok, map()} | {:error, term()}
  def fork_builtin(%Workspace{} = ws, builtin_slug, target_slug \\ nil)
      when is_binary(builtin_slug) do
    fork_skill(ws, :builtin, builtin_slug, target_slug)
  end

  @doc """
  Forks any skill (`:builtin`, `{:repo, name}`, or `:workspace`) into `:workspace`
  scope under `target_slug`, preserving frontmatter metadata and supporting bundle files.
  Pass `:content` and the source `:expected_sha256` to publish a revision with the files
  in one rename, provided the source document still matches.
  """
  @spec fork_skill(Workspace.t(), scope(), String.t(), String.t() | nil, keyword()) ::
          {:ok, map()} | {:error, term()}
  def fork_skill(%Workspace{} = ws, source_scope, source_slug, target_slug \\ nil, opts \\ [])
      when is_binary(source_slug) do
    slug = target_slug || source_slug

    with :ok <- ensure_writable(ws),
         true <- Frontmatter.valid_slug?(source_slug) and Frontmatter.valid_slug?(slug),
         {:ok, src} <- detail(ws, source_scope, source_slug),
         :ok <- check_fork_source(src, opts[:expected_sha256]),
         content = opts[:content] || normalize_forked_skill(src, slug),
         {:ok, _} <- Frontmatter.validate_document(slug, content),
         :ok <- check_fork_size(src, content),
         {:ok, root} <- scope_root(ws, :workspace, true) do
      LibraryFiles.lock({__MODULE__, root, slug}, fn ->
        dest = Path.join(root, slug)

        case File.lstat(dest) do
          {:error, :enoent} -> copy_bundle(ws, %{src | content: content}, :workspace, dest, :new)
          {:ok, _} -> {:error, :already_exists}
          error -> error
        end
      end)
    else
      false -> {:error, :invalid_slug}
      error -> error
    end
  end

  defp check_fork_source(_, nil), do: :ok
  defp check_fork_source(%{sha256: sha}, sha), do: :ok
  defp check_fork_source(_, _), do: {:error, :conflict}

  defp check_fork_size(_src, content) when byte_size(content) > @max_skill_md_bytes,
    do: {:error, :file_too_large}

  defp check_fork_size(src, content) do
    check_caps(src.files_count, src.total_bytes - byte_size(src.content) + byte_size(content))
  end

  @doc """
  Promotes a `:workspace` skill bundle (including supporting files) into a bound
  repository's `.agents/skills/<slug>/` directory.
  """
  @spec promote_to_repo(Workspace.t(), String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def promote_to_repo(%Workspace{} = ws, slug, repo_name, opts \\ [])
      when is_binary(slug) and is_binary(repo_name) do
    overwrite? = Keyword.get(opts, :overwrite, false)

    with :ok <- ensure_writable(ws),
         true <- Frontmatter.valid_slug?(slug),
         {:ok, src_detail} <- detail(ws, :workspace, slug),
         true <- src_detail.valid?,
         {:ok, _repo_root} <- resolve_repo_root(ws, repo_name),
         {:ok, dest_root} <- scope_root(ws, {:repo, repo_name}, true) do
      LibraryFiles.lock({__MODULE__, dest_root, slug}, fn ->
        dest_dir = Path.join(dest_root, slug)

        case File.lstat(dest_dir) do
          {:ok, %{type: :directory}} when overwrite? ->
            copy_bundle(ws, src_detail, {:repo, repo_name}, dest_dir, :overwrite)

          {:ok, _} ->
            {:error, :already_exists}

          {:error, :enoent} ->
            copy_bundle(ws, src_detail, {:repo, repo_name}, dest_dir, :new)

          err ->
            err
        end
      end)
    else
      false -> {:error, :invalid_skill}
      error -> error
    end
  end

  @doc """
  Computes a deterministic line-level diff list (`%{kind: :eq | :del | :add, line: String.t()}`).
  """
  @spec diff_lines(binary(), binary()) :: [%{kind: :eq | :del | :add, line: String.t()}]
  def diff_lines(saved, draft) when is_binary(saved) and is_binary(draft) do
    saved_lines = String.split(saved, "\n")
    draft_lines = String.split(draft, "\n")

    List.myers_difference(saved_lines, draft_lines)
    |> Enum.flat_map(fn
      {:eq, lines} -> Enum.map(lines, &%{kind: :eq, line: &1})
      {:del, lines} -> Enum.map(lines, &%{kind: :del, line: &1})
      {:ins, lines} -> Enum.map(lines, &%{kind: :add, line: &1})
    end)
  end

  # --- Internal Helpers ---------------------------------------------------

  defp scan_scope(ws, scope) do
    case scope_root(ws, scope, false) do
      {:ok, root} ->
        case File.ls(root) do
          {:ok, entries} ->
            entries
            |> Enum.sort()
            |> Enum.filter(&Frontmatter.valid_slug?/1)
            |> Enum.flat_map(fn slug ->
              case detail(ws, scope, slug) do
                {:ok, item} -> [Map.delete(item, :content)]
                _ -> []
              end
            end)

          _ ->
            []
        end

      _ ->
        []
    end
  end

  # Assemble the incoming bundle beside the destination so publication uses
  # same-filesystem renames and a failed source read never changes the repo copy.
  defp copy_bundle(ws, src, scope, dest_dir, mode) do
    scratch = Path.join(Path.dirname(dest_dir), ".promotion-" <> Ecto.UUID.generate())
    # Legacy discovery looks for SKILL.md in each direct child of the skills root.
    stage = Path.join(scratch, "bundle")

    with :ok <- File.mkdir(scratch) do
      result =
        with :ok <- File.chmod(scratch, 0o700),
             :ok <- File.mkdir(stage),
             :ok <- atomic_write_exclusive(Path.join(stage, "SKILL.md"), src.content),
             :ok <- copy_supporting_files(ws, src, stage) do
          publish_bundle(stage, dest_dir, mode, src.files)
        end

      # Keep the originals available for recovery if the filesystem also
      # refused to restore a previous version.
      unless result == {:error, :rollback_failed}, do: File.rm_rf(scratch)
      with :ok <- result, do: detail(ws, scope, Path.basename(dest_dir))
    end
  end

  defp publish_bundle(stage, dest_dir, :new, _incoming), do: File.rename(stage, dest_dir)

  defp publish_bundle(stage, dest_dir, :overwrite, incoming) do
    with {:ok, existing, _} <- walk_bundle_files(dest_dir),
         sizes = Map.new(existing ++ incoming, &{&1.rel, &1.size}),
         :ok <- check_caps(map_size(sizes), Enum.sum(Map.values(sizes))),
         {:ok, changes} <- prepare_overwrite(stage, dest_dir, incoming) do
      apply_overwrite(changes)
    end
  end

  # Keep repo-only files in place. Link each original into the private staging
  # directory before replacing anything, and publish SKILL.md last.
  defp prepare_overwrite(stage, dest_dir, incoming) do
    Enum.reduce_while(incoming, {:ok, []}, fn file, {:ok, changes} ->
      staged = Path.join(stage, file.rel)
      backup = Path.join(stage, ".original-#{length(changes)}")

      with {:ok, dest} <- ensure_support_parent(dest_dir, Path.split(file.rel)),
           :ok <- preserve_mode(dest, staged),
           {:ok, original} <- backup_original(dest, backup) do
        {:cont, {:ok, [{staged, dest, original} | changes]}}
      else
        error -> {:halt, error}
      end
    end)
  end

  defp backup_original(dest, backup) do
    case File.ln(dest, backup) do
      :ok -> {:ok, backup}
      {:error, :enoent} -> {:ok, nil}
      error -> error
    end
  end

  defp apply_overwrite([]), do: :ok

  defp apply_overwrite([{staged, dest, original} | rest]) do
    with :ok <- File.rename(staged, dest) do
      case apply_overwrite(rest) do
        :ok ->
          :ok

        error ->
          restore = if original, do: File.rename(original, dest), else: File.rm(dest)
          if restore == :ok, do: error, else: {:error, :rollback_failed}
      end
    end
  end

  defp copy_supporting_files(ws, src_detail, dest_dir) do
    src_detail.files
    |> Enum.reject(&(&1.rel == "SKILL.md"))
    |> Enum.reduce_while(:ok, fn file, :ok ->
      with {:ok, %{content: bytes, sha256: sha}} <-
             read_file(ws, src_detail.scope, src_detail.slug, file.rel),
           true <- sha == file.sha256,
           {:ok, segments} <- normalize_support_segments(file.rel),
           {:ok, dest} <- ensure_support_parent(dest_dir, segments),
           :ok <- atomic_replace(dest, bytes) do
        {:cont, :ok}
      else
        false -> {:halt, {:error, :conflict}}
        err -> {:halt, err}
      end
    end)
  end

  defp normalize_forked_skill(%{document: %{}} = src, slug), do: Frontmatter.rename(src, slug)

  defp normalize_forked_skill(%{content: content}, slug) do
    clean = content |> String.replace("\r\n", "\n") |> String.replace("\r", "\n")

    case Frontmatter.validate_document(slug, clean) do
      {:ok, _} ->
        clean

      _ ->
        {desc, body} = extract_loose_frontmatter(clean, slug)
        Frontmatter.starter_template(slug, desc, body: body)
    end
  end

  defp extract_loose_frontmatter(content, slug) do
    case String.split(content, "\n") do
      ["---" | rest] ->
        case Enum.split_while(rest, &(&1 != "---")) do
          {fm, ["---" | body_lines]} ->
            desc =
              Enum.find_value(fm, "Forked from built-in skill #{slug}", fn line ->
                case String.split(line, ":", parts: 2) do
                  ["description", val] ->
                    val
                    |> String.trim()
                    |> String.trim("\"")
                    |> String.trim("'")
                    |> case do
                      "" -> nil
                      text -> text
                    end

                  _ ->
                    nil
                end
              end)

            {desc, Enum.join(body_lines, "\n") |> String.trim_leading("\n")}

          _ ->
            {"Forked from built-in skill #{slug}", content}
        end

      _ ->
        {"Forked from built-in skill #{slug}", content}
    end
  end

  defp scope_root(%Workspace{id: id}, :workspace, create?) do
    store = {SpecFiles.state_dir(), ["workspaces", Integer.to_string(id), "skills"]}
    LibraryFiles.directory(store, create?)
  end

  defp scope_root(%Workspace{} = ws, {:repo, repo_name}, create?) do
    with {:ok, repo_root} <- resolve_repo_root(ws, repo_name) do
      LibraryFiles.directory({repo_root, [".agents", "skills"]}, create?)
    end
  end

  defp scope_root(_ws, :builtin, false) do
    dir = Application.app_dir(:factory_harness_ui, "priv/skills")
    if File.dir?(dir), do: DesignArtifacts.canonical_dir(dir), else: {:error, :not_found}
  end

  defp scope_root(_, _, _), do: {:error, :forbidden}

  defp resolve_repo_root(%Workspace{repo_paths: paths}, repo_name)
       when is_list(paths) and is_binary(repo_name) do
    matches =
      paths
      |> Enum.filter(&(Path.basename(&1) == repo_name))
      |> Enum.uniq()

    case matches do
      [single] -> DesignArtifacts.canonical_dir(single)
      [] -> {:error, :not_found}
      _many -> {:error, :ambiguous_repository}
    end
  end

  defp unique_repo_names(%Workspace{repo_paths: paths}) when is_list(paths) do
    paths
    |> Enum.group_by(&Path.basename/1)
    |> Enum.flat_map(fn
      {name, [_single]} -> [name]
      _ -> []
    end)
    |> Enum.sort()
  end

  defp unique_repo_names(_), do: []

  defp existing_bundle_dir(root, slug) do
    path = Path.join(root, slug)

    case File.lstat(path) do
      {:ok, %{type: :directory}} -> {:ok, path}
      {:ok, _} -> {:error, :forbidden}
      {:error, :enoent} -> {:error, :not_found}
      err -> err
    end
  end

  defp confined_regular_file(bundle_dir, segments, max_bytes) do
    walk_no_symlinks(bundle_dir, segments)
    |> case do
      {:ok, path} ->
        case File.lstat(path) do
          {:ok, %{type: :regular, size: size}} when size <= max_bytes -> {:ok, path}
          {:ok, %{type: :regular}} -> {:error, :file_too_large}
          {:ok, _} -> {:error, :forbidden}
          {:error, :enoent} -> {:error, :not_found}
          err -> err
        end

      err ->
        err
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

  defp walk_bundle_files(bundle_dir) do
    do_walk(bundle_dir, [], 0, [], 0)
  end

  defp do_walk(_dir, _prefix, depth, _acc, _bytes) when depth > @max_depth,
    do: {:error, :depth_exceeded}

  defp do_walk(dir, prefix, depth, acc, bytes) do
    case File.ls(dir) do
      {:ok, entries} ->
        entries
        |> Enum.sort()
        |> Enum.reduce_while({:ok, acc, bytes}, fn name, {:ok, files_acc, bytes_acc} ->
          cond do
            String.starts_with?(name, ".") or name == "skill.json" ->
              {:cont, {:ok, files_acc, bytes_acc}}

            not Regex.match?(@segment_re, name) ->
              {:cont, {:ok, files_acc, bytes_acc}}

            true ->
              full = Path.join(dir, name)
              rel_parts = prefix ++ [name]
              rel = Enum.join(rel_parts, "/")

              case File.lstat(full) do
                {:ok, %{type: :symlink}} ->
                  {:halt, {:error, :forbidden}}

                {:ok, %{type: :directory}} ->
                  case do_walk(full, rel_parts, depth + 1, files_acc, bytes_acc) do
                    {:ok, next_files, next_bytes} -> {:cont, {:ok, next_files, next_bytes}}
                    err -> {:halt, err}
                  end

                {:ok, %{type: :regular, size: size}} ->
                  next_bytes = bytes_acc + size
                  cap = if(rel == "SKILL.md", do: @max_skill_md_bytes, else: @max_file_bytes)

                  cond do
                    size > cap ->
                      {:halt, {:error, :file_too_large}}

                    next_bytes > @max_bundle_bytes ->
                      {:halt, {:error, :bundle_too_large}}

                    length(files_acc) + 1 > @max_files_per_bundle ->
                      {:halt, {:error, :too_many_files}}

                    true ->
                      case read_capped(full, cap) do
                        {:ok, content} ->
                          entry = %{
                            rel: rel,
                            size: size,
                            sha256: sha256(content),
                            text?: String.valid?(content) and not String.contains?(content, <<0>>)
                          }

                          {:cont, {:ok, [entry | files_acc], next_bytes}}

                        err ->
                          {:halt, err}
                      end
                  end

                _ ->
                  {:cont, {:ok, files_acc, bytes_acc}}
              end
          end
        end)
        |> case do
          {:ok, files_acc, total_bytes} ->
            sorted =
              files_acc
              |> Enum.sort_by(fn f -> {if(f.rel == "SKILL.md", do: 0, else: 1), f.rel} end)

            {:ok, sorted, total_bytes}

          err ->
            err
        end

      err ->
        err
    end
  end

  defp normalize_read_segments("SKILL.md"), do: {:ok, ["SKILL.md"]}
  defp normalize_read_segments(rel), do: normalize_support_segments(rel)

  defp normalize_support_segments(rel) when is_binary(rel) do
    cond do
      rel == "" or String.starts_with?(rel, "/") or String.contains?(rel, ["\\", <<0>>]) ->
        {:error, :invalid_path}

      true ->
        segments = String.split(rel, "/")
        top = List.first(segments)

        valid? =
          length(segments) in 2..@max_depth and
            top in @allowed_support_dirs and
            not Enum.any?(segments, &MapSet.member?(@reserved_files, &1)) and
            Enum.all?(segments, &Regex.match?(@segment_re, &1))

        if valid?, do: {:ok, segments}, else: {:error, :invalid_path}
    end
  end

  defp normalize_support_segments(_), do: {:error, :invalid_path}

  defp check_support_caps(files, total_bytes, existing, new_size) do
    next_count = if(existing, do: length(files), else: length(files) + 1)
    next_bytes = total_bytes - ((existing && existing.size) || 0) + new_size

    check_caps(next_count, next_bytes)
  end

  defp check_caps(next_count, next_bytes) do
    cond do
      next_count > @max_files_per_bundle -> {:error, :too_many_files}
      next_bytes > @max_bundle_bytes -> {:error, :bundle_too_large}
      true -> :ok
    end
  end

  defp write_support_file(dest, bytes, :absent) do
    case atomic_write_exclusive(dest, bytes) do
      {:error, :eexist} -> {:error, :already_exists}
      result -> result
    end
  end

  defp write_support_file(dest, bytes, _expected), do: atomic_replace(dest, bytes)

  defp check_cas(_bundle_dir, _segments, nil, expected) when expected in [nil, :absent], do: :ok
  defp check_cas(_bundle_dir, _segments, _existing, :absent), do: {:error, :already_exists}
  defp check_cas(_bundle_dir, _segments, nil, _expected), do: {:error, :conflict}
  defp check_cas(_bundle_dir, _segments, %{sha256: sha}, sha), do: :ok
  defp check_cas(_bundle_dir, _segments, _existing, nil), do: :ok
  defp check_cas(_, _, _, _), do: {:error, :conflict}

  defp ensure_support_parent(bundle_dir, segments) do
    {parents, [leaf]} = Enum.split(segments, -1)

    with {:ok, dir} <-
           Enum.reduce_while(parents, {:ok, bundle_dir}, fn seg, {:ok, acc} ->
             next = Path.join(acc, seg)

             case File.lstat(next) do
               {:ok, %{type: :directory}} ->
                 {:cont, {:ok, next}}

               {:error, :enoent} ->
                 case File.mkdir(next) do
                   :ok -> {:cont, {:ok, next}}
                   err -> {:halt, err}
                 end

               _ ->
                 {:halt, {:error, :forbidden}}
             end
           end) do
      dest = Path.join(dir, leaf)

      case File.lstat(dest) do
        {:error, :enoent} -> {:ok, dest}
        {:ok, %{type: :regular}} -> {:ok, dest}
        _ -> {:error, :forbidden}
      end
    end
  end

  defp prune_empty_parents(dir, stop_dir) when dir == stop_dir, do: :ok

  defp prune_empty_parents(dir, stop_dir) do
    if String.starts_with?(dir, stop_dir <> "/") do
      case File.rmdir(dir) do
        :ok -> prune_empty_parents(Path.dirname(dir), stop_dir)
        _ -> :ok
      end
    else
      :ok
    end
  end

  defp atomic_write_exclusive(path, bytes) do
    File.write(path, bytes, [:exclusive])
  end

  defp atomic_replace(path, bytes) do
    tmp = Path.join(Path.dirname(path), ".write-" <> Ecto.UUID.generate())

    with :ok <- File.write(tmp, bytes, [:exclusive]) do
      try do
        with :ok <- preserve_mode(path, tmp), do: File.rename(tmp, path)
      after
        File.rm(tmp)
      end
    end
  end

  defp preserve_mode(path, tmp) do
    case File.lstat(path) do
      {:ok, %{type: :regular, mode: mode}} -> File.chmod(tmp, Bitwise.band(mode, 0o777))
      {:ok, _} -> {:error, :forbidden}
      {:error, :enoent} -> :ok
      error -> error
    end
  end

  defp read_capped(path, cap) do
    with {:ok, %{type: :regular, size: size}} when size <= cap <- File.lstat(path),
         {:ok, bytes} when byte_size(bytes) <= cap <- File.read(path) do
      {:ok, bytes}
    else
      {:ok, _} -> {:error, :file_too_large}
      err -> err
    end
  end

  defp ensure_writable(ws) do
    if DocBridge.writable?(ws), do: :ok, else: {:error, :read_only}
  end

  defp filter_search(items, ""), do: items

  defp filter_search(items, query) do
    Enum.filter(items, fn item ->
      hay =
        [
          item.slug,
          item.description,
          item.scope_label,
          Enum.join(item.declared_secrets, " ")
        ]
        |> Enum.reject(&is_nil/1)
        |> Enum.join(" ")
        |> String.downcase()

      String.contains?(hay, query)
    end)
  end

  defp scope_sort_key(:workspace), do: {0, ""}
  defp scope_sort_key({:repo, name}), do: {1, name}
  defp scope_sort_key(:builtin), do: {2, ""}

  defp scope_label(:workspace), do: "Workspace"
  defp scope_label({:repo, name}), do: "Repo · #{name}"
  defp scope_label(:builtin), do: "Built-in"

  defp fallback_description(:workspace), do: "Workspace skill"
  defp fallback_description({:repo, name}), do: "Repository skill from #{name}"
  defp fallback_description(:builtin), do: "Built-in PAL skill"

  defp sha256(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end
