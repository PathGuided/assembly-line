defmodule FactoryHarnessUi.Design.JourneyBridge do
  @moduledoc """
  Bidirectional bridge connecting a Design Studio package (`design.json` screen
  `surface_id` bindings and `data-pg-link-surface="SCRN-###"` exits) with the
  workspace's living Product Graph (`Journeys`, `Surfaces`, and `Seams`).
  """

  alias FactoryHarnessUi.{DesignArtifacts, Journeys}
  alias FactoryHarnessUi.Design.{FlowLinks, Revisions}
  alias FactoryHarnessUi.Journeys.Graph

  @context_bytes 8192
  @truncated "\n… [truncated]"

  @spec package_impact(pos_integer() | nil, map() | nil, map() | nil) :: map()
  def package_impact(workspace_id, %{valid?: true, screens: screens}, flow_graph)
      when is_integer(workspace_id) and is_list(screens) do
    graph =
      case Journeys.workspace_graph(workspace_id) do
        {:ok, g} -> g
        _ -> Graph.build([], [])
      end

    surface_bindings =
      screens
      |> Enum.filter(&is_binary(Map.get(&1, :surface_id)))
      |> Map.new(&{&1.html_rel, &1.surface_id})

    raw_surface_links =
      case flow_graph do
        %{surface_links: list} when is_list(list) -> list
        _ -> []
      end

    cross_surface_links =
      raw_surface_links
      |> Enum.map(fn link ->
        target_node = Map.get(graph.nodes_by_id, link.to_surface_id)

        %{
          from_screen: link.from_path || link.from_screen,
          from_id: link.from_id,
          to_surface_id: link.to_surface_id,
          to_surface_name: target_node && target_node.name,
          to_repository: target_node && target_node.repository,
          known?: not is_nil(target_node),
          seam_kind: link.seam_kind,
          label: link.label
        }
      end)

    bound_ids =
      surface_bindings |> Map.values() |> Enum.filter(&Map.has_key?(graph.nodes_by_id, &1))

    linked_ids = cross_surface_links |> Enum.filter(& &1.known?) |> Enum.map(& &1.to_surface_id)
    touched_ids = Enum.uniq(bound_ids ++ linked_ids)

    radius = Graph.blast_radius(graph, touched_ids)

    neighbors_by_screen =
      Map.new(surface_bindings, fn {html_rel, sid} ->
        {html_rel, Graph.surface_neighborhood(graph, sid)}
      end)

    %{
      surface_bindings: surface_bindings,
      cross_surface_links: cross_surface_links,
      affected_journeys: radius.affected_journeys,
      blast_radius: radius,
      cross_repo_seams_touched:
        Enum.map(radius.cross_repo_seams, fn e ->
          %{
            edge_key: e.edge_key,
            from_surface_id: e.from_surface_id,
            to_surface_id: e.to_surface_id,
            journey_id: e.journey_id,
            trigger_cta: e.trigger_cta,
            context_lost: e.context_lost
          }
        end),
      multi_repo_impact?: radius.multi_repo?,
      neighbors_by_screen: neighbors_by_screen
    }
  end

  def package_impact(_, _, _), do: empty_impact()

  @doc """
  Formats a bounded Markdown context block describing bound surfaces, their
  upstream/downstream neighbors, seams, promises, and affected journeys for
  `PlannerRunner` `:design` turns. Returns "" when no screens are bound and no exits are declared.
  """
  @spec prompt_context(map(), map() | nil) :: String.t()
  def prompt_context(thread, package \\ nil)

  def prompt_context(%{workspace_id: workspace_id, design_package_path: pkg_path}, package)
      when is_integer(workspace_id) do
    pkg = package || DesignArtifacts.inspect_package(pkg_path)

    if pkg && pkg.valid? do
      snapshots =
        Enum.map(pkg.screens, fn s ->
          html =
            case Revisions.read_screen(pkg.path, s.html_rel) do
              {:ok, content} -> content
              _ -> nil
            end

          %{id: s.id, title: s.title, html_rel: s.html_rel, html: html}
        end)

      flow = FlowLinks.build_graph(snapshots)
      impact = package_impact(workspace_id, pkg, flow)

      if impact.surface_bindings == %{} and impact.cross_surface_links == [] do
        ""
      else
        markdown = render_prompt_markdown(workspace_id, pkg, impact)

        if byte_size(markdown) > @context_bytes do
          String.byte_slice(markdown, 0, @context_bytes - byte_size(@truncated)) <> @truncated
        else
          markdown
        end
      end
    else
      ""
    end
  end

  def prompt_context(_, _), do: ""

  defp render_prompt_markdown(workspace_id, pkg, impact) do
    surfaces_by_id =
      workspace_id
      |> Journeys.list_surfaces()
      |> Map.new(&{&1.screen_id, &1})

    screen_sections =
      for screen <- pkg.screens,
          sid = Map.get(impact.surface_bindings, screen.html_rel),
          is_binary(sid) do
        hood = Map.get(impact.neighbors_by_screen, screen.html_rel)
        record = Map.get(surfaces_by_id, sid)

        upstream =
          case hood && hood.upstream_edges do
            list when is_list(list) and list != [] ->
              Enum.map_join(list, "; ", fn e ->
                "#{e.from_surface_id} (#{e.trigger_cta || e.kind})"
              end)

            _ ->
              "entry screen"
          end

        downstream =
          case hood && hood.downstream_edges do
            list when is_list(list) and list != [] ->
              Enum.map_join(list, "; ", fn e ->
                "#{e.to_surface_id || "exit"} (#{e.trigger_cta || e.kind})"
              end)

            _ ->
              "none recorded"
          end

        promises =
          case record && record.promises_json do
            list when is_list(list) and list != [] ->
              Enum.map_join(list, "; ", & &1)

            _ ->
              "none"
          end

        "- **`#{screen.html_rel}` → `#{sid}` (#{record && record.name})**: arriving from: #{upstream} · continuing to: #{downstream} · promises: #{promises}"
      end

    cross_links =
      for link <- impact.cross_surface_links do
        "- `#{link.from_screen}` → `#{link.to_surface_id}` (#{link.seam_kind})#{if link.label != "", do: " \"#{link.label}\"", else: ""}"
      end

    journeys_line =
      if impact.affected_journeys != [] do
        "- **Affected journeys:** " <> Enum.map_join(impact.affected_journeys, ", ", &"`#{&1}`")
      else
        "- **Affected journeys:** none"
      end

    multi_line =
      if impact.multi_repo_impact? do
        "- **Cross-repo seam impact:** touches transitions across #{Enum.join(impact.blast_radius.touched_repositories, ", ")}."
      else
        nil
      end

    [
      "## Connected Surfaces & Journey Context",
      journeys_line,
      multi_line,
      if(screen_sections != [], do: "### Bound Screens\n" <> Enum.join(screen_sections, "\n")),
      if(cross_links != [], do: "### Cross-Surface Exit Links\n" <> Enum.join(cross_links, "\n"))
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  defp empty_impact do
    %{
      surface_bindings: %{},
      cross_surface_links: [],
      affected_journeys: [],
      blast_radius: %{
        surface_ids: [],
        affected_journeys: [],
        affected_edges: [],
        cross_repo_seams: [],
        touched_repositories: [],
        multi_repo?: false
      },
      cross_repo_seams_touched: [],
      multi_repo_impact?: false,
      neighbors_by_screen: %{}
    }
  end
end
