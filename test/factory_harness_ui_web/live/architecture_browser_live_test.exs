defmodule FactoryHarnessUiWeb.ArchitectureBrowserLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Credentials, Threads, WorkspaceFiles, Workspaces}
  alias FactoryHarnessUi.Architecture.{Maintenance, Publication, Store}

  defmodule TestRuntime do
    def run_planner(_thread, _prompt, _options), do: {:ok, self()}
    def run_active?(_id), do: false
    def planner_active?(_id), do: false
  end

  setup do
    env(:runtime_module, TestRuntime)

    temp = Path.join(System.tmp_dir!(), "arch-browser-" <> Ecto.UUID.generate())
    root = Path.join(temp, "acme-api")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(temp) end)

    env(:state_dir, Path.join(temp, "state"))
    env(:credential_store, {:local_file, Path.join(temp, "credentials.json")})
    {:ok, :local_file} = Credentials.put_key(:openrouter, "fixture-local-utility-key")

    git(root, ~w(init -q -b main))
    write(root, "README.md", "# Acme API\n")
    write(root, "docs/notes.md", "# Internal notes\n")
    write(root, "lib/billing/card.ex", "defmodule Billing.Card do\n  def charge, do: :ok\nend\n")
    write(root, "lib/catalog/items.ex", "defmodule Catalog.Items do\n  def list, do: []\nend\n")
    git(root, ~w(add .))
    git(root, ~w(commit -qm initial))

    {:ok, ws} = Workspaces.create_workspace(%{name: "Acme Workspace", repo_paths: [root]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "General work", repo_path: root})
    [checkout] = WorkspaceFiles.checkouts(ws.id)

    %{ws: ws, thread: thread, root: root, temp: temp, checkout: checkout}
  end

  defp open_architecture(conn, ws, thread) do
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    render_click(view, "open_workspace_view", %{"view" => "architecture"})
    render_async(view)
    view
  end

  test "when analysis is off and no docs are published, hides code directories and offers clear setup flow",
       %{conn: conn, ws: ws, thread: thread} do
    view = open_architecture(conn, ws, thread)
    html = render(view)

    assert has_element?(view, "#arch-state-off")
    assert has_element?(view, "#arch-sidebar-empty")
    assert has_element?(view, "#arch-enable-btn")
    refute html =~ "Module guides"
    refute html =~ "lib/billing"
    refute html =~ "lib/catalog"
    refute html =~ "README.md"
    refute html =~ "docs/notes.md"
    refute html =~ "style=\""

    view |> element("#arch-enable-btn") |> render_click()
    assert has_element?(view, "#arch-approval-panel")
    assert has_element?(view, "#arch-start-analysis-btn")

    view |> element("#arch-cancel-approval-btn") |> render_click()
    refute has_element?(view, "#arch-approval-panel")
    assert has_element?(view, "#arch-state-off")
  end

  test "shows prerequisite notice instead of enable button when repo has no default branch", %{
    conn: conn,
    temp: temp
  } do
    empty_repo = Path.join(temp, "empty-repo")
    File.mkdir_p!(empty_repo)
    git(empty_repo, ~w(init -q -b feature-only))
    write(empty_repo, "lib/sample.ex", "defmodule Sample do\nend\n")

    {:ok, ws} = Workspaces.create_workspace(%{name: "Empty Repo WS", repo_paths: [empty_repo]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Init", repo_path: empty_repo})

    view = open_architecture(conn, ws, thread)

    assert has_element?(view, "#arch-state-off")
    assert has_element?(view, "#arch-prereq-notice")
    refute has_element?(view, "#arch-enable-btn")
  end

  test "displays only published Markdown docs, auto-opens System overview, and navigates guides and citations",
       %{conn: conn, ws: ws, thread: thread, checkout: checkout} do
    publish_fixture(checkout)

    view = open_architecture(conn, ws, thread)
    html = render(view)

    assert has_element?(view, "#arch-doc-index")
    assert has_element?(view, "#arch-doc-billing")
    assert has_element?(view, "#arch-doc-catalog")
    assert has_element?(view, "#arch-overview-components")
    assert html =~ "index.md"
    assert html =~ "analysis/billing.md"
    assert html =~ "analysis/catalog.md"
    refute html =~ "Module guides"
    refute html =~ "README.md"
    refute html =~ "style=\""

    # Click a component card from System overview
    view |> element("#arch-overview-components button", "Billing") |> render_click()
    billing_html = render(view)
    assert billing_html =~ "Handles payment charges"
    assert billing_html =~ "analysis/billing.md"
    assert billing_html =~ "Catalog →"

    # Follow clickable dependency to Catalog guide
    view |> element("button", "Catalog →") |> render_click()
    assert render(view) =~ "Lists available products"

    # Follow source citation to live file and return to guide
    view
    |> element("button[phx-click='cite'][phx-value-path='lib/catalog/items.ex']")
    |> render_click()

    assert render(view) =~ "defmodule Catalog.Items"
    view |> element("button[phx-click='back']") |> render_click()
    assert render(view) =~ "Lists available products"
  end

  test "renders live running progress during analysis and auto-opens overview on completion", %{
    conn: conn,
    ws: ws,
    thread: thread,
    checkout: checkout
  } do
    parent = self()

    env(:utility_http_fun, fn _, _, payload ->
      input = List.last(payload["messages"])["content"] |> Jason.decode!()

      case input do
        %{"component" => "billing"} ->
          send(parent, {:analyzing_billing, self()})

          receive do
            :continue ->
              response(
                Jason.encode!(%{
                  guide: "Billing entry in `lib/billing/card.ex:1`.",
                  dependencies: ["catalog"]
                })
              )
          end

        %{"component" => "catalog"} ->
          response(
            Jason.encode!(%{
              guide: "Catalog entry in `lib/catalog/items.ex:1`.",
              dependencies: []
            })
          )

        _ ->
          response(
            Jason.encode!(%{
              targets: [
                %{slug: "billing", name: "Billing", files: [0]},
                %{slug: "catalog", name: "Catalog", files: [1]}
              ]
            })
          )
      end
    end)

    start_supervised!(Maintenance)

    view = open_architecture(conn, ws, thread)
    view |> element("#arch-enable-btn") |> render_click()
    view |> element("#arch-start-analysis-btn") |> render_click()

    assert_receive {:analyzing_billing, worker_pid}, 5_000

    # Reload architecture view while analysis is actively running
    view_running = open_architecture(conn, ws, thread)
    assert has_element?(view_running, "#arch-state-running")
    assert has_element?(view_running, "#arch-analysis-progress")

    send(worker_pid, :continue)
    wait_for_analysis_done(checkout)

    # Opening architecture now shows the generated Markdown docs immediately
    view_done = open_architecture(conn, ws, thread)
    assert has_element?(view_done, "#arch-doc-index")
    assert has_element?(view_done, "#arch-doc-billing")
    assert has_element?(view_done, "#arch-overview-components")
    refute has_element?(view_done, "#arch-state-running")
  end

  test "renders actionable recovery when analysis fails due to missing API key", %{
    conn: conn,
    ws: ws,
    thread: thread,
    temp: temp,
    checkout: checkout
  } do
    env(:credential_store, {:local_file, Path.join(temp, "missing-creds.json")})
    start_supervised!(Maintenance)

    assert {:ok, approval} = Maintenance.review(checkout)
    assert :ok = Maintenance.change(checkout, {:enable, approval.consent})
    assert {:error, :missing_api_key} = wait_for_analysis_done(checkout)

    view = open_architecture(conn, ws, thread)
    assert has_element?(view, "#arch-state-error")
    assert has_element?(view, "#arch-accounts-link[href='/accounts?workspace_id=#{ws.id}']")
  end

  test "renders scope-changed review CTA when remote or model changes after approval", %{
    conn: conn,
    ws: ws,
    thread: thread,
    root: root,
    checkout: checkout
  } do
    start_supervised!(Maintenance)

    assert {:ok, approval} = Maintenance.review(checkout)
    assert :ok = Maintenance.change(checkout, {:enable, approval.consent})
    wait_for_analysis_done(checkout)

    # Add origin remote so Snapshot.source/1 changes -> :scope_changed
    git(root, ["remote", "add", "origin", root])
    assert :ok = Maintenance.change(checkout, :check)
    assert {:error, :scope_changed} = wait_for_analysis_done(checkout)

    view = open_architecture(conn, ws, thread)
    assert has_element?(view, "#arch-state-error")
    assert has_element?(view, "#arch-review-changes-btn")
  end

  test "filters published Markdown guides when more than 6 exist and keeps guides readable when updates are off",
       %{conn: conn, ws: ws, thread: thread, checkout: checkout} do
    publish_many_fixture(checkout, 8)

    view = open_architecture(conn, ws, thread)
    assert has_element?(view, "#arch-guide-filter-form")
    assert has_element?(view, "#arch-doc-component-1")
    assert has_element?(view, "#arch-doc-component-8")
    assert render(view) =~ "Saved locally"

    view
    |> form("#arch-guide-filter-form", term: "component-7")
    |> render_change()

    assert has_element?(view, "#arch-doc-component-7")
    refute has_element?(view, "#arch-doc-component-1")
  end

  test "isolated run checkout explains architecture lives on main repo and switches cleanly", %{
    conn: conn,
    ws: ws,
    thread: thread,
    root: root,
    temp: temp
  } do
    clone = Path.join(temp, "run-clone")
    git(temp, ["clone", "-q", root, clone])
    {:ok, run} = Threads.create_run(thread, %{checkout_dir: clone})
    run_checkout = Enum.find(WorkspaceFiles.checkouts(ws.id), &(&1.run_id == run.id))

    view = open_architecture(conn, ws, thread)

    view
    |> form("#wb-checkout-form", checkout: run_checkout.id)
    |> render_change()

    render_async(view)
    assert has_element?(view, "#arch-state-run-checkout")
    assert has_element?(view, "#arch-switch-main-repo-btn")

    view |> element("#arch-switch-main-repo-btn") |> render_click()
    render_async(view)
    assert has_element?(view, "#arch-state-off")
  end

  test "Search settings link from Architecture opens Search settings drawer", %{
    conn: conn,
    ws: ws,
    thread: thread
  } do
    view = open_architecture(conn, ws, thread)

    view
    |> element("button[phx-click='open_search_settings']", "Search settings")
    |> render_click()

    assert render(view) =~ "Search settings"
    assert render(view) =~ "Repository search"
  end

  defp publish_fixture(checkout) do
    dir = Store.directory(checkout)
    on_exit(fn -> File.rm_rf!(dir) end)
    stage = {_, dest} = Publication.stage(checkout)

    File.write!(
      Path.join(dest, "analysis/billing.md"),
      "# Billing\n\nHandles payment charges in `lib/billing/card.ex:1`.\n"
    )

    File.write!(
      Path.join(dest, "analysis/catalog.md"),
      "# Catalog\n\nLists available products in `lib/catalog/items.ex:1`.\n"
    )

    manifest = %{
      "targets" => %{
        "billing" => %{
          "name" => "Billing",
          "files" => %{"lib/billing/card.ex" => "oid1"},
          "limits" => %{"lib/billing/card.ex" => 5},
          "dependencies" => ["catalog"],
          "trimmed" => 0
        },
        "catalog" => %{
          "name" => "Catalog",
          "files" => %{"lib/catalog/items.ex" => "oid2"},
          "limits" => %{"lib/catalog/items.ex" => 5},
          "dependencies" => [],
          "trimmed" => 0
        }
      },
      "excluded" => %{}
    }

    Publication.publish(
      checkout,
      stage,
      %{"branch" => "main", "commit" => "abc1234567890"},
      manifest
    )
  end

  defp publish_many_fixture(checkout, count) do
    dir = Store.directory(checkout)
    on_exit(fn -> File.rm_rf!(dir) end)
    stage = {_, dest} = Publication.stage(checkout)

    targets =
      for i <- 1..count, into: %{} do
        slug = "component-#{i}"
        File.write!(Path.join(dest, "analysis/#{slug}.md"), "# Component #{i}\n\nGuide #{i}.\n")

        {slug,
         %{
           "name" => "Component #{i}",
           "files" => %{"lib/billing/card.ex" => "oid#{i}"},
           "limits" => %{"lib/billing/card.ex" => 5},
           "dependencies" => [],
           "trimmed" => 0
         }}
      end

    Publication.publish(
      checkout,
      stage,
      %{"branch" => "main", "commit" => "def4567890123"},
      %{"targets" => targets, "excluded" => %{}}
    )
  end

  defp wait_for_analysis_done(checkout) do
    case :sys.get_state(Maintenance).active do
      {_, task} ->
        ref = Process.monitor(task.pid)
        assert_receive {:DOWN, ^ref, _, _, _}, 10_000

      nil ->
        :ok
    end

    Maintenance.status(checkout).state
  end

  defp response(text), do: {:ok, 200, %{"choices" => [%{"message" => %{"content" => text}}]}}

  defp git(dir, args) do
    {out, 0} =
      System.cmd(
        "git",
        [
          "-c",
          "user.name=Test",
          "-c",
          "user.email=test@example.org",
          "-c",
          "commit.gpgsign=false",
          "-c",
          "core.hooksPath=/dev/null" | args
        ],
        cd: dir
      )

    String.trim(out)
  end

  defp write(root, path, content) do
    file = Path.join(root, path)
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, content)
  end

  defp env(key, value) do
    previous = Application.fetch_env(:factory_harness_ui, key)
    Application.put_env(:factory_harness_ui, key, value)

    on_exit(fn ->
      case previous do
        {:ok, original} -> Application.put_env(:factory_harness_ui, key, original)
        _ -> Application.delete_env(:factory_harness_ui, key)
      end
    end)
  end
end
