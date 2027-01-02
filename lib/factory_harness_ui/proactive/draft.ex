defmodule FactoryHarnessUi.Proactive.Draft do
  @moduledoc """
  Private review-tray Insight & Offer card produced by the Proactive Scout
  (`proactive_drafts`). Stored strictly outside `messages` so unreviewed drafts
  never pollute thread history or re-trigger background scouts.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias FactoryHarnessUi.Proactive.Run
  alias FactoryHarnessUi.Threads.Thread
  alias FactoryHarnessUi.Workspaces.Workspace

  @statuses ~w(pending accepted snoozed dismissed)
  @dismiss_reasons ~w(already_done stale wrong not_useful)

  schema "proactive_drafts" do
    field :status, :string, default: "pending"
    field :title, :string
    field :why_now, :string
    field :insight_markdown, :string
    field :affected_item, :string
    field :cited_evidence, :map, default: %{}
    field :uncertainty, :string
    field :proposed_offers, :map, default: %{}
    field :verifier_notes, :string
    field :scout_model, :string
    field :skeptic_model, :string
    field :snoozed_until, :utc_datetime
    field :dismiss_reason, :string
    field :accepted_offer_kind, :string
    field :accepted_target_id, :string
    field :resolved_at, :utc_datetime

    belongs_to :workspace, Workspace
    belongs_to :thread, Thread
    belongs_to :run, Run

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses
  def dismiss_reasons, do: @dismiss_reasons

  def evidence_list(%__MODULE__{cited_evidence: %{"items" => items}}) when is_list(items),
    do: items

  def evidence_list(_), do: []

  def offers_list(%__MODULE__{proposed_offers: %{"items" => items}}) when is_list(items),
    do: items

  def offers_list(_), do: []

  def changeset(draft, attrs) do
    draft
    |> cast(attrs, [
      :workspace_id,
      :thread_id,
      :run_id,
      :status,
      :title,
      :why_now,
      :insight_markdown,
      :affected_item,
      :cited_evidence,
      :uncertainty,
      :proposed_offers,
      :verifier_notes,
      :scout_model,
      :skeptic_model,
      :snoozed_until,
      :dismiss_reason,
      :accepted_offer_kind,
      :accepted_target_id,
      :resolved_at
    ])
    |> validate_required([
      :workspace_id,
      :thread_id,
      :status,
      :title,
      :why_now,
      :insight_markdown
    ])
    |> validate_inclusion(:status, @statuses)
    |> validate_dismiss_reason()
    |> foreign_key_constraint(:workspace_id)
    |> foreign_key_constraint(:thread_id)
  end

  defp validate_dismiss_reason(changeset) do
    case get_field(changeset, :dismiss_reason) do
      nil -> changeset
      reason when reason in @dismiss_reasons -> changeset
      _ -> add_error(changeset, :dismiss_reason, "is invalid")
    end
  end
end
