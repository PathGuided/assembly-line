defmodule FactoryHarnessUi.Repo.Migrations.AddModelPreferences do
  use Ecto.Migration

  def change do
    alter table(:workspaces) do
      add :default_planner_reasoning, :string
      add :default_builder_reasoning, :string
      add :default_reviewer_reasoning, :string
    end

    alter table(:threads) do
      add :planner_reasoning, :string
      add :builder_reasoning, :string
      add :reviewer_reasoning, :string
    end

    alter table(:runs) do
      add :builder_reasoning, :string
      add :reviewer_reasoning, :string
    end

    create table(:preferred_models) do
      add :model_key, :string, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:preferred_models, [:model_key])
  end
end
