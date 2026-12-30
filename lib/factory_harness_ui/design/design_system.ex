defmodule FactoryHarnessUi.Design.DesignSystem do
  use Ecto.Schema
  import Ecto.Changeset

  schema "design_systems" do
    belongs_to :workspace, FactoryHarnessUi.Workspaces.Workspace
    field :slug, :string
    field :name, :string
    field :description, :string
    field :source_kind, :string
    field :package_path, :string
    field :repo_path, :string
    field :artifact_paths, {:array, :string}, default: []

    timestamps(type: :utc_datetime)
  end

  def changeset(system, attrs) do
    system
    |> cast(attrs, [
      :slug,
      :name,
      :description,
      :source_kind,
      :package_path,
      :repo_path,
      :artifact_paths
    ])
    |> validate_required([:slug, :name, :source_kind])
    |> validate_inclusion(:source_kind, ["package", "repo_paths"])
    |> validate_format(:slug, ~r/\A[a-z0-9][a-z0-9-]{0,79}\z/)
    |> validate_length(:name, max: 120)
    |> validate_length(:description, max: 500)
    |> foreign_key_constraint(:workspace_id)
    |> unique_constraint([:workspace_id, :slug], error_key: :slug)
  end
end
