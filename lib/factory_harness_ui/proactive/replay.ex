defmodule FactoryHarnessUi.Proactive.Replay do
  @moduledoc """
  Offline A/B/C replay evaluation harness for Proactive Thread Scouts.

  Replays historical workspace/thread snapshots across three strict ablation
  conditions to measure signal-to-noise before broad rollout:

  - **Condition A (`:a_raw_only`):** Raw thread messages and repo files only
    (no `summary.md`, no `research/<slug>/`, no `initiatives.md`, no `todo.md`
    watch conditions, no dismissal ledger).
  - **Condition B (`:b_with_synthesis`):** Adds `summary.md`, `notes.md`, and
    `research/<slug>/` synthesis (still no `initiatives.md`, no `todo.md`
    watches, no dismissal ledger).
  - **Condition C (`:c_full_stack`):** Full knowledge stack (`+ initiatives.md`,
    `+ todo.md` watch conditions & due dates, `+ prior dismissal ledger`, and
    Stage 3 Cross-Model Skeptic grounding/novelty guard).

  Scores precision, recall, F1, false-alarm rate, citation grounding rate,
  repeat-dismissal rate, and total estimated cost per condition.
  """

  import Ecto.Query, warn: false

  alias FactoryHarnessUi.{
    Proactive,
    Repo,
    ResearchTopics,
    ThreadKnowledge,
    Threads,
    UtilityModel,
    WorkspaceDocs
  }

  alias FactoryHarnessUi.Proactive.Draft
  alias FactoryHarnessUi.Workspaces.Workspace

  @conditions [:a_raw_only, :b_with_synthesis, :c_full_stack]

  @type condition :: :a_raw_only | :b_with_synthesis | :c_full_stack

  @type scenario :: %{
          required(:id) => String.t(),
          required(:title) => String.t(),
          required(:expected_actionable?) => boolean(),
          optional(:expected_evidence_refs) => [String.t()],
          optional(:previously_dismissed?) => boolean(),
          optional(:raw_messages) => [String.t()],
          optional(:repo_changes) => [String.t()],
          optional(:summary_md) => String.t() | nil,
          optional(:notes_md) => String.t() | nil,
          optional(:research_summaries) => [String.t()],
          optional(:initiatives_md) => String.t() | nil,
          optional(:todo_md) => String.t() | nil,
          optional(:prior_dismissals) => [map()]
        }

  def conditions, do: @conditions

  @doc """
  Builds the strictly ablated context map visible to `condition` for `scenario`.
  """
  @spec build_context_for_condition(map(), condition()) :: map()
  def build_context_for_condition(scenario, :a_raw_only) do
    %{
      condition: :a_raw_only,
      raw_messages: Map.get(scenario, :raw_messages, []),
      repo_changes: Map.get(scenario, :repo_changes, [])
    }
  end

  def build_context_for_condition(scenario, :b_with_synthesis) do
    build_context_for_condition(scenario, :a_raw_only)
    |> Map.merge(%{
      condition: :b_with_synthesis,
      summary_md: Map.get(scenario, :summary_md),
      notes_md: Map.get(scenario, :notes_md),
      research_summaries: Map.get(scenario, :research_summaries, [])
    })
  end

  def build_context_for_condition(scenario, :c_full_stack) do
    build_context_for_condition(scenario, :b_with_synthesis)
    |> Map.merge(%{
      condition: :c_full_stack,
      initiatives_md: Map.get(scenario, :initiatives_md),
      todo_md: Map.get(scenario, :todo_md),
      prior_dismissals: Map.get(scenario, :prior_dismissals, [])
    })
  end

  @doc """
  Runs all `scenarios` across Conditions A, B, and C and returns a structured
  evaluation report with per-condition metrics and comparative deltas.

  Options:
  - `:evaluator_fun` — `fn condition, scenario, context -> %{surfaced?: bool, cited_refs: [String.t()], repeated_dismissal?: bool, estimated_cost_usd: number(), reason: String.t()} end`
  - `:workspace` — optional `%Workspace{}` for live `UtilityModel` replay when `:evaluator_fun` is omitted
  - `:conditions` — subset of conditions to run (default all 3)
  """
  @spec run([scenario()], keyword()) :: {:ok, map()}
  def run(scenarios, opts \\ []) when is_list(scenarios) do
    conditions = Keyword.get(opts, :conditions, @conditions)
    evaluator = Keyword.get(opts, :evaluator_fun) || (&live_evaluate(&1, &2, &3, opts))

    results_by_condition =
      Map.new(conditions, fn cond_name ->
        outcomes =
          Enum.map(scenarios, fn scenario ->
            started = System.monotonic_time(:millisecond)
            ctx = build_context_for_condition(scenario, cond_name)
            raw_eval = evaluator.(cond_name, scenario, ctx)
            final_eval = apply_condition_guards(cond_name, scenario, raw_eval)
            duration_ms = max(System.monotonic_time(:millisecond) - started, 0)
            score_outcome(scenario, final_eval, duration_ms)
          end)

        {cond_name, %{outcomes: outcomes, metrics: aggregate_metrics(outcomes)}}
      end)

    deltas = %{
      c_vs_a:
        compute_delta(results_by_condition[:c_full_stack], results_by_condition[:a_raw_only]),
      c_vs_b:
        compute_delta(
          results_by_condition[:c_full_stack],
          results_by_condition[:b_with_synthesis]
        )
    }

    {:ok,
     %{
       scenario_count: length(scenarios),
       conditions: results_by_condition,
       deltas: deltas,
       generated_at: DateTime.utc_now() |> DateTime.truncate(:second)
     }}
  end

  @doc """
  Extracts replayable historical scenarios from real resolved `proactive_drafts`
  in `workspace` (accepted drafts = ground-truth actionable; dismissed drafts =
  ground-truth non-actionable).
  """
  @spec capture_scenarios_from_workspace(Workspace.t(), keyword()) :: [scenario()]
  def capture_scenarios_from_workspace(%Workspace{} = workspace, opts \\ []) do
    limit = Keyword.get(opts, :limit, 30)

    resolved_drafts =
      from(d in Draft,
        where: d.workspace_id == ^workspace.id and d.status in ["accepted", "dismissed"],
        order_by: [desc: d.resolved_at, desc: d.id],
        limit: ^limit
      )
      |> Repo.all()

    initiatives_md = WorkspaceDocs.read_initiatives(workspace)

    research_summaries =
      workspace
      |> ResearchTopics.list_topics()
      |> Enum.map(&"research/#{&1.slug}: #{&1.title} — #{&1.summary.gist}")

    Enum.flat_map(resolved_drafts, fn draft ->
      case Threads.get_thread(draft.thread_id) do
        nil ->
          []

        thread ->
          docs = ThreadKnowledge.read_docs(thread)

          raw_msgs =
            thread.id
            |> Threads.list_messages()
            |> Enum.take(-12)
            |> Enum.map(&"[#{&1.author}] #{String.slice(&1.body || "", 0, 240)}")

          dismissals =
            thread.id
            |> Proactive.list_recent_dismissals()
            |> Enum.reject(&(&1.id == draft.id))
            |> Enum.map(&%{title: &1.title, reason: &1.dismiss_reason})

          [
            %{
              id: "draft-#{draft.id}",
              title: draft.title,
              expected_actionable?: draft.status == "accepted",
              expected_evidence_refs: Enum.map(Draft.evidence_list(draft), & &1["ref"]),
              previously_dismissed?:
                draft.status == "dismissed" and draft.dismiss_reason == "already_done",
              raw_messages: raw_msgs,
              repo_changes: [],
              summary_md: docs.summary,
              notes_md: docs.notes,
              research_summaries: research_summaries,
              initiatives_md: initiatives_md,
              todo_md: docs.todo,
              prior_dismissals: dismissals
            }
          ]
      end
    end)
  end

  @doc "Renders a practitioner-readable Markdown A/B/C comparison report."
  @spec to_markdown(map()) :: String.t()
  def to_markdown(%{conditions: conditions, scenario_count: n, deltas: deltas}) do
    rows =
      @conditions
      |> Enum.filter(&Map.has_key?(conditions, &1))
      |> Enum.map_join("\n", fn cond_name ->
        m = conditions[cond_name].metrics

        "| `#{cond_name}` | #{m.tp} | #{m.fp} | #{m.fn} | #{m.tn} | #{pct(m.precision)} | #{pct(m.recall)} | #{pct(m.f1)} | #{pct(m.false_alarm_rate)} | #{pct(m.citation_grounding_rate)} | $#{Float.round(m.total_cost_usd, 4)} |"
      end)

    delta_line =
      case deltas[:c_vs_a] do
        %{f1_delta: f1_d, false_alarm_delta: fa_d} ->
          "- **C vs A:** F1 `#{signed_pct(f1_d)}`, False-alarm rate `#{signed_pct(fa_d)}`"

        _ ->
          ""
      end

    """
    # Proactive Scout A/B/C Replay Evaluation

    Scenarios evaluated: **#{n}**

    | Condition | TP | FP | FN | TN | Precision | Recall | F1 | False Alarms | Grounded | Est. Cost |
    |---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
    #{rows}

    #{delta_line}
    """
    |> String.trim()
    |> Kernel.<>("\n")
  end

  # --- Internals ---

  defp apply_condition_guards(:c_full_stack, _scenario, eval) do
    cited = List.wrap(eval[:cited_refs] || [])
    repeated? = eval[:repeated_dismissal?] == true

    cond do
      eval[:surfaced?] == true and cited == [] ->
        eval
        |> Map.put(:surfaced?, false)
        |> Map.put(:suppressed_reason, "stage3_no_citations")

      eval[:surfaced?] == true and repeated? ->
        eval
        |> Map.put(:surfaced?, false)
        |> Map.put(:suppressed_reason, "stage3_previously_dismissed")

      true ->
        eval
    end
  end

  defp apply_condition_guards(_cond, _scenario, eval), do: eval

  defp score_outcome(scenario, eval, duration_ms) do
    expected? = scenario.expected_actionable? == true
    surfaced? = eval[:surfaced?] == true
    cited_refs = List.wrap(eval[:cited_refs] || [])
    expected_refs = List.wrap(Map.get(scenario, :expected_evidence_refs, []))

    classification =
      case {expected?, surfaced?} do
        {true, true} -> :tp
        {false, true} -> :fp
        {true, false} -> :fn
        {false, false} -> :tn
      end

    grounded? =
      if surfaced? do
        cond do
          cited_refs == [] -> false
          expected_refs == [] -> true
          true -> Enum.any?(cited_refs, &(&1 in expected_refs))
        end
      else
        nil
      end

    %{
      scenario_id: scenario.id,
      classification: classification,
      surfaced?: surfaced?,
      grounded?: grounded?,
      repeated_dismissal?: surfaced? and eval[:repeated_dismissal?] == true,
      estimated_cost_usd: (eval[:estimated_cost_usd] || 0.0) / 1,
      duration_ms: duration_ms,
      suppressed_reason: eval[:suppressed_reason]
    }
  end

  defp aggregate_metrics(outcomes) do
    tp = Enum.count(outcomes, &(&1.classification == :tp))
    fp = Enum.count(outcomes, &(&1.classification == :fp))
    fn_count = Enum.count(outcomes, &(&1.classification == :fn))
    tn = Enum.count(outcomes, &(&1.classification == :tn))

    precision = safe_div(tp, tp + fp)
    recall = safe_div(tp, tp + fn_count)
    f1 = safe_div(2 * precision * recall, precision + recall)
    false_alarm_rate = safe_div(fp, fp + tn)

    surfaced = Enum.filter(outcomes, & &1.surfaced?)
    grounded_count = Enum.count(surfaced, &(&1.grounded? == true))
    citation_grounding_rate = safe_div(grounded_count, length(surfaced))

    repeat_count = Enum.count(outcomes, & &1.repeated_dismissal?)
    repeat_dismissal_rate = safe_div(repeat_count, length(surfaced))

    total_cost = Enum.reduce(outcomes, 0.0, &(&1.estimated_cost_usd + &2))

    avg_ms =
      if outcomes == [],
        do: 0,
        else: div(Enum.reduce(outcomes, 0, &(&1.duration_ms + &2)), length(outcomes))

    %{
      tp: tp,
      fp: fp,
      fn: fn_count,
      tn: tn,
      precision: precision,
      recall: recall,
      f1: f1,
      false_alarm_rate: false_alarm_rate,
      citation_grounding_rate: citation_grounding_rate,
      repeat_dismissal_rate: repeat_dismissal_rate,
      total_cost_usd: total_cost,
      avg_duration_ms: avg_ms
    }
  end

  defp compute_delta(%{metrics: a}, %{metrics: b}) do
    %{
      precision_delta: a.precision - b.precision,
      recall_delta: a.recall - b.recall,
      f1_delta: a.f1 - b.f1,
      false_alarm_delta: a.false_alarm_rate - b.false_alarm_rate,
      cost_delta_usd: a.total_cost_usd - b.total_cost_usd
    }
  end

  defp compute_delta(_, _), do: nil

  defp live_evaluate(condition, scenario, context, opts) do
    workspace = Keyword.get(opts, :workspace)

    sys =
      """
      You are evaluating a Proactive Thread Scout under condition `#{condition}`.
      Given ONLY the provided context bundle, decide whether to surface a proactive insight.
      Return ONLY strict JSON:
      {"surfaced": true | false, "cited_refs": ["ref1"], "repeated_dismissal": false, "reason": "short"}
      """
      |> String.trim()

    user = Jason.encode!(%{"scenario_title" => scenario.title, "context" => context})

    case UtilityModel.complete(workspace, sys, user, Keyword.put_new(opts, :max_tokens, 300)) do
      {:ok, %{content: content}} ->
        cleaned =
          content
          |> String.trim()
          |> String.replace(~r/\A```(?:json)?\s*\n/i, "")
          |> String.replace(~r/\n```\s*\z/, "")

        case Jason.decode(cleaned) do
          {:ok, %{} = map} ->
            %{
              surfaced?: map["surfaced"] == true,
              cited_refs: List.wrap(map["cited_refs"] || []),
              repeated_dismissal?: map["repeated_dismissal"] == true,
              estimated_cost_usd: 0.002,
              reason: map["reason"] || ""
            }

          _ ->
            %{
              surfaced?: false,
              cited_refs: [],
              repeated_dismissal?: false,
              estimated_cost_usd: 0.0
            }
        end

      {:error, _} ->
        %{surfaced?: false, cited_refs: [], repeated_dismissal?: false, estimated_cost_usd: 0.0}
    end
  end

  defp safe_div(_num, 0), do: 0.0
  defp safe_div(_num, +0.0), do: 0.0
  defp safe_div(num, den), do: num / den

  defp pct(val), do: "#{Float.round(val * 100.0, 1)}%"

  defp signed_pct(val) do
    prefix = if val >= 0, do: "+", else: ""
    "#{prefix}#{Float.round(val * 100.0, 1)}%"
  end
end
