defmodule FactoryHarnessUiWeb.BlankSlatesLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Threads, Workspaces}

  defmodule LocalPlanner do
    def run_active?(_), do: false
    def planner_active?(_), do: false

    def run_planner(thread, prompt, opts) do
      send(
        Application.fetch_env!(:factory_harness_ui, :studio_test_pid),
        {:launch, thread.repo_path, prompt, opts[:mode]}
      )

      {:ok, self()}
    end
  end

  @moduletag :tmp_dir
  setup %{tmp_dir: dir} do
    for {key, value} <- [
          runtime_module: LocalPlanner,
          studio_test_pid: self(),
          state_dir: Path.join(dir, "state")
        ] do
      prev = Application.fetch_env(:factory_harness_ui, key)
      Application.put_env(:factory_harness_ui, key, value)

      on_exit(fn ->
        case prev do
          {:ok, old} -> Application.put_env(:factory_harness_ui, key, old)
          :error -> Application.delete_env(:factory_harness_ui, key)
        end
      end)
    end

    repos =
      for name <- ["api", "web"] do
        path = Path.join(dir, name)
        File.mkdir_p!(path)
        path
      end

    %{repos: repos}
  end

  test "first-run onboarding opens the studio for the created workspace", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/")

    view
    |> form("#onboarding-workspace-form",
      workspace: %{name: "Studio Workspace", repo_path: "/tmp/studio-repo"}
    )
    |> render_submit()

    [workspace] = Workspaces.list_workspaces()
    assert workspace.name == "Studio Workspace"

    assert has_element?(
             view,
             "#quick-start-thread-form input[name='quick[workspace_id]'][value='#{workspace.id}']"
           )
  end

  test "empty workspace prompt-first studio validates empty prompt and launches a Research thread directly",
       %{conn: conn, repos: [api, web]} do
    {:ok, ws} =
      Workspaces.create_workspace(%{
        name: "Prompt Studio",
        repo_paths: [api, web]
      })

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}")

    assert has_element?(view, "#empty-workspace-studio")
    assert has_element?(view, "#quick-start-type-spec[aria-pressed='true']")

    # Empty prompt shows inline error
    view
    |> form("#quick-start-thread-form", quick: %{prompt: "   "})
    |> render_submit()

    assert render(view) =~ "Describe what you want to work on to start a thread."

    view
    |> form("#quick-start-thread-form",
      quick: %{
        prompt: "Audit Stripe webhook retries. Check idempotency keys and backoff limits.",
        repo_path: web
      }
    )
    |> render_change()

    view |> element("#quick-start-type-research") |> render_click()
    view |> form("#quick-start-thread-form") |> render_submit()

    [thread] = Threads.list_threads(ws.id)
    assert thread.thread_type == "research"
    assert thread.title == "Audit Stripe webhook retries"
    assert thread.repo_path == web
    assert_patch(view, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    messages = Threads.list_messages(thread.id)
    assert Enum.any?(messages, &String.contains?(&1.body || "", "Audit Stripe webhook retries"))

    assert_receive {:launch, ^web,
                    "Audit Stripe webhook retries. Check idempotency keys and backoff limits.",
                    :research}
  end

  test "an unbound checkout and an old workspace cannot launch a planner", %{
    conn: conn,
    repos: [api, web]
  } do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Old workspace", repo_paths: [api, web]})
    {:ok, other} = Workspaces.create_workspace(%{name: "Another workspace", repo_paths: [web]})
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}")

    view
    |> form("#quick-start-thread-form", quick: %{repo_path: web, prompt: "Check web"})
    |> render_change()

    {:ok, _} = Workspaces.update_workspace(ws, %{repo_paths: [api]})
    render(view)
    view |> form("#quick-start-thread-form") |> render_submit()
    assert Threads.list_threads(ws.id) == []
    refute_received {:launch, _, _, _}

    payload = %{
      "quick" => %{
        "workspace_id" => to_string(ws.id),
        "repo_path" => web,
        "prompt" => "Check web"
      }
    }

    render_submit(view, "quick_start_thread", payload)
    render_patch(view, ~p"/workspaces/#{other.id}")
    render_submit(view, "quick_start_thread", payload)
    assert Threads.list_threads(ws.id) == []
    assert Threads.list_threads(other.id) == []
    refute_received {:launch, _, _, _}
    view |> element("#empty-workspace-studio a", "Models") |> render_click()
    assert_patch(view, ~p"/models?workspace_id=#{other.id}")
  end

  test "a failed design keeps the prompt and target for retry", %{conn: conn, repos: [api, web]} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Design retry", repo_paths: [api, web]})
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}")

    path =
      Path.join([
        FactoryHarnessUi.SpecFiles.state_dir(),
        "workspaces",
        to_string(ws.id),
        "designs"
      ])

    File.mkdir_p!(Path.dirname(path))
    File.write!(path, "blocked")
    view |> element("#quick-start-type-design") |> render_click()

    view
    |> form("#quick-start-thread-form", quick: %{repo_path: web, prompt: "Redesign pricing!"})
    |> render_submit()

    assert has_element?(
             view,
             "#quick-start-thread-form [role=alert]",
             "Could not create the package"
           )

    refute_received {:launch, _, _, _}
    File.rm!(path)
    view |> form("#quick-start-thread-form") |> render_submit()
    assert_receive {:launch, ^web, "Redesign pricing!", :design}
    assert [%{title: "Redesign pricing"}] = Threads.list_threads(ws.id)
  end

  test "empty Global Activity can return to the workspace", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Calm Horizon", repo_paths: ["/tmp/calm"]})
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}")

    view |> element("#rail-activity-btn") |> render_click()
    view |> element("#activity-empty-slate a") |> render_click()
    assert_patch(view, ~p"/workspaces/#{ws.id}")
  end
end
