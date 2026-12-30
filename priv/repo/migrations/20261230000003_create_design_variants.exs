defmodule FactoryHarnessUi.Repo.Migrations.CreateDesignVariants do
  use Ecto.Migration

  def change do
    create table(:design_variant_batches) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :thread_id, references(:threads, on_delete: :delete_all), null: false
      add :package_key, :string, null: false
      add :screen_rel, :string, null: false
      add :base_sha256, :string, null: false
      add :directions, {:array, :string}, null: false
      add :custom_direction, :string
      add :explore_boldly, :boolean, default: false, null: false
      add :requested_count, :integer, null: false
      timestamps(type: :utc_datetime)
    end

    create index(:design_variant_batches, [:thread_id, :package_key, :screen_rel, :id])

    create table(:design_screen_variants) do
      add :batch_id, references(:design_variant_batches, on_delete: :delete_all), null: false
      add :slot, :string, null: false
      add :status, :string, null: false
      add :html_gzip, :binary
      add :sha256, :string
      add :added_lines, :integer
      add :removed_lines, :integer
      add :error, :string
      timestamps(type: :utc_datetime)
    end

    create unique_index(:design_screen_variants, [:batch_id, :slot])
  end
end
