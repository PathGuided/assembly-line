defmodule FactoryHarnessUi.Architecture.Snapshot do
  @moduledoc "Pin the default branch without fetching into or reading edits from the user's checkout."

  alias FactoryHarnessUi.{Architecture, RuntimeConfig}
  alias FactoryHarnessUi.Architecture.Store
  alias FactoryHarnessUi.WorkspaceFiles.{Git, Paths}

  @network ["-c", "core.sshCommand=ssh -oBatchMode=yes"] ++
             ~w(-c protocol.allow=never -c protocol.https.allow=always -c protocol.ssh.allow=always -c protocol.file.allow=always)
  @max_size 1_048_576
  @max_excerpt 48_000
  @excluded ~w(node_modules vendor dist build _build deps target coverage .next .nuxt .gradle __pycache__)

  def source(%{root: root, run_id: nil}) do
    case Git.run(root, ~w(remote get-url origin)) do
      {:ok, output} ->
        url = String.trim_trailing(output)

        if Regex.match?(
             ~r"^(?:https://[^/@\s]+/|ssh://(?:git@)?[^/\s]+/|git@[\w.-]+:|/)[^\s?#]+$",
             url
           ) do
          {:ok, {:origin, url}}
        else
          {:error, :unsupported_origin}
        end

      _ ->
        with {:ok, names} <- Git.run(root, ~w(remote)),
             false <- "origin" in String.split(names),
             branch when is_binary(branch) <-
               Enum.find(
                 ~w(main master),
                 &match?(
                   {:ok, _},
                   Git.run(root, ["show-ref", "--verify", "--quiet", "refs/heads/" <> &1])
                 )
               ) do
          {:ok, {:local, branch}}
        else
          _ -> {:error, :no_default}
        end
    end
  end

  def source(_), do: {:error, :no_default}
  def label({:origin, url}), do: "Default branch of " <> url
  def label({:local, branch}), do: "Local " <> branch

  def tip(c, {:local, branch}) do
    with {:ok, out} <-
           Git.run(c.root, ["rev-parse", "--verify", "refs/heads/" <> branch <> "^{commit}"]) do
      revision(String.trim(out), branch)
    end
  end

  def tip(c, {:origin, url}) do
    dir = init(c)

    with {:ok, out} <-
           Git.run(
             dir,
             @network ++ ["ls-remote", "--symref", "--", url, "HEAD"],
             [0],
             8192,
             30_000
           ),
         [_, branch, sha] <-
           Regex.run(~r/^ref: refs\/heads\/([^\s]+)\tHEAD\n([a-f0-9]+)\tHEAD$/m, out) do
      revision(sha, branch)
    else
      _ -> {:error, :remote}
    end
  end

  defp revision(sha, branch) do
    if Regex.match?(~r/\A(?:[a-f0-9]{40}|[a-f0-9]{64})\z/, sha),
      do: {:ok, %{"commit" => sha, "branch" => branch}},
      else: {:error, :git_failed}
  end

  def discard(c), do: File.rm_rf(Path.join(Store.directory(c), "snapshot"))

  defp init(c) do
    dir = RuntimeConfig.ensure_state_dir!(Path.join(Store.directory(c), "snapshot"))

    unless File.dir?(Path.join(dir, ".git")) do
      {:ok, _} = Git.run(dir, ~w(init -q --template=))
    end

    dir
  end

  def files(c, source, %{"commit" => sha, "branch" => branch}) do
    dir = init(c)

    url =
      case source do
        {:local, _} -> c.root
        {:origin, url} -> url
      end

    with {:ok, _} <-
           Git.run(
             dir,
             @network ++
               ~w(fetch --quiet --no-tags --no-recurse-submodules --depth=1 --) ++
               [url, "refs/heads/" <> branch],
             [0],
             8192,
             120_000
           ),
         {:ok, result} <- Git.run(dir, ~w(rev-parse FETCH_HEAD)),
         true <- String.trim(result) == sha,
         {:ok, raw} <- Git.run(dir, ["ls-tree", "-rlz", sha], [0], 32_000_000) do
      entries =
        for entry <- :binary.split(raw, <<0>>, [:global]),
            [head, path] <- [:binary.split(entry, "\t")],
            ["100" <> _, "blob", oid, size] <- [String.split(head)],
            :ok == Paths.allowed?(path),
            not Enum.any?(Path.split(path), &(String.downcase(&1) in @excluded)),
            do: {path, oid, String.to_integer(size)}

      # Only materialize ignore rules. Reading blobs by ID bypasses checkout filters and symlinks.
      try do
        cleanup(dir)

        for {path, oid, size} <- entries, Path.basename(path) == ".gitignore" do
          true = size <= @max_size
          {:ok, bytes} = Git.run(dir, ["cat-file", "blob", oid])
          dest = Path.join(dir, path)
          File.mkdir_p!(Path.dirname(dest))
          File.write!(dest, bytes)
        end

        candidates =
          for {path, oid, size} <- entries,
              Architecture.source?(path) and size in 1..@max_size,
              not String.contains?(path, [".min.", ".generated.", "\x60"]),
              do: {path, oid}

        with {:ok, ignored} <- Git.ignored(dir, Enum.map(candidates, &elem(&1, 0))) do
          {:ok, dir, Map.new(candidates) |> Map.drop(MapSet.to_list(ignored))}
        end
      after
        cleanup(dir)
      end
    else
      _ -> {:error, :snapshot}
    end
  end

  defp cleanup(dir) do
    for file <- File.ls!(dir), file != ".git", do: File.rm_rf!(Path.join(dir, file))
  end

  def excerpt(dir, path, oid) do
    {:ok, text} = Git.run(dir, ["cat-file", "blob", oid], [0], @max_size)
    head = binary_part(text, 0, min(2048, byte_size(text)))

    if String.valid?(text) and not String.contains?(text, <<0>>) and
         not Regex.match?(~r/@generated|auto-generated|code generated .*do not edit/i, head) and
         String.trim(text) != "" do
      part = binary_part(text, 0, min(@max_excerpt, byte_size(text)))

      valid =
        case :unicode.characters_to_binary(part) do
          {:incomplete, prefix, _} -> prefix
          bytes -> bytes
        end

      %{"path" => path, "text" => valid, "trimmed" => byte_size(text) > byte_size(valid)}
    end
  end
end
