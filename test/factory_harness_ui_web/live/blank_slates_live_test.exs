defmodule FactoryHarnessUiWeb.BlankSlatesLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Runtime.PlannerRunner, Threads, Workspaces}

  test "first-run onboarding renders Concept B centered studio and creates first workspace", %{
    conn: conn
  } do
    {:ok, view, html} = live(conn, ~p"/")

    assert has_element?(view, "#first-run-onboarding")
    assert has_element?(view, "#onboarding-workspace-form")
    assert html =~ "Create your first workspace"
    assert html =~ "Plan with a frontier CLI. Build with a workhorse."
    assert length(Regex.scan(~r/<h1\b/, html)) == 1

    view
    |> form("#onboarding-workspace-form",
      workspace: %{name: "Studio Workspace", repo_path: "/tmp/studio-repo"}
    )
    |> render_submit()

    assert has_element?(view, "#empty-workspace-studio")
    assert has_element?(view, "#quick-start-thread-form")
  end

  test "empty workspace prompt-first studio validates empty prompt and launches a Research thread directly",
       %{conn: conn} do
    {:ok, ws} =
      Workspaces.create_workspace(%{
        name: "Prompt Studio",
        repo_paths: ["/tmp/prompt-api", "/tmp/prompt-web"]
      })

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}")

    assert has_element?(view, "#empty-workspace-studio")
    assert has_element?(view, "#quick-start-type-spec[aria-pressed='true']")

    # Empty prompt shows inline error
    view
    |> form("#quick-start-thread-form", quick: %{prompt: "   "})
    |> render_submit()

    assert render(view) =~ "Describe what you want to work on to start a thread."

    # Switch inline to Research and launch directly
    view |> element("#quick-start-type-research") |> render_click()
    assert has_element?(view, "#quick-start-type-research[aria-pressed='true']")
    assert has_element?(view, "#quick-start-submit-btn", "Start research")

    view
    |> form("#quick-start-thread-form",
      quick: %{
        prompt: "Audit Stripe webhook retries. Check idempotency keys and backoff limits.",
        repo_path: "/tmp/prompt-web"
      }
    )
    |> render_submit()

    [thread] = Threads.list_threads(ws.id)
    assert thread.thread_type == "research"
    assert thread.title == "Audit Stripe webhook retries"
    assert thread.repo_path == "/tmp/prompt-web"
    assert_patch(view, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    messages = Threads.list_messages(thread.id)
    assert Enum.any?(messages, &String.contains?(&1.body || "", "Audit Stripe webhook retries"))
    PlannerRunner.cancel(thread.id)
  end

  test "empty Global Activity renders Concept B centered all-caught-up blank slate with workspace actions",
       %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Calm Horizon", repo_paths: ["/tmp/calm"]})
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}")

    view |> element("#rail-activity-btn") |> render_click()
    assert has_element?(view, "#activity-empty-slate")
    assert render(view) =~ "You&#39;re all caught up"
    assert render(view) =~ "Back to Calm Horizon"
  end
end
