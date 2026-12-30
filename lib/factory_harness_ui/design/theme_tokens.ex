defmodule FactoryHarnessUi.Design.ThemeTokens do
  @moduledoc """
  Bounded CSS custom property extraction, preview rewriting and exports.
  Handles nested CSS at-rules and quoted declarations without evaluating CSS.
  """

  alias FactoryHarnessUi.Design.{DesignTokens, HtmlScanner}

  @max_css_bytes 262_144
  @max_html_bytes 524_288
  @max_tokens_per_mode 64
  @max_value_bytes 128
  @max_swatch_colors 4
  @max_var_depth 4

  @css_property_regex ~r/\A--[a-z0-9][a-z0-9_-]{0,63}\z/i
  @forbidden_value_regex ~r/(?:url\s*\(|expression\s*\(|@import|javascript:|[{};<>\\])/i
  @color_token_prefix_regex ~r/\A--(?:color-|ds-|bg|surface|text|ink|border|accent|primary|secondary|muted|canvas|panel|rail|chrome)/i
  @priority_token_prefix_regex ~r/\A--(?:color-|font-|radius-|spacing-|shadow-|bg\b|bg-|surface\b|surface-|text\b|text-|ink\b|ink-|border\b|border-|accent\b|accent-|ds-)/i
  @tailwind_theme_namespace_regex ~r/\A--(?:color-|font-|text-|font-weight-|tracking-|leading-|breakpoint-|container-|spacing(?:\z|-)|radius-|shadow-|inset-shadow-|drop-shadow-|blur-|perspective-|aspect-|ease-|animate-)/i

  @type mode :: :source | :light | :dark

  @type theme_bundle :: %{
          light: %{optional(String.t()) => String.t()},
          dark: %{optional(String.t()) => String.t()},
          raw_theme: [{String.t(), String.t()}],
          raw_dark: [{String.t(), String.t()}],
          has_dark?: boolean(),
          swatch_colors: [String.t()],
          primary_font: String.t() | nil,
          token_count: non_neg_integer()
        }

  @doc "Maximum custom properties retained per color mode."
  @spec max_tokens_per_mode() :: pos_integer()
  def max_tokens_per_mode, do: @max_tokens_per_mode

  @doc "Maximum byte length of a single sanitized CSS custom property value."
  @spec max_value_bytes() :: pos_integer()
  def max_value_bytes, do: @max_value_bytes

  @doc "Validates a CSS custom property name (`--[a-z0-9][a-z0-9_-]{0,63}`)."
  @spec valid_css_property?(term()) :: boolean()
  def valid_css_property?(name) when is_binary(name) do
    String.valid?(name) and Regex.match?(@css_property_regex, name)
  end

  def valid_css_property?(_other), do: false

  @doc """
  Returns `true` when `name` belongs to an official Tailwind v4 `@theme`
  namespace (`--color-*`, `--font-*`, `--text-*`, `--font-weight-*`,
  `--tracking-*`, `--leading-*`, `--breakpoint-*`, `--container-*`,
  `--spacing*`, `--radius-*`, `--shadow-*`, `--inset-shadow-*`,
  `--drop-shadow-*`, `--blur-*`, `--perspective-*`, `--aspect-*`, `--ease-*`,
  `--animate-*`).
  """
  @spec tailwind_theme_token?(term()) :: boolean()
  def tailwind_theme_token?(name) when is_binary(name) do
    valid_css_property?(name) and Regex.match?(@tailwind_theme_namespace_regex, name)
  end

  def tailwind_theme_token?(_other), do: false

  @doc """
  Strictly validates a CSS custom property value (`<= 128` bytes, printable
  UTF-8, rejecting `url(`, `expression(`, `@import`, `javascript:`, `<`, `>`,
  `{`, `}`, `;`, `\\`, and ASCII control characters).
  """
  @spec valid_css_value?(term()) :: boolean()
  def valid_css_value?(value) when is_binary(value) do
    trimmed = String.trim(value)

    trimmed != "" and
      String.valid?(trimmed) and
      byte_size(trimmed) <= @max_value_bytes and
      not has_control_chars?(trimmed) and
      not Regex.match?(@forbidden_value_regex, trimmed) and
      String.downcase(trimmed) != "initial"
  end

  def valid_css_value?(_other), do: false

  @doc """
  Sanitizes a map or keyword/tuple list of CSS custom properties, returning a
  bounded map of at most `#{@max_tokens_per_mode}` valid `--prop => value`
  entries.
  """
  @spec sanitize_tokens(term()) :: %{optional(String.t()) => String.t()}
  def sanitize_tokens(tokens) when is_map(tokens) do
    tokens
    |> Enum.sort_by(fn {k, _v} -> to_string(k) end)
    |> sanitize_token_pairs()
    |> Map.new()
  end

  def sanitize_tokens(tokens) when is_list(tokens) do
    tokens
    |> sanitize_token_pairs()
    |> Map.new()
  end

  def sanitize_tokens(_other), do: %{}

  @doc """
  Extracts a bounded light + dark CSS custom property bundle from one CSS/HTML
  binary or a list of CSS/HTML binaries using a brace-balanced CSS scanner.
  """
  @spec extract_theme_bundle(binary() | [binary()]) :: theme_bundle()
  def extract_theme_bundle(css_or_html) when is_binary(css_or_html) do
    extract_theme_bundle([css_or_html])
  end

  def extract_theme_bundle(inputs) when is_list(inputs) do
    css_chunks =
      inputs
      |> Enum.flat_map(&normalize_css_input/1)
      |> Enum.filter(&(byte_size(&1) > 0 and byte_size(&1) <= @max_css_bytes))

    {theme_decls, root_decls, dark_decls} =
      Enum.reduce(Enum.reverse(css_chunks), {[], [], []}, fn css, {t_acc, r_acc, d_acc} ->
        cleaned = strip_css_comments(css)
        {t_new, r_new, d_new} = collect_declarations(cleaned, :light)
        {t_new ++ t_acc, r_new ++ r_acc, d_new ++ d_acc}
      end)

    raw_light = dedup_and_bound_pairs(theme_decls ++ root_decls)
    raw_dark = dedup_and_bound_pairs(dark_decls)

    light_map = Map.new(raw_light)
    dark_map = Map.new(raw_dark)
    var_lookup = Map.new(Enum.reverse(theme_decls ++ root_decls))

    %{
      light: light_map,
      dark: dark_map,
      raw_theme: raw_light,
      raw_dark: raw_dark,
      has_dark?: map_size(dark_map) > 0,
      swatch_colors: extract_swatch_colors(raw_light, var_lookup),
      primary_font: extract_primary_font(raw_light, var_lookup),
      token_count: map_size(Map.merge(light_map, dark_map))
    }
  end

  def extract_theme_bundle(_other) do
    %{
      light: %{},
      dark: %{},
      raw_theme: [],
      raw_dark: [],
      has_dark?: false,
      swatch_colors: [],
      primary_font: nil,
      token_count: 0
    }
  end

  @doc "Source mode returns the original HTML. Light and dark override the document root."
  def rewrite_preview_html(html, mode, theme) do
    tokens =
      case normalize_mode(mode) do
        :light -> theme.light
        :dark -> Map.merge(theme.light, theme.dark)
        _ -> %{}
      end

    apply_preview_mode(html, mode, tokens: tokens)
  end

  @spec apply_preview_mode(binary(), mode() | String.t(), keyword()) :: binary()
  def apply_preview_mode(html, mode, opts \\ [])

  def apply_preview_mode(html, raw_mode, opts) when is_binary(html) and is_list(opts) do
    mode = normalize_mode(raw_mode)
    tokens = opts |> Keyword.get(:tokens, %{}) |> sanitize_tokens()

    cond do
      is_nil(mode) ->
        html

      mode == :source and map_size(tokens) == 0 ->
        html

      not String.valid?(html) or String.contains?(html, <<0>>) or
          byte_size(html) > @max_html_bytes ->
        html

      true ->
        rewrite_document(html, mode, fn dark? ->
          build_preview_mode_style_tag(mode, tokens, dark?)
        end)
    end
  end

  def apply_preview_mode(html, _mode, _opts), do: html

  def export_tailwind_theme(system, input) do
    theme = bundle(input)
    name = sanitize_css_comment(system.name)

    [
      "/* #{name} */\n",
      css_block("@theme", theme.raw_theme),
      css_block(~s(.dark, [data-theme="dark"]), theme.raw_dark)
    ]
    |> IO.iodata_to_binary()
  end

  defp css_block(_, []), do: ""

  defp css_block(selector, pairs) do
    [selector, " {\n", Enum.map(pairs, fn {prop, val} -> "  #{prop}: #{val};\n" end), "}\n"]
  end

  def export_design_md(system, input, brief) do
    theme = bundle(input)
    tokens = Map.keys(Map.merge(theme.light, theme.dark)) |> Enum.sort()

    rows =
      Enum.map(tokens, fn prop ->
        [
          "`#{prop}`",
          format_md_code_cell(theme.light[prop] || "—"),
          format_md_code_cell(theme.dark[prop] || "—")
        ]
      end)

    table = render_md_table(["Token", "Light", "Dark"], rows, "_No CSS tokens defined._")

    ["# #{escape_md_inline(system.name)}", brief, "## Tokens", table]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join("\n\n")
  end

  defp bundle(%{raw_theme: _} = theme), do: theme
  defp bundle(input), do: extract_theme_bundle(input)

  # ---------------------------------------------------------------------------
  # CSS & HTML scanning
  # ---------------------------------------------------------------------------

  defp normalize_css_input(chunk) when is_binary(chunk) do
    if String.valid?(chunk) and not String.contains?(chunk, <<0>>) do
      if Regex.match?(~r/<style\b/i, chunk) do
        style_blocks(chunk)
      else
        [chunk]
      end
    else
      []
    end
  end

  defp normalize_css_input(_other), do: []

  def extract_style_blocks(html) do
    if is_binary(html) and Regex.match?(~r/<style\b/i, html), do: style_blocks(html), else: []
  end

  defp style_blocks(html) do
    case HtmlScanner.scan(html) do
      {:ok, doc} ->
        doc.nodes
        |> Map.values()
        |> Enum.filter(&(&1.tag == "style"))
        |> Enum.sort_by(& &1.id)
        |> Enum.map(&HtmlScanner.inner_html(doc, &1))
        |> Enum.filter(&(byte_size(&1) > 0 and byte_size(&1) <= @max_css_bytes))

      {:error, _} ->
        []
    end
  end

  defp strip_css_comments(css), do: Regex.replace(~r/\/\*.*?\*\//s, css, "")

  defp collect_declarations(css, scope_mode, depth \\ 0)
  defp collect_declarations(_, _, depth) when depth > 16, do: {[], [], []}

  defp collect_declarations(css, scope_mode, depth) do
    css
    |> parse_css_blocks()
    # Prepend each block to avoid repeatedly copying the growing token list.
    |> Enum.reverse()
    |> Enum.reduce({[], [], []}, fn {prelude, body}, {t_acc, r_acc, d_acc} ->
      lower = prelude |> String.trim() |> String.downcase()

      cond do
        prefers_dark_media?(lower) ->
          {_nt, _nr, nd} = collect_declarations(body, :dark, depth + 1)
          {t_acc, r_acc, nd ++ d_acc}

        scope_mode == :dark ->
          cond do
            dark_selector?(lower) or theme_prelude?(lower) or root_prelude?(lower) or
                html_selector?(lower) ->
              {t_acc, r_acc, parse_custom_properties(body) ++ d_acc}

            wrapper_at_rule?(lower) ->
              {_nt, _nr, nd} = collect_declarations(body, :dark, depth + 1)
              {t_acc, r_acc, nd ++ d_acc}

            true ->
              {t_acc, r_acc, d_acc}
          end

        dark_selector?(lower) ->
          {t_acc, r_acc, parse_custom_properties(body) ++ d_acc}

        theme_prelude?(lower) ->
          {parse_custom_properties(body) ++ t_acc, r_acc, d_acc}

        root_prelude?(lower) ->
          {t_acc, parse_custom_properties(body) ++ r_acc, d_acc}

        wrapper_at_rule?(lower) ->
          {nt, nr, nd} = collect_declarations(body, :light, depth + 1)
          {nt ++ t_acc, nr ++ r_acc, nd ++ d_acc}

        true ->
          {t_acc, r_acc, d_acc}
      end
    end)
  end

  defp prefers_dark_media?(lower) do
    String.starts_with?(lower, "@media") and
      (String.contains?(lower, "prefers-color-scheme: dark") or
         String.contains?(lower, "prefers-color-scheme:dark"))
  end

  defp dark_selector?(lower) do
    String.contains?(lower, "data-theme=\"dark\"") or
      String.contains?(lower, "data-theme='dark'") or
      String.contains?(lower, "data-theme=dark") or
      Regex.match?(~r/(?:^|[\s,+~>])\.dark(?:\b|[\s,:{.[])/, lower)
  end

  defp theme_prelude?(lower) do
    lower == "@theme" or String.starts_with?(lower, "@theme ")
  end

  defp root_prelude?(lower) do
    String.contains?(lower, ":root")
  end

  defp html_selector?(lower) do
    lower == "html" or String.starts_with?(lower, "html ") or
      String.starts_with?(lower, "html[") or String.starts_with?(lower, "html,")
  end

  defp wrapper_at_rule?(lower) do
    String.starts_with?(lower, "@layer") or
      String.starts_with?(lower, "@media") or
      String.starts_with?(lower, "@supports") or
      String.starts_with?(lower, "@scope")
  end

  defp parse_css_blocks(css), do: do_parse_blocks(css, <<>>, nil, [])

  defp do_parse_blocks(<<>>, _prelude, _quote, acc), do: Enum.reverse(acc)

  defp do_parse_blocks(<<c, rest::binary>>, prelude, q, acc) when not is_nil(q) do
    next_q = if c == q, do: nil, else: q
    do_parse_blocks(rest, <<prelude::binary, c>>, next_q, acc)
  end

  defp do_parse_blocks(<<c, rest::binary>>, prelude, nil, acc) when c in [?", ?'] do
    do_parse_blocks(rest, <<prelude::binary, c>>, c, acc)
  end

  defp do_parse_blocks(<<";", rest::binary>>, _prelude, nil, acc) do
    do_parse_blocks(rest, <<>>, nil, acc)
  end

  defp do_parse_blocks(<<"{", rest::binary>>, prelude, nil, acc) do
    {body, tail} = consume_balanced_braces(rest, 1, nil, <<>>)
    do_parse_blocks(tail, <<>>, nil, [{prelude, body} | acc])
  end

  defp do_parse_blocks(<<c, rest::binary>>, prelude, nil, acc) do
    do_parse_blocks(rest, <<prelude::binary, c>>, nil, acc)
  end

  defp consume_balanced_braces(<<>>, _depth, _q, body), do: {body, <<>>}

  defp consume_balanced_braces(<<c, rest::binary>>, depth, q, body) when not is_nil(q) do
    next_q = if c == q, do: nil, else: q
    consume_balanced_braces(rest, depth, next_q, <<body::binary, c>>)
  end

  defp consume_balanced_braces(<<c, rest::binary>>, depth, nil, body) when c in [?", ?'] do
    consume_balanced_braces(rest, depth, c, <<body::binary, c>>)
  end

  defp consume_balanced_braces(<<"{", rest::binary>>, depth, nil, body) do
    consume_balanced_braces(rest, depth + 1, nil, <<body::binary, "{">>)
  end

  defp consume_balanced_braces(<<"}", rest::binary>>, 1, nil, body) do
    {body, rest}
  end

  defp consume_balanced_braces(<<"}", rest::binary>>, depth, nil, body) when depth > 1 do
    consume_balanced_braces(rest, depth - 1, nil, <<body::binary, "}">>)
  end

  defp consume_balanced_braces(<<c, rest::binary>>, depth, nil, body) do
    consume_balanced_braces(rest, depth, nil, <<body::binary, c>>)
  end

  defp parse_custom_properties(body) do
    body
    |> split_css_declarations()
    |> Enum.flat_map(fn decl ->
      case String.split(decl, ":", parts: 2) do
        [raw_name, raw_val] ->
          name = String.trim(raw_name)
          val = raw_val |> strip_important() |> normalize_stylesheet_value()

          if valid_css_property?(name) and valid_css_value?(val) do
            [{name, val}]
          else
            []
          end

        _other ->
          []
      end
    end)
  end

  defp split_css_declarations(body), do: do_split_decls(body, 0, nil, <<>>, [])

  defp do_split_decls(<<>>, _paren, _q, cur, acc) do
    trimmed = String.trim(cur)
    acc = if trimmed == "", do: acc, else: [trimmed | acc]
    Enum.reverse(acc)
  end

  defp do_split_decls(<<c, rest::binary>>, paren, q, cur, acc) when not is_nil(q) do
    next_q = if c == q, do: nil, else: q
    do_split_decls(rest, paren, next_q, <<cur::binary, c>>, acc)
  end

  defp do_split_decls(<<c, rest::binary>>, paren, nil, cur, acc) when c in [?", ?'] do
    do_split_decls(rest, paren, c, <<cur::binary, c>>, acc)
  end

  defp do_split_decls(<<"(", rest::binary>>, paren, nil, cur, acc) do
    do_split_decls(rest, paren + 1, nil, <<cur::binary, "(">>, acc)
  end

  defp do_split_decls(<<")", rest::binary>>, paren, nil, cur, acc) when paren > 0 do
    do_split_decls(rest, paren - 1, nil, <<cur::binary, ")">>, acc)
  end

  defp do_split_decls(<<";", rest::binary>>, 0, nil, cur, acc) do
    trimmed = String.trim(cur)
    acc = if trimmed == "", do: acc, else: [trimmed | acc]
    do_split_decls(rest, 0, nil, <<>>, acc)
  end

  defp do_split_decls(<<c, rest::binary>>, paren, nil, cur, acc) do
    do_split_decls(rest, paren, nil, <<cur::binary, c>>, acc)
  end

  defp strip_important(val), do: Regex.replace(~r/\s*!important\s*\z/i, String.trim(val), "")

  defp normalize_stylesheet_value(val) do
    val
    |> String.trim()
    |> then(fn s -> Regex.replace(~r/[\r\n\t]+/, s, " ") end)
    |> then(fn s -> Regex.replace(~r/ {2,}/, s, " ") end)
  end

  defp dedup_and_bound_pairs(pairs) do
    deduped =
      Enum.reduce(pairs, {[], MapSet.new()}, fn {name, val}, {acc, seen} ->
        if MapSet.member?(seen, name) do
          {acc, seen}
        else
          {[{name, val} | acc], MapSet.put(seen, name)}
        end
      end)
      |> elem(0)
      |> Enum.reverse()

    {priority, secondary} =
      Enum.split_with(deduped, fn {name, _val} ->
        Regex.match?(@priority_token_prefix_regex, name)
      end)

    (priority ++ secondary) |> Enum.take(@max_tokens_per_mode)
  end

  defp sanitize_token_pairs(pairs) do
    Enum.reduce(pairs, {[], MapSet.new()}, fn
      {raw_name, raw_val}, {acc, seen} when is_binary(raw_name) and is_binary(raw_val) ->
        name = String.trim(raw_name)
        val = String.trim(raw_val)

        if valid_css_property?(name) and valid_css_value?(val) and
             not MapSet.member?(seen, name) and length(acc) < @max_tokens_per_mode do
          {[{name, val} | acc], MapSet.put(seen, name)}
        else
          {acc, seen}
        end

      _other, state ->
        state
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  defp extract_swatch_colors(pairs, var_lookup) do
    pairs
    |> Enum.reduce({[], MapSet.new()}, fn {name, raw_val}, {acc, seen} ->
      if length(acc) >= @max_swatch_colors do
        {acc, seen}
      else
        resolved = resolve_var(raw_val, var_lookup, 0, MapSet.new())

        if Regex.match?(@color_token_prefix_regex, name) and
             DesignTokens.valid_preview_color?(resolved) and
             String.downcase(resolved) != "transparent" and
             not MapSet.member?(seen, String.downcase(resolved)) do
          {[resolved | acc], MapSet.put(seen, String.downcase(resolved))}
        else
          {acc, seen}
        end
      end
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  defp extract_primary_font(pairs, var_lookup) do
    Enum.find_value(pairs, fn {name, raw_val} ->
      lower = String.downcase(name)

      if String.starts_with?(lower, "--font-") or lower in ["--ds-display", "--ds-sans"] do
        resolved = resolve_var(raw_val, var_lookup, 0, MapSet.new())
        first_font_family(resolved)
      end
    end)
  end

  defp first_font_family(value) when is_binary(value) do
    value
    |> String.split(",", parts: 2)
    |> List.first()
    |> to_string()
    |> String.trim()
    |> String.trim("\"")
    |> String.trim("'")
    |> case do
      "" -> nil
      family -> if String.length(family) <= 48, do: family, else: String.slice(family, 0, 48)
    end
  end

  def resolve_value(value, tokens), do: resolve_var(value, tokens, 0, MapSet.new())

  defp resolve_var(raw_val, _lookup, depth, _visited) when depth > @max_var_depth,
    do: String.trim(raw_val)

  defp resolve_var(raw_val, lookup, depth, visited) do
    trimmed = String.trim(raw_val)

    case Regex.run(~r/\Avar\(\s*(--[a-z0-9_-]+)(?:\s*,\s*([^)]+))?\s*\)\z/i, trimmed) do
      [_, var_name | rest] ->
        fallback = List.first(rest)

        if MapSet.member?(visited, var_name) do
          fallback || trimmed
        else
          case Map.get(lookup, var_name) do
            nil ->
              if is_binary(fallback),
                do: resolve_var(fallback, lookup, depth + 1, MapSet.put(visited, var_name)),
                else: trimmed

            target ->
              resolve_var(target, lookup, depth + 1, MapSet.put(visited, var_name))
          end
        end

      _other ->
        trimmed
    end
  end

  defp normalize_mode(:source), do: :source
  defp normalize_mode(:light), do: :light
  defp normalize_mode(:dark), do: :dark
  defp normalize_mode("source"), do: :source
  defp normalize_mode("light"), do: :light
  defp normalize_mode("dark"), do: :dark
  defp normalize_mode(_other), do: nil

  # Compute all edits against the same source. A quoted attribute, comment,
  # or script containing tag-shaped text must never become an edit target.
  defp rewrite_document(html, mode, build_style) do
    {:ok, doc} = HtmlScanner.scan(html)
    styles = for {_, node} <- doc.nodes, node.tag == "style", do: node

    matching =
      styles
      |> Enum.filter(&(&1.closed? and Map.has_key?(&1.attr_map, "data-pg-preview-mode")))
      |> Enum.sort_by(& &1.open_start)

    {existing, duplicates} =
      case matching do
        [first | rest] -> {first, rest}
        [] -> {nil, []}
      end

    matching_ids = MapSet.new(matching, & &1.id)

    dark? =
      Enum.any?(styles, fn node ->
        if not MapSet.member?(matching_ids, node.id) and
             node.close_start - node.open_end <= @max_css_bytes do
          lower = doc |> HtmlScanner.inner_html(node) |> strip_css_comments() |> String.downcase()
          dark_selector?(lower) or prefers_dark_media?(lower)
        else
          false
        end
      end)

    root = html_root(doc)
    style_edit = style_span(doc, existing, build_style.(dark?))
    duplicate_edits = Enum.map(duplicates, fn node -> {node.open_start, node.close_end, ""} end)
    rewritten = apply_spans(html, [style_edit | duplicate_edits ++ root_spans(root, mode)])

    # Standalone components often omit the document root. Give dark utilities
    # and data-theme selectors a root in the preview without changing the file.
    if is_nil(root) and mode in [:light, :dark] do
      classes = if mode == :dark, do: ~s( class="dark"), else: ""
      tag = ~s(<html#{classes} data-theme="#{mode}">)

      pos = doctype_end(rewritten)
      apply_spans(rewritten, [{pos, pos, tag}]) <> "</html>"
    else
      rewritten
    end
  end

  defp html_root(doc) do
    Enum.find_value(doc.root_ids, fn id ->
      node = doc.nodes[id]
      if node.tag == "html", do: node
    end)
  end

  defp root_spans(nil, _mode), do: []
  defp root_spans(_root, :source), do: []

  defp root_spans(root, mode) do
    other_classes = Enum.reject(root.classes, &(&1 == "dark"))
    classes = if mode == :dark, do: other_classes ++ ["dark"], else: other_classes

    attrs = [{"class", Enum.join(classes, " ")}, {"data-theme", Atom.to_string(mode)}]

    {present, missing} =
      Enum.split_with(attrs, fn {name, _} -> Map.has_key?(root.attr_map, name) end)

    updates =
      for {name, value} <- present do
        attr = root.attr_map[name]
        # Preserve the original delimiter, including literal double quotes in
        # a single-quoted Tailwind class. Newly quoted values use double quotes.
        quote = attr.quote || "\""
        replacement = if value == "", do: "", else: name <> "=" <> quote <> value <> quote
        {attr.attr_start, attr.attr_end, replacement}
      end

    additions = for {name, value} <- missing, value != "", into: "", do: ~s( #{name}="#{value}")
    [{root.open_end - 1, root.open_end - 1, additions} | updates]
  end

  defp style_span(_doc, %{open_start: start, close_end: stop}, style), do: {start, stop, style}
  defp style_span(_doc, nil, ""), do: {0, 0, ""}

  defp style_span(doc, nil, style) do
    pos =
      case {doc.nodes[doc.head_id], doc.nodes[doc.body_id], html_root(doc)} do
        {%{closed?: true} = head, _, _} -> head.close_start
        {%{} = head, _, _} -> head.open_end
        {_, %{} = body, _} -> body.open_start
        {_, _, %{} = root} -> root.open_end
        _ -> doctype_end(doc.html)
      end

    {pos, pos, "\n" <> style <> "\n"}
  end

  defp doctype_end(html) do
    case Regex.run(~r/\A\s*<!doctype[^>]*>/i, html, return: :index) do
      [{0, bytes}] -> bytes
      _ -> 0
    end
  end

  defp apply_spans(html, edits) do
    edits
    |> Enum.sort(:desc)
    |> Enum.reduce(html, fn {start, stop, replacement}, bytes ->
      binary_part(bytes, 0, start) <>
        replacement <> binary_part(bytes, stop, byte_size(bytes) - stop)
    end)
  end

  defp build_preview_mode_style_tag(mode, tokens, has_dark_rules?) do
    mode_str = Atom.to_string(mode)
    sorted_tokens = Enum.sort_by(tokens, &elem(&1, 0))

    token_lines =
      Enum.map(sorted_tokens, fn {prop, val} -> "  #{prop}: #{val};" end)

    color_scheme_line =
      case mode do
        :dark -> ["  color-scheme: dark;"]
        :light -> ["  color-scheme: light;"]
        :source -> []
      end

    root_lines = color_scheme_line ++ token_lines

    root_rule =
      if root_lines != [] do
        selector =
          case mode do
            :dark -> ":root, html, html.dark, html[data-theme=\"dark\"]"
            :light -> ":root, html, html[data-theme=\"light\"]"
            :source -> ":root, html"
          end

        "#{selector} {\n#{Enum.join(root_lines, "\n")}\n}"
      else
        ""
      end

    fallback_rule =
      if mode == :dark and map_size(tokens) == 0 and not has_dark_rules? do
        "\nhtml[data-theme=\"dark\"], html[data-theme=\"dark\"] body {\n  background-color: #161412;\n  color: #f5f1e9;\n}"
      else
        ""
      end

    css = String.trim(root_rule <> fallback_rule)
    ~s(<style data-pg-preview-mode="#{mode_str}">\n#{css}\n</style>)
  end

  defp render_md_table(_headers, [], empty_msg), do: empty_msg

  defp render_md_table(headers, rows, _empty_msg) do
    header_line = "| " <> Enum.join(headers, " | ") <> " |"
    sep_line = "| " <> Enum.map_join(headers, " | ", fn _ -> "---" end) <> " |"
    body_lines = Enum.map(rows, fn cols -> "| " <> Enum.join(cols, " | ") <> " |" end)
    Enum.join([header_line, sep_line | body_lines], "\n")
  end

  defp format_md_code_cell("—"), do: "—"
  defp format_md_code_cell(val), do: "`" <> escape_md_cell(val) <> "`"

  defp escape_md_cell(str) do
    str
    |> String.replace("|", "\\|")
    |> String.replace("`", "'")
  end

  defp escape_md_inline(str) do
    str
    |> String.replace("|", "\\|")
    |> String.replace("\n", " ")
  end

  defp sanitize_css_comment(str) do
    str
    |> String.replace("*/", "* /")
    |> String.replace(~r/[\r\n]+/, " ")
    |> String.trim()
  end

  defp has_control_chars?(bin) do
    Enum.any?(:binary.bin_to_list(bin), fn byte -> byte < 0x20 or byte == 0x7F end)
  end
end
