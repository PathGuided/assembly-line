defmodule FactoryHarnessUi.Qa.AuthProfile do
  @moduledoc """
  Encrypted local browser `storageState` management for `Qa.Site`.

  Security invariants:
  - Browser cookies and `localStorage` tokens are NEVER persisted in SQLite,
    logs, or `qa_runs/` artifacts.
  - Encrypted envelopes are stored strictly in Tier-2 local credentials storage
    under `<credentials_dir>/vault/qa-auth-<site_id>.json` (`0700` dir, `0600`
    file) using `LocalVault` AES-256-GCM with domain-separated AAD binding
    `workspace_id` and `site_id`.
  - Symlinks are refused on every directory/file segment.
  - `with_ephemeral_storage_state/4` decrypts into a private `0700` temp dir ->
    `0600` file for a single execution and guarantees unlinking in `after`.
  - `check_sign_in/3` performs a non-destructive health probe and updates the
    site's `auth_profile_status` without logging cookies or attempting to bypass
    authentication controls.
  """

  alias FactoryHarnessUi.{LocalVault, Repo, RuntimeConfig, Secret, Workspaces}
  alias FactoryHarnessUi.Qa.Site
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUi.Workspaces.Workspace

  @max_storage_state_bytes 2 * 1024 * 1024
  @aad_domain "qa_auth_profile"

  @doc "Resolves the confined Tier-2 vault file path for a site's encrypted auth profile."
  @spec profile_path(Site.t() | pos_integer(), keyword()) :: String.t()
  def profile_path(site_or_id, opts \\ [])

  def profile_path(%Site{id: id}, opts), do: profile_path(id, opts)

  def profile_path(site_id, opts) when is_integer(site_id) and site_id > 0 do
    creds_dir = RuntimeConfig.default_credentials_dir(opts)
    Path.join([creds_dir, "vault", "qa-auth-#{site_id}.json"])
  end

  @doc "Returns `true` when an encrypted non-symlink auth profile exists for the site."
  @spec exists?(Site.t(), keyword()) :: boolean()
  def exists?(%Site{id: id}, opts \\ []) when is_integer(id) and id > 0 do
    with {:ok, path} <- safe_existing_profile_path(id, opts),
         {:ok, %File.Stat{type: :regular}} <- File.lstat(path) do
      true
    else
      _ -> false
    end
  end

  @doc """
  Validates, encrypts, and stores Playwright `storageState` JSON for `site`,
  marking the site's `auth_profile_status` as `"valid"` (or `"unverified"`).
  """
  @spec put_storage_state(Workspace.t(), Site.t(), String.t() | map(), keyword()) ::
          {:ok, Site.t()} | {:error, term()}
  def put_storage_state(%Workspace{} = ws, %Site{} = site, storage_state, opts \\ []) do
    with {:ok, current_ws} <- writable_workspace(ws),
         true <- site.workspace_id == current_ws.id,
         {:ok, canonical_json} <- validate_storage_state(storage_state),
         {:ok, envelope} <-
           LocalVault.encrypt(canonical_json, aad_context(current_ws.id, site.id), opts),
         :ok <- write_encrypted_file(site.id, envelope, opts) do
      status = Keyword.get(opts, :status, "valid")
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      case site
           |> Site.changeset(%{auth_profile_status: status, auth_checked_at: now})
           |> Repo.update() do
        {:ok, updated} ->
          Workspaces.broadcast(current_ws.id, {:qa_updated, current_ws.id})
          {:ok, updated}

        err ->
          err
      end
    else
      false -> {:error, :workspace_mismatch}
      err -> err
    end
  end

  @doc "Decrypts the stored auth profile into an opaque `%Secret{}`."
  @spec load_storage_state(Workspace.t() | pos_integer(), Site.t(), keyword()) ::
          {:ok, Secret.t()} | {:error, term()}
  def load_storage_state(ws_or_id, %Site{} = site, opts \\ []) do
    ws_id = workspace_id_of(ws_or_id)

    with true <- is_integer(ws_id) and site.workspace_id == ws_id,
         {:ok, path} <- safe_existing_profile_path(site.id, opts),
         {:ok, %File.Stat{type: :regular, size: size}} when size <= @max_storage_state_bytes * 2 <-
           File.lstat(path),
         {:ok, raw} <- File.read(path),
         {:ok, %{"key_id" => key_id, "ciphertext_b64" => ct}}
         when is_binary(key_id) and is_binary(ct) <- Jason.decode(raw) do
      LocalVault.decrypt_secret(key_id, ct, aad_context(ws_id, site.id), opts)
    else
      false -> {:error, :workspace_mismatch}
      {:error, :enoent} -> {:error, :not_found}
      {:ok, %File.Stat{type: :symlink}} -> {:error, :unsafe_path}
      {:ok, %File.Stat{}} -> {:error, :file_too_large}
      {:error, _} = err -> err
      _ -> {:error, :invalid_auth_profile}
    end
  end

  @doc "Deletes the encrypted auth profile file on disk and resets `auth_profile_status` to `none`."
  @spec delete_storage_state(Workspace.t(), Site.t(), keyword()) ::
          {:ok, Site.t()} | {:error, term()}
  def delete_storage_state(%Workspace{} = ws, %Site{} = site, opts \\ []) do
    with {:ok, current_ws} <- writable_workspace(ws),
         true <- site.workspace_id == current_ws.id do
      _ = remove_file_only(site.id, opts)

      case site
           |> Site.changeset(%{auth_profile_status: "none", auth_checked_at: nil})
           |> Repo.update() do
        {:ok, updated} ->
          Workspaces.broadcast(current_ws.id, {:qa_updated, current_ws.id})
          {:ok, updated}

        err ->
          err
      end
    else
      false -> {:error, :workspace_mismatch}
      err -> err
    end
  end

  @doc false
  @spec remove_file_only(pos_integer(), keyword()) :: :ok | {:error, term()}
  def remove_file_only(site_id, opts \\ []) when is_integer(site_id) and site_id > 0 do
    case safe_existing_profile_path(site_id, opts) do
      {:ok, path} ->
        case File.rm(path) do
          :ok -> :ok
          {:error, :enoent} -> :ok
          err -> err
        end

      {:error, :not_found} ->
        :ok

      err ->
        err
    end
  end

  @doc """
  Decrypts a site's auth profile to a private `0600` ephemeral temp file inside a
  `0700` temp dir, passes the path (or `nil` if no auth profile exists) to `fun`,
  and guarantees unlinking the file and directory in `after`.
  """
  @spec with_ephemeral_storage_state(
          Workspace.t() | pos_integer(),
          Site.t(),
          keyword(),
          (String.t() | nil -> term())
        ) :: term()
  def with_ephemeral_storage_state(ws_or_id, %Site{} = site, opts \\ [], fun)
      when is_function(fun, 1) do
    case load_storage_state(ws_or_id, site, opts) do
      {:error, :not_found} ->
        fun.(nil)

      {:error, reason} ->
        {:error, reason}

      {:ok, %Secret{} = secret} ->
        tmp_dir =
          Path.join(
            System.tmp_dir!(),
            "pal_qa_auth_#{site.id}_#{:crypto.strong_rand_bytes(8) |> Base.url_encode64(padding: false)}"
          )

        tmp_file = Path.join(tmp_dir, "storage_state.json")

        try do
          File.mkdir_p!(tmp_dir)
          :ok = File.chmod(tmp_dir, 0o700)
          :ok = File.write(tmp_file, Secret.expose(secret), [:write, :binary, :exclusive])
          :ok = File.chmod(tmp_file, 0o600)
          fun.(tmp_file)
        after
          _ = File.rm(tmp_file)
          _ = File.rm_rf(tmp_dir)
        end
    end
  end

  @doc """
  Performs a non-destructive sign-in freshness check against `site.base_url <> site.health_path`
  and updates `auth_profile_status` + `auth_checked_at`.

  Options:
  - `:probe_fun` — injectable 2-arity `(url, has_auth_profile?) -> {:ok, :valid | :expired | :unverified} | {:error, term()}`
  """
  @spec check_sign_in(Workspace.t(), Site.t(), keyword()) ::
          {:ok, %{site: Site.t(), status: String.t(), detail: String.t()}} | {:error, term()}
  def check_sign_in(%Workspace{} = ws, %Site{} = site, opts \\ []) do
    with {:ok, current_ws} <- writable_workspace(ws),
         true <- site.workspace_id == current_ws.id do
      url = site.base_url <> (site.health_path || "/")

      {status, detail} =
        case load_storage_state(current_ws, site, opts) do
          {:error, :not_found} ->
            {"none", "No saved auth session for this site."}

          {:error, reason} ->
            {"unverified", "Saved auth profile could not be decrypted: #{inspect(reason)}"}

          {:ok, %Secret{} = secret} ->
            probe_result =
              case Keyword.get(opts, :probe_fun) do
                fun when is_function(fun, 2) -> fun.(url, true)
                _ -> default_probe(url, Secret.expose(secret))
              end

            case probe_result do
              {:ok, :valid} ->
                {"valid", "Site responded cleanly and session appears active."}

              {:ok, :expired} ->
                {"expired", "Site redirected to sign-in or returned 401/403."}

              {:ok, :unverified} ->
                {"unverified", "Site reachable; auth status could not be confirmed."}

              {:error, reason} ->
                {"unverified", "Health probe failed: #{inspect(reason)}"}
            end
        end

      now = DateTime.utc_now() |> DateTime.truncate(:second)

      with {:ok, updated} <-
             site
             |> Site.changeset(%{auth_profile_status: status, auth_checked_at: now})
             |> Repo.update() do
        Workspaces.broadcast(current_ws.id, {:qa_updated, current_ws.id})
        {:ok, %{site: updated, status: status, detail: detail}}
      end
    else
      false -> {:error, :workspace_mismatch}
      err -> err
    end
  end

  # --- Private Helpers ----------------------------------------------------

  defp aad_context(workspace_id, site_id) do
    %{
      domain: @aad_domain,
      workspace_id: to_string(workspace_id),
      site_id: to_string(site_id)
    }
  end

  defp writable_workspace(%Workspace{id: id}) do
    case Workspaces.get_workspace(id) do
      nil ->
        {:error, :workspace_not_found}

      %Workspace{} = fresh ->
        if DocBridge.writable?(fresh), do: {:ok, fresh}, else: {:error, :read_only}
    end
  end

  defp workspace_id_of(%Workspace{id: id}), do: id
  defp workspace_id_of(id) when is_integer(id) and id > 0, do: id
  defp workspace_id_of(_), do: nil

  defp validate_storage_state(json) when is_binary(json) do
    cond do
      byte_size(json) == 0 ->
        {:error, :empty_storage_state}

      byte_size(json) > @max_storage_state_bytes ->
        {:error, :storage_state_too_large}

      true ->
        case Jason.decode(json) do
          {:ok, %{} = map} -> validate_storage_state(map)
          _ -> {:error, :invalid_storage_state_json}
        end
    end
  end

  defp validate_storage_state(%{} = map) do
    cookies = Map.get(map, "cookies") || Map.get(map, :cookies)
    origins = Map.get(map, "origins") || Map.get(map, :origins)

    if is_list(cookies) and (is_nil(origins) or is_list(origins)) do
      encoded = Jason.encode!(%{"cookies" => cookies, "origins" => origins || []})

      if byte_size(encoded) <= @max_storage_state_bytes do
        {:ok, encoded}
      else
        {:error, :storage_state_too_large}
      end
    else
      {:error, :invalid_storage_state_shape}
    end
  end

  defp validate_storage_state(_), do: {:error, :invalid_storage_state_shape}

  defp write_encrypted_file(site_id, %{key_id: key_id, ciphertext_b64: ct}, opts) do
    creds_dir = RuntimeConfig.default_credentials_dir(opts)
    vault_dir = Path.join(creds_dir, "vault")
    path = Path.join(vault_dir, "qa-auth-#{site_id}.json")

    with :ok <- refuse_symlink_segment(creds_dir),
         :ok <- ensure_private_dir(creds_dir),
         :ok <- refuse_symlink_segment(vault_dir),
         :ok <- ensure_private_dir(vault_dir),
         :ok <- refuse_symlink_segment(path) do
      payload =
        Jason.encode!(
          %{
            "version" => 1,
            "key_id" => key_id,
            "ciphertext_b64" => ct
          },
          pretty: true
        ) <> "\n"

      tmp = Path.join(vault_dir, ".qa-auth-#{site_id}-#{System.unique_integer([:positive])}.tmp")

      with :ok <- File.write(tmp, payload, [:write, :binary, :exclusive]),
           :ok <- File.chmod(tmp, 0o600),
           :ok <- File.rename(tmp, path) do
        :ok
      else
        err ->
          _ = File.rm(tmp)
          err
      end
    end
  end

  defp safe_existing_profile_path(site_id, opts) do
    creds_dir = RuntimeConfig.default_credentials_dir(opts)
    vault_dir = Path.join(creds_dir, "vault")
    path = Path.join(vault_dir, "qa-auth-#{site_id}.json")

    with :ok <- refuse_symlink_segment(creds_dir),
         :ok <- refuse_symlink_segment(vault_dir),
         :ok <- refuse_symlink_segment(path) do
      case File.lstat(path) do
        {:ok, %File.Stat{type: :regular}} -> {:ok, path}
        {:error, :enoent} -> {:error, :not_found}
        _ -> {:error, :unsafe_path}
      end
    end
  end

  defp ensure_private_dir(dir) do
    with :ok <- File.mkdir_p(dir),
         :ok <- refuse_symlink_segment(dir),
         :ok <- File.chmod(dir, 0o700) do
      :ok
    end
  end

  defp refuse_symlink_segment(path) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :symlink}} -> {:error, :unsafe_path}
      _ -> :ok
    end
  end

  defp default_probe(url, storage_state_json) do
    _ = Application.ensure_all_started(:inets)
    _ = Application.ensure_all_started(:ssl)

    headers =
      case build_matching_cookie_header(url, storage_state_json) do
        nil -> []
        cookie_val -> [{~c"cookie", String.to_charlist(cookie_val)}]
      end

    http_opts =
      [timeout: 5_000, connect_timeout: 5_000, autoredirect: false]
      |> maybe_add_tls_verify(url)

    case :httpc.request(:get, {String.to_charlist(url), headers}, http_opts, []) do
      {:ok, {{_, status, _}, _headers, _body}} when status in 200..299 ->
        {:ok, :valid}

      {:ok, {{_, status, _}, _headers, _body}} when status in [401, 403] ->
        {:ok, :expired}

      {:ok, {{_, status, _}, headers, _body}} when status in 300..399 ->
        location =
          Enum.find_value(headers, "", fn {k, v} ->
            if String.downcase(to_string(k)) == "location", do: String.downcase(to_string(v))
          end)

        if String.contains?(location, ["login", "sign_in", "signin", "auth"]),
          do: {:ok, :expired},
          else: {:ok, :unverified}

      {:ok, _} ->
        {:ok, :unverified}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp maybe_add_tls_verify(opts, "https://" <> _ = url) do
    host =
      case URI.parse(url) do
        %URI{host: h} when is_binary(h) -> String.to_charlist(h)
        _ -> ~c""
      end

    ssl_opts = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      depth: 3,
      server_name_indication: host,
      customize_hostname_check: [
        match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
      ]
    ]

    Keyword.put(opts, :ssl, ssl_opts)
  end

  defp maybe_add_tls_verify(opts, _url), do: opts

  defp build_matching_cookie_header(url, storage_state_json) do
    with %URI{scheme: scheme, host: host, path: path} when is_binary(host) <- URI.parse(url),
         {:ok, %{"cookies" => cookies}} when is_list(cookies) <- Jason.decode(storage_state_json) do
      req_host = String.downcase(host)
      req_path = if is_binary(path) and path != "", do: path, else: "/"
      https? = scheme == "https"
      now_unix = System.system_time(:second)

      pairs =
        cookies
        |> Enum.filter(fn c -> cookie_matches?(c, req_host, req_path, https?, now_unix) end)
        |> Enum.map(fn %{"name" => name, "value" => value} -> "#{name}=#{value}" end)

      if pairs == [], do: nil, else: Enum.join(pairs, "; ")
    else
      _ -> nil
    end
  end

  defp cookie_matches?(%{"name" => name, "value" => value} = c, req_host, req_path, https?, now)
       when is_binary(name) and name != "" and is_binary(value) do
    domain = c["domain"] |> to_string() |> String.downcase() |> String.trim()
    path = c["path"] || "/"
    secure? = c["secure"] == true
    expires = c["expires"]

    domain_ok? =
      cond do
        domain == "" ->
          false

        String.starts_with?(domain, ".") ->
          bare = String.trim_leading(domain, ".")
          req_host == bare or String.ends_with?(req_host, domain)

        true ->
          req_host == domain
      end

    path_ok? = is_binary(path) and String.starts_with?(req_path, path)
    secure_ok? = not secure? or https?
    expiry_ok? = is_nil(expires) or expires == -1 or (is_number(expires) and expires > now)

    domain_ok? and path_ok? and secure_ok? and expiry_ok?
  end

  defp cookie_matches?(_, _, _, _, _), do: false
end
