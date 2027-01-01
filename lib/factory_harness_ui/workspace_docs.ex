defmodule FactoryHarnessUi.WorkspaceDocs do
  @moduledoc """
  Manages workspace-scoped living documents that belong to a workspace rather
  than any individual repository:
  - `todo.md` — collaborative planning checklist paired with `#general`
  - `Containerfile` — per-workspace Podman environment recipe

  Stored atomically under `<state_dir>/workspaces/<workspace_id>/`.
  """

  alias FactoryHarnessUi.{RuntimeConfig, SpecFiles, UtilityModel, Workspaces}
  alias FactoryHarnessUi.Workspaces.Workspace
  alias FactoryHarnessUi.Sync.DocBridge

  @default_todo """
  # Workspace Plan & Todo

  ## Next up
  - [ ] Review open priorities across workspace repositories

  ## Backlog
  - [ ] Capture follow-up ideas here or ask the model in #general to organize them
  """

  @doc "Directory holding workspace-scoped living documents."
  def workspace_dir(%Workspace{id: id}, opts \\ []) do
    state_dir = Keyword.get(opts, :state_dir) || SpecFiles.state_dir()
    Path.join([state_dir, "workspaces", Integer.to_string(id)])
  end

  def todo_path(%Workspace{} = workspace, opts \\ []) do
    Path.join(workspace_dir(workspace, opts), "todo.md")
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

  @doc "Parses GFM task list items from `todo.md` with line numbers, section headings, and linked `#thread` slugs."
  def parse_todo_items(markdown) when is_binary(markdown) do
    {items, _section} =
      markdown
      |> String.split("\n")
      |> Enum.with_index()
      |> Enum.reduce({[], nil}, fn {line, idx}, {acc, section} ->
        cond do
          match = Regex.run(~r/^\s*\#{2,3}\s+(.+)$/, line) ->
            [_, heading] = match
            {acc, String.trim(heading)}

          match = Regex.run(~r/^\s*-\s+\[([ xX])\]\s+(.+)$/, line) ->
            [_, mark, text] = match

            linked_slug =
              case Regex.run(~r/#([a-z0-9][a-z0-9-]*)/, text) do
                [_, slug] -> slug
                _ -> nil
              end

            item = %{
              line_index: idx,
              section: section,
              checked?: String.downcase(mark) == "x",
              text: String.trim(text),
              linked_slug: linked_slug
            }

            {[item | acc], section}

          true ->
            {acc, section}
        end
      end)

    Enum.reverse(items)
  end

  def parse_todo_items(_), do: []

  @doc """
  Inserts a new unchecked item under `## Next up` when that heading exists,
  or appends it cleanly at the end of `todo.md`.
  """
  def append_todo_item(markdown, item_text)
      when is_binary(markdown) and is_binary(item_text) do
    new_line = "- [ ] " <> String.trim(item_text)
    lines = String.split(markdown, "\n")

    next_up_idx =
      Enum.find_index(lines, fn line ->
        Regex.match?(~r/^\s*##\s+next\s+up\s*$/i, line)
      end)

    case next_up_idx do
      nil ->
        prefix =
          if markdown == "" or String.ends_with?(markdown, "\n"),
            do: markdown,
            else: markdown <> "\n"

        prefix <> new_line <> "\n"

      idx ->
        rest = Enum.drop(lines, idx + 1)

        offset =
          Enum.find_index(rest, fn line ->
            Regex.match?(~r/^\s*##?\s+/, line)
          end)

        insert_at =
          case offset do
            nil ->
              length(lines)

            rel ->
              # Insert right before any blank lines preceding the next heading
              section_end = idx + 1 + rel

              Enum.reduce_while((section_end - 1)..(idx + 1)//-1, section_end, fn pos, acc ->
                if String.trim(Enum.at(lines, pos, "")) == "", do: {:cont, pos}, else: {:halt, acc}
              end)
          end

        updated =
          lines
          |> List.insert_at(insert_at, new_line)
          |> Enum.join("\n")

        if String.ends_with?(updated, "\n"), do: updated, else: updated <> "\n"
    end
  end

  @doc "Computes concise added/removed diff rows between previous and proposed `todo.md` contents."
  def diff_todo_lines(previous, proposed)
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

  def diff_todo_lines(_, _), do: []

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
          if String.contains?(line, tag), do: line, else: "#{String.trim_trailing(line)} (#{tag})"

        updated = lines |> List.replace_at(line_index, updated_line) |> Enum.join("\n")
        write_todo(workspace, updated, opts)
    end
  end

  @doc """
  Uses the workspace Conversation model to propose an updated `todo.md` from a
  natural-language instruction (falling back cleanly to appending a new task item when offline).
  """
  def ai_edit_todo(%Workspace{} = workspace, instruction, opts \\ [])
      when is_binary(instruction) do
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

      {:error, _} ->
        fallback = String.trim_trailing(previous) <> "\n- [ ] #{String.trim(instruction)}\n"
        {:ok, %{previous: previous, proposed: fallback, model: "deterministic"}}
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
            RuntimeConfig.atomic_write_private!(path, content)
            Workspaces.broadcast(workspace.id, {:workspace_doc_updated, workspace.id, kind})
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
