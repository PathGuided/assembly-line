defmodule FactoryHarnessUi.Design.HtmlDiffTest do
  # Run alone: mix test test/factory_harness_ui/design/html_diff_test.exs --only html_diff
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Design.HtmlDiff

  @moduletag :html_diff

  defp text(lines), do: Enum.join(lines, "\n") <> "\n"
  defp numbered(range), do: Enum.map(range, &"line #{&1}")

  describe "change/2" do
    test "names which of the screen's files differ from the baseline" do
      base = %{html: "a", guide: "g"}

      assert HtmlDiff.change(base, %{html: "b", guide: "h"}) == :both
      assert HtmlDiff.change(base, %{html: "b", guide: "g"}) == :screen
      assert HtmlDiff.change(base, %{html: "a", guide: "h"}) == :guide
      assert HtmlDiff.change(base, %{html: "a", guide: "g"}) == :none
    end

    test "a guide that appears is a guide change" do
      assert HtmlDiff.change(%{html: "a", guide: nil}, %{html: "a", guide: "g"}) == :guide
    end
  end

  describe "diff/2" do
    test "an edit in the middle yields one hunk with three context lines and line numbers" do
      old = numbered(1..20)
      new = List.replace_at(old, 9, "changed")

      assert %{added: 1, removed: 1, hunks: [hunk]} = HtmlDiff.diff(text(old), text(new))

      assert %{old_start: 7, old_count: 7, new_start: 7, new_count: 7} = hunk

      assert hunk.lines == [
               {:context, 7, 7, "line 7"},
               {:context, 8, 8, "line 8"},
               {:context, 9, 9, "line 9"},
               {:removed, 10, nil, "line 10"},
               {:added, nil, 10, "changed"},
               {:context, 11, 11, "line 11"},
               {:context, 12, 12, "line 12"},
               {:context, 13, 13, "line 13"}
             ]
    end

    test "an insertion shifts the new line numbers after it" do
      old = numbered(1..10)
      new = List.insert_at(old, 5, "inserted")

      assert %{added: 1, removed: 0, hunks: [hunk]} = HtmlDiff.diff(text(old), text(new))
      assert %{old_start: 3, old_count: 6, new_start: 3, new_count: 7} = hunk
      assert {:added, nil, 6, "inserted"} in hunk.lines
      assert {:context, 6, 7, "line 6"} in hunk.lines
    end

    test "two distant edits yield two hunks" do
      old = numbered(1..40)
      new = old |> List.replace_at(4, "first") |> List.replace_at(34, "second")

      assert %{added: 2, removed: 2, hunks: [one, two]} = HtmlDiff.diff(text(old), text(new))
      assert one.old_start == 2
      assert two.old_start == 32
    end

    test "edits within six lines of each other share one hunk" do
      old = numbered(1..40)
      new = old |> List.replace_at(9, "a") |> List.replace_at(16, "b")

      assert %{hunks: [_one]} = HtmlDiff.diff(text(old), text(new))
    end

    test "identical inputs yield no hunks" do
      same = text(numbered(1..5))
      assert HtmlDiff.diff(same, same) == %{added: 0, removed: 0, hunks: []}
    end

    test "a displayed line over 400 characters is cut with an ellipsis" do
      long = String.duplicate("A", 5_000)

      assert %{hunks: [%{lines: [{:added, nil, 1, shown}]}]} = HtmlDiff.diff("", long)
      assert String.length(shown) == 401
      assert String.ends_with?(shown, "…")
    end

    test "a side over 20,000 lines is not compared" do
      big = text(numbered(1..20_001))

      assert HtmlDiff.diff(big, "x\n") == :too_large
      assert HtmlDiff.diff("x\n", big) == :too_large
      at_limit = numbered(1..20_000)
      edited = List.replace_at(at_limit, -1, "x")
      assert %{added: 1, removed: 1} = HtmlDiff.diff(text(at_limit), text(edited))
    end
  end
end
