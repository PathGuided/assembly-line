defmodule FactoryHarnessUi.Runtime.ThreadContext do
  @moduledoc """
  Shared hybrid context packaging for both stateful local CLI harnesses
  (`claude`, `codex`, `agy`, `pi`) and stateless HTTP API models.

  Implements:
  - **Warm CLI delta push:** When a local `ModelThreadSession` exists with an
    `external_session_id` and `last_seen_local_seq`, injects only messages with
    `local_seq > last_seen_local_seq` (preserving provider KV caches inside the
    resumed session while keeping the model 100% up-to-date on teammates and
    other models).
  - **Cold CLI start:** Packages workspace `initiatives.md`, thread
    `summary.md`/`todo.md`/`notes.md`, rolling compacted summary, recent
    verbatim window, side-thread context (when applicable), and the canonical
    read-only transcript pointer.
  - **Prefix-anchored HTTP windows:** Anchors each `(thread, scope, model)` to a
    stable `prefix_anchor_msg_id` so follow-up turns append monotonically rather
    than sliding the window on every turn.
  - **Full speaker attribution everywhere:** Attributes every human turn
    (`[Alice]`, `[Bob]`) and every model turn (`[@claude · Claude Code]`).
  """

  import Ecto.Query, warn: false

  alias FactoryHarnessUi.{
    ChatAttachments,
    Repo,
    ThreadKnowledge,
    WorkspaceDocs,
    Workspaces
  }

  alias FactoryHarnessUi.Threads.{
    Compaction,
    Message,
    ModelThreadSession,
    Thread,
    Transcript
  }

  @default_http_anchor_max_messages 48
  @default_cold_recent_window 14
  @chat_kinds ~w(chat decision result pr)

  @doc """
  Builds context for a local CLI harness (`claude`, `codex`, `agy`, `pi`).

  Returns:
  - `{:resume, external_session_id, delta_prompt, meta}` when a warm local session exists
  - `{:fresh, cold_prompt, meta}` on first summon, session reset, or fallback
  """
  @spec build_for_cli(Thread.t(), String.t(), String.t(), keyword()) ::
          {:resume, String.t(), String.t(), map()} | {:fresh, String.t(), map()}
  def build_for_cli(%Thread{} = thread, model_key, prompt, opts \\ [])
      when is_binary(model_key) and is_binary(prompt) do
    scope_parent_id = Keyword.get(opts, :scope_parent_id)
    trigger_msg_id = Keyword.get(opts, :trigger_message_id)
    sender_name = Keyword.get(opts, :sender_name) || "User"
    snapshot_max_seq = current_max_local_seq(thread.id, trigger_msg_id)
    snapshot_max_msg_id = current_max_message_id(thread.id, trigger_msg_id)

    session =
      ModelThreadSession.begin_turn(thread.id, scope_parent_id, model_key, snapshot_max_seq)

    {:ok, transcript_info} = Transcript.sync(thread, opts)
    pointer = Transcript.pointer_line(transcript_info)

    base_meta = %{
      transcript: transcript_info,
      pointer: pointer,
      scope_parent_id: scope_parent_id,
      snapshot_max_seq: snapshot_max_seq,
      snapshot_max_msg_id: snapshot_max_msg_id,
      turn_token: session.turn_token
    }

    case if(opts[:force_fresh], do: nil, else: session) do
      %ModelThreadSession{
        external_session_id: sid,
        last_seen_local_seq: seen_seq
      }
      when is_binary(sid) and sid != "" and is_integer(seen_seq) and seen_seq > 0 ->
        delta_msgs =
          unseen_messages(thread.id, seen_seq, trigger_msg_id, scope_parent_id)
          |> Enum.reject(&(&1.id in session.pending_reply_ids))

        attachments = ChatAttachments.grouped_by_message(thread.id)

        delta_prompt =
          format_warm_delta_prompt(
            thread,
            scope_parent_id,
            delta_msgs,
            attachments,
            sender_name,
            prompt <> attachment_text(Map.get(attachments, trigger_msg_id, [])),
            pointer
          )

        {:resume, sid, delta_prompt, Map.put(base_meta, :delta_count, length(delta_msgs))}

      _ ->
        cold_start(thread, prompt, opts, base_meta)
    end
  end

  # Reuse the same reservation and transcript if the CLI rejects a stale session.
  def cold_start(thread, prompt, opts, meta) do
    workspace = Keyword.get(opts, :workspace) || Workspaces.get_workspace!(thread.workspace_id)

    cold_prompt =
      format_cold_cli_prompt(
        workspace,
        thread,
        meta.scope_parent_id,
        opts[:trigger_message_id],
        opts[:sender_name] || "User",
        opts[:summoned_alias],
        prompt,
        meta.pointer
      )

    {:fresh, cold_prompt, Map.put(meta, :delta_count, 0)}
  end

  @doc """
  Builds prefix-anchored, speaker-attributed chat messages for a stateless HTTP
  API model, returning `{:messages, llm_messages, meta}`.
  """
  @spec build_for_http(Thread.t(), String.t(), String.t(), String.t(), map(), keyword()) ::
          {:messages, [map()], map()}
  def build_for_http(%Thread{} = thread, model_key, system_prompt, prompt, context, opts \\ []) do
    scope_parent_id = Keyword.get(opts, :scope_parent_id)
    trigger_msg_id = Keyword.get(opts, :trigger_message_id)
    sender_name = Keyword.get(opts, :sender_name) || "User"
    max_anchored = Keyword.get(opts, :max_anchored_messages, @default_http_anchor_max_messages)

    snapshot_max_seq = current_max_local_seq(thread.id, trigger_msg_id)

    session =
      ModelThreadSession.begin_turn(thread.id, scope_parent_id, model_key, snapshot_max_seq)

    pointer =
      "Full verbatim thread transcript is available via read_thread_transcript for exact earlier quotes."

    compaction_cutoff =
      (context.compaction && context.compaction.compacted_through_message_id) || 0

    attachments_by_msg = ChatAttachments.grouped_by_message(thread.id)

    {history_messages, anchor_msg_id} =
      select_anchored_http_history(
        thread.id,
        scope_parent_id,
        session,
        compaction_cutoff,
        context.recent_messages,
        max_anchored,
        trigger_msg_id
      )

    side_thread_note =
      if is_integer(scope_parent_id) do
        main_delta =
          recent_main_channel_brief(thread.id, 6, trigger_msg_id)

        if main_delta != "" do
          "\n\n## Main Channel Context (brief)\n" <> main_delta
        else
          ""
        end
      else
        ""
      end

    full_system =
      [
        system_prompt,
        "## Canonical Thread Transcript\n" <> pointer,
        side_thread_note
      ]
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.join("\n\n")

    formatted_history =
      Enum.map(history_messages, fn msg ->
        role = if msg.role == "user", do: "user", else: "assistant"
        atts = Map.get(attachments_by_msg, msg.id, [])
        content = format_attributed_body(msg, atts)
        %{"role" => role, "content" => content}
      end)

    trimmed_prompt = String.trim(prompt)

    already_last? =
      case List.last(history_messages) do
        %Message{id: ^trigger_msg_id} when is_integer(trigger_msg_id) ->
          true

        %Message{role: "user", body: body} ->
          String.trim(body || "") == trimmed_prompt

        %{role: "user", body: body} ->
          String.trim(body || "") == trimmed_prompt

        _ ->
          false
      end

    tail =
      if already_last? do
        []
      else
        [%{"role" => "user", "content" => "[#{sender_name}] #{trimmed_prompt}"}]
      end

    llm_messages = [%{"role" => "system", "content" => full_system} | formatted_history] ++ tail

    meta = %{
      turn_token: session.turn_token,
      scope_parent_id: scope_parent_id,
      prefix_anchor_msg_id: anchor_msg_id,
      snapshot_max_seq: snapshot_max_seq,
      snapshot_max_msg_id: current_max_message_id(thread.id, trigger_msg_id)
    }

    {:messages, llm_messages, meta}
  end

  @doc """
  Persists the updated `ModelThreadSession` cursor after a model turn succeeds.
  """
  @spec record_turn(Thread.t(), integer() | nil, String.t(), String.t(), map(), Message.t() | nil) ::
          {:ok, ModelThreadSession.t()} | {:error, term()}
  def record_turn(%Thread{} = thread, scope_parent_id, model_key, harness, meta, reply_msg) do
    # A reply may land after unrelated messages. Only advance through the
    # input snapshot, and skip the model's own replies separately next time.
    attrs = %{
      harness: harness,
      last_seen_local_seq: meta.snapshot_max_seq,
      last_seen_message_id: if(reply_msg, do: reply_msg.id, else: meta.snapshot_max_msg_id),
      last_used_at: DateTime.utc_now() |> DateTime.truncate(:second),
      external_session_id: meta[:external_session_id],
      prefix_anchor_msg_id: meta[:prefix_anchor_msg_id]
    }

    ModelThreadSession.finish_turn(
      thread.id,
      scope_parent_id,
      model_key,
      meta.turn_token,
      meta.snapshot_max_msg_id,
      attrs
    )
  end

  @doc "Formats one message body with explicit `[Author]` speaker attribution."
  def format_attributed_body(msg, attachments \\ []) do
    author =
      case msg.author do
        a when is_binary(a) and a != "" -> a
        _ -> if(msg.role == "user", do: "User", else: "Assistant")
      end

    "[#{author}] " <> String.trim(msg.body || "") <> attachment_text(attachments)
  end

  defp attachment_text(attachments) do
    attachments
    |> Enum.map(fn att ->
      if is_binary(att.vision_summary) and att.vision_summary != "",
        do: "\n[Attachment #{att.filename} — Vision summary: #{att.vision_summary}]",
        else: "\n[Attachment #{att.filename}]"
    end)
    |> Enum.join("")
  end

  # --- Internal Helpers ---

  defp select_anchored_http_history(
         thread_id,
         scope_parent_id,
         session,
         compaction_cutoff,
         fallback_recent,
         max_anchored,
         trigger_msg_id
       ) do
    all_scope_msgs = list_scope_messages(thread_id, scope_parent_id, trigger_msg_id)

    cond do
      all_scope_msgs == [] and is_nil(trigger_msg_id) and is_nil(scope_parent_id) ->
        {fallback_recent, nil}

      all_scope_msgs == [] ->
        {[], nil}

      is_integer(scope_parent_id) ->
        # Side threads are compact and self-contained: anchor at parent message
        window = Enum.take(all_scope_msgs, -max_anchored)
        anchor = List.first(window) && List.first(window).id
        {window, anchor}

      true ->
        existing_anchor = session && session.prefix_anchor_msg_id

        anchored =
          if is_integer(existing_anchor) and existing_anchor > compaction_cutoff do
            Enum.filter(all_scope_msgs, &(&1.id >= existing_anchor))
          else
            []
          end

        window =
          cond do
            anchored != [] and length(anchored) <= max_anchored ->
              anchored

            compaction_cutoff > 0 ->
              after_cutoff = Enum.filter(all_scope_msgs, &(&1.id > compaction_cutoff))

              if after_cutoff != [],
                do: Enum.take(after_cutoff, -max_anchored),
                else: Enum.take(all_scope_msgs, -12)

            true ->
              Enum.take(all_scope_msgs, -12)
          end

        new_anchor = List.first(window) && List.first(window).id
        {window, new_anchor}
    end
  end

  defp list_scope_messages(thread_id, nil, trigger_msg_id) do
    base =
      from m in Message,
        where: m.thread_id == ^thread_id and is_nil(m.deleted_at) and m.kind == "chat",
        order_by: [asc: m.local_seq, asc: m.id]

    all = Repo.all(base)

    all
    |> Enum.filter(fn m ->
      parent_id = get_in(m.metadata || %{}, ["reply_to_message_id"])
      broadcast? = get_in(m.metadata || %{}, ["also_send_to_channel"]) == true
      is_nil(parent_id) or broadcast?
    end)
    |> up_to_snapshot(trigger_msg_id)
  end

  defp list_scope_messages(thread_id, scope_parent_id, trigger_msg_id)
       when is_integer(scope_parent_id) do
    base =
      from m in Message,
        where: m.thread_id == ^thread_id and is_nil(m.deleted_at) and m.kind in @chat_kinds,
        order_by: [asc: m.local_seq, asc: m.id]

    Repo.all(base)
    |> Enum.filter(fn m ->
      m.id == scope_parent_id or
        get_in(m.metadata || %{}, ["reply_to_message_id"]) == scope_parent_id
    end)
    |> up_to_snapshot(trigger_msg_id)
  end

  defp unseen_messages(thread_id, seen_seq, trigger_msg_id, scope_parent_id) do
    query =
      from m in Message,
        where:
          m.thread_id == ^thread_id and is_nil(m.deleted_at) and m.kind in @chat_kinds and
            coalesce(m.local_seq, m.id) > ^seen_seq,
        order_by: [asc: coalesce(m.local_seq, m.id), asc: m.id]

    Repo.all(query)
    |> up_to_snapshot(trigger_msg_id)
    |> Enum.reject(fn m -> is_integer(trigger_msg_id) and m.id == trigger_msg_id end)
    |> Enum.filter(fn m ->
      parent_id = get_in(m.metadata || %{}, ["reply_to_message_id"])

      case scope_parent_id do
        nil -> is_nil(parent_id) or get_in(m.metadata || %{}, ["also_send_to_channel"]) == true
        pid -> is_nil(parent_id) or parent_id == pid or m.id == pid
      end
    end)
  end

  defp up_to_snapshot(messages, nil), do: messages

  defp up_to_snapshot(messages, trigger_msg_id) when is_integer(trigger_msg_id) do
    cutoff_seq = fetch_local_seq(trigger_msg_id)

    if is_integer(cutoff_seq) do
      Enum.filter(messages, fn m -> (m.local_seq || m.id) <= cutoff_seq end)
    else
      messages
    end
  end

  defp format_warm_delta_prompt(
         thread,
         scope_parent_id,
         delta_msgs,
         attachments,
         sender_name,
         prompt,
         pointer
       ) do
    scope_label =
      if is_integer(scope_parent_id),
        do: "##{thread.slug} (side thread on msg##{scope_parent_id})",
        else: "##{thread.slug}"

    delta_block =
      case delta_msgs do
        [] ->
          ""

        list ->
          lines =
            Enum.map_join(list, "\n", fn msg ->
              atts = Map.get(attachments, msg.id, [])
              parent = get_in(msg.metadata || %{}, ["reply_to_message_id"])

              tag =
                if is_integer(parent) and is_nil(scope_parent_id), do: " (side thread)", else: ""

              "- [msg##{msg.id}#{tag}] " <> format_attributed_body(msg, atts)
            end)

          "[Thread updates since your last turn in #{scope_label}]\n#{lines}"
      end

    [
      delta_block,
      "[Reference] #{pointer}",
      "[New message from #{sender_name} in #{scope_label}]\n#{String.trim(prompt)}"
    ]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n\n")
  end

  defp format_cold_cli_prompt(
         workspace,
         thread,
         scope_parent_id,
         trigger_msg_id,
         sender_name,
         summoned_alias,
         prompt,
         pointer
       ) do
    intro =
      if is_binary(summoned_alias) and summoned_alias != "" do
        "You were summoned via @#{summoned_alias} in channel ##{thread.slug} (#{thread.title}) in workspace \"#{workspace.name}\". Give a direct, independent, concrete answer. You are in read-only chat inspection mode: inspect files/transcripts as needed, do NOT modify repository files."
      else
        "You are replying in channel ##{thread.slug} (#{thread.title}) in workspace \"#{workspace.name}\". You are in read-only chat inspection mode: inspect files/transcripts as needed, do NOT modify repository files."
      end

    initiatives =
      case WorkspaceDocs.read_initiatives(workspace) do
        text when is_binary(text) and text != "" ->
          "## Workspace Initiatives (initiatives.md)\n" <>
            String.slice(String.trim(text), 0, 1_500)

        _ ->
          ""
      end

    knowledge =
      if thread.thread_type != "general" do
        docs = ThreadKnowledge.read_docs(thread)

        parts =
          [
            if(docs.summary,
              do: "### summary.md\n" <> String.slice(String.trim(docs.summary), 0, 1_200)
            ),
            if(docs.todo, do: "### todo.md\n" <> String.slice(String.trim(docs.todo), 0, 1_000)),
            if(docs.notes,
              do: "### notes.md\n" <> String.slice(String.trim(docs.notes), 0, 1_200)
            )
          ]
          |> Enum.reject(&is_nil/1)

        if parts != [], do: "## Thread Knowledge\n\n" <> Enum.join(parts, "\n\n"), else: ""
      else
        ""
      end

    compacted =
      case Compaction.get_for_thread(thread.id) do
        %{stale: false, summary_markdown: md} when is_binary(md) and md != "" ->
          "## Compacted Earlier History\n" <> String.slice(md, 0, 2_500)

        _ ->
          ""
      end

    attachments = ChatAttachments.grouped_by_message(thread.id)

    recent_msgs =
      list_scope_messages(thread.id, scope_parent_id, trigger_msg_id)
      |> Enum.reject(fn m -> is_integer(trigger_msg_id) and m.id == trigger_msg_id end)
      |> Enum.take(-@default_cold_recent_window)

    history_block =
      case recent_msgs do
        [] ->
          ""

        list ->
          heading =
            if is_integer(scope_parent_id),
              do: "## Side Thread History (parent msg##{scope_parent_id})",
              else: "## Recent Conversation"

          lines =
            Enum.map_join(list, "\n", fn m ->
              "- [msg##{m.id}] " <> format_attributed_body(m, Map.get(attachments, m.id, []))
            end)

          heading <> "\n" <> lines
      end

    main_brief =
      if is_integer(scope_parent_id) do
        brief = recent_main_channel_brief(thread.id, 6, trigger_msg_id)
        if brief != "", do: "## Main Channel Context (brief)\n" <> brief, else: ""
      else
        ""
      end

    [
      intro,
      initiatives,
      knowledge,
      compacted,
      main_brief,
      history_block,
      "## Canonical Thread Transcript\n" <> pointer,
      "## New Message from #{sender_name}\n#{String.trim(prompt)}" <>
        attachment_text(Map.get(attachments, trigger_msg_id, []))
    ]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n\n")
  end

  defp recent_main_channel_brief(thread_id, limit, trigger_msg_id) do
    list_scope_messages(thread_id, nil, trigger_msg_id)
    |> Enum.take(-limit)
    |> Enum.map_join("\n", fn m ->
      "- [msg##{m.id}] [#{m.author || m.role}] #{String.slice(String.trim(m.body || ""), 0, 200)}"
    end)
  end

  defp current_max_local_seq(thread_id, trigger_msg_id) do
    case fetch_local_seq(trigger_msg_id) do
      seq when is_integer(seq) and seq > 0 ->
        seq

      _ ->
        Repo.one(
          from m in Message,
            where: m.thread_id == ^thread_id,
            select: coalesce(max(coalesce(m.local_seq, m.id)), 0)
        ) || 0
    end
  end

  defp current_max_message_id(thread_id, trigger_msg_id) do
    if is_integer(trigger_msg_id) do
      trigger_msg_id
    else
      Repo.one(
        from m in Message,
          where: m.thread_id == ^thread_id,
          select: max(m.id)
      )
    end
  end

  defp fetch_local_seq(nil), do: nil

  defp fetch_local_seq(msg_id) when is_integer(msg_id) do
    Repo.one(
      from m in Message,
        where: m.id == ^msg_id,
        select: coalesce(m.local_seq, m.id)
    )
  end
end
