defmodule FactoryHarnessUi.ProactivePhase5Test do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{
    Proactive,
    ProviderUsage,
    Repo,
    ResearchTopics,
    SpecFiles,
    Threads,
    WorkspaceDocs,
    Workspaces
  }

  alias FactoryHarnessUi.Proactive.{Draft, QuotaGuard, Replay, Run, SemanticLint}

  setup do
    tmp =
      Path.join(
        System.tmp_dir!(),
        "fhui_proactive_p5_test_#{System.unique_integer([:positive])}"
      )

    repo = Path.join(tmp, "repo")
    File.mkdir_p!(repo)

    {:ok, ws} =
      Workspaces.create_workspace(%{
        name: "Helios",
        repo_paths: [repo],
        default_conversation: "openrouter/anthropic/claude-sonnet-4",
        default_utility: "openrouter/google/gemini-2.5-flash"
      })

    {:ok, thread} =
      Threads.create_thread(ws, %{
        title: "Webhook Rate Limiter",
        thread_type: "spec",
        repo_path: repo
      })

    {:ok, _} =
      SpecFiles.write_file(
        thread,
        "summary.md",
        """
        # Webhook Rate Limiter — Summary

        **Status:** active
        **Still true:** yes

        ## Where this landed
        - Uses Redis fixed-window counters for webhook bursts at 100 req/min.
        """
      )

    {:ok, _} =
      SpecFiles.write_file(
        thread,
        "todo.md",
        "- [ ] Revisit webhook rate limit thresholds (after 2027-01-01)\n"
      )

    on_exit(fn ->
      File.rm_rf(WorkspaceDocs.workspace_dir(ws))
      File.rm_rf(tmp)
    end)

    {:ok, workspace: ws, thread: thread, repo: repo}
  end

  describe "Proactive.QuotaGuard" do
    test "blocks scheduled/event background runs when provider headroom is low or below reserve, but allows manual runs",
         %{workspace: ws, thread: thread} do
      low_snapshot = %{
        providers: [
          %ProviderUsage.Entry{
            id: :openrouter,
            label: "OpenRouter",
            short_label: "OR",
            health: :low,
            percent_remaining: 8,
            headline: "$0.80 left"
          }
        ]
      }

      reserve_snapshot = %{
        providers: [
          %ProviderUsage.Entry{
            id: :claude,
            label: "Claude",
            short_label: "Claude",
            health: :warn,
            percent_remaining: 12,
            headline: "12% left"
          }
        ]
      }

      assert {:error, {:quota_guarded, reason1}} =
               QuotaGuard.check(ws, "openrouter/anthropic/claude-sonnet-4",
                 trigger: "scheduled",
                 usage_snapshot: low_snapshot
               )

      assert reason1 =~ "OpenRouter quota is low"

      assert {:error, {:quota_guarded, reason2}} =
               QuotaGuard.check(ws, "claude:opus",
                 trigger: "event",
                 usage_snapshot: reserve_snapshot
               )

      assert reason2 =~ "12% <= 15% background reserve"

      # Manual user-clicked runs bypass quota guard
      assert :ok =
               QuotaGuard.check(ws, "openrouter/anthropic/claude-sonnet-4",
                 trigger: "manual",
                 usage_snapshot: low_snapshot
               )

      # Enable scout so scheduled trigger is eligible; pipeline records budget_exhausted at Stage 0 with zero LLM calls
      {:ok, _} = Proactive.set_enabled(thread, true)

      assert {:ok, %{run: run, draft: nil}} =
               Proactive.run_for_thread(thread,
                 workspace: ws,
                 trigger: "scheduled",
                 usage_snapshot: low_snapshot,
                 http_fun: fn _, _, _, _ -> flunk("Quota-guarded run must not call LLM!") end
               )

      assert run.outcome == "budget_exhausted"
      assert run.stage_reached == 0
      assert run.reason =~ "OpenRouter quota is low"
    end

    test "blocks background runs once the 24h workspace cap is reached", %{
      workspace: ws,
      thread: thread
    } do
      for _ <- 1..2 do
        {:ok, _} =
          %Run{}
          |> Run.changeset(%{
            workspace_id: ws.id,
            thread_id: thread.id,
            trigger: "scheduled",
            outcome: "not_actionable",
            stage_reached: 1
          })
          |> Repo.insert()
      end

      assert {:error, {:quota_guarded, reason}} =
               QuotaGuard.check(ws, "openrouter/google/gemini-2.5-flash",
                 trigger: "scheduled",
                 max_daily_background_runs: 2,
                 usage_snapshot: %{providers: []}
               )

      assert reason =~ "Daily background proactive run cap reached (2/2"
    end
  end

  describe "Proactive.SemanticLint" do
    test "lint_after_merge skips unrelated & stale threads at Stage 0 and flags overlapping sibling without mutating files",
         %{workspace: ws, thread: sibling, repo: repo} do
      {:ok, merged} =
        Threads.create_thread(ws, %{
          title: "Replace Redis Webhook Counters with Token Bucket",
          thread_type: "spec",
          repo_path: repo
        })

      {:ok, _} =
        SpecFiles.write_file(
          merged,
          "summary.md",
          """
          # Replace Redis Webhook Counters — Summary

          **Status:** merged
          **Still true:** yes

          ## Where this landed
          - Replaced Redis fixed-window webhook counters with Postgres advisory token buckets at 250 req/min.
          """
        )

      # Unrelated sibling should be skipped at Stage 0 ($0)
      {:ok, unrelated} =
        Threads.create_thread(ws, %{
          title: "Marketing Footer Typography",
          thread_type: "design",
          repo_path: repo
        })

      {:ok, _} =
        SpecFiles.write_file(
          unrelated,
          "summary.md",
          "**Status:** active\n**Still true:** yes\n- Adjusted footer font weights.\n"
        )

      # Already-stale sibling (`Still true: no`) should also be skipped at Stage 0
      {:ok, already_stale} =
        Threads.create_thread(ws, %{
          title: "Old Webhook Counter Design",
          thread_type: "spec",
          repo_path: repo
        })

      {:ok, _} =
        SpecFiles.write_file(
          already_stale,
          "summary.md",
          "**Status:** active\n**Still true:** no\n- Old Redis webhook counter notes.\n"
        )

      {:ok, original_summary} = SpecFiles.read_file(sibling, "summary.md")
      parent = self()

      http_fun = fn _url, _headers, payload, _opts ->
        send(parent, {:lint_call, payload["messages"]})

        reply = %{
          "invalidated" => true,
          "target_file" => "summary.md",
          "stale_claim" => "Uses Redis fixed-window counters for webhook bursts at 100 req/min.",
          "reason" =>
            "Merged thread replaced Redis fixed-window counters with Postgres token buckets.",
          "proposed_patch" =>
            "## Semantic Lint Update\n- Superseded by token bucket limiter (250 req/min)."
        }

        {:ok, 200,
         Jason.encode!(%{"choices" => [%{"message" => %{"content" => Jason.encode!(reply)}}]})}
      end

      assert {:ok, %{checked: 1, flagged: [%Draft{} = draft], skipped_quota?: false}} =
               SemanticLint.lint_after_merge(merged,
                 workspace: ws,
                 usage_snapshot: %{providers: []},
                 http_fun: http_fun,
                 get_env: fn
                   "OPENROUTER_API_KEY" -> "sk-test"
                   _ -> nil
                 end
               )

      # Exactly 1 LLM call (only the overlapping active sibling!)
      assert_received {:lint_call, _}
      refute_received {:lint_call, _}

      assert draft.thread_id == sibling.id
      assert draft.status == "pending"
      assert draft.title =~ "##{merged.slug}"
      assert Enum.any?(Draft.offers_list(draft), &(&1["kind"] == "update_knowledge"))

      # Safety invariant: sibling's summary.md was NOT silently mutated on disk!
      assert {:ok, ^original_summary} = SpecFiles.read_file(sibling, "summary.md")
    end

    test "lint_after_research_update flags referencing thread and respects QuotaGuard", %{
      workspace: ws,
      thread: thread
    } do
      {:ok, _topic} =
        ResearchTopics.create_topic(ws, %{
          title: "Webhook Burst Control",
          slug: "webhook-burst-control"
        })

      {:ok, summary_doc} =
        ResearchTopics.read_document(ws, "webhook-burst-control", "summary.md")

      {:ok, _} =
        ResearchTopics.save_document(
          ws,
          "webhook-burst-control",
          "summary.md",
          %{
            "draft" =>
              "# Webhook Burst Control\n\nFixed-window counters double burst spikes at window boundaries; avoid Redis fixed-window.\n",
            "sha256" => summary_doc.sha256
          }
        )

      {:ok, _} =
        SpecFiles.write_file(
          thread,
          "notes.md",
          "See research/webhook-burst-control — currently assuming Redis fixed-window is safe.\n"
        )

      # Low quota skips cleanly without calling LLM
      low_snapshot = %{
        providers: [
          %ProviderUsage.Entry{
            id: :openrouter,
            label: "OpenRouter",
            short_label: "OR",
            health: :low,
            percent_remaining: 5,
            headline: "low"
          }
        ]
      }

      assert {:ok, %{checked: 0, flagged: [], skipped_quota?: true}} =
               SemanticLint.lint_after_research_update(ws, "webhook-burst-control",
                 usage_snapshot: low_snapshot,
                 http_fun: fn _, _, _, _ -> flunk("Quota guard must block research lint!") end
               )

      # Healthy quota flags the referencing thread
      http_fun = fn _url, _headers, _payload, _opts ->
        reply = %{
          "invalidated" => true,
          "target_file" => "notes.md",
          "stale_claim" => "currently assuming Redis fixed-window is safe.",
          "reason" =>
            "Updated research/webhook-burst-control warns fixed-window doubles boundary bursts."
        }

        {:ok, 200,
         Jason.encode!(%{"choices" => [%{"message" => %{"content" => Jason.encode!(reply)}}]})}
      end

      assert {:ok, %{checked: 1, flagged: [draft], skipped_quota?: false}} =
               SemanticLint.lint_after_research_update(ws, "webhook-burst-control",
                 usage_snapshot: %{providers: []},
                 http_fun: http_fun,
                 get_env: fn
                   "OPENROUTER_API_KEY" -> "sk-test"
                   _ -> nil
                 end
               )

      assert draft.thread_id == thread.id
      assert draft.title =~ "research/webhook-burst-control"
    end
  end

  describe "Proactive.Replay offline A/B/C evaluation harness" do
    test "strictly ablates context across A/B/C, improves F1 & cuts false alarms under C, and renders Markdown" do
      scenarios = [
        %{
          id: "s1",
          title: "Due watch item with cited evidence",
          expected_actionable?: true,
          expected_evidence_refs: ["todo.md:1"],
          raw_messages: ["Discussing rate limits"],
          repo_changes: ["lib/rate_limiter.ex"],
          summary_md: "Uses fixed window.",
          notes_md: "Revisit after traffic grows.",
          research_summaries: ["research/webhooks: token bucket wins"],
          initiatives_md: "- Q2 Reliability",
          todo_md: "- [ ] Revisit rate limits (after 2027-01-01)",
          prior_dismissals: []
        },
        %{
          id: "s2",
          title: "Uncited speculation false alarm",
          expected_actionable?: false,
          expected_evidence_refs: [],
          raw_messages: ["Quick chat"],
          repo_changes: [],
          summary_md: "Active",
          notes_md: nil,
          research_summaries: [],
          initiatives_md: nil,
          todo_md: nil,
          prior_dismissals: []
        },
        %{
          id: "s3",
          title: "Previously dismissed suggestion",
          expected_actionable?: false,
          previously_dismissed?: true,
          expected_evidence_refs: ["notes.md:2"],
          raw_messages: ["Already handled"],
          repo_changes: [],
          summary_md: "Active",
          notes_md: "Handled last sprint",
          research_summaries: [],
          initiatives_md: "- Q2",
          todo_md: nil,
          prior_dismissals: [%{title: "Previously dismissed suggestion", reason: "already_done"}]
        }
      ]

      # Strict ablation check
      ctx_a = Replay.build_context_for_condition(hd(scenarios), :a_raw_only)
      refute Map.has_key?(ctx_a, :summary_md)
      refute Map.has_key?(ctx_a, :initiatives_md)
      refute Map.has_key?(ctx_a, :prior_dismissals)

      ctx_b = Replay.build_context_for_condition(hd(scenarios), :b_with_synthesis)
      assert ctx_b.summary_md == "Uses fixed window."
      refute Map.has_key?(ctx_b, :initiatives_md)
      refute Map.has_key?(ctx_b, :todo_md)

      ctx_c = Replay.build_context_for_condition(hd(scenarios), :c_full_stack)
      assert ctx_c.initiatives_md == "- Q2 Reliability"
      assert ctx_c.todo_md =~ "2027-01-01"

      # Deterministic evaluator showing Stage 3 grounding & dismissal guards under C
      evaluator = fn _cond, scenario, _ctx ->
        case scenario.id do
          "s1" ->
            %{
              surfaced?: true,
              cited_refs: ["todo.md:1"],
              repeated_dismissal?: false,
              estimated_cost_usd: 0.002
            }

          "s2" ->
            # Model tries to surface without citations -> A/B allow FP; C suppresses!
            %{
              surfaced?: true,
              cited_refs: [],
              repeated_dismissal?: false,
              estimated_cost_usd: 0.002
            }

          "s3" ->
            # Model repeats a dismissed draft -> A/B allow FP; C suppresses!
            %{
              surfaced?: true,
              cited_refs: ["notes.md:2"],
              repeated_dismissal?: true,
              estimated_cost_usd: 0.002
            }
        end
      end

      assert {:ok, report} = Replay.run(scenarios, evaluator_fun: evaluator)

      m_a = report.conditions[:a_raw_only].metrics
      m_c = report.conditions[:c_full_stack].metrics

      assert m_a.tp == 1 and m_a.fp == 2
      assert m_c.tp == 1 and m_c.fp == 0 and m_c.tn == 2
      assert m_c.f1 == 1.0
      assert m_c.false_alarm_rate == 0.0
      assert report.deltas.c_vs_a.f1_delta > 0.0
      assert report.deltas.c_vs_a.false_alarm_delta < 0.0

      md = Replay.to_markdown(report)
      assert md =~ "# Proactive Scout A/B/C Replay Evaluation"
      assert md =~ "`c_full_stack`"
      assert md =~ "**C vs A:**"
    end

    test "capture_scenarios_from_workspace extracts accepted and dismissed drafts", %{
      workspace: ws,
      thread: thread
    } do
      {:ok, accepted} =
        %Draft{}
        |> Draft.changeset(%{
          workspace_id: ws.id,
          thread_id: thread.id,
          status: "accepted",
          title: "Useful finding",
          why_now: "Due date",
          insight_markdown: "Actionable",
          cited_evidence: %{"items" => [%{"kind" => "file", "ref" => "todo.md:1"}]},
          proposed_offers: %{"items" => []},
          resolved_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.insert()

      {:ok, dismissed} =
        %Draft{}
        |> Draft.changeset(%{
          workspace_id: ws.id,
          thread_id: thread.id,
          status: "dismissed",
          dismiss_reason: "already_done",
          title: "Noise finding",
          why_now: "Old",
          insight_markdown: "Noise",
          cited_evidence: %{"items" => []},
          proposed_offers: %{"items" => []},
          resolved_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.insert()

      captured = Replay.capture_scenarios_from_workspace(ws)
      by_id = Map.new(captured, &{&1.id, &1})

      assert by_id["draft-#{accepted.id}"].expected_actionable? == true
      assert by_id["draft-#{accepted.id}"].expected_evidence_refs == ["todo.md:1"]
      assert by_id["draft-#{dismissed.id}"].expected_actionable? == false
      assert by_id["draft-#{dismissed.id}"].previously_dismissed? == true
    end
  end

  describe "Shared-workspace offer attribution" do
    test "records actor name/id on accept and dismiss, and annotates discuss & new channel artifacts",
         %{workspace: ws, thread: thread} do
      draft1 = insert_draft(ws, thread, "Discuss attribution test")

      assert {:ok, %{kind: "discuss_in_thread", parent_message: msg, draft: d1}} =
               Proactive.accept_offer(draft1, 0,
                 actor_name: "Alice",
                 actor_user_id: "usr_alice"
               )

      assert d1.resolved_by_name == "Alice"
      assert d1.resolved_by_user_id == "usr_alice"
      assert msg.body =~ "_Offer surfaced by Alice_"
      assert msg.metadata["accepted_by_name"] == "Alice"
      assert msg.metadata["accepted_by_user_id"] == "usr_alice"

      draft2 = insert_draft(ws, thread, "Channel attribution test")

      assert {:ok, %{kind: "start_new_channel", new_thread: new_thread, draft: d2}} =
               Proactive.accept_offer(draft2, 1,
                 actor_name: "Alice",
                 actor_user_id: "usr_alice"
               )

      assert d2.resolved_by_name == "Alice"
      assert {:ok, new_summary} = SpecFiles.read_file(new_thread, "summary.md")
      assert {:ok, new_notes} = SpecFiles.read_file(new_thread, "notes.md")
      assert new_summary =~ "(accepted by Alice)"
      assert new_notes =~ "(accepted by Alice)"

      draft3 = insert_draft(ws, thread, "Dismiss attribution test")

      assert {:ok, d3} =
               Proactive.dismiss_draft(draft3, "not_useful",
                 actor_name: "Bob",
                 actor_user_id: "usr_bob"
               )

      assert d3.resolved_by_name == "Bob"
      assert d3.resolved_by_user_id == "usr_bob"

      recent = Proactive.list_recent_resolved_drafts(thread.id)
      assert Enum.any?(recent, &(&1.id == d1.id and &1.resolved_by_name == "Alice"))
      assert Enum.any?(recent, &(&1.id == d3.id and &1.resolved_by_name == "Bob"))
    end
  end

  defp insert_draft(ws, thread, title) do
    {:ok, draft} =
      %Draft{}
      |> Draft.changeset(%{
        workspace_id: ws.id,
        thread_id: thread.id,
        status: "pending",
        title: title,
        why_now: "Watch date arrived.",
        insight_markdown: "Consider token bucket rate limiter.",
        cited_evidence: %{"items" => [%{"kind" => "file", "ref" => "todo.md:1"}]},
        proposed_offers: %{
          "items" => [
            %{
              "kind" => "discuss_in_thread",
              "label" => "Discuss in side thread",
              "seed_prompt" => "Review token bucket option"
            },
            %{
              "kind" => "start_new_channel",
              "label" => "Start Spec channel",
              "channel_type" => "spec",
              "channel_title" => "Token Bucket Spec"
            }
          ]
        }
      })
      |> Repo.insert()

    draft
  end
end
