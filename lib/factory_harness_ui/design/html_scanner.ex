defmodule FactoryHarnessUi.Design.HtmlScanner do
  @moduledoc """
  Pure-Elixir HTML5 source-preserving byte-span scanner for deterministic visual patching.

  Scans an HTML document once without re-serializing or mutating any bytes, recording
  exact UTF-8 byte offsets for opening tags, closing tags, attributes, direct text
  segments, and body-relative structural paths (`body_path`).

  `body_path` indexing mirrors `assets/js/design_frame_bridge.js`'s `computeBodyPath/1`
  1:1 by computing 0-based child element indices starting from `<body>` while excluding
  `<script>` and `<style>` elements at every depth.
  """

  @max_bytes 524_288

  @void_tags MapSet.new(~w(
    area base br col embed hr img input link meta param source track wbr
  ))

  @raw_text_tags MapSet.new(~w(script style textarea title xmp))

  @foreign_roots MapSet.new(~w(svg math))

  @body_path_excluded_tags MapSet.new(~w(script style))

  @p_closing_tags MapSet.new(~w(
    address article aside blockquote details div dl fieldset figcaption figure
    footer form h1 h2 h3 h4 h5 h6 header hgroup hr main menu nav ol p pre
    section table ul
  ))

  @type attr :: %{
          name: String.t(),
          attr_start: non_neg_integer(),
          attr_end: non_neg_integer(),
          name_start: non_neg_integer(),
          name_end: non_neg_integer(),
          value: String.t() | nil,
          value_start: non_neg_integer() | nil,
          value_end: non_neg_integer() | nil,
          quote: String.t() | nil
        }

  @type text_segment :: %{
          start: non_neg_integer(),
          end: non_neg_integer()
        }

  @type node_info :: %{
          id: pos_integer(),
          parent_id: pos_integer() | nil,
          tag: String.t(),
          open_start: non_neg_integer(),
          open_end: non_neg_integer(),
          close_start: non_neg_integer(),
          close_end: non_neg_integer(),
          void?: boolean(),
          self_closing?: boolean(),
          closed?: boolean(),
          raw_text?: boolean(),
          in_head?: boolean(),
          in_body?: boolean(),
          body_path: [non_neg_integer()] | nil,
          attrs: [attr()],
          attr_map: %{String.t() => attr()},
          class_attr: attr() | nil,
          id_attr: attr() | nil,
          dom_id: String.t() | nil,
          classes: [String.t()],
          children: [pos_integer()],
          structural_children: [pos_integer()],
          text_segments: [text_segment()],
          comment_count: non_neg_integer()
        }

  @type document :: %{
          html: String.t(),
          nodes: %{pos_integer() => node_info()},
          root_ids: [pos_integer()],
          head_id: pos_integer() | nil,
          body_id: pos_integer() | nil,
          body_child_ids: [pos_integer()],
          by_body_path: %{[non_neg_integer()] => pos_integer()},
          by_body_dom_id: %{String.t() => [pos_integer()]}
        }

  @doc """
  Scans an HTML document and returns its source-preserving byte-span index.
  """
  @spec scan(binary()) :: {:ok, document()} | {:error, :invalid_html | :file_too_large}
  def scan(html) when is_binary(html) do
    cond do
      byte_size(html) > @max_bytes ->
        {:error, :file_too_large}

      not String.valid?(html) or String.contains?(html, <<0>>) ->
        {:error, :invalid_html}

      true ->
        state = %{
          html: html,
          size: byte_size(html),
          nodes: %{},
          next_id: 1,
          root_ids: [],
          stack: [],
          text_start: nil
        }

        final_state = scan_loop(html, 0, state)
        {:ok, finalize(final_state)}
    end
  end

  def scan(_other), do: {:error, :invalid_html}

  @doc """
  Returns the exact outer HTML slice for `node` from `doc.html`.
  """
  @spec outer_html(document(), node_info()) :: String.t()
  def outer_html(%{html: html}, %{open_start: s, close_end: e}) when e >= s do
    binary_part(html, s, e - s)
  end

  @doc """
  Returns the exact inner HTML slice for `node` from `doc.html`.
  """
  @spec inner_html(document(), node_info()) :: String.t()
  def inner_html(%{html: html}, %{open_end: s, close_start: e}) when e >= s do
    binary_part(html, s, e - s)
  end

  @doc """
  Returns the `node_info` at `body_path`, or `nil` if not present.
  """
  @spec node_at_body_path(document(), [non_neg_integer()]) :: node_info() | nil
  def node_at_body_path(%{by_body_path: by_path, nodes: nodes}, body_path)
      when is_list(body_path) do
    case Map.get(by_path, body_path) do
      nil -> nil
      id -> Map.get(nodes, id)
    end
  end

  @doc """
  Returns all `node_info` structs in `<body>` matching the given literal `dom_id`.
  """
  @spec nodes_by_dom_id(document(), String.t()) :: [node_info()]
  def nodes_by_dom_id(%{by_body_dom_id: by_dom_id, nodes: nodes}, dom_id)
      when is_binary(dom_id) do
    by_dom_id
    |> Map.get(dom_id, [])
    |> Enum.map(&Map.fetch!(nodes, &1))
  end

  # ---------------------------------------------------------------------------
  # Main scanning loop (binary pattern matching for zero-copy UTF-8 byte spans)
  # ---------------------------------------------------------------------------

  defp scan_loop(<<>>, pos, state) do
    state
    |> flush_text(pos)
    |> close_remaining_stack(pos)
  end

  # Comment: <!-- ... -->
  defp scan_loop(<<"<!--", rest::binary>>, pos, state) do
    state = state |> flush_text(pos) |> increment_comment_count()
    {after_comment, next_pos} = scan_comment(rest, pos + 4)
    scan_loop(after_comment, next_pos, state)
  end

  # CDATA section: <![CDATA[ ... ]]>
  defp scan_loop(<<"<![CDATA[", rest::binary>>, pos, state) do
    state = flush_text(state, pos)
    {after_cdata, next_pos} = scan_until_bytes(rest, pos + 9, "]]>")
    scan_loop(after_cdata, next_pos, state)
  end

  # Declaration / DOCTYPE / bogus comment: <! ... >
  defp scan_loop(<<"<!", rest::binary>>, pos, state) do
    state = flush_text(state, pos)
    {after_decl, next_pos} = scan_until_gt(rest, pos + 2)
    scan_loop(after_decl, next_pos, state)
  end

  # Processing instruction / XML decl: <? ... >
  defp scan_loop(<<"<?", rest::binary>>, pos, state) do
    state = flush_text(state, pos)
    {after_pi, next_pos} = scan_until_gt(rest, pos + 2)
    scan_loop(after_pi, next_pos, state)
  end

  # Closing tag: </tagname ... >
  defp scan_loop(<<"</", first, rest::binary>>, pos, state)
       when first in ?A..?Z or first in ?a..?z do
    state = flush_text(state, pos)
    {raw_name, after_name, name_end} = scan_tag_name(rest, pos + 3, <<first>>)
    tag = String.downcase(raw_name)
    {after_close, close_end} = scan_until_gt(after_name, name_end)
    state = handle_close_tag(state, tag, pos, close_end)
    scan_loop(after_close, close_end, state)
  end

  # Opening tag: <tagname ... >
  defp scan_loop(<<"<", first, rest::binary>>, pos, state)
       when first in ?A..?Z or first in ?a..?z do
    state = flush_text(state, pos)
    {raw_name, after_name, name_end} = scan_tag_name(rest, pos + 2, <<first>>)
    tag = String.downcase(raw_name)

    {attrs, trailing_slash?, after_open, open_end} =
      scan_attributes(after_name, name_end, state.html, [])

    state = handle_open_tag(state, tag, attrs, trailing_slash?, pos, open_end)

    if MapSet.member?(@raw_text_tags, tag) do
      # Raw-text/RCDATA elements consume everything up to matching </tag>
      {raw_node_id, state} = pop_top_raw_node(state)

      {close_start, close_end, closed?, after_raw} =
        scan_raw_text_end(after_open, open_end, tag)

      state =
        finalize_raw_text_node(state, raw_node_id, open_end, close_start, close_end, closed?)

      scan_loop(after_raw, close_end, state)
    else
      scan_loop(after_open, open_end, state)
    end
  end

  # Any other byte (including stray '<' like "a < b") is text content
  defp scan_loop(<<_byte, rest::binary>>, pos, state) do
    state = if is_nil(state.text_start), do: %{state | text_start: pos}, else: state
    scan_loop(rest, pos + 1, state)
  end

  # ---------------------------------------------------------------------------
  # Comment, declaration, and raw-text scanners
  # ---------------------------------------------------------------------------

  # HTML5 abrupt-closing comments: <!--> and <!--->
  defp scan_comment(<<">", rest::binary>>, pos), do: {rest, pos + 1}
  defp scan_comment(<<"->", rest::binary>>, pos), do: {rest, pos + 2}
  defp scan_comment(bin, pos), do: scan_until_bytes(bin, pos, "-->")

  defp scan_until_bytes(<<>>, pos, _needle), do: {<<>>, pos}

  defp scan_until_bytes(bin, pos, needle) do
    case :binary.match(bin, needle) do
      {idx, len} ->
        advance = idx + len
        <<_skipped::binary-size(advance), rest::binary>> = bin
        {rest, pos + advance}

      :nomatch ->
        {<<>>, pos + byte_size(bin)}
    end
  end

  defp scan_until_gt(<<>>, pos), do: {<<>>, pos}
  defp scan_until_gt(<<">", rest::binary>>, pos), do: {rest, pos + 1}
  defp scan_until_gt(<<_byte, rest::binary>>, pos), do: scan_until_gt(rest, pos + 1)

  # Scans raw-text/RCDATA body until case-insensitive `</tag` followed by
  # ASCII whitespace, `/`, or `>`.
  defp scan_raw_text_end(bin, pos, tag) do
    tag_len = byte_size(tag)
    do_scan_raw_text_end(bin, pos, tag, tag_len)
  end

  defp do_scan_raw_text_end(<<>>, pos, _tag, _tag_len) do
    {pos, pos, false, <<>>}
  end

  defp do_scan_raw_text_end(<<"</", rest::binary>>, pos, tag, tag_len) do
    case rest do
      <<candidate::binary-size(tag_len), next_byte, tail::binary>>
      when next_byte in [?>, ?/, ?\s, ?\t, ?\n, ?\r, ?\f] ->
        if String.downcase(candidate) == tag do
          if next_byte == ?> do
            {pos, pos + 2 + tag_len + 1, true, tail}
          else
            {after_close, close_end} = scan_until_gt(tail, pos + 2 + tag_len + 1)
            {pos, close_end, true, after_close}
          end
        else
          do_scan_raw_text_end(rest, pos + 2, tag, tag_len)
        end

      _other ->
        do_scan_raw_text_end(rest, pos + 2, tag, tag_len)
    end
  end

  defp do_scan_raw_text_end(<<_byte, rest::binary>>, pos, tag, tag_len) do
    do_scan_raw_text_end(rest, pos + 1, tag, tag_len)
  end

  # ---------------------------------------------------------------------------
  # Tag name and attribute scanners
  # ---------------------------------------------------------------------------

  defp scan_tag_name(<<c, rest::binary>>, pos, acc)
       when c in ?A..?Z or c in ?a..?z or c in ?0..?9 or c in [?-, ?_, ?:] do
    scan_tag_name(rest, pos + 1, <<acc::binary, c>>)
  end

  defp scan_tag_name(rest, pos, acc), do: {acc, rest, pos}

  defp scan_attributes(bin, pos, html, acc) do
    {bin, pos} = skip_ws(bin, pos)

    case bin do
      <<>> ->
        {Enum.reverse(acc), false, <<>>, pos}

      <<">", rest::binary>> ->
        {Enum.reverse(acc), false, rest, pos + 1}

      <<"/>", rest::binary>> ->
        {Enum.reverse(acc), true, rest, pos + 2}

      <<"/", rest::binary>> ->
        # Stray slash inside open tag (e.g. `<div / class="a">`)
        scan_attributes(rest, pos + 1, html, acc)

      _other ->
        {attr, rest, next_pos} = scan_single_attribute(bin, pos, html)

        if attr do
          scan_attributes(rest, next_pos, html, [attr | acc])
        else
          # Unparseable byte (e.g. stray '='), advance one byte to guarantee progress
          <<_byte, tail::binary>> = rest
          scan_attributes(tail, next_pos + 1, html, acc)
        end
    end
  end

  defp scan_single_attribute(bin, pos, html) do
    name_start = pos
    {raw_name, rest, name_end} = scan_attr_name(bin, pos, <<>>)

    if raw_name == <<>> do
      {nil, bin, pos}
    else
      name = String.downcase(raw_name)
      {after_ws, ws_pos} = skip_ws(rest, name_end)

      case after_ws do
        <<"=", after_eq::binary>> ->
          {val_bin, val_pos} = skip_ws(after_eq, ws_pos + 1)
          {quote_char, value_start, value_end, tail, attr_end} = scan_attr_value(val_bin, val_pos)

          value =
            if value_end >= value_start do
              binary_part(html, value_start, value_end - value_start)
            else
              ""
            end

          attr = %{
            name: name,
            attr_start: name_start,
            attr_end: attr_end,
            name_start: name_start,
            name_end: name_end,
            value: value,
            value_start: value_start,
            value_end: value_end,
            quote: quote_char
          }

          {attr, tail, attr_end}

        _boolean_attr ->
          attr = %{
            name: name,
            attr_start: name_start,
            attr_end: name_end,
            name_start: name_start,
            name_end: name_end,
            value: nil,
            value_start: nil,
            value_end: nil,
            quote: nil
          }

          {attr, rest, name_end}
      end
    end
  end

  defp scan_attr_name(<<c, rest::binary>>, pos, acc)
       when c not in [?\s, ?\t, ?\n, ?\r, ?\f, ?=, ?>, ?/, ?", ?'] do
    scan_attr_name(rest, pos + 1, <<acc::binary, c>>)
  end

  defp scan_attr_name(rest, pos, acc), do: {acc, rest, pos}

  defp scan_attr_value(<<"\"", rest::binary>>, pos) do
    value_start = pos + 1
    {value_end, tail, attr_end} = scan_quoted_value(rest, value_start, ?")
    {"\"", value_start, value_end, tail, attr_end}
  end

  defp scan_attr_value(<<"'", rest::binary>>, pos) do
    value_start = pos + 1
    {value_end, tail, attr_end} = scan_quoted_value(rest, value_start, ?')
    {"'", value_start, value_end, tail, attr_end}
  end

  defp scan_attr_value(bin, pos) do
    value_start = pos
    {value_end, tail} = scan_unquoted_value(bin, pos)
    {nil, value_start, value_end, tail, value_end}
  end

  defp scan_quoted_value(<<>>, pos, _q), do: {pos, <<>>, pos}
  defp scan_quoted_value(<<q, rest::binary>>, pos, q), do: {pos, rest, pos + 1}

  defp scan_quoted_value(<<_byte, rest::binary>>, pos, q),
    do: scan_quoted_value(rest, pos + 1, q)

  defp scan_unquoted_value(<<>>, pos), do: {pos, <<>>}

  defp scan_unquoted_value(<<c, _rest::binary>> = bin, pos)
       when c in [?\s, ?\t, ?\n, ?\r, ?\f, ?>] do
    {pos, bin}
  end

  defp scan_unquoted_value(<<_byte, rest::binary>>, pos),
    do: scan_unquoted_value(rest, pos + 1)

  defp skip_ws(<<c, rest::binary>>, pos) when c in [?\s, ?\t, ?\n, ?\r, ?\f],
    do: skip_ws(rest, pos + 1)

  defp skip_ws(bin, pos), do: {bin, pos}

  # ---------------------------------------------------------------------------
  # Open/close tree building & HTML5 implicit closing
  # ---------------------------------------------------------------------------

  defp handle_open_tag(state, tag, attrs, trailing_slash?, open_start, open_end) do
    state = maybe_implicit_close(state, tag, open_start)
    id = state.next_id
    parent_id = List.first(state.stack)
    void? = MapSet.member?(@void_tags, tag)
    raw_text? = MapSet.member?(@raw_text_tags, tag)
    in_foreign? = in_foreign_content?(state)

    self_closing? =
      trailing_slash? and (void? or MapSet.member?(@foreign_roots, tag) or in_foreign?)

    {attr_map, class_attr, id_attr} = index_attrs(attrs)

    dom_id =
      case id_attr do
        %{value: val} when is_binary(val) and val != "" -> val
        _other -> nil
      end

    classes =
      case class_attr do
        %{value: val} when is_binary(val) -> String.split(val, ~r/\s+/, trim: true)
        _other -> []
      end

    closed_immediately? = void? or (self_closing? and not raw_text?)

    node = %{
      id: id,
      parent_id: parent_id,
      tag: tag,
      open_start: open_start,
      open_end: open_end,
      close_start: open_end,
      close_end: open_end,
      void?: void?,
      self_closing?: self_closing?,
      closed?: closed_immediately?,
      raw_text?: raw_text?,
      in_head?: false,
      in_body?: false,
      body_path: nil,
      attrs: attrs,
      attr_map: attr_map,
      class_attr: class_attr,
      id_attr: id_attr,
      dom_id: dom_id,
      classes: classes,
      children: [],
      structural_children: [],
      text_segments: [],
      comment_count: 0
    }

    nodes = Map.put(state.nodes, id, node)

    {nodes, root_ids} =
      case parent_id do
        nil ->
          {nodes, [id | state.root_ids]}

        pid ->
          updated_parent = Map.update!(nodes, pid, fn p -> %{p | children: [id | p.children]} end)
          {updated_parent, state.root_ids}
      end

    stack =
      if closed_immediately? do
        state.stack
      else
        [id | state.stack]
      end

    %{state | nodes: nodes, next_id: id + 1, root_ids: root_ids, stack: stack}
  end

  defp pop_top_raw_node(%{stack: [id | rest]} = state) do
    {id, %{state | stack: rest}}
  end

  defp finalize_raw_text_node(state, id, open_end, close_start, close_end, closed?) do
    segments =
      if close_start > open_end do
        [%{start: open_end, end: close_start}]
      else
        []
      end

    nodes =
      Map.update!(state.nodes, id, fn node ->
        %{
          node
          | close_start: close_start,
            close_end: close_end,
            closed?: closed?,
            text_segments: segments
        }
      end)

    %{state | nodes: nodes}
  end

  defp handle_close_tag(state, tag, close_start, close_end) do
    case find_matching_in_stack(state.stack, state.nodes, tag, []) do
      :not_found ->
        state

      {:found, above_ids, target_id, remaining_stack} ->
        nodes =
          Enum.reduce(above_ids, state.nodes, fn unclosed_id, acc ->
            Map.update!(acc, unclosed_id, fn node ->
              %{node | close_start: close_start, close_end: close_start, closed?: false}
            end)
          end)

        nodes =
          Map.update!(nodes, target_id, fn node ->
            %{node | close_start: close_start, close_end: close_end, closed?: true}
          end)

        %{state | nodes: nodes, stack: remaining_stack}
    end
  end

  defp find_matching_in_stack([], _nodes, _tag, _above), do: :not_found

  defp find_matching_in_stack([id | rest], nodes, tag, above) do
    node = Map.fetch!(nodes, id)

    cond do
      node.tag == tag ->
        {:found, above, id, rest}

      # Never cross html/body boundary for a stray mismatched inner closing tag
      node.tag in ["html", "body"] and tag not in ["html", "body"] ->
        :not_found

      true ->
        find_matching_in_stack(rest, nodes, tag, [id | above])
    end
  end

  defp maybe_implicit_close(%{stack: [top_id | rest]} = state, new_tag, pos) do
    top = Map.fetch!(state.nodes, top_id)

    should_close? =
      cond do
        top.tag == "p" and MapSet.member?(@p_closing_tags, new_tag) -> true
        top.tag == "li" and new_tag == "li" -> true
        top.tag in ["dt", "dd"] and new_tag in ["dt", "dd"] -> true
        top.tag == "option" and new_tag in ["option", "optgroup"] -> true
        top.tag in ["td", "th"] and new_tag in ["td", "th", "tr"] -> true
        top.tag == "tr" and new_tag == "tr" -> true
        top.tag == "head" and new_tag == "body" -> true
        true -> false
      end

    if should_close? do
      nodes =
        Map.update!(state.nodes, top_id, fn node ->
          %{node | close_start: pos, close_end: pos, closed?: false}
        end)

      maybe_implicit_close(%{state | nodes: nodes, stack: rest}, new_tag, pos)
    else
      state
    end
  end

  defp maybe_implicit_close(state, _new_tag, _pos), do: state

  defp in_foreign_content?(%{stack: stack, nodes: nodes}) do
    Enum.any?(stack, fn id ->
      MapSet.member?(@foreign_roots, Map.fetch!(nodes, id).tag)
    end)
  end

  defp flush_text(%{text_start: nil} = state, _pos), do: state

  defp flush_text(%{text_start: start, stack: [parent_id | _]} = state, pos) when pos > start do
    nodes =
      Map.update!(state.nodes, parent_id, fn parent ->
        %{parent | text_segments: [%{start: start, end: pos} | parent.text_segments]}
      end)

    %{state | nodes: nodes, text_start: nil}
  end

  defp flush_text(state, _pos), do: %{state | text_start: nil}

  defp increment_comment_count(%{stack: [parent_id | _]} = state) do
    nodes =
      Map.update!(state.nodes, parent_id, fn parent ->
        %{parent | comment_count: parent.comment_count + 1}
      end)

    %{state | nodes: nodes}
  end

  defp increment_comment_count(state), do: state

  defp close_remaining_stack(%{stack: []} = state, _pos), do: state

  defp close_remaining_stack(%{stack: stack, nodes: nodes} = state, pos) do
    nodes =
      Enum.reduce(stack, nodes, fn id, acc ->
        Map.update!(acc, id, fn node ->
          %{node | close_start: pos, close_end: pos, closed?: false}
        end)
      end)

    %{state | nodes: nodes, stack: []}
  end

  defp index_attrs(attrs) do
    Enum.reduce(attrs, {%{}, nil, nil}, fn attr, {map, class_attr, id_attr} ->
      # First attribute wins in HTML5 DOM
      map = Map.put_new(map, attr.name, attr)
      class_attr = if is_nil(class_attr) and attr.name == "class", do: attr, else: class_attr
      id_attr = if is_nil(id_attr) and attr.name == "id", do: attr, else: id_attr
      {map, class_attr, id_attr}
    end)
  end

  # ---------------------------------------------------------------------------
  # Post-scan tree finalization and `body_path` indexing
  # ---------------------------------------------------------------------------

  defp finalize(state) do
    root_ids = Enum.reverse(state.root_ids)

    nodes =
      Map.new(state.nodes, fn {id, node} ->
        children = Enum.reverse(node.children)
        text_segments = Enum.reverse(node.text_segments)
        {id, %{node | children: children, text_segments: text_segments}}
      end)

    nodes =
      Map.new(nodes, fn {id, node} ->
        structural =
          Enum.reject(node.children, fn cid ->
            MapSet.member?(@body_path_excluded_tags, Map.fetch!(nodes, cid).tag)
          end)

        {id, %{node | structural_children: structural}}
      end)

    head_id = find_first_tag(root_ids, nodes, "head")
    body_id = find_first_tag(root_ids, nodes, "body")

    nodes =
      if head_id do
        mark_head_subtree(nodes, head_id)
      else
        nodes
      end

    {nodes, body_child_ids, by_body_path, by_body_dom_id} =
      cond do
        body_id != nil ->
          body_node = Map.fetch!(nodes, body_id)
          nodes = Map.put(nodes, body_id, %{body_node | in_body?: true, body_path: []})

          {nodes, by_path, by_dom_id} =
            index_body_children(
              nodes,
              body_node.children,
              [],
              %{[] => body_id},
              %{}
            )

          {nodes, body_node.structural_children, by_path, by_dom_id}

        true ->
          virtual_roots = virtual_body_children(root_ids, nodes, head_id)

          {nodes, by_path, by_dom_id} =
            index_body_children(nodes, virtual_roots, [], %{}, %{})

          structural_roots =
            Enum.reject(virtual_roots, fn cid ->
              MapSet.member?(@body_path_excluded_tags, Map.fetch!(nodes, cid).tag)
            end)

          {nodes, structural_roots, by_path, by_dom_id}
      end

    by_body_dom_id =
      Map.new(by_body_dom_id, fn {dom_id, ids} -> {dom_id, Enum.reverse(ids)} end)

    %{
      html: state.html,
      nodes: nodes,
      root_ids: root_ids,
      head_id: head_id,
      body_id: body_id,
      body_child_ids: body_child_ids,
      by_body_path: by_body_path,
      by_body_dom_id: by_body_dom_id
    }
  end

  defp find_first_tag(root_ids, nodes, target_tag) do
    Enum.find_value(root_ids, fn id ->
      node = Map.fetch!(nodes, id)

      cond do
        node.tag == target_tag ->
          id

        node.tag == "html" ->
          Enum.find(node.children, fn cid -> Map.fetch!(nodes, cid).tag == target_tag end)

        true ->
          nil
      end
    end)
  end

  defp virtual_body_children(root_ids, nodes, head_id) do
    case find_first_tag(root_ids, nodes, "html") do
      nil ->
        Enum.reject(root_ids, &(&1 == head_id))

      html_id ->
        nodes
        |> Map.fetch!(html_id)
        |> Map.fetch!(:children)
        |> Enum.reject(&(&1 == head_id))
    end
  end

  defp mark_head_subtree(nodes, id) do
    node = Map.fetch!(nodes, id)
    nodes = Map.put(nodes, id, %{node | in_head?: true, in_body?: false, body_path: nil})

    Enum.reduce(node.children, nodes, fn child_id, acc ->
      mark_head_subtree(acc, child_id)
    end)
  end

  defp index_body_children(nodes, child_ids, parent_path, by_path, by_dom_id) do
    {nodes, by_path, by_dom_id, _idx} =
      Enum.reduce(child_ids, {nodes, by_path, by_dom_id, 0}, fn cid,
                                                                {acc_nodes, acc_path, acc_dom,
                                                                 idx} ->
        child = Map.fetch!(acc_nodes, cid)

        if MapSet.member?(@body_path_excluded_tags, child.tag) do
          acc_nodes = mark_body_excluded_subtree(acc_nodes, cid)
          {acc_nodes, acc_path, acc_dom, idx}
        else
          path = parent_path ++ [idx]
          updated_child = %{child | in_body?: true, body_path: path}
          acc_nodes = Map.put(acc_nodes, cid, updated_child)
          acc_path = Map.put(acc_path, path, cid)

          acc_dom =
            if is_binary(child.dom_id) and child.dom_id != "" do
              Map.update(acc_dom, child.dom_id, [cid], &[cid | &1])
            else
              acc_dom
            end

          {acc_nodes, acc_path, acc_dom} =
            index_body_children(acc_nodes, child.children, path, acc_path, acc_dom)

          {acc_nodes, acc_path, acc_dom, idx + 1}
        end
      end)

    {nodes, by_path, by_dom_id}
  end

  defp mark_body_excluded_subtree(nodes, id) do
    node = Map.fetch!(nodes, id)
    nodes = Map.put(nodes, id, %{node | in_body?: true, body_path: nil})

    Enum.reduce(node.children, nodes, fn child_id, acc ->
      mark_body_excluded_subtree(acc, child_id)
    end)
  end
end
