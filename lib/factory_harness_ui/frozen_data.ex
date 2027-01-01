defmodule FactoryHarnessUi.FrozenData do
  @moduledoc """
  Workspace Frozen Data fixtures facade.

  Provides content-addressed immutable datasets (`frozen:<id>@<16-hex>`),
  streaming SHA-256 checksum verification, confined usage-doc reading, and
  atomic publishing.
  """

  alias FactoryHarnessUi.FrozenData.{Canonical, Store}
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
    Store.resolve_root(ws_or_id, Keyword.get(opts, :root_path))
  end
end
