defmodule FactoryHarnessUi.DesignArtifacts do
  @moduledoc """
  Local design package discovery, creation and confined asset resolution.
  Repository bundles use the same inspector on an explicit file allowlist.
  """
  alias FactoryHarnessUi.Design.{DesignTokens, LibraryFiles, Revisions, ThemeTokens}
  alias FactoryHarnessUi.Journeys.State
  alias FactoryHarnessUi.SpecFiles

  @allowed_extensions MapSet.new([
                        ".html",
                        ".md",
                        ".png",
                        ".jpg",
                        ".jpeg",
                        ".webp",
                        ".svg",
                        ".css",
                        ".js",
                        ".woff2",
                        ".json"
                      ])

  @max_text_bytes 262_144
  @max_symlink_depth 40

  @type screen_info :: %{
          id: String.t(),
          title: String.t(),
          html_rel: String.t(),
          sha256: String.t(),
          surface_id: String.t() | nil,
          md_rel: String.t() | nil,
          md_content: String.t() | nil,
          capture_1280_rel: String.t() | nil,
          capture_1440_rel: String.t() | nil
        }

  @type package_info :: %{
          valid?: boolean(),
          path: String.t() | nil,
          brief_path: String.t() | nil,
          brief_content: String.t() | nil,
          screens: [screen_info()],
          design_type: :system | :screens | :deck | :social,
          docs: [map()],
          theme: ThemeTokens.theme_bundle(),
          palette: DesignTokens.palette(),
          error: String.t() | nil
        }

  @types %{"system" => :system, "screens" => :screens, "deck" => :deck, "social" => :social}
  @max_files 128

  @spec inspect_package(String.t() | nil) :: package_info()
  def inspect_package(path) when is_binary(path) do
    with root when root != "" <- String.trim(path),
         {:ok, root} <- canonical_dir(root) do
      manifest = read_manifest(root)

      files =
        ~w(DESIGN.md brief.md theme.css tokens.css tailwindcss-browser.js vendor/tailwindcss-browser.js)
        |> Enum.filter(&match?({:ok, _}, resolve_asset_path(root, &1)))
        |> Kernel.++(discover(root, "docs", ~w(.md)))
        |> Kernel.++(discover(root, "screens", ~w(.html .md)))
        |> Kernel.++(discover(root, "vendor", ~w(.css)))
        |> Kernel.++(discover(root, "captures", ~w(.png)))

      inspect_files(root, files, manifest, :package)
    else
      "" -> inspect_package(nil)
      _ -> empty_package(path, "Design package directory not found.")
    end
  end

  def inspect_package(_), do: empty_package(nil, "No design package linked.")

  @doc "Only explicitly selected HTML, Markdown and CSS files can enter a repo bundle."
  def inspect_repo_bundle(path, paths) when is_binary(path) and is_list(paths) do
    with {:ok, root} <- canonical_dir(path),
         true <- length(paths) in 1..@max_files,
         true <- Enum.all?(paths, &bundle_file?(root, &1)) do
      inspect_files(root, Enum.uniq(paths), %{"design_type" => "system"}, :repo_paths)
    else
      _ ->
        empty_package(
          path,
          "Choose up to #{@max_files} existing HTML, Markdown or CSS files inside the repository."
        )
    end
  end

  def inspect_repo_bundle(_, _), do: empty_package(nil, "Choose a repository and its files.")

  defp bundle_file?(root, rel) do
    is_binary(rel) and extension(rel) in ~w(.md .css .html) and
      match?({:ok, _}, resolve_asset_path(root, rel))
  end

  @doc "Creates a fresh package directory without overwriting an existing project."
  def scaffold_package(%{id: id} = workspace, attrs) when is_integer(id) and is_map(attrs) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
    type = to_string(attrs["design_type"] || "screens")
    title = attrs["title"] || attrs["name"] || "Design"
    manifest = %{"title" => title, "design_type" => type, "screens" => []}

    manifest =
      if attrs["design_system"],
        do: Map.put(manifest, "design_system", attrs["design_system"]),
        else: manifest

    with true <- Map.has_key?(@types, type) and is_binary(title),
         {:ok, path} <- scaffold_path(id, attrs),
         false <- inside_repo?(path, workspace.repo_paths),
         :ok <- File.mkdir(path) do
      with :ok <- File.mkdir(Path.join(path, "screens")),
           :ok <-
             File.write(Path.join(path, "brief.md"), "# #{title}\n\n#{attrs["brief"] || ""}\n", [
               :exclusive
             ]),
           :ok <-
             File.write(
               Path.join(path, "design.json"),
               Jason.encode!(manifest, pretty: true) <> "\n",
               [:exclusive]
             ) do
        copy_runtime(path, workspace.repo_paths)
        {:ok, path}
      else
        error ->
          File.rm_rf(path)
          error
      end
    else
      result when is_boolean(result) -> {:error, :forbidden}
      error -> error
    end
  end

  defp scaffold_path(id, attrs) do
    case attrs["package_path"] || attrs["path"] do
      path when is_binary(path) and path != "" ->
        with {:ok, parent} <- canonical_dir(Path.dirname(path)),
             {:ok, [name]} <- normalize_rel_segments([Path.basename(path)]) do
          {:ok, Path.join(parent, name)}
        end

      _ ->
        slug = attrs["slug"] || "design-#{Ecto.UUID.generate()}"
        store = {SpecFiles.state_dir(), ["workspaces", to_string(id), "designs"]}

        with true <- is_binary(slug) and Regex.match?(~r/\A[a-z0-9][a-z0-9-]*\z/, slug),
             {:ok, dir} <- LibraryFiles.directory(store, true),
             {:ok, canonical} <- canonical_dir(dir) do
          {:ok, Path.join(canonical, slug)}
        else
          false -> {:error, :forbidden}
          error -> error
        end
    end
  end

  def inside_repo?(path, repos) do
    Enum.any?(repos, fn repo ->
      case canonical_dir(repo) do
        {:ok, root} -> within_root?(path, root)
        _ -> false
      end
    end)
  end

  defp copy_runtime(path, repos) do
    roots = [Application.app_dir(:factory_harness_ui, "priv/static") | repos]

    Enum.find_value(roots, fn root ->
      Enum.find_value(["tailwindcss-browser.js", "vendor/tailwindcss-browser.js"], fn rel ->
        with {:ok, file} <- resolve_asset_path(root, rel),
             {:ok, %{size: size}} when size <= 5_242_880 <- File.stat(file),
             {:ok, body} <- File.read(file) do
          File.write(Path.join(path, "tailwindcss-browser.js"), body, [:exclusive]) == :ok
        else
          _ -> false
        end
      end)
    end)
  end

  @doc """
  Resolves `rel_path` (a relative string or list of path segments) strictly
  inside the canonical `package_path` root.

  Rejects `..`, `.`, leading `/`, backslashes, null bytes, dotfiles,
  disallowed file extensions, directories, and symlinks that escape the package
  root.
  """
  @spec resolve_asset_path(String.t() | nil, String.t() | [String.t()]) ::
          {:ok, String.t()} | {:error, :forbidden | :not_found}
  def resolve_asset_path(package_path, rel_path)
      when is_binary(package_path) and package_path != "" do
    with {:ok, segments} <- normalize_rel_segments(rel_path),
         :ok <- validate_extension(List.last(segments)),
         {:ok, canonical_root} <- canonical_dir(package_path) do
      candidate = Path.join([canonical_root | segments])

      case File.lstat(candidate) do
        {:error, :enoent} ->
          {:error, :not_found}

        {:error, :enotdir} ->
          {:error, :not_found}

        {:error, _} ->
          {:error, :forbidden}

        {:ok, _stat} ->
          with {:ok, canonical_target} <- canonical_existing_path(candidate),
               true <- within_root?(canonical_target, canonical_root),
               {:ok, _} <-
                 normalize_rel_segments(Path.relative_to(canonical_target, canonical_root)),
               true <- extension(canonical_target) == extension(candidate),
               {:ok, %File.Stat{type: :regular}} <- File.stat(canonical_target) do
            {:ok, canonical_target}
          else
            false -> {:error, :forbidden}
            {:ok, _other_stat} -> {:error, :forbidden}
            {:error, :enoent} -> {:error, :not_found}
            {:error, _} -> {:error, :forbidden}
          end
      end
    end
  end

  def resolve_asset_path(_, _), do: {:error, :not_found}

  defp empty_package(path, error) do
    %{
      valid?: false,
      path: path,
      design_type: :screens,
      viewport: nil,
      design_system: nil,
      brief: nil,
      brief_path: nil,
      brief_content: nil,
      docs: [],
      screens: [],
      unreadable_screens: [],
      css_paths: [],
      captures: [],
      tailwind_path: nil,
      theme: ThemeTokens.extract_theme_bundle([]),
      palette: DesignTokens.default_palette(),
      error: error
    }
  end

  defp discover(root, directory, extensions) do
    with {:ok, dir} <- canonical_dir(Path.join(root, directory)),
         true <- within_root?(dir, root),
         {:ok, entries} <- File.ls(dir) do
      for name <- Enum.sort(entries),
          extension(name) in extensions,
          rel = directory <> "/" <> name,
          match?({:ok, _}, resolve_asset_path(root, rel)),
          do: rel
    else
      _ -> []
    end
  end

  defp extension(rel), do: rel |> Path.extname() |> String.downcase()

  defp inspect_files(root, files, manifest, source) do
    html = Enum.filter(files, &(extension(&1) == ".html"))
    css = Enum.filter(files, &(extension(&1) == ".css"))
    markdown = Enum.filter(files, &(extension(&1) == ".md"))

    cond do
      html == [] and css == [] and markdown == [] ->
        empty_package(root, "No Markdown, HTML screens or CSS files found in this package.")

      Enum.any?([html, css, markdown], &(length(&1) > @max_files)) ->
        empty_package(root, "Use a package with at most #{@max_files} files of each type.")

      true ->
        docs = for rel <- markdown, do: %{rel: rel, content: text(root, rel)}
        captures = Enum.filter(files, &(extension(&1) == ".png"))

        brief =
          Enum.find(docs, &(&1.rel == "brief.md")) || Enum.find(docs, &(&1.rel == "DESIGN.md"))

        index = screen_index(manifest["screens"])

        {screens, inline_styles} =
          Enum.map_reduce(html, [], fn rel, styles ->
            case text(root, rel, 524_288) do
              nil ->
                {nil, styles}

              body ->
                screen = screen_info(rel, body, docs, captures, index, source)
                {screen, [ThemeTokens.extract_style_blocks(body) | styles]}
            end
          end)

        css_chunks = Enum.map(css, &text(root, &1))

        theme =
          ThemeTokens.extract_theme_bundle(
            css_chunks ++ (inline_styles |> Enum.reverse() |> List.flatten())
          )

        valid =
          nil not in screens and nil not in css_chunks and Enum.all?(docs, &is_binary(&1.content))

        %{
          valid?: valid,
          path: root,
          design_type: Map.get(@types, manifest["design_type"], :screens),
          viewport: manifest["viewport"],
          design_system: manifest["design_system"],
          brief: manifest["brief"],
          brief_path: brief && Path.join(root, brief.rel),
          brief_content:
            (brief && brief.content) || if(is_binary(manifest["brief"]), do: manifest["brief"]),
          docs: docs,
          screens: screens |> Enum.reject(&is_nil/1) |> Enum.sort_by(& &1.order),
          unreadable_screens: for({rel, nil} <- Enum.zip(html, screens), do: rel),
          css_paths: css,
          captures: captures,
          tailwind_path: Enum.find(files, &(Path.basename(&1) == "tailwindcss-browser.js")),
          theme: theme,
          palette: DesignTokens.palette(theme, manifest["title"]),
          error:
            if(!valid,
              do:
                "Check file encoding and size. HTML supports 512 KiB, Markdown and CSS support 256 KiB each."
            )
        }
    end
  end

  defp screen_info(rel, body, docs, captures, index, source) do
    stem = Path.basename(rel) |> Path.rootname()
    {order, title, surface_id} = screen_entry(index, stem) || {map_size(index), nil, nil}
    guide = Enum.find(docs, &(&1.rel == Path.rootname(rel) <> ".md"))
    content = guide && guide.content

    %{
      id: if(source == :package, do: stem, else: Path.rootname(rel)),
      order: order,
      title: title || extract_markdown_heading(content) || humanize_stem(stem),
      html_rel: rel,
      sha256: LibraryFiles.sha(body),
      surface_id: surface_id,
      md_rel: guide && guide.rel,
      md_content: content,
      capture_1280_rel:
        Enum.find(
          ["captures/#{stem}@1280.png", "captures/#{stem}-1280.png", "captures/#{stem}.png"],
          &(&1 in captures)
        ),
      capture_1440_rel:
        Enum.find(["captures/#{stem}@1440.png", "captures/#{stem}-1440.png"], &(&1 in captures))
    }
  end

  @doc """
  Binds or clears a canonical Product Graph `surface_id` (`SCRN-###`) for one
  screen inside `package_path/design.json`, preserving all other manifest fields.
  """
  @spec bind_screen_surface(String.t(), String.t(), String.t() | nil, keyword()) ::
          :ok | {:error, atom()}
  def bind_screen_surface(package_path, screen_id, surface_id, opts \\ [])

  def bind_screen_surface(package_path, screen_id, surface_id, opts)
      when is_binary(package_path) and is_binary(screen_id) and screen_id != "" do
    target = if is_binary(surface_id), do: String.trim(surface_id), else: surface_id
    target = if target == "", do: nil, else: target

    with true <- is_nil(target) or State.canonical_surface_id?(target),
         {:ok, root} <- canonical_dir(package_path) do
      path = Path.join(root, "design.json")

      LibraryFiles.lock(path, fn ->
        with {:ok, manifest, original} <- binding_manifest(path),
             %{valid?: true, screens: screens} <- inspect_package(root),
             [screen] <- Enum.filter(screens, &(&1.id == screen_id)),
             true <- Keyword.get(opts, :expected, screen.surface_id) == screen.surface_id,
             {:ok, updated} <- update_binding(manifest, screens, screen, target),
             {:ok, bytes} <- Jason.encode(updated, pretty: true),
             true <- byte_size(bytes) < @max_text_bytes do
          Revisions.atomic_write(path, bytes <> "\n", fn tmp ->
            case binding_manifest(path) do
              {:ok, _, ^original} -> File.rename(tmp, path)
              _ -> {:error, :conflict}
            end
          end)
        else
          false -> {:error, :conflict}
          {:error, reason} when is_atom(reason) -> {:error, reason}
          _ -> {:error, :not_found}
        end
      end)
    else
      false -> {:error, :invalid_surface_id}
      error -> error
    end
  end

  def bind_screen_surface(_, _, _, _), do: {:error, :invalid_surface_id}

  # Inspection can fall back to an empty manifest. A write must preserve existing data.
  defp binding_manifest(path) do
    case File.lstat(path) do
      {:error, :enoent} ->
        {:ok, %{}, nil}

      {:ok, %{type: :regular, size: size}} when size <= @max_text_bytes ->
        with {:ok, bytes} when byte_size(bytes) <= @max_text_bytes <- File.read(path),
             {:ok, manifest} when is_map(manifest) <- Jason.decode(bytes),
             true <- is_list(Map.get(manifest, "screens", [])) do
          {:ok, manifest, bytes}
        else
          _ -> {:error, :invalid_manifest}
        end

      _ ->
        {:error, :forbidden}
    end
  end

  defp screen_entry(index, stem) do
    index[stem] || index[Regex.replace(~r/^\d+-/, stem, "")]
  end

  defp update_binding(manifest, screens, screen, target) do
    entries = Map.get(manifest, "screens", [])
    index = screen_index(entries)

    bind = fn item ->
      if target, do: Map.put(item, "surface_id", target), else: Map.delete(item, "surface_id")
    end

    updated =
      case screen_entry(index, screen.id) do
        {position, _, _} -> List.update_at(entries, position, bind)
        nil -> entries ++ [bind.(%{"id" => screen.id, "title" => screen.title})]
      end

    # Unnumbered aliases can resolve to the same entry for multiple HTML screens.
    next = screen_index(updated)

    if Enum.all?(screens, fn s ->
         expected = if s.id == screen.id, do: target, else: s.surface_id

         case screen_entry(next, s.id) do
           {_, _, actual} -> actual == expected
           nil -> is_nil(expected)
         end
       end) do
      {:ok, Map.put(manifest, "screens", updated)}
    else
      {:error, :ambiguous_screen}
    end
  end

  defp text(root, rel, cap \\ @max_text_bytes) do
    with {:ok, path} <- resolve_asset_path(root, rel),
         {:ok, %{size: size}} when size <= cap <- File.stat(path),
         {:ok, content} when byte_size(content) <= cap <- File.read(path),
         true <- String.valid?(content) and not String.contains?(content, <<0>>) do
      content
    else
      _ -> nil
    end
  end

  defp read_manifest(root) do
    with body when is_binary(body) <- text(root, "design.json"),
         {:ok, manifest} when is_map(manifest) <- Jason.decode(body) do
      manifest
    else
      _ -> %{}
    end
  end

  defp screen_index(entries) when is_list(entries) do
    entries
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn
      {%{"id" => id} = item, order}, acc when is_binary(id) and id != "" ->
        title = if is_binary(item["title"]), do: String.trim(item["title"])

        surface_id =
          case item["surface_id"] do
            sid when is_binary(sid) ->
              trimmed = String.trim(sid)
              if State.canonical_surface_id?(trimmed), do: trimmed, else: nil

            _ ->
              nil
          end

        value = {order, if(title != "", do: title), surface_id}
        acc = Map.put(acc, id, value)

        if is_integer(item["step"]) do
          step = item["step"] |> Integer.to_string() |> String.pad_leading(2, "0")
          Map.put(acc, "#{step}-#{id}", value)
        else
          acc
        end

      _, acc ->
        acc
    end)
  end

  defp screen_index(_), do: %{}

  defp extract_markdown_heading(content) when is_binary(content) do
    content
    |> String.split("\n")
    |> Enum.find_value(fn line ->
      case String.trim(line) do
        "# " <> heading ->
          trimmed = String.trim(heading)
          if trimmed != "", do: trimmed, else: nil

        _ ->
          nil
      end
    end)
  end

  defp extract_markdown_heading(_), do: nil

  defp humanize_stem(stem) do
    Regex.replace(~r/^\d+-/, stem, "")
    |> String.split(~r/[-_]+/, trim: true)
    |> Enum.map_join(" ", &String.capitalize/1)
    |> case do
      "" -> stem
      text -> text
    end
  end

  # --- Path confinement & symlink canonicalization ---

  defp normalize_rel_segments(rel_path) when is_list(rel_path) do
    if rel_path == [] do
      {:error, :forbidden}
    else
      validate_segments(rel_path)
    end
  end

  defp normalize_rel_segments(rel_path) when is_binary(rel_path) do
    cond do
      rel_path == "" ->
        {:error, :forbidden}

      String.starts_with?(rel_path, "/") or String.contains?(rel_path, ["\\", <<0>>]) ->
        {:error, :forbidden}

      true ->
        rel_path
        |> String.split("/")
        |> validate_segments()
    end
  end

  defp normalize_rel_segments(_), do: {:error, :forbidden}

  defp validate_segments(segments) do
    valid? =
      segments != [] and
        Enum.all?(segments, fn seg ->
          is_binary(seg) and seg != "" and seg not in [".", ".."] and
            not String.starts_with?(seg, ".") and
            not String.contains?(seg, ["/", "\\", <<0>>])
        end)

    if valid?, do: {:ok, segments}, else: {:error, :forbidden}
  end

  defp validate_extension(filename) when is_binary(filename) do
    ext = filename |> Path.extname() |> String.downcase()

    if MapSet.member?(@allowed_extensions, ext) do
      :ok
    else
      {:error, :forbidden}
    end
  end

  defp validate_extension(_), do: {:error, :forbidden}

  def canonical_dir(dir) do
    expanded = Path.expand(dir)

    with {:ok, canonical} <- canonical_existing_path(expanded),
         {:ok, %File.Stat{type: :directory}} <- File.stat(canonical) do
      {:ok, canonical}
    else
      {:error, :enoent} -> {:error, :not_found}
      _ -> {:error, :not_found}
    end
  end

  defp canonical_existing_path(path), do: resolve_symlinks(Path.expand(path), 0)

  defp resolve_symlinks(_path, depth) when depth > @max_symlink_depth, do: {:error, :eloop}

  defp resolve_symlinks(path, depth) do
    parts = Path.split(path)

    case parts do
      [root | rest] ->
        walk_segments(root, rest, depth)

      [] ->
        {:error, :enoent}
    end
  end

  defp walk_segments(acc, [], _depth), do: {:ok, acc}

  defp walk_segments(acc, [segment | rest], depth) do
    next = Path.join(acc, segment)

    case File.lstat(next) do
      {:ok, %File.Stat{type: :symlink}} ->
        case File.read_link(next) do
          {:ok, target} ->
            resolved =
              if Path.type(target) == :absolute do
                Path.expand(target)
              else
                Path.expand(target, acc)
              end

            full = Enum.reduce(rest, resolved, fn seg, p -> Path.join(p, seg) end)
            resolve_symlinks(full, depth + 1)

          {:error, reason} ->
            {:error, reason}
        end

      {:ok, _stat} ->
        walk_segments(next, rest, depth)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp within_root?(canonical_target, canonical_root) do
    canonical_target == canonical_root or
      String.starts_with?(canonical_target, canonical_root <> "/")
  end
end
