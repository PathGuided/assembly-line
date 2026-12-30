defmodule FactoryHarnessUi.Repo.Migrations.AddUtilityModelDefaults do
  use Ecto.Migration

  def change do
    alter table(:workspaces) do
      add :default_utility, :string
      add :default_utility_reasoning, :string
    end
  end
end
