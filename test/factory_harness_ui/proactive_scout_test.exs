defmodule FactoryHarnessUi.ProactiveScoutTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{
    Proactive,
    SpecFiles,
    Threads,
    WorkspaceDocs,
    Workspaces
  }

  alias FactoryHarnessUi.Proactive.{Draft, Pipeline}

  setup do
    tmp =
      Path.join(
        System.tmp_dir!(),
        "fhui_proactive_test_#{System.unique_integer([:positive])}"
      )

    repo = Path.join(tmp, "repo")
    File.mkdir_p!(repo)

    {:ok, ws} =
      Workspaces.create_workspace(%{
        name: "Vanguard",
        repo_paths: [repo],
        default_conversation: "openrouter/anthropic/claude-sonnet-4",
        default_utility: "openrouter/google/gemini-2.5-flash"
      })

    {:ok, thread} =
      Threads.create_thread(ws, %{
        title: "Retry Backoff Policy",
        thread_type: "spec",
        repo_path: repo
      })

    {:ok, _} =
      SpecFiles.write_file(
        thread,
        "summary.md",
        "# Retry Backoff Policy — Summary\n\n**Status:** active\n**Still true:** yes\n\n## Where this landed\n- Using fixed 30s intervals for v1.\n"
      )

    {:ok, _} =
      SpecFiles.write_file(
        thread,
        "todo.md",
        "# Todo\n\n- [ ] Revisit jitter if queue latency climbs (after 2027-01-01)\n- [x] Add unique idempotency key\n"
      )

    on_exit(fn ->
      File.rm_rf(WorkspaceDocs.workspace_dir(ws))
      File.rm_rf(tmp)
    end)

    {:ok, workspace: ws, thread: thread}
  end

  describe "Stage 0 deterministic change & watch-date detector" do
    test "parses open, due, and completed todo watch items", %{} do
      now = ~U[2027-01-02 12:00:00Z]

      todo = """
      - [ ] Revisit retry policy (after 2027-01-01)
      - [ ] Review pricing tier (after 2028-06-01)
      - [x] Ship idempotency check
      """

      parsed = Pipeline.parse_watch_items(todo, now)
      assert length(parsed.open_items) == 2
      assert [%{text: due_text, due?: true}] = parsed.due_items
      assert due_text =~ "Revisit retry policy"
      assert parsed.done_items == ["Ship idempotency check"]
    end

    test "returns :deferred when snoozed and :no_change when committed digest is unchanged", %{
      workspace: ws,
      thread: thread
    } do
      # Remove due watch date so digest equality governs Stage 0
      {:ok, _} = SpecFiles.write_file(thread, "todo.md", "- [ ] Watch webhook error rate\n")

      # First run stops at Stage 1 (:not_actionable) and saves last_source_digest
      http_skip = fn _url, _headers, _body, _opts ->
        {:ok, 200, Jason.encode!(%{"answers" => %{"actionable" => %{"probability" => 0.1}}})}
      end

      assert {:ok, %{run: r1, draft: nil}} =
               Proactive.run_for_thread(thread,
                 workspace: ws,
                 http_fun: http_skip,
                 get_env: fn
                   "OPENROUTER_API_KEY" -> "sk-test"
                   _ -> nil
                 end,
                 repo_heads_fun: fn _, _ -> %{"repo" => "abc1234"} end
               )

      assert r1.outcome == "not_actionable"
      assert r1.stage_reached == 1

      # Second run with identical committed state MUST stop at Stage 0 ($0, no HTTP call!)
      assert {:ok, %{run: r2, draft: nil}} =
               Proactive.run_for_thread(thread,
                 workspace: ws,
                 http_fun: fn _, _, _, _ -> flunk("Stage 0 should not invoke any model!") end,
                 repo_heads_fun: fn _, _ -> %{"repo" => "abc1234"} end
               )

      assert r2.outcome == "no_change"
      assert r2.stage_reached == 0

      # Snoozing defers immediately at Stage 0 even if committed state changes
      {:ok, _} =
        Proactive.upsert_config(thread, %{
          snoozed_until: DateTime.add(DateTime.utc_now(), 3600, :second)
        })

      {:ok, _} = WorkspaceDocs.write_initiatives(ws, "# Initiatives\n- **New Bet** (`active`)\n")

      assert {:ok, %{run: r3, draft: nil}} =
               Proactive.run_for_thread(thread,
                 workspace: ws,
                 http_fun: fn _, _, _, _ -> flunk("Snoozed thread must defer at Stage 0!") end
               )

      assert r3.outcome == "deferred"
      assert r3.stage_reached == 0
    end
  end

  describe "4-stage pipeline: Gatekeeper -> Read-Only Scout -> Cross-Model Skeptic" do
    test "creates a verified private draft using a distinct skeptic model without posting into main channel",
         %{workspace: ws, thread: thread} do
      parent = self()

      http_fun = fn url, _headers, payload, _opts ->
        send(parent, {:llm_call, url, payload["model"]})

        cond do
          String.contains?(url, "decisions") ->
            {:ok, 200, Jason.encode!(%{"answers" => %{"actionable" => %{"probability" => 0.92}}})}

          payload["model"] == "anthropic/claude-sonnet-4" ->
            draft_json = %{
              "actionable" => true,
              "title" => "Due check: switch retries to jittered backoff",
              "why_now" => "The 2027-01-01 revisit date in todo.md has arrived.",
              "insight_markdown" =>
                "Sibling evidence suggests fixed 30s intervals cause synchronized retry bursts.",
              "affected_item" => "Revisit jitter if queue latency climbs (after 2027-01-01)",
              "cited_evidence" => [
                %{
                  "kind" => "file",
                  "ref" => "todo.md:3",
                  "excerpt" => "Revisit jitter if queue latency climbs (after 2027-01-01)"
                }
              ],
              "uncertainty" => "Production queue telemetry not yet sampled.",
              "proposed_offers" => [
                %{
                  "kind" => "update_knowledge",
                  "label" => "Append jitter analysis to notes.md",
                  "target_file" => "notes.md",
                  "proposed_content" => "## Jitter Revisit\n- Recommend full jitter up to 60s."
                },
                %{
                  "kind" => "discuss_in_thread",
                  "label" => "Discuss jitter tradeoff in side thread",
                  "seed_prompt" => "Should we enable full jitter for webhook retries?"
                },
                %{
                  "kind" => "start_new_channel",
                  "label" => "Start jitter rollout Spec",
                  "channel_type" => "spec",
                  "channel_title" => "Webhook Jittered Backoff Rollout"
                }
              ]
            }

            {:ok, 200,
             Jason.encode!(%{
               "choices" => [%{"message" => %{"content" => Jason.encode!(draft_json)}}]
             })}

          true ->
            # Stage 3 Cross-Model Skeptic (runs on different model!)
            {:ok, 200,
             Jason.encode!(%{
               "choices" => [
                 %{
                   "message" => %{
                     "content" =>
                       Jason.encode!(%{
                         "approved" => true,
                         "reason" => "Grounded in todo.md due date and not previously dismissed."
                       })
                   }
                 }
               ]
             })}
        end
      end

      assert {:ok, %{run: run, draft: %Draft{} = draft}} =
               Proactive.run_for_thread(thread,
                 workspace: ws,
                 http_fun: http_fun,
                 get_env: fn
                   "OPENROUTER_API_KEY" -> "sk-test"
                   _ -> nil
                 end,
                 enable_tools: false
               )

      assert run.outcome == "draft_created"
      assert run.stage_reached == 3
      assert draft.status == "pending"
      assert draft.title =~ "jittered backoff"
      assert draft.scout_model != draft.skeptic_model

      # Crucially: NO unprompted messages were posted to the main channel!
      assert Threads.list_messages(thread.id) == []

      # Pending count reflects the quiet tray draft
      assert Proactive.pending_count(thread.id) == 1
    end

    test "deterministically suppresses uncited scout drafts at Stage 3", %{
      workspace: ws,
      thread: thread
    } do
      http_fun = fn url, _headers, _payload, _opts ->
        if String.contains?(url, "decisions") do
          {:ok, 200, Jason.encode!(%{"answers" => %{"actionable" => %{"probability" => 0.85}}})}
        else
          uncited = %{
            "actionable" => true,
            "title" => "Vague idea with no citations",
            "why_now" => "Just thinking aloud",
            "insight_markdown" => "Maybe rewrite everything.",
            "cited_evidence" => []
          }

          {:ok, 200,
           Jason.encode!(%{
             "choices" => [%{"message" => %{"content" => Jason.encode!(uncited)}}]
           })}
        end
      end

      assert {:ok, %{run: run, draft: nil}} =
               Proactive.run_for_thread(thread,
                 workspace: ws,
                 http_fun: http_fun,
                 get_env: fn
                   "OPENROUTER_API_KEY" -> "sk-test"
                   _ -> nil
                 end,
                 enable_tools: false
               )

      assert run.outcome == "suppressed_by_verifier"
      assert run.stage_reached == 3
      assert run.reason =~ "no concrete cited_evidence"
      assert Proactive.list_pending_drafts(thread.id) == []
    end
  end

  describe "Offer-to-Execution handoffs, snooze, and 1-click dismissals" do
    test "executes update_knowledge, discuss_in_thread, and start_new_channel offers cleanly", %{
      workspace: ws,
      thread: thread
    } do
      draft = insert_sample_draft(ws, thread, "Offer Test 1")

      # 1. update_knowledge appends to notes.md
      assert {:ok, %{kind: "update_knowledge", filename: "notes.md", draft: d1}} =
               Proactive.accept_offer(draft, 0)

      assert d1.status == "accepted"
      assert {:ok, notes} = SpecFiles.read_file(thread, "notes.md")
      assert notes =~ "Recommend full jitter up to 60s."

      # 2. discuss_in_thread posts parent Scout card into channel
      draft2 = insert_sample_draft(ws, thread, "Offer Test 2")

      assert {:ok, %{kind: "discuss_in_thread", parent_message: parent_msg, seed_prompt: seed}} =
               Proactive.accept_offer(draft2, 1)

      assert parent_msg.author == "Proactive Scout"
      assert parent_msg.body =~ "Offer Test 2"
      assert seed =~ "full jitter"

      # 3. start_new_channel creates linked Spec thread with seeded docs & source_thread_id
      draft3 = insert_sample_draft(ws, thread, "Offer Test 3")

      assert {:ok, %{kind: "start_new_channel", new_thread: new_thread}} =
               Proactive.accept_offer(draft3, 2)

      assert new_thread.source_thread_id == thread.id
      assert new_thread.thread_type == "spec"
      assert {:ok, new_notes} = SpecFiles.read_file(new_thread, "notes.md")
      assert new_notes =~ "todo.md:3"

      # 4. Dismiss records reason in feedback ledger
      draft4 = insert_sample_draft(ws, thread, "Dismissable Insight")
      assert {:ok, dismissed} = Proactive.dismiss_draft(draft4, "already_done")
      assert dismissed.status == "dismissed"
      assert dismissed.dismiss_reason == "already_done"
      assert Enum.any?(Proactive.list_recent_dismissals(thread.id), &(&1.id == dismissed.id))
    end
  end

  defp offline(http) do
    [
      http_fun: http,
      get_env: fn
        "OPENROUTER_API_KEY" -> "sk-test"
        _ -> nil
      end,
      repo_heads_fun: fn _, _ -> %{} end
    ]
  end

  test "a scheduled dispatch rechecks access, opt-in and archive status", %{
    workspace: ws,
    thread: thread
  } do
    opts = [trigger: "scheduled"] ++ offline(fn _, _, _, _ -> flunk("unexpected model call") end)
    assert {:error, :not_eligible} = Proactive.run_for_thread(thread, opts)
    {:ok, _} = Proactive.set_enabled(thread, true)
    assert thread.id in Proactive.list_enabled_thread_ids()

    changed =
      Keyword.put(opts, :repo_heads_fun, fn _, _ ->
        {:ok, _} = Proactive.set_enabled(thread, false)
        %{}
      end)

    assert {:ok, %{run: %{outcome: "deferred"}}} = Proactive.run_for_thread(thread, changed)
    {:ok, _} = Proactive.set_enabled(thread, true)
    {:ok, _} = Threads.archive_thread(thread)
    assert {:error, :not_eligible} = Proactive.run_for_thread(thread, opts)
    {:ok, _} = Threads.unarchive_thread(Threads.get_thread!(thread.id))

    ws
    |> Ecto.Changeset.change(sync_mode: "linked", cloud_user_id: "other", cloud_role: "editor")
    |> Repo.update!()

    refute thread.id in Proactive.list_enabled_thread_ids()
    assert {:error, :not_eligible} = Proactive.run_for_thread(thread, opts)
  end

  test "a failed check respects cadence without consuming the digest", %{thread: thread} do
    {:ok, _} = Proactive.set_enabled(thread, true)
    now = ~U[2027-01-02 00:00:00Z]
    opts = [trigger: "scheduled", now: now] ++ offline(fn _, _, _, _ -> {:error, :timeout} end)
    assert {:ok, %{run: %{outcome: "error"}}} = Proactive.run_for_thread(thread, opts)
    assert Proactive.get_config(thread.id).last_source_digest == nil

    assert {:error, :not_eligible} =
             Proactive.run_for_thread(thread, Keyword.put(opts, :now, DateTime.add(now, 900)))
  end

  test "a due item wakes the gate once and stays quiet until another change", %{thread: thread} do
    skip =
      offline(fn _, _, _, _ ->
        {:ok, 200, Jason.encode!(%{answers: %{actionable: false}})}
      end)

    for now <- [~U[2026-12-31 00:00:00Z], ~U[2027-01-01 00:00:00Z]] do
      assert {:ok, %{run: %{stage_reached: 1}}} =
               Proactive.run_for_thread(thread, [now: now] ++ skip)
    end

    quiet = offline(fn _, _, _, _ -> flunk("overdue watch was billed twice") end)

    assert {:ok, %{run: %{outcome: "no_change"}}} =
             Proactive.run_for_thread(thread, [now: ~U[2027-01-02 00:00:00Z]] ++ quiet)
  end

  test "only offered tools can execute and the scout cannot act as its own skeptic", %{
    thread: thread
  } do
    options =
      offline(fn url, _, payload, _ ->
        cond do
          String.contains?(url, "decisions") ->
            {:ok, 200, Jason.encode!(%{answers: %{actionable: true}})}

          length(payload["messages"]) == 2 ->
            call = %{
              id: "test",
              type: "function",
              function: %{name: "read_thread_transcript", arguments: "{}"}
            }

            {:ok, 200, Jason.encode!(%{choices: [%{message: %{tool_calls: [call]}}]})}

          true ->
            assert List.last(payload["messages"])["content"] =~ "tool_not_offered"

            candidate = %{
              title: "Independent review",
              why_now: "Due",
              cited_evidence: [%{ref: "todo.md:3"}]
            }

            {:ok, 200,
             Jason.encode!(%{choices: [%{message: %{content: Jason.encode!(candidate)}}]})}
        end
      end)

    opts = [enable_tools: false, skeptic_model: thread.conversation_model] ++ options

    assert {:ok,
            %{
              draft: nil,
              run: %{outcome: "suppressed_by_verifier", skeptic_model: nil, tool_calls_count: 1}
            }} =
             Proactive.run_for_thread(thread, opts)
  end

  test "a malformed candidate cannot advance the digest or create a phantom success", %{
    thread: thread
  } do
    options =
      offline(fn url, _, _, _ ->
        if String.contains?(url, "decisions") do
          {:ok, 200, Jason.encode!(%{answers: %{actionable: true}})}
        else
          invalid = %{title: "   ", why_now: "Due", insight_markdown: %{bad: "shape"}}
          {:ok, 200, Jason.encode!(%{choices: [%{message: %{content: Jason.encode!(invalid)}}]})}
        end
      end)

    assert {:ok, %{draft: nil, run: %{outcome: "error"}}} =
             Proactive.run_for_thread(thread, options)

    assert is_nil(Proactive.get_config(thread.id).last_source_digest)
  end

  test "stale actions cannot repeat a post, undo dismissal or accept a snoozed draft", %{
    workspace: ws,
    thread: thread
  } do
    draft = insert_sample_draft(ws, thread, "Post once")
    assert {:ok, _} = Proactive.accept_offer(draft, 1)
    assert {:error, :unavailable} = Proactive.accept_offer(draft, 1)
    assert {:error, :unavailable} = Proactive.dismiss_draft(draft, "stale")
    assert [_] = Threads.list_messages(thread.id)
    other = insert_sample_draft(ws, thread, "Paused")
    assert {:ok, _} = Proactive.snooze_draft(other, DateTime.add(DateTime.utc_now(), 3600))
    assert {:error, :unavailable} = Proactive.accept_offer(other, 2)
    assert Proactive.get_draft(other.id).status == "snoozed"
  end

  test "a failed knowledge append leaves the offer pending", %{workspace: ws, thread: thread} do
    draft = insert_sample_draft(ws, thread, "Read failure")
    File.mkdir_p!(Path.join(thread.spec_dir, "notes.md"))
    assert {:error, _} = Proactive.accept_offer(draft, 0)
    assert Proactive.get_draft(draft.id).status == "pending"
  end

  defp insert_sample_draft(ws, thread, title) do
    {:ok, draft} =
      %Draft{}
      |> Draft.changeset(%{
        workspace_id: ws.id,
        thread_id: thread.id,
        status: "pending",
        title: title,
        why_now: "Revisit date arrived.",
        insight_markdown: "Switch retries to jittered backoff.",
        cited_evidence: %{
          "items" => [%{"kind" => "file", "ref" => "todo.md:3", "excerpt" => "due"}]
        },
        proposed_offers: %{
          "items" => [
            %{
              "kind" => "update_knowledge",
              "label" => "Update notes.md",
              "target_file" => "notes.md",
              "proposed_content" => "## Jitter\n- Recommend full jitter up to 60s."
            },
            %{
              "kind" => "discuss_in_thread",
              "label" => "Discuss in side thread",
              "seed_prompt" => "Should we enable full jitter?"
            },
            %{
              "kind" => "start_new_channel",
              "label" => "Start jitter Spec",
              "channel_type" => "spec",
              "channel_title" => "Jitter Rollout"
            }
          ]
        }
      })
      |> Repo.insert()

    draft
  end
end
