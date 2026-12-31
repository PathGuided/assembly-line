defmodule FactoryHarnessUi.Repo.Migrations.AddWorkspaceVaultId do
  use Ecto.Migration

  def change do
    alter table(:workspaces) do
      add :vault_id, :string
    end

    execute "UPDATE workspaces SET vault_id = lower(hex(randomblob(16)))", "SELECT 1"
    create unique_index(:workspaces, [:vault_id])
  end
end
