defmodule FactoryHarnessUi.Design.FlowLinks do
  @moduledoc """
  Pure HTML hotspot extractor, cross-screen flow graph builder, and target
  allowlist resolver for Design Canvas Play Flow (`data-pg-link-screen`).

  Scans screen HTML in a single source-preserving pass over
  `FactoryHarnessUi.Design.HtmlScanner` without regex HTML
  parsing. Every target token is strictly validated against a bounded safe
  character set (`__back__` or `[A-Za-z0-9._-]{1,160}` without `..`) and
  resolved against the design's active screens — rejecting arbitrary URLs,
  schemes (`javascript:`, `data:`, `https:`), path traversal, self-links, and
  unknown targets cleanly.
  """

  alias FactoryHarnessUi.Design.HtmlScanner
  alias FactoryHarnessUi.Journeys.State

  @back_target "__back__"
  @link_attr "data-pg-link-screen"
  @surface_link_attr "data-pg-link-surface"
  @seam_attr "data-pg-seam"
  @safe_target_regex ~r/\A[A-Za-z0-9._-]{1,160}\z/
  @valid_seam_kinds MapSet.new(~w(in_app cross_repo_seam external_seam branch_or_exit))
  @max_bytes 524_288
  @max_links_per_screen 64
  @max_screens 128
  @max_label_chars 60
  @max_text_depth 32
  @protected_tags MapSet.new(~w(html head body script style))
  @label_excluded_tags MapSet.new(~w(script style svg math))

  @type target_kind :: :screen | :back | :invalid

  @type link_entry :: %{
          raw_target: String.t(),
          target_kind: target_kind(),
          to_screen: String.t() | nil,
          to_id: String.t() | nil,
          label: String.t(),
          tag: String.t(),
          body_path: [non_neg_integer()],
          valid?: boolean(),
          reason: atom() | nil
        }

  @type edge :: %{
          from_id: String.t(),
          to_id: String.t() | nil,
          from_screen: String.t(),
          to_screen: String.t(),
          target_kind: :screen | :back,
          label: String.t(),
          count: pos_integer()
        }

  @type graph :: %{
          edges: [edge()],
          canvas_edges: [edge()],
          surface_links: [map()],
          surface_links_by_path: %{String.t() => [map()]},
          by_screen: %{String.t() => [map()]},
          by_path: %{String.t() => [map()]},
          broken_links: [map()],
          total_links: non_neg_integer(),
          canvas_edge_count: non_neg_integer()
        }

  @doc "Returns the canonical back-navigation target token (`\"__back__\"`)."
  @spec back_target() :: String.t()
  def back_target, do: @back_target

  @doc """
  Validates whether `token` is a safe `data-pg-link-screen` target value.

  Admits `\"__back__\"` or any valid UTF-8 binary of 1..160 bytes matching
  `~r/\\A[A-Za-z0-9._-]{1,160}\\z/` that is not `\".\"` and does not contain
  `\"..\"`. Explicitly rejects empty strings, whitespace, control characters,
  path separators, schemes (`javascript:`, `data:`, `http:`, `https:`), query
  strings, fragments, quotes, and HTML angle brackets.
  """
  @spec valid_target_token?(term()) :: boolean()
  def valid_target_token?(@back_target), do: true

  def valid_target_token?(token) when is_binary(token) do
    String.valid?(token) and
      byte_size(token) in 1..160 and
      token != "." and
      not String.contains?(token, "..") and
      Regex.match?(@safe_target_regex, token)
  end

  def valid_target_token?(_other), do: false

  @doc """
  Extracts explicit hotspots and same-directory HTML anchors from one screen.

  Options:
    * `:screens` — list of active screen maps (`%{id, step, label, html_path, file_name}`)
      to validate targets against. When provided, unknown targets are flagged as
      `:missing_target` and ambiguous matches as `:ambiguous_target`.
    * `:from_screen` — canonical filename (or path) of the source screen, used
      to detect and reject self-links (`:self_link`).
    * `:from_id` — optional screen ID of the source screen for self-link checks.
  """
  @spec extract_screen_links(binary(), keyword()) ::
          {:ok,
           %{
             links: [link_entry()],
             valid_links: [link_entry()],
             broken_links: [link_entry()]
           }}
          | {:error, :invalid_html | :file_too_large}
  def extract_screen_links(html, opts \\ [])

  def extract_screen_links(html, opts) when is_binary(html) and is_list(opts) do
    cond do
      byte_size(html) > @max_bytes ->
        {:error, :file_too_large}

      not String.valid?(html) or String.contains?(html, <<0>>) ->
        {:error, :invalid_html}

      true ->
        with {:ok, doc} <- HtmlScanner.scan(html) do
          screens_opt =
            case Keyword.fetch(opts, :screens) do
              {:ok, list} when is_list(list) -> {:registry, normalize_screens(list)}
              _other -> :unconstrained
            end

          from_file = normalize_file_name(Keyword.get(opts, :from_screen))
          from_id = to_nonempty_string(Keyword.get(opts, :from_id))

          links =
            doc.nodes
            |> Map.values()
            |> Enum.filter(fn node ->
              node.in_body? and not node.in_head? and
                not MapSet.member?(@protected_tags, node.tag) and
                not is_nil(link_target(node))
            end)
            |> Enum.sort_by(& &1.id)
            |> Enum.take(@max_links_per_screen)
            |> Enum.map(&build_link_entry(doc, &1, screens_opt, from_file, from_id))

          {valid_links, broken_links} = Enum.split_with(links, & &1.valid?)

          {:ok,
           %{
             links: links,
             valid_links: valid_links,
             broken_links: broken_links
           }}
        end
    end
  end

  def extract_screen_links(_html, _opts), do: {:error, :invalid_html}

  @doc """
  Extracts cross-surface prototype exits (`data-pg-link-surface="SCRN-###"`)
  and optional `data-pg-seam` kinds in one pass over `HtmlScanner`.
  """
  @spec extract_surface_links(binary(), keyword()) ::
          {:ok, %{links: [map()], valid_links: [map()], broken_links: [map()]}}
          | {:error, :invalid_html | :file_too_large}
  def extract_surface_links(html, opts \\ [])

  def extract_surface_links(html, opts) when is_binary(html) and is_list(opts) do
    cond do
      byte_size(html) > @max_bytes ->
        {:error, :file_too_large}

      not String.valid?(html) or String.contains?(html, <<0>>) ->
        {:error, :invalid_html}

      true ->
        with {:ok, doc} <- HtmlScanner.scan(html) do
          allowed =
            case Keyword.get(opts, :allowed_surfaces) do
              list when is_list(list) -> MapSet.new(list)
              %MapSet{} = set -> set
              _ -> nil
            end

          links =
            doc.nodes
            |> Map.values()
            |> Enum.filter(fn node ->
              node.in_body? and not node.in_head? and
                not MapSet.member?(@protected_tags, node.tag) and
                Map.has_key?(node.attr_map, @surface_link_attr)
            end)
            |> Enum.sort_by(& &1.id)
            |> Enum.take(@max_links_per_screen)
            |> Enum.map(fn node ->
              raw_target = node |> attr_value(@surface_link_attr) |> String.trim()
              raw_seam = attr_value(node, @seam_attr)
              seam_kind = normalize_seam_kind(raw_seam)
              label = extract_node_label(doc, node)

              {valid?, reason, to_surface_id} =
                cond do
                  not State.canonical_surface_id?(raw_target) ->
                    {false, :invalid_surface_id, nil}

                  not is_nil(allowed) and not MapSet.member?(allowed, raw_target) ->
                    {false, :unknown_surface, raw_target}

                  true ->
                    {true, nil, raw_target}
                end

              %{
                raw_target: raw_target,
                to_surface_id: to_surface_id,
                seam_kind: seam_kind,
                label: label,
                tag: node.tag,
                body_path: node.body_path,
                valid?: valid?,
                reason: reason
              }
            end)

          {valid_links, broken_links} = Enum.split_with(links, & &1.valid?)
          {:ok, %{links: links, valid_links: valid_links, broken_links: broken_links}}
        end
    end
  end

  def extract_surface_links(_html, _opts), do: {:error, :invalid_html}

  defp normalize_seam_kind(val) when is_binary(val) do
    down = String.downcase(String.trim(val))
    if MapSet.member?(@valid_seam_kinds, down), do: down, else: "in_app"
  end

  defp normalize_seam_kind(_), do: "in_app"

  @doc """
  Builds a deduplicated cross-screen prototype flow graph from in-memory screen
  snapshots (`%{id, step, label, html_path, file_name, html}`).

  Tolerates missing or `nil` `:html` values cleanly while keeping those screens
  in the active resolution table so inbound links from other screens still
  resolve accurately.
  """
  @spec build_graph([map()]) :: graph()
  def build_graph(screen_snapshots) when is_list(screen_snapshots) do
    normalized =
      screen_snapshots
      |> Enum.take(@max_screens)
      |> normalize_screens()

    initial = %{
      edge_order: [],
      edge_map: %{},
      by_screen: %{},
      by_path: %{},
      surface_links: [],
      surface_links_by_path: %{},
      broken_links: [],
      total_links: 0
    }

    acc =
      Enum.reduce(normalized, initial, fn screen, state ->
        process_screen_snapshot(screen, normalized, state)
      end)

    edges =
      acc.edge_order
      |> Enum.reverse()
      |> Enum.map(&Map.fetch!(acc.edge_map, &1))

    canvas_edges = Enum.filter(edges, &(&1.target_kind == :screen))

    %{
      edges: edges,
      canvas_edges: canvas_edges,
      by_screen: acc.by_screen,
      by_path: acc.by_path,
      surface_links: Enum.reverse(acc.surface_links),
      surface_links_by_path: acc.surface_links_by_path,
      broken_links: Enum.reverse(acc.broken_links),
      total_links: acc.total_links,
      canvas_edge_count: length(canvas_edges)
    }
  end

  def build_graph(_other), do: empty_graph()

  @doc """
  Resolves an inbound `play_flow_navigate` target token strictly against an
  authorized list of screen items (`@items`).

  Returns:
    * `{:ok, :back}` for `\"__back__\"`
    * `{:ok, {:screen, item}}` for a unique match (exact filename -> rootname ->
      unique screen ID / slug)
    * `:error` for invalid tokens, unknown targets, ambiguous matches, or
      self-links (when `:from_screen` / `:from_id` is supplied)
  """
  @spec resolve_target(term(), [map()], keyword()) ::
          {:ok, :back} | {:ok, {:screen, map()}} | :error
  def resolve_target(raw_target, items, opts \\ [])

  def resolve_target(raw_target, items, opts)
      when is_binary(raw_target) and is_list(items) and is_list(opts) do
    cond do
      not valid_target_token?(raw_target) ->
        :error

      raw_target == @back_target ->
        {:ok, :back}

      true ->
        normalized = normalize_screens(items)
        from_file = normalize_file_name(Keyword.get(opts, :from_screen))
        from_id = to_nonempty_string(Keyword.get(opts, :from_id))

        case match_screen_token(raw_target, normalized) do
          {:ok, matched} ->
            if self_link?(matched, from_file, from_id) do
              :error
            else
              {:ok, {:screen, matched.raw}}
            end

          {:error, _reason} ->
            :error
        end
    end
  end

  def resolve_target(_raw_target, _items, _opts), do: :error

  defp empty_graph do
    %{
      edges: [],
      canvas_edges: [],
      by_screen: %{},
      by_path: %{},
      surface_links: [],
      surface_links_by_path: %{},
      broken_links: [],
      total_links: 0,
      canvas_edge_count: 0
    }
  end

  defp process_screen_snapshot(screen, all_screens, state) do
    {valid_links, broken_links} =
      if is_binary(screen.html) do
        case extract_screen_links(screen.html,
               screens: all_screens,
               from_screen: screen.file_name,
               from_id: screen.id
             ) do
          {:ok, %{valid_links: valid, broken_links: broken}} ->
            {
              Enum.map(valid, &annotate_source(&1, screen)),
              Enum.map(broken, &annotate_source(&1, screen))
            }

          {:error, _reason} ->
            {[], []}
        end
      else
        {[], []}
      end

    by_screen =
      if screen.file_name != "" do
        Map.put(state.by_screen, screen.file_name, valid_links)
      else
        state.by_screen
      end

    by_path =
      if is_binary(screen.html_path) and screen.html_path != "" do
        Map.put(state.by_path, screen.html_path, valid_links)
      else
        state.by_path
      end

    {edge_order, edge_map} =
      Enum.reduce(valid_links, {state.edge_order, state.edge_map}, fn link, {order, map} ->
        key = {screen.file_name, link.to_screen, link.target_kind}

        case Map.fetch(map, key) do
          {:ok, existing} ->
            updated_label =
              if existing.label == "" and link.label != "", do: link.label, else: existing.label

            updated = %{existing | count: existing.count + 1, label: updated_label}
            {order, Map.put(map, key, updated)}

          :error ->
            edge = %{
              from_id: screen.id,
              to_id: link.to_id,
              from_screen: screen.file_name,
              to_screen: link.to_screen,
              target_kind: link.target_kind,
              label: link.label,
              count: 1
            }

            {[key | order], Map.put(map, key, edge)}
        end
      end)

    surface_valid =
      if is_binary(screen.html) do
        case extract_surface_links(screen.html) do
          {:ok, %{valid_links: valid}} -> Enum.map(valid, &annotate_source(&1, screen))
          _ -> []
        end
      else
        []
      end

    surface_links_by_path =
      if is_binary(screen.html_path) and screen.html_path != "" and surface_valid != [] do
        Map.put(state.surface_links_by_path, screen.html_path, surface_valid)
      else
        state.surface_links_by_path
      end

    %{
      state
      | edge_order: edge_order,
        edge_map: edge_map,
        by_screen: by_screen,
        by_path: by_path,
        surface_links: Enum.reverse(surface_valid, state.surface_links),
        surface_links_by_path: surface_links_by_path,
        broken_links: Enum.reverse(broken_links, state.broken_links),
        total_links: state.total_links + length(valid_links)
    }
  end

  defp annotate_source(link, screen) do
    link
    |> Map.put(:from_id, screen.id)
    |> Map.put(:from_screen, screen.file_name)
    |> Map.put(:from_path, screen.html_path)
  end

  # ---------------------------------------------------------------------------
  # Screen link extraction & target resolution
  # ---------------------------------------------------------------------------

  # An empty explicit override disables a fallback link without editing its href.
  defp link_target(%{attr_map: %{@surface_link_attr => _}} = node) do
    if State.canonical_surface_id?(String.trim(attr_value(node, @surface_link_attr))),
      do: nil,
      else: screen_target(node)
  end

  defp link_target(node), do: screen_target(node)

  defp screen_target(node) do
    case node.attr_map[@link_attr] do
      nil -> fallback_target(node)
      %{value: "", quote: q} when q in ["'", "\""] -> nil
      attr -> attr.value || ""
    end
  end

  @doc false
  def fallback_target(node) do
    cond do
      Map.has_key?(node.attr_map, "data-pg-link-target") ->
        attr_value(node, "data-pg-link-target")

      node.tag == "a" ->
        file = String.replace_prefix(attr_value(node, "href"), "./", "")
        if String.ends_with?(file, ".html") and valid_target_token?(file), do: file

      true ->
        nil
    end
  end

  defp build_link_entry(doc, node, screens_opt, from_file, from_id) do
    raw_target = link_target(node)

    label = extract_node_label(doc, node)
    base = %{raw_target: raw_target, label: label, tag: node.tag, body_path: node.body_path || []}

    cond do
      not valid_target_token?(raw_target) ->
        Map.merge(base, %{
          target_kind: :invalid,
          to_screen: nil,
          to_id: nil,
          valid?: false,
          reason: :invalid_target
        })

      raw_target == @back_target ->
        Map.merge(base, %{
          target_kind: :back,
          to_screen: @back_target,
          to_id: nil,
          valid?: true,
          reason: nil
        })

      true ->
        resolve_link_screen(base, raw_target, screens_opt, from_file, from_id)
    end
  end

  defp resolve_link_screen(base, raw_target, {:registry, screens}, from_file, from_id) do
    case match_screen_token(raw_target, screens) do
      {:ok, target_screen} ->
        if self_link?(target_screen, from_file, from_id) do
          Map.merge(base, %{
            target_kind: :invalid,
            to_screen: nil,
            to_id: nil,
            valid?: false,
            reason: :self_link
          })
        else
          Map.merge(base, %{
            target_kind: :screen,
            to_screen: target_screen.file_name,
            to_id: target_screen.id,
            valid?: true,
            reason: nil
          })
        end

      {:error, reason} ->
        Map.merge(base, %{
          target_kind: :invalid,
          to_screen: nil,
          to_id: nil,
          valid?: false,
          reason: reason
        })
    end
  end

  defp resolve_link_screen(base, raw_target, :unconstrained, from_file, _from_id) do
    if is_binary(from_file) and from_file != "" and
         (raw_target == from_file or raw_target == Path.rootname(from_file)) do
      Map.merge(base, %{
        target_kind: :invalid,
        to_screen: nil,
        to_id: nil,
        valid?: false,
        reason: :self_link
      })
    else
      Map.merge(base, %{
        target_kind: :screen,
        to_screen: raw_target,
        to_id: nil,
        valid?: true,
        reason: nil
      })
    end
  end

  # Resolution order for a safe non-"__back__" token:
  #   1. Exact file_name match (e.g. "02-pricing.html")
  #   2. Exact Path.rootname(file_name) match (e.g. "02-pricing")
  #   3. Unique screen id match (e.g. "pricing"), falling back to unique screen
  #      slug suffix (from "<step>:<slug>" or "<step>-<slug>")
  defp match_screen_token(token, screens) do
    case unique_match(screens, &(&1.file_name != "" and &1.file_name == token)) do
      {:ok, screen} ->
        {:ok, screen}

      :ambiguous ->
        {:error, :ambiguous_target}

      :none ->
        case unique_match(screens, &(&1.root_name != "" and &1.root_name == token)) do
          {:ok, screen} ->
            {:ok, screen}

          :ambiguous ->
            {:error, :ambiguous_target}

          :none ->
            case unique_match(screens, &(&1.id != "" and &1.id == token)) do
              {:ok, screen} ->
                {:ok, screen}

              :ambiguous ->
                {:error, :ambiguous_target}

              :none ->
                case unique_match(screens, &(&1.slug != "" and &1.slug == token)) do
                  {:ok, screen} -> {:ok, screen}
                  :ambiguous -> {:error, :ambiguous_target}
                  :none -> {:error, :missing_target}
                end
            end
        end
    end
  end

  defp unique_match(screens, pred) do
    case Enum.filter(screens, pred) do
      [single] -> {:ok, single}
      [] -> :none
      _many -> :ambiguous
    end
  end

  defp self_link?(target_screen, from_file, from_id) do
    (is_binary(from_file) and from_file != "" and target_screen.file_name == from_file) or
      (is_binary(from_id) and from_id != "" and target_screen.id == from_id)
  end

  # ---------------------------------------------------------------------------
  # Human label extraction (aria-label -> inner text -> title -> alt)
  # ---------------------------------------------------------------------------

  defp extract_node_label(doc, node) do
    candidates = [
      attr_value(node, "aria-label"),
      collect_node_text(doc, node, 0) |> IO.iodata_to_binary(),
      attr_value(node, "title"),
      attr_value(node, "alt")
    ]

    Enum.find_value(candidates, "", fn raw ->
      clean = clean_label(raw)
      if clean != "", do: clean, else: nil
    end)
  end

  defp attr_value(node, name) do
    case Map.get(node.attr_map, name) do
      %{value: val} when is_binary(val) -> val
      _other -> ""
    end
  end

  defp collect_node_text(_doc, _node, depth) when depth > @max_text_depth, do: []

  defp collect_node_text(doc, node, depth) do
    if MapSet.member?(@label_excluded_tags, node.tag) do
      []
    else
      text_parts =
        Enum.map(node.text_segments, fn %{start: s, end: e} ->
          {s, binary_part(doc.html, s, e - s)}
        end)

      child_parts =
        Enum.map(node.children, fn cid ->
          child = Map.fetch!(doc.nodes, cid)
          {child.open_start, collect_node_text(doc, child, depth + 1)}
        end)

      (text_parts ++ child_parts)
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map(&elem(&1, 1))
    end
  end

  defp clean_label(raw) when is_binary(raw) do
    raw
    |> decode_basic_entities()
    |> String.replace(~r/[\x00-\x1F\x7F]+/u, " ")
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
    |> truncate_graphemes(@max_label_chars)
  end

  defp clean_label(_other), do: ""

  defp decode_basic_entities(str) do
    str
    |> String.replace("&nbsp;", " ")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&quot;", "\"")
    |> String.replace("&#39;", "'")
    |> String.replace("&apos;", "'")
    |> String.replace("&amp;", "&")
  end

  defp truncate_graphemes(str, max) do
    if String.length(str) > max do
      String.slice(str, 0, max) |> String.trim_trailing()
    else
      str
    end
  end

  # ---------------------------------------------------------------------------
  # Screen normalization & file reading
  # ---------------------------------------------------------------------------

  defp normalize_screens(screens) do
    screens
    |> Enum.filter(&is_map/1)
    |> Enum.map(&normalize_screen/1)
  end

  defp normalize_screen(raw) do
    html_path =
      to_nonempty_string(
        fetch_any_field(raw, [:html_rel, :html_path, :path, :file, :ref, :target_ref])
      )

    file_name =
      case to_nonempty_string(fetch_field(raw, :file_name)) do
        name when is_binary(name) -> Path.basename(name)
        nil -> normalize_file_name(html_path) || ""
      end

    root_name = if file_name != "", do: Path.rootname(file_name), else: ""
    step = fetch_any_field(raw, [:step, :screen_step])

    id =
      to_nonempty_string(fetch_field(raw, :id)) ||
        (file_name != "" && file_name) ||
        (is_integer(step) && Integer.to_string(step)) ||
        ""

    label =
      to_nonempty_string(fetch_any_field(raw, [:label, :title, :screen_label])) ||
        (root_name != "" && root_name) ||
        id

    slug = derive_screen_slug(id, root_name)

    html =
      case fetch_field(raw, :html) do
        bin when is_binary(bin) -> bin
        _other -> nil
      end

    %{
      id: id,
      step: step,
      label: label,
      html_path: html_path,
      file_name: file_name,
      root_name: root_name,
      slug: slug,
      html: html,
      raw: raw
    }
  end

  defp derive_screen_slug(id, root_name) do
    cond do
      is_binary(id) and String.contains?(id, ":") ->
        case String.split(id, ":", parts: 2) do
          [_prefix, suffix] when suffix != "" -> suffix
          _other -> derive_slug_from_root(root_name)
        end

      is_binary(root_name) and root_name != "" ->
        derive_slug_from_root(root_name)

      true ->
        ""
    end
  end

  defp derive_slug_from_root(root_name) when is_binary(root_name) do
    case Regex.run(~r/\A\d+-(.+)\z/, root_name) do
      [_, suffix] when suffix != "" -> suffix
      _other -> root_name
    end
  end

  defp derive_slug_from_root(_other), do: ""

  defp normalize_file_name(path) when is_binary(path) and path != "" do
    Path.basename(path)
  end

  defp normalize_file_name(_other), do: nil

  defp fetch_field(map, atom_key) do
    case Map.fetch(map, atom_key) do
      {:ok, val} -> val
      :error -> Map.get(map, Atom.to_string(atom_key))
    end
  end

  defp fetch_any_field(map, [key | rest]) do
    case Map.fetch(map, key) do
      {:ok, val} ->
        val

      :error ->
        case Map.fetch(map, Atom.to_string(key)) do
          {:ok, val} -> val
          :error -> fetch_any_field(map, rest)
        end
    end
  end

  defp fetch_any_field(_map, []), do: nil

  defp to_nonempty_string(val) when is_binary(val) and val != "", do: val
  defp to_nonempty_string(_other), do: nil
end
