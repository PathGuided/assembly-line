defmodule FactoryHarnessUi.Repo.Migrations.TrackAlertRevision do
  use Ecto.Migration

  def change do
    alter table(:threads) do
      add :alert_revision, :string, null: false, default: "0"
    end
  end
end
