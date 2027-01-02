defmodule FactoryHarnessUi.Repo.Migrations.CreateModelThreadSessions do
  use Ecto.Migration

  def up do
    alter table(:messages) do
      add :local_seq, :integer
    end

    execute("UPDATE messages SET local_seq = id WHERE local_seq IS NULL")

    execute("""
    CREATE TRIGGER messages_assign_local_seq
    AFTER INSERT ON messages
    WHEN NEW.local_seq IS NULL
    BEGIN
      UPDATE messages
      SET local_seq = COALESCE((SELECT MAX(local_seq) FROM messages WHERE id != NEW.id), 0) + 1
      WHERE id = NEW.id;
    END
    """)

    create index(:messages, [:thread_id, :local_seq])

    create table(:model_thread_sessions) do
      add :thread_id, references(:threads, on_delete: :delete_all), null: false
      add :scope_parent_id, :integer
      add :scope_key, :string, null: false, default: "main"
      add :model_key, :string, null: false
      add :harness, :string, null: false, default: "http"
      add :external_session_id, :string
      add :prefix_anchor_msg_id, :integer
      add :last_seen_local_seq, :integer, null: false, default: 0
      add :last_seen_message_id, :integer
      add :last_used_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:model_thread_sessions, [:thread_id, :scope_key, :model_key])
    create index(:model_thread_sessions, [:thread_id])
  end

  def down do
    drop table(:model_thread_sessions)
    drop index(:messages, [:thread_id, :local_seq])
    execute("DROP TRIGGER IF EXISTS messages_assign_local_seq")

    alter table(:messages) do
      remove :local_seq
    end
  end
end
