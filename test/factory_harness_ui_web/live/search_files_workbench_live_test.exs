defmodule FactoryHarnessUiWeb.SearchFilesWorkbenchLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Search, SpecFiles, Threads, Workspaces}

  setup do
    root = Path.join(System.tmp_dir!(), "sf-wb-" <> Ecto.UUID.generate())
    on_exit(fn -> File.rm_rf!(root) end)
    File.mkdir_p!(Path.join(root, "lib"))
    {_, 0} = System.cmd("git", ~w(init -q -b main), cd: root)
    {_, 0} = System.cmd("git", ~w(config user.email test@example.com), cd: root)
    {_, 0} = System.cmd("git", ~w(config user.name Test), cd: root)

    File.write!(
      Path.join(root, "lib/billing_worker.ex"),
      """
      defmodule BillingWorker do
        def retry_webhook(event_id) do
          {:ok, event_id}
        end
      end
      """
    )

    File.write!(
      Path.join(root, "lib/billing_invoice.ex"),
      """
      defmodule BillingInvoice do
        def sync(invoice_id), do: {:ok, invoice_id}
      end
      """
    )

    {_, 0} = System.cmd("git", ~w(add .), cd: root)
    {_, 0} = System.cmd("git", ~w(commit -q -m init), cd: root)

    {:ok, ws} =
      Workspaces.create_workspace(%{
        name: "Workbench Test",
        repo_paths: [root]
      })

    {:ok, thread} = Threads.create_thread(ws, %{title: "Billing webhook thread"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "Billing retry webhook specification")
    Search.Indexer.run_pass(thread.id)

    %{ws: ws, thread: thread, root: root, repo_name: Path.basename(root)}
  end

  test "Search groups results, renders live side-by-side preview, and switches via Peek/Next", %{
    conn: conn,
    ws: ws,
    thread: thread
  } do
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    render_click(view, "open_search")

    # Switch to Files scope to get 2 repo file matches without waiting on background embeddings
    view |> element("button[phx-click='search_scope'][phx-value-scope='files']") |> render_click()
    view |> form("#search-form", query: "billing") |> render_submit()
    render_async(view)

    assert has_element?(view, "#search-results")
    assert render(view) =~ "Code &amp; Files"
    assert has_element?(view, "#search-live-preview")
    assert has_element?(view, "#search-preview-open-btn", "Open file")
    assert has_element?(view, "#search-preview-edit-btn", "Edit")
    assert has_element?(view, "#search-start-work-toggle", "Start work")

    initial_preview = view |> element("#search-live-preview") |> render()
    assert initial_preview =~ "1/2"

    # Switch live preview via Peek button without navigating away from Search
    view |> element("#search-peek-1") |> render_click()
    assert has_element?(view, "#search-view")
    next_preview = view |> element("#search-live-preview") |> render()
    assert next_preview =~ "2/2"
  end

  test "Search Preview Edit button jumps straight into Files Workbench edit mode", %{
    conn: conn,
    ws: ws,
    thread: thread
  } do
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    render_click(view, "open_search")
    view |> element("button[phx-click='search_scope'][phx-value-scope='files']") |> render_click()
    view |> form("#search-form", query: "billing_worker") |> render_submit()
    render_async(view)

    view |> element("#search-preview-edit-btn") |> render_click()
    render_async(view)

    assert has_element?(view, ".workspace-browser[data-editing='true']")
    assert has_element?(view, "#wb-back-to-search", "← Search")
    assert has_element?(view, "#file-save", "Save")
    assert render(view) =~ "lib/billing_worker.ex"
  end

  test "Start work from Search Preview launches a real Research thread anchored to the file", %{
    conn: conn,
    ws: ws,
    thread: thread,
    repo_name: repo_name
  } do
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    render_click(view, "open_search")
    view |> element("button[phx-click='search_scope'][phx-value-scope='files']") |> render_click()
    view |> form("#search-form", query: "billing_worker") |> render_submit()
    render_async(view)

    view |> element("#search-start-work-toggle") |> render_click()
    assert has_element?(view, "#search-start-work-menu")

    view
    |> element("#search-start-work-menu button", "Start Research thread")
    |> render_click()

    assert has_element?(view, "#start-work-from-file-modal")
    assert render(view) =~ "lib/billing_worker.ex"

    view
    |> form("#start-work-from-file-form",
      work: %{
        title: "Investigate billing retries",
        prompt: "Investigate @#{repo_name}/lib/billing_worker.ex retry behavior."
      }
    )
    |> render_submit()

    created =
      Threads.list_threads(ws.id)
      |> Enum.find(&(&1.title == "Investigate billing retries"))

    assert created != nil
    assert created.thread_type == "research"
    assert_patch(view, ~p"/workspaces/#{ws.id}/threads/#{created.id}")

    messages = Threads.list_messages(created.id)
    assert Enum.any?(messages, &String.contains?(&1.body || "", "lib/billing_worker.ex"))
    FactoryHarnessUi.Runtime.PlannerRunner.cancel(created.id)
  end

  test "Open file enters Files Workbench and Start work launches an anchored Spec thread", %{
    conn: conn,
    ws: ws,
    thread: thread
  } do
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    render_click(view, "open_search")
    view |> element("button[phx-click='search_scope'][phx-value-scope='files']") |> render_click()
    view |> form("#search-form", query: "billing_worker") |> render_submit()
    render_async(view)

    view |> element("#search-preview-open-btn") |> render_click()
    render_async(view)

    assert has_element?(view, ".workspace-browser[data-editing='false']")
    assert has_element?(view, "#wb-edit-file-btn", "Edit")
    assert has_element?(view, "#wb-start-work-toggle", "Start work")

    view |> element("#wb-start-work-toggle") |> render_click()
    assert has_element?(view, "#wb-start-work-menu")

    view
    |> element("#wb-start-work-menu button", "New Spec from file")
    |> render_click()

    assert has_element?(view, "#start-work-from-file-modal")

    view
    |> form("#start-work-from-file-form",
      work: %{
        title: "Spec webhook idempotency",
        prompt: "Anchored to lib/billing_worker.ex — add idempotency key."
      }
    )
    |> render_submit()

    created =
      Threads.list_threads(ws.id)
      |> Enum.find(&(&1.title == "Spec webhook idempotency"))

    assert created != nil
    assert created.thread_type == "spec"
    assert_patch(view, ~p"/workspaces/#{ws.id}/threads/#{created.id}")
    FactoryHarnessUi.Runtime.PlannerRunner.cancel(created.id)
  end
end
