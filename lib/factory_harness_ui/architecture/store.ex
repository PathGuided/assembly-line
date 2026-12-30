defmodule FactoryHarnessUi.Architecture.Store do
  @moduledoc false

  alias FactoryHarnessUi.{RuntimeConfig, SpecFiles}

  def directory(checkout) do
    key = digest({checkout.workspace_id, checkout.id, checkout.run_id, checkout.root})
    Path.join([SpecFiles.state_dir(), "architecture", key])
  end

  def digest(value) do
    :crypto.hash(:sha256, :erlang.term_to_binary(value)) |> Base.encode16(case: :lower)
  end

  def load(checkout, id) do
    with {:ok, raw} <- File.read(path(checkout, id)),
         {:ok, record} <- Jason.decode(raw) do
      case record do
        %{"enabled" => _} when id == "automatic-analysis" -> record
        %{"fingerprint" => _, "failed" => _} -> record
        _ -> %{"failed" => true}
      end
    else
      {:error, :enoent} -> nil
      _ -> %{"failed" => true}
    end
  end

  def save(checkout, id, record) do
    target = path(checkout, id)
    temp = target <> "." <> Ecto.UUID.generate()
    RuntimeConfig.ensure_state_dir!(directory(checkout))

    try do
      with :ok <- File.write(temp, Jason.encode!(record), [:exclusive]),
           :ok <- File.rename(temp, target) do
        :ok
      else
        _ -> {:error, :storage}
      end
    after
      File.rm(temp)
    end
  rescue
    _ -> {:error, :storage}
  end

  defp path(checkout, id), do: Path.join(directory(checkout), digest(id) <> ".json")
end
