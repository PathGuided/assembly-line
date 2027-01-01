defmodule FactoryHarnessUi.FrozenData do
  @moduledoc """
  Workspace Frozen Data fixtures facade.

  Provides content-addressed immutable datasets (`frozen:<id>@<16-hex>`),
  streaming SHA-256 checksum verification, confined usage-doc reading, atomic
  publishing, workspace settings, and ephemeral seeded database lifecycles.
  """

  alias FactoryHarnessUi.{DesignArtifacts, Repo, Workspaces}
  alias FactoryHarnessUi.FrozenData.{Canonical, Runtime, Settings, Store}
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUi.Workspaces.Workspace

  defdelegate dataset_id?(value), to: Canonical
  defdelegate revision?(value), to: Canonical
  defdelegate format_ref(dataset_id, revision), to: Canonical
  defdelegate parse_ref(ref), to: Canonical
  defdelegate safe_rel_path?(path), to: Canonical
  defdelegate canonical_json(term), to: Canonical
  defdelegate revision_of(term), to: Canonical
  defdelegate build_manifest(attrs), to: Canonical
  defdelegate verify_manifest(json, opts), to: Canonical

  defdelegate default_root(workspace_id), to: Store
  defdelegate resolve_root(ws_or_id, custom_path), to: Store

  defdelegate prepare_run(workspace, dataset_ref, opts \\ []), to: Runtime
  defdelegate release_run(run_or_id, opts \\ []), to: Runtime
  defdelegate list_active_runs(ws_or_id), to: Runtime
  defdelegate verify_revision(workspace, dataset_id, revision, opts \\ []), to: Runtime
  defdelegate reconcile_orphans(opts \\ []), to: Runtime

  # --- Settings -----------------------------------------------------------

  @spec get_settings(Workspace.t() | pos_integer()) :: Settings.t() | nil
  def get_settings(%Workspace{id: id}), do: get_settings(id)

  def get_settings(workspace_id) when is_integer(workspace_id) and workspace_id > 0 do
    Repo.get_by(Settings, workspace_id: workspace_id)
  end

  def get_settings(_), do: nil

  @spec configured_root_path(Workspace.t() | pos_integer()) :: String.t() | nil
  def configured_root_path(ws_or_id) do
    case get_settings(ws_or_id) do
      %Settings{root_path: path} when is_binary(path) and path != "" -> path
      _ -> nil
    end
  end

  @spec configure_root(Workspace.t(), String.t() | nil) ::
          {:ok, Settings.t()} | {:error, term()}
  def configure_root(%Workspace{} = ws, nil) do
    if not DocBridge.writable?(ws),
      do: {:error, :read_only},
      else: upsert_settings(ws.id, %{root_path: nil})
  end

  def configure_root(%Workspace{} = ws, ""), do: configure_root(ws, nil)

  def configure_root(%Workspace{} = ws, path) when is_binary(path) do
    if not DocBridge.writable?(ws) do
      {:error, :read_only}
    else
      with {:ok, canonical} <- DesignArtifacts.canonical_dir(String.trim(path)),
           true <- separate_from_repos?(ws, canonical) do
        upsert_settings(ws.id, %{root_path: canonical})
      else
        false -> {:error, :inside_repository}
        err -> err
      end
    end
  end

  @spec set_default_dataset(Workspace.t(), String.t() | nil) ::
          {:ok, Settings.t()} | {:error, term()}
  def set_default_dataset(%Workspace{} = ws, nil) do
    if not DocBridge.writable?(ws),
      do: {:error, :read_only},
      else: upsert_settings(ws.id, %{default_dataset_ref: nil})
  end

  def set_default_dataset(%Workspace{} = ws, ""), do: set_default_dataset(ws, nil)

  def set_default_dataset(%Workspace{} = ws, ref) when is_binary(ref) do
    if not DocBridge.writable?(ws) do
      {:error, :read_only}
    else
      with {:ok, %{dataset_id: id, revision: rev}} <- Canonical.parse_ref(ref),
           {:ok, _} <- get_revision(ws, id, rev) do
        upsert_settings(ws.id, %{default_dataset_ref: Canonical.format_ref(id, rev)})
      end
    end
  end

  defp upsert_settings(workspace_id, attrs) do
    existing = get_settings(workspace_id) || %Settings{workspace_id: workspace_id}

    case existing
         |> Settings.changeset(Map.put(attrs, :workspace_id, workspace_id))
         |> Repo.insert_or_update() do
      {:ok, record} ->
        Workspaces.broadcast(workspace_id, {:frozen_data_updated, workspace_id})
        {:ok, record}

      err ->
        err
    end
  end

  defp separate_from_repos?(%Workspace{repo_paths: repos}, canonical_root)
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

  defp separate_from_repos?(_, _), do: true

  # --- Catalog & Verification ---------------------------------------------

  @spec list_datasets(Workspace.t() | pos_integer(), keyword()) :: map()
  def list_datasets(ws_or_id, opts \\ []) do
    case root_dir(ws_or_id, opts) do
      {:ok, root} -> Store.list_datasets(root, opts)
      _ -> %{items: [], diagnostics: [], capped?: false}
    end
  end

  @spec get_dataset(Workspace.t() | pos_integer(), String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def get_dataset(ws_or_id, dataset_id, opts \\ []) do
    with {:ok, root} <- root_dir(ws_or_id, opts) do
      Store.get_dataset(root, dataset_id)
    end
  end

  @spec get_revision(Workspace.t() | pos_integer(), String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def get_revision(ws_or_id, dataset_id, revision, opts \\ []) do
    with {:ok, root} <- root_dir(ws_or_id, opts) do
      Store.get_revision(root, dataset_id, revision)
    end
  end

  @spec read_usage_doc(
          Workspace.t() | pos_integer(),
          String.t(),
          String.t(),
          String.t(),
          keyword()
        ) ::
          {:ok, map()} | {:error, term()}
  def read_usage_doc(ws_or_id, dataset_id, revision, rel_path, opts \\ []) do
    with {:ok, root} <- root_dir(ws_or_id, opts) do
      Store.read_usage_doc(root, dataset_id, revision, rel_path)
    end
  end

  @spec verify_payload_checksums(Workspace.t() | pos_integer(), String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def verify_payload_checksums(ws_or_id, dataset_id, revision, opts \\ []) do
    with {:ok, root} <- root_dir(ws_or_id, opts) do
      opts =
        case ws_or_id do
          %Workspace{} = ws -> Keyword.put_new(opts, :workspace, ws)
          _ -> opts
        end

      Store.verify_payload_checksums(root, dataset_id, revision, opts)
    end
  end

  @spec publish_revision(Workspace.t(), map(), [map()], keyword()) ::
          {:ok, map()} | {:error, term()}
  def publish_revision(%Workspace{} = ws, manifest_attrs, files, opts \\ []) do
    with {:ok, root} <- root_dir(ws, opts) do
      Store.publish_revision(ws, root, manifest_attrs, files)
    end
  end

  defp root_dir(ws_or_id, opts) do
    custom = Keyword.get(opts, :root_path) || configured_root_path(ws_or_id)
    Store.resolve_root(ws_or_id, custom)
  end
end
