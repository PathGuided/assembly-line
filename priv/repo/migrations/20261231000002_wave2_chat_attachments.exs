defmodule FactoryHarnessUi.Repo.Migrations.Wave2ChatAttachments do
  use Ecto.Migration

  def change do
    create table(:chat_attachments) do
      add :sync_id, :string, null: false
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :thread_id, references(:threads, on_delete: :delete_all), null: false
      add :message_id, references(:messages, on_delete: :nilify_all)
      add :filename, :string, null: false
      add :content_type, :string, null: false
      add :byte_size, :integer, null: false
      add :sha256, :string, null: false
      add :object_key, :string
      add :vision_summary, :text
      add :vision_model, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:chat_attachments, [:sync_id])
    create index(:chat_attachments, [:thread_id])
    create index(:chat_attachments, [:message_id])
    create index(:chat_attachments, [:sha256])
  end
end
