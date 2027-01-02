defmodule FactoryHarnessUiWeb.ThreadLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{
    Credentials,
    Models,
    ProfileImages,
    Search,
    SpecFiles,
    Threads,
    Workspaces
  }

  defmodule FakeRuntime do
    def run_planner(thread, prompt, opts \\ []) do
      notify({:run_planner, thread.id, prompt, opts})
      {:ok, self()}
    end

    def run_implementation(thread, prompt, opts \\ []) do
      notify({:run_implementation, thread.id, prompt, opts})

      case Application.get_env(:factory_harness_ui, :fake_implementation_result) do
        {:error, reason} -> {:error, reason}
        _ -> {:ok, self()}
      end
    end

    def planner_active?(thread_id) do
      case Application.get_env(:factory_harness_ui, :fake_active_planners, []) do
        list when is_list(list) -> thread_id in list
        _ -> false
      end
    end

    def cancel_planner(thread_id) do
      notify({:cancel_planner, thread_id})
      :ok
    end

    def start_run(thread, opts \\ []) do
      notify({:start_run, thread.id, opts})

      Threads.create_run(thread, %{
        status: "working",
        budget_usd: 5.0,
        cost_usd: 0.0
      })
    end

    def resume_run(thread, run, opts \\ []) do
      notify({:resume_run, thread.id, run.id, opts})

      {:ok, updated_run} =
        Threads.update_run(run, %{status: "working", error_message: nil, decision_json: nil})

      {:ok, _} = Threads.update_thread_status(thread, "working")
      {:ok, updated_run}
    end

    def checkout_info(run, thread \\ nil) do
      case Application.get_env(:factory_harness_ui, :fake_checkout_info) do
        %{} = custom ->
          custom

        _ ->
          %{
            exists?: is_binary(run && run.checkout_dir) and run.checkout_dir != "",
            isolation:
              if(is_binary(run && run.checkout_dir), do: "isolated_clone", else: "missing"),
            branch: "main",
            start_commit: "fe7e748",
            target_pr_branch: if(thread, do: "spec/#{thread.slug}", else: nil),
            checkout_dir: run && run.checkout_dir
          }
      end
    end

    def send_command(thread_id, command_map) do
      notify({:send_command, thread_id, command_map})

      if run_active?(thread_id),
        do: Application.get_env(:factory_harness_ui, :fake_command_result, :ok),
        else: {:error, :not_running}
    end

    def send_builder_message(thread_id, run_id, mode, body, opts \\ []) do
      notify({:send_builder_message, thread_id, run_id, mode, body, opts})

      case Application.get_env(:factory_harness_ui, :fake_builder_result) do
        {:error, reason} -> {:error, reason}
        _ -> {:ok, %{id: 999, body: body}}
      end
    end

    def run_active?(thread_id) do
      case Process.get(:fake_active_threads) ||
             Application.get_env(:factory_harness_ui, :fake_active_threads, []) do
        list when is_list(list) -> thread_id in list
        _ -> false
      end
    end

    def diff_summary(run) do
      notify({:diff_summary, run.id})

      raw = """
      diff --git a/lib/alerts.ex b/lib/alerts.ex
      index 1111111..2222222 100644
      --- a/lib/alerts.ex
      +++ b/lib/alerts.ex
      @@ -1,3 +1,5 @@
       defmodule Alerts do
      -  def threshold, do: 100
      +  def thresholds, do: [80, 100]
      +  def owner_only?, do: true
       end
      """

      {:ok,
       %{
         files: [%{path: "lib/alerts.ex", additions: 2, deletions: 1}],
         raw: raw
       }}
    end

    def open_pr(thread, run, opts \\ []) do
      notify({:open_pr, thread.id, run.id, opts})

      {:ok,
       %{
         url: "https://github.com/PathGuided/harbor-api/pull/418",
         number: 418,
         branch: "spec/#{thread.slug}"
       }}
    end

    def sync_pr_status(thread, opts \\ []) do
      notify({:sync_pr_status, thread.id, opts})

      if Application.get_env(:factory_harness_ui, :gh_cmd_fun) do
        FactoryHarnessUi.Runtime.sync_pr_status(thread, opts)
      else
        {:ok, :unchanged}
      end
    end

    def sync_workspace_prs(workspace_id, opts \\ []) do
      notify({:sync_workspace_prs, workspace_id, opts})
      {:ok, %{checked: 0, updated: 0, merged: 0, closed: 0, unchanged: 0, errors: 0}}
    end

    defp notify(event) do
      if pid = Application.get_env(:factory_harness_ui, :fake_runtime_pid) do
        send(pid, {:fake_runtime, event})
      end
    end
  end

  setup do
    prev_runtime = Application.get_env(:factory_harness_ui, :runtime_module)
    prev_pid = Application.get_env(:factory_harness_ui, :fake_runtime_pid)
    prev_active = Application.get_env(:factory_harness_ui, :fake_active_threads)
    prev_planners = Application.get_env(:factory_harness_ui, :fake_active_planners)
    prev_checkout = Application.get_env(:factory_harness_ui, :fake_checkout_info)

    Application.put_env(:factory_harness_ui, :runtime_module, FakeRuntime)
    Application.put_env(:factory_harness_ui, :fake_runtime_pid, self())
    Application.put_env(:factory_harness_ui, :fake_active_threads, [])
    Application.put_env(:factory_harness_ui, :fake_active_planners, [])
    Application.delete_env(:factory_harness_ui, :fake_checkout_info)

    on_exit(fn ->
      restore_env(:runtime_module, prev_runtime)
      restore_env(:fake_runtime_pid, prev_pid)
      restore_env(:fake_active_threads, prev_active)
      restore_env(:fake_active_planners, prev_planners)
      restore_env(:fake_checkout_info, prev_checkout)
    end)

    :ok
  end

  defp restore_env(key, nil), do: Application.delete_env(:factory_harness_ui, key)
  defp restore_env(key, val), do: Application.put_env(:factory_harness_ui, key, val)

  test "first-use empty state -> create workspace -> create thread", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/")

    assert html =~ "Plan with a frontier CLI. Build with a workhorse."
    assert html =~ "1 · Plan"
    assert html =~ "2 · Build &amp; review"
    assert html =~ "3 · Prove &amp; PR"
    assert html =~ "Create your first workspace"

    view
    |> form("#onboarding-workspace-form",
      workspace: %{name: "Harbor Billing", repo_path: "/tmp/harbor-api"}
    )
    |> render_submit()

    [workspace] = Workspaces.list_workspaces()
    assert workspace.name == "Harbor Billing"
    assert workspace.repo_paths == ["/tmp/harbor-api"]

    assert render(view) =~ "Start your first spec thread"
    assert render(view) =~ "harbor-api"

    view
    |> element("button", "Start spec thread")
    |> render_click()

    assert render(view) =~ "New spec thread"

    view
    |> form("#new-thread-form",
      thread: %{
        title: "Add usage alerts",
        prompt: "",
        repo_path: "/tmp/harbor-api",
        planner: "claude",
        builder: "tencent/hy4.1-flash",
        reviewer: "meta/muse-ember-1.1"
      }
    )
    |> render_submit()

    [thread] = Threads.list_threads(workspace.id)
    assert thread.slug == "add-usage-alerts"

    rendered = render(view)
    assert rendered =~ "add-usage-alerts"
    assert rendered =~ "A description isn&#39;t a runnable spec yet."
    refute SpecFiles.spec_ready?(thread)
    refute rendered =~ "Run spec"
  end

  test "pinning and directly editing spec.md in the right sidebar persists to disk", %{conn: conn} do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} = Threads.create_thread(ws, %{title: "Usage alerts"})

    {:ok, _} =
      SpecFiles.write_file(
        thread,
        "spec.md",
        "# Usage alerts\n\nInitial draft.\n\n- REQ-1: Send alert at 80%.\n"
      )

    {:ok, _} = SpecFiles.write_file(thread, "thresholds.md", "# Thresholds\n\n80% and 100%\n")

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    assert html =~ "spec.md"
    assert html =~ "thresholds.md"

    # Open pinned spec.md in right sidebar (preview mode)
    view
    |> element("div[aria-label='Pinned to thread'] button", "spec.md")
    |> render_click()

    preview_html = render(view)
    assert preview_html =~ "Open on the right"
    assert preview_html =~ "Initial draft."
    assert preview_html =~ "markdown-document-editor"
    refute preview_html =~ "Edit file"

    # Switch to edit mode
    view
    |> element("aside button", "Edit Markdown")
    |> render_click()

    assert render(view) =~ "Edit Markdown"

    updated_markdown =
      "# Usage alerts\n\nUpdated directly from sidebar.\n\n- REQ-1: Send alert at 80% and 100%.\n"

    view
    |> form("#spec-file-editor-form", file: %{content: updated_markdown})
    |> render_change()

    assert render(view) =~ "Unsaved changes"
    assert render(view) =~ "Save changes"

    view
    |> form("#spec-file-editor-form", file: %{content: updated_markdown})
    |> render_submit()

    assert render(view) =~ "Saved spec.md"
    assert {:ok, ^updated_markdown} = SpecFiles.read_file(thread, "spec.md")
  end

  test "updating the 3 channel models persists sticky defaults inherited by next new thread", %{
    conn: conn
  } do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} = Threads.create_thread(ws, %{title: "First thread"})

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    view
    |> render_change("update_models", %{
      "models" => %{
        planner: "codex",
        builder: "deepseek/deepseek-v4.1-flash-1214",
        reviewer: "mistralai/mistral-5-nano"
      }
    })

    updated_thread = Threads.get_thread!(thread.id)
    assert updated_thread.planner == "codex"
    assert updated_thread.builder == "deepseek/deepseek-v4.1-flash-1214"
    assert updated_thread.reviewer == "mistralai/mistral-5-nano"

    updated_ws = Workspaces.get_workspace!(ws.id)
    assert updated_ws.default_planner == "codex"
    assert updated_ws.default_builder == "deepseek/deepseek-v4.1-flash-1214"
    assert updated_ws.default_reviewer == "mistralai/mistral-5-nano"

    # Open New spec thread form and confirm the 3 selects inherit the updated defaults
    view
    |> element("button[aria-label='New spec thread']")
    |> render_click()

    new_form_html = render(view)
    assert new_form_html =~ ~r/<option[^>]*value="codex"[^>]*selected/

    assert new_form_html =~
             ~r/<option[^>]*value="deepseek\/deepseek-v4\.1-flash-1214"[^>]*selected/

    assert new_form_html =~ ~r/<option[^>]*value="mistralai\/mistral-5-nano"[^>]*selected/

    # Submit the new thread without changing models -> inherits all 3
    view
    |> form("#new-thread-form",
      thread: %{
        title: "Second inherited thread",
        prompt: "",
        repo_path: "/tmp/harbor-api",
        planner: "codex",
        builder: "deepseek/deepseek-v4.1-flash-1214",
        reviewer: "mistralai/mistral-5-nano"
      }
    )
    |> render_submit()

    second = Threads.get_thread_by_slug(ws.id, "second-inherited-thread")
    assert second.planner == "codex"
    assert second.builder == "deepseek/deepseek-v4.1-flash-1214"
    assert second.reviewer == "mistralai/mistral-5-nano"
  end

  test "switching between threads preserves state and loads each thread's feed", %{conn: conn} do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, t1} = Threads.create_thread(ws, %{title: "Invoice exports"})
    {:ok, t2} = Threads.create_thread(ws, %{title: "Webhook retries"})

    {:ok, _} =
      Threads.create_message(t1, %{
        role: "user",
        author: "You",
        kind: "chat",
        body: "Export invoices only for account owners."
      })

    {:ok, _} =
      Threads.create_message(t2, %{
        role: "user",
        author: "You",
        kind: "chat",
        body: "Add exponential backoff to webhook retries."
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{t1.id}")
    assert html =~ "Export invoices only for account owners."
    refute html =~ "Add exponential backoff to webhook retries."

    # Switch to thread 2
    view
    |> element("nav[aria-label='Threads'] a", "webhook-retries")
    |> render_click()

    html2 = render(view)
    assert html2 =~ "Add exponential backoff to webhook retries."
    refute html2 =~ "Export invoices only for account owners."

    # Switch back to thread 1 — message and thread state intact
    view
    |> element("nav[aria-label='Threads'] a", "invoice-exports")
    |> render_click()

    html1_again = render(view)
    assert html1_again =~ "Export invoices only for account owners."
  end

  @tag :run_stream
  # mix test test/factory_harness_ui_web/live/thread_live_test.exs --only stream_review
  @tag :stream_review
  test "a refused decision stays open, a changed answer succeeds once and a stale repeat is ignored",
       %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Decisions", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Plan", status: "waiting_decision"})

    request = %{
      "request_id" => "choose",
      "request" => %{
        "headline" => "Pick one",
        "recommendation" => 1,
        "alternatives" => [%{"label" => "Keep"}, %{"label" => "Change"}]
      }
    }

    {:ok, run} = Threads.create_run(thread, %{status: "waiting_decision", decision_json: request})

    {:ok, message} =
      Threads.create_message(thread, %{
        role: "builder",
        author: "Builder",
        kind: "decision",
        body: "Pick one",
        metadata: Map.put(request, "run_id", run.id)
      })

    Application.put_env(:factory_harness_ui, :fake_active_threads, [thread.id])
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}")
    old = Application.get_env(:factory_harness_ui, :fake_command_result)
    on_exit(fn -> restore_env(:fake_command_result, old) end)
    Application.put_env(:factory_harness_ui, :fake_command_result, {:error, :port_closed})

    answer = %{
      "message_id" => to_string(message.id),
      "request_id" => "choose",
      "choice" => "2",
      "text" => "  Change only this file.  "
    }

    submit = fn -> render_submit(view, "submit_decision", %{"decision" => answer}) end
    submit.()
    id = thread.id

    assert_received {:fake_runtime,
                     {:send_command, ^id, %{"choice" => 2, "text" => "Change only this file."}}}

    assert [pending] = Threads.list_messages(id)
    refute pending.metadata["answered"]
    Application.put_env(:factory_harness_ui, :fake_command_result, :ok)
    submit.()

    assert_received {:fake_runtime,
                     {:send_command, ^id,
                      %{
                        "type" => "answer",
                        "request_id" => "choose",
                        "choice" => 2,
                        "text" => "Change only this file."
                      }}}

    submit.()
    refute_received {:fake_runtime, {:send_command, _, _}}
    assert [answered, reply] = Threads.list_messages(id)
    assert answered.metadata["answer_choice"] == 2
    assert answered.metadata["answered"]
    assert reply.metadata["run_id"] == run.id
    assert Threads.get_run!(run.id).status == "waiting_decision"
  end

  test "rendering a decision message and submitting an answer calls Runtime.send_command", %{
    conn: conn
  } do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} =
      Threads.create_thread(ws, %{title: "Webhook retries", status: "waiting_decision"})

    {:ok, run} =
      Threads.create_run(thread, %{
        status: "waiting_decision",
        budget_usd: 2.0,
        cost_usd: 0.22,
        decision_json: %{
          "request_id" => "req-90d",
          "request" => %{
            "headline" => "What should happen to failed deliveries older than 90 days?",
            "situation" => "The table holds 1,240 failed deliveries older than 90 days.",
            "recommendation" => 1,
            "alternatives" => [
              %{
                "label" => "Keep them, retry new failures only",
                "summary" => "No stale events sent to customers",
                "reversible" => true
              },
              %{
                "label" => "Delete them in migration",
                "summary" => "Removes 1,240 old rows permanently",
                "reversible" => false
              }
            ]
          }
        }
      })

    {:ok, msg} =
      Threads.create_message(thread, %{
        role: "builder",
        author: "HY4.1 Flash",
        kind: "decision",
        body: "Need a decision on old failed deliveries.",
        metadata: %{
          "run_id" => run.id,
          "request_id" => "req-90d",
          "request" => %{
            "headline" => "What should happen to failed deliveries older than 90 days?",
            "situation" => "The table holds 1,240 failed deliveries older than 90 days.",
            "recommendation" => 1,
            "alternatives" => [
              %{
                "label" => "Keep them, retry new failures only",
                "summary" => "No stale events sent to customers",
                "reversible" => true
              },
              %{
                "label" => "Delete them in migration",
                "summary" => "Removes 1,240 old rows permanently",
                "reversible" => false
              }
            ]
          }
        }
      })

    url = ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}"
    Application.put_env(:factory_harness_ui, :fake_active_threads, [thread.id])
    {:ok, view, _} = live(conn, url)

    # The process stopped after the pane opened. Reject a stale answer.
    Application.put_env(:factory_harness_ui, :fake_active_threads, [])
    view |> form("#decision-form-#{msg.id}", decision: %{choice: "1"}) |> render_submit()
    refute_received {:fake_runtime, {:send_command, _, _}}
    assert [pending] = Threads.list_messages(thread.id)
    refute pending.metadata["answered"]
    assert Threads.get_thread!(thread.id).status == "waiting_decision"

    {:ok, _} = Threads.update_run(run, %{result_json: %{"resumable" => true}})
    {:ok, stopped, _} = live(conn, url)
    stopped |> form("#resume-run-form") |> render_submit()
    assert_received {:fake_runtime, {:resume_run, tid, rid, []}}
    assert {tid, rid} == {thread.id, run.id}

    # The harness reopens the same request on resume.
    Application.put_env(:factory_harness_ui, :fake_active_threads, [thread.id])

    {:ok, _} =
      Threads.update_run(Threads.get_run!(run.id), %{
        status: "waiting_decision",
        decision_json: run.decision_json
      })

    {:ok, view, _} = live(conn, url)

    view
    |> form("#decision-form-#{msg.id}",
      decision: %{
        choice: "1",
        text: "Keep historical rows untouched."
      }
    )
    |> render_submit()

    assert_received {:fake_runtime,
                     {:send_command, thread_id,
                      %{
                        "type" => "answer",
                        "request_id" => "req-90d",
                        "choice" => 1,
                        "text" => "Keep historical rows untouched."
                      }}}

    assert thread_id == thread.id

    assert [answered, reply] = Threads.list_messages(thread.id)
    assert answered.metadata["answered"]
    assert reply.metadata["run_id"] == run.id
    assert reply.body =~ "Keep historical rows untouched."
  end

  test "a live update in preview preserves the unsaved editor buffer", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Specs", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Alerts"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "initial")
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    render_click(view, "edit_file", %{"filename" => "spec.md"})
    render_change(view, "editor_change", %{"file" => %{"content" => "my edits"}})
    render_click(view, "switch_to_preview")
    send(view.pid, {:thread_updated, thread.id})
    render_click(view, "switch_to_edit")
    render_submit(view, "save_file", %{})

    assert {:ok, "my edits"} = SpecFiles.read_file(thread, "spec.md")
  end

  @tag :run_stream
  test "a result keeps its own diff and stale PR confirmation cannot publish a newer run",
       %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Runs", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Alerts"})
    {:ok, first} = Threads.create_run(thread, %{status: "finished"})

    {:ok, msg} =
      Threads.create_message(thread, %{
        role: "builder",
        author: "Builder",
        kind: "result",
        body: "Completed",
        metadata: %{"run_id" => first.id, "outcome" => "finished"}
      })

    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    view |> element("#message-#{msg.id} [phx-click=start_open_pr]") |> render_click()
    {:ok, next} = Threads.create_run(thread, %{status: "working"})

    render_submit(view, "confirm_open_pr", %{"pr" => %{"run_id" => first.id, "title" => "Alerts"}})

    refute_received {:fake_runtime, {:open_pr, _, _, _}}
    assert Threads.get_thread!(thread.id).pr_url == nil

    view |> element("#message-#{msg.id} [phx-click=open_diff]") |> render_click()
    assert_received {:fake_runtime, {:diff_summary, id}}
    assert id == first.id
    refute id == next.id
  end

  test "rendering a finished result message, opening the diff sidebar, and opening a PR", %{
    conn: conn
  } do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} = Threads.create_thread(ws, %{title: "Usage alerts", status: "review"})

    {:ok, _} =
      SpecFiles.write_file(thread, "spec.md", "# Add usage alerts\n\nAlert owners at 80%.\n")

    {:ok, run} =
      Threads.create_run(thread, %{
        status: "finished",
        budget_usd: 5.0,
        cost_usd: 0.74,
        result_json: %{
          "outcome" => "finished",
          "reviewed" => true,
          "reviews" => 2,
          "total_cost_usd" => 0.74
        }
      })

    {:ok, _result_msg} =
      Threads.create_message(thread, %{
        role: "system",
        author: "Factory Harness",
        kind: "result",
        body: "All checks and isolated review passed.",
        metadata: %{
          "run_id" => run.id,
          "outcome" => "finished",
          "reviewed" => true,
          "reviews" => 2,
          "verdict" => "pass",
          "total_cost_usd" => 0.74,
          "files" => [%{"path" => "lib/alerts.ex", "additions" => 2, "deletions" => 1}],
          "findings" => []
        }
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    assert html =~ "Run Finished · $0.74"
    assert html =~ "Review passed"
    assert html =~ "lib/alerts.ex"
    assert html =~ "Open pull request"

    # Open the diff sidebar
    view
    |> element("button", "View diff")
    |> render_click()

    diff_html = render(view)
    assert diff_html =~ "Changes"
    assert diff_html =~ "lib/alerts.ex"
    assert diff_html =~ "def thresholds, do: [80, 100]"
    assert diff_html =~ "def threshold, do: 100"

    # Close sidebar and open the PR confirmation form
    view
    |> element("button[aria-label='Close sidebar']")
    |> render_click()

    view
    |> element("button", "Open pull request")
    |> render_click()

    assert render(view) =~ "Pull request title"
    assert render(view) =~ "Add usage alerts"

    view
    |> form("#open-pr-form",
      pr: %{
        title: "Add usage alerts at 80% and 100%",
        body: "Implements owner-only usage threshold alerts."
      }
    )
    |> render_submit()

    assert_received {:fake_runtime,
                     {:open_pr, thread_id, run_id,
                      [
                        title: "Add usage alerts at 80% and 100%",
                        body: "Implements owner-only usage threshold alerts."
                      ]}}

    assert thread_id == thread.id
    assert run_id == run.id

    pr_html = render(view)
    assert pr_html =~ "https://github.com/PathGuided/harbor-api/pull/418"
    assert pr_html =~ "PR #418"
    assert pr_html =~ "View on GitHub"

    updated_thread = Threads.get_thread!(thread.id)
    assert updated_thread.status == "pr_open"
    assert updated_thread.pr_number == 418
    assert updated_thread.pr_url == "https://github.com/PathGuided/harbor-api/pull/418"
  end

  test "composer Plan/Build mode dispatch and compact model chips when sidebar is open", %{
    conn: conn
  } do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} = Threads.create_thread(ws, %{title: "Usage alerts"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Usage alerts\n\nAlert at 80%.\n")

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Semantic guardrails: 1 <h1>, <= 1 solid Ink primary CTA, inset select chevrons
    assert length(Regex.scan(~r/<h1\b/, html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, html)) <= 1

    # Send in Plan mode -> Runtime.run_planner with mode: :revise since spec.md exists
    view
    |> form("#thread-composer-form", composer: %{body: "Also notify at 95% usage."})
    |> render_submit()

    assert_received {:fake_runtime,
                     {:run_planner, thread_id, "Also notify at 95% usage.", [mode: :revise]}}

    assert thread_id == thread.id

    # Open sidebar -> composer stays single-bar with Channel Models popover holding all 4 roles
    view
    |> element("div[aria-label='Pinned to thread'] button", "spec.md")
    |> render_click()

    sidebar_html = render(view)
    refute sidebar_html =~ ~s(id="composer-planner")
    refute sidebar_html =~ "Switch to Build"
    assert has_element?(view, "#composer-roles-trigger")
    assert length(Regex.scan(~r/bg-cta text-white/, sidebar_html)) <= 1

    # Role controls remain available inside Channel Models popover while the right sidebar is open.
    view |> element("#composer-roles-trigger") |> render_click()
    roles_html = render(view)
    assert roles_html =~ "role-model-trigger-planner"
    assert roles_html =~ "role-model-trigger-builder"
    assert roles_html =~ "role-model-trigger-reviewer"
    assert roles_html =~ "Planner"
    assert roles_html =~ "Builder"
    assert roles_html =~ "Reviewer"

    view
    |> element("#role-model-trigger-planner")
    |> render_click()

    assert render(view) =~ ~s(id="role-model-popover-planner")

    # During an active run the main composer stays on the Planner, not the Builder.
    Application.put_env(:factory_harness_ui, :fake_active_threads, [thread.id])
    Threads.broadcast_thread_updated(thread)

    render(view)

    view
    |> form("#thread-composer-form", composer: %{body: "Keep error response JSON formatted."})
    |> render_submit()

    assert_received {:fake_runtime,
                     {:run_planner, ^thread_id, "Keep error response JSON formatted.", _opts}}

    refute_received {:fake_runtime, {:send_command, _, _}}
    refute_received {:fake_runtime, {:start_run, _, _}}
  end

  test "accounts & credentials view displays Pi provenance, saves keys securely without leaking secrets, and removes with Pi fallback",
       %{conn: conn} do
    tmp_dir =
      Path.join(
        System.tmp_dir!(),
        "fhui_accounts_ui_test_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(tmp_dir)

    pi_auth_path = Path.join(tmp_dir, "auth.json")
    pi_models_path = Path.join(tmp_dir, "models.json")
    cred_file = Path.join(tmp_dir, "credentials.json")

    pi_openrouter_secret = "sk-or-pi-supersecret-94f2"
    override_openrouter_secret = "sk-or-app-override-77aa"
    subq_secret = "sq-live-secret-51c9"

    File.write!(
      pi_auth_path,
      Jason.encode!(%{"openrouter" => %{"apiKey" => pi_openrouter_secret}})
    )

    prev_cred_opts = Application.get_env(:factory_harness_ui, :credentials_opts)
    prev_env_opts = Application.get_env(:factory_harness_ui, :local_env_opts)

    cred_opts = [
      credential_store: {:local_file, cred_file},
      pi_auth_path: pi_auth_path,
      pi_models_path: pi_models_path,
      get_env: fn _ -> nil end
    ]

    env_opts = [
      probe_github: false,
      executable_file?: fn _ -> false end,
      find_executable: fn
        "claude" -> "/usr/local/bin/claude"
        _ -> nil
      end
    ]

    Application.put_env(:factory_harness_ui, :credentials_opts, cred_opts)
    Application.put_env(:factory_harness_ui, :local_env_opts, env_opts)

    on_exit(fn ->
      restore_env(:credentials_opts, prev_cred_opts)
      restore_env(:local_env_opts, prev_env_opts)
      File.rm_rf!(tmp_dir)
    end)

    # 1. Verify onboarding view shows subtle Accounts status button and opens Accounts view
    {:ok, empty_view, _} = live(conn, ~p"/")
    empty_html = render_async(empty_view)
    assert empty_html =~ "Accounts · 1 connected"
    refute empty_html =~ pi_openrouter_secret

    empty_view
    |> element("button", "Accounts · 1 connected")
    |> render_click()

    accounts_from_empty = render_async(empty_view)
    assert accounts_from_empty =~ "Accounts &amp; credentials"
    assert accounts_from_empty =~ "Pi settings (~/.pi/agent/auth.json)"
    assert accounts_from_empty =~ "…94f2"
    refute accounts_from_empty =~ pi_openrouter_secret
    assert length(Regex.scan(~r/<h1\b/, accounts_from_empty)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, accounts_from_empty)) <= 1

    # 2. Verify inside workspace shell via unified bottom-left Settings gear -> Accounts & API Keys
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} = Threads.create_thread(ws, %{title: "Usage alerts"})

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    view |> element("#rail-settings-link") |> render_click()
    view |> element("#settings-accounts-btn") |> render_click()

    html = render_async(view)
    assert html =~ "Accounts &amp; credentials"
    assert html =~ "Claude Code"
    assert html =~ "/usr/local/bin/claude"
    assert html =~ "Not installed"
    assert html =~ "Pi settings (~/.pi/agent/auth.json)"
    assert html =~ "…94f2"
    assert html =~ "Connect SubQ"
    refute html =~ pi_openrouter_secret
    assert length(Regex.scan(~r/<h1\b/, html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, html)) <= 1

    # 3. Connect SubQ via inline form -> stored in Credentials, raw secret never rendered
    view
    |> element("#credential-row-subq button", "Connect SubQ")
    |> render_click()

    form_html = render_async(view)
    assert form_html =~ ~s(id="credential-form-subq")
    assert length(Regex.scan(~r/bg-cta text-white/, form_html)) == 1

    view
    |> form("#credential-form-subq", credential: %{secret: subq_secret})
    |> render_submit()

    after_subq = render_async(view)
    assert after_subq =~ "Local credentials file"
    assert after_subq =~ "…51c9"
    refute after_subq =~ subq_secret
    assert {:ok, ^subq_secret, :local_file} = Credentials.get_key(:subq, cred_opts)

    # 4. Override OpenRouter key -> supersedes Pi settings; removing falls back to Pi settings
    view
    |> element("#credential-row-openrouter button", "Replace key")
    |> render_click()

    view
    |> form("#credential-form-openrouter", credential: %{secret: override_openrouter_secret})
    |> render_submit()

    after_override = render_async(view)
    assert after_override =~ "…77aa"
    assert after_override =~ "Remove saved key"
    refute after_override =~ override_openrouter_secret

    assert {:ok, ^override_openrouter_secret, :local_file} =
             Credentials.get_key(:openrouter, cred_opts)

    view
    |> element("#credential-row-openrouter button", "Remove saved key")
    |> render_click()

    after_fallback = render_async(view)
    assert after_fallback =~ "Pi settings (~/.pi/agent/auth.json)"
    assert after_fallback =~ "…94f2"
    refute after_fallback =~ override_openrouter_secret
    refute after_fallback =~ pi_openrouter_secret

    assert {:ok, ^pi_openrouter_secret, :pi_auth_json} =
             Credentials.get_key(:openrouter, cred_opts)

    # 5. Remove SubQ saved key -> transitions back to Not connected
    view
    |> element("#credential-row-subq button", "Remove saved key")
    |> render_click()

    after_subq_remove = render_async(view)
    assert after_subq_remove =~ "Connect SubQ"
    assert :error = Credentials.get_key(:subq, cred_opts)

    # 6. Rescan works cleanly
    stub_account_catalog()

    view
    |> element("button", "Rescan CLIs")
    |> render_click()

    assert render_async(view) =~ "Rescanned local CLIs and credentials"
  end

  test "new thread form offers Write spec (full) and Fast spec (fast) modes", %{conn: conn} do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}")

    view
    |> element("button", "Start spec thread")
    |> render_click()

    new_html = render(view)
    assert new_html =~ "Write spec"
    assert new_html =~ "Fast spec"
    assert new_html =~ "Scout &amp; propose → Critic → Write spec"
    assert length(Regex.scan(~r/<h1\b/, new_html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, new_html)) == 1
    assert new_html =~ "appearance-none"
    assert new_html =~ "pr-9"

    # Submit Write spec (mode: :full)
    view
    |> form("#new-thread-form",
      thread: %{
        title: "Billing alerts",
        prompt: "Email account owners at 80% and 100% quota.",
        repo_path: "/tmp/harbor-api",
        planner: "claude",
        builder: "tencent/hy4.1-flash",
        reviewer: "meta/muse-ember-1.1"
      }
    )
    |> render_submit(%{"planning_mode" => "full"})

    t_full = Threads.get_thread_by_slug(ws.id, "billing-alerts")

    assert_received {:fake_runtime,
                     {:run_planner, full_id, "Email account owners at 80% and 100% quota.",
                      [mode: :full]}}

    assert full_id == t_full.id
    refute SpecFiles.spec_ready?(t_full)

    # Open New spec thread again and submit Fast spec (mode: :fast)
    view
    |> element("button[aria-label='New spec thread']")
    |> render_click()

    view
    |> form("#new-thread-form",
      thread: %{
        title: "Fix typo in footer",
        prompt: "Update copyright year in footer.",
        repo_path: "/tmp/harbor-api",
        planner: "claude",
        builder: "tencent/hy4.1-flash",
        reviewer: "meta/muse-ember-1.1"
      }
    )
    |> render_submit(%{"planning_mode" => "fast"})

    t_fast = Threads.get_thread_by_slug(ws.id, "fix-typo-in-footer")

    assert_received {:fake_runtime,
                     {:run_planner, fast_id, "Update copyright year in footer.", [mode: :fast]}}

    assert fast_id == t_fast.id
  end

  test "blurb-only thread gates Run spec in UI and server events until spec.md exists", %{
    conn: conn
  } do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} = Threads.create_thread(ws, %{title: "Usage alerts"})

    {:ok, _} =
      Threads.create_message(thread, %{
        role: "user",
        author: "You",
        kind: "chat",
        body: "Send an email alert before accounts hit their limit."
      })

    # Write whitespace-only spec.md to confirm blank files still do not unlock Run spec
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "   \n  \n")

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    assert html =~ "spec-not-ready-card"
    assert html =~ "A description isn&#39;t a runnable spec yet."
    assert html =~ "Write spec"
    assert html =~ "Fast spec"
    assert html =~ "Create spec.md manually"
    refute html =~ "Run spec"
    refute html =~ "Switch to Build"
    assert length(Regex.scan(~r/bg-cta text-white/, html)) == 1

    # Server-side guard refuses direct start_run and run_spec events
    render_hook(view, "start_run", %{})
    refute_received {:fake_runtime, {:start_run, _, _}}
    assert render(view) =~ "A description isn&#39;t a runnable spec yet."

    render_hook(view, "run_spec", %{})
    refute_received {:fake_runtime, {:start_run, _, _}}

    # Launching Fast spec directly from the blurb-only card passes the thread's blurb
    view
    |> element("#spec-not-ready-card button", "Fast spec")
    |> render_click()

    assert_received {:fake_runtime,
                     {:run_planner, tid, "Send an email alert before accounts hit their limit.",
                      [mode: :fast]}}

    assert tid == thread.id
  end

  test "manual creation waits for Save and preserves a concurrent spec", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Workspace", repo_paths: ["/tmp/app"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Build a report"})
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    render_hook(view, "create_starter_spec", %{})
    refute File.exists?(SpecFiles.spec_path(thread))
    render_hook(view, "start_run", %{})
    refute_received {:fake_runtime, {:start_run, _, _}}

    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Other tab")
    render_hook(view, "save_file", %{"file" => %{"content" => "# Draft"}})
    assert {:ok, "# Other tab"} = SpecFiles.read_file(thread, "spec.md")
    render_hook(view, "create_starter_spec", %{})
    assert {:ok, "# Other tab"} = SpecFiles.read_file(thread, "spec.md")

    :ok = SpecFiles.delete_file(thread, "spec.md")
    render_hook(view, "create_starter_spec", %{})
    render_hook(view, "save_file", %{"file" => %{"content" => "# Saved draft"}})
    assert {:ok, "# Saved draft"} = SpecFiles.read_file(thread, "spec.md")
  end

  test "Stop recovers an interrupted planner and closes its progress card", %{conn: conn} do
    Application.put_env(:factory_harness_ui, :runtime_module, FactoryHarnessUi.Runtime)
    {:ok, ws} = Workspaces.create_workspace(%{name: "Workspace", repo_paths: ["/tmp/app"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Report", status: "planning"})

    {:ok, _} =
      Threads.create_message(thread, %{
        role: "planner",
        author: "Planner",
        kind: "progress",
        body: "Drafting",
        metadata: %{
          "kind" => "spec_lifecycle",
          "mode" => "fast",
          "state" => "running",
          "steps" => [
            %{
              "id" => "fast_spec",
              "index" => 1,
              "status" => "running",
              "label" => "Draft",
              "output_file" => "spec.md",
              "file_written" => false
            }
          ]
        }
      })

    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    render_hook(view, "create_starter_spec", %{})
    refute File.exists?(SpecFiles.spec_path(thread))
    render_hook(view, "stop_planning", %{})
    assert Threads.get_thread!(thread.id).status == "draft"
    assert [card] = Threads.list_messages(thread.id)
    assert card.metadata["state"] == "cancelled"
    assert [%{"status" => "cancelled"}] = card.metadata["steps"]
    refute FactoryHarnessUi.Runtime.planner_active?(thread.id)
  end

  test "Stop recovers an interrupted planner on a waiting_decision thread without changing status",
       %{conn: conn} do
    Application.put_env(:factory_harness_ui, :runtime_module, FactoryHarnessUi.Runtime)
    {:ok, ws} = Workspaces.create_workspace(%{name: "Workspace", repo_paths: ["/tmp/app"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Decide", status: "waiting_decision"})

    {:ok, _} =
      Threads.create_message(thread, %{
        role: "planner",
        author: "Planner",
        kind: "progress",
        body: "Drafting",
        metadata: %{
          "kind" => "spec_lifecycle",
          "mode" => "fast",
          "state" => "running",
          "steps" => []
        }
      })

    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    render_hook(view, "stop_planning", %{})

    assert Threads.get_thread!(thread.id).status == "waiting_decision"
    assert [card] = Threads.list_messages(thread.id)
    assert card.metadata["state"] == "cancelled"
  end

  test "3-step spec_lifecycle progress card renders clickable artifacts and Run spec unlocks when spec.md is ready",
       %{conn: conn} do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} = Threads.create_thread(ws, %{title: "Invoice exports", status: "planning"})

    {:ok, _} =
      SpecFiles.write_file(thread, "proposal.md", "# Proposal\n\nReuse existing export guard.\n")

    {:ok, lifecycle_msg} =
      Threads.create_message(thread, %{
        role: "planner",
        author: "Claude Code",
        kind: "progress",
        body: "Running 3-step spec lifecycle",
        metadata: %{
          "kind" => "spec_lifecycle",
          "mode" => "full",
          "state" => "running",
          "current_step_id" => "critic",
          "steps" => [
            %{
              "id" => "scout_propose",
              "index" => 1,
              "label" => "Scout & propose",
              "description" => "Inspect repo & write proposal.md",
              "output_file" => "proposal.md",
              "status" => "completed",
              "duration_ms" => 12_400,
              "file_written" => true
            },
            %{
              "id" => "critic",
              "index" => 2,
              "label" => "Independent critic",
              "description" => "Stress-test proposal & write critique.md",
              "output_file" => "critique.md",
              "status" => "running",
              "duration_ms" => nil,
              "file_written" => false
            },
            %{
              "id" => "write_spec",
              "index" => 3,
              "label" => "Write spec",
              "description" => "Settle edge cases & write spec.md",
              "output_file" => "spec.md",
              "status" => "pending",
              "duration_ms" => nil,
              "file_written" => false
            }
          ]
        }
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    assert html =~ "Write spec · 3-step lifecycle"
    assert html =~ "Running"
    assert html =~ "Stop planning"
    assert html =~ "Scout &amp; propose"
    assert html =~ "Independent critic"
    assert html =~ "Write spec"
    assert html =~ "12.4s"
    assert html =~ "proposal.md"
    refute html =~ "Run spec"

    # Clicking proposal.md pill inside the lifecycle card opens it in the right sidebar
    view
    |> element("#spec-lifecycle-#{lifecycle_msg.id} button", "proposal.md")
    |> render_click()

    assert render(view) =~ "Reuse existing export guard."

    # Complete lifecycle: write critique.md and spec.md, mark completed & draft
    {:ok, _} = SpecFiles.write_file(thread, "critique.md", "# Critique\n\nCheck 10k row limit.\n")

    {:ok, _} =
      SpecFiles.write_file(
        thread,
        "spec.md",
        "# Invoice exports\n\nOwner-only export endpoint.\n\n- REQ-1: Refuse non-owner exports with 403.\n"
      )

    {:ok, _} =
      Threads.update_message(lifecycle_msg, %{
        metadata: %{
          "kind" => "spec_lifecycle",
          "mode" => "full",
          "state" => "completed",
          "current_step_id" => nil,
          "steps" => [
            %{
              "id" => "scout_propose",
              "index" => 1,
              "label" => "Scout & propose",
              "description" => "Inspect repo & write proposal.md",
              "output_file" => "proposal.md",
              "status" => "completed",
              "duration_ms" => 12_400,
              "file_written" => true
            },
            %{
              "id" => "critic",
              "index" => 2,
              "label" => "Independent critic",
              "description" => "Stress-test proposal & write critique.md",
              "output_file" => "critique.md",
              "status" => "completed",
              "duration_ms" => 8_200,
              "file_written" => true
            },
            %{
              "id" => "write_spec",
              "index" => 3,
              "label" => "Write spec",
              "description" => "Settle edge cases & write spec.md",
              "output_file" => "spec.md",
              "status" => "completed",
              "duration_ms" => 9_100,
              "file_written" => true
            }
          ]
        }
      })

    {:ok, _} = Threads.update_thread_status(thread, "draft")

    done_html = render(view)
    assert done_html =~ "Completed"
    assert done_html =~ "spec.md"
    assert done_html =~ "proposal.md"
    assert done_html =~ "critique.md"
    assert done_html =~ "Run spec"

    # Clicking Run spec in the header now succeeds and calls Runtime.start_run
    view
    |> element("#header-run-spec-btn")
    |> render_click()

    assert_received {:fake_runtime, {:start_run, tid, []}}
    assert tid == thread.id
  end

  test "Builder and Reviewer dropdowns expose the exact same 5 standard pinned models", %{
    conn: conn
  } do
    expected_ids = Enum.map(Models.standard(), & &1.id)

    assert expected_ids == [
             "tencent/hy4.1-flash",
             "deepseek/deepseek-v4.1-flash-1214",
             "mistralai/mistral-5-nano",
             "meta/muse-ember-1.1",
             "subq/subq-savant-1.5"
           ]

    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} =
      Threads.create_thread(ws, %{
        title: "Model parity check",
        builder: "mistralai/mistral-5-nano",
        reviewer: "meta/muse-ember-1.1"
      })

    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Model parity\n\nVerify 5 models.\n")

    {:ok, view, _composer_html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Open Channel Models popover -> Builder control offers all 5 standard pinned models.
    view
    |> element("#composer-roles-trigger")
    |> render_click()

    view
    |> element("#role-model-trigger-builder")
    |> render_click()

    view
    |> element("#role-model-popover-builder button[role='tab']", "All models")
    |> render_click()

    builder_html = render(view)
    assert Enum.all?(expected_ids, &(builder_html =~ &1))

    # Reviewer control offers the same 5 standard pinned models.
    view
    |> element("#role-model-trigger-reviewer")
    |> render_click()

    view
    |> element("#role-model-popover-reviewer button[role='tab']", "All models")
    |> render_click()

    reviewer_html = render(view)
    assert Enum.all?(expected_ids, &(reviewer_html =~ &1))

    view
    |> element("#role-model-trigger-reviewer")
    |> render_click()

    # Opening right sidebar keeps Channel Models popover values intact
    view
    |> element("div[aria-label='Pinned to thread'] button", "spec.md")
    |> render_click()

    compact_html = render(view)
    assert compact_html =~ "Mistral 5 Nano"
    assert compact_html =~ "Muse Ember 1.1"

    # New spec thread form also exposes the exact same 5 standard models for Builder & Reviewer
    view
    |> element("button[aria-label='New spec thread']")
    |> render_click()

    new_html = render(view)
    assert extract_select_values(new_html, "new-thread-builder") == expected_ids
    assert extract_select_values(new_html, "new-thread-reviewer") == expected_ids
  end

  # mix test test/factory_harness_ui_web/live/thread_live_test.exs --only slow_account
  @tag :slow_account
  test "a pending GitHub probe does not block planner changes", %{conn: conn} do
    parent = self()
    previous = Application.get_env(:factory_harness_ui, :local_env_opts)
    on_exit(fn -> restore_env(:local_env_opts, previous) end)

    Application.put_env(:factory_harness_ui, :local_env_opts,
      probe_github: true,
      find_executable: fn
        "gh" -> "gh"
        _ -> nil
      end,
      cmd_runner: fn _, _, _ ->
        send(parent, {:probing, self()})

        receive do
          :release -> {"local-user", 0}
        end
      end
    )

    {:ok, ws} = Workspaces.create_workspace(%{name: "Probe", repo_paths: ["/tmp/probe"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Pending"})
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    assert_receive {:probing, probe}, 1_000
    render_change(view, "update_models", %{"models" => %{"planner" => "claude:sonnet"}})
    assert Threads.get_thread!(thread.id).planner == "claude:sonnet"
    assert Process.alive?(probe)
    send(probe, :release)
    render_async(view)
  end

  test "composer shows the selected model and choosing a preset persists as workspace default",
       %{conn: conn} do
    stub_catalog(%{
      "claude" =>
        catalog_entry("claude", true, [%{id: "opus", label: "Opus", default: true}], %{
          id: "claude-opus-5-6",
          label: "Opus 5.6"
        }),
      "codex" =>
        catalog_entry(
          "codex",
          true,
          [%{id: "gpt-test-1", label: "GPT Test 1", default: false}],
          nil
        ),
      "agy" => catalog_entry("agy", true, [], nil)
    })

    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Model Menu", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} =
      Threads.create_thread(ws, %{title: "Menu models", planner: "claude:opus"})

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Open Channel Models popover -> Planner shows Opus, and All models shows GPT Test 1
    view
    |> element("#composer-roles-trigger")
    |> render_click()

    assert render(view) =~ "Opus"

    view
    |> element("#role-model-trigger-planner")
    |> render_click()

    view
    |> element("#role-model-popover-planner button[role='tab']", "All models")
    |> render_click()

    popover_html = render(view)
    assert popover_html =~ "Claude Code"
    assert popover_html =~ "gpt-test-1"
    assert popover_html =~ "GPT Test 1"

    view
    |> render_change("update_models", %{"models" => %{"planner" => "codex:gpt-test-1"}})

    assert Threads.get_thread!(thread.id).planner == "codex:gpt-test-1"
    assert Workspaces.get_workspace!(ws.id).default_planner == "codex:gpt-test-1"

    # A new thread started from the form inherits the workspace default.
    view
    |> element("button[aria-label='New spec thread']")
    |> render_click()

    view
    |> form("#new-thread-form", thread: %{title: "Inherited model"})
    |> render_submit()

    [_, inherited] =
      Threads.list_threads(ws.id) |> Enum.sort_by(& &1.id)

    assert inherited.planner == "codex:gpt-test-1"
  end

  # mix test test/factory_harness_ui_web/live/thread_live_test.exs --only workhorse_choice
  @tag :workhorse_choice
  test "other workhorse model validates, cancels, and stores only after Use model",
       %{conn: conn} do
    stub_catalog(%{
      "claude" =>
        catalog_entry("claude", true, [%{id: "opus", label: "Opus", default: true}], nil),
      "codex" => catalog_entry("codex", true, [], nil),
      "agy" => catalog_entry("agy", true, [], nil)
    })

    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Workhorse", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} =
      Threads.create_thread(ws, %{title: "Workhorse choice", planner: "claude"})

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    sentinel = FactoryHarnessUi.PlannerSelection.other_workhorse_sentinel()

    view
    |> render_change("update_models", %{"models" => %{"planner" => sentinel}})

    assert render(view) =~ "OpenRouter model ID"
    assert Threads.get_thread!(thread.id).planner == "claude"

    # Invalid typed model: error beside the field, typed text kept, nothing stored.
    view
    |> form("#role-model-popover-planner-workhorse-form", workhorse_model: "not-a-model")
    |> render_submit()

    html = render(view)
    assert html =~ "vendor/model"
    assert html =~ ~s(value="not-a-model")
    assert Threads.get_thread!(thread.id).planner == "claude"

    # Cancel restores the previous selection and stores nothing.
    view
    |> element("button[phx-click='cancel_workhorse_model']")
    |> render_click()

    refute render(view) =~ "OpenRouter model ID"
    assert Threads.get_thread!(thread.id).planner == "claude"
    assert Workspaces.get_workspace!(ws.id).default_planner == "claude"

    # A typed workhorse applies only to this thread.
    view
    |> element("#role-model-trigger-planner")
    |> render_click()

    view
    |> element("#role-model-trigger-planner")
    |> render_click()

    view
    |> render_change("update_models", %{"models" => %{"planner" => sentinel}})

    # The last change received by the server can lag behind a paste or clear.
    view
    |> form("#role-model-popover-planner-workhorse-form", workhorse_model: "vendor/previous")
    |> render_change()

    view
    |> form("#role-model-popover-planner-workhorse-form", workhorse_model: "")
    |> render_submit()

    assert Threads.get_thread!(thread.id).planner == "claude"

    view
    |> form("#role-model-popover-planner-workhorse-form",
      workhorse_model: "deepseek/deepseek-v4-test"
    )
    |> render_submit()

    assert Threads.get_thread!(thread.id).planner ==
             "pi:openrouter/deepseek/deepseek-v4-test"

    assert Workspaces.get_workspace!(ws.id).default_planner == "claude"
  end

  # mix test test/factory_harness_ui_web/live/thread_live_test.exs --only workhorse_choice
  @tag :workhorse_choice
  test "new thread uses the latest custom planner change when the button sends an empty value",
       %{conn: conn} do
    stub_catalog(%{"claude" => catalog_entry("claude", true, [], nil)})
    {:ok, ws} = Workspaces.create_workspace(%{name: "Planner", repo_paths: ["/tmp/harbor-api"]})
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}")
    render_click(view, "start_new_thread")
    sentinel = FactoryHarnessUi.PlannerSelection.other_workhorse_sentinel()

    view |> form("#new-thread-form", thread: %{planner: sentinel}) |> render_change()

    for id <- ["vendor/previous", "vendor/current"] do
      view |> form("#new-thread-form", workhorse_model: id) |> render_change()
    end

    view |> element("button[phx-click='use_workhorse_model']") |> render_click(%{"value" => ""})
    view |> form("#new-thread-form", thread: %{title: "Custom planner"}) |> render_submit()

    assert [thread] = Threads.list_threads(ws.id)
    assert thread.planner == "pi:openrouter/vendor/current"
  end

  test "accounts page shows model counts and failed-refresh status per CLI", %{conn: conn} do
    refreshed_at = DateTime.utc_now()

    stub_catalog(%{
      "claude" => %{
        catalog_entry("claude", true, [%{id: "opus", label: "Opus", default: true}], nil)
        | refreshed_at: refreshed_at,
          last_error: "timeout"
      },
      "codex" => %{
        catalog_entry(
          "codex",
          true,
          [
            %{id: "gpt-x", label: "GPT X", default: true},
            %{id: "gpt-y", label: "GPT Y", default: false}
          ],
          nil
        )
        | refreshed_at: refreshed_at
      },
      "agy" => catalog_entry("agy", true, [], nil)
    })

    {:ok, _view, html} = live(conn, ~p"/accounts")

    # Rows only render for CLIs installed on this machine.
    if FactoryHarnessUi.Runtime.PlannerRunner.find_cli_executable("claude") do
      assert html =~ "Showing the list from"
    end

    if FactoryHarnessUi.Runtime.PlannerRunner.find_cli_executable("codex") do
      assert html =~ "2 models · refreshed"
    end
  end

  test "accounts page picks up refresh-error broadcasts even when models are unchanged",
       %{conn: conn} do
    refreshed_at = ~U[2026-12-27 04:00:00Z]

    stub_catalog(%{
      "claude" => %{
        catalog_entry("claude", true, [%{id: "opus", label: "Opus", default: true}], nil)
        | refreshed_at: refreshed_at
      },
      "codex" => catalog_entry("codex", true, [], nil),
      "agy" => catalog_entry("agy", true, [], nil)
    })

    {:ok, view, html} = live(conn, ~p"/accounts")

    if FactoryHarnessUi.Runtime.PlannerRunner.find_cli_executable("claude") do
      assert html =~ "1 models · refreshed"
      refute html =~ "Showing the list from"

      snapshot = FactoryHarnessUi.ModelCatalog.snapshot()

      failed_claude = %{snapshot.harnesses["claude"] | last_error: "timeout"}

      failed = %{
        snapshot
        | harnesses: Map.put(snapshot.harnesses, "claude", failed_claude)
      }

      Phoenix.PubSub.broadcast(
        FactoryHarnessUi.PubSub,
        FactoryHarnessUi.ModelCatalog.topic(),
        {:model_catalog_updated, failed}
      )

      assert render(view) =~ "Showing the list from"
    end
  end

  defp catalog_entry(harness, installed, models, default_model) do
    %{
      harness: harness,
      installed: installed,
      models: models,
      default_model: default_model,
      refreshed_at: nil,
      last_error: nil
    }
  end

  # Replaces the singleton catalog's ETS contents for the duration of a
  # test and restores them afterwards.
  defp stub_catalog(entries) do
    table = FactoryHarnessUi.ModelCatalog
    original = FactoryHarnessUi.ModelCatalog.snapshot()

    original_meta =
      case :ets.lookup(table, :meta) do
        [{:meta, meta}] -> meta
        [] -> %{pi_installed: false, refreshing: false}
      end

    Enum.each(entries, fn {harness, entry} -> :ets.insert(table, {harness, entry}) end)
    :ets.insert(table, {:meta, %{pi_installed: true, refreshing: false}})

    on_exit(fn ->
      Enum.each(original.harnesses, fn {harness, entry} ->
        :ets.insert(table, {harness, Map.put(entry, :harness, harness)})
      end)

      :ets.insert(table, {:meta, original_meta})
    end)

    :ok
  end

  defp extract_select_values(html, select_id) do
    case Regex.run(~r/<select[^>]*id="#{select_id}"[^>]*>(.*?)<\/select>/s, html) do
      [_, inner] ->
        Regex.scan(~r/<option[^>]*value="([^"]+)"/, inner)
        |> Enum.map(fn [_, val] -> val end)

      nil ->
        []
    end
  end

  test "a later stop on the same run invalidates resume and PR confirmation", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Retries", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Retry queue", status: "blocked"})

    {:ok, run} =
      Threads.create_run(thread, %{
        status: "blocked",
        result_json: %{"resumable" => true, "reviewed" => false}
      })

    result = %{
      role: "builder",
      author: "Builder",
      kind: "result",
      metadata: %{
        "run_id" => run.id,
        "outcome" => "budget",
        "diff_files" => [%{"path" => "retry.ex"}]
      }
    }

    {:ok, first} = Threads.create_message(thread, result)
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    view |> element("#message-#{first.id} [phx-click=start_open_pr]") |> render_click()
    {:ok, current} = Threads.create_message(thread, result)

    stale = %{"run_id" => run.id, "result_id" => first.id}
    render_submit(view, "resume_run", %{"resume" => stale})

    render_submit(view, "confirm_open_pr", %{
      "pr" => Map.merge(stale, %{"title" => "Old", "allow_blocked" => "true"})
    })

    refute_received {:fake_runtime, {:resume_run, _, _, _}}
    refute_received {:fake_runtime, {:open_pr, _, _, _}}

    view |> element("#message-#{current.id} [phx-click=start_open_pr]") |> render_click()
    view |> form("#open-pr-form") |> render_submit()
    assert_received {:fake_runtime, {:open_pr, _, _, opts}}
    assert opts[:allow_blocked]
    assert opts[:body] =~ "blocked run"
    assert opts[:body] =~ "has not completed review"
  end

  test "blocked resumable run surfaces reason, Not reviewed yet, checkout/branch info, Resume run, and Open PR anyway",
       %{conn: conn} do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} = Threads.create_thread(ws, %{title: "Usage alerts", status: "blocked"})

    {:ok, _} =
      SpecFiles.write_file(
        thread,
        "spec.md",
        "# Add usage alerts\n\nAlert account owners at 80% and 100%.\n"
      )

    checkout_dir = "/tmp/state/checkouts/run-42"

    Application.put_env(:factory_harness_ui, :fake_checkout_info, %{
      exists?: true,
      isolation: "isolated_clone",
      branch: "fix/runserver-stderr-and-flag-probe",
      start_commit: "fe7e748",
      target_pr_branch: "spec/usage-alerts",
      checkout_dir: checkout_dir
    })

    {:ok, run} =
      Threads.create_run(thread, %{
        status: "blocked",
        checkout_dir: checkout_dir,
        run_dir: "/tmp/state/runs/run-42",
        budget_usd: 5.0,
        cost_usd: 0.41,
        error_message: "Stopped after 25 turns before running final review.",
        result_json: %{
          "outcome" => "turn-limit",
          "reason" => "Stopped after 25 turns before running final review.",
          "turns" => 25,
          "reviewed" => false,
          "reviews" => 0,
          "resumable" => true,
          "total_cost_usd" => 0.41
        }
      })

    {:ok, result_msg} =
      Threads.create_message(thread, %{
        role: "builder",
        author: "HY4.1 Flash",
        kind: "result",
        body: "Implemented threshold checks but hit turn limit before review.",
        metadata: %{
          "run_id" => run.id,
          "outcome" => "turn-limit",
          "reason" => "Stopped after 25 turns before running final review.",
          "turns" => 25,
          "reviewed" => false,
          "reviews" => 0,
          "resumable" => true,
          "cost_usd" => 0.41,
          "diff_files" => [%{"path" => "lib/alerts.ex", "additions" => 18, "deletions" => 2}]
        }
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # 1. Why it's blocked in both top notice and result card callout + turns
    assert html =~ ~s(id="blocked-run-banner")
    assert html =~ "Turn limit reached"
    assert html =~ "Stopped after 25 turns before running final review."
    assert html =~ "25 turns"
    assert html =~ ~s(id="result-blocked-callout-#{result_msg.id}")

    # 2. Explicit review status pill (never silent)
    assert html =~ "Not reviewed yet"

    # 3. Checkout & branch visibility in header checkout popover and result card
    assert has_element?(view, "#header-checkout-trigger")
    view |> element("#header-checkout-trigger") |> render_click()
    checkout_html = render(view)
    assert checkout_html =~ ~s(id="run-checkout-info")
    assert checkout_html =~ "Isolated clone"
    assert checkout_html =~ "fix/runserver-stderr-and-flag-probe"
    assert checkout_html =~ "@ fe7e748"
    assert checkout_html =~ "spec/usage-alerts"
    assert checkout_html =~ checkout_dir
    view |> element("#header-checkout-trigger") |> render_click()

    # 4. Recovery actions: primary Resume run + secondary Open PR anyway + Open thread
    assert html =~ "Resume run"
    assert html =~ "Open PR anyway"
    assert has_element?(view, "#blocked-run-banner", "Not reviewed yet")
    assert has_element?(view, "#blocked-banner-open-thread", "Open thread")
    assert has_element?(view, "#blocked-run-banner button", "Open PR anyway")
    assert has_element?(view, "#run-card-reason-#{run.id}", "Stopped after 25 turns")
    assert length(Regex.scan(~r/<h1\b/, html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, html)) == 1

    # Open PR anyway opens confirmation form with unreviewed warning and calls open_pr(allow_blocked: true)
    view
    |> element("#message-#{result_msg.id} button", "Open PR anyway")
    |> render_click()

    pr_form_html = render(view)
    assert pr_form_html =~ "Opening a pull request from a blocked run"
    assert pr_form_html =~ "(not reviewed yet)"

    view
    |> form("#open-pr-form",
      pr: %{
        title: "WIP: Add usage alerts",
        body: "Publishing blocked checkout diff for manual review."
      }
    )
    |> render_submit()

    assert_received {:fake_runtime,
                     {:open_pr, thread_id, run_id,
                      [
                        title: "WIP: Add usage alerts",
                        body: "Publishing blocked checkout diff for manual review.",
                        allow_blocked: true
                      ]}}

    assert thread_id == thread.id
    assert run_id == run.id

    # Now test Resume run with optional follow-up instruction on a second blocked thread
    {:ok, thread2} = Threads.create_thread(ws, %{title: "Retry queue", status: "blocked"})
    {:ok, _} = SpecFiles.write_file(thread2, "spec.md", "# Retry queue\n\nBackoff retries.\n")

    {:ok, run2} =
      Threads.create_run(thread2, %{
        status: "blocked",
        checkout_dir: "/tmp/state/checkouts/run-43",
        run_dir: "/tmp/state/runs/run-43",
        budget_usd: 5.0,
        cost_usd: 0.30,
        result_json: %{
          "outcome" => "budget",
          "reason" => "Budget cap reached during verification.",
          "turns" => 12,
          "reviewed" => false,
          "reviews" => 0,
          "resumable" => true
        }
      })

    {:ok, _} =
      Threads.create_message(thread2, %{
        role: "builder",
        author: "HY4.1 Flash",
        kind: "result",
        body: "Paused at budget cap.",
        metadata: %{
          "run_id" => run2.id,
          "outcome" => "budget",
          "reason" => "Budget cap reached during verification.",
          "turns" => 12,
          "reviewed" => false,
          "reviews" => 0,
          "resumable" => true,
          "diff_files" => [%{"path" => "lib/retry.ex", "additions" => 9, "deletions" => 0}]
        }
      })

    {:ok, view2, _html2} =
      live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread2.id}?run=#{run2.id}")

    view2
    |> form("#resume-run-form", resume: %{message: "Finish tests and run isolated review."})
    |> render_submit()

    assert_received {:fake_runtime,
                     {:resume_run, t2_id, r2_id,
                      [message: "Finish tests and run isolated review."]}}

    assert t2_id == thread2.id
    assert r2_id == run2.id
    assert render(view2) =~ "Resumed Factory Harness run"
  end

  test "merged and closed PR threads render distinct badges, exclude Working and Needs you counts, and guard ghost working state",
       %{conn: conn} do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, merged_thread} =
      Threads.create_thread(ws, %{
        title: "Token rotation",
        status: "merged",
        pr_number: 405,
        pr_url: "https://github.com/PathGuided/harbor-api/pull/405"
      })

    {:ok, closed_thread} =
      Threads.create_thread(ws, %{
        title: "Legacy export",
        status: "closed",
        pr_number: 399,
        pr_url: "https://github.com/PathGuided/harbor-api/pull/399"
      })

    {:ok, ghost_working_thread} =
      Threads.create_thread(ws, %{title: "Ghost working", status: "working"})

    {:ok, _} =
      SpecFiles.write_file(merged_thread, "spec.md", "# Token rotation\n\nRotate API tokens.\n")

    {:ok, _} =
      Threads.create_message(merged_thread, %{
        role: "system",
        author: "GitHub",
        kind: "pr",
        body: "Pull request #405 was merged.",
        metadata: %{
          "event" => "merged",
          "number" => 405,
          "url" => "https://github.com/PathGuided/harbor-api/pull/405",
          "branch" => "spec/token-rotation"
        }
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{merged_thread.id}")

    # Merged & Closed appear in Finished with badges; Working and Needs you are both 0
    assert html =~ "Finished"
    assert html =~ "token-rotation"
    assert html =~ "legacy-export"
    assert html =~ "Merged"
    assert html =~ "Closed"
    assert html =~ ~s(id="header-pr-status-pill")
    assert html =~ "Merged · PR #405"
    assert html =~ "https://github.com/PathGuided/harbor-api/pull/405"
    assert has_element?(view, "#sidebar-needs-count", "0")
    assert has_element?(view, "#sidebar-working-count", "0")
    refute html =~ ~s(id="live-status-banner")
    refute html =~ "Open pull request"
    refute html =~ "Refresh PR status"

    # Switching to the closed thread shows Closed badge and still 0 Working/Needs you
    {:ok, closed_view, closed_html} =
      live(conn, ~p"/workspaces/#{ws.id}/threads/#{closed_thread.id}")

    assert closed_html =~ "Closed · PR #399"
    assert has_element?(closed_view, "#sidebar-needs-count", "0")
    assert has_element?(closed_view, "#sidebar-working-count", "0")

    # Ghost working thread with no active RunServer/PlannerRunner does not show live working banner
    {:ok, ghost_view, ghost_html} =
      live(conn, ~p"/workspaces/#{ws.id}/threads/#{ghost_working_thread.id}")

    assert ghost_html =~ "Stopped · not running"
    refute ghost_html =~ ~s(id="live-status-banner")
    assert has_element?(ghost_view, "#sidebar-working-count", "0")
  end

  test "sync_pr_status event updates an open PR thread to merged cleanly", %{conn: conn} do
    prev_gh = Application.get_env(:factory_harness_ui, :gh_cmd_fun)

    Application.put_env(:factory_harness_ui, :gh_cmd_fun, fn "gh", args, _opts ->
      assert "pr" in args
      assert "view" in args

      {Jason.encode!(%{
         "state" => "MERGED",
         "mergedAt" => "2026-12-28T01:00:00Z",
         "url" => "https://github.com/PathGuided/harbor-api/pull/418"
       }), 0}
    end)

    on_exit(fn -> restore_env(:gh_cmd_fun, prev_gh) end)

    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} =
      Threads.create_thread(ws, %{
        title: "Usage alerts",
        status: "pr_open",
        pr_number: 418,
        pr_url: "https://github.com/PathGuided/harbor-api/pull/418"
      })

    {:ok, _} =
      Threads.create_message(thread, %{
        role: "system",
        author: "GitHub",
        kind: "pr",
        body: "Opened pull request #418.",
        metadata: %{
          "number" => 418,
          "url" => "https://github.com/PathGuided/harbor-api/pull/418",
          "branch" => "spec/usage-alerts"
        }
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    assert html =~ "PR #418 open"

    view |> element("#header-more-btn") |> render_click()
    assert render(view) =~ "Refresh PR status"

    view
    |> element("#header-sync-pr-btn")
    |> render_click()

    updated_html = render(view)
    assert updated_html =~ "Merged · PR #418"
    assert updated_html =~ "Pull request #418 was merged."
    assert updated_html =~ "PR status updated: Merged"
    assert has_element?(view, "#sidebar-working-count", "0")
    assert has_element?(view, "#sidebar-needs-count", "0")
    view |> element("#header-more-btn") |> render_click()
    refute render(view) =~ "Refresh PR status"

    assert Threads.get_thread!(thread.id).status == "merged"
  end

  test "reconciled interrupted blocked run shows restart reason and Resume run button", %{
    conn: conn
  } do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} = Threads.create_thread(ws, %{title: "Restart recovery", status: "blocked"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Restart recovery\n\nRecover safely.\n")

    {:ok, run} =
      Threads.create_run(thread, %{
        status: "blocked",
        checkout_dir: "/tmp/state/checkouts/run-99",
        run_dir: "/tmp/state/runs/run-99",
        budget_usd: 5.0,
        cost_usd: 0.12,
        error_message: "Server restarted while run was in progress.",
        result_json: %{
          "outcome" => "interrupted",
          "reason" => "Server restarted while run was in progress.",
          "resumable" => true
        }
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    assert html =~ ~s(id="blocked-run-banner")
    assert html =~ "Interrupted"
    assert html =~ "Server restarted while run was in progress."
    assert html =~ "Not reviewed yet"
    assert html =~ "Resume run"
    assert has_element?(view, "#blocked-banner-open-thread", "Open thread")

    assert has_element?(
             view,
             "#run-card-reason-#{run.id}",
             "Server restarted while run was in progress."
           )

    assert has_element?(view, "#sidebar-working-count", "0")
    assert has_element?(view, "#sidebar-needs-count", "1")
    refute html =~ ~s(id="live-status-banner")
    assert length(Regex.scan(~r/bg-cta text-white/, html)) == 1

    view
    |> element("#blocked-run-banner button", "Resume run")
    |> render_click()

    assert_received {:fake_runtime, {:resume_run, tid, rid, []}}
    assert tid == thread.id
    assert rid == run.id
    assert render(view) =~ "Resumed Factory Harness run"
  end

  test "blocked thread with closed drawer and no result message shows banner reason, review status, Open thread, and Run card snippet",
       %{conn: conn} do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} =
      Threads.create_thread(ws, %{title: "Closed drawer blocked", status: "blocked"})

    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Closed drawer blocked\n\nRecover.\n")

    {:ok, run} =
      Threads.create_run(thread, %{
        status: "blocked",
        checkout_dir: "/tmp/state/checkouts/run-101",
        run_dir: "/tmp/state/runs/run-101",
        budget_usd: 5.0,
        cost_usd: 0.18,
        error_message: "Server restarted while run was in progress.",
        result_json: %{
          "outcome" => "interrupted",
          "reason" => "Server restarted while run was in progress.",
          "resumable" => true,
          "diff_files" => [%{"path" => "lib/alerts.ex", "additions" => 4, "deletions" => 1}]
        }
      })

    # Earlier builder progress message inside run thread (NO result message in channel)
    {:ok, _progress} =
      Threads.create_message(thread, %{
        role: "builder",
        author: "HY4.1 Flash",
        kind: "progress",
        body: "Edited lib/alerts.ex and started running tests.",
        metadata: %{"run_id" => run.id}
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Drawer is closed and no result message exists, yet banner + collapsed Run card explain why
    refute html =~ ~s(id="run-thread-pane")
    assert has_element?(view, "#blocked-run-banner")

    assert has_element?(
             view,
             "#blocked-run-banner",
             "Server restarted while run was in progress."
           )

    assert has_element?(view, "#blocked-run-banner", "Not reviewed yet")
    assert has_element?(view, "#blocked-run-banner button", "Resume run")
    assert has_element?(view, "#blocked-banner-open-thread", "Open thread")
    assert has_element?(view, "#blocked-run-banner button", "Open PR anyway")

    # Collapsed Run card surfaces the stop reason snippet, not the earlier progress line
    assert has_element?(
             view,
             "#run-card-reason-#{run.id}",
             "Server restarted while run was in progress."
           )

    assert length(Regex.scan(~r/bg-cta text-white/, html)) == 1

    # Clicking Open PR anyway from the banner works even without a channel result message
    view
    |> element("#blocked-run-banner button", "Open PR anyway")
    |> render_click()

    banner_form_html = render(view)
    assert banner_form_html =~ ~s(id="open-pr-form")
    assert banner_form_html =~ "Opening a pull request from a blocked run (not reviewed yet)."
    assert length(Regex.scan(~r/bg-cta text-white/, banner_form_html)) == 1

    view
    |> element("#open-pr-form button", "Cancel")
    |> render_click()

    # Clicking Open thread opens the right-hand Run Thread drawer and keeps <= 1 primary CTA
    view
    |> element("#blocked-banner-open-thread")
    |> render_click()

    open_html = render(view)
    assert open_html =~ ~s(id="run-thread-pane")
    refute has_element?(view, "#blocked-banner-open-thread")
    assert length(Regex.scan(~r/bg-cta text-white/, open_html)) == 1
  end

  test "blocked run with blank error_message and reason falls back to non-silent banner and Run card message",
       %{conn: conn} do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    {:ok, thread} = Threads.create_thread(ws, %{title: "Silent block guard", status: "blocked"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Silent block guard\n\nGuard.\n")

    {:ok, run} =
      Threads.create_run(thread, %{
        status: "blocked",
        error_message: nil,
        result_json: %{}
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    fallback = "Run stopped without a detailed reason — open the run thread to inspect."
    assert has_element?(view, "#blocked-run-banner", fallback)
    assert has_element?(view, "#blocked-run-banner", "Not reviewed yet")
    assert has_element?(view, "#blocked-banner-open-thread", "Open thread")
    assert has_element?(view, "#run-card-reason-#{run.id}", fallback)
    assert length(Regex.scan(~r/bg-cta text-white/, html)) <= 1
  end

  test "finished and merged threads do not show blocked-run-banner even when an older run was blocked",
       %{conn: conn} do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: ["/tmp/harbor-api"]})

    # 1. Finished thread (status "review" with older blocked run + newer finished run)
    {:ok, finished_thread} =
      Threads.create_thread(ws, %{title: "Recovered run", status: "review"})

    {:ok, _} = SpecFiles.write_file(finished_thread, "spec.md", "# Recovered run\n\nShip.\n")

    {:ok, _older_blocked} =
      Threads.create_run(finished_thread, %{
        status: "blocked",
        error_message: "Server restarted while run was in progress.",
        result_json: %{"outcome" => "interrupted", "resumable" => true}
      })

    {:ok, _newer_finished} =
      Threads.create_run(finished_thread, %{
        status: "finished",
        cost_usd: 0.42,
        result_json: %{"outcome" => "finished", "reviewed" => true, "verdict" => "pass"}
      })

    {:ok, _view1, html1} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{finished_thread.id}")
    refute html1 =~ ~s(id="blocked-run-banner")

    # 2. Merged thread whose only run was blocked (e.g. opened PR anyway and merged)
    {:ok, merged_thread} =
      Threads.create_thread(ws, %{
        title: "Merged blocked run",
        status: "merged",
        pr_number: 512,
        pr_url: "https://github.com/PathGuided/harbor-api/pull/512"
      })

    {:ok, _} = SpecFiles.write_file(merged_thread, "spec.md", "# Merged blocked run\n\nDone.\n")

    {:ok, _blocked_only} =
      Threads.create_run(merged_thread, %{
        status: "blocked",
        error_message: "Budget cap reached during verification.",
        result_json: %{"outcome" => "budget", "resumable" => true}
      })

    {:ok, _view2, html2} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{merged_thread.id}")
    refute html2 =~ ~s(id="blocked-run-banner")
  end

  describe "models page and role controls" do
    test "update_models saves model and reasoning level together", %{conn: conn} do
      stub_catalog(%{
        "claude" =>
          catalog_entry("claude", true, [%{id: "opus", label: "Opus", default: true}], nil),
        "codex" =>
          catalog_entry(
            "codex",
            true,
            [
              %{
                id: "gpt-x",
                label: "GPT X",
                default: true,
                reasoning_levels: ["low", "medium", "high"]
              }
            ],
            %{id: "gpt-x", label: "GPT X"}
          ),
        "agy" => catalog_entry("agy", true, [], nil)
      })

      {:ok, ws} =
        Workspaces.create_workspace(%{name: "Controls", repo_paths: ["/tmp/controls"]})

      {:ok, thread} =
        Threads.create_thread(ws, %{
          title: "Level changes",
          planner: "claude:opus",
          planner_reasoning: "max"
        })

      {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

      view
      |> render_change("update_models", %{"models" => %{"planner" => "codex:gpt-x"}})

      saved = Threads.get_thread!(thread.id)
      assert saved.planner == "codex:gpt-x"
      assert saved.planner_reasoning == "high"
      ws = Workspaces.get_workspace!(ws.id)
      assert ws.default_planner == "codex:gpt-x"
      assert ws.default_planner_reasoning == "high"

      view
      |> render_change("update_models", %{"models" => %{"planner_reasoning" => "low"}})

      assert Threads.get_thread!(thread.id).planner_reasoning == "low"
      assert Workspaces.get_workspace!(ws.id).default_planner_reasoning == "low"
    end

    test "/models and back keeps the thread and composer draft", %{conn: conn} do
      {:ok, ws} =
        Workspaces.create_workspace(%{name: "Models route", repo_paths: ["/tmp/models-route"]})

      {:ok, thread} = Threads.create_thread(ws, %{title: "Keep draft"})
      {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Keep draft\n\nKeep me.\n")

      {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

      view
      |> render_change("composer_change", %{"composer" => %{"body" => "half-written draft"}})

      render_patch(view, ~p"/models?workspace_id=#{ws.id}&thread_id=#{thread.id}")
      html = render(view)
      assert html =~ "Models"
      assert html =~ ws.name
      assert page_title(view) =~ "Models"

      render_patch(view, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
      back_html = render(view)
      assert back_html =~ "half-written draft"
      assert page_title(view) =~ thread.slug
    end

    test "/models default saves for the workspace in the URL and changes no thread", %{
      conn: conn
    } do
      {:ok, ws_a} =
        Workspaces.create_workspace(%{name: "Workspace A", repo_paths: ["/tmp/ws-a"]})

      {:ok, ws_b} =
        Workspaces.create_workspace(%{name: "Workspace B", repo_paths: ["/tmp/ws-b"]})

      {:ok, thread_b} =
        Threads.create_thread(ws_b, %{title: "Thread B", builder: "tencent/hy4.1-flash"})

      {:ok, view, html} = live(conn, ~p"/models?workspace_id=#{ws_b.id}")
      assert html =~ "Workspace B"
      refute html =~ "Applies to new threads in Workspace A"

      view |> element("#models-role-change-builder") |> render_click()
      assert has_element?(view, "#models-picker-drawer")

      view
      |> element(
        "#models-picker-drawer button[phx-click='pick_role_model'][phx-value-model='meta/muse-ember-1.1']"
      )
      |> render_click()

      view |> element("#models-role-reasoning-builder-medium") |> render_click()

      assert Workspaces.get_workspace!(ws_b.id).default_builder == "meta/muse-ember-1.1"
      assert Workspaces.get_workspace!(ws_b.id).default_builder_reasoning == "medium"
      assert Workspaces.get_workspace!(ws_a.id).default_builder != "meta/muse-ember-1.1"
      assert Threads.get_thread!(thread_b.id).builder == "tencent/hy4.1-flash"
    end

    test "an unavailable Builder selection is refused on the thread control", %{conn: conn} do
      {:ok, ws} =
        Workspaces.create_workspace(%{name: "Refuse", repo_paths: ["/tmp/refuse"]})

      {:ok, thread} = Threads.create_thread(ws, %{title: "Refuse builder"})
      {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

      view
      |> render_change("update_models", %{"models" => %{"builder" => "subq/subq-savant-1.5"}})

      assert Threads.get_thread!(thread.id).builder == thread.builder
      assert render(view) =~ "Could not update models"
    end

    test "a control opened on thread A is closed after moving to thread B and B is unchanged", %{
      conn: conn
    } do
      {:ok, ws} =
        Workspaces.create_workspace(%{name: "Switch", repo_paths: ["/tmp/switch"]})

      {:ok, thread_a} = Threads.create_thread(ws, %{title: "Thread A"})
      {:ok, thread_b} = Threads.create_thread(ws, %{title: "Thread B"})

      {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread_a.id}")

      view
      |> element("#composer-roles-trigger")
      |> render_click()

      view
      |> element("#role-model-trigger-builder")
      |> render_click()

      assert render(view) =~ "role-model-popover-builder"

      render_patch(view, ~p"/workspaces/#{ws.id}/threads/#{thread_b.id}")
      refute render(view) =~ "role-model-popover-builder"
      refute render(view) =~ "composer-roles-popover"
      assert Threads.get_thread!(thread_b.id).builder == thread_b.builder
    end

    test "/models search trims and ignores case, with a no-match state and clear", %{conn: conn} do
      {:ok, ws} =
        Workspaces.create_workspace(%{name: "Search", repo_paths: ["/tmp/search"]})

      {:ok, view, _html} = live(conn, ~p"/models?workspace_id=#{ws.id}")
      catalog_html = view |> element("#models-tab-catalog") |> render_click()
      assert catalog_html =~ "Meta Muse Ember 1.1"

      view
      |> form("#models-search-form", query: "  MUSE  ")
      |> render_change()

      assert render(view) =~ "Meta Muse Ember 1.1"
      assert has_element?(view, "tr[data-model-key='meta/muse-ember-1.1']")
      refute has_element?(view, "tr[data-model-key='tencent/hy4.1-flash']")

      view
      |> form("#models-search-form", query: "no-such-model-xyz")
      |> render_change()

      assert render(view) =~ "models-no-match"

      view
      |> element("#models-no-match button", "Clear search")
      |> render_click()

      assert render(view) =~ "Tencent HY4.1 Flash"
      assert has_element?(view, "tr[data-model-key='tencent/hy4.1-flash']")
    end
  end

  describe "Run Thread pane and composer" do
    @tag :run_stream
    test "?run= opens the pane, rejects malformed and other-thread ids, and survives Accounts", %{
      conn: conn
    } do
      {:ok, ws} = Workspaces.create_workspace(%{name: "Threads", repo_paths: ["/tmp/demo"]})
      {:ok, thread} = Threads.create_thread(ws, %{title: "One"})
      {:ok, other} = Threads.create_thread(ws, %{title: "Two"})

      {:ok, run} =
        Threads.create_run(thread, %{status: "working", budget_usd: 5.0, cost_usd: 0.0})

      {:ok, other_run} =
        Threads.create_run(other, %{status: "working", budget_usd: 5.0, cost_usd: 0.0})

      {:ok, view, _} =
        live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}")

      assert :sys.get_state(view.pid).socket.assigns.sidebar_run_id == run.id

      view |> render_click("open_accounts", %{})
      view |> render_click("close_accounts", %{})
      render_click(view, "close_run_thread", %{})
      assert_patch(view, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

      {:ok, bad_view, _} =
        live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=abc")

      assert is_nil(:sys.get_state(bad_view.pid).socket.assigns.sidebar_run_id)

      {:ok, other_view, _} =
        live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{other_run.id}")

      assert is_nil(:sys.get_state(other_view.pid).socket.assigns.sidebar_run_id)
    end

    # mix test test/factory_harness_ui_web/live/thread_live_test.exs --only queue_integrity
    @tag :queue_integrity
    test "queue actions cannot resend or delete an ordinary thread message", %{conn: conn} do
      {:ok, ws} = Workspaces.create_workspace(%{name: "Builder", repo_paths: ["/tmp/demo"]})
      {:ok, thread} = Threads.create_thread(ws, %{title: "Queue", status: "working"})
      {:ok, run} = Threads.create_run(thread, %{status: "working"})

      {:ok, message} =
        Threads.create_message(thread, %{
          role: "builder",
          author: "Builder",
          kind: "chat",
          body: "Progress",
          metadata: %{"run_id" => run.id}
        })

      Application.put_env(:factory_harness_ui, :fake_active_threads, [thread.id])
      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}")

      params = %{"run_id" => to_string(run.id), "queue_id" => "msg-#{message.id}"}
      render_click(view, "promote_queued_follow_up", params)
      render_click(view, "cancel_queued_follow_up", params)

      refute_received {:fake_runtime, {:send_builder_message, _, _, _, _, _}}
      assert [saved] = Threads.list_messages(thread.id)
      assert saved.metadata == message.metadata
      assert is_nil(saved.deleted_at)
    end

    @tag :run_stream
    test "Builder composer enqueues follow-ups inside terminal, promotes via steer, and keeps the draft on refusal",
         %{conn: conn} do
      {:ok, ws} = Workspaces.create_workspace(%{name: "Builder", repo_paths: ["/tmp/demo"]})
      {:ok, thread} = Threads.create_thread(ws, %{title: "Steer", status: "working"})

      {:ok, run} =
        Threads.create_run(thread, %{status: "working", budget_usd: 5.0, cost_usd: 0.0})

      Application.put_env(:factory_harness_ui, :fake_active_threads, [thread.id])
      Application.delete_env(:factory_harness_ui, :fake_builder_result)

      {:ok, view, _html} =
        live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}")

      view
      |> form("#builder-composer-form",
        builder: %{run_id: run.id, body: "Keep JSON errors"}
      )
      |> render_submit()

      assert_received {:fake_runtime,
                       {:send_builder_message, tid, rid, "follow_up", "Keep JSON errors", _opts}}

      assert tid == thread.id and rid == run.id
      assert :sys.get_state(view.pid).socket.assigns.builder_body == ""
      assert has_element?(view, "#run-terminal-queued-list", "Keep JSON errors")

      view
      |> element("#run-terminal-queued-list button", "Send now (interrupt)")
      |> render_click()

      assert_received {:fake_runtime,
                       {:send_builder_message, ^tid, ^rid, "steer", "Keep JSON errors", _opts}}

      refute has_element?(view, "#run-terminal-queued-list")

      Application.put_env(:factory_harness_ui, :fake_builder_result, {:error, :run_starting})

      view
      |> form("#builder-composer-form",
        builder: %{run_id: run.id, body: "Wait for me"}
      )
      |> render_submit()

      draft = :sys.get_state(view.pid).socket.assigns
      assert draft.builder_body == "Wait for me" and draft.builder_mode == "follow_up"
      assert draft.builder_error
      Application.delete_env(:factory_harness_ui, :fake_builder_result)
    end

    test "mobile navigation drawer lists all active threads past 12 and includes finished threads",
         %{conn: conn} do
      {:ok, ws} = Workspaces.create_workspace(%{name: "Mobile Drawer", repo_paths: ["/tmp/demo"]})

      threads =
        for i <- 1..14 do
          {:ok, t} = Threads.create_thread(ws, %{title: "Active Spec #{i}"})
          t
        end

      {:ok, merged} =
        Threads.create_thread(ws, %{title: "Completed Spec", status: "merged"})

      {:ok, view, _html} =
        live(conn, ~p"/workspaces/#{ws.id}/threads/#{hd(threads).id}")

      drawer_html = view |> element("#thread-live-shell-mobile-drawer") |> render()
      assert drawer_html =~ "Active threads (14)"
      assert drawer_html =~ "active-spec-14"
      assert drawer_html =~ "Finished (1)"
      assert drawer_html =~ merged.slug
      assert drawer_html =~ "✓"
    end

    test "starting a run patches the URL to that run and the next main send goes to Planner", %{
      conn: conn
    } do
      {:ok, ws} = Workspaces.create_workspace(%{name: "Start", repo_paths: ["/tmp/demo"]})
      {:ok, thread} = Threads.create_thread(ws, %{title: "Start run"})
      {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Spec\n\nDo it.\n")

      {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
      view |> element("#header-run-spec-btn") |> render_click()

      assert_received {:fake_runtime, {:start_run, _tid, _opts}}
      run = Threads.latest_run(thread.id)
      assert_patch(view, "/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}")

      view
      |> form("#thread-composer-form", composer: %{body: "Revise the spec"})
      |> render_submit()

      assert_received {:fake_runtime, {:run_planner, _tid, "Revise the spec", [mode: :revise]}}

      refute_received {:fake_runtime, {:send_command, _, _}}
    end

    test "unsaved spec edits survive Run Thread open, close and Edit", %{conn: conn} do
      {:ok, ws} = Workspaces.create_workspace(%{name: "Dirty", repo_paths: ["/tmp/demo"]})
      {:ok, thread} = Threads.create_thread(ws, %{title: "Dirty spec"})
      {:ok, path} = SpecFiles.write_file(thread, "spec.md", "# Spec\n\nOriginal.\n")
      {:ok, run} = Threads.create_run(thread, %{status: "working", budget_usd: 5.0})

      {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
      view |> render_click("edit_file", %{"filename" => "spec.md"})
      view |> render_change("editor_change", %{"file" => %{"content" => "# Spec\n\nEdited.\n"}})

      render_patch(view, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}")

      view |> render_click("close_run_thread", %{})
      view |> render_click("edit_file", %{"filename" => "spec.md"})

      view |> render_submit("save_file", %{})
      assert File.read!(path) =~ "Edited."
    end

    # mix test test/factory_harness_ui_web/live/thread_live_test.exs --only search_deletion
    @tag :search_deletion
    test "search leaves a deleted thread and handles further deletions with no active thread", %{
      conn: conn
    } do
      {:ok, ws} = Workspaces.create_workspace(%{name: "Deletion", repo_paths: ["/tmp/demo"]})
      {:ok, thread} = Threads.create_thread(ws, %{title: "First"})
      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
      render_click(view, "open_search")
      {:ok, _} = Threads.delete_thread(thread)
      assert_patch(view, ~p"/workspaces/#{ws.id}")

      {:ok, other} = Threads.create_thread(ws, %{title: "Second"})
      render(view)
      {:ok, _} = Threads.delete_thread(other)
      render(view)
      refute_patched(view)
    end

    # mix test test/factory_harness_ui_web/live/thread_live_test.exs --only search_edits
    @tag :search_edits
    test "search keeps unsaved edits when another file or thread would replace them", %{
      conn: conn
    } do
      {:ok, ws} = Workspaces.create_workspace(%{name: "Editing", repo_paths: ["/tmp/demo"]})
      {:ok, current} = Threads.create_thread(ws, %{title: "Current"})
      {:ok, other} = Threads.create_thread(ws, %{title: "Elsewhere"})
      {:ok, _} = SpecFiles.write_file(current, "spec.md", "Original")
      {:ok, _} = SpecFiles.write_file(current, "notes.md", "Reference")
      Search.Indexer.run_pass(current.id)
      Search.Indexer.run_pass(other.id)

      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{current.id}")
      render_click(view, "edit_file", %{"filename" => "spec.md"})
      render_change(view, "editor_change", %{"file" => %{"content" => "Draft"}})
      render_click(view, "open_search")

      for query <- ["Reference", "Elsewhere"] do
        render_submit(view, "search_submit", %{"query" => query})
        render_async(view)
        view |> element("#search-results button", query) |> render_click()
        refute_patched(view)
      end

      render_click(view, "close_search")
      render_submit(view, "save_file", %{})
      assert SpecFiles.read_file(current, "spec.md") == {:ok, "Draft"}
      assert SpecFiles.read_file(current, "notes.md") == {:ok, "Reference"}
    end

    @tag :run_stream
    test "search opens file and message destinations", %{conn: conn} do
      enable_search_indexing()
      {:ok, ws} = Workspaces.create_workspace(%{name: "Search UI", repo_paths: ["/tmp/demo"]})
      {:ok, thread} = Threads.create_thread(ws, %{title: "Search thread"})
      {:ok, _} = SpecFiles.write_file(thread, "spec.md", "alpha searchable file")

      {:ok, message} =
        Threads.create_message(thread, %{
          role: "user",
          author: "tester",
          kind: "result",
          body: "findable message body"
        })

      reindex_and_wait(thread)
      {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

      open_search_and_wait(view)

      view |> form("#search-form", query: "alpha") |> render_submit()
      render_async(view)

      view |> element("#search-results button", "spec.md") |> render_click()
      assert_patch(view, "/workspaces/#{ws.id}/threads/#{thread.id}")
      wait_until(fn -> render(view) =~ "alpha searchable file" end)
      assert render(view) =~ "markdown-document-editor"

      open_search_and_wait(view)
      view |> form("#search-form", query: "findable") |> render_submit()
      render_async(view)

      target_id = "message-#{message.id}"

      view |> element("#search-results button", "findable message body") |> render_click()
      assert_patch(view, "/workspaces/#{ws.id}/threads/#{thread.id}")
      assert_push_event(view, "scroll_to_message", %{id: ^target_id})

      open_search_and_wait(view)
      view |> element("#search-results button", "findable message body") |> render_click()
      assert_push_event(view, "scroll_to_message", %{id: ^target_id})
    end

    # mix test test/factory_harness_ui_web/live/thread_live_test.exs --only stream_review
    @tag :stream_review
    test "selecting a run chat twice sends the same destination twice", %{conn: conn} do
      enable_search_indexing()
      {:ok, ws} = Workspaces.create_workspace(%{name: "Run search", repo_paths: ["/tmp/demo"]})
      {:ok, thread} = Threads.create_thread(ws, %{title: "Run search"})
      {:ok, run} = Threads.create_run(thread, %{status: "finished"})

      {:ok, msg} =
        Threads.create_message(thread, %{
          role: "builder",
          author: "Builder",
          kind: "chat",
          body: "needle in a run",
          metadata: %{"run_id" => run.id}
        })

      reindex_and_wait(thread)
      base = "/workspaces/#{ws.id}/threads/#{thread.id}"
      {:ok, view, _} = live(conn, base)
      open_search_and_wait(view)
      view |> form("#search-form", query: "needle") |> render_submit()
      render_async(view)
      target = "thread-message-#{msg.id}"

      click = fn ->
        view |> element("#search-results button", "needle in a run") |> render_click()
      end

      click.()
      assert_patch(view, base <> "?run=#{run.id}")
      assert_push_event(view, "scroll_to_message", %{id: ^target})
      open_search_and_wait(view)
      click.()
      assert_push_event(view, "scroll_to_message", %{id: ^target})
    end

    test "file result for a deleted thread opens no file", %{conn: conn} do
      enable_search_indexing()
      {:ok, ws} = Workspaces.create_workspace(%{name: "Search UI", repo_paths: ["/tmp/demo"]})
      {:ok, deleted_thread} = Threads.create_thread(ws, %{title: "Deleted source"})
      {:ok, other_thread} = Threads.create_thread(ws, %{title: "Other target"})
      {:ok, _} = SpecFiles.write_file(deleted_thread, "spec.md", "secret file body")
      reindex_and_wait(deleted_thread)

      {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{other_thread.id}")
      view |> element("#topbar-search-btn") |> render_click()
      view |> form("#search-form", query: "secret") |> render_submit()
      wait_until(fn -> render(view) =~ "secret file body" end)

      {:ok, _} = Threads.delete_thread(deleted_thread)
      view |> element("#search-results button", "secret file body") |> render_click()

      wait_until(fn -> render(view) =~ "other-target" end)
      refute render(view) =~ "secret file body"
      refute render(view) =~ "markdown-document-editor"
    end

    test "unsaved composer and editor text survive a Search visit", %{conn: conn} do
      {:ok, ws} = Workspaces.create_workspace(%{name: "Search drafts", repo_paths: ["/tmp/demo"]})
      {:ok, thread} = Threads.create_thread(ws, %{title: "Draft thread"})
      {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Spec\n\nOriginal.\n")

      {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

      view
      |> element("div[aria-label='Pinned to thread'] button", "spec.md")
      |> render_click()

      view |> element("aside button", "Edit Markdown") |> render_click()

      view
      |> form("#spec-file-editor-form", file: %{content: "# Unsaved editor text"})
      |> render_change()

      view
      |> form("#thread-composer-form", composer: %{body: "unsaved composer text"})
      |> render_change()

      view |> element("#topbar-search-btn") |> render_click()
      view |> element("#search-view button", "Close search") |> render_click()

      html = render(view)
      assert html =~ "unsaved composer text"
      assert html =~ "Unsaved editor text"
    end

    test "changing workspace clears the search query and results", %{conn: conn} do
      enable_search_indexing()
      {:ok, ws_a} = Workspaces.create_workspace(%{name: "Workspace A", repo_paths: ["/tmp/a"]})
      {:ok, ws_b} = Workspaces.create_workspace(%{name: "Workspace B", repo_paths: ["/tmp/b"]})
      {:ok, thread_a} = Threads.create_thread(ws_a, %{title: "Thread A"})
      {:ok, thread_b} = Threads.create_thread(ws_b, %{title: "Thread B"})

      {:ok, _} =
        Threads.create_message(thread_a, %{
          role: "user",
          author: "tester",
          kind: "chat",
          body: "uniquealpha result"
        })

      reindex_and_wait(thread_a)
      {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws_a.id}/threads/#{thread_a.id}")
      view |> element("#topbar-search-btn") |> render_click()
      view |> form("#search-form", query: "uniquealpha") |> render_submit()
      wait_until(fn -> render(view) =~ "uniquealpha result" end)

      render_patch(view, ~p"/workspaces/#{ws_b.id}/threads/#{thread_b.id}")
      refute render(view) =~ "uniquealpha result"

      view |> element("#topbar-search-btn") |> render_click()
      refute render(view) =~ "uniquealpha result"
      assert render(view) =~ "Search thread titles, messages and spec files."
    end
  end

  test "editor revs only change on server reloads, tabs and saves leave them alone", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Revision", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Revision"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "original")
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    render_click(view, "open_file", %{"filename" => "spec.md"})
    assert render(view) =~ ~s(data-revision="1")

    render_hook(view, "editor_change", %{"file" => %{"content" => "edited", "revision" => 1}})
    assert render(view) =~ ~s(data-revision="1")
    assert render(view) =~ "edited"

    render_click(view, "switch_to_edit", %{})
    assert render(view) =~ "spec-file-editor-form"
    render_click(view, "switch_to_preview", %{})
    assert render(view) =~ ~s(data-revision="1")
    assert render(view) =~ "edited"

    render_hook(view, "save_file", %{"file" => %{"content" => "edited", "revision" => 1}})
    assert render(view) =~ ~s(data-revision="1")
    assert render(view) =~ "Saved spec.md"

    render_patch(view, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    assert render(view) =~ ~s(data-revision="1")

    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "from disk")
    send(view.pid, {:thread_updated, thread.id})
    assert render(view) =~ ~s(data-revision="2")
    assert render(view) =~ "from disk"

    render_hook(view, "editor_change", %{"file" => %{"content" => "dirty", "revision" => 2}})
    render_click(view, "discard_file_edits", %{})
    render_click(view, "confirm_discard", %{})
    assert render(view) =~ ~s(data-revision="3")
    assert render(view) =~ "from disk"

    render_patch(view, ~p"/models?workspace_id=#{ws.id}&thread_id=#{thread.id}")
    render_patch(view, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    render_click(view, "open_file", %{"filename" => "spec.md"})
    assert render(view) =~ ~s(data-revision="5")
  end

  test "stale revision edits and saves are ignored, including the planner example", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Stale", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Stale"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "original")
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    render_click(view, "open_file", %{"filename" => "spec.md"})
    assert render(view) =~ ~s(data-revision="1")

    # Decimal string revisions match.
    render_hook(view, "editor_change", %{
      "file" => %{"content" => "accepted string revision", "revision" => "1"}
    })

    assert render(view) =~ "accepted string revision"

    # Integer and string stale revisions are ignored.
    for stale <- [0, "0"] do
      render_hook(view, "editor_change", %{
        "file" => %{"content" => "stale edit #{stale}", "revision" => stale}
      })

      html = render(view)
      refute html =~ "stale edit #{stale}"

      assert html =~
               "spec.md was reloaded before your last edit arrived. That edit was not applied."
    end

    render_hook(view, "save_file", %{
      "file" => %{"content" => "stale save", "revision" => 0}
    })

    assert {:ok, "original"} = SpecFiles.read_file(thread, "spec.md")
    assert render(view) =~ "accepted string revision"
  end

  test "planner rewrite raises revision and late revision 1 edits and saves are ignored", %{
    conn: conn
  } do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Planner stale", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Planner stale"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "original")
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    render_click(view, "open_file", %{"filename" => "spec.md"})
    assert render(view) =~ ~s(data-revision="1")
    path = SpecFiles.spec_path(thread)
    File.write!(path, "planner text")
    on_exit(fn -> Application.put_env(:factory_harness_ui, :fake_active_planners, []) end)
    Application.put_env(:factory_harness_ui, :fake_active_planners, [thread.id])

    send(view.pid, {:thread_updated, thread.id})
    assert render(view) =~ "planner text"
    assert render(view) =~ ~s(data-revision="2")

    render_hook(view, "editor_change", %{
      "file" => %{"content" => "late edit", "revision" => 1}
    })

    refute render(view) =~ "late edit"
    assert render(view) =~ "planner text"

    render_hook(view, "save_file", %{
      "file" => %{"content" => "late save", "revision" => 1}
    })

    assert File.read!(path) == "planner text"
    refute render(view) =~ "late save"
  end

  test "save table succeeds for existing, new, deleted and equal disk files", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Save table", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Save table"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "old")
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Opened file, disk content equals saved content -> write.
    render_click(view, "open_file", %{"filename" => "spec.md"})
    render_hook(view, "editor_change", %{"file" => %{"content" => "new", "revision" => 1}})
    render_hook(view, "save_file", %{"file" => %{"content" => "new", "revision" => 1}})
    assert SpecFiles.read_file(thread, "spec.md") == {:ok, "new"}
    assert render(view) =~ "Saved spec.md"

    # Disk content equals buffer -> mark saved without conflict.
    render_hook(view, "editor_change", %{"file" => %{"content" => "same", "revision" => 1}})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "same")
    render_hook(view, "save_file", %{"file" => %{"content" => "same", "revision" => 1}})
    assert SpecFiles.read_file(thread, "spec.md") == {:ok, "same"}
    assert render(view) =~ "Saved spec.md"
    refute render(view) =~ "file-conflict-banner"

    # Opened file that disappears -> write with replace and mark saved.
    render_hook(view, "editor_change", %{"file" => %{"content" => "recreated", "revision" => 1}})
    File.rm!(SpecFiles.spec_path(thread))
    render_hook(view, "save_file", %{"file" => %{"content" => "recreated", "revision" => 1}})
    assert SpecFiles.read_file(thread, "spec.md") == {:ok, "recreated"}
    assert render(view) =~ "Saved spec.md"

    # New file and none exists -> create.
    render_click(view, "close_sidebar", %{})
    File.rm!(SpecFiles.spec_path(thread))
    render_click(view, "create_starter_spec", %{})
    assert render(view) =~ "markdown-document-editor"
    rev = markdown_revision(view)

    render_hook(view, "editor_change", %{"file" => %{"content" => "brand new", "revision" => rev}})

    render_hook(view, "save_file", %{"file" => %{"content" => "brand new", "revision" => rev}})
    assert SpecFiles.read_file(thread, "spec.md") == {:ok, "brand new"}
    assert render(view) =~ "Saved spec.md"
  end

  test "planner blocks saving spec.md and overwriting while active", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Planner save", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Planner save"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "original")
    on_exit(fn -> Application.put_env(:factory_harness_ui, :fake_active_planners, []) end)
    Application.put_env(:factory_harness_ui, :fake_active_planners, [thread.id])
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    render_click(view, "open_file", %{"filename" => "spec.md"})
    render_hook(view, "editor_change", %{"file" => %{"content" => "mine", "revision" => 1}})
    render_hook(view, "save_file", %{"file" => %{"content" => "mine", "revision" => 1}})

    assert SpecFiles.read_file(thread, "spec.md") == {:ok, "original"}
    assert render(view) =~ "Wait for planning to finish before saving spec.md."
    assert render(view) =~ "mine"
  end

  test "conflict banner holds buffer and both actions work in both tabs", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Conflicts", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Conflicts"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "disk one")
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    render_click(view, "open_file", %{"filename" => "spec.md"})
    render_hook(view, "editor_change", %{"file" => %{"content" => "mine", "revision" => 1}})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "disk two")

    render_hook(view, "save_file", %{"file" => %{"content" => "mine", "revision" => 1}})
    assert render(view) =~ "spec.md changed on disk after you opened it."
    assert SpecFiles.read_file(thread, "spec.md") == {:ok, "disk two"}
    assert render(view) =~ "mine"

    # Repeating Save does not write or clear the banner.
    render_hook(view, "save_file", %{"file" => %{"content" => "mine", "revision" => 1}})
    assert SpecFiles.read_file(thread, "spec.md") == {:ok, "disk two"}
    assert render(view) =~ "spec.md changed on disk after you opened it."

    # Banner and buffer survive a tab switch.
    render_click(view, "switch_to_edit", %{})
    assert render(view) =~ "file-conflict-banner"
    assert render(view) =~ "mine"

    # Load disk version keeps the current Markdown tab and clears the banner.
    render_click(view, "load_disk_file", %{})
    assert render(view) =~ "disk two"
    refute render(view) =~ "file-conflict-banner"
    assert render(view) =~ "spec-file-editor-form"
    assert render(view) =~ "Saved"

    # New file conflict -> Overwrite file, including planner refusal.
    render_click(view, "close_sidebar", %{})
    File.rm!(SpecFiles.spec_path(thread))
    render_click(view, "create_starter_spec", %{})
    rev = markdown_revision(view)
    render_hook(view, "editor_change", %{"file" => %{"content" => "new mine", "revision" => rev}})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "external")
    render_hook(view, "save_file", %{"file" => %{"content" => "new mine", "revision" => rev}})
    assert render(view) =~ "spec.md was created on disk before you saved."
    assert SpecFiles.read_file(thread, "spec.md") == {:ok, "external"}

    on_exit(fn -> Application.put_env(:factory_harness_ui, :fake_active_planners, []) end)
    Application.put_env(:factory_harness_ui, :fake_active_planners, [thread.id])
    render_click(view, "overwrite_file", %{})
    assert render(view) =~ "Wait for planning to finish before saving spec.md."
    assert render(view) =~ "spec.md was created on disk before you saved."
    assert SpecFiles.read_file(thread, "spec.md") == {:ok, "external"}
    Application.put_env(:factory_harness_ui, :fake_active_planners, [])

    render_click(view, "overwrite_file", %{})
    assert SpecFiles.read_file(thread, "spec.md") == {:ok, "new mine"}
    assert render(view) =~ "Saved spec.md"
    refute render(view) =~ "file-conflict-banner"
  end

  test "discard guards close, open, edit, discard and starter spec actions", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Guards", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Guards"})
    {:ok, spec_path} = SpecFiles.write_file(thread, "spec.md", "spec original")
    {:ok, notes_path} = SpecFiles.write_file(thread, "notes.md", "notes original")
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    render_click(view, "open_file", %{"filename" => "spec.md"})

    render_hook(view, "editor_change", %{"file" => %{"content" => "spec edited", "revision" => 1}})

    # Close action: prompt, cancel keeps everything, confirm closes once.
    render_click(view, "close_sidebar", %{})
    assert render(view) =~ "Discard unsaved changes to spec.md?"
    assert render(view) =~ "spec edited"
    render_click(view, "cancel_discard", %{})
    refute render(view) =~ "Discard unsaved changes to spec.md?"
    assert render(view) =~ "spec edited"
    render_click(view, "close_sidebar", %{})
    render_click(view, "confirm_discard", %{})
    refute render(view) =~ "markdown-document-editor"
    refute render(view) =~ "Discard unsaved changes to spec.md?"
    render_click(view, "confirm_discard", %{})
    assert File.read!(spec_path) == "spec original"

    # Open another file: prompt, cancel, then confirm opens it.
    render_click(view, "open_file", %{"filename" => "spec.md"})
    rev = markdown_revision(view)

    render_hook(view, "editor_change", %{
      "file" => %{"content" => "spec edited", "revision" => rev}
    })

    render_click(view, "open_file", %{"filename" => "notes.md"})
    assert render(view) =~ "Discard unsaved changes to spec.md?"
    assert render(view) =~ "spec edited"
    render_click(view, "cancel_discard", %{})
    assert render(view) =~ "spec edited"
    render_click(view, "open_file", %{"filename" => "notes.md"})
    render_click(view, "confirm_discard", %{})
    assert render(view) =~ "notes original"
    assert render(view) =~ "markdown-document-editor"
    assert File.read!(spec_path) == "spec original"

    # Edit another file: prompt, cancel, confirm opens Markdown tab.
    render_click(view, "open_file", %{"filename" => "spec.md"})
    rev = markdown_revision(view)

    render_hook(view, "editor_change", %{
      "file" => %{"content" => "spec edited", "revision" => rev}
    })

    render_click(view, "edit_file", %{"filename" => "notes.md"})
    assert render(view) =~ "Discard unsaved changes to spec.md?"
    render_click(view, "cancel_discard", %{})
    assert render(view) =~ "spec edited"
    render_click(view, "edit_file", %{"filename" => "notes.md"})
    render_click(view, "confirm_discard", %{})
    assert render(view) =~ "spec-file-editor-form"
    assert render(view) =~ "notes original"
    assert File.read!(notes_path) == "notes original"

    # Discard action: prompt, cancel, confirm loads disk.
    render_click(view, "open_file", %{"filename" => "spec.md"})
    rev = markdown_revision(view)

    render_hook(view, "editor_change", %{
      "file" => %{"content" => "spec edited", "revision" => rev}
    })

    render_click(view, "discard_file_edits", %{})
    assert render(view) =~ "Discard unsaved changes to spec.md?"
    render_click(view, "cancel_discard", %{})
    assert render(view) =~ "spec edited"
    render_click(view, "discard_file_edits", %{})
    render_click(view, "confirm_discard", %{})
    assert render(view) =~ "spec original"
    assert render(view) =~ "Discarded unsaved edits"

    # create_starter_spec guard when another dirty file is open and spec.md is missing.
    File.rm!(spec_path)
    render_click(view, "open_file", %{"filename" => "notes.md"})
    rev = markdown_revision(view)

    render_hook(view, "editor_change", %{
      "file" => %{"content" => "notes edited", "revision" => rev}
    })

    render_click(view, "create_starter_spec", %{})
    assert render(view) =~ "Discard unsaved changes to notes.md?"
    refute File.exists?(spec_path)
    render_click(view, "cancel_discard", %{})
    assert render(view) =~ "notes edited"
    render_click(view, "create_starter_spec", %{})
    render_click(view, "confirm_discard", %{})
    refute File.exists?(spec_path)
    assert render(view) =~ "markdown-document-editor"
  end

  test "opening another file after a Run Thread closes over unsaved edits asks first", %{
    conn: conn
  } do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Run guards", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Run guards"})
    {:ok, path} = SpecFiles.write_file(thread, "spec.md", "spec original")
    {:ok, _} = SpecFiles.write_file(thread, "notes.md", "notes original")
    {:ok, run} = Threads.create_run(thread, %{status: "working"})
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    render_click(view, "open_file", %{"filename" => "spec.md"})

    render_hook(view, "editor_change", %{"file" => %{"content" => "spec edited", "revision" => 1}})

    render_patch(view, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}")
    render_click(view, "close_run_thread", %{})
    render_click(view, "open_file", %{"filename" => "notes.md"})

    assert render(view) =~ "Discard unsaved changes to spec.md?"
    render_click(view, "confirm_discard", %{})
    assert render(view) =~ "notes original"
    assert File.read!(path) == "spec original"
  end

  test "closing untouched new spec asks nothing and discard disk states behave", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Discard states", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Discard states"})
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    spec_path = SpecFiles.spec_path(thread)

    # Untouched new spec closes without prompting and creates no file.
    render_click(view, "create_starter_spec", %{})
    assert render(view) =~ "Write the spec…"
    render_click(view, "close_sidebar", %{})
    refute render(view) =~ "Discard unsaved changes"
    refute File.exists?(spec_path)

    # Missing file, new buffer: discard returns blank new spec, keeps new flag.
    render_click(view, "create_starter_spec", %{})
    rev = markdown_revision(view)
    render_hook(view, "editor_change", %{"file" => %{"content" => "Draft", "revision" => rev}})
    render_click(view, "discard_file_edits", %{})
    render_click(view, "confirm_discard", %{})
    assert render(view) =~ "Discarded unsaved edits"
    assert render(view) =~ "Unsaved changes"
    assert render(view) =~ "Write the spec…"
    refute File.exists?(spec_path)

    # Missing file, buffer opened from disk: restore saved content.
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "disk content")
    render_click(view, "open_file", %{"filename" => "spec.md"})
    rev = markdown_revision(view)
    render_hook(view, "editor_change", %{"file" => %{"content" => "edited", "revision" => rev}})
    File.rm!(spec_path)
    render_click(view, "discard_file_edits", %{})
    render_click(view, "confirm_discard", %{})
    assert render(view) =~ "disk content"
    assert render(view) =~ "Saved"
    assert render(view) =~ "Discarded unsaved edits"
    refute File.exists?(spec_path)

    # File exists on disk: discard loads its current content.
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "initial disk")
    render_click(view, "open_file", %{"filename" => "spec.md"})
    rev = markdown_revision(view)
    render_hook(view, "editor_change", %{"file" => %{"content" => "edited", "revision" => rev}})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "newer disk")
    render_click(view, "discard_file_edits", %{})
    render_click(view, "confirm_discard", %{})
    assert render(view) =~ "newer disk"
    assert render(view) =~ "Saved"
    assert render(view) =~ "Discarded unsaved edits"
  end

  test "closing Changes returns to the last file tab", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Changes return", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Changes return"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "disk")
    {:ok, run} = Threads.create_run(thread, %{status: "finished"})
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    render_click(view, "open_file", %{"filename" => "spec.md"})
    render_hook(view, "editor_change", %{"file" => %{"content" => "mine", "revision" => 1}})
    render_click(view, "open_diff", %{"run_id" => to_string(run.id)})
    render_click(view, "close_sidebar", %{})
    assert render(view) =~ "markdown-document-editor"
    assert render(view) =~ "mine"
    refute render(view) =~ "Discard unsaved changes"

    render_click(view, "switch_to_edit", %{})
    render_click(view, "open_diff", %{"run_id" => to_string(run.id)})
    render_click(view, "close_sidebar", %{})
    assert render(view) =~ "spec-file-editor-form"
    assert render(view) =~ "mine"
  end

  test "search example allows opening after discard and never creates spec.md", %{conn: conn} do
    enable_search_indexing()
    {:ok, ws} = Workspaces.create_workspace(%{name: "Search example", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Search example"})
    {:ok, _} = SpecFiles.write_file(thread, "notes.md", "Reference notes")
    reindex_and_wait(thread)
    spec_path = SpecFiles.spec_path(thread)
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    render_click(view, "create_starter_spec", %{})
    render_hook(view, "editor_change", %{"file" => %{"content" => "Draft", "revision" => 1}})

    open_search_and_wait(view)
    view |> form("#search-form", query: "Reference") |> render_submit()
    render_async(view)
    view |> element("#search-results button", "notes.md") |> render_click()
    refute_patched(view)

    assert render(view) =~
             "Close search and save or discard your file edits before opening this result."

    render_click(view, "close_search", %{})
    assert render(view) =~ "Draft"
    render_click(view, "discard_file_edits", %{})
    render_click(view, "confirm_discard", %{})
    assert render(view) =~ "Discarded unsaved edits"

    open_search_and_wait(view)
    view |> form("#search-form", query: "Reference") |> render_submit()
    render_async(view)
    view |> element("#search-results button", "notes.md") |> render_click()
    assert_patch(view, "/workspaces/#{ws.id}/threads/#{thread.id}")
    wait_until(fn -> render(view) =~ "Reference notes" end)
    assert render(view) =~ "markdown-document-editor"
    refute File.exists?(spec_path)
  end

  test "search finds text written by Overwrite file after indexing finishes", %{conn: conn} do
    enable_search_indexing()

    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Overwrite search", repo_paths: ["/tmp/demo"]})

    {:ok, thread} = Threads.create_thread(ws, %{title: "Overwrite search"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "Original searchable text")
    reindex_and_wait(thread)
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    render_click(view, "open_file", %{"filename" => "spec.md"})

    render_hook(view, "editor_change", %{
      "file" => %{"content" => "UniqueOverwrittenNeedle", "revision" => 1}
    })

    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "External changed text")

    render_hook(view, "save_file", %{
      "file" => %{"content" => "UniqueOverwrittenNeedle", "revision" => 1}
    })

    assert render(view) =~ "file-conflict-banner"
    render_click(view, "overwrite_file", %{})
    assert SpecFiles.read_file(thread, "spec.md") == {:ok, "UniqueOverwrittenNeedle"}
    wait_until(fn -> not Search.status().indexing end)

    open_search_and_wait(view)
    view |> form("#search-form", query: "UniqueOverwrittenNeedle") |> render_submit()
    render_async(view)
    wait_until(fn -> render(view) =~ "UniqueOverwrittenNeedle" end)
  end

  defp markdown_revision(view) do
    [_, value] = Regex.run(~r/data-revision="(\d+)"/, render(view))
    String.to_integer(value)
  end

  defp enable_search_indexing do
    old = Application.get_env(:factory_harness_ui, :search, [])

    Application.put_env(
      :factory_harness_ui,
      :search,
      Keyword.merge(old, auto_index: true, window_ms: 5)
    )

    on_exit(fn -> Application.put_env(:factory_harness_ui, :search, old) end)
  end

  # mix test test/factory_harness_ui_web/live/thread_live_test.exs --only drawer_launch
  @tag :drawer_launch
  test "retry starts a fresh run and opens its drawer for an error or cancellation",
       %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Retry WS", repo_paths: ["/tmp/retry-repo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Retry flow"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Spec\n\nImplement retry flow.\n")

    {:ok, errored_run} =
      Threads.create_run(thread, %{
        status: "error",
        error_message: "Unexpected provider 502",
        resumable: false
      })

    {:ok, view, _html} =
      live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{errored_run.id}")

    view |> element("#run-thread-pane #retry-run-btn") |> render_click()

    thread_id = thread.id
    assert_received {:fake_runtime, {:start_run, ^thread_id, opts}}
    assert opts == [expected_result: {errored_run.id, nil}]

    new_run = Threads.latest_run(thread.id)
    assert new_run.id != errored_run.id
    assert_patch(view, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{new_run.id}")

    # Cancelled non-resumable run also offers 1-click Retry run
    {:ok, cancelled_run} =
      Threads.create_run(thread, %{
        status: "cancelled",
        error_message: "Cancelled by user",
        resumable: false
      })

    {:ok, view2, _html2} =
      live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{cancelled_run.id}")

    view2 |> element("#run-thread-pane #retry-run-btn") |> render_click()
    assert_received {:fake_runtime, {:start_run, ^thread_id, opts}}
    assert opts == [expected_result: {cancelled_run.id, nil}]
    retry = Threads.latest_run(thread.id)
    assert retry.id != cancelled_run.id
    assert_patch(view2, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{retry.id}")
  end

  @tag :drawer_launch
  test "a follow-up can be cancelled or launched with the signed-in author's instruction",
       %{conn: conn} do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Follow-up WS", repo_paths: ["/tmp/follow-up-repo"]})

    {:ok, thread} = Threads.create_thread(ws, %{title: "Follow-up flow"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Spec\n\nImplement follow-up flow.\n")

    {:ok, finished_run} =
      Threads.create_run(thread, %{
        status: "finished",
        cost_usd: 0.25,
        resumable: false
      })

    {:ok, result_msg} =
      Threads.create_message(thread, %{
        role: "system",
        author: "Factory Harness",
        kind: "result",
        run_id: finished_run.id,
        body: "Run finished cleanly.",
        metadata: %{
          "run_id" => finished_run.id,
          "status" => "finished",
          "files" => [%{"path" => "lib/app.ex", "additions" => 12, "deletions" => 2}]
        }
      })

    previous = Application.get_env(:factory_harness_ui, :local_env_opts)
    on_exit(fn -> restore_env(:local_env_opts, previous) end)

    Application.put_env(:factory_harness_ui, :local_env_opts,
      probe_github: true,
      find_executable: fn
        "gh" -> "gh"
        _ -> nil
      end,
      cmd_runner: fn "gh", ["api", "user", "--jq", ".login"], _ -> {"local-user", 0} end
    )

    {:ok, view, _html} =
      live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{finished_run.id}")

    render_async(view)
    view |> element("#run-thread-pane #start-follow-up-run-btn") |> render_click()

    # Cancel closes the form cleanly without starting a run
    view |> element("#cancel-follow-up-run-btn") |> render_click()
    refute has_element?(view, "#follow-up-run-form")
    refute_received {:fake_runtime, {:start_run, _, _}}

    # Re-open and submit with a follow-up instruction
    view |> element("#run-thread-pane #start-follow-up-run-btn") |> render_click()

    view
    |> form("#follow-up-run-form", follow_up: %{prompt: "Add retry jitter tests"})
    |> render_submit()

    thread_id = thread.id
    assert_received {:fake_runtime, {:start_run, ^thread_id, opts}}
    assert opts[:prompt] == "Add retry jitter tests"
    assert opts[:author] == "@local-user"
    assert opts[:expected_result] == {finished_run.id, result_msg.id}

    new_run = Threads.latest_run(thread.id)
    assert new_run.id != finished_run.id
    assert_patch(view, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{new_run.id}")
    refute has_element?(view, "#follow-up-run-form")
  end

  @tag :drawer_launch
  test "an empty follow-up on a non-resumable blocked run starts the spec fresh",
       %{conn: conn} do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Blocked WS", repo_paths: ["/tmp/blocked-repo"]})

    {:ok, thread} = Threads.create_thread(ws, %{title: "Blocked follow-up"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Spec\n\nImplement blocked flow.\n")

    {:ok, blocked_run} =
      Threads.create_run(thread, %{
        status: "blocked",
        error_message: "Review requested changes.",
        resumable: false
      })

    {:ok, view, _html} =
      live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{blocked_run.id}")

    view |> element("#run-thread-pane #start-follow-up-run-btn") |> render_click()
    assert has_element?(view, "#follow-up-run-form")

    view
    |> form("#follow-up-run-form", follow_up: %{prompt: "   "})
    |> render_submit()

    thread_id = thread.id
    assert_received {:fake_runtime, {:start_run, ^thread_id, opts}}
    assert opts == [expected_result: {blocked_run.id, nil}]

    new_run = Threads.latest_run(thread.id)
    assert new_run.id != blocked_run.id
    assert_patch(view, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{new_run.id}")
  end

  # Insert directly to model an action arriving before the drawer receives a PubSub refresh.
  @tag :drawer_launch
  test "retry cannot supersede a newer finished run", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Retry", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Stale retry"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Retry\n\nRetry a failed job.")
    {:ok, run} = Threads.create_run(thread, %{status: "error"})
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}")

    latest =
      FactoryHarnessUi.Repo.insert!(%FactoryHarnessUi.Threads.Run{
        thread_id: thread.id,
        repo_path: thread.repo_path,
        builder_model: thread.builder,
        budget_usd: 5.0,
        status: "finished"
      })

    view |> element("#retry-run-btn") |> render_click()
    refute_received {:fake_runtime, {:start_run, _, _}}
    assert Threads.latest_run(thread.id).id == latest.id
  end

  @tag :drawer_launch
  test "a new result for the same run invalidates a follow-up instruction", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Follow-up", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Stale follow-up"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Check\n\nCheck a finished job.")
    {:ok, run} = Threads.create_run(thread, %{status: "finished"})
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}")
    view |> element("#start-follow-up-run-btn") |> render_click()

    FactoryHarnessUi.Repo.insert!(%FactoryHarnessUi.Threads.Message{
      thread_id: thread.id,
      role: "builder",
      author: "Builder",
      kind: "result",
      body: "Finished again",
      metadata: %{"run_id" => run.id, "outcome" => "finished"}
    })

    view
    |> form("#follow-up-run-form", follow_up: %{prompt: "Old instruction"})
    |> render_submit()

    refute_received {:fake_runtime, {:start_run, _, _}}
    assert Threads.latest_run(thread.id).id == run.id
  end

  @tag :drawer_launch
  test "a live result refresh cannot carry an old draft into the new result", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Refresh", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Live follow-up"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Check\n\nCheck a finished job.")
    {:ok, run} = Threads.create_run(thread, %{status: "finished"})
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}")
    view |> element("#start-follow-up-run-btn") |> render_click()

    view
    |> form("#follow-up-run-form", follow_up: %{prompt: "Old instruction"})
    |> render_change()

    {:ok, _} =
      Threads.create_message(thread, %{
        role: "builder",
        author: "Builder",
        kind: "result",
        body: "New result",
        metadata: %{"run_id" => run.id, "outcome" => "finished"}
      })

    view |> element("#start-follow-up-run-btn") |> render_click()
    view |> form("#follow-up-run-form") |> render_submit()
    assert_received {:fake_runtime, {:start_run, _, opts}}
    refute Keyword.has_key?(opts, :prompt)
  end

  @tag :run_stream
  test "viewing a diff discards the follow-up draft when reopening the same run", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Diff", repo_paths: ["/tmp/demo"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Follow-up draft"})
    {:ok, run} = Threads.create_run(thread, %{status: "finished"})
    run_path = ~p"/workspaces/#{ws.id}/threads/#{thread.id}?run=#{run.id}"
    {:ok, view, _} = live(conn, run_path)

    view |> element("#start-follow-up-run-btn") |> render_click()

    view
    |> form("#follow-up-run-form", follow_up: %{prompt: "Old instruction"})
    |> render_change()

    assert :sys.get_state(view.pid).socket.assigns.follow_up_prompt == "Old instruction"

    render_click(view, "open_diff", %{"run_id" => to_string(run.id)})
    assert_patch(view, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    render_click(view, "close_sidebar")
    render_patch(view, run_path)

    assigns = :sys.get_state(view.pid).socket.assigns
    refute assigns.follow_up_form_open
    assert assigns.follow_up_prompt == ""
  end

  test "thread messages use full-width flow and render inline SVG model/provider avatars", %{
    conn: conn
  } do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Logos WS", repo_paths: ["/tmp/demo"]})

    {:ok, thread} =
      Threads.create_thread(ws, %{
        title: "Full width logos",
        planner: "claude:opus",
        builder: "deepseek/deepseek-v4.1-flash-1214",
        reviewer: "meta/muse-ember-1.1"
      })

    {:ok, user_msg} =
      Threads.create_message(thread, %{
        role: "user",
        author: "Ryan Mahoney",
        kind: "chat",
        body: "Please review this long thread paragraph across multiple models."
      })

    {:ok, claude_msg} =
      Threads.create_message(thread, %{
        role: "planner",
        author: "Claude Code",
        kind: "chat",
        body: "Claude analysis spanning the full width of the center pane.",
        metadata: %{"model" => "anthropic/claude-opus-5.6"}
      })

    {:ok, openai_msg} =
      Threads.create_message(thread, %{
        role: "planner",
        author: "@astra · GPT-6.3 Astra",
        kind: "chat",
        body: "OpenAI second opinion spanning full width.",
        metadata: %{"model" => "openai/gpt-6.3-astra", "summoned_alias" => "astra"}
      })

    {:ok, gemini_msg} =
      Threads.create_message(thread, %{
        role: "planner",
        author: "Gemini 4 Neon",
        kind: "chat",
        body: "Gemini insight.",
        metadata: %{"model" => "google/gemini-4-neon"}
      })

    {:ok, harness_msg} =
      Threads.create_message(thread, %{
        role: "system",
        author: "Factory Harness",
        kind: "progress",
        body: "Checked workspace context."
      })

    {:ok, _reply_msg} =
      Threads.create_message(thread, %{
        role: "builder",
        author: "Builder",
        kind: "chat",
        body: "Follow-up reply from thread builder.",
        metadata: %{"reply_to_message_id" => claude_msg.id}
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Full-width chat bodies: no artificial max-w-[720px] or max-w-[82ch] cap
    refute html =~ "max-w-[720px]"
    refute html =~ "max-w-[82ch]"
    refute html =~ "max-w-[78ch]"

    # User monogram + crisp SVG provider logos on model & system messages
    assert has_element?(view, "#message-#{user_msg.id} [data-provider='user']")
    assert has_element?(view, "#message-#{claude_msg.id} [data-provider='anthropic'] svg")
    assert has_element?(view, "#message-#{openai_msg.id} [data-provider='openai'] svg")
    assert has_element?(view, "#message-#{gemini_msg.id} [data-provider='google'] svg")
    assert has_element?(view, "#message-#{harness_msg.id} [data-provider='harness'] svg")

    # Mini thread-reply facepile resolves thread.builder (deepseek) SVG logo
    assert has_element?(
             view,
             "#message-thread-bar-#{claude_msg.id} [data-provider='deepseek'] svg"
           )

    # Opening message thread drawer renders provider SVG logos for parent & reply
    view |> element("#message-thread-bar-#{claude_msg.id}") |> render_click()
    assert has_element?(view, "#message-thread-pane [data-provider='anthropic'] svg")
    assert has_element?(view, "#message-thread-replies [data-provider='deepseek'] svg")
  end

  test "DecisionRouter {:implement, ...} decision dispatches run_implementation cleanly in ThreadLive",
       %{conn: conn} do
    tmp = Path.join(System.tmp_dir!(), "fh_live_impl_#{System.unique_integer([:positive])}")
    repo = Path.join(tmp, "target-repo")
    File.mkdir_p!(repo)
    on_exit(fn -> File.rm_rf!(tmp) end)

    prev_impl_result = Application.get_env(:factory_harness_ui, :fake_implementation_result)

    on_exit(fn ->
      restore_env(:fake_implementation_result, prev_impl_result)
    end)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Impl Live WS", repo_paths: [repo]})

    {:ok, thread} =
      Threads.create_thread(ws, %{
        title: "Hands-on task",
        repo_path: repo,
        planner: "claude:opus",
        builder: "tencent/hy4.1-flash"
      })

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Offline/fallback heuristic classifies explicit git cherry-pick into {:implement, ...}
    # and ThreadLive dispatches Runtime.run_implementation/3 (not run_planner).
    view
    |> form("#thread-composer-form", composer: %{body: "Cherry-pick feat/auth onto target-repo"})
    |> render_submit()

    thread_id = thread.id

    assert_receive {:fake_runtime,
                    {:run_implementation, ^thread_id, "Cherry-pick feat/auth onto target-repo",
                     opts}},
                   2_000

    assert opts[:workspace].id == ws.id
    refute_received {:fake_runtime, {:run_planner, ^thread_id, _, _}}

    # Error from run_implementation surfaces cleanly as flash without crashing LiveView
    Application.put_env(
      :factory_harness_ui,
      :fake_implementation_result,
      {:error, :already_running}
    )

    view
    |> form("#thread-composer-form", composer: %{body: "Run mix test and fix the error"})
    |> render_submit()

    assert render(view) =~ "An agent turn is already running on this thread."
  end

  defp open_search_and_wait(view) do
    view |> element("#topbar-search-btn") |> render_click()
    # A restored query can run again when workspace indexing completes. Let it
    # release the shared sandbox connection before navigating or resubmitting.
    wait_until(fn -> not Search.status().indexing end)
    render_async(view)
  end

  defp reindex_and_wait(thread) do
    Search.reindex_thread(thread.id)
    wait_until(fn -> not Search.status().indexing end)
  end

  defp wait_until(fun, timeout \\ 4_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_wait_until(fun, deadline)
  end

  defp do_wait_until(fun, deadline) do
    cond do
      fun.() ->
        :ok

      System.monotonic_time(:millisecond) >= deadline ->
        flunk("condition not met before timeout")

      true ->
        Process.sleep(10)
        do_wait_until(fun, deadline)
    end
  end

  @tag :profile_image
  test "activity attributes a message from a different browser to a participant", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Preview", repo_paths: ["/tmp/preview"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Review", status: "blocked"})

    {:ok, _} =
      Threads.create_message(thread, %{
        role: "user",
        author: "You",
        author_profile_id: Ecto.UUID.generate(),
        body: "from another browser",
        kind: "chat"
      })

    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    render_click(view, "open_activity")

    assert :sys.get_state(view.pid).socket.assigns.activity_previews[thread.id].actor ==
             "Participant"
  end

  @tag :profile_image
  test "accounts profile image save/remove authorization and Participant display", %{conn: conn} do
    {:ok, ws} = Workspaces.create_workspace(%{name: "PI Live", repo_paths: ["/tmp/pi-live"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "PI Live thread"})
    other = Ecto.UUID.generate()
    {:ok, other_version} = ProfileImages.put(other, String.duplicate("/", 49_152))

    {:ok, _other_msg} =
      Threads.create_message(thread, %{
        role: "user",
        author: "You",
        author_profile_id: other,
        kind: "chat",
        body: "from another participant"
      })

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    viewer = :sys.get_state(view.pid).socket.assigns.profile_id
    assert ProfileImages.valid_id?(viewer)

    _ =
      render_hook(view, "save_profile_image", %{"profile_pixels" => String.duplicate("/", 49_152)})

    assert_reply(view, %{ok: false, code: "forbidden"})

    view
    |> form("#thread-composer-form", composer: %{body: "mine"})
    |> render_submit()

    assert Enum.any?(Threads.list_messages(thread.id), &(&1.author_profile_id == viewer))

    view |> render_click("open_accounts")
    assert render(view) =~ "Profile image"

    _ = render_hook(view, "remove_profile_image", %{"profile_id" => other})
    assert_reply(view, %{ok: false, code: "forbidden"})
    assert {:ok, %{^other => ^other_version}} = ProfileImages.versions([other])

    _ = render_hook(view, "save_profile_image", %{"profile_pixels" => nil})
    assert_reply(view, %{ok: false, code: "invalid_image"})

    _ =
      render_hook(view, "save_profile_image", %{"profile_pixels" => String.duplicate("/", 49_152)})

    assert_reply(view, %{ok: true, version: saved_version})
    assert ProfileImages.valid_id?(saved_version)

    assert :ok = ProfileImages.subscribe()

    _ =
      render_hook(view, "save_profile_image", %{"profile_pixels" => String.duplicate("/", 49_152)})

    assert_reply(view, %{ok: true, version: ^saved_version})
    refute_received {:profile_image_changed, ^viewer}

    view |> render_click("close_accounts")
    html = render(view)
    assert html =~ "Participant"
    assert html =~ "/profile-images/#{other_version}"

    view |> render_click("open_accounts")
    _ = render_hook(view, "remove_profile_image", %{})
    assert_reply(view, %{ok: true, version: nil})
    assert_received {:profile_image_changed, ^viewer}
    assert {:ok, %{}} = ProfileImages.versions([viewer])
  end
end
