defmodule FactoryHarnessUi.Repo.Migrations.CreateCustomEmojis do
  use Ecto.Migration

  def change do
    create table(:custom_emojis) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :shortcode, :string, null: false
      add :filename, :string, null: false
      add :content_type, :string, null: false
      add :byte_size, :integer, null: false
      add :storage_path, :string, null: false
      add :created_by, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:custom_emojis, [:workspace_id, :shortcode])
    create index(:custom_emojis, [:workspace_id])
  end
end
