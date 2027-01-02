defmodule FactoryHarnessUi.Repo.Migrations.CreateToolInvocations do
  use Ecto.Migration

  def change do
    create table(:tool_invocations) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :thread_id, references(:threads, on_delete: :nilify_all)
      add :tool_slug, :string, null: false
      add :tier, :string, null: false
      add :side_effects, :string, null: false
      add :caller, :string, null: false, default: "dry_run"
      add :status, :string, null: false
      add :duration_ms, :integer, null: false, default: 0
      add :response_bytes, :integer, null: false, default: 0
      add :error_reason, :string

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:tool_invocations, [:workspace_id, :inserted_at])
    create index(:tool_invocations, [:workspace_id, :tool_slug, :inserted_at])
  end
end
