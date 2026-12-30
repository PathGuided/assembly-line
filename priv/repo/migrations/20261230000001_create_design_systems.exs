defmodule FactoryHarnessUi.Repo.Migrations.CreateDesignSystems do
  use Ecto.Migration

  def change do
    create table(:design_systems) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :slug, :string, null: false
      add :name, :string, null: false
      add :description, :text
      add :source_kind, :string, null: false
      add :package_path, :string
      add :repo_path, :string
      add :artifact_paths, {:array, :string}, null: false, default: []

      timestamps(type: :utc_datetime)
    end

    create unique_index(:design_systems, [:workspace_id, :slug])

    alter table(:workspaces) do
      add :default_design_system_id, references(:design_systems, on_delete: :nilify_all)
      add :repo_design_system_map, :map, null: false, default: %{}
    end

    alter table(:threads) do
      add :design_system_id, references(:design_systems, on_delete: :nilify_all)
    end

    create index(:threads, [:design_system_id])
  end
end
