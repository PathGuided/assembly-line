defmodule FactoryHarnessUi.Qa.Search do
  @moduledoc """
  Workspace search over QA suites and their latest runs, returning normalized
  hits compatible with `FactoryHarnessUi.UnifiedSearch`.
  """

  alias FactoryHarnessUi.Qa
  alias FactoryHarnessUi.Workspaces.Workspace

  @max_results 15

  @spec query(Workspace.t(), String.t()) :: [map()]
  def query(%Workspace{} = ws, text) when is_binary(text) do
    trimmed = String.trim(text)

    if trimmed == "" do
      []
    else
      terms =
        trimmed
        |> String.downcase()
        |> String.split(~r/\s+/, trim: true)
        |> Enum.uniq()

      ws.id
      |> Qa.list_suite_triage_entries()
      |> Enum.flat_map(&match_entry(ws.id, &1, String.downcase(trimmed), terms))
      |> Enum.sort_by(fn r -> {-r.score, r.title} end)
      |> Enum.take(@max_results)
    end
  end

  def query(_, _), do: []

  defp match_entry(ws_id, entry, down_q, terms) do
    suite = entry.suite
    run = entry.latest_run

    scenario_text =
      (suite.scenarios_json || [])
      |> Enum.map(fn s -> "#{s["id"]} #{s["name"]} #{s["route"]} #{s["screen_id"]}" end)
      |> Enum.join(" ")

    hay =
      [
        suite.slug,
        suite.title,
        suite.journey_id,
        Enum.join(suite.surface_ids_json || [], " "),
        suite.site && suite.site.name,
        suite.site && suite.site.base_url,
        scenario_text,
        run && run.status
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" ")
      |> String.downcase()

    if Enum.all?(terms, &String.contains?(hay, &1)) do
      slug_bonus = if String.downcase(suite.slug) == down_q, do: 40, else: 0
      fail_bonus = if run && run.status == "failed", do: 15, else: 0
      score = 15 + slug_bonus + fail_bonus

      url =
        if run do
          "/workspaces/#{ws_id}/qa/runs/#{run.id}"
        else
          "/workspaces/#{ws_id}/qa?suite=#{suite.id}"
        end

      status_label = (run && run.status) || "never run"

      p1_note =
        if run && run.open_p1_count > 0, do: " · #{run.open_p1_count} open P1(s)", else: ""

      [
        %{
          source: :qa,
          score: score,
          badge: "QA",
          title: "#{suite.title} (#{status_label})",
          excerpt:
            "Suite #{suite.slug}#{if suite.journey_id, do: " · #{suite.journey_id}", else: ""}#{p1_note}",
          repo: suite.site && suite.site.repository,
          url: url,
          updated_at: (run && run.updated_at) || suite.updated_at
        }
      ]
    else
      []
    end
  end
end
