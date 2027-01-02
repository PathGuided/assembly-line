defmodule FactoryHarnessUi.Runtime.DecisionRouterTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{Credentials, ModelPreferences, Threads, Workspaces}
  alias FactoryHarnessUi.Runtime.DecisionRouter

  setup do
    tmp = Path.join(System.tmp_dir!(), "fh_decision_router_#{System.unique_integer([:positive])}")
    repo_a = Path.join(tmp, "repo-a")
    repo_b = Path.join(tmp, "repo-b")
    File.mkdir_p!(repo_a)
    File.mkdir_p!(repo_b)

    creds_file = Path.join(tmp, "creds.json")

    cred_opts = [
      credential_store: {:local_file, creds_file},
      pi_auth_path: nil,
      pi_models_path: nil,
      get_env: fn _ -> nil end
    ]

    {:ok, :local_file} = Credentials.put_key(:openrouter, "sk-or-test-router", cred_opts)

    on_exit(fn -> File.rm_rf!(tmp) end)

    {:ok, workspace} =
      Workspaces.create_workspace(%{name: "Router WS", repo_paths: [repo_a, repo_b]})

    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Worktree Migration",
        slug: "worktree-migration",
        repo_path: repo_a
      })

    {:ok, general} = Threads.ensure_general_thread(workspace)

    directives = %{
      model_mentions: [],
      person_mentions: [],
      repo_mentions: [],
      skill_directives: [],
      thread_mentions: [],
      journey_mentions: [],
      surface_mentions: [],
      unresolved_surface?: false,
      target_model_override: nil,
      requires_retrieval_prepass?: false
    }

    %{
      workspace: workspace,
      thread: thread,
      general: general,
      cred_opts: cred_opts,
      directives: directives
    }
  end

  describe "System One Decisions API (:implement gate)" do
    test "decision_questions/0 includes the run_implementation noul gate" do
      questions = DecisionRouter.decision_questions()

      assert %{"type" => "noul", "instructions" => instructions, "criteria" => criteria} =
               questions["run_implementation"]

      assert instructions =~ "coding"
      assert criteria["true"] =~ "cherry-pick"
      assert criteria["false"] =~ "Questions"
    end

    test "routes high-confidence run_implementation to {:implement, ...}", %{
      workspace: workspace,
      thread: thread,
      cred_opts: cred_opts
    } do
      http = fn url, _headers, payload, _opts ->
        assert url == "https://openrouter.ai/api/v1/decisions"
        assert Map.has_key?(payload["questions"], "run_implementation")

        {:ok, 200,
         %{
           "answers" => %{
             "stay_quiet" => %{"type" => "noul", "noul" => 0.02},
             "propose_action" => %{"type" => "noul", "noul" => 0.05},
             "run_implementation" => %{"type" => "noul", "noul" => 0.94},
             "run_planner" => %{"type" => "noul", "noul" => 0.12},
             "action_kind" => %{"type" => "choice", "choice" => "none", "confidence" => 0.97}
           }
         }}
      end

      assert {:implement, %{confidence: 0.94, scores: %{run_implementation: 0.94}}} =
               DecisionRouter.route(
                 thread,
                 "Cherry-pick this branch onto repo-b and run mix test",
                 nil,
                 Keyword.merge(cred_opts, workspace: workspace, http_fun: http)
               )
    end

    test "enforces precedence: stay_quiet -> propose_action -> run_implementation -> run_planner -> reply",
         %{workspace: workspace, thread: thread, general: general, directives: directives} do
      # 1. stay_quiet wins over everything
      quiet_answers = %{
        "stay_quiet" => %{"noul" => 0.91},
        "propose_action" => %{"noul" => 0.85},
        "run_implementation" => %{"noul" => 0.95},
        "run_planner" => %{"noul" => 0.80},
        "action_kind" => %{"choice" => "create_spec", "confidence" => 0.9}
      }

      assert {:ok, {:stay_quiet, _}, _} =
               DecisionRouter.classify_decisions_answers(
                 quiet_answers,
                 "@alex can you cherry-pick this?",
                 directives,
                 workspace,
                 thread
               )

      # 2. Explicit valid propose_action (create_spec / start_run / edit_todo) is NOT hijacked by run_implementation
      for kind <- ~w(create_spec start_run edit_todo) do
        proposal_answers = %{
          "stay_quiet" => %{"noul" => 0.01},
          "propose_action" => %{"noul" => 0.90},
          "run_implementation" => %{"noul" => 0.82},
          "run_planner" => %{"noul" => 0.10},
          "action_kind" => %{"choice" => kind, "confidence" => 0.92}
        }

        assert {:ok, {:propose_action, %{kind: ^kind}}, _} =
                 DecisionRouter.classify_decisions_answers(
                   proposal_answers,
                   "explicit #{kind} request",
                   directives,
                   workspace,
                   thread
                 )
      end

      # 3. Disallowed start_run in #general falls through to :implement when run_implementation is high
      general_impl_answers = %{
        "stay_quiet" => %{"noul" => 0.01},
        "propose_action" => %{"noul" => 0.88},
        "run_implementation" => %{"noul" => 0.91},
        "run_planner" => %{"noul" => 0.10},
        "action_kind" => %{"choice" => "start_run", "confidence" => 0.95}
      }

      assert {:ok, {:implement, %{confidence: 0.91}}, _} =
               DecisionRouter.classify_decisions_answers(
                 general_impl_answers,
                 "run mix test in repo-a",
                 directives,
                 workspace,
                 general
               )

      # 4. run_implementation beats run_planner when both cross threshold and no proposal applies
      impl_vs_plan = %{
        "stay_quiet" => %{"noul" => 0.01},
        "propose_action" => %{"noul" => 0.05},
        "run_implementation" => %{"noul" => 0.85},
        "run_planner" => %{"noul" => 0.78},
        "action_kind" => %{"choice" => "none", "confidence" => 0.95}
      }

      assert {:ok, {:implement, %{confidence: 0.85}}, _} =
               DecisionRouter.classify_decisions_answers(
                 impl_vs_plan,
                 "fix the failing test in repo-a",
                 directives,
                 workspace,
                 thread
               )

      # 5. Sub-threshold run_implementation falls back cleanly to :reply
      sub_threshold = %{
        "stay_quiet" => %{"noul" => 0.02},
        "propose_action" => %{"noul" => 0.04},
        "run_implementation" => %{"noul" => 0.55},
        "run_planner" => %{"noul" => 0.10},
        "action_kind" => %{"choice" => "none", "confidence" => 0.95}
      }

      assert {:ok, {:reply, _}, _} =
               DecisionRouter.classify_decisions_answers(
                 sub_threshold,
                 "what would happen if we cherry-picked that?",
                 directives,
                 workspace,
                 thread
               )
    end
  end

  describe "Chat JSON Decision model (:implement disposition)" do
    test "parses JSON disposition implement cleanly", %{
      workspace: workspace,
      thread: thread,
      cred_opts: cred_opts
    } do
      http = fn _url, _headers, payload, _opts ->
        system_msg = hd(payload["messages"])["content"]
        assert system_msg =~ "\"implement\""

        {:ok, 200,
         %{
           "choices" => [
             %{
               "message" => %{
                 "content" =>
                   Jason.encode!(%{
                     "disposition" => "implement",
                     "confidence" => 0.93,
                     "reason" => "User asked to apply a git patch and fix a failing test",
                     "action" => nil
                   })
               }
             }
           ]
         }}
      end

      assert {:implement,
              %{
                reason: "User asked to apply a git patch and fix a failing test",
                confidence: 0.93
              }} =
               DecisionRouter.route(
                 thread,
                 "Apply the patch to repo-b and fix the failing test",
                 nil,
                 Keyword.merge(cred_opts,
                   workspace: workspace,
                   model: "tencent/hy4.1-flash",
                   http_fun: http
                 )
               )
    end
  end

  describe "Heuristic fallback and @model preservation" do
    test "routes clear coding, git, and terminal imperatives to :implement when API fails", %{
      workspace: workspace,
      thread: thread,
      cred_opts: cred_opts
    } do
      failing_http = fn _url, _headers, _payload, _opts -> {:error, :offline} end
      opts = Keyword.merge(cred_opts, workspace: workspace, http_fun: failing_http)

      for prompt <- [
            "Cherry-pick this branch onto the replacement repo",
            "Fix that failing test",
            "Apply the patch to repo-b",
            "Run mix test and fix the error",
            "Please run `mix test`",
            "Rebase feat/auth onto main",
            "Migrate this worktree onto repo-b",
            "Edit lib/auth.ex to reject nil tokens"
          ] do
        assert {:implement, %{reason: _}} = DecisionRouter.route(thread, prompt, nil, opts),
               "expected :implement for #{inspect(prompt)}"
      end
    end

    test "does not hijack questions, spec/design/epic proposals, workspace doc edits, or @model summons",
         %{
           workspace: workspace,
           thread: thread,
           cred_opts: cred_opts
         } do
      {:ok, _} = ModelPreferences.star("anthropic/claude-opus-4.7")
      failing_http = fn _url, _headers, _payload, _opts -> {:error, :offline} end
      opts = Keyword.merge(cred_opts, workspace: workspace, http_fun: failing_http)

      for question <- [
            "Do not rebase this branch",
            "I finished the cherry-pick",
            "Explain how to run mix test",
            "We should fix the bug later",
            "How does cherry-pick work?",
            "Why did mix test fail?",
            "Can you explain how to rebase this worktree?",
            "What files would a patch touch?"
          ] do
        assert {:reply, _} = DecisionRouter.route(thread, question, nil, opts),
               "expected :reply for question #{inspect(question)}"
      end

      # Spec/design/epic/doc proposals still route to :propose_action
      assert {:propose_action, %{kind: "create_spec"}} =
               DecisionRouter.route(thread, "Create a spec to fix the failing test", nil, opts)

      assert {:propose_action, %{kind: "create_design"}} =
               DecisionRouter.route(
                 thread,
                 "Create a design for the git worktree view",
                 nil,
                 opts
               )

      assert {:propose_action, %{kind: "create_epic"}} =
               DecisionRouter.route(thread, "Start an epic to migrate repos", nil, opts)

      assert {:propose_action, %{kind: "edit_todo"}} =
               DecisionRouter.route(thread, "Update todo.md to run mix test", nil, opts)

      # Revising spec.md is not hijacked into :implement
      assert {:reply, _} =
               DecisionRouter.route(thread, "Update the spec to cover retry backoff", nil, opts)

      # Explicit @model summons remain :summon_model
      assert {:summon_model, %{model: "anthropic/claude-opus-4.7", alias: "opus"}} =
               DecisionRouter.route(
                 thread,
                 "@opus how should we cherry-pick this branch cleanly?",
                 nil,
                 workspace: workspace
               )
    end
  end
end
