defmodule FactoryHarnessUi.SpecFiles do
  @moduledoc """
  Manages per-thread spec folders on disk under the configured `:state_dir`.

  All file operations validate filenames strictly to prevent path traversal.
  """

  alias FactoryHarnessUi.Threads.Thread

  @type file_entry :: %{
          name: String.t(),
          path: String.t(),
          size: non_neg_integer(),
          updated_at: DateTime.t() | nil
        }

  @spec state_dir() :: String.t()
  def state_dir do
    Application.get_env(
      :factory_harness_ui,
      :state_dir,
      Path.expand("~/.local/state/factory-harness-ui")
    )
    |> Path.expand()
  end

  @spec thread_spec_dir(integer() | String.t(), String.t()) :: String.t()
  def thread_spec_dir(workspace_id, slug) do
    Path.join([state_dir(), "workspaces", to_string(workspace_id), "threads", slug, "spec"])
  end

  @spec spec_path(Thread.t() | String.t()) :: String.t()
  def spec_path(thread_or_dir) do
    Path.join(resolve_dir(thread_or_dir), "spec.md")
  end

  @spec ensure_dir(Thread.t() | String.t()) :: {:ok, String.t()} | {:error, File.posix()}
  def ensure_dir(thread_or_dir) do
    dir = resolve_dir(thread_or_dir)

    case File.mkdir_p(dir) do
      :ok -> {:ok, dir}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Lists all `.md` files in the thread's spec directory, ordered:
  1. `spec.md`
  2. Standard thread knowledge files (`summary.md`, `notes.md`, `todo.md`)
  3. `proposal.md`
  4. `critique.md`
  5. Any other `.md` files alphabetically.
  """
  @spec list_files(Thread.t() | String.t()) :: [file_entry()]
  def list_files(thread_or_dir) do
    dir = resolve_dir(thread_or_dir)

    with false <- link?(dir),
         {:ok, entries} <- File.ls(dir) do
      entries
      |> Enum.filter(&markdown_file?(dir, &1))
      |> Enum.sort_by(&file_sort_key/1)
      |> Enum.map(fn name ->
        full_path = Path.join(dir, name)
        build_entry(name, full_path)
      end)
    else
      _ -> []
    end
  end

  @doc """
  Returns `true` ONLY when `spec.md` exists in the thread's `spec_dir`
  and contains non-whitespace content. A thread description/blurb is not a spec.
  """
  @spec spec_ready?(Thread.t() | String.t()) :: boolean()
  def spec_ready?(thread_or_dir), do: artifact_ready?(thread_or_dir, "spec.md")

  @spec artifact_ready?(Thread.t() | String.t(), String.t()) :: boolean()
  def artifact_ready?(thread_or_dir, filename) do
    case read_file(thread_or_dir, filename) do
      {:ok, content} ->
        String.valid?(content) and not String.contains?(content, <<0>>) and
          String.trim(content) != ""

      {:error, _} ->
        false
    end
  end

  @spec file_exists?(Thread.t() | String.t(), String.t()) :: boolean()
  def file_exists?(thread_or_dir, filename) do
    case safe_path(thread_or_dir, filename) do
      {:ok, path} -> File.regular?(path)
      {:error, _} -> false
    end
  end

  @spec read_file(Thread.t() | String.t(), String.t()) ::
          {:ok, binary()} | {:error, :invalid_filename | File.posix()}
  def read_file(thread_or_dir, filename), do: read_file(thread_or_dir, filename, :all)

  def read_file(thread_or_dir, filename, limit)
      when limit == :all or (is_integer(limit) and limit > 0) do
    with {:ok, path} <- safe_path(thread_or_dir, filename),
         {:ok, %File.Stat{type: :regular, size: size}} <- File.lstat(path) do
      if limit == :all do
        File.read(path)
      else
        case File.open(path, [:raw, :read, :binary], &:file.read(&1, min(limit, size) + 1)) do
          {:ok, {:ok, bytes}} when byte_size(bytes) > limit -> {:error, :too_large}
          {:ok, {:ok, bytes}} when byte_size(bytes) != size -> {:error, :eagain}
          {:ok, :eof} -> {:ok, ""}
          {:ok, result} -> result
          error -> error
        end
      end
    else
      {:ok, _} -> {:error, :invalid_filename}
      error -> error
    end
  end

  @spec write_file(Thread.t() | String.t(), String.t(), iodata()) ::
          {:ok, String.t()} | {:error, :invalid_filename | File.posix()}
  def write_file(thread_or_dir, filename, content),
    do: write_file(thread_or_dir, filename, content, :replace)

  def write_file(thread_or_dir, "summary.md", content, {:replace, expected})
      when is_binary(expected),
      do: replace_summary(thread_or_dir, content, expected)

  def write_file(thread_or_dir, "summary.md", content, :replace),
    do: replace_summary(thread_or_dir, content, :any)

  def write_file(thread_or_dir, filename, content, mode) when mode in [:create, :replace],
    do: do_write_file(thread_or_dir, filename, content, mode)

  # Serialize refreshes with local and shared editor replacements. Creation
  # already uses an exclusive link and cannot replace an existing summary.
  defp replace_summary(thread_or_dir, content, expected) do
    with {:ok, path} <- safe_path(thread_or_dir, "summary.md") do
      :global.trans(
        {{__MODULE__, path}, self()},
        fn ->
          if expected == :any or read_file(thread_or_dir, "summary.md") == {:ok, expected},
            do: do_write_file(thread_or_dir, "summary.md", content, :replace),
            else: {:error, :stale}
        end,
        [node()]
      )
    end
  end

  defp do_write_file(thread_or_dir, filename, content, mode) do
    with {:ok, path} <- safe_path(thread_or_dir, filename),
         {:ok, _dir} <- ensure_dir(thread_or_dir),
         :ok <- publish_file(path, content, mode) do
      {:ok, path}
    end
  end

  @doc """
  Appends a Markdown snippet to a strictly validated `.md` file inside the
  thread's artifact directory, creating the file if missing and inserting a
  clean separator when appending to existing non-empty content.
  """
  @spec append_to_file(Thread.t() | String.t(), String.t(), String.t()) ::
          {:ok, String.t()} | {:error, :invalid_filename | :empty_content | File.posix()}
  def append_to_file(thread_or_dir, filename, markdown_chunk)
      when is_binary(filename) and is_binary(markdown_chunk) do
    chunk = String.trim(markdown_chunk)

    cond do
      chunk == "" ->
        {:error, :empty_content}

      not markdown_filename?(filename) ->
        {:error, :invalid_filename}

      true ->
        with {:ok, _path} <- safe_path(thread_or_dir, filename) do
          next_content =
            case read_file(thread_or_dir, filename) do
              {:ok, existing} ->
                trimmed_existing = String.trim(existing)

                if trimmed_existing == "" do
                  chunk <> "\n"
                else
                  trimmed_existing <> "\n\n---\n\n" <> chunk <> "\n"
                end

              {:error, :enoent} ->
                chunk <> "\n"

              {:error, reason} ->
                {:error, reason}
            end

          case next_content do
            {:error, _} = err -> err
            content -> write_file(thread_or_dir, filename, content, :replace)
          end
        end
    end
  end

  def append_to_file(_thread_or_dir, _filename, _markdown_chunk),
    do: {:error, :invalid_filename}

  @doc """
  Creates a new `.md` note inside the thread's artifact directory without
  clobbering an existing file. Automatically appends `.md` if omitted.
  """
  @spec create_note(Thread.t() | String.t(), String.t(), iodata()) ::
          {:ok, String.t()} | {:error, :invalid_filename | File.posix()}
  def create_note(thread_or_dir, filename, initial_content \\ "")

  def create_note(thread_or_dir, filename, initial_content) when is_binary(filename) do
    trimmed = String.trim(filename)

    normalized =
      cond do
        trimmed == "" ->
          ""

        String.contains?(trimmed, ["/", "\\", "..", <<0>>]) or String.starts_with?(trimmed, ".") ->
          trimmed

        markdown_filename?(trimmed) ->
          trimmed

        true ->
          trimmed <> ".md"
      end

    if markdown_filename?(normalized) do
      write_file(thread_or_dir, normalized, initial_content, :create)
    else
      {:error, :invalid_filename}
    end
  end

  def create_note(_thread_or_dir, _filename, _initial_content), do: {:error, :invalid_filename}

  defp markdown_filename?(filename) when is_binary(filename) do
    String.ends_with?(String.downcase(filename), ".md") and byte_size(filename) > 3
  end

  @spec delete_file(Thread.t() | String.t(), String.t()) ::
          :ok | {:error, :invalid_filename | File.posix()}
  def delete_file(thread_or_dir, filename) do
    with {:ok, path} <- safe_path(thread_or_dir, filename) do
      File.rm(path)
    end
  end

  @doc """
  Validates `filename` and resolves it strictly inside the thread's spec directory.
  Rejects directory separators, `..`, null bytes, hidden files, and empty names.
  """
  @spec safe_path(Thread.t() | String.t(), term()) ::
          {:ok, String.t()} | {:error, :invalid_filename}
  def safe_path(thread_or_dir, filename) when is_binary(filename) do
    dir = Path.expand(resolve_dir(thread_or_dir))

    cond do
      filename == "" ->
        {:error, :invalid_filename}

      String.contains?(filename, ["/", "\\", "..", <<0>>]) ->
        {:error, :invalid_filename}

      String.starts_with?(filename, ".") ->
        {:error, :invalid_filename}

      Path.basename(filename) != filename ->
        {:error, :invalid_filename}

      true ->
        candidate = Path.expand(filename, dir)

        if Path.dirname(candidate) == dir and not link?(dir) and not link?(candidate) do
          {:ok, candidate}
        else
          {:error, :invalid_filename}
        end
    end
  end

  def safe_path(_thread_or_dir, _filename), do: {:error, :invalid_filename}

  defp link?(path), do: match?({:ok, %{type: :symlink}}, File.lstat(path))

  # Rename a fresh sibling so a link swapped in during a save is never written through.
  defp publish_file(path, content, mode) do
    temp = Path.join(Path.dirname(path), ".save-#{Ecto.UUID.generate()}")

    with {:ok, file} <- File.open(temp, [:write, :binary, :exclusive]) do
      try do
        result = with :ok <- File.chmod(temp, 0o600), do: IO.binwrite(file, content)
        closed = File.close(file)

        with :ok <- result, :ok <- closed do
          # A new draft must never clobber a file saved elsewhere while the editor was open.
          case mode do
            :create -> File.ln(temp, path)
            :replace -> File.rename(temp, path)
          end
        end
      after
        File.rm(temp)
      end
    end
  end

  defp resolve_dir(%Thread{spec_dir: spec_dir}), do: spec_dir
  defp resolve_dir(dir) when is_binary(dir), do: dir

  defp file_sort_key("spec.md"), do: {0, "spec.md", "spec.md"}
  defp file_sort_key("summary.md"), do: {1, "summary.md", "summary.md"}
  defp file_sort_key("notes.md"), do: {2, "notes.md", "notes.md"}
  defp file_sort_key("todo.md"), do: {3, "todo.md", "todo.md"}
  defp file_sort_key("proposal.md"), do: {4, "proposal.md", "proposal.md"}
  defp file_sort_key("critique.md"), do: {5, "critique.md", "critique.md"}
  defp file_sort_key(name), do: {6, String.downcase(name), name}

  defp markdown_file?(dir, name) do
    String.ends_with?(String.downcase(name), ".md") and file_exists?(dir, name)
  end

  defp build_entry(name, full_path) do
    case File.stat(full_path, time: :posix) do
      {:ok, %File.Stat{size: size, mtime: mtime}} ->
        updated_at =
          case DateTime.from_unix(mtime) do
            {:ok, dt} -> dt
            _ -> nil
          end

        %{name: name, path: full_path, size: size, updated_at: updated_at}

      {:error, _} ->
        %{name: name, path: full_path, size: 0, updated_at: nil}
    end
  end
end
