defmodule FactoryHarnessUi.Proactive do
  @moduledoc """
  Public context for Per-Thread Proactive Scouts & Offers.

  Enforces the core contract:
  - Workspace is the attention fence; Thread is the focus.
  - Humans own commitments (`initiatives.md`, `todo.md`); scouts research,
    synthesize, and **offer** inside a quiet private review tray (`proactive_drafts`).
  - Every run — including silent ones (`no_change`, `not_actionable`,
    `suppressed_by_verifier`, `deferred`) — is recorded in `proactive_runs`.
  """

  import Ecto.Query, warn: false

  alias FactoryHarnessUi.{Repo, Threads, Workspaces}
  alias FactoryHarnessUi.Proactive.{Config, Draft, Offers, Pipeline, Run}
  alias FactoryHarnessUi.Threads.Thread

  # -- Config & Opt-In ------------------------------------------------------

  @spec get_config(integer()) :: Config.t() | nil
  def get_config(thread_id) when is_integer(thread_id) do
    Repo.get_by(Config, thread_id: thread_id)
  end

  @spec get_or_default_config(integer()) :: Config.t()
  def get_or_default_config(thread_id) when is_integer(thread_id) do
    get_config(thread_id) ||
      %Config{thread_id: thread_id, enabled: false, cadence_hours: 24, standing_brief: ""}
  end

  @spec upsert_config(Thread.t() | integer(), map()) ::
          {:ok, Config.t()} | {:error, Ecto.Changeset.t()}
  def upsert_config(%Thread{id: tid, workspace_id: ws_id}, attrs) when is_map(attrs) do
    with {:ok, cfg} <- upsert_config(tid, attrs) do
      broadcast_updated(ws_id, tid)
      {:ok, cfg}
    end
  end

  def upsert_config(thread_id, attrs) when is_integer(thread_id) and is_map(attrs) do
    existing = get_config(thread_id)

    (existing || %Config{thread_id: thread_id})
    |> Config.changeset(Map.put(attrs, :thread_id, thread_id))
    |> Repo.insert_or_update()
  end

  @spec set_enabled(Thread.t(), boolean(), keyword()) :: {:ok, Config.t()} | {:error, term()}
  def set_enabled(%Thread{} = thread, enabled?, opts \\ []) when is_boolean(enabled?) do
    attrs =
      %{enabled: enabled?}
      |> then(fn m ->
        case Keyword.get(opts, :standing_brief) do
          b when is_binary(b) -> Map.put(m, :standing_brief, String.trim(b))
          _ -> m
        end
      end)
      |> then(fn m ->
        case Keyword.get(opts, :cadence_hours) do
          h when is_integer(h) -> Map.put(m, :cadence_hours, h)
          _ -> m
        end
      end)

    upsert_config(thread, attrs)
  end

  @spec list_enabled_thread_ids() :: [integer()]
  def list_enabled_thread_ids do
    ids =
      Workspaces.list_workspaces()
      |> Enum.filter(&FactoryHarnessUi.Sync.DocBridge.writable?/1)
      |> Enum.map(& &1.id)

    from(c in Config,
      join: t in Thread,
      on: t.id == c.thread_id,
      where:
        t.workspace_id in ^ids and c.enabled == true and is_nil(t.archived_at) and
          t.thread_type != "general",
      select: c.thread_id
    )
    |> Repo.all()
  end

  # -- Drafts & Private Ledger Queries --------------------------------------

  @spec list_pending_drafts(integer()) :: [Draft.t()]
  def list_pending_drafts(thread_id) when is_integer(thread_id) do
    now = DateTime.utc_now()

    from(d in Draft,
      where:
        d.thread_id == ^thread_id and
          (d.status == "pending" or
             (d.status == "snoozed" and not is_nil(d.snoozed_until) and d.snoozed_until <= ^now)),
      order_by: [desc: d.inserted_at, desc: d.id]
    )
    |> Repo.all()
  end

  @spec pending_count(integer()) :: non_neg_integer()
  def pending_count(thread_id) when is_integer(thread_id) do
    length(list_pending_drafts(thread_id))
  end

  @spec pending_counts_by_thread(integer()) :: %{integer() => non_neg_integer()}
  def pending_counts_by_thread(workspace_id) when is_integer(workspace_id) do
    now = DateTime.utc_now()

    from(d in Draft,
      where:
        d.workspace_id == ^workspace_id and
          (d.status == "pending" or
             (d.status == "snoozed" and not is_nil(d.snoozed_until) and d.snoozed_until <= ^now)),
      group_by: d.thread_id,
      select: {d.thread_id, count(d.id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  @spec list_recent_runs(integer(), keyword()) :: [Run.t()]
  def list_recent_runs(thread_id, opts \\ []) when is_integer(thread_id) do
    limit = Keyword.get(opts, :limit, 12)

    from(r in Run,
      where: r.thread_id == ^thread_id,
      order_by: [desc: r.inserted_at, desc: r.id],
      limit: ^limit
    )
    |> Repo.all()
  end

  @spec list_recent_dismissals(integer(), keyword()) :: [Draft.t()]
  def list_recent_dismissals(thread_id, opts \\ []) when is_integer(thread_id) do
    limit = Keyword.get(opts, :limit, 10)

    from(d in Draft,
      where: d.thread_id == ^thread_id and d.status == "dismissed",
      order_by: [desc: d.resolved_at, desc: d.id],
      limit: ^limit
    )
    |> Repo.all()
  end

  @spec list_recent_resolved_drafts(integer(), keyword()) :: [Draft.t()]
  def list_recent_resolved_drafts(thread_id, opts \\ []) when is_integer(thread_id) do
    limit = Keyword.get(opts, :limit, 8)

    from(d in Draft,
      where: d.thread_id == ^thread_id and d.status in ["accepted", "dismissed", "snoozed"],
      order_by: [desc: d.resolved_at, desc: d.id],
      limit: ^limit
    )
    |> Repo.all()
  end

  @spec get_draft(integer()) :: Draft.t() | nil
  def get_draft(id) when is_integer(id), do: Repo.get(Draft, id)

  # -- Run, Accept, Snooze, Dismiss -----------------------------------------

  @doc "Runs the 4-stage gated proactive pipeline for `thread`."
  def run_for_thread(%Thread{} = thread, opts \\ []) do
    result = Pipeline.run(thread, opts)
    if match?({:ok, _}, result), do: broadcast_updated(thread.workspace_id, thread.id)
    result
  end

  @doc "Accepts one concrete offer from `draft` (update knowledge, discuss in thread, or start new channel)."
  def accept_offer(%Draft{} = draft, offer_index_or_kind, opts \\ []) do
    with {:ok, result} <- Offers.accept(draft, offer_index_or_kind, opts) do
      broadcast_updated(draft.workspace_id, draft.thread_id)
      {:ok, result}
    end
  end

  @doc "Snoozes a draft and pauses the thread's scout until `until_dt`."
  @spec snooze_draft(Draft.t(), DateTime.t(), String.t() | nil, keyword()) ::
          {:ok, Draft.t()} | {:error, term()}
  def snooze_draft(%Draft{} = draft, %DateTime{} = until_dt, reason \\ nil, opts \\ []) do
    until_dt = DateTime.truncate(until_dt, :second)
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    resolve_draft(draft, fn current, _, _ ->
      with {:ok, updated} <-
             current
             |> Draft.changeset(%{
               status: "snoozed",
               snoozed_until: until_dt,
               resolved_by_name: Keyword.get(opts, :actor_name),
               resolved_by_user_id: Keyword.get(opts, :actor_user_id),
               resolved_at: now
             })
             |> Repo.update(),
           {:ok, _} <-
             upsert_config(current.thread_id, %{
               snoozed_until: until_dt,
               snooze_reason: reason || "Snoozed draft: #{current.title}"
             }) do
        {:ok, updated}
      end
    end)
  end

  @doc "Dismisses a draft with a 1-click feedback reason (`already_done | stale | wrong | not_useful`)."
  @spec dismiss_draft(Draft.t(), String.t(), keyword()) :: {:ok, Draft.t()} | {:error, term()}
  def dismiss_draft(%Draft{} = draft, reason, opts \\ []) when is_binary(reason) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    resolve_draft(draft, fn current, _, _ ->
      current
      |> Draft.changeset(%{
        status: "dismissed",
        dismiss_reason: reason,
        resolved_by_name: Keyword.get(opts, :actor_name),
        resolved_by_user_id: Keyword.get(opts, :actor_user_id),
        resolved_at: now
      })
      |> Repo.update()
    end)
  end

  defp resolve_draft(draft, action) do
    with {:ok, updated} <- Draft.resolve(draft, action) do
      broadcast_updated(updated.workspace_id, updated.thread_id)
      {:ok, updated}
    end
  end

  @doc false
  def broadcast_updated(workspace_id, thread_id) do
    Workspaces.broadcast(workspace_id, {:proactive_updated, workspace_id, thread_id})

    Phoenix.PubSub.broadcast(
      FactoryHarnessUi.PubSub,
      Threads.thread_topic(thread_id),
      {:proactive_updated, workspace_id, thread_id}
    )

    :ok
  rescue
    _ -> :ok
  end
end
