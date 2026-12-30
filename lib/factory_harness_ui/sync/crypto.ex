defmodule FactoryHarnessUi.Sync.Crypto do
  @moduledoc false

  @max_plaintext 16 * 1024 * 1024

  def encrypt(plaintext, key, workspace_id, resource, epoch) do
    nonce = :crypto.strong_rand_bytes(12)

    {ciphertext, tag} =
      :crypto.crypto_one_time_aead(
        :aes_256_gcm,
        key,
        nonce,
        plaintext,
        aad(workspace_id, resource, epoch),
        16,
        true
      )

    <<epoch::unsigned-big-32, nonce::binary, tag::binary, ciphertext::binary>>
  end

  def decrypt(
        <<epoch::unsigned-big-32, nonce::binary-size(12), tag::binary-size(16),
          ciphertext::binary>>,
        key,
        workspace_id,
        resource,
        epoch
      ) do
    case :crypto.crypto_one_time_aead(
           :aes_256_gcm,
           key,
           nonce,
           ciphertext,
           aad(workspace_id, resource, epoch),
           tag,
           false
         ) do
      :error -> {:error, :invalid_ciphertext}
      data -> {:ok, data}
    end
  end

  def decrypt(_, _, _, _, _), do: {:error, :invalid_ciphertext}

  def sha256(bytes), do: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
  def compress(bytes), do: :zlib.compress(bytes)

  def decompress(bytes, maximum \\ @max_plaintext) do
    z = :zlib.open()

    try do
      :ok = :zlib.inflateInit(z)
      inflate(z, bytes, [], maximum)
    catch
      :error, _ -> {:error, :invalid_compressed_data}
    after
      :zlib.close(z)
    end
  end

  defp inflate(z, bytes, acc, remaining) do
    {status, chunks} = :zlib.safeInflate(z, bytes)
    size = IO.iodata_length(chunks)

    cond do
      size > remaining -> {:error, :compressed_data_too_large}
      status == :finished -> {:ok, [acc, chunks] |> IO.iodata_to_binary()}
      size == 0 and bytes == <<>> -> {:error, :invalid_compressed_data}
      true -> inflate(z, <<>>, [acc, chunks], remaining - size)
    end
  end

  defp aad(workspace_id, resource, epoch), do: "#{workspace_id}:#{resource}:#{epoch}"
end
