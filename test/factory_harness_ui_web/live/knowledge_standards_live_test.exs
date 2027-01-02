defmodule FactoryHarnessUiWeb.KnowledgeStandardsLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{SpecFiles, Threads, WorkspaceDocs, Workspaces}

  setup do
    tmp_root =
      Path.join(
        System.tmp_dir!(),
        "fh_ui_knowledge_standards_live_#{System.unique_integer([:positive])}"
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

    {:ok, ws} = Workspaces.create_workspace(%{name: "Atlas", repo_paths: [repo_dir]})

    {:ok, spec_thread} =
      Threads.create_thread(ws, %{
        title: "Search indexing overhaul",
        repo_path: repo_dir,
        thread_type: "spec"
      })

    %{workspace: ws, spec_thread: spec_thread, repo_dir: repo_dir}
  end

  test "#general switches between todo.md and initiatives.md, creates starter, edits, and renders overview with thread links",
       %{conn: conn, workspace: ws, spec_thread: spec_thread} do
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/general")

    # Defaults to todo.md
    assert has_element?(view, "#workspace-doc-tab-todo[aria-selected='true']")
    assert has_element?(view, "#workspace-todo-checklist")

    # Switch to initiatives.md
    view |> element("#workspace-doc-tab-initiatives") |> render_click()
    assert has_element?(view, "#workspace-doc-tab-initiatives[aria-selected='true']")
    assert has_element?(view, "#create-starter-initiatives-btn")

    # Create starter initiatives.md -> opens Markdown editor
    view |> element("#create-starter-initiatives-btn") |> render_click()
    assert has_element?(view, "#workspace-initiatives-form")
    assert WorkspaceDocs.initiatives_exists?(ws)

    updated_md = """
    # Workspace Initiatives

    ## Active
    - **Proactive thread scouts** (`active`) — Surface cited offers from `todo.md` (##{spec_thread.slug})
      - Revisit if: false alarms exceed threshold.

    ## Parked
    - **Mobile companion** (`parked`) — Wait until desktop UX settles.
    """

    view
    |> form("#workspace-initiatives-form", content: updated_md)
    |> render_submit()

    assert WorkspaceDocs.read_initiatives(ws) == updated_md

    # Switch to Overview -> renders parsed status badges and clickable thread link
    view
    |> element("button[phx-click='switch_initiatives_tab'][phx-value-tab='overview']")
    |> render_click()

    assert has_element?(view, "#workspace-initiatives-overview", "Proactive thread scouts")
    assert has_element?(view, "#workspace-initiatives-overview", "Mobile companion")
    assert has_element?(view, "#workspace-initiatives-overview a", "##{spec_thread.slug}")
  end

  # mix test --only initiative_revision test/factory_harness_ui_web/live/knowledge_standards_live_test.exs
  @tag :initiative_revision
  test "a stale starter cannot replace another editor's prose", %{conn: conn, workspace: ws} do
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/general")
    view |> element("#workspace-doc-tab-initiatives") |> render_click()
    {:ok, _} = WorkspaceDocs.write_initiatives(ws, "Prioritize stability.")
    render_click(view, "create_starter_initiatives")
    assert WorkspaceDocs.read_initiatives(ws) == "Prioritize stability."
  end

  @tag :initiative_revision
  test "applying and undoing the first proposal restores a missing or empty plan",
       %{conn: conn, workspace: ws, spec_thread: thread, repo_dir: repo_dir} do
    {:ok, ws} = Workspaces.update_workspace(ws, %{default_conversation: "deepseek:deepseek-chat"})
    proposed = "- Improve search\n"

    http = fn _, _, _ ->
      {:ok, 200, %{"choices" => [%{"message" => %{"content" => proposed}}]}}
    end

    for {key, value} <- [
          credential_store: {:local_file, Path.join(repo_dir, "test.json")},
          utility_http_fun: http
        ] do
      previous = Application.fetch_env(:factory_harness_ui, key)
      Application.put_env(:factory_harness_ui, key, value)

      on_exit(fn ->
        case previous do
          {:ok, old} -> Application.put_env(:factory_harness_ui, key, old)
          :error -> Application.delete_env(:factory_harness_ui, key)
        end
      end)
    end

    {:ok, :local_file} = FactoryHarnessUi.Credentials.put_key(:deepseek, "fixture-only")

    for original <- [nil, ""] do
      if original == "", do: WorkspaceDocs.write_initiatives(ws, "")
      before = File.read(WorkspaceDocs.initiatives_path(ws))

      {:ok, msg} =
        Threads.create_message(thread, %{
          role: "system",
          author: "Decision Router",
          kind: "action_proposal",
          body: "Update initiatives.md",
          metadata: %{
            "kind" => "edit_initiatives",
            "title" => "Improve search",
            "summary" => "Improve search",
            "proposal_status" => "pending"
          }
        })

      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
      render_click(view, "accept_action_proposal", %{"id" => to_string(msg.id)})
      assert_patch(view, ~p"/workspaces/#{ws.id}/general")
      assert File.read(WorkspaceDocs.initiatives_path(ws)) == before
      view |> element("[phx-click=apply_initiatives_ai_proposal]") |> render_click()
      assert WorkspaceDocs.read_initiatives(ws) == proposed
      view |> element("[phx-click=undo_workspace_initiatives]") |> render_click()
      assert File.read(WorkspaceDocs.initiatives_path(ws)) == before
    end
  end

  test "spec thread surfaces + summary.md / + notes.md / + todo.md buttons, creates files on click, and refreshes summary.md",
       %{conn: conn, workspace: ws, spec_thread: thread} do
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Search Overhaul Spec\n\n- REQ-1\n")

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Missing standard knowledge buttons appear in the header bar
    assert has_element?(view, "#create-thread-knowledge-summary-md", "+ summary.md")
    assert has_element?(view, "#create-thread-knowledge-notes-md", "+ notes.md")
    assert has_element?(view, "#create-thread-knowledge-todo-md", "+ todo.md")

    # Click + summary.md -> creates starter summary.md and opens it in sidebar editor
    view |> element("#create-thread-knowledge-summary-md") |> render_click()
    assert SpecFiles.file_exists?(thread, "summary.md")
    refute has_element?(view, "#create-thread-knowledge-summary-md")
    assert has_element?(view, "#right-sidebar", "summary.md")

    # Switch to preview -> Refresh summary button appears and refreshes summary.md
    view |> element("button[phx-click='switch_to_preview']") |> render_click()
    assert has_element?(view, "#refresh-thread-summary-btn", "Refresh summary")

    view |> element("#refresh-thread-summary-btn") |> render_click()
    assert {:ok, refreshed} = SpecFiles.read_file(thread, "summary.md")
    assert refreshed =~ "Search Overhaul Spec"

    # Also create notes.md and todo.md
    view |> element("#create-thread-knowledge-notes-md") |> render_click()
    assert SpecFiles.file_exists?(thread, "notes.md")
    refute has_element?(view, "#create-thread-knowledge-notes-md")

    view |> element("#create-thread-knowledge-todo-md") |> render_click()
    assert SpecFiles.file_exists?(thread, "todo.md")
    refute has_element?(view, "#create-thread-knowledge-todo-md")
  end

  test "research thread surfaces standard knowledge buttons and refreshes summary.md in drawer",
       %{conn: conn, workspace: ws, repo_dir: repo_dir} do
    {:ok, research} =
      Threads.create_thread(ws, %{
        title: "Agent memory evaluation",
        repo_path: repo_dir,
        thread_type: "research"
      })

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{research.id}")

    assert has_element?(view, "#research-create-knowledge-summary-md", "+ summary.md")
    assert has_element?(view, "#research-create-knowledge-notes-md", "+ notes.md")
    assert has_element?(view, "#research-create-knowledge-todo-md", "+ todo.md")

    view |> element("#research-create-knowledge-summary-md") |> render_click()
    assert SpecFiles.file_exists?(research, "summary.md")
    assert has_element?(view, "#research-refresh-summary-btn", "Refresh summary")

    view |> element("#research-refresh-summary-btn") |> render_click()
    assert {:ok, refreshed} = SpecFiles.read_file(research, "summary.md")
    assert refreshed =~ "Agent memory evaluation"
  end
end
