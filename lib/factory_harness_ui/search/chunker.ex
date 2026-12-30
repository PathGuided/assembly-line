defmodule FactoryHarnessUi.Search.Chunker do
  @moduledoc false

  @max_chars 1_200

  @doc """
  Splits `text` into chunks of at most 1200 graphemes.

  Chunks break at Markdown headings and blank lines. Any block longer than
  the limit splits at the last whitespace within the limit, or at the limit
  when it has no whitespace.
  """
  @spec chunk(String.t()) :: [String.t()]
  def chunk(text) when is_binary(text) do
    if String.valid?(text) do
      text
      |> split_blocks()
      |> Enum.flat_map(&split_long_block/1)
      |> Enum.reject(&(String.trim(&1) == ""))
    else
      []
    end
  end

  def chunk(_), do: []

  defp split_blocks(text) do
    lines = String.split(text, ~r/\r?\n/u, trim: false)

    {blocks, current} =
      Enum.reduce(lines, {[], []}, fn line, {blocks, current} ->
        cond do
          String.trim(line) == "" ->
            {flush_block(blocks, current), []}

          heading?(line) ->
            {[String.trim(line) | flush_block(blocks, current)], []}

          true ->
            {blocks, [line | current]}
        end
      end)

    flush_block(blocks, current)
    |> Enum.reverse()
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp flush_block(blocks, []), do: blocks
  defp flush_block(blocks, current), do: [Enum.join(Enum.reverse(current), "\n") | blocks]

  defp heading?(line) do
    Regex.match?(~r/^\s{0,3}\#{1,6}(?:\s|$)/u, line)
  end

  defp split_long_block(block) when byte_size(block) == 0, do: []

  defp split_long_block(block) do
    if String.length(block) <= @max_chars do
      [block]
    else
      block
      |> String.graphemes()
      |> do_split_long([])
    end
  end

  defp do_split_long([], acc), do: Enum.reverse(acc)

  defp do_split_long(graphemes, acc) do
    {head, tail} = Enum.split(graphemes, @max_chars)

    if tail == [] do
      chunk = head |> Enum.join() |> String.trim()
      acc = if chunk == "", do: acc, else: [chunk | acc]
      Enum.reverse(acc)
    else
      split_index = last_whitespace_index(head)

      {chunk_graphemes, rest} =
        if split_index && split_index > 0 do
          {Enum.take(head, split_index), Enum.drop(head, split_index + 1) ++ tail}
        else
          {head, tail}
        end

      chunk = chunk_graphemes |> Enum.join() |> String.trim()
      acc = if chunk == "", do: acc, else: [chunk | acc]
      do_split_long(drop_leading_whitespace(rest), acc)
    end
  end

  defp drop_leading_whitespace([grapheme | rest] = list) do
    if Regex.match?(~r/^\s$/u, grapheme), do: drop_leading_whitespace(rest), else: list
  end

  defp drop_leading_whitespace([]), do: []

  defp last_whitespace_index(graphemes) do
    graphemes
    |> Enum.with_index()
    |> Enum.reduce(nil, fn {g, idx}, acc ->
      if Regex.match?(~r/^\s$/u, g), do: idx, else: acc
    end)
  end
end
