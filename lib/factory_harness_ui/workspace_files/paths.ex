defmodule FactoryHarnessUi.WorkspaceFiles.Paths do
  @moduledoc false

  alias FactoryHarnessUi.WorkspaceFiles.Git

  @private ~w(.git .ssh .gnupg .aws .kube .npmrc .netrc .pypirc .git-credentials .docker .ds_store
    id_rsa id_dsa id_ecdsa id_ed25519 .htpasswd .pgpass .vault-token pi-sessions)
  @keys ~w(.pem .key .p12 .pfx .jks .keystore)

  def allowed?(path) do
    if is_binary(path) and byte_size(path) <= 4096 and String.valid?(path) and
         not String.match?(path, ~r/[\\\x00-\x1f\x7f]/) and
         Enum.all?(String.split(path, "/"), &safe_segment?/1) do
      :ok
    else
      {:error, :forbidden}
    end
  end

  defp safe_segment?(segment) do
    name = String.downcase(segment)

    name not in ["", ".", ".." | @private] and
      not String.starts_with?(name, [".env", ".workspace-save-"]) and
      not String.ends_with?(name, @keys) and
      not String.match?(name, ~r/^\.?(credentials?|secrets?|service[-_]account)([._-]|$)/)
  end

  def list(root, dir, mode \\ :checkout) do
    with :ok <- directory(root, dir, mode),
         {:ok, names} <- File.ls(Path.join(root, dir)),
         true <- length(names) <= 10_000 do
      children =
        for name <- names,
            path = Path.join(dir, name),
            :ok == allowed?(path),
            {:ok, stat} <- [File.lstat(Path.join(root, path))],
            stat.type == :regular or (stat.type == :directory and not nested?(root, path)),
            do: %{name: name, path: path, directory?: stat.type == :directory}

      with {:ok, ignored} <- ignored(root, Enum.map(children, & &1.path), mode),
           :ok <- directory(root, dir, mode) do
        {:ok,
         children
         |> Enum.reject(&MapSet.member?(ignored, &1.path))
         |> Enum.sort_by(&{not &1.directory?, String.downcase(&1.name), &1.name})}
      end
    else
      false -> {:error, :too_large}
      error -> error
    end
  end

  def entries(root, term \\ "") do
    with {:ok, names} <- Git.paths(root), true <- length(names) <= 100_000 do
      # For workspace-wide filename search, only walk directories containing
      # candidates. The explorer caches the full eligible list per checkout.
      files =
        names
        |> Enum.filter(
          &(String.valid?(&1) and (term == "" or String.contains?(String.downcase(&1), term)))
        )
        |> Enum.filter(&(allowed?(&1) == :ok))
        |> Enum.group_by(&Path.dirname/1)

      entries =
        for {dir, paths} <- files,
            :ok == parents(root, dir),
            path <- paths,
            {:ok, %{type: :regular} = stat} <- [File.lstat(Path.join(root, path), time: :posix)],
            do: {path, stat}

      {:ok, Enum.sort_by(entries, &elem(&1, 0))}
    else
      false -> {:error, :too_large}
      error -> error
    end
  end

  # A rename is visible only when both ends are eligible. Deleted files and
  # their parent directories may already be absent from the working tree.
  def changes(root, changes) do
    names =
      changes |> Enum.flat_map(&[&1.path, &1.old_path]) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    visible =
      Enum.filter(names, fn path ->
        with :ok <- allowed?(path),
             :ok <- parents(root, Path.dirname(path)),
             {:ok, %{type: :regular}} <- File.lstat(Path.join(root, path)) do
          true
        else
          {:error, :enoent} -> true
          _ -> false
        end
      end)

    with {:ok, ignored} <- Git.ignored(root, visible) do
      allowed = MapSet.difference(MapSet.new(visible), ignored)

      {:ok,
       Enum.filter(changes, fn change ->
         MapSet.member?(allowed, change.path) and
           (is_nil(change.old_path) or MapSet.member?(allowed, change.old_path))
       end)}
    end
  end

  def file(root, path, mode \\ :checkout) do
    with :ok <- allowed?(path),
         :ok <- parents(root, Path.dirname(path)),
         {:ok, %{type: :regular} = stat} <- File.lstat(Path.join(root, path), time: :posix),
         :ok <- visible(root, path, mode) do
      {:ok, stat}
    else
      {:ok, _} -> {:error, :forbidden}
      error -> error
    end
  end

  defp directory(root, "", _mode), do: parents(root, ".")

  defp directory(root, path, mode) do
    with :ok <- allowed?(path), :ok <- parents(root, path), do: visible(root, path, mode)
  end

  defp visible(root, path, mode) do
    with {:ok, ignored} <- ignored(root, [path], mode) do
      if MapSet.size(ignored) == 0, do: :ok, else: {:error, :forbidden}
    end
  end

  # A workspace can bind a plain directory. Only skip Git exclusions when
  # there is no Git metadata, never on a failed ignore check.
  defp ignored(root, paths, :workspace) do
    case File.lstat(Path.join(root, ".git")) do
      {:error, :enoent} -> {:ok, MapSet.new()}
      {:ok, %{type: type}} when type in [:directory, :regular] -> Git.ignored(root, paths)
      _ -> {:error, :forbidden}
    end
  end

  defp ignored(root, paths, :checkout), do: Git.ignored(root, paths)

  def parents(root, ".") do
    case File.lstat(root) do
      {:ok, %{type: :directory}} -> :ok
      _ -> {:error, :checkout_unavailable}
    end
  end

  def parents(root, path) do
    with :ok <- parents(root, Path.dirname(path)),
         {:ok, %{type: :directory}} <- File.lstat(Path.join(root, path)),
         false <- nested?(root, path) do
      :ok
    else
      {:error, _} = error -> error
      _ -> {:error, :forbidden}
    end
  end

  defp nested?(root, path), do: File.lstat(Path.join([root, path, ".git"])) != {:error, :enoent}
end
