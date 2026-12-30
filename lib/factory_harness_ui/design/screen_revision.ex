defmodule FactoryHarnessUi.Design.ScreenRevision do
  use Ecto.Schema

  schema "design_screen_revisions" do
    belongs_to :workspace, FactoryHarnessUi.Workspaces.Workspace
    field :package_key, :string
    field :screen_rel, :string
    field :version, :integer
    field :sha256, :string
    field :html_gzip, :binary
    field :source, :string
    field :label, :string
    field :added_lines, :integer
    field :removed_lines, :integer
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
