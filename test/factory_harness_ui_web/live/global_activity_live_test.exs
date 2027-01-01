defmodule FactoryHarnessUiWeb.GlobalActivityLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Repo, Threads, Workspaces}
  alias FactoryHarnessUi.Threads.Thread

  test "Global Activity Concept A triages across workspaces, previews context, marks read, and sends quick reply",
       %{conn: conn} do
    {:ok, ws1} = Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor"]})
    {:ok, ws2} = Workspaces.create_workspace(%{name: "TransitOPS Core", repo_paths: ["/tmp/transit"]})

    {:ok, t1} =
      Threads.create_thread(ws1, %{
        title: "Webhook retry backoff",
        slug: "webhook-retry-backoff",
        status: "waiting_decision"
      })

    {:ok, _} =
      Threads.create_message(t1, %{
        role: "builder",
        author: "Kimi K2.5",
        body: "Paused before migrating webhook_deliveries — choose option 1 or 2."
      })

    {:ok, t2} =
      Threads.create_thread(ws2, %{
        title: "SQLite WAL contention",
        slug: "sqlite-wal-contention",
        thread_type: "research"
      })

    # Make t2 unread by stamping last_read_at in the past before creating a message
    past = DateTime.add(DateTime.utc_now(), -120, :second) |> DateTime.truncate(:second)
    Repo.update_all(Thread, set: [last_read_at: past])

    {:ok, _} =
      Threads.create_message(t2, %{
        role: "planner",
        author: "Claude Sonnet",
        body: "Root cause traced to indexer write lock batching."
      })

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws1.id}/threads/#{t1.id}")
    view |> element("#rail-activity-btn") |> render_click()

    assert has_element?(view, "#activity-view")
    assert has_element?(view, "#activity-queue")
    assert has_element?(view, "#activity-preview")
    assert has_element?(view, "#activity-item-#{t1.id}")
    assert has_element?(view, "#activity-item-#{t2.id}")

    # Default selection is highest-priority Needs Attention item (t1)
    assert view |> element("#activity-preview") |> render() =~
             "Paused before migrating webhook_deliveries"

    # Switch live preview to t2 without leaving Global Activity
    view |> element("#activity-item-#{t2.id}") |> render_click()
    assert view |> element("#activity-preview") |> render() =~ "Root cause traced to indexer"
    assert has_element?(view, "#activity-mark-read-btn", "Mark read")

    # Send inline quick reply to t2 without leaving Activity
    view
    |> form("#activity-quick-reply-form", reply: %{body: "Split batches to 50 rows please."})
    |> render_submit()

    assert has_element?(view, "#activity-quick-reply-confirmed")
    assert Enum.any?(Threads.list_messages(t2.id), &(&1.body == "Split batches to 50 rows please."))

    # Filter by workspace to ws2 and verify t1 is filtered out, then reset
    view |> element("#activity-ws-filter-#{ws2.id}") |> render_click()
    refute has_element?(view, "#activity-item-#{t1.id}")

    view |> element("#activity-side-filter-running") |> render_click()
    assert has_element?(view, "#activity-empty-slate")
    view |> element("#activity-reset-filters-btn") |> render_click()
    assert has_element?(view, "#activity-item-#{t1.id}")
  end
end
