defmodule FactoryHarnessUiWeb.ThreadLive.PreWrapWhitespaceTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.Threads.{Message, Run, Thread}
  alias FactoryHarnessUiWeb.ThreadLive.{Components, RunThreadComponents}

  @error_text "Factory Harness exited with status 1: factory-harness: The rule engine did not load: Error: Could not find export 'appendFileSync' in module 'node:fs'"

  defp base_thread do
    %Thread{
      id: 1,
      workspace_id: 1,
      slug: "fix-engine",
      title: "Fix engine",
      status: "blocked",
      thread_type: "spec",
      pr_url: nil
    }
  end

  defp base_run do
    %Run{
      id: 10,
      thread_id: 1,
      status: "error",
      error_message: @error_text,
      inserted_at: ~U[2026-12-29 21:00:00Z],
      updated_at: ~U[2026-12-29 21:00:05Z]
    }
  end

  test "run_thread_pane emits no HEEx indentation inside whitespace-pre-wrap literal elements" do
    run = base_run()

    messages = [
      %Message{
        id: 101,
        thread_id: 1,
        role: "system",
        author: "Factory Harness",
        kind: "error",
        body: @error_text,
        metadata: %{"run_id" => run.id},
        inserted_at: ~U[2026-12-29 21:00:01Z]
      },
      %Message{
        id: 102,
        thread_id: 1,
        role: "system",
        author: "Factory Harness",
        kind: "warning",
        body: "Low budget warning",
        metadata: %{"run_id" => run.id},
        inserted_at: ~U[2026-12-29 21:00:02Z]
      },
      %Message{
        id: 103,
        thread_id: 1,
        role: "system",
        author: "Factory Harness",
        kind: "result",
        body: "",
        metadata: %{
          "run_id" => run.id,
          "outcome" => "error",
          "reason" => @error_text
        },
        inserted_at: ~U[2026-12-29 21:00:03Z]
      }
    ]

    html =
      render_component(&RunThreadComponents.run_thread_pane/1, %{
        thread: base_thread(),
        run: run,
        messages: messages,
        latest_run: run,
        primary_cta: :resume_run
      })

    doc = LazyHTML.from_fragment(html)
    literals = doc |> LazyHTML.query("[data-rs-literal]") |> Enum.map(&LazyHTML.text/1)

    assert @error_text in literals
    assert "Low budget warning" in literals

    for text <- literals do
      assert text == String.trim(text),
             "expected no leading/trailing HEEx whitespace inside [data-rs-literal], got: #{inspect(text)}"
    end

    reason_text = doc |> LazyHTML.query("[data-rs-result-reason]") |> LazyHTML.text()
    assert reason_text == @error_text
  end

  test "blocked_run_banner emits no HEEx indentation inside plain error reason" do
    run = base_run()

    html =
      render_component(&Components.blocked_run_banner/1, %{
        thread: base_thread(),
        latest_run: run,
        messages: []
      })

    reason_text =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#blocked-run-banner p.whitespace-pre-wrap")
      |> LazyHTML.text()

    assert reason_text == @error_text
  end

  test "chat_body emits no HEEx indentation inside diagnostic block" do
    error = "stderr line 1\nstderr line 2"

    msg = %Message{
      id: 201,
      thread_id: 1,
      role: "reviewer",
      author: "Reviewer",
      kind: "chat",
      body: "Done.\n\n" <> error,
      metadata: %{"error" => error}
    }

    for terminal <- [true, false] do
      html =
        render_component(&RunThreadComponents.chat_body/1, %{
          message: msg,
          terminal: terminal
        })

      diag =
        html
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("div.whitespace-pre-wrap")
        |> LazyHTML.text()

      assert diag == error
    end
  end
end
