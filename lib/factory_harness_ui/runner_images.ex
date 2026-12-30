defmodule FactoryHarnessUi.RunnerImages do
  @moduledoc "Builds and uploads an OCI image through a PathGuided upload grant."

  alias FactoryHarnessUi.{CloudAuth, SpecFiles}
  alias FactoryHarnessUi.Sync.Id

  @chunk_bytes 256 * 1024
  @build_timeout 10 * 60 * 1000
  @upload_timeout 15 * 60 * 1000

  def list(org_id) do
    with {:ok, %{token: token}} <- access(org_id),
         {:ok, body} <- CloudAuth.request(:get, image_path(org_id), token),
         %{"images" => images} when is_list(images) <- body do
      {:ok, images}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_registry_response}
    end
  end

  def publish(org_id, repo, opts \\ []) do
    configured = Keyword.get(opts, :podman, System.find_executable("podman"))

    with {:ok, access} <- access(org_id),
         true <- Keyword.get(opts, :user_id, access.user_id) == access.user_id,
         podman when is_binary(podman) <- configured,
         {:ok, recipe} <- containerfile(repo) do
      build_and_upload(org_id, access.user_id, Path.expand(repo), recipe, podman, opts)
    else
      nil -> {:error, :podman_missing}
      false -> {:error, :organization_unavailable}
      error -> error
    end
  end

  defp build_and_upload(org_id, user_id, repo, recipe, podman, opts) do
    id = Id.generate()
    tag = "localhost/pathguided-#{id}:upload"

    scratch =
      Keyword.get(opts, :scratch_root, Path.join(SpecFiles.state_dir(), "runner-image-builds"))

    directory = Path.join(scratch, id)
    archive = Path.join(directory, "image.tar")
    run = Keyword.get(opts, :run, &run_podman/3)

    with :ok <- File.mkdir_p(scratch),
         :ok <- File.mkdir(directory) do
      try do
        with :ok <- File.chmod(directory, 0o700),
             :ok <-
               run.(
                 podman,
                 [
                   "build",
                   "--platform",
                   "linux/amd64",
                   "--file",
                   recipe,
                   "--tag",
                   tag,
                   "--",
                   repo
                 ],
                 @build_timeout
               ),
             :ok <-
               run.(
                 podman,
                 ["save", "--format", "oci-archive", "--output", archive, tag],
                 @build_timeout
               ),
             {:ok, %{size: size, type: :regular}} <- File.lstat(archive),
             {:ok, sha256} <- hash_file(archive) do
          upload(
            org_id,
            user_id,
            archive,
            %{name: image_name(repo), byte_size: size, sha256: sha256},
            opts
          )
        else
          {:error, :podman_failed} -> {:error, :build_failed}
          {:error, :timeout} -> {:error, :build_timeout}
          {:error, _} = error -> error
          _ -> {:error, :archive_unavailable}
        end
      after
        run.(podman, ["image", "rm", "--no-prune", tag], 10_000)
        File.rm_rf(directory)
      end
    else
      _ -> {:error, :archive_unavailable}
    end
  end

  defp upload(org_id, user_id, path, attrs, opts) do
    put_file = Keyword.get(opts, :put_file, &upload_file/3)

    with {:ok, grant} <- request_as(org_id, user_id, "/upload", attrs),
         %{"image_id" => id, "upload_url" => url, "headers" => headers} <- grant,
         {:ok, ^id} <- Ecto.UUID.cast(id),
         true <- safe_upload?(url, headers, attrs) do
      # Reconcile a lost PUT response by asking Restory whether the object arrived.
      case put_file.(url, headers, path) do
        :ok ->
          request_as(org_id, user_id, "/#{id}/complete", %{})

        {:error, :offline} ->
          case request_as(org_id, user_id, "/#{id}/complete", %{}) do
            {:ok, _} = accepted -> accepted
            _ -> {:error, :upload_unavailable}
          end

        error ->
          error
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_upload_grant}
    end
  end

  defp request_as(org_id, user_id, suffix, body) do
    case access(org_id) do
      {:ok, %{user_id: ^user_id, token: token}} ->
        CloudAuth.request(:post, image_path(org_id) <> suffix, token, body)

      _ ->
        {:error, :organization_unavailable}
    end
  end

  defp image_path(org_id), do: "/api/v1/desktop/orgs/#{org_id}/runner-images"

  defp access(org_id) when is_binary(org_id) do
    with {:ok, ^org_id} <- Ecto.UUID.cast(org_id),
         %{"user" => %{"id" => user}, "orgs" => orgs} <- CloudAuth.account(),
         true <- Enum.any?(orgs, &(&1["id"] == org_id and &1["runner_images_enabled"] == true)),
         {:ok, %{user_id: ^user} = access} <- CloudAuth.access() do
      {:ok, access}
    else
      _ -> {:error, :organization_unavailable}
    end
  end

  defp access(_), do: {:error, :organization_unavailable}

  defp containerfile(repo) when is_binary(repo) do
    repo = Path.expand(repo)

    case Enum.find(["Containerfile", "Dockerfile"], fn name ->
           match?({:ok, %{type: :regular}}, File.lstat(Path.join(repo, name)))
         end) do
      nil -> {:error, :containerfile_missing}
      name -> {:ok, Path.join(repo, name)}
    end
  end

  defp containerfile(_), do: {:error, :containerfile_missing}

  defp image_name(repo) do
    normalized =
      repo
      |> Path.basename()
      |> String.replace(~r/[^a-zA-Z0-9. _-]/, "-")
      |> String.trim_leading("-")
      |> String.trim_leading(".")
      |> String.trim_leading("_")
      |> String.trim()
      |> String.slice(0, 80)

    if Regex.match?(~r/\A[a-zA-Z0-9]/, normalized), do: normalized, else: "Runner image"
  end

  defp hash_file(path) do
    digest =
      path
      |> File.stream!(@chunk_bytes)
      |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
      |> :crypto.hash_final()
      |> Base.encode16(case: :lower)

    {:ok, digest}
  rescue
    File.Error -> {:error, :archive_unavailable}
  end

  defp safe_upload?(url, headers, attrs) when is_binary(url) and is_map(headers) do
    uri_valid? =
      case URI.new(url) do
        {:ok, %URI{scheme: "https", host: host, userinfo: nil, fragment: nil}}
        when is_binary(host) ->
          # The grant addresses private staging storage. Fly transport is server-side.
          host = host |> String.downcase() |> String.trim_trailing(".")

          host not in ["fly.io", "machines.dev"] and
            not String.ends_with?(host, [".fly.io", ".machines.dev"])

        {:ok, %URI{scheme: "http", host: "127.0.0.1", userinfo: nil, fragment: nil}} ->
          match?(%URI{scheme: "http", host: "127.0.0.1"}, URI.parse(CloudAuth.base_url()))

        _ ->
          false
      end

    uri_valid? and
      headers == %{
        "content-length" => Integer.to_string(attrs.byte_size),
        "content-type" => "application/octet-stream",
        "if-none-match" => "*",
        "x-amz-meta-sha256" => attrs.sha256
      }
  end

  defp safe_upload?(_, _, _), do: false

  @doc false
  def upload_file(url, headers, path) do
    with {:ok, file} <- File.open(path, [:read, :binary]) do
      try do
        stream_file(url, Map.delete(headers, "content-type"), file)
      after
        File.close(file)
      end
    else
      _ -> {:error, :archive_unavailable}
    end
  end

  defp stream_file(url, headers, file) do
    headers =
      Enum.map(headers, fn {key, value} ->
        {String.to_charlist(key), String.to_charlist(value)}
      end)

    body =
      {fn device ->
         case IO.binread(device, @chunk_bytes) do
           bytes when is_binary(bytes) -> {:ok, bytes, device}
           :eof -> :eof
           {:error, reason} -> raise File.Error, reason: reason, action: "read OCI archive"
         end
       end, file}

    tls = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    case :httpc.request(
           :put,
           {String.to_charlist(url), headers, ~c"application/octet-stream", body},
           [ssl: tls, timeout: @upload_timeout, connect_timeout: 5_000, autoredirect: false],
           body_format: :binary
         ) do
      {:ok, {{_, status, _}, _, _}} when status in [200, 201, 204, 412] -> :ok
      {:ok, _} -> {:error, :upload_unavailable}
      {:error, _} -> {:error, :offline}
    end
  end

  defp run_podman(executable, args, timeout) do
    port =
      Port.open({:spawn_executable, executable}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        {:args, args}
      ])

    await_exit(port, System.monotonic_time(:millisecond) + timeout)
  rescue
    _ in [ArgumentError, ErlangError] -> {:error, :podman_failed}
  end

  defp await_exit(port, deadline) do
    receive do
      {^port, {:data, _}} -> await_exit(port, deadline)
      {^port, {:exit_status, 0}} -> :ok
      {^port, {:exit_status, _}} -> {:error, :podman_failed}
    after
      max(0, deadline - System.monotonic_time(:millisecond)) ->
        Port.close(port)
        {:error, :timeout}
    end
  end
end
