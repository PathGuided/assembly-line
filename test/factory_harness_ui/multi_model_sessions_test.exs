defmodule FactoryHarnessUi.MultiModelSessionsTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{
    Repo,
    Threads,
    Toolbox,
    WorkspaceDocs,
    Workspaces
  }

  alias FactoryHarnessUi.Runtime.{
    CliChatRunner,
    ConversationRunner,
    DecisionRouter,
    PlannerStream,
    ThreadContext
  }

  alias FactoryHarnessUi.Threads.{Message, ModelThreadSession, Transcript}

  setup do
    tmp =
      Path.join(
        System.tmp_dir!(),
        "fhui_multi_model_test_#{System.unique_integer([:positive])}"
      )

    repo = Path.join(tmp, "repo")
    state_dir = Path.join(tmp, "state")
    File.mkdir_p!(repo)
    File.mkdir_p!(state_dir)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Helios", repo_paths: [repo]})

    {:ok, thread} =
      Threads.create_thread(ws, %{
        title: "Webhook Retries",
        thread_type: "spec",
        repo_path: repo
      })

    on_exit(fn ->
      File.rm_rf(WorkspaceDocs.workspace_dir(ws))
      File.rm_rf(tmp)
    end)

    {:ok, workspace: ws, thread: thread, state_dir: state_dir}
  end

  defp chat(thread, body) do
    {:ok, message} =
      Threads.create_message(thread, %{role: "user", author: "Alice", kind: "chat", body: body})

    message
  end

  defp turn(thread, state_dir, trigger, during) do
    CliChatRunner.run_turn(thread, "claude", trigger.body,
      state_dir: state_dir,
      trigger_message_id: trigger.id,
      cli_cmd_fun: fn _, _, _ ->
        during.()

        {Jason.encode!(%{type: "result", session_id: "test-session", result: "own answer"}) <>
           "\n", 0}
      end
    )
  end

  test "a warm delta includes a teammate arriving mid-turn without echoing the model", %{
    thread: thread,
    state_dir: dir
  } do
    first = chat(thread, "first question")
    assert {:ok, _} = turn(thread, dir, first, fn -> chat(thread, "while busy") end)
    next = chat(thread, "second question")

    assert {:resume, "test-session", prompt, _} =
             ThreadContext.build_for_cli(thread, "claude", next.body,
               state_dir: dir,
               trigger_message_id: next.id
             )

    assert prompt =~ "while busy"
    refute prompt =~ "own answer"
  end

  test "overlapping triggers do not replay earlier replies or hide edits to them", %{
    thread: thread,
    state_dir: dir
  } do
    first = chat(thread, "one")
    second = chat(thread, "two")
    assert {:ok, reply} = turn(thread, dir, first, fn -> :ok end)
    assert {:ok, _} = turn(thread, dir, second, fn -> :ok end)
    third = chat(thread, "three")

    assert {:resume, _, prompt, meta} =
             ThreadContext.build_for_cli(thread, "claude", third.body,
               state_dir: dir,
               trigger_message_id: third.id
             )

    refute prompt =~ "own answer"
    ModelThreadSession.cancel_turn(thread.id, meta.turn_token)
    assert {:ok, _} = Threads.update_message(reply, %{body: "edited"})
    refute ModelThreadSession.get(thread.id, nil, "claude").external_session_id
  end

  test "a queued stale prompt is not sent after its trigger changes", %{
    thread: thread,
    state_dir: dir
  } do
    msg = chat(thread, "initial")
    assert {:ok, _} = Threads.edit_message(msg, "corrected")
    assert {:error, :unavailable} = turn(thread, dir, msg, fn -> flunk("provider was called") end)
  end

  test "empty scoped HTTP history never imports unrelated fallback messages", %{thread: thread} do
    parent = chat(thread, "removed")
    assert {:ok, _} = Threads.soft_delete_message(parent)
    msg = chat(thread, "unrelated")
    context = %{compaction: nil, recent_messages: [%{id: msg.id, role: "user", body: msg.body}]}

    assert {:messages, [_, last], _} =
             ThreadContext.build_for_http(thread, "test-model", "system", "ask", context,
               scope_parent_id: parent.id,
               trigger_message_id: msg.id
             )

    assert last["content"] == "[User] ask"
  end

  test "CLI prompts include attachments from the triggering message", %{
    thread: thread,
    workspace: ws,
    state_dir: dir
  } do
    for expected <- [:fresh, :resume] do
      msg = chat(thread, "inspect")

      {:ok, att} =
        FactoryHarnessUi.ChatAttachments.store_bytes(ws, thread, "notes.md", "body",
          state_dir: dir,
          message_id: msg.id
        )

      {:ok, _} =
        FactoryHarnessUi.ChatAttachments.save_vision_summary(att, "new information", "test")

      assert {:ok, _} =
               CliChatRunner.run_turn(thread, "claude", msg.body,
                 state_dir: dir,
                 trigger_message_id: msg.id,
                 cli_cmd_fun: fn _, args, opts ->
                   assert opts[:mode] == expected
                   assert List.last(args) =~ "notes.md — Vision summary: new information"

                   {Jason.encode!(%{type: "result", session_id: "test-session", result: "answer"}) <>
                      "\n", 0}
                 end
               )
    end
  end

  test "a late result cannot reverse a session reset or an edit", %{
    thread: thread,
    state_dir: dir
  } do
    first = chat(thread, "first question")

    assert {:ok, _} =
             turn(thread, dir, first, fn -> ModelThreadSession.reset_thread(thread.id) end)

    refute ModelThreadSession.get(thread.id, nil, "claude")
    next = chat(thread, "before")

    assert {:ok, _} =
             turn(thread, dir, next, fn ->
               assert {:ok, _} = Threads.edit_message(next, "after")
             end)

    refute ModelThreadSession.get(thread.id, nil, "claude").external_session_id
  end

  test "a timeout does not spend another request or discard the existing session", %{
    thread: thread,
    state_dir: dir
  } do
    first = chat(thread, "first question")
    assert {:ok, _} = turn(thread, dir, first, fn -> :ok end)
    next = chat(thread, "second question")

    assert {:error, :timeout} =
             CliChatRunner.run_turn(thread, "claude", next.body,
               state_dir: dir,
               trigger_message_id: next.id,
               cli_cmd_fun: fn _, _, opts ->
                 send(self(), opts[:mode])
                 {:error, :timeout}
               end
             )

    assert_received :resume
    refute_received :fresh
    session = ModelThreadSession.get(thread.id, nil, "claude")
    assert session.external_session_id == "test-session"
    refute session.turn_token
  end

  test "Pi resumes the selected file and rotates it after a reset", %{
    thread: thread,
    state_dir: dir
  } do
    cmd = fn "pi", args, _ ->
      send(self(), {:path, Enum.at(args, Enum.find_index(args, &(&1 == "--session")) + 1)})
      session = Jason.encode!(%{type: "session", session_id: "native-id"})

      reply =
        Jason.encode!(%{
          type: "agent_end",
          messages: [%{role: "assistant", content: [%{type: "text", text: "reply"}]}]
        })

      {session <> "\n" <> reply <> "\n", 0}
    end

    run = fn ->
      msg = chat(thread, "hello")

      assert {:ok, _} =
               CliChatRunner.run_turn(thread, "pi", msg.body,
                 state_dir: dir,
                 trigger_message_id: msg.id,
                 cli_cmd_fun: cmd
               )

      assert_received {:path, path}
      path
    end

    path = run.()
    assert String.ends_with?(path, ".jsonl")
    assert run.() == path
    ModelThreadSession.reset_thread(thread.id)
    refute run.() == path
  end

  test "resume keeps exec-only options before the subcommand", %{thread: thread} do
    args =
      CliChatRunner.build_cli_args(
        thread,
        %{harness: "codex", model: nil},
        :resume,
        "session",
        "hello"
      )

    {exec, ["resume" | resume]} = Enum.split_while(args, &(&1 != "resume"))
    assert "--sandbox" in exec and "read-only" in exec and "--color" in exec
    assert "session" in resume and "--json" in resume
  end

  test "later replies stay out of both transcript readers during fan-out", %{
    thread: thread,
    state_dir: dir
  } do
    trigger = chat(thread, "original")
    later = chat(thread, "peer reply")
    {:ok, snapshot} = Transcript.sync(thread, trigger_message_id: trigger.id, state_dir: dir)
    {:ok, _} = Transcript.sync(thread, state_dir: dir)
    assert File.read!(snapshot.path) =~ "original"
    refute File.read!(snapshot.path) =~ "peer reply"
    ctx = %{thread: thread, trigger_message_id: trigger.id}

    assert {:ok, range} =
             Toolbox.execute_read_tool("read_thread_transcript", %{"to_id" => later.id}, ctx)

    assert range.last_id == trigger.id
  end

  test "mentions preserve qualified names and stop before punctuation", %{
    thread: thread,
    workspace: ws
  } do
    assert {:summon_models, %{models: models}} =
             DecisionRouter.route(thread, "Ask @claude. @codex: check @pi:openai/gpt-4.1.", nil,
               workspace: ws
             )

    assert Enum.map(models, & &1.resolved_key) == ["claude", "codex", "pi:openai/gpt-4.1"]
  end

  describe "messages.local_seq, ModelThreadSession, and edit/delete invalidation" do
    test "assigns monotonic local_seq even for out-of-order timestamps and invalidates sessions on edit",
         %{thread: thread} do
      {:ok, m1} =
        Threads.create_message(thread, %{
          role: "user",
          author: "Alice",
          kind: "chat",
          body: "First"
        })

      {:ok, m2} =
        Threads.create_message(thread, %{
          role: "user",
          author: "Bob",
          kind: "chat",
          body: "Second"
        })

      # Simulate a late-arriving synced message whose inserted_at is older than m1
      past = DateTime.add(DateTime.utc_now(), -3600, :second) |> DateTime.truncate(:second)

      {:ok, late} =
        %Message{
          thread_id: thread.id,
          role: "user",
          author: "Carol",
          kind: "chat",
          body: "Late sync"
        }
        |> Ecto.Changeset.change(inserted_at: past, updated_at: past)
        |> Repo.insert()

      m1 = Repo.get!(Message, m1.id)
      m2 = Repo.get!(Message, m2.id)
      late = Repo.get!(Message, late.id)

      assert is_integer(m1.local_seq)
      assert m2.local_seq > m1.local_seq
      assert late.local_seq > m2.local_seq

      # Record a warm session that saw up through m2
      {:ok, sess} =
        ModelThreadSession.upsert(thread.id, nil, "claude", %{
          harness: "claude",
          external_session_id: "ses_claude_123",
          last_seen_local_seq: m2.local_seq,
          last_seen_message_id: m2.id
        })

      assert sess.external_session_id == "ses_claude_123"

      # Editing m1 invalidates any session whose last_seen_local_seq >= m1.local_seq
      assert {:ok, _} = Threads.edit_message(m1, "First (edited)")
      reloaded = ModelThreadSession.get(thread.id, nil, "claude")
      assert reloaded.external_session_id == nil
      assert reloaded.last_seen_local_seq == 0
    end
  end

  describe "canonical Transcript and read_thread_transcript tool" do
    test "materializes read-only transcript outside repos and serves bounded ranges", %{
      workspace: ws,
      thread: thread,
      state_dir: state_dir
    } do
      {:ok, m1} =
        Threads.create_message(thread, %{
          role: "user",
          author: "Alice",
          kind: "chat",
          body: "Should we use Postgres advisory locks?"
        })

      {:ok, m2} =
        Threads.create_message(thread, %{
          role: "planner",
          author: "@codex · Codex",
          kind: "chat",
          body: "Advisory locks avoid deadlocks on webhook retries."
        })

      assert {:ok, info} = Transcript.sync(thread, state_dir: state_dir)
      assert String.starts_with?(info.path, Path.join(state_dir, "transcripts"))
      assert info.message_count == 2
      assert File.read!(info.path) =~ "[Alice]"
      assert File.read!(info.path) =~ "[@codex · Codex]"

      assert {:ok, range} =
               Toolbox.execute_read_tool(
                 "read_thread_transcript",
                 %{"from_id" => m1.id, "to_id" => m2.id},
                 %{workspace: ws, thread: thread}
               )

      assert range.returned_count == 2
      assert range.transcript =~ "Postgres advisory locks"
      assert range.transcript =~ "Advisory locks avoid deadlocks"
    end
  end

  describe "multi-model tagging and DecisionRouter fan-out" do
    test "parses mixed CLI and HTTP @mentions, deduplicates, and caps fan-out at 4", %{
      workspace: ws,
      thread: thread
    } do
      # Single local CLI mention
      assert {:summon_model, %{model: "claude", alias: "claude", harness: "claude"}} =
               DecisionRouter.route(thread, "@claude check this migration", nil, workspace: ws)

      # Multiple mixed CLI + HTTP mentions capped at 4
      body = "@claude @codex @agy @opus @deepseek @claude critique this schema"

      assert {:summon_models, %{models: models}} =
               DecisionRouter.route(thread, body, nil, workspace: ws)

      assert length(models) == 4
      assert Enum.map(models, & &1.alias) == ["claude", "codex", "agy", "opus"]
      assert Enum.map(models, & &1.harness) == ["claude", "codex", "agy", "http"]
    end
  end

  describe "PlannerStream session ID extraction" do
    test "captures native session identifiers across claude, codex, agy, and pi" do
      {claude_s, _} =
        PlannerStream.new("claude", "chat")
        |> PlannerStream.consume_chunk(
          Jason.encode!(%{"type" => "system", "subtype" => "init", "session_id" => "cl_abc"}) <>
            "\n"
        )

      assert claude_s.session_id == "cl_abc"

      {codex_s, _} =
        PlannerStream.new("codex", "chat")
        |> PlannerStream.consume_chunk(
          Jason.encode!(%{"type" => "thread.started", "thread_id" => "cx_999"}) <> "\n"
        )

      assert codex_s.session_id == "cx_999"

      {agy_s, _} =
        PlannerStream.new("agy", "chat")
        |> PlannerStream.consume_chunk(
          Jason.encode!(%{"event" => "result", "result" => %{"conversation_id" => "agy_777"}}) <>
            "\n"
        )

      assert agy_s.session_id == "agy_777"

      {pi_s, _} =
        PlannerStream.new("pi", "chat")
        |> PlannerStream.consume_chunk(
          Jason.encode!(%{"type" => "session", "session_id" => "pi_456"}) <> "\n"
        )

      assert pi_s.session_id == "pi_456"
    end
  end

  describe "CliChatRunner warm delta resume and cold-start fallback" do
    test "runs read-only cold start, resumes with only unseen delta, and falls back if resume fails",
         %{workspace: ws, thread: thread, state_dir: state_dir} do
      parent = self()

      # Turn 1: Alice tags @claude (cold start)
      {:ok, turn1_msg} =
        Threads.create_message(thread, %{
          role: "user",
          author: "Alice",
          kind: "chat",
          body: "@claude Should we use jittered backoff?"
        })

      cmd_turn1 = fn harness, args, meta ->
        send(parent, {:cli_call, 1, harness, args, meta})

        ndjson =
          [
            Jason.encode!(%{
              "type" => "system",
              "subtype" => "init",
              "session_id" => "cl_sess_1"
            }),
            Jason.encode!(%{
              "type" => "result",
              "session_id" => "cl_sess_1",
              "result" => "Yes, use capped exponential backoff with full jitter."
            })
          ]
          |> Enum.join("\n")

        {ndjson <> "\n", 0}
      end

      assert {:ok, reply1} =
               CliChatRunner.run_turn(thread, "claude", turn1_msg.body,
                 workspace: ws,
                 state_dir: state_dir,
                 sender_name: "Alice",
                 summoned_alias: "claude",
                 trigger_message_id: turn1_msg.id,
                 cli_cmd_fun: cmd_turn1
               )

      assert reply1.body =~ "full jitter"
      assert reply1.metadata["resumed_session"] == false
      assert_receive {:cli_call, 1, "claude", args1, meta1}
      assert meta1[:mode] == :fresh
      assert "--permission-mode" in args1
      assert "plan" in args1
      refute "--resume" in args1

      # Interleaved messages while @claude was idle (Bob + @codex)
      {:ok, _bob} =
        Threads.create_message(thread, %{
          role: "user",
          author: "Bob",
          kind: "chat",
          body: "Let's drop jitter and use fixed 30s intervals for v1."
        })

      {:ok, _codex} =
        Threads.create_message(thread, %{
          role: "planner",
          author: "@codex · Codex",
          kind: "chat",
          body: "Flagged an idempotency race in webhook_worker.ex:88."
        })

      # Turn 2: Alice tags @claude again -> warm resume with ONLY unseen delta
      {:ok, turn2_msg} =
        Threads.create_message(thread, %{
          role: "user",
          author: "Alice",
          kind: "chat",
          body: "@claude What do you think of Bob's 30s interval idea?"
        })

      cmd_turn2 = fn harness, args, meta ->
        send(parent, {:cli_call, 2, harness, args, meta})

        ndjson =
          Jason.encode!(%{
            "type" => "result",
            "session_id" => "cl_sess_1",
            "result" => "Fixed 30s works for v1 if we fix the webhook_worker.ex:88 race first."
          })

        {ndjson <> "\n", 0}
      end

      assert {:ok, reply2} =
               CliChatRunner.run_turn(thread, "claude", turn2_msg.body,
                 workspace: ws,
                 state_dir: state_dir,
                 sender_name: "Alice",
                 summoned_alias: "claude",
                 trigger_message_id: turn2_msg.id,
                 cli_cmd_fun: cmd_turn2
               )

      assert reply2.metadata["resumed_session"] == true
      assert_receive {:cli_call, 2, "claude", args2, meta2}
      assert meta2[:mode] == :resume
      assert meta2[:session_id] == "cl_sess_1"
      assert "--resume" in args2
      assert "cl_sess_1" in args2
      delta_prompt = List.last(args2)
      assert delta_prompt =~ "[Thread updates since your last turn"
      assert delta_prompt =~ "[Bob] Let's drop jitter"
      assert delta_prompt =~ "[@codex · Codex] Flagged an idempotency race"
      assert delta_prompt =~ "Full verbatim thread transcript"

      # Turn 3: Expired CLI session fails on resume -> automatic cold-start fallback!
      {:ok, turn3_msg} =
        Threads.create_message(thread, %{
          role: "user",
          author: "Alice",
          kind: "chat",
          body: "@claude Summarize the retry plan."
        })

      cmd_turn3 = fn _harness, _args, meta ->
        send(parent, {:cli_call, 3, meta[:mode]})

        if meta[:mode] == :resume do
          {"session not found", 1}
        else
          {Jason.encode!(%{
             "type" => "result",
             "session_id" => "cl_sess_new",
             "result" => "Recovered cleanly on fresh session."
           }) <> "\n", 0}
        end
      end

      assert {:ok, reply3} =
               CliChatRunner.run_turn(thread, "claude", turn3_msg.body,
                 workspace: ws,
                 state_dir: state_dir,
                 sender_name: "Alice",
                 summoned_alias: "claude",
                 trigger_message_id: turn3_msg.id,
                 cli_cmd_fun: cmd_turn3
               )

      assert reply3.body =~ "Recovered cleanly"
      assert reply3.metadata["resumed_session"] == false
      assert_receive {:cli_call, 3, :resume}
      assert_receive {:cli_call, 3, :fresh}
      assert ModelThreadSession.get(thread.id, nil, "claude").external_session_id == "cl_sess_new"
    end
  end

  describe "HTTP ConversationRunner speaker attribution and stable prefix anchoring" do
    test "attributes all human speakers and anchors HTTP prefix across follow-ups", %{
      workspace: ws,
      thread: thread,
      state_dir: state_dir
    } do
      {:ok, first} =
        Threads.create_message(thread, %{
          role: "user",
          author: "Alice",
          kind: "chat",
          body: "Message 1 from Alice"
        })

      # Add 14 more messages so total > 12 (the old sliding window size)
      for i <- 2..15 do
        author = if rem(i, 2) == 0, do: "Bob", else: "Alice"

        {:ok, _} =
          Threads.create_message(thread, %{
            role: "user",
            author: author,
            kind: "chat",
            body: "Turn #{i} note"
          })
      end

      parent = self()

      http_fun = fn _url, _headers, payload, _opts ->
        send(parent, {:http_payload, payload})

        {:ok, 200,
         Jason.encode!(%{
           "choices" => [%{"message" => %{"content" => "Acknowledged."}}]
         })}
      end

      common_opts = [
        workspace: ws,
        state_dir: state_dir,
        model: "openrouter/anthropic/claude-opus-4",
        http_fun: http_fun,
        get_env: fn
          "OPENROUTER_API_KEY" -> "sk-test"
          _ -> nil
        end,
        enable_tools: false,
        auto_compact: false
      ]

      # First turn anchors the prefix at the first message in the 12-message window
      assert {:ok, _} =
               ConversationRunner.run_turn(
                 thread,
                 "What did Bob say?",
                 Keyword.put(common_opts, :sender_name, "Alice")
               )

      assert_receive {:http_payload, payload1}
      [sys1 | history1] = payload1["messages"]
      assert sys1["content"] =~ "Full verbatim thread transcript"

      assert Enum.any?(
               history1,
               &(&1["role"] == "user" and String.starts_with?(&1["content"], "[Bob] "))
             )

      assert Enum.any?(
               history1,
               &(&1["role"] == "user" and String.starts_with?(&1["content"], "[Alice] "))
             )

      anchor1 =
        ModelThreadSession.get(thread.id, nil, "openrouter/anthropic/claude-opus-4").prefix_anchor_msg_id

      assert is_integer(anchor1)
      assert anchor1 > first.id

      # Add 2 more turns and run again: prefix anchor MUST stay identical (no sliding!)
      {:ok, _} =
        Threads.create_message(thread, %{
          role: "user",
          author: "Carol",
          kind: "chat",
          body: "Carol adds a constraint"
        })

      assert {:ok, _} =
               ConversationRunner.run_turn(
                 thread,
                 "Include Carol's constraint",
                 Keyword.put(common_opts, :sender_name, "Alice")
               )

      assert_receive {:http_payload, payload2}
      [sys2 | history2] = payload2["messages"]
      assert sys1 == sys2

      anchor2 =
        ModelThreadSession.get(thread.id, nil, "openrouter/anthropic/claude-opus-4").prefix_anchor_msg_id

      assert anchor2 == anchor1
      assert hd(history2) == hd(history1)
      assert Enum.any?(history2, &String.starts_with?(&1["content"], "[Carol] "))
    end
  end
end
