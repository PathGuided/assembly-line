defmodule FactoryHarnessUi.Repo.Migrations.CreateSearchIndex do
  use Ecto.Migration

  def up do
    create table(:search_chunks) do
      add :thread_id, references(:threads, on_delete: :delete_all), null: false
      add :source_type, :string, null: false
      add :source_key, :string, null: false, default: ""
      add :position, :integer, null: false
      add :content, :text, null: false
      add :source_hash, :string, null: false
      add :source_updated_at, :utc_datetime
      add :embedding, :binary
      add :embedding_model, :string
    end

    create unique_index(:search_chunks, [:thread_id, :source_type, :source_key, :position])
    create index(:search_chunks, [:thread_id])
    create index(:search_chunks, [:source_type, :source_key])

    execute("""
    CREATE VIRTUAL TABLE search_chunks_fts USING fts5(
      content,
      content='search_chunks',
      content_rowid='id',
      tokenize='unicode61'
    )
    """)

    execute("""
    CREATE TRIGGER search_chunks_ai AFTER INSERT ON search_chunks BEGIN
      INSERT INTO search_chunks_fts(rowid, content) VALUES (new.id, new.content);
    END
    """)

    execute("""
    CREATE TRIGGER search_chunks_ad AFTER DELETE ON search_chunks BEGIN
      INSERT INTO search_chunks_fts(search_chunks_fts, rowid, content)
      VALUES ('delete', old.id, old.content);
    END
    """)

    execute("""
    CREATE TRIGGER search_chunks_au AFTER UPDATE OF content ON search_chunks BEGIN
      INSERT INTO search_chunks_fts(search_chunks_fts, rowid, content)
      VALUES ('delete', old.id, old.content);
      INSERT INTO search_chunks_fts(rowid, content) VALUES (new.id, new.content);
    END
    """)
  end

  def down do
    execute("DROP TRIGGER IF EXISTS search_chunks_au")
    execute("DROP TRIGGER IF EXISTS search_chunks_ad")
    execute("DROP TRIGGER IF EXISTS search_chunks_ai")
    execute("DROP TABLE IF EXISTS search_chunks_fts")
    drop table(:search_chunks)
  end
end
