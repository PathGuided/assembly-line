defmodule FactoryHarnessUi.Repo.Migrations.Wave3Compaction do
  use Ecto.Migration

  def change do
    create table(:thread_compactions) do
      add :thread_id, references(:threads, on_delete: :delete_all), null: false
      add :summary_markdown, :text, null: false, default: ""
      add :compacted_through_message_id, :integer, null: false, default: 0
      add :compacted_message_count, :integer, null: false, default: 0
      add :token_estimate, :integer, null: false, default: 0
      add :stale, :boolean, null: false, default: false
      add :model_used, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:thread_compactions, [:thread_id])
  end
end
