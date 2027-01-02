defmodule FactoryHarnessUiWeb.SearchFilesWorkbenchLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Search, SpecFiles, Threads, Workspaces}

  defmodule TestRuntime do
    def run_planner(_thread, _prompt, _options), do: {:ok, self()}
    def run_active?(_id), do: false
    def planner_active?(_id), do: false
  end

  setup do
    previous = Application.fetch_env(:factory_harness_ui, :runtime_module)
    Application.put_env(:factory_harness_ui, :runtime_module, TestRuntime)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:factory_harness_ui, :runtime_module, value)
        :error -> Application.delete_env(:factory_harness_ui, :runtime_module)
      end
    end)

    root = Path.join(System.tmp_dir!(), "Billing_API-" <> Ecto.UUID.generate())
    on_exit(fn -> File.rm_rf!(root) end)
    File.mkdir_p!(Path.join(root, "lib"))
    {_, 0} = System.cmd("git", ~w(init -q -b main), cd: root)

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

    other = root <> "-first"
    on_exit(fn -> File.rm_rf!(other) end)
    {_, 0} = System.cmd("git", ["init", "-q", "-b", "main", other])

    {:ok, ws} =
      Workspaces.create_workspace(%{
        name: "Workbench Test",
        repo_paths: [other, root]
      })

    {:ok, thread} = Threads.create_thread(ws, %{title: "Billing webhook thread", repo_path: root})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "Billing retry webhook specification")
    Search.Indexer.run_pass(thread.id)

    %{
      ws: ws,
      thread: thread,
      root: root,
      other: other,
      repo_name: Path.basename(root) |> String.downcase() |> String.replace("_", "-")
    }
  end

  defp search(ctx, query) do
    {:ok, view, _} = live(ctx.conn, ~p"/workspaces/#{ctx.ws.id}/threads/#{ctx.thread.id}")
    render_click(view, "open_search")
    view |> element("button[phx-click='search_scope'][phx-value-scope='files']") |> render_click()
    view |> form("#search-form", query: query) |> render_submit()
    render_async(view)
    view
  end

  defp start(view, type) do
    view |> element("#search-start-work-toggle") |> render_click()
    view |> element("#search-start-work-menu [phx-value-type=#{type}]") |> render_click()
  end

  defp created(view, ws, type) do
    thread =
      Enum.find(
        Threads.list_threads(ws.id),
        &(&1.thread_type == type and &1.title != "Billing webhook thread")
      )

    assert thread
    assert_patch(view, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    [message | _] = Threads.list_messages(thread.id)
    {thread, message.body}
  end

  test "Peek follows the selected file and starts research in its checkout", ctx do
    view = search(ctx, "billing")
    view |> element("#search-peek-1") |> render_click()
    start(view, "research")
    view |> form("#start-work-from-file-form") |> render_submit()
    {thread, prompt} = created(view, ctx.ws, "research")
    assert thread.repo_path == ctx.root
    assert prompt =~ "@#{ctx.repo_name}/lib/billing_invoice.ex"
  end

  test "the workbench creates a Spec with the selected file in its first message", ctx do
    view = search(ctx, "billing_worker")
    view |> element("#search-preview-open-btn") |> render_click()
    render_async(view)
    view |> element("#wb-start-work-toggle") |> render_click()
    view |> element("#wb-start-work-menu button", "New Spec from file") |> render_click()
    view |> form("#start-work-from-file-form") |> render_submit()
    {thread, prompt} = created(view, ctx.ws, "spec")
    assert thread.repo_path == ctx.root
    assert prompt =~ "@#{ctx.repo_name}/lib/billing_worker.ex"
  end

  test "switching types updates defaults and keeps edits through a validation failure", ctx do
    view = search(ctx, "billing_worker")
    start(view, "spec")

    view
    |> form("#start-work-from-file-form", work: %{title: "My investigation"})
    |> render_change()

    view |> element("#start-work-type-research") |> render_click()
    view |> form("#start-work-from-file-form", work: %{title: " "}) |> render_submit()

    view
    |> form("#start-work-from-file-form", work: %{title: "Investigate retries"})
    |> render_submit()

    {thread, prompt} = created(view, ctx.ws, "research")
    assert thread.title == "Investigate retries"
    assert prompt =~ "Investigate @#{ctx.repo_name}/lib/billing_worker.ex"
  end

  test "custom text survives a type change and client fields cannot retarget creation", ctx do
    view = search(ctx, "billing_worker")
    start(view, "research")

    view
    |> form("#start-work-from-file-form",
      work: %{title: "My plan", prompt: "Inspect billing_worker.ex"}
    )
    |> render_change()

    view |> element("#start-work-type-spec") |> render_click()

    view
    |> form("#start-work-from-file-form")
    |> render_submit(%{"work" => %{"repo_path" => ctx.other, "thread_type" => "research"}})

    {thread, prompt} = created(view, ctx.ws, "spec")

    assert {thread.title, thread.repo_path, prompt} ==
             {"My plan", ctx.root, "Inspect billing_worker.ex"}
  end

  test "a design uses the selected repository and anchors its brief to the file", ctx do
    view = search(ctx, "billing_worker")
    start(view, "design")
    view |> form("#start-work-from-file-form") |> render_submit()
    {thread, prompt} = created(view, ctx.ws, "design")
    assert thread.repo_path == ctx.root
    assert File.dir?(thread.design_package_path)
    assert prompt =~ "@#{ctx.repo_name}/lib/billing_worker.ex"
  end

  test "a run can only start work from the same file version in its workspace", ctx do
    alias FactoryHarnessUiWeb.ThreadLive.FileWork
    clone = ctx.root <> "-run"
    on_exit(fn -> File.rm_rf!(clone) end)
    {_, 0} = System.cmd("git", ["init", "-q", "-b", "main", clone])
    {:ok, run} = Threads.create_run(ctx.thread, %{checkout_dir: clone})

    checkout =
      FactoryHarnessUi.WorkspaceFiles.checkouts(ctx.ws.id) |> Enum.find(&(&1.run_id == run.id))

    relative = "lib/billing_worker.ex"
    source = Path.join(ctx.root, relative)
    copy = Path.join(clone, relative)
    File.mkdir_p!(Path.dirname(copy))
    File.cp!(source, copy)
    modal = FileWork.open(ctx.ws, checkout.id, relative, "2-3", "spec", nil)
    assert modal.repo_path == ctx.root
    assert modal.prompt =~ "@#{ctx.repo_name}/lib/billing_worker.ex:2-3"
    File.write!(source, "new version")
    refute FileWork.current?(ctx.ws, modal)
    refute FileWork.open(ctx.ws, checkout.id, relative, "2-3", "spec", modal.hash)
    File.cp!(source, copy)
    refute FileWork.open(ctx.ws, checkout.id, relative, "2-3", "spec", modal.hash)
  end

  test "a delayed submission cannot follow a workspace change", ctx do
    {:ok, other} = Workspaces.create_workspace(%{name: "Different", repo_paths: [ctx.other]})
    view = search(ctx, "billing_worker")
    start(view, "research")
    render_patch(view, ~p"/workspaces/#{other.id}")
    render_submit(view, "create_work_from_file", %{"work" => %{"title" => "Delayed"}})
    refute Enum.any?(Threads.list_threads(other.id), &(&1.title == "Delayed"))
  end

  test "a removed checkout cannot receive work from an open form", ctx do
    view = search(ctx, "billing_worker")
    start(view, "spec")
    {:ok, _} = Workspaces.update_workspace(ctx.ws, %{repo_paths: [ctx.other]})
    render_submit(view, "create_work_from_file", %{"work" => %{"title" => "Gone"}})
    refute Enum.any?(Threads.list_threads(ctx.ws.id), &(&1.title == "Gone"))
  end

  test "search results keep a single primary CTA and files/diff views render mobile desktop-recommended notices with zero inline styles",
       ctx do
    view = search(ctx, "billing_worker")
    search_html = render(view)
    assert has_element?(view, "#search-start-work-toggle.bg-cta")
    refute has_element?(view, "#search-form button[type='submit'].bg-cta")
    refute search_html =~ "style=\""

    # Open file into Files reader and verify zero inline style= + mobile edit guard when editing
    view |> element("#search-preview-open-btn") |> render_click()
    render_async(view)
    reader_html = render(view)
    assert has_element?(view, "#wb-start-work-toggle")
    refute reader_html =~ "style=\""

    view |> element("#wb-edit-file-btn") |> render_click()
    assert has_element?(view, "#wb-mobile-editor-notice")
  end
end
