defmodule FactoryHarnessUi.Proactive.Pipeline do
  @moduledoc """
  4-stage gated Proactive Scout pipeline for a single opted-in thread:

  - **Stage 0 ($0 deterministic):** Snooze check, `todo.md` due-date & watch
    detector, and SHA-256 fingerprint over *committed* workspace artifacts only
    (explicitly excluding `proactive_drafts`, `proactive_runs`, and compaction).
  - **Stage 1 (System One Gatekeeper):** Fast `UtilityModel.decide/4` (or JSON
    gate) deciding whether committed changes warrant a scout pass.
  - **Stage 2 (Budgeted Read-Only Scout):** Bounded read-only tool loop (up to
    4 rounds) over `Toolbox` + ready `read_only` `UserTools` (never `write`
    tools, never repo mutations), producing 0 or 1 cited Insight & Offer draft.
  - **Stage 3 (Cross-Model Skeptic):** Independent verifier on a different
    model/tier enforcing citation presence, non-duplication against `summary.md`,
    `[x] todo.md`, and prior dismissals, and high signal-to-noise bar.
  """

  alias FactoryHarnessUi.{
    Models,
    Proactive,
    Repo,
    ResearchTopics,
    Threads,
    ThreadKnowledge,
    Toolbox,
    UtilityModel,
    WorkspaceDocs,
    WorkspaceIndex,
    Workspaces
  }

  alias FactoryHarnessUi.Proactive.{Config, Draft, QuotaGuard, Run}
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUi.Threads.Thread

  @max_scout_tool_rounds 4
  @gatekeeper_threshold 0.6

  @doc """
  Executes the 4-stage proactive pipeline for `thread`.

  Returns `{:ok, %{run: %Run{}, draft: %Draft{} | nil}}`.
  """
  @spec run(Thread.t(), keyword()) ::
          {:ok, %{run: Run.t(), draft: Draft.t() | nil}} | {:error, term()}
  def run(%Thread{} = thread, opts \\ []) do
    # A manual request and a scheduled sweep must not duplicate a paid run.
    case :global.trans(
           {{__MODULE__, thread.id}, self()},
           fn -> dispatch(thread.id, opts) end,
           [node()],
           0
         ) do
      :aborted -> {:error, :already_running}
      result -> result
    end
  end

  defp dispatch(thread_id, opts) do
    now = Keyword.get(opts, :now, DateTime.utc_now()) |> DateTime.truncate(:second)
    trigger = Keyword.get(opts, :trigger, "manual")
    config = Proactive.get_or_default_config(thread_id)

    with true <- trigger != "scheduled" or Config.due?(config, now),
         %Thread{archived_at: nil, thread_type: type} = thread when type != "general" <-
           Threads.get_thread(thread_id),
         workspace <- Workspaces.get_workspace(thread.workspace_id),
         true <- DocBridge.writable?(workspace) do
      started_ms = System.monotonic_time(:millisecond)

      try do
        check_sources(workspace, thread, config, trigger, now, opts, started_ms)
      catch
        {:scout_paused, stage} ->
          record_quiet(
            workspace,
            thread,
            trigger,
            "deferred",
            stage,
            config.last_source_digest,
            "The thread, account or schedule changed.",
            started_ms
          )
      end
    else
      _ -> {:error, :not_eligible}
    end
  end

  # A scheduled run can spend time reading files or waiting on a prior
  # completion. Recheck permission before sending any more data.
  defp ensure_active!(thread, opts, stage) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    with %Thread{archived_at: nil} = current <- Threads.get_thread(thread.id),
         true <- DocBridge.writable?(Workspaces.get_workspace(current.workspace_id)),
         true <-
           opts[:trigger] != "scheduled" or
             Config.active?(Proactive.get_or_default_config(thread.id), now) do
      :ok
    else
      _ -> throw({:scout_paused, stage})
    end
  end

  defp check_sources(workspace, thread, config, trigger, now, opts, started_ms) do
    force? = trigger == "manual" and Keyword.get(opts, :force, false)

    # --- Stage 0: Deterministic Change & Due-Date Detector ($0) ---
    case detect_stage0(workspace, thread, config, now, force?, opts) do
      {:deferred, reason} ->
        record_quiet(
          workspace,
          thread,
          trigger,
          "deferred",
          0,
          config.last_source_digest,
          reason,
          started_ms
        )

      {:no_change, digest} ->
        _ = Proactive.upsert_config(thread.id, %{last_checked_at: now})

        record_quiet(
          workspace,
          thread,
          trigger,
          "no_change",
          0,
          digest,
          "No committed changes or due watch dates since last check.",
          started_ms
        )

      {:changed, snapshot} ->
        # Charge cadence on an attempt, but keep failed input eligible for the
        # next check by advancing its source digest only after a decision.
        ensure_active!(thread, opts, 0)

        with {:ok, _} <- Proactive.upsert_config(thread.id, %{last_checked_at: now}) do
          run_stages_1_to_3(workspace, thread, config, snapshot, trigger, now, started_ms, opts)
        end
    end
  end

  @doc """
  Parses unchecked `- [ ]` watch items and due dates (`after YYYY-MM-DD`,
  `by YYYY-MM-DD`, `reopen if ...`) from a thread's `todo.md`.
  """
  @spec parse_watch_items(String.t() | nil, DateTime.t()) :: %{
          open_items: [map()],
          due_items: [map()],
          done_items: [String.t()]
        }
  def parse_watch_items(nil, _now), do: %{open_items: [], due_items: [], done_items: []}

  def parse_watch_items(todo_md, %DateTime{} = now) when is_binary(todo_md) do
    today = DateTime.to_date(now)
    items = WorkspaceDocs.parse_todo_items(todo_md)

    done_items =
      items
      |> Enum.filter(& &1.checked?)
      |> Enum.map(& &1.text)

    open_items =
      items
      |> Enum.reject(& &1.checked?)
      |> Enum.map(fn item ->
        due_date = extract_watch_date(item.text)
        due? = match?(%Date{}, due_date) and Date.compare(due_date, today) != :gt

        %{
          text: item.text,
          due_date: due_date,
          due?: due?,
          has_condition?: Regex.match?(~r/\((?:after|by|reopen if|when|until)\b/i, item.text)
        }
      end)

    %{
      open_items: open_items,
      due_items: Enum.filter(open_items, & &1.due?),
      done_items: done_items
    }
  end

  # --- Stage 0 Implementation ---

  defp detect_stage0(workspace, thread, config, now, force?, opts) do
    cond do
      not force? and match?(%DateTime{}, config.snoozed_until) and
          DateTime.compare(config.snoozed_until, now) == :gt ->
        {:deferred, "Snoozed until #{DateTime.to_iso8601(config.snoozed_until)}"}

      true ->
        initiatives_md = WorkspaceDocs.read_initiatives(workspace)
        thread_docs = ThreadKnowledge.read_docs(thread)
        watches = parse_watch_items(thread_docs.todo, now)
        index = WorkspaceIndex.build(workspace, exclude_thread_id: thread.id)

        linked_research =
          workspace
          |> ResearchTopics.list_topics()
          |> Enum.filter(fn t ->
            Enum.any?(t.used_by, fn l -> l.slug == thread.slug or l.id == to_string(thread.id) end) or
              String.contains?(thread_docs.notes || "", "research/#{t.slug}") or
              String.contains?(thread_docs.summary || "", "research/#{t.slug}")
          end)

        repo_heads = read_repo_heads(workspace, thread, opts)
        dismissals = Proactive.list_recent_dismissals(thread.id)

        # Deterministic SHA-256 strictly over committed artifacts (never proactive_drafts/runs)
        fingerprint_payload =
          Jason.encode!(%{
            initiatives: initiatives_md,
            summary: thread_docs.summary,
            notes: thread_docs.notes,
            todo: thread_docs.todo,
            due_items: Enum.map(watches.due_items, & &1.text),
            sibling_summaries:
              Enum.map(index.threads, fn t ->
                %{slug: t.slug, status: t.summary_status, still_true: t.still_true, gist: t.gist}
              end),
            research:
              Enum.map(index.research_topics, fn r ->
                %{
                  slug: r.slug,
                  gist: r.summary.gist,
                  sources: r.source_count,
                  updated: r.updated_at
                }
              end),
            repo_heads: repo_heads,
            standing_brief: config.standing_brief || ""
          })

        digest = :crypto.hash(:sha256, fingerprint_payload) |> Base.encode16(case: :lower)

        cond do
          not force? and config.last_source_digest == digest ->
            {:no_change, digest}

          true ->
            delta_summary = build_delta_summary(watches, linked_research, index, repo_heads)

            {:changed,
             %{
               digest: digest,
               delta_summary: delta_summary,
               initiatives_md: initiatives_md,
               thread_docs: thread_docs,
               watches: watches,
               index: index,
               linked_research: linked_research,
               repo_heads: repo_heads,
               dismissals: dismissals
             }}
        end
    end
  end

  defp extract_watch_date(text) do
    case Regex.run(~r/\b(?:after|by|on|until)\s+(\d{4}-\d{2}-\d{2})\b/i, text) do
      [_, iso] ->
        case Date.from_iso8601(iso) do
          {:ok, d} -> d
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp read_repo_heads(workspace, thread, opts) do
    if fun = Keyword.get(opts, :repo_heads_fun) do
      fun.(workspace, thread)
    else
      repos =
        (workspace.repo_paths || [])
        |> Enum.filter(&(is_binary(&1) and &1 != "" and File.exists?(Path.join(&1, ".git"))))
        |> Enum.uniq()

      Map.new(repos, fn repo ->
        head =
          case System.cmd("git", ["rev-parse", "HEAD"], cd: repo, stderr_to_stdout: true) do
            {out, 0} -> String.trim(out)
            _ -> nil
          end

        {Path.basename(repo), head}
      end)
    end
  end

  defp build_delta_summary(watches, linked_research, index, repo_heads) do
    parts =
      [
        if(watches.due_items != [],
          do: "Due todo items: " <> Enum.map_join(watches.due_items, "; ", & &1.text)
        ),
        if(watches.open_items != [], do: "#{length(watches.open_items)} open todo item(s)"),
        if(linked_research != [],
          do: "Linked research: " <> Enum.map_join(linked_research, ", ", &"research/#{&1.slug}")
        ),
        if(index.threads != [], do: "#{length(index.threads)} active sibling thread(s)"),
        if(map_size(repo_heads) > 0,
          do:
            "Repo HEADs: " <>
              Enum.map_join(repo_heads, ", ", fn {k, v} ->
                "#{k}@#{String.slice(to_string(v), 0, 7)}"
              end)
        )
      ]
      |> Enum.reject(&is_nil/1)

    Enum.join(parts, " · ")
  end

  # --- Stages 1 → 2 → 3 ---

  defp run_stages_1_to_3(workspace, thread, config, snapshot, trigger, now, started_ms, opts) do
    target_model =
      Keyword.get(opts, :scout_model) ||
        thread.conversation_model ||
        Workspaces.effective_conversation_model(workspace)

    case QuotaGuard.check(workspace, target_model, Keyword.put(opts, :trigger, trigger)) do
      {:error, {:quota_guarded, guard_reason}} ->
        record_quiet(
          workspace,
          thread,
          trigger,
          "budget_exhausted",
          0,
          snapshot.digest,
          guard_reason,
          started_ms
        )

      :ok ->
        execute_stages_1_to_3(workspace, thread, config, snapshot, trigger, now, started_ms, opts)
    end
  end

  defp execute_stages_1_to_3(workspace, thread, config, snapshot, trigger, now, started_ms, opts) do
    # Stage 1: System One Gatekeeper
    case run_gatekeeper(workspace, thread, config, snapshot, opts) do
      {:skip, gate_model, reason} ->
        advance_cursor(thread.id, snapshot.digest, now)

        record_run(%{
          workspace_id: workspace.id,
          thread_id: thread.id,
          trigger: trigger,
          outcome: "not_actionable",
          stage_reached: 1,
          source_digest: snapshot.digest,
          delta_summary: snapshot.delta_summary,
          gatekeeper_model: gate_model,
          duration_ms: elapsed_ms(started_ms),
          reason: reason
        })

      {:proceed, gate_model, gate_reason} ->
        # Stage 2: Budgeted Read-Only Scout / Researcher
        case run_scout(workspace, thread, config, snapshot, gate_reason, opts) do
          {:no_insight, scout_model, tool_calls, reason} ->
            advance_cursor(thread.id, snapshot.digest, now)

            record_run(%{
              workspace_id: workspace.id,
              thread_id: thread.id,
              trigger: trigger,
              outcome: "not_actionable",
              stage_reached: 2,
              source_digest: snapshot.digest,
              delta_summary: snapshot.delta_summary,
              gatekeeper_model: gate_model,
              scout_model: scout_model,
              tool_calls_count: tool_calls,
              duration_ms: elapsed_ms(started_ms),
              reason: reason
            })

          {:ok, candidate, scout_model, tool_calls, gathered_evidence} ->
            # Stage 3: Cross-Model Skeptic Verifier
            case run_skeptic(
                   workspace,
                   thread,
                   snapshot,
                   candidate,
                   scout_model,
                   gathered_evidence,
                   opts
                 ) do
              {:approve, skeptic_model, notes} ->
                persist_approved_draft(
                  workspace,
                  thread,
                  trigger,
                  snapshot,
                  candidate,
                  gate_model,
                  scout_model,
                  skeptic_model,
                  notes,
                  tool_calls,
                  now,
                  started_ms
                )

              {:reject, skeptic_model, reason} ->
                advance_cursor(thread.id, snapshot.digest, now)

                record_run(%{
                  workspace_id: workspace.id,
                  thread_id: thread.id,
                  trigger: trigger,
                  outcome: "suppressed_by_verifier",
                  stage_reached: 3,
                  source_digest: snapshot.digest,
                  delta_summary: snapshot.delta_summary,
                  gatekeeper_model: gate_model,
                  scout_model: scout_model,
                  skeptic_model: skeptic_model,
                  tool_calls_count: tool_calls,
                  duration_ms: elapsed_ms(started_ms),
                  reason: reason
                })
            end

          {:error, reason} ->
            record_run(%{
              workspace_id: workspace.id,
              thread_id: thread.id,
              trigger: trigger,
              outcome: "error",
              stage_reached: 2,
              source_digest: snapshot.digest,
              delta_summary: snapshot.delta_summary,
              gatekeeper_model: gate_model,
              duration_ms: elapsed_ms(started_ms),
              reason: inspect(reason)
            })
        end

      {:error, reason} ->
        record_run(%{
          workspace_id: workspace.id,
          thread_id: thread.id,
          trigger: trigger,
          outcome: "error",
          stage_reached: 1,
          source_digest: snapshot.digest,
          delta_summary: snapshot.delta_summary,
          duration_ms: elapsed_ms(started_ms),
          reason: inspect(reason)
        })
    end
  end

  # --- Stage 1: System One Gatekeeper ---

  defp run_gatekeeper(workspace, thread, config, snapshot, opts) do
    gate_model =
      Keyword.get(opts, :gatekeeper_model) || Workspaces.effective_decision_model(workspace)

    state = %{
      "thread" => %{"slug" => thread.slug, "title" => thread.title, "type" => thread.thread_type},
      "standing_brief" => config.standing_brief || "",
      "initiatives" => String.slice(snapshot.initiatives_md || "", 0, 1_000),
      "summary" => String.slice(snapshot.thread_docs.summary || "", 0, 1_000),
      "open_todos" => Enum.map(snapshot.watches.open_items, & &1.text),
      "due_todos" => Enum.map(snapshot.watches.due_items, & &1.text),
      "delta_summary" => snapshot.delta_summary,
      "prior_dismissals" =>
        Enum.map(snapshot.dismissals, fn d ->
          %{"title" => d.title, "reason" => d.dismiss_reason}
        end)
    }

    if Models.decision_model?(gate_model) do
      questions = %{
        "actionable" => %{
          "type" => "noul",
          "instructions" =>
            "Does this workspace/thread state contain a concrete, actionable change, due watch item, invalidated assumption, or high-value research opportunity worth investigating for this thread right now?",
          "criteria" => %{
            "true" =>
              "A due todo watch date arrived, a sibling thread/research update affects an open todo or summary.md assumption, or there is a clear risk/opportunity not previously dismissed.",
            "false" =>
              "Routine noise, already settled/dismissed, or nothing concrete to help with."
          }
        }
      }

      case UtilityModel.decide(workspace, state, questions, Keyword.put(opts, :model, gate_model)) do
        {:ok, %{answers: %{"actionable" => ans}, model: used}} ->
          prob = decision_prob(ans)

          if prob >= @gatekeeper_threshold do
            {:proceed, used, "Gatekeeper actionable (p=#{Float.round(prob, 2)})"}
          else
            {:skip, used, "Gatekeeper marked not actionable (p=#{Float.round(prob, 2)})"}
          end

        {:ok, _} ->
          {:error, :missing_gatekeeper_answer}

        {:error, reason} ->
          {:error, reason}
      end
    else
      sys =
        """
        You are the Stage 1 Gatekeeper for a calm Proactive Thread Scout.
        Decide if the thread's committed changes or due todo items warrant a read-only scout pass.
        Avoid nagging about dismissed topics or settled items.
        Reply ONLY with strict JSON: {"actionable": true | false, "reason": "short reason"}
        """
        |> String.trim()

      case UtilityModel.complete(
             workspace,
             sys,
             Jason.encode!(state),
             opts |> Keyword.put(:model, gate_model) |> Keyword.put_new(:max_tokens, 200)
           ) do
        {:ok, %{content: content, model: used}} ->
          case decode_json_object(content) do
            {:ok, %{"actionable" => true} = map} ->
              {:proceed, used, text(map["reason"]) || "Actionable change detected"}

            {:ok, %{"actionable" => false} = map} ->
              {:skip, used, text(map["reason"]) || "Not actionable"}

            _ ->
              {:skip, used, "Ambiguous gatekeeper response; staying quiet"}
          end

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  defp decision_prob(%{"probability" => p}) when is_number(p), do: p / 1
  defp decision_prob(%{"value" => true}), do: 1.0
  defp decision_prob(%{"value" => false}), do: 0.0
  defp decision_prob(true), do: 1.0
  defp decision_prob(p) when is_number(p), do: p / 1
  defp decision_prob(_), do: 0.0

  # --- Stage 2: Budgeted Read-Only Scout ---

  defp run_scout(workspace, thread, config, snapshot, gate_reason, opts) do
    scout_model =
      Keyword.get(opts, :scout_model) ||
        thread.conversation_model ||
        Workspaces.effective_conversation_model(workspace)

    # Strictly read-only tools (built-ins + ready read_only UserTools; NEVER write tools!)
    tools =
      if Keyword.get(opts, :enable_tools, true) and Models.supports_tools?(scout_model) do
        Toolbox.conversation_tool_definitions(workspace)
      else
        []
      end

    system_prompt =
      """
      You are the Read-Only Proactive Scout for channel ##{thread.slug} (#{thread.title}) in workspace "#{workspace.name}".

      STRICT CONTRACT:
      - You may ONLY inspect read-only workspace artifacts, repos, research topics, and read_only user tools.
      - NEVER propose editing code directly or acting unilaterally. You research, synthesize, and OFFER concrete next steps.
      - Every claim MUST be backed by concrete `cited_evidence` (file:line, research/<slug>, #thread-slug, commit, or source URL + date).
      - Never repeat previously dismissed insights.
      - If on deeper inspection there is nothing genuinely high-value to offer, return {"actionable": false, "reason": "..."}.

      When you DO have a high-signal insight, return ONLY strict JSON (no fences):
      {
        "actionable": true,
        "title": "Short crisp title (<= 80 chars)",
        "why_now": "1-2 sentences explaining what changed or became due right now",
        "insight_markdown": "Concise grounded Markdown synthesis (3-8 lines)",
        "affected_item": "Exact todo.md line, summary.md assumption, or initiative name",
        "cited_evidence": [
          {"kind": "file|thread|research|url|commit", "ref": "exact ref", "excerpt": "brief supporting quote/fact"}
        ],
        "uncertainty": "Honest caveats or unknowns",
        "proposed_offers": [
          {
            "kind": "update_knowledge" | "discuss_in_thread" | "start_new_channel",
            "label": "Short button label",
            "description": "What accepting this offer will do",
            "target_file": "notes.md|todo.md|summary.md (for update_knowledge)",
            "proposed_content": "Markdown snippet to append (for update_knowledge)",
            "seed_prompt": "Opening prompt (for discuss_in_thread)",
            "channel_type": "spec|design|research (for start_new_channel)",
            "channel_title": "Suggested channel title (for start_new_channel)"
          }
        ]
      }
      """
      |> String.trim()

    user_prompt =
      [
        "Gatekeeper trigger: #{gate_reason}",
        if((config.standing_brief || "") != "",
          do: "## Standing Brief\n#{config.standing_brief}"
        ),
        if((snapshot.initiatives_md || "") != "",
          do: "## Workspace Initiatives\n" <> String.slice(snapshot.initiatives_md, 0, 1_500)
        ),
        if(snapshot.thread_docs.summary,
          do:
            "## Current Thread summary.md\n" <>
              String.slice(snapshot.thread_docs.summary, 0, 1_500)
        ),
        if(snapshot.thread_docs.todo,
          do: "## Current Thread todo.md\n" <> String.slice(snapshot.thread_docs.todo, 0, 1_500)
        ),
        if(snapshot.thread_docs.notes,
          do: "## Current Thread notes.md\n" <> String.slice(snapshot.thread_docs.notes, 0, 2_000)
        ),
        "## Workspace Index\n" <> WorkspaceIndex.to_markdown(snapshot.index, max_bytes: 3_500),
        if(snapshot.dismissals != [],
          do:
            "## Previously Dismissed (DO NOT REPEAT)\n" <>
              Enum.map_join(snapshot.dismissals, "\n", &"- #{&1.title} (#{&1.dismiss_reason})")
        )
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join("\n\n")

    initial_messages = [
      %{"role" => "system", "content" => system_prompt},
      %{"role" => "user", "content" => user_prompt}
    ]

    case run_scout_tool_loop(
           scout_model,
           initial_messages,
           tools,
           %{workspace: workspace, thread: thread},
           opts,
           0,
           []
         ) do
      {:ok, %{content: content, model: used, tool_calls_count: calls, gathered: gathered}} ->
        case decode_json_object(content) do
          {:ok, %{"actionable" => false} = map} ->
            {:no_insight, used, calls, text(map["reason"]) || "Scout found nothing actionable"}

          {:ok, %{"title" => title, "why_now" => why_now} = map}
          when is_binary(title) and title != "" and is_binary(why_now) and why_now != "" ->
            if text(title) && text(why_now) && text(Map.get(map, "insight_markdown", why_now)) do
              {:ok, normalize_candidate(map), used, calls, gathered}
            else
              {:error, :invalid_candidate}
            end

          _ ->
            {:no_insight, used, calls, "Scout returned non-actionable or malformed output"}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp run_scout_tool_loop(model, messages, tools, ctx, opts, round, gathered) do
    call_opts =
      opts
      |> Keyword.put(:model, model)
      |> Keyword.put(:messages, messages)
      |> Keyword.put(:tools, if(round < @max_scout_tool_rounds, do: tools, else: []))
      |> Keyword.put_new(:max_tokens, 1_400)

    ensure_active!(ctx.thread, opts, if(round == 0, do: 1, else: 2))

    case UtilityModel.complete_message(ctx.workspace, "", "", call_opts) do
      {:ok, %{tool_calls: calls} = msg}
      when is_list(calls) and calls != [] and round < @max_scout_tool_rounds ->
        assistant_msg = %{
          "role" => "assistant",
          "content" => msg.content || "",
          "tool_calls" => calls
        }

        {tool_messages, new_gathered} =
          Enum.map_reduce(calls, gathered, fn call, acc ->
            name = get_in(call, ["function", "name"]) || ""
            args = decode_args(get_in(call, ["function", "arguments"]))

            prior_calls = Enum.count(acc, &(&1.tool == name))

            result =
              if Enum.any?(tools, &(get_in(&1, ["function", "name"]) == name)) do
                ensure_active!(ctx.thread, opts, 2)
                Toolbox.execute_read_tool(name, args, Map.put(ctx, :prior_calls, prior_calls))
              else
                {:error, :tool_not_offered}
              end

            result_str =
              case result do
                {:ok, data} -> Jason.encode!(data)
                {:error, err} -> Jason.encode!(%{error: inspect(err)})
              end

            tool_msg = %{
              "role" => "tool",
              "tool_call_id" => call["id"] || "scout_call_#{round}",
              "content" => String.slice(result_str, 0, 8_000)
            }

            {tool_msg,
             [%{tool: name, args: args, excerpt: String.slice(result_str, 0, 500)} | acc]}
          end)

        run_scout_tool_loop(
          model,
          messages ++ [assistant_msg | tool_messages],
          tools,
          ctx,
          opts,
          round + 1,
          new_gathered
        )

      {:ok, %{content: content, model: used}} when is_binary(content) and content != "" ->
        {:ok,
         %{
           content: content,
           model: used,
           tool_calls_count: length(gathered),
           gathered: Enum.reverse(gathered)
         }}

      {:error, reason} ->
        {:error, reason}

      _ ->
        {:error, :empty_scout_response}
    end
  end

  defp text(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      normalized -> normalized
    end
  end

  defp text(_), do: nil

  defp normalize_candidate(map) do
    evidence =
      map
      |> Map.get("cited_evidence", [])
      |> List.wrap()
      |> Enum.filter(&(is_map(&1) and is_binary(&1["ref"]) and String.trim(&1["ref"]) != ""))
      |> Enum.take(8)
      |> Enum.map(
        &%{
          "ref" => String.trim(&1["ref"]),
          "kind" => text(&1["kind"]),
          "excerpt" => text(&1["excerpt"])
        }
      )

    offers =
      map
      |> Map.get("proposed_offers", [])
      |> List.wrap()
      |> Enum.filter(fn o ->
        is_map(o) and o["kind"] in ["update_knowledge", "discuss_in_thread", "start_new_channel"]
      end)
      |> Enum.take(3)

    offers =
      if offers == [] do
        [
          %{
            "kind" => "discuss_in_thread",
            "label" => "Discuss in thread",
            "description" => "Open a side thread to review this insight together.",
            "seed_prompt" => "Let's evaluate this scout finding: #{map["title"]}"
          }
        ]
      else
        offers
      end

    %{
      title: String.slice(String.trim(map["title"]), 0, 140),
      why_now: String.trim(map["why_now"]),
      insight_markdown: String.trim(map["insight_markdown"] || map["why_now"]),
      affected_item: text(map["affected_item"]),
      cited_evidence: evidence,
      uncertainty: text(map["uncertainty"]),
      proposed_offers: offers
    }
  end

  # --- Stage 3: Cross-Model Skeptic Verifier ---

  defp run_skeptic(workspace, thread, snapshot, candidate, scout_model, gathered, opts) do
    ensure_active!(thread, opts, 2)
    skeptic_model = pick_skeptic_model(workspace, thread, scout_model, opts)

    # Hard deterministic anti-hallucination gate: zero citations -> automatic suppress!
    cond do
      candidate.cited_evidence == [] ->
        {:reject, nil, "Draft contained no concrete cited_evidence."}

      is_nil(skeptic_model) ->
        {:reject, nil, "No independent skeptic model is configured."}

      true ->
        sys =
          """
          You are the Stage 3 Cross-Model Skeptic for a Proactive Thread Scout.
          Your job is to protect human attention from low-signal or hallucinated drafts.
          Verify:
          1. Citations are grounded and actually support the insight.
          2. The point is NOT already settled in summary.md / completed [x] todo.md items or previously dismissed.
          3. The insight is genuinely valuable enough to place in the user's review tray.

          Reply ONLY with strict JSON:
          {"approved": true | false, "reason": "concise verification notes"}
          """
          |> String.trim()

        user =
          Jason.encode!(%{
            "draft" => candidate,
            "thread_summary" => String.slice(snapshot.thread_docs.summary || "", 0, 1_500),
            "completed_todos" => snapshot.watches.done_items,
            "prior_dismissals" =>
              Enum.map(snapshot.dismissals, &%{title: &1.title, reason: &1.dismiss_reason}),
            "scout_tool_evidence" => gathered
          })

        case UtilityModel.complete(
               workspace,
               sys,
               user,
               opts |> Keyword.put(:model, skeptic_model) |> Keyword.put_new(:max_tokens, 300)
             ) do
          {:ok, %{model: ^scout_model}} ->
            {:reject, scout_model, "Scout and skeptic resolved to the same model."}

          {:ok, %{content: content, model: used}} ->
            case decode_json_object(content) do
              {:ok, %{"approved" => true} = map} ->
                {:approve, used, text(map["reason"]) || "Verified by cross-model skeptic."}

              {:ok, %{"approved" => false} = map} ->
                {:reject, used, text(map["reason"]) || "Suppressed by cross-model skeptic."}

              _ ->
                {:reject, used, "Skeptic returned invalid JSON; suppressing draft for safety."}
            end

          {:error, reason} ->
            {:reject, skeptic_model,
             "Skeptic unavailable (#{inspect(reason)}); suppressing draft."}
        end
    end
  end

  defp pick_skeptic_model(workspace, thread, scout_model, opts) do
    candidates =
      case Keyword.get(opts, :skeptic_model) do
        m when is_binary(m) and m != "" ->
          [m]

        _ ->
          [
            Workspaces.effective_judgement_model(workspace),
            Workspaces.effective_utility_model(workspace),
            thread.reviewer,
            Workspaces.effective_conversation_model(workspace)
          ]
      end

    Enum.find(candidates, fn m ->
      is_binary(m) and m != "" and not Models.decision_model?(m) and
        not String.starts_with?(m, ["pi:", "claude:", "codex:", "agy:"]) and
        String.replace(m, ~r/^(openrouter\/|opencode-go\/|deepseek:)/, "") != scout_model
    end)
  end

  # --- Persistence Helpers ---

  defp persist_approved_draft(
         workspace,
         thread,
         trigger,
         snapshot,
         candidate,
         gate_model,
         scout_model,
         skeptic_model,
         verifier_notes,
         tool_calls,
         now,
         started_ms
       ) do
    Repo.transact(
      fn ->
        with {:ok, run} <-
               %Run{}
               |> Run.changeset(%{
                 workspace_id: workspace.id,
                 thread_id: thread.id,
                 trigger: trigger,
                 outcome: "draft_created",
                 stage_reached: 3,
                 source_digest: snapshot.digest,
                 delta_summary: snapshot.delta_summary,
                 gatekeeper_model: gate_model,
                 scout_model: scout_model,
                 skeptic_model: skeptic_model,
                 tool_calls_count: tool_calls,
                 duration_ms: elapsed_ms(started_ms),
                 reason: verifier_notes
               })
               |> Repo.insert(),
             {:ok, draft} <-
               %Draft{}
               |> Draft.changeset(%{
                 workspace_id: workspace.id,
                 thread_id: thread.id,
                 run_id: run.id,
                 status: "pending",
                 title: candidate.title,
                 why_now: candidate.why_now,
                 insight_markdown: candidate.insight_markdown,
                 affected_item: candidate.affected_item,
                 cited_evidence: %{"items" => candidate.cited_evidence},
                 uncertainty: candidate.uncertainty,
                 proposed_offers: %{"items" => candidate.proposed_offers},
                 verifier_notes: verifier_notes,
                 scout_model: scout_model,
                 skeptic_model: skeptic_model
               })
               |> Repo.insert(),
             {:ok, run} <- run |> Run.changeset(%{draft_id: draft.id}) |> Repo.update(),
             {:ok, _} <- advance_cursor(thread.id, snapshot.digest, now) do
          {:ok, %{run: run, draft: draft}}
        end
      end,
      mode: :immediate
    )
  end

  defp record_quiet(workspace, thread, trigger, outcome, stage, digest, reason, started_ms) do
    record_run(%{
      workspace_id: workspace.id,
      thread_id: thread.id,
      trigger: trigger,
      outcome: outcome,
      stage_reached: stage,
      source_digest: digest,
      duration_ms: elapsed_ms(started_ms),
      reason: reason
    })
  end

  defp record_run(attrs) do
    {:ok, run} = %Run{} |> Run.changeset(attrs) |> Repo.insert()
    {:ok, %{run: run, draft: nil}}
  end

  defp advance_cursor(thread_id, digest, now) do
    Proactive.upsert_config(thread_id, %{last_source_digest: digest, last_checked_at: now})
  end

  defp elapsed_ms(started_ms), do: max(System.monotonic_time(:millisecond) - started_ms, 0)

  defp decode_args(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = map} -> map
      _ -> %{}
    end
  end

  defp decode_args(%{} = map), do: map
  defp decode_args(_), do: %{}

  defp decode_json_object(raw) when is_binary(raw) do
    cleaned =
      raw
      |> String.trim()
      |> String.replace(~r/\A```(?:json)?\s*\n/i, "")
      |> String.replace(~r/\n```\s*\z/, "")
      |> String.trim()

    case Jason.decode(cleaned) do
      {:ok, %{} = map} -> {:ok, map}
      _ -> :error
    end
  end
end
