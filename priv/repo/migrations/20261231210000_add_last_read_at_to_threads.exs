defmodule FactoryHarnessUi.Repo.Migrations.AddLastReadAtToThreads do
  use Ecto.Migration

  def change do
    alter table(:threads) do
      add :last_read_at, :utc_datetime
    end
  end
end
