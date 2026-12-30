defmodule FactoryHarnessUi.Design.Revisions do
  @moduledoc """
  Workspace-scoped screen snapshots. An immediate SQLite transaction serializes
  writers across threads and linked systems that share a package. Each rename
  rechecks disk against the digest the editor actually saw.
  """
  import Ecto.Query
  alias FactoryHarnessUi.{DesignArtifacts, Repo}
  alias FactoryHarnessUi.Design.{HtmlDiff, ScreenRevision}

  @max_bytes 512 * 1024

  def digest(html), do: :crypto.hash(:sha256, html) |> Base.encode16(case: :lower)
  def html(%ScreenRevision{html_gzip: gzip}), do: :zlib.gunzip(gzip)

  def get(workspace_id, id), do: Repo.get_by(ScreenRevision, workspace_id: workspace_id, id: id)

  def list(workspace_id, path, rel) do
    case root(path) do
      {:ok, key} -> Repo.all(history(workspace_id, key, rel))
      _ -> []
    end
  end

  defp history(ws, key, rel) do
    from r in ScreenRevision,
      where: r.workspace_id == ^ws and r.package_key == ^key and r.screen_rel == ^rel,
      order_by: [desc: r.version]
  end

  defp latest(ws, key, rel), do: history(ws, key, rel) |> limit(1) |> Repo.one()

  defp previous(r) do
    Repo.get_by(ScreenRevision,
      workspace_id: r.workspace_id,
      package_key: r.package_key,
      screen_rel: r.screen_rel,
      version: r.version - 1
    )
  end

  def diff(%ScreenRevision{} = revision) do
    case previous(revision) do
      nil when revision.version > 1 ->
        "Previous revision expired."

      prev ->
        case HtmlDiff.diff(if(prev, do: html(prev), else: ""), html(revision)) do
          :too_large -> "Too many lines to display a diff."
          %{hunks: hunks} -> Enum.map_join(hunks, "\n", &format_hunk/1)
        end
    end
  end

  defp format_hunk(hunk) do
    header = "@@ -#{hunk.old_start},#{hunk.old_count} +#{hunk.new_start},#{hunk.new_count} @@\n"

    header <>
      Enum.map_join(hunk.lines, "\n", fn {kind, _, _, text} ->
        %{context: " ", added: "+", removed: "-"}[kind] <> text
      end)
  end

  def counts(before_html, after_html) do
    case HtmlDiff.diff(before_html, after_html) do
      :too_large -> {nil, nil}
      %{added: a, removed: r} -> {a, r}
    end
  end

  def observe(ws, path, source \\ "observed") do
    case DesignArtifacts.inspect_package(path) do
      %{valid?: true, path: key, screens: screens} ->
        Enum.flat_map(screens, fn %{html_rel: rel} ->
          {:ok, rows} =
            Repo.transaction(
              fn ->
                with {:ok, content} <- read_screen(key, rel),
                     last = latest(ws, key, rel),
                     true <- is_nil(last) or last.sha256 != digest(content) do
                  [record(ws, key, rel, content, source, last)]
                else
                  _ -> []
                end
              end,
              mode: :immediate
            )

          rows
        end)

      _ ->
        []
    end
  end

  defp record(ws, key, rel, content, source, last, label \\ nil) do
    {added, removed} = counts(if(last, do: html(last), else: ""), content)
    version = if last, do: last.version + 1, else: 1

    row =
      Repo.insert!(%ScreenRevision{
        workspace_id: ws,
        package_key: key,
        screen_rel: rel,
        version: version,
        sha256: digest(content),
        html_gzip: :zlib.gzip(content),
        source: source,
        label: label,
        added_lines: added,
        removed_lines: removed
      })

    # Keep at least one predecessor for one-click Undo.
    limit = max(2, Application.get_env(:factory_harness_ui, :design_revision_retention, 50))

    if version > limit do
      from(r in history(ws, key, rel), where: r.version <= ^(version - limit))
      |> exclude(:order_by)
      |> Repo.delete_all()
    end

    row
  end

  def commit_screen_write(ws, path, rel, content, opts) do
    change = %{
      screen_rel: rel,
      html: content,
      expected_sha256: opts[:expected_sha256],
      label: opts[:label]
    }

    with {:ok, [revision]} <- commit_batch(ws, path, [change], opts[:source] || "visual_edit") do
      {:ok, revision}
    end
  end

  def restore_revision(ws, path, id, expected) do
    with {:ok, key} <- root(path),
         %{package_key: ^key} = revision <- get(ws, id) do
      commit_screen_write(ws, key, revision.screen_rel, html(revision),
        expected_sha256: expected,
        source: "restore",
        label: "Restored v#{revision.version}"
      )
    else
      _ -> {:error, :not_found}
    end
  end

  def undo_last_write(ws, path, rel) do
    with {:ok, key} <- root(path),
         %ScreenRevision{} = revision <- latest(ws, key, rel),
         {:ok, [result]} <- undo_batch(ws, key, [revision]) do
      {:ok, result}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  def undo_batch(ws, path, revisions) do
    with {:ok, key} <- root(path) do
      changes =
        Enum.map(revisions, fn
          %ScreenRevision{workspace_id: ^ws, package_key: ^key} = r ->
            if prev = previous(r) do
              %{
                screen_rel: r.screen_rel,
                html: html(prev),
                expected_sha256: r.sha256,
                expected_id: r.id
              }
            end

          _ ->
            nil
        end)

      if Enum.any?(changes, &is_nil/1),
        do: {:error, :not_found},
        else: commit_batch(ws, key, changes, "undo")
    end
  end

  def commit_batch(ws, path, changes, source) do
    with {:ok, key} <- root(path),
         true <- length(Enum.uniq_by(changes, & &1.screen_rel)) == length(changes) do
      Repo.transaction(
        fn ->
          edits = Enum.map(changes, &preflight(ws, key, &1))

          revisions =
            for {change, before, last} <- edits do
              rel = change.screen_rel

              last =
                if last && last.sha256 == digest(before),
                  do: last,
                  else: record(ws, key, rel, before, "observed", last)

              record(ws, key, rel, change.html, to_string(source), last, Map.get(change, :label))
            end

          replace_all(key, edits, [])
          revisions
        end,
        mode: :immediate
      )
    else
      false -> {:error, :duplicate_screen}
      error -> error
    end
  end

  defp preflight(ws, key, change) do
    last = latest(ws, key, change.screen_rel)

    with :ok <- validate_html(change.html),
         {:ok, before} <- read_screen(key, change.screen_rel),
         true <- digest(before) == change.expected_sha256,
         true <- is_nil(change[:expected_id]) or (last && last.id) == change.expected_id do
      {change, before, last}
    else
      false -> Repo.rollback(:conflict)
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp replace_all(_, [], _), do: :ok

  defp replace_all(key, [{change, before, _} | rest], written) do
    case replace(key, change.screen_rel, before, change.html) do
      :ok ->
        replace_all(key, rest, [{change, before} | written])

      {:error, reason} ->
        # A later file may have changed since preflight. Revert only our writes,
        # preserving any external edits made in the meantime.
        results = for {edit, old} <- written, do: replace(key, edit.screen_rel, edit.html, old)

        if Enum.all?(results, &(&1 == :ok)),
          do: Repo.rollback(reason),
          else: Repo.rollback(:partial_write)
    end
  end

  defp replace(key, rel, before, content) do
    with {:ok, file} <- screen_path(key, rel),
         {:ok, stat} <- File.stat(file) do
      atomic_write(file, content, fn temp ->
        with :ok <- File.chmod(temp, Bitwise.band(stat.mode, 0o777)),
             {:ok, ^before} <- read_screen(key, rel) do
          File.rename(temp, file)
        else
          {:ok, _} -> {:error, :conflict}
          error -> error
        end
      end)
    end
  end

  @doc false
  def atomic_write(file, content, commit) do
    temp = Path.join(Path.dirname(file), ".#{Ecto.UUID.generate()}.tmp")

    try do
      with :ok <- File.write(temp, content, [:exclusive]), do: commit.(temp)
    after
      File.rm(temp)
    end
  end

  def read_screen(key, rel) do
    with {:ok, file} <- screen_path(key, rel),
         {:ok, %{size: size}} <- File.stat(file),
         true <- size <= @max_bytes,
         {:ok, content} <- File.read(file),
         :ok <- validate_html(content) do
      {:ok, content}
    else
      false -> {:error, :too_large}
      error -> error
    end
  end

  # No aliases: two different relative names must never address the same file.
  defp screen_path(key, "screens/" <> name = rel) do
    with true <- Path.basename(name) == name and String.downcase(Path.extname(name)) == ".html",
         {:ok, file} <- DesignArtifacts.resolve_asset_path(key, rel),
         true <- file == Path.join(key, rel) do
      {:ok, file}
    else
      _ -> {:error, :forbidden}
    end
  end

  defp screen_path(_, _), do: {:error, :forbidden}

  def validate_html(content) when is_binary(content) and byte_size(content) > @max_bytes,
    do: {:error, :too_large}

  def validate_html(content) do
    if is_binary(content) and String.valid?(content) and not String.contains?(content, <<0>>),
      do: :ok,
      else: {:error, :invalid_html}
  end

  defp root(path) when is_binary(path) and path != "", do: DesignArtifacts.canonical_dir(path)
  defp root(_), do: {:error, :not_found}
end
