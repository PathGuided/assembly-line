defmodule FactoryHarnessUi.FileSearch do
  @moduledoc "Match workspace paths and resolve indexed coordinates into live destinations."
  alias FactoryHarnessUi.{Architecture, SpecFiles, Threads, WorkspaceFiles, Workspaces}
  alias FactoryHarnessUi.LocalSearch.{Identity, Settings}

  # Files browses all local repositories. All and Architecture are scoped
  # to opted-in roots, including when an old result is opened later.
  def query(ws, text, scope) do
    if scope == "files" or (scope in ["all", "architecture"] and Settings.enabled?(ws)) do
      key = if scope != "files", do: Identity.workspace_id(ws)
      repos = if key, do: Identity.repositories(ws), else: Identity.all_repositories(ws)

      checkouts =
        WorkspaceFiles.workspace_checkouts(ws.id)
        |> Enum.filter(&(repos[&1.repo] == &1.root))

      sets =
        checkouts
        |> Task.async_stream(
          fn checkout ->
            {guides(checkout, text, scope), filenames(checkout, text, scope)}
          end,
          max_concurrency: 4,
          timeout: 5000,
          on_timeout: :kill_task
        )
        |> Enum.to_list()

      guides = for {:ok, {items, _}} <- sets, do: items
      files = for {:ok, {_, {:ok, items}}} <- sets, item <- items, do: item

      rows =
        [Enum.sort_by(files, & &1.rank), interleave(guides)]
        |> interleave()
        |> Enum.map(&Map.put(&1, :workspace_key, key))

      partial =
        length(sets) != map_size(repos) or
          Enum.any?(sets, &(not match?({:ok, {_, {:ok, _}}}, &1)))

      {rows, if(partial and scope == "files", do: :files_unavailable)}
    else
      {[], nil}
    end
  end

  @doc "Share the result budget across ranked groups, preserving order within each group."
  def interleave(groups) do
    groups
    |> Enum.flat_map(&Enum.with_index/1)
    |> Enum.sort_by(&elem(&1, 1))
    |> Enum.map(&elem(&1, 0))
    |> Enum.uniq()
    |> Enum.take(20)
  end

  defp guides(_, _, "files"), do: []

  defp guides(checkout, text, _) do
    for item <- Architecture.search(checkout, text) do
      %{
        source: :guide,
        title: item.title,
        repo: checkout.repo,
        checkout_id: checkout.id,
        guide_id: item.id,
        excerpt: item.excerpt,
        status: item.status
      }
    end
  end

  defp filenames(_, _, "architecture"), do: {:ok, []}

  defp filenames(checkout, text, _) do
    with {:ok, paths} <- WorkspaceFiles.paths(checkout, text) do
      rows =
        for {_, _, path} = rank <- ranked(paths, text, 20) do
          %{
            source: :filename,
            title: Path.basename(path),
            repo: checkout.repo,
            path: path,
            checkout_id: checkout.id,
            excerpt: path,
            rank: rank
          }
        end

      {:ok, rows}
    end
  end

  def matches(paths, text, limit), do: Enum.map(ranked(paths, text, limit), &elem(&1, 2))

  # Keep just the best matches for short, broad queries in large trees.
  defp ranked(paths, text, limit) do
    term = text |> String.trim() |> String.downcase()

    if term == "" or limit <= 0 do
      []
    else
      paths
      |> Enum.reduce(:gb_sets.empty(), fn path, best ->
        lower = String.downcase(path)

        if String.contains?(lower, term) do
          rank = {score(lower, term), byte_size(path), path}

          cond do
            :gb_sets.size(best) < limit ->
              :gb_sets.add(rank, best)

            rank >= :gb_sets.largest(best) ->
              best

            true ->
              best = :gb_sets.add(rank, best)
              if :gb_sets.size(best) > limit, do: elem(:gb_sets.take_largest(best), 1), else: best
          end
        else
          best
        end
      end)
      |> :gb_sets.to_list()
    end
  end

  defp score(path, term) do
    name = Path.basename(path)

    cond do
      name == term or path == term -> 0
      String.starts_with?(name, term) -> 1
      String.contains?(name, term) -> 2
      true -> 3
    end
  end

  def current?(%{} = ws, key), do: Settings.enabled?(ws) and Identity.workspace_id(ws) == key
  def current?(nil, _), do: false

  def destination(ws, row) do
    current = Workspaces.get_workspace(ws.id)

    files_only = row.source == :filename and is_nil(row[:workspace_key])

    if current && (files_only or current?(current, row[:workspace_key])) do
      resolve(current, row)
    else
      :expired
    end
  end

  defp resolve(ws, %{source: source} = row) when source in [:filename, :guide] do
    if Enum.any?(WorkspaceFiles.workspace_checkouts(ws.id), &(&1.id == row.checkout_id)) do
      case source do
        :filename -> {:files, %{checkout_id: row.checkout_id, path: row.path}}
        :guide -> {:architecture, %{checkout_id: row.checkout_id, guide_id: row.guide_id}}
      end
    else
      :expired
    end
  end

  defp resolve(
         ws,
         %{source: :repository, label: "Architecture", path: "components/" <> name, repo: repo} =
           row
       ) do
    with %{} = c <- Enum.find(WorkspaceFiles.workspace_checkouts(ws.id), &(&1.repo == repo)),
         id = "component:" <> Path.rootname(name, ".md"),
         {:ok, %{content: text}} <- Architecture.read(c, %{id: id}),
         true <- Base.encode16(:crypto.hash(:sha256, text), case: :lower) == row.hash do
      {:architecture, %{checkout_id: c.id, guide_id: id}}
    else
      _ -> :excerpt
    end
  end

  defp resolve(ws, %{source: :repository} = row) do
    case coordinates(row.repo, row.path) do
      {:thread, slug, filename} ->
        with %{id: thread_id} = thread <- Threads.get_thread_by_slug(ws.id, slug),
             true <- Enum.any?(SpecFiles.list_files(thread), &(&1.name == filename)) do
          {:spec, %{source: :file, thread_id: thread_id, filename: filename}}
        else
          _ -> :excerpt
        end

      {repo, relative} ->
        path = Identity.repositories(ws)[repo]

        with %{id: id} <- Enum.find(WorkspaceFiles.workspace_checkouts(ws.id), &(&1.root == path)) do
          {:files,
           %{
             checkout_id: id,
             path: relative,
             hash: row.hash,
             line: row.start,
             last: row.last,
             excerpt: row.excerpt
           }}
        else
          _ -> :excerpt
        end

      _ ->
        :excerpt
    end
  end

  def coordinates(nil, path) do
    case String.split(path, "/") do
      ["specs", "threads", slug, "spec", file] ->
        {:thread, slug, file}

      [kind, repo, first | rest]
      when kind in ["specs", "plans", "research"] and repo != "threads" ->
        {repo, Enum.join([kind, first | rest], "/")}

      _ ->
        nil
    end
  end

  def coordinates(repo, path), do: {repo, path}
end
