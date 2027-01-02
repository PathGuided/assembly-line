defmodule FactoryHarnessUi.WorkspaceIndex do
  @moduledoc """
  Auto-derived, read-only workspace knowledge map compiling:

  - Strategic direction from workspace `initiatives.md`
  - Tactical open counts from workspace `todo.md`
  - Every thread's `summary.md` card (status, still-true flag, gist, open `todo.md` count, PR link)

  Gives both interactive chat models and future proactive scouts a compact,
  deterministic orientation over the entire workspace in a few hundred tokens
  without maintaining a separate manual wiki index.
  """

  alias FactoryHarnessUi.{
    ResearchTopics,
    SpecFiles,
    ThreadKnowledge,
    Threads,
    WorkspaceDocs,
    Workspaces
  }

  alias FactoryHarnessUi.Threads.Thread
  alias FactoryHarnessUi.Workspaces.Workspace

  @default_max_bytes 8_000
  @default_max_threads 40

  @type thread_entry :: %{
          id: integer(),
          slug: String.t(),
          title: String.t(),
          thread_type: String.t(),
          status: String.t(),
          summary_status: String.t(),
          still_true: boolean() | :unknown,
          superseded_by: String.t() | nil,
          gist: String.t(),
          has_summary?: boolean(),
          has_notes?: boolean(),
          has_spec?: boolean(),
          open_todo_count: non_neg_integer(),
          done_todo_count: non_neg_integer(),
          pr_url: String.t() | nil,
          updated_at: DateTime.t() | nil
        }

  @type index :: %{
          workspace_id: integer(),
          workspace_name: String.t(),
          initiatives: [map()],
          has_initiatives?: boolean(),
          workspace_todo: %{
            open_count: non_neg_integer(),
            done_count: non_neg_integer(),
            top_open: [String.t()]
          },
          threads: [thread_entry()],
          research_topics: [map()],
          generated_at: DateTime.t()
        }

  @doc "Builds a structured index of living knowledge across `workspace`."
  @spec build(Workspace.t() | integer(), keyword()) :: index()
  def build(workspace_or_id, opts \\ [])

  def build(workspace_id, opts) when is_integer(workspace_id) do
    workspace_id |> Workspaces.get_workspace!() |> build(opts)
  end

  def build(%Workspace{} = workspace, opts) do
    include_archived? = Keyword.get(opts, :include_archived, false)
    max_threads = Keyword.get(opts, :max_threads, @default_max_threads)
    exclude_thread_id = Keyword.get(opts, :exclude_thread_id)

    initiatives_md = WorkspaceDocs.read_initiatives(workspace, opts)
    initiatives = WorkspaceDocs.parse_initiatives(initiatives_md)

    todo_md =
      if File.regular?(WorkspaceDocs.todo_path(workspace, opts)),
        do: WorkspaceDocs.read_todo(workspace, opts),
        else: ""

    todo_items = WorkspaceDocs.parse_todo_items(todo_md)
    open_todos = Enum.reject(todo_items, & &1.checked?)
    done_todos = Enum.filter(todo_items, & &1.checked?)

    archived_opt = if include_archived?, do: :all, else: :active

    threads =
      workspace.id
      |> Threads.list_threads(archived: archived_opt)
      |> Enum.reject(fn t -> t.thread_type == "general" or t.id == exclude_thread_id end)
      |> Enum.take(max_threads)
      |> Enum.map(&summarize_thread/1)

    research_topics =
      workspace
      |> ResearchTopics.list_topics(opts)
      |> Enum.take(25)

    %{
      workspace_id: workspace.id,
      workspace_name: workspace.name,
      initiatives: initiatives,
      has_initiatives?: String.trim(initiatives_md) != "",
      workspace_todo: %{
        open_count: length(open_todos),
        done_count: length(done_todos),
        top_open: open_todos |> Enum.take(5) |> Enum.map(& &1.text)
      },
      threads: threads,
      research_topics: research_topics,
      generated_at: DateTime.utc_now() |> DateTime.truncate(:second)
    }
  end

  @doc """
  Renders a compact Markdown workspace map suitable for injecting into model
  context or returning from a `read_workspace_index` tool call.
  """
  @spec to_markdown(Workspace.t() | integer() | index(), keyword()) :: String.t()
  def to_markdown(workspace_or_index, opts \\ [])

  def to_markdown(%Workspace{} = workspace, opts) do
    workspace |> build(opts) |> to_markdown(opts)
  end

  def to_markdown(workspace_id, opts) when is_integer(workspace_id) do
    workspace_id |> build(opts) |> to_markdown(opts)
  end

  def to_markdown(%{workspace_name: name} = index, opts) do
    max_bytes = Keyword.get(opts, :max_bytes, @default_max_bytes)

    sections =
      [
        "# Workspace Index — #{name}",
        format_initiatives_section(index.initiatives),
        format_workspace_todo_section(index.workspace_todo),
        format_research_section(Map.get(index, :research_topics, [])),
        format_threads_section(index.threads)
      ]
      |> Enum.reject(&(&1 == ""))
      |> Enum.join("\n\n")

    if byte_size(sections) <= max_bytes do
      sections <> "\n"
    else
      String.byte_slice(sections, 0, max_bytes) <> "\n… [truncated]\n"
    end
  end

  # --- Helpers ---

  defp summarize_thread(%Thread{} = thread) do
    docs = ThreadKnowledge.read_docs(thread)
    parsed = ThreadKnowledge.parse_summary(docs.summary)
    todo_items = WorkspaceDocs.parse_todo_items(docs.todo || "")
    open_count = Enum.count(todo_items, &(not &1.checked?))
    done_count = Enum.count(todo_items, & &1.checked?)

    summary_status =
      cond do
        is_binary(docs.summary) -> parsed.status
        not is_nil(thread.archived_at) -> "archived"
        thread.status == "merged" -> "shipped"
        thread.status == "pr_open" -> "in review"
        true -> "active"
      end

    %{
      id: thread.id,
      slug: thread.slug,
      title: thread.title,
      thread_type: thread.thread_type,
      status: thread.status,
      summary_status: summary_status,
      still_true: parsed.still_true,
      superseded_by: parsed.superseded_by,
      gist: parsed.gist,
      has_summary?: is_binary(docs.summary),
      has_notes?: is_binary(docs.notes),
      has_spec?: SpecFiles.spec_ready?(thread),
      open_todo_count: open_count,
      done_todo_count: done_count,
      pr_url: thread.pr_url,
      updated_at: thread.updated_at
    }
  end

  defp format_initiatives_section([]), do: ""

  defp format_initiatives_section(initiatives) do
    lines =
      Enum.map(initiatives, fn item ->
        links =
          case item.linked_slugs do
            [] -> ""
            slugs -> " (" <> Enum.map_join(slugs, ", ", &"##{&1}") <> ")"
          end

        summary = if item.summary != "", do: " — #{item.summary}", else: ""
        "- **#{item.title}** [#{item.status}]#{summary}#{links}"
      end)

    "## Initiatives\n" <> Enum.join(lines, "\n")
  end

  defp format_workspace_todo_section(%{open_count: 0, done_count: 0}), do: ""

  defp format_workspace_todo_section(%{open_count: open, done_count: done, top_open: top_open}) do
    header = "## Workspace Todo (#{open} open, #{done} done)"

    case top_open do
      [] -> header
      list -> header <> "\n" <> Enum.map_join(list, "\n", &"- [ ] #{&1}")
    end
  end

  defp format_research_section([]), do: ""

  defp format_research_section(topics) do
    lines =
      Enum.map(topics, fn t ->
        status = (t.summary && t.summary.status) || "active"

        validity =
          case t.summary && t.summary.still_true do
            false -> " · stale"
            true -> " · still true"
            _ -> ""
          end

        sources = if t.source_count > 0, do: " · #{t.source_count} sources", else: ""
        todos = if t.open_todo_count > 0, do: " · #{t.open_todo_count} open todo", else: ""
        used = if length(t.used_by) > 0, do: " · used by #{length(t.used_by)}", else: ""
        gist = if t.summary && t.summary.gist != "", do: " — #{t.summary.gist}", else: ""

        "- **research/#{t.slug}** (#{t.title}) [#{status}#{validity}#{sources}#{todos}#{used}]#{gist}"
      end)

    "## Research Topics\n" <> Enum.join(lines, "\n")
  end

  defp format_threads_section([]), do: "## Threads\n- (No active threads yet.)"

  defp format_threads_section(threads) do
    lines =
      Enum.map(threads, fn t ->
        validity =
          case {t.still_true, t.superseded_by} do
            {false, slug} when is_binary(slug) -> " · superseded by ##{slug}"
            {false, _} -> " · stale/no longer true"
            {true, _} -> " · still true"
            _ -> ""
          end

        todos = if t.open_todo_count > 0, do: " · #{t.open_todo_count} open todo", else: ""
        pr = if is_binary(t.pr_url) and t.pr_url != "", do: " · PR", else: ""
        gist = if t.gist != "", do: " — #{t.gist}", else: ""

        "- **##{t.slug}** (#{t.title}) [#{t.thread_type} · #{t.summary_status}#{validity}#{todos}#{pr}]#{gist}"
      end)

    "## Threads\n" <> Enum.join(lines, "\n")
  end
end
