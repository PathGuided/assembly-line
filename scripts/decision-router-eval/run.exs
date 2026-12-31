# Run with:
#   mix run scripts/decision-router-eval/run.exs [--model liquid/d1.3]
#
# Evaluates FactoryHarnessUi.Runtime.DecisionRouter against OpenRouter's live
# Decisions API using scripts/decision-router-eval/cases.json.

Logger.configure(level: :warning)

alias FactoryHarnessUi.{Models, UtilityModel}
alias FactoryHarnessUi.Runtime.DecisionRouter

{opts, _, _} = OptionParser.parse(System.argv(), strict: [model: :string])
model = Keyword.get(opts, :model, Models.default_decision_model())

cases_path = Path.expand("cases.json", __DIR__)
cases = cases_path |> File.read!() |> Jason.decode!()

workspace = %{name: "Eval WS", repo_paths: ["/tmp/assembly-line", "/tmp/billing-api"]}

empty_directives = %{
  model_mentions: [],
  person_mentions: [],
  repo_mentions: [],
  skill_directives: [],
  thread_mentions: [],
  target_model_override: nil,
  requires_retrieval_prepass?: false
}

IO.puts("Evaluating DecisionRouter on #{length(cases)} cases with model=#{model}...\n")

results =
  Enum.map(cases, fn c ->
    thread = %{id: 0, slug: c["slug"], thread_type: c["thread_type"]}

    state = %{
      "channel" => %{"slug" => thread.slug, "type" => thread.thread_type},
      "repos" => Enum.map(workspace.repo_paths, &Path.basename/1),
      "person_mentions" => [],
      "conversation" => [],
      "latest_message" => c["message"]
    }

    t0 = System.monotonic_time(:millisecond)

    res =
      UtilityModel.decide(model, state, DecisionRouter.decision_questions(), timeout_ms: 15_000)

    ms = System.monotonic_time(:millisecond) - t0

    case res do
      {:ok, %{answers: answers}} ->
        case DecisionRouter.classify_decisions_answers(
               answers,
               c["message"],
               empty_directives,
               workspace,
               thread
             ) do
          {:ok, {disp, data}, scores} ->
            disp_ok? = Atom.to_string(disp) == c["expect"]
            kind_ok? = is_nil(c["expect_kind"]) or Map.get(data, :kind) == c["expect_kind"]

            gates_ok? =
              case c["expect_gates"] do
                %{} = expected_gates ->
                  actual_gates = Map.get(data, :routing_gates, %{})

                  Enum.all?(expected_gates, fn {k, v} ->
                    Map.get(actual_gates, String.to_existing_atom(k)) == v
                  end)

                _ ->
                  true
              end

            pass? = disp_ok? and kind_ok? and gates_ok?
            status = if pass?, do: "PASS", else: "FAIL"
            got_kind = Map.get(data, :kind)
            got_gates = Map.get(data, :routing_gates, %{}) |> Map.drop([:scores])

            IO.puts(
              "[#{status}] #{c["id"]} (#{ms}ms) expect=#{c["expect"]}#{if c["expect_kind"], do: ":" <> c["expect_kind"], else: ""} " <>
                "got=#{disp}#{if got_kind, do: ":" <> got_kind, else: ""} " <>
                "gates=#{inspect(got_gates)} " <>
                "scores=#{Enum.map_join(scores, " ", fn {k, v} -> "#{k}=#{Float.round(v * 1.0, 2)}" end)}"
            )

            %{id: c["id"], pass?: pass?, ms: ms}

          :error ->
            IO.puts("[FAIL] #{c["id"]} (#{ms}ms) invalid answer shape: #{inspect(answers)}")
            %{id: c["id"], pass?: false, ms: ms}
        end

      {:error, reason} ->
        IO.puts("[ERROR] #{c["id"]} (#{ms}ms) #{inspect(reason)}")
        %{id: c["id"], pass?: false, ms: ms}
    end
  end)

passed = Enum.count(results, & &1.pass?)
latencies = results |> Enum.map(& &1.ms) |> Enum.sort()
p50 = Enum.at(latencies, div(length(latencies), 2))
p95 = Enum.at(latencies, max(trunc(length(latencies) * 0.95) - 1, 0))

IO.puts("\nSummary: #{passed}/#{length(results)} passed · p50=#{p50}ms · p95=#{p95}ms")
if passed < length(results), do: System.halt(1)
