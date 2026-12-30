defmodule FactoryHarnessUi.Design.CanvasLayout do
  @moduledoc "Persist an optional display order without changing the package manifest."
  alias FactoryHarnessUi.{DesignArtifacts, Repo}
  alias FactoryHarnessUi.Design.Revisions

  @max_bytes 8192

  def load(path, screens) do
    with {:ok, file} <- layout_file(path),
         {:ok, data, digest} when is_binary(data) <- read(file) do
      case Jason.decode(data) do
        {:ok, %{"order" => order}} when is_list(order) -> {apply_order(screens, order), digest}
        _ -> {screens, digest}
      end
    else
      _ -> {screens, nil}
    end
  end

  def apply_order(screens, order) do
    positions = order |> Enum.uniq() |> Enum.with_index() |> Map.new()
    Enum.sort_by(screens, &Map.get(positions, &1.id, map_size(positions)))
  end

  def save(path, ids, expected) do
    with {:ok, file} <- layout_file(path),
         true <- is_list(ids) and length(ids) <= 128 and Enum.all?(ids, &valid_id?/1),
         {:ok, data} <- Jason.encode(%{version: 1, order: Enum.uniq(ids)}),
         true <- byte_size(data) <= @max_bytes do
      Repo.transact(
        fn ->
          with {:ok, _, ^expected} <- read(file) do
            case ids do
              [] when is_nil(expected) ->
                {:ok, nil}

              [] ->
                with :ok <- File.rm(file), do: {:ok, nil}

              _ ->
                with :ok <- Revisions.atomic_write(file, data, &File.rename(&1, file)),
                     do: {:ok, Revisions.digest(data)}
            end
          else
            {:ok, _, _} -> {:error, :conflict}
            error -> error
          end
        end,
        mode: :immediate
      )
    else
      false -> {:error, :invalid_order}
      error -> error
    end
  end

  defp valid_id?(id), do: is_binary(id) and byte_size(id) in 1..255 and String.valid?(id)

  defp layout_file(path) when is_binary(path) and path != "" do
    with {:ok, root} <- DesignArtifacts.canonical_dir(path),
         do: {:ok, Path.join(root, "canvas-layout.json")}
  end

  defp layout_file(_), do: {:error, :not_found}

  defp read(file) do
    case File.lstat(file) do
      {:ok, %{type: :regular, size: size}} when size <= @max_bytes ->
        with {:ok, data} <- File.read(file), do: {:ok, data, Revisions.digest(data)}

      {:error, :enoent} ->
        {:ok, nil, nil}

      _ ->
        {:error, :forbidden}
    end
  end
end
