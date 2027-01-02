defmodule FactoryHarnessUi.Runtime.DecisionRouter do
  @moduledoc """
  Fast, low-cost Decision Router that inspects a newly posted chat message and
  determines whether the AI should:
  - `:summon_model` — run a one-off opinion from an explicitly tagged `@model`
  - `:invoke_skill` — dispatch an explicitly tagged `/skill`
  - `:propose_action` — render an in-channel interactive card / pre-populated modal (Create Spec / Design / Epic or edit a workspace document)
  - `:stay_quiet` — remain silent for standalone comments or human-to-human discussion (recoverable via 1-click "Ask AI to reply")
  - `:implement` — execute hands-on coding, file edits, git/worktree operations, or terminal/shell work with the Implementation (Builder) model
  - `:plan` — continue a planning task or preserve the planner when no Decision model is configured
  - `:reply` — answer with the thread's Conversation model
  """

  require Logger

  alias FactoryHarnessUi.{Models, Threads, Toolbox, UtilityModel, Workspaces}
  alias FactoryHarnessUi.Threads.Thread

  # Calibrated probability thresholds for System One decision models (e.g. liquid/d1.3,
  # typesafe/jev-1.16, subquadratic/subq-snap-1.3). A route is taken only when clearly yes:
  # a false silence or unwanted proposal disrupts chat, while an ambiguous turn safely gets
  # a normal reply.
  @route_threshold 0.7
  @action_choice_threshold 0.6
  @context_gate_threshold 0.55
  @action_kinds ~w(none create_spec create_design create_epic edit_todo edit_initiatives edit_containerfile start_run run_verification archive_thread)

  @system_prompt """
  You are the fast Decision Router for PathGuided Assembly Line, a Slack-like developer workspace.
  Classify the user's latest message into strict JSON with NO markdown fences:
  {
    "disposition": "reply" | "implement" | "plan" | "stay_quiet" | "propose_action",
    "confidence": 0.0-1.0,
    "reason": "short explanation",
    "action": null | {
      "kind": "create_spec" | "create_design" | "create_epic" | "edit_todo" | "edit_initiatives" | "edit_containerfile",
      "title": "concise title",
      "repo_alias": "optional repo basename or null",
      "summary": "1-3 sentence seed description"
    }
  }

  Rules:
  - Choose "propose_action" when the user asks to create/start a spec, design, or epic (e.g. "create a spec about...", "make a design for...", "let's start an epic for...").
  - Choose "propose_action" with "edit_todo", "edit_initiatives", or "edit_containerfile" for explicit requests to change workspace todo.md, initiatives.md, or the workspace Containerfile. Put the requested changes in summary. Use "reply" for questions about these documents.
  - Choose "stay_quiet" ONLY when the message is clearly addressed to another human teammate (e.g., "@alex can you review?", "fyi I pushed a fix", "brb") or is a pure side comment not expecting an AI answer.
  - Choose "implement" when the user explicitly asks the assistant to actually execute hands-on coding, file edits, git operations (cherry-pick, rebase, branch/worktree migration, commit, patch), run terminal commands/tests/scripts, or apply changes in a repository/workspace (rather than merely discussing, answering a question, or writing a spec).
  - Choose "plan" for explicit requests to run the planner, revise the current spec, perform research or change a design.
  - Choose "reply" whenever the user asks a question, requests analysis or code review without changing files, gives feedback to the AI, or is unclear.
  """

  @doc """
  Routes `body` using deterministic chip fast-paths first, falling back to the
  workspace's configured Decision model.
  """
  def route(%Thread{} = thread, body, directives \\ nil, opts \\ []) when is_binary(body) do
    workspace = Keyword.get(opts, :workspace) || Workspaces.get_workspace!(thread.workspace_id)

    directives =
      directives ||
        Toolbox.parse_composer_directives(body, Keyword.get(opts, :metadata, %{}), workspace)

    cond do
      Keyword.get(opts, :force_reply, false) ->
        {:reply, %{reason: "explicit_ask", directives: directives}}

      length(directives.model_mentions) > 1 ->
        {:summon_models,
         %{models: Enum.take(directives.model_mentions, 4), directives: directives}}

      directives.target_model_override != nil ->
        first = hd(directives.model_mentions)

        {:summon_model,
         %{
           model: first.resolved_key,
           alias: first.alias,
           harness: Map.get(first, :harness, "http"),
           directives: directives
         }}

      proposal_skill = find_proposal_skill(directives.skill_directives) ->
        route_proposal(proposal_skill, body, directives, workspace)

      heavy_skill = Enum.find(directives.skill_directives, &(&1.tier == :heavy_skill)) ->
        {:invoke_skill, %{skill: heavy_skill, directives: directives}}

      Keyword.get(opts, :defer_classification, false) ->
        if UtilityModel.configured?(Workspaces.effective_decision_model(workspace), opts) do
          :classify
        else
          case heuristic_fallback(body, directives, workspace) do
            {:reply, _} -> {:plan, %{directives: directives}}
            proposal -> proposal
          end
        end

      true ->
        classify_with_decision_model(workspace, thread, body, directives, opts)
    end
  end

  defp find_proposal_skill(skills) do
    Enum.find(
      skills,
      &(&1.id in [
          "create-spec",
          "create-design",
          "create-epic",
          "map-journeys",
          "refine-surfaces"
        ])
    )
  end

  defp route_proposal(%{id: "refine-surfaces"}, body, directives, workspace) do
    ids = Enum.map(directives.surface_mentions, & &1.screen_id)

    with false <- directives.unresolved_surface?,
         {:ok, plan} <- Threads.Proposal.refinement_plan(workspace, ids) do
      {:propose_action,
       %{
         kind: "refine_surfaces",
         title: "Refine " <> Enum.join(ids, ", "),
         repo_alias: Enum.join(plan.repositories, ", "),
         summary: String.trim(body),
         surface_ids: ids,
         scope_digest: plan.digest,
         destination: if(plan.multi?, do: "epic", else: "spec"),
         reason: "Explicit surface refinement",
         directives: directives
       }}
    else
      _ -> {:error, :invalid_surface_selection}
    end
  end

  defp route_proposal(skill, body, directives, workspace) do
    {:propose_action, build_skill_proposal(skill, body, directives, workspace)}
  end

  defp build_skill_proposal(skill, body, directives, workspace) do
    kind =
      case skill.id do
        "map-journeys" -> "map_journeys"
        "create-spec" -> "create_spec"
        "create-design" -> "create_design"
        "create-epic" -> "create_epic"
      end

    repo_alias =
      case directives.repo_mentions do
        [first | _] -> first.alias
        [] -> workspace.repo_paths |> List.first() |> then(&if(&1, do: Path.basename(&1)))
      end

    clean_title =
      body
      |> String.replace(~r/(?:^|\s)[@#\/][a-zA-Z0-9._-]+/, "")
      |> String.trim()
      |> String.slice(0, 72)

    %{
      kind: kind,
      title:
        cond do
          clean_title != "" -> clean_title
          kind == "map_journeys" -> "Map workspace journeys"
          true -> "New #{String.replace(kind, "create_", "")}"
        end,
      repo_alias: repo_alias,
      summary: String.trim(body),
      reason: "Triggered via /#{skill.id}",
      directives: directives
    }
  end

  defp classify_with_decision_model(workspace, thread, body, directives, opts) do
    decision_model = Keyword.get(opts, :model) || Workspaces.effective_decision_model(workspace)

    recent_context =
      thread.id
      |> Threads.list_messages()
      |> Enum.reject(&(&1.deleted_at != nil))
      |> Enum.take(-4)
      |> Enum.map_join("\n", fn m ->
        "#{m.author} (#{m.role}): #{String.slice(m.body || "", 0, 200)}"
      end)

    user_prompt =
      """
      Channel: ##{thread.slug} (type: #{thread.thread_type})
      Workspace repos: #{Enum.map_join(workspace.repo_paths, ", ", &Path.basename/1)}
      Person mentions in message: #{Enum.map_join(directives.person_mentions, ", ", & &1.label)}
      Recent context:
      #{recent_context}

      Latest message to classify:
      #{body}
      """
      |> String.trim()

    if Models.decision_model?(decision_model) do
      state = build_decision_state(workspace, thread, body, directives)

      classify_with_decisions_api(
        workspace,
        thread,
        body,
        directives,
        state,
        decision_model,
        opts
      )
    else
      classify_with_chat_json(workspace, body, directives, user_prompt, decision_model, opts)
    end
  end

  @doc "Structured state payload sent to System One decision models via OpenRouter's Decisions API."
  def build_decision_state(workspace, thread, body, directives) do
    conversation =
      thread.id
      |> Threads.list_messages()
      |> Enum.reject(&(&1.deleted_at != nil))
      |> Enum.take(-4)
      |> Enum.map(fn m ->
        %{
          "author" => m.author,
          "role" => m.role,
          "content" => String.slice(m.body || "", 0, 200)
        }
      end)

    %{
      "channel" => %{"slug" => thread.slug, "type" => thread.thread_type},
      "repos" => Enum.map(workspace.repo_paths, &Path.basename/1),
      "person_mentions" => Enum.map(directives.person_mentions, & &1.label),
      "conversation" => conversation,
      "latest_message" => body
    }
  end

  @doc "Typed judgment questions (`noul` gates + `choice` disambiguator) for OpenRouter's Decisions API."
  def decision_questions do
    %{
      "stay_quiet" => %{
        "type" => "noul",
        "instructions" =>
          "Should the workspace AI stay quiet because `latest_message` is addressed to another human teammate or is a pure side note not expecting an AI reply?",
        "criteria" => %{
          "true" =>
            "Addressed to a human teammate (e.g. '@alex can you review my PR?'), a quick status/AFK note ('fyi I pushed a fix', 'brb', 'back in an hour'), or human-to-human coordination.",
          "false" =>
            "Asks a question, requests analysis, code/spec/design/doc work, gives feedback to the AI, or is ambiguous."
        }
      },
      "propose_action" => %{
        "type" => "noul",
        "instructions" =>
          "Does `latest_message` explicitly ask to create a new spec, design, or epic, edit workspace todo.md or Containerfile, start a build run, run verification, or archive this channel?",
        "criteria" => %{
          "true" =>
            "Explicit request to start/create/draft a NEW spec, design, or epic; edit/update/add to workspace todo.md or Containerfile; start/kick off a build run; run verification gates; or archive the current channel.",
          "false" =>
            "Ordinary questions, explanations, asking what is in todo.md or Containerfile, revising or updating the current thread's existing spec.md or design screens via the planner, or human side notes."
        }
      },
      "action_kind" => %{
        "type" => "choice",
        "instructions" =>
          "If `latest_message` asks to perform a concrete workspace or channel action, which kind is it? Otherwise choose none.",
        "criteria" => %{
          "none" =>
            "No artifact creation, workspace doc edit, run start, verification, or archive requested.",
          "create_spec" => "Create, start, or draft a new specification.",
          "create_design" => "Create, start, or draft a new UI/UX design.",
          "create_epic" => "Create or start a new multi-spec epic.",
          "edit_todo" => "Modify, add items to, or update workspace todo.md.",
          "edit_initiatives" => "Modify, add bets to, or update workspace initiatives.md.",
          "edit_containerfile" =>
            "Modify, install packages in, or update the workspace Containerfile.",
          "start_run" =>
            "Start or kick off the builder/implementation run for the current spec thread.",
          "run_verification" =>
            "Plan or run post-review verification gates for the current spec thread.",
          "archive_thread" => "Archive or close out the current channel/thread."
        }
      },
      "run_implementation" => %{
        "type" => "noul",
        "instructions" =>
          "Does `latest_message` ask the assistant to actually execute coding, terminal, git, file-editing, worktree, refactoring, or shell work in the repository/workspace (rather than merely discussing, answering a question, or writing a spec)?",
        "criteria" => %{
          "true" =>
            "Explicitly asks to perform hands-on coding, file edits, git operations (cherry-pick, rebase, branch/worktree migration, commit, patch), run commands/tests/scripts, or apply changes in a repository.",
          "false" =>
            "Questions, explanations, brainstorming, reading/reviewing code without changing it, drafting/revising a spec or design, creating a new artifact card, or human-to-human notes."
        }
      },
      "run_planner" => %{
        "type" => "noul",
        "instructions" =>
          "Does `latest_message` explicitly ask to run the deep planner, revise the current spec, perform multi-step codebase research, or change a design?",
        "criteria" => %{
          "true" =>
            "Explicit request to run the planner, revise spec.md, scout the codebase in depth, or modify design screens.",
          "false" =>
            "Quick question, casual chat, creating a new artifact, starting a build run, or a human side note."
        }
      },
      "needs_code_search" => %{
        "type" => "noul",
        "instructions" =>
          "Does answering `latest_message` require reading files or searching source code in the workspace repositories?",
        "criteria" => %{
          "true" =>
            "Asks how something is implemented in the repo, where a function/route/bug lives, or asks to inspect code, configs, or git history.",
          "false" =>
            "General conceptual question, greetings, planning discussion, or questions answerable without opening repo files."
        }
      },
      "needs_workspace_docs" => %{
        "type" => "noul",
        "instructions" =>
          "Does `latest_message` ask about the workspace todo.md checklist or the workspace Containerfile?",
        "criteria" => %{
          "true" =>
            "Asks what is on the workspace todo list, what packages/base image are in the Containerfile, or asks to review workspace docs.",
          "false" => "Does not reference todo.md, the workspace checklist, or Containerfile."
        }
      },
      "needs_thread_history" => %{
        "type" => "noul",
        "instructions" =>
          "Does answering `latest_message` depend on recalling older messages or earlier decisions from this thread beyond the latest turn?",
        "criteria" => %{
          "true" =>
            "Refers back to earlier discussion, asks 'what did we decide earlier?', 'summarize what we covered', or follows up on a prior topic.",
          "false" =>
            "Self-contained question or fresh topic that does not need older archived chat recall."
        }
      }
    }
  end

  defp classify_with_decisions_api(
         workspace,
         thread,
         body,
         directives,
         state,
         decision_model,
         opts
       ) do
    case UtilityModel.decide(
           workspace,
           state,
           decision_questions(),
           Keyword.put(opts, :model, decision_model)
         ) do
      {:ok, %{answers: answers, model: used_model}} ->
        case classify_decisions_answers(answers, body, directives, workspace, thread) do
          {:ok, {disposition, _} = result, scores} ->
            Logger.debug(fn ->
              score_str =
                Enum.map_join(scores, " ", fn {k, v} -> "#{k}=#{Float.round(v * 1.0, 3)}" end)

              "decision_router #{inspect(disposition)} model=#{used_model} #{score_str}"
            end)

            result

          :error ->
            heuristic_fallback(body, directives, workspace)
        end

      {:error, :workspace_model_policy} = error ->
        error

      {:error, _} ->
        heuristic_fallback(body, directives, workspace)
    end
  end

  @doc false
  def classify_decisions_answers(answers, body, directives, workspace, thread \\ nil)

  def classify_decisions_answers(answers, body, directives, workspace, thread)
      when is_map(answers) do
    with {:ok, stay_quiet} <- extract_noul(answers["stay_quiet"]),
         {:ok, propose_action} <- extract_noul(answers["propose_action"]),
         {:ok, run_planner} <- extract_noul(answers["run_planner"]),
         {:ok, {action_kind, action_prob}} <-
           extract_choice(answers["action_kind"], @action_kinds) do
      run_implementation = extract_optional_noul(answers["run_implementation"], 0.0)
      needs_code_search = extract_optional_noul(answers["needs_code_search"], 1.0)
      needs_workspace_docs = extract_optional_noul(answers["needs_workspace_docs"], 0.0)
      needs_thread_history = extract_optional_noul(answers["needs_thread_history"], 1.0)

      scores = %{
        stay_quiet: stay_quiet,
        propose_action: propose_action,
        run_implementation: run_implementation,
        run_planner: run_planner,
        action_prob: action_prob,
        needs_code_search: needs_code_search,
        needs_workspace_docs: needs_workspace_docs,
        needs_thread_history: needs_thread_history
      }

      routing_gates = %{
        enable_tools?: needs_code_search >= @context_gate_threshold,
        include_workspace_docs?: needs_workspace_docs >= @context_gate_threshold,
        include_rag?: needs_thread_history >= @context_gate_threshold,
        scores: scores
      }

      default_repo =
        case directives.repo_mentions do
          [first | _] -> first.alias
          [] -> workspace.repo_paths |> List.first() |> then(&if(&1, do: Path.basename(&1)))
        end

      valid_proposal? =
        propose_action >= @route_threshold and action_kind != "none" and
          action_prob >= @action_choice_threshold and
          action_allowed_for_thread?(action_kind, thread)

      result =
        cond do
          stay_quiet >= @route_threshold ->
            {:stay_quiet,
             %{
               reason: "Not addressed to AI",
               confidence: stay_quiet,
               scores: scores,
               directives: directives
             }}

          valid_proposal? and
              not (run_planner >= @route_threshold and run_planner > propose_action and
                       run_implementation < @route_threshold) ->
            {title, repo_alias} =
              case action_kind do
                "edit_todo" -> {"Update todo.md", nil}
                "edit_initiatives" -> {"Update initiatives.md", nil}
                "edit_containerfile" -> {"Update Containerfile", nil}
                "start_run" -> {"Start build run", nil}
                "run_verification" -> {"Run verification", nil}
                "archive_thread" -> {"Archive channel", nil}
                "create_spec" -> {extract_title(body, "New spec"), default_repo}
                "create_design" -> {extract_title(body, "New design"), default_repo}
                "create_epic" -> {extract_title(body, "New epic"), default_repo}
              end

            {:propose_action,
             %{
               kind: action_kind,
               title: title,
               repo_alias: repo_alias,
               summary: String.trim(body),
               reason: "Detected action request",
               confidence: min(propose_action, action_prob),
               scores: scores,
               directives: directives
             }}

          run_implementation >= @route_threshold ->
            {:implement,
             %{
               reason: "Detected coding/terminal implementation request",
               confidence: run_implementation,
               scores: scores,
               directives: directives
             }}

          run_planner >= @route_threshold ->
            {:plan, %{confidence: run_planner, scores: scores, directives: directives}}

          true ->
            {:reply,
             %{
               reason: "default_reply",
               scores: scores,
               routing_gates: routing_gates,
               directives: directives
             }}
        end

      {:ok, result, scores}
    else
      _ -> :error
    end
  end

  def classify_decisions_answers(_, _, _, _, _), do: :error

  defp action_allowed_for_thread?(kind, nil)
       when kind in ~w(start_run run_verification archive_thread),
       do: true

  defp action_allowed_for_thread?(kind, %{thread_type: type})
       when kind in ~w(start_run run_verification),
       do: type == "spec"

  defp action_allowed_for_thread?("archive_thread", %{thread_type: "general"}), do: false
  defp action_allowed_for_thread?("archive_thread", %{slug: "general"}), do: false
  defp action_allowed_for_thread?(_, _), do: true

  defp extract_optional_noul(answer, default) do
    case extract_noul(answer) do
      {:ok, p} -> p
      :error -> default
    end
  end

  defp extract_noul(%{"type" => "noul", "noul" => p}) when is_number(p) and p >= 0 and p <= 1,
    do: {:ok, p * 1.0}

  defp extract_noul(%{"noul" => p}) when is_number(p) and p >= 0 and p <= 1,
    do: {:ok, p * 1.0}

  defp extract_noul(_), do: :error

  defp extract_choice(%{"choice" => choice} = answer, allowed) when is_binary(choice) do
    if choice in allowed do
      prob =
        cond do
          is_map(answer["probabilities"]) and is_number(answer["probabilities"][choice]) ->
            answer["probabilities"][choice] * 1.0

          is_number(answer["confidence"]) ->
            answer["confidence"] * 1.0

          true ->
            # An unscored choice cannot clear the proposal threshold.
            0.0
        end

      if prob >= 0 and prob <= 1, do: {:ok, {choice, prob}}, else: :error
    else
      :error
    end
  end

  defp extract_choice(_, _), do: :error

  defp classify_with_chat_json(workspace, body, directives, user_prompt, decision_model, opts) do
    case UtilityModel.complete(
           workspace,
           String.trim(@system_prompt),
           user_prompt,
           opts
           |> Keyword.put(:model, decision_model)
           |> Keyword.put_new(:reasoning, nil)
           |> Keyword.put_new(:temperature, 0)
           |> Keyword.put_new(:max_tokens, 350)
           |> Keyword.put_new(:response_format, %{"type" => "json_object"})
         ) do
      {:ok, %{content: content}} ->
        parse_decision_json(content, directives)

      {:error, :workspace_model_policy} = error ->
        error

      {:error, _} ->
        # Offline / missing-key deterministic fallback for obvious create intents or safe reply
        heuristic_fallback(body, directives, workspace)
    end
  end

  defp parse_decision_json(content, directives) do
    cleaned =
      content
      |> String.trim()
      |> String.replace(~r/\A```json\s*/i, "")
      |> String.replace(~r/\s*```\z/, "")

    case Jason.decode(cleaned) do
      {:ok, %{"disposition" => "implement"} = data} ->
        {:implement,
         %{
           reason: data["reason"] || "Detected coding/terminal implementation request",
           confidence: data["confidence"],
           directives: directives
         }}

      {:ok, %{"disposition" => "plan"}} ->
        {:plan, %{directives: directives}}

      {:ok, %{"disposition" => "stay_quiet"} = data} ->
        {:stay_quiet,
         %{
           reason: data["reason"] || "Not addressed to AI",
           confidence: data["confidence"],
           directives: directives
         }}

      {:ok,
       %{
         "disposition" => "propose_action",
         "action" => %{"kind" => kind, "title" => title} = action
       } = data}
      when kind in ~w(create_spec create_design create_epic edit_todo edit_initiatives edit_containerfile) and
             is_binary(title) ->
        {:propose_action,
         %{
           kind: kind,
           title: action["title"] || "Untitled",
           repo_alias: if(is_binary(action["repo_alias"]), do: action["repo_alias"]),
           summary: if(is_binary(action["summary"]), do: action["summary"], else: ""),
           reason: data["reason"] || "Detected action request",
           directives: directives
         }}

      _ ->
        {:reply, %{reason: "default_reply", directives: directives}}
    end
  end

  defp heuristic_fallback(body, directives, workspace) do
    lower = String.downcase(body)
    default_repo = workspace.repo_paths |> List.first() |> then(&if(&1, do: Path.basename(&1)))

    repo_alias =
      case directives.repo_mentions do
        [first | _] -> first.alias
        [] -> default_repo
      end

    cond do
      Regex.match?(~r/\b(create|start|draft|make)\s+(a\s+)?spec\b/, lower) ->
        {:propose_action,
         %{
           kind: "create_spec",
           title: extract_title(body, "New spec"),
           repo_alias: repo_alias,
           summary: body,
           reason: "Detected spec request",
           directives: directives
         }}

      Regex.match?(~r/\b(create|start|draft|make)\s+(a\s+)?design\b/, lower) ->
        {:propose_action,
         %{
           kind: "create_design",
           title: extract_title(body, "New design"),
           repo_alias: repo_alias,
           summary: body,
           reason: "Detected design request",
           directives: directives
         }}

      Regex.match?(~r/\b(create|start|draft|make)\s+(an?\s+)?epic\b/, lower) ->
        {:propose_action,
         %{
           kind: "create_epic",
           title: extract_title(body, "New epic"),
           repo_alias: repo_alias,
           summary: body,
           reason: "Detected epic request",
           directives: directives
         }}

      true ->
        document_or_reply(body, directives)
    end
  end

  defp document_or_reply(body, directives) do
    request =
      ~r/^(?:please\s+)?(?:edit|update|revise|change|refine|add\s+.+?\s+to|install\s+.+?\s+in)\s+(?:the\s+)?(?:workspace\s+)?(todo\.md|initiatives\.md|containerfile)\b/i

    case Regex.run(request, String.trim(body)) do
      [_, document] ->
        {kind, title} =
          case String.downcase(document) do
            "todo.md" -> {"edit_todo", "Update todo.md"}
            "initiatives.md" -> {"edit_initiatives", "Update initiatives.md"}
            "containerfile" -> {"edit_containerfile", "Update Containerfile"}
          end

        {:propose_action,
         %{
           kind: kind,
           title: title,
           repo_alias: nil,
           summary: body,
           reason: "Requested workspace document edit",
           directives: directives
         }}

      nil ->
        if implementation_request?(body) do
          {:implement,
           %{
             reason: "Detected coding/terminal implementation request",
             directives: directives
           }}
        else
          {:reply, %{reason: "fallback_reply", directives: directives}}
        end
    end
  end

  defp implementation_request?(body) when is_binary(body) do
    trimmed = String.trim(body)

    cond do
      trimmed == "" ->
        false

      String.ends_with?(trimmed, "?") ->
        false

      Regex.match?(
        ~r/\b(spec\.md|the\s+spec|this\s+spec|current\s+spec|design\s+screen|brief\.md)\b/i,
        trimmed
      ) ->
        false

      Regex.match?(
        ~r/^(?:please\s+)?(cherry[- ]?pick|rebase|git\s+(?:merge|cherry-pick|rebase|commit|push|pull|checkout|switch|apply|format-patch|worktree|stash|reset|revert)|apply\s+(?:the\s+|this\s+)?patch|migrate\s+(?:the\s+|this\s+)?(?:branch|worktree|commits?)|transplant\s+(?:the\s+|this\s+)?(?:branch|worktree|changes|commits?))\b/i,
        trimmed
      ) ->
        true

      Regex.match?(
        ~r/^(?:please\s+)?(?:run|execute)\s+(?:the\s+)?(?:`[^`]+`|(?:mix\s+\w+|npm\s+\w+|pnpm\s+\w+|yarn\s+\w+|cargo\s+\w+|pytest|rspec|jest|vitest|go\s+test|git\s+\w+|tests?|test\s+suite|migrations?|scripts?|commands?|linter|formatter|build)\b)/i,
        trimmed
      ) ->
        true

      Regex.match?(
        ~r/^(?:please\s+)?(?:fix|repair|patch|refactor|edit|modify|update|change|add|remove|delete|implement|write|commit|merge)\s+(?:the\s+|this\s+|that\s+)?(?:failing\s+tests?|broken\s+tests?|tests?|bug|error|issue|code|file|files|function|module|script|migration|branch|worktree|commit|patch|dependency|imports?)\b/i,
        trimmed
      ) ->
        true

      Regex.match?(
        ~r/^(?:please\s+)?fix\s+(?:the\s+|this\s+|that\s+)?(?:failing\s+test|broken\s+test|bug|error|type\s+error|compile\s+error|lint\s+error)\b/i,
        trimmed
      ) ->
        true

      Regex.match?(
        ~r{^(?:please\s+)?(?:edit|update|modify|patch|fix|delete|remove|refactor)\s+`?[\w./-]+\.(?:ex|exs|ts|tsx|js|jsx|py|rb|rs|go|sql|json|yaml|yml|toml|html|css|sh)`?\b}i,
        trimmed
      ) ->
        true

      true ->
        false
    end
  end

  defp implementation_request?(_), do: false

  defp extract_title(body, fallback) do
    case Regex.run(~r/(?:about|for)\s+(.{3,64})/i, body) do
      [_, rest] -> rest |> String.trim() |> String.trim_trailing(".") |> String.slice(0, 64)
      _ -> fallback
    end
  end
end
