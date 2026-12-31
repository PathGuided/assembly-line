defmodule FactoryHarnessUi.WorkspaceFiles do
  @moduledoc """
  Live files from a workspace repository or one of its isolated run checkouts.
  Repository search consent is independent of local browsing. Every operation
  resolves the current database binding and checks the directory identity.
  """
  import Ecto.Query
  alias FactoryHarnessUi.{Repo, Workspaces}
  alias FactoryHarnessUi.LocalSearch.{Identity, IndexManager}
  alias FactoryHarnessUi.Threads.{Run, Thread}
  alias FactoryHarnessUi.WorkspaceFiles.{Git, Paths, Contents}

  def workspace_checkouts(id) do
    case Workspaces.get_workspace(id) do
      nil -> []
      ws -> repositories(ws)
    end
  end

  def checkouts(id) do
    case Workspaces.get_workspace(id) do
      nil ->
        []

      ws ->
        roots = repositories(ws)
        by_path = Map.new(roots, &{&1.root, &1.repo})
        runs = Repo.all(from r in runs(id), order_by: [desc: r.id])

        clones =
          for run <- runs,
              source = Path.expand(run.repo_path),
              repo = by_path[source],
              root = Path.expand(run.checkout_dir),
              root != source,
              checkout = checkout(ws, repo, root, run.id),
              do: checkout

        for item <- roots ++ clones, {:ok, branch} <- [Git.branch(item.root)] do
          %{item | branch: branch}
        end
    end
  end

  defp runs(id) do
    from r in Run,
      join: t in Thread,
      on: t.id == r.thread_id,
      where: t.workspace_id == ^id and not is_nil(r.checkout_dir) and r.checkout_dir != "",
      select: struct(r, [:id, :repo_path, :checkout_dir])
  end

  defp repositories(ws) do
    aliases = Map.new(aliases(ws), fn {repo, path} -> {path, repo} end)

    for path <- Enum.uniq(ws.repo_paths),
        root = Path.expand(path),
        repo = aliases[root],
        item = checkout(ws, repo, root, nil),
        do: item
  end

  defp aliases(ws) do
    # Identity reads .git files to derive worktree aliases. Reject links and
    # non-regular Git metadata before invoking it.
    paths = Enum.filter(ws.repo_paths, &is_tuple(root_identity(Path.expand(&1))))
    Identity.all_repositories(%{ws | repo_paths: paths})
  end

  defp root_identity(root) do
    with {:ok, %{type: :directory} = dir} <- File.lstat(root),
         {:ok, git} <- File.lstat(Path.join(root, ".git")),
         true <- git.type == :directory or (git.type == :regular and git.size < 4096) do
      {dir.major_device, dir.inode, git.inode}
    else
      _ -> nil
    end
  end

  defp checkout(ws, repo, root, run_id) do
    if inode = root_identity(root) do
      identity = {ws.id, ws.inserted_at, repo, run_id, root, inode}

      id =
        :crypto.hash(:sha256, :erlang.term_to_binary(identity))
        |> Base.url_encode64(padding: false)

      %{
        workspace_id: ws.id,
        id: id,
        root: root,
        run_id: run_id,
        repo: repo,
        branch: nil,
        name: if(run_id, do: "#{repo} · Run ##{run_id}", else: repo)
      }
    end
  end

  defp validate(%{workspace_id: id, run_id: run, repo: repo, id: key, root: root}) do
    with %{} = ws <- Workspaces.get_workspace(id),
         source when is_binary(source) <- aliases(ws)[repo],
         ^root <- binding(id, run, source),
         %{id: ^key} <- checkout(ws, repo, root, run) do
      :ok
    else
      _ -> {:error, :checkout_unavailable}
    end
  end

  defp validate(_), do: {:error, :checkout_unavailable}

  defp binding(_, nil, source), do: source

  defp binding(id, run, source) do
    with %Run{} = row <- Repo.one(from r in runs(id), where: r.id == ^run),
         ^source <- Path.expand(row.repo_path) do
      Path.expand(row.checkout_dir)
    else
      _ -> nil
    end
  end

  def list(checkout, dir) do
    with :ok <- validate(checkout), do: Paths.list(checkout.root, dir)
  end

  def paths(checkout, text \\ "") do
    term = text |> String.trim() |> String.downcase()

    with :ok <- validate(checkout),
         {:ok, files} <- Paths.entries(checkout.root, term),
         do: {:ok, Enum.map(files, &elem(&1, 0))}
  end

  def entries(checkout) do
    with :ok <- validate(checkout), do: Paths.entries(checkout.root)
  end

  def read(checkout, path) do
    with :ok <- validate(checkout),
         {:ok, file} <- Contents.read(checkout.root, path),
         :ok <- validate(checkout),
         do: {:ok, file}
  end

  def save(checkout, path, hash, content) do
    with :ok <- validate(checkout),
         :ok <- Paths.allowed?(path) do
      # Serialize saves from different tabs and repeat the binding check
      # immediately before replacing the file.
      :global.trans(
        {{__MODULE__, checkout.root, path}, self()},
        fn ->
          with {:ok, updated} <-
                 Contents.save(checkout.root, path, hash, content, fn ->
                   validate_branch(checkout)
                 end) do
            if is_nil(checkout.run_id), do: IndexManager.reindex(checkout.workspace_id)
            {:ok, updated}
          end
        end,
        [node()]
      )
    end
  end

  # A branch switch can leave the same bytes at the same path.
  def validate_branch(checkout) do
    with :ok <- validate(checkout) do
      if is_nil(checkout.branch) or Git.branch(checkout.root) == {:ok, checkout.branch},
        do: :ok,
        else: {:error, :checkout_unavailable}
    end
  end

  def changes(checkout) do
    with :ok <- validate(checkout),
         {:ok, changes} <- Git.changes(checkout.root) do
      Paths.changes(checkout.root, changes)
    end
  end

  def change_summary(checkout) do
    with {:ok, entries} <- changes(checkout) do
      counts =
        entries
        |> Enum.map(& &1.group)
        |> Enum.uniq()
        |> Enum.reject(&(&1 == :untracked))
        |> Map.new(&{&1, Git.line_counts(checkout.root, &1)})

      files =
        Enum.with_index(entries, fn entry, index ->
          {added, deleted} =
            case entry.group do
              # Git omits untracked files from numstat. Bound individual reads to the drawer rows.
              :untracked when index < 40 -> {untracked_lines(checkout.root, entry.path), 0}
              :untracked -> {0, 0}
              group -> Map.get(counts[group], entry.path, {0, 0})
            end

          %{
            change: entry,
            path: entry.path,
            status: entry.status,
            additions: added,
            deletions: deleted
          }
        end)

      {:ok, files}
    end
  end

  defp untracked_lines(root, path) do
    case Contents.read(root, path) do
      {:ok, %{kind: :text, content: text}} when text != "" ->
        length(:binary.matches(text, "\n")) + if(String.ends_with?(text, "\n"), do: 0, else: 1)

      _ ->
        0
    end
  end

  def diff(checkout, change) do
    with {:ok, current} <- changes(checkout),
         true <- change in current do
      Git.diff(checkout.root, change)
    else
      false -> {:error, :change_unavailable}
      error -> error
    end
  end
end
