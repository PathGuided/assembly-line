defmodule FactoryHarnessUi.Threads do
  @moduledoc """
  Context for spec threads, thread messages, Factory Harness runs,
  sticky workspace model defaults, and PubSub broadcasts.
  """

  import Ecto.Query, warn: false
  require Logger

  alias FactoryHarnessUi.Sync.Events
  alias FactoryHarnessUi.{DesignArtifacts, ModelCatalog, Models, PlannerSelection, Reasoning}
  alias FactoryHarnessUi.Design.Handoff
  alias FactoryHarnessUi.DesignSystems
  alias FactoryHarnessUi.Repo
  alias FactoryHarnessUi.SpecFiles
  alias FactoryHarnessUi.Threads.{Message, Run, Thread, Verification}
  alias FactoryHarnessUi.Workspaces
  alias FactoryHarnessUi.Workspaces.Workspace

  @roles [:planner, :builder, :reviewer]

  @pubsub FactoryHarnessUi.PubSub

  # --- PubSub helpers ---

  def thread_topic(thread_id), do: "thread:#{thread_id}"
  def workspace_topic(workspace_id), do: Workspaces.workspace_topic(workspace_id)

  def subscribe_activity, do: Phoenix.PubSub.subscribe(@pubsub, "workspace_activity")

  def subscribe_thread(thread_id) do
    Phoenix.PubSub.subscribe(@pubsub, thread_topic(thread_id))
  end

  def subscribe_workspace(workspace_id) do
    Workspaces.subscribe(workspace_id)
  end

  def broadcast_thread_updated(%Thread{id: thread_id, workspace_id: workspace_id}) do
    broadcast_thread_updated({thread_id, workspace_id})
  end

  def broadcast_thread_updated({thread_id, workspace_id}) do
    broadcast_thread_updated(thread_id, workspace_id, nil)
  end

  defp broadcast_thread_updated(thread_id, workspace_id, exclude) do
    defer_broadcast(fn ->
      broadcast_except(exclude, thread_topic(thread_id), {:thread_updated, thread_id})

      broadcast_except(
        exclude,
        workspace_topic(workspace_id),
        {:thread_updated, thread_id}
      )

      broadcast_except(
        exclude,
        "workspace_activity",
        {:workspace_activity, workspace_id, thread_id}
      )

      FactoryHarnessUi.Search.reindex_thread(thread_id)
      :ok
    end)
  end

  defp broadcast_thread_alert_cleared(thread_id, workspace_id, exclude) do
    defer_broadcast(fn ->
      broadcast_except(exclude, thread_topic(thread_id), {:thread_alert_cleared, thread_id})

      broadcast_except(
        exclude,
        workspace_topic(workspace_id),
        {:thread_alert_cleared, thread_id}
      )

      broadcast_except(
        exclude,
        "workspace_activity",
        {:workspace_alert_cleared, workspace_id, thread_id}
      )

      :ok
    end)
  end

  defp broadcast_except(nil, topic, event), do: Phoenix.PubSub.broadcast(@pubsub, topic, event)

  defp broadcast_except(pid, topic, event),
    do: Phoenix.PubSub.broadcast_from(@pubsub, pid, topic, event)

  @deferred_broadcasts_key :factory_harness_deferred_broadcasts

  @doc false
  def defer_broadcast(fun) when is_function(fun, 0) do
    case Process.get(@deferred_broadcasts_key) do
      :discard ->
        :ok

      pending when is_list(pending) ->
        Process.put(@deferred_broadcasts_key, [fun | pending])
        :ok

      _ ->
        fun.()
    end
  end

  # Recovery sends a single refresh after committing the final snapshot.
  @doc false
  def without_broadcasts(fun), do: with_broadcast_queue(:discard, fun)

  @doc false
  def defer_broadcasts(fun) do
    with_broadcast_queue([], fn ->
      result = fun.()
      {result, Process.get(@deferred_broadcasts_key)}
    end)
    |> case do
      {{:ok, _} = ok, pending} ->
        # An event has already committed. Never replay it because a subscriber failed.
        Enum.each(Enum.reverse(pending), &notify_after_commit/1)
        ok

      {error, _} ->
        error
    end
  end

  defp with_broadcast_queue(queue, fun) do
    previous = Process.put(@deferred_broadcasts_key, queue)

    try do
      fun.()
    after
      if is_nil(previous),
        do: Process.delete(@deferred_broadcasts_key),
        else: Process.put(@deferred_broadcasts_key, previous)
    end
  end

  defp notify_after_commit(fun) do
    fun.()
  rescue
    error ->
      Logger.warning("Thread notification failed after commit: #{inspect(error.__struct__)}")
  catch
    :exit, _ -> Logger.warning("Thread notification exited after commit")
  end

  def broadcast_planner_status(thread_id, workspace_id, status) do
    event = {:planner_status, thread_id, status}
    Phoenix.PubSub.broadcast(@pubsub, thread_topic(thread_id), event)
    Phoenix.PubSub.broadcast(@pubsub, workspace_topic(workspace_id), event)
    :ok
  end

  def broadcast_planner_stream_event(thread_id, progress_message_id, event)
      when is_integer(thread_id) and is_integer(progress_message_id) and is_map(event) do
    Phoenix.PubSub.broadcast(
      @pubsub,
      thread_topic(thread_id),
      {:planner_stream_event, thread_id, progress_message_id, event}
    )

    :ok
  end

  def broadcast_planner_stream_event(_, _, _), do: :ok

  def broadcast_verification_updated(%Verification{id: verification_id, thread_id: thread_id}) do
    if thread = get_thread(thread_id) do
      defer_broadcast(fn ->
        event = {:verification_updated, thread_id, verification_id}
        Phoenix.PubSub.broadcast(@pubsub, thread_topic(thread_id), event)
        Phoenix.PubSub.broadcast(@pubsub, workspace_topic(thread.workspace_id), event)
        :ok
      end)

      broadcast_thread_updated(thread)
    end

    :ok
  end

  # --- Threads ---

  def list_threads(workspace_id, opts \\ []) do
    thread_type =
      case Keyword.get(opts, :thread_type) do
        type when type in ["spec", "research", "design", "general"] -> type
        type when type in [:spec, :research, :design, :general] -> Atom.to_string(type)
        _ -> nil
      end

    archived_filter = Keyword.get(opts, :archived, :active)

    Thread
    |> where([t], t.workspace_id == ^workspace_id)
    |> maybe_filter_thread_type(thread_type)
    |> maybe_filter_archived(archived_filter)
    |> order_by([t], desc: t.pinned, desc: t.updated_at, desc: t.id)
    |> Repo.all()
  end

  @doc """
  Stamps `last_read_at` on `thread_id` to clear any unread indicator without
  emitting a sync/PubSub storm.
  """
  def mark_thread_read(nil), do: :ok

  def mark_thread_read(thread_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    from(t in Thread, where: t.id == ^thread_id)
    |> Repo.update_all(set: [last_read_at: now])

    :ok
  end

  @doc """
  Clears the current attention alert (`blocked`, `review`, `waiting_decision`,
  or blocked-run banner) on a thread by stamping `alert_cleared_at` and
  `last_read_at` locally without mutating thread status or run history.

  Any subsequent status transition (for example starting or resuming a run, or
  entering a new `blocked`/`review`/`waiting_decision` state) automatically
  clears `alert_cleared_at` so fresh alerts still surface.
  """
  def clear_thread_alert(thread_or_id, opts \\ [])

  def clear_thread_alert(nil, _opts), do: {:error, :not_found}

  def clear_thread_alert(%Thread{id: id, workspace_id: workspace_id} = thread, opts) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    exclude = Keyword.get(opts, :exclude)

    query =
      from t in Thread,
        where:
          t.id == ^id and t.alert_revision == ^thread.alert_revision and
            t.status == ^thread.status and is_nil(t.alert_cleared_at)

    case Repo.update_all(query, set: [alert_cleared_at: now, last_read_at: now]) do
      {1, _} ->
        broadcast_thread_alert_cleared(id, workspace_id, exclude)
        {:ok, %{thread | alert_cleared_at: now, last_read_at: now}}

      {0, _} ->
        {:error, :stale_alert}
    end
  end

  def clear_thread_alert(thread_id, opts) when is_integer(thread_id) or is_binary(thread_id) do
    case get_thread(thread_id) do
      %Thread{} = thread -> clear_thread_alert(thread, opts)
      nil -> {:error, :not_found}
    end
  end

  @doc """
  Bulk-clears attention alerts on a list of thread IDs or `%Thread{}` structs.
  """
  def clear_thread_alerts(threads_or_ids, opts \\ [])

  def clear_thread_alerts([], _opts), do: :ok

  def clear_thread_alerts(threads_or_ids, opts) when is_list(threads_or_ids) do
    {:ok, _} = clear_current_alerts(threads_or_ids, opts)
    :ok
  end

  # Match the displayed revisions while holding the write lock. Another tab
  # can clear an alert, or a new one can arrive, before the click is handled.
  def clear_current_alerts(threads_or_ids, opts) do
    expected =
      for item <- threads_or_ids, into: %{} do
        case item do
          %Thread{} = thread -> {thread.id, thread.alert_revision}
          id when is_integer(id) -> {id, :current}
          _ -> {nil, nil}
        end
      end

    ids = Map.keys(expected) -- [nil]
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    {:ok, affected} =
      Repo.transact(
        fn ->
          affected =
            from(t in Thread,
              where:
                t.id in ^ids and is_nil(t.alert_cleared_at) and
                  is_nil(t.archived_at) and t.status in ["blocked", "review", "waiting_decision"],
              select: {t.id, t.workspace_id, t.alert_revision}
            )
            |> Repo.all()
            |> Enum.filter(fn {id, _, revision} -> expected[id] in [:current, revision] end)

          affected_ids = Enum.map(affected, &elem(&1, 0))

          if affected_ids != [] do
            from(t in Thread, where: t.id in ^affected_ids)
            |> Repo.update_all(set: [alert_cleared_at: now, last_read_at: now])
          end

          {:ok, affected}
        end,
        mode: :immediate
      )

    Enum.each(affected, fn {id, workspace_id, _} ->
      broadcast_thread_alert_cleared(id, workspace_id, opts[:exclude])
    end)

    {:ok, Enum.map(affected, &elem(&1, 0))}
  end

  @doc """
  Resets `alert_cleared_at` to `nil` when a new alertable event occurs on a
  thread without changing its status (for example an `unsafe` verification).
  """
  def reset_thread_alert(nil), do: :ok

  def reset_thread_alert(%Thread{id: id, workspace_id: workspace_id}) do
    {count, _} =
      from(t in Thread, where: t.id == ^id)
      |> Repo.update_all(set: [alert_cleared_at: nil, alert_revision: Ecto.UUID.generate()])

    if count > 0, do: broadcast_thread_updated(id, workspace_id, nil)
    :ok
  end

  def reset_thread_alert(thread_id) when is_integer(thread_id) do
    case get_thread(thread_id) do
      %Thread{} = thread -> reset_thread_alert(thread)
      nil -> :ok
    end
  end

  @doc """
  Returns the `MapSet` of active thread IDs in `workspace_id` that have received
  a non-deleted message or run update strictly after `thread.last_read_at`.
  Threads with `last_read_at == nil` (pre-existing rows before unread tracking)
  are treated as read until opened or updated live.
  """
  def unread_thread_ids_for_workspace(workspace_id) do
    msg_unread =
      from(t in Thread,
        join: m in Message,
        on: m.thread_id == t.id and is_nil(m.deleted_at),
        where:
          t.workspace_id == ^workspace_id and is_nil(t.archived_at) and
            not is_nil(t.last_read_at) and m.inserted_at > t.last_read_at,
        select: t.id,
        distinct: true
      )
      |> Repo.all()

    run_unread =
      from(t in Thread,
        join: r in Run,
        on: r.thread_id == t.id,
        where:
          t.workspace_id == ^workspace_id and is_nil(t.archived_at) and
            not is_nil(t.last_read_at) and r.updated_at > t.last_read_at,
        select: t.id,
        distinct: true
      )
      |> Repo.all()

    MapSet.new(msg_unread ++ run_unread)
  end

  @doc """
  Returns the `MapSet` of workspace IDs that currently contain at least one
  unread active thread.
  """
  def unread_workspace_ids do
    msg_ws =
      from(t in Thread,
        join: m in Message,
        on: m.thread_id == t.id and is_nil(m.deleted_at),
        where:
          is_nil(t.archived_at) and not is_nil(t.last_read_at) and
            m.inserted_at > t.last_read_at,
        select: t.workspace_id,
        distinct: true
      )
      |> Repo.all()

    run_ws =
      from(t in Thread,
        join: r in Run,
        on: r.thread_id == t.id,
        where:
          is_nil(t.archived_at) and not is_nil(t.last_read_at) and
            r.updated_at > t.last_read_at,
        select: t.workspace_id,
        distinct: true
      )
      |> Repo.all()

    MapSet.new(msg_ws ++ run_ws)
  end

  @doc """
  Lists active Global Activity threads in the current account's workspaces.
  """
  def list_all_active_threads(workspaces \\ Workspaces.list_workspaces()) do
    workspace_ids = Enum.map(workspaces, & &1.id)

    from(t in Thread,
      where:
        t.workspace_id in ^workspace_ids and is_nil(t.archived_at) and t.thread_type != "general",
      preload: [:workspace],
      order_by: [desc: t.updated_at, desc: t.id]
    )
    |> Repo.all()
  end

  @doc """
  Returns the workspace's pinned `#general` planning channel, creating it
  idempotently if it does not exist yet.
  """
  def ensure_general_thread(%Workspace{} = workspace) do
    :global.trans(
      {{__MODULE__, :general, workspace.id}, self()},
      fn ->
        ensure_general(workspace)
      end,
      [node()]
    )
  end

  defp ensure_general(workspace) do
    case general_thread(workspace) do
      %Thread{} = existing ->
        {:ok, existing}

      nil ->
        spec_dir =
          Path.join([
            SpecFiles.state_dir(),
            "workspaces",
            Integer.to_string(workspace.id),
            "general"
          ])

        File.mkdir_p!(spec_dir)

        attrs = %{
          "workspace_id" => workspace.id,
          "thread_type" => "general",
          "pinned" => true,
          "slug" => unique_slug(workspace.id, "general"),
          "title" => "General planning",
          "repo_path" => "",
          "spec_dir" => spec_dir,
          "conversation_model" => Workspaces.effective_conversation_model(workspace),
          "conversation_reasoning" => workspace.default_conversation_reasoning,
          "planner" => workspace.default_planner,
          "builder" => workspace.default_builder,
          "reviewer" => workspace.default_reviewer,
          "planner_reasoning" => workspace.default_planner_reasoning,
          "builder_reasoning" => workspace.default_builder_reasoning,
          "reviewer_reasoning" => workspace.default_reviewer_reasoning,
          "status" => "draft"
        }

        case %Thread{}
             |> Thread.changeset(attrs)
             |> Ecto.Changeset.unique_constraint(:sync_id)
             |> Events.insert() do
          {:ok, thread} ->
            _ = FactoryHarnessUi.WorkspaceDocs.read_todo(workspace)
            broadcast_thread_updated(thread)
            {:ok, thread}

          {:error, _} ->
            case general_thread(workspace) do
              %Thread{} = raced -> {:ok, raced}
              nil -> {:error, :could_not_create_general}
            end
        end
    end
  end

  defp general_thread(workspace) do
    Repo.get_by(Thread, workspace_id: workspace.id, thread_type: "general", pinned: true)
  end

  defp maybe_filter_archived(query, :active), do: where(query, [t], is_nil(t.archived_at))
  defp maybe_filter_archived(query, :archived), do: where(query, [t], not is_nil(t.archived_at))
  defp maybe_filter_archived(query, :all), do: query
  defp maybe_filter_archived(query, _), do: where(query, [t], is_nil(t.archived_at))

  defp maybe_filter_thread_type(query, nil), do: query

  defp maybe_filter_thread_type(query, thread_type) do
    where(query, [t], t.thread_type == ^thread_type)
  end

  def get_thread(id), do: Repo.get(Thread, id)

  def get_thread!(id), do: Repo.get!(Thread, id)

  def get_thread_by_slug(workspace_id, slug) do
    Repo.get_by(Thread, workspace_id: workspace_id, slug: slug)
  end

  @doc """
  Returns the source `%Thread{}` for a spawned thread, or `nil` if unlinked
  or if the source thread was deleted.
  """
  @spec get_source_thread(Thread.t() | nil) :: Thread.t() | nil
  def get_source_thread(%Thread{source_thread_id: id}) when is_integer(id), do: get_thread(id)
  def get_source_thread(_), do: nil

  @doc """
  Lists all threads spawned from `thread_id`, newest first.
  """
  @spec list_spawned_threads(integer()) :: [Thread.t()]
  def list_spawned_threads(thread_id) when is_integer(thread_id) do
    Thread
    |> where([t], t.source_thread_id == ^thread_id)
    |> order_by([t], desc: t.inserted_at, desc: t.id)
    |> Repo.all()
  end

  def list_spawned_threads(_), do: []

  @doc """
  Updates the linked local `design_package_path` on `thread`.
  """
  @spec update_design_package_path(Thread.t(), String.t() | nil) ::
          {:ok, Thread.t()} | {:error, Ecto.Changeset.t()}
  def update_design_package_path(%Thread{} = thread, path) do
    update_thread(thread, %{"design_package_path" => path})
  end

  def get_thread_with_details!(id) do
    messages_query = from m in Message, order_by: [asc: m.inserted_at, asc: m.id]
    runs_query = from r in Run, order_by: [desc: r.inserted_at, desc: r.id]

    Thread
    |> preload([:workspace, :epic, :source_thread, messages: ^messages_query, runs: ^runs_query])
    |> Repo.get!(id)
  end

  @doc """
  Creates a new thread in `workspace`.

  - Supports `thread_type` (`"spec"` | `"research"` | `"design"`, default `"spec"`),
    optional `source_thread_id`, and optional `design_package_path`.
  - Inherits `planner`, `builder`, and `reviewer` from the workspace's defaults
    when omitted or blank.
  - Persists any overridden model triple back onto the workspace (sticky defaults)
    so subsequent new threads inherit them automatically.
  - Auto-generates a unique `slug` and `spec_dir` under `SpecFiles.state_dir/0`
    and ensures the directory exists on disk.
  """
  def create_thread(%Workspace{} = workspace, attrs) when is_map(attrs) do
    attrs = stringify_keys(attrs)
    thread_type = present_string(attrs["thread_type"]) || "spec"

    default_title =
      case thread_type do
        "research" -> "Untitled research"
        "design" -> "Untitled design"
        _ -> "Untitled spec"
      end

    title = present_string(attrs["title"]) || present_string(attrs["slug"]) || default_title
    base_slug = slugify(present_string(attrs["slug"]) || title)
    slug = unique_slug(workspace.id, base_slug)
    repo_path = present_string(attrs["repo_path"]) || List.first(workspace.repo_paths)

    spec_dir =
      present_string(attrs["spec_dir"]) ||
        SpecFiles.thread_spec_dir(workspace.id, "#{slug}-#{Ecto.UUID.generate()}")

    base_attrs =
      attrs
      |> Map.put("workspace_id", workspace.id)
      |> Map.put("thread_type", thread_type)
      |> Map.put("title", title)
      |> Map.put("slug", slug)
      |> Map.put("repo_path", repo_path)
      |> Map.put("spec_dir", spec_dir)
      |> Map.put_new("last_read_at", DateTime.utc_now() |> DateTime.truncate(:second))
      |> Map.put("conversation_model", Workspaces.effective_conversation_model(workspace))
      |> Map.put("conversation_reasoning", workspace.default_conversation_reasoning)
      |> Map.put("planner", workspace.default_planner)
      |> Map.put("builder", workspace.default_builder)
      |> Map.put("reviewer", workspace.default_reviewer)
      |> Map.put("planner_reasoning", workspace.default_planner_reasoning)
      |> Map.put("builder_reasoning", workspace.default_builder_reasoning)
      |> Map.put("reviewer_reasoning", workspace.default_reviewer_reasoning)

    catalog = ModelCatalog.snapshot()

    case resolve_create_roles(workspace, attrs, catalog) do
      {:ok, resolved} ->
        merged_attrs =
          Enum.reduce(resolved, base_attrs, fn {role, {model, level}}, acc ->
            acc
            |> Map.put(Atom.to_string(role), model)
            |> Map.put("#{role}_reasoning", level)
          end)

        result =
          Repo.transaction(fn ->
            case %Thread{} |> Thread.changeset(merged_attrs) |> Events.insert() do
              {:ok, thread} ->
                workspace_attrs =
                  Enum.reduce(@roles, %{}, fn role, acc ->
                    field = Reasoning.reasoning_field(role)

                    acc
                    |> Map.put(role, Map.get(thread, role))
                    |> Map.put(field, Map.get(thread, field))
                  end)

                case Workspaces.update_model_defaults(workspace, workspace_attrs) do
                  {:ok, _workspace} -> thread
                  {:error, changeset} -> Repo.rollback(changeset)
                end

              {:error, changeset} ->
                Repo.rollback(changeset)
            end
          end)

        case result do
          {:ok, thread} ->
            _ = SpecFiles.ensure_dir(thread)
            broadcast_thread_updated(thread)
            {:ok, thread}

          {:error, changeset} ->
            {:error, changeset}
        end

      {:error, field, message} ->
        changeset =
          %Thread{}
          |> Thread.changeset(base_attrs)
          |> Ecto.Changeset.add_error(field, message)

        {:error, changeset}
    end
  end

  def create_thread(workspace_id, attrs)
      when is_integer(workspace_id) or is_binary(workspace_id) do
    workspace_id
    |> Workspaces.get_workspace!()
    |> create_thread(attrs)
  end

  @doc """
  Updates a thread and persists sticky model defaults back to its workspace
  whenever `planner`, `builder`, or `reviewer` changes.
  """
  def update_thread(%Thread{} = thread, attrs) when is_map(attrs) do
    attrs = stringify_keys(attrs)
    catalog = ModelCatalog.snapshot()

    case resolve_update_roles(thread, attrs, catalog) do
      {:ok, resolved} ->
        update_attrs =
          Enum.reduce(resolved, attrs, fn {role, {model, level}}, acc ->
            acc
            |> Map.put(Atom.to_string(role), model)
            |> Map.put("#{role}_reasoning", level)
          end)

        result =
          Repo.transaction(fn ->
            case thread |> Thread.changeset(update_attrs) |> Events.update() do
              {:ok, updated} ->
                workspace_attrs = changed_workspace_attrs(thread, updated)

                if map_size(workspace_attrs) == 0 do
                  updated
                else
                  workspace = Workspaces.get_workspace!(updated.workspace_id)

                  case Workspaces.update_model_defaults(workspace, workspace_attrs) do
                    {:ok, _workspace} -> updated
                    {:error, changeset} -> Repo.rollback(changeset)
                  end
                end

              {:error, changeset} ->
                Repo.rollback(changeset)
            end
          end)

        case result do
          {:ok, updated} ->
            broadcast_thread_updated(updated)
            {:ok, updated}

          {:error, changeset} ->
            {:error, changeset}
        end

      {:error, field, message} ->
        changeset =
          thread
          |> Thread.changeset(%{})
          |> Ecto.Changeset.add_error(field, message)

        {:error, changeset}
    end
  end

  def update_thread_models(%Thread{} = thread, attrs) when is_map(attrs) do
    attrs =
      attrs
      |> stringify_keys()
      |> Map.take([
        "conversation_model",
        "conversation_reasoning",
        "planner",
        "builder",
        "reviewer",
        "planner_reasoning",
        "builder_reasoning",
        "reviewer_reasoning"
      ])

    update_thread(thread, attrs)
  end

  def update_thread_status(%Thread{} = thread, status) when is_binary(status) do
    update_thread(thread, %{"status" => status})
  end

  @doc """
  Retargets a non-general thread to another local repository bound to its
  workspace, validating that the repository is linked to the workspace, exists
  on disk, and that no run is currently active on the thread.
  """
  @spec retarget_repo(Thread.t(), String.t()) ::
          {:ok, Thread.t()} | {:error, atom() | Ecto.Changeset.t()}
  def retarget_repo(%Thread{thread_type: "general"}, _new_repo_path) do
    {:error, :cannot_retarget_general}
  end

  def retarget_repo(%Thread{} = thread, new_repo_path) when is_binary(new_repo_path) do
    trimmed = String.trim(new_repo_path)

    cond do
      trimmed == "" ->
        {:error, :blank_path}

      any_run_active?([thread.id]) ->
        {:error, :run_active}

      true ->
        expanded = Path.expand(trimmed)
        normalized = if expanded == "/", do: "/", else: String.trim_trailing(expanded, "/")
        workspace = Workspaces.get_workspace!(thread.workspace_id)
        repo_paths = workspace.repo_paths || []

        cond do
          normalized not in repo_paths ->
            {:error, :repo_not_in_workspace}

          not File.dir?(normalized) ->
            {:error, :not_a_directory}

          true ->
            update_thread(thread, %{"repo_path" => normalized})
        end
    end
  end

  def retarget_repo(%Thread{}, _), do: {:error, :blank_path}

  @doc false
  def any_run_active?(thread_ids) do
    Enum.any?(thread_ids, &live_run_active?/1) or
      Repo.exists?(
        from(r in Run,
          where:
            r.thread_id in ^thread_ids and r.status in ["starting", "working", "waiting_decision"]
        )
      )
  end

  defp live_run_active?(thread_id) do
    try do
      FactoryHarnessUi.Runtime.run_active?(thread_id)
    rescue
      _ -> false
    catch
      :exit, _ -> false
    end
  end

  @doc "Soft-archives a channel by setting `archived_at`."
  def archive_thread(%Thread{thread_type: "general"}), do: {:error, :cannot_archive_general}

  def archive_thread(%Thread{} = thread) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    update_thread(thread, %{"archived_at" => now})
  end

  @doc "Restores a previously archived channel by clearing `archived_at`."
  def unarchive_thread(%Thread{} = thread) do
    update_thread(thread, %{"archived_at" => nil})
  end

  def delete_thread(%Thread{} = thread) do
    with {:ok, deleted} <- Events.delete(thread) do
      Workspaces.broadcast(deleted.workspace_id, {:thread_deleted, deleted.id})
      {:ok, deleted}
    end
  end

  def change_thread(%Thread{} = thread, attrs \\ %{}) do
    Thread.changeset(thread, attrs)
  end

  # --- Non-destructive Thread Handoff ---

  @doc """
  Distills an editable Markdown handoff summary from `source_thread`, combining
  its title/slug, recent conversation highlights, pinned Markdown notes, and
  (when linked) design package brief and screen/capture paths.
  """
  @spec distill_handoff_summary(Thread.t()) :: String.t()
  def distill_handoff_summary(%Thread{} = source_thread) do
    [
      handoff_conversation(source_thread),
      build_notes_highlights_section(source_thread),
      build_design_highlights_section(source_thread)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  @doc "Editable discussion summary, independent of the artifact checkboxes."
  def handoff_conversation(%Thread{} = source_thread) do
    source_label = thread_type_label(source_thread.thread_type)

    header =
      "## Context from #{source_label}: #{source_thread.title} (`##{source_thread.slug}`)"

    [header, build_chat_highlights_section(source_thread)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  @doc "The saved incoming brief, excluding unrelated system messages and outgoing backlinks."
  def handoff_brief(%Thread{id: id, source_thread_id: source_id}) when is_integer(source_id) do
    Message
    |> where([m], m.thread_id == ^id and m.role == "system" and m.kind == "chat")
    |> order_by([m], asc: m.id)
    |> select([m], {m.metadata, m.body})
    |> Repo.all()
    |> Enum.find_value(fn
      {%{"handoff_from_thread_id" => ^source_id}, body} -> present_string(body)
      _ -> nil
    end)
  end

  def handoff_brief(%Thread{}), do: nil

  @doc """
  Lists selectable carry-over artifacts from `source_thread` (pinned `.md`
  notes excluding `spec.md`, plus linked design `brief.md` and screen entries).
  """
  @spec list_handoff_artifacts(Thread.t()) :: [map()]
  def list_handoff_artifacts(%Thread{} = source_thread) do
    note_artifacts =
      source_thread
      |> SpecFiles.list_files()
      |> Enum.reject(fn %{name: name} -> String.downcase(name) == "spec.md" end)
      |> Enum.map(fn entry ->
        %{
          id: "note:#{entry.name}",
          name: entry.name,
          label: entry.name,
          kind: "note",
          size: entry.size,
          default_selected: true
        }
      end)

    design_artifacts =
      case DesignArtifacts.inspect_package(source_thread.design_package_path) do
        %{valid?: true} = pkg ->
          brief_item =
            if pkg.brief_path do
              [
                %{
                  id: "design:#{Path.basename(pkg.brief_path)}",
                  name: Path.basename(pkg.brief_path),
                  label: "Design brief (#{Path.basename(pkg.brief_path)})",
                  kind: "design_brief",
                  rel_path: Path.basename(pkg.brief_path),
                  default_selected: true
                }
              ]
            else
              []
            end

          screen_items =
            Enum.map(pkg.screens, fn screen ->
              %{
                id: "design:#{screen.html_rel}",
                name: screen.id,
                label: screen.title,
                kind: "design_screen",
                rel_path: screen.html_rel,
                md_rel: screen.md_rel,
                capture_1280_rel: screen.capture_1280_rel,
                capture_1440_rel: screen.capture_1440_rel,
                default_selected: true
              }
            end)

          brief_item ++ screen_items

        _ ->
          []
      end

    note_artifacts ++ design_artifacts
  end

  @doc """
  Non-destructively spawns a linked `"spec"` thread from `source_thread`.

  - Keeps `source_thread` intact (never mutating its type or status).
  - Copies selected `.md` notes into the new Spec thread's `spec_dir` without
    ever creating or overwriting `spec.md`.
  - Seeds an initial brief message in the new Spec thread with handoff metadata
    and posts a `"Spawned spec: #<slug>"` backlink message in `source_thread`.
  """
  @spec spawn_spec_from_thread(Thread.t(), map()) ::
          {:ok, Thread.t()} | {:error, Ecto.Changeset.t() | term()}
  def spawn_spec_from_thread(%Thread{} = source_thread, attrs \\ %{}) when is_map(attrs) do
    spawn_linked_thread(source_thread, "spec", attrs)
  end

  @doc """
  Non-destructively spawns a linked `"design"` thread from `source_thread`,
  carrying over selected notes and posting bidirectional backlinks.
  """
  @spec spawn_design_from_thread(Thread.t(), map()) ::
          {:ok, Thread.t()} | {:error, Ecto.Changeset.t() | term()}
  def spawn_design_from_thread(%Thread{} = source_thread, attrs \\ %{}) when is_map(attrs) do
    spawn_linked_thread(source_thread, "design", attrs)
  end

  defp spawn_linked_thread(%Thread{} = source_thread, target_type, attrs)
       when target_type in ["spec", "design"] do
    attrs = stringify_keys(attrs)
    workspace = Workspaces.get_workspace!(source_thread.workspace_id)

    title =
      present_string(attrs["title"]) ||
        present_string(attrs["slug"]) ||
        "#{source_thread.title} #{target_type}"

    repo_path =
      present_string(attrs["repo_path"]) ||
        present_string(source_thread.repo_path) ||
        List.first(workspace.repo_paths)

    epic_id =
      if Map.has_key?(attrs, "epic_id") do
        attrs["epic_id"]
      else
        source_thread.epic_id
      end

    system = DesignSystems.resolve(source_thread)

    create_attrs =
      %{
        "design_system_id" => system && system.id,
        "title" => title,
        "thread_type" => target_type,
        "source_thread_id" => source_thread.id,
        "epic_id" => epic_id,
        "repo_path" => repo_path
      }
      |> maybe_put_present("slug", attrs["slug"])
      |> maybe_put_present(
        "design_package_path",
        attrs["design_package_path"] ||
          if(target_type == "design", do: source_thread.design_package_path, else: nil)
      )

    artifacts = list_handoff_artifacts(source_thread)
    selected_ids = resolve_selected_artifact_ids(attrs, artifacts)

    defer_broadcasts(fn ->
      Repo.transact(fn ->
        with {:ok, new_thread} <- create_thread(workspace, create_attrs),
             {:ok, contract} <-
               design_contract(source_thread, new_thread, artifacts, selected_ids) do
          {carried_files, design_refs} =
            copy_selected_handoff_artifacts(source_thread, new_thread, artifacts, selected_ids)

          summary =
            cond do
              is_binary(attrs["summary"]) -> attrs["summary"]
              is_list(attrs["selected_artifacts"]) -> handoff_conversation(source_thread)
              true -> distill_handoff_summary(source_thread)
            end

          seed_body =
            build_handoff_seed_body(
              summary,
              carried_files,
              source_thread.design_package_path,
              design_refs
            )

          seed_body =
            [seed_body, contract, DesignSystems.prompt_context(source_thread)]
            |> Enum.reject(&(&1 == ""))
            |> Enum.join("\n\n")

          seed_metadata =
            %{
              "handoff_from_thread_id" => source_thread.id,
              "handoff_from_slug" => source_thread.slug,
              "handoff_from_type" => source_thread.thread_type,
              "carried_files" => carried_files
            }
            |> then(fn meta ->
              if design_refs != [] do
                Map.put(meta, "design_package_path", source_thread.design_package_path)
              else
                meta
              end
            end)

          _ =
            create_message(new_thread, %{
              role: "system",
              author: "Workspace",
              kind: "chat",
              body: seed_body,
              metadata: seed_metadata
            })

          _ =
            create_message(source_thread, %{
              role: "system",
              author: "Workspace",
              kind: "chat",
              body: "Spawned #{target_type}: ##{new_thread.slug}",
              metadata: %{
                "event" => "handoff",
                "spawned_thread_id" => new_thread.id,
                "spawned_slug" => new_thread.slug,
                "spawned_type" => target_type
              }
            })

          broadcast_thread_updated(source_thread)
          broadcast_thread_updated(new_thread)

          defer_broadcast(fn ->
            Workspaces.broadcast(workspace.id, {:workspace_updated, workspace.id})
          end)

          {:ok, get_thread!(new_thread.id)}
        end
      end)
    end)
  end

  defp design_contract(
         %{thread_type: "design"} = source,
         %{thread_type: "spec"} = spec,
         artifacts,
         ids
       ) do
    selected =
      for %{kind: "design_screen"} = a <- artifacts,
          a.id in ids or a.name in ids,
          do: a.rel_path

    available = MapSet.new(artifacts, & &1.id)

    cond do
      Enum.any?(ids, &(String.starts_with?(&1, "design:") and &1 not in available)) ->
        stale_design_selection(spec)

      selected == [] ->
        {:ok, ""}

      true ->
        case Handoff.save_contract(source, spec.spec_dir, selected: selected) do
          {:ok, contract} ->
            {:ok, Handoff.summary(contract)}

          {:error, :stale_selection} ->
            stale_design_selection(spec)

          {:error, _reason} ->
            {:error,
             Ecto.Changeset.add_error(
               Ecto.Changeset.change(spec),
               :spec_dir,
               "could not save the design handoff contract"
             )}
        end
    end
  end

  defp design_contract(_, _, _, _), do: {:ok, ""}

  defp stale_design_selection(spec) do
    {:error,
     Ecto.Changeset.add_error(
       Ecto.Changeset.change(spec),
       :selected_artifacts,
       "The design package changed. Reopen the handoff and select the screens again."
     )}
  end

  defp resolve_selected_artifact_ids(attrs, artifacts) do
    case Map.fetch(attrs, "selected_artifacts") do
      {:ok, list} when is_list(list) ->
        MapSet.new(list, &to_string/1)

      _ ->
        artifacts
        |> Enum.filter(& &1.default_selected)
        |> Enum.map(& &1.id)
        |> MapSet.new()
    end
  end

  defp copy_selected_handoff_artifacts(source_thread, new_thread, artifacts, selected_ids) do
    pkg = DesignArtifacts.inspect_package(source_thread.design_package_path)

    {carried_rev, refs_rev} =
      Enum.reduce(artifacts, {[], []}, fn artifact, {files_acc, refs_acc} ->
        selected? =
          MapSet.member?(selected_ids, artifact.id) or
            MapSet.member?(selected_ids, artifact.name)

        if not selected? do
          {files_acc, refs_acc}
        else
          case artifact.kind do
            "note" ->
              filename = artifact.name

              if String.downcase(filename) == "spec.md" do
                {files_acc, refs_acc}
              else
                with {:ok, _src} <- SpecFiles.safe_path(source_thread, filename),
                     {:ok, content} <- SpecFiles.read_file(source_thread, filename),
                     {:ok, _dst} <- SpecFiles.write_file(new_thread, filename, content, :create) do
                  {[filename | files_acc], refs_acc}
                else
                  _ -> {files_acc, refs_acc}
                end
              end

            "design_brief" ->
              ref = if pkg.brief_path, do: "- Design brief: `#{pkg.brief_path}`", else: nil

              copied =
                if is_binary(pkg.brief_content) and String.trim(pkg.brief_content) != "" do
                  target_name =
                    if SpecFiles.file_exists?(new_thread, "brief.md"),
                      do: "design-brief.md",
                      else: "brief.md"

                  case SpecFiles.write_file(new_thread, target_name, pkg.brief_content, :create) do
                    {:ok, _} -> [target_name | files_acc]
                    _ -> files_acc
                  end
                else
                  files_acc
                end

              {copied, if(ref, do: [ref | refs_acc], else: refs_acc)}

            "design_screen" ->
              if pkg.valid? and is_binary(pkg.path) do
                lines =
                  [
                    "- Screen `#{artifact.name}` (#{artifact.label}): `#{Path.join(pkg.path, artifact.rel_path)}`",
                    if(artifact.md_rel,
                      do: "  - Guide: `#{Path.join(pkg.path, artifact.md_rel)}`"
                    ),
                    if(artifact.capture_1280_rel,
                      do:
                        "  - Capture (1280): `#{Path.join(pkg.path, artifact.capture_1280_rel)}`"
                    ),
                    if(artifact.capture_1440_rel,
                      do:
                        "  - Capture (1440): `#{Path.join(pkg.path, artifact.capture_1440_rel)}`"
                    )
                  ]
                  |> Enum.reject(&is_nil/1)
                  |> Enum.join("\n")

                {files_acc, [lines | refs_acc]}
              else
                {files_acc, refs_acc}
              end

            _ ->
              {files_acc, refs_acc}
          end
        end
      end)

    {carried_rev |> Enum.reverse() |> Enum.uniq(), Enum.reverse(refs_rev)}
  end

  defp build_handoff_seed_body(summary, carried_files, design_package_path, design_refs) do
    carried_section =
      case carried_files do
        [] ->
          nil

        files ->
          items = Enum.map_join(files, "\n", fn name -> "- `#{name}`" end)
          "### Carried-over files\n\n#{items}"
      end

    design_section =
      if design_refs != [] do
        pkg_line =
          if is_binary(design_package_path) and design_package_path != "" do
            "Package root: `#{Path.expand(design_package_path)}`\n\n"
          else
            ""
          end

        "### Linked design artifacts\n\n#{pkg_line}" <> Enum.join(design_refs, "\n")
      else
        nil
      end

    [String.trim(summary), carried_section, design_section]
    |> Enum.reject(&(is_nil(&1) or &1 == ""))
    |> Enum.join("\n\n")
  end

  defp build_chat_highlights_section(%Thread{id: thread_id}) do
    messages =
      thread_id
      |> chat_context()
      |> Enum.take(-6)

    case messages do
      [] ->
        nil

      list ->
        bullets =
          Enum.map_join(list, "\n", fn msg ->
            excerpt =
              msg.body
              |> String.trim()
              |> String.replace(~r/\s+/, " ")
              |> truncate_text(240)

            "- **#{msg.author}:** #{excerpt}"
          end)

        "### Key discussion\n\n#{bullets}"
    end
  end

  defp build_notes_highlights_section(%Thread{} = source_thread) do
    notes =
      source_thread
      |> SpecFiles.list_files()
      |> Enum.reject(fn %{name: name} -> String.downcase(name) == "spec.md" end)
      |> Enum.take(5)

    case notes do
      [] ->
        nil

      entries ->
        sections =
          Enum.map(entries, fn %{name: name} ->
            excerpt =
              case SpecFiles.read_file(source_thread, name) do
                {:ok, content} ->
                  content |> String.trim() |> truncate_text(360)

                _ ->
                  ""
              end

            if excerpt == "" do
              "- `#{name}`"
            else
              "#### `#{name}`\n\n#{excerpt}"
            end
          end)

        "### Pinned notes\n\n" <> Enum.join(sections, "\n\n")
    end
  end

  defp build_design_highlights_section(%Thread{design_package_path: path})
       when is_binary(path) and path != "" do
    case DesignArtifacts.inspect_package(path) do
      %{valid?: true} = pkg ->
        brief_part =
          if is_binary(pkg.brief_content) and String.trim(pkg.brief_content) != "" do
            "Brief (`#{pkg.brief_path}`):\n\n" <>
              truncate_text(String.trim(pkg.brief_content), 420)
          else
            nil
          end

        screens_part =
          case pkg.screens do
            [] ->
              nil

            screens ->
              lines =
                Enum.map_join(screens, "\n", fn s ->
                  cap = s.capture_1280_rel || s.capture_1440_rel
                  cap_note = if cap, do: " (capture: `#{Path.join(pkg.path, cap)}`)", else: ""
                  "- **#{s.title}**: `#{Path.join(pkg.path, s.html_rel)}`#{cap_note}"
                end)

              "Screens:\n#{lines}"
          end

        ["### Design package (`#{pkg.path}`)", brief_part, screens_part]
        |> Enum.reject(&is_nil/1)
        |> Enum.join("\n\n")

      _ ->
        nil
    end
  end

  defp build_design_highlights_section(_), do: nil

  defp thread_type_label("research"), do: "research"
  defp thread_type_label("design"), do: "design"
  defp thread_type_label(_), do: "spec"

  defp truncate_text(text, max_len) when byte_size(text) <= max_len, do: text

  defp truncate_text(text, max_len) do
    String.slice(text, 0, max_len) <> "…"
  end

  defp maybe_put_present(map, key, val) do
    case present_string(val) do
      nil -> map
      present -> Map.put(map, key, present)
    end
  end

  # --- Messages ---

  def list_messages(thread_id) do
    Message
    |> where([m], m.thread_id == ^thread_id)
    |> order_by([m], asc: m.inserted_at, asc: m.id)
    |> Repo.all()
  end

  @doc "Visible discussion for new prompts and handoffs, excluding deleted comments."
  def chat_context(thread_id) do
    Message
    |> where([m], m.thread_id == ^thread_id and is_nil(m.deleted_at))
    |> where([m], m.kind == "chat" and m.role in ["user", "planner"])
    |> order_by([m], asc: m.inserted_at, asc: m.id)
    |> Repo.all()
    |> Enum.reject(&(String.trim(&1.body || "") == ""))
  end

  def create_message(%Thread{} = thread, attrs), do: create_message(thread, attrs, [])

  def create_message(thread_id, attrs) when is_integer(thread_id) or is_binary(thread_id) do
    thread_id
    |> get_thread!()
    |> create_message(attrs)
  end

  def create_message(%Thread{} = thread, attrs, opts) when is_map(attrs) do
    exclude = Keyword.get(opts, :exclude)

    attrs =
      attrs
      |> stringify_keys()
      |> Map.put("thread_id", thread.id)

    with {:ok, message} <- %Message{} |> Message.changeset(attrs) |> Events.insert() do
      touch_thread(thread.id)

      defer_broadcast(fn ->
        broadcast_except(
          exclude,
          thread_topic(thread.id),
          {:message_created, thread.id, message}
        )
      end)

      broadcast_thread_updated(thread.id, thread.workspace_id, exclude)
      {:ok, message}
    end
  end

  def update_message(%Message{} = message, attrs) when is_map(attrs) do
    with {:ok, updated} <- message |> Message.changeset(attrs) |> Events.update() do
      if thread = get_thread(updated.thread_id) do
        defer_broadcast(fn ->
          Phoenix.PubSub.broadcast(
            @pubsub,
            thread_topic(thread.id),
            {:message_updated, thread.id, updated}
          )
        end)

        broadcast_thread_updated(thread)
      end

      {:ok, updated}
    end
  end

  def own_comment?(%Message{role: "user", kind: "chat"} = message, workspace, user_id) do
    workspace.sync_mode == "local" or
      (workspace.sync_mode == "linked" and workspace.cloud_role in ["admin", "editor"] and
         is_binary(user_id) and workspace.cloud_user_id == user_id and
         message.actor_user_id == user_id)
  end

  def own_comment?(_, _, _), do: false

  def edit_message(%Message{} = message, body) when is_binary(body) do
    case String.trim(body) do
      "" -> {:error, :blank_body}
      trimmed -> update_comment(message, %{body: trimmed, edited_at: DateTime.utc_now(:second)})
    end
  end

  def soft_delete_message(%Message{} = message) do
    update_comment(message, %{deleted_at: DateTime.utc_now(:second)})
  end

  def restore_message(%Message{} = message), do: update_comment(message, %{deleted_at: nil})

  defp update_comment(message, attrs) do
    # Use current ownership and deletion state even when a LiveView still has an old row.
    query =
      from m in Message,
        join: t in Thread,
        on: t.id == m.thread_id,
        join: w in Workspace,
        on: w.id == t.workspace_id,
        where: m.id == ^message.id and m.thread_id == ^message.thread_id,
        select: {m, w}

    with {current, workspace} <- Repo.one(query),
         user_id =
           if(workspace.sync_mode == "linked",
             do: get_in(FactoryHarnessUi.CloudAuth.account(), ["user", "id"])
           ),
         true <- own_comment?(current, workspace, user_id) do
      if current.deleted_at && Map.has_key?(attrs, :body) do
        {:error, :message_deleted}
      else
        update_message(current, attrs)
      end
    else
      _ -> {:error, :forbidden}
    end
  end

  # --- Runs ---

  def list_runs(thread_id) do
    Run
    |> where([r], r.thread_id == ^thread_id)
    |> order_by([r], desc: r.inserted_at, desc: r.id)
    |> Repo.all()
  end

  def latest_run(thread_id) do
    Run
    |> where([r], r.thread_id == ^thread_id)
    |> order_by([r], desc: r.inserted_at, desc: r.id)
    |> limit(1)
    |> Repo.one()
  end

  @doc "Returns the latest run only if its newest result still matches the displayed one."
  def current_run_for_result(thread_id, {run_id, result_id}) do
    case latest_run(thread_id) do
      %Run{id: ^run_id} = run ->
        latest_result_id =
          Message
          |> where([m], m.thread_id == ^thread_id and m.kind == "result")
          |> where([m], m.metadata["run_id"] == ^run_id)
          |> order_by([m], desc: m.inserted_at, desc: m.id)
          |> limit(1)
          |> select([m], m.id)
          |> Repo.one()

        if latest_result_id == result_id, do: run

      _ ->
        nil
    end
  end

  def get_run(id), do: Repo.get(Run, id)

  def get_run!(id), do: Repo.get!(Run, id)

  def create_run(thread_or_id, attrs \\ %{})

  def create_run(%Thread{} = thread, attrs) when is_map(attrs) do
    attrs =
      attrs
      |> stringify_keys()
      |> Map.put("thread_id", thread.id)
      |> Map.put_new("repo_path", thread.repo_path)
      |> Map.put_new("builder_model", thread.builder)
      |> Map.put_new("reviewer_model", thread.reviewer)

    with {:ok, run} <- %Run{} |> Run.changeset(attrs) |> Events.insert() do
      touch_thread(thread.id)
      Phoenix.PubSub.broadcast(@pubsub, thread_topic(thread.id), {:run_updated, thread.id, run})
      broadcast_thread_updated(thread)
      {:ok, run}
    end
  end

  def create_run(thread_id, attrs) when is_integer(thread_id) or is_binary(thread_id) do
    thread_id
    |> get_thread!()
    |> create_run(attrs)
  end

  def update_run(%Run{} = run, attrs) when is_map(attrs) do
    with {:ok, updated} <- run |> Run.changeset(attrs) |> Events.update() do
      if thread = get_thread(updated.thread_id) do
        touch_thread(thread.id)

        defer_broadcast(fn ->
          Phoenix.PubSub.broadcast(
            @pubsub,
            thread_topic(thread.id),
            {:run_updated, thread.id, updated}
          )
        end)

        broadcast_thread_updated(thread)
      end

      {:ok, updated}
    end
  end

  # --- Verifications ---

  def get_verification(id), do: Repo.get(Verification, id)

  def get_verification!(id), do: Repo.get!(Verification, id)

  def latest_verification_for_run(run_id) when is_integer(run_id) do
    Verification
    |> where([v], v.run_id == ^run_id)
    |> order_by([v], desc: v.inserted_at, desc: v.id)
    |> limit(1)
    |> Repo.one()
  end

  def latest_verification_for_run(_), do: nil

  def latest_verification_for_thread(thread_id) when is_integer(thread_id) do
    Verification
    |> where([v], v.thread_id == ^thread_id)
    |> order_by([v], desc: v.inserted_at, desc: v.id)
    |> limit(1)
    |> Repo.one()
  end

  def latest_verification_for_thread(_), do: nil

  def list_verifications_for_thread(thread_id) when is_integer(thread_id) do
    Verification
    |> where([v], v.thread_id == ^thread_id)
    |> order_by([v], desc: v.inserted_at, desc: v.id)
    |> Repo.all()
  end

  def list_verifications_for_thread(_), do: []

  def create_verification(thread_or_id, attrs \\ %{})

  def create_verification(%Thread{} = thread, attrs) when is_map(attrs) do
    attrs =
      attrs
      |> stringify_keys()
      |> Map.put("thread_id", thread.id)

    with {:ok, verification} <-
           %Verification{} |> Verification.changeset(attrs) |> Events.insert() do
      touch_thread(thread.id)
      broadcast_verification_updated(verification)
      {:ok, verification}
    end
  end

  def create_verification(thread_id, attrs)
      when is_integer(thread_id) or is_binary(thread_id) do
    thread_id
    |> get_thread!()
    |> create_verification(attrs)
  end

  def update_verification(%Verification{} = verification, attrs) when is_map(attrs) do
    with {:ok, updated} <- verification |> Verification.changeset(attrs) |> Events.update() do
      touch_thread(updated.thread_id)
      broadcast_verification_updated(updated)
      {:ok, updated}
    end
  end

  # --- Helpers ---

  defp resolve_create_roles(workspace, attrs, catalog) do
    Enum.reduce_while(@roles, {:ok, %{}}, fn role, {:ok, acc} ->
      model_key = Atom.to_string(role)
      level_key = "#{role}_reasoning"

      supplied_model =
        if Map.has_key?(attrs, model_key),
          do: create_supplied_model(attrs[model_key]),
          else: :absent

      supplied_level =
        if Map.has_key?(attrs, level_key), do: attrs[level_key], else: :absent

      stored_model = workspace_stored_model(workspace, role)
      stored_level = Map.get(workspace, workspace_reasoning_field(role))

      case Reasoning.resolve_write(
             role,
             stored_model,
             stored_level,
             supplied_model,
             supplied_level,
             catalog
           ) do
        {:ok, model, level} ->
          if role in [:builder, :reviewer] and supplied_model != :absent and
               not Models.harness_supported?(model) do
            {:halt, {:error, role, "is not supported"}}
          else
            {:cont, {:ok, Map.put(acc, role, {model, level})}}
          end

        {:error, field, message} ->
          {:halt, {:error, field, message}}
      end
    end)
  end

  defp resolve_update_roles(thread, attrs, catalog) do
    Enum.reduce_while(@roles, {:ok, %{}}, fn role, {:ok, acc} ->
      model_key = Atom.to_string(role)
      level_key = "#{role}_reasoning"
      supplied_model = if Map.has_key?(attrs, model_key), do: attrs[model_key], else: :absent
      supplied_level = if Map.has_key?(attrs, level_key), do: attrs[level_key], else: :absent

      if supplied_model == :absent and supplied_level == :absent do
        {:cont, {:ok, acc}}
      else
        stored_model = Map.get(thread, role)
        stored_level = Map.get(thread, Reasoning.reasoning_field(role))

        case Reasoning.resolve_write(
               role,
               stored_model,
               stored_level,
               supplied_model,
               supplied_level,
               catalog
             ) do
          {:ok, model, level} ->
            if role in [:builder, :reviewer] and supplied_model != :absent and
                 not Models.harness_supported?(model) do
              {:halt, {:error, role, "is not supported"}}
            else
              {:cont, {:ok, Map.put(acc, role, {model, level})}}
            end

          {:error, field, message} ->
            {:halt, {:error, field, message}}
        end
      end
    end)
  end

  defp create_supplied_model(value) when is_binary(value) do
    case present_string(value) do
      nil -> :absent
      present -> present
    end
  end

  defp create_supplied_model(_value), do: :absent

  defp workspace_stored_model(workspace, :planner), do: workspace.default_planner
  defp workspace_stored_model(workspace, :builder), do: workspace.default_builder
  defp workspace_stored_model(workspace, :reviewer), do: workspace.default_reviewer

  defp workspace_reasoning_field(:planner), do: :default_planner_reasoning
  defp workspace_reasoning_field(:builder), do: :default_builder_reasoning
  defp workspace_reasoning_field(:reviewer), do: :default_reviewer_reasoning

  defp changed_workspace_attrs(old, updated) do
    base =
      Enum.reduce(@roles, %{}, fn role, acc ->
        field = Reasoning.reasoning_field(role)

        changed? =
          Map.get(updated, role) != Map.get(old, role) or
            Map.get(updated, field) != Map.get(old, field)

        cond do
          not changed? ->
            acc

          role == :planner and PlannerSelection.harness(updated.planner) == "pi" ->
            acc

          true ->
            acc
            |> Map.put(role, Map.get(updated, role))
            |> Map.put(field, Map.get(updated, field))
        end
      end)

    if updated.conversation_model != old.conversation_model or
         updated.conversation_reasoning != old.conversation_reasoning do
      base
      |> Map.put(:default_conversation, updated.conversation_model)
      |> Map.put(:default_conversation_reasoning, updated.conversation_reasoning)
    else
      base
    end
  end

  defp touch_thread(thread_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    from(t in Thread, where: t.id == ^thread_id)
    |> Repo.update_all(set: [updated_at: now])
  end

  defp stringify_keys(map) do
    Map.new(map, fn
      {k, v} when is_atom(k) -> {Atom.to_string(k), v}
      {k, v} -> {to_string(k), v}
    end)
  end

  defp present_string(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp present_string(_), do: nil

  defp slugify(text) do
    slug =
      text
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/u, "-")
      |> String.trim("-")
      |> String.slice(0, 60)
      |> String.trim_trailing("-")

    if slug == "", do: "thread", else: slug
  end

  defp unique_slug(workspace_id, base_slug) do
    existing =
      Thread
      |> where([t], t.workspace_id == ^workspace_id)
      |> select([t], t.slug)
      |> Repo.all()
      |> MapSet.new()

    if MapSet.member?(existing, base_slug) do
      Stream.iterate(2, &(&1 + 1))
      |> Enum.find_value(fn n ->
        candidate = "#{base_slug}-#{n}"
        if not MapSet.member?(existing, candidate), do: candidate
      end)
    else
      base_slug
    end
  end
end
