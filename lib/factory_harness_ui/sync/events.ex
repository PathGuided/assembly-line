defmodule FactoryHarnessUi.Sync.Events do
  @moduledoc "The v1 allowlist for shared timeline fields and their SQLite projection."

  import Ecto.Query
  import Ecto.Changeset

  alias FactoryHarnessUi.{CloudAuth, Emojis, Repo, SpecFiles, Threads, Workspaces}
  alias FactoryHarnessUi.Epics.Epic
  alias FactoryHarnessUi.Sync.{Attachments, HLC, Id, Outbox, Reaction}
  alias FactoryHarnessUi.Threads.{Message, Run, Thread, Verification}
  alias FactoryHarnessUi.Workspaces.Workspace

  @fields %{
    Attachments => ~w(filename object_key sha256 byte_size content_type)a,
    Epic => ~w(slug title goal)a,
    Thread =>
      ~w(slug title thread_type status archived_at pr_url pr_number conversation_model conversation_reasoning planner builder reviewer planner_reasoning builder_reasoning reviewer_reasoning repo_alias spec_rel_path)a,
    Message =>
      ~w(role author kind body metadata edited_at deleted_at actor_user_id actor_avatar_url)a,
    Run =>
      ~w(executor owner_user_id owner_device_id owner_name allow_team_control builder_model reviewer_model builder_reasoning reviewer_reasoning budget_usd status cost_usd decision_json result_json steps_json trace_manifest)a,
    Verification => ~w(status summary_markdown started_at finished_at)a
  }

  @kinds %{
    "blob.attached" => {Attachments, :insert},
    "epic.created" => {Epic, :insert},
    "epic.updated" => {Epic, :update},
    "epic.deleted" => {Epic, :delete},
    "thread.created" => {Thread, :insert},
    "thread.updated" => {Thread, :update},
    "thread.archived" => {Thread, :delete},
    "message.created" => {Message, :insert},
    "message.updated" => {Message, :update},
    "run.started" => {Run, :insert},
    "run.status_updated" => {Run, :update},
    "verification.recorded" => {Verification, :insert},
    "verification.updated" => {Verification, :update}
  }

  @event_by_mutation Map.new(@kinds, fn {kind, mutation} -> {mutation, kind} end)
  @shared_metadata ~w(status title summary decision_id request_id options alternatives question
    url pr_url pr_number label step phase message outcome answer reason id seq type kind
    event maker details answered answer_choice answer_summary preferred recommended text
    index value duration_ms name scope decision action role content exit_code cost_usd
    started_at completed_at finished_at start_commit head_commit
    proposal_status repo_alias created_slug created_epic_slug router_disposition router_reason
    also_send_to_channel)
  @message_links [
    {"reply_to_message_id", "message_parent_sync_id", Message},
    {"run_id", "message_run_sync_id", Run},
    {"verification_id", "message_verification_sync_id", Verification},
    {"created_thread_id", "message_created_thread_sync_id", Thread},
    {"spawned_thread_id", "message_spawned_thread_sync_id", Thread}
  ]
  @emoji ~w(👍 ❤️ 🎉 🙌 👀)

  def emojis, do: @emoji

  def insert(changeset), do: persist(:insert, changeset)
  def update(changeset), do: persist(:update, changeset)
  def delete(row), do: persist(:delete, change(row))

  # A live run can still hold the thread from before another view dismissed it.
  # Force the local reset even when the in-memory timestamp is already nil.
  defp reset_alert_on_transition(%{data: %Thread{}, changes: %{status: _}} = changeset),
    do:
      changeset
      |> force_change(:alert_cleared_at, nil)
      |> put_change(:alert_revision, Ecto.UUID.generate())

  defp reset_alert_on_transition(changeset), do: changeset

  # An older runner may report a transition another writer already applied.
  # Compare under the write lock so a duplicate preserves any intervening clear.
  defp refresh_local_alert(%{data: %Thread{id: id}, changes: %{status: status}} = changeset) do
    case Repo.get(Thread, id) do
      %Thread{status: ^status} = current ->
        changeset
        |> put_change(:alert_cleared_at, current.alert_cleared_at)
        |> put_change(:alert_revision, current.alert_revision)

      _ ->
        reset_alert_on_transition(changeset)
    end
  end

  defp refresh_local_alert(changeset), do: changeset

  defp persist(action, changeset) do
    Repo.transact(
      fn ->
        changeset = if action == :update, do: refresh_local_alert(changeset), else: changeset

        result =
          case workspace(changeset) do
            %Workspace{sync_mode: "linked"} = workspace ->
              with {:ok, identity} <- write_identity(workspace, changeset),
                   {:ok, prepared} <- prepare(action, changeset, workspace, identity),
                   {:ok, row} <- apply(Repo, action, [prepared]) do
                emit(workspace, action, row, Map.keys(prepared.changes), identity)
                {:ok, row}
              end

            _ ->
              apply(Repo, action, [changeset])
          end

        with {:ok, row} <- result do
          invalidate_summary(row, changeset.changes)
          {:ok, row}
        end
      end,
      mode: :immediate
    )
  end

  defp invalidate_summary(%Message{kind: "chat"} = row, attrs) do
    if Map.has_key?(attrs, :body) or Map.has_key?(attrs, :deleted_at) do
      {:ok, _} = Threads.Compaction.mark_stale_if_affected(row.thread_id, row.id)

      seq = row.local_seq || row.id
      {:ok, _} = Threads.ModelThreadSession.invalidate_for_message(row.thread_id, seq)
    end
  end

  defp invalidate_summary(_, _), do: :ok

  def seed(workspace, identity) do
    epics = Repo.all(from e in Epic, where: e.workspace_id == ^workspace.id)

    Enum.each(epics, fn epic ->
      {:ok, changeset} = prepare(:update, change(epic), workspace, identity)
      epic = Repo.update!(changeset)
      emit(workspace, :insert, %{epic | source_thread_id: nil}, [], identity)
    end)

    threads =
      Repo.all(from t in Thread, where: t.workspace_id == ^workspace.id, order_by: t.id)
      |> Enum.map(fn thread ->
        {:ok, changeset} = prepare(:update, change(thread), workspace, identity)
        Repo.update!(changeset)
      end)

    Enum.each(threads, &emit(workspace, :insert, &1, [], identity))

    Enum.each(epics, fn epic ->
      if epic.source_thread_id, do: emit(workspace, :update, epic, [:source_thread_id], identity)
    end)

    for thread <- threads, schema <- [Run, Verification, Message] do
      Repo.all(from r in schema, where: r.thread_id == ^thread.id, order_by: r.id)
      |> Enum.each(fn row ->
        {:ok, prepared} = prepare(:insert, change(row), workspace, identity)
        emit(workspace, :insert, Repo.update!(prepared), [], identity)
      end)
    end

    :ok
  end

  # A field per filename lets concurrent additions merge independently. Only the
  # encrypted timeline carries names. The object store still sees a digest.
  def announce_document(workspace, thread, filename) do
    field = "document:" <> filename

    Repo.transact(
      fn ->
        with {:ok, identity} <- write_identity(workspace, change(thread)),
             true <- thread.workspace_id == workspace.id,
             {:ok, _} <- SpecFiles.safe_path(thread, filename) do
          unless Repo.exists?(
                   from c in "sync_field_clocks",
                     where:
                       c.workspace_id == ^workspace.id and c.entity_id == ^thread.sync_id and
                         c.field == ^field
                 ) do
            enqueue(workspace, "thread.updated", thread.sync_id, %{field => true}, identity)
          end

          {:ok, :announced}
        else
          _ -> {:error, :document_unavailable}
        end
      end,
      mode: :immediate
    )
  end

  def document_names(thread) do
    Repo.all(
      from c in "sync_field_clocks",
        where:
          c.workspace_id == ^thread.workspace_id and c.entity_id == ^thread.sync_id and
            like(c.field, "document:%"),
        order_by: c.field,
        select: c.field
    )
    |> Enum.map(&String.replace_prefix(&1, "document:", ""))
  end

  def attach(workspace, thread, attrs) do
    Repo.transact(
      fn ->
        with {:ok, identity} <- write_identity(workspace, change(thread)),
             true <- Attachments.valid?(workspace, attrs) and thread.workspace_id == workspace.id do
          payload = Map.put(attrs, "thread_sync_id", thread.sync_id)
          event = enqueue(workspace, "blob.attached", Id.generate(), payload, identity)
          {:ok, apply_blob(workspace, event)}
        else
          _ -> {:error, :attachment_unavailable}
        end
      end,
      mode: :immediate
    )
  end

  def toggle_reaction(%Message{} = message, emoji) when is_binary(emoji) do
    if Emojis.valid_reaction_token?(emoji) do
      workspace = workspace(change(message))

      Repo.transact(
        fn ->
          workspace = workspace && Repo.get(Workspace, workspace.id)

          with %Workspace{sync_mode: "linked"} <- workspace,
               {:ok, identity} <- write_identity(workspace, change(message)) do
            reaction =
              Repo.get_by(Reaction,
                message_sync_id: message.sync_id,
                actor_user_id: identity.user["id"],
                emoji: emoji
              )

            entity = reaction_entity(message.sync_id, identity.user["id"], emoji)

            payload = %{
              "message_sync_id" => message.sync_id,
              "emoji" => emoji,
              "active" => is_nil(reaction)
            }

            event = enqueue(workspace, "message.reaction_set", entity, payload, identity)
            apply_reaction(workspace, event)
            {:ok, message.thread_id}
          else
            _ -> {:error, :forbidden}
          end
        end,
        mode: :immediate
      )
    else
      {:error, :invalid_reaction}
    end
  end

  def toggle_reaction(_, _), do: {:error, :invalid_reaction}

  def reactions(thread_id) do
    Repo.all(
      from r in Reaction,
        join: m in Message,
        on: m.sync_id == r.message_sync_id,
        where: m.thread_id == ^thread_id,
        order_by: [r.emoji, r.actor_name]
    )
    |> Enum.group_by(& &1.message_sync_id)
  end

  def project(workspace, events, metadata, seq) do
    result =
      Repo.transact(
        fn ->
          current = Repo.get!(Workspace, workspace.id)

          cond do
            current.last_workspace_seq >= seq ->
              {:ok, []}

            current.last_workspace_seq + 1 != seq ->
              {:error, :missing_segment}

            current.cloud_workspace_id != workspace.cloud_workspace_id or
                current.cloud_user_id != workspace.cloud_user_id ->
              {:error, :workspace_changed}

            true ->
              updates = Enum.map(events, &project_once(current, &1, metadata))
              Repo.update!(change(current, last_workspace_seq: seq))
              {:ok, updates}
          end
        end,
        mode: :immediate
      )

    case result do
      {:ok, updates} ->
        notify(workspace, updates)
        :ok

      error ->
        error
    end
  end

  def snapshot(workspace) do
    Repo.transact(fn ->
      current = Repo.get!(Workspace, workspace.id)
      pending? = Repo.exists?(from e in Outbox, where: e.workspace_id == ^workspace.id)

      if current.cloud_role == "admin" and not pending? do
        clocks =
          Repo.all(
            from c in "sync_field_clocks",
              where: c.workspace_id == ^current.id,
              select: {c.entity_id, c.field, c.hlc}
          )
          |> Enum.group_by(&elem(&1, 0), fn {_, field, clock} -> {field, clock} end)
          |> Map.new(fn {id, values} -> {id, Map.new(values)} end)

        epics = Repo.all(from e in Epic, where: e.workspace_id == ^current.id, order_by: e.id)
        threads = Repo.all(from t in Thread, where: t.workspace_id == ^current.id, order_by: t.id)

        rows =
          Enum.map(epics, &snapshot_entry(%{&1 | source_thread_id: nil}, current, clocks)) ++
            Enum.map(threads, &snapshot_entry(&1, current, clocks)) ++
            Enum.map(epics, &snapshot_entry(&1, current, clocks)) ++
            Enum.flat_map(threads, fn thread ->
              Enum.flat_map([Run, Verification, Message, Attachments], fn schema ->
                Repo.all(from row in schema, where: row.thread_id == ^thread.id, order_by: row.id)
                |> Enum.map(&snapshot_entry(&1, current, clocks))
              end)
            end)

        reactions =
          Repo.all(
            from r in Reaction,
              join: m in Message,
              on: m.sync_id == r.message_sync_id,
              join: t in Thread,
              on: t.id == m.thread_id,
              where: t.workspace_id == ^current.id
          )
          |> Enum.map(fn r ->
            %{
              "message" => r.message_sync_id,
              "actor" => r.actor_user_id,
              "name" => r.actor_name,
              "emoji" => r.emoji
            }
          end)

        {:ok,
         %{
           version: 1,
           seq: current.last_workspace_seq,
           workspace: current.cloud_workspace_id,
           rows: rows,
           clocks: clocks,
           reactions: reactions
         }}
      else
        {:error, :snapshot_not_ready}
      end
    end)
  end

  def project_snapshot(
        workspace,
        %{
          "version" => 1,
          "seq" => seq,
          "workspace" => cloud,
          "rows" => rows,
          "clocks" => clocks,
          "reactions" => reactions
        },
        seq
      )
      when is_integer(seq) and is_list(rows) and is_map(clocks) and is_list(reactions) and
             cloud == workspace.cloud_workspace_id do
    result =
      Repo.transact(
        fn ->
          current = Repo.get!(Workspace, workspace.id)

          if current.last_workspace_seq < seq do
            updates = Enum.map(rows, &project_snapshot_row(current, &1, clocks))
            apply_snapshot_tombstones(current, clocks, reactions)
            Repo.update!(change(current, last_workspace_seq: seq))
            {:ok, updates}
          else
            {:ok, []}
          end
        end,
        mode: :immediate
      )

    case result do
      {:ok, updates} ->
        notify(workspace, updates)
        :ok

      error ->
        error
    end
  end

  def project_snapshot(_, _, _), do: {:error, :invalid_snapshot}

  defp snapshot_entry(%schema{} = row, workspace, clocks) do
    fields = Map.fetch!(@fields, schema)

    payload =
      row
      |> Map.take(fields)
      |> Map.new(fn {key, value} ->
        {Atom.to_string(key), sanitize(key, value, workspace.repo_paths)}
      end)
      |> references(row, :insert, fields, workspace.id)
      |> Map.put("inserted_at", row.inserted_at)

    payload =
      if match?(%Epic{source_thread_id: nil}, row),
        do: Map.delete(payload, "source_thread_sync_id"),
        else: payload

    versions = Map.get(clocks, row.sync_id, %{})

    payload =
      for {"document:" <> _ = field, _} <- versions,
          schema == Thread,
          into: payload,
          do: {field, true}

    %{
      "kind" => Map.fetch!(@event_by_mutation, {schema, :insert}),
      "id" => row.sync_id,
      "payload" => Map.take(payload, Map.keys(versions))
    }
  end

  defp project_snapshot_row(
         workspace,
         %{"kind" => kind, "id" => id, "payload" => payload},
         clocks
       ) do
    with {schema, :insert} <- Map.get(@kinds, kind),
         {:ok, ^id} <- Ecto.UUID.cast(id),
         true <- is_map(payload) do
      current = scoped_by_sync(schema, id, workspace.id)
      entity_clocks = Map.get(clocks, id, %{})

      attrs =
        Map.filter(payload, fn {field, _} ->
          is_binary(entity_clocks[field]) and
            HLC.wins?(workspace.id, id, field, entity_clocks[field])
        end)

      if attrs != %{} and not is_binary(entity_clocks["deleted"]) do
        local_delete =
          Repo.exists?(
            from c in "sync_field_clocks",
              where:
                c.workspace_id == ^workspace.id and c.entity_id == ^id and c.field == "deleted"
          )

        unless local_delete do
          attrs_local = projected_attrs(schema, attrs, current, workspace, id)
          row = persist_projected_row(schema, id, current, attrs_local)
          Enum.each(Map.keys(attrs), &HLC.remember(workspace.id, id, [&1], entity_clocks[&1]))
          {schema, row}
        end
      end
    else
      _ -> Repo.rollback(:invalid_snapshot)
    end
  end

  defp apply_snapshot_tombstones(workspace, clocks, reactions) do
    active_reactions =
      Map.new(reactions, fn %{"message" => message, "actor" => actor, "emoji" => emoji} = reaction ->
        {reaction_entity(message, actor, emoji), reaction}
      end)

    Enum.each(clocks, fn
      {id, %{"deleted" => clock}} when is_binary(clock) ->
        if HLC.wins?(workspace.id, id, "deleted", clock) do
          for schema <- [Thread, Epic],
              row = scoped_by_sync(schema, id, workspace.id),
              do: Repo.delete!(row)

          HLC.remember(workspace.id, id, ["deleted"], clock)
        end

      {id, %{"active" => clock}} when is_binary(clock) ->
        case String.split(id, "/", parts: 3) do
          [message, actor, emoji] ->
            if Emojis.valid_reaction_token?(emoji) do
              reaction = active_reactions[id]

              apply_reaction(workspace, %{
                "entity_id" => id,
                "actor_user_id" => actor,
                "actor_name" => if(reaction, do: reaction["name"], else: ""),
                "hlc" => clock,
                "payload" => %{
                  "message_sync_id" => message,
                  "emoji" => emoji,
                  "active" => not is_nil(reaction)
                }
              })
            else
              Repo.rollback(:invalid_snapshot)
            end

          _ ->
            Repo.rollback(:invalid_snapshot)
        end

      _ ->
        :ok
    end)
  end

  def reaction_updated(thread_id) do
    Phoenix.PubSub.broadcast(
      FactoryHarnessUi.PubSub,
      Threads.thread_topic(thread_id),
      {:shared_reactions_updated, thread_id}
    )
  end

  defp workspace(%{data: %{workspace_id: _}} = changeset) do
    if id = get_field(changeset, :workspace_id), do: Repo.get(Workspace, id)
  end

  defp workspace(%{data: %{thread_id: _}} = changeset) do
    case get_field(changeset, :thread_id) do
      nil ->
        nil

      thread_id ->
        Repo.one(
          from w in Workspace,
            join: t in Thread,
            on: t.workspace_id == w.id,
            where: t.id == ^thread_id,
            select: w
        )
    end
  end

  defp write_identity(workspace, changeset) do
    case CloudAuth.identity() do
      %{user: %{"id" => user_id}} = identity
      when workspace.cloud_user_id == user_id and workspace.cloud_role in ["admin", "editor"] ->
        {:ok, identity}

      _ ->
        {:error, add_error(changeset, :base, "Sign in with a workspace editor account")}
    end
  end

  defp prepare(:delete, changeset, _workspace, _identity), do: {:ok, changeset}

  defp prepare(_action, %{data: %Thread{}} = changeset, workspace, _identity) do
    id = get_field(changeset, :sync_id) || Id.generate()
    path = get_field(changeset, :repo_path)

    if get_field(changeset, :thread_type) == "general" do
      # Peers may open the channel independently before either sees the other's events.
      # Use the shared workspace UUID as the channel identity on both create and seed.
      {:ok,
       changeset
       |> put_change(:sync_id, workspace.cloud_workspace_id)
       |> put_change(:repo_alias, nil)
       |> put_change(:repo_path, "")
       |> put_change(:pinned, true)}
    else
      prepare_repo_thread(changeset, id, workspace.repo_bindings, path)
    end
  end

  defp prepare(_action, %{data: %Epic{}} = changeset, _workspace, _identity) do
    id = get_field(changeset, :sync_id) || Id.generate()
    {:ok, changeset |> put_change(:sync_id, id) |> stable_slug(id)}
  end

  defp prepare(:insert, %{data: %Message{}} = changeset, _workspace, identity) do
    {:ok, put_change(changeset, :actor_user_id, identity.user["id"])}
  end

  defp prepare(:insert, %{data: %Run{}} = changeset, _workspace, identity) do
    {:ok,
     changeset
     |> put_change(:owner_user_id, identity.user["id"])
     |> put_change(:owner_device_id, identity.device_id)
     |> put_change(:owner_name, identity.user["name"])}
  end

  defp prepare(_, changeset, _, _), do: {:ok, changeset}

  defp prepare_repo_thread(changeset, id, bindings, path) do
    case Enum.find(bindings, fn {_, directory} -> directory == path end) do
      {repo_alias, _} ->
        {:ok,
         changeset
         |> put_change(:sync_id, id)
         |> put_change(:repo_alias, repo_alias)
         |> put_change(:spec_rel_path, "specs/#{id}")
         |> stable_slug(id)}

      _ ->
        {:error, add_error(changeset, :repo_path, "Bind this checkout to a shared repository")}
    end
  end

  defp stable_slug(changeset, id) do
    slug = get_field(changeset, :slug)
    suffix = "-" <> id

    if is_binary(slug) and not String.ends_with?(slug, suffix),
      do: put_change(changeset, :slug, slug <> suffix),
      else: changeset
  end

  defp emit(workspace, action, %schema{} = row, changed, identity) do
    kind = Map.fetch!(@event_by_mutation, {schema, action})
    fields = Map.fetch!(@fields, schema)
    fields = if action == :update, do: Enum.filter(fields, &(&1 in changed)), else: fields

    payload =
      if action == :delete do
        %{}
      else
        row
        |> Map.take(fields)
        |> Map.new(fn {key, value} ->
          {Atom.to_string(key), sanitize(key, value, workspace.repo_paths)}
        end)
        |> references(row, action, changed, workspace.id)
        |> then(fn payload ->
          if action == :insert,
            do: Map.put(payload, "inserted_at", row.inserted_at),
            else: payload
        end)
      end

    if map_size(payload) > 0 or action == :delete do
      enqueue(workspace, kind, row.sync_id, payload, identity)
    end
  end

  defp references(payload, %Thread{} = row, action, changed, workspace_id) do
    payload
    |> put_reference(
      "epic_sync_id",
      Epic,
      row.epic_id,
      action == :insert or :epic_id in changed,
      workspace_id
    )
    |> put_reference(
      "source_thread_sync_id",
      Thread,
      row.source_thread_id,
      action == :insert or :source_thread_id in changed,
      workspace_id
    )
  end

  defp references(payload, %Epic{} = row, action, changed, workspace_id),
    do:
      put_reference(
        payload,
        "source_thread_sync_id",
        Thread,
        row.source_thread_id,
        action == :insert or :source_thread_id in changed,
        workspace_id
      )

  defp references(payload, %Message{} = row, action, changed, workspace_id) do
    payload =
      put_reference(
        payload,
        "thread_sync_id",
        Thread,
        row.thread_id,
        action == :insert,
        workspace_id
      )

    Enum.reduce(@message_links, payload, fn {local, portable, schema}, attrs ->
      if action == :insert or :metadata in changed do
        put_reference(attrs, portable, schema, row.metadata[local], true, workspace_id)
      else
        attrs
      end
    end)
  end

  defp references(payload, %{thread_id: thread_id} = row, action, changed, workspace_id) do
    payload
    |> put_reference("thread_sync_id", Thread, thread_id, action == :insert, workspace_id)
    |> put_reference(
      "run_sync_id",
      Run,
      Map.get(row, :run_id),
      match?(%Verification{}, row) and
        (action == :insert or :run_id in changed),
      workspace_id
    )
  end

  defp put_reference(payload, _, _, _, false, _), do: payload

  defp put_reference(payload, key, schema, id, true, workspace_id) do
    linked = if id, do: Repo.get(schema, id)
    sync_id = if linked && workspace(change(linked)).id == workspace_id, do: linked.sync_id
    Map.put(payload, key, sync_id)
  end

  defp sanitize(key, value, paths)
       when key in [:metadata, :decision_json, :result_json, :steps_json],
       do: safe_metadata(value, paths)

  defp sanitize(_, value, paths) when is_binary(value), do: redact_paths(value, paths)
  defp sanitize(_, value, _), do: value

  defp safe_metadata(value, paths) when is_map(value) do
    value
    |> Map.take(@shared_metadata)
    |> Map.new(fn {key, nested} -> {key, safe_metadata(nested, paths)} end)
  end

  defp safe_metadata(value, paths) when is_list(value),
    do: Enum.map(value, &safe_metadata(&1, paths))

  defp safe_metadata(value, paths) when is_binary(value), do: redact_paths(value, paths)

  defp safe_metadata(value, _) when is_number(value) or is_boolean(value) or is_nil(value),
    do: value

  defp safe_metadata(_, _), do: nil

  defp redact_paths(value, paths) do
    value = Enum.reduce(paths, value, &String.replace(&2, &1, "[local checkout]"))

    Regex.replace(
      ~r{(?:/Users/|/home/|/tmp/|/private/var/|[A-Za-z]:\\)[^\s"'`<>]+},
      value,
      "[local path]"
    )
  end

  defp enqueue(workspace, kind, entity, payload, identity) do
    event_id = Id.generate()
    clock = HLC.next(workspace.id, identity.device_id)

    event = %{
      "v" => 1,
      "event_id" => event_id,
      "workspace_id" => workspace.cloud_workspace_id,
      "actor_user_id" => identity.user["id"],
      "actor_name" => identity.user["name"],
      "device_id" => identity.device_id,
      "hlc" => clock,
      "kind" => kind,
      "entity_id" => entity,
      "payload" => payload
    }

    fields = fields_for(kind, payload)

    if kind != "message.reaction_set", do: HLC.remember(workspace.id, entity, fields, clock)

    Repo.insert!(%Outbox{
      workspace_id: workspace.id,
      event_id: event_id,
      hlc: clock,
      kind: kind,
      entity_sync_id: entity,
      payload_json: event
    })

    Threads.defer_broadcast(fn -> FactoryHarnessUi.Sync.WorkspaceWorker.wake(workspace.id) end)
    event
  end

  defp fields_for("message.reaction_set", _), do: ["active"]
  defp fields_for(kind, _) when kind in ["thread.archived", "epic.deleted"], do: ["deleted"]
  defp fields_for(_, payload), do: Map.keys(payload)

  defp project_once(workspace, event, metadata) do
    with %{
           "v" => 1,
           "event_id" => id,
           "workspace_id" => cloud_id,
           "actor_user_id" => actor,
           "device_id" => device,
           "hlc" => clock,
           "kind" => kind,
           "entity_id" => entity,
           "payload" => payload
         } <- event,
         true <- cloud_id == workspace.cloud_workspace_id and actor == metadata["actor_user_id"],
         {:ok, ^id} <- Ecto.UUID.cast(id),
         true <- HLC.valid?(clock, device) and is_map(payload),
         true <-
           kind == "message.reaction_set" or
             (Map.has_key?(@kinds, kind) and match?({:ok, ^entity}, Ecto.UUID.cast(entity))) do
      {count, _} =
        Repo.insert_all(
          "sync_applied_events",
          [%{event_id: id, workspace_id: workspace.id, applied_at: DateTime.utc_now(:second)}],
          on_conflict: :nothing,
          conflict_target: [:event_id]
        )

      if count == 1 and not archived_thread_child?(workspace, kind, payload) do
        case kind do
          "message.reaction_set" -> apply_reaction(workspace, event)
          "blob.attached" -> apply_blob(workspace, event)
          _ -> apply_row(workspace, event)
        end
      end
    else
      _ -> Repo.rollback(:invalid_event)
    end
  end

  defp archived_thread_child?(workspace, kind, %{"thread_sync_id" => thread_id})
       when kind in ~w(blob.attached message.created run.started verification.recorded) and
              is_binary(thread_id) do
    Repo.exists?(
      from c in "sync_field_clocks",
        where:
          c.workspace_id == ^workspace.id and c.entity_id == ^thread_id and c.field == "deleted"
    ) and is_nil(scoped_by_sync(Thread, thread_id, workspace.id))
  end

  defp archived_thread_child?(_, _, _), do: false

  defp apply_blob(workspace, %{"entity_id" => id, "payload" => payload, "hlc" => clock}) do
    with true <- Attachments.valid?(workspace, payload),
         %Thread{} = thread <- scoped_by_sync(Thread, payload["thread_sync_id"], workspace.id) do
      attrs =
        for key <- Map.fetch!(@fields, Attachments),
            into: %{},
            do: {key, payload[Atom.to_string(key)]}

      row =
        Repo.insert!(struct(Attachments, Map.merge(attrs, %{thread_id: thread.id, sync_id: id})),
          conflict_target: [:sync_id],
          on_conflict: :nothing
        )

      HLC.remember(workspace.id, id, Map.keys(payload), clock)
      {Attachments, row}
    else
      _ -> Repo.rollback(:invalid_attachment)
    end
  end

  defp apply_reaction(workspace, %{
         "entity_id" => id,
         "actor_user_id" => actor,
         "actor_name" => name,
         "hlc" => clock,
         "payload" => %{"message_sync_id" => message, "emoji" => emoji, "active" => active}
       })
       when is_binary(emoji) and is_boolean(active) and is_binary(name) do
    if not Emojis.valid_reaction_token?(emoji) or id != reaction_entity(message, actor, emoji),
      do: Repo.rollback(:invalid_reaction)

    with true <- HLC.wins?(workspace.id, id, "active", clock),
         %Message{} = row <- scoped_by_sync(Message, message, workspace.id) do
      attrs = %{message_sync_id: message, actor_user_id: actor, emoji: emoji}

      if active do
        Repo.insert!(
          struct(Reaction, Map.merge(attrs, %{actor_name: name, sync_id: reaction_id(id)})),
          conflict_target: [:message_sync_id, :actor_user_id, :emoji],
          on_conflict: {:replace, [:actor_name]}
        )
      else
        Repo.delete_all(
          from r in Reaction,
            where:
              r.message_sync_id == ^message and r.actor_user_id == ^actor and r.emoji == ^emoji
        )
      end

      HLC.remember(workspace.id, id, ["active"], clock)
      {:reaction, row.thread_id}
    end
  end

  defp apply_reaction(_, _), do: Repo.rollback(:invalid_reaction)

  defp apply_row(workspace, %{
         "kind" => kind,
         "entity_id" => id,
         "payload" => payload,
         "hlc" => clock
       }) do
    {schema, action} = Map.fetch!(@kinds, kind)
    current = scoped_by_sync(schema, id, workspace.id)
    fields = fields_for(kind, payload)
    winning = Enum.filter(fields, &HLC.wins?(workspace.id, id, &1, clock))
    alive = HLC.wins?(workspace.id, id, "deleted", clock)

    cond do
      winning == [] ->
        nil

      action == :delete ->
        if current, do: Repo.delete!(current)
        HLC.remember(workspace.id, id, winning, clock)
        if match?(%Thread{}, current), do: {:thread_deleted, current.id}, else: :workspace

      not alive ->
        nil

      action == :trace ->
        attach_trace(workspace, current, payload, clock, id)

      current == nil and action in [:update, :finish] ->
        nil

      true ->
        attrs = Map.take(payload, winning)
        attrs = projected_attrs(schema, attrs, current, workspace, id)
        row = persist_projected_row(schema, id, current, attrs)
        HLC.remember(workspace.id, id, winning, clock)
        {schema, row}
    end
  end

  defp persist_projected_row(schema, id, current, attrs) do
    changeset = change(current || struct(schema, %{sync_id: id}), attrs)

    row =
      if current,
        do: Repo.update!(reset_alert_on_transition(changeset)),
        else: Repo.insert!(changeset)

    # Both event and snapshot projection notify subscribers after commit.
    if schema == Verification and get_change(changeset, :status) == "unsafe" do
      from(t in Thread, where: t.id == ^row.thread_id)
      |> Repo.update_all(set: [alert_cleared_at: nil, alert_revision: Ecto.UUID.generate()])
    end

    invalidate_summary(row, attrs)
    row
  end

  defp attach_trace(
         workspace,
         %Run{} = run,
         %{"trace_segment" => segment, "last_seq" => last},
         clock,
         id
       )
       when is_binary(segment) and is_integer(last) do
    base = FactoryHarnessUi.Sync.Transport.prefix(workspace) <> "traces/#{run.sync_id}/"

    if String.starts_with?(segment, base) do
      manifest = run.trace_manifest || %{}
      keys = Map.get(manifest, "segments", [])
      last_seq = max(Map.get(manifest, "last_seq", 0), last)

      trace =
        Map.merge(manifest, %{"segments" => Enum.uniq(keys ++ [segment]), "last_seq" => last_seq})

      HLC.remember(workspace.id, id, ["trace_manifest"], clock)
      {Run, Repo.update!(change(run, trace_manifest: trace))}
    else
      Repo.rollback(:invalid_trace)
    end
  end

  defp attach_trace(_, _, _, _, _), do: nil

  defp projected_attrs(schema, payload, current, workspace, id) do
    attrs =
      for key <- Map.fetch!(@fields, schema),
          {:ok, value} <- [Map.fetch(payload, Atom.to_string(key))],
          {:ok, cast_value} <- [Ecto.Type.cast(schema.__schema__(:type, key), value)],
          into: %{},
          do: {key, cast_value}

    attrs =
      case Ecto.Type.cast(:utc_datetime, payload["inserted_at"]) do
        {:ok, %DateTime{} = inserted_at} when is_nil(current) ->
          Map.put(attrs, :inserted_at, inserted_at)

        _ ->
          attrs
      end

    project_links(schema, attrs, payload, current, workspace, id)
  end

  defp project_links(Epic, attrs, payload, current, workspace, id) do
    attrs
    |> Map.put(:workspace_id, workspace.id)
    |> local_ref(payload, "source_thread_sync_id", :source_thread_id, Thread, workspace.id)
    |> project_slug(Epic, current, workspace.id, id)
  end

  defp project_links(Thread, attrs, payload, current, workspace, id) do
    attrs =
      attrs
      |> Map.put(:workspace_id, workspace.id)
      |> local_ref(payload, "epic_sync_id", :epic_id, Epic, workspace.id)
      |> local_ref(payload, "source_thread_sync_id", :source_thread_id, Thread, workspace.id)
      |> project_slug(Thread, current, workspace.id, id)

    attrs =
      cond do
        attrs[:thread_type] == "general" or match?(%Thread{thread_type: "general"}, current) ->
          Map.merge(attrs, %{repo_path: "", repo_alias: nil, pinned: true})

        alias_name = attrs[:repo_alias] ->
          Map.put(attrs, :repo_path, Map.get(workspace.repo_bindings, alias_name, ""))

        true ->
          attrs
      end

    if current,
      do: attrs,
      else: Map.put(attrs, :spec_dir, SpecFiles.thread_spec_dir(workspace.id, id))
  end

  defp project_links(schema, attrs, payload, current, workspace, _id) do
    attrs = local_ref(attrs, payload, "thread_sync_id", :thread_id, Thread, workspace.id)

    if is_nil(current) and not is_integer(attrs[:thread_id]), do: Repo.rollback(:missing_thread)

    case schema do
      Run ->
        if current,
          do: attrs,
          else: Map.put(attrs, :repo_path, Repo.get!(Thread, attrs.thread_id).repo_path)

      Verification ->
        local_ref(attrs, payload, "run_sync_id", :run_id, Run, workspace.id)

      Attachments ->
        attrs

      Message ->
        if Map.has_key?(attrs, :metadata) do
          metadata =
            Enum.reduce(@message_links, attrs.metadata || %{}, fn {local, portable, target},
                                                                  metadata ->
              case scoped_by_sync(target, payload[portable], workspace.id) do
                %{id: id} -> Map.put(metadata, local, id)
                _ -> metadata
              end
            end)

          Map.put(attrs, :metadata, metadata)
        else
          attrs
        end
    end
  end

  defp project_slug(attrs, schema, current, workspace_id, id) do
    case attrs do
      %{slug: slug} when is_binary(slug) ->
        case Repo.get_by(schema, workspace_id: workspace_id, slug: slug) do
          nil -> attrs
          %{sync_id: ^id} -> attrs
          _ -> Map.put(attrs, :slug, slug <> "-" <> id)
        end

      _ when is_nil(current) ->
        Map.put(attrs, :slug, id)

      _ ->
        attrs
    end
  end

  defp local_ref(attrs, payload, key, field, schema, workspace_id) do
    case Map.fetch(payload, key) do
      {:ok, ref} ->
        row = scoped_by_sync(schema, ref, workspace_id)
        Map.put(attrs, field, row && row.id)

      :error ->
        attrs
    end
  end

  defp scoped_by_sync(_, nil, _), do: nil

  defp scoped_by_sync(schema, id, workspace_id) when schema in [Thread, Epic] do
    Repo.get_by(schema, sync_id: id, workspace_id: workspace_id)
  end

  defp scoped_by_sync(schema, id, workspace_id) do
    Repo.one(
      from r in schema,
        join: t in Thread,
        on: t.id == r.thread_id,
        where: r.sync_id == ^id and t.workspace_id == ^workspace_id
    )
  end

  defp notify(workspace, updates) do
    Enum.each(updates, fn
      {Message, row} ->
        FactoryHarnessUi.Search.reindex_thread(row.thread_id)
        broadcast_thread(row.thread_id, {:message_updated, row.thread_id, row})

      {Run, row} ->
        broadcast_thread(row.thread_id, {:run_updated, row.thread_id, row})

      {Verification, row} ->
        Threads.broadcast_verification_updated(row)

      {Thread, row} ->
        Threads.broadcast_thread_updated(row)

      {:thread_deleted, id} ->
        Workspaces.broadcast(workspace.id, {:thread_deleted, id})

      {:reaction, thread_id} ->
        reaction_updated(thread_id)

      _ ->
        :ok
    end)

    if updates != [], do: Workspaces.broadcast(workspace.id, {:workspace_updated, workspace.id})
  end

  defp broadcast_thread(thread_id, message) do
    Phoenix.PubSub.broadcast(FactoryHarnessUi.PubSub, Threads.thread_topic(thread_id), message)
  end

  defp reaction_entity(message, actor, emoji), do: Enum.join([message, actor, emoji], "/")

  defp reaction_id(key) do
    <<a::48, _::4, b::12, _::2, c::62, _::binary>> = :crypto.hash(:sha256, key)
    Ecto.UUID.load!(<<a::48, 8::4, b::12, 2::2, c::62>>)
  end
end
