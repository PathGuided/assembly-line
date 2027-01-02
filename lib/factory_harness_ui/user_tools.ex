defmodule FactoryHarnessUi.UserTools do
  @moduledoc """
  Host-owned registry for Secret-Safe User Tools.

  Tools live under `<workspace_dir>/tools/<slug>/tool.yaml` (workspace-scoped)
  or `<repo>/.agents/tools/<slug>/tool.yaml` (repo-promoted read-only manifests).
  Workspace tools take precedence over repo tools with the same slug.

  Every tool carries:
  - Strict manifest validation (`UserTools.Manifest`)
  - Mandatory capability class (`read_only` vs `write`)
  - Secret readiness computed from `WorkspaceSecrets` without decrypting plaintext
  """

  alias FactoryHarnessUi.{RuntimeConfig, WorkspaceDocs, WorkspaceSecrets, Workspaces}
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUi.UserTools.{Manifest, Templates}
  alias FactoryHarnessUi.Workspaces.Workspace

  @doc "Directory storing workspace-scoped user tools."
  def tools_root(%Workspace{} = workspace, opts \\ []) do
    Path.join(WorkspaceDocs.workspace_dir(workspace, opts), "tools")
  end

  def tool_dir(%Workspace{} = workspace, slug, opts \\ []) do
    Path.join(tools_root(workspace, opts), slug)
  end

  def tool_manifest_path(%Workspace{} = workspace, slug, opts \\ []) do
    Path.join(tool_dir(workspace, slug, opts), "tool.yaml")
  end

  def writable?(%Workspace{id: id}), do: DocBridge.writable?(Workspaces.get_workspace(id))

  @doc "Lists all valid workspace & repo user tools with secret readiness metadata."
  @spec list_tools(Workspace.t(), keyword()) :: [map()]
  def list_tools(%Workspace{} = workspace, opts \\ []) do
    only_enabled? = Keyword.get(opts, :enabled_only, false)
    mode = Keyword.get(opts, :mode, :all)

    workspace_tools = scan_dir(tools_root(workspace, opts), :workspace, workspace, opts)

    repo_tools =
      (workspace.repo_paths || [])
      |> Enum.flat_map(fn repo ->
        scan_dir(
          Path.join([repo, ".agents", "tools"]),
          {:repo, Path.basename(repo)},
          workspace,
          opts
        )
      end)

    (workspace_tools ++ repo_tools)
    |> Enum.uniq_by(& &1.slug)
    |> Enum.filter(fn tool ->
      enabled_ok? = not only_enabled? or tool.manifest.enabled
      mode_ok? = mode == :all or tool.manifest.side_effects == "read_only"
      enabled_ok? and mode_ok?
    end)
    |> Enum.sort_by(& &1.slug)
  end

  @doc "Loads one tool by slug, including raw `tool.yaml`, sha256, manifest, and secret readiness."
  @spec get_tool(Workspace.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, :invalid_slug | :not_found}
  def get_tool(%Workspace{} = workspace, slug, opts \\ []) do
    with {:ok, slug} <- Manifest.validate_slug(slug) do
      case Enum.find(list_tools(workspace, opts), &(&1.slug == slug)) do
        nil -> {:error, :not_found}
        tool -> {:ok, tool}
      end
    end
  end

  @doc "Installs a built-in starter template (e.g. `\"exa-search\"`) into the workspace."
  @spec install_template(Workspace.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, atom() | [String.t()]}
  def install_template(%Workspace{} = workspace, template_id, opts \\ []) do
    if not writable?(workspace) do
      {:error, :read_only}
    else
      case Templates.get(template_id) do
        nil ->
          {:error, :unknown_template}

        tpl ->
          slug = Keyword.get(opts, :slug, tpl.slug)
          manifest = Map.put(tpl.manifest, "slug", slug)
          yaml = Manifest.to_yaml(manifest)
          save_tool(workspace, slug, yaml, Keyword.put(opts, :create_only, true))
      end
    end
  end

  @doc """
  Validates and atomically writes `tool.yaml` under `<workspace_dir>/tools/<slug>/tool.yaml`.

  Supports `:expected_sha256` for CAS saves and `:create_only` to prevent clobbering.
  """
  @spec save_tool(Workspace.t(), String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, atom() | [String.t()]}
  def save_tool(%Workspace{} = workspace, slug, raw_yaml, opts \\ [])
      when is_binary(raw_yaml) do
    if not writable?(workspace) do
      {:error, :read_only}
    else
      with {:ok, slug} <- Manifest.validate_slug(slug),
           {:ok, _manifest} <- Manifest.parse(raw_yaml, slug: slug) do
        path = tool_manifest_path(workspace, slug, opts)

        :global.trans(
          {{__MODULE__, path}, self()},
          fn ->
            create_only? = Keyword.get(opts, :create_only, false)
            expected_sha = Keyword.get(opts, :expected_sha256)

            cond do
              create_only? and File.exists?(path) ->
                {:error, :already_exists}

              is_binary(expected_sha) and File.regular?(path) and
                  sha256(File.read!(path)) != expected_sha ->
                {:error, :stale}

              true ->
                File.mkdir_p!(Path.dirname(path))
                RuntimeConfig.atomic_write_private!(path, raw_yaml)
                Workspaces.broadcast(workspace.id, {:user_tools_updated, workspace.id, slug})
                get_tool(workspace, slug, opts)
            end
          end
        )
      end
    end
  end

  @doc "Toggles a workspace tool's `enabled` flag."
  @spec set_enabled(Workspace.t(), String.t(), boolean(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def set_enabled(%Workspace{} = workspace, slug, enabled?, opts \\ [])
      when is_boolean(enabled?) do
    with {:ok, tool} <- get_tool(workspace, slug, opts) do
      updated_manifest = Map.put(tool.manifest, :enabled, enabled?)
      save_tool(workspace, slug, Manifest.to_yaml(updated_manifest), opts)
    end
  end

  @doc "Deletes a workspace-scoped user tool."
  @spec delete_tool(Workspace.t(), String.t(), keyword()) :: :ok | {:error, atom()}
  def delete_tool(%Workspace{} = workspace, slug, opts \\ []) do
    if not writable?(workspace) do
      {:error, :read_only}
    else
      with {:ok, slug} <- Manifest.validate_slug(slug) do
        dir = tool_dir(workspace, slug, opts)

        if File.dir?(dir) do
          File.rm_rf!(dir)
          Workspaces.broadcast(workspace.id, {:user_tools_updated, workspace.id, slug})
          :ok
        else
          {:error, :not_found}
        end
      end
    end
  end

  # --- Scanning ---

  defp scan_dir(root, scope, workspace, opts) do
    case File.ls(root) do
      {:ok, entries} ->
        entries
        |> Enum.sort()
        |> Enum.flat_map(fn entry ->
          dir = Path.join(root, entry)

          with {:ok, slug} <- Manifest.validate_slug(entry),
               true <- File.dir?(dir),
               {:ok, path, raw} <- read_manifest_file(dir),
               {:ok, manifest} <- Manifest.parse(raw, slug: slug) do
            tier_atom = if manifest.tier == "exec", do: :exec, else: :http

            readiness =
              WorkspaceSecrets.tool_secret_readiness(
                workspace,
                slug,
                manifest.secrets,
                Keyword.put(opts, :tier, tier_atom)
              )

            [
              %{
                slug: slug,
                scope: scope,
                path: path,
                raw_yaml: raw,
                sha256: sha256(raw),
                manifest: manifest,
                secret_readiness: readiness,
                ready?: manifest.enabled and readiness.ready?
              }
            ]
          else
            _ -> []
          end
        end)

      _ ->
        []
    end
  end

  defp read_manifest_file(dir) do
    yaml_path = Path.join(dir, "tool.yaml")
    json_path = Path.join(dir, "tool.json")

    cond do
      File.regular?(yaml_path) ->
        case File.read(yaml_path) do
          {:ok, raw} -> {:ok, yaml_path, raw}
          _ -> :error
        end

      File.regular?(json_path) ->
        case File.read(json_path) do
          {:ok, raw} -> {:ok, json_path, raw}
          _ -> :error
        end

      true ->
        :error
    end
  end

  defp sha256(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end
