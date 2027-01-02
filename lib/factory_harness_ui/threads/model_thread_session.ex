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
          where: s.thread_id == ^thread_id and s.last_seen_local_seq >= ^local_seq
        ),
        set: [
          external_session_id: nil,
          prefix_anchor_msg_id: nil,
          last_seen_local_seq: 0,
          last_seen_message_id: nil
        ]
      )

    {:ok, count}
  end

  def invalidate_for_message(_, _), do: {:ok, 0}
end
