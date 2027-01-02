defmodule FactoryHarnessUiWeb.ResearchLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{ResearchTopics, WorkspaceDocs, Workspaces}

  setup do
    tmp =
      Path.join(
        System.tmp_dir!(),
        "fhui_research_live_test_#{System.unique_integer([:positive])}"
      )

    repo = Path.join(tmp, "repo")
    File.mkdir_p!(repo)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Harbor", repo_paths: [repo]})

    on_exit(fn ->
      File.rm_rf(WorkspaceDocs.workspace_dir(ws))
      File.rm_rf(tmp)
    end)

    {:ok, workspace: ws}
  end

  test "creates a topic, adds a note, detects CAS conflict, refreshes summary, links and starts a Spec thread",
       %{conn: conn, workspace: ws} do
    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/research")
    assert html =~ "Research Topics"
    assert has_element?(view, "#rail-research[aria-current='page']")

    # Open modal and create a topic
    view |> element("#new-research-topic-btn") |> render_click()
    assert has_element?(view, "#create-research-topic-modal")

    view
    |> form("#create-research-topic-form", %{
      "title" => "Agent Memory Architecture",
      "slug" => "agent-memory",
      "question" => "Which files stay human-owned?"
    })
    |> render_submit()

    assert_patch(view, ~p"/workspaces/#{ws.id}/research/agent-memory")
    assert render(view) =~ "Agent Memory Architecture"
    assert render(view) =~ "research/agent-memory"

    # Create a new Markdown note
    view |> element("#research-action-note-btn") |> render_click()
    assert has_element?(view, "#research-new-note-drawer")

    view
    |> form("#research-new-note-drawer form", %{"name" => "benchmarks.md"})
    |> render_submit()

    assert render(view) =~ "benchmarks.md"

    # Edit and save benchmarks.md cleanly
    view
    |> form("#research-doc-edit-form", %{
      "content" => "# Benchmarks\n\n## Throughput\n- 100 req/s\n"
    })
    |> render_submit()

    assert render(view) =~ "Saved benchmarks.md."

    # External writer modifies benchmarks.md on disk -> LiveView CAS detects conflict
    {:ok, current} = ResearchTopics.read_document(ws, "agent-memory", "benchmarks.md")

    {:ok, _} =
      ResearchTopics.save_document(ws, "agent-memory", "benchmarks.md", %{
        base: current.content,
        sha256: current.sha256,
        draft: "# Benchmarks\n\n## Throughput\n- 240 req/s after tuning\n"
      })

    view
    |> form("#research-doc-edit-form", %{
      "content" => "# Benchmarks\n\n## Throughput\n- 120 req/s local\n"
    })
    |> render_submit()

    assert has_element?(view, "#research-cas-conflict-banner")
    assert render(view) =~ "Throughput"

    # Reload latest clears conflict banner
    view |> element("#research-cas-reload-btn") |> render_click()
    refute has_element?(view, "#research-cas-conflict-banner")
    assert render(view) =~ "240 req/s after tuning"

    # Switch back to summary.md and refresh it
    view
    |> element("button[phx-click='select_file'][phx-value-path='summary.md']")
    |> render_click()

    view |> element("#research-topic-refresh-summary-btn") |> render_click()
    assert render(view) =~ "Refreshed summary.md"

    # Add a used_by link
    view |> element("#research-add-link-toggle") |> render_click()

    view
    |> form("#research-add-link-form", %{
      "kind" => "initiative",
      "title" => "Proactive Scouts",
      "slug" => "proactive-scouts"
    })
    |> render_submit()

    assert render(view) =~ "Proactive Scouts"

    # Start a linked Spec thread from the topic
    {:error, {:live_redirect, %{to: redirect_to}}} =
      view |> element("#research-start-spec-btn") |> render_click()

    assert redirect_to =~ "/workspaces/#{ws.id}/threads/"
  end

  # mix test --only research_draft test/factory_harness_ui_web/live/research_live_test.exs
  @tag :research_draft
  test "creating a note preserves a draft and overwrite requires the last reviewed revision",
       %{conn: conn, workspace: ws} do
    {:ok, _} = ResearchTopics.create_topic(ws, %{title: "Costs", slug: "costs"})
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/research/costs")
    render_click(view, "switch_editor_tab", %{"tab" => "edit"})
    render_change(view, "update_doc_draft", %{"content" => "My draft"})
    render_submit(view, "create_note", %{"name" => "other.md"})
    render_submit(view, "save_document", %{})
    assert {:ok, %{content: "My draft"}} = ResearchTopics.read_document(ws, "costs", "summary.md")

    path = Path.join(ResearchTopics.topic_dir(ws, "costs"), "summary.md")
    File.write!(path, "Another save")
    render_submit(view, "save_document", %{"content" => "My revision"})
    File.write!(path, "Later save")
    view |> element("#research-cas-overwrite-btn") |> render_click()
    assert File.read!(path) == "Later save"
    view |> element("#research-cas-overwrite-btn") |> render_click()
    assert File.read!(path) == "My revision"
  end

  test "ResearchAssetController serves immutable uploaded sources safely with sandbox headers", %{
    conn: conn,
    workspace: ws
  } do
    {:ok, _} = ResearchTopics.create_topic(ws, %{title: "Assets", slug: "assets"})
    pdf = "%PDF-1.7\nhello world"

    {:ok, %{saved: [_]}} =
      ResearchTopics.upload_sources(ws, "assets", [
        %{name: "report.pdf", mime: "application/pdf", bytes: pdf}
      ])

    conn = get(conn, ~p"/workspaces/#{ws.id}/research/assets/sources/report.pdf")
    assert conn.status == 200
    assert conn.resp_body == pdf
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert get_resp_header(conn, "content-security-policy") == ["sandbox"]

    # Path traversal refused
    bad_conn = get(build_conn(), "/workspaces/#{ws.id}/research/assets/sources/..%2Fmeta.json")
    assert bad_conn.status == 404
  end
end
