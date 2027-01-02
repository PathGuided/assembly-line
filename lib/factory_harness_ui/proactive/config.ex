defmodule FactoryHarnessUi.Proactive.Config do
  @moduledoc """
  Local-only per-thread Proactive Scout configuration and deterministic Stage 0
  source cursor (`proactive_configs`).
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias FactoryHarnessUi.Threads.Thread

  schema "proactive_configs" do
    field :enabled, :boolean, default: false
    field :cadence_hours, :integer, default: 24
    field :standing_brief, :string, default: ""
    field :last_checked_at, :utc_datetime
    field :last_source_digest, :string
    field :snoozed_until, :utc_datetime
    field :snooze_reason, :string

    belongs_to :thread, Thread

    timestamps(type: :utc_datetime)
  end

  def active?(%__MODULE__{} = cfg, now) do
    cfg.enabled and
      (is_nil(cfg.snoozed_until) or DateTime.compare(cfg.snoozed_until, now) != :gt)
  end

  def due?(cfg, now) do
    active?(cfg, now) and
      (is_nil(cfg.last_checked_at) or
         DateTime.diff(now, cfg.last_checked_at, :second) >= cfg.cadence_hours * 3600)
  end

  def changeset(config, attrs) do
    config
    |> cast(attrs, [
      :thread_id,
      :enabled,
      :cadence_hours,
      :standing_brief,
      :last_checked_at,
      :last_source_digest,
      :snoozed_until,
      :snooze_reason
    ])
    |> update_change(:standing_brief, &(&1 || ""))
    |> validate_required([:thread_id])
    |> validate_number(:cadence_hours, greater_than_or_equal_to: 1, less_than_or_equal_to: 168)
    |> unique_constraint(:thread_id)
    |> foreign_key_constraint(:thread_id)
  end
end
