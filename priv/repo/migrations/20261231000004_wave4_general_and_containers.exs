defmodule FactoryHarnessUi.Repo.Migrations.Wave4GeneralAndContainers do
  use Ecto.Migration

  def change do
    alter table(:threads) do
      add :pinned, :boolean, null: false, default: false
    end

    alter table(:workspaces) do
      add :container_meta, :map, null: false, default: %{}
    end

    create index(:threads, [:workspace_id, :pinned])
  end
end
