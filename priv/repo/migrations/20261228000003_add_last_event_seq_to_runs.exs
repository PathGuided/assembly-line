defmodule FactoryHarnessUi.Repo.Migrations.AddLastEventSeqToRuns do
  use Ecto.Migration

  def change do
    alter table(:runs) do
      add :last_event_seq, :integer, default: 0, null: false
    end
  end
end
