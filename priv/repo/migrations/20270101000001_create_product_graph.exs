defmodule FactoryHarnessUi.Repo.Migrations.CreateProductGraph do
  use Ecto.Migration

  def change do
    create table(:workspace_product_graphs) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :root_path, :string
      add :auto_drift_enabled, :boolean, default: false, null: false
      add :last_indexed_at, :utc_datetime
      add :digest, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:workspace_product_graphs, [:workspace_id])

    create table(:product_surfaces) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :screen_id, :string, null: false
      add :slug, :string, null: false
      add :name, :string, null: false
      add :repository, :string
      add :route_pattern, :string
      add :sample_path, :string
      add :shell_group, :string
      add :implementation_status, :string, default: "planned", null: false
      add :polish_state, :string, default: "planned", null: false
      add :ai_triage_count, :integer, default: 0, null: false
      add :design_package_path, :string
      add :design_screen_id, :string
      add :live_capture_path, :string
      add :design_capture_path, :string
      add :shared_journey_count, :integer, default: 0, null: false
      add :inbound_count, :integer, default: 0, null: false
      add :outbound_count, :integer, default: 0, null: false
      add :promises_json, {:array, :string}, default: [], null: false
      add :source_files_json, {:array, :string}, default: [], null: false
      add :digest, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:product_surfaces, [:workspace_id, :screen_id])
    create unique_index(:product_surfaces, [:workspace_id, :slug])

    create table(:product_journeys) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :journey_id, :string, null: false
      add :slug, :string, null: false
      add :title, :string, null: false
      add :actor, :string
      add :trigger, :text
      add :outcome, :text
      add :status, :string, default: "planned", null: false
      add :step_count, :integer, default: 0, null: false
      add :seam_count, :integer, default: 0, null: false
      add :needs_polish_count, :integer, default: 0, null: false
      add :surface_ids_json, {:array, :string}, default: [], null: false
      add :continues_in_json, {:array, :string}, default: [], null: false
      add :digest, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:product_journeys, [:workspace_id, :journey_id])
    create unique_index(:product_journeys, [:workspace_id, :slug])

    create table(:product_connections) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :edge_key, :string, null: false
      add :from_surface_id, :string, null: false
      add :to_surface_id, :string
      add :journey_id, :string
      add :step_position, :integer
      add :kind, :string, null: false
      add :channel, :string
      add :trigger_cta, :string
      add :context_established_json, {:array, :string}, default: [], null: false
      add :context_required_json, {:array, :string}, default: [], null: false
      add :context_lost_json, {:array, :string}, default: [], null: false
      add :risk_severity, :string
      add :citations_json, {:array, :string}, default: [], null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:product_connections, [:workspace_id, :edge_key])
    create index(:product_connections, [:workspace_id, :from_surface_id])
    create index(:product_connections, [:workspace_id, :to_surface_id])
    create index(:product_connections, [:workspace_id, :journey_id])
  end
end
