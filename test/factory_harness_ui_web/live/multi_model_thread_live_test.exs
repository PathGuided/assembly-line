defmodule FactoryHarnessUiWeb.MultiModelThreadLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Threads, WorkspaceDocs, Workspaces}
  alias FactoryHarnessUi.Threads.ModelThreadSession

  setup do
    tmp =
      Path.join(
        System.tmp_dir!(),
        "fhui_multi_model_live_test_#{System.unique_integer([:positive])}"
      )

    repo = Path.join(tmp, "repo")
    File.mkdir_p!(repo)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Astraea", repo_paths: [repo]})

    {:ok, thread} =
      Threads.create_thread(ws, %{
        title: "Parallel Opinions",
        thread_type: "spec",
        repo_path: repo
      })

    old_cli_fun = Application.get_env(:factory_harness_ui, :cli_chat_cmd_fun)

    on_exit(fn ->
      if is_nil(old_cli_fun),
        do: Application.delete_env(:factory_harness_ui, :cli_chat_cmd_fun),
        else: Application.put_env(:factory_harness_ui, :cli_chat_cmd_fun, old_cli_fun)

      File.rm_rf(WorkspaceDocs.workspace_dir(ws))
      File.rm_rf(tmp)
    end)

    {:ok, workspace: ws, thread: thread}
  end

  test "multi-model @claude @codex fan-out lands in visual thread with model badges and side-thread follow-up resumes session",
       %{conn: conn, workspace: ws, thread: thread} do
    parent = self()

    Application.put_env(:factory_harness_ui, :cli_chat_cmd_fun, fn harness, args, meta ->
      mode = meta[:mode]
      send(parent, {:live_cli_call, harness, mode, args})

      case harness do
        "claude" ->
          {Jason.encode!(%{
             "type" => "result",
             "session_id" => "cl_live_1",
             "result" => "Claude opinion (#{mode}): prefer advisory locks."
           }) <> "\n", 0}

        "codex" ->
          {[
             Jason.encode!(%{"type" => "thread.started", "thread_id" => "cx_live_1"}),
             Jason.encode!(%{
               "type" => "item.completed",
               "item" => %{
                 "id" => "msg_1",
                 "type" => "agent_message",
                 "text" => "Codex opinion (#{mode}): add a unique idempotency index."
               }
             })
           ]
           |> Enum.join("\n")
           |> Kernel.<>("\n"), 0}
      end
    end)

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Send multi-model prompt in main channel
    view
    |> form("#thread-composer-form", %{
      "composer" => %{"body" => "@claude @codex compare lock strategies"}
    })
    |> render_submit()

    # Wait for both parallel async tasks to complete
    render_async(view)
    render_async(view)

    assert_receive {:live_cli_call, "claude", :fresh, _}, 2_000
    assert_receive {:live_cli_call, "codex", :fresh, _}, 2_000

    [prompt_msg | _] = Threads.list_messages(thread.id)

    replies =
      thread.id
      |> Threads.list_messages()
      |> Enum.filter(&(get_in(&1.metadata || %{}, ["reply_to_message_id"]) == prompt_msg.id))

    assert length(replies) == 2
    assert Enum.any?(replies, &(&1.body =~ "prefer advisory locks"))
    assert Enum.any?(replies, &(&1.body =~ "unique idempotency index"))

    # Parent message renders inline multi-model reply strip with @claude and @codex badges
    html = render(view)
    assert has_element?(view, "#message-thread-bar-#{prompt_msg.id}")
    assert html =~ "2 replies"
    assert html =~ "@claude"
    assert html =~ "@codex"

    # Open the visual side thread
    view |> element("#message-thread-bar-#{prompt_msg.id}") |> render_click()
    assert has_element?(view, "#message-thread-pane")
    assert render(view) =~ "prefer advisory locks"
    assert render(view) =~ "unique idempotency index"

    # Tag @claude inside the side thread -> resumes cl_live_1 inside that side thread!
    view
    |> form("#message-thread-reply-form", %{
      "reply" => %{"body" => "@claude what about deadlocks?", "parent_id" => "#{prompt_msg.id}"}
    })
    |> render_submit()

    render_async(view)
    assert_receive {:live_cli_call, "claude", :resume, resume_args}, 2_000
    assert "--resume" in resume_args
    assert "cl_live_1" in resume_args

    # Clicking Fresh session clears local sessions for this side thread
    assert ModelThreadSession.get(thread.id, prompt_msg.id, "claude") != nil
    view |> element("#thread-reset-sessions-btn") |> render_click()
    assert ModelThreadSession.get(thread.id, prompt_msg.id, "claude") == nil
  end
end
