defmodule FactoryHarnessUi.Design.LibraryFiles do
  @moduledoc """
  Confined, flat local stores for references, brand fonts and components.
  Paths start at a trusted package root or the configured application state
  directory. No child symlinks, including directory links, are followed.
  """

  alias FactoryHarnessUi.SpecFiles

  def workspace(id, collection)
      when is_integer(id) and id > 0 and collection in ["design-fonts", "design-components"] do
    {SpecFiles.state_dir(), ["workspaces", Integer.to_string(id), collection]}
  end

  def directory(store, create? \\ false)

  def directory({root, dirs}, create?) when is_binary(root) do
    with true <-
           Enum.all?(
             dirs,
             &(is_binary(&1) and (&1 == ".agents" or Regex.match?(~r/\A[a-zA-Z0-9_-]+\z/, &1)))
           ),
         :ok <- if(create?, do: File.mkdir_p(root), else: :ok),
         {:ok, %{type: :directory}} <- File.lstat(root) do
      Enum.reduce_while(dirs, {:ok, root}, fn dir, {:ok, parent} ->
        path = Path.join(parent, dir)
        if create?, do: File.mkdir(path)

        case File.lstat(path) do
          {:ok, %{type: :directory}} -> {:cont, {:ok, path}}
          _ -> {:halt, {:error, :unavailable}}
        end
      end)
    else
      _ -> {:error, :unavailable}
    end
  end

  def directory(_, _), do: {:error, :unavailable}

  def entries(store) do
    with {:ok, path} <- directory(store), {:ok, entries} <- File.ls(path) do
      Enum.sort(entries)
    else
      _ -> []
    end
  end

  def path(store, name, cap) do
    with true <- leaf?(name),
         {:ok, dir} <- directory(store),
         path = Path.join(dir, name),
         {:ok, %{type: :regular, size: size}} when size <= cap <- File.lstat(path) do
      {:ok, path}
    else
      _ -> {:error, :not_found}
    end
  end

  def read(store, name, cap) do
    with {:ok, path} <- path(store, name, cap), do: File.read(path)
  end

  def put(store, name, bytes, cap) do
    lock(store, fn ->
      if length(entries(store)) >= cap, do: {:error, :full}, else: create(store, name, bytes)
    end)
  end

  # Serialize cap checks and component index mutations for this local node.
  def lock(store, fun), do: :global.trans({{__MODULE__, store}, self()}, fun, [node()])

  def create(store, name, bytes) do
    with true <- leaf?(name), {:ok, dir} <- directory(store, true) do
      path = Path.join(dir, name)

      case File.write(path, bytes, [:exclusive]) do
        :ok -> {:ok, path}
        error -> error
      end
    else
      false -> {:error, :invalid_name}
      error -> error
    end
  end

  def delete(store, name, digest, cap) do
    with {:ok, path} <- path(store, name, cap),
         {:ok, bytes} <- File.read(path),
         true <- sha(bytes) == digest do
      File.rm(path)
    else
      _ -> {:error, :conflict}
    end
  end

  def sha(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

  def leaf?(name),
    do:
      is_binary(name) and
        Regex.match?(~r/\A[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}\.[a-z0-9]{2,5}\z/, name)
end
