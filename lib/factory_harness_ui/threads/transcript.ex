defmodule FactoryHarnessUi.Threads.Transcript do
  @moduledoc """
  Canonical, read-only Markdown transcript materialized outside repositories at
  `<state_dir>/transcripts/<thread_sync_id>.md`.

  Provides both:
  - A zero-overhead 1-line file pointer for local CLIs (`claude`, `codex`, `agy`, `pi`)
    so they can pull exact earlier quotes, stack traces, or code blocks on demand
  - A bounded ranged reader (`read_range/4`) exposed to tool-capable HTTP models
    via `Toolbox` (`read_thread_transcript`)
  """

  import Ecto.Query, warn: false

  alias FactoryHarnessUi.{ChatAttachments, Repo, RuntimeConfig}
  alias FactoryHarnessUi.Threads.{Message, Thread}

  @transcript_kinds ~w(chat decision result pr error)
  @default_max_range_messages 40
  @default_max_range_bytes 16_000

  @doc "Directory where canonical read-only thread transcripts are materialized."
  def transcripts_dir(opts \\ []) do
    base = Keyword.get(opts, :state_dir) || RuntimeConfig.default_state_dir()
    Path.join(base, "transcripts")
  end

  @doc "Absolute path to `thread`'s materialized Markdown transcript."
  def transcript_path(%Thread{} = thread, opts \\ []) do
    token =
      if is_binary(thread.sync_id) and thread.sync_id != "",
        do: thread.sync_id,
        else: "thread-#{thread.id}"

    safe = String.replace(token, ~r/[^a-zA-Z0-9_-]/, "_")
    # Each running CLI owns its snapshot. A parallel branch may finish and
    # refresh the main transcript before this CLI reads the file.
    suffix = if opts[:trigger_message_id], do: "-#{Ecto.UUID.generate()}", else: ""
    Path.join(transcripts_dir(opts), "#{safe}#{suffix}.md")
  end

  @doc """
  Materializes (or refreshes) the canonical Markdown transcript for `thread`
  and returns `{:ok, %{path, message_count, first_id, last_id}}`.
  """
  @spec sync(Thread.t(), keyword()) ::
          {:ok,
           %{
             path: String.t(),
             message_count: non_neg_integer(),
             first_id: integer() | nil,
             last_id: integer() | nil
           }}
  def sync(%Thread{} = thread, opts \\ []) do
    messages = transcript_query(thread.id, opts) |> Repo.all()
    attachments_by_msg = ChatAttachments.grouped_by_message(thread.id)
    path = transcript_path(thread, opts)

    File.mkdir_p!(Path.dirname(path))

    header =
      """
      # Transcript — ##{thread.slug} (#{thread.title})

      - Thread type: #{thread.thread_type}
      - Messages: #{length(messages)}
      - Read-only canonical log (all non-deleted turns, with speaker attribution)
      """
      |> String.trim()

    body =
      case messages do
        [] ->
          "_No messages yet._"

        list ->
          Enum.map_join(list, "\n\n", &format_message(&1, attachments_by_msg))
      end

    RuntimeConfig.atomic_write_private!(path, header <> "\n\n---\n\n" <> body <> "\n")

    {:ok,
     %{
       path: path,
       message_count: length(messages),
       first_id: List.first(messages) && List.first(messages).id,
       last_id: List.last(messages) && List.last(messages).id
     }}
  end

  @doc "One-line prompt pointer to the canonical transcript file."
  @spec pointer_line(map()) :: String.t()
  def pointer_line(%{path: path, message_count: 0}) do
    "Canonical thread transcript path (currently empty): #{path}"
  end

  def pointer_line(%{path: path, message_count: count, first_id: first, last_id: last}) do
    "Full verbatim thread transcript (#{count} messages, msg##{first}–msg##{last}) is available read-only at `#{path}` (or via `read_thread_transcript`) if you need exact earlier quotes, stack traces, or code blocks."
  end

  @doc """
  Reads a bounded range of transcript messages (`from_id..to_id`) for
  tool-capable models via `Toolbox.execute_read_tool("read_thread_transcript", ...)`.
  """
  @spec read_range(Thread.t(), integer() | nil, integer() | nil, keyword()) ::
          {:ok, map()}
  def read_range(%Thread{} = thread, from_id \\ nil, to_id \\ nil, opts \\ []) do
    max_msgs = Keyword.get(opts, :limit, @default_max_range_messages)
    max_bytes = Keyword.get(opts, :max_bytes, @default_max_range_bytes)

    query = transcript_query(thread.id, opts)

    query =
      if is_integer(from_id) and from_id > 0,
        do: where(query, [m], m.id >= ^from_id),
        else: query

    query =
      if is_integer(to_id) and to_id > 0,
        do: where(query, [m], m.id <= ^to_id),
        else: query

    all_matching = Repo.all(query)
    total = length(all_matching)

    slice =
      if is_nil(from_id) and is_nil(to_id) do
        Enum.take(all_matching, -max_msgs)
      else
        Enum.take(all_matching, max_msgs)
      end

    attachments_by_msg = ChatAttachments.grouped_by_message(thread.id)

    rendered =
      slice
      |> Enum.map_join("\n\n", &format_message(&1, attachments_by_msg))
      |> truncate_bytes(max_bytes)

    {:ok,
     %{
       thread_slug: thread.slug,
       returned_count: length(slice),
       total_matching: total,
       first_id: List.first(slice) && List.first(slice).id,
       last_id: List.last(slice) && List.last(slice).id,
       transcript: rendered
     }}
  end

  # --- Helpers ---

  defp transcript_query(thread_id, opts) do
    query =
      from m in Message,
        where: m.thread_id == ^thread_id and is_nil(m.deleted_at) and m.kind in @transcript_kinds,
        order_by: [asc: m.local_seq, asc: m.id]

    case opts[:trigger_message_id] do
      id when is_integer(id) -> where(query, [m], m.id <= ^id)
      _ -> query
    end
  end

  defp format_message(%Message{} = msg, attachments_by_msg) do
    ts =
      case msg.inserted_at do
        %DateTime{} = dt -> dt |> DateTime.truncate(:second) |> DateTime.to_iso8601()
        _ -> ""
      end

    scope_note =
      case get_in(msg.metadata || %{}, ["reply_to_message_id"]) do
        pid when is_integer(pid) -> " (side-thread on msg##{pid})"
        _ -> ""
      end

    att_lines =
      attachments_by_msg
      |> Map.get(msg.id, [])
      |> Enum.map(fn att ->
        if is_binary(att.vision_summary) and att.vision_summary != "",
          do: "\n[Attachment #{att.filename} — Vision: #{att.vision_summary}]",
          else: "\n[Attachment #{att.filename}]"
      end)
      |> Enum.join("")

    "### [msg##{msg.id}] [#{msg.author || msg.role}] (#{msg.role}#{scope_note}) · #{ts}\n#{String.trim(msg.body || "")}#{att_lines}"
  end

  defp truncate_bytes(text, max_bytes) when byte_size(text) <= max_bytes, do: text

  defp truncate_bytes(text, max_bytes) do
    String.byte_slice(text, 0, max_bytes) <> "\n… [truncated]"
  end
end
