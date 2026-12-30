defmodule FactoryHarnessUi.Design.HtmlDiff do
  @moduledoc """
  What changed in one design screen since a baseline, and a unified line diff
  of its HTML for the design page's settled outcome card.

  Pure functions over values the page already read; nothing here touches the
  workspace mount.
  """

  @context 3
  # Ceilings for a diff computed in a page task. A side over this many lines is
  # not compared (Myers is O((N + M) * D), so two large unrelated files would
  # hold the task for minutes), and a displayed line is cut because screens can
  # carry inline base64 images on one line.
  @max_lines 20_000
  @max_line_chars 400

  @type line ::
          {:context | :added | :removed, pos_integer() | nil, pos_integer() | nil, String.t()}
  @type hunk :: %{
          old_start: non_neg_integer(),
          old_count: non_neg_integer(),
          new_start: non_neg_integer(),
          new_count: non_neg_integer(),
          lines: [line()]
        }
  @type result ::
          :too_large | %{added: non_neg_integer(), removed: non_neg_integer(), hunks: [hunk()]}

  @doc """
  Which of a screen's two files differ from the baseline: `:both`, `:screen`
  (the HTML only), `:guide` (the guide only) or `:none`. Each side is
  `%{html: digest, guide: identity}`; a guide that appears or disappears is a
  change.
  """
  @spec change(map(), map()) :: :both | :screen | :guide | :none
  def change(%{html: old_html, guide: old_guide}, %{html: new_html, guide: new_guide}) do
    case {old_html != new_html, old_guide != new_guide} do
      {true, true} -> :both
      {true, false} -> :screen
      {false, true} -> :guide
      {false, false} -> :none
    end
  end

  @doc """
  Unified hunks with #{@context} lines of context between two texts, with old
  and new line numbers and the added/removed totals. `:too_large` when either
  side has more than #{@max_lines} lines.
  """
  @spec diff(String.t(), String.t()) :: result()
  def diff(old, new) when is_binary(old) and is_binary(new) do
    old_lines = lines(old)
    new_lines = lines(new)

    if length(old_lines) > @max_lines or length(new_lines) > @max_lines do
      :too_large
    else
      ops = old_lines |> List.myers_difference(new_lines) |> number()

      %{
        added: Enum.count(ops, &(elem(&1, 0) == :added)),
        removed: Enum.count(ops, &(elem(&1, 0) == :removed)),
        hunks: hunks(ops)
      }
    end
  end

  defp lines(""), do: []

  defp lines(text) do
    parts = String.split(text, ~r/\r?\n/)
    if List.last(parts) == "", do: Enum.drop(parts, -1), else: parts
  end

  defp number(edits) do
    {ops, _old, _new} =
      Enum.reduce(edits, {[], 1, 1}, fn {kind, lines}, acc ->
        Enum.reduce(lines, acc, fn line, {ops, o, n} ->
          case kind do
            :eq -> {[{:context, o, n, line} | ops], o + 1, n + 1}
            :del -> {[{:removed, o, nil, line} | ops], o + 1, n}
            :ins -> {[{:added, nil, n, line} | ops], o, n + 1}
          end
        end)
      end)

    Enum.reverse(ops)
  end

  # Each change claims the #{@context} lines around it; claims that touch or
  # overlap become one hunk.
  defp hunks(ops) do
    last = length(ops) - 1
    indexed = List.to_tuple(ops)

    ops
    |> Enum.with_index()
    |> Enum.reject(fn {op, _i} -> elem(op, 0) == :context end)
    |> Enum.reduce([], fn {_op, i}, ranges ->
      lo = max(i - @context, 0)
      hi = min(i + @context, last)

      case ranges do
        [{from, to} | rest] when lo <= to + 1 -> [{from, max(to, hi)} | rest]
        _other -> [{lo, hi} | ranges]
      end
    end)
    |> Enum.reverse()
    |> Enum.map(fn {from, to} ->
      lines = for i <- from..to, do: indexed |> elem(i) |> cut()
      old = for {_kind, o, _n, _text} <- lines, o, do: o
      new = for {_kind, _o, n, _text} <- lines, n, do: n

      %{
        old_start: List.first(old, 0),
        old_count: length(old),
        new_start: List.first(new, 0),
        new_count: length(new),
        lines: lines
      }
    end)
  end

  defp cut({kind, o, n, text}) when byte_size(text) <= @max_line_chars, do: {kind, o, n, text}

  defp cut({kind, o, n, text}) do
    head = String.slice(text, 0, @max_line_chars)
    {kind, o, n, if(head == text, do: text, else: head <> "…")}
  end
end
