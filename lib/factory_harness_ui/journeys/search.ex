defmodule FactoryHarnessUi.Journeys.Search do
  @moduledoc """
  Workspace search over User Journeys (`JRNY-###`), Canonical Surfaces (`SCRN-###`),
  and Screen-to-Screen Connections & Seams.

  Returns normalized result maps compatible with `FactoryHarnessUi.UnifiedSearch`
  and `SearchComponents`, with direct deep-link URLs into `JourneysLive`.
  """

  alias FactoryHarnessUi.Journeys
  alias FactoryHarnessUi.Workspaces.Workspace

  @max_results 30

  @spec query(Workspace.t() | pos_integer(), String.t()) :: [map()]
  def query(%Workspace{id: id}, text), do: query(id, text)

  def query(workspace_id, text)
      when is_integer(workspace_id) and workspace_id > 0 and is_binary(text) do
    trimmed = String.trim(text)

    if trimmed == "" do
      []
    else
      terms =
        trimmed
        |> String.downcase()
        |> String.split(~r/\s+/, trim: true)
        |> Enum.uniq()

      journey_hits = search_journeys(workspace_id, trimmed, terms)
      surface_hits = search_surfaces(workspace_id, trimmed, terms)
      seam_hits = search_connections(workspace_id, trimmed, terms)

      (journey_hits ++ surface_hits ++ seam_hits)
      |> Enum.sort_by(fn r -> {-r.score, r.title} end)
      |> Enum.take(@max_results)
    end
  end

  def query(_, _), do: []

  defp search_journeys(workspace_id, raw_query, terms) do
    surfaces_by_id =
      workspace_id
      |> Journeys.list_surfaces()
      |> Map.new(&{&1.screen_id, &1})

    workspace_id
    |> Journeys.list_journeys()
    |> Enum.flat_map(fn j ->
      repos =
        (j.surface_ids_json || [])
        |> Enum.map(fn sid -> get_in(surfaces_by_id, [sid, Access.key(:repository)]) end)
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()

      haystack =
        [
          j.journey_id,
          j.slug,
          j.title,
          j.actor,
          j.trigger,
          j.outcome,
          j.status,
          Enum.join(repos, " "),
          Enum.join(j.surface_ids_json || [], " ")
        ]
        |> Enum.reject(&is_nil/1)
        |> Enum.join(" ")

      score = score_match(haystack, j.journey_id, j.title, raw_query, terms)

      if score > 0 do
        excerpt =
          [
            j.actor && "Actor: #{j.actor}",
            j.trigger && "Trigger: #{j.trigger}",
            j.outcome && "Outcome: #{j.outcome}"
          ]
          |> Enum.reject(&is_nil/1)
          |> Enum.join(" · ")
          |> then(fn s ->
            if s == "", do: "#{j.step_count} steps · #{j.status}", else: s
          end)

        [
          %{
            source: :journey,
            kind: :journey,
            score: score,
            badge: j.journey_id,
            title: "#{j.journey_id} · #{j.title}",
            excerpt: excerpt,
            repo: List.first(repos),
            url: "/workspaces/#{workspace_id}/journeys/#{j.journey_id}",
            updated_at: j.updated_at
          }
        ]
      else
        []
      end
    end)
  end

  defp search_surfaces(workspace_id, raw_query, terms) do
    notes =
      with {:ok, root} <- Journeys.root_dir(workspace_id),
           {:ok, %{surfaces: surfaces}} <- Journeys.Store.load_all(root) do
        Map.new(surfaces, fn doc ->
          polish = doc["polish"]
          raw = doc["ai_triage_notes"] || (is_map(polish) && polish["ai_triage_notes"])
          {doc["screen_id"], Enum.filter(List.wrap(raw), &is_binary/1)}
        end)
      else
        _ -> %{}
      end

    workspace_id
    |> Journeys.list_surfaces()
    |> Enum.flat_map(fn s ->
      triage = Map.get(notes, s.screen_id, [])

      haystack =
        [
          s.screen_id,
          s.slug,
          s.name,
          s.repository,
          s.route_pattern,
          s.shell_group,
          s.polish_state,
          Enum.join(s.promises_json || [], " "),
          Enum.join(s.source_files_json || [], " "),
          Enum.join(triage, " ")
        ]
        |> Enum.reject(&is_nil/1)
        |> Enum.join(" ")

      score = score_match(haystack, s.screen_id, s.name, raw_query, terms)

      if score > 0 do
        excerpt =
          [
            s.route_pattern,
            s.repository && "repo: #{s.repository}",
            "polish: #{s.polish_state}",
            List.first(s.promises_json || []),
            List.first(triage)
          ]
          |> Enum.reject(&is_nil/1)
          |> Enum.join(" · ")

        [
          %{
            source: :journey,
            kind: :surface,
            score: score,
            badge: s.screen_id,
            title: "#{s.screen_id} · #{s.name}",
            excerpt: excerpt,
            repo: s.repository,
            url:
              "/workspaces/#{workspace_id}/journeys?view=map&surface=#{URI.encode_www_form(s.screen_id)}",
            updated_at: s.updated_at
          }
        ]
      else
        []
      end
    end)
  end

  defp search_connections(workspace_id, raw_query, terms) do
    workspace_id
    |> Journeys.list_connections()
    |> Enum.flat_map(fn c ->
      haystack =
        [
          c.journey_id,
          c.from_surface_id,
          c.to_surface_id,
          c.kind,
          c.channel,
          c.trigger_cta,
          c.risk_severity,
          Enum.join(c.context_established_json || [], " "),
          Enum.join(c.context_required_json || [], " "),
          Enum.join(c.context_lost_json || [], " ")
        ]
        |> Enum.reject(&is_nil/1)
        |> Enum.join(" ")

      title =
        "#{c.from_surface_id} → #{c.to_surface_id || "exit"}" <>
          if(c.trigger_cta, do: " (#{c.trigger_cta})", else: "")

      score = score_match(haystack, c.edge_key, title, raw_query, terms)

      if score > 0 do
        lost = c.context_lost_json || []

        excerpt =
          [
            c.kind,
            c.channel,
            c.journey_id,
            if(lost != [], do: "Context lost: #{Enum.join(lost, ", ")}")
          ]
          |> Enum.reject(&is_nil/1)
          |> Enum.join(" · ")

        url =
          if c.journey_id do
            "/workspaces/#{workspace_id}/journeys/#{c.journey_id}?edge=#{URI.encode_www_form(c.edge_key)}"
          else
            "/workspaces/#{workspace_id}/journeys?view=map&edge=#{URI.encode_www_form(c.edge_key)}"
          end

        [
          %{
            source: :journey,
            kind: :seam,
            score: score,
            badge: c.journey_id || c.kind,
            title: title,
            excerpt: excerpt,
            repo: nil,
            url: url,
            updated_at: c.updated_at
          }
        ]
      else
        []
      end
    end)
  end

  defp score_match(haystack, exact_id, title, raw_query, terms) do
    down_hay = String.downcase(haystack)
    down_q = String.downcase(raw_query)
    down_id = String.downcase(to_string(exact_id || ""))
    down_title = String.downcase(to_string(title || ""))

    if Enum.all?(terms, &String.contains?(down_hay, &1)) do
      base = 10
      id_bonus = if down_id == down_q, do: 50, else: 0
      title_bonus = if String.contains?(down_title, down_q), do: 20, else: 0
      phrase_bonus = if String.contains?(down_hay, down_q), do: 10, else: 0
      base + id_bonus + title_bonus + phrase_bonus
    else
      0
    end
  end
end
