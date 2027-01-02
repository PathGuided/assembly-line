defmodule FactoryHarnessUiWeb.Markdown do
  @moduledoc """
  Server-side Markdown rendering for authored content.

  Markdown is parsed with MDEx and rewritten at the node level before HTML is
  produced. This module is the only place that talks to the Markdown renderer
  and marks its output as safe HTML.
  """
  use Phoenix.Component

  alias FactoryHarnessUi.Emojis
  alias FactoryHarnessUi.Emojis.CustomEmoji

  @base_render_options [
    escape: true,
    unsafe: true,
    sourcepos: false,
    github_pre_lang: false,
    full_info_string: false,
    tasklist_classes: false,
    escaped_char_spans: false,
    gfm_quirks: false
  ]

  attr :content, :any, required: true
  attr :breaks, :boolean, default: true
  attr :class, :any, default: nil
  attr :terminal, :boolean, default: false
  attr :emojis, :boolean, default: false
  attr :custom_emojis, :any, default: %{}

  def markdown(assigns) do
    custom_map = Emojis.custom_emojis_map(assigns.custom_emojis)
    resolve_emojis? = assigns.emojis or map_size(custom_map) > 0

    case render_content(
           assigns.content,
           assigns.breaks,
           assigns.terminal,
           resolve_emojis?,
           custom_map
         ) do
      :blank ->
        assigns =
          assigns
          |> assign(:blank?, true)
          |> assign(:root_class, markdown_root_class(assigns.terminal, assigns.class, false))

        ~H"""
        <div :if={!@blank?} data-rs-markdown={@terminal} class={@root_class}></div>
        """

      {:html, html} ->
        assigns =
          assigns
          |> assign(:value, html)
          |> assign(:root_class, markdown_root_class(assigns.terminal, assigns.class, false))

        ~H"""
        <div data-rs-markdown={@terminal} class={@root_class}>{Phoenix.HTML.raw(@value)}</div>
        """

      {:text, text} ->
        assigns =
          assigns
          |> assign(:value, text)
          |> assign(:root_class, markdown_root_class(assigns.terminal, assigns.class, true))

        ~H"""
        <div data-rs-markdown={@terminal} class={@root_class} phx-no-format>{@value}</div>
        """
    end
  end

  defp markdown_root_class(true, extra, plain?) do
    [
      terminal_markdown_class(),
      plain? && "whitespace-pre-wrap break-words",
      extra
    ]
  end

  defp markdown_root_class(false, extra, plain?) do
    [
      "markdown",
      plain? && "whitespace-pre-wrap break-words",
      extra
    ]
  end

  defp terminal_markdown_class do
    "min-w-0 max-w-full text-[13.5px] leading-[1.48] text-term-ink [overflow-wrap:anywhere] " <>
      "[&>*:first-child]:mt-0 [&>*:last-child]:mb-0 " <>
      "[&_p]:mb-1.5 [&_ul]:mb-1.5 [&_ol]:mb-1.5 [&_blockquote]:mb-1.5 " <>
      "[&_h4]:mt-3 [&_h4]:mb-1.5 [&_h4]:text-[15px] [&_h4]:font-semibold [&_h4]:leading-[1.35] [&_h4]:text-term-ink " <>
      "[&_h5]:mt-3 [&_h5]:mb-1.5 [&_h5]:text-[14px] [&_h5]:font-semibold [&_h5]:leading-[1.35] [&_h5]:text-term-ink " <>
      "[&_h6]:mt-3 [&_h6]:mb-1.5 [&_h6]:text-[13.5px] [&_h6]:font-semibold [&_h6]:leading-[1.35] [&_h6]:text-term-ink " <>
      "[&_strong]:font-semibold [&_strong]:text-term-ink [&_em]:italic [&_em]:text-term-muted [&_del]:line-through [&_del]:text-term-faint " <>
      "[&_a]:text-term-blue [&_a]:underline [&_a]:decoration-term-blue/50 [&_a]:underline-offset-2 [&_a:hover]:decoration-term-blue " <>
      "[&_a:focus-visible]:rounded-[2px] [&_a:focus-visible]:outline-2 [&_a:focus-visible]:outline-offset-2 [&_a:focus-visible]:outline-term-blue " <>
      "[&_code]:rounded-[3px] [&_code]:bg-term-surface [&_code]:px-1 [&_code]:py-0.5 [&_code]:font-mono [&_code]:text-[0.94em] [&_code]:text-term-blue " <>
      "[&_pre]:m-0 [&_pre]:max-w-full [&_pre]:overflow-x-auto [&_pre]:whitespace-pre [&_pre]:break-normal [&_pre]:bg-transparent [&_pre]:px-3 [&_pre]:py-2 [&_pre]:font-mono [&_pre]:text-[12.5px] [&_pre]:leading-[1.45] [&_pre]:text-term-ink " <>
      "[&_pre_code]:rounded-none [&_pre_code]:bg-transparent [&_pre_code]:p-0 [&_pre_code]:text-[length:inherit] [&_pre_code]:text-inherit " <>
      "[&_ul]:list-disc [&_ul]:pl-5 [&_ol]:list-decimal [&_ol]:pl-5 [&_li]:mb-0.5 [&_li::marker]:text-term-faint " <>
      "[&_blockquote]:mx-0 [&_blockquote]:border-l-2 [&_blockquote]:border-term-blue/50 [&_blockquote]:py-0.5 [&_blockquote]:pl-3 [&_blockquote]:text-term-muted " <>
      "[&_hr]:my-1 [&_hr]:border-0 [&_hr]:border-t [&_hr]:border-term-border " <>
      "[&_table]:m-0 [&_table]:table [&_table]:w-full [&_table]:max-w-none [&_table]:border-collapse [&_table]:bg-term-surface [&_table]:text-[12.5px] [&_table]:leading-[1.45] " <>
      "[&_th]:border-r [&_th]:border-b [&_th]:border-term-border [&_th]:bg-term-bar [&_th]:px-2.5 [&_th]:py-1.5 [&_th]:text-left [&_th]:align-top [&_th]:font-semibold [&_th]:text-term-ink " <>
      "[&_td]:border-r [&_td]:border-b [&_td]:border-term-border [&_td]:px-2.5 [&_td]:py-1.5 [&_td]:text-left [&_td]:align-top [&_td]:text-term-muted " <>
      "[&_tr>*:last-child]:border-r-0 [&_tr:last-child>*]:border-b-0"
  end

  defp render_content(nil, _breaks, _terminal, _resolve_emojis?, _custom_map), do: :blank

  defp render_content(content, breaks, terminal, resolve_emojis?, custom_map)
       when is_binary(content) do
    if String.trim(content) == "" do
      :blank
    else
      try do
        case convert(content, breaks, resolve_emojis?, custom_map) do
          {:ok, html} when is_binary(html) and html != "" ->
            if String.trim(html) == "" do
              {:text, content}
            else
              {:html, terminal_html(html, terminal)}
            end

          _ ->
            {:text, content}
        end
      rescue
        _ -> {:text, content}
      catch
        _, _ -> {:text, content}
      end
    end
  rescue
    _ -> {:text, content}
  end

  defp render_content(content, _breaks, _terminal, _resolve_emojis?, _custom_map),
    do: {:text, inspect(content)}

  defp convert(content, breaks, resolve_emojis?, custom_map) do
    options = options(breaks)

    emoji_ctx =
      if resolve_emojis? do
        %{
          nonce: :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower),
          custom_map: custom_map
        }
      else
        nil
      end

    with {:ok, document} <- MDEx.parse_document(content, options) do
      document = rewrite_document(document, emoji_ctx)

      with {:ok, html} <- MDEx.to_html(document, options) do
        {:ok, inject_custom_emoji_imgs(html, emoji_ctx)}
      end
    end
  end

  defp terminal_html(html, true) do
    html =
      Regex.replace(
        ~r/<pre><code(?: class="language-([A-Za-z0-9][A-Za-z0-9_+.#-]*)")?>(.*?)<\/code><\/pre>/s,
        html,
        fn _full, token, inner ->
          token = if is_binary(token) and token != "", do: token, else: nil

          if token && Regex.match?(~r/^[A-Za-z0-9][A-Za-z0-9_+.#-]*$/, token) do
            "<div class=\"my-2 overflow-hidden border-l-2 border-term-border bg-term-surface\" data-rs-code-block><div class=\"border-b border-term-border px-2.5 py-0.5 text-[11px] leading-[1.45] text-term-dim\">#{token}</div><pre><code class=\"language-#{token}\">#{inner}</code></pre></div>"
          else
            "<div class=\"my-2 overflow-hidden border-l-2 border-term-border bg-term-surface\" data-rs-code-block><pre><code>#{inner}</code></pre></div>"
          end
        end
      )

    Regex.replace(~r/<table>(.*?)<\/table>/s, html, fn _full, inner ->
      "<div class=\"my-2 overflow-x-auto border border-term-border bg-term-surface\" data-rs-table-wrap><table>#{inner}</table></div>"
    end)
  end

  defp terminal_html(html, _terminal), do: html

  defp options(breaks) do
    [
      extension: [
        table: true,
        strikethrough: true,
        tasklist: true,
        autolink: true
      ],
      parse: [smart: false],
      render: Keyword.put(@base_render_options, :hardbreaks, breaks),
      syntax_highlight: nil
    ]
  end

  defp rewrite_document(%{nodes: nodes} = document, emoji_ctx) do
    %{document | nodes: rewrite_nodes(nodes, emoji_ctx)}
  end

  defp rewrite_nodes(nodes, emoji_ctx) when is_list(nodes) do
    Enum.flat_map(nodes, &rewrite_node(&1, emoji_ctx))
  end

  defp rewrite_node(%MDEx.Image{nodes: nodes}, emoji_ctx), do: rewrite_nodes(nodes, emoji_ctx)

  defp rewrite_node(%MDEx.Link{} = link, emoji_ctx) do
    children =
      if autolink_text?(link) do
        link.nodes
      else
        rewrite_nodes(link.nodes, emoji_ctx)
      end

    if allowed_url?(link.url) do
      attrs = %MDEx.Attributes{
        pairs: [{"target", "_blank"}, {"rel", "noopener noreferrer"}]
      }

      [%{link | nodes: children, title: "", attrs: attrs}]
    else
      children
    end
  end

  defp rewrite_node(%MDEx.Heading{} = heading, emoji_ctx) do
    [
      %{
        heading
        | level: heading_level(heading.level),
          attrs: nil,
          nodes: rewrite_nodes(heading.nodes, emoji_ctx)
      }
    ]
  end

  defp rewrite_node(%MDEx.Code{} = code, _emoji_ctx), do: [code]

  defp rewrite_node(%MDEx.CodeBlock{} = block, _emoji_ctx) do
    [
      %{
        block
        | info: safe_code_info(block.info),
          attrs: nil,
          nodes: rewrite_nodes(block.nodes, nil)
      }
    ]
  end

  defp rewrite_node(%MDEx.HtmlInline{literal: literal}, _emoji_ctx) do
    [%MDEx.Text{literal: literal}]
  end

  defp rewrite_node(%MDEx.HtmlBlock{literal: literal}, _emoji_ctx) do
    [%MDEx.Text{literal: literal}]
  end

  defp rewrite_node(%MDEx.Paragraph{} = paragraph, emoji_ctx) do
    nodes = rewrite_nodes(paragraph.nodes, emoji_ctx)

    if nodes == [] do
      []
    else
      [%{paragraph | nodes: nodes}]
    end
  end

  defp rewrite_node(%MDEx.Text{literal: literal} = node, %{nonce: nonce, custom_map: custom_map})
       when is_binary(literal) do
    replaced = replace_shortcodes_in_text(literal, nonce, custom_map)
    [%{node | literal: replaced}]
  end

  defp rewrite_node(%{nodes: nodes} = node, emoji_ctx) do
    [%{node | nodes: rewrite_nodes(nodes, emoji_ctx)}]
  end

  defp rewrite_node(node, _emoji_ctx), do: [node]

  defp autolink_text?(%MDEx.Link{url: url, nodes: [%MDEx.Text{literal: literal}]})
       when is_binary(url) and is_binary(literal) do
    trimmed = String.trim(literal)
    down = String.downcase(trimmed)

    trimmed == url or
      String.starts_with?(down, "http://") or
      String.starts_with?(down, "https://") or
      String.starts_with?(down, "mailto:") or
      String.starts_with?(down, "www.")
  end

  defp autolink_text?(_), do: false

  defp replace_shortcodes_in_text(literal, nonce, custom_map) do
    if String.contains?(literal, ":") do
      Regex.replace(
        ~r/(?<![A-Za-z0-9]):([a-zA-Z0-9_+-]{1,32}):(?![A-Za-z0-9])/,
        literal,
        fn full, code ->
          case Emojis.lookup_shortcode(code, custom_map) do
            {:unicode, emoji} ->
              emoji

            {:custom, %CustomEmoji{id: id, shortcode: sc}} ->
              "FHUIEMOJI#{nonce}_#{id}_#{sc}END"

            :error ->
              full
          end
        end
      )
    else
      literal
    end
  end

  defp inject_custom_emoji_imgs(html, nil), do: html

  defp inject_custom_emoji_imgs(html, %{nonce: nonce}) do
    marker = "FHUIEMOJI#{nonce}_"

    if String.contains?(html, marker) do
      regex = ~r/FHUIEMOJI#{nonce}_(\d+)_([a-z0-9][a-z0-9_-]{0,31})END/

      Regex.replace(regex, html, fn _full, id, sc ->
        ~s(<img src="/custom-emojis/#{id}" alt=":#{sc}:" title=":#{sc}:" class="inline-block h-[1.25em] w-[1.25em] align-[-0.2em] object-contain">)
      end)
    else
      html
    end
  end

  defp heading_level(1), do: 4
  defp heading_level(2), do: 5
  defp heading_level(_), do: 6

  defp allowed_url?(url) when is_binary(url) do
    normalized = String.downcase(url)

    String.starts_with?(normalized, "http://") or
      String.starts_with?(normalized, "https://") or
      String.starts_with?(normalized, "mailto:")
  end

  defp allowed_url?(_), do: false

  defp safe_code_info(info) when is_binary(info) do
    token =
      info
      |> String.trim()
      |> String.split(~r/\s+/, parts: 2)
      |> List.first()

    if is_binary(token) and Regex.match?(~r/^[A-Za-z0-9][A-Za-z0-9_+.#-]*$/, token) do
      token
    else
      ""
    end
  end

  defp safe_code_info(_), do: ""

  @spoken_max_bytes 65_536
  @spoken_max_graphemes 280
  @spoken_truncate_graphemes 279
  @spoken_diagnostics [
    "warning: -c/--config for model_reasoning_effort is deprecated",
    "warning: -c/--config for model_reasoning_effort is deprecated. use --effort <level>",
    "reading additional input from stdin",
    "warning: this thread is configured to ask a human for approval"
  ]

  @doc """
  Extracts a short plain-text spoken summary from a saved planner reply body.

  Returns a nonempty UTF-8 string or `nil`. Parsing uses the same MDEx parser
  options as display rendering, before any display HTML rewrites.
  """
  def spoken_summary(content) do
    with true <- is_binary(content),
         true <- byte_size(content) <= @spoken_max_bytes,
         true <- String.valid?(content),
         false <- String.contains?(content, <<0>>) do
      trimmed = String.trim(content)

      if trimmed == "" or trimmed == "Planning finished." do
        nil
      else
        extract_spoken_summary(content)
      end
    else
      _ -> nil
    end
  rescue
    _ -> nil
  catch
    _, _ -> nil
  end

  defp extract_spoken_summary(content) do
    with {:ok, lines} <- spoken_source_lines(content),
         filtered = Enum.join(lines, "\n"),
         trimmed = String.trim(filtered),
         false <- trimmed == "" or trimmed == "Planning finished.",
         {:ok, document} <- decode_spoken_document(filtered),
         events <- spoken_events(document),
         sentences <- spoken_select_sentences(events),
         result when is_binary(result) <- spoken_limit_sentences(sentences) do
      result
    else
      _ -> nil
    end
  end

  defp spoken_source_lines(content) do
    lines = String.split(content, ~r/\r\n|\r|\n/)

    case Enum.drop_while(lines, &spoken_diagnostic_line?/1) do
      [] ->
        :error

      [first | rest] ->
        if spoken_codex_banner?(first, rest), do: :error, else: {:ok, [first | rest]}
    end
  end

  defp spoken_diagnostic_line?(line) do
    trimmed = line |> String.trim() |> String.downcase()

    trimmed == "" or String.trim_trailing(trimmed, ".") in @spoken_diagnostics
  end

  defp spoken_codex_banner?(first, rest) do
    trimmed = first |> String.trim() |> String.downcase()

    next_matches? =
      case rest do
        [next | _] -> String.trim(next) == "--------"
        [] -> false
      end

    String.starts_with?(trimmed, "openai codex v") and next_matches?
  end

  defp decode_spoken_document(content) do
    case MDEx.parse_document(content, options(true)) do
      {:ok, %{nodes: nodes} = document} when is_list(nodes) -> {:ok, document}
      _ -> :error
    end
  end

  defp spoken_events(%{nodes: nodes}) when is_list(nodes) do
    Enum.flat_map(nodes, &spoken_block_events/1)
  end

  defp spoken_events(_), do: []

  defp spoken_block_events(%MDEx.Heading{nodes: nodes}) do
    [{:heading, spoken_plain_inline(nodes)}]
  end

  defp spoken_block_events(%MDEx.Paragraph{nodes: nodes}) do
    case spoken_paragraph_sentences(nodes) do
      [] -> []
      sentences -> [{:paragraph, sentences}]
    end
  end

  defp spoken_block_events(%MDEx.List{list_type: type, nodes: nodes})
       when type in [:bullet, :ordered] and is_list(nodes) do
    Enum.flat_map(nodes, &spoken_block_events/1)
  end

  defp spoken_block_events(%MDEx.List{}), do: []

  defp spoken_block_events(%MDEx.ListItem{nodes: nodes}) when is_list(nodes) do
    Enum.flat_map(nodes, &spoken_block_events/1)
  end

  defp spoken_block_events(_), do: []

  defp spoken_plain_inline(nodes) do
    nodes
    |> spoken_inline_children()
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
  end

  defp spoken_paragraph_sentences(nodes) when is_list(nodes) do
    text =
      nodes
      |> Enum.map(&spoken_inline_text/1)
      |> Enum.join()

    text
    |> spoken_drop_tokens()
    |> spoken_normalize_text()
    |> spoken_split_sentences()
  end

  defp spoken_paragraph_sentences(_), do: []

  defp spoken_inline_children(nodes) when is_list(nodes) do
    nodes
    |> Enum.map(&spoken_inline_text/1)
    |> Enum.join()
  end

  defp spoken_inline_children(_), do: ""

  defp spoken_inline_text(%MDEx.Text{literal: literal}) when is_binary(literal), do: literal
  defp spoken_inline_text(%MDEx.Emph{nodes: nodes}), do: spoken_inline_children(nodes)
  defp spoken_inline_text(%MDEx.Strong{nodes: nodes}), do: spoken_inline_children(nodes)
  defp spoken_inline_text(%MDEx.Link{nodes: nodes}), do: spoken_inline_children(nodes)
  defp spoken_inline_text(%MDEx.SoftBreak{}), do: " "
  defp spoken_inline_text(%MDEx.LineBreak{}), do: " "
  defp spoken_inline_text(_), do: " "

  defp spoken_drop_tokens(text) do
    text
    |> String.split(~r/\s+/u, trim: true)
    |> Enum.reject(&spoken_drop_token?/1)
    |> Enum.join(" ")
  end

  defp spoken_drop_token?(token) do
    down = String.downcase(token)

    String.contains?(token, "@") or
      String.starts_with?(down, "http://") or
      String.starts_with?(down, "https://") or
      String.starts_with?(down, "www.") or
      String.starts_with?(down, "mailto:")
  end

  defp spoken_normalize_text(text) do
    text
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
    |> String.replace(~r/\s+([.,!?:;])/u, "\\1")
  end

  defp spoken_split_sentences(""), do: []

  defp spoken_split_sentences(text) do
    text
    |> String.split(~r/(?<=[.!?])\s+/u, trim: true)
    |> Enum.map(&spoken_normalize_sentence/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.filter(&Regex.match?(~r/[A-Za-z]/, &1))
  end

  defp spoken_normalize_sentence(sentence) do
    sentence = String.trim(sentence)

    case sentence do
      "" ->
        ""

      _ ->
        case String.last(sentence) do
          char when char in [".", "!", "?"] -> sentence
          _ -> sentence <> "."
        end
    end
  end

  defp spoken_select_sentences(events) do
    selected =
      events
      |> spoken_sections()
      |> Enum.find_value([], fn {heading, paragraphs} ->
        if spoken_summary_heading?(heading) do
          sentences = List.flatten(paragraphs)
          if sentences == [], do: nil, else: sentences
        else
          nil
        end
      end)

    case selected do
      [] -> spoken_all_paragraph_sentences(events)
      sentences -> sentences
    end
  end

  defp spoken_sections(events) do
    {sections, {heading, paragraphs}} =
      Enum.reduce(events, {[], {nil, []}}, fn
        {:heading, text}, {sections, {heading, paragraphs}} ->
          {[{heading, Enum.reverse(paragraphs)} | sections], {text, []}}

        {:paragraph, sentences}, {sections, {heading, paragraphs}} ->
          {sections, {heading, [sentences | paragraphs]}}
      end)

    Enum.reverse([{heading, Enum.reverse(paragraphs)} | sections])
  end

  defp spoken_all_paragraph_sentences(events) do
    Enum.flat_map(events, fn
      {:paragraph, sentences} -> sentences
      _ -> []
    end)
  end

  defp spoken_summary_heading?(text) when is_binary(text) do
    normalized = text |> String.trim() |> String.downcase()
    normalized = String.replace_suffix(normalized, ":", "")
    normalized in ["summary", "tl;dr"]
  end

  defp spoken_summary_heading?(_), do: false

  defp spoken_limit_sentences([]), do: nil

  defp spoken_limit_sentences([first]) do
    if String.length(first) <= @spoken_max_graphemes do
      first
    else
      spoken_truncate_first(first)
    end
  end

  defp spoken_limit_sentences([first, second | _]) do
    joined = first <> " " <> second

    cond do
      String.length(joined) <= @spoken_max_graphemes -> joined
      String.length(first) <= @spoken_max_graphemes -> first
      true -> spoken_truncate_first(first)
    end
  end

  defp spoken_truncate_first(sentence) do
    prefix =
      sentence
      |> String.split(~r/\s+/u, trim: true)
      |> Enum.reduce_while(nil, fn word, acc ->
        candidate = if is_nil(acc), do: word, else: acc <> " " <> word

        if String.length(candidate) <= @spoken_truncate_graphemes do
          {:cont, candidate}
        else
          {:halt, acc}
        end
      end)

    if is_binary(prefix) and Regex.match?(~r/[A-Za-z]/, prefix) do
      prefix <> "…"
    else
      nil
    end
  end
end
