defmodule FactoryHarnessUi.Design.SuggestionChips do
  @moduledoc "Local suggestions selected from package state, viewport and purity findings."
  import Ecto.Query
  alias FactoryHarnessUi.Design.ScreenRevision
  alias FactoryHarnessUi.Repo

  @actions %{
    "review" =>
      {"Review changes",
       "Review the latest screen changes for inconsistent spacing, missing states and broken links."},
    "first" => {"Draft first screen", "Build a first screen from the design brief."},
    "drift" =>
      {"Align tokens",
       "Replace off-palette colors and custom styles with active design system utilities, preserving layout."},
    "small" =>
      {"Check mobile",
       "Review the phone layout for overflow and touch targets and fix any issues."},
    "flow" =>
      {"Connect screens",
       "Link relevant controls across existing screens with data-pg-link-screen."},
    "next" =>
      {"Add next screen", "Create the next logical screen in the current flow and link to it."}
  }
  def get(slug), do: Map.fetch(@actions, slug)

  def list(package, width, drift, workspace_id \\ nil) do
    screens = (package && package.screens) || []

    options = [
      if(screens == [], do: "first"),
      if(drift > 0, do: "drift"),
      if(screens != [] and edited?(workspace_id, package.path), do: "review"),
      if(screens != [] and to_string(width) in ["390", "768"], do: "small"),
      if(length(screens) > 1, do: "flow"),
      if(screens != [], do: "next")
    ]

    for slug <- options, slug != nil, do: %{slug: slug, label: elem(@actions[slug], 0)}
  end

  defp edited?(nil, _), do: false

  defp edited?(workspace_id, path) do
    Repo.exists?(
      from r in ScreenRevision,
        where: r.workspace_id == ^workspace_id and r.package_key == ^path and r.version > 1
    )
  end
end
