defmodule FactoryHarnessUi.Repo.Migrations.AddProfileImages do
  use Ecto.Migration

  def change do
    alter table(:messages) do
      add :author_profile_id, :string
    end

    create table(:profile_images, primary_key: false) do
      add :profile_id, :string, null: false, primary_key: true
      add :version, :string, null: false
      add :pixels, :binary, null: false
    end

    create unique_index(:profile_images, [:version])
  end
end
