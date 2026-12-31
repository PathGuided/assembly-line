defmodule FactoryHarnessUi.WorkspaceSecrets do
  @moduledoc """
  Encrypted per-workspace local secret store (e.g., private registry tokens,
  local test credentials, or external tool tokens).

  Security properties:
  - Values are encrypted with `FactoryHarnessUi.LocalVault` (AES-256-GCM) bound
    by AAD to `%{domain: "workspace_secret", workspace_id: ..., name: ...}`.
  - Encrypted envelopes live under Tier-2 `<credentials_dir>/vault/workspace-<vault_id>.json`
    (`0700` dir, `0600` file, symlink-refused) — never in SQLite or repository `.env` files.
  - Write-only UI boundary: `list/2` returns only `{name, scope, masked, updated_at}`,
    never plaintext.
  - Dangerous or runtime-reserved variable names (`PATH`, `HOME`, `LD_*`, `DYLD_*`,
    `GIT_*`, `*_PROXY`, `NODE_OPTIONS`, `OPENROUTER_API_KEY`, `FACTORY_*`, etc.) are refused.
  - Secrets default to `"host_only"` scope and are only injected into harness runs
    when explicitly scoped `"run_env"` (and are always added to output redaction).
  """

  alias FactoryHarnessUi.{LocalVault, RuntimeConfig, Secret, Workspaces}
  alias FactoryHarnessUi.Workspaces.Workspace

  @type workspace :: %Workspace{} | integer() | String.t()

  @valid_scopes ~w(host_only run_env)
  @name_pattern ~r/\A[A-Z][A-Z0-9_]{1,63}\z/
  @reserved_exact MapSet.new(~w(
    PATH HOME TMPDIR TEMP TMP USER LOGNAME SHELL LANG LC_ALL LC_CTYPE
    NODE_OPTIONS NODE_PATH NODE_EXTRA_CA_CERTS SSL_CERT_FILE SSL_CERT_DIR
    HTTP_PROXY HTTPS_PROXY NO_PROXY ALL_PROXY
    OPENROUTER_API_KEY OPENCODE_GO_API_KEY DEEPSEEK_API_KEY SUBQ_API_KEY
    MIX_HOME HEX_HOME CARGO_HOME RUSTUP_HOME SECRET_KEY_BASE DATABASE_PATH
    CREDENTIALS_DIRECTORY XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME
    WORKBENCH MODULATOR_WORKBENCH
  ))
  @reserved_prefixes ~w(
    LD_ DYLD_ GIT_ FACTORY_ PATHGUIDED_ SEARCH_ ERL_ ELIXIR_ AGENT_BOX_ OPENSHELL_
  )

  @type secret_meta :: %{
          name: String.t(),
          scope: String.t(),
          masked: String.t(),
          key_id: String.t(),
          updated_at: String.t()
        }

  @spec scopes() :: [String.t()]
  def scopes, do: @valid_scopes

  @doc "Validates a workspace secret environment variable name."
  @spec validate_name(term()) :: {:ok, String.t()} | {:error, :invalid_name | :reserved_name}
  def validate_name(raw) when is_binary(raw) do
    name = String.trim(raw)

    cond do
      not Regex.match?(@name_pattern, name) ->
        {:error, :invalid_name}

      MapSet.member?(@reserved_exact, name) or
          Enum.any?(@reserved_prefixes, &String.starts_with?(name, &1)) ->
        {:error, :reserved_name}

      true ->
        {:ok, name}
    end
  end

  def validate_name(_), do: {:error, :invalid_name}

  @doc "Returns non-sensitive metadata for all secrets stored for `workspace_id`."
  @spec list(workspace, keyword()) :: [secret_meta()]
  def list(workspace_id, opts \\ []) do
    workspace_id = vault_id(workspace_id)

    case read_store(workspace_id, opts) do
      {:ok, entries} ->
        entries
        |> Enum.map(fn {name, data} ->
          %{
            name: name,
            scope: data["scope"] || "host_only",
            masked: data["masked"] || "••••",
            key_id: data["key_id"] || "local_v1",
            updated_at: data["updated_at"] || ""
          }
        end)
        |> Enum.sort_by(& &1.name)

      {:error, _} ->
        []
    end
  end

  @doc "Encrypts and stores a secret for `workspace_id`."
  @spec put(workspace, String.t(), String.t(), keyword()) ::
          {:ok, secret_meta()} | {:error, term()}
  def put(workspace_id, raw_name, raw_value, opts \\ []) do
    workspace_id = vault_id(workspace_id)
    scope = Keyword.get(opts, :scope, "host_only")

    with {:ok, name} <- validate_name(raw_name),
         true <- scope in @valid_scopes || {:error, :invalid_scope},
         {:ok, %Secret{} = secret} <- Secret.new(raw_value),
         {:ok, existing} <- read_store(workspace_id, opts),
         context = aad_context(workspace_id, name),
         {:ok, %{key_id: key_id, ciphertext_b64: ciphertext_b64}} <-
           LocalVault.encrypt(secret, context, opts) do
      now = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
      masked = Secret.mask(secret)

      entry = %{
        "scope" => scope,
        "masked" => masked,
        "key_id" => key_id,
        "ciphertext_b64" => ciphertext_b64,
        "updated_at" => now
      }

      updated = Map.put(existing, name, entry)
      :ok = write_store!(workspace_id, updated, opts)

      {:ok, %{name: name, scope: scope, masked: masked, key_id: key_id, updated_at: now}}
    else
      {:error, _} = err -> err
      false -> {:error, :invalid_scope}
    end
  rescue
    error in [File.Error, File.RenameError] -> {:error, {:store_write_failed, error.reason}}
  end

  @doc "Deletes a stored secret from `workspace_id`."
  @spec delete(workspace, String.t(), keyword()) :: :ok | {:error, term()}
  def delete(workspace_id, name, opts \\ []) when is_binary(name) do
    workspace_id = vault_id(workspace_id)

    with {:ok, existing} <- read_store(workspace_id, opts) do
      if Map.has_key?(existing, name) do
        :ok = write_store!(workspace_id, Map.delete(existing, name), opts)
      end

      :ok
    end
  rescue
    error in [File.Error, File.RenameError] -> {:error, {:store_write_failed, error.reason}}
  end

  @doc "Decrypts one secret by name wrapped in an opaque `%Secret{}`."
  @spec get_secret(workspace, String.t(), keyword()) ::
          {:ok, Secret.t(), String.t()} | :error
  def get_secret(workspace_id, name, opts \\ []) when is_binary(name) do
    workspace_id = vault_id(workspace_id)

    with {:ok, entries} <- read_store(workspace_id, opts),
         %{"key_id" => key_id, "ciphertext_b64" => ct, "scope" => scope} <- Map.get(entries, name),
         {:ok, %Secret{} = secret} <-
           LocalVault.decrypt_secret(key_id, ct, aad_context(workspace_id, name), opts) do
      {:ok, secret, scope}
    else
      _ -> :error
    end
  end

  @doc """
  Decrypts all secrets explicitly marked `scope: "run_env"` for `workspace_id`.

  Returns `[{name, %Secret{}}]` sorted by name. `"host_only"` secrets are never
  returned here.
  """
  @spec resolve_for_run(workspace, keyword()) :: [{String.t(), Secret.t()}]
  def resolve_for_run(workspace_id, opts \\ []) do
    workspace_id = vault_id(workspace_id)

    case read_store(workspace_id, opts) do
      {:ok, entries} ->
        entries
        |> Enum.filter(fn {_name, data} -> data["scope"] == "run_env" end)
        |> Enum.sort_by(fn {name, _} -> name end)
        |> Enum.flat_map(fn {name, %{"key_id" => key_id, "ciphertext_b64" => ct}} ->
          case LocalVault.decrypt_secret(key_id, ct, aad_context(workspace_id, name), opts) do
            {:ok, %Secret{} = secret} -> [{name, secret}]
            {:error, _} -> []
          end
        end)

      {:error, _} ->
        []
    end
  end

  @doc "Rebuilds the literal output filter when a run or trace resumes."
  def redaction_pattern(workspace, opts \\ [], additional \\ []) do
    values =
      if workspace do
        Enum.map(resolve_for_run(workspace, opts), fn {_, secret} -> Secret.expose(secret) end)
      else
        []
      end

    case Enum.reject(values ++ additional, &(&1 in [nil, ""])) do
      [] -> nil
      secrets -> :binary.compile_pattern(secrets)
    end
  end

  @doc "Path to the encrypted workspace secrets file under `<credentials_dir>/vault/`."
  @spec store_path(workspace, keyword()) :: String.t()
  def store_path(workspace_id, opts \\ []) do
    vault_path(vault_id(workspace_id), opts)
  end

  # SQLite row IDs can repeat across databases sharing one credentials directory.
  defp vault_id(%Workspace{vault_id: id}) when is_binary(id) and id != "", do: id

  defp vault_id(id) when is_integer(id) or is_binary(id),
    do: id |> Workspaces.get_workspace!() |> vault_id()

  defp vault_path(workspace_id, opts) do
    creds_dir = RuntimeConfig.default_credentials_dir(opts)
    safe_id = workspace_id |> to_string() |> String.replace(~r/[^a-zA-Z0-9_-]/, "_")
    Path.join([creds_dir, "vault", "workspace-#{safe_id}.json"])
  end

  # --- Internals ---

  defp aad_context(workspace_id, name) do
    %{
      domain: "workspace_secret",
      workspace_id: to_string(workspace_id),
      name: name
    }
  end

  defp read_store(workspace_id, opts) do
    path = vault_path(workspace_id, opts)

    case File.lstat(path) do
      {:ok, %File.Stat{type: :regular}} ->
        with {:ok, raw} <- File.read(path),
             {:ok, %{"version" => 1, "secrets" => secrets}} when is_map(secrets) <-
               Jason.decode(raw) do
          {:ok, secrets}
        else
          _ -> {:error, :invalid_secret_store}
        end

      {:ok, %File.Stat{type: :symlink}} ->
        {:error, :unsafe_secret_store}

      {:error, :enoent} ->
        {:ok, %{}}

      {:error, reason} ->
        {:error, {:store_read_failed, reason}}
    end
  end

  defp write_store!(workspace_id, secrets, opts) do
    path = vault_path(workspace_id, opts)
    payload = %{"version" => 1, "secrets" => secrets}
    RuntimeConfig.atomic_write_private!(path, Jason.encode!(payload, pretty: true) <> "\n")
  end
end
