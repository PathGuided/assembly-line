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
  @tool_env_scope_pattern ~r/\Atool_env:[a-z0-9](?:[a-z0-9-]{0,62}[a-z0-9])?\z/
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

  @doc "Returns true for `\"host_only\"`, `\"run_env\"`, or a valid `\"tool_env:<slug>\"` scope."
  @spec valid_scope?(term()) :: boolean()
  def valid_scope?(scope) when scope in @valid_scopes, do: true

  def valid_scope?(scope) when is_binary(scope),
    do: Regex.match?(@tool_env_scope_pattern, scope)

  def valid_scope?(_), do: false

  @doc "Builds a tool-scoped secret scope string (`\"tool_env:<slug>\"`)."
  @spec tool_env_scope(String.t()) :: String.t()
  def tool_env_scope(slug) when is_binary(slug), do: "tool_env:#{slug}"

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
         true <- valid_scope?(scope) || {:error, :invalid_scope},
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

  @doc """
  Resolves declared secrets for a specific user tool.

  - `:http` (Tier 1 host-injected) may access declared secrets scoped `"host_only"`
    or `"tool_env:<tool_slug>"` (never exposed to any subprocess or LLM).
  - `:exec` (Tier 2 local executable) may ONLY access declared secrets explicitly
    scoped `"tool_env:<tool_slug>"` — never `"host_only"`, never `"run_env"`, and
    never another tool's `"tool_env:<other>"`.
  """
  @spec resolve_for_tool(workspace, String.t(), [String.t()], keyword()) ::
          {:ok, %{String.t() => Secret.t()}} | {:error, {:missing_secrets, [String.t()]}}
  def resolve_for_tool(workspace_id, tool_slug, secret_names, opts \\ [])
      when is_binary(tool_slug) and is_list(secret_names) do
    tier = Keyword.get(opts, :tier, :http)
    allowed_scopes = allowed_tool_scopes(tier, tool_slug)
    workspace_id = vault_id(workspace_id)

    case read_store(workspace_id, opts) do
      {:ok, entries} ->
        {resolved, missing} =
          Enum.reduce(Enum.uniq(secret_names), {%{}, []}, fn name, {acc, miss} ->
            case Map.get(entries, name) do
              %{"key_id" => key_id, "ciphertext_b64" => ct, "scope" => scope} ->
                if scope in allowed_scopes do
                  case LocalVault.decrypt_secret(
                         key_id,
                         ct,
                         aad_context(workspace_id, name),
                         opts
                       ) do
                    {:ok, %Secret{} = secret} -> {Map.put(acc, name, secret), miss}
                    {:error, _} -> {acc, [name | miss]}
                  end
                else
                  {acc, [name | miss]}
                end

              _ ->
                {acc, [name | miss]}
            end
          end)

        case Enum.reverse(missing) do
          [] -> {:ok, resolved}
          list -> {:error, {:missing_secrets, list}}
        end

      {:error, _} ->
        if secret_names == [], do: {:ok, %{}}, else: {:error, {:missing_secrets, secret_names}}
    end
  end

  @doc "Checks secret readiness for a tool without decrypting any secret material."
  @spec tool_secret_readiness(workspace, String.t(), [String.t()], keyword()) :: %{
          ready?: boolean(),
          present: [String.t()],
          missing: [String.t()],
          wrong_scope: [String.t()]
        }
  def tool_secret_readiness(workspace_id, tool_slug, secret_names, opts \\ [])
      when is_binary(tool_slug) and is_list(secret_names) do
    tier = Keyword.get(opts, :tier, :http)
    allowed_scopes = allowed_tool_scopes(tier, tool_slug)
    stored = workspace_id |> list(opts) |> Map.new(&{&1.name, &1})

    {present, missing, wrong_scope} =
      Enum.reduce(Enum.uniq(secret_names), {[], [], []}, fn name, {p, m, w} ->
        case Map.get(stored, name) do
          nil ->
            {p, [name | m], w}

          %{scope: scope} ->
            if scope in allowed_scopes, do: {[name | p], m, w}, else: {p, m, [name | w]}
        end
      end)

    %{
      ready?: missing == [] and wrong_scope == [],
      present: Enum.reverse(present),
      missing: Enum.reverse(missing),
      wrong_scope: Enum.reverse(wrong_scope)
    }
  end

  @doc "Scrubs raw and URL-encoded forms of `secrets` from `text` via `:binary.compile_pattern`."
  @spec redact_binary(binary(), [Secret.t() | String.t()]) :: binary()
  def redact_binary(text, secrets) when is_binary(text) and is_list(secrets) do
    needles =
      secrets
      |> Enum.flat_map(fn
        %Secret{} = s ->
          raw = Secret.expose(s)
          [raw, URI.encode_www_form(raw)]

        s when is_binary(s) and s != "" ->
          [s, URI.encode_www_form(s)]

        _ ->
          []
      end)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    case needles do
      [] -> text
      list -> String.replace(text, :binary.compile_pattern(list), "[REDACTED]")
    end
  end

  defp allowed_tool_scopes(:http, tool_slug), do: ["host_only", tool_env_scope(tool_slug)]
  defp allowed_tool_scopes(:exec, tool_slug), do: [tool_env_scope(tool_slug)]
  defp allowed_tool_scopes(_, tool_slug), do: [tool_env_scope(tool_slug)]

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
