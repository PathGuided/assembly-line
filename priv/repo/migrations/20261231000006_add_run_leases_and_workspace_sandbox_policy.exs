defmodule FactoryHarnessUi.Repo.Migrations.AddRunLeasesAndWorkspaceSandboxPolicy do
  use Ecto.Migration

  def change do
    alter table(:runs) do
      add :inference_lease_hash, :string
      add :inference_lease_expires_at, :utc_datetime
      add :sandbox_mode, :string
      add :egress_proxy_port, :integer
    end

    create index(:runs, [:inference_lease_hash])

    alter table(:workspaces) do
      add :sandbox_policy, :map, default: %{}, null: false
    end
  end
end
