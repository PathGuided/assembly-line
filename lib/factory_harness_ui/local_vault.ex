defmodule FactoryHarnessUi.LocalVault do
  @moduledoc """
  Authenticated local encryption vault for Tier-2 workspace secrets.

  Follows the same cryptographic envelope and domain-separated AAD design as
  `RestoryBackend.CredentialVault`:
  - AES-256-GCM with 12-byte CSPRNG IV and 16-byte authentication tag.
  - Versioned binary envelope: `<<1::8, iv::binary-size(12), tag::binary-size(16), ciphertext::binary>>`.
  - Canonical length-prefixed AAD (`"assembly_line:local_vault:v1"` + domain + sorted attributes)
    binding every ciphertext to its exact workspace and secret name.
  - Master wrapping key ring stored strictly in Tier-2 `<credentials_dir>/vault.key`
    (`0700` dir, `0600` regular non-symlink file), never in SQLite or logs.
  """

  alias FactoryHarnessUi.{RuntimeConfig, Secret}

  @envelope_version 1
  @iv_bytes 12
  @tag_bytes 16
  @key_bytes 32
  @aad_prefix "assembly_line:local_vault:v1"
  @default_key_id "local_v1"

  @type context :: %{required(:domain) => binary(), optional(atom()) => binary()}
  @type encrypted_envelope :: %{key_id: String.t(), ciphertext_b64: String.t()}

  @doc "Encodes a context map into canonical length-prefixed AAD bytes."
  @spec encode_aad(term()) :: {:ok, binary()} | {:error, :invalid_context}
  def encode_aad(context) when is_map(context) and not is_struct(context) do
    with {:ok, domain} <- fetch_domain(context),
         {:ok, sorted_attrs} <- extract_sorted_attributes(context) do
      encoded_attrs =
        Enum.map(sorted_attrs, fn {key_bytes, val_bytes} ->
          <<byte_size(key_bytes)::unsigned-big-32, key_bytes::binary,
            byte_size(val_bytes)::unsigned-big-32, val_bytes::binary>>
        end)

      aad =
        IO.iodata_to_binary([
          @aad_prefix,
          <<byte_size(domain)::unsigned-big-32, domain::binary>>,
          encoded_attrs
        ])

      {:ok, aad}
    else
      _ -> {:error, :invalid_context}
    end
  end

  def encode_aad(_), do: {:error, :invalid_context}

  @doc "Encrypts a plaintext binary or `%Secret{}` bound to `context`."
  @spec encrypt(Secret.t() | binary(), context(), keyword()) ::
          {:ok, encrypted_envelope()} | {:error, term()}
  def encrypt(plaintext, context, opts \\ [])

  def encrypt(%Secret{} = secret, context, opts), do: encrypt(Secret.expose(secret), context, opts)

  def encrypt(plaintext, context, opts) when is_binary(plaintext) do
    with {:ok, aad} <- encode_aad(context),
         {:ok, %{primary_key_id: key_id, keys: keys}} <- load_or_create_key_ring(opts),
         {:ok, key} <- Map.fetch(keys, key_id) do
      iv = :crypto.strong_rand_bytes(@iv_bytes)

      {ciphertext, tag} =
        :crypto.crypto_one_time_aead(:aes_256_gcm, key, iv, plaintext, aad, @tag_bytes, true)

      envelope =
        <<@envelope_version::8, iv::binary-size(@iv_bytes), tag::binary-size(@tag_bytes),
          ciphertext::binary>>

      {:ok, %{key_id: key_id, ciphertext_b64: Base.encode64(envelope)}}
    else
      {:error, _} = err -> err
      _ -> {:error, :encryption_failed}
    end
  rescue
    _ -> {:error, :encryption_failed}
  end

  @doc "Authenticates and decrypts an envelope bound to `context`, returning an opaque `%Secret{}`."
  @spec decrypt_secret(String.t(), String.t(), context(), keyword()) ::
          {:ok, Secret.t()} | {:error, term()}
  def decrypt_secret(key_id, ciphertext_b64, context, opts \\ []) do
    with {:ok, plaintext} <- decrypt(key_id, ciphertext_b64, context, opts),
         {:ok, secret} <- Secret.new(plaintext) do
      {:ok, secret}
    else
      {:error, _} = err -> err
      _ -> {:error, :decryption_failed}
    end
  end

  @doc "Authenticates and decrypts a Base64-encoded envelope bound to `context`."
  @spec decrypt(String.t(), String.t(), context(), keyword()) ::
          {:ok, binary()} | {:error, term()}
  def decrypt(key_id, ciphertext_b64, context, opts \\ [])
      when is_binary(key_id) and is_binary(ciphertext_b64) do
    with {:ok, aad} <- encode_aad(context),
         {:ok, %{keys: keys}} <- load_key_ring(opts),
         {:ok, key} <- Map.fetch(keys, key_id),
         {:ok, envelope} <- Base.decode64(ciphertext_b64),
         {:ok, {iv, tag, ciphertext}} <- decode_envelope(envelope) do
      case :crypto.crypto_one_time_aead(:aes_256_gcm, key, iv, ciphertext, aad, tag, false) do
        plaintext when is_binary(plaintext) -> {:ok, plaintext}
        :error -> {:error, :decryption_failed}
      end
    else
      {:error, :invalid_context} -> {:error, :invalid_context}
      _ -> {:error, :decryption_failed}
    end
  rescue
    _ -> {:error, :decryption_failed}
  end

  @doc "Path to the host master wrapping key ring under `<credentials_dir>`."
  @spec key_ring_path(keyword()) :: String.t()
  def key_ring_path(opts \\ []) do
    case Keyword.get(opts, :vault_key_path) do
      path when is_binary(path) and path != "" ->
        Path.expand(path)

      _ ->
        Path.join(RuntimeConfig.default_credentials_dir(opts), "vault.key")
    end
  end

  # --- Key ring management ---

  defp load_or_create_key_ring(opts) do
    case load_key_ring(opts) do
      {:ok, ring} ->
        {:ok, ring}

      {:error, :not_found} ->
        key_bytes = :crypto.strong_rand_bytes(@key_bytes)
        ring_json = %{
          "version" => 1,
          "primary_key_id" => @default_key_id,
          "keys" => %{@default_key_id => Base.encode64(key_bytes)}
        }

        path = key_ring_path(opts)
        RuntimeConfig.atomic_write_private!(path, Jason.encode!(ring_json, pretty: true) <> "\n")
        {:ok, %{primary_key_id: @default_key_id, keys: %{@default_key_id => key_bytes}}}

      {:error, _} = err ->
        err
    end
  end

  defp load_key_ring(opts) do
    case Keyword.get(opts, :key_ring) do
      %{primary_key_id: id, keys: keys} = ring when is_binary(id) and is_map(keys) ->
        {:ok, ring}

      _ ->
        path = key_ring_path(opts)

        case File.lstat(path) do
          {:ok, %File.Stat{type: :regular}} ->
            parse_key_ring_file(path)

          {:ok, %File.Stat{type: :symlink}} ->
            {:error, :unsafe_vault_key_path}

          {:error, :enoent} ->
            {:error, :not_found}

          {:error, _} ->
            {:error, :vault_key_unreadable}
        end
    end
  end

  defp parse_key_ring_file(path) do
    with {:ok, raw} <- File.read(path),
         {:ok, %{"primary_key_id" => primary_id, "keys" => raw_keys}}
         when is_binary(primary_id) and is_map(raw_keys) <- Jason.decode(raw),
         {:ok, keys} <- decode_keys(raw_keys),
         true <- Map.has_key?(keys, primary_id) do
      {:ok, %{primary_key_id: primary_id, keys: keys}}
    else
      _ -> {:error, :invalid_vault_key_ring}
    end
  end

  defp decode_keys(raw_keys) do
    Enum.reduce_while(raw_keys, {:ok, %{}}, fn {id, b64}, {:ok, acc} ->
      with true <- is_binary(id) and id != "" and is_binary(b64),
           {:ok, bytes} <- Base.decode64(b64),
           true <- byte_size(bytes) == @key_bytes do
        {:cont, {:ok, Map.put(acc, id, bytes)}}
      else
        _ -> {:halt, :error}
      end
    end)
  end

  defp decode_envelope(
         <<@envelope_version::8, iv::binary-size(@iv_bytes), tag::binary-size(@tag_bytes),
           ciphertext::binary>>
       ) do
    {:ok, {iv, tag, ciphertext}}
  end

  defp decode_envelope(_), do: {:error, :invalid_envelope}

  defp fetch_domain(context) do
    case Map.fetch(context, :domain) do
      {:ok, domain} when is_binary(domain) and byte_size(domain) > 0 -> {:ok, domain}
      _ -> :error
    end
  end

  defp extract_sorted_attributes(context) do
    context
    |> Map.delete(:domain)
    |> Enum.reduce_while({:ok, []}, fn
      {key, value}, {:ok, acc} when is_atom(key) and not is_nil(key) and is_binary(value) ->
        {:cont, {:ok, [{Atom.to_string(key), value} | acc]}}

      _, _ ->
        {:halt, :error}
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.sort_by(list, fn {k, _} -> k end)}
      :error -> :error
    end
  end
end
