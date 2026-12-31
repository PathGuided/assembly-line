defmodule FactoryHarnessUi.Wave3RouterConversationRagTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{
    Credentials,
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
    File.write!(Path.join([repo, "lib", "stripe.ex"]), "defmodule Billing.Stripe do\n  def webhook_secret, do: :whsec\nend\n")
    on_exit(fn -> File.rm_rf(tmp) end)

    creds_file = Path.join(tmp, "creds.json")
    cred_opts = [credential_store: {:local_file, creds_file}, pi_auth_path: nil, pi_models_path: nil, get_env: fn _ -> nil end]
    {:ok, :local_file} = Credentials.put_key(:openrouter, "sk-or-wave3-4242", cred_opts)

    {:ok, workspace} = Workspaces.create_workspace(%{name: "Wave3 WS", repo_paths: [repo]})
    {:ok, thread} = Threads.create_thread(workspace, %{title: "Stripe Webhooks", slug: "stripe-webhooks"})
    {:ok, workspace: workspace, thread: thread, cred_opts: cred_opts, tmp: tmp}
  end

  describe "DecisionRouter" do
    test "deterministically routes @model summons and /create-spec directives without calling LLM", %{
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

    test "classifies stay_quiet for teammate discussion and propose_action for natural-language spec ask", %{
      workspace: workspace,
      thread: thread,
      cred_opts: cred_opts
    } do
      quiet_http = fn _url, _headers, _payload, _opts ->
        {:ok, 200,
         %{
           "choices" => [
             %{
               "message" => %{
                 "content" => Jason.encode!(%{"disposition" => "stay_quiet", "confidence" => 0.95, "reason" => "Human teammate handoff"})
               }
             }
           ]
         }}
      end

      assert {:stay_quiet, %{reason: "Human teammate handoff"}} =
               DecisionRouter.route(
                 thread,
                 "Hey Alex, can you check my PR after lunch?",
                 nil,
                 Keyword.merge(cred_opts, workspace: workspace, http_fun: quiet_http)
               )

      proposal_http = fn _url, _headers, _payload, _opts ->
        {:ok, 200,
         %{
           "choices" => [
             %{
               "message" => %{
                 "content" =>
                   Jason.encode!(%{
                     "disposition" => "propose_action",
                     "confidence" => 0.93,
                     "reason" => "User requested a spec",
                     "action" => %{
                       "kind" => "create_spec",
                       "title" => "Webhook idempotency ledger",
                       "repo_alias" => "billing-api",
                       "summary" => "Store processed Stripe event IDs in SQLite."
                     }
                   })
               }
             }
           ]
         }}
      end

      assert {:propose_action, %{kind: "create_spec", title: "Webhook idempotency ledger"}} =
               DecisionRouter.route(
                 thread,
                 "Create a spec about webhook idempotency ledger for billing-api",
                 nil,
                 Keyword.merge(cred_opts, workspace: workspace, http_fun: proposal_http)
               )
    end
  end

  describe "Compaction, Lightweight Thread RAG, and ConversationRunner" do
    test "compacts older turns, invalidates on edit, recalls via RAG, and folds @opus opinions into context", %{
      workspace: workspace,
      thread: thread,
      cred_opts: cred_opts
    } do
      {:ok, ref_thread} = Threads.create_thread(workspace, %{title: "Auth Design", slug: "auth-design"})
      {:ok, _} = Threads.create_message(ref_thread, %{role: "user", author: "You", kind: "chat", body: "We chose Ed25519 signing keys."})

      # Create 6 older messages so compaction runs with recent_window: 2
      msgs =
        for i <- 1..6 do
          body =
            if i == 1,
              do: "Decision: store Stripe webhook_id in a unique index called stripe_events_uidx.",
              else: "Routine status check number #{i}."

          {:ok, m} = Threads.create_message(thread, %{role: "user", author: "You", kind: "chat", body: body})
          m
        end

      {:ok, comp} = Compaction.compact(thread, workspace: workspace, recent_window: 2)
      assert comp.compacted_message_count == 4
      assert comp.stale == false

      # Editing a message inside the compacted window marks compaction stale
      {:ok, _} = Threads.edit_message(hd(msgs), "Decision: store Stripe webhook_id in stripe_events_uidx (updated).")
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
                         "arguments" => Jason.encode!(%{"repo" => "billing-api", "path" => "lib/stripe.ex"})
                       }
                     }
                   ]
                 }
               }
             ]
           }}
        else
          # Verify tool output reached the second turn
          assert Enum.any?(payload["messages"], fn m -> m["role"] == "tool" and String.contains?(m["content"], "webhook_secret") end)

          {:ok, 200,
           %{
             "choices" => [
               %{
                 "message" => %{
                   "content" => "Confirmed `webhook_secret/0` exists in `lib/stripe.ex` and aligns with `stripe_events_uidx`."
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
      assert Enum.any?(reply_msg.metadata["recalled_sources"], &String.contains?(&1, "auth-design"))
    end
  end

  describe "Interactive Action Proposal cards in LiveView" do
    test "accepting an in-channel action proposal creates a linked spec thread and updates the card", %{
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

      {:ok, view, html} = live(conn, ~p"/workspaces/#{workspace.id}/threads/#{thread.id}")
      assert html =~ "Webhook idempotency ledger"
      assert html =~ "Create spec thread"

      view |> element("#action-proposal-#{proposal_msg.id} button", "Create spec thread") |> render_click()

      updated_html = render(view)
      assert updated_html =~ "Created"
      assert updated_html =~ "Open #webhook-idempotency-ledger"
    end
  end
end
