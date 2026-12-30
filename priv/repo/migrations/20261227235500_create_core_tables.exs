defmodule FactoryHarnessUi.Repo.Migrations.CreateCoreTables do
  use Ecto.Migration

  def change do
    create table(:workspaces) do
      add :name, :string, null: false
      add :repo_paths, {:array, :string}, null: false, default: []
      add :default_planner, :string, null: false, default: "claude"
      add :default_builder, :string, null: false, default: "tencent/hy4.1-flash"
      add :default_reviewer, :string, null: false, default: "meta/muse-ember-1.1"
      add :default_budget_usd, :float, null: false, default: 5.0

      timestamps(type: :utc_datetime)
    end

    create table(:threads) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :slug, :string, null: false
      add :title, :string, null: false
      add :repo_path, :string, null: false
      add :spec_dir, :string, null: false
      add :planner, :string, null: false, default: "claude"
      add :builder, :string, null: false, default: "tencent/hy4.1-flash"
      add :reviewer, :string, null: false, default: "meta/muse-ember-1.1"
      add :status, :string, null: false, default: "draft"
      add :pr_url, :string
      add :pr_number, :integer

      timestamps(type: :utc_datetime)
    end

    create index(:threads, [:workspace_id])
    create unique_index(:threads, [:workspace_id, :slug])

    create table(:messages) do
      add :thread_id, references(:threads, on_delete: :delete_all), null: false
      add :role, :string, null: false
      add :author, :string, null: false
      add :kind, :string, null: false, default: "chat"
      add :body, :text, null: false, default: ""
      add :metadata, :map, null: false, default: %{}

      timestamps(type: :utc_datetime)
    end

    create index(:messages, [:thread_id])

    create table(:runs) do
      add :thread_id, references(:threads, on_delete: :delete_all), null: false
      add :repo_path, :string, null: false
      add :checkout_dir, :string
      add :run_dir, :string
      add :builder_model, :string, null: false
      add :reviewer_model, :string
      add :budget_usd, :float, null: false, default: 5.0
      add :status, :string, null: false, default: "starting"
      add :cost_usd, :float, null: false, default: 0.0
      add :decision_json, :map
      add :result_json, :map
      add :error_message, :text

      timestamps(type: :utc_datetime)
    end

    create index(:runs, [:thread_id])
  end
end
