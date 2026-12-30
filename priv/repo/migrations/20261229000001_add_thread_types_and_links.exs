defmodule FactoryHarnessUi.Repo.Migrations.AddThreadTypesAndLinks do
  use Ecto.Migration

  def change do
    alter table(:threads) do
      add :thread_type, :string, default: "spec", null: false
      add :source_thread_id, references(:threads, on_delete: :nilify_all)
      add :design_package_path, :string
    end

    create index(:threads, [:source_thread_id])
  end
end
