defmodule FactoryHarnessUi.FrozenData.StoreTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{FrozenData, Repo, Skills, Toolbox, Workspaces}

  @moduletag :tmp_dir
  @attrs %{id: "fixture", description: "Test fixture"}
  @guide %{path: "usage.md", role: "recipe", format: "markdown", bytes: "Guide"}

  setup %{tmp_dir: root} do
    repo_app = Path.join(root, "app")
    File.mkdir_p!(repo_app)

    prev_state = Application.fetch_env!(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, Path.join(root, "state"))
    on_exit(fn -> Application.put_env(:factory_harness_ui, :state_dir, prev_state) end)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Frozen Lab", repo_paths: [repo_app]})
    %{workspace: ws, root: root}
  end

  test "publishes immutable revision, lists/inspects catalog, reads usage docs, refuses payload reads, and verifies checksums via streaming SHA-256",
       %{workspace: ws} do
    manifest_attrs = %{
      "id" => "billing-demo",
      "description" => "Deterministic billing fixture for invoice flows",
      "tags" => ["billing", "sqlite"],
      "parameters" => %{"service_date" => "2027-01-01", "timezone" => "UTC"},
      "generator" => %{"kind" => "deterministic"}
    }

    files = [
      %{
        path: "payload/app.sqlite",
        role: "data",
        format: "sqlite",
        bytes: "SQLite format 3\0" <> String.duplicate("x", 1024)
      },
      %{
        path: "usage.md",
        role: "recipe",
        format: "markdown",
        bytes: "# Billing Demo\nSeeded with account alice@example.com.\n"
      }
    ]

    assert {:ok, rev} = FrozenData.publish_revision(ws, manifest_attrs, files)
    assert rev.id == "billing-demo"
    assert rev.ref == "frozen:billing-demo@#{rev.revision}"
    assert rev.verification_status == "unverified"

    # Catalog listing & detail
    catalog = FrozenData.list_datasets(ws)
    assert [%{id: "billing-demo", latest_revision: latest}] = catalog.items
    assert latest == rev.revision

    assert {:ok, detail} = FrozenData.get_dataset(ws, "billing-demo")
    assert detail.revision_count == 1

    # Usage doc readable, raw data payload strictly forbidden
    assert {:ok, %{content: usage_text}} =
             FrozenData.read_usage_doc(ws, "billing-demo", rev.revision, "usage.md")

    assert usage_text =~ "alice@example.com"

    assert {:error, :forbidden} =
             FrozenData.read_usage_doc(ws, "billing-demo", rev.revision, "payload/app.sqlite")

    # Streaming SHA-256 verification -> :verified and persists verification.json
    assert {:ok, %{status: :verified}} =
             FrozenData.verify_payload_checksums(ws, "billing-demo", rev.revision)

    {:ok, after_verify} = FrozenData.get_revision(ws, "billing-demo", rev.revision)
    assert after_verify.verification_status == "verified"

    # Toolbox read-only tools expose metadata + usage guide, never payload bytes
    assert {:ok, %{count: 1, datasets: [%{id: "billing-demo"}]}} =
             Toolbox.execute_read_tool("list_frozen_datasets", %{}, %{workspace: ws})

    assert {:ok, inspected} =
             Toolbox.execute_read_tool(
               "inspect_frozen_dataset",
               %{"dataset_id" => "billing-demo"},
               %{workspace: ws}
             )

    assert inspected.verification_status == "verified"
    assert Enum.any?(inspected.usage_docs, &(&1.excerpt =~ "alice@example.com"))

    # Tampering with payload file on disk is caught immediately as :tampered
    File.write!(Path.join(rev.dir, "payload/app.sqlite"), "tampered-bytes")

    assert {:ok, %{status: :tampered}} =
             FrozenData.verify_payload_checksums(ws, "billing-demo", rev.revision)

    # Deleting payload file is caught as :incomplete
    File.rm!(Path.join(rev.dir, "payload/app.sqlite"))

    assert {:ok, %{status: :incomplete}} =
             FrozenData.verify_payload_checksums(ws, "billing-demo", rev.revision)
  end

  test "rejects symlinks and read-only linked workspaces, and bundles valid frozen-data skills",
       %{
         workspace: ws,
         root: root
       } do
    outside = Path.join(root, "leak.md")
    File.write!(outside, "secret")

    {:ok, rev} =
      FrozenData.publish_revision(
        ws,
        %{"id" => "safe-ds", "description" => "Symlink check"},
        [%{path: "usage.md", role: "recipe", format: "markdown", bytes: "# Safe\n"}]
      )

    File.rm!(Path.join(rev.dir, "usage.md"))
    File.ln_s!(outside, Path.join(rev.dir, "usage.md"))

    assert {:error, :forbidden} =
             FrozenData.read_usage_doc(ws, "safe-ds", rev.revision, "usage.md")

    # Read-only linked workspace cannot publish
    readonly_ws =
      ws
      |> Ecto.Changeset.change(
        sync_mode: "linked",
        cloud_workspace_id: "cw_ro",
        cloud_user_id: "other_user",
        cloud_role: "viewer"
      )
      |> Repo.update!()

    assert {:error, :read_only} =
             FrozenData.publish_revision(
               readonly_ws,
               %{"id" => "blocked", "description" => "Nope"},
               [%{path: "usage.md", role: "recipe", format: "markdown", bytes: "# No\n"}]
             )

    # A retained workspace struct must lose write access at the same time.
    assert {:error, :read_only} =
             FrozenData.publish_revision(ws, @attrs, [@guide])

    assert {:ok, _} = FrozenData.verify_payload_checksums(ws, rev.id, rev.revision, workspace: ws)
    refute File.exists?(Path.join(rev.dir, "verification.json"))

    # Bundled frozen-data skills pass strict Skills.Frontmatter validation
    for slug <- ~w(frozen-data-create frozen-data-prepare) do
      assert {:ok, detail} = Skills.detail(ws, :builtin, slug)
      assert detail.valid? == true
    end
  end

  # mix test --only confinement test/factory_harness_ui/frozen_data/store_test.exs
  @tag :confinement
  test "a linked workspace directory cannot redirect catalog access or publication", %{
    workspace: ws,
    root: root
  } do
    outside = Path.join(root, "outside")
    File.mkdir_p!(outside)
    workspace_dir = Path.dirname(FrozenData.default_root(ws.id))
    File.mkdir_p!(Path.dirname(workspace_dir))
    File.ln_s!(outside, workspace_dir)

    assert {:error, :forbidden} = FrozenData.get_dataset(ws, @attrs.id)
    assert {:error, :forbidden} = FrozenData.publish_revision(ws, @attrs, [@guide])
    assert File.ls!(outside) == []
  end

  # mix test --only publication test/factory_harness_ui/frozen_data/store_test.exs
  @tag :publication
  test "rejects receipt collisions and oversized metadata before publishing", %{workspace: ws} do
    assert {:error, :unsafe_path} =
             FrozenData.publish_revision(ws, @attrs, [%{@guide | path: "Verification.json"}])

    attrs = Map.put(@attrs, :provenance, %{detail: String.duplicate("x", 4 * 1024 * 1024)})
    assert {:error, :file_too_large} = FrozenData.publish_revision(ws, attrs, [@guide])
    refute File.exists?(Path.join(FrozenData.default_root(ws.id), @attrs.id))
  end

  # mix test --only integrity test/factory_harness_ui/frozen_data/store_test.exs
  @tag :integrity
  test "a substituted guide cannot be excerpted or reused by a repeat publish", %{workspace: ws} do
    assert {:ok, rev} = FrozenData.publish_revision(ws, @attrs, [@guide])
    File.write!(Path.join(rev.dir, "usage.md"), "Other")
    assert {:error, :forbidden} = FrozenData.read_usage_doc(ws, rev.id, rev.revision, "usage.md")
    assert {:error, :revision_conflict} = FrozenData.publish_revision(ws, @attrs, [@guide])
  end

  # mix test --only ordering test/factory_harness_ui/frozen_data/store_test.exs
  @tag :ordering
  test "verifying an older multi-chunk dump preserves the latest revision", %{
    workspace: ws,
    root: root
  } do
    path = Path.join(root, "dump")
    File.write!(path, String.duplicate("x", 65_537))
    file = %{path: "seed.sqlite", role: "data", format: "sqlite", source_path: path}
    assert {:ok, old} = FrozenData.publish_revision(ws, @attrs, [file])
    assert {:ok, new} = FrozenData.publish_revision(ws, @attrs, [@guide])

    for {rev, timestamp} <- [{old, 1_700_000_000}, {new, 1_700_000_010}] do
      File.touch!(Path.join(rev.dir, "manifest.json"), timestamp)
      File.touch!(rev.dir, timestamp)
    end

    assert {:ok, %{status: :verified}} =
             FrozenData.verify_payload_checksums(ws, old.id, old.revision)

    assert {:ok, dataset} = FrozenData.get_dataset(ws, old.id)
    assert dataset.latest_revision == new.revision
  end

  # mix test --only repository test/factory_harness_ui/frozen_data/store_test.exs
  @tag :repository
  test "verification remains read-only after the store becomes a bound repository", %{
    workspace: ws
  } do
    assert {:ok, rev} = FrozenData.publish_revision(ws, @attrs, [@guide])
    store = FrozenData.default_root(ws.id)
    assert {:ok, _} = Workspaces.update_workspace(ws, %{repo_paths: [store]})

    assert {:ok, %{status: :verified}} =
             FrozenData.verify_payload_checksums(ws, rev.id, rev.revision)

    refute File.exists?(Path.join(rev.dir, "verification.json"))
    assert {:error, :forbidden} = FrozenData.publish_revision(ws, @attrs, [@guide])
  end
end
