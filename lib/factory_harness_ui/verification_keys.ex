defmodule FactoryHarnessUi.VerificationKeys do
  @moduledoc """
  Manages the host-side Ed25519 keypair used to sign and verify local
  verification execution receipts outside any coding-agent checkout.

  Keys are stored under `<state_dir>/verification-keys/` (`0700` dir,
  `private.pem` `0600`, `public.pem` `0644`).
  """

  alias FactoryHarnessUi.{LocalEnv, RuntimeConfig}

  @doc """
  Returns the host-side directory for Ed25519 verification signing keys.

  Defaults to `<credentials_dir>/verification-keys` (Tier-2 private key storage,
  decoupled from disposable `<state_dir>`). Respects explicit `:state_dir` or
  `:credentials_dir` options when supplied.
  """
  @spec keys_dir(keyword()) :: String.t()
  def keys_dir(opts \\ []) do
    cond do
      dir = Keyword.get(opts, :credentials_dir) ->
        Path.join(Path.expand(dir), "verification-keys")

      dir = Keyword.get(opts, :state_dir) ->
        Path.join(Path.expand(dir), "verification-keys")

      true ->
        Path.join(RuntimeConfig.default_credentials_dir(opts), "verification-keys")
    end
  end

  @doc """
  Ensures an Ed25519 signing keypair exists on disk and returns
  `{:ok, %{private_key: private_pem_path, public_key: public_pem_path}}`.

  Migrates an existing keypair from legacy `<state_dir>/verification-keys`
  automatically when moving to Tier-2 `<credentials_dir>/verification-keys`.
  Generates the keypair once via `verification-plan keygen --out-dir <dir> --json`
  when available, falling back to Erlang `:crypto` / `:public_key`.
  """
  @spec ensure_keypair(keyword()) ::
          {:ok, %{private_key: String.t(), public_key: String.t()}} | {:error, term()}
  def ensure_keypair(opts \\ []) do
    dir = keys_dir(opts)
    priv_path = Path.join(dir, "private.pem")
    pub_path = Path.join(dir, "public.pem")

    with :ok <- File.mkdir_p(dir),
         :ok <- chmod_safe(dir, 0o700) do
      cond do
        valid_pem_file?(priv_path) and valid_pem_file?(pub_path) ->
          _ = chmod_safe(priv_path, 0o600)
          _ = chmod_safe(pub_path, 0o644)
          {:ok, %{private_key: priv_path, public_key: pub_path}}

        migrated = maybe_migrate_legacy_keypair(dir, priv_path, pub_path, opts) ->
          {:ok, migrated}

        true ->
          generate_keypair(dir, priv_path, pub_path, opts)
      end
    end
  end

  defp maybe_migrate_legacy_keypair(dir, priv_path, pub_path, opts) do
    if Keyword.has_key?(opts, :state_dir) do
      nil
    else
      legacy_state =
        Application.get_env(:factory_harness_ui, :state_dir) ||
          RuntimeConfig.default_state_dir(opts)

      legacy_dir = Path.join(Path.expand(legacy_state), "verification-keys")
      legacy_priv = Path.join(legacy_dir, "private.pem")
      legacy_pub = Path.join(legacy_dir, "public.pem")

      if legacy_dir != dir and valid_pem_file?(legacy_priv) and valid_pem_file?(legacy_pub) do
        with {:ok, priv} <- File.read(legacy_priv),
             {:ok, pub} <- File.read(legacy_pub),
             :ok <- RuntimeConfig.atomic_write_private!(priv_path, priv),
             :ok <- File.write(pub_path, pub) do
          _ = chmod_safe(pub_path, 0o644)
          %{private_key: priv_path, public_key: pub_path}
        else
          _ -> nil
        end
      else
        nil
      end
    end
  end

  defp generate_keypair(dir, priv_path, pub_path, opts) do
    case generate_via_cli(dir, priv_path, pub_path, opts) do
      {:ok, _} = ok ->
        ok

      {:error, _} ->
        generate_via_crypto(priv_path, pub_path)
    end
  end

  defp generate_via_cli(dir, priv_path, pub_path, opts) do
    cmd_fun = Keyword.get(opts, :cmd_fun, &default_cmd/3)

    with {:ok, cli} <- LocalEnv.verification_plan_cli(opts),
         {_out, 0} <-
           cmd_fun.(cli.exec, cli.prefix_args ++ ["keygen", "--out-dir", dir, "--json"],
             stderr_to_stdout: true
           ),
         true <- valid_pem_file?(priv_path) and valid_pem_file?(pub_path) do
      _ = chmod_safe(priv_path, 0o600)
      _ = chmod_safe(pub_path, 0o644)
      {:ok, %{private_key: priv_path, public_key: pub_path}}
    else
      _ -> {:error, :cli_keygen_failed}
    end
  end

  defp generate_via_crypto(priv_path, pub_path) do
    {pub_raw, priv_raw} = :crypto.generate_key(:eddsa, :ed25519)

    # RFC 8410 Ed25519 OID 1.3.101.112 -> DER 06 03 2B 65 70
    # SubjectPublicKeyInfo DER: SEQUENCE { SEQUENCE { OID }, BIT STRING (0 unused bits || pub_raw) }
    spki_der =
      <<0x30, 0x2A, 0x30, 0x05, 0x06, 0x03, 0x2B, 0x65, 0x70, 0x03, 0x21, 0x00>> <> pub_raw

    # PKCS#8 PrivateKeyInfo DER: SEQUENCE { INTEGER 0, SEQUENCE { OID }, OCTET STRING { OCTET STRING priv_raw } }
    pkcs8_der =
      <<0x30, 0x2E, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2B, 0x65, 0x70, 0x04, 0x22, 0x04,
        0x20>> <> priv_raw

    pub_pem = :public_key.pem_encode([{:SubjectPublicKeyInfo, spki_der, :not_encrypted}])
    priv_pem = :public_key.pem_encode([{:PrivateKeyInfo, pkcs8_der, :not_encrypted}])

    with :ok <- File.write(priv_path, priv_pem),
         :ok <- chmod_safe(priv_path, 0o600),
         :ok <- File.write(pub_path, pub_pem),
         :ok <- chmod_safe(pub_path, 0o644) do
      {:ok, %{private_key: priv_path, public_key: pub_path}}
    end
  end

  defp valid_pem_file?(path) do
    case File.read(path) do
      {:ok, content} -> String.contains?(content, "-----BEGIN ")
      _ -> false
    end
  end

  defp chmod_safe(path, mode) do
    case File.chmod(path, mode) do
      :ok -> :ok
      {:error, _} -> :ok
    end
  end

  defp default_cmd(exec, args, opts) do
    System.cmd(exec, args, opts)
  rescue
    _ -> {"", 1}
  end
end
