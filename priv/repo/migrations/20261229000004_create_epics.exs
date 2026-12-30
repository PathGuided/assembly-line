defmodule FactoryHarnessUi.Repo.Migrations.CreateEpics do
  use Ecto.Migration

  def change do
    create table(:epics) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :slug, :string, null: false
      add :title, :string, null: false
      add :goal, :text
      add :source_thread_id, references(:threads, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create index(:epics, [:workspace_id])
    create index(:epics, [:source_thread_id])
    create unique_index(:epics, [:workspace_id, :slug])

    alter table(:threads) do
      add :epic_id, references(:epics, on_delete: :nilify_all)
    end

    create index(:threads, [:epic_id])
  end
end
