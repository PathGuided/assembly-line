defmodule FactoryHarnessUi.WorkspaceEventsTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{CloudAuth, SpecFiles, Threads, UtilityModel, Workspaces}
  alias FactoryHarnessUi.Sync.{Crypto, DocBridge, Events, Id, Outbox, Reaction}
  alias FactoryHarnessUi.Threads.Message
  alias FactoryHarnessUi.Runtime.RunServer

  test "local workspace mutations emit no collaboration events without an account" do
    assert CloudAuth.account() == nil

    assert {:ok, workspace} =
             Workspaces.create_workspace(%{name: "Solo", repo_paths: ["/local/demo"]})

    assert {:ok, thread} = Threads.create_thread(workspace, %{title: "Local thread"})

    assert {:ok, message} =
             Threads.create_message(thread, %{role: "user", author: "You", body: "Local message"})

    assert {:ok, _} = Threads.update_message(message, %{body: "Local update"})
    assert Repo.aggregate(Outbox, :count) == 0
    assert Events.toggle_reaction(message, "👍") == {:error, :forbidden}
  end

  # mix test --only alert_refresh test/factory_harness_ui/sync/workspace_events_test.exs
  @tag :alert_refresh
  test "peer status changes and new unsafe verdicts supersede local dismissals" do
    alice = actor("Alice")
    bob = actor("Bob")
    ws = linked("Alerts", Id.generate(), alice, "/local/a")

    {thread, verification} =
      signed_in_as(alice, fn ->
        {:ok, thread} = Threads.create_thread(ws, %{title: "Shared", status: "blocked"})
        {:ok, run} = Threads.create_run(thread, %{builder_model: "builder", status: "finished"})
        {:ok, verification} = Threads.create_verification(thread, %{run_id: run.id})
        {thread, verification}
      end)

    {:ok, _} = Threads.clear_thread_alert(thread)

    event =
      Map.merge(manifest(bob), %{
        "v" => 1,
        "event_id" => Id.generate(),
        "workspace_id" => ws.cloud_workspace_id,
        "hlc" => FactoryHarnessUi.Sync.HLC.next(ws.id, bob.device_id),
        "kind" => "thread.updated",
        "entity_id" => thread.sync_id,
        "payload" => %{"status" => "review"}
      })

    assert :ok = Events.project(ws, [event], manifest(bob), 1)
    assert %{status: "review", alert_cleared_at: nil} = thread = Repo.reload!(thread)

    {:ok, _} = Threads.clear_thread_alert(thread)
    id = verification.sync_id

    snapshot = %{
      "version" => 1,
      "workspace" => ws.cloud_workspace_id,
      "seq" => 2,
      "rows" => [
        %{"kind" => "verification.recorded", "id" => id, "payload" => %{"status" => "unsafe"}}
      ],
      "clocks" => %{id => %{"status" => FactoryHarnessUi.Sync.HLC.next(ws.id, bob.device_id)}},
      "reactions" => []
    }

    assert :ok = Events.project_snapshot(ws, snapshot, 2)
    assert Repo.reload!(verification).status == "unsafe"
    assert is_nil(Repo.reload!(thread).alert_cleared_at)

    assert {:error, :stale_alert} = Threads.clear_thread_alert(thread)
    {:ok, cleared} = Threads.clear_thread_alert(Repo.reload!(thread))

    repeated = %{
      snapshot
      | "seq" => 3,
        "clocks" => %{id => %{"status" => FactoryHarnessUi.Sync.HLC.next(ws.id, bob.device_id)}}
    }

    assert :ok = Events.project_snapshot(ws, repeated, 3)
    assert Repo.reload!(thread).alert_cleared_at == cleared.alert_cleared_at
  end

  @tag :tmp_dir
  test "shared timeline converges for concurrent offline fields, messages and duplicate deliveries",
       %{tmp_dir: scratch} do
    first = actor("Alice")
    second = actor("Bob")
    cloud_id = Id.generate()
    left = linked("Left", cloud_id, first, "/local/a")
    database = Path.join(scratch, Id.generate() <> ".db")

    {:ok, peer} =
      start_supervised(
        {Repo, name: nil, database: database, pool_size: 1, pool: DBConnection.ConnectionPool}
      )

    Ecto.Migrator.run(Repo, :up, all: true, dynamic_repo: peer, log: false)
    on_exit(fn -> Enum.each([database, database <> "-shm", database <> "-wal"], &File.rm/1) end)
    right = in_repo(peer, fn -> linked("Right", cloud_id, second, "/local/b") end)

    signed_in_as(first, fn ->
      assert {:ok, thread} = Threads.create_thread(left, %{title: "Initial title"})

      assert {:ok, _} =
               Threads.create_message(
                 thread,
                 %{
                   role: "user",
                   author: "Alice",
                   body: "Checkout at /local/a",
                   metadata: %{"checkout_dir" => "/local/a", "private_payload" => "local only"}
                 }
               )
    end)

    initial = events(left)
    assert length(initial) == 2
    assert :ok = in_repo(peer, fn -> Events.project(right, initial, manifest(first), 1) end)
    assert :ok = Events.project(left, initial, manifest(first), 1)

    [left_thread] = Threads.list_threads(left.id)
    [right_thread] = in_repo(peer, fn -> Threads.list_threads(right.id) end)
    assert right_thread.sync_id == left_thread.sync_id
    assert right_thread.repo_path == "/local/b"

    [%{body: "Checkout at [local checkout]", metadata: %{}}] =
      in_repo(peer, fn -> Threads.list_messages(right_thread.id) end)

    signed_in_as(first, fn ->
      assert {:ok, _} = Threads.update_thread(left_thread, %{title: "Renamed"})
    end)

    in_repo(peer, fn ->
      signed_in_as(second, fn ->
        assert {:ok, _} = Threads.update_thread(right_thread, %{status: "review"})
        [message] = Threads.list_messages(right_thread.id)
        assert {:ok, _} = Events.toggle_reaction(message, "👍")
      end)
    end)

    left_events = events(left)
    right_events = in_repo(peer, fn -> events(right) end)
    assert :ok = Events.project(left, left_events, manifest(first), 2)
    assert :ok = Events.project(left, right_events, manifest(second), 3)
    assert [%{title: "Renamed", status: "review"}] = Threads.list_threads(left.id)
    assert Repo.aggregate(Message, :count) == 1
    assert Repo.aggregate(Reaction, :count) == 1

    in_repo(peer, fn ->
      assert :ok = Events.project(right, left_events, manifest(first), 2)
      assert :ok = Events.project(right, right_events, manifest(second), 3)
      assert :ok = Events.project(right, right_events, manifest(second), 3)
      assert {:error, :missing_segment} = Events.project(right, right_events, manifest(second), 5)
      assert [%{title: "Renamed", status: "review"}] = Threads.list_threads(right.id)
      assert Repo.aggregate(Message, :count) == 1
      assert Repo.aggregate(Reaction, :count) == 1
    end)
  end

  # mix test --only wave1_regression test/factory_harness_ui/sync/workspace_events_test.exs
  @tag :wave1_regression
  test "linked editors may change only their own chat comments" do
    alice = actor("Alice")
    bob = actor("Bob")
    workspace = linked("Comments", Id.generate(), alice, "/local/a")

    signed_in_as(alice, fn ->
      {:ok, thread} = Threads.create_thread(workspace, %{title: "Shared"})

      {:ok, message} =
        Threads.create_message(thread, %{role: "user", author: "Alice", body: "First"})

      assert {:ok, edited} = Threads.edit_message(message, "Second")
      assert {:ok, deleted} = Threads.soft_delete_message(edited)
      assert {:ok, _} = Threads.restore_message(deleted)
      peer = Repo.update!(change(edited, actor_user_id: bob.user["id"], author: "Bob"))
      assert {:error, :forbidden} = Threads.edit_message(peer, "Rewritten")
      assert {:error, :forbidden} = Threads.soft_delete_message(peer)
      tombstone = Repo.update!(change(peer, deleted_at: DateTime.utc_now(:second)))
      assert {:error, :forbidden} = Threads.restore_message(tombstone)
    end)
  end

  test "catch-up advances past a late message for an archived thread" do
    alice = actor("Alice")
    workspace = linked("Replica", Id.generate(), alice, "/local/a")

    signed_in_as(alice, fn ->
      assert {:ok, thread} = Threads.create_thread(workspace, %{title: "Archived"})

      assert {:ok, _} =
               Threads.create_message(thread, %{
                 role: "user",
                 author: "Alice",
                 body: "Queued offline"
               })

      assert {:ok, _} = Threads.delete_thread(thread)
      assert {:ok, _} = Threads.create_thread(workspace, %{title: "Next thread"})
    end)

    [original, late_message, archive, next] = events(workspace)
    assert :ok = Events.project(workspace, [original, archive], manifest(alice), 1)
    assert :ok = Events.project(workspace, [late_message, next], manifest(alice), 2)
    assert [%{title: "Next thread"}] = Threads.list_threads(workspace.id)
    assert Repo.aggregate(Message, :count) == 0
    assert Workspaces.get_workspace(workspace.id).last_workspace_seq == 2
  end

  # mix test --only message_links test/factory_harness_ui/sync/workspace_events_test.exs
  @tag :message_links
  @tag :tmp_dir
  test "seeding history remaps reply, run and verification links to peer IDs", %{
    tmp_dir: scratch
  } do
    alice = actor("Alice")
    bob = actor("Bob")
    cloud = Id.generate()
    {:ok, local} = Workspaces.create_workspace(%{name: "Original", repo_paths: ["/local/a"]})
    assert {:ok, thread} = Threads.create_thread(local, %{title: "Existing work"})

    assert {:ok, run} =
             Threads.create_run(thread, %{
               builder_model: "builder",
               budget_usd: 2.0,
               status: "finished"
             })

    assert {:ok, verification} =
             Threads.create_verification(thread, %{run_id: run.id, status: "safe"})

    assert {:ok, parent} =
             Threads.create_message(thread, %{
               role: "builder",
               author: "Builder",
               body: "Verified work",
               metadata: %{"run_id" => run.id, "verification_id" => verification.id}
             })

    assert {:ok, _} =
             Threads.create_message(thread, %{
               role: "user",
               author: "Alice",
               body: "Follow-up",
               metadata: %{"reply_to_message_id" => parent.id, "also_send_to_channel" => false}
             })

    original =
      local
      |> change(
        sync_mode: "linked",
        cloud_workspace_id: cloud,
        cloud_user_id: alice.user["id"],
        cloud_role: "editor",
        repo_bindings: %{"repo" => "/local/a"}
      )
      |> Repo.update!()

    assert :ok = Events.seed(original, alice)
    history = events(original)

    {:ok, peer} =
      start_supervised(
        {Repo,
         name: nil,
         database: Path.join(scratch, "history.db"),
         pool: DBConnection.ConnectionPool,
         pool_size: 1}
      )

    Ecto.Migrator.run(Repo, :up, all: true, dynamic_repo: peer, log: false)

    in_repo(peer, fn ->
      # A peer with prior activity assigns a different local ID to the parent.
      {:ok, local} = Workspaces.create_workspace(%{name: "Other", repo_paths: ["/local/c"]})
      {:ok, other} = Threads.create_thread(local, %{title: "Unrelated"})
      {:ok, _} = Threads.create_message(other, %{role: "user", author: "Bob", body: "Earlier"})

      workspace = linked("Peer", cloud, bob, "/local/b")
      assert :ok = Events.project(workspace, history, manifest(alice), 1)
      assert [replica] = Threads.list_threads(workspace.id)
      assert [message, reply] = Threads.list_messages(replica.id)
      refute message.id == parent.id

      assert reply.metadata == %{
               "reply_to_message_id" => message.id,
               "also_send_to_channel" => false
             }

      assert %{id: run_id} = Threads.get_run(message.metadata["run_id"])

      assert %{id: verification_id} =
               Repo.get(
                 FactoryHarnessUi.Threads.Verification,
                 message.metadata["verification_id"]
               )

      assert message.metadata == %{"run_id" => run_id, "verification_id" => verification_id}
    end)
  end

  test "viewers cannot write a linked document and planning protects spec.md" do
    alice = actor("Alice")
    workspace = linked("Replica", Id.generate(), alice, "/local/a")

    signed_in_as(alice, fn ->
      assert {:ok, thread} = Threads.create_thread(workspace, %{title: "Plan"})
      assert {:ok, _} = SpecFiles.write_file(thread, "spec.md", "Original")
      on_exit(fn -> File.rm_rf!(thread.spec_dir) end)
      file = %{workspace: workspace, thread: thread, filename: "spec.md"}

      {_, hash} = DocBridge.read(file)
      assert {:ok, _} = Threads.update_thread(thread, %{status: "planning"})
      assert {:error, :planner_active} = DocBridge.save(file, "Concurrent change", hash)

      workspace |> change(cloud_role: "viewer") |> Repo.update!()
      assert {:error, :forbidden} = DocBridge.save(file, "Viewer change", hash)
      assert {"Original", ^hash} = DocBridge.read(file)
    end)
  end

  test "a queued checkpoint survives failed delivery and is sent on a later workspace pass" do
    alice = actor("Alice")
    workspace = linked("Replica", Id.generate(), alice, "/local/a")
    previous_http = Application.fetch_env(:factory_harness_ui, :cloud_http)
    test_process = self()

    on_exit(fn ->
      case previous_http do
        {:ok, transport} -> Application.put_env(:factory_harness_ui, :cloud_http, transport)
        :error -> Application.delete_env(:factory_harness_ui, :cloud_http)
      end

      File.rm_rf!(
        Path.join([SpecFiles.state_dir(), "collaboration", workspace.cloud_workspace_id])
      )
    end)

    signed_in_as(alice, fn ->
      access = %{
        expires_at: System.system_time(:second) + 300,
        user_id: alice.user["id"],
        token: "stub"
      }

      :sys.replace_state(CloudAuth, &%{&1 | access: access})

      assert {:ok, thread} = Threads.create_thread(workspace, %{title: "Document"})

      file = %{
        workspace: workspace,
        thread: thread,
        digest: Crypto.sha256("notes.md"),
        filename: "notes.md"
      }

      assert :ok = DocBridge.store_checkpoint(file, "local checkpoint")

      Application.put_env(:factory_harness_ui, :cloud_http, fn _, _, _, _ ->
        {:error, :offline}
      end)

      assert {:error, :offline} = DocBridge.flush_checkpoints(workspace)
      assert ["local checkpoint"] == DocBridge.checkpoints(file)

      Application.put_env(:factory_harness_ui, :cloud_http, fn method, url, _headers, body ->
        case {method, URI.parse(url).path} do
          {:get, path} ->
            assert String.ends_with?(path, "/key")
            json = %{"key" => Base.encode64(<<0::256>>), "epoch" => 1, "active_epoch" => 1}
            {:ok, 200, Jason.encode!(json)}

          {:post, path} ->
            %{"object_key" => object_key} = Jason.decode!(body)

            if String.ends_with?(path, "/upload-url") do
              {:ok, 200, Jason.encode!(%{"committed" => true, "object_key" => object_key})}
            else
              assert String.ends_with?(path, "/segments")
              send(test_process, {:checkpoint_committed, object_key})
              {:ok, 200, "{}"}
            end
        end
      end)

      assert :ok = DocBridge.flush_checkpoints(workspace)
      assert_receive {:checkpoint_committed, object_key}
      assert String.contains?(object_key, "/docs/#{thread.sync_id}/#{file.digest}/")
      assert [%{name: "notes.md", remote: true}] = DocBridge.list_files(workspace, thread)
      assert :ok = DocBridge.flush_checkpoints(workspace)
      refute_received {:checkpoint_committed, _}
    end)
  end

  # mix test test/factory_harness_ui/sync/workspace_events_test.exs --only shared_lease
  @tag :shared_lease
  @tag :tmp_dir
  test "a detached Builder aborts if reattachment or subsequent renewal fails", %{tmp_dir: dir} do
    alice = actor("Alice")
    workspace = linked("Replica", Id.generate(), alice, "/local/a")
    previous = Application.fetch_env(:factory_harness_ui, :cloud_http)
    parent = self()

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:factory_harness_ui, :cloud_http, old)
        :error -> Application.delete_env(:factory_harness_ui, :cloud_http)
      end
    end)

    signed_in_as(alice, fn ->
      access = %{
        expires_at: System.system_time(:second) + 300,
        user_id: alice.user["id"],
        token: "stub"
      }

      :sys.replace_state(CloudAuth, &%{&1 | access: access})
      {:ok, thread} = Threads.create_thread(workspace, %{title: "Builder"})
      {:ok, run} = Threads.create_run(thread, %{run_dir: dir, status: "working"})

      opts = [
        os_pid: 123,
        pid_alive_fun: fn _ -> true end,
        lease_interval_ms: 20,
        home: dir,
        get_env: fn _ -> "" end
      ]

      control = RunServer.control_file_path(dir)

      Application.put_env(:factory_harness_ui, :cloud_http, fn _, _, _, _ -> {:ok, 409, ""} end)
      assert {:error, {:http, 409}} = RunServer.attach_run(thread, run, opts)
      refute RunServer.active?(thread.id)
      assert %{"type" => "abort"} = File.read!(control) |> Jason.decode!()
      File.rm!(control)

      Application.put_env(:factory_harness_ui, :cloud_http, fn :post, _, _, body ->
        if self() == parent do
          {:ok, 200, "{}"}
        else
          send(parent, {:renewal, Jason.decode!(body)})
          {:error, :offline}
        end
      end)

      assert {:ok, _} = RunServer.attach_run(thread, run, opts)
      [{pid, _}] = Registry.lookup(FactoryHarnessUi.RunRegistry, {:run, thread.id})

      try do
        assert_receive {:renewal, payload}, 1000
        assert payload["run_sync_id"] == run.sync_id

        assert Enum.reduce_while(1..100, false, fn _, _ ->
                 case File.read(control) do
                   {:ok, bytes} when bytes != "" ->
                     {:halt, Jason.decode!(bytes) == %{"type" => "abort"}}

                   _ ->
                     Process.sleep(5)
                     {:cont, false}
                 end
               end)
      after
        GenServer.stop(pid)
        [{mirror, _}] = Registry.lookup(FactoryHarnessUi.Sync.Registry, {:run, run.sync_id})
        GenServer.stop(mirror)
      end
    end)
  end

  test "restricted linked workspaces block utility requests before reaching the provider" do
    alice = actor("Alice")
    workspace = linked("Replica", Id.generate(), alice, "/local/a")
    workspace |> change(org_policy: %{"zdr_only" => true}) |> Repo.update!()

    assert {:error, :workspace_model_policy} =
             UtilityModel.complete(workspace, "Generate a guide", "Repository source excerpt")
  end

  @tag :tmp_dir
  test "a compacted snapshot restores a fresh peer without downloading the prior segments", %{
    tmp_dir: scratch
  } do
    alice = actor("Alice")
    cloud = Id.generate()
    left = linked("Admin", cloud, alice, "/local/admin")
    left = left |> change(cloud_role: "admin") |> Repo.update!()

    signed_in_as(alice, fn ->
      assert {:ok, epic} = FactoryHarnessUi.Epics.create_epic(left, %{title: "Release"})

      assert {:ok, thread} =
               Threads.create_thread(left, %{title: "Release notes", epic_id: epic.id})

      assert {:ok, _} = Events.announce_document(left, thread, "release.md")

      assert {:ok, _} =
               Threads.create_message(thread, %{role: "user", author: "Alice", body: "Drafted"})
    end)

    assert :ok = Events.project(left, events(left), manifest(alice), 1)
    Repo.delete_all(from o in Outbox, where: o.workspace_id == ^left.id)
    assert {:ok, snapshot} = Events.snapshot(left)
    snapshot = snapshot |> Jason.encode!() |> Jason.decode!()

    {:ok, peer} =
      start_supervised(
        {Repo,
         name: nil,
         database: Path.join(scratch, "peer.db"),
         pool: DBConnection.ConnectionPool,
         pool_size: 1}
      )

    Ecto.Migrator.run(Repo, :up, all: true, dynamic_repo: peer, log: false)

    in_repo(peer, fn ->
      workspace = linked("Peer", cloud, actor("Bob"), "/local/peer")
      assert :ok = Events.project_snapshot(workspace, snapshot, 1)
      assert :ok = Events.project_snapshot(workspace, snapshot, 1)

      assert [%{title: "Release notes", repo_path: "/local/peer"} = thread] =
               Threads.list_threads(workspace.id)

      assert [%{name: "release.md", remote: true}] = DocBridge.list_files(workspace, thread)
      assert %{title: "Release"} = FactoryHarnessUi.Epics.get_epic(thread.epic_id)
      assert [%{body: "Drafted"}] = Threads.list_messages(thread.id)
      assert Repo.get!(Workspaces.Workspace, workspace.id).last_workspace_seq == 1
    end)
  end

  test "segment encryption binds the workspace, object key and epoch" do
    key = :crypto.strong_rand_bytes(32)
    data = Crypto.compress("segment content")
    cipher = Crypto.encrypt(data, key, "workspace", "segment", 2)

    assert {:error, :invalid_ciphertext} = Crypto.decrypt(cipher, key, "another", "segment", 2)
    assert {:error, :invalid_ciphertext} = Crypto.decrypt(cipher, key, "workspace", "another", 2)
    assert {:error, :invalid_ciphertext} = Crypto.decrypt(cipher, key, "workspace", "segment", 1)
    assert {:ok, ^data} = Crypto.decrypt(cipher, key, "workspace", "segment", 2)
    assert {:ok, "segment content"} = Crypto.decompress(data)
    assert {:error, :compressed_data_too_large} = Crypto.decompress(data, 3)
  end

  defp in_repo(repo, fun) do
    previous = Repo.put_dynamic_repo(repo)

    try do
      fun.()
    after
      Repo.put_dynamic_repo(previous)
    end
  end

  # mix test --only chat_replica test/factory_harness_ui/sync/workspace_events_test.exs
  @tag :chat_replica
  @tag :tmp_dir
  test "a peer closes accepted proposals and invalidates summaries on deletion", %{
    tmp_dir: scratch
  } do
    alice = actor("Alice")
    cloud = Id.generate()
    left = linked("Left", cloud, alice, "/local/a")

    {:ok, peer} =
      start_supervised(
        {Repo,
         name: nil,
         database: Path.join(scratch, "chat.db"),
         pool: DBConnection.ConnectionPool,
         pool_size: 1}
      )

    Ecto.Migrator.run(Repo, :up, all: true, dynamic_repo: peer, log: false)

    {thread, first, card} =
      signed_in_as(alice, fn ->
        {:ok, thread} = Threads.create_thread(left, %{title: "Source"})

        {:ok, first} =
          Threads.create_message(thread, %{role: "user", author: "Alice", body: "Earlier"})

        {:ok, _} = Threads.create_message(thread, %{role: "user", author: "Alice", body: "Later"})

        {:ok, card} =
          Threads.create_message(thread, %{
            role: "system",
            author: "Router",
            kind: "action_proposal",
            body: "New spec",
            metadata: %{
              "kind" => "create_spec",
              "proposal_status" => "pending",
              "repo_alias" => "repo"
            }
          })

        {thread, first, card}
      end)

    initial = events(left)

    {right, source} =
      in_repo(peer, fn ->
        right = linked("Peer", cloud, actor("Bob"), "/local/b")
        assert :ok = Events.project(right, initial, manifest(alice), 1)
        [source] = Threads.list_threads(right.id)

        assert {:ok, %{stale: false}} =
                 Threads.Compaction.compact(source, workspace: right, recent_window: 1)

        {right, source}
      end)

    signed_in_as(alice, fn ->
      assert {:ok, _} =
               Threads.Proposal.accept(thread, card.id, left, %{
                 "thread_type" => "spec",
                 "title" => "Child"
               })

      assert {:ok, _} = Threads.soft_delete_message(first)
    end)

    changes = Enum.drop(events(left), length(initial))

    in_repo(peer, fn ->
      assert :ok = Events.project(right, changes, manifest(alice), 2)
      assert Threads.Compaction.get_for_thread(source.id).stale
      [_, _, replica] = Threads.list_messages(source.id)
      assert replica.metadata["proposal_status"] == "accepted"
      assert replica.metadata["repo_alias"] == "repo"
      child = Threads.get_thread!(replica.metadata["created_thread_id"])
      assert child.source_thread_id == source.id
      assert child.title == "Child"
    end)
  end

  # mix test --only general_sync test/factory_harness_ui/sync/workspace_events_test.exs
  @tag :general_sync
  test "linking a workspace seeds general without binding it to a repository" do
    actor = actor("Owner")
    id = Id.generate()
    {:ok, ws} = Workspaces.create_workspace(%{name: "Local", repo_paths: ["/local/demo"]})
    {:ok, original} = Threads.ensure_general_thread(ws)
    cloud = %{"id" => id, "entitled" => true, "role" => "editor", "repositories" => []}
    # Let the coordinator consume the link notification only after the fake account is gone.
    coordinator = FactoryHarnessUi.Sync.Coordinator
    :sys.suspend(coordinator)

    try do
      signed_in_as(actor, fn ->
        :sys.replace_state(CloudAuth, &put_in(&1.saved["account"]["workspaces"], [cloud]))
        assert {:ok, linked} = FactoryHarnessUi.Sync.Link.create(ws.id, id)
        assert {:ok, channel} = Threads.ensure_general_thread(linked)
        assert channel.id == original.id and channel.sync_id == id
        assert channel.repo_path == "" and channel.pinned

        assert [%{"entity_id" => ^id, "payload" => %{"thread_type" => "general"}}] =
                 events(linked)
      end)
    after
      :sys.resume(coordinator)
      :sys.get_state(coordinator)
    end
  end

  @tag :general_sync
  @tag :tmp_dir
  test "general projects on another checkout and rejects signed-out edits", %{tmp_dir: scratch} do
    actor = actor("Editor")
    ws = linked("Linked", Id.generate(), actor, "/local/demo")

    signed_in_as(actor, fn ->
      assert {:ok, channel} = Threads.ensure_general_thread(ws)
      assert channel.pinned and channel.repo_path == ""
      assert channel.sync_id == ws.cloud_workspace_id
    end)

    batch = events(ws)

    {:ok, peer} =
      start_supervised(
        {Repo,
         name: nil,
         database: Path.join(scratch, "general.db"),
         pool: DBConnection.ConnectionPool,
         pool_size: 1}
      )

    Ecto.Migrator.run(Repo, :up, all: true, dynamic_repo: peer, log: false)

    in_repo(peer, fn ->
      other = linked("Peer", ws.cloud_workspace_id, actor, "/other/demo")
      assert :ok = Events.project(other, batch, manifest(actor), 1)
      [projected] = Threads.list_threads(other.id)
      assert projected.pinned and projected.repo_path == ""
      assert {:ok, ^projected} = Threads.ensure_general_thread(other)
    end)

    assert {:error, :read_only} = FactoryHarnessUi.WorkspaceDocs.write_todo(ws, "overwritten")

    assert {:error, :read_only} =
             FactoryHarnessUi.WorkspaceDocs.write_containerfile(ws, "FROM lost")
  end

  defp actor(name),
    do: %{user: %{"id" => Id.generate(), "name" => name}, device_id: Id.generate()}

  defp linked(name, cloud, actor, path) do
    {:ok, workspace} = Workspaces.create_workspace(%{name: name, repo_paths: [path]})

    workspace
    |> change(
      sync_mode: "linked",
      cloud_workspace_id: cloud,
      cloud_user_id: actor.user["id"],
      cloud_role: "editor",
      repo_bindings: %{"repo" => path}
    )
    |> Repo.update!()
  end

  defp events(workspace) do
    Repo.all(
      from o in Outbox,
        where: o.workspace_id == ^workspace.id,
        order_by: o.id,
        select: o.payload_json
    )
  end

  defp manifest(actor), do: %{"actor_user_id" => actor.user["id"], "device_id" => actor.device_id}

  defp signed_in_as(actor, fun) do
    saved = %{"account" => %{"user" => actor.user}, "device_id" => actor.device_id}
    previous = :sys.get_state(CloudAuth)
    :sys.replace_state(CloudAuth, &%{&1 | saved: saved})

    try do
      fun.()
    after
      :sys.replace_state(CloudAuth, fn _ -> previous end)
    end
  end
end
