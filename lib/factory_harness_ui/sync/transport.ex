defmodule FactoryHarnessUi.Sync.Transport do
  @moduledoc false

  alias FactoryHarnessUi.CloudAuth
  alias FactoryHarnessUi.Sync.Crypto

  def request(workspace, method, suffix, body \\ nil) do
    with %{user: %{"id" => user_id}} when user_id == workspace.cloud_user_id <-
           CloudAuth.identity(),
         {:ok, %{user_id: ^user_id} = access} <- CloudAuth.access() do
      CloudAuth.request(
        method,
        "/api/v1/workspaces/#{workspace.cloud_workspace_id}/sync" <> suffix,
        access.token,
        body
      )
    else
      nil -> {:error, :signed_out}
      %{} -> {:error, :signed_out}
      {:ok, _} -> {:error, :signed_out}
      error -> error
    end
  end

  def key(workspace, epoch \\ nil) do
    suffix = if epoch, do: "/key?epoch=#{epoch}", else: "/key"

    with {:ok, %{"key" => encoded, "epoch" => epoch, "active_epoch" => active}} <-
           request(workspace, :get, suffix),
         {:ok, <<_::256>> = key} <- Base.decode64(encoded) do
      {:ok, key, epoch, active}
    else
      :error -> {:error, :invalid_key}
      error -> error
    end
  end

  def prefix(workspace), do: "sync/v1/workspaces/#{workspace.cloud_workspace_id}/"

  def upload(workspace, object_key, cipher, epoch) do
    attrs = %{
      object_key: object_key,
      byte_size: byte_size(cipher),
      sha256: Crypto.sha256(cipher),
      key_epoch: epoch
    }

    with {:ok, grant} <- request(workspace, :post, "/upload-url", attrs),
         :ok <- put(grant, object_key, cipher) do
      request(workspace, :post, "/segments", %{object_key: object_key})
    end
  end

  def download(workspace, %{
        "get_url" => url,
        "object_key" => key,
        "byte_size" => size,
        "sha256" => sha,
        "key_epoch" => epoch
      }) do
    with true <- String.starts_with?(key, prefix(workspace)) and valid_url?(url),
         {:ok, 200, cipher} <- CloudAuth.http(:get, url, []),
         true <- byte_size(cipher) == size and Crypto.sha256(cipher) == sha,
         {:ok, key_bytes, ^epoch, _active} <- key(workspace, epoch) do
      Crypto.decrypt(cipher, key_bytes, workspace.cloud_workspace_id, key, epoch)
    else
      _ -> {:error, :invalid_download}
    end
  end

  def download(_, _), do: {:error, :invalid_download}

  defp put(%{"committed" => true, "object_key" => key}, key, _cipher), do: :ok

  defp put(%{"put_url" => url, "object_key" => key, "headers" => headers}, key, cipher) do
    if valid_url?(url) do
      case CloudAuth.http(:put, url, Map.to_list(headers), cipher) do
        {:ok, status, _} when status in [200, 201, 204, 412] -> :ok
        _ -> {:error, :upload_unavailable}
      end
    else
      {:error, :invalid_upload_url}
    end
  end

  defp put(_, _, _), do: {:error, :invalid_upload_grant}

  defp valid_url?(url) when is_binary(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: "https", host: host, userinfo: nil}} when is_binary(host) -> true
      {:ok, %URI{scheme: "http", host: "127.0.0.1", userinfo: nil}} -> true
      _ -> false
    end
  end

  defp valid_url?(_), do: false
end
