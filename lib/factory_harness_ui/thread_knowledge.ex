defmodule FactoryHarnessUi.ThreadKnowledge do
  @moduledoc """
  Standard per-thread knowledge Markdown files stored in `thread.spec_dir`:

  - `summary.md` — concise state-of-the-world card: where the thread landed,
    key conclusions/decisions, whether they are still true, and revisit triggers.
  - `notes.md` — working synthesis, comparisons, and evidence citations.
  - `todo.md` — human-owned open questions, tasks, and watch conditions.

  Because all three live in `thread.spec_dir`, they are automatically indexed by
  `Search.Indexer` (SQLite FTS5 + BGE semantic embeddings), editable in PAL's
  TipTap/Markdown sidebar editor, and synced through `DocBridge`.
  """

  alias FactoryHarnessUi.{Search, SpecFiles, Threads, UtilityModel, WorkspaceDocs, Workspaces}
  alias FactoryHarnessUi.Threads.Thread

  @standard_files ~w(summary.md notes.md todo.md)
  @max_context_messages 14
  @max_doc_excerpt_bytes 2_400

  @spec standard_filenames() :: [String.t()]
  def standard_filenames, do: @standard_files

  @spec standard_file?(term()) :: boolean()
  def standard_file?(filename) when is_binary(filename), do: filename in @standard_files
  def standard_file?(_), do: false

  @doc "Returns which standard knowledge filenames do not yet exist in `spec_files`."
  @spec missing_standard_files([map()]) :: [String.t()]
  def missing_standard_files(spec_files) when is_list(spec_files) do
    existing = MapSet.new(spec_files, & &1.name)
    Enum.reject(@standard_files, &MapSet.member?(existing, &1))
  end

  def missing_standard_files(_), do: @standard_files

  @doc "Starter Markdown template for one of the standard thread knowledge files."
  @spec starter_content(Thread.t(), String.t()) :: String.t()
  def starter_content(%Thread{} = thread, "summary.md") do
    status = thread_lifecycle_status(thread)

    """
    # Summary — #{thread.title}

    **Status:** #{status}
    **Still true:** yes

    ## Where this landed
    - (Capture the key conclusions, decisions, or outcomes of this thread.)

    ## Key assumptions & revisit triggers
    - (Note what assumptions this relies on and what would invalidate or reopen it.)
    """
  end

  def starter_content(%Thread{} = thread, "notes.md") do
    """
    # Notes — #{thread.title}

    ## Findings & evidence
    - (Record working synthesis, code references, and source citations here.)

    ## Open questions & references
    - (Link related `#thread-slug` discussions, files, or external references.)
    """
  end

  def starter_content(%Thread{} = thread, "todo.md") do
    """
    # Todo — #{thread.title}

    ## Open
    - [ ] (Add open tasks or questions for this thread)

    ## Watching / Revisit
    - [ ] (Add items with inline triggers, e.g. revisit if ... or after YYYY-MM-DD)
    """
  end

  def starter_content(%Thread{} = thread, filename) do
    "# #{Path.rootname(to_string(filename))} — #{thread.title}\n\n"
  end

  @doc """
  Ensures one of the standard knowledge files exists for `thread`, creating it
  with its starter template only if absent (`:create` mode never clobbers).
  """
  @spec ensure_file(Thread.t(), String.t()) ::
          {:ok, :created | :existing, String.t()} | {:error, term()}
  def ensure_file(%Thread{} = thread, filename) when filename in @standard_files do
    case SpecFiles.read_file(thread, filename) do
      {:ok, existing} ->
        {:ok, :existing, existing}

      {:error, :enoent} ->
        starter = starter_content(thread, filename)

        case SpecFiles.write_file(thread, filename, starter, :create) do
          {:ok, _path} ->
            Search.Indexer.request_thread(thread.id)
            Threads.broadcast_thread_updated(thread)
            {:ok, :created, starter}

          {:error, :eexist} ->
            case SpecFiles.read_file(thread, filename) do
              {:ok, existing} -> {:ok, :existing, existing}
              error -> error
            end

          error ->
            error
        end

      error ->
        error
    end
  end

  def ensure_file(_, _), do: {:error, :invalid_filename}

  @doc "Reads the three standard knowledge files for `thread`, returning nil when absent."
  @spec read_docs(Thread.t()) :: %{
          summary: String.t() | nil,
          notes: String.t() | nil,
          todo: String.t() | nil
        }
  def read_docs(%Thread{} = thread) do
    %{
      summary: read_optional(thread, "summary.md"),
      notes: read_optional(thread, "notes.md"),
      todo: read_optional(thread, "todo.md")
    }
  end

  @doc """
  Parses a thread's `summary.md` into structured fields for `WorkspaceIndex` and
  cross-thread relevance checks. Works with ordinary Markdown prose.
  """
  @spec parse_summary(String.t() | nil) :: %{
          status: String.t(),
          still_true: boolean() | :unknown,
          superseded_by: String.t() | nil,
          gist: String.t(),
          assumptions: [String.t()],
          linked_slugs: [String.t()]
        }
  def parse_summary(markdown) when is_binary(markdown) do
    lines = String.split(markdown, "\n")

    status = extract_metadata_field(lines, "status") || infer_status_from_text(markdown)
    still_true = parse_still_true(extract_metadata_field(lines, "still true"), status)
    superseded_by = extract_superseded_by(markdown)
    gist = extract_gist(lines)
    assumptions = extract_section_bullets(lines, ~r/assumptions|revisit|invalid/i)
    linked_slugs = extract_slugs(markdown)

    %{
      status: status,
      still_true: still_true,
      superseded_by: superseded_by,
      gist: gist,
      assumptions: assumptions,
      linked_slugs: linked_slugs
    }
  end

  def parse_summary(_) do
    %{
      status: "active",
      still_true: :unknown,
      superseded_by: nil,
      gist: "",
      assumptions: [],
      linked_slugs: []
    }
  end

  @doc """
  Synthesizes a refreshed, concise `summary.md` for `thread` using the workspace's
  Utility/Conversation model, with a clean deterministic fallback when offline
  or unconfigured.

  Pass `apply: true` to persist the refreshed `summary.md` immediately and trigger
  search re-indexing + thread broadcast.
  """
  @spec refresh_summary(Thread.t(), keyword()) ::
          {:ok,
           %{
             previous: String.t() | nil,
             proposed: String.t(),
             model: String.t(),
             source: :llm | :deterministic
           }}
          | {:error, term()}
  def refresh_summary(%Thread{} = thread, opts \\ []) do
    with {:ok, previous} <- summary_revision(thread) do
      refresh_summary(thread, previous, opts)
    end
  end

  defp summary_revision(thread) do
    case SpecFiles.read_file(thread, "summary.md") do
      {:error, :enoent} -> {:ok, nil}
      result -> result
    end
  end

  defp refresh_summary(thread, previous, opts) do
    workspace = Keyword.get(opts, :workspace) || Workspaces.get_workspace(thread.workspace_id)
    apply? = Keyword.get(opts, :apply, false)

    {proposed, used_model, source} =
      if Keyword.get(opts, :deterministic_only, false) do
        {deterministic_summary(thread, previous), "deterministic", :deterministic}
      else
        case synthesize_summary_with_llm(thread, workspace, previous, opts) do
          {:ok, %{content: text, model: model}} ->
            {strip_fences(text), model, :llm}

          {:error, _} ->
            {deterministic_summary(thread, previous), "deterministic", :deterministic}
        end
      end

    if apply? do
      case save_summary(thread, previous, proposed) do
        {:ok, _path} ->
          Search.Indexer.request_thread(thread.id)
          Threads.broadcast_thread_updated(thread)

          {:ok, %{previous: previous, proposed: proposed, model: used_model, source: source}}

        {:error, reason} ->
          {:error, reason}
      end
    else
      {:ok, %{previous: previous, proposed: proposed, model: used_model, source: source}}
    end
  end

  defp save_summary(thread, previous, proposed) do
    if FactoryHarnessUi.Sync.DocBridge.writable?(Workspaces.get_workspace(thread.workspace_id)) do
      mode = if is_nil(previous), do: :create, else: {:replace, previous}

      case SpecFiles.write_file(thread, "summary.md", proposed, mode) do
        {:error, :eexist} -> {:error, :stale}
        result -> result
      end
    else
      {:error, :read_only}
    end
  end

  @doc """
  Proposes an updated `notes.md` or `todo.md` for `thread` from a natural-language
  instruction without writing directly to disk (keeps `todo.md` human-owned until
  the user explicitly accepts).
  """
  @spec propose_file_update(Thread.t(), String.t(), String.t(), keyword()) ::
          {:ok, %{previous: String.t(), proposed: String.t(), model: String.t()}}
          | {:error, term()}
  def propose_file_update(%Thread{} = thread, filename, instruction, opts \\ [])
      when filename in ["notes.md", "todo.md"] and is_binary(instruction) do
    previous = read_optional(thread, filename) || starter_content(thread, filename)
    workspace = Keyword.get(opts, :workspace) || Workspaces.get_workspace(thread.workspace_id)
    model = Keyword.get(opts, :model) || Workspaces.effective_conversation_model(workspace)

    sys =
      case filename do
        "todo.md" ->
          """
          You edit a thread-level Markdown todo list (`todo.md`) for an engineering thread.
          Return ONLY the complete updated Markdown document (no code fences, no commentary).
          Preserve existing sections, checkboxes (`- [ ]` / `- [x]`), inline revisit triggers, and `#thread-slug` references unless asked to change them.
          """

        "notes.md" ->
          """
          You edit a thread-level working synthesis document (`notes.md`) for an engineering thread.
          Return ONLY the complete updated Markdown document (no code fences, no commentary).
          Keep citations, code references, and `#thread-slug` links intact and concise.
          """
      end
      |> String.trim()

    user =
      "Thread: ##{thread.slug} (#{thread.title})\n\nCurrent #{filename}:\n\n#{previous}\n\n---\nRequested update:\n#{String.trim(instruction)}"

    case UtilityModel.complete(
           workspace,
           sys,
           user,
           opts |> Keyword.put(:model, model) |> Keyword.put_new(:max_tokens, 1_400)
         ) do
      {:ok, %{content: proposed, model: used_model}} ->
        {:ok, %{previous: previous, proposed: strip_fences(proposed), model: used_model}}

      {:error, _} = err ->
        err
    end
  end

  # --- Summary synthesis ---

  defp synthesize_summary_with_llm(thread, workspace, previous, opts) do
    model = Keyword.get(opts, :model) || Workspaces.effective_conversation_model(workspace)

    sys =
      """
      You maintain a concise, state-of-the-world `summary.md` card (~15-35 lines) for an engineering thread.
      This is NOT a chronological chat recap — it states where the thread landed, key decisions/facts, whether those conclusions are still true, and what assumptions would invalidate them.
      Return ONLY the Markdown document (no code fences, no commentary) using this clean structure:

      # Summary — <Title>

      **Status:** active | shipped | completed | superseded | shelved
      **Still true:** yes | no | partially

      ## Where this landed
      - 2-5 crisp bullet points with concrete decisions, outcomes, and links (PRs, `#thread-slug`, file paths).

      ## Key assumptions & revisit triggers
      - 1-3 concrete assumptions or conditions that would reopen or invalidate this thread.
      """
      |> String.trim()

    user = build_summary_prompt(thread, previous)

    UtilityModel.complete(
      workspace,
      sys,
      user,
      opts |> Keyword.put(:model, model) |> Keyword.put_new(:max_tokens, 900)
    )
  end

  defp build_summary_prompt(thread, previous) do
    docs = read_docs(thread)
    spec_excerpt = read_optional(thread, "spec.md") |> truncate_excerpt(@max_doc_excerpt_bytes)

    messages =
      thread.id
      |> Threads.list_messages()
      |> Enum.filter(
        &(&1.kind in ["chat", "result", "pr", "spec_card"] and is_nil(&1.deleted_at))
      )
      |> Enum.take(-@max_context_messages)
      |> Enum.map_join("\n\n", fn msg ->
        "### #{msg.author} (#{msg.kind})\n" <>
          (msg.body |> to_string() |> String.trim() |> truncate_excerpt(800))
      end)

    [
      "Thread: ##{thread.slug} — #{thread.title} (type: #{thread.thread_type}, status: #{thread.status})",
      if(is_binary(thread.pr_url) and thread.pr_url != "", do: "PR: #{thread.pr_url}"),
      if(previous,
        do: "Existing summary.md:\n#{truncate_excerpt(previous, @max_doc_excerpt_bytes)}"
      ),
      if(spec_excerpt, do: "spec.md excerpt:\n#{spec_excerpt}"),
      if(docs.notes, do: "notes.md:\n#{truncate_excerpt(docs.notes, @max_doc_excerpt_bytes)}"),
      if(docs.todo, do: "todo.md:\n#{truncate_excerpt(docs.todo, @max_doc_excerpt_bytes)}"),
      if(messages != "", do: "Recent thread activity:\n#{messages}")
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n---\n\n")
  end

  defp deterministic_summary(%Thread{} = thread, previous) do
    docs = read_docs(thread)
    status = thread_lifecycle_status(thread)
    still_true = if status in ["superseded", "shelved"], do: "no", else: "yes"

    todo_items = WorkspaceDocs.parse_todo_items(docs.todo || "")
    open_todos = Enum.reject(todo_items, & &1.checked?)
    done_todos = Enum.filter(todo_items, & &1.checked?)

    spec_title =
      case read_optional(thread, "spec.md") do
        content when is_binary(content) ->
          case Regex.run(~r/^\s*#\s+(.+)$/m, content) do
            [_, t] -> String.trim(t)
            _ -> nil
          end

        _ ->
          nil
      end

    recent_chat =
      thread.id
      |> Threads.list_messages()
      |> Enum.filter(&(&1.kind == "chat" and is_nil(&1.deleted_at)))
      |> Enum.take(-3)

    landed_bullets =
      [
        if(spec_title, do: "- Spec drafted: #{spec_title} (`spec.md`)."),
        if(is_binary(thread.pr_url) and thread.pr_url != "",
          do: "- Pull request: #{thread.pr_url}."
        ),
        if(done_todos != [],
          do: "- Completed #{length(done_todos)} checklist item(s) in `todo.md`."
        ),
        if(open_todos != [],
          do:
            "- #{length(open_todos)} open item(s) remaining in `todo.md` (next: #{hd(open_todos).text})."
        ),
        case List.last(recent_chat) do
          %{author: author, body: body} when is_binary(body) and body != "" ->
            snippet =
              body |> String.trim() |> String.replace(~r/\s+/, " ") |> String.slice(0, 180)

            "- Latest update (#{author}): #{snippet}"

          _ ->
            nil
        end
      ]
      |> Enum.reject(&is_nil/1)
      |> case do
        [] ->
          [
            "- Active #{thread.thread_type} thread (`##{thread.slug}`); capture key outcomes here."
          ]

        list ->
          list
      end

    prior_assumptions =
      case previous do
        text when is_binary(text) -> parse_summary(text).assumptions
        _ -> []
      end

    assumption_lines =
      case prior_assumptions do
        [] ->
          [
            "- Verify conclusions against current workspace repos and sibling thread summaries when priorities shift."
          ]

        list ->
          Enum.map(list, &"- #{&1}")
      end

    """
    # Summary — #{thread.title}

    **Status:** #{status}
    **Still true:** #{still_true}

    ## Where this landed
    #{Enum.join(landed_bullets, "\n")}

    ## Key assumptions & revisit triggers
    #{Enum.join(assumption_lines, "\n")}
    """
  end

  # --- Parsing helpers ---

  defp thread_lifecycle_status(%Thread{archived_at: archived}) when not is_nil(archived),
    do: "archived"

  defp thread_lifecycle_status(%Thread{status: "merged"}), do: "shipped"
  defp thread_lifecycle_status(%Thread{status: "pr_open"}), do: "in review"
  defp thread_lifecycle_status(_), do: "active"

  defp extract_metadata_field(lines, field_name) do
    pattern =
      Regex.compile!("^\\s*(?:\\*\\*)?#{Regex.escape(field_name)}:\\s*(?:\\*\\*)?\\s*(.+)$", "i")

    Enum.find_value(lines, fn line ->
      case Regex.run(pattern, line) do
        [_, value] ->
          value
          |> String.replace(~r/^\*\*|\*\*$/, "")
          |> String.trim()
          |> String.downcase()
          |> case do
            "" -> nil
            v -> v
          end

        _ ->
          nil
      end
    end)
  end

  defp infer_status_from_text(markdown) do
    lower = String.downcase(markdown)

    cond do
      String.contains?(lower, "superseded by") -> "superseded"
      String.contains?(lower, "shipped") or String.contains?(lower, "merged") -> "shipped"
      String.contains?(lower, "shelved") or String.contains?(lower, "archived") -> "shelved"
      true -> "active"
    end
  end

  defp parse_still_true(nil, status) do
    cond do
      status in ["superseded", "shelved"] -> false
      true -> :unknown
    end
  end

  defp parse_still_true(value, _status) do
    cond do
      String.starts_with?(value, ["yes", "true", "current"]) -> true
      String.starts_with?(value, ["no", "false", "stale", "superseded"]) -> false
      true -> :unknown
    end
  end

  defp extract_superseded_by(markdown) do
    case Regex.run(~r/superseded\s+by\s+#([a-z0-9][a-z0-9-]*)/i, markdown) do
      [_, slug] -> slug
      _ -> nil
    end
  end

  defp extract_gist(lines) do
    landed = extract_section_bullets(lines, ~r/where this landed|summary|outcomes|conclusions/i)

    case landed do
      [first | rest] ->
        picked =
          [first | Enum.take(rest, 1)]
          |> Enum.reject(&placeholder_line?/1)
          |> Enum.join(" ")

        if picked != "" do
          String.slice(picked, 0, 220)
        else
          fallback_gist(lines)
        end

      [] ->
        fallback_gist(lines)
    end
  end

  defp fallback_gist(lines) do
    lines
    |> Enum.map(&String.trim/1)
    |> Enum.reject(fn line ->
      line == "" or
        String.starts_with?(line, "#") or
        Regex.match?(~r/^(?:\*\*)?(?:status|still true|updated):/i, line) or
        placeholder_line?(String.trim_leading(line, "- "))
    end)
    |> Enum.take(2)
    |> Enum.map(&Regex.replace(~r/^[-*]\s+/, &1, ""))
    |> Enum.join(" ")
    |> String.slice(0, 220)
  end

  defp extract_section_bullets(lines, heading_regex) do
    {_in_section?, bullets} =
      Enum.reduce(lines, {false, []}, fn line, {in_sec?, acc} ->
        trimmed = String.trim(line)

        cond do
          Regex.match?(~r/^\#{2,6}\s+/, trimmed) ->
            heading = Regex.replace(~r/^\#{2,6}\s+/, trimmed, "")
            {Regex.match?(heading_regex, heading), acc}

          in_sec? and Regex.match?(~r/^[-*]\s+/, trimmed) ->
            text = Regex.replace(~r/^[-*]\s+/, trimmed, "") |> String.trim()
            if placeholder_line?(text), do: {true, acc}, else: {true, acc ++ [text]}

          true ->
            {in_sec?, acc}
        end
      end)

    bullets
  end

  defp placeholder_line?(text) do
    trimmed = String.trim(text)
    trimmed == "" or (String.starts_with?(trimmed, "(") and String.ends_with?(trimmed, ")"))
  end

  defp extract_slugs(text) when is_binary(text) do
    ~r/(?:^|[\s(\[`])#([a-z0-9][a-z0-9-]*)/
    |> Regex.scan(text)
    |> Enum.map(fn [_, slug] -> slug end)
    |> Enum.uniq()
  end

  defp read_optional(%Thread{} = thread, filename) do
    case SpecFiles.read_file(thread, filename) do
      {:ok, content} ->
        if String.trim(content) == "", do: nil, else: content

      _ ->
        nil
    end
  end

  defp truncate_excerpt(nil, _max), do: nil

  defp truncate_excerpt(text, max) when is_binary(text) do
    trimmed = String.trim(text)
    if byte_size(trimmed) <= max, do: trimmed, else: String.byte_slice(trimmed, 0, max) <> "…"
  end

  defp strip_fences(text) do
    text
    |> String.trim()
    |> String.replace(~r/\A```[a-zA-Z0-9_-]*\s*\n/, "")
    |> String.replace(~r/\n```\z/, "")
    |> then(&(&1 <> "\n"))
  end
end
