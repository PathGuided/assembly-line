defmodule FactoryHarnessUi.Threads.Verification do
  @moduledoc """
  Persisted post-review verification plan (Stage 1 Q1) and signed local
  execution verdict (Stage 2 Q2) associated with a Spec thread and run.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(planning planned running safe unsafe incomplete error unavailable)

  schema "verifications" do
    field :sync_id, :string, autogenerate: {FactoryHarnessUi.Sync.Id, :generate, []}
    field :status, :string, default: "planning"
    field :plan_path, :string
    field :receipts_dir, :string
    field :plan_json, :map
    field :contract_json, :map
    field :verdict_json, :map
    field :summary_markdown, :string
    field :error_message, :string
    field :started_at, :utc_datetime
    field :finished_at, :utc_datetime

    belongs_to :thread, FactoryHarnessUi.Threads.Thread
    belongs_to :run, FactoryHarnessUi.Threads.Run

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  @doc false
  def changeset(verification, attrs) do
    verification
    |> cast(attrs, [
      :thread_id,
      :run_id,
      :status,
      :plan_path,
      :receipts_dir,
      :plan_json,
      :contract_json,
      :verdict_json,
      :summary_markdown,
      :error_message,
      :started_at,
      :finished_at
    ])
    |> validate_required([:thread_id, :run_id, :status])
    |> validate_inclusion(:status, @statuses)
    |> foreign_key_constraint(:thread_id)
    |> foreign_key_constraint(:run_id)
  end
end
