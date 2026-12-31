defmodule FactoryHarnessUi.Repo.Migrations.Wave1ModelsRolesAndHygiene do
  use Ecto.Migration

  def change do
    alter table(:workspaces) do
      add :default_conversation, :string
      add :default_conversation_reasoning, :string
      add :default_decision, :string
      add :default_vision, :string
      add :default_judgement, :string
    end

    alter table(:threads) do
      add :conversation_model, :string
      add :conversation_reasoning, :string
      add :archived_at, :utc_datetime
    end

    alter table(:messages) do
      add :edited_at, :utc_datetime
      add :deleted_at, :utc_datetime
    end

    create index(:threads, [:workspace_id, :archived_at])
    create index(:messages, [:thread_id, :deleted_at])
  end
end
