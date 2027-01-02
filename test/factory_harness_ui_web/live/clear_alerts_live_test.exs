defmodule FactoryHarnessUiWeb.ClearAlertsLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Epics, Threads, Workspaces}
  alias FactoryHarnessUiWeb.ThreadLive.Helpers

  defp state(view), do: :sys.get_state(view.pid).socket.assigns

  defp create_blocked_thread_with_run!(ws, opts \\ []) do
    slug = Keyword.get(opts, :slug, "blocked-review-cap")
    title = Keyword.get(opts, :title, "Blocked review cap")

    reason =
      Keyword.get(
        opts,
        :reason,
        "The work needs another review, but the run has used its two reviews. Resuming the run does not add reviews. Check the changes yourself."
      )

    {:ok, thread} =
      Threads.create_thread(ws, %{
        title: title,
        slug: slug,
        status: "blocked"
      })

    {:ok, run} =
      Threads.create_run(thread, %{
        status: "blocked",
        builder_model: "tencent/hy4.1-flash",
        reviewer_model: "meta/muse-ember-1.1",
        result_json: %{
          "outcome" => "blocked",
          "reason" => reason,
          "resumable" => false,
          "reviewed" => true,
          "reviews" => 2
        }
      })

    {:ok, _msg} =
      Threads.create_message(thread, %{
        role: "system",
        author: "Factory Harness",
        kind: "result",
        body: reason,
        metadata: %{
          "run_id" => run.id,
          "outcome" => "blocked",
          "reason" => reason,
          "resumable" => false,
          "reviewed" => true,
          "reviews" => 2
        }
      })

    {thread, run}
  end

  # mix test --only alert_refresh test/factory_harness_ui_web/live/clear_alerts_live_test.exs
  @tag :alert_refresh
  test "clearing an alert from the run pane clears the banner, header, sidebar, rail, and epic lane and persists across reload",
       %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Alert Ops", repo_paths: ["/tmp/alert-ops"]})
    {thread, run} = create_blocked_thread_with_run!(ws)
    {:ok, epic} = Epics.create_epic(ws, %{title: "Review"})
    {:ok, thread} = Epics.attach_thread_to_epic(epic, thread)

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}")
    render_async(view)

    assert has_element?(view, "#blocked-run-banner")
    assert has_element?(view, "#blocked-banner-clear-alert")
    assert has_element?(view, "#thread-header-clear-alert")
    assert has_element?(view, "#run-pane-clear-alert")
    assert has_element?(view, "#rail-needs-badge")
    assert state(view).global_needs_count == 1
    assert [%{needs_you_count: 1}] = state(view).epic_rollups
    assert Epics.status_lane(thread, latest_run: run, check_live: false) == :needs_you

    view |> element("#run-pane-clear-alert") |> render_click()

    reloaded = Threads.get_thread!(thread.id)
    assert %DateTime{} = reloaded.alert_cleared_at
    assert reloaded.status == "blocked"
    refute Helpers.needs_attention?(reloaded)
    assert Epics.status_lane(reloaded, latest_run: run, check_live: false) == :explore_draft

    refute has_element?(view, "#blocked-run-banner")
    refute has_element?(view, "#thread-header-clear-alert")
    refute has_element?(view, "#run-pane-clear-alert")
    refute has_element?(view, "#rail-needs-badge")
    assert has_element?(view, "#thread-header-cleared-pill")
    assert state(view).global_needs_count == 0
    assert [%{needs_you_count: 0}] = state(view).epic_rollups
    refute thread.id in state(view).unread_thread_ids

    # Persists across a fresh mount
    {:ok, reloaded_view, _html} =
      live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}")

    render_async(reloaded_view)
    refute has_element?(reloaded_view, "#blocked-run-banner")
    refute has_element?(reloaded_view, "#rail-needs-badge")
    assert state(reloaded_view).global_needs_count == 0
  end

  # mix test --only alert_refresh test/factory_harness_ui_web/live/clear_alerts_live_test.exs
  @tag :alert_refresh
  test "a run holding the pre-clear decision still raises its next alert" do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Decisions", repo_paths: ["/tmp/decisions"]})
    {:ok, waiting} = Threads.create_thread(ws, %{title: "Decision", status: "waiting_decision"})
    {:ok, cleared} = Threads.clear_thread_alert(waiting)

    {:ok, _} = Threads.update_thread_status(waiting, "waiting_decision")
    assert Threads.get_thread!(waiting.id).alert_cleared_at == cleared.alert_cleared_at

    {:ok, working} = Threads.update_thread_status(waiting, "working")
    {:ok, _} = Threads.update_thread_status(working, "blocked")
    assert Helpers.needs_attention?(Threads.get_thread!(waiting.id))
    {:ok, cleared_again} = Threads.clear_thread_alert(waiting.id)
    {:ok, duplicate} = Threads.update_thread_status(working, "blocked")
    assert duplicate.alert_revision == cleared_again.alert_revision
    assert Threads.get_thread!(waiting.id).alert_cleared_at == cleared_again.alert_cleared_at
  end

  test "clearing an alert from the blocked banner works and re-alerts automatically on a new status transition",
       %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Realert Ops", repo_paths: ["/tmp/realert"]})
    {thread, run} = create_blocked_thread_with_run!(ws, slug: "realert-thread")

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    render_async(view)

    assert has_element?(view, "#blocked-banner-clear-alert")
    view |> element("#blocked-banner-clear-alert") |> render_click()

    cleared = Threads.get_thread!(thread.id)
    assert %DateTime{} = cleared.alert_cleared_at
    refute has_element?(view, "#blocked-run-banner")

    # Idempotent same-status write (e.g. startup reconciliation) preserves cleared state
    {:ok, still_cleared} = Threads.update_thread_status(cleared, "blocked")
    assert still_cleared.alert_cleared_at == cleared.alert_cleared_at
    refute Helpers.needs_attention?(still_cleared)

    # A real status transition (starting a new run -> working -> blocked) re-enables alerting
    {:ok, working} = Threads.update_thread_status(still_cleared, "working")
    assert is_nil(working.alert_cleared_at)

    {:ok, reblocked} = Threads.update_thread_status(working, "blocked")
    assert is_nil(reblocked.alert_cleared_at)
    assert Helpers.needs_attention?(reblocked)
    assert Epics.status_lane(reblocked, latest_run: run, check_live: false) == :needs_you

    # Clearing again and hitting an unsafe verification also re-enables alerting
    {:ok, cleared_again} = Threads.clear_thread_alert(reblocked)
    refute Helpers.needs_attention?(cleared_again)
    :ok = Threads.reset_thread_alert(cleared_again.id)
    assert Helpers.needs_attention?(Threads.get_thread!(thread.id))
  end

  test "Global Activity supports clearing a single alert and clearing all scoped alerts", %{
    conn: conn
  } do
    {:ok, ws1} = Workspaces.create_workspace(%{name: "Alpha WS", repo_paths: ["/tmp/alpha"]})
    {:ok, ws2} = Workspaces.create_workspace(%{name: "Beta WS", repo_paths: ["/tmp/beta"]})

    {t1, _run1} =
      create_blocked_thread_with_run!(ws1, slug: "alpha-blocked", title: "Alpha blocked")

    {:ok, t2} =
      Threads.create_thread(ws1, %{
        title: "Alpha ready",
        slug: "alpha-ready",
        status: "review"
      })

    {:ok, t3} =
      Threads.create_thread(ws2, %{
        title: "Beta waiting",
        slug: "beta-waiting",
        status: "waiting_decision"
      })

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws1.id}/threads/#{t1.id}")
    render_async(view)

    view |> element("#rail-activity-btn") |> render_click()
    assert state(view).global_needs_count == 3
    assert has_element?(view, "#activity-clear-all-alerts-btn")
    assert has_element?(view, "#activity-clear-alert-btn")

    # Select t1 explicitly and clear just its alert
    view |> element("#activity-item-#{t1.id}") |> render_click()
    view |> element("#activity-clear-alert-btn") |> render_click()

    assert %DateTime{} = Threads.get_thread!(t1.id).alert_cleared_at
    assert state(view).global_needs_count == 2
    refute t1.id in state(view).unread_thread_ids

    # Filter to Alpha WS and clear all alerts in Alpha only (leaves Beta untouched)
    view |> element("#activity-ws-filter-#{ws1.id}") |> render_click()
    assert has_element?(view, "#activity-clear-all-alerts-btn")
    view |> element("#activity-clear-all-alerts-btn") |> render_click()

    assert %DateTime{} = Threads.get_thread!(t2.id).alert_cleared_at
    assert is_nil(Threads.get_thread!(t3.id).alert_cleared_at)
    assert state(view).global_needs_count == 1
    refute has_element?(view, "#activity-clear-all-alerts-btn")

    # Clear workspace filter and clear the remaining Beta alert
    view |> element("#activity-reset-filters-btn") |> render_click()
    assert has_element?(view, "#activity-clear-all-alerts-btn")
    view |> element("#activity-clear-all-alerts-btn") |> render_click()

    assert %DateTime{} = Threads.get_thread!(t3.id).alert_cleared_at
    assert state(view).global_needs_count == 0
    refute has_element?(view, "#rail-needs-badge")
  end

  test "a delayed clear cannot mark a newer alert read", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Waiting", repo_paths: ["/tmp/waiting"]})
    {old, _} = create_blocked_thread_with_run!(ws)
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{old.id}")
    render_async(view)
    render_click(view, "open_activity")
    {:ok, working} = Threads.update_thread_status(old, "working")
    {:ok, _new_block} = Threads.update_thread_status(working, "blocked")
    render_async(view)
    before_click = Threads.get_thread!(old.id)

    render_click(view, "clear_activity_alert", %{
      "id" => to_string(old.id),
      "revision" => old.alert_revision
    })

    current = Threads.get_thread!(old.id)
    assert current.last_read_at == before_click.last_read_at
    assert Helpers.needs_attention?(current)

    render_click(view, "clear_all_activity_alerts", %{
      "alerts" => "#{old.id}:#{old.alert_revision}"
    })

    assert Helpers.needs_attention?(Threads.get_thread!(old.id))
  end

  test "a stale thread struct cannot dismiss a new review" do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Review", repo_paths: ["/tmp/review"]})
    {old, _} = create_blocked_thread_with_run!(ws)
    {:ok, _} = Threads.update_thread_status(old, "review")
    assert {:error, :stale_alert} = Threads.clear_thread_alert(old)
    :ok = Threads.clear_thread_alerts([old])
    current = Threads.get_thread!(old.id)
    assert current.last_read_at == old.last_read_at
    assert Helpers.needs_attention?(current)
  end

  test "inline repo retarget and builder error alerts can be dismissed", %{conn: conn} do
    repo_dir =
      Path.join(System.tmp_dir!(), "pal_dismiss_err_#{System.unique_integer([:positive])}")

    File.mkdir_p!(repo_dir)
    on_exit(fn -> File.rm_rf!(repo_dir) end)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Dismiss WS", repo_paths: [repo_dir]})

    {:ok, thread} =
      Threads.create_thread(ws, %{
        title: "Stale repo thread",
        slug: "stale-repo-thread",
        repo_path: "/tmp/nonexistent-archived-repo-#{System.unique_integer([:positive])}"
      })

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    render_async(view)

    # Trigger an invalid repo retarget error and dismiss it
    render_submit(view, "retarget_thread_repo", %{"repo_path" => "/tmp/not-bound-repo"})
    assert has_element?(view, "#thread-repo-retarget-error")
    assert has_element?(view, "#dismiss-thread-repo-error-btn")

    view |> element("#dismiss-thread-repo-error-btn") |> render_click()
    refute has_element?(view, "#thread-repo-retarget-error")

    # Dismissing builder_error succeeds cleanly
    render_click(view, "dismiss_builder_error")
    assert is_nil(state(view).builder_error)
  end
end
