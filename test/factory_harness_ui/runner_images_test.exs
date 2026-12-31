defmodule FactoryHarnessUi.RunnerImagesTest do
  use ExUnit.Case, async: false

  alias FactoryHarnessUi.{CloudAuth, RunnerImages}
  alias FactoryHarnessUi.Sync.Id

  defmodule StagingPlug do
    import Plug.Conn
    def init(opts), do: opts

    def call(conn, owner: owner) do
      {:ok, bytes, conn} = read_body(conn)
      send(owner, {:staged, conn.method, conn.req_headers, bytes})
      send_resp(conn, 201, "")
    end
  end

  test "signed-out users cannot start a runner image build" do
    previous = :sys.get_state(CloudAuth)
    :sys.replace_state(CloudAuth, &%{&1 | saved: nil, access: nil})
    on_exit(fn -> :sys.replace_state(CloudAuth, fn _ -> previous end) end)

    assert {:error, :organization_unavailable} =
             RunnerImages.publish(Id.generate(), ".",
               podman: "podman-test",
               run: fn _, _, _ ->
                 flunk("started a Podman build without a PathGuided account")
               end
             )
  end

  @tag :tmp_dir
  test "streams the archive with the granted content length and conditional header", %{
    tmp_dir: tmp
  } do
    {:ok, server} =
      start_supervised({Bandit, plug: {StagingPlug, owner: self()}, port: 0, ip: {127, 0, 0, 1}})

    {:ok, {{127, 0, 0, 1}, port}} = ThousandIsland.listener_info(server)

    archive = Path.join(tmp, "test.oci.tar")
    bytes = :binary.copy(<<"0123456789abcdef">>, 40_000)
    File.write!(archive, bytes)
    sha256 = :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

    headers = %{
      "content-type" => "application/octet-stream",
      "content-length" => Integer.to_string(byte_size(bytes)),
      "if-none-match" => "*",
      "x-amz-meta-sha256" => sha256
    }

    assert :ok = RunnerImages.upload_file("http://127.0.0.1:#{port}/archive", headers, archive)
    assert_receive {:staged, "PUT", received, ^bytes}
    for {key, value} <- headers, do: assert({key, value} in received)
    refute Enum.any?(received, fn {k, _} -> k in ["authorization", "transfer-encoding"] end)
  end

  @tag :tmp_dir
  test "a registered user builds with Podman, writes to staging, and completes via Restory", %{
    tmp_dir: tmp
  } do
    org = Id.generate()
    id = Id.generate()
    url = "https://staging.example/archive"
    archive = "fixture OCI file"
    hash = :crypto.hash(:sha256, archive) |> Base.encode16(case: :lower)
    parent = self()
    File.write!(Path.join(tmp, "Containerfile"), "FROM scratch\n")

    configured = Application.get_env(:factory_harness_ui, :cloud_http)

    Application.put_env(:factory_harness_ui, :cloud_http, fn method, target, headers, payload ->
      send(parent, {:restory, method, target, headers, Jason.decode!(payload)})

      if String.ends_with?(target, "/upload") do
        {:ok, 201,
         Jason.encode!(%{
           image_id: id,
           upload_url: url,
           headers: %{
             "content-type" => "application/octet-stream",
             "content-length" => Integer.to_string(byte_size(archive)),
             "if-none-match" => "*",
             "x-amz-meta-sha256" => hash
           }
         })}
      else
        {:ok, 202, Jason.encode!(%{id: id, state: "queued"})}
      end
    end)

    sign_in(org)

    on_exit(fn ->
      if configured,
        do: Application.put_env(:factory_harness_ui, :cloud_http, configured),
        else: Application.delete_env(:factory_harness_ui, :cloud_http)
    end)

    run = fn "podman-test", args, _ ->
      send(parent, {:podman, args})

      case args do
        ["save", "--format", "oci-archive", "--output", path, _] -> File.write!(path, archive)
        _ -> :ok
      end
    end

    put = fn ^url, headers, path ->
      assert File.read!(path) == archive
      refute Map.has_key?(headers, "authorization")
      send(parent, :uploaded_archive)
      :ok
    end

    assert {:ok, %{"state" => "queued", "id" => ^id}} =
             RunnerImages.publish(org, tmp,
               scratch_root: tmp,
               podman: "podman-test",
               run: run,
               put_file: put
             )

    assert_receive {:podman, ["build", "--platform", "linux/amd64" | _]}

    assert_receive {:restory, :post, target, [{"authorization", "Bearer desktop-only"}],
                    %{"sha256" => ^hash}}

    assert String.ends_with?(target, "/api/v1/desktop/orgs/#{org}/runner-images/upload")
    assert_receive :uploaded_archive
    assert_receive {:restory, :post, complete, _, %{}}
    assert String.ends_with?(complete, "/#{id}/complete")
    assert File.ls!(tmp) == ["Containerfile"]
  end

  # mix test --only workspace_publish test/factory_harness_ui/runner_images_test.exs
  @tag :workspace_publish
  @tag :tmp_dir
  test "workspace publication pins the user and builds the reviewed version in an empty context",
       %{tmp_dir: tmp} do
    org = Id.generate()
    user = sign_in(org)
    ws = %FactoryHarnessUi.Workspaces.Workspace{id: 1}
    path = FactoryHarnessUi.WorkspaceDocs.containerfile_path(ws, state_dir: tmp)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, "FROM alpine\n")

    run = fn
      _, ["build", "--platform", _, "--file", snapshot, "--tag", _, "--", context], _ ->
        File.write!(path, "FROM scratch\n")
        assert File.read!(snapshot) == "FROM alpine\n"
        assert File.ls!(context) == []
        {:error, :podman_failed}

      _, ["image", "rm" | _], _ ->
        :ok
    end

    opts = [
      state_dir: tmp,
      scratch_root: tmp,
      user_id: user,
      podman: "podman-test",
      expected: "FROM alpine\n",
      run: run
    ]

    assert {:error, :organization_unavailable} =
             RunnerImages.publish_workspace(org, ws, Keyword.put(opts, :user_id, Id.generate()))

    assert {:error, :organization_unavailable} =
             RunnerImages.publish_workspace(Id.generate(), ws, opts)

    assert {:error, :stale} =
             RunnerImages.publish_workspace(
               org,
               ws,
               Keyword.put(opts, :expected, "FROM busybox\n")
             )

    assert {:error, :build_failed} = RunnerImages.publish_workspace(org, ws, opts)
    assert File.ls!(Path.dirname(path)) == ["Containerfile"]
  end

  defp sign_in(org) do
    previous = :sys.get_state(CloudAuth)
    user_id = Id.generate()

    saved = %{
      "account" => %{
        "user" => %{"id" => user_id},
        "orgs" => [%{"id" => org, "runner_images_enabled" => true}]
      }
    }

    access = %{
      token: "desktop-only",
      user_id: user_id,
      expires_at: System.system_time(:second) + 3600
    }

    :sys.replace_state(CloudAuth, &%{&1 | saved: saved, access: access})

    on_exit(fn -> :sys.replace_state(CloudAuth, fn _ -> previous end) end)
    user_id
  end
end
