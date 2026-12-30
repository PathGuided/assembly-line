defmodule FactoryHarnessUi.Architecture.Citations do
  @moduledoc false

  # Accept both checkout-relative inline references and local Markdown links
  # relative to the guide. Only approved paths become navigable citations.
  @reference ~r/(?:`([^`\r\n]+?)|\(([^()\r\n]+?)|(?:^|\s)([\w.\/-]+))(?::|#L)([1-9]\d{0,7})(?=$|[\s`),.\-;])/mu

  def extract(content, allowed, guide \\ nil) do
    for [_, inline, link, bare, number] <- Regex.scan(@reference, content),
        path = resolve(inline, link, bare, guide),
        line = String.to_integer(number),
        limit = Map.get(allowed, path),
        limit == :unbounded or line <= limit,
        uniq: true do
      %{path: path, line: line}
    end
    |> Enum.take(24)
  end

  defp resolve(inline, _, _, _) when inline != "", do: inline
  defp resolve(_, "", bare, _), do: bare

  defp resolve(_, link, _, guide) do
    if Path.type(link) == :relative and not String.contains?(link, ":") do
      base = if guide, do: Path.dirname(guide), else: "."
      Path.expand(link, Path.join("/checkout", base)) |> Path.relative_to("/checkout")
    end
  end
end
