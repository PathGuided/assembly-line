defmodule FactoryHarnessUiWeb.GlobalActivityLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Repo, Threads, Workspaces}
  alias FactoryHarnessUi.Threads.Thread

  defp state(view), do: :sys.get_state(view.pid).socket.assigns

  # mix test --only activity_reply test/factory_harness_ui_web/live/global_activity_live_test.exs
  @tag :activity_reply
  test "cross-workspace replies stay read until new activity arrives",
       %{conn: conn} do
    {:ok, ws1} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor"]})

    {:ok, ws2} =
      Workspaces.create_workspace(%{name: "TransitOPS Core", repo_paths: ["/tmp/transit"]})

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

    previous = Application.fetch_env(:factory_harness_ui, :local_env_opts)

    on_exit(fn ->
      case previous do
        {:ok, opts} -> Application.put_env(:factory_harness_ui, :local_env_opts, opts)
        :error -> Application.delete_env(:factory_harness_ui, :local_env_opts)
      end
    end)

    Application.put_env(:factory_harness_ui, :local_env_opts,
      probe_github: true,
      find_executable: fn
        "gh" -> "gh"
        _ -> nil
      end,
      cmd_runner: fn "gh", _, _ -> {"local-user", 0} end
    )

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws1.id}/threads/#{t1.id}")
    render_async(view)

    send(
      view.pid,
      {:pathguided_account, %{"user" => %{"id" => "sample", "name" => "Cloud User"}}}
    )

    view |> element("#rail-activity-btn") |> render_click()

    assert state(view).activity_selected_id == t1.id

    assert state(view).activity_previews[t1.id].body =~
             "Paused before migrating webhook_deliveries"

    view |> element("#activity-item-#{t2.id}") |> render_click()
    assert state(view).activity_selected_id == t2.id
    assert state(view).activity_previews[t2.id].body =~ "Root cause traced to indexer"
    assert t2.id in state(view).unread_thread_ids
    Threads.subscribe_thread(t2.id)

    view
    |> form("#activity-quick-reply-form", reply: %{body: "Split batches to 50 rows please."})
    |> render_submit()

    id = t2.id
    assert_receive {:message_created, ^id, %{body: "Split batches to 50 rows please."}}

    assert %{author: "@local-user", body: "Split batches to 50 rows please."} =
             List.last(Threads.list_messages(id))

    assert state(view).view_mode == :activity
    refute id in state(view).unread_thread_ids
    refute id in Threads.unread_thread_ids_for_workspace(ws2.id)
    refute Map.has_key?(state(view).activity_previews, id)

    {:ok, _} = Threads.create_message(t2, %{role: "planner", author: "Planner", body: "Done"})
    assert id in state(view).unread_thread_ids
    view |> element("#activity-ws-filter-#{ws2.id}") |> render_click()
    assert state(view).activity_selected_id == id
    view |> element("#activity-side-filter-running") |> render_click()
    assert state(view).activity_visible_items == []
    view |> element("#activity-reset-filters-btn") |> render_click()
    assert state(view).activity_selected_id == t1.id
  end

  # mix test --only activity_account test/factory_harness_ui_web/live/global_activity_live_test.exs
  @tag :activity_account
  test "an account change removes linked previews and prevents stale read actions", %{conn: conn} do
    {:ok, local} = Workspaces.create_workspace(%{name: "Local", repo_paths: ["/tmp/local"]})
    {:ok, other} = Workspaces.create_workspace(%{name: "Team", repo_paths: ["/tmp/team"]})
    {:ok, home} = Threads.create_thread(local, %{title: "Home"})
    {:ok, thread} = Threads.create_thread(other, %{title: "Private", status: "blocked"})

    {:ok, _} =
      Threads.create_message(thread, %{role: "planner", author: "Planner", body: "Private"})

    past = DateTime.add(DateTime.utc_now(), -120, :second) |> DateTime.truncate(:second)
    thread |> Ecto.Changeset.change(last_read_at: past) |> Repo.update!()

    {:ok, view, _} = live(conn, ~p"/workspaces/#{local.id}/threads/#{home.id}")
    render_click(view, "open_activity")
    assert state(view).activity_previews[thread.id].body == "Private"

    other
    |> Ecto.Changeset.change(sync_mode: "linked", cloud_user_id: Ecto.UUID.generate())
    |> Repo.update!()

    render_click(view, "mark_activity_read", %{"id" => thread.id})
    assert Threads.get_thread(thread.id).last_read_at == past
    send(view.pid, {:pathguided_account, nil})
    assert state(view).global_activity_items == []
    assert state(view).activity_previews == %{}
    assert state(view).global_needs_count == 0
    render_click(view, "mark_all_activity_read")
    assert Threads.get_thread(thread.id).last_read_at == past
  end

  # mix test --only activity_target test/factory_harness_ui_web/live/global_activity_live_test.exs
  @tag :activity_target
  test "live arrivals keep the reply target and bulk read leaves General unread", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Demo", repo_paths: ["/tmp/demo"]})
    {:ok, home} = Threads.create_thread(ws, %{title: "Home"})
    {:ok, general} = Threads.ensure_general_thread(ws)
    {:ok, target} = Threads.create_thread(ws, %{title: "Research", thread_type: "research"})
    past = DateTime.add(DateTime.utc_now(), -120, :second) |> DateTime.truncate(:second)
    Repo.update_all(Thread, set: [last_read_at: past])

    for t <- [general, target] do
      {:ok, _} = Threads.create_message(t, %{role: "planner", author: "Planner", body: "Update"})
    end

    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{home.id}")
    render_click(view, "open_activity")
    assert state(view).activity_selected_id == target.id
    {:ok, urgent} = Threads.create_thread(ws, %{title: "Urgent", status: "blocked"})
    assert hd(state(view).global_activity_items).id == urgent.id
    assert state(view).activity_selected_id == target.id

    render_submit(view, "send_activity_quick_reply", %{
      "reply" => %{"thread_id" => urgent.id, "body" => "Wrong destination"}
    })

    assert Threads.list_messages(urgent.id) == []
    render_click(view, "mark_all_activity_read")
    assert general.id in state(view).unread_thread_ids
    refute target.id in state(view).unread_thread_ids
    assert Threads.unread_thread_ids_for_workspace(ws.id) == MapSet.new([general.id])
  end

  test "mobile triage filter strip filters items and keeps single primary CTA with zero inline styles",
       %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Harbor Auth", repo_paths: ["/tmp/harbor"]})
    {:ok, home} = Threads.create_thread(ws, %{title: "Home"})

    {:ok, blocked} =
      Threads.create_thread(ws, %{title: "Token rotation", status: "waiting_decision"})

    {:ok, _} =
      Threads.create_message(blocked, %{
        role: "builder",
        author: "Builder",
        body: "Choose 30s or 45s."
      })

    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{home.id}")
    render_click(view, "open_activity")
    html = render(view)

    assert has_element?(view, "#activity-mobile-filters")
    assert has_element?(view, "#activity-mobile-filter-needs")
    assert length(Regex.scan(~r/bg-cta text-white/, html)) <= 1
    refute html =~ "style=\""

    render_click(view, "set_activity_workspace", %{"workspace_id" => to_string(ws.id)})
    assert state(view).activity_workspace_id == ws.id
    view |> element("#activity-mobile-clear-workspace") |> render_click()
    assert is_nil(state(view).activity_workspace_id)

    view |> element("#activity-mobile-filter-running") |> render_click()
    assert has_element?(view, "#activity-empty-slate")

    view |> element("#activity-mobile-filter-all") |> render_click()
    assert has_element?(view, "#activity-item-#{blocked.id}")
  end
end
