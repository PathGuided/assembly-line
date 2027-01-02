defmodule FactoryHarnessUiWeb.ProactiveTrayLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Proactive, Repo, SpecFiles, Threads, WorkspaceDocs, Workspaces}
  alias FactoryHarnessUi.Proactive.Draft

  setup do
    tmp =
      Path.join(
        System.tmp_dir!(),
        "fhui_proactive_live_test_#{System.unique_integer([:positive])}"
      )

    repo = Path.join(tmp, "repo")
    File.mkdir_p!(repo)

    {:ok, ws} =
      Workspaces.create_workspace(%{
        name: "Beacon",
        repo_paths: [repo],
        default_conversation: "openrouter/anthropic/claude-sonnet-4",
        default_utility: "openrouter/google/gemini-2.5-flash"
      })

    {:ok, thread} =
      Threads.create_thread(ws, %{
        title: "Cache Invalidation",
        thread_type: "spec",
        repo_path: repo
      })

    {:ok, _} =
      SpecFiles.write_file(thread, "todo.md", "- [ ] Benchmark TTL sweep (after 2027-01-01)\n")

    old_opts = Application.get_env(:factory_harness_ui, :proactive_runner_opts)

    on_exit(fn ->
      if is_nil(old_opts),
        do: Application.delete_env(:factory_harness_ui, :proactive_runner_opts),
        else: Application.put_env(:factory_harness_ui, :proactive_runner_opts, old_opts)

      File.rm_rf(WorkspaceDocs.workspace_dir(ws))
      File.rm_rf(tmp)
    end)

    {:ok, workspace: ws, thread: thread}
  end

  test "quiet Scout review tray enables scout, runs pipeline, accepts discuss offer into side thread, and dismisses with reason",
       %{conn: conn, workspace: ws, thread: thread} do
    Application.put_env(:factory_harness_ui, :proactive_runner_opts,
      enable_tools: false,
      get_env: fn
        "OPENROUTER_API_KEY" -> "sk-test"
        _ -> nil
      end,
      http_fun: fn url, _headers, payload, _opts ->
        cond do
          String.contains?(url, "decisions") ->
            {:ok, 200, Jason.encode!(%{"answers" => %{"actionable" => %{"probability" => 0.9}}})}

          payload["model"] == "anthropic/claude-sonnet-4" ->
            draft = %{
              "actionable" => true,
              "title" => "TTL sweep benchmark is due",
              "why_now" => "The 2027-01-01 watch condition in todo.md arrived.",
              "insight_markdown" => "Benchmark lock-free ETS sweep before raising TTL.",
              "cited_evidence" => [
                %{"kind" => "file", "ref" => "todo.md:1", "excerpt" => "Benchmark TTL sweep"}
              ],
              "proposed_offers" => [
                %{
                  "kind" => "discuss_in_thread",
                  "label" => "Discuss TTL sweep in thread",
                  "seed_prompt" => "Let's plan the ETS TTL sweep benchmark."
                }
              ]
            }

            {:ok, 200,
             Jason.encode!(%{"choices" => [%{"message" => %{"content" => Jason.encode!(draft)}}]})}

          true ->
            {:ok, 200,
             Jason.encode!(%{
               "choices" => [
                 %{
                   "message" => %{
                     "content" => Jason.encode!(%{"approved" => true, "reason" => "Grounded"})
                   }
                 }
               ]
             })}
        end
      end
    )

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Open quiet Scout tray
    view |> element("#thread-proactive-toggle") |> render_click()
    assert has_element?(view, "#proactive-scout-tray")

    # Enable scout & save standing brief
    view |> element("#proactive-toggle-enabled-btn") |> render_click()
    assert Proactive.get_config(thread.id).enabled == true

    view
    |> form("#proactive-brief-form", %{
      "standing_brief" => "Watch ETS memory overhead",
      "cadence_hours" => "12"
    })
    |> render_submit()

    assert Proactive.get_config(thread.id).standing_brief == "Watch ETS memory overhead"

    # Trigger manual Scout run
    view |> element("#proactive-run-now-btn") |> render_click()
    render_async(view)

    assert has_element?(view, "#thread-proactive-badge")
    assert render(view) =~ "TTL sweep benchmark is due"
    assert Threads.list_messages(thread.id) == []

    # Accept the discuss_in_thread offer -> opens visual side thread with Scout card!
    [draft] = Proactive.list_pending_drafts(thread.id)
    view |> element("#proactive-accept-#{draft.id}-0") |> render_click()

    assert has_element?(view, "#message-thread-pane")
    assert render(view) =~ "TTL sweep benchmark is due"
    assert length(Threads.list_messages(thread.id)) == 1

    # Add another draft and dismiss it with 1-click reason "stale"
    {:ok, draft2} =
      %Draft{}
      |> Draft.changeset(%{
        workspace_id: ws.id,
        thread_id: thread.id,
        status: "pending",
        title: "Old alert",
        why_now: "Old reason",
        insight_markdown: "Stale point",
        cited_evidence: %{"items" => [%{"kind" => "file", "ref" => "notes.md:1"}]},
        proposed_offers: %{"items" => []}
      })
      |> Repo.insert()

    view |> element("#thread-proactive-toggle") |> render_click()
    assert has_element?(view, "#proactive-draft-#{draft2.id}")
    view |> element("#proactive-dismiss-#{draft2.id}-stale") |> render_click()
    refute has_element?(view, "#proactive-draft-#{draft2.id}")

    dismissed = Proactive.get_draft(draft2.id)
    assert dismissed.dismiss_reason == "stale"
    assert dismissed.resolved_by_name == "You"

    # Recent Decisions section shows attributed resolved offers
    html = render(view)
    assert html =~ "Recent Decisions"
    assert html =~ "dismissed · You"
    assert html =~ "accepted · You"
  end
end
