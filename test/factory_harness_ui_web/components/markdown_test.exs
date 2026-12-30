defmodule FactoryHarnessUiWeb.Components.MarkdownTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias FactoryHarnessUiWeb.Markdown

  defp render_html(attrs) do
    render_component(&Markdown.markdown/1, Map.merge(%{content: "hello"}, attrs))
  end

  defp fragment(attrs) do
    attrs
    |> render_html()
    |> LazyHTML.from_fragment()
  end

  defp query(attrs, selector) do
    attrs |> fragment() |> LazyHTML.query(selector)
  end

  defp query_tags(attrs, selector), do: attrs |> query(selector) |> LazyHTML.tag()

  defp all_text(attrs), do: attrs |> fragment() |> LazyHTML.text()

  defp normalized_text(attrs) do
    attrs
    |> all_text()
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp attrs_map(node) do
    node |> LazyHTML.attributes() |> List.first() |> Map.new()
  end

  describe "blank content" do
    test "nil, empty and whitespace-only content emit nothing" do
      for content <- [nil, "", "   ", "\n\t  \n"] do
        assert render_html(%{content: content}) == ""
      end
    end

    test "non-string values fall back to inspect text" do
      assert all_text(%{content: 123}) == "123"
      assert all_text(%{content: %{a: 1}}) == "%{a: 1}"
    end

    test "non-blank content that converts to blank shows the escaped source" do
      source = "[x]: https://example.com"
      assert all_text(%{content: source}) == source
      assert query_tags(%{content: source}, "a") == []
    end
  end

  describe "worked examples" do
    test "inline formatting" do
      assert query_tags(%{content: "Use **bold**"}, "p strong") == ["strong"]
      assert all_text(%{content: "Use **bold**"}) == "Use bold"
    end

    test "headings are lowered to h4, h5 and h6" do
      attrs = %{content: "# A\n\n## B\n\n### C\n\n#### D"}
      assert all_text(attrs) =~ "A"
      assert LazyHTML.text(query(attrs, "h4")) == "A"
      assert LazyHTML.text(query(attrs, "h5")) == "B"
      assert length(query_tags(attrs, "h6")) == 2
      assert query_tags(attrs, "h1") == []
      assert query_tags(attrs, "h2") == []
      assert query_tags(attrs, "h3") == []
    end

    test "breaks default to true and can be disabled" do
      with_breaks = render_html(%{content: "one\ntwo"})
      assert with_breaks =~ "<br"

      without_breaks = %{content: "one\ntwo", breaks: false}
      assert query_tags(without_breaks, "br") == []
      assert normalized_text(without_breaks) == "one two"
    end

    test "links open in a new tab with safe rel" do
      attrs = %{content: "[docs](https://example.com)"}
      assert LazyHTML.attribute(query(attrs, "a"), "href") == ["https://example.com"]
      assert LazyHTML.attribute(query(attrs, "a"), "target") == ["_blank"]
      assert LazyHTML.attribute(query(attrs, "a"), "rel") == ["noopener noreferrer"]
      assert LazyHTML.text(query(attrs, "a")) == "docs"
    end

    test "http, https and mailto links are allowed case-insensitively" do
      attrs = %{content: "[a](HTTP://example.com) [b](mailto:a@b.c)"}
      assert length(query_tags(attrs, "a")) == 2
    end

    test "bare URLs become links with the same safe attributes" do
      attrs = %{content: "https://example.com/path"}
      assert LazyHTML.attribute(query(attrs, "a"), "href") == ["https://example.com/path"]
      assert LazyHTML.attribute(query(attrs, "a"), "target") == ["_blank"]
      assert LazyHTML.attribute(query(attrs, "a"), "rel") == ["noopener noreferrer"]
    end

    test "only the requested extensions are active" do
      source = ~s("quoted" -- :smile: $x$ [^1])
      attrs = %{content: source}
      assert all_text(attrs) == source
      assert query_tags(attrs, "img, script, style, .math") == []
    end

    test "relative links keep their inner formatting without an anchor" do
      attrs = %{content: "[**x**](lib/a.ex)"}
      assert query_tags(attrs, "a") == []
      assert all_text(attrs) == "x"
      assert query_tags(attrs, "strong") == ["strong"]
    end

    test "unsafe link destinations lose the anchor" do
      unsafe = [
        "javascript:alert(1)",
        "JaVaScRiPt:alert(1)",
        "&#106;avascript:alert(1)",
        "data:text/html,hi",
        "file:///tmp/x",
        "//host/path",
        "lib/a.ex",
        "#fragment",
        ""
      ]

      for destination <- unsafe do
        attrs = %{content: "[x](#{destination})"}
        assert query_tags(attrs, "a") == [], "expected no anchor for #{inspect(destination)}"
        assert all_text(attrs) == "x"
      end
    end

    test "images render alt text only and no img element" do
      attrs = %{content: "![alt](https://example.com/a.png)"}
      assert query_tags(attrs, "img") == []
      assert all_text(attrs) == "alt"
    end

    test "raw HTML renders as literal visible text" do
      source = ~s(<b phx-click="stop_run">x</b>)
      attrs = %{content: source}
      assert query_tags(attrs, "b") == []
      assert all_text(attrs) == source
    end

    test "raw HTML blocks and scripts render as literal text with line breaks" do
      block = "<div>\na\nb\n</div>"
      attrs = %{content: block}
      assert query_tags(attrs, "div div") == []
      assert all_text(attrs) == block

      script = "<script>alert(1)</script>"
      attrs2 = %{content: script}
      assert query_tags(attrs2, "script") == []
      assert all_text(attrs2) == script

      comment = "<!-- a comment -->"
      attrs3 = %{content: comment}
      assert all_text(attrs3) == comment
      assert query_tags(attrs3, "p") == []
    end

    test "Elixir and HEEx-looking text is left alone" do
      source = ~s({@secret} "quoted" -- :smile:)
      assert all_text(%{content: source}) == source

      for text <- ["{@name}", "<%= 1 + 1 %>", "<.link>"] do
        assert all_text(%{content: text}) == text
      end
    end

    test "GFM task lists render disabled checkboxes without names" do
      attrs = %{content: "- [ ] todo\n- [x] done"}
      inputs = query(attrs, "input")
      assert length(LazyHTML.tag(inputs)) == 2

      [first, second] = LazyHTML.attributes(inputs)
      first = Map.new(first)
      second = Map.new(second)

      assert first["type"] == "checkbox"
      assert Map.has_key?(first, "disabled")
      refute Map.has_key?(first, "name")
      refute Map.has_key?(first, "checked")
      assert Map.has_key?(second, "checked")
      assert all_text(attrs) =~ "todo"
      assert all_text(attrs) =~ "done"
    end

    test "ordered lists keep their start number" do
      attrs = %{content: "3. a\n4. b"}
      assert LazyHTML.attribute(query(attrs, "ol"), "start") == ["3"]
    end

    test "tables keep alignment attributes" do
      attrs = %{content: "| a | b |\n|:--|--:|\n| 1 | 2 |"}
      assert length(query_tags(attrs, "table")) == 1
      assert LazyHTML.attribute(query(attrs, "th"), "align") == ["left", "right"]
      assert LazyHTML.attribute(query(attrs, "td"), "align") == ["left", "right"]
    end

    test "fenced code has a language class and no highlighting or style" do
      attrs = %{content: "```elixir\ndef x, do: 1\n```"}
      code_attrs = attrs_map(query(attrs, "code"))

      assert code_attrs["class"] == "language-elixir"
      refute Map.has_key?(code_attrs, "style")
      assert query_tags(attrs, "span") == []
      assert LazyHTML.text(query(attrs, "code")) =~ "def x, do: 1"

      unclosed = %{content: "```elixir\nunclosed"}
      assert LazyHTML.text(query(unclosed, "code")) =~ "unclosed"
    end

    test "terminal mode renders Tailwind utilities and data-rs attributes with no legacy rs- classes" do
      source = """
      Check `foo()` in:

      ```elixir
      def ok, do: :ok
      ```

      | Col | Val |
      | --- | --- |
      | A   | 1   |
      """

      html = render_component(&Markdown.markdown/1, %{content: source, terminal: true})

      assert html =~ "data-rs-markdown"
      assert html =~ "data-rs-code-block"
      assert html =~ "data-rs-table-wrap"
      assert html =~ "bg-term-surface"
      assert html =~ "text-term-ink"
      refute Regex.match?(~r/class="[^"]*\brs-/, html)
    end
  end

  describe "attribute allowlist" do
    test "only allowlisted attributes appear inside the wrapper" do
      source = """
      # Title

      [docs](https://example.com) [bad](javascript:alert(1))

      | a | b |
      |:--|--:|
      | 1 | 2 |

      3. three

      - [x] done

      ```elixir
      def x, do: 1
      ```

      <div id="bad" style="color:red" onclick="x">raw</div>
      """

      nodes = query(%{content: source}, "div *")
      tags = LazyHTML.tag(nodes)
      assert "a" in tags
      attributes = LazyHTML.attributes(nodes)

      for {tag, attrs} <- Enum.zip(tags, attributes),
          {name, value} <- attrs do
        assert allowed_attribute?(tag, name, value),
               "unexpected attribute #{inspect(name)}=#{inspect(value)} on <#{tag}>"
      end

      assert query_tags(%{content: source}, "[id], [style], [onclick], [phx-click], [data-x]") ==
               []
    end
  end

  defp allowed_attribute?("a", name, _value), do: name in ["href", "target", "rel"]
  defp allowed_attribute?("ol", name, _value), do: name in ["start"]
  defp allowed_attribute?("code", "class", value), do: value =~ ~r/^language-[A-Za-z0-9_+.#-]+$/
  defp allowed_attribute?("code", _name, _value), do: false
  defp allowed_attribute?(tag, "align", _value) when tag in ["th", "td"], do: true

  defp allowed_attribute?("input", name, _value),
    do: name in ["type", "checked", "disabled"]

  defp allowed_attribute?(_tag, "class", value),
    do: value in ["whitespace-pre-wrap", "break-words"]

  defp allowed_attribute?(_tag, _name, _value), do: false

  @tag :readback
  test "spoken_summary handles worked examples and blank or omitted-only bodies" do
    assert Markdown.spoken_summary("Checks passed.") == "Checks passed."

    assert Markdown.spoken_summary("## Summary\n**Warning:** Do not deploy.\nThe build passed.") ==
             "Warning: Do not deploy. The build passed."

    body =
      "Background.\n\n## Summary\n0\n\n# tl;dr:\n- **Search** works offline\n\n### Details\nMore info."

    assert Markdown.spoken_summary(body) == "Search works offline."

    assert Markdown.spoken_summary(
             "See ![Private diagram](diagram.png)the [guide](https://example.org)."
           ) == "See the guide."

    assert Markdown.spoken_summary("0 failures. 2.5 seconds. More.") == "0 failures. 2.5 seconds."

    for body <- [
          "![Private diagram](diagram.png)",
          "<!-- private -->",
          "~~~\nsecret\n~~~",
          "0",
          " \t",
          "",
          nil,
          [],
          "Planning finished.",
          "  Planning finished.\n"
        ] do
      assert Markdown.spoken_summary(body) == nil,
             "expected #{inspect(body)} to be refused"
    end
  end

  @tag :readback
  test "substantive warnings sharing a diagnostic prefix are spoken" do
    for line <- [
          "Reading additional input from stdin will overwrite your draft.",
          "Warning: This thread is configured to ask a human for approval before deployment."
        ] do
      assert Markdown.spoken_summary(line <> "\nChecks passed.") == line <> " Checks passed."
    end
  end

  @tag :readback
  test "spoken_summary filters only narrow leading diagnostics and refuses codex banners" do
    diagnostics =
      "Warning: -c/--config for model_reasoning_effort is deprecated. Use --effort <LEVEL>.\n" <>
        "Reading additional input from stdin.\nChecks passed."

    assert Markdown.spoken_summary(diagnostics) == "Checks passed."

    with_blanks =
      "\n\nwarning: -c/--config for model_reasoning_effort is deprecated. Use --effort <LEVEL>.\n\n" <>
        "reading additional input from stdin\n\n" <>
        "warning: this thread is configured to ask a human for approval.\n\nChecks passed."

    assert Markdown.spoken_summary(with_blanks) == "Checks passed."
    assert Markdown.spoken_summary("Warning: Do not deploy.") == "Warning: Do not deploy."

    later =
      "Intro.\nwarning: -c/--config for model_reasoning_effort is deprecated. Use --effort <LEVEL>."

    assert Markdown.spoken_summary(later) ==
             "Intro. warning: -c/--config for model_reasoning_effort is deprecated."

    later_thread =
      "Reading notes.\nwarning: this thread is configured to ask a human for approval"

    assert Markdown.spoken_summary(later_thread) ==
             "Reading notes. warning: this thread is configured to ask a human for approval."

    banner = "OpenAI Codex v0.180.0 (research preview)\n--------\nworkdir: /tmp\nmodel: gpt-5\n"
    assert Markdown.spoken_summary(banner) == nil
    assert Markdown.spoken_summary("\n" <> banner) == nil
    assert Markdown.spoken_summary("Reading additional input from stdin.\n" <> banner) == nil

    assert Markdown.spoken_summary("OpenAI Codex v0.180.0\nworkdir: /tmp") ==
             "OpenAI Codex v0.180.0 workdir: /tmp."

    assert Markdown.spoken_summary(
             "Reading notes.\nwarning: this thread is configured to ask a human for approval"
           ) ==
             "Reading notes. warning: this thread is configured to ask a human for approval."

    assert Markdown.spoken_summary("Planning finished.\n") == nil
  end

  @tag :readback
  test "spoken_summary enforces byte, UTF-8 and NUL limits before parsing" do
    max = "OK." <> String.duplicate(" ", 65_533)
    assert byte_size(max) == 65_536
    assert Markdown.spoken_summary(max) == "OK."

    too_big = "OK." <> String.duplicate(" ", 65_534)
    assert byte_size(too_big) == 65_537
    assert Markdown.spoken_summary(too_big) == nil

    assert Markdown.spoken_summary(<<?O, ?K, ?., 0xFF>>) == nil
    assert Markdown.spoken_summary("OK.\0 hidden.") == nil
    assert Markdown.spoken_summary("\0") == nil
  end

  @tag :readback
  test "spoken_summary extracts paragraphs from ordinary lists including nested lists" do
    assert Markdown.spoken_summary("- First\n  - Nested") == "First. Nested."
    assert Markdown.spoken_summary("1. One\n2. Two\n3. Three") == "One. Two."

    assert Markdown.spoken_summary("- **Bold** item\n- [link label](https://example.org)") ==
             "Bold item. link label."

    assert Markdown.spoken_summary("1. Outer\n   - Inner\n2. Next") == "Outer. Inner."
  end

  @tag :readback
  test "spoken_summary preserves inline adjacency and omits unsupported inline nodes" do
    assert Markdown.spoken_summary(
             "**Bold**text, *em*phasis, and [a label](https://example.org \"title\") next."
           ) ==
             "Boldtext, emphasis, and a label next."

    assert Markdown.spoken_summary("Line one\nline two.") == "Line one line two."
    assert Markdown.spoken_summary("Line one  \nline two.") == "Line one line two."
    assert Markdown.spoken_summary("Run `private` now.") == "Run now."
    assert Markdown.spoken_summary("Do ~~not~~ deploy.") == "Do deploy."
    assert Markdown.spoken_summary("A ![Private diagram](diagram.png) B.") == "A B."
    assert Markdown.spoken_summary("Hello <span>world</span>.") == "Hello world."
    assert Markdown.spoken_summary("Open [here](https://example.org/secret).") == "Open here."
  end

  @tag :readback
  test "spoken_summary skips unsupported blocks and never narrates headings" do
    source =
      "Intro.\n\n> Quote secret.\n\n- [x] Task secret.\n\n" <>
        "| A | B |\n| --- | --- |\n| x | y |\n\n" <>
        "~~~\ncode secret\n~~~\n\n```elixir\nsecret()\n```\n\n" <>
        "    indented secret\n\n<div>html secret</div>\n\nOutro."

    assert Markdown.spoken_summary(source) == "Intro. Outro."
    assert Markdown.spoken_summary("- [x] Task secret.") == nil
    assert Markdown.spoken_summary("> Quote secret.") == nil
    assert Markdown.spoken_summary("| A | B |\n| --- | --- |\n| x | y |") == nil
    assert Markdown.spoken_summary("# Heading only") == nil
    assert Markdown.spoken_summary("# Title\nIntro.") == "Intro."
  end

  @tag :readback
  test "spoken_summary drops tokens containing at signs or URL schemes" do
    assert Markdown.spoken_summary("Contact alice@example.org now.") == "Contact now."
    assert Markdown.spoken_summary("Open https://example.org/path today.") == "Open today."
    assert Markdown.spoken_summary("Open HTTP://EXAMPLE.ORG today.") == "Open today."
    assert Markdown.spoken_summary("See www.example.org today.") == "See today."
    assert Markdown.spoken_summary("Mail mailto:alice@example.com please.") == "Mail please."

    assert Markdown.spoken_summary("Keep (https://example.org) here.") ==
             "Keep (https://example.org) here."
  end

  @tag :readback
  test "spoken_summary selects the first qualifying Summary or TL;DR section" do
    assert Markdown.spoken_summary("## Summary\nFirst.\n## Other\nSecond.") == "First."
    assert Markdown.spoken_summary("## TL;DR:\nFirst.\n## Summary\nSecond.") == "First."
    assert Markdown.spoken_summary("## Summary\nSummary second.") == "Summary second."
    assert Markdown.spoken_summary("## Summary\nFirst.\n#### Details\nSecond.") == "First."
    assert Markdown.spoken_summary("## Summary\n0\n## Summary\nSecond.") == "Second."
    assert Markdown.spoken_summary("## Summary\n\n## TL;DR:\nSecond.") == "Second."
    assert Markdown.spoken_summary("## Summary\n## Notes\nFallback.") == "Fallback."

    assert Markdown.spoken_summary("## Notes\nAlpha.\n## Summary\n0\n\n## Other\nBeta.") ==
             "Alpha. Beta."

    assert Markdown.spoken_summary("## **Summary:**\nBold heading.") == "Bold heading."
    assert Markdown.spoken_summary("## tL;Dr:\nCased heading.") == "Cased heading."
    assert Markdown.spoken_summary("## Summary::\nNot a match.") == "Not a match."
    assert Markdown.spoken_summary("## Summary\nSummary only.") == "Summary only."
  end

  @tag :readback
  test "spoken_summary ignores hidden headings for selection and section boundaries" do
    assert Markdown.spoken_summary("> ## Summary\n> Quoted.\n\nVisible.") == "Visible."
    assert Markdown.spoken_summary("## Summary\nGood.\n> # Fake\nAfter.") == "Good. After."
  end

  @tag :readback
  test "spoken_summary limits to two sentences and never substitutes a later sentence" do
    assert Markdown.spoken_summary("First sentence. Second sentence. Third.") ==
             "First sentence. Second sentence."

    assert Markdown.spoken_summary("First. " <> String.duplicate("b", 280) <> ". Third.") ==
             "First."

    assert Markdown.spoken_summary(String.duplicate("a", 279) <> ". B.") ==
             String.duplicate("a", 279) <> "."
  end

  @tag :readback
  test "spoken_summary counts graphemes and truncates only the first sentence on whole words" do
    g = String.duplicate("e\u0301", 277)
    assert Markdown.spoken_summary(g <> "a.") == g <> "a."
    assert Markdown.spoken_summary(g <> ". A.") == g <> "."
    assert Markdown.spoken_summary(g <> " a.") == g <> " a."
    assert Markdown.spoken_summary(g <> " ab.") == g <> "…"
    assert Markdown.spoken_summary(String.duplicate("a", 280) <> ".") == nil

    assert Markdown.spoken_summary(String.duplicate("a", 279) <> ".") ==
             String.duplicate("a", 279) <> "."

    assert String.length(String.duplicate("e\u0301", 277) <> " ab.") == 281
  end
end
