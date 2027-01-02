defmodule FactoryHarnessUi.Repo.Migrations.TrackPendingModelTurns do
  use Ecto.Migration

  def up do
    alter table(:model_thread_sessions) do
      add :pending_reply_ids, {:array, :integer}, null: false, default: []
      add :turn_token, :string
      add :pending_through_seq, :integer, null: false, default: 0
    end

    # SQLite allocates a local AUTOINCREMENT id even for backdated sync
    # inserts. Avoid scanning every thread for MAX(local_seq) on each insert.
    execute("DROP TRIGGER messages_assign_local_seq")

    execute("""
    CREATE TRIGGER messages_assign_local_seq
    AFTER INSERT ON messages
    WHEN NEW.local_seq IS NULL
    BEGIN
      UPDATE messages SET local_seq = NEW.id WHERE id = NEW.id;
    END
    """)
  end

  def down do
    execute("DROP TRIGGER messages_assign_local_seq")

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

    alter table(:model_thread_sessions) do
      remove :pending_through_seq
      remove :turn_token
      remove :pending_reply_ids
    end
  end
end
