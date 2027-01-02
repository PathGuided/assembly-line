defmodule FactoryHarnessUi.Runtime.PlannerStreamAndTraceTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{Runtime, Threads, Workspaces}
  alias FactoryHarnessUi.Runtime.{PlannerStream, PlannerTrace}

  setup do
    tmp_root =
      Path.join(
        System.tmp_dir!(),
        "fh_ui_planner_stream_test_#{System.unique_integer([:positive])}"
      )

    state_dir = Path.join(tmp_root, "state")
    repo_dir = Path.join(tmp_root, "repo")
    File.mkdir_p!(state_dir)
    File.mkdir_p!(repo_dir)

    prev_state_dir = Application.get_env(:factory_harness_ui, :state_dir)
    prev_planner_fun = Application.get_env(:factory_harness_ui, :planner_cmd_fun)
    Application.put_env(:factory_harness_ui, :state_dir, state_dir)
    Application.delete_env(:factory_harness_ui, :planner_cmd_fun)

    on_exit(fn ->
      if prev_state_dir,
        do: Application.put_env(:factory_harness_ui, :state_dir, prev_state_dir),
        else: Application.delete_env(:factory_harness_ui, :state_dir)

      if prev_planner_fun,
        do: Application.put_env(:factory_harness_ui, :planner_cmd_fun, prev_planner_fun),
        else: Application.delete_env(:factory_harness_ui, :planner_cmd_fun)

      File.rm_rf!(tmp_root)
    end)

    {:ok, workspace} = Workspaces.create_workspace(%{name: "Stream Demo", repo_paths: [repo_dir]})

    %{workspace: workspace, repo_dir: repo_dir, state_dir: state_dir, tmp_root: tmp_root}
  end

  describe "PlannerStream parsers" do
    test "parses Claude stream-json thinking, tools, text deltas, redaction, and final result" do
      stream = PlannerStream.new("claude", "research")
      key_pattern = :binary.compile_pattern(["sk-secret-123"])

      lines = [
        Jason.encode!(%{"type" => "stream_event", "event" => %{"type" => "message_start"}}),
        Jason.encode!(%{
          "type" => "stream_event",
          "event" => %{
            "type" => "content_block_start",
            "index" => 0,
            "content_block" => %{"type" => "thinking"}
          }
        }),
        Jason.encode!(%{
          "type" => "stream_event",
          "event" => %{
            "type" => "content_block_delta",
            "index" => 0,
            "delta" => %{
              "type" => "thinking_delta",
              "thinking" => "Inspecting auth with sk-secret-123"
            }
          }
        }),
        Jason.encode!(%{
          "type" => "stream_event",
          "event" => %{
            "type" => "content_block_start",
            "index" => 1,
            "content_block" => %{"type" => "tool_use", "id" => "tu_1", "name" => "Bash"}
          }
        }),
        Jason.encode!(%{
          "type" => "assistant",
          "message" => %{
            "content" => [
              %{
                "type" => "tool_use",
                "id" => "tu_1",
                "name" => "Bash",
                "input" => %{"command" => "rg auth lib/"}
              }
            ]
          }
        }),
        Jason.encode!(%{
          "type" => "user",
          "message" => %{
            "content" => [
              %{
                "type" => "tool_result",
                "tool_use_id" => "tu_1",
                "content" => "lib/auth.ex:12: def verify",
                "is_error" => false
              }
            ]
          }
        }),
        Jason.encode!(%{
          "type" => "stream_event",
          "event" => %{
            "type" => "content_block_start",
            "index" => 2,
            "content_block" => %{"type" => "text", "text" => ""}
          }
        }),
        Jason.encode!(%{
          "type" => "stream_event",
          "event" => %{
            "type" => "content_block_delta",
            "index" => 2,
            "delta" => %{"type" => "text_delta", "text" => "Found "}
          }
        }),
        Jason.encode!(%{
          "type" => "stream_event",
          "event" => %{
            "type" => "content_block_delta",
            "index" => 2,
            "delta" => %{"type" => "text_delta", "text" => "auth.ex."}
          }
        }),
        Jason.encode!(%{
          "type" => "result",
          "subtype" => "success",
          "is_error" => false,
          "result" => "Found auth.ex."
        })
      ]

      # Feed split across chunk boundaries
      raw = Enum.join(lines, "\n") <> "\n"
      {part1, part2} = String.split_at(raw, div(String.length(raw), 2))
      {stream, evs1} = PlannerStream.consume_chunk(stream, part1, key_pattern)
      {stream, evs2} = PlannerStream.consume_chunk(stream, part2, key_pattern)
      {stream, evs3} = PlannerStream.finish(stream, key_pattern)

      entries = PlannerTrace.reduce_entries(evs1 ++ evs2 ++ evs3)

      assert Enum.any?(
               entries,
               &(&1.type == :thinking and &1.text =~ "[REDACTED]" and
                   not (&1.text =~ "sk-secret-123"))
             )

      assert tool = Enum.find(entries, &(&1.type == :tool))
      assert tool.kind == "command"
      assert tool.label == "rg auth lib/"
      assert tool.status == "completed"
      assert tool.output =~ "lib/auth.ex:12"

      assert assistant = Enum.find(entries, &(&1.type == :assistant))
      assert assistant.text == "Found auth.ex."

      assert PlannerStream.final_output(stream, 0, nil) == "Found auth.ex."
    end

    test "parses Antigravity (agy) stream-json tool calls, deltas, and result" do
      stream = PlannerStream.new("agy", "research")

      lines = [
        Jason.encode!(%{"event" => "init", "conversation_id" => "c1"}),
        Jason.encode!(%{
          "event" => "step_update",
          "step_update" => %{
            "step_index" => 1,
            "state" => "ACTIVE",
            "step_type" => "agent_response",
            "thinking_delta" => "Checking repository files"
          }
        }),
        Jason.encode!(%{
          "event" => "step_update",
          "step_update" => %{
            "step_index" => 2,
            "state" => "ACTIVE",
            "step_type" => "tool",
            "tool_name" => "run_command",
            "tool_info" => %{
              "name" => "run_command",
              "parameters" => %{"CommandLine" => "echo hi"}
            }
          }
        }),
        Jason.encode!(%{
          "event" => "step_update",
          "step_update" => %{
            "step_index" => 2,
            "state" => "DONE",
            "step_type" => "tool",
            "tool_name" => "run_command",
            "tool_info" => %{
              "name" => "run_command",
              "parameters" => %{"CommandLine" => "echo hi"},
              "output" => "Command exited with code 0.\n\nCommand output:\nhi\n"
            }
          }
        }),
        Jason.encode!(%{
          "event" => "step_update",
          "step_update" => %{
            "step_index" => 3,
            "state" => "ACTIVE",
            "step_type" => "agent_response",
            "text_delta" => "DONE"
          }
        }),
        Jason.encode!(%{
          "event" => "result",
          "result" => %{"status" => "SUCCESS", "response" => "DONE\n"}
        })
      ]

      {stream, evs} = PlannerStream.consume_chunk(stream, Enum.join(lines, "\n") <> "\n")
      entries = PlannerTrace.reduce_entries(evs)

      assert Enum.any?(
               entries,
               &(&1.type == :thinking and &1.text =~ "Checking repository files")
             )

      assert tool = Enum.find(entries, &(&1.type == :tool))
      assert tool.kind == "command"
      assert tool.label == "echo hi"
      assert tool.status == "completed"
      assert tool.exit_code == 0
      assert tool.output =~ "hi"

      assert assistant = Enum.find(entries, &(&1.type == :assistant))
      assert assistant.text == "DONE"
      assert PlannerStream.final_output(stream, 0, nil) == "DONE\n"
    end

    test "parses Pi --mode json thinking, tools, text deltas, and agent_end" do
      stream = PlannerStream.new("pi", "research")

      lines = [
        Jason.encode!(%{"type" => "message_start", "message" => %{"role" => "assistant"}}),
        Jason.encode!(%{
          "type" => "message_update",
          "assistantMessageEvent" => %{"type" => "thinking_delta", "delta" => "Tracing routes"}
        }),
        Jason.encode!(%{
          "type" => "tool_execution_start",
          "toolCallId" => "call_1",
          "toolName" => "read",
          "args" => %{"path" => "lib/router.ex"}
        }),
        Jason.encode!(%{
          "type" => "tool_execution_end",
          "toolCallId" => "call_1",
          "toolName" => "read",
          "isError" => false,
          "result" => %{"content" => [%{"type" => "text", "text" => "defmodule Router"}]}
        }),
        Jason.encode!(%{
          "type" => "message_update",
          "assistantMessageEvent" => %{
            "type" => "text_delta",
            "delta" => "Router is in lib/router.ex."
          }
        }),
        Jason.encode!(%{
          "type" => "agent_end",
          "messages" => [
            %{
              "role" => "assistant",
              "content" => [%{"type" => "text", "text" => "Router is in lib/router.ex."}]
            }
          ]
        })
      ]

      {stream, evs} = PlannerStream.consume_chunk(stream, Enum.join(lines, "\n") <> "\n")
      entries = PlannerTrace.reduce_entries(evs)

      assert Enum.any?(entries, &(&1.type == :thinking and &1.text == "Tracing routes"))
      assert tool = Enum.find(entries, &(&1.type == :tool))
      assert tool.kind == "file"
      assert tool.label == "read router.ex"
      assert tool.output =~ "defmodule Router"

      assert assistant = Enum.find(entries, &(&1.type == :assistant))
      assert assistant.text == "Router is in lib/router.ex."
      assert PlannerStream.final_output(stream, 0, nil) == "Router is in lib/router.ex."
    end
  end

  describe "PlannerTrace persistence" do
    test "appends and reloads JSONL events identically to incremental apply_event", %{
      state_dir: state_dir
    } do
      events = [
        %{
          "type" => "step_started",
          "step_id" => "fast_spec",
          "step_index" => 1,
          "step_label" => "Fast spec"
        },
        %{
          "type" => "thinking_delta",
          "step_id" => "fast_spec",
          "block_id" => "t1",
          "text" => "Step 1 "
        },
        %{
          "type" => "thinking_delta",
          "step_id" => "fast_spec",
          "block_id" => "t1",
          "text" => "complete"
        },
        %{
          "type" => "tool_started",
          "step_id" => "fast_spec",
          "id" => "c1",
          "kind" => "command",
          "label" => "ls"
        },
        %{
          "type" => "tool_completed",
          "step_id" => "fast_spec",
          "id" => "c1",
          "kind" => "command",
          "label" => "ls",
          "status" => "completed",
          "output" => "README.md"
        },
        %{
          "type" => "text_delta",
          "step_id" => "fast_spec",
          "block_id" => "a1",
          "text" => "Done."
        },
        %{
          "type" => "step_completed",
          "step_id" => "fast_spec",
          "status" => "completed",
          "output_file" => "spec.md",
          "file_written" => true
        }
      ]

      trace_id = Ecto.UUID.generate()

      Enum.each(events, fn ev ->
        assert :ok = PlannerTrace.append(trace_id, ev, state_dir: state_dir)
      end)

      assert PlannerTrace.exists?(trace_id, state_dir: state_dir)
      loaded = PlannerTrace.load_entries(trace_id, state_dir: state_dir)
      incremental = Enum.reduce(events, [], &PlannerTrace.apply_event(&2, &1))

      assert length(loaded) == length(incremental)
      assert Enum.map(loaded, &{&1.type, &1.id}) == Enum.map(incremental, &{&1.type, &1.id})
      assert Enum.find(loaded, &(&1.type == :thinking)).text == "Step 1 complete"
      assert Enum.find(loaded, &(&1.type == :tool)).output == "README.md"
      assert Enum.find(loaded, &(&1.type == :step)).file_written == true
    end
  end

  describe "end-to-end PlannerRunner streaming" do
    test "streams claude, agy, and pi over Port, persists JSONL traces, broadcasts PubSub events, and records outputs",
         %{workspace: workspace, repo_dir: repo_dir, tmp_root: tmp_root} do
      fake_home = Path.join(tmp_root, "fake_home")
      local_bin = Path.join(fake_home, ".local/bin")
      File.mkdir_p!(local_bin)

      # Fake claude emitting stream-json
      claude_args_file = Path.join(tmp_root, "claude_args.json")

      File.write!(Path.join(local_bin, "claude"), """
      #!/usr/bin/env python3
      import json, os, sys
      with open(#{inspect(claude_args_file)}, "w") as f:
          json.dump(sys.argv[1:], f)
      spec_dir = sys.argv[sys.argv.index("--add-dir") + 1]
      print(json.dumps({"type":"stream_event","event":{"type":"message_start"}}), flush=True)
      print(json.dumps({"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"thinking"}}}), flush=True)
      print(json.dumps({"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Planning spec"}}}), flush=True)
      print(json.dumps({"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Write","input":{"file_path":os.path.join(spec_dir,"spec.md")}}]}}), flush=True)
      with open(os.path.join(spec_dir, "spec.md"), "w") as f:
          f.write("# Claude Spec\\n\\n- REQ-1: Stream works.\\n")
      print(json.dumps({"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"Wrote spec.md","is_error":False}]}}), flush=True)
      print(json.dumps({"type":"result","subtype":"success","is_error":False,"result":"Claude wrote spec.md."}), flush=True)
      """)

      File.chmod!(Path.join(local_bin, "claude"), 0o755)

      # Fake agy emitting stream-json
      agy_args_file = Path.join(tmp_root, "agy_args.json")

      File.write!(Path.join(local_bin, "agy"), """
      #!/usr/bin/env python3
      import json, sys
      with open(#{inspect(agy_args_file)}, "w") as f:
          json.dump(sys.argv[1:], f)
      print(json.dumps({"event":"init","conversation_id":"c1"}), flush=True)
      print(json.dumps({"event":"step_update","step_update":{"step_index":1,"state":"ACTIVE","step_type":"tool","tool_name":"grep_search","tool_info":{"name":"grep_search","parameters":{"Query":"router"}}}}), flush=True)
      print(json.dumps({"event":"step_update","step_update":{"step_index":1,"state":"DONE","step_type":"tool","tool_name":"grep_search","tool_info":{"name":"grep_search","parameters":{"Query":"router"},"output":"lib/router.ex:1"}}}), flush=True)
      print(json.dumps({"event":"step_update","step_update":{"step_index":2,"state":"ACTIVE","step_type":"agent_response","text_delta":"Agy found router."}}), flush=True)
      print(json.dumps({"event":"result","result":{"status":"SUCCESS","response":"Agy found router."}}), flush=True)
      """)

      File.chmod!(Path.join(local_bin, "agy"), 0o755)

      # Fake pi emitting --mode json
      pi_args_file = Path.join(tmp_root, "pi_args.json")

      File.write!(Path.join(local_bin, "pi"), """
      #!/usr/bin/env python3
      import json, sys
      with open(#{inspect(pi_args_file)}, "w") as f:
          json.dump(sys.argv[1:], f)
      print(json.dumps({"type":"message_start","message":{"role":"assistant"}}), flush=True)
      print(json.dumps({"type":"tool_execution_start","toolCallId":"p1","toolName":"read","args":{"path":"README.md"}}), flush=True)
      print(json.dumps({"type":"tool_execution_end","toolCallId":"p1","toolName":"read","isError":False,"result":{"content":[{"type":"text","text":"# PAL"}]}}), flush=True)
      print(json.dumps({"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"Pi inspected README."}}), flush=True)
      print(json.dumps({"type":"agent_end","messages":[{"role":"assistant","content":[{"type":"text","text":"Pi inspected README."}]}]}), flush=True)
      """)

      File.chmod!(Path.join(local_bin, "pi"), 0o755)

      # 1) Claude fast spec with effort
      {:ok, claude_thread} =
        Threads.create_thread(workspace, %{
          title: "Claude streamed spec",
          repo_path: repo_dir,
          planner: "claude:opus",
          planner_reasoning: "high"
        })

      Threads.subscribe_thread(claude_thread.id)

      assert {:ok, _} =
               Runtime.run_planner(claude_thread, "Draft spec",
                 mode: :fast,
                 home: fake_home,
                 find_executable: fn _ -> nil end
               )

      claude_thread_id = claude_thread.id

      assert_receive {:planner_stream_event, ^claude_thread_id, claude_progress_id,
                      %{"type" => "tool_started"}},
                     3_000

      assert_receive {:planner_status, ^claude_thread_id, :completed}, 3_000
      wait_until(fn -> not Runtime.planner_active?(claude_thread.id) end)

      claude_args = claude_args_file |> File.read!() |> Jason.decode!()
      assert "--output-format" in claude_args
      assert "stream-json" in claude_args
      assert "--dangerously-skip-permissions" in claude_args
      assert "--effort" in claude_args
      assert "high" in claude_args

      [claude_progress | _] = Threads.list_messages(claude_thread.id)
      claude_entries = PlannerTrace.load_entries(claude_progress.metadata["trace_id"])
      assert claude_progress.id == claude_progress_id
      assert Enum.any?(claude_entries, &(&1.type == :thinking and &1.text =~ "Planning spec"))
      assert Enum.any?(claude_entries, &(&1.type == :tool and &1.output =~ "Wrote spec.md"))
      assert Enum.any?(claude_progress.metadata["outputs"], &(&1["filename"] == "spec.md"))

      # 2) Agy research with effort
      {:ok, agy_thread} =
        Threads.create_thread(workspace, %{
          title: "Agy streamed research",
          thread_type: "research",
          repo_path: repo_dir,
          planner: "agy:gemini-test",
          planner_reasoning: "medium"
        })

      Threads.subscribe_thread(agy_thread.id)

      assert {:ok, _} =
               Runtime.run_planner(agy_thread, "Find router",
                 home: fake_home,
                 find_executable: fn _ -> nil end
               )

      agy_thread_id = agy_thread.id

      assert_receive {:planner_stream_event, ^agy_thread_id, agy_progress_id,
                      %{"type" => "tool_completed"}},
                     3_000

      assert_receive {:planner_status, ^agy_thread_id, :completed}, 3_000
      wait_until(fn -> not Runtime.planner_active?(agy_thread.id) end)

      agy_args = agy_args_file |> File.read!() |> Jason.decode!()
      assert "--output-format" in agy_args
      assert "stream-json" in agy_args
      assert "--dangerously-skip-permissions" in agy_args
      assert "--effort" in agy_args
      assert "medium" in agy_args

      [agy_progress | _] = Threads.list_messages(agy_thread.id)
      assert agy_progress.id == agy_progress_id
      agy_entries = PlannerTrace.load_entries(agy_progress.metadata["trace_id"])
      assert Enum.any?(agy_entries, &(&1.type == :tool and &1.output =~ "lib/router.ex:1"))
      assert Enum.any?(agy_entries, &(&1.type == :assistant and &1.text =~ "Agy found router."))

      # 3) Pi research with thinking
      {:ok, pi_thread} =
        Threads.create_thread(workspace, %{
          title: "Pi streamed research",
          thread_type: "research",
          repo_path: repo_dir,
          planner: "pi:openrouter/acme/model",
          planner_reasoning: "xhigh"
        })

      Threads.subscribe_thread(pi_thread.id)

      assert {:ok, _} =
               Runtime.run_planner(pi_thread, "Inspect README",
                 home: fake_home,
                 openrouter_key: "sk-or-test-key",
                 find_executable: fn _ -> nil end
               )

      pi_thread_id = pi_thread.id

      assert_receive {:planner_stream_event, ^pi_thread_id, pi_progress_id,
                      %{"type" => "tool_completed"}},
                     3_000

      assert_receive {:planner_status, ^pi_thread_id, :completed}, 3_000
      wait_until(fn -> not Runtime.planner_active?(pi_thread.id) end)

      pi_args = pi_args_file |> File.read!() |> Jason.decode!()
      assert "--mode" in pi_args
      assert "json" in pi_args
      assert "--approve" in pi_args
      assert "--thinking" in pi_args
      assert "xhigh" in pi_args

      [pi_progress | _] = Threads.list_messages(pi_thread.id)
      assert pi_progress.id == pi_progress_id
      pi_entries = PlannerTrace.load_entries(pi_progress.metadata["trace_id"])
      assert Enum.any?(pi_entries, &(&1.type == :tool and &1.output =~ "# PAL"))
      assert Enum.any?(pi_entries, &(&1.type == :assistant and &1.text =~ "Pi inspected README."))
    end
  end

  defp wait_until(fun, timeout_ms \\ 3_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_wait_until(fun, deadline)
  end

  defp do_wait_until(fun, deadline) do
    if fun.() do
      :ok
    else
      if System.monotonic_time(:millisecond) > deadline do
        flunk("Condition not met in time")
      else
        Process.sleep(20)
        do_wait_until(fun, deadline)
      end
    end
  end
end
