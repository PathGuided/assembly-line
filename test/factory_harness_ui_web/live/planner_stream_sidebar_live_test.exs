defmodule FactoryHarnessUiWeb.PlannerStreamSidebarLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{SpecFiles, Threads, Workspaces}
  alias FactoryHarnessUi.Runtime.PlannerTrace

  setup do
    tmp_root =
      Path.join(
        System.tmp_dir!(),
        "fh_ui_planner_sidebar_live_#{System.unique_integer([:positive])}"
      )

    state_dir = Path.join(tmp_root, "state")
    repo_dir = Path.join(tmp_root, "repo")
    File.mkdir_p!(state_dir)
    File.mkdir_p!(repo_dir)

    prev_state_dir = Application.get_env(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, state_dir)

    on_exit(fn ->
      if prev_state_dir,
        do: Application.put_env(:factory_harness_ui, :state_dir, prev_state_dir),
        else: Application.delete_env(:factory_harness_ui, :state_dir)

      File.rm_rf!(tmp_root)
    end)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Sidebar Demo", repo_paths: [repo_dir]})

    {:ok, thread} =
      Threads.create_thread(ws, %{
        title: "Planner sidebar stream",
        repo_path: repo_dir,
        planner: "claude:opus",
        planner_reasoning: "high"
      })

    %{workspace: ws, thread: thread, state_dir: state_dir}
  end

  test "sidebar stays closed by default, channel shows running indicator and output links, and sidebar streams live and historical traces",
       %{conn: conn, workspace: ws, thread: thread, state_dir: state_dir} do
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Demo Spec\n\n- REQ-1\n")

    trace_id = Ecto.UUID.generate()

    {:ok, progress_msg} =
      Threads.create_message(thread, %{
        role: "planner",
        author: "Claude",
        kind: "progress",
        body: "Write spec · Running",
        metadata: %{
          "kind" => "spec_lifecycle",
          "trace_id" => trace_id,
          "planner" => "claude",
          "model" => "opus",
          "reasoning" => "high",
          "mode" => "fast",
          "state" => "running",
          "started_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
          "active_activity" => "rg auth lib/",
          "tool_count" => 1,
          "has_trace" => true,
          "outputs" => [
            %{"kind" => "spec_file", "label" => "spec.md", "filename" => "spec.md"},
            %{
              "kind" => "design_revision",
              "label" => "home.html v1",
              "url" => "/workspaces/#{ws.id}/threads/#{thread.id}?revision=1"
            }
          ],
          "steps" => [
            %{
              "id" => "fast_spec",
              "index" => 1,
              "label" => "Fast spec",
              "output_file" => "spec.md",
              "status" => "running",
              "file_written" => true
            }
          ]
        }
      })

    assert :ok =
             PlannerTrace.append(
               trace_id,
               [
                 %{
                   "type" => "thinking_delta",
                   "step_id" => "fast_spec",
                   "block_id" => "t1",
                   "text" => "Analyzing codebase layout"
                 },
                 %{
                   "type" => "tool_completed",
                   "step_id" => "fast_spec",
                   "id" => "tool_1",
                   "kind" => "command",
                   "tool_name" => "Bash",
                   "label" => "rg auth lib/",
                   "status" => "completed",
                   "summary" => "Exit 0",
                   "input" => "rg auth lib/",
                   "output" => "lib/auth.ex:12: def verify"
                 }
               ],
               state_dir: state_dir
             )

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # 1. Sidebar stays closed by default while planner is running
    refute has_element?(view, "#planner-thread-pane")

    # 2. Channel shows visual running indicator, output links, and Open live stream button
    assert has_element?(view, "#spec-lifecycle-#{progress_msg.id}", "Claude Code · opus (high)")
    assert has_element?(view, "#spec-lifecycle-active-#{progress_msg.id}", "rg auth lib/")
    assert has_element?(view, "#spec-lifecycle-active-#{progress_msg.id}", "1 tool step")
    assert has_element?(view, "#spec-lifecycle-#{progress_msg.id} button", "spec.md")
    assert has_element?(view, "#spec-lifecycle-outputs-#{progress_msg.id} a", "home.html v1")

    assert has_element?(
             view,
             "#spec-lifecycle-open-stream-#{progress_msg.id}",
             "Open live stream"
           )

    # 3. Clicking opens the Planner Stream sidebar with persisted thinking + tool output
    view |> element("#spec-lifecycle-open-stream-#{progress_msg.id}") |> render_click()
    assert has_element?(view, "#planner-thread-pane")
    assert has_element?(view, "#planner-stream-#{progress_msg.id}[phx-hook='RunStream']")
    assert has_element?(view, "#planner-stream-#{progress_msg.id}", "Analyzing codebase layout")
    assert has_element?(view, "#planner-stream-#{progress_msg.id}", "lib/auth.ex:12: def verify")

    assert has_element?(
             view,
             "#planner-stream-#{progress_msg.id} button[data-rs-thinking][aria-pressed='true']"
           )

    # 4. Live PubSub stream events update the open sidebar immediately and render Markdown cleanly
    Threads.broadcast_planner_stream_event(thread.id, progress_msg.id, %{
      "type" => "text_delta",
      "step_id" => "fast_spec",
      "block_id" => "a1",
      "text" => "## Summary\n\n- Drafted **REQ-1** in `lib/auth.ex`."
    })

    _ = render(view)

    assert has_element?(
             view,
             "#planner-stream-#{progress_msg.id} [data-rs-copy-source] [data-rs-markdown] strong",
             "REQ-1"
           )

    assert has_element?(
             view,
             "#planner-stream-#{progress_msg.id} [data-rs-copy-source] [data-rs-markdown] code",
             "lib/auth.ex"
           )

    refute has_element?(
             view,
             "#planner-stream-#{progress_msg.id} [data-rs-entry].border-l-\\[3px\\].rounded-\\[6px\\]"
           )

    # 5. Closing and reopening reloads persisted historical trace cleanly
    view |> element("#planner-thread-close") |> render_click()
    refute has_element?(view, "#planner-thread-pane")

    view |> element("#spec-lifecycle-open-stream-#{progress_msg.id}") |> render_click()
    assert has_element?(view, "#planner-thread-pane")
    assert has_element?(view, "#planner-stream-#{progress_msg.id}", "lib/auth.ex:12: def verify")
  end
end
