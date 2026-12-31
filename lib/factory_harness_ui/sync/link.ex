defmodule FactoryHarnessUi.Sync.Link do
  @moduledoc "Links a local workspace using repository origins from the cloud directory."

  import Ecto.Query
  import Ecto.Changeset

  alias FactoryHarnessUi.{CloudAuth, Repo, Workspaces}
  alias FactoryHarnessUi.Sync.Events
  alias FactoryHarnessUi.Threads.Thread
  alias FactoryHarnessUi.Workspaces.Workspace

  def create(local_id, cloud_id) do
    with %{user: %{"id" => user_id}} = identity <- CloudAuth.identity(),
         %{"workspaces" => workspaces, "user" => %{"id" => ^user_id}} <- CloudAuth.account(),
         %{"entitled" => true, "role" => role} = cloud <-
           Enum.find(workspaces, &(&1["id"] == cloud_id)),
         %Workspace{sync_mode: "local"} = workspace <- Repo.get(Workspace, local_id),
         {:ok, bindings} <- bind(workspace, cloud) do
      result =
        Repo.transact(
          fn ->
            workspace = Repo.get!(Workspace, workspace.id)

            with "local" <- workspace.sync_mode,
                 :ok <- validate_existing(workspace, role, bindings),
                 {:ok, linked} <-
                   workspace
                   |> change(
                     cloud_workspace_id: cloud_id,
                     cloud_user_id: user_id,
                     cloud_role: role,
                     sync_mode: "linked",
                     org_policy: cloud["policy"] || %{},
                     repo_bindings: bindings
                   )
                   |> unique_constraint(:cloud_workspace_id)
                   |> Repo.update() do
              :ok = Events.seed(linked, identity)
              {:ok, linked}
            else
              {:error, _} = error -> error
              _ -> {:error, :workspace_already_linked}
            end
          end,
          mode: :immediate
        )

      case result do
        {:ok, linked} ->
          Phoenix.PubSub.broadcast(FactoryHarnessUi.PubSub, "pathguided:sync", :workspace_linked)
          Workspaces.broadcast(linked.id, {:workspace_updated, linked.id})
          {:ok, linked}

        error ->
          error
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :workspace_unavailable}
    end
  end

  def linked_for(nil), do: []

  def linked_for(user_id) do
    Repo.all(from w in Workspace, where: w.sync_mode == "linked" and w.cloud_user_id == ^user_id)
  end

  def bind(workspace, %{"repositories" => repositories}) do
    local =
      Enum.reduce(workspace.repo_paths, %{}, fn path, origins ->
        case origin(path) do
          nil -> origins
          remote -> Map.put_new(origins, remote, path)
        end
      end)

    bindings =
      for %{"alias" => name, "remote" => remote} <- repositories,
          path = Map.get(local, normalize(remote)),
          into: %{},
          do: {name, path}

    missing =
      Enum.reject(repositories, &Map.has_key?(bindings, &1["alias"]))
      |> Enum.map(& &1["alias"])

    if missing == [], do: {:ok, bindings}, else: {:error, {:unbound_repositories, missing}}
  end

  def normalize(remote) when is_binary(remote) do
    remote = String.trim(remote)

    case URI.parse(remote) do
      %URI{scheme: scheme, host: host, path: path}
      when scheme in ["http", "https", "ssh", "git"] and is_binary(host) and is_binary(path) ->
        canonical(host, path)

      _ ->
        case Regex.run(~r/\A(?:[^@]+@)?([a-zA-Z0-9.-]+)[:\/]([^\s]+)\z/, remote) do
          [_, host, path] -> canonical(host, path)
          _ -> nil
        end
    end
  end

  def normalize(_), do: nil

  defp canonical(host, path) do
    host = String.downcase(host)
    path = path |> String.trim("/") |> String.trim_trailing(".git")
    if host == "github.com", do: String.downcase(host <> "/" <> path), else: host <> "/" <> path
  end

  defp origin(path) do
    case System.cmd("git", ["-C", path, "remote", "get-url", "origin"], stderr_to_stdout: true) do
      {origin, 0} -> normalize(origin)
      _ -> nil
    end
  end

  defp validate_existing(workspace, role, bindings) do
    paths =
      Repo.all(
        from t in Thread,
          where: t.workspace_id == ^workspace.id,
          select: {t.thread_type, t.repo_path},
          distinct: true
      )

    repo_paths = for {type, path} <- paths, type != "general", do: path

    has_epics =
      Repo.exists?(from e in FactoryHarnessUi.Epics.Epic, where: e.workspace_id == ^workspace.id)

    cond do
      role == "viewer" and (paths != [] or has_epics) ->
        {:error, :viewer_requires_empty_workspace}

      Enum.uniq(repo_paths) -- Map.values(bindings) != [] ->
        {:error, :unbound_local_threads}

      true ->
        :ok
    end
  end
end
