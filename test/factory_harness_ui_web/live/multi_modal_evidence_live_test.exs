defmodule FactoryHarnessUiWeb.MultiModalEvidenceLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{EvidenceArtifacts, SpecFiles, Threads, Workspaces}

  setup do
    tmp_root =
      Path.join(System.tmp_dir!(), "fh_ui_multimodal_#{System.unique_integer([:positive])}")

    state_dir = Path.join(tmp_root, "state")
    repo_dir = Path.join(tmp_root, "repo")
    plan_dir = Path.join(tmp_root, "verification")
    File.mkdir_p!(state_dir)
    File.mkdir_p!(repo_dir)
    File.mkdir_p!(Path.join(plan_dir, "captures"))

    # Write a real 1x1 PNG capture so the artifact controller serves real image bytes
    png_bytes =
      <<137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 1, 0, 0, 0, 1, 8,
        6, 0, 0, 0, 31, 21, 196, 137, 0, 0, 0, 13, 73, 68, 65, 84, 120, 156, 99, 248, 207, 192,
        240, 31, 0, 5, 0, 1, 255, 137, 153, 61, 29, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130>>

    File.write!(Path.join(plan_dir, "captures/webhooks-desktop.png"), png_bytes)
    plan_path = Path.join(plan_dir, "evidence-plan.json")
    File.write!(plan_path, "{}\n")

    prev_state_dir = Application.get_env(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, state_dir)

    on_exit(fn ->
      if prev_state_dir,
        do: Application.put_env(:factory_harness_ui, :state_dir, prev_state_dir),
        else: Application.delete_env(:factory_harness_ui, :state_dir)

      File.rm_rf!(tmp_root)
    end)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Harbor Billing", repo_paths: [repo_dir]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Webhook retry backoff", status: "review"})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Webhook retry backoff\n")

    {:ok, run} =
      Threads.create_run(thread, %{
        status: "finished",
        outcome: "finished",
        branch: "feat/webhook-retry-backoff",
        result_json: %{"summary" => "Implemented webhook retry backoff."}
      })

    %{
      ws: ws,
      thread: thread,
      run: run,
      plan_path: plan_path,
      receipts_dir: Path.join(plan_dir, "receipts"),
      png_bytes: png_bytes
    }
  end

  defp multi_modal_plan_and_verdict do
    plan = %{
      "version" => 2,
      "claims" => [
        %{"id" => "CL-1", "statement" => "Webhook retry UI renders cleanly on desktop & mobile"},
        %{"id" => "CL-2", "statement" => "Duplicate webhooks never double-credit"},
        %{"id" => "CL-3", "statement" => "Cross-tenant webhook replays are refused"},
        %{"id" => "CL-4", "statement" => "Webhook burst stays under 150ms p95 with 0 N+1"},
        %{"id" => "CL-5", "statement" => "Additive migration rolls back cleanly"}
      ],
      "gates" => [
        %{
          "id" => "EV-1",
          "title" => "App screenshots",
          "type" => "looked-at-it",
          "phase" => "merge",
          "claims" => ["CL-1"],
          "command" => "uishot /billing/webhooks"
        },
        %{
          "id" => "EV-2",
          "title" => "ExUnit coverage",
          "type" => "ran-it",
          "phase" => "merge",
          "claims" => ["CL-2"],
          "command" => "mix test --cover"
        },
        %{
          "id" => "EV-3",
          "title" => "InfoSec & Casework",
          "type" => "tried-to-break-it",
          "phase" => "merge",
          "claims" => ["CL-3"],
          "command" => "casework security"
        },
        %{
          "id" => "EV-4",
          "title" => "Latency & SQL telemetry",
          "type" => "measured-it",
          "phase" => "merge",
          "claims" => ["CL-4"],
          "command" => "casework latency"
        },
        %{
          "id" => "EV-5",
          "title" => "DB migration rehearsal",
          "type" => "rehearsed-it",
          "phase" => "deploy",
          "claims" => ["CL-5"],
          "command" => "vp rehearse"
        }
      ],
      "excludedChecks" => [
        %{"id" => "EX-1", "reason" => "Live Stripe sandbox blocked by egress proxy"}
      ],
      "capabilityGaps" => []
    }

    verdict = %{
      "verdict" => "SAFE",
      "signed" => true,
      "headSha" => "94ab2c8deadbeef",
      "gates" => [
        %{
          "id" => "EV-1",
          "title" => "App screenshots",
          "type" => "looked-at-it",
          "phase" => "merge",
          "status" => "passed",
          "exit_code" => 0,
          "duration_ms" => 4100,
          "signed" => true,
          "evidence" => %{
            "schema" => "verification-planning.evidence.v1",
            "kind" => "visual",
            "receiptType" => "looked-at-it",
            "status" => "passed",
            "title" => "Live app screenshots",
            "summary" => "2 captures · 0 console errors · 0 DOM UX findings",
            "epistemic" => %{
              "label" => "Looked at it",
              "shows" => "What appeared, in the states captured.",
              "limit" => "That anything was saved, permitted, or correct underneath."
            },
            "data" => %{
              "route" => "/billing/webhooks",
              "captures" => [
                %{
                  "id" => "desktop",
                  "label" => "Desktop 1440×900",
                  "path" => "captures/webhooks-desktop.png",
                  "viewport" => "1440x900"
                },
                %{
                  "id" => "mobile",
                  "label" => "Mobile 390×844",
                  "path" => nil,
                  "viewport" => "390x844",
                  "sha256" => "44ca091f12345678"
                }
              ],
              "checks" => %{"consoleErrors" => 0, "uxAuditFindings" => 0, "a11yViolations" => 0}
            }
          }
        },
        %{
          "id" => "EV-2",
          "title" => "ExUnit coverage",
          "type" => "ran-it",
          "phase" => "merge",
          "status" => "passed",
          "exit_code" => 0,
          "duration_ms" => 3100,
          "signed" => true,
          "evidence" => %{
            "schema" => "verification-planning.evidence.v1",
            "kind" => "coverage",
            "receiptType" => "ran-it",
            "status" => "passed",
            "title" => "ExUnit diff coverage",
            "summary" => "94.9% diff coverage (149/157 lines) · 38/38 tests passed",
            "epistemic" => %{
              "label" => "Ran it",
              "shows" => "The behavior for the cases in the check.",
              "limit" => "That the running application reaches that code."
            },
            "data" => %{
              "diffPct" => 94.9,
              "diffDeltaPct" => 1.8,
              "branchPct" => 87.1,
              "testsPassed" => 38,
              "testsTotal" => 38,
              "changedLinesCovered" => 149,
              "changedLinesTotal" => 157,
              "files" => [
                %{
                  "path" => "lib/harbor/billing/retry_schedule.ex",
                  "pct" => 88.2,
                  "covered" => 30,
                  "total" => 34,
                  "uncoveredRanges" => ["92-95"],
                  "snippets" => [
                    %{
                      "line" => 91,
                      "hit" => true,
                      "code" => "delay = min(@max_s, (1 <<< attempt) * 2)"
                    },
                    %{"line" => 92, "hit" => false, "code" => "{:error, :clock_skew_detected}"}
                  ]
                }
              ]
            }
          }
        },
        %{
          "id" => "EV-3",
          "title" => "InfoSec & Casework",
          "type" => "tried-to-break-it",
          "phase" => "merge",
          "status" => "passed",
          "exit_code" => 0,
          "duration_ms" => 5200,
          "signed" => true,
          "falsified" => %{
            "observed" => true,
            "fault" => "Base replay",
            "result" => "Head returned 403"
          },
          "evidence" => %{
            "schema" => "verification-planning.evidence.v1",
            "kind" => "security",
            "receiptType" => "tried-to-break-it",
            "status" => "passed",
            "title" => "InfoSec & Casework audit",
            "summary" => "0 Critical · 0 High · 0 Med · 1 Low · 0 stray hosts",
            "epistemic" => %{
              "label" => "Tried to break it",
              "shows" => "The named abuse or failure condition is refused.",
              "limit" => "Abuses or failures nobody named."
            },
            "data" => %{
              "counts" => %{
                "critical" => 0,
                "high" => 0,
                "medium" => 0,
                "low" => 1,
                "passed" => 2
              },
              "egress" => %{"blocked" => true, "strayHosts" => []},
              "casework" => %{"passed" => 48, "total" => 48, "scope" => "complete"},
              "findings" => [
                %{
                  "id" => "SEC-001",
                  "severity" => "low",
                  "rule" => "Missing Retry-After header",
                  "location" => "webhook_controller.ex:74",
                  "summary" => "429 without Retry-After."
                }
              ]
            }
          }
        },
        %{
          "id" => "EV-4",
          "title" => "Latency & SQL telemetry",
          "type" => "measured-it",
          "phase" => "merge",
          "status" => "passed",
          "exit_code" => 0,
          "duration_ms" => 5400,
          "signed" => true,
          "evidence" => %{
            "schema" => "verification-planning.evidence.v1",
            "kind" => "performance",
            "receiptType" => "measured-it",
            "status" => "passed",
            "title" => "Performance & SQL telemetry",
            "summary" => "p95 41ms / 150ms budget · 3 SQL queries (0 N+1)",
            "epistemic" => %{
              "label" => "Measured it",
              "shows" => "The measurement, on that machine and data.",
              "limit" => "Behavior under other load."
            },
            "data" => %{
              "samples" => 20,
              "budget" => %{"p95Ms" => 150},
              "metrics" => %{
                "p50Ms" => 14,
                "p95Ms" => 41,
                "p99Ms" => 68,
                "sqlQueries" => 3,
                "nPlusOne" => false,
                "rssDeltaMb" => 0.4,
                "errorLogs" => 0
              },
              "baseline" => %{"p50Ms" => 38, "p95Ms" => 109, "p99Ms" => 194},
              "spans" => [
                %{
                  "label" => "SELECT webhook_deliveries",
                  "count" => "1×",
                  "durationMs" => 4,
                  "anomaly" => false
                }
              ]
            }
          }
        },
        %{
          "id" => "EV-5",
          "title" => "DB migration rehearsal",
          "type" => "rehearsed-it",
          "phase" => "deploy",
          "status" => "passed",
          "exit_code" => 0,
          "duration_ms" => 1600,
          "signed" => true,
          "evidence" => %{
            "schema" => "verification-planning.evidence.v1",
            "kind" => "migration",
            "receiptType" => "rehearsed-it",
            "status" => "passed",
            "title" => "Disposable DB migration rehearsal",
            "summary" => "4/4 rehearsal steps passed on sqlite",
            "epistemic" => %{
              "label" => "Rehearsed it",
              "shows" => "The procedure works on a disposable copy.",
              "limit" => "That it was run for real, or works on data unlike the copy."
            },
            "data" => %{
              "engine" => "SQLite WAL",
              "rowCount" => 10_000,
              "steps" => [
                %{
                  "name" => "Seed 10k rows",
                  "detail" => "Populated copy",
                  "durationMs" => 840,
                  "status" => "passed"
                },
                %{
                  "name" => "Migrate UP",
                  "detail" => "Additive columns",
                  "durationMs" => 120,
                  "status" => "passed"
                }
              ],
              "postDeployWatch" => %{
                "gateId" => "EV-6",
                "target" => "GET /health/webhooks",
                "window" => "5m watch",
                "checks" => "HTTP 200"
              }
            }
          }
        }
      ]
    }

    {plan, verdict}
  end

  # mix test --only artifact_roots test/factory_harness_ui_web/live/multi_modal_evidence_live_test.exs
  @tag :artifact_roots
  test "artifact and receipt reads stay within evidence directories", ctx do
    dir = Path.dirname(ctx.plan_path)
    outside = Path.join(Path.dirname(dir), "unrelated.json")
    File.write!(outside, Jason.encode!(%{"evidence" => %{"kind" => "visual"}}))
    File.mkdir_p!(ctx.receipts_dir)
    File.cp!(outside, Path.join(ctx.receipts_dir, "valid.json"))
    File.ln_s!(outside, Path.join(ctx.receipts_dir, "link.json"))
    File.ln_s!(Path.dirname(dir), Path.join(dir, "linked"))
    File.mkdir_p!(Path.join(dir, "snapshot"))
    File.cp!(outside, Path.join(dir, "snapshot/package.json"))

    {:ok, v} =
      Threads.create_verification(ctx.thread, %{
        run_id: ctx.run.id,
        plan_path: ctx.plan_path,
        receipts_dir: ctx.receipts_dir
      })

    for path <- ["link.json", "linked/unrelated.json", "snapshot/package.json"] do
      assert get(ctx.conn, "/verifications/#{v.id}/artifacts/#{path}").status == 404
    end

    assert {:error, :invalid_path} = EvidenceArtifacts.resolve_artifact_file(v, [])
    read = fn path -> EvidenceArtifacts.gate_evidence(%{"receipt_path" => path}, nil, v).raw end
    assert read.(Path.join(ctx.receipts_dir, "valid.json")) == %{"kind" => "visual"}
    assert read.("link.json") == nil
    assert read.(outside) == nil
  end

  # mix test --only review_result test/factory_harness_ui_web/live/multi_modal_evidence_live_test.exs
  @tag :review_result
  test "reviews preserve independent decisions and cannot restore a superseded verdict", ctx do
    {plan, verdict} = multi_modal_plan_and_verdict()

    {:ok, seen} =
      Threads.create_verification(ctx.thread, %{
        run_id: ctx.run.id,
        status: "safe",
        plan_json: plan,
        verdict_json: verdict
      })

    assert {:ok, _} =
             EvidenceArtifacts.record_review_action(seen, "EV-1", "visual_approved", "EV-1")

    assert {:ok, updated} =
             EvidenceArtifacts.record_review_action(seen, "EV-3", "accept_risk", "SEC-001")

    assert updated.verdict_json["reviews"]["visual_approved:EV-1"]
    assert map_size(updated.verdict_json["reviews"]) == 2

    rerun = Map.put(verdict, "headSha", "bedead12")
    {:ok, _} = Threads.update_verification(updated, %{verdict_json: rerun})

    assert {:error, :invalid_review} =
             EvidenceArtifacts.record_review_action(seen, "EV-1", "visual_approved", "EV-1")

    assert Threads.get_verification(seen.id).verdict_json == rerun
  end

  # mix test --only evidence_phases test/factory_harness_ui_web/live/multi_modal_evidence_live_test.exs
  @tag :evidence_phases
  test "merge-only results retain planned deployment evidence without signing it" do
    rehearsal = %{"id" => "D", "phase" => "deploy", "evidence" => %{"kind" => "migration"}}
    plan = %{"gates" => [%{"id" => "M"}, rehearsal]}
    verdict = %{"gates" => [%{"id" => "M", "signed" => true, "status" => "passed"}]}
    v = %FactoryHarnessUi.Threads.Verification{plan_json: plan, verdict_json: verdict}

    assert [%{"signed" => true}, ^rehearsal] = EvidenceArtifacts.gates(plan, verdict)

    assert %{merge: %{passed: 1, total: 1}, deploy: %{passed: 0, total: 1}} =
             EvidenceArtifacts.phase_readiness(v)
  end

  test "renders all 5 multi-modal evidence types, interactive drawer viewers, stateful review sign-offs, and safe screenshot serving",
       %{
         conn: conn,
         ws: ws,
         thread: thread,
         run: run,
         plan_path: plan_path,
         receipts_dir: receipts_dir,
         png_bytes: png_bytes
       } do
    {plan, verdict} = multi_modal_plan_and_verdict()

    {:ok, v} =
      Threads.create_verification(thread, %{
        run_id: run.id,
        status: "safe",
        plan_path: plan_path,
        receipts_dir: receipts_dir,
        plan_json: plan,
        verdict_json: verdict
      })

    {:ok, _msg} =
      Threads.create_message(thread, %{
        role: "system",
        author: "Verifier",
        kind: "verification",
        body: "SAFE",
        metadata: %{
          "verification_id" => v.id,
          "run_id" => run.id,
          "status" => "safe",
          "signed" => true
        }
      })

    # 1. Sandboxed artifact controller serves real PNG and blocks path traversal
    ok_conn = get(conn, ~p"/verifications/#{v.id}/artifacts/captures/webhooks-desktop.png")
    assert ok_conn.status == 200
    assert ok_conn.resp_body == png_bytes

    bad_conn = get(conn, "/verifications/#{v.id}/artifacts/..%2F..%2Fetc/passwd")
    assert bad_conn.status == 404
    assert {:error, :path_traversal} = EvidenceArtifacts.resolve_artifact_file(v, "../secret.png")

    # 2. LiveView Proof Ledger renders 3-phase readiness, filter bar, and all 5 micro-previews
    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
    assert html =~ "Merge: SAFE"
    assert html =~ "Deploy: REHEARSED"
    assert html =~ "All Evidence (5)"
    assert html =~ "94.9% diff"
    assert html =~ "p95 41ms"
    assert html =~ "Falsified ✓"
    assert length(Regex.scan(~r/<h1\b/, html)) == 1
    assert length(Regex.scan(~r/bg-cta text-white/, html)) == 1

    # 3. Click EV-1 (Screenshots) -> opens Visual Evidence drawer with live <img> + Approve review
    view |> element("#inspect-gate-row-EV-1") |> render_click()
    vis_html = render(view)
    assert has_element?(view, "#verification-evidence-viewer")
    assert vis_html =~ "Looked at it"
    assert vis_html =~ "Cannot prove:"
    assert vis_html =~ "/verifications/#{v.id}/artifacts/captures/webhooks-desktop.png"

    view |> element("#approve-visual-btn-EV-1") |> render_click()
    assert render(view) =~ "Visual review approved ✓"
    assert render(view) =~ "Human reviewed ✓"

    # 4. Switch through Coverage, InfoSec, Performance, Migration, and PR Receipts tabs
    view |> element("#inspect-gate-row-EV-2") |> render_click()
    cov_html = render(view)
    assert cov_html =~ "retry_schedule.ex"
    assert cov_html =~ ":clock_skew_detected"

    view |> element("#inspect-gate-row-EV-3") |> render_click()
    sec_html = render(view)
    assert sec_html =~ "Missing Retry-After header"
    assert sec_html =~ "48/48 refused"

    view |> element("#inspect-gate-row-EV-4") |> render_click()
    perf_html = render(view)
    assert perf_html =~ "p95 budget: 150ms"
    assert perf_html =~ "SELECT webhook_deliveries"

    view |> element("#inspect-gate-row-EV-5") |> render_click()
    mig_html = render(view)
    assert mig_html =~ "SQLite WAL"
    assert mig_html =~ "Post-Deploy Watch · EV-6"

    view |> element("#verification-drawer-tab-pr") |> render_click()
    pr_html = render(view)
    assert has_element?(view, "#verification-pr-receipts")
    assert pr_html =~ "verification-planning:receipts"
    assert pr_html =~ "Looked at it"
    assert pr_html =~ "Tried to break it"

    # Strict CSP (zero inline style=) and disabled Saved button is never styled as solid primary CTA
    refute html =~ "style=\""
    refute perf_html =~ "style=\""
    refute has_element?(view, "#save-verification-plan-btn.bg-cta")
  end
end
