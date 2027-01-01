defmodule FactoryHarnessUi.Qa.Run do
  @moduledoc """
  Persisted execution of a `Qa.Suite` against its registered `Qa.Site`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias FactoryHarnessUi.FrozenData.Run, as: FrozenRun
  alias FactoryHarnessUi.Qa.{ScenarioResult, Site, Suite}
  alias FactoryHarnessUi.Threads.Verification
  alias FactoryHarnessUi.Workspaces.Workspace

  @statuses ~w(queued running passed failed unassessed cancelled error)
  @triggers ~w(manual verification post_merge)
  @terminal_statuses ~w(passed failed unassessed cancelled error)
  @completed_statuses ~w(passed failed unassessed)

  schema "qa_runs" do
    field :trigger, :string, default: "manual"
    field :status, :string, default: "queued"
    field :open_p1_count, :integer, default: 0
    field :pillars_summary_json, :map, default: %{}
    field :commit_sha, :string
    field :artifacts_dir, :string
    field :error_message, :string
    field :started_at, :utc_datetime
    field :finished_at, :utc_datetime

    belongs_to :workspace, Workspace
    belongs_to :suite, Suite
    belongs_to :site, Site
    belongs_to :verification, Verification
    belongs_to :frozen_run, FrozenRun
    has_many :scenario_results, ScenarioResult, foreign_key: :qa_run_id

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses
  def triggers, do: @triggers
  def terminal_statuses, do: @terminal_statuses
  def completed_statuses, do: @completed_statuses

  @doc false
  def changeset(run, attrs) do
    run
    |> cast(attrs, [
      :workspace_id,
      :suite_id,
      :site_id,
      :verification_id,
      :frozen_run_id,
      :trigger,
      :status,
      :open_p1_count,
      :pillars_summary_json,
      :commit_sha,
      :artifacts_dir,
      :error_message,
      :started_at,
      :finished_at
    ])
    |> validate_required([
      :workspace_id,
      :suite_id,
      :site_id,
      :trigger,
      :status,
      :pillars_summary_json,
      :open_p1_count
    ])
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:trigger, @triggers)
    |> validate_number(:open_p1_count, greater_than_or_equal_to: 0)
    |> foreign_key_constraint(:workspace_id)
    |> foreign_key_constraint(:suite_id)
    |> foreign_key_constraint(:site_id)
  end
end
