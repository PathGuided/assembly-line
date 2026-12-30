defmodule FactoryHarnessUi.Repo.Migrations.AddStepsJsonToRuns do
  use Ecto.Migration

  def change do
    alter table(:runs) do
      add :steps_json, {:array, :map}
    end
  end
end
