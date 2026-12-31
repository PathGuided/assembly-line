defmodule FactoryHarnessUi.Wave3RouterConversationRagTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{
    Credentials,
    Epics,
    ModelPreferences,
    Threads,
    Workspaces
  }

  alias FactoryHarnessUi.Runtime.{ConversationRunner, DecisionRouter}
  alias FactoryHarnessUi.Threads.Compaction

  setup do
    tmp = Path.join(System.tmp_dir!(), "pal_wave3_#{System.unique_integer([:positive])}")
    repo = Path.join(tmp, "billing-api")
    File.mkdir_p!(Path.join(repo, "lib"))

    File.write!(
      Path.join([repo, "lib", "stripe.ex"]),
      "defmodule Billing.Stripe do\n  def webhook_secret, do: :whsec\nend\n"
    )

    on_exit(fn -> File.rm_rf(tmp) end)

    creds_file = Path.join(tmp, "creds.json")

    cred_opts = [
      credential_store: {:local_file, creds_file},
      pi_auth_path: nil,
      pi_models_path: nil,
      get_env: fn _ -> nil end
    ]

    {:ok, :local_file} = Credentials.put_key(:openrouter, "sk-or-wave3-4242", cred_opts)

    {:ok, workspace} = Workspaces.create_workspace(%{name: "Wave3 WS", repo_paths: [repo]})

    {:ok, thread} =
      Threads.create_thread(workspace, %{title: "Stripe Webhooks", slug: "stripe-webhooks"})

    {:ok, workspace: workspace, thread: thread, cred_opts: cred_opts, tmp: tmp}
  end

  # mix test --only decision_routing test/factory_harness_ui/wave3_router_conversation_rag_test.exs
  @tag :decision_routing
  test "an explicit thread search keeps tools when the code search score is low", ctx do
    http = fn _, _, payload, _ ->
      assert Enum.any?(payload["tools"], &(&1["function"]["name"] == "search_thread_history"))
      completion("Found the discussion")
    end

    opts =
      Keyword.merge(ctx.cred_opts,
        workspace: ctx.workspace,
        routing_gates: %{enable_tools?: false},
        http_fun: http,
        auto_compact: false
      )

    assert {:ok, _} = ConversationRunner.run_turn(ctx.thread, "/thread-search billing", opts)
  end

  describe "DecisionRouter" do
    test "deterministically routes @model summons and /create-spec directives without calling LLM",
         %{
           workspace: workspace,
           thread: thread
         } do
      {:ok, _} = ModelPreferences.star("anthropic/claude-opus-4.7")

      assert {:summon_model, %{model: "anthropic/claude-opus-4.7", alias: "opus"}} =
               DecisionRouter.route(thread, "@opus what do you think of idempotency keys?", nil,
                 workspace: workspace
               )

      assert {:propose_action, %{kind: "create_spec", repo_alias: "billing-api"}} =
               DecisionRouter.route(thread, "/create-spec @billing-api retry backoff policy", nil,
                 workspace: workspace
               )
    end

    test "classifies stay_quiet for teammate discussion and propose_action for natural-language spec ask",
         %{
           workspace: workspace,
           thread: thread,
           cred_opts: cred_opts
         } do
      quiet_http = fn url, _headers, payload, _opts ->
        assert url == "https://openrouter.ai/api/v1/decisions"
        assert payload["model"] == "liquid/d1.3"
        assert payload["state"]["latest_message"] =~ "Hey Alex"

        {:ok, 200,
         %{
           "answers" => %{
             "stay_quiet" => %{"type" => "noul", "noul" => 0.95},
             "propose_action" => %{"type" => "noul", "noul" => 0.04},
             "run_planner" => %{"type" => "noul", "noul" => 0.02},
             "action_kind" => %{"type" => "choice", "choice" => "none", "confidence" => 0.98}
           }
         }}
      end

      assert {:stay_quiet, %{reason: "Not addressed to AI"}} =
               DecisionRouter.route(
                 thread,
                 "Hey Alex, can you check my PR after lunch?",
                 nil,
                 Keyword.merge(cred_opts, workspace: workspace, http_fun: quiet_http)
               )

      proposal_http = fn url, _headers, payload, _opts ->
        assert url == "https://openrouter.ai/api/v1/decisions"
        assert payload["model"] == "liquid/d1.3"

        {:ok, 200,
         %{
           "answers" => %{
             "stay_quiet" => %{"type" => "noul", "noul" => 0.02},
             "propose_action" => %{"type" => "noul", "noul" => 0.93},
             "run_planner" => %{"type" => "noul", "noul" => 0.15},
             "action_kind" => %{
               "type" => "choice",
               "choice" => "create_spec",
               "probabilities" => %{
                 "none" => 0.02,
                 "create_spec" => 0.94,
                 "create_design" => 0.01,
                 "create_epic" => 0.01,
                 "edit_todo" => 0.01,
                 "edit_containerfile" => 0.01
               },
               "confidence" => 0.94
             }
           }
         }}
      end

      assert {:propose_action, %{kind: "create_spec", title: "webhook idempotency ledger for billing-api"}} =
               DecisionRouter.route(
                 thread,
                 "Create a spec about webhook idempotency ledger for billing-api",
                 nil,
                 Keyword.merge(cred_opts, workspace: workspace, http_fun: proposal_http)
               )
    end

    # mix test --only workspace_edits test/factory_harness_ui/wave3_router_conversation_rag_test.exs
    @tag :workspace_edits
    test "the classifier accepts a workspace document action with its edit instructions", ctx do
      http = fn _, _, _, _ ->
        completion(
          ~s({"disposition":"propose_action","action":{"kind":"edit_todo","title":"Billing","summary":"Add billing tests"}})
        )
      end

      # Generative chat-JSON fallback remains supported when a chat model is chosen for Decision
      assert {:propose_action, %{kind: "edit_todo", summary: "Add billing tests"}} =
               DecisionRouter.route(
                 ctx.thread,
                 "Track billing tests in our checklist",
                 nil,
                 Keyword.merge(ctx.cred_opts,
                   workspace: ctx.workspace,
                   model: "tencent/hy4.1-flash",
                   http_fun: http
                 )
               )
    end

    # mix test --only workspace_edits test/factory_harness_ui/wave3_router_conversation_rag_test.exs
    @tag :workspace_edits
    test "a dismissal during generation wins before the document card is claimed", ctx do
      {:ok, card} =
        Threads.create_message(ctx.thread, %{
          role: "system",
          author: "Decision Router",
          kind: "action_proposal",
          body: "Edit Containerfile",
          metadata: %{
            "kind" => "edit_containerfile",
            "title" => "Install jq",
            "proposal_status" => "pending"
          }
        })

      workspace = %{ctx.workspace | default_conversation: "openai/gpt-4o-mini"}
      dir = FactoryHarnessUi.WorkspaceDocs.workspace_dir(workspace)
      on_exit(fn -> File.rm_rf(dir) end)
      {:ok, _} = FactoryHarnessUi.WorkspaceDocs.write_containerfile(workspace, "FROM scratch\n")

      previous = Application.fetch_env!(:factory_harness_ui, :credential_store)

      Application.put_env(
        :factory_harness_ui,
        :credential_store,
        ctx.cred_opts[:credential_store]
      )

      on_exit(fn -> Application.put_env(:factory_harness_ui, :credential_store, previous) end)

      stub_chat(ctx, fn _, _, _, _ ->
        refute FactoryHarnessUi.Repo.in_transaction?()
        {:ok, _} = Threads.Proposal.dismiss(ctx.thread, card.id)
        completion("FROM alpine")
      end)

      assert {:error, :invalid_proposal} =
               Threads.Proposal.accept(ctx.thread, card.id, workspace, %{})

      [updated] = Threads.list_messages(ctx.thread.id)
      assert updated.metadata["proposal_status"] == "dismissed"
    end
  end

  describe "Compaction, Lightweight Thread RAG, and ConversationRunner" do
    test "compacts older turns, invalidates on edit, recalls via RAG, and folds @opus opinions into context",
         %{
           workspace: workspace,
           thread: thread,
           cred_opts: cred_opts
         } do
      {:ok, ref_thread} =
        Threads.create_thread(workspace, %{title: "Auth Design", slug: "auth-design"})

      {:ok, _} =
        Threads.create_message(ref_thread, %{
          role: "user",
          author: "You",
          kind: "chat",
          body: "We chose Ed25519 signing keys."
        })

      # Create 6 older messages so compaction runs with recent_window: 2
      msgs =
        for i <- 1..6 do
          body =
            if i == 1,
              do:
                "Decision: store Stripe webhook_id in a unique index called stripe_events_uidx.",
              else: "Routine status check number #{i}."

          {:ok, m} =
            Threads.create_message(thread, %{
              role: "user",
              author: "You",
              kind: "chat",
              body: body
            })

          m
        end

      {:ok, comp} = Compaction.compact(thread, workspace: workspace, recent_window: 2)
      assert comp.compacted_message_count == 4
      assert comp.stale == false

      # Editing a message inside the compacted window marks compaction stale
      {:ok, _} =
        Threads.edit_message(
          hd(msgs),
          "Decision: store Stripe webhook_id in stripe_events_uidx (updated)."
        )

      assert Compaction.get_for_thread(thread.id).stale == true

      # ConversationRunner executes a Tier 1 read_repo_file tool call + RAG recall + #auth-design ref + @opus summon
      agent = Agent.start_link(fn -> 0 end) |> elem(1)

      http_fun = fn _url, _headers, payload, _opts ->
        step = Agent.get_and_update(agent, fn n -> {n, n + 1} end)
        sys_msg = hd(payload["messages"])["content"]
        assert sys_msg =~ "Compacted Earlier Thread Summary"
        assert sys_msg =~ "stripe_events_uidx"
        assert sys_msg =~ "Ed25519 signing keys"

        if step == 0 do
          {:ok, 200,
           %{
             "choices" => [
               %{
                 "message" => %{
                   "content" => "",
                   "tool_calls" => [
                     %{
                       "id" => "call_1",
                       "type" => "function",
                       "function" => %{
                         "name" => "read_repo_file",
                         "arguments" =>
                           Jason.encode!(%{"repo" => "billing-api", "path" => "lib/stripe.ex"})
                       }
                     }
                   ]
                 }
               }
             ]
           }}
        else
          # Verify tool output reached the second turn
          assert Enum.any?(payload["messages"], fn m ->
                   m["role"] == "tool" and String.contains?(m["content"], "webhook_secret")
                 end)

          {:ok, 200,
           %{
             "choices" => [
               %{
                 "message" => %{
                   "content" =>
                     "Confirmed `webhook_secret/0` exists in `lib/stripe.ex` and aligns with `stripe_events_uidx`."
                 }
               }
             ]
           }}
        end
      end

      {:ok, reply_msg} =
        ConversationRunner.run_turn(
          thread,
          "@opus check stripe_events_uidx and #auth-design against lib/stripe.ex",
          Keyword.merge(cred_opts,
            workspace: workspace,
            model: "anthropic/claude-opus-4.7",
            summoned_alias: "opus",
            recent_window: 2,
            auto_compact: false,
            http_fun: http_fun
          )
        )

      assert reply_msg.author =~ "@opus"
      assert reply_msg.metadata["summoned_alias"] == "opus"
      assert "read_repo_file" in reply_msg.metadata["tools_used"]

      assert Enum.any?(
               reply_msg.metadata["recalled_sources"],
               &String.contains?(&1, "auth-design")
             )
    end
  end

  describe "Interactive Action Proposal cards in LiveView" do
    test "accepting an in-channel action proposal creates a linked spec thread and updates the card",
         %{
           conn: conn,
           workspace: workspace,
           thread: thread
         } do
      {:ok, proposal_msg} =
        Threads.create_message(thread, %{
          role: "system",
          author: "Decision Router",
          kind: "action_proposal",
          body: "Create spec thread",
          metadata: %{
            "kind" => "create_spec",
            "title" => "Webhook idempotency ledger",
            "repo_alias" => "billing-api",
            "summary" => "Store processed Stripe event IDs safely.",
            "proposal_status" => "pending"
          }
        })

      {:ok, view, _} = live(conn, ~p"/workspaces/#{workspace.id}/threads/#{thread.id}")

      for action <- ~w(accept_action_proposal accept_action_proposal dismiss_action_proposal) do
        render_click(view, action, %{"id" => to_string(proposal_msg.id)})
      end

      [card] = Threads.list_messages(thread.id)
      assert card.metadata["proposal_status"] == "accepted"
      [child] = Enum.reject(Threads.list_threads(workspace.id), &(&1.id == thread.id))
      assert child.source_thread_id == thread.id
      assert card.metadata["created_thread_id"] == child.id
    end
  end

  # mix test --only chat_routing test/factory_harness_ui/wave3_router_conversation_rag_test.exs
  @tag :chat_routing
  test "chat classifies notes, replies on demand and proposes natural-language actions", ctx do
    stub_chat(ctx, fn url, _, payload, _ ->
      if url == "https://openrouter.ai/api/v1/decisions" do
        body = payload["state"]["latest_message"]

        cond do
          body =~ "Please draft" ->
            {:ok, 200,
             %{
               "answers" => %{
                 "stay_quiet" => %{"type" => "noul", "noul" => 0.03},
                 "propose_action" => %{"type" => "noul", "noul" => 0.92},
                 "run_planner" => %{"type" => "noul", "noul" => 0.1},
                 "action_kind" => %{"type" => "choice", "choice" => "create_spec", "confidence" => 0.94}
               }
             }}

          body =~ "FYI" ->
            {:ok, 200,
             %{
               "answers" => %{
                 "stay_quiet" => %{"type" => "noul", "noul" => 0.94},
                 "propose_action" => %{"type" => "noul", "noul" => 0.02},
                 "run_planner" => %{"type" => "noul", "noul" => 0.01},
                 "action_kind" => %{"type" => "choice", "choice" => "none", "confidence" => 0.99}
               }
             }}

          true ->
            {:ok, 200,
             %{
               "answers" => %{
                 "stay_quiet" => %{"type" => "noul", "noul" => 0.05},
                 "propose_action" => %{"type" => "noul", "noul" => 0.05},
                 "run_planner" => %{"type" => "noul", "noul" => 0.05},
                 "action_kind" => %{"type" => "choice", "choice" => "none", "confidence" => 0.95}
               }
             }}
        end
      else
        completion("A conversation reply")
      end
    end)

    {:ok, view, _} = live(ctx.conn, ~p"/workspaces/#{ctx.workspace.id}/threads/#{ctx.thread.id}")
    submit(view, "FYI, back in an hour")
    [note] = Threads.list_messages(ctx.thread.id)
    assert note.metadata["router_disposition"] == "stay_quiet"
    render_click(view, "ask_ai_reply", %{"id" => to_string(note.id)})
    render_async(view)
    submit(view, "Please draft a billing spec")
    submit(view, "How would this work?")
    [_, reply, _, card, _, second] = Threads.list_messages(ctx.thread.id)
    assert reply.metadata["conversation_reply"]
    assert second.metadata["conversation_reply"]
    assert card.kind == "action_proposal"
    assert card.metadata["kind"] == "create_spec"
  end

  # mix test --only chat_epic test/factory_harness_ui/wave3_router_conversation_rag_test.exs
  @tag :chat_epic
  test "customized epics stay linked to the source and close the proposal", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/workspaces/#{ctx.workspace.id}/threads/#{ctx.thread.id}")
    submit(view, "/create-epic Billing")
    [_, card] = Threads.list_messages(ctx.thread.id)
    render_click(view, "customize_action_proposal", %{"id" => to_string(card.id)})
    view |> form("#new-epic-form", epic: %{title: "Subscriptions"}) |> render_submit()
    [epic] = Epics.list_epics(ctx.workspace.id)
    assert epic.title == "Subscriptions"
    assert epic.source_thread_id == ctx.thread.id
    [_, updated] = Threads.list_messages(ctx.thread.id)
    assert updated.metadata["proposal_status"] == "accepted"
    assert updated.metadata["created_epic_slug"] == epic.slug
  end

  # mix test --only chat_history test/factory_harness_ui/wave3_router_conversation_rag_test.exs
  @tag :chat_history
  test "compaction folds later chunks into earlier ones and discards results racing a deletion",
       ctx do
    first = post_chat(ctx.thread, "First decision " <> String.duplicate("a", 28_100))
    post_chat(ctx.thread, "Second decision")
    post_chat(ctx.thread, "Recent")

    opts =
      Keyword.merge(ctx.cred_opts,
        workspace: ctx.workspace,
        recent_window: 1,
        http_fun: fn _, _, payload, _ ->
          text = List.last(payload["messages"])["content"]

          if text =~ "First decision" do
            completion("Early summary")
          else
            assert text =~ "Early summary"
            assert text =~ "Second decision"
            completion("Combined summary")
          end
        end
      )

    assert {:ok, %{summary_markdown: "Combined summary"}} = Compaction.compact(ctx.thread, opts)
    post_chat(ctx.thread, "New")

    race = fn _, _, _, _ ->
      {:ok, _} = Threads.soft_delete_message(first)
      completion("Obsolete summary")
    end

    assert {:error, :history_changed} =
             Compaction.compact(ctx.thread, Keyword.put(opts, :http_fun, race))

    context = Compaction.assemble_context(ctx.thread, "decision", %{}, recent_window: 1)
    refute context.summary_markdown =~ "Combined summary"
    refute context.summary_markdown =~ "First decision"
    assert context.summary_markdown =~ "Second decision"
    {:ok, other} = Threads.create_thread(ctx.workspace, %{title: "Other"})
    refs = %{thread_mentions: [%{thread_id: ctx.thread.id}]}
    [ref] = Compaction.assemble_context(other, "", refs).referenced_threads
    refute ref.summary =~ "Combined summary"
    refute ref.summary =~ "First decision"
  end

  # mix test --only chat_policy test/factory_harness_ui/wave3_router_conversation_rag_test.exs
  @tag :chat_policy
  test "linked restrictions prevent sending chat, classification or summary requests", ctx do
    post_chat(ctx.thread, "First")
    post_chat(ctx.thread, "Second")

    ctx.workspace
    |> Ecto.Changeset.change(sync_mode: "linked", org_policy: %{"us_only" => true})
    |> FactoryHarnessUi.Repo.update!()

    opts =
      Keyword.merge(ctx.cred_opts,
        workspace: ctx.workspace,
        recent_window: 1,
        http_fun: fn _, _, _, _ -> flunk("Restricted workspace made a request") end
      )

    assert {:error, :workspace_model_policy} =
             DecisionRouter.route(ctx.thread, "Hello", nil, opts)

    assert {:error, :workspace_model_policy} =
             ConversationRunner.run_turn(ctx.thread, "Hello", opts)

    assert {:ok, %{model_used: "deterministic"}} = Compaction.compact(ctx.thread, opts)

    opts = Keyword.merge(opts, model: "openai/gpt-4o-mini", state_dir: ctx.tmp)

    assert {:ok, %{model: "deterministic"}} =
             FactoryHarnessUi.WorkspaceDocs.ai_edit_todo(ctx.workspace, "Add task", opts)

    assert {:ok, %{model: "deterministic"}} =
             FactoryHarnessUi.ContainerGenerator.refine(ctx.workspace, "Add tools", opts)

    assert {:error, :read_only} =
             FactoryHarnessUi.ContainerGenerator.generate(ctx.workspace, opts)
  end

  # mix test --only chat_gateway test/factory_harness_ui/wave3_router_conversation_rag_test.exs
  @tag :chat_gateway
  test "a tool result returns to the configured OpenCode Go endpoint", ctx do
    {:ok, _} = Credentials.put_key(:opencode_go, "fixture-go-1234", ctx.cred_opts)

    http = fn url, _, payload, _ ->
      assert url == "https://opencode.ai/inference/go/openai/v1/chat/completions"
      assert payload["model"] == "hy4-flash"

      if List.last(payload["messages"])["role"] == "tool" do
        completion("Read completed")
      else
        call = %{
          "id" => "call",
          "type" => "function",
          "function" => %{"name" => "list_repo_files", "arguments" => "{}"}
        }

        {:ok, 200, %{"choices" => [%{"message" => %{"tool_calls" => [call]}}]}}
      end
    end

    opts =
      Keyword.merge(ctx.cred_opts,
        workspace: ctx.workspace,
        model: "opencode-go/hy4-flash",
        http_fun: http
      )

    assert {:ok, %{body: "Read completed"}} =
             ConversationRunner.run_turn(ctx.thread, "List files", opts)
  end

  defp post_chat(thread, body) do
    {:ok, message} = Threads.create_message(thread, %{role: "user", author: "You", body: body})
    message
  end

  defp submit(view, body) do
    render_submit(view, "send_message", %{"composer" => %{"body" => body}})
    render_async(view)
  end

  defp completion(text), do: {:ok, 200, %{"choices" => [%{"message" => %{"content" => text}}]}}

  defp stub_chat(ctx, http) do
    for {key, value} <- [credentials_opts: ctx.cred_opts, utility_http_fun: http] do
      old = Application.fetch_env(:factory_harness_ui, key)
      Application.put_env(:factory_harness_ui, key, value)

      on_exit(fn ->
        case old do
          {:ok, previous} -> Application.put_env(:factory_harness_ui, key, previous)
          :error -> Application.delete_env(:factory_harness_ui, key)
        end
      end)
    end
  end
end
