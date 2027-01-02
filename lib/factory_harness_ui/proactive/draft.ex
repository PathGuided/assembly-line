defmodule FactoryHarnessUi.Proactive.Draft do
  @moduledoc """
  Private review-tray Insight & Offer card produced by the Proactive Scout
  (`proactive_drafts`). Stored strictly outside `messages` so unreviewed drafts
  never pollute thread history or re-trigger background scouts.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias FactoryHarnessUi.{Repo, Threads, Workspaces}
  alias FactoryHarnessUi.Sync.DocBridge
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
    field :resolved_by_name, :string
    field :resolved_by_user_id, :string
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

  # Serialize decisions across tabs. Verify the persisted draft before any
  # side effect and publish notifications only after a successful commit.
  def resolve(%__MODULE__{} = draft, action) do
    Threads.defer_broadcasts(fn ->
      Repo.transact(
        fn ->
          with %__MODULE__{} = current <-
                 Repo.get_by(__MODULE__,
                   id: draft.id,
                   thread_id: draft.thread_id,
                   workspace_id: draft.workspace_id
                 ),
               true <- available?(current),
               %Thread{archived_at: nil} = thread <- Threads.get_thread(current.thread_id),
               true <- thread.workspace_id == current.workspace_id,
               workspace <- Workspaces.get_workspace(current.workspace_id),
               true <- DocBridge.writable?(workspace) do
            action.(current, thread, workspace)
          else
            _ -> {:error, :unavailable}
          end
        end,
        mode: :immediate
      )
    end)
  end

  defp available?(%{status: "pending"}), do: true

  defp available?(%{status: "snoozed", snoozed_until: %DateTime{} = until}),
    do: DateTime.compare(until, DateTime.utc_now()) != :gt

  defp available?(_), do: false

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
      :resolved_by_name,
      :resolved_by_user_id,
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
