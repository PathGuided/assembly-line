defmodule Mix.Tasks.Pal.ProactiveReplay do
  @shortdoc "Runs the offline A/B/C Proactive Scout replay harness on a workspace or JSON fixture."
  @moduledoc """
  Runs the offline A/B/C Proactive Scout replay harness (`FactoryHarnessUi.Proactive.Replay`).

  Usage:
      mix pal.proactive_replay --workspace 1 [--out replay-report.md]
      mix pal.proactive_replay --fixture path/to/scenarios.json [--out replay-report.md]
  """

  use Mix.Task

  alias FactoryHarnessUi.{Proactive.Replay, Workspaces}

  @impl true
  def run(argv) do
    Mix.Task.run("app.start")

    {opts, _, _} =
      OptionParser.parse(argv,
        strict: [workspace: :integer, fixture: :string, out: :string]
      )

    {scenarios, workspace} = load_inputs(opts)

    if scenarios == [] do
      Mix.shell().info(
        "No replay scenarios found. Provide --fixture <json> or resolve drafts in a workspace first."
      )
    else
      {:ok, report} = Replay.run(scenarios, workspace: workspace)
      markdown = Replay.to_markdown(report)

      case opts[:out] do
        path when is_binary(path) and path != "" ->
          File.write!(path, markdown)
          Mix.shell().info("Wrote replay report to #{path}")

        _ ->
          Mix.shell().info(markdown)
      end
    end
  end

  defp load_inputs(opts) do
    cond do
      is_binary(opts[:fixture]) ->
        raw = File.read!(opts[:fixture])
        list = Jason.decode!(raw) |> Enum.map(&atomize_scenario/1)
        ws = if is_integer(opts[:workspace]), do: Workspaces.get_workspace(opts[:workspace])
        {list, ws}

      is_integer(opts[:workspace]) ->
        ws = Workspaces.get_workspace!(opts[:workspace])
        {Replay.capture_scenarios_from_workspace(ws), ws}

      true ->
        {[], nil}
    end
  end

  defp atomize_scenario(map) when is_map(map) do
    %{
      id: to_string(map["id"] || "scenario"),
      title: to_string(map["title"] || "Untitled"),
      expected_actionable?:
        map["expected_actionable"] == true or map["expected_actionable?"] == true,
      expected_evidence_refs: List.wrap(map["expected_evidence_refs"] || []),
      previously_dismissed?: map["previously_dismissed"] == true,
      raw_messages: List.wrap(map["raw_messages"] || []),
      repo_changes: List.wrap(map["repo_changes"] || []),
      summary_md: map["summary_md"],
      notes_md: map["notes_md"],
      research_summaries: List.wrap(map["research_summaries"] || []),
      initiatives_md: map["initiatives_md"],
      todo_md: map["todo_md"],
      prior_dismissals: List.wrap(map["prior_dismissals"] || [])
    }
  end
end
