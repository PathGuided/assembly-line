defmodule FactoryHarnessUi.Proactive.SemanticLint do
  @moduledoc """
  Post-merge and post-research semantic lint job.

  When a thread merges (`status == "merged"`) or a workspace Research Topic
  receives updated synthesis, scans sibling active threads' `summary.md` and
  `notes.md` for claims or assumptions that may now be invalidated or
  superseded.

  Safety & calm guarantees:
  - Stage 0 deterministic overlap filter ($0): skips unrelated threads and
    threads already marked `Still true: no`.
  - Protected by `Proactive.QuotaGuard` on background (`"event"`) triggers.
  - NEVER silently mutates another thread's `summary.md` or `notes.md`; places
    a cited `Proactive.Draft` with a 1-click `update_knowledge` offer in that
    sibling thread's quiet Scout Review Tray.
  """

  alias FactoryHarnessUi.{
    Proactive,
    Repo,
    ResearchTopics,
    ThreadKnowledge,
    Threads,
    UtilityModel,
    Workspaces
  }

  alias FactoryHarnessUi.Proactive.{Draft, QuotaGuard, Run}
  alias FactoryHarnessUi.Threads.Thread
  alias FactoryHarnessUi.Workspaces.Workspace

  @stop_words MapSet.new(~w(
    this that with from into have been were will would could should about
    there their where which while after before under over more less than
    when then also only just make made using used thread summary notes todo
    workspace spec active true status landed where
  ))

  @doc """
  Scans active sibling threads in `merged_thread`'s workspace for `summary.md`
  or `notes.md` claims invalidated by `merged_thread`.

  Returns `{:ok, %{checked: n, flagged: [Draft.t()], skipped_quota?: boolean()}}`.
  """
  @spec lint_after_merge(Thread.t(), keyword()) :: {:ok, map()}
  def lint_after_merge(%Thread{} = merged_thread, opts \\ []) do
    workspace =
      Keyword.get(opts, :workspace) || Workspaces.get_workspace!(merged_thread.workspace_id)

    trigger = Keyword.get(opts, :trigger, "event")
    model = Keyword.get(opts, :model) || Workspaces.effective_utility_model(workspace)

    case QuotaGuard.check(workspace, model, Keyword.put(opts, :trigger, trigger)) do
      {:error, {:quota_guarded, reason}} ->
        {:ok, %{checked: 0, flagged: [], skipped_quota?: true, reason: reason}}

      :ok ->
        docs = ThreadKnowledge.read_docs(merged_thread)

        change_context = %{
          source_kind: "merged_thread",
          source_ref: "##{merged_thread.slug}",
          source_title: merged_thread.title,
          pr_url: merged_thread.pr_url,
          summary_text: docs.summary || docs.notes || merged_thread.title,
          keywords:
            extract_keywords(
              "#{merged_thread.title} #{merged_thread.slug} #{docs.summary} #{docs.notes}"
            )
        }

        run_lint_scan(workspace, change_context, merged_thread.id, trigger, model, opts)
    end
  end

  @doc """
  Scans active threads in `workspace` for `summary.md` / `notes.md` claims
  invalidated by updated synthesis in `research/<slug>/`.
  """
  @spec lint_after_research_update(Workspace.t(), String.t(), keyword()) :: {:ok, map()}
  def lint_after_research_update(%Workspace{} = workspace, slug, opts \\ [])
      when is_binary(slug) do
    trigger = Keyword.get(opts, :trigger, "event")
    model = Keyword.get(opts, :model) || Workspaces.effective_utility_model(workspace)

    with :ok <- QuotaGuard.check(workspace, model, Keyword.put(opts, :trigger, trigger)),
         {:ok, topic} <- ResearchTopics.get_topic(workspace, slug) do
      summary_text =
        case ResearchTopics.read_document(workspace, slug, "summary.md") do
          {:ok, d} -> d.content
          _ -> topic.summary.gist || topic.title
        end

      change_context = %{
        source_kind: "research_topic",
        source_ref: "research/#{slug}",
        source_title: topic.title,
        pr_url: nil,
        summary_text: summary_text,
        keywords: extract_keywords("#{topic.title} #{slug} #{summary_text}")
      }

      run_lint_scan(workspace, change_context, nil, trigger, model, opts)
    else
      {:error, {:quota_guarded, reason}} ->
        {:ok, %{checked: 0, flagged: [], skipped_quota?: true, reason: reason}}

      {:error, _} ->
        {:ok, %{checked: 0, flagged: [], skipped_quota?: false}}
    end
  end

  # --- Core Scan ---

  defp run_lint_scan(workspace, change_ctx, exclude_thread_id, trigger, model, opts) do
    min_overlap = Keyword.get(opts, :min_keyword_overlap, 2)

    candidates =
      workspace.id
      |> Threads.list_threads(archived: :active)
      |> Enum.reject(&(&1.thread_type == "general" or &1.id == exclude_thread_id))
      |> Enum.flat_map(fn sibling ->
        docs = ThreadKnowledge.read_docs(sibling)
        parsed = ThreadKnowledge.parse_summary(docs.summary)
        combined = "#{sibling.title}\n#{docs.summary || ""}\n#{docs.notes || ""}"

        cond do
          is_nil(docs.summary) and is_nil(docs.notes) ->
            []

          parsed.still_true == false ->
            []

          true ->
            sib_kw = extract_keywords(combined)
            overlap = MapSet.intersection(change_ctx.keywords, sib_kw) |> MapSet.to_list()
            explicit_ref? = String.contains?(combined, change_ctx.source_ref)

            if explicit_ref? or length(overlap) >= min_overlap do
              [%{thread: sibling, docs: docs, overlap: overlap, explicit_ref?: explicit_ref?}]
            else
              []
            end
        end
      end)

    flagged =
      Enum.flat_map(candidates, fn cand ->
        case evaluate_sibling(workspace, cand, change_ctx, trigger, model, opts) do
          {:flagged, %Draft{} = draft} -> [draft]
          :clean -> []
        end
      end)

    {:ok, %{checked: length(candidates), flagged: flagged, skipped_quota?: false}}
  end

  defp evaluate_sibling(workspace, cand, change_ctx, trigger, model, opts) do
    started_ms = System.monotonic_time(:millisecond)
    sibling = cand.thread

    sys =
      """
      You are a Semantic Lint checker for PathGuided Assembly Line.
      Determine whether a newly committed change (`source`) invalidates or supersedes
      any stated claim or assumption in a sibling thread's `summary.md` or `notes.md`.
      Only flag concrete, verifiable contradictions or supersessions — NEVER flag mere topic overlap.

      Reply ONLY with strict JSON:
      {
        "invalidated": true | false,
        "target_file": "summary.md" | "notes.md",
        "stale_claim": "Exact outdated claim in the sibling doc",
        "reason": "1-2 sentence explanation of why the merged change invalidates it",
        "proposed_patch": "Concise Markdown note or updated status line to append"
      }
      """
      |> String.trim()

    user =
      Jason.encode!(%{
        "source" => %{
          "kind" => change_ctx.source_kind,
          "ref" => change_ctx.source_ref,
          "title" => change_ctx.source_title,
          "summary" => String.slice(change_ctx.summary_text || "", 0, 2_000)
        },
        "sibling" => %{
          "slug" => sibling.slug,
          "title" => sibling.title,
          "summary_md" => String.slice(cand.docs.summary || "", 0, 1_800),
          "notes_md" => String.slice(cand.docs.notes || "", 0, 1_800)
        }
      })

    decision =
      case UtilityModel.complete(
             workspace,
             sys,
             user,
             opts |> Keyword.put(:model, model) |> Keyword.put_new(:max_tokens, 450)
           ) do
        {:ok, %{content: content, model: used}} ->
          case decode_json(content) do
            {:ok, %{"invalidated" => true} = map} ->
              {:invalidated, map, used}

            {:ok, %{"invalidated" => false} = map} ->
              {:clean, map["reason"] || "No conflict", used}

            _ ->
              {:clean, "Unparseable lint output", used}
          end

        {:error, reason} ->
          {:clean, "Semantic lint skipped (#{inspect(reason)})", model}
      end

    duration_ms = max(System.monotonic_time(:millisecond) - started_ms, 0)

    case decision do
      {:invalidated, map, used_model} ->
        target_file =
          if map["target_file"] in ["summary.md", "notes.md"],
            do: map["target_file"],
            else: "summary.md"

        stale_claim = String.trim(to_string(map["stale_claim"] || ""))

        reason =
          String.trim(
            to_string(map["reason"] || "Potentially superseded by #{change_ctx.source_ref}.")
          )

        proposed_patch =
          case map["proposed_patch"] do
            p when is_binary(p) and p != "" ->
              String.trim(p)

            _ ->
              "## Semantic Lint Note (#{change_ctx.source_ref})\n- **Still true:** needs review — #{reason}"
          end

        {:ok, run} =
          %Run{}
          |> Run.changeset(%{
            workspace_id: workspace.id,
            thread_id: sibling.id,
            trigger: trigger,
            outcome: "draft_created",
            stage_reached: 3,
            delta_summary: "Semantic lint triggered by #{change_ctx.source_ref}",
            scout_model: used_model,
            skeptic_model: used_model,
            duration_ms: duration_ms,
            reason: reason
          })
          |> Repo.insert()

        {:ok, draft} =
          %Draft{}
          |> Draft.changeset(%{
            workspace_id: workspace.id,
            thread_id: sibling.id,
            run_id: run.id,
            status: "pending",
            title: "Stale claim check: #{change_ctx.source_ref} may affect #{target_file}",
            why_now:
              "#{change_ctx.source_ref} (#{change_ctx.source_title}) was committed and overlaps with #{target_file}.",
            insight_markdown: "**Potentially stale claim:** #{stale_claim}\n\n**Why:** #{reason}",
            affected_item: "#{target_file}: #{String.slice(stale_claim, 0, 120)}",
            cited_evidence: %{
              "items" => [
                %{
                  "kind" =>
                    if(change_ctx.source_kind == "research_topic", do: "research", else: "thread"),
                  "ref" => change_ctx.source_ref,
                  "excerpt" => String.slice(change_ctx.summary_text || "", 0, 180)
                },
                %{
                  "kind" => "file",
                  "ref" => target_file,
                  "excerpt" => String.slice(stale_claim, 0, 180)
                }
              ]
            },
            uncertainty: "Semantic lint is advisory; verify before marking claims superseded.",
            proposed_offers: %{
              "items" => [
                %{
                  "kind" => "update_knowledge",
                  "label" => "Append lint note to #{target_file}",
                  "target_file" => target_file,
                  "proposed_content" => proposed_patch
                },
                %{
                  "kind" => "discuss_in_thread",
                  "label" => "Review staleness in side thread",
                  "seed_prompt" =>
                    "Does #{change_ctx.source_ref} invalidate our assumption in #{target_file}?"
                }
              ]
            },
            verifier_notes: "Flagged by post-merge semantic lint.",
            scout_model: used_model,
            skeptic_model: used_model
          })
          |> Repo.insert()

        _ = run |> Run.changeset(%{draft_id: draft.id}) |> Repo.update()
        Proactive.broadcast_updated(workspace.id, sibling.id)
        {:flagged, draft}

      {:clean, reason, used_model} ->
        _ =
          %Run{}
          |> Run.changeset(%{
            workspace_id: workspace.id,
            thread_id: sibling.id,
            trigger: trigger,
            outcome: "not_actionable",
            stage_reached: 1,
            delta_summary: "Semantic lint triggered by #{change_ctx.source_ref}",
            scout_model: used_model,
            duration_ms: duration_ms,
            reason: reason
          })
          |> Repo.insert()

        :clean
    end
  end

  @doc false
  def extract_keywords(text) when is_binary(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9_]+/, " ")
    |> String.split(" ", trim: true)
    |> Enum.filter(&(byte_size(&1) >= 4 and not MapSet.member?(@stop_words, &1)))
    |> MapSet.new()
  end

  def extract_keywords(_), do: MapSet.new()

  defp decode_json(raw) when is_binary(raw) do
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
