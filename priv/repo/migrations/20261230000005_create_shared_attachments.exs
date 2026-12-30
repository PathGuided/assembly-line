defmodule FactoryHarnessUi.Repo.Migrations.CreateSharedAttachments do
  use Ecto.Migration

  def change do
    create table(:shared_attachments) do
      add :sync_id, :string, null: false
      add :thread_id, references(:threads, on_delete: :delete_all), null: false
      add :filename, :string, null: false
      add :object_key, :string, null: false
      add :sha256, :string, null: false
      add :byte_size, :integer, null: false
      add :content_type, :string, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:shared_attachments, [:sync_id])
    create index(:shared_attachments, [:thread_id])
  end
end
