defmodule FactoryHarnessUi.Sync.HLC do
  @moduledoc "A sortable hybrid logical clock persisted with field versions."
  import Ecto.Query

  alias FactoryHarnessUi.Repo

  @clock_format ~r/\A[0-9]{16}#[0-9]{12}#[0-9a-f-]{36}\z/

  def next(workspace_id, device) do
    latest =
      Repo.one(
        from c in "sync_field_clocks", where: c.workspace_id == ^workspace_id, select: max(c.hlc)
      )

    now = System.system_time(:millisecond)

    {wall, counter} =
      case latest do
        <<previous::binary-size(16), "#", count::binary-size(12), "#", _::binary>> ->
          if String.to_integer(previous) >= now,
            do: {String.to_integer(previous), String.to_integer(count) + 1},
            else: {now, 0}

        _ ->
          {now, 0}
      end

    pad(wall, 16) <> "#" <> pad(counter, 12) <> "#" <> device
  end

  def valid?(clock, device) when is_binary(clock) and is_binary(device) do
    Regex.match?(@clock_format, clock) and String.ends_with?(clock, "#" <> device)
  end

  def valid?(_, _), do: false

  def wins?(workspace, entity, field, clock) do
    current =
      Repo.one(
        from c in "sync_field_clocks",
          where: c.workspace_id == ^workspace and c.entity_id == ^entity and c.field == ^field,
          select: c.hlc
      )

    is_nil(current) or clock > current
  end

  def remember(workspace, entity, fields, clock) when fields != [] do
    rows = Enum.map(fields, &%{workspace_id: workspace, entity_id: entity, field: &1, hlc: clock})

    Repo.insert_all("sync_field_clocks", rows,
      conflict_target: [:workspace_id, :entity_id, :field],
      on_conflict: {:replace, [:hlc]}
    )
  end

  def remember(_, _, [], _), do: :ok

  defp pad(number, length), do: number |> Integer.to_string() |> String.pad_leading(length, "0")
end
