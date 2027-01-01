defmodule FactoryHarnessUi.Design.Handoff do
  @moduledoc """
  Uses the same confined snapshots for the audit, flow graph and write preconditions.
  Handoffs only include the screens chosen by the operator.
  """
  alias FactoryHarnessUi.{DesignArtifacts, DesignSystems}
  alias FactoryHarnessUi.Design.{Components, FlowLinks, JourneyBridge, Revisions, TailwindAudit}

  def audit_package(package, theme, opts \\ []) do
    selected = Keyword.get(opts, :selected)
    included = fn path -> is_nil(selected) or path in selected end
    unreadable = Enum.count(Map.get(package, :unreadable_screens, []), included)
    screens = Enum.filter(package.screens, &included.(&1.html_rel))
    snapshots = screens |> Enum.map(&snapshot(package.path, &1))
    graph = FlowLinks.build_graph(snapshots)

    results =
      Enum.map(snapshots, fn s ->
        purity = if s.html, do: TailwindAudit.audit_html(s.html, theme)

        %{
          id: s.id,
          title: s.title,
          html_rel: s.html_rel,
          sha256: s.sha256,
          audit: purity,
          flow_links_out: Map.get(graph.by_path, s.html_rel, [])
        }
      end)

    %{
      screens: results,
      flow_graph: graph,
      drift_count: Enum.sum(for %{audit: %{drift_count: n}} <- results, do: n),
      snappable_count: Enum.sum(for %{audit: %{snappable_count: n}} <- results, do: n),
      unavailable: unreadable + length(screens) - Enum.count(results, & &1.audit)
    }
  end

  defp snapshot(root, screen) do
    html =
      with {:ok, path} <- DesignArtifacts.resolve_asset_path(root, screen.html_rel),
           {:ok, %{size: n}} when n <= 524_288 <- File.stat(path),
           {:ok, html} when byte_size(html) <= 524_288 <- File.read(path),
           true <- String.valid?(html) and not String.contains?(html, <<0>>) do
        html
      else
        _ -> nil
      end

    %{
      id: screen.id,
      title: screen.title,
      html_rel: screen.html_rel,
      html: html,
      sha256: html && Base.encode16(:crypto.hash(:sha256, html), case: :lower)
    }
  end

  def status(%{unavailable: n}) when n > 0, do: "#{n} screens could not be audited"
  def status(%{screens: []}), do: "No screens to audit"
  def status(%{drift_count: 0}), do: "100% clean"

  def status(audit) do
    n = Enum.count(audit.screens, &(&1.audit && &1.audit.drift_count > 0))
    "#{audit.drift_count} drift findings across #{n} screens"
  end

  def snap_all_screens(workspace_id, package, theme, expected) do
    with {:ok, writes} <- plan_snap(package, theme, expected.screens) do
      Revisions.commit_batch(workspace_id, package.path, writes, "batch_snap")
    end
  end

  defp plan_snap(package, theme, screens) do
    Enum.reduce_while(screens, {:ok, []}, fn s, {:ok, writes} ->
      if s.audit && s.audit.snappable_count > 0 do
        with %{html: html, sha256: digest} when digest == s.sha256 <- snapshot(package.path, s),
             {:ok, new_html, _} <- TailwindAudit.snap_to_theme(html, theme) do
          write = %{screen_rel: s.html_rel, expected_sha256: digest, html: new_html}
          {:cont, {:ok, [write | writes]}}
        else
          _ -> {:halt, {:error, :conflict}}
        end
      else
        {:cont, {:ok, writes}}
      end
    end)
  end

  def undo_batch_snap(workspace_id, path, revisions, _opts \\ []) do
    Revisions.undo_batch(workspace_id, path, revisions)
  end

  def compile_contract(thread, package, opts \\ []) do
    system = DesignSystems.resolve(thread)
    bundle = system && DesignSystems.inspect_system(system)
    theme = if bundle, do: bundle.theme, else: package.theme
    audit = audit_package(package, theme, opts)
    selected = Keyword.get(opts, :selected)

    scoped_package =
      if is_list(selected) and Map.has_key?(package, :screens) do
        %{package | screens: Enum.filter(package.screens, &(&1.html_rel in selected))}
      else
        package
      end

    impact = JourneyBridge.package_impact(thread.workspace_id, scoped_package, audit.flow_graph)

    %{
      schema_version: 1,
      design_system:
        system &&
          %{
            name: system.name,
            slug: system.slug,
            path: bundle.path,
            light_tokens: theme.light,
            dark_tokens: theme.dark,
            primary_font: theme.primary_font,
            documentation: Enum.map(bundle.docs, & &1.rel),
            stylesheets: bundle.css_paths,
            specimens: Enum.map(bundle.screens, &Map.take(&1, [:html_rel, :md_rel]))
          },
      purity: status(audit),
      screens:
        Enum.map(audit.screens, fn s ->
          purity =
            if s.audit, do: TailwindAudit.summary(s.audit), else: %{"status" => "unavailable"}

          s
          |> Map.delete(:audit)
          |> Map.put(:purity, purity)
          |> Map.put(:surface_id, Map.get(impact.surface_bindings, s.html_rel))
        end),
      flow_graph: audit.flow_graph,
      surface_bindings: impact.surface_bindings,
      cross_surface_links: impact.cross_surface_links,
      affected_journeys: impact.affected_journeys,
      cross_repo_seams_touched: impact.cross_repo_seams_touched,
      multi_repo_impact?: impact.multi_repo_impact?,
      components:
        Components.reuse_targets(thread.workspace_id)
        |> Enum.filter(&(&1.system_id in [nil, system && system.id]))
        |> Enum.sort_by(& &1.slug)
    }
  end

  def summary(contract) do
    screens =
      Enum.map_join(contract.screens, "\n", fn s ->
        surface = if s[:surface_id], do: " [#{s[:surface_id]}]", else: ""

        "- #{s.html_rel}#{surface} (#{s.purity["status"]}) #{Enum.join(s.purity["theme_tokens_used"] || [], ", ")}"
      end)

    journey_impact =
      case {Map.get(contract, :affected_journeys, []),
            Map.get(contract, :multi_repo_impact?, false)} do
        {[], false} ->
          ""

        {journeys, multi?} ->
          j_str = if journeys == [], do: "none", else: Enum.join(journeys, ", ")
          seam_note = if multi?, do: " (touches cross-repo seams — consider an Epic)", else: ""
          "\nAffected journeys: #{j_str}#{seam_note}"
      end

    "## Design handoff\nSee handoff-contract.json for screen digests, flow links and component targets.\n#{contract.purity}#{journey_impact}\n#{screens}"
  end

  def save_contract(thread, spec_dir, opts \\ []) do
    contract =
      compile_contract(thread, DesignArtifacts.inspect_package(thread.design_package_path), opts)

    with :ok <- validate_selection(contract, opts[:selected]),
         :ok <- File.mkdir_p(spec_dir),
         {:ok, %{type: :directory}} <- File.lstat(spec_dir),
         {:ok, json} <- Jason.encode(contract, pretty: true),
         :ok <-
           File.write(Path.join(spec_dir, "handoff-contract.json"), json <> "\n", [:exclusive]) do
      {:ok, contract}
    else
      {:ok, _} -> {:error, :forbidden}
      error -> error
    end
  end

  defp validate_selection(_, nil), do: :ok

  defp validate_selection(contract, selected) do
    if MapSet.new(contract.screens, & &1.html_rel) == MapSet.new(selected),
      do: :ok,
      else: {:error, :stale_selection}
  end
end
