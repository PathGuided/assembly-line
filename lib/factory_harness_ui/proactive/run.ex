defmodule FactoryHarnessUi.Proactive.Run do
  @moduledoc """
  Private local ledger of every Proactive Scout execution (`proactive_runs`),
  including quiet/silent outcomes (`no_change`, `not_actionable`,
  `suppressed_by_verifier`, `deferred`, `budget_exhausted`).
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias FactoryHarnessUi.Threads.Thread
  alias FactoryHarnessUi.Workspaces.Workspace

  @outcomes ~w(draft_created no_change not_actionable suppressed_by_verifier deferred budget_exhausted error)
  @triggers ~w(manual scheduled event)

  schema "proactive_runs" do
    field :trigger, :string, default: "manual"
    field :outcome, :string
    field :stage_reached, :integer, default: 0
    field :source_digest, :string
    field :delta_summary, :string
    field :gatekeeper_model, :string
    field :scout_model, :string
    field :skeptic_model, :string
    field :tool_calls_count, :integer, default: 0
    field :duration_ms, :integer, default: 0
    field :reason, :string
    field :draft_id, :integer

    belongs_to :workspace, Workspace
    belongs_to :thread, Thread

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def outcomes, do: @outcomes

  def changeset(run, attrs) do
    run
    |> cast(attrs, [
      :workspace_id,
      :thread_id,
      :trigger,
      :outcome,
      :stage_reached,
      :source_digest,
      :delta_summary,
      :gatekeeper_model,
      :scout_model,
      :skeptic_model,
      :tool_calls_count,
      :duration_ms,
      :reason,
      :draft_id
    ])
    |> validate_required([:workspace_id, :thread_id, :trigger, :outcome, :stage_reached])
    |> validate_inclusion(:outcome, @outcomes)
    |> validate_inclusion(:trigger, @triggers)
    |> foreign_key_constraint(:workspace_id)
    |> foreign_key_constraint(:thread_id)
  end
end
