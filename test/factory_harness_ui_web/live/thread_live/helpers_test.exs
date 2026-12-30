defmodule FactoryHarnessUiWeb.ThreadLive.HelpersTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Threads.{Message, Run, Thread}
  alias FactoryHarnessUiWeb.Markdown
  alias FactoryHarnessUiWeb.ThreadLive.Helpers

  @tag :readback
  test "readback_summary accepts saved completed planner chat replies" do
    base = %Message{
      id: 17,
      role: "planner",
      kind: "chat",
      metadata: %{"exit_code" => 0},
      body: "Checks passed."
    }

    assert Helpers.readback_summary(base) == "Checks passed."

    assert Helpers.readback_summary(%{base | metadata: %{"exit_code" => 0, "run_id" => nil}}) ==
             "Checks passed."

    assert Helpers.readback_summary(%{base | metadata: %{"exit_code" => 0, "run_id" => false}}) ==
             nil
  end

  @tag :readback
  test "readback_summary refuses non-struct, ineligible IDs, roles, kinds and metadata" do
    base = %Message{
      id: 17,
      role: "planner",
      kind: "chat",
      metadata: %{"exit_code" => 0},
      body: "Checks passed."
    }

    assert Helpers.readback_summary(Map.from_struct(base)) == nil
    assert Helpers.readback_summary(nil) == nil
    assert Helpers.readback_summary(%{}) == nil

    for bad_id <- [nil, 0, -1, "17", 17.0, true] do
      assert Helpers.readback_summary(%{base | id: bad_id}) == nil,
             "expected id #{inspect(bad_id)} to be refused"
    end

    assert Helpers.readback_summary(%{base | role: "builder"}) == nil
    assert Helpers.readback_summary(%{base | role: "system"}) == nil
    assert Helpers.readback_summary(%{base | kind: "progress"}) == nil
    assert Helpers.readback_summary(%{base | kind: "result"}) == nil
    assert Helpers.readback_summary(%{base | body: "Checks passed.", id: 1, kind: nil}) == nil
  end

  @tag :readback
  test "readback_summary requires an integer string-key exit_code of zero and map metadata" do
    base = %Message{
      id: 17,
      role: "planner",
      kind: "chat",
      metadata: %{"exit_code" => 0},
      body: "Checks passed."
    }

    for metadata <- [
          %{},
          %{"exit_code" => nil},
          %{"exit_code" => "0"},
          %{"exit_code" => 0.0},
          %{"exit_code" => true},
          %{"exit_code" => false},
          %{"exit_code" => 1},
          %{"exit_code" => -1},
          %{exit_code: 0},
          %{"other" => 0}
        ] do
      assert Helpers.readback_summary(%{base | metadata: metadata}) == nil,
             "expected metadata #{inspect(metadata)} to be refused"
    end

    for metadata <- [nil, [], "%{exit_code: 0}", 0] do
      assert Helpers.readback_summary(%{base | metadata: metadata}) == nil
    end
  end

  @tag :readback
  test "readback_summary refuses non-nil run_id and handoff events" do
    base = %Message{
      id: 17,
      role: "planner",
      kind: "chat",
      metadata: %{"exit_code" => 0},
      body: "Checks passed."
    }

    for run_id <- [0, "", "run-unknown", "run-1", false] do
      metadata = %{"exit_code" => 0, "run_id" => run_id}
      assert Helpers.readback_summary(%{base | metadata: metadata}) == nil
    end

    assert Helpers.readback_summary(%{base | metadata: %{"exit_code" => 0, "event" => "handoff"}}) ==
             nil

    assert Helpers.readback_summary(%{
             base
             | metadata: %{"exit_code" => 0, "event" => "progress"}
           }) ==
             "Checks passed."
  end

  @tag :readback
  test "readback_summary returns nil without falling back to raw text" do
    base = %Message{
      id: 17,
      role: "planner",
      kind: "chat",
      metadata: %{"exit_code" => 0},
      body: "Checks passed."
    }

    for body <- [
          "",
          "   \n\t",
          "Planning finished.",
          "0",
          "![diagram](diagram.png)",
          "~~~\nsecret\n~~~",
          "Checks\0 passed.",
          "Checks " <> <<0xFF>>,
          <<?C, ?h, ?e, ?c, ?k, ?s, ?\s, ?p, ?a, ?s, ?s, ?e, ?d, ?., 0xFF>>,
          nil,
          [],
          %{},
          String.duplicate("a", 281) <> "."
        ] do
      assert Helpers.readback_summary(%{base | body: body}) == nil,
             "expected body #{inspect(body)} to be refused"
    end
  end

  @tag :readback
  test "readback_summary uses Markdown.spoken_summary for eligible bodies" do
    base = %Message{
      id: 17,
      role: "planner",
      kind: "chat",
      metadata: %{"exit_code" => 0},
      body: ""
    }

    body = "## Summary\n**Warning:** Do not deploy.\nThe build passed."
    assert Helpers.readback_summary(%{base | body: body}) == Markdown.spoken_summary(body)

    assert Helpers.readback_summary(%{base | body: body}) ==
             "Warning: Do not deploy. The build passed."
  end

  defp dt(second), do: DateTime.add(~U[2026-01-01 10:00:00Z], second, :second)

  defp message(id, attrs) do
    defaults = %{
      id: id,
      role: "builder",
      author: "Builder",
      kind: "chat",
      body: "hello",
      metadata: %{},
      inserted_at: dt(0),
      updated_at: dt(0)
    }

    struct(Message, Map.merge(defaults, attrs))
  end

  defp run(id, attrs \\ %{}) do
    defaults = %{
      id: id,
      status: "working",
      steps_json: nil,
      decision_json: nil,
      result_json: nil,
      error_message: nil,
      inserted_at: dt(0),
      updated_at: dt(0),
      cost_usd: 0.0,
      budget_usd: 5.0,
      builder_model: "pi:model",
      reviewer_model: "pi:reviewer",
      builder_reasoning: nil,
      reviewer_reasoning: nil
    }

    struct(Run, Map.merge(defaults, attrs))
  end

  defp thread(attrs) do
    struct(
      Thread,
      Map.merge(
        %{
          id: 1,
          workspace_id: 1,
          slug: "demo",
          repo_path: "/tmp/demo",
          status: "draft",
          planner: "pi:planner",
          builder: "pi:model",
          reviewer: "pi:reviewer",
          pr_url: nil,
          pr_number: nil
        },
        attrs
      )
    )
  end

  describe "C1 partition" do
    test "channel feed and run thread partition example" do
      runs = [run(4)]

      msgs = [
        message(10, %{body: "chat"}),
        message(11, %{metadata: %{"run_id" => 4}}),
        message(12, %{kind: "result", metadata: %{"run_id" => 4}}),
        message(13, %{kind: "pr", metadata: %{"run_id" => 4}})
      ]

      assert [
               {:message, %Message{id: 10}},
               {:run, %Run{id: 4}},
               {:message, %Message{id: 12}},
               {:message, %Message{id: 13}}
             ] = Helpers.channel_feed(msgs, runs)

      assert [%Message{id: 11}, %Message{id: 12}] = Helpers.run_thread_messages(msgs, hd(runs))
    end

    test "run thread messages order by full inserted_at then id" do
      run = run(4)
      base = ~U[2026-01-01 10:00:00.000000Z]

      m1 =
        message(1, %{
          inserted_at: DateTime.add(base, 900_000, :microsecond),
          metadata: %{"run_id" => 4}
        })

      m2 =
        message(2, %{
          inserted_at: DateTime.add(base, 100_000, :microsecond),
          metadata: %{"run_id" => 4}
        })

      assert [%Message{id: 2}, %Message{id: 1}] = Helpers.run_thread_messages([m1, m2], run)
    end

    test "channel feed is chronological across month boundaries" do
      jan = message(1, %{inserted_at: ~U[2026-01-31 23:59:59Z]})
      feb = run(2, %{inserted_at: ~U[2026-02-01 00:00:00Z]})
      assert Helpers.channel_feed([jan], [feb]) == [{:message, jan}, {:run, feb}]
    end

    test "unknown run id stays in channel" do
      msgs = [message(1, %{metadata: %{"run_id" => 99}})]

      assert [{:message, %Message{id: 1}}, {:run, %Run{id: 4}}] =
               Helpers.channel_feed(msgs, [run(4)])
    end
  end

  describe "C5 status and progress" do
    test "live_run? rules" do
      run = run(4, %{status: "working"})
      assert Helpers.live_run?(run, run, true)
      refute Helpers.live_run?(run, run, false)
      refute Helpers.live_run?(run, run(5, %{status: "working"}), true)
      refute Helpers.live_run?(run(4, %{status: "finished"}), run(4, %{status: "finished"}), true)
    end

    test "status labels" do
      assert Helpers.run_status_label(run(1, %{status: "finished"}), [], false) == "Finished"
      assert Helpers.run_status_label(run(1, %{status: "working"}), [], false) == "Stopped"
      assert Helpers.run_status_label(run(1, %{status: "starting"}), [], true) == "Starting"
      assert Helpers.run_status_label(run(1, %{status: "working"}), [], true) == "Working"

      reviewing = [message(2, %{role: "reviewer", metadata: %{"phase" => "review_start"}})]

      assert Helpers.run_status_label(run(1, %{status: "working"}), reviewing, true) ==
               "Reviewing"
    end

    test "step strip example and terminal states" do
      steps = [
        %{"step" => 1, "name" => "One", "status" => "done", "attempt" => 1},
        %{"step" => 2, "name" => "Two", "status" => "done", "attempt" => 1},
        %{"step" => 3, "name" => "Wire reasoning", "status" => "running", "attempt" => 1},
        %{"step" => 4, "name" => "Four", "status" => "pending", "attempt" => 1},
        %{"step" => 5, "name" => "Five", "status" => "pending", "attempt" => 1}
      ]

      run = run(4, %{steps_json: steps})

      assert %{text: "Step 3 of 5 · Wire reasoning", parallel: nil, done: 2, total: 5} =
               Helpers.step_strip(run, [], true)

      assert %{text: "2 of 5 complete", parallel: nil, done: 2, total: 5} =
               Helpers.step_strip(run, [], false)

      assert Helpers.step_strip(run(4, %{steps_json: nil}), [], true) == nil
      assert Helpers.step_strip(run(4, %{steps_json: []}), [], true) == nil

      failed = put_in(steps, [Access.at(2), "status"], "failed")

      assert %{text: "Step 3 failed · 2 of 5 complete"} =
               Helpers.step_strip(run(4, %{steps_json: failed}), [], false)

      all_done = Enum.map(steps, &Map.put(&1, "status", "done"))

      assert %{text: "All 5 steps complete"} =
               Helpers.step_strip(run(4, %{steps_json: all_done}), [], true)
    end

    test "progress counts reported steps, not the largest step ID" do
      steps = [%{"step" => 10, "status" => "done"}, %{"step" => 20, "status" => "skipped"}]
      assert %{done: 1, total: 2} = Helpers.step_strip(run(4, %{steps_json: steps}), [], false)
    end

    test "elapsed time" do
      run = run(4, %{inserted_at: dt(0), updated_at: dt(10_000)})
      msgs = [message(1, %{updated_at: dt(300)})]

      assert Helpers.run_elapsed_ms(run, msgs, false, dt(10_000)) == 300_000
      assert Helpers.run_elapsed_ms(run, [], false, dt(10_000)) == nil
      assert Helpers.run_elapsed_ms(run, msgs, true, dt(400)) == 400_000
    end
  end

  describe "C6 pending decision" do
    test "pending only for latest waiting run matching request id and unanswered" do
      run = run(4, %{status: "waiting_decision", decision_json: %{"request_id" => "req-1"}})

      msg =
        message(7, %{
          kind: "decision",
          metadata: %{"run_id" => 4, "request_id" => "req-1"}
        })

      assert Helpers.pending_decision?(msg, run)
      refute Helpers.pending_decision?(msg, run(4, %{status: "working"}))

      refute Helpers.pending_decision?(
               msg,
               run(5, %{status: "waiting_decision", decision_json: %{"request_id" => "req-1"}})
             )

      answered = %{msg | metadata: Map.put(msg.metadata, "answered", true)}
      refute Helpers.pending_decision?(answered, run)
    end
  end

  describe "C9 primary CTA" do
    defp base_assigns(overrides) do
      Map.merge(
        %{
          view_mode: :thread,
          workspaces: [%{id: 1}],
          show_workspace_modal: false,
          active_thread: thread(%{}),
          messages: [],
          latest_run: nil,
          run_active?: false,
          planner_active?: false,
          sidebar_mode: nil,
          sidebar_file: nil,
          sidebar_run_id: nil,
          pr_form_open: false,
          spec_ready?: true
        },
        overrides
      )
    end

    test "pending decision slot moves between pane and card" do
      decision_run =
        run(4, %{status: "waiting_decision", decision_json: %{"request_id" => "req-1"}})

      decision =
        message(7, %{
          kind: "decision",
          metadata: %{"run_id" => 4, "request_id" => "req-1"}
        })

      base =
        base_assigns(%{
          latest_run: decision_run,
          messages: [decision],
          run_active?: true
        })

      saved = %{decision_run | result_json: %{"resumable" => true}}
      stopped = %{base | latest_run: saved, run_active?: false}
      assert Helpers.primary_cta_slot(stopped) == :resume_run

      assert Helpers.primary_cta_slot(%{stopped | sidebar_mode: :run_thread}) ==
               :thread_resume_run

      refute Helpers.resumable_run?(%{saved | result_json: %{"resumable" => false}}, false, false)
      assert Helpers.primary_cta_slot(base) == :open_decision_thread

      assert Helpers.primary_cta_slot(Map.put(base, :sidebar_mode, :run_thread)) ==
               :decision_answer

      assert Helpers.primary_cta_slot(Map.put(base, :sidebar_run_id, 3)) == :open_decision_thread
    end

    test "dirty file_view shares save precedence while clean file_view keeps run spec" do
      clean =
        base_assigns(%{
          sidebar_mode: :file_view,
          sidebar_file: "spec.md",
          editor_content: "same",
          editor_saved_content: "same",
          editor_new?: false
        })

      assert Helpers.primary_cta_slot(clean) == :sidebar_run_spec

      dirty = %{clean | editor_content: "changed"}
      assert Helpers.primary_cta_slot(dirty) == :sidebar_save_file
      assert Helpers.primary_cta_slot(%{clean | sidebar_mode: :file_edit}) == :sidebar_save_file
      assert Helpers.primary_cta_slot(%{dirty | view_mode: :search}) == :search_none

      new_spec = %{clean | editor_content: "", editor_saved_content: "", editor_new?: true}
      assert Helpers.primary_cta_slot(new_spec) == :sidebar_save_file
    end

    test "builder send only while latest pane open" do
      working = run(4, %{status: "working"})

      base =
        base_assigns(%{
          latest_run: working,
          run_active?: true
        })

      assert Helpers.primary_cta_slot(base) == :composer_send

      assert Helpers.primary_cta_slot(Map.merge(base, %{sidebar_mode: :run_thread})) ==
               :builder_send
    end
  end

  describe "blocked_run_notice and run_stop_reason" do
    test "returns notice with fallback reason and Not reviewed yet when blank" do
      t = thread(%{status: "blocked"})
      r = run(4, %{status: "blocked", error_message: nil, result_json: %{}})

      notice = Helpers.blocked_run_notice(t, r, [])
      assert notice.outcome == "blocked"

      assert notice.reason ==
               "Run stopped without a detailed reason — open the run thread to inspect."

      assert notice.review_pill == %{label: "Not reviewed yet", tone: :caution}

      assert Helpers.run_stop_reason(r, []) ==
               "Run stopped without a detailed reason — open the run thread to inspect."
    end

    test "suppresses notice for merged, pr_open, closed, and finished threads" do
      r = run(4, %{status: "blocked", error_message: "Stopped", result_json: %{}})

      for status <- ["merged", "pr_open", "closed", "finished"] do
        assert Helpers.blocked_run_notice(thread(%{status: status}), r, []) == nil
      end
    end

    test "returns nil for finished runs on review threads" do
      t = thread(%{status: "review"})
      finished = run(5, %{status: "finished"})

      assert Helpers.blocked_run_notice(t, finished, []) == nil
      assert Helpers.run_stop_reason(finished, []) == nil
    end

    test "returns notice when thread is blocked even with nil latest_run" do
      notice = Helpers.blocked_run_notice(thread(%{status: "blocked"}), nil, [])
      assert notice.outcome == "blocked"
      assert notice.review_pill.label == "Not reviewed yet"
      assert notice.reason =~ "Run stopped without a detailed reason"
      assert notice.reason_format == :markdown
    end

    test "notice reason_format is plain for error outcomes" do
      t = thread(%{status: "review"})
      r = run(4, %{status: "error", error_message: "** (RuntimeError) bad `x_y`"})
      notice = Helpers.blocked_run_notice(t, r, [])
      assert notice.outcome == "error"
      assert notice.reason_format == :plain
    end

    test "run_stop_reason keeps error text plain" do
      error_run = run(4, %{status: "error", error_message: "** (RuntimeError) bad `x_y` "})

      assert Helpers.run_stop_reason(error_run, []) ==
               "** (RuntimeError) bad `x_y`"
    end

    test "run_stop_reason previews blocked Markdown reasons and falls back on empty previews" do
      blocked_run = run(4, %{status: "blocked", error_message: "**Needs** `x`"})
      assert Helpers.run_stop_reason(blocked_run, []) == "Needs x"

      fence_run = run(5, %{status: "blocked", error_message: "```\n```"})

      assert Helpers.run_stop_reason(fence_run, []) ==
               "Run stopped without a detailed reason — open the run thread to inspect."

      assert Helpers.run_stop_reason(run(6, %{status: "working"}), []) == nil
    end
  end

  describe "markdown_preview_line" do
    test "worked examples" do
      assert Helpers.markdown_preview_line("## Summary\n\nDone") == "Summary"
      assert Helpers.markdown_preview_line("- **Fixed** `run_server.ex`") == "Fixed run_server.ex"
      assert Helpers.markdown_preview_line("> - quoted") == "quoted"
      assert Helpers.markdown_preview_line("1. First") == "First"
      assert Helpers.markdown_preview_line("---\r\nNext") == "Next"
      assert Helpers.markdown_preview_line("```elixir\nfoo()\n```") == "foo()"
      assert Helpers.markdown_preview_line("```\n```") == nil
      assert Helpers.markdown_preview_line("") == nil
      assert Helpers.markdown_preview_line(nil) == nil

      assert Helpers.markdown_preview_line("#123 uses snake_case and *x*") ==
               "#123 uses snake_case and *x*"

      assert Helpers.markdown_preview_line("2 ** 3 ** 4") == "2 ** 3 ** 4"
    end

    test "removes repeated quote, list and heading markers" do
      assert Helpers.markdown_preview_line("> # Heading") == "Heading"
      assert Helpers.markdown_preview_line("1) item") == "item"
      assert Helpers.markdown_preview_line("**H** text") == "H text"
      assert Helpers.markdown_preview_line("** x **") == "** x **"
      assert Helpers.markdown_preview_line("**A** and **B**") == "A and B"
      assert Helpers.markdown_preview_line("**a** and **b**") == "a and b"
      assert Helpers.markdown_preview_line("**a** **b**") == "a b"
    end
  end

  describe "parse_spec_summary requirement text" do
    test "keeps Markdown in requirement text except the label bold pair" do
      content = """
      # Spec

      - **REQ-1:** Links open in **a new tab**
      - **REQ-2: Keep history**
      - REQ-3: **Bold** first
      - **REQ-4: Keep `**` literally**
      - **REQ-5: **Bold** first**
      """

      summary = Helpers.parse_spec_summary(content, "fallback")

      assert [
               %{id: "REQ-1", text: "Links open in **a new tab**"},
               %{id: "REQ-2", text: "Keep history"},
               %{id: "REQ-3", text: "**Bold** first"},
               %{id: "REQ-4", text: "Keep `**` literally"},
               %{id: "REQ-5", text: "**Bold** first"}
             ] = summary.requirements
    end
  end

  describe "result_data formats" do
    test "reason_format is plain whenever outcome is error" do
      msg =
        message(1, %{
          kind: "result",
          metadata: %{"outcome" => "error", "reason" => "**failed**"}
        })

      data = Helpers.result_data(msg, run(4, %{status: "error"}))
      assert data.reason_format == :plain
    end

    test "reason_format is plain when reason comes from error_message on an error run" do
      msg = message(1, %{kind: "result", metadata: %{"outcome" => "blocked"}})
      run = run(4, %{status: "error", error_message: "**stderr** `x`"})

      data = Helpers.result_data(msg, run)
      assert data.reason == "**stderr** `x`"
      assert data.reason_format == :plain
    end

    test "reason_format stays markdown for authored reasons on other blocked runs" do
      msg =
        message(1, %{
          kind: "result",
          metadata: %{"outcome" => "blocked", "reason" => "**Needs** a decision"}
        })

      data = Helpers.result_data(msg, run(4, %{status: "blocked"}))
      assert data.reason_format == :markdown

      data_other =
        Helpers.result_data(
          message(2, %{kind: "result", metadata: %{"outcome" => "blocked"}}),
          run(4, %{status: "blocked"})
        )

      assert data_other.reason_format == :markdown
    end

    test "report_format uses markdown for real reports and plain for the body fallback" do
      real_report =
        message(1, %{
          kind: "result",
          body: "fallback body",
          metadata: %{"outcome" => "error", "report" => "**real report**"}
        })

      real_data = Helpers.result_data(real_report, run(4, %{status: "error"}))
      assert real_data.report == "**real report**"
      assert real_data.report_format == :markdown

      fallback_report =
        message(2, %{kind: "result", body: "stderr **x**", metadata: %{"outcome" => "error"}})

      fallback_data = Helpers.result_data(fallback_report, run(4, %{status: "error"}))
      assert fallback_data.report == "stderr **x**"
      assert fallback_data.report_format == :plain

      finished_fallback =
        message(3, %{kind: "result", body: "done", metadata: %{"outcome" => "finished"}})

      assert Helpers.result_data(finished_fallback, run(4, %{status: "finished"})).report_format ==
               :markdown
    end
  end

  @tag :run_stream
  test "reviewer diagnostics split only at the recorded trailing error" do
    error = "**exit** `1`\nsecond line"
    summary = "Review #1 failed\n\n**Retry**"

    msg =
      message(1, %{
        role: "reviewer",
        body: summary <> "\n\n" <> error,
        metadata: %{"error" => error}
      })

    assert Helpers.chat_parts(msg) == {summary, error}
    assert Helpers.chat_parts(%{msg | body: error}) == {nil, error}
    mixed = %{msg | body: msg.body <> "\nmore"}
    assert Helpers.chat_parts(mixed) == {mixed.body, nil}
  end

  describe "run_latest_activity" do
    test "keeps the first diagnostic line literal on error runs" do
      error = "\r\n**exit** `1`\r\ntrace"
      failed = run(4, %{status: "error", error_message: error})
      assert Helpers.run_stop_reason(failed, []) == "**exit** `1`"
      assert Helpers.run_latest_activity(failed, []) == "**exit** `1`"
      assert Helpers.run_latest_activity(failed, [message(1, %{body: error})]) == "**exit** `1`"
    end

    test "previews chat messages and keeps other kinds plain" do
      run = run(4)
      chat = message(1, %{kind: "chat", body: "## Heading\n\n**Done** with `code`"})
      assert Helpers.run_latest_activity(run, [chat]) == "Heading"

      fallback_chat = message(2, %{kind: "chat", body: "```\n```"})
      error_run = run(4, %{error_message: "Fallback error"})
      assert Helpers.run_latest_activity(error_run, [fallback_chat]) == "Fallback error"

      progress =
        message(3, %{
          kind: "progress",
          body: "progress _x_ *y* `z`\nsecond line"
        })

      assert Helpers.run_latest_activity(run, [progress]) == "progress _x_ *y* `z`"
    end
  end

  describe "run stream tool entries" do
    @tag :run_stream
    test "active_tool_message_id follows the latest qualifying message" do
      incomplete = fn id, state ->
        message(id, %{
          role: "builder",
          kind: "progress",
          body: "Ran 1 tool step, 0 completed (read)",
          metadata: %{
            "run_id" => 7,
            "tool_count" => 1,
            "completed_count" => 0,
            "recent_tools" => ["read"],
            "tool_steps" => [%{"name" => "read", "state" => state}]
          }
        })
      end

      ten = incomplete.(10, "started")
      eleven = message(11, %{role: "builder", kind: "chat", body: "text"})
      twelve = incomplete.(12, "started")
      steer = message(13, %{role: "user", kind: "chat", body: "steer"})
      resume = message(14, %{role: "system", kind: "progress", metadata: %{"phase" => "resume"}})

      assert Helpers.active_tool_message_id([ten, eleven, twelve, steer], true) == 12
      assert Helpers.active_tool_message_id([ten, eleven, twelve, steer], false) == nil
      assert Helpers.active_tool_message_id([ten, eleven, twelve, steer, resume], true) == nil
      assert Helpers.active_tool_message_id([], true) == nil
    end

    @tag :run_stream
    test "tool_detail validates exact step shape and counts" do
      msg =
        message(1, %{
          kind: "progress",
          metadata: %{
            "tool_count" => 2,
            "completed_count" => 1,
            "tool_steps" => [
              %{"name" => "read", "state" => "ok"},
              %{"name" => "grep", "state" => "started"}
            ]
          }
        })

      assert {:ok, %{count: 2, completed: 1, steps: [_, _]}} = Helpers.tool_detail(msg)

      bad = %{
        msg
        | metadata:
            put_in(msg.metadata, ["tool_steps", Access.at(0)], %{
              "name" => "read",
              "state" => "running"
            })
      }

      assert Helpers.tool_detail(bad) == :invalid
      assert Helpers.fallback_tool_summary(%{msg | body: nil}) == "2 tool steps · 1 completed"
    end

    @tag :run_stream
    test "fallback summary and exploration folding" do
      blank =
        message(1, %{
          body: " ",
          metadata: %{
            "tool_count" => 2,
            "completed_count" => 0,
            "recent_tools" => ["read", nil, "read"]
          }
        })

      assert Helpers.fallback_tool_summary(blank) == "2 tool steps · 0 completed (read, read)"
      bad_n = %{blank | metadata: Map.put(blank.metadata, "completed_count", 3)}
      assert Helpers.fallback_tool_summary(bad_n) == "2 tool steps (read, read)"

      msg =
        message(9, %{
          kind: "progress",
          metadata: %{
            "tool_count" => 3,
            "completed_count" => 3,
            "tool_steps" => [
              %{"name" => "Read", "state" => "ok"},
              %{"name" => "grep", "state" => "ok"},
              %{"name" => "write", "state" => "ok"}
            ]
          }
        })

      assert [
               %{kind: :tree, items: [%{"name" => "Read"}, %{"name" => "grep"}]},
               %{kind: :step, scopes: scopes}
             ] =
               Helpers.tool_entries(msg, nil)

      assert scopes == [:tools, :diffs]
    end
  end

  describe "lifecycle progress card labels" do
    test "maps research and design modes without falling back to Write spec" do
      assert Helpers.lifecycle_mode_title("research") == "Research"
      assert Helpers.lifecycle_mode_title("design") == "Design exploration"
      assert Helpers.lifecycle_mode_title("full") =~ "Write spec"
      assert Helpers.lifecycle_mode_title("fast") =~ "Fast spec"

      assert Helpers.lifecycle_stop_label("research") == "Stop research"
      assert Helpers.lifecycle_stop_label("design") == "Stop design"
      assert Helpers.lifecycle_stop_label("full") == "Stop planning"
      assert Helpers.lifecycle_stop_label("fast") == "Stop planning"
    end
  end
end
