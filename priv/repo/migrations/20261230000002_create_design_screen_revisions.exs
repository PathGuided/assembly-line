defmodule FactoryHarnessUi.Repo.Migrations.CreateDesignScreenRevisions do
  use Ecto.Migration

  def change do
    create table(:design_screen_revisions) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :package_key, :string, null: false
      add :screen_rel, :string, null: false
      add :version, :integer, null: false
      add :sha256, :string, null: false
      add :html_gzip, :binary, null: false
      add :source, :string, null: false
      add :label, :string
      add :added_lines, :integer
      add :removed_lines, :integer

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(
             :design_screen_revisions,
             [:workspace_id, :package_key, :screen_rel, :version],
             name: :design_screen_versions
           )
  end
end
