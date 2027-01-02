defmodule FactoryHarnessUiWeb.VerificationLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{SpecFiles, Threads, Workspaces}

  defmodule StubVerificationRuntime do
    def run_active?(_thread_id), do: false
    def planner_active?(_thread_id), do: false

    def verification_active?(thread_id) do
      thread_id in Application.get_env(:factory_harness_ui, :fake_active_verifications, [])
    end

    def checkout_info(_thread, _run \\ nil), do: nil
    def diff_summary(_run), do: {:ok, %{files: [], raw: ""}}
    def draft_summary(_run), do: {:ok, %{files: [], raw: ""}}
    def sync_pr_status(_thread), do: {:ok, :unchanged}
    def format_error(reason) when is_binary(reason), do: reason
    def format_error(reason), do: inspect(reason)

    def start_run(thread, _opts) do
      notify({:start_run, thread.id})
      {:error, :already_running}
    end

    def plan_verification(thread, run) do
      notify({:plan_verification, thread.id, run.id})
      {:ok, Threads.latest_verification_for_run(run.id)}
    end

    def run_verification(thread, verification) do
      notify({:run_verification, thread.id, verification.id})
      {:ok, verification}
    end

    def stop_verification(thread_id) do
      notify({:stop_verification, thread_id})
      :ok
    end

    def resume_from_verification_failure(thread, verification) do
      notify({:resume_from_verification_failure, thread.id, verification.id})
      {:ok, %{id: verification.run_id}}
    end

    def read_verification_plan(verification) do
      {:ok, Jason.encode!(verification.plan_json || %{"gates" => []}, pretty: true) <> "\n"}
    end

    def save_verification_plan(verification, json_text) do
      notify({:save_verification_plan, verification.id, json_text})

      case Jason.decode(json_text) do
        {:ok, %{"gates" => gates} = decoded} when is_list(gates) ->
          Threads.update_verification(verification, %{plan_json: decoded})

        {:ok, _} ->
          {:error, "Verification plan must include a `gates` array."}

        {:error, err} ->
          {:error, "Invalid JSON: #{Exception.message(err)}"}
      end
    end

    defp notify(msg) do
      if pid = Application.get_env(:factory_harness_ui, :fake_verification_pid) do
        send(pid, msg)
      end
    end
  end

  setup do
    tmp_root =
      Path.join(System.tmp_dir!(), "fh_ui_verify_live_#{System.unique_integer([:positive])}")

    state_dir = Path.join(tmp_root, "state")
    repo_dir = Path.join(tmp_root, "repo")
    File.mkdir_p!(state_dir)
    File.mkdir_p!(repo_dir)

    prev_runtime = Application.get_env(:factory_harness_ui, :runtime_module)
    prev_state_dir = Application.get_env(:factory_harness_ui, :state_dir)
    prev_pid = Application.get_env(:factory_harness_ui, :fake_verification_pid)
    prev_active = Application.get_env(:factory_harness_ui, :fake_active_verifications)

    Application.put_env(:factory_harness_ui, :runtime_module, StubVerificationRuntime)
    Application.put_env(:factory_harness_ui, :state_dir, state_dir)
    Application.put_env(:factory_harness_ui, :fake_verification_pid, self())
    Application.put_env(:factory_harness_ui, :fake_active_verifications, [])

    on_exit(fn ->
      restore_env(:runtime_module, prev_runtime)
      restore_env(:state_dir, prev_state_dir)
      restore_env(:fake_verification_pid, prev_pid)
      restore_env(:fake_active_verifications, prev_active)
      File.rm_rf!(tmp_root)
    end)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Harbor Verify", repo_paths: [repo_dir]})

    {:ok, thread} =
      Threads.create_thread(ws, %{
        title: "Model reasoning clamp",
        status: "review"
      })

    {:ok, _} =
      SpecFiles.write_file(
        thread,
        "spec.md",
        "# Model reasoning clamp\n\nClamp unsupported reasoning levels cleanly.\n"
      )

    {:ok, run} =
      Threads.create_run(thread, %{
        status: "finished",
        outcome: "finished",
        cost_usd: 0.22,
        branch: "spec/model-reasoning-clamp",
        result_json: %{
          "summary" => "Implemented reasoning clamping.",
          "review_verdict" => "PASS",
          "changed_files" => [
            %{
              "path" => "lib/factory_harness_ui/reasoning.ex",
              "additions" => 24,
              "deletions" => 4
            }
          ]
        }
      })

    {:ok, result_msg} =
      Threads.create_message(thread, %{
        role: "system",
        author: "Builder",
        kind: "result",
        body: "Run finished cleanly.",
        metadata: %{
          "run_id" => run.id,
          "outcome" => "finished",
          "cost_usd" => 0.22,
          "changed_files" => [
            %{
              "path" => "lib/factory_harness_ui/reasoning.ex",
              "additions" => 24,
              "deletions" => 4
            }
          ]
        }
      })

    %{ws: ws, thread: thread, run: run, result_msg: result_msg}
  end

  defp restore_env(key, nil), do: Application.delete_env(:factory_harness_ui, key)
  defp restore_env(key, val), do: Application.put_env(:factory_harness_ui, key, val)

  defp sample_plan do
    %{
      "schemaVersion" => 2,
      "claims" => [
        %{
          "id" => "CLM-1",
          "statement" => "Reasoning popover clamps unsupported effort levels"
        }
      ],
      "failureHypotheses" => [
        %{
          "id" => "FH-1",
          "claimId" => "CLM-1",
          "failureMode" => "Selecting a fixed-reasoning model leaves stale high level in SQLite."
        }
      ],
      "gates" => [
        %{
          "id" => "EV-1",
          "title" => "Affected tests",
          "phase" => "merge",
          "claimIds" => ["CLM-1"],
          "command" => "mix test test/factory_harness_ui_web/live/thread_live_test.exs",
          "timeoutSeconds" => 120
        },
        %{
          "id" => "EV-2",
          "title" => "Warnings-as-errors compile",
          "phase" => "merge",
          "description" => "Changed Elixir modules compile cleanly with zero warnings",
          "command" => "mix compile --force --warnings-as-errors",
          "timeoutSeconds" => 90
        }
      ],
      "excludedChecks" => [
        %{"id" => "EX-1", "reason" => "live OpenRouter pricing API (offline safe)"}
      ],
      "capabilityGaps" => [
        %{
          "id" => "CG-1",
          "status" => "open",
          "description" => "visual browser diff requires manual check"
        }
      ]
    }
  end

  defp sample_contract do
    %{
      "ai_notes" => "Check stale reasoning levels on fixed-effort models.",
      "impact" => %{
        "unupdatedCallers" => [
          %{"location" => "lib/factory_harness_ui/runtime/planner_runner.ex:64"}
        ]
      }
    }
  end

  defp create_verification_with_message!(thread, run, attrs) do
    {:ok, v} = Threads.create_verification(thread, Map.put(attrs, :run_id, run.id))

    {:ok, msg} =
      Threads.create_message(thread, %{
        role: "system",
        author: "Verification",
        kind: "verification",
        body: "Verification #{v.status}",
        metadata: %{
          "verification_id" => v.id,
          "run_id" => run.id,
          "status" => v.status,
          "signed" => (v.verdict_json && v.verdict_json["signed"]) == true
        }
      })

    {v, msg}
  end

  # mix test --only evidence_edit test/factory_harness_ui_web/live/verification_live_test.exs
  @tag :evidence_edit
  test "switching gates keeps a pending plan edit saveable with partial performance data", ctx do
    evidence = %{
      "kind" => "performance",
      "data" => %{"metrics" => %{"p95Ms" => 42}, "spans" => [%{"durationMs" => 5}]}
    }

    {v, _} =
      create_verification_with_message!(ctx.thread, ctx.run, %{
        status: "safe",
        plan_json: sample_plan(),
        verdict_json: %{
          "gates" => [%{"id" => "EV-2", "status" => "passed", "evidence" => evidence}]
        }
      })

    {:ok, view, _} = live(ctx.conn, ~p"/workspaces/#{ctx.ws.id}/threads/#{ctx.thread.id}")
    params = %{"verification_id" => to_string(v.id)}
    edit = Jason.encode!(Map.put(sample_plan(), "claims", []))
    render_click(view, "open_verification_plan", Map.put(params, "tab", "json"))
    render_change(view, "verification_plan_json_change", %{"plan_json" => edit})
    render_click(view, "inspect_verification_gate", Map.put(params, "gate_id", "EV-2"))
    render_click(view, "set_verification_drawer_tab", %{"tab" => "json"})
    render_click(view, "save_verification_plan", %{})
    assert Threads.get_verification(v.id).plan_json["claims"] == []
  end

  # mix test --only decision_routing test/factory_harness_ui_web/live/verification_live_test.exs
  @tag :decision_routing
  test "a rejected build remains retryable and a verification click runs the existing plan once",
       %{conn: conn, ws: ws, thread: thread, run: run} do
    {plan, _} =
      create_verification_with_message!(thread, run, %{
        status: "planned",
        plan_json: sample_plan()
      })

    [build, verify] =
      for kind <- ["start_run", "run_verification"] do
        {:ok, card} =
          Threads.create_message(thread, %{
            role: "system",
            author: "Decision Router",
            kind: "action_proposal",
            body: kind,
            metadata: %{"kind" => kind, "proposal_status" => "pending"}
          })

        card
      end

    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    render_click(view, "accept_action_proposal", %{"id" => to_string(build.id)})
    assert_received {:start_run, _}
    assert Threads.Proposal.pending(thread, build.id)

    view
    |> element("#action-proposal-#{verify.id} button[phx-click=accept_action_proposal]")
    |> render_click()

    assert_received {:run_verification, _, plan_id}
    assert plan_id == plan.id
    refute_received {:plan_verification, _, _}
    refute Threads.Proposal.pending(thread, verify.id)
    render_click(view, "accept_action_proposal", %{"id" => to_string(verify.id)})
    refute_received {:run_verification, _, _}
  end

  # mix test --only unchanged_plan test/factory_harness_ui_web/live/verification_live_test.exs
  @tag :unchanged_plan
  test "saving an unchanged plan skips the write that invalidates the verdict",
       %{conn: conn, ws: ws, thread: thread, run: run} do
    {verification, _} =
      create_verification_with_message!(thread, run, %{
        status: "safe",
        plan_json: sample_plan(),
        verdict_json: %{"verdict" => "SAFE", "signed" => true}
      })

    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    render_click(view, "open_verification_plan", %{
      "verification_id" => to_string(verification.id)
    })

    render_click(view, "save_verification_plan")
    {:ok, original} = StubVerificationRuntime.read_verification_plan(verification)
    render_submit(view, "save_verification_plan", %{"plan_json" => original})

    refute_received {:save_verification_plan, _, _}
  end

  test "planned card, Inspect plan drawer (Claims & Gates + Edit JSON + validation + save), and Run verification",
       %{conn: conn, ws: ws, thread: thread, run: run} do
    {v, _msg} =
      create_verification_with_message!(thread, run, %{
        status: "planned",
        plan_json: sample_plan(),
        contract_json: sample_contract()
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Planned card details
    assert html =~ "Verification Plan"
    assert html =~ "2 merge gates"
    assert html =~ "1 impact notice"
    assert html =~ "EV-1"
    assert html =~ "Affected tests"
    assert html =~ "EX-1"
    assert html =~ "CG-1"
    assert html =~ "Check stale reasoning levels on fixed-effort models."
    assert has_element?(view, "#run-verification-btn-#{v.id}")

    # Strictly 1 h1 and <= 1 solid Ink primary CTA
    assert length(Regex.scan(~r/<h1\b/, html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, html)) == 1

    # Inspect plan opens right drawer with Claims & Gates tab
    view |> element("#inspect-verification-plan-btn-#{v.id}") |> render_click()
    drawer_html = render(view)
    assert has_element?(view, "#verification-plan-drawer")
    assert drawer_html =~ "evidence-plan.json"
    assert drawer_html =~ "Schema v2 valid"
    assert drawer_html =~ "CLM-1"
    assert drawer_html =~ "Verified by → EV-1"
    assert drawer_html =~ "planner_runner.ex:64"
    # Disabled Saved status never wears solid primary CTA; <= 1 solid CTA on screen
    assert length(Regex.scan(~r/bg-cta text-white/, drawer_html)) <= 1
    assert has_element?(view, "#save-verification-plan-btn[disabled]", "Saved")

    # Switch to Edit JSON tab, test invalid JSON validation + Revert + valid Save
    view |> element("#verification-drawer-tab-json") |> render_click()
    assert has_element?(view, "#verification-plan-json-input")

    view
    |> form("#verification-plan-json-form", %{"plan_json" => "{not valid json"})
    |> render_change()

    assert has_element?(view, "#verification-plan-error")
    assert render(view) =~ "Invalid JSON"
    # Once dirty, Save plan activates as the sole solid-Ink CTA in the drawer
    assert length(Regex.scan(~r/bg-cta text-white/, render(view))) == 1

    # Revert restores valid JSON and clears error
    view |> element("#revert-verification-plan-btn") |> render_click()
    refute has_element?(view, "#verification-plan-error")

    # Save edited valid JSON
    updated_plan =
      put_in(sample_plan(), ["gates"], [
        %{
          "id" => "EV-1",
          "title" => "Custom smoke check",
          "phase" => "merge",
          "command" => "mix test test/smoke_test.exs"
        }
      ])

    updated_json = Jason.encode!(updated_plan, pretty: true)

    view
    |> form("#verification-plan-json-form", %{"plan_json" => updated_json})
    |> render_change()

    view |> element("#save-verification-plan-btn") |> render_click()

    assert_receive {:save_verification_plan, v_id, ^updated_json}
    assert v_id == v.id
    saved_html = render(view)
    assert saved_html =~ "Saved verification plan"
    assert saved_html =~ "Custom smoke check"

    # Trigger Run verification
    view |> element("#run-verification-btn-#{v.id}") |> render_click()
    assert_receive {:run_verification, thread_id, ^v_id}
    assert thread_id == thread.id
  end

  test "running card displays live gate progress, updates via PubSub, and supports Stop verification",
       %{conn: conn, ws: ws, thread: thread, run: run} do
    Application.put_env(:factory_harness_ui, :fake_active_verifications, [thread.id])

    {v, _msg} =
      create_verification_with_message!(thread, run, %{
        status: "running",
        started_at: DateTime.utc_now() |> DateTime.truncate(:second),
        plan_json: sample_plan(),
        verdict_json: %{
          "verdict" => nil,
          "gates" => [
            %{
              "id" => "EV-1",
              "title" => "Affected tests",
              "command" => "mix test",
              "status" => "passed",
              "duration_ms" => 3200
            },
            %{
              "id" => "EV-2",
              "title" => "Warnings-as-errors compile",
              "command" => "mix compile --warnings-as-errors",
              "status" => "running",
              "output_tail" => "Compiling 4 files (.ex)..."
            }
          ]
        }
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    assert html =~ "Running verification · 1 of 2 gates done"
    assert html =~ "✓ passed · 3.2s"
    assert html =~ "● running…"
    assert html =~ "Compiling 4 files (.ex)..."
    assert has_element?(view, "#stop-verification-btn")
    assert length(Regex.scan(~r/bg-cta text-white/, html)) == 0

    # Click Stop verification while running
    view |> element("#stop-verification-btn") |> render_click()
    assert_receive {:stop_verification, tid}
    assert tid == thread.id

    # Simulate live PubSub update transitioning to SAFE
    {:ok, _updated} =
      Threads.update_verification(v, %{
        status: "safe",
        verdict_json: %{
          "verdict" => "SAFE",
          "signed" => true,
          "gates" => [
            %{
              "id" => "EV-1",
              "title" => "Affected tests",
              "status" => "passed",
              "exit_code" => 0
            },
            %{
              "id" => "EV-2",
              "title" => "Warnings-as-errors compile",
              "status" => "passed",
              "exit_code" => 0
            }
          ]
        }
      })

    # Re-render after PubSub broadcast
    assert render(view) =~ "Merge ready · 2/2 merge gates passed"
  end

  test "SAFE signed verdict card wires into Open pull request with verification summary attached",
       %{conn: conn, ws: ws, thread: thread, run: run} do
    {v, _msg} =
      create_verification_with_message!(thread, run, %{
        status: "safe",
        plan_json: sample_plan(),
        summary_markdown:
          "**Verdict:** `SAFE` (2/2 merge gates passed · Signed Ed25519)\n\n| Gate | Result |\n| --- | --- |\n| `EV-1` | passed |",
        verdict_json: %{
          "verdict" => "SAFE",
          "safeToMerge" => true,
          "headSha" => "93d00b1abcdef",
          "signed" => true,
          "gates" => [
            %{
              "id" => "EV-1",
              "title" => "Affected tests",
              "status" => "passed",
              "exit_code" => 0,
              "duration_ms" => 3200,
              "signed" => true,
              "telemetry" => %{"error_logs" => 0, "outbound_hosts" => 0},
              "output_tail" => "24 tests, 0 failures"
            },
            %{
              "id" => "EV-2",
              "title" => "Warnings-as-errors compile",
              "status" => "passed",
              "exit_code" => 0,
              "duration_ms" => 1800,
              "signed" => true,
              "telemetry" => %{"error_logs" => 0, "outbound_hosts" => 0}
            }
          ]
        }
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    assert html =~ "SAFE"
    assert html =~ "Merge ready · 2/2 merge gates passed"
    assert html =~ "Signed Ed25519"
    assert html =~ "93d00b1"
    assert html =~ "0 error logs"
    assert html =~ "0 stray hosts"
    assert html =~ "Verification summary will be attached to PR"
    assert length(Regex.scan(~r/<h1\b/, html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, html)) == 1

    # Clicking Open pull request opens inline #open-pr-form with Verification Evidence pre-populated
    view |> element("#verification-open-pr-btn-#{v.id}") |> render_click()
    pr_html = render(view)
    assert has_element?(view, "#open-pr-form")
    assert pr_html =~ "## Verification Evidence"
    assert pr_html =~ "**Verdict:** `SAFE`"
    assert length(Regex.scan(~r/bg-cta text-white/, pr_html)) == 1
  end

  test "UNSAFE verdict card shows failing excerpt and wires into Fix failing gates (Resume run)",
       %{conn: conn, ws: ws, thread: thread, run: run} do
    {v, _msg} =
      create_verification_with_message!(thread, run, %{
        status: "unsafe",
        plan_json: sample_plan(),
        contract_json: sample_contract(),
        verdict_json: %{
          "verdict" => "UNSAFE",
          "safeToMerge" => false,
          "signed" => true,
          "gates" => [
            %{
              "id" => "EV-1",
              "title" => "Affected tests",
              "status" => "failed",
              "exit_code" => 1,
              "duration_ms" => 3400,
              "output_tail" =>
                "1) test clamps fixed-reasoning model (ThreadLiveTest)\n   Assertion failed"
            },
            %{
              "id" => "EV-2",
              "title" => "Warnings-as-errors compile",
              "status" => "passed",
              "exit_code" => 0,
              "duration_ms" => 1800
            }
          ]
        }
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    assert html =~ "UNSAFE"
    assert html =~ "1/2 passed · 1 failed"
    assert html =~ "test clamps fixed-reasoning model"
    assert html =~ "planner_runner.ex:64"
    assert has_element?(view, "#fix-failing-gates-btn-#{v.id}")
    assert length(Regex.scan(~r/bg-cta text-white/, html)) == 1

    view |> element("#fix-failing-gates-btn-#{v.id}") |> render_click()
    assert_receive {:resume_from_verification_failure, tid, vid}
    assert tid == thread.id
    assert vid == v.id
    assert render(view) =~ "Resumed run to fix failing verification gates"
  end

  test "INCOMPLETE and unavailable states degrade gracefully without blocking PR creation",
       %{conn: conn, ws: ws, thread: thread, run: run} do
    {v, _msg} =
      create_verification_with_message!(thread, run, %{
        status: "incomplete",
        plan_json: sample_plan(),
        verdict_json: %{
          "verdict" => "INCOMPLETE",
          "signed" => true,
          "gates" => [
            %{"id" => "EV-1", "title" => "Affected tests", "status" => "passed", "exit_code" => 0}
          ],
          "blockers" => [
            %{"gateId" => "EV-4", "message" => "Staging deploy smoke check requires staging env"}
          ]
        }
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    assert html =~ "INCOMPLETE"
    assert html =~ "Staging deploy smoke check requires staging env"
    assert html =~ "Pending checks noted in PR body"
    assert has_element?(view, "#verification-open-pr-btn-#{v.id}")
    assert length(Regex.scan(~r/bg-cta text-white/, html)) == 1

    # Transition to unavailable -> non-blocking fallback with Retry & Open pull request
    {:ok, _} =
      Threads.update_verification(v, %{
        status: "unavailable",
        error_message: "Node.js or @pathguided/verification-planning CLI not found locally."
      })

    unavail_html = render(view)
    assert unavail_html =~ "Local verification runner unavailable"
    assert unavail_html =~ "Node.js or @pathguided/verification-planning CLI not found locally."
    assert has_element?(view, "#verification-open-pr-btn-#{v.id}")
    assert has_element?(view, "#retry-verification-btn-#{v.id}")
    assert length(Regex.scan(~r/bg-cta text-white/, unavail_html)) == 1

    view |> element("#retry-verification-btn-#{v.id}") |> render_click()
    assert_receive {:plan_verification, tid, rid}
    assert tid == thread.id
    assert rid == run.id
  end

  test "finished spec run without verification offers manual Plan verification button",
       %{conn: conn, ws: ws, thread: thread, run: run} do
    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    assert has_element?(view, "#plan-verification-btn-#{run.id}")
    assert length(Regex.scan(~r/bg-cta text-white/, html)) == 1

    view |> element("#plan-verification-btn-#{run.id}") |> render_click()
    assert_receive {:plan_verification, tid, rid}
    assert tid == thread.id
    assert rid == run.id
    assert render(view) =~ "Started verification planning"
  end
end
