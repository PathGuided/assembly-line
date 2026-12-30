defmodule FactoryHarnessUi.Repo.Migrations.AddWorkspaceSync do
  use Ecto.Migration

  alias FactoryHarnessUi.Sync.Id

  @entities [:threads, :epics, :messages, :runs, :verifications]

  def up do
    for table <- @entities do
      alter table(table) do
        add :sync_id, :string
      end

      create unique_index(table, [:sync_id])
    end

    alter table(:workspaces) do
      add :cloud_workspace_id, :string
      add :cloud_user_id, :string
      add :cloud_role, :string
      add :sync_mode, :string, null: false, default: "local"
      add :last_workspace_seq, :integer, null: false, default: 0
      add :repo_bindings, :map, null: false, default: %{}
      add :org_policy, :map, null: false, default: %{}
    end

    create unique_index(:workspaces, [:cloud_workspace_id])

    alter table(:messages) do
      add :actor_user_id, :string
      add :actor_avatar_url, :string
    end

    alter table(:threads) do
      add :repo_alias, :string
      add :spec_rel_path, :string
    end

    alter table(:runs) do
      add :executor, :string, null: false, default: "local"
      add :owner_user_id, :string
      add :owner_device_id, :string
      add :owner_name, :string
      add :allow_team_control, :boolean, null: false, default: false
      add :trace_manifest, :map
    end

    create table(:message_reactions) do
      add :sync_id, :string, null: false

      add :message_sync_id,
          references(:messages, column: :sync_id, type: :string, on_delete: :delete_all),
          null: false

      add :actor_user_id, :string, null: false
      add :actor_name, :string, null: false
      add :emoji, :string, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:message_reactions, [:sync_id])
    create unique_index(:message_reactions, [:message_sync_id, :actor_user_id, :emoji])

    create table(:sync_outbox) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :event_id, :string, null: false
      add :hlc, :string, null: false
      add :kind, :string, null: false
      add :entity_sync_id, :string, null: false
      add :payload_json, :map, null: false
      add :status, :string, null: false, default: "pending"
      add :attempts, :integer, null: false, default: 0
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:sync_outbox, [:event_id])
    create index(:sync_outbox, [:workspace_id, :status, :id])

    create table(:sync_uploads, primary_key: false) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), primary_key: true
      add :key_epoch, :integer, null: false
      add :object_key, :string, null: false
      add :ciphertext, :binary, null: false
      add :through_id, :integer, null: false
    end

    create table(:sync_applied_events, primary_key: false) do
      add :event_id, :string, primary_key: true
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :applied_at, :utc_datetime, null: false
    end

    create table(:sync_field_clocks, primary_key: false) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), primary_key: true
      add :entity_id, :string, primary_key: true
      add :field, :string, primary_key: true
      add :hlc, :string, null: false
    end

    create index(:sync_field_clocks, [:workspace_id, :hlc])

    flush()

    for table <- @entities,
        [id] <- repo().query!("SELECT id FROM #{table} WHERE sync_id IS NULL").rows do
      repo().query!("UPDATE #{table} SET sync_id = ? WHERE id = ?", [Id.generate(), id])
    end
  end

  def down do
    drop table(:sync_field_clocks)
    drop table(:sync_applied_events)
    drop table(:sync_uploads)
    drop table(:sync_outbox)
    drop table(:message_reactions)

    alter table(:runs) do
      remove :executor
      remove :owner_user_id
      remove :owner_device_id
      remove :owner_name
      remove :allow_team_control
      remove :trace_manifest
    end

    alter table(:threads) do
      remove :repo_alias
      remove :spec_rel_path
    end

    alter table(:messages) do
      remove :actor_user_id
      remove :actor_avatar_url
    end

    drop unique_index(:workspaces, [:cloud_workspace_id])

    alter table(:workspaces) do
      remove :cloud_workspace_id
      remove :cloud_user_id
      remove :cloud_role
      remove :sync_mode
      remove :last_workspace_seq
      remove :repo_bindings
      remove :org_policy
    end

    for table <- @entities do
      drop unique_index(table, [:sync_id])

      alter table(table) do
        remove :sync_id
      end
    end
  end
end
