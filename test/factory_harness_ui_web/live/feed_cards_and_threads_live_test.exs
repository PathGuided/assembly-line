defmodule FactoryHarnessUiWeb.FeedCardsAndThreadsLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{SpecFiles, Threads, Workspaces}

  setup do
    tmp = Path.join(System.tmp_dir!(), "pal_feed_cards_#{System.unique_integer([:positive])}")
    repo_dir = Path.join(tmp, "factory-ui")
    File.mkdir_p!(repo_dir)
    old_state = Application.get_env(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, Path.join(tmp, "state"))

    on_exit(fn ->
      if old_state,
        do: Application.put_env(:factory_harness_ui, :state_dir, old_state),
        else: Application.delete_env(:factory_harness_ui, :state_dir)

      File.rm_rf!(tmp)
    end)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Factory UI", repo_paths: [repo_dir]})
    %{ws: ws, repo_dir: repo_dir}
  end

  test "feed uses full-width layout, square left-accent rails, inline audio icon, and warm quiet cue",
       %{conn: conn, ws: ws, repo_dir: repo_dir} do
    {:ok, thread} = Threads.create_thread(ws, %{title: "App voice", repo_path: repo_dir})

    {:ok, _} =
      SpecFiles.write_file(
        thread,
        "spec.md",
        "# Assistant message voice readback\n\nSpeak summaries on demand.\n\n- REQ-1 Normalize markdown before synthesis.\n"
      )

    {:ok, quiet_msg} =
      Threads.create_message(thread, %{
        role: "user",
        author: "Alex Chen",
        kind: "chat",
        body: "Keep the Web Speech fallback behind a single client hook.",
        metadata: %{"router_disposition" => "stay_quiet", "router_reason" => "Team discussion"}
      })

    {:ok, ai_msg} =
      Threads.create_message(thread, %{
        role: "planner",
        author: "HY4.1 Flash",
        kind: "chat",
        body: "Folded Alex's graceful-hide rule into the voice readback spec and normalized markdown before synthesis.",
        metadata: %{"exit_code" => 0}
      })

    {:ok, proposal_msg} =
      Threads.create_message(thread, %{
        role: "system",
        author: "Factory Harness",
        kind: "action_proposal",
        body: "Update spec.md with readback acceptance criteria",
        metadata: %{
          "kind" => "create_spec",
          "title" => "Update spec.md with readback acceptance criteria",
          "proposal_status" => "pending"
        }
      })

    {:ok, run} =
      Threads.create_run(thread, %{
        status: "finished",
        builder_model: "hy4.1-flash",
        cost_usd: 1.84
      })

    {:ok, _result_msg} =
      Threads.create_message(thread, %{
        role: "system",
        author: "Factory Harness",
        kind: "result",
        body: "All checks passed.",
        metadata: %{
          "run_id" => run.id,
          "outcome" => "finished",
          "reviewed" => true,
          "reviews" => 1,
          "cost_usd" => 1.84,
          "diff_files" => [
            %{"path" => "assets/js/readback.mjs", "additions" => 42, "deletions" => 5}
          ]
        }
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Full-width composer & feed (no narrow centered 760px / 640px islands)
    assert has_element?(view, "[data-composer-root].w-full")
    refute html =~ ~s(max-w-[760px])

    # Single-border rails are square (no rounded-panel on left-accent cards)
    assert has_element?(view, "#action-proposal-#{proposal_msg.id}.border-l-\\[3px\\]")
    assert has_element?(view, "#run-card-#{run.id} section.border-l-\\[3px\\]")

    # Subtle inline readback hook sits inside the message header row (h3)
    assert has_element?(view, "#message-#{ai_msg.id} h3 #readback-#{ai_msg.id}")

    # Warm quiet-router whisper
    assert has_element?(view, "#message-#{quiet_msg.id}", "Context noted")
    assert has_element?(view, "#message-#{quiet_msg.id} button", "Ask AI to weigh in")

    # Single H1 & at most one primary CTA invariant
    assert length(Regex.scan(~r/<h1\b/, html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, html)) <= 1
  end

  test "local reactions toggle and persist cleanly on any message", %{
    conn: conn,
    ws: ws,
    repo_dir: repo_dir
  } do
    {:ok, thread} = Threads.create_thread(ws, %{title: "Reactions check", repo_path: repo_dir})

    {:ok, msg} =
      Threads.create_message(thread, %{
        role: "planner",
        author: "HY4.1 Flash",
        kind: "chat",
        body: "Reactions should work in both local and cloud workspaces."
      })

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Open quick emoji picker from message toolbar
    view
    |> element("#message-#{msg.id} button[phx-click='toggle_reaction_picker']")
    |> render_click()

    assert has_element?(view, "#reaction-picker-#{msg.id}")

    # Add 🚀 reaction
    view
    |> element("#reaction-picker-#{msg.id} button[phx-value-emoji='🚀']")
    |> render_click()

    refute has_element?(view, "#reaction-picker-#{msg.id}")

    assert has_element?(
             view,
             "#message-#{msg.id} button[phx-click='toggle_reaction'][phx-value-emoji='🚀'][aria-pressed='true']",
             "1"
           )

    # Toggle 🚀 off
    view
    |> element("#message-#{msg.id} button[phx-click='toggle_reaction'][phx-value-emoji='🚀']")
    |> render_click()

    refute has_element?(
             view,
             "#message-#{msg.id} button[phx-click='toggle_reaction'][phx-value-emoji='🚀']"
           )
  end

  test "any channel message can open a Message Thread, post replies, and optionally broadcast to channel",
       %{conn: conn, ws: ws, repo_dir: repo_dir} do
    {:ok, thread} = Threads.create_thread(ws, %{title: "Thread replies", repo_path: repo_dir})

    {:ok, parent} =
      Threads.create_message(thread, %{
        role: "user",
        author: "Ryan Mahoney",
        kind: "chat",
        body: "Should playback stop automatically when switching channels?"
      })

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Open thread pane from floating hover toolbar Reply button
    view
    |> element("#message-#{parent.id} button[phx-click='open_message_thread']")
    |> render_click()

    assert has_element?(view, "#message-thread-pane")
    assert has_element?(view, "#message-thread-reply-form")

    # Post thread-only reply (stays in thread pane, not duplicated in main channel feed)
    view
    |> form("#message-thread-reply-form", %{
      "reply" => %{
        "parent_id" => to_string(parent.id),
        "body" => "Yes — stop audio cleanly on navigation."
      }
    })
    |> render_submit()

    assert has_element?(view, "#message-thread-replies", "Yes — stop audio cleanly on navigation.")
    assert has_element?(view, "#message-thread-bar-#{parent.id}", "1 reply")
    refute has_element?(view, "ol[aria-label='Messages']", "Yes — stop audio cleanly on navigation.")

    # Post a broadcast reply (appears in both thread pane AND main channel feed)
    view
    |> form("#message-thread-reply-form", %{
      "reply" => %{
        "parent_id" => to_string(parent.id),
        "body" => "Confirmed in spec.md!",
        "broadcast" => "true"
      }
    })
    |> render_submit()

    assert has_element?(view, "#message-thread-bar-#{parent.id}", "2 replies")
    assert has_element?(view, "ol[aria-label='Messages']", "Confirmed in spec.md!")
  end

  # mix test --only reply_navigation test/factory_harness_ui_web/live/feed_cards_and_threads_live_test.exs
  @tag :reply_navigation
  test "switching from a run clears its URL and stale replies cannot target a deleted parent",
       %{conn: conn, ws: ws, repo_dir: repo_dir} do
    {:ok, thread} = Threads.create_thread(ws, %{title: "Review", repo_path: repo_dir})
    {:ok, run} = Threads.create_run(thread, %{status: "finished", builder_model: "builder"})

    {:ok, parent} =
      Threads.create_message(thread, %{role: "user", author: "You", body: "Question"})

    path = ~p"/workspaces/#{ws.id}/threads/#{thread.id}"
    {:ok, view, _} = live(conn, path <> "?run=#{run.id}")
    render_click(view, "open_message_thread", %{"id" => to_string(parent.id)})
    assert_patch(view, path)

    params = %{"reply" => %{"parent_id" => to_string(parent.id), "body" => "First reply"}}
    render_submit(view, "send_thread_reply", params)
    assert [_, reply] = Threads.list_messages(thread.id)
    assert reply.metadata["reply_to_message_id"] == parent.id

    assert {:ok, _} = Threads.soft_delete_message(parent)
    render_submit(view, "send_thread_reply", params)
    assert [%{deleted_at: deleted_at}, ^reply] = Threads.list_messages(thread.id)
    assert deleted_at
  end

  test "finished Run Thread always exposes quick follow-up composer and decision_card renders TransitOPS choice cards",
       %{conn: conn, ws: ws, repo_dir: repo_dir} do
    {:ok, thread} = Threads.create_thread(ws, %{title: "Model routing", repo_path: repo_dir})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Model routing\n\nRoute fallback.\n")

    {:ok, run} =
      Threads.create_run(thread, %{
        status: "finished",
        builder_model: "hy4.1-flash",
        cost_usd: 0.72
      })

    {:ok, _result} =
      Threads.create_message(thread, %{
        role: "system",
        author: "Factory Harness",
        kind: "result",
        body: "Run finished cleanly.",
        metadata: %{
          "run_id" => run.id,
          "outcome" => "finished",
          "reviewed" => true,
          "reviews" => 1,
          "cost_usd" => 0.72,
          "diff_files" => [%{"path" => "lib/router.ex", "additions" => 10, "deletions" => 2}]
        }
      })

    {:ok, view, html} =
      live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}")

    # Finished Run Thread always keeps an interactive follow-up input right in the footer
    assert has_element?(view, "#run-thread-quick-follow-up")
    assert has_element?(view, "#quick-follow-up-#{run.id}")

    # Dark Run Stream terminal stays untouched (#1c1e1c token class preserved)
    assert html =~ "bg-term-bg"
  end

  test "decision_card renders TransitOPS clickable radio choice cards instead of an HTML table",
       %{conn: conn, ws: ws, repo_dir: repo_dir} do
    {:ok, thread} = Threads.create_thread(ws, %{title: "Fallback choice", repo_path: repo_dir})

    {:ok, run} =
      Threads.create_run(thread, %{
        status: "waiting_decision",
        builder_model: "hy4.1-flash",
        decision_json: %{"request_id" => "dec-choice-1"}
      })

    {:ok, decision_msg} =
      Threads.create_message(thread, %{
        role: "builder",
        author: "Builder",
        kind: "decision",
        body: "OpenRouter returned HTTP 429 — how should Run continue?",
        metadata: %{
          "run_id" => run.id,
          "request_id" => "dec-choice-1",
          "headline" => "OpenRouter returned HTTP 429 — how should Run continue?",
          "situation" => "7 files edited and 14 unit tests pass.",
          "alternatives" => [
            %{
              "index" => 1,
              "label" => "Fall back to Sonnet 4.6",
              "detail" => "Finishes verification in ~2 turns.",
              "reversible" => "Yes",
              "recommended" => true
            },
            %{
              "index" => 2,
              "label" => "Stop and keep edits unreviewed",
              "detail" => "Skips Reviewer pass.",
              "reversible" => "No",
              "recommended" => false
            }
          ]
        }
      })

    # Verify Run Thread preserves dark #1c1e1c stream and renders decision cleanly without HTML tables
    {:ok, _view, pane_html} =
      live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}")

    assert pane_html =~ "OpenRouter returned HTTP 429"
    assert pane_html =~ "bg-term-bg"
    refute pane_html =~ ~r/<table\b/

    # Verify standalone decision_card component renders TransitOPS radio choice cards (no table)
    card_html =
      Phoenix.LiveViewTest.render_component(&FactoryHarnessUiWeb.ThreadLive.Components.decision_card/1,
        message: decision_msg,
        latest_run: run,
        thread: thread,
        primary_cta: :decision_answer,
        pane?: true
      )

    assert card_html =~ "border-l-[3px] border-waypoint"
    assert card_html =~ "Fall back to Sonnet 4.6"
    assert card_html =~ "Recommended"
    assert card_html =~ "Not reversible"
    assert card_html =~ "Send answer"
    refute card_html =~ "<table"
  end
end
