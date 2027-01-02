defmodule FactoryHarnessUi.Threads.ModelThreadSession do
  @moduledoc """
  Local-only (never synced) per-thread, per-scope, per-model session & delta
  cursor handle.

  Coordinates both:
  - Stateful local CLI harnesses (`claude`, `codex`, `agy`, `pi`) via
    `external_session_id` + `last_seen_local_seq` delta catch-up
  - Stateless HTTP API models (`http`) via stable `prefix_anchor_msg_id`
    boundaries for provider KV prompt cache reuse
  """

  use Ecto.Schema

  import Ecto.Changeset
  import Ecto.Query, warn: false

  alias FactoryHarnessUi.Repo
  alias FactoryHarnessUi.Threads.Thread

  @harnesses ~w(claude codex agy pi http)

  schema "model_thread_sessions" do
    field :scope_parent_id, :integer
    field :scope_key, :string, default: "main"
    field :model_key, :string
    field :harness, :string, default: "http"
    field :external_session_id, :string
    field :prefix_anchor_msg_id, :integer
    field :last_seen_local_seq, :integer, default: 0
    field :last_seen_message_id, :integer
    field :pending_reply_ids, {:array, :integer}, default: []
    field :turn_token, :string
    field :pending_through_seq, :integer, default: 0
    field :last_used_at, :utc_datetime

    belongs_to :thread, Thread

    timestamps(type: :utc_datetime)
  end

  def harnesses, do: @harnesses

  def scope_key(nil), do: "main"
  def scope_key(parent_id) when is_integer(parent_id) and parent_id > 0, do: "reply:#{parent_id}"
  def scope_key(_), do: "main"

  def changeset(session, attrs) do
    session
    |> cast(attrs, [
      :thread_id,
      :scope_parent_id,
      :scope_key,
      :model_key,
      :harness,
      :external_session_id,
      :prefix_anchor_msg_id,
      :last_seen_local_seq,
      :last_seen_message_id,
      :pending_reply_ids,
      :turn_token,
      :pending_through_seq,
      :last_used_at
    ])
    |> validate_required([:thread_id, :scope_key, :model_key, :harness])
    |> validate_inclusion(:harness, @harnesses)
    |> unique_constraint([:thread_id, :scope_key, :model_key])
    |> foreign_key_constraint(:thread_id)
  end

  @spec get(integer(), integer() | nil, String.t()) :: %__MODULE__{} | nil
  def get(thread_id, scope_parent_id, model_key)
      when is_integer(thread_id) and is_binary(model_key) do
    Repo.get_by(__MODULE__,
      thread_id: thread_id,
      scope_key: scope_key(scope_parent_id),
      model_key: model_key
    )
  end

  def get(_, _, _), do: nil

  @spec list_for_thread(integer(), keyword()) :: [%__MODULE__{}]
  def list_for_thread(thread_id, opts \\ []) when is_integer(thread_id) do
    base =
      from s in __MODULE__,
        where: s.thread_id == ^thread_id,
        order_by: [desc: s.last_used_at, asc: s.model_key]

    query =
      case Keyword.fetch(opts, :scope_parent_id) do
        {:ok, parent_id} ->
          where(base, [s], s.scope_key == ^scope_key(parent_id))

        :error ->
          base
      end

    Repo.all(query)
  end

  @spec upsert(integer(), integer() | nil, String.t(), map()) ::
          {:ok, %__MODULE__{}} | {:error, Ecto.Changeset.t()}
  def upsert(thread_id, scope_parent_id, model_key, attrs)
      when is_integer(thread_id) and is_binary(model_key) and is_map(attrs) do
    skey = scope_key(scope_parent_id)
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    params =
      attrs
      |> Map.put(:thread_id, thread_id)
      |> Map.put(:scope_parent_id, scope_parent_id)
      |> Map.put(:scope_key, skey)
      |> Map.put(:model_key, model_key)
      |> Map.put_new(:last_used_at, now)

    existing = get(thread_id, scope_parent_id, model_key)

    (existing || %__MODULE__{})
    |> changeset(params)
    |> Repo.insert_or_update()
  end

  # Keep the write transaction short. Edits and resets can revoke this
  # reservation while the provider runs, including during the first cold turn.
  def begin_turn(thread_id, scope_parent_id, model_key, through_seq) do
    {:ok, session} =
      Repo.transact(
        fn ->
          upsert(thread_id, scope_parent_id, model_key, %{
            turn_token: Ecto.UUID.generate(),
            pending_through_seq: through_seq
          })
        end,
        mode: :immediate
      )

    session
  end

  def cancel_turn(thread_id, token) when is_binary(token) do
    Repo.update_all(
      from(s in __MODULE__, where: s.thread_id == ^thread_id and s.turn_token == ^token),
      set: [turn_token: nil, pending_through_seq: 0]
    )
  end

  def finish_turn(thread_id, scope_parent_id, model_key, token, snapshot_id, attrs)
      when is_binary(token) do
    Repo.transact(
      fn ->
        case get(thread_id, scope_parent_id, model_key) do
          %{turn_token: ^token} = session ->
            # Several prompts can be queued before the first reply. Retain
            # only our own replies beyond the latest consumed input.
            pending_ids =
              [attrs.last_seen_message_id | session.pending_reply_ids]
              |> Enum.filter(&(is_integer(&1) and &1 > (snapshot_id || 0)))

            session
            |> changeset(
              Map.merge(attrs, %{
                turn_token: nil,
                pending_through_seq: 0,
                pending_reply_ids: pending_ids
              })
            )
            |> Repo.update()

          _ ->
            {:error, :stale_turn}
        end
      end,
      mode: :immediate
    )
  end

  @doc "Resets a single model's local session handle (forces cold start on next turn)."
  @spec reset(integer(), integer() | nil, String.t()) :: :ok
  def reset(thread_id, scope_parent_id, model_key)
      when is_integer(thread_id) and is_binary(model_key) do
    skey = scope_key(scope_parent_id)

    Repo.delete_all(
      from s in __MODULE__,
        where: s.thread_id == ^thread_id and s.scope_key == ^skey and s.model_key == ^model_key
    )

    :ok
  end

  @doc "Resets all local model sessions for a thread (or a specific side thread)."
  @spec reset_thread(integer(), keyword()) :: {non_neg_integer(), nil}
  def reset_thread(thread_id, opts \\ []) when is_integer(thread_id) do
    base = from(s in __MODULE__, where: s.thread_id == ^thread_id)

    query =
      case Keyword.fetch(opts, :scope_parent_id) do
        {:ok, parent_id} -> where(base, [s], s.scope_key == ^scope_key(parent_id))
        :error -> base
      end

    Repo.delete_all(query)
  end

  @doc """
  Invalidates any local model session in `thread_id` that already observed a
  message at `local_seq` (or earlier) when that message is edited or deleted,
  preventing resumed CLI sessions from retaining stale/deleted facts.
  """
  @spec invalidate_for_message(integer(), integer() | nil) :: {:ok, non_neg_integer()}
  def invalidate_for_message(thread_id, local_seq)
      when is_integer(thread_id) and is_integer(local_seq) and local_seq > 0 do
    {count, _} =
      Repo.update_all(
        from(s in __MODULE__,
          where:
            s.thread_id == ^thread_id and
              (s.last_seen_local_seq >= ^local_seq or s.pending_through_seq >= ^local_seq or
                 s.last_seen_message_id >= ^local_seq)
        ),
        set: [
          turn_token: nil,
          pending_through_seq: 0,
          external_session_id: nil,
          prefix_anchor_msg_id: nil,
          pending_reply_ids: [],
          last_seen_local_seq: 0,
          last_seen_message_id: nil
        ]
      )

    {:ok, count}
  end

  def invalidate_for_message(_, _), do: {:ok, 0}
end
