defmodule FactoryHarnessUi.ChatComposerSubmissionTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{ChatAttachments, Search, Threads, Toolbox, Workspaces}

  defmodule LocalPlanner do
    def run_active?(_), do: false
    def run_planner(_, _, _), do: {:ok, self()}
  end

  setup do
    root = Path.join(System.tmp_dir!(), Ecto.UUID.generate())
    repo = Path.join(root, "opus")
    File.mkdir_p!(repo)
    on_exit(fn -> File.rm_rf!(root) end)
    {:ok, ws} = Workspaces.create_workspace(%{name: "Chat", repo_paths: [repo]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Draft"})
    %{workspace: ws, thread: thread, repo: repo, root: root}
  end

  # mix test --only chat_paths test/factory_harness_ui/chat_composer_submission_test.exs
  @tag :chat_paths
  test "reads and listings stay inside bound repositories", ctx do
    File.write!(Path.join(ctx.root, "outside.txt"), "outside")
    File.ln_s!("..", Path.join(ctx.repo, "parent"))

    assert {:error, :path_outside_repo} =
             Toolbox.execute_read_tool("read_repo_file", %{"path" => "parent/outside.txt"}, ctx)

    assert {:error, :path_outside_repo} =
             Toolbox.execute_read_tool("list_repo_files", %{"dir" => "parent"}, ctx)

    stale = %{ctx | thread: %{ctx.thread | repo_path: ctx.root}}

    assert {:error, :repo_not_in_workspace} =
             Toolbox.execute_read_tool("list_repo_files", %{}, stale)

    assert {:ok, %{entries: ["parent"]}} = Toolbox.execute_read_tool("list_repo_files", %{}, ctx)
  end

  # mix test --only chat_chips test/factory_harness_ui/chat_composer_submission_test.exs
  @tag :chat_chips
  test "a typed mention binds only the chosen entity despite a shared alias", %{workspace: ws} do
    model = "anthropic/claude-opus-4.7"

    resolve = fn type, id ->
      chip = %{"entity" => type, "alias" => "opus", "id" => id}

      Toolbox.parse_composer_directives("Ask @opus.", %{"entities" => [chip]}, ws,
        preferred_models: [model]
      )
    end

    assert %{target_model_override: nil, repo_mentions: [%{alias: "opus"}]} =
             resolve.("repo", "opus")

    assert %{target_model_override: ^model, repo_mentions: []} = resolve.("model", model)

    assert %{target_model_override: nil, repo_mentions: [], person_mentions: [%{user_id: "u1"}]} =
             resolve.("person", "u1")
  end

  # mix test --only chat_index test/factory_harness_ui/chat_composer_submission_test.exs
  @tag :chat_index
  test "image-only summaries are searchable until the comment is deleted", %{
    workspace: ws,
    thread: thread
  } do
    {:ok, message} = Threads.create_message(thread, %{role: "user", author: "You", body: ""})

    {:ok, image} =
      ChatAttachments.store_bytes(ws, thread, "diagram.png", "fixture", message_id: message.id)

    {:ok, image} = ChatAttachments.save_vision_summary(image, "Pineapple", "fixture")
    Search.Indexer.run_pass(thread.id)
    assert {:ok, %{results: [_]}} = Search.query(ws.id, "Pineapple", "threads")
    {:ok, _} = ChatAttachments.save_vision_summary(image, "Watermelon", "fixture")
    Search.Indexer.run_pass(thread.id)
    assert {:ok, %{results: []}} = Search.query(ws.id, "Pineapple", "threads")
    assert {:ok, %{results: [_]}} = Search.query(ws.id, "Watermelon", "threads")
    {:ok, _} = Threads.soft_delete_message(message)
    Search.Indexer.run_pass(thread.id)
    assert {:ok, %{results: []}} = Search.query(ws.id, "Watermelon", "threads")
  end

  describe "chat uploads" do
    setup %{conn: conn, workspace: ws, thread: thread} do
      prior = Application.fetch_env(:factory_harness_ui, :runtime_module)
      Application.put_env(:factory_harness_ui, :runtime_module, LocalPlanner)

      on_exit(fn ->
        case prior do
          {:ok, mod} -> Application.put_env(:factory_harness_ui, :runtime_module, mod)
          :error -> Application.delete_env(:factory_harness_ui, :runtime_module)
        end
      end)

      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
      %{view: view}
    end

    # mix test --only chat_switch test/factory_harness_ui/chat_composer_submission_test.exs
    @tag :chat_switch
    test "switching threads discards pending uploads and protects other drafts", %{
      view: view,
      workspace: ws,
      thread: thread
    } do
      {:ok, other} = Threads.create_thread(ws, %{title: "Other"})
      {:ok, staged} = ChatAttachments.store_bytes(ws, thread, "draft.txt", "draft")
      upload(view, "local.txt")
      render_patch(view, ~p"/workspaces/#{ws.id}/threads/#{other.id}")
      render_click(view, "remove_staged_attachment", %{"id" => to_string(staged.id)})
      assert ChatAttachments.get(staged.id)
      submit(view)
      assert_push_event(view, "composer:clear", %{thread_id: id})
      assert id == other.id
      assert ChatAttachments.list_for_thread(other.id) == []
    end

    # mix test --only chat_build test/factory_harness_ui/chat_composer_submission_test.exs
    @tag :chat_build
    test "Build leaves a pending file for an explicit chat send", %{view: view, thread: thread} do
      upload(view, "note.txt")
      render_click(view, "toggle_composer_mode", %{})
      submit(view)
      assert ChatAttachments.list_for_thread(thread.id) == []
      render_click(view, "toggle_composer_mode", %{})
      submit(view)
      [message] = Threads.list_messages(thread.id)
      assert [%{filename: "note.txt"}] = ChatAttachments.list_for_message(message.id)
    end

    # mix test --only chat_permission test/factory_harness_ui/chat_composer_submission_test.exs
    @tag :chat_permission
    test "losing write access prevents storing pending uploads", %{
      view: view,
      workspace: ws,
      thread: thread
    } do
      upload(view, "private.txt")

      ws
      |> Ecto.Changeset.change(sync_mode: "linked", cloud_role: "viewer")
      |> FactoryHarnessUi.Repo.update!()

      submit(view)
      assert ChatAttachments.list_for_thread(thread.id) == []
      assert Threads.list_messages(thread.id) == []
    end

    # mix test --only chat_failed test/factory_harness_ui/chat_composer_submission_test.exs
    @tag :chat_failed
    test "a failed upload keeps the draft unsent", %{view: view, thread: thread} do
      upload(view, ".hidden")
      submit(view)
      assert Threads.list_messages(thread.id) == []
      refute_push_event(view, "composer:clear", %{})
    end
  end

  defp upload(view, name) do
    file =
      file_input(view, "#thread-composer-form", :chat_attachments, [
        %{name: name, type: "text/plain", content: "note"}
      ])

    render_upload(file, name)
  end

  defp submit(view) do
    view |> form("#thread-composer-form", composer: %{body: "Review"}) |> render_submit()
  end
end
