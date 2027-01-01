defmodule FactoryHarnessUi.Repo.Migrations.CreateQaTables do
  use Ecto.Migration

  def change do
    create table(:qa_sites) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :slug, :string, null: false
      add :name, :string, null: false
      add :base_url, :string, null: false
      add :start_command, :string
      add :health_path, :string, default: "/", null: false
      add :repository, :string
      add :frozen_dataset_ref, :string
      add :auth_profile_status, :string, default: "none", null: false
      add :auth_checked_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:qa_sites, [:workspace_id, :slug])

    create table(:qa_suites) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :site_id, references(:qa_sites, on_delete: :delete_all), null: false
      add :slug, :string, null: false
      add :title, :string, null: false
      add :journey_id, :string
      add :surface_ids_json, {:array, :string}, default: [], null: false
      add :frozen_dataset_ref, :string
      add :scenarios_json, {:array, :map}, default: [], null: false
      add :include_in_verification, :boolean, default: false, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:qa_suites, [:workspace_id, :slug])
    create index(:qa_suites, [:workspace_id, :include_in_verification])
    create index(:qa_suites, [:site_id])

    create table(:qa_runs) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :suite_id, references(:qa_suites, on_delete: :delete_all), null: false
      add :site_id, references(:qa_sites, on_delete: :delete_all), null: false
      add :verification_id, references(:verifications, on_delete: :nilify_all)
      add :frozen_run_id, references(:frozen_data_runs, on_delete: :nilify_all)
      add :trigger, :string, default: "manual", null: false
      add :status, :string, default: "queued", null: false
      add :open_p1_count, :integer, default: 0, null: false
      add :pillars_summary_json, :map, default: %{}, null: false
      add :commit_sha, :string
      add :artifacts_dir, :string
      add :error_message, :text
      add :started_at, :utc_datetime
      add :finished_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:qa_runs, [:workspace_id, :suite_id, :inserted_at])
    create index(:qa_runs, [:workspace_id, :status])
    create index(:qa_runs, [:verification_id])

    create table(:qa_scenario_results) do
      add :qa_run_id, references(:qa_runs, on_delete: :delete_all), null: false
      add :scenario_id, :string, null: false
      add :title, :string, null: false
      add :screen_id, :string
      add :route, :string
      add :status, :string, default: "unassessed", null: false
      add :pillars_json, :map, default: %{}, null: false
      add :capture_rel_path, :string
      add :capture_width, :integer
      add :capture_height, :integer
      add :pins_json, {:array, :map}, default: [], null: false
      add :console_errors_json, {:array, :map}, default: [], null: false
      add :failure_group_key, :string
      add :duration_ms, :integer

      timestamps(type: :utc_datetime)
    end

    create index(:qa_scenario_results, [:qa_run_id])
    create index(:qa_scenario_results, [:screen_id])
  end
end
