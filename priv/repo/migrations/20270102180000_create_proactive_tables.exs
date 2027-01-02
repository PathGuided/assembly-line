defmodule FactoryHarnessUi.Repo.Migrations.CreateProactiveTables do
  use Ecto.Migration

  def change do
    create table(:proactive_configs) do
      add :thread_id, references(:threads, on_delete: :delete_all), null: false
      add :enabled, :boolean, null: false, default: false
      add :cadence_hours, :integer, null: false, default: 24
      add :standing_brief, :text, null: false, default: ""
      add :last_checked_at, :utc_datetime
      add :last_source_digest, :string
      add :snoozed_until, :utc_datetime
      add :snooze_reason, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:proactive_configs, [:thread_id])

    create table(:proactive_runs) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :thread_id, references(:threads, on_delete: :delete_all), null: false
      add :trigger, :string, null: false, default: "manual"
      add :outcome, :string, null: false
      add :stage_reached, :integer, null: false, default: 0
      add :source_digest, :string
      add :delta_summary, :text
      add :gatekeeper_model, :string
      add :scout_model, :string
      add :skeptic_model, :string
      add :tool_calls_count, :integer, null: false, default: 0
      add :duration_ms, :integer, null: false, default: 0
      add :reason, :text
      add :draft_id, :integer

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:proactive_runs, [:thread_id, :inserted_at])
    create index(:proactive_runs, [:workspace_id, :inserted_at])

    create table(:proactive_drafts) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :thread_id, references(:threads, on_delete: :delete_all), null: false
      add :run_id, references(:proactive_runs, on_delete: :nilify_all)
      add :status, :string, null: false, default: "pending"
      add :title, :string, null: false
      add :why_now, :text, null: false
      add :insight_markdown, :text, null: false
      add :affected_item, :string
      add :cited_evidence, :map, null: false, default: %{}
      add :uncertainty, :text
      add :proposed_offers, :map, null: false, default: %{}
      add :verifier_notes, :text
      add :scout_model, :string
      add :skeptic_model, :string
      add :snoozed_until, :utc_datetime
      add :dismiss_reason, :string
      add :accepted_offer_kind, :string
      add :accepted_target_id, :string
      add :resolved_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:proactive_drafts, [:thread_id, :status, :inserted_at])
    create index(:proactive_drafts, [:workspace_id, :status])
  end
end
