defmodule FactoryHarnessUi.Repo.Migrations.CreateVerifications do
  use Ecto.Migration

  def change do
    create table(:verifications) do
      add :thread_id, references(:threads, on_delete: :delete_all), null: false
      add :run_id, references(:runs, on_delete: :delete_all), null: false
      add :status, :string, default: "planning", null: false
      add :plan_path, :string
      add :receipts_dir, :string
      add :plan_json, :map
      add :contract_json, :map
      add :verdict_json, :map
      add :summary_markdown, :text
      add :error_message, :text
      add :started_at, :utc_datetime
      add :finished_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:verifications, [:thread_id])
    create index(:verifications, [:run_id])
  end
end
