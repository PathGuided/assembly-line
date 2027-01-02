defmodule FactoryHarnessUi.WorkspaceDocs do
  @moduledoc """
  Manages workspace-scoped living documents that belong to a workspace rather
  than any individual repository:
  - `todo.md` — collaborative tactical checklist paired with `#general`
  - `initiatives.md` — concise, human-owned strategic bets and future plans
  - `Containerfile` — per-workspace Podman environment recipe

  Stored atomically under `<state_dir>/workspaces/<workspace_id>/`.
  """

  alias FactoryHarnessUi.{RuntimeConfig, Search, SpecFiles, UtilityModel, Workspaces}
  alias FactoryHarnessUi.Workspaces.Workspace
  alias FactoryHarnessUi.Sync.DocBridge

  @default_todo """
  # Workspace Plan & Todo

  ## Next up
  - [ ] Review open priorities across workspace repositories

  ## Backlog
  - [ ] Capture follow-up ideas here or ask the model in #general to organize them
  """

  @default_initiatives """
  # Workspace Initiatives

  Keep this short and human-owned. Capture the 3–7 active or parked bets this workspace is aiming toward, what would change priority, and links to active `#threads`.

  ## Active
  - **Example initiative** (`active`) — Concise target outcome and current focus.
    - Revisit if: scope or priorities change.

  ## Exploring / Parked
  - (Add parked ideas and the precondition that would reopen them.)
  """

  @doc "Directory holding workspace-scoped living documents."
  def workspace_dir(%Workspace{id: id}, opts \\ []) do
    state_dir = Keyword.get(opts, :state_dir) || SpecFiles.state_dir()
    Path.join([state_dir, "workspaces", Integer.to_string(id)])
  end

  def todo_path(%Workspace{} = workspace, opts \\ []) do
    Path.join(workspace_dir(workspace, opts), "todo.md")
  end

  def initiatives_path(%Workspace{} = workspace, opts \\ []) do
    Path.join(workspace_dir(workspace, opts), "initiatives.md")
  end

  def containerfile_path(%Workspace{} = workspace, opts \\ []) do
    Path.join(workspace_dir(workspace, opts), "Containerfile")
  end

  # --- Workspace todo.md ---

  def read_todo(%Workspace{} = workspace, opts \\ []) do
    path = todo_path(workspace, opts)

    case File.read(path) do
      {:ok, content} ->
        content

      {:error, :enoent} ->
        case write_todo(workspace, @default_todo, Keyword.put(opts, :expected, nil)) do
          {:error, :stale} -> File.read!(path)
          _ -> @default_todo
        end

      {:error, _} ->
        @default_todo
    end
  end

  def write_todo(%Workspace{} = workspace, content, opts \\ []) when is_binary(content) do
    save(workspace, todo_path(workspace, opts), :todo, content, opts)
  end

  @doc "Parses checklist items with their original line numbers, sections and linked thread slugs."
  def parse_todo_items(markdown) when is_binary(markdown) do
    {items, _section} =
      markdown
      |> String.split("\n")
      |> todo_lines()
      |> Enum.reduce({[], nil}, fn
        {{:heading, level, title}, _}, {items, _} ->
          {items, if(level == 1, do: nil, else: title)}

        {line, idx}, {items, section} ->
          case Regex.run(~r/^\s*-\s+\[([ xX])\]\s+(.+)$/, line) do
            [_, mark, text] ->
              linked_slug =
                case Regex.run(~r/#([a-z0-9][a-z0-9-]*)/, text) do
                  [_, slug] -> slug
                  _ -> nil
                end

              item = %{
                line_index: idx,
                section: section,
                checked?: mark in ["x", "X"],
                text: String.trim(text),
                linked_slug: linked_slug
              }

              {[item | items], section}

            nil ->
              {items, section}
          end
      end)

    Enum.reverse(items)
  end

  def parse_todo_items(_), do: []

  # Keep section detection and quick-add on the same source lines. Examples
  # inside a Markdown fence must not become editable tasks or insertion points.
  defp todo_lines(lines) do
    lines
    |> Stream.with_index()
    |> Stream.transform(nil, fn {line, idx}, fence ->
      cond do
        fence ->
          closing = String.trim(line)

          closed? =
            String.starts_with?(closing, fence) and
              String.trim(closing, String.first(fence)) == ""

          {[], if(closed?, do: nil, else: fence)}

        match = Regex.run(~r/^ {0,3}(`{3,}|~{3,})/, line) ->
          {[], List.last(match)}

        match = Regex.run(~r/^\s*(\#{1,6})[ \t]+(.+)$/, line) ->
          [_, hashes, title] = match
          {[{{:heading, byte_size(hashes), String.trim(title)}, idx}], nil}

        true ->
          {[{line, idx}], nil}
      end
    end)
  end

  @doc "Adds a task to Next up, or appends it when that section is absent."
  def append_todo_item(markdown, item_text)
      when is_binary(markdown) and is_binary(item_text) do
    newline = if String.contains?(markdown, "\r\n"), do: "\r\n", else: "\n"
    # Keep the original CR on each line, even in a document with mixed endings.
    content =
      if markdown == "" or String.ends_with?(markdown, "\n"),
        do: markdown,
        else: markdown <> newline

    lines = String.split(content, "\n")

    section_end =
      lines
      |> todo_lines()
      |> Stream.drop_while(fn
        {{:heading, 2, title}, _} -> not Regex.match?(~r/^next\s+up$/i, title)
        _ -> true
      end)
      |> Stream.drop(1)
      |> Enum.find_value(length(lines), fn
        {{:heading, _, _}, idx} -> idx
        _ -> nil
      end)

    trailing_blanks =
      lines
      |> Enum.take(section_end)
      |> Enum.reverse()
      |> Enum.take_while(&(String.trim(&1) == ""))
      |> length()

    task = "- [ ] " <> String.trim(item_text) <> String.trim_trailing(newline, "\n")
    lines |> List.insert_at(section_end - trailing_blanks, task) |> Enum.join("\n")
  end

  @doc "Computes concise added/removed diff rows between previous and proposed Markdown contents."
  def diff_lines(previous, proposed)
      when is_binary(previous) and is_binary(proposed) do
    prev_lines = previous |> String.split("\n") |> Enum.map(&String.trim_trailing/1)
    next_lines = proposed |> String.split("\n") |> Enum.map(&String.trim_trailing/1)

    List.myers_difference(prev_lines, next_lines)
    |> Enum.flat_map(fn
      {:ins, lines} ->
        lines
        |> Enum.reject(&(String.trim(&1) == ""))
        |> Enum.map(&%{kind: :add, badge: "+", text: &1})

      {:del, lines} ->
        lines
        |> Enum.reject(&(String.trim(&1) == ""))
        |> Enum.map(&%{kind: :del, badge: "−", text: &1})

      {:eq, _} ->
        []
    end)
  end

  def diff_lines(_, _), do: []

  @doc "Computes concise added/removed diff rows between previous and proposed `todo.md` contents."
  def diff_todo_lines(previous, proposed), do: diff_lines(previous, proposed)

  @doc "Toggles a single checklist item by 0-based line index."
  def toggle_todo_item(%Workspace{} = workspace, line_index, opts \\ [])
      when is_integer(line_index) do
    previous = read_todo(workspace, opts)
    opts = Keyword.put_new(opts, :expected, previous)
    lines = String.split(previous, "\n")

    case Enum.at(lines, line_index) do
      nil ->
        {:error, :invalid_line}

      line ->
        updated_line =
          cond do
            Regex.match?(~r/^\s*-\s+\[ \]\s+/, line) ->
              String.replace(line, "[ ]", "[x]", global: false)

            Regex.match?(~r/^\s*-\s+\[[xX]\]\s+/, line) ->
              Regex.replace(~r/\[[xX]\]/, line, "[ ]", global: false)

            true ->
              line
          end

        updated = lines |> List.replace_at(line_index, updated_line) |> Enum.join("\n")
        write_todo(workspace, updated, opts)
    end
  end

  @doc "Appends a `#slug` link onto a checklist line when promoted to a Spec/Design/Epic."
  def link_todo_item(%Workspace{} = workspace, line_index, slug, opts \\ [])
      when is_integer(line_index) and is_binary(slug) do
    previous = read_todo(workspace, opts)
    opts = Keyword.put_new(opts, :expected, previous)
    lines = String.split(previous, "\n")

    case Enum.at(lines, line_index) do
      nil ->
        {:error, :invalid_line}

      line ->
        tag = "##{slug}"

        updated_line =
          if String.contains?(line, tag) do
            line
          else
            cr = if String.ends_with?(line, "\r"), do: "\r", else: ""
            "#{String.trim_trailing(line)} (#{tag})#{cr}"
          end

        updated = lines |> List.replace_at(line_index, updated_line) |> Enum.join("\n")
        write_todo(workspace, updated, opts)
    end
  end

  @doc """
  Uses the workspace Conversation model to propose an updated `todo.md` from a
  natural-language instruction. Free-text requests can fall back to adding a task.
  Presets disable that fallback because their instructions are not tasks.
  """
  def ai_edit_todo(%Workspace{} = workspace, instruction, opts \\ [])
      when is_binary(instruction) do
    {append_on_error?, opts} = Keyword.pop(opts, :append_on_error, true)
    previous = read_todo(workspace, opts)
    model = Keyword.get(opts, :model) || Workspaces.effective_conversation_model(workspace)

    sys =
      """
      You edit a workspace-level Markdown todo list (`todo.md`) for a software engineering team.
      Return ONLY the complete updated Markdown document (no code fences, no commentary).
      Preserve existing sections, checkboxes (`- [ ]` / `- [x]`), and `#thread-slug` references unless asked to change them.
      """
      |> String.trim()

    user =
      "Current todo.md:\n\n#{previous}\n\n---\nRequested update:\n#{String.trim(instruction)}"

    case UtilityModel.complete(
           workspace,
           sys,
           user,
           opts |> Keyword.put(:model, model) |> Keyword.put_new(:max_tokens, 1_400)
         ) do
      {:ok, %{content: proposed, model: used_model}} ->
        cleaned = strip_fences(proposed)
        {:ok, %{previous: previous, proposed: cleaned, model: used_model}}

      {:error, _} = error when not append_on_error? ->
        error

      {:error, _} ->
        fallback = String.trim_trailing(previous) <> "\n- [ ] #{String.trim(instruction)}\n"
        {:ok, %{previous: previous, proposed: fallback, model: "deterministic"}}
    end
  end

  # --- Workspace initiatives.md ---

  def default_initiatives, do: @default_initiatives

  def initiatives_exists?(%Workspace{} = workspace, opts \\ []) do
    File.regular?(initiatives_path(workspace, opts))
  end

  def read_initiatives(%Workspace{} = workspace, opts \\ []) do
    path = initiatives_path(workspace, opts)
    create? = Keyword.get(opts, :create_if_missing, false)

    case File.read(path) do
      {:ok, content} ->
        content

      {:error, :enoent} when create? ->
        case write_initiatives(workspace, @default_initiatives, Keyword.put(opts, :expected, nil)) do
          {:error, :stale} -> File.read!(path)
          _ -> @default_initiatives
        end

      {:error, :enoent} ->
        Keyword.get(opts, :missing, "")

      {:error, _} ->
        ""
    end
  end

  def write_initiatives(%Workspace{} = workspace, content, opts \\ []) when is_binary(content) do
    save(workspace, initiatives_path(workspace, opts), :initiatives, content, opts)
  end

  @doc "Undo an applied proposal only if the applied revision is still on disk."
  def undo_initiatives(%Workspace{} = workspace, previous, applied)
      when (is_nil(previous) or is_binary(previous)) and is_binary(applied) do
    save(workspace, initiatives_path(workspace), :initiatives, previous, expected: applied)
  end

  @doc """
  Parses `initiatives.md` into structured initiative entries (title, section,
  normalized status, summary/bullets, and linked `#thread-slug` references).
  Works with ordinary Markdown prose (`## Section` + bullet items or `### Initiative` headings).
  """
  def parse_initiatives(markdown) when is_binary(markdown) do
    {entries, _section} =
      markdown
      |> String.split("\n")
      |> todo_lines()
      |> Enum.reduce({[], nil}, fn
        {{:heading, 1, _title}, _}, {acc, _section} ->
          {acc, nil}

        {{:heading, 2, title}, _}, {acc, _section} ->
          {acc, title}

        {{:heading, 3, title}, idx}, {acc, section} ->
          entry = build_initiative_entry(title, "", section, idx)
          {[entry | acc], section}

        {{:heading, _, _}, _}, state ->
          state

        {line, idx}, {acc, section} ->
          trimmed = String.trim(line)

          cond do
            trimmed == "" ->
              {acc, section}

            # Top-level bullet (0 or 1 space indent) starts an initiative item
            Regex.match?(~r/^\s{0,1}[-*]\s+/, line) ->
              body = Regex.replace(~r/^\s{0,1}[-*]\s+/, line, "") |> String.trim()

              if String.starts_with?(body, "(") and String.ends_with?(body, ")") do
                {acc, section}
              else
                {title, summary} = split_initiative_title(body)
                entry = build_initiative_entry(title, summary, section, idx)
                {[entry | acc], section}
              end

            # Nested bullet or continuation detail attaches to the most recent initiative
            acc != [] and Regex.match?(~r/^\s{2,}[-*]\s+/, line) ->
              detail = Regex.replace(~r/^\s{2,}[-*]\s+/, line, "") |> String.trim()
              [head | tail] = acc
              slugs = Enum.uniq(head.linked_slugs ++ extract_slugs(detail))

              updated = %{
                head
                | details: head.details ++ [detail],
                  linked_slugs: slugs
              }

              {[updated | tail], section}

            true ->
              {acc, section}
          end
      end)

    Enum.reverse(entries)
  end

  def parse_initiatives(_), do: []

  defp split_initiative_title(body) do
    case Regex.run(~r/^\*\*(.+?)\*\*(?:\s*(.+))?$/, body) do
      [_, title] ->
        {String.trim(title), ""}

      [_, title, rest] ->
        {String.trim(title), String.trim(rest)}

      _ ->
        case String.split(body, ~r/\s+[—–]\s+|\s+-\s+|:\s+/, parts: 2) do
          [title, rest] -> {String.trim(title), String.trim(rest)}
          [only] -> {String.trim(only), ""}
        end
    end
  end

  defp build_initiative_entry(raw_title, raw_summary, section, line_index) do
    combined = String.trim("#{raw_title} #{raw_summary}")
    status = infer_initiative_status(combined, section)

    clean_title =
      raw_title
      |> String.replace(
        ~r/\s*\(`?(?:active|exploring|parked|done|shipped|paused|completed)`?\)\s*/i,
        " "
      )
      |> String.replace(
        ~r/\s*\[(?:active|exploring|parked|done|shipped|paused|completed)\]\s*/i,
        " "
      )
      |> String.trim()

    clean_summary =
      raw_summary
      |> String.replace(
        ~r/^\(`?(?:active|exploring|parked|done|shipped|paused|completed)`?\)\s*/i,
        ""
      )
      |> String.replace(
        ~r/^\[(?:active|exploring|parked|done|shipped|paused|completed)\]\s*/i,
        ""
      )
      |> String.replace(~r/^[—–:\-]\s*/, "")
      |> String.trim()

    %{
      line_index: line_index,
      section: section,
      title: clean_title,
      status: status,
      summary: clean_summary,
      details: [],
      linked_slugs: extract_slugs(combined)
    }
  end

  defp infer_initiative_status(text, section) do
    lower = String.downcase(text || "")
    sec = String.downcase(section || "")

    cond do
      Regex.match?(~r/\(`?(done|shipped|completed)`?\)|\[(done|shipped|completed)\]/, lower) or
          String.contains?(sec, ["done", "shipped", "completed"]) ->
        "done"

      Regex.match?(~r/\(`?(parked|paused|deferred)`?\)|\[(parked|paused|deferred)\]/, lower) or
          String.contains?(sec, ["parked", "paused", "deferred", "later"]) ->
        "parked"

      Regex.match?(
        ~r/\(`?(exploring|research|discovery)`?\)|\[(exploring|research|discovery)\]/,
        lower
      ) or
          String.contains?(sec, ["exploring", "research", "discovery"]) ->
        "exploring"

      Regex.match?(~r/\(`?active`?\)|\[active\]/, lower) or
          String.contains?(sec, ["active", "now", "current"]) ->
        "active"

      true ->
        "active"
    end
  end

  defp extract_slugs(text) when is_binary(text) do
    ~r/(?:^|[\s(\[])#([a-z0-9][a-z0-9-]*)/
    |> Regex.scan(text)
    |> Enum.map(fn [_, slug] -> slug end)
    |> Enum.uniq()
  end

  defp extract_slugs(_), do: []

  @doc """
  Uses the workspace Conversation model to propose an updated `initiatives.md`
  from a natural-language instruction. Proposals are never applied automatically;
  `initiatives.md` stays human-owned until explicitly accepted.
  """
  def ai_edit_initiatives(%Workspace{} = workspace, instruction, opts \\ [])
      when is_binary(instruction) do
    # A missing file and a saved empty document are distinct revisions.
    previous =
      read_initiatives(workspace, Keyword.merge(opts, missing: nil, create_if_missing: false))

    seed = previous || @default_initiatives

    model = Keyword.get(opts, :model) || Workspaces.effective_conversation_model(workspace)

    sys =
      """
      You edit a concise, human-owned workspace strategic plan (`initiatives.md`) for a software engineering team.
      Return ONLY the complete updated Markdown document (no code fences, no commentary).
      Keep initiatives succinct, preserve existing `#thread-slug` references and status tags (`active`, `exploring`, `parked`, `done`), and keep revisit conditions explicit where helpful.
      """
      |> String.trim()

    user =
      "Current initiatives.md:\n\n#{seed}\n\n---\nRequested update:\n#{String.trim(instruction)}"

    case UtilityModel.complete(
           workspace,
           sys,
           user,
           opts |> Keyword.put(:model, model) |> Keyword.put_new(:max_tokens, 1_400)
         ) do
      {:ok, %{content: proposed, model: used_model}} ->
        cleaned = strip_fences(proposed)
        {:ok, %{previous: previous, proposed: cleaned, model: used_model}}

      {:error, _} = err ->
        err
    end
  end

  # --- Workspace Containerfile ---

  def containerfile_exists?(%Workspace{} = workspace, opts \\ []) do
    File.regular?(containerfile_path(workspace, opts))
  end

  def read_containerfile(%Workspace{} = workspace, opts \\ []) do
    case File.read(containerfile_path(workspace, opts)) do
      {:ok, content} -> {:ok, content}
      {:error, :enoent} -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  def write_containerfile(%Workspace{} = workspace, content, opts \\ [])
      when is_binary(content) do
    save(workspace, containerfile_path(workspace, opts), :containerfile, content, opts)
  end

  def writable?(%Workspace{id: id}), do: DocBridge.writable?(Workspaces.get_workspace(id))

  defp save(workspace, path, kind, content, opts) do
    if writable?(workspace) do
      # Serialize the version check and rename across LiveViews on this desktop.
      :global.trans(
        {{__MODULE__, path}, self()},
        fn ->
          expected = Keyword.get(opts, :expected, :any)

          version = if is_nil(expected), do: {:error, :enoent}, else: {:ok, expected}

          if expected == :any or File.read(path) == version do
            if kind == :initiatives and is_nil(content) do
              File.rm!(path)
            else
              RuntimeConfig.atomic_write_private!(path, content)
            end

            Workspaces.broadcast(workspace.id, {:workspace_doc_updated, workspace.id, kind})

            if kind in [:todo, :initiatives] do
              Search.Indexer.request_workspace(workspace.id)
            end

            {:ok, content}
          else
            {:error, :stale}
          end
        end,
        [node()]
      )
    else
      {:error, :read_only}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  defp strip_fences(text) do
    text
    |> String.trim()
    |> String.replace(~r/\A```[a-zA-Z0-9_-]*\s*\n/, "")
    |> String.replace(~r/\n```\z/, "")
    |> then(&(&1 <> "\n"))
  end
end
