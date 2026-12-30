defmodule FactoryHarnessUi.LocalSearch.Identity do
  @moduledoc "Maps local workspace records and their current checkouts to portable v1 identifiers."

  # A recreated workspace or a reassigned alias must never read a previous checkout's rows.
  def workspace_id(workspace) do
    key = {workspace.id, workspace.inserted_at, Enum.sort(repositories(workspace))}
    <<id::binary-size(16), _::binary>> = :crypto.hash(:sha256, :erlang.term_to_binary(key))
    Ecto.UUID.load!(id)
  end

  def repositories(workspace) do
    all = all_repositories(workspace)

    if Process.whereis(FactoryHarnessUi.LocalSearch.Settings) do
      paths = FactoryHarnessUi.LocalSearch.Settings.selected(workspace)
      Map.filter(all, fn {_, path} -> path in paths end)
    else
      all
    end
  end

  def all_repositories(workspace) do
    workspace.repo_paths
    |> Enum.map(&Path.expand/1)
    |> Enum.uniq()
    |> Enum.group_by(&slug/1)
    |> Enum.flat_map(fn
      {name, [path]} ->
        [{name, path}]

      {name, paths} ->
        Enum.map(paths, fn path ->
          hash = :crypto.hash(:sha256, path) |> Base.encode16(case: :lower) |> binary_part(0, 10)
          {String.slice(name, 0, 53) <> "-" <> hash, path}
        end)
    end)
    |> Map.new()
  end

  defp slug(path) do
    # Linked Git worktrees commonly have a branch slug as their basename.
    root =
      case File.read(Path.join(path, ".git")) do
        {:ok, "gitdir: " <> dir} ->
          dir = Path.expand(String.trim(dir), path)

          if Path.basename(Path.dirname(dir)) == "worktrees",
            do: dir |> Path.dirname() |> Path.dirname() |> Path.dirname(),
            else: path

        _ ->
          path
      end

    case root
         |> Path.basename()
         |> String.downcase()
         |> String.replace(~r/[^a-z0-9]+/, "-")
         |> String.trim("-") do
      "" -> "repo"
      # specs/threads is reserved for thread documents
      "threads" -> "threads-repo"
      name -> String.slice(name, 0, 64)
    end
  end
end
