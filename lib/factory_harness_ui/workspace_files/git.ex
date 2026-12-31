defmodule FactoryHarnessUi.WorkspaceFiles.Git do
  @moduledoc false

  @options ~w(--no-pager --no-optional-locks --git-dir=.git --work-tree=. -c core.fsmonitor=false -c core.hooksPath=/dev/null -c core.quotePath=false -c core.bigFileThreshold=1048576)
  @diff_options ~w(--no-color --no-ext-diff --no-textconv --ignore-submodules=all)

  def branch(root) do
    case run(root, ~w(symbolic-ref --short HEAD)) do
      {:ok, name} ->
        {:ok, String.trim_trailing(name)}

      _ ->
        with {:ok, sha} <- run(root, ~w(rev-parse --short HEAD)) do
          {:ok, "Detached " <> String.trim_trailing(sha)}
        end
    end
  end

  def paths(root) do
    with {:ok, paths} <- run(root, ~w(ls-files -z --cached --others --exclude-standard)),
         {:ok, ignored} <- run(root, ~w(ls-files -z --cached --ignored --exclude-standard)) do
      excluded = MapSet.new(fields(ignored))
      {:ok, paths |> fields() |> Enum.uniq() |> Enum.reject(&MapSet.member?(excluded, &1))}
    end
  end

  # --no-index applies ignore rules even to tracked files. Prefixing ./ also
  # keeps a filename beginning with a colon out of Git's pathspec syntax.
  def ignored(root, paths) do
    paths
    |> Enum.chunk_every(64)
    |> Enum.reduce_while({:ok, MapSet.new()}, fn batch, {:ok, ignored} ->
      args = Enum.map(batch, &("./" <> &1))

      case run(root, ~w(check-ignore --no-index --) ++ args, [0, 1]) do
        {:ok, out} ->
          entries = out |> String.split("\n", trim: true) |> Enum.map(&unquote_path/1)

          if Enum.all?(entries, &(&1 in batch)) do
            {:cont, {:ok, Enum.into(entries, ignored)}}
          else
            {:halt, {:error, :git_failed}}
          end

        error ->
          {:halt, error}
      end
    end)
  end

  defp unquote_path("./" <> path), do: path

  defp unquote_path("\"" <> _ = path) do
    case Jason.decode(path) do
      {:ok, "./" <> decoded} -> decoded
      _ -> nil
    end
  end

  defp unquote_path(_), do: nil

  def changes(root) do
    with {:ok, raw} <-
           run(
             root,
             ~w(status --porcelain=v1 -z --untracked-files=all --renames --ignore-submodules=all)
           ) do
      parse(fields(raw), [])
    end
  end

  defp fields(output), do: :binary.split(output, <<0>>, [:global, :trim_all])

  # Porcelain -z puts the destination first. A single file can have both a
  # staged rename and an unstaged modification to its new name.
  defp parse([], acc), do: {:ok, Enum.reverse(acc)}

  defp parse([<<x, y, 32, path::binary>> | tail], acc) do
    {old, tail} =
      if x in [?R, ?C] or y in [?R, ?C] do
        {List.first(tail), Enum.drop(tail, 1)}
      else
        {nil, tail}
      end

    entries =
      case <<x, y>> do
        "??" ->
          [change(path, :untracked, :untracked, nil)]

        pair when pair in ~w(DD AU UD UA DU AA UU) ->
          [change(path, :unstaged, :conflicted, nil)]

        _ ->
          for {group, code} <- [staged: x, unstaged: y], code != 32 do
            change(path, group, status(code), if(code in [?R, ?C], do: old))
          end
      end

    parse(tail, Enum.reverse(entries, acc))
  end

  defp parse(_, _), do: {:error, :git_failed}

  defp change(path, group, status, old),
    do: %{path: path, group: group, status: status, old_path: old}

  defp status(?A), do: :added
  defp status(?D), do: :deleted
  defp status(?R), do: :renamed
  defp status(?C), do: :copied
  defp status(?T), do: :type_changed
  defp status(_), do: :modified

  # Ask Git once per tracked group, then join the counts only to visible changes.
  def line_counts(root, group) when group in [:staged, :unstaged] do
    options = if group == :staged, do: ["--cached"], else: []
    args = ~w(diff --numstat -z --find-renames) ++ options ++ @diff_options

    case run(root, args) do
      {:ok, output} -> parse_counts(fields(output), %{})
      _ -> %{}
    end
  end

  defp parse_counts([], acc), do: acc

  defp parse_counts([row | rest], acc) do
    case :binary.split(row, "\t", [:global]) do
      [added, deleted, path] ->
        # A rename has an empty path field followed by two NUL-delimited paths.
        {path, rest} =
          case {path, rest} do
            {"", [_old, new | tail]} -> {new, tail}
            _ -> {path, rest}
          end

        parse_counts(rest, Map.put(acc, path, {count(added), count(deleted)}))

      _ ->
        parse_counts(rest, acc)
    end
  end

  defp count("-"), do: 0
  defp count(n), do: String.to_integer(n)

  def diff(root, %{group: group, path: path, old_path: old}) do
    {options, files, codes} =
      case group do
        :untracked -> {["--no-index"], ["/dev/null", path], [0, 1]}
        :staged -> {["--cached", "--find-renames"], Enum.reject([old, path], &is_nil/1), [0]}
        :unstaged -> {["--find-renames"], Enum.reject([old, path], &is_nil/1), [0]}
      end

    args =
      ["--literal-pathspecs", "diff"] ++ options ++ @diff_options ++ ["--unified=3", "--" | files]

    with {:ok, diff} <- run(root, args, codes, 1_048_576) do
      if String.valid?(diff), do: {:ok, diff}, else: {:error, :binary}
    end
  end

  # Avoid inherited repository overrides, optional index refreshes, external
  # diff tools and network access to missing objects in a partial clone.
  def run(root, args, codes \\ [0], limit \\ 8_388_608, timeout \\ 8_000) do
    ssh? = "fetch" in args or "ls-remote" in args

    unset =
      for name <- Map.keys(System.get_env()),
          name not in ~w(PATH HOME TMPDIR LANG XDG_CONFIG_HOME GIT_TERMINAL_PROMPT GIT_NO_LAZY_FETCH),
          name != "SSH_AUTH_SOCK" or not ssh?,
          do: {to_charlist(name), false}

    port =
      Port.open({:spawn_executable, System.find_executable("git")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        cd: root,
        args: @options ++ args,
        env: [{~c"GIT_TERMINAL_PROMPT", ~c"0"}, {~c"GIT_NO_LAZY_FETCH", ~c"1"} | unset]
      ])

    try do
      collect(port, codes, limit, System.monotonic_time(:millisecond) + timeout, [])
    after
      if Port.info(port), do: Port.close(port)
    end
  rescue
    _ -> {:error, :git_failed}
  end

  defp collect(port, codes, remaining, deadline, chunks) do
    receive do
      {^port, {:data, bytes}} when byte_size(bytes) <= remaining ->
        collect(port, codes, remaining - byte_size(bytes), deadline, [bytes | chunks])

      {^port, {:data, _}} ->
        {:error, :too_large}

      {^port, {:exit_status, code}} ->
        if code in codes,
          do: {:ok, chunks |> Enum.reverse() |> IO.iodata_to_binary()},
          else: {:error, :git_failed}
    after
      max(0, deadline - System.monotonic_time(:millisecond)) -> {:error, :timeout}
    end
  end
end
