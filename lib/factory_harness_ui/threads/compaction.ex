defmodule FactoryHarnessUi.Threads.Compaction do
  @moduledoc """
  Rolling conversation compaction and lightweight RAG context assembly over
  immutable thread history.

  Maintains a per-thread rolling summary (`thread_compactions`) while keeping
  every raw message intact for scrolling, sync, and FTS5/BGE retrieval.
  """

  use Ecto.Schema

  import Ecto.Changeset
  import Ecto.Query, warn: false

  alias FactoryHarnessUi.{ChatAttachments, Repo, Search, Threads, UtilityModel, Workspaces}
  alias FactoryHarnessUi.Threads.{Message, Thread}

  @default_recent_window 12
  @default_compaction_threshold_messages 24
  @default_compaction_threshold_tokens 12_000

  schema "thread_compactions" do
    field :summary_markdown, :string, default: ""
    field :compacted_through_message_id, :integer, default: 0
    field :compacted_message_count, :integer, default: 0
    field :token_estimate, :integer, default: 0
    field :stale, :boolean, default: false
    field :model_used, :string

    belongs_to :thread, Thread

    timestamps(type: :utc_datetime)
  end

  def changeset(compaction, attrs) do
    compaction
    |> cast(attrs, [
      :thread_id,
      :summary_markdown,
      :compacted_through_message_id,
      :compacted_message_count,
      :token_estimate,
      :stale,
      :model_used
    ])
    |> validate_required([:thread_id])
    |> unique_constraint(:thread_id)
  end

  def get_for_thread(thread_id) when is_integer(thread_id) do
    Repo.get_by(__MODULE__, thread_id: thread_id)
  end

  def get_for_thread(_), do: nil

  @doc "Marks an existing compaction stale if an edited/deleted message lies inside its compacted window."
  def mark_stale_if_affected(thread_id, message_id)
      when is_integer(thread_id) and is_integer(message_id) do
    case get_for_thread(thread_id) do
      %__MODULE__{compacted_through_message_id: cutoff} = comp ->
        # A late sync insert can be older than its local SQLite id suggests.
        if message_id <= cutoff or before_cutoff?(message_id, cutoff) do
          comp |> changeset(%{stale: true}) |> Repo.update()
        else
          {:ok, :unchanged}
        end

      _ ->
        {:ok, :unchanged}
    end
  end

  def mark_stale_if_affected(_, _), do: {:ok, :unchanged}

  defp before_cutoff?(id, cutoff) do
    Repo.exists?(
      from m in Message,
        join: last in Message,
        on: last.id == ^cutoff,
        where: m.id == ^id and m.inserted_at < last.inserted_at
    )
  end

  @doc "Checks whether a thread's uncompacted message backlog should be compacted."
  def needs_compaction?(thread_id, opts \\ []) when is_integer(thread_id) do
    threshold_msgs =
      Keyword.get(opts, :threshold_messages, @default_compaction_threshold_messages)

    threshold_tokens = Keyword.get(opts, :threshold_tokens, @default_compaction_threshold_tokens)
    comp = get_for_thread(thread_id)
    cutoff = if comp, do: comp.compacted_through_message_id, else: 0

    uncompacted =
      active_chat_messages(thread_id)
      |> Enum.filter(&(&1.id > cutoff))

    tokens = estimate_tokens(uncompacted)

    (comp != nil and comp.stale == true) or length(uncompacted) >= threshold_msgs or
      tokens >= threshold_tokens
  end

  @doc """
  Compacts older messages in `thread` (keeping the newest `recent_window` verbatim)
  into a rolling Markdown summary. Falls back cleanly to a deterministic summary
  when offline or when the LLM call fails.
  """
  def compact(%Thread{} = thread, opts \\ []) do
    recent_window = Keyword.get(opts, :recent_window, @default_recent_window)
    previous = get_for_thread(thread.id)
    messages = active_chat_messages(thread.id)

    if length(messages) <= recent_window do
      {:ok, :below_threshold}
    else
      to_compact = Enum.slice(messages, 0, length(messages) - recent_window)
      last_msg = List.last(to_compact)
      attachments_by_msg = ChatAttachments.grouped_by_message(thread.id)

      {summary, pending} =
        case previous do
          %{stale: false, compacted_message_count: count, compacted_through_message_id: cutoff}
          when count <= length(to_compact) ->
            if Enum.at(to_compact, count - 1).id == cutoff do
              {previous.summary_markdown, Enum.drop(to_compact, count)}
            else
              {"", to_compact}
            end

          _ ->
            {"", to_compact}
        end

      transcript =
        Enum.map_join(pending, "\n\n", fn msg ->
          att_notes =
            attachments_by_msg
            |> Map.get(msg.id, [])
            |> Enum.map(fn att ->
              if is_binary(att.vision_summary) and att.vision_summary != "",
                do: "[Attachment #{att.filename}: #{att.vision_summary}]",
                else: "[Attachment #{att.filename}]"
            end)
            |> Enum.join(" ")

          model_tag =
            case msg.metadata do
              %{"summoned_alias" => al} when is_binary(al) -> " (@#{al} opinion)"
              _ -> ""
            end

          "### #{msg.author}#{model_tag} [msg##{msg.id}]\n#{String.trim(msg.body)}\n#{att_notes}"
          |> String.trim()
        end)

      workspace = Keyword.get(opts, :workspace) || Workspaces.get_workspace(thread.workspace_id)

      model =
        Keyword.get(opts, :model) || thread.conversation_model ||
          Workspaces.effective_conversation_model(workspace)

      call_opts =
        opts
        |> Keyword.put(:model, model)
        |> Keyword.put_new(:reasoning, thread.conversation_reasoning)
        |> Keyword.put_new(:max_tokens, 900)

      {summary, used_model} =
        roll_summary(
          thread,
          workspace,
          transcript,
          summary,
          previous && previous.model_used,
          call_opts,
          to_compact
        )

      attrs = %{
        thread_id: thread.id,
        summary_markdown: summary,
        compacted_through_message_id: last_msg.id,
        compacted_message_count: length(to_compact),
        token_estimate: div(byte_size(summary), 4),
        stale: false,
        model_used: used_model
      }

      # Model work runs outside the write transaction. Discard it if a comment
      # was changed or a competing compaction committed while it was running.
      result =
        Repo.transact(
          fn ->
            if get_for_thread(thread.id) == previous and
                 Enum.take(active_chat_messages(thread.id), length(to_compact)) == to_compact do
              (previous || %__MODULE__{}) |> changeset(attrs) |> Repo.insert_or_update()
            else
              {:error, :history_changed}
            end
          end,
          mode: :immediate
        )

      if match?({:ok, _}, result), do: Threads.broadcast_thread_updated(thread)
      result
    end
  end

  defp roll_summary(_, _, "", summary, used_model, _, _), do: {summary, used_model}

  defp roll_summary(thread, workspace, transcript, summary, _, opts, messages) do
    {chunk, rest} = String.split_at(transcript, 28_000)

    prompt =
      "Thread: ##{thread.slug} (#{thread.title})\n\nPrevious summary:\n#{summary}\n\nAdditional history:\n#{chunk}"

    case UtilityModel.complete(workspace, compaction_system_prompt(), prompt, opts) do
      {:ok, %{content: content, model: model}} ->
        roll_summary(thread, workspace, rest, content, model, opts, messages)

      {:error, _} ->
        {deterministic_summary(thread, messages), "deterministic"}
    end
  end

  @doc """
  Assembles 3-layer context for a Conversation or `@model` turn:
  1. Compacted rolling summary (`summary_markdown`)
  2. Lightweight RAG recall over older compacted messages + `#referenced` threads
  3. Verbatim recent messages window (including attachments & `@model` opinions)
  """
  def assemble_context(%Thread{} = thread, prompt, directives \\ %{}, opts \\ [])
      when is_binary(prompt) do
    recent_window = Keyword.get(opts, :recent_window, @default_recent_window)
    comp = get_for_thread(thread.id)
    messages = active_chat_messages(thread.id)
    attachments_by_msg = ChatAttachments.grouped_by_message(thread.id)

    recent_messages = Enum.take(messages, -recent_window)
    recent_ids = MapSet.new(Enum.map(recent_messages, & &1.id))

    older_messages = Enum.reject(messages, &MapSet.member?(recent_ids, &1.id))

    recalled_older =
      if Keyword.get(opts, :include_rag, true),
        do: recall_older_messages(thread, older_messages, prompt, opts),
        else: []

    referenced_threads = recall_referenced_threads(Map.get(directives, :thread_mentions, []))

    %{
      compaction: comp,
      summary_markdown:
        case comp do
          %{stale: true} -> deterministic_summary(thread, older_messages)
          %{summary_markdown: md} -> md
          nil -> nil
        end,
      recalled_messages: recalled_older,
      referenced_threads: referenced_threads,
      recent_messages:
        Enum.map(recent_messages, fn msg ->
          %{
            id: msg.id,
            role: msg.role,
            author: msg.author,
            body: msg.body,
            metadata: msg.metadata || %{},
            attachments: Map.get(attachments_by_msg, msg.id, [])
          }
        end)
    }
  end

  defp active_chat_messages(thread_id) do
    Message
    |> where([m], m.thread_id == ^thread_id and is_nil(m.deleted_at) and m.kind == "chat")
    |> order_by([m], asc: m.inserted_at, asc: m.id)
    |> Repo.all()
  end

  defp estimate_tokens(messages) do
    messages
    |> Enum.reduce(0, fn m, acc -> acc + div(byte_size(m.body || ""), 4) + 12 end)
  end

  defp recall_older_messages(_thread, [], _prompt, _opts), do: []

  defp recall_older_messages(%Thread{} = thread, older_messages, prompt, opts) do
    limit = Keyword.get(opts, :rag_limit, 4)
    tokens = query_tokens(prompt)

    # Combine lightweight lexical TF scoring over older compacted messages with workspace FTS5 hits
    scored =
      older_messages
      |> Enum.map(fn msg ->
        haystack = String.downcase(msg.body || "")
        hits = Enum.count(tokens, &String.contains?(haystack, &1))
        {hits, msg}
      end)
      |> Enum.filter(fn {hits, _} -> hits > 0 end)
      |> Enum.sort_by(fn {hits, msg} -> {-hits, -msg.id} end)
      |> Enum.take(limit)
      |> Enum.map(fn {_hits, msg} ->
        %{
          source: "thread:##{thread.slug}#msg-#{msg.id}",
          message_id: msg.id,
          author: msg.author,
          excerpt: String.slice(String.trim(msg.body || ""), 0, 360)
        }
      end)

    if scored != [] do
      scored
    else
      case Search.query(thread.workspace_id, prompt, "threads") do
        {:ok, %{results: results}} ->
          results
          |> Enum.filter(fn r ->
            r.thread_id == thread.id and Enum.any?(older_messages, &(&1.id == r.message_id))
          end)
          |> Enum.take(limit)
          |> Enum.map(fn r ->
            %{
              source: "search:##{thread.slug}",
              message_id: r.message_id,
              author: "Search",
              excerpt:
                Enum.find(older_messages, &(&1.id == r.message_id)).body |> String.slice(0, 360)
            }
          end)

        _ ->
          []
      end
    end
  end

  defp recall_referenced_threads(mentions) when is_list(mentions) do
    Enum.flat_map(mentions, fn ref ->
      tid = ref[:thread_id] || ref["thread_id"]

      case Threads.get_thread(tid) do
        %Thread{} = ref_thread ->
          summary =
            case get_for_thread(ref_thread.id) do
              %__MODULE__{stale: false, summary_markdown: md} when is_binary(md) and md != "" ->
                md

              _ ->
                ref_thread.id
                |> active_chat_messages()
                |> Enum.take(-4)
                |> Enum.map_join("\n", fn m ->
                  "- #{m.author}: #{String.slice(String.trim(m.body || ""), 0, 220)}"
                end)
            end

          [
            %{
              thread_id: ref_thread.id,
              slug: ref_thread.slug,
              title: ref_thread.title,
              summary: summary
            }
          ]

        _ ->
          []
      end
    end)
  end

  defp recall_referenced_threads(_), do: []

  defp query_tokens(prompt) do
    prompt
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9_-]+/, " ")
    |> String.split(" ", trim: true)
    |> Enum.filter(&(String.length(&1) >= 3))
    |> Enum.uniq()
  end

  defp compaction_system_prompt do
    """
    Merge the previous summary and additional history into a single updated summary.
    Summarize the earlier turns of this software engineering chat thread into concise, structured Markdown.
    Preserve:
    - Concrete architectural decisions, requirements, and open questions
    - Exact file paths, module names, PR/issue numbers, and `#channel` / `@repo` references
    - Key takeaways from any one-off `@model` second opinions and attached screenshots
    Keep it under 350 words.
    """
    |> String.trim()
  end

  defp deterministic_summary(%Thread{} = thread, messages) do
    bullets =
      messages
      |> Enum.take(-8)
      |> Enum.map_join("\n", fn m ->
        "- **#{m.author}**: #{String.slice(String.trim(m.body || ""), 0, 180)}"
      end)

    "## Compacted context for ##{thread.slug} (#{length(messages)} earlier messages)\n\n#{bullets}"
  end
end
