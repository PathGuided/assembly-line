defmodule FactoryHarnessUi.Repo.Migrations.AddAlertClearedAtToThreads do
  use Ecto.Migration

  def change do
    alter table(:threads) do
      add :alert_cleared_at, :utc_datetime
    end
  end
end
