defmodule FactoryHarnessUi.Repo.Migrations.CreateFrozenDataTables do
  use Ecto.Migration

  def change do
    create table(:workspace_frozen_data_settings) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :root_path, :string
      add :default_dataset_ref, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:workspace_frozen_data_settings, [:workspace_id])

    create table(:frozen_data_runs) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :dataset_id, :string, null: false
      add :revision, :string, null: false
      add :format, :string, null: false
      add :engine, :string, null: false
      add :container_id, :string
      add :work_dir, :string
      add :host_port, :integer
      add :database_url_redacted, :string
      add :owner_kind, :string, null: false, default: "manual"
      add :owner_id, :string
      add :status, :string, null: false, default: "starting"
      add :started_at, :utc_datetime
      add :expires_at, :utc_datetime
      add :stopped_at, :utc_datetime
      add :error_message, :text

      timestamps(type: :utc_datetime)
    end

    create index(:frozen_data_runs, [:workspace_id, :status])
    create index(:frozen_data_runs, [:status, :expires_at])
  end
end
