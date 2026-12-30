defmodule FactoryHarnessUi.Design.VisualPatch do
  @moduledoc """
  Deterministic server-side HTML patch engine for Design Canvas Visual Edit mode.

  Applies bounded visual edit operations (`set_text`, `set_classes`, `set_visibility`,
  `duplicate`, `reorder`, `delete`) by splicing ONLY the exact UTF-8 byte spans touched
  by each operation using `FactoryHarnessUi.Design.HtmlScanner`.

  Invariants:
  - `<head>`, `<!DOCTYPE>`, HTML comments, `<script>`, `<style>`, and all untouched
    markup stay 100% byte-identical.
  - Every class token is strictly validated before patching; invalid tokens never
    mutate the document.
  - Protected elements (`<html>`, `<head>`, `<body>`, `<script>`, `<style>`) and
    elements inside `<head>` are always refused.
  - Targets that do not resolve uniquely in static HTML (e.g., runtime JS-rendered
    DOM, shifted paths, ambiguous selectors, or complex mixed inline HTML) are NEVER
    guessed or corrupted — they are returned in `unresolved` for automatic `PlannerRunner`
    fallback via `format_fallback_prompt/3`.
  """

  alias FactoryHarnessUi.Design.Components
  alias FactoryHarnessUi.Design.FlowLinks
  alias FactoryHarnessUi.Design.HtmlDiff
  alias FactoryHarnessUi.Design.TailwindAudit
  alias FactoryHarnessUi.Design.HtmlScanner

  @max_bytes 524_288
  @max_component_bytes 131_072
  @max_ops 64
  @max_class_tokens 16
  @max_class_token_bytes 64
  @max_text_bytes 65_536
  @max_batch_matches_per_op 24
  @max_batch_labels 6

  @tailwind_class_regex ~r/\A[A-Za-z0-9_:\-\/.\[\]#%()!,@=&+*~^$?]+\z/
  @forbidden_tailwind_class_regex ~r/(?:javascript:|url\(|expression\(|@import)/i
  @protected_tags MapSet.new(~w(html head body script style))
  @interactive_link_tags MapSet.new(~w(a button input select textarea label summary))
  @insert_no_inside_tags MapSet.new(~w(
    area base br col embed hr img input link meta param source track wbr
    script style textarea title xmp svg math
  ))
  @inline_icon_tags MapSet.new(~w(svg span i img))
  @batch_eligible_kinds [
    :set_classes,
    :set_visibility,
    :set_text,
    :add_class,
    :remove_class,
    :swap_class
  ]
  @batch_structural_kinds [
    :duplicate,
    :reorder,
    :delete,
    :insert_component,
    :snap_screen_to_theme,
    :set_link_target
  ]
  @bare_generic_tags MapSet.new(~w(div span p li a))
  @generic_layout_exact MapSet.new(~w(
    container relative absolute fixed sticky static isolate isolation-auto
    visible invisible collapse sr-only not-sr-only truncate
    grow shrink flex-1 flex-auto flex-initial flex-none
    antialiased subpixel-antialiased transition
  ))
  @generic_layout_prefixes [
    "w-",
    "h-",
    "min-w-",
    "max-w-",
    "min-h-",
    "max-h-",
    "size-",
    "grid-cols-",
    "grid-rows-",
    "auto-cols-",
    "auto-rows-",
    "col-",
    "row-",
    "space-x-",
    "space-y-",
    "inset-",
    "top-",
    "right-",
    "bottom-",
    "left-",
    "start-",
    "end-",
    "z-",
    "overflow-",
    "overscroll-",
    "shrink-",
    "grow-",
    "basis-",
    "order-",
    "self-",
    "place-",
    "content-",
    "pointer-events-",
    "cursor-",
    "select-",
    "resize-",
    "scroll-",
    "snap-",
    "touch-",
    "will-change-",
    "transition-",
    "duration-",
    "ease-",
    "delay-",
    "animate-",
    "motion-",
    "aspect-",
    "object-",
    "float-",
    "clear-",
    "columns-",
    "break-",
    "box-",
    "whitespace-",
    "hyphens-"
  ]
  @styling_utility_groups MapSet.new([
                            :bg_color,
                            :text_color,
                            :font_size,
                            :font_weight,
                            :font_family,
                            :text_align,
                            :text_transform,
                            :text_decoration,
                            :font_style,
                            :leading,
                            :tracking,
                            :radius,
                            :radius_t,
                            :radius_r,
                            :radius_b,
                            :radius_l,
                            :radius_tl,
                            :radius_tr,
                            :radius_br,
                            :radius_bl,
                            :radius_s,
                            :radius_e,
                            :radius_ss,
                            :radius_se,
                            :radius_ee,
                            :radius_es,
                            :border_width,
                            :border_color,
                            :border_style,
                            :border_t_width,
                            :border_r_width,
                            :border_b_width,
                            :border_l_width,
                            :border_x_width,
                            :border_y_width,
                            :border_s_width,
                            :border_e_width,
                            :border_t_color,
                            :border_r_color,
                            :border_b_color,
                            :border_l_color,
                            :border_x_color,
                            :border_y_color,
                            :border_s_color,
                            :border_e_color,
                            :shadow,
                            :shadow_color,
                            :opacity,
                            :padding,
                            :padding_x,
                            :padding_y,
                            :padding_t,
                            :padding_r,
                            :padding_b,
                            :padding_l
                          ])
  @styling_utility_prefixes [
    "ring-",
    "bg-gradient-",
    "bg-linear-",
    "bg-radial-",
    "bg-conic-",
    "from-",
    "via-",
    "to-",
    "accent-",
    "fill-",
    "stroke-",
    "outline-",
    "divide-"
  ]

  @font_size_names MapSet.new(~w(
    xs sm base lg xl 2xl 3xl 4xl 5xl 6xl 7xl 8xl 9xl
  ))
  @text_align_classes MapSet.new(~w(
    text-left text-center text-right text-justify text-start text-end
  ))
  @text_wrap_classes MapSet.new(~w(
    text-wrap text-nowrap text-balance text-pretty text-ellipsis text-clip
  ))
  @font_weight_classes MapSet.new(~w(
    font-thin font-extralight font-light font-normal font-medium
    font-semibold font-bold font-extrabold font-black
  ))
  @text_transform_classes MapSet.new(~w(uppercase lowercase capitalize normal-case))
  @text_decoration_classes MapSet.new(~w(underline overline line-through no-underline))
  @font_style_classes MapSet.new(~w(italic not-italic))
  @display_classes MapSet.new(~w(
    block inline-block inline flex inline-flex grid inline-grid
    table inline-table contents flow-root list-item hidden
  ))
  @flex_dir_classes MapSet.new(~w(flex-row flex-row-reverse flex-col flex-col-reverse))
  @flex_wrap_classes MapSet.new(~w(flex-wrap flex-wrap-reverse flex-nowrap))
  @justify_classes MapSet.new(~w(
    justify-normal justify-start justify-end justify-center
    justify-between justify-around justify-evenly justify-stretch
  ))
  @align_classes MapSet.new(~w(
    items-start items-end items-center items-baseline items-stretch
  ))
  @border_width_classes MapSet.new(~w(border border-0 border-2 border-4 border-8))
  @border_style_classes MapSet.new(~w(
    border-solid border-dashed border-dotted border-double border-hidden border-none
  ))
  @shadow_size_classes MapSet.new(~w(
    shadow shadow-2xs shadow-xs shadow-sm shadow-md shadow-lg shadow-xl shadow-2xl
    shadow-inner shadow-none
  ))
  @bg_non_color_exact MapSet.new(~w(
    bg-fixed bg-local bg-scroll bg-repeat bg-no-repeat bg-auto bg-cover bg-contain
    bg-bottom bg-center bg-left bg-right bg-top bg-none
  ))
  @bg_non_color_prefixes [
    "bg-clip-",
    "bg-origin-",
    "bg-repeat-",
    "bg-left-",
    "bg-right-",
    "bg-top-",
    "bg-bottom-",
    "bg-gradient-",
    "bg-linear-",
    "bg-radial-",
    "bg-conic-",
    "bg-blend-"
  ]
  @directional_radius_atoms %{
    "t" => :radius_t,
    "r" => :radius_r,
    "b" => :radius_b,
    "l" => :radius_l,
    "tl" => :radius_tl,
    "tr" => :radius_tr,
    "br" => :radius_br,
    "bl" => :radius_bl,
    "s" => :radius_s,
    "e" => :radius_e,
    "ss" => :radius_ss,
    "se" => :radius_se,
    "ee" => :radius_ee,
    "es" => :radius_es
  }
  @directional_radius_prefixes Map.keys(@directional_radius_atoms)
  @directional_border_width_atoms %{
    "t" => :border_t_width,
    "r" => :border_r_width,
    "b" => :border_b_width,
    "l" => :border_l_width,
    "x" => :border_x_width,
    "y" => :border_y_width,
    "s" => :border_s_width,
    "e" => :border_e_width
  }
  @directional_border_color_atoms %{
    "t" => :border_t_color,
    "r" => :border_r_color,
    "b" => :border_b_color,
    "l" => :border_l_color,
    "x" => :border_x_color,
    "y" => :border_y_color,
    "s" => :border_s_color,
    "e" => :border_e_color
  }
  @directional_border_prefixes Map.keys(@directional_border_width_atoms)

  @group_aliases %{
    "font_size" => :font_size,
    "font_family" => :font_family,
    "font_weight" => :font_weight,
    "leading" => :leading,
    "line_height" => :leading,
    "tracking" => :tracking,
    "letter_spacing" => :tracking,
    "text_align" => :text_align,
    "text_transform" => :text_transform,
    "text_case" => :text_transform,
    "case" => :text_transform,
    "text_decoration" => :text_decoration,
    "decoration" => :text_decoration,
    "font_style" => :font_style,
    "text_color" => :text_color,
    "bg_color" => :bg_color,
    "fill" => :bg_color,
    "background_color" => :bg_color,
    "padding" => :padding,
    "padding_x" => :padding_x,
    "px" => :padding_x,
    "padding_y" => :padding_y,
    "py" => :padding_y,
    "padding_t" => :padding_t,
    "pt" => :padding_t,
    "padding_r" => :padding_r,
    "pr" => :padding_r,
    "padding_b" => :padding_b,
    "pb" => :padding_b,
    "padding_l" => :padding_l,
    "pl" => :padding_l,
    "margin" => :margin,
    "margin_x" => :margin_x,
    "mx" => :margin_x,
    "margin_y" => :margin_y,
    "my" => :margin_y,
    "margin_t" => :margin_t,
    "mt" => :margin_t,
    "margin_r" => :margin_r,
    "mr" => :margin_r,
    "margin_b" => :margin_b,
    "mb" => :margin_b,
    "margin_l" => :margin_l,
    "ml" => :margin_l,
    "gap" => :gap,
    "gap_x" => :gap_x,
    "gap_y" => :gap_y,
    "display" => :display,
    "flow" => :display,
    "flex_dir" => :flex_dir,
    "flex_direction" => :flex_dir,
    "flex_wrap" => :flex_wrap,
    "wrap" => :flex_wrap,
    "justify" => :justify,
    "justify_content" => :justify,
    "align" => :align,
    "align_items" => :align,
    "items" => :align,
    "radius" => :radius,
    "border_radius" => :radius,
    "rounded" => :radius,
    "border_width" => :border_width,
    "border_color" => :border_color,
    "opacity" => :opacity,
    "shadow" => :shadow,
    "box_shadow" => :shadow
  }

  @type result :: %{
          html: String.t(),
          changed?: boolean(),
          applied: [map()],
          unresolved: [map()]
        }

  @doc """
  Applies a bounded sequence of visual edit operations deterministically to `html`.

  Re-scans after each mutating operation so chained operations (e.g. `duplicate`
  followed by `set_text` or `reorder`) see updated `body_path` indices and byte spans.
  """
  @spec apply_ops(String.t(), [map()]) ::
          {:ok, result()} | {:error, :invalid_html | :too_many_ops | :file_too_large}
  def apply_ops(html, ops) when is_binary(html) and is_list(ops) do
    cond do
      byte_size(html) > @max_bytes ->
        {:error, :file_too_large}

      not String.valid?(html) or String.contains?(html, <<0>>) ->
        {:error, :invalid_html}

      length(ops) > @max_ops ->
        {:error, :too_many_ops}

      ops == [] ->
        {:ok, %{html: html, changed?: false, applied: [], unresolved: []}}

      true ->
        with {:ok, doc} <- HtmlScanner.scan(html),
             {:ok, final, applied, unresolved} <- patch_ops(doc, ops, [], []) do
          {:ok, %{html: final, changed?: final != html, applied: applied, unresolved: unresolved}}
        end
    end
  end

  def apply_ops(_html, _ops), do: {:error, :invalid_html}

  @type batch_strategy :: :strict | :relaxed

  @type batch_screen_preview :: %{
          id: String.t(),
          step: pos_integer() | nil,
          label: String.t(),
          path: String.t() | nil,
          sha256: String.t() | nil,
          status: :matched | :no_match | :unsupported,
          error_reason: atom() | nil,
          match_count: non_neg_integer(),
          matched_labels: [String.t()],
          added_lines: non_neg_integer(),
          removed_lines: non_neg_integer(),
          changed?: boolean(),
          patched_html: String.t() | nil,
          applied_count: non_neg_integer(),
          skipped_count: non_neg_integer()
        }

  @type batch_screen_result :: %{
          html: String.t(),
          changed?: boolean(),
          status: :matched | :no_match | :unsupported,
          match_count: non_neg_integer(),
          matched_labels: [String.t()],
          added_lines: non_neg_integer(),
          removed_lines: non_neg_integer(),
          applied: [map()],
          skipped: [map()],
          excluded_structural_count: non_neg_integer(),
          excluded_agent_count: non_neg_integer(),
          eligible_op_count: non_neg_integer(),
          match_strategy: batch_strategy()
        }

  @doc """
  Partitions a list of visual edit ops into cross-screen batch-eligible ops
  (`:set_classes`, `:set_visibility`, `:set_text` without `needs_agent?`),
  excluded single-screen structural ops (`:duplicate`, `:reorder`, `:delete`),
  agent-only fallback ops, and unsupported ops.
  """
  @spec classify_batch_ops([map()]) :: %{
          eligible: [map()],
          structural: [map()],
          agent_only: [map()],
          unsupported: [map()],
          eligible_count: non_neg_integer(),
          excluded_structural_count: non_neg_integer(),
          excluded_agent_count: non_neg_integer()
        }
  def classify_batch_ops(ops) when is_list(ops) do
    {eligible, structural, agent_only, unsupported} =
      Enum.reduce(ops, {[], [], [], []}, fn raw, {el, st, ag, un} ->
        op = normalize_op(raw)

        cond do
          op.needs_agent? ->
            {el, st, [op | ag], un}

          op.kind in @batch_eligible_kinds ->
            {[op | el], st, ag, un}

          op.kind in @batch_structural_kinds ->
            {el, [op | st], ag, un}

          true ->
            {el, st, ag, [op | un]}
        end
      end)

    eligible = Enum.reverse(eligible)
    structural = Enum.reverse(structural)
    agent_only = Enum.reverse(agent_only)
    unsupported = Enum.reverse(unsupported)

    %{
      eligible: eligible,
      structural: structural,
      agent_only: agent_only,
      unsupported: unsupported,
      eligible_count: length(eligible),
      excluded_structural_count: length(structural),
      excluded_agent_count: length(agent_only)
    }
  end

  def classify_batch_ops(_ops) do
    %{
      eligible: [],
      structural: [],
      agent_only: [],
      unsupported: [],
      eligible_count: 0,
      excluded_structural_count: 0,
      excluded_agent_count: 0
    }
  end

  @doc """
  Pure, read-only dry-run of deterministic cross-screen visual edits across a
  list of sibling screen snapshots (`%{id, step, label, path, sha256, html}`).

  Runs strictly outside any SQLite writer transaction. Supports
  `match_strategy:` (or `strategy:`):
    * `:strict` / `:exact` (default) — Tier 1 unique `dom_id` + Tier 2 exact
      CSS `selector` only (never uses `body_path` across sibling screens).
    * `:relaxed` / `:tag_classes` — opt-in Tier 3 semantic `tag` + shared
      primary class signature when Tier 1 and Tier 2 do not match.

  Structural ops (`:duplicate`, `:reorder`, `:delete`) are honestly excluded
  from cross-screen fan-out and reported in `excluded_structural_count`.
  """
  @spec preview_batch([map()], [map()], keyword()) ::
          {:ok,
           %{
             eligible_op_count: non_neg_integer(),
             excluded_structural_count: non_neg_integer(),
             excluded_agent_count: non_neg_integer(),
             skipped_structural: [map()],
             match_strategy: batch_strategy(),
             screens: [batch_screen_preview()]
           }}
          | {:error, :invalid_input | :too_many_ops}
  def preview_batch(screens, ops, opts \\ [])

  def preview_batch(screens, ops, opts)
      when is_list(screens) and is_list(ops) and is_list(opts) do
    if length(ops) > @max_ops do
      {:error, :too_many_ops}
    else
      strategy = normalize_batch_strategy(opts)
      classified = classify_batch_ops(ops)

      previews =
        Enum.map(screens, fn screen ->
          preview_single_batch_screen(screen, ops, classified, strategy)
        end)

      {:ok,
       %{
         eligible_op_count: classified.eligible_count,
         excluded_structural_count: classified.excluded_structural_count,
         excluded_agent_count: classified.excluded_agent_count,
         skipped_structural: classified.structural,
         match_strategy: strategy,
         screens: previews
       }}
    end
  end

  def preview_batch(_screens, _ops, _opts), do: {:error, :invalid_input}

  @doc """
  Applies cross-screen batch-eligible visual edits deterministically to one
  sibling screen's HTML string.

  Preserves the 512 KiB rescan guard, strict `original_text` exact-match guard
  for `:set_text`, and byte-exact preservation of `<!DOCTYPE>`, `<head>`,
  comments, `<script>`, `<style>`, and all untouched markup. Never holds or
  touches any database or mount resource.
  """
  @spec apply_batch_screen(String.t(), [map()], keyword()) ::
          {:ok, batch_screen_result()} | {:error, :invalid_html | :too_many_ops | :file_too_large}
  def apply_batch_screen(html, ops, opts \\ [])

  def apply_batch_screen(html, ops, opts)
      when is_binary(html) and is_list(ops) and is_list(opts) do
    cond do
      byte_size(html) > @max_bytes ->
        {:error, :file_too_large}

      not String.valid?(html) or String.contains?(html, <<0>>) ->
        {:error, :invalid_html}

      length(ops) > @max_ops ->
        {:error, :too_many_ops}

      true ->
        strategy = normalize_batch_strategy(opts)
        classified = classify_batch_ops(ops)
        do_apply_batch_screen(html, classified, strategy)
    end
  end

  def apply_batch_screen(_html, _ops, _opts), do: {:error, :invalid_html}

  defp do_apply_batch_screen(html, classified, strategy) do
    base_skipped =
      Enum.map(classified.structural, fn op ->
        %{id: op.id, kind: op.kind, reason: :structural_single_screen_only}
      end) ++
        Enum.map(classified.agent_only, fn op ->
          %{id: op.id, kind: op.kind, reason: :agent_only}
        end) ++
        Enum.map(classified.unsupported, fn op ->
          %{id: op.id, kind: op.kind, reason: :unsupported_op}
        end)

    if classified.eligible == [] do
      status =
        if classified.structural != [] or classified.agent_only != [] or
             classified.unsupported != [] do
          :unsupported
        else
          :no_match
        end

      {:ok,
       %{
         html: html,
         changed?: false,
         status: status,
         match_count: 0,
         matched_labels: [],
         added_lines: 0,
         removed_lines: 0,
         applied: [],
         skipped: base_skipped,
         excluded_structural_count: classified.excluded_structural_count,
         excluded_agent_count: classified.excluded_agent_count,
         eligible_op_count: 0,
         match_strategy: strategy
       }}
    else
      with {:ok, doc} <- HtmlScanner.scan(html),
           {:ok, final_html, applied, op_skipped, matched_keys, labels} <-
             patch_batch_ops(doc, classified.eligible, strategy, [], [], MapSet.new(), []) do
        changed? = final_html != html
        match_count = MapSet.size(matched_keys)
        {added_lines, removed_lines} = batch_diff_counts(html, final_html, changed?)

        matched_labels =
          labels
          |> Enum.reverse()
          |> Enum.uniq()
          |> Enum.take(@max_batch_labels)

        status = if changed? and match_count > 0, do: :matched, else: :no_match

        {:ok,
         %{
           html: final_html,
           changed?: changed?,
           status: status,
           match_count: match_count,
           matched_labels: matched_labels,
           added_lines: added_lines,
           removed_lines: removed_lines,
           applied: Enum.reverse(applied),
           skipped: base_skipped ++ Enum.reverse(op_skipped),
           excluded_structural_count: classified.excluded_structural_count,
           excluded_agent_count: classified.excluded_agent_count,
           eligible_op_count: classified.eligible_count,
           match_strategy: strategy
         }}
      end
    end
  end

  defp preview_single_batch_screen(screen, _ops, classified, strategy) when is_map(screen) do
    path =
      to_string_or_nil(fetch_any_field(screen, [:path, :screen_path, :html_path]))

    step = fetch_any_field(screen, [:step, :screen_step])

    id =
      to_string_or_nil(fetch_field(screen, :id)) ||
        path ||
        if(is_integer(step), do: "step-#{step}", else: "screen")

    label =
      to_string_or_nil(fetch_any_field(screen, [:label, :screen_label])) ||
        (path && Path.basename(path)) ||
        id

    sha256 = to_string_or_nil(fetch_field(screen, :sha256))
    html = fetch_field(screen, :html)
    read_error = fetch_field(screen, :read_error)

    cond do
      not is_nil(read_error) ->
        unsupported_screen_preview(id, step, label, path, sha256, read_error)

      not is_binary(html) ->
        unsupported_screen_preview(id, step, label, path, sha256, :invalid_html)

      byte_size(html) > @max_bytes ->
        unsupported_screen_preview(id, step, label, path, sha256, :file_too_large)

      not String.valid?(html) or String.contains?(html, <<0>>) ->
        unsupported_screen_preview(id, step, label, path, sha256, :invalid_html)

      true ->
        case do_apply_batch_screen(html, classified, strategy) do
          {:ok, res} ->
            %{
              id: id,
              step: step,
              label: label,
              path: path,
              sha256: sha256,
              status: res.status,
              error_reason: nil,
              match_count: res.match_count,
              matched_labels: res.matched_labels,
              added_lines: res.added_lines,
              removed_lines: res.removed_lines,
              changed?: res.changed?,
              patched_html: if(res.changed?, do: res.html, else: nil),
              applied_count: length(res.applied),
              skipped_count: length(res.skipped)
            }

          {:error, reason} ->
            unsupported_screen_preview(id, step, label, path, sha256, reason)
        end
    end
  end

  defp preview_single_batch_screen(_screen, _ops, _classified, _strategy) do
    unsupported_screen_preview("screen", nil, "screen", nil, nil, :invalid_html)
  end

  defp unsupported_screen_preview(id, step, label, path, sha256, reason) do
    %{
      id: id,
      step: step,
      label: label,
      path: path,
      sha256: sha256,
      status: :unsupported,
      error_reason: reason,
      match_count: 0,
      matched_labels: [],
      added_lines: 0,
      removed_lines: 0,
      changed?: false,
      patched_html: nil,
      applied_count: 0,
      skipped_count: 0
    }
  end

  defp patch_batch_ops(doc, [], _strategy, applied, skipped, keys, labels) do
    {:ok, doc.html, applied, skipped, keys, labels}
  end

  defp patch_batch_ops(doc, [op | rest], strategy, applied, skipped, keys, labels) do
    case apply_single_batch_op(doc.html, doc, op, strategy) do
      {:ok, next_html, entry, mutated_nodes} ->
        # Preserves the strict rescan guard: stop immediately on failure.
        with {:ok, next_doc} <-
               if(next_html == doc.html, do: {:ok, doc}, else: HtmlScanner.scan(next_html)) do
          {next_keys, next_labels} =
            Enum.reduce(mutated_nodes, {keys, labels}, fn node, {k_acc, l_acc} ->
              key = node.body_path || node.id
              {MapSet.put(k_acc, key), [batch_node_label(node) | l_acc]}
            end)

          patch_batch_ops(
            next_doc,
            rest,
            strategy,
            [entry | applied],
            skipped,
            next_keys,
            next_labels
          )
        end

      {:skipped, reason} ->
        patch_batch_ops(
          doc,
          rest,
          strategy,
          applied,
          [%{id: op.id, kind: op.kind, reason: reason} | skipped],
          keys,
          labels
        )
    end
  end

  defp apply_single_batch_op(html, doc, %{kind: :set_classes} = op, strategy) do
    with :ok <- validate_class_lists(op.add_classes, op.remove_classes) do
      nodes = resolve_batch_op_targets(doc, op, strategy)

      if nodes == [] do
        {:skipped, :no_match}
      else
        explicit_group = normalize_group_name(op.group)

        {splices, mutated} =
          Enum.reduce(nodes, {[], []}, fn node, {sp_acc, node_acc} ->
            next_classes =
              update_class_list(node.classes, op.add_classes, op.remove_classes, explicit_group)

            case class_attr_splices(html, node, next_classes) do
              [] -> {sp_acc, node_acc}
              node_splices -> {node_splices ++ sp_acc, [node | node_acc]}
            end
          end)

        if splices == [] do
          {:skipped, :already_matches}
        else
          next_html = apply_splices(html, splices)
          mutated = Enum.reverse(mutated)

          {:ok, next_html,
           %{
             id: op.id,
             kind: :set_classes,
             targets_updated: length(mutated),
             summary: "Updated classes on #{length(mutated)} element(s)"
           }, mutated}
        end
      end
    else
      {:error, reason} -> {:skipped, reason}
    end
  end

  defp apply_single_batch_op(html, doc, %{kind: :set_visibility} = op, strategy) do
    if not is_boolean(op.hidden?) do
      {:skipped, :invalid_op}
    else
      nodes = resolve_batch_op_targets(doc, op, strategy)

      if nodes == [] do
        {:skipped, :no_match}
      else
        {splices, mutated} =
          Enum.reduce(nodes, {[], []}, fn node, {sp_acc, node_acc} ->
            next_classes =
              if op.hidden? do
                if "hidden" in node.classes, do: node.classes, else: node.classes ++ ["hidden"]
              else
                Enum.reject(node.classes, &(&1 == "hidden"))
              end

            case class_attr_splices(html, node, next_classes) do
              [] -> {sp_acc, node_acc}
              node_splices -> {node_splices ++ sp_acc, [node | node_acc]}
            end
          end)

        if splices == [] do
          {:skipped, :already_matches}
        else
          next_html = apply_splices(html, splices)
          mutated = Enum.reverse(mutated)

          {:ok, next_html,
           %{
             id: op.id,
             kind: :set_visibility,
             targets_updated: length(mutated),
             summary: "#{if op.hidden?, do: "Hid", else: "Showed"} #{length(mutated)} element(s)"
           }, mutated}
        end
      end
    end
  end

  defp apply_single_batch_op(html, doc, %{kind: :set_text} = op, strategy) do
    with :ok <- validate_text_payload(op.text) do
      {tier, candidates} = resolve_batch_target_with_tier(doc, op.target, strategy)

      cond do
        candidates == [] ->
          {:skipped, :no_match}

        # Never blindly replace text across screens via Tier 3 or multi-match
        # without an exact `original_text` preimage guard.
        is_nil(op.original_text) and (tier == :tier3 or length(candidates) > 1) ->
          {:skipped, :missing_original_text}

        true ->
          {splices, mutated} =
            Enum.reduce(candidates, {[], []}, fn node, {sp_acc, node_acc} ->
              with :ok <- require_editable_text_node(node),
                   {:ok, {s, e, rep}} <- compute_text_splice(html, doc, node, op),
                   existing = binary_part(html, s, e - s),
                   :ok <- check_original_text(existing, op.original_text),
                   true <- rep != existing do
                {[{s, e, rep} | sp_acc], [node | node_acc]}
              else
                _skip -> {sp_acc, node_acc}
              end
            end)

          if splices == [] do
            {:skipped, :text_mismatch}
          else
            next_html = apply_splices(html, splices)
            mutated = Enum.reverse(mutated)

            {:ok, next_html,
             %{
               id: op.id,
               kind: :set_text,
               targets_updated: length(mutated),
               summary: "Updated text on #{length(mutated)} element(s)"
             }, mutated}
          end
      end
    else
      {:error, reason} -> {:skipped, reason}
    end
  end

  defp apply_single_batch_op(html, doc, %{kind: :add_class} = op, strategy) do
    if not valid_tailwind_class?(op.class) do
      {:skipped, :invalid_class_token}
    else
      nodes = resolve_batch_op_targets(doc, op, strategy)

      if nodes == [] do
        {:skipped, :no_match}
      else
        {splices, mutated} =
          Enum.reduce(nodes, {[], []}, fn node, {sp_acc, node_acc} ->
            next_classes =
              if op.class in node.classes, do: node.classes, else: node.classes ++ [op.class]

            case class_attr_splices(html, node, next_classes) do
              [] -> {sp_acc, node_acc}
              node_splices -> {node_splices ++ sp_acc, [node | node_acc]}
            end
          end)

        if splices == [] do
          {:skipped, :already_matches}
        else
          next_html = apply_splices(html, splices)
          mutated = Enum.reverse(mutated)

          {:ok, next_html,
           %{
             id: op.id,
             kind: :add_class,
             targets_updated: length(mutated),
             summary: "Added #{op.class} on #{length(mutated)} element(s)"
           }, mutated}
        end
      end
    end
  end

  defp apply_single_batch_op(html, doc, %{kind: :remove_class} = op, strategy) do
    if not valid_tailwind_class?(op.class) do
      {:skipped, :invalid_class_token}
    else
      nodes = resolve_batch_op_targets(doc, op, strategy)

      if nodes == [] do
        {:skipped, :no_match}
      else
        {splices, mutated} =
          Enum.reduce(nodes, {[], []}, fn node, {sp_acc, node_acc} ->
            next_classes = Enum.reject(node.classes, &(&1 == op.class))

            case class_attr_splices(html, node, next_classes) do
              [] -> {sp_acc, node_acc}
              node_splices -> {node_splices ++ sp_acc, [node | node_acc]}
            end
          end)

        if splices == [] do
          {:skipped, :already_matches}
        else
          next_html = apply_splices(html, splices)
          mutated = Enum.reverse(mutated)

          {:ok, next_html,
           %{
             id: op.id,
             kind: :remove_class,
             targets_updated: length(mutated),
             summary: "Removed #{op.class} on #{length(mutated)} element(s)"
           }, mutated}
        end
      end
    end
  end

  defp apply_single_batch_op(html, doc, %{kind: :swap_class} = op, strategy) do
    if not (valid_tailwind_class?(op.from) and valid_tailwind_class?(op.to)) do
      {:skipped, :invalid_class_token}
    else
      nodes = resolve_batch_op_targets(doc, op, strategy)

      if nodes == [] do
        {:skipped, :no_match}
      else
        {splices, mutated} =
          Enum.reduce(nodes, {[], []}, fn node, {sp_acc, node_acc} ->
            next_classes = swap_class_in_list(node.classes, op.from, op.to)

            case class_attr_splices(html, node, next_classes) do
              [] -> {sp_acc, node_acc}
              node_splices -> {node_splices ++ sp_acc, [node | node_acc]}
            end
          end)

        if splices == [] do
          {:skipped, :already_matches}
        else
          next_html = apply_splices(html, splices)
          mutated = Enum.reverse(mutated)

          {:ok, next_html,
           %{
             id: op.id,
             kind: :swap_class,
             targets_updated: length(mutated),
             summary: "Swapped #{op.from} to #{op.to} on #{length(mutated)} element(s)"
           }, mutated}
        end
      end
    end
  end

  defp apply_single_batch_op(_html, _doc, _op, _strategy), do: {:skipped, :unsupported_op}

  defp resolve_batch_op_targets(doc, op, strategy) do
    [op.target | op.extra_targets]
    |> Enum.reject(&is_nil/1)
    |> Enum.flat_map(fn target ->
      {_tier, nodes} = resolve_batch_target_with_tier(doc, target, strategy)
      nodes
    end)
    |> Enum.uniq_by(& &1.id)
    |> Enum.take(@max_batch_matches_per_op)
  end

  # Cross-screen deterministic target resolution (NEVER uses raw `body_path`!):
  #   Tier 1: unique literal `dom_id` (both `:strict` and `:relaxed`)
  #   Tier 2: exact CSS `selector` (both `:strict` and `:relaxed`)
  #   Tier 3: semantic `tag` + shared primary class signature (`:relaxed` only)
  defp resolve_batch_target_with_tier(_doc, nil, _strategy), do: {:none, []}

  defp resolve_batch_target_with_tier(doc, target, strategy) do
    req_tag = normalize_tag(target.tag)

    cond do
      is_binary(req_tag) and MapSet.member?(@protected_tags, req_tag) ->
        {:none, []}

      is_binary(target.dom_id) and target.dom_id != "" and
          id_exists_on_protected_or_head?(doc, target.dom_id) ->
        {:none, []}

      true ->
        case resolve_batch_tier1(doc, target, req_tag) do
          {:matched, nodes} ->
            {:tier1, nodes}

          :ambiguous ->
            {:none, []}

          :miss ->
            case resolve_batch_tier2(doc, target, req_tag) do
              {:matched, nodes} ->
                {:tier2, nodes}

              :miss ->
                if strategy == :relaxed do
                  case resolve_batch_tier3(doc, target, req_tag) do
                    {:matched, nodes} -> {:tier3, nodes}
                    :miss -> {:none, []}
                  end
                else
                  {:none, []}
                end
            end
        end
    end
  end

  defp resolve_batch_tier1(doc, %{dom_id: dom_id}, req_tag)
       when is_binary(dom_id) and dom_id != "" do
    case HtmlScanner.nodes_by_dom_id(doc, dom_id) do
      [node] ->
        case verify_resolved_node(node, req_tag) do
          {:ok, valid} -> {:matched, [valid]}
          {:error, _} -> :miss
        end

      [] ->
        :miss

      _duplicate_ids ->
        :ambiguous
    end
  end

  defp resolve_batch_tier1(_doc, _target, _req_tag), do: :miss

  defp resolve_batch_tier2(doc, %{selector: selector}, req_tag)
       when is_binary(selector) and selector != "" do
    if selector_targets_protected?(selector) do
      :miss
    else
      case parse_selector_chain(selector) do
        {:ok, chain} when chain != [] ->
          nodes =
            doc
            |> match_css_selector(selector)
            |> Enum.filter(&tag_matches?(&1.tag, req_tag))
            |> Enum.take(@max_batch_matches_per_op)

          cond do
            nodes == [] ->
              :miss

            bare_single_tag_chain?(chain) ->
              [{:root, seg}] = chain

              if length(nodes) == 1 and not MapSet.member?(@bare_generic_tags, seg.tag) do
                {:matched, nodes}
              else
                :miss
              end

            true ->
              {:matched, nodes}
          end

        _invalid ->
          :miss
      end
    end
  end

  defp resolve_batch_tier2(_doc, _target, _req_tag), do: :miss

  defp bare_single_tag_chain?([{:root, seg}]) do
    is_binary(seg.tag) and is_nil(seg.id) and seg.classes == [] and seg.attrs == [] and
      is_nil(seg.nth_of_type) and is_nil(seg.nth_child)
  end

  defp bare_single_tag_chain?(_chain), do: false

  defp resolve_batch_tier3(doc, target, req_tag)
       when is_binary(req_tag) and req_tag != "" and req_tag != "element" do
    case tier3_class_signature(target) do
      {:ok, signature} ->
        nodes =
          doc.nodes
          |> Map.values()
          |> Enum.filter(fn node ->
            node.in_body? and not node.in_head? and not protected_node?(node) and
              node.tag == req_tag and
              Enum.all?(signature, &(&1 in node.classes))
          end)
          |> Enum.sort_by(& &1.id)
          |> Enum.take(@max_batch_matches_per_op)

        if nodes == [], do: :miss, else: {:matched, nodes}

      :none ->
        :miss
    end
  end

  defp resolve_batch_tier3(_doc, _target, _req_tag), do: :miss

  defp tier3_class_signature(target) do
    raw_classes = extract_target_classes(target)

    if raw_classes == [] do
      :none
    else
      {semantic, styling} =
        Enum.reduce(raw_classes, {[], []}, fn cls, {sem_acc, sty_acc} ->
          cond do
            styling_utility_class?(cls) -> {sem_acc, [cls | sty_acc]}
            generic_layout_class?(cls) -> {sem_acc, sty_acc}
            semantic_class?(cls) -> {[cls | sem_acc], sty_acc}
            true -> {sem_acc, sty_acc}
          end
        end)

      semantic = Enum.reverse(semantic)
      styling = Enum.reverse(styling)

      cond do
        semantic != [] -> {:ok, semantic}
        length(styling) >= 2 -> {:ok, styling}
        true -> :none
      end
    end
  end

  defp extract_target_classes(target) do
    from_target =
      case Map.get(target, :classes) do
        list when is_list(list) -> list
        _ -> []
      end

    from_selector =
      case target.selector do
        sel when is_binary(sel) and sel != "" ->
          case parse_selector_chain(sel) do
            {:ok, chain} when chain != [] ->
              {_comb, leaf_seg} = List.last(chain)
              Enum.reverse(leaf_seg.classes)

            _ ->
              []
          end

        _ ->
          []
      end

    (from_target ++ from_selector)
    |> Enum.filter(&(valid_class_token?(&1) and &1 != "hidden"))
    |> Enum.uniq()
  end

  defp styling_utility_class?(token) do
    {prefix, base} = split_variant_prefix(token)
    {_p, group} = {prefix, classify_base_utility(base)}

    cond do
      prefix != "" ->
        false

      not is_nil(group) and MapSet.member?(@styling_utility_groups, group) ->
        true

      Enum.any?(@styling_utility_prefixes, &String.starts_with?(base, &1)) ->
        true

      true ->
        false
    end
  end

  defp generic_layout_class?(token) do
    {prefix, base} = split_variant_prefix(token)

    cond do
      prefix != "" ->
        true

      MapSet.member?(@generic_layout_exact, base) ->
        true

      Enum.any?(@generic_layout_prefixes, &String.starts_with?(base, &1)) ->
        true

      classify_base_utility(base) != nil ->
        true

      true ->
        false
    end
  end

  defp semantic_class?(token) do
    not String.contains?(token, [":", "[", "]", "/"]) and
      not generic_layout_class?(token) and
      not styling_utility_class?(token)
  end

  defp batch_node_label(node) do
    cond do
      is_binary(node.dom_id) and node.dom_id != "" ->
        "#{node.tag}##{node.dom_id}"

      semantic = Enum.find(node.classes, &semantic_class?/1) ->
        "#{node.tag}.#{semantic}"

      node.classes != [] ->
        "#{node.tag}.#{hd(node.classes)}"

      true ->
        node.tag
    end
  end

  defp batch_diff_counts(_html, _final_html, false), do: {0, 0}

  defp batch_diff_counts(html, final_html, true) do
    case HtmlDiff.diff(html, final_html) do
      %{added: added, removed: removed} -> {added, removed}
      :too_large -> {0, 0}
    end
  end

  defp normalize_batch_strategy(opts) do
    raw = Keyword.get(opts, :match_strategy, Keyword.get(opts, :strategy, :strict))

    case raw do
      val when val in [:relaxed, "relaxed", :tag_classes, "tag_classes"] -> :relaxed
      _strict_or_exact -> :strict
    end
  end

  defp patch_ops(doc, [], applied, unresolved),
    do: {:ok, doc.html, Enum.reverse(applied), Enum.reverse(unresolved)}

  defp patch_ops(doc, [raw | rest], applied, unresolved) do
    case apply_single_op(doc.html, doc, normalize_op(raw)) do
      {:ok, html, entry, extra} ->
        # Never use offsets from an earlier version of the source.
        with {:ok, next} <- if(html == doc.html, do: {:ok, doc}, else: HtmlScanner.scan(html)) do
          patch_ops(next, rest, [entry | applied], Enum.reverse(extra, unresolved))
        end

      {:unresolved, entry} ->
        patch_ops(doc, rest, applied, [entry | unresolved])
    end
  end

  @doc """
  Formats unresolved visual edit operations into a concise, actionable prompt for
  `PlannerRunner` automatic fallback.
  """
  @spec format_fallback_prompt(String.t(), [map() | tuple()], String.t() | nil) :: String.t()
  def format_fallback_prompt(screen_path, unresolved, live_sha \\ nil)
      when is_binary(screen_path) and is_list(unresolved) do
    count = length(unresolved)

    header =
      case live_sha do
        sha when is_binary(sha) and sha != "" ->
          "Selected screen: #{screen_path} (sha256: #{sha})"

        _other ->
          "Selected screen: #{screen_path}"
      end

    intro =
      "Apply the following #{count} visual edit #{if count == 1, do: "change", else: "changes"} " <>
        "that could not be patched deterministically in static HTML (for example, runtime-rendered DOM " <>
        "or complex mixed markup). Preserve all other markup, styles, and scripts."

    bullets =
      unresolved
      |> Enum.with_index(1)
      |> Enum.map(fn {entry, idx} -> "#{idx}. #{format_unresolved_item(entry)}" end)
      |> Enum.join("\n")

    Enum.join([header, "", intro, "", bullets], "\n")
  end

  @doc """
  Returns whether a single Tailwind/CSS class token is safe and valid for patching.
  """
  @spec valid_class_token?(term()) :: boolean()
  def valid_class_token?(token), do: valid_tailwind_class?(token)

  @doc """
  Strict Tailwind v4 utility class validator.

  Admits 1..64 byte UTF-8 Tailwind v4 utilities including variant prefixes
  (`hover:`, `focus-visible:`, `dark:`, `sm:`..`2xl:`, `data-[...]:`),
  negative utilities (`-mt-2`), opacity modifiers (`bg-accent/80`), and `!`
  important modifiers. Rejects whitespace, quotes, `<`, `>`, `;`, `{`, `}`,
  `\\`, control chars, `javascript:`, `url(`, unbalanced brackets, and bare
  leading/trailing colons.
  """
  @spec valid_tailwind_class?(term()) :: boolean()
  def valid_tailwind_class?(token) when is_binary(token) do
    byte_size(token) in 1..@max_class_token_bytes and
      String.valid?(token) and
      not String.starts_with?(token, ":") and
      not String.ends_with?(token, ":") and
      Regex.match?(@tailwind_class_regex, token) and
      not Regex.match?(@forbidden_tailwind_class_regex, token) and
      balanced_brackets?(token, 0)
  end

  def valid_tailwind_class?(_other), do: false

  defp balanced_brackets?(<<>>, 0), do: true
  defp balanced_brackets?(<<>>, _depth), do: false
  defp balanced_brackets?(<<"[", rest::binary>>, depth), do: balanced_brackets?(rest, depth + 1)

  defp balanced_brackets?(<<"]", rest::binary>>, depth) when depth > 0,
    do: balanced_brackets?(rest, depth - 1)

  defp balanced_brackets?(<<"]", _rest::binary>>, 0), do: false
  defp balanced_brackets?(<<_byte, rest::binary>>, depth), do: balanced_brackets?(rest, depth)

  @doc """
  Partitions a list of Tailwind classes into the 5 canonical
  inspector groups in fixed order:

    1. `{:layout, "Layout", [...]}`
    2. `{:spacing, "Spacing", [...]}`
    3. `{:type, "Type", [...]}`
    4. `{:surface, "Surface", [...]}`
    5. `{:state_responsive, "State & Responsive", [...]}` (any class containing `:`)
  """
  @spec group_classes([String.t()] | String.t()) :: [{atom(), String.t(), [String.t()]}]
  def group_classes(classes) when is_binary(classes) do
    classes
    |> String.split(~r/\s+/u, trim: true)
    |> group_classes()
  end

  def group_classes(classes) when is_list(classes) do
    grouped =
      classes
      |> Enum.filter(&(is_binary(&1) and &1 != ""))
      |> Enum.uniq()
      |> Enum.reduce(
        %{layout: [], spacing: [], type: [], surface: [], state_responsive: []},
        fn cls, acc ->
          bucket = classify_inspector_group(cls)
          Map.update!(acc, bucket, &[cls | &1])
        end
      )

    [
      {:layout, "Layout", Enum.reverse(grouped.layout)},
      {:spacing, "Spacing", Enum.reverse(grouped.spacing)},
      {:type, "Type", Enum.reverse(grouped.type)},
      {:surface, "Surface", Enum.reverse(grouped.surface)},
      {:state_responsive, "State & Responsive", Enum.reverse(grouped.state_responsive)}
    ]
  end

  def group_classes(_other) do
    [
      {:layout, "Layout", []},
      {:spacing, "Spacing", []},
      {:type, "Type", []},
      {:surface, "Surface", []},
      {:state_responsive, "State & Responsive", []}
    ]
  end

  defp classify_inspector_group(token) do
    if String.contains?(token, ":") do
      :state_responsive
    else
      base = token |> String.trim_leading("!") |> String.trim_trailing("!")

      cond do
        spacing_group_class?(base) -> :spacing
        type_group_class?(base) -> :type
        layout_group_class?(base) -> :layout
        true -> :surface
      end
    end
  end

  defp spacing_group_class?(base) do
    unsigned = String.trim_leading(base, "-")

    Regex.match?(~r/\A(?:p|px|py|pt|pr|pb|pl|ps|pe|m|mx|my|mt|mr|mb|ml|ms|me)-/, unsigned) or
      String.starts_with?(unsigned, "gap-") or
      String.starts_with?(unsigned, "space-x-") or
      String.starts_with?(unsigned, "space-y-")
  end

  defp type_group_class?(base) do
    cond do
      String.starts_with?(base, "font-") ->
        true

      String.starts_with?(base, "leading-") or String.starts_with?(base, "tracking-") ->
        true

      MapSet.member?(@text_align_classes, base) or
        MapSet.member?(@text_wrap_classes, base) or
        MapSet.member?(@text_transform_classes, base) or
        MapSet.member?(@text_decoration_classes, base) or
          MapSet.member?(@font_style_classes, base) ->
        true

      base in [
        "truncate",
        "tabular-nums",
        "lining-nums",
        "oldstyle-nums",
        "proportional-nums",
        "normal-nums",
        "ordinal",
        "slashed-zero",
        "antialiased",
        "subpixel-antialiased"
      ] ->
        true

      String.starts_with?(base, "whitespace-") or
        String.starts_with?(base, "break-") or
        String.starts_with?(base, "hyphens-") or
        String.starts_with?(base, "line-clamp-") or
        String.starts_with?(base, "decoration-") or
        String.starts_with?(base, "underline-offset-") or
        String.starts_with?(base, "indent-") or
          String.starts_with?(base, "align-") ->
        true

      String.starts_with?(base, "text-") ->
        classify_text_utility(base) == :font_size

      true ->
        false
    end
  end

  defp layout_group_class?(base) do
    unsigned = String.trim_leading(base, "-")

    MapSet.member?(@display_classes, base) or
      MapSet.member?(@flex_dir_classes, base) or
      MapSet.member?(@flex_wrap_classes, base) or
      MapSet.member?(@justify_classes, base) or
      MapSet.member?(@align_classes, base) or
      base in [
        "container",
        "static",
        "fixed",
        "absolute",
        "relative",
        "sticky",
        "isolate",
        "isolation-auto",
        "visible",
        "invisible",
        "collapse",
        "sr-only",
        "not-sr-only",
        "grow",
        "shrink",
        "flex-1",
        "flex-auto",
        "flex-initial",
        "flex-none"
      ] or
      Enum.any?(
        [
          "w-",
          "h-",
          "min-w-",
          "max-w-",
          "min-h-",
          "max-h-",
          "size-",
          "flex-",
          "grid-",
          "auto-cols-",
          "auto-rows-",
          "col-",
          "row-",
          "justify-",
          "items-",
          "self-",
          "content-",
          "place-",
          "order-",
          "grow-",
          "shrink-",
          "basis-",
          "inset-",
          "top-",
          "right-",
          "bottom-",
          "left-",
          "start-",
          "end-",
          "z-",
          "overflow-",
          "overscroll-",
          "aspect-",
          "object-",
          "float-",
          "clear-",
          "columns-",
          "box-"
        ],
        &String.starts_with?(unsigned, &1)
      )
  end

  @doc """
  Classifies a Tailwind v4 utility class into `{variant_prefix, utility_group}` for
  conflict-free class replacement.
  """
  @spec classify_class(String.t()) :: {String.t(), atom() | nil}
  def classify_class(token) when is_binary(token) do
    {prefix, base} = split_variant_prefix(token)
    {prefix, classify_base_utility(base)}
  end

  # ---------------------------------------------------------------------------
  # Operation dispatch
  # ---------------------------------------------------------------------------

  defp apply_single_op(_html, _doc, %{kind: nil} = op) do
    {:unresolved, unresolved_entry(op, :invalid_op, "Unsupported visual edit operation")}
  end

  defp apply_single_op(html, doc, %{kind: :set_text} = op) do
    apply_set_text(html, doc, op)
  end

  defp apply_single_op(html, doc, %{kind: :set_classes} = op) do
    apply_set_classes(html, doc, op)
  end

  defp apply_single_op(html, doc, %{kind: :set_visibility} = op) do
    apply_set_visibility(html, doc, op)
  end

  defp apply_single_op(html, doc, %{kind: :duplicate} = op) do
    apply_duplicate(html, doc, op)
  end

  defp apply_single_op(html, doc, %{kind: :reorder} = op) do
    apply_reorder(html, doc, op)
  end

  defp apply_single_op(html, doc, %{kind: :delete} = op) do
    apply_delete(html, doc, op)
  end

  defp apply_single_op(html, doc, %{kind: :add_class} = op) do
    apply_add_class(html, doc, op)
  end

  defp apply_single_op(html, doc, %{kind: :remove_class} = op) do
    apply_remove_class(html, doc, op)
  end

  defp apply_single_op(html, doc, %{kind: :swap_class} = op) do
    apply_swap_class(html, doc, op)
  end

  defp apply_single_op(html, doc, %{kind: :insert_component} = op) do
    apply_insert_component(html, doc, op)
  end

  defp apply_single_op(html, _doc, %{kind: :snap_screen_to_theme} = op) do
    apply_snap_screen_to_theme(html, op)
  end

  defp apply_single_op(html, doc, %{kind: :set_link_target} = op) do
    apply_set_link_target(html, doc, op)
  end

  # ---------------------------------------------------------------------------
  # 1. set_text (single clicked target ONLY — never fans out to siblings)
  # ---------------------------------------------------------------------------

  defp apply_set_text(html, doc, op) do
    with :ok <- validate_text_payload(op.text),
         {:ok, node} <- resolve_target(doc, op.target),
         :ok <- require_editable_text_node(node),
         {:ok, {start_pos, end_pos, replacement}} <- compute_text_splice(html, doc, node, op),
         :ok <-
           check_original_text(
             binary_part(html, start_pos, end_pos - start_pos),
             op.original_text
           ) do
      next_html = apply_splices(html, [{start_pos, end_pos, replacement}])

      {:ok, next_html,
       %{
         id: op.id,
         kind: :set_text,
         targets_updated: 1,
         summary: "Updated text on #{describe_target(op.target, node)}"
       }, []}
    else
      {:error, reason} ->
        {:unresolved,
         unresolved_entry(
           op,
           reason,
           "Set text on #{describe_target(op.target, nil)} to #{inspect_short(op.text)} (#{reason_label(reason)})"
         )}
    end
  end

  # A runtime element can occupy the path of a same-tag static element.
  # Compare the plain text the bridge edited, including entities we emit.
  defp check_original_text(_source, nil), do: :ok

  defp check_original_text(source, original) when is_binary(original) do
    decoded =
      source
      |> String.replace("&lt;", "<")
      |> String.replace("&gt;", ">")
      |> String.replace("&quot;", "\"")
      |> String.replace("&#39;", "'")
      |> String.replace("&amp;", "&")
      |> String.replace(["\r\n", "\r"], "\n")

    if String.trim(decoded) == String.trim(original), do: :ok, else: {:error, :text_mismatch}
  end

  defp check_original_text(_source, _original), do: {:error, :invalid_text}

  defp validate_text_payload(text) when is_binary(text) do
    cond do
      byte_size(text) > @max_text_bytes -> {:error, :text_too_large}
      not String.valid?(text) or String.contains?(text, <<0>>) -> {:error, :invalid_text}
      true -> :ok
    end
  end

  defp validate_text_payload(_other), do: {:error, :invalid_text}

  defp require_editable_text_node(%{void?: true}), do: {:error, :void_element}
  defp require_editable_text_node(%{self_closing?: true}), do: {:error, :void_element}
  defp require_editable_text_node(%{closed?: false}), do: {:error, :malformed_element}
  defp require_editable_text_node(_node), do: :ok

  defp compute_text_splice(html, doc, node, op) do
    escaped = escape_html_text(op.text)

    cond do
      # Case A: Pure-text leaf (no child elements, no direct comments)
      node.children == [] and node.comment_count == 0 ->
        existing = HtmlScanner.inner_html(doc, node)
        replacement = preserve_surrounding_ws(existing, escaped)
        {:ok, {node.open_end, node.close_start, replacement}}

      # Case B: Single non-whitespace direct text segment beside inline icon(s) or comments
      inline_children_only?(doc, node) ->
        non_empty_segments =
          Enum.filter(node.text_segments, fn %{start: s, end: e} ->
            segment = binary_part(html, s, e - s)
            String.trim(segment) != ""
          end)

        case non_empty_segments do
          [%{start: s, end: e}] ->
            if span_children_conflict?(
                 html,
                 doc,
                 node,
                 op.original_text,
                 binary_part(html, s, e - s)
               ) do
              {:error, :complex_mixed_content}
            else
              segment = binary_part(html, s, e - s)
              replacement = preserve_surrounding_ws(segment, escaped)
              {:ok, {s, e, replacement}}
            end

          _other ->
            {:error, :complex_mixed_content}
        end

      true ->
        {:error, :complex_mixed_content}
    end
  end

  defp inline_children_only?(doc, node) do
    Enum.all?(node.children, fn cid ->
      child = Map.fetch!(doc.nodes, cid)
      MapSet.member?(@inline_icon_tags, child.tag)
    end)
  end

  # When a direct <span> child itself contains substantive text (not an icon/empty
  # span) that could make editing ambiguous, treat it as complex mixed content
  # unless the single text segment itself matches `original_text`.
  defp span_children_conflict?(html, doc, node, original_text, direct_segment) do
    has_word_span_child? =
      Enum.any?(node.children, fn cid ->
        child = Map.fetch!(doc.nodes, cid)

        if child.tag == "span" do
          inner = HtmlScanner.inner_html(doc, child)
          trimmed = inner |> strip_tags_simple() |> String.trim()
          trimmed != "" and Regex.match?(~r/[A-Za-z0-9]/, trimmed)
        else
          false
        end
      end)

    if has_word_span_child? do
      # Only safe if original_text explicitly matches the single direct segment alone
      not (is_binary(original_text) and
             normalize_ws(original_text) == normalize_ws(direct_segment))
    else
      _ = html
      false
    end
  end

  defp strip_tags_simple(str), do: Regex.replace(~r/<[^>]*>/, str, "")
  defp normalize_ws(str), do: str |> String.trim() |> String.replace(~r/\s+/, " ")

  defp preserve_surrounding_ws(_existing, ""), do: ""

  defp preserve_surrounding_ws(existing, escaped) do
    trimmed = String.trim(existing)

    if trimmed == "" do
      escaped
    else
      {leading, trailing} = split_outer_ws(existing)
      leading <> escaped <> trailing
    end
  end

  defp split_outer_ws(bin) do
    leading =
      case Regex.run(~r/\A[ \t\r\n\f]+/, bin) do
        [ws] -> ws
        _ -> ""
      end

    trailing =
      case Regex.run(~r/[ \t\r\n\f]+\z/, bin) do
        [ws] -> ws
        _ -> ""
      end

    {leading, trailing}
  end

  defp escape_html_text(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  # ---------------------------------------------------------------------------
  # 2. set_classes (Tailwind v4 conflict stripping + sibling fan-out + multi-select)
  # ---------------------------------------------------------------------------

  defp apply_set_classes(html, doc, op) do
    with :ok <- validate_class_lists(op.add_classes, op.remove_classes),
         {:ok, target_nodes, partial_unresolved} <- resolve_style_targets(doc, op) do
      explicit_group = normalize_group_name(op.group)

      splices =
        target_nodes
        |> Enum.uniq_by(& &1.id)
        |> Enum.flat_map(fn node ->
          next_classes =
            update_class_list(node.classes, op.add_classes, op.remove_classes, explicit_group)

          class_attr_splices(html, node, next_classes)
        end)

      next_html = apply_splices(html, splices)

      {:ok, next_html,
       %{
         id: op.id,
         kind: :set_classes,
         targets_updated: length(Enum.uniq_by(target_nodes, & &1.id)),
         summary: "Updated classes on #{length(Enum.uniq_by(target_nodes, & &1.id))} element(s)"
       }, partial_unresolved}
    else
      {:error, reason} ->
        {:unresolved,
         unresolved_entry(
           op,
           reason,
           describe_set_classes_failure(op, reason)
         )}
    end
  end

  defp validate_class_lists(add_classes, remove_classes) do
    cond do
      not is_list(add_classes) or not is_list(remove_classes) ->
        {:error, :invalid_class_token}

      length(add_classes) > @max_class_tokens or length(remove_classes) > @max_class_tokens ->
        {:error, :invalid_class_token}

      not Enum.all?(add_classes, &valid_class_token?/1) ->
        {:error, :invalid_class_token}

      not Enum.all?(remove_classes, &valid_class_token?/1) ->
        {:error, :invalid_class_token}

      true ->
        :ok
    end
  end

  defp resolve_style_targets(doc, op) do
    extra_targets = op.extra_targets

    cond do
      # Multi-select (Shift+Click): resolve primary + extra_targets independently
      extra_targets != [] ->
        resolve_multi_targets(doc, op, [op.target | extra_targets])

      # Repeated sibling fan-out when apply_to_siblings? is true and sibling_group present
      op.apply_to_siblings? and is_map(op.target.sibling_group) ->
        with {:ok, primary} <- resolve_target(doc, op.target),
             {:ok, siblings} <- resolve_sibling_targets(doc, primary, op.target) do
          {:ok, siblings, []}
        end

      # Single target
      true ->
        with {:ok, primary} <- resolve_target(doc, op.target) do
          {:ok, [primary], []}
        end
    end
  end

  defp resolve_multi_targets(doc, op, targets) do
    {resolved, unresolved} =
      Enum.reduce(targets, {[], []}, fn t, {ok_acc, err_acc} ->
        case resolve_target(doc, t) do
          {:ok, node} ->
            {[node | ok_acc], err_acc}

          {:error, reason} ->
            sub_op = %{op | target: t, extra_targets: []}

            entry =
              unresolved_entry(
                sub_op,
                reason,
                "Could not update #{describe_target(t, nil)} (#{reason_label(reason)})"
              )

            {ok_acc, [entry | err_acc]}
        end
      end)

    case Enum.reverse(resolved) do
      [] ->
        first_reason =
          case Enum.reverse(unresolved) do
            [%{reason: r} | _] -> r
            _ -> :target_not_found
          end

        {:error, first_reason}

      nodes ->
        {:ok, nodes, Enum.reverse(unresolved)}
    end
  end

  defp resolve_sibling_targets(doc, primary, target) do
    sg = target.sibling_group

    with {:ok, parent} <- resolve_sibling_parent(doc, sg) do
      item_tag = normalize_tag(sg.item_tag)
      rel_path = sg.relative_path || []
      target_tag = normalize_tag(target.tag)

      item_children =
        parent.structural_children
        |> Enum.map(&Map.fetch!(doc.nodes, &1))
        |> Enum.filter(fn child ->
          is_nil(item_tag) or item_tag == "element" or child.tag == item_tag
        end)

      candidates =
        item_children
        |> Enum.map(&walk_relative_path(doc, &1, rel_path))
        |> Enum.reject(&is_nil/1)
        |> Enum.filter(fn node ->
          not protected_node?(node) and
            (is_nil(target_tag) or target_tag == "element" or node.tag == target_tag)
        end)

      candidates = narrow_sibling_candidates(doc, candidates, primary, sg)

      cond do
        not Enum.any?(candidates, &(&1.id == primary.id)) ->
          {:error, :sibling_mismatch}

        is_integer(sg.sibling_count) and sg.sibling_count > 0 and
            length(candidates) != sg.sibling_count ->
          {:error, :sibling_mismatch}

        true ->
          {:ok, candidates}
      end
    end
  end

  defp resolve_sibling_parent(doc, sg) do
    by_path =
      if is_list(sg.parent_body_path) do
        case sg.parent_body_path do
          [] when is_integer(doc.body_id) ->
            Map.get(doc.nodes, doc.body_id)

          [] ->
            # Virtual body container for HTML fragments without explicit <body>
            %{id: :virtual_body, structural_children: doc.body_child_ids}

          path ->
            HtmlScanner.node_at_body_path(doc, path)
        end
      end

    cond do
      not is_nil(by_path) ->
        {:ok, by_path}

      is_binary(sg.parent_selector) and sg.parent_selector != "" ->
        case match_css_selector(doc, sg.parent_selector) do
          [single] -> {:ok, single}
          [] -> {:error, :target_not_found}
          _many -> {:error, :ambiguous_target}
        end

      true ->
        {:error, :target_not_found}
    end
  end

  defp walk_relative_path(_doc, node, []), do: node

  defp walk_relative_path(doc, node, [idx | rest]) when is_integer(idx) and idx >= 0 do
    case Enum.at(node.structural_children, idx) do
      nil -> nil
      child_id -> walk_relative_path(doc, Map.fetch!(doc.nodes, child_id), rest)
    end
  end

  defp walk_relative_path(_doc, _node, _bad), do: nil

  defp narrow_sibling_candidates(doc, candidates, primary, sg) do
    cond do
      not is_integer(sg.sibling_count) or length(candidates) <= sg.sibling_count ->
        candidates

      # If explicit sibling_selectors were provided by the frame, prefer those
      is_list(sg.sibling_selectors) and sg.sibling_selectors != [] ->
        selector_ids =
          sg.sibling_selectors
          |> Enum.flat_map(fn sel ->
            case match_css_selector(doc, sel) do
              [node] -> [node.id]
              _ -> []
            end
          end)
          |> MapSet.new()

        matched = Enum.filter(candidates, &MapSet.member?(selector_ids, &1.id))
        if length(matched) == sg.sibling_count, do: matched, else: candidates

      # Otherwise narrow by shared child-tag signature with the primary element
      true ->
        primary_sig = child_tag_signature(doc, primary)
        by_sig = Enum.filter(candidates, &(child_tag_signature(doc, &1) == primary_sig))

        if length(by_sig) == sg.sibling_count do
          by_sig
        else
          candidates
        end
    end
  end

  defp child_tag_signature(doc, node) do
    Enum.map(node.structural_children, fn cid -> Map.fetch!(doc.nodes, cid).tag end)
  end

  defp update_class_list(existing, add_classes, remove_classes, explicit_group) do
    remove_set = MapSet.new(remove_classes)

    # Determine `{variant_prefix, group}` pairs to strip based on added classes + explicit group
    inferred_conflicts =
      Enum.flat_map(add_classes, fn token ->
        {prefix, group} = classify_class(token)

        base_groups =
          case group do
            nil -> []
            g -> conflicting_groups(g)
          end

        # Switching display to non-flex (e.g. block/grid) also clears stale flex-row/flex-col
        extra_display =
          if group == :display and not Enum.any?(add_classes, &flex_display_token?/1) do
            [:flex_dir]
          else
            []
          end

        Enum.map(base_groups ++ extra_display, &{prefix, &1})
      end)

    explicit_conflicts =
      case explicit_group do
        nil ->
          []

        g ->
          prefixes =
            case add_classes do
              [] ->
                [""]

              list ->
                list |> Enum.map(fn t -> elem(split_variant_prefix(t), 0) end) |> Enum.uniq()
            end

          for prefix <- prefixes, cg <- conflicting_groups(g), do: {prefix, cg}
      end

    conflict_set = MapSet.new(inferred_conflicts ++ explicit_conflicts)

    kept =
      Enum.reject(existing, fn token ->
        if MapSet.member?(remove_set, token) do
          true
        else
          {prefix, group} = classify_class(token)
          not is_nil(group) and MapSet.member?(conflict_set, {prefix, group})
        end
      end)

    # Append newly added classes deduplicated while preserving order
    kept_set = MapSet.new(kept)

    {to_append, _seen} =
      Enum.reduce(add_classes, {[], kept_set}, fn token, {acc, seen} ->
        if MapSet.member?(seen, token) do
          {acc, seen}
        else
          {[token | acc], MapSet.put(seen, token)}
        end
      end)

    kept ++ Enum.reverse(to_append)
  end

  defp flex_display_token?(token) do
    {_prefix, base} = split_variant_prefix(token)
    base in ["flex", "inline-flex"]
  end

  defp conflicting_groups(:padding),
    do: [:padding, :padding_x, :padding_y, :padding_t, :padding_r, :padding_b, :padding_l]

  defp conflicting_groups(:padding_x), do: [:padding_x, :padding_l, :padding_r]
  defp conflicting_groups(:padding_y), do: [:padding_y, :padding_t, :padding_b]

  defp conflicting_groups(:margin),
    do: [:margin, :margin_x, :margin_y, :margin_t, :margin_r, :margin_b, :margin_l]

  defp conflicting_groups(:margin_x), do: [:margin_x, :margin_l, :margin_r]
  defp conflicting_groups(:margin_y), do: [:margin_y, :margin_t, :margin_b]
  defp conflicting_groups(:gap), do: [:gap, :gap_x, :gap_y]
  defp conflicting_groups(group), do: [group]

  defp class_attr_splices(_html, %{classes: existing}, next_classes)
       when existing == next_classes do
    []
  end

  defp class_attr_splices(html, %{class_attr: nil} = node, next_classes) do
    if next_classes == [] do
      []
    else
      insert_pos = opening_tag_insert_pos(html, node)
      [{insert_pos, insert_pos, " class=\"#{Enum.join(next_classes, " ")}\""}]
    end
  end

  defp class_attr_splices(html, %{class_attr: attr} = node, []) do
    # Remove the empty class attribute plus one preceding horizontal space if present
    start_pos =
      if attr.attr_start > node.open_start and
           binary_part(html, attr.attr_start - 1, 1) in [" ", "\t"] do
        attr.attr_start - 1
      else
        attr.attr_start
      end

    [{start_pos, attr.attr_end, ""}]
  end

  defp class_attr_splices(_html, %{class_attr: attr}, next_classes) do
    joined = Enum.join(next_classes, " ")

    if attr.quote in ["\"", "'"] and is_integer(attr.value_start) and is_integer(attr.value_end) do
      [{attr.value_start, attr.value_end, joined}]
    else
      [{attr.attr_start, attr.attr_end, "class=\"#{joined}\""}]
    end
  end

  defp opening_tag_insert_pos(html, %{open_start: open_start, open_end: open_end}) do
    gt_pos = open_end - 1

    if gt_pos > open_start and binary_part(html, gt_pos - 1, 1) == "/" do
      slash_pos = gt_pos - 1
      # If preceded by whitespace (e.g. `<img src="a" />`), insert before the space
      if slash_pos > open_start and binary_part(html, slash_pos - 1, 1) == " " do
        slash_pos - 1
      else
        slash_pos
      end
    else
      gt_pos
    end
  end

  # ---------------------------------------------------------------------------
  # 3. set_visibility (cleanly adds/removes `hidden` without clobbering flex/grid)
  # ---------------------------------------------------------------------------

  defp apply_set_visibility(html, doc, op) do
    if not is_boolean(op.hidden?) do
      {:unresolved, unresolved_entry(op, :invalid_op, "Invalid visibility state")}
    else
      targets = [op.target | op.extra_targets]

      case resolve_multi_targets(doc, op, targets) do
        {:ok, nodes, partial_unresolved} ->
          splices =
            nodes
            |> Enum.uniq_by(& &1.id)
            |> Enum.flat_map(fn node ->
              next_classes =
                if op.hidden? do
                  if "hidden" in node.classes, do: node.classes, else: node.classes ++ ["hidden"]
                else
                  Enum.reject(node.classes, &(&1 == "hidden"))
                end

              class_attr_splices(html, node, next_classes)
            end)

          next_html = apply_splices(html, splices)

          {:ok, next_html,
           %{
             id: op.id,
             kind: :set_visibility,
             targets_updated: length(Enum.uniq_by(nodes, & &1.id)),
             summary:
               "#{if op.hidden?, do: "Hid", else: "Showed"} #{length(Enum.uniq_by(nodes, & &1.id))} element(s)"
           }, partial_unresolved}

        {:error, reason} ->
          {:unresolved,
           unresolved_entry(
             op,
             reason,
             "#{if op.hidden?, do: "Hide", else: "Show"} #{describe_target(op.target, nil)} (#{reason_label(reason)})"
           )}
      end
    end
  end

  # ---------------------------------------------------------------------------
  # 4. duplicate (clones outer byte span, strips literal `id`s, preserves indent)
  # ---------------------------------------------------------------------------

  defp apply_duplicate(html, doc, op) do
    targets = [op.target | op.extra_targets]

    case resolve_multi_targets(doc, op, targets) do
      {:ok, nodes, partial_unresolved} ->
        unique_nodes = remove_nested_descendants(doc, Enum.uniq_by(nodes, & &1.id))
        newline = detect_newline(html)

        splices =
          Enum.map(unique_nodes, fn node ->
            outer = HtmlScanner.outer_html(doc, node)
            cloned = strip_literal_ids(outer)
            prefix = duplication_prefix(html, node.open_start, newline)
            {node.close_end, node.close_end, prefix <> cloned}
          end)

        next_html = apply_splices(html, splices)

        {:ok, next_html,
         %{
           id: op.id,
           kind: :duplicate,
           targets_updated: length(unique_nodes),
           summary: "Duplicated #{length(unique_nodes)} element(s)"
         }, partial_unresolved}

      {:error, reason} ->
        {:unresolved,
         unresolved_entry(
           op,
           reason,
           "Duplicate #{describe_target(op.target, nil)} (#{reason_label(reason)})"
         )}
    end
  end

  defp strip_literal_ids(fragment) do
    case HtmlScanner.scan(fragment) do
      {:ok, sub_doc} ->
        splices =
          sub_doc.nodes
          |> Map.values()
          |> Enum.flat_map(fn node ->
            node.attrs
            |> Enum.filter(&(&1.name == "id"))
            |> Enum.map(fn attr ->
              start_pos =
                if attr.attr_start > node.open_start and
                     binary_part(fragment, attr.attr_start - 1, 1) in [" ", "\t"] do
                  attr.attr_start - 1
                else
                  attr.attr_start
                end

              {start_pos, attr.attr_end, ""}
            end)
          end)

        apply_splices(fragment, splices)

      {:error, _} ->
        fragment
    end
  end

  defp duplication_prefix(html, open_start, newline) do
    line_start = find_line_start(html, open_start)
    before_tag = binary_part(html, line_start, open_start - line_start)

    if Regex.match?(~r/\A[ \t]*\z/, before_tag) do
      newline <> before_tag
    else
      ""
    end
  end

  # ---------------------------------------------------------------------------
  # 5. reorder (swaps exact outer byte spans inside parent container)
  # ---------------------------------------------------------------------------

  defp apply_reorder(html, doc, op) do
    with {:ok, node} <- resolve_target(doc, op.target),
         {:ok, siblings} <- parent_structural_siblings(doc, node),
         {:ok, from_idx} <- index_of(siblings, node.id),
         {:ok, to_idx} <- compute_reorder_index(from_idx, length(siblings), op) do
      if from_idx == to_idx do
        {:ok, html,
         %{
           id: op.id,
           kind: :reorder,
           targets_updated: 1,
           summary: "Element already at target position"
         }, []}
      else
        lo = min(from_idx, to_idx)
        hi = max(from_idx, to_idx)

        range_nodes =
          siblings
          |> Enum.slice(lo..hi)
          |> Enum.map(&Map.fetch!(doc.nodes, &1))

        original_slices = Enum.map(range_nodes, &HtmlScanner.outer_html(doc, &1))
        rel_from = from_idx - lo
        rel_to = to_idx - lo
        {moved_slice, rest_slices} = List.pop_at(original_slices, rel_from)
        reordered_slices = List.insert_at(rest_slices, rel_to, moved_slice)

        splices =
          Enum.zip(range_nodes, reordered_slices)
          |> Enum.map(fn {slot_node, replacement} ->
            {slot_node.open_start, slot_node.close_end, replacement}
          end)

        next_html = apply_splices(html, splices)

        {:ok, next_html,
         %{
           id: op.id,
           kind: :reorder,
           targets_updated: 1,
           summary: "Reordered #{describe_target(op.target, node)}"
         }, []}
      end
    else
      {:error, reason} ->
        {:unresolved,
         unresolved_entry(
           op,
           reason,
           "Reorder #{describe_target(op.target, nil)} (#{reason_label(reason)})"
         )}
    end
  end

  defp parent_structural_siblings(doc, node) do
    cond do
      is_integer(node.parent_id) ->
        parent = Map.fetch!(doc.nodes, node.parent_id)
        {:ok, parent.structural_children}

      node.in_body? and is_list(doc.body_child_ids) ->
        {:ok, doc.body_child_ids}

      true ->
        {:error, :cannot_reorder}
    end
  end

  defp index_of(list, target_id) do
    case Enum.find_index(list, &(&1 == target_id)) do
      nil -> {:error, :cannot_reorder}
      idx -> {:ok, idx}
    end
  end

  defp compute_reorder_index(from_idx, _total, %{direction: :up}) do
    if from_idx > 0, do: {:ok, from_idx - 1}, else: {:error, :cannot_reorder}
  end

  defp compute_reorder_index(from_idx, total, %{direction: :down}) do
    if from_idx + 1 < total, do: {:ok, from_idx + 1}, else: {:error, :cannot_reorder}
  end

  defp compute_reorder_index(_from_idx, total, %{to_index: idx})
       when is_integer(idx) and idx >= 0 and idx < total do
    {:ok, idx}
  end

  defp compute_reorder_index(_from_idx, _total, _op), do: {:error, :cannot_reorder}

  # ---------------------------------------------------------------------------
  # 6. delete (removes outer byte span + clean own-line whitespace)
  # ---------------------------------------------------------------------------

  defp apply_delete(html, doc, op) do
    targets = [op.target | op.extra_targets]

    case resolve_multi_targets(doc, op, targets) do
      {:ok, nodes, partial_unresolved} ->
        # Drop any node whose ancestor is also being deleted so byte spans never overlap
        top_nodes = remove_nested_descendants(doc, Enum.uniq_by(nodes, & &1.id))

        if deletes_all_body_roots?(doc, top_nodes) do
          {:unresolved,
           unresolved_entry(
             op,
             :cannot_delete_only_root,
             "Delete #{describe_target(op.target, nil)} (#{reason_label(:cannot_delete_only_root)})"
           )}
        else
          splices =
            Enum.map(top_nodes, fn node ->
              {del_start, del_end} = deletion_span(html, node)
              {del_start, del_end, ""}
            end)

          next_html = apply_splices(html, splices)

          {:ok, next_html,
           %{
             id: op.id,
             kind: :delete,
             targets_updated: length(top_nodes),
             summary: "Deleted #{length(top_nodes)} element(s)"
           }, partial_unresolved}
        end

      {:error, reason} ->
        {:unresolved,
         unresolved_entry(
           op,
           reason,
           "Delete #{describe_target(op.target, nil)} (#{reason_label(reason)})"
         )}
    end
  end

  defp deletes_all_body_roots?(doc, top_nodes) do
    body_root_ids = doc.body_child_ids || []
    deleted_id_set = MapSet.new(top_nodes, & &1.id)
    body_root_ids != [] and Enum.all?(body_root_ids, &MapSet.member?(deleted_id_set, &1))
  end

  # ---------------------------------------------------------------------------
  # 7. add_class / remove_class / swap_class (Tailwind class-pill primitives)
  # ---------------------------------------------------------------------------

  defp apply_add_class(html, doc, op) do
    with :ok <- require_valid_tailwind_class(op.class),
         {:ok, target_nodes, partial_unresolved} <- resolve_style_targets(doc, op) do
      unique_nodes = Enum.uniq_by(target_nodes, & &1.id)

      splices =
        Enum.flat_map(unique_nodes, fn node ->
          next_classes =
            if op.class in node.classes, do: node.classes, else: node.classes ++ [op.class]

          class_attr_splices(html, node, next_classes)
        end)

      next_html = apply_splices(html, splices)

      {:ok, next_html,
       %{
         id: op.id,
         kind: :add_class,
         targets_updated: length(unique_nodes),
         summary: "Added #{op.class} on #{length(unique_nodes)} element(s)"
       }, partial_unresolved}
    else
      {:error, reason} ->
        {:unresolved,
         unresolved_entry(
           op,
           reason,
           "Add class #{inspect_short(op.class)} to #{describe_target(op.target, nil)} (#{reason_label(reason)})"
         )}
    end
  end

  defp apply_remove_class(html, doc, op) do
    with :ok <- require_valid_tailwind_class(op.class),
         {:ok, target_nodes, partial_unresolved} <- resolve_style_targets(doc, op) do
      unique_nodes = Enum.uniq_by(target_nodes, & &1.id)

      splices =
        Enum.flat_map(unique_nodes, fn node ->
          next_classes = Enum.reject(node.classes, &(&1 == op.class))
          class_attr_splices(html, node, next_classes)
        end)

      next_html = apply_splices(html, splices)

      {:ok, next_html,
       %{
         id: op.id,
         kind: :remove_class,
         targets_updated: length(unique_nodes),
         summary: "Removed #{op.class} on #{length(unique_nodes)} element(s)"
       }, partial_unresolved}
    else
      {:error, reason} ->
        {:unresolved,
         unresolved_entry(
           op,
           reason,
           "Remove class #{inspect_short(op.class)} from #{describe_target(op.target, nil)} (#{reason_label(reason)})"
         )}
    end
  end

  defp apply_swap_class(html, doc, op) do
    with :ok <- require_valid_tailwind_class(op.from),
         :ok <- require_valid_tailwind_class(op.to),
         {:ok, target_nodes, partial_unresolved} <- resolve_style_targets(doc, op) do
      unique_nodes = Enum.uniq_by(target_nodes, & &1.id)

      splices =
        Enum.flat_map(unique_nodes, fn node ->
          next_classes = swap_class_in_list(node.classes, op.from, op.to)
          class_attr_splices(html, node, next_classes)
        end)

      next_html = apply_splices(html, splices)

      {:ok, next_html,
       %{
         id: op.id,
         kind: :swap_class,
         targets_updated: length(unique_nodes),
         summary: "Swapped #{op.from} to #{op.to} on #{length(unique_nodes)} element(s)"
       }, partial_unresolved}
    else
      {:error, reason} ->
        {:unresolved,
         unresolved_entry(
           op,
           reason,
           "Swap class #{inspect_short(op.from)} to #{inspect_short(op.to)} on #{describe_target(op.target, nil)} (#{reason_label(reason)})"
         )}
    end
  end

  defp require_valid_tailwind_class(token) do
    if valid_tailwind_class?(token), do: :ok, else: {:error, :invalid_class_token}
  end

  defp swap_class_in_list(classes, from, to) do
    if from in classes do
      has_to? = to in classes and to != from

      classes
      |> Enum.reduce([], fn cls, acc ->
        cond do
          cls == from and has_to? -> acc
          cls == from -> [to | acc]
          true -> [cls | acc]
        end
      end)
      |> Enum.reverse()
    else
      classes
    end
  end

  # ---------------------------------------------------------------------------
  # 8. insert_component (deterministic sanitized component splice)
  # ---------------------------------------------------------------------------

  defp apply_insert_component(html, doc, op) do
    with {:ok, position} <- validate_insert_position(op.position),
         {:ok, clean_snippet} <- sanitize_component_snippet(op.html),
         {:ok, node} <- resolve_target(doc, op.target),
         :ok <- validate_insert_target(node, position),
         {:ok, splice} <- compute_insert_splice(html, node, clean_snippet, position),
         next_html = apply_splices(html, [splice]),
         :ok <- check_document_size(next_html) do
      {:ok, next_html,
       %{
         id: op.id,
         kind: :insert_component,
         targets_updated: 1,
         summary: "Inserted component (#{position}) at #{describe_target(op.target, node)}"
       }, []}
    else
      {:error, reason} ->
        {:unresolved,
         unresolved_entry(
           op,
           reason,
           "Insert component at #{describe_target(op.target, nil)} (#{reason_label(reason)})"
         )}
    end
  end

  defp validate_insert_position(pos) when pos in [:append, :prepend, :after], do: {:ok, pos}
  defp validate_insert_position(_other), do: {:error, :invalid_op}

  defp sanitize_component_snippet(snippet) when is_binary(snippet) do
    if byte_size(snippet) > @max_component_bytes do
      {:error, :component_too_large}
    else
      case Components.sanitize_html(snippet) do
        {:ok, clean} -> {:ok, clean}
        {:error, :file_too_large} -> {:error, :component_too_large}
        {:error, _reason} -> {:error, :invalid_component_html}
      end
    end
  end

  defp sanitize_component_snippet(_other), do: {:error, :invalid_component_html}

  defp validate_insert_target(node, :after) do
    if protected_node?(node) or node.in_head? or not node.in_body? do
      {:error, :protected_element}
    else
      :ok
    end
  end

  defp validate_insert_target(node, pos) when pos in [:append, :prepend] do
    cond do
      protected_node?(node) or node.in_head? or not node.in_body? ->
        {:error, :protected_element}

      node.void? or node.self_closing? ->
        {:error, :cannot_insert_inside}

      not node.closed? ->
        {:error, :malformed_element}

      node.raw_text? or MapSet.member?(@insert_no_inside_tags, node.tag) ->
        {:error, :cannot_insert_inside}

      true ->
        :ok
    end
  end

  defp compute_insert_splice(html, node, snippet, :append) do
    newline = detect_newline(html)
    prefix = duplication_prefix(html, node.open_start, newline)

    insertion =
      if prefix != "" do
        prefix <> "  " <> snippet <> prefix
      else
        snippet
      end

    {:ok, {node.close_start, node.close_start, insertion}}
  end

  defp compute_insert_splice(html, node, snippet, :prepend) do
    newline = detect_newline(html)
    prefix = duplication_prefix(html, node.open_start, newline)

    insertion =
      if prefix != "" do
        prefix <> "  " <> snippet
      else
        snippet
      end

    {:ok, {node.open_end, node.open_end, insertion}}
  end

  defp compute_insert_splice(html, node, snippet, :after) do
    newline = detect_newline(html)
    prefix = duplication_prefix(html, node.open_start, newline)
    {:ok, {node.close_end, node.close_end, prefix <> snippet}}
  end

  defp check_document_size(html) when byte_size(html) <= @max_bytes, do: :ok
  defp check_document_size(_html), do: {:error, :file_too_large}

  # ---------------------------------------------------------------------------
  # 9. snap_screen_to_theme (injectable `:snap_fn` seam; Stage 2 wires TailwindAudit)
  # ---------------------------------------------------------------------------

  defp apply_snap_screen_to_theme(html, op) do
    snap_fn =
      if is_function(op.snap_fn, 2), do: op.snap_fn, else: &default_snap_screen_to_theme/2

    case snap_fn.(html, op.palette) do
      {:ok, snapped_html, meta} when is_binary(snapped_html) ->
        finalize_snapped_screen(op, snapped_html, meta)

      {:ok, snapped_html} when is_binary(snapped_html) ->
        finalize_snapped_screen(op, snapped_html, %{})

      {:error, :unchanged} ->
        {:ok, html,
         %{
           id: op.id,
           kind: :snap_screen_to_theme,
           targets_updated: 0,
           summary: "Screen already aligned with @theme"
         }, []}

      {:error, reason} ->
        {:unresolved,
         unresolved_entry(
           op,
           reason,
           "Snap screen to @theme (#{reason_label(reason)})"
         )}

      _other ->
        {:unresolved,
         unresolved_entry(op, :snap_failed, "Snap screen to @theme (unexpected snapper output)")}
    end
  end

  defp finalize_snapped_screen(op, snapped_html, meta) do
    cond do
      byte_size(snapped_html) > @max_bytes ->
        {:unresolved,
         unresolved_entry(
           op,
           :file_too_large,
           "Snap screen to @theme (#{reason_label(:file_too_large)})"
         )}

      not String.valid?(snapped_html) or String.contains?(snapped_html, <<0>>) ->
        {:unresolved,
         unresolved_entry(op, :invalid_html, "Snap screen to @theme (invalid HTML output)")}

      true ->
        changes_count =
          case meta do
            %{changes: list} when is_list(list) -> length(list)
            _other -> 1
          end

        {:ok, snapped_html,
         %{
           id: op.id,
           kind: :snap_screen_to_theme,
           targets_updated: changes_count,
           summary: "Snapped screen to @theme (#{changes_count} change(s))"
         }, []}
    end
  end

  defp default_snap_screen_to_theme(html, palette), do: TailwindAudit.snap_to_theme(html, palette)

  # ---------------------------------------------------------------------------
  # 10. set_link_target (prototype hotspot `data-pg-link-screen` single-element splice)
  # ---------------------------------------------------------------------------

  defp apply_set_link_target(html, doc, op) do
    with {:ok, link_screen} <- validate_link_screen(op.link_screen),
         {:ok, node} <- resolve_target(doc, op.target) do
      splices = link_target_splices(html, node, link_screen, op.add_cursor_pointer?)
      next_html = apply_splices(html, splices)

      summary =
        if is_binary(link_screen) do
          "Linked #{describe_target(op.target, node)} to #{link_screen}"
        else
          "Removed prototype link on #{describe_target(op.target, node)}"
        end

      {:ok, next_html,
       %{
         id: op.id,
         kind: :set_link_target,
         targets_updated: 1,
         summary: summary
       }, []}
    else
      {:error, reason} ->
        {:unresolved,
         unresolved_entry(
           op,
           reason,
           "Set prototype link on #{describe_target(op.target, nil)} to #{inspect_short(op.link_screen)} (#{reason_label(reason)})"
         )}
    end
  end

  defp validate_link_screen(nil), do: {:ok, nil}
  defp validate_link_screen(""), do: {:ok, nil}

  defp validate_link_screen(val) when is_binary(val) do
    if FlowLinks.valid_target_token?(val) do
      {:ok, val}
    else
      {:error, :invalid_link_target}
    end
  end

  defp validate_link_screen(_other), do: {:error, :invalid_link_target}

  defp link_target_splices(html, node, nil, _add_cursor_pointer?) do
    if FlowLinks.fallback_target(node) do
      link_target_splices(html, node, "", false)
    else
      remove_link_splices(html, node)
    end
  end

  defp link_target_splices(html, node, link_screen, add_cursor_pointer?) do
    existing_link_attr = Map.get(node.attr_map, "data-pg-link-screen")

    needs_cursor_pointer? =
      add_cursor_pointer? == true and
        not MapSet.member?(@interactive_link_tags, node.tag) and
        not Enum.any?(
          node.classes,
          &(&1 == "cursor-pointer" or String.starts_with?(&1, "cursor-"))
        )

    # Combine zero-width opening-tag insertions deterministically when both
    # `class` and `data-pg-link-screen` are absent on the element.
    if is_nil(existing_link_attr) and needs_cursor_pointer? and is_nil(node.class_attr) do
      insert_pos = opening_tag_insert_pos(html, node)
      [{insert_pos, insert_pos, ~s( class="cursor-pointer" data-pg-link-screen="#{link_screen}")}]
    else
      link_splices =
        case existing_link_attr do
          nil ->
            insert_pos = opening_tag_insert_pos(html, node)
            [{insert_pos, insert_pos, ~s( data-pg-link-screen="#{link_screen}")}]

          %{quote: q, value_start: vs, value_end: ve, value: val}
          when q in ["\"", "'"] and is_integer(vs) and is_integer(ve) ->
            if val == link_screen, do: [], else: [{vs, ve, link_screen}]

          attr ->
            [{attr.attr_start, attr.attr_end, ~s(data-pg-link-screen="#{link_screen}")}]
        end

      class_splices =
        if needs_cursor_pointer? do
          class_attr_splices(html, node, node.classes ++ ["cursor-pointer"])
        else
          []
        end

      link_splices ++ class_splices
    end
  end

  defp remove_link_splices(html, node) do
    node.attrs
    |> Enum.filter(&(&1.name == "data-pg-link-screen"))
    |> Enum.map(fn attr ->
      start_pos =
        if attr.attr_start > node.open_start and
             binary_part(html, attr.attr_start - 1, 1) in [" ", "\t"] do
          attr.attr_start - 1
        else
          attr.attr_start
        end

      {start_pos, attr.attr_end, ""}
    end)
  end

  defp remove_nested_descendants(doc, nodes) do
    id_set = MapSet.new(nodes, & &1.id)

    Enum.reject(nodes, fn node ->
      has_ancestor_in?(doc, node.parent_id, id_set)
    end)
  end

  defp has_ancestor_in?(_doc, nil, _id_set), do: false

  defp has_ancestor_in?(doc, parent_id, id_set) do
    if MapSet.member?(id_set, parent_id) do
      true
    else
      parent = Map.fetch!(doc.nodes, parent_id)
      has_ancestor_in?(doc, parent.parent_id, id_set)
    end
  end

  defp deletion_span(html, %{open_start: open_start, close_end: close_end}) do
    line_start = find_line_start(html, open_start)
    before_tag = binary_part(html, line_start, open_start - line_start)
    {after_ws_end, trailing_nl_end} = scan_trailing_line_end(html, close_end)

    cond do
      # Element occupies its own line(s): remove leading indent and trailing newline
      Regex.match?(~r/\A[ \t]*\z/, before_tag) and trailing_nl_end > after_ws_end ->
        {line_start, trailing_nl_end}

      # Element is the last line in the file with only indent before it
      Regex.match?(~r/\A[ \t]*\z/, before_tag) and after_ws_end == byte_size(html) and
          line_start > 0 ->
        # Remove preceding newline + indent cleanly
        prev_nl_start =
          if line_start >= 2 and binary_part(html, line_start - 2, 2) == "\r\n",
            do: line_start - 2,
            else: line_start - 1

        {prev_nl_start, after_ws_end}

      true ->
        {open_start, close_end}
    end
  end

  defp scan_trailing_line_end(html, pos) do
    size = byte_size(html)
    ws_end = advance_horiz_ws(html, pos, size)

    cond do
      ws_end + 1 < size and binary_part(html, ws_end, 2) == "\r\n" ->
        {ws_end, ws_end + 2}

      ws_end < size and binary_part(html, ws_end, 1) == "\n" ->
        {ws_end, ws_end + 1}

      true ->
        {ws_end, ws_end}
    end
  end

  defp advance_horiz_ws(html, pos, size) when pos < size do
    case binary_part(html, pos, 1) do
      c when c in [" ", "\t"] -> advance_horiz_ws(html, pos + 1, size)
      _ -> pos
    end
  end

  defp advance_horiz_ws(_html, pos, _size), do: pos

  defp find_line_start(html, pos) do
    do_find_line_start(html, pos - 1)
  end

  defp do_find_line_start(_html, idx) when idx < 0, do: 0

  defp do_find_line_start(html, idx) do
    if binary_part(html, idx, 1) == "\n" do
      idx + 1
    else
      do_find_line_start(html, idx - 1)
    end
  end

  defp detect_newline(html) do
    if String.contains?(html, "\r\n"), do: "\r\n", else: "\n"
  end

  # ---------------------------------------------------------------------------
  # Target resolution: (1) unique dom_id -> (2) exact body_path -> (3) unique CSS selector
  # ---------------------------------------------------------------------------

  defp resolve_target(_doc, nil), do: {:error, :target_not_found}

  defp resolve_target(doc, target) do
    req_tag = normalize_tag(target.tag)

    cond do
      is_binary(req_tag) and MapSet.member?(@protected_tags, req_tag) ->
        {:error, :protected_element}

      target.body_path == [] and is_nil(target.dom_id) ->
        {:error, :protected_element}

      is_binary(target.dom_id) and target.dom_id != "" ->
        resolve_by_dom_id(doc, target, req_tag)

      true ->
        resolve_by_body_path_or_selector(doc, target, req_tag)
    end
  end

  defp resolve_by_dom_id(doc, target, req_tag) do
    case HtmlScanner.nodes_by_dom_id(doc, target.dom_id) do
      [node] ->
        verify_resolved_node(node, req_tag)

      [] ->
        # Check if that literal id exists in <head> or on a protected element
        if id_exists_on_protected_or_head?(doc, target.dom_id) do
          {:error, :protected_element}
        else
          # A literal id present in the browser DOM is absent in static HTML -> runtime node
          {:error, :target_not_found}
        end

      many ->
        # Duplicate ids in static HTML: allow exact body_path tiebreaker if matching
        if is_list(target.body_path) and target.body_path != [] do
          case HtmlScanner.node_at_body_path(doc, target.body_path) do
            %{id: id} = node ->
              if Enum.any?(many, &(&1.id == id)) do
                verify_resolved_node(node, req_tag)
              else
                {:error, :ambiguous_target}
              end

            nil ->
              {:error, :ambiguous_target}
          end
        else
          {:error, :ambiguous_target}
        end
    end
  end

  defp id_exists_on_protected_or_head?(doc, dom_id) do
    doc.nodes
    |> Map.values()
    |> Enum.any?(fn node ->
      node.dom_id == dom_id and (node.in_head? or protected_node?(node))
    end)
  end

  defp resolve_by_body_path_or_selector(doc, target, req_tag) do
    by_path_result =
      if is_list(target.body_path) and target.body_path != [] do
        case HtmlScanner.node_at_body_path(doc, target.body_path) do
          nil -> :miss
          node -> verify_resolved_node(node, req_tag)
        end
      else
        :miss
      end

    case by_path_result do
      {:ok, node} ->
        {:ok, node}

      {:error, :protected_element} ->
        {:error, :protected_element}

      _miss_or_tag_mismatch ->
        if is_binary(target.selector) and target.selector != "" do
          resolve_by_selector(doc, target.selector, req_tag)
        else
          {:error, :target_not_found}
        end
    end
  end

  defp resolve_by_selector(doc, selector, req_tag) do
    case match_css_selector(doc, selector) do
      [node] ->
        verify_resolved_node(node, req_tag)

      [] ->
        if selector_targets_protected?(selector) do
          {:error, :protected_element}
        else
          {:error, :target_not_found}
        end

      _many ->
        {:error, :ambiguous_target}
    end
  end

  defp selector_targets_protected?(selector) do
    trimmed = String.trim(selector) |> String.downcase()
    trimmed in ["html", "head", "body", "script", "style"]
  end

  defp verify_resolved_node(node, req_tag) do
    cond do
      protected_node?(node) or node.in_head? or not node.in_body? ->
        {:error, :protected_element}

      not tag_matches?(node.tag, req_tag) ->
        {:error, :target_not_found}

      true ->
        {:ok, node}
    end
  end

  defp protected_node?(%{tag: tag}), do: MapSet.member?(@protected_tags, tag)

  defp tag_matches?(_node_tag, nil), do: true
  defp tag_matches?(_node_tag, ""), do: true
  defp tag_matches?(_node_tag, "element"), do: true
  defp tag_matches?(node_tag, req_tag), do: node_tag == req_tag

  # ---------------------------------------------------------------------------
  # Bounded CSS selector matcher (matches `design_frame_bridge.js` selector output)
  # ---------------------------------------------------------------------------

  defp match_css_selector(doc, selector) when is_binary(selector) do
    case parse_selector_chain(selector) do
      {:ok, chain} when chain != [] ->
        reversed = Enum.reverse(chain)

        doc.nodes
        |> Map.values()
        |> Enum.filter(fn node ->
          node.in_body? and not node.in_head? and not protected_node?(node) and
            matches_reversed_chain?(doc, node, reversed)
        end)
        |> Enum.sort_by(& &1.id)

      _other ->
        []
    end
  end

  defp match_css_selector(_doc, _selector), do: []

  # Parses `"#hero > div.card:nth-of-type(2) > h3"` into
  # `[{:root, seg1}, {:child, seg2}, {:child, seg3}]` (or `:descendant`).
  defp parse_selector_chain(selector) do
    trimmed = String.trim(selector)

    if trimmed == "" or byte_size(trimmed) > 256 do
      :error
    else
      tokens = tokenize_selector(trimmed, 0, nil, <<>>, [])
      build_chain(tokens, :root, [])
    end
  end

  defp tokenize_selector(<<>>, _bracket, _quote, acc, tokens) do
    tokens = if acc == <<>>, do: tokens, else: [{:seg, acc} | tokens]
    Enum.reverse(tokens)
  end

  defp tokenize_selector(<<c, rest::binary>>, bracket, q, acc, tokens) when not is_nil(q) do
    next_q = if c == q, do: nil, else: q
    tokenize_selector(rest, bracket, next_q, <<acc::binary, c>>, tokens)
  end

  defp tokenize_selector(<<c, rest::binary>>, bracket, nil, acc, tokens) when c in [?", ?'] do
    tokenize_selector(rest, bracket, c, <<acc::binary, c>>, tokens)
  end

  defp tokenize_selector(<<"[", rest::binary>>, bracket, nil, acc, tokens) do
    tokenize_selector(rest, bracket + 1, nil, <<acc::binary, "[">>, tokens)
  end

  defp tokenize_selector(<<"]", rest::binary>>, bracket, nil, acc, tokens) when bracket > 0 do
    tokenize_selector(rest, bracket - 1, nil, <<acc::binary, "]">>, tokens)
  end

  defp tokenize_selector(<<">", rest::binary>>, 0, nil, acc, tokens) do
    tokens = if acc == <<>>, do: tokens, else: [{:seg, acc} | tokens]
    tokenize_selector(rest, 0, nil, <<>>, [:gt | tokens])
  end

  defp tokenize_selector(<<c, rest::binary>>, 0, nil, acc, tokens)
       when c in [?\s, ?\t, ?\n, ?\r] do
    tokens = if acc == <<>>, do: tokens, else: [{:seg, acc} | tokens]
    tokens = if List.first(tokens) in [:ws, :gt], do: tokens, else: [:ws | tokens]
    tokenize_selector(rest, 0, nil, <<>>, tokens)
  end

  defp tokenize_selector(<<c, rest::binary>>, bracket, nil, acc, tokens) do
    tokenize_selector(rest, bracket, nil, <<acc::binary, c>>, tokens)
  end

  defp build_chain([], _comb, []), do: :error
  defp build_chain([], _comb, acc), do: {:ok, Enum.reverse(acc)}

  defp build_chain([:ws | rest], :root, acc), do: build_chain(rest, :root, acc)
  defp build_chain([:ws | rest], :child, acc), do: build_chain(rest, :child, acc)
  defp build_chain([:ws | rest], _comb, acc), do: build_chain(rest, :descendant, acc)
  defp build_chain([:gt | rest], _comb, acc), do: build_chain(rest, :child, acc)

  defp build_chain([{:seg, raw} | rest], comb, acc) do
    case parse_simple_segment(raw) do
      {:ok, seg} -> build_chain(rest, :descendant, [{comb, seg} | acc])
      :error -> :error
    end
  end

  defp parse_simple_segment(raw) do
    with {:ok, seg} <-
           do_parse_segment(raw, %{
             tag: nil,
             id: nil,
             classes: [],
             attrs: [],
             nth_of_type: nil,
             nth_child: nil
           }) do
      if is_nil(seg.tag) and is_nil(seg.id) and seg.classes == [] and seg.attrs == [] and
           is_nil(seg.nth_of_type) and is_nil(seg.nth_child) do
        :error
      else
        {:ok, seg}
      end
    end
  end

  defp do_parse_segment(<<>>, seg), do: {:ok, seg}

  defp do_parse_segment(<<"#", rest::binary>>, seg) do
    case Regex.run(~r/\A([A-Za-z_][A-Za-z0-9_.:-]*)(.*)\z/s, rest) do
      [_, id, tail] -> do_parse_segment(tail, %{seg | id: id})
      _ -> :error
    end
  end

  defp do_parse_segment(<<".", rest::binary>>, seg) do
    case Regex.run(~r/\A([A-Za-z_-][A-Za-z0-9_-]*)(.*)\z/s, rest) do
      [_, cls, tail] -> do_parse_segment(tail, %{seg | classes: [cls | seg.classes]})
      _ -> :error
    end
  end

  defp do_parse_segment(<<"[", rest::binary>>, seg) do
    case Regex.run(~r/\A([A-Za-z0-9_:-]+)(?:=(?:"([^"]*)"|'([^']*)'|([^\]]*)))?\](.*)\z/s, rest) do
      [_, name, dq, sq, uq, tail] ->
        val =
          cond do
            dq != "" -> dq
            sq != "" -> sq
            uq != "" -> uq
            true -> :exists
          end

        do_parse_segment(tail, %{seg | attrs: [{String.downcase(name), val} | seg.attrs]})

      [_, name, tail] ->
        do_parse_segment(tail, %{seg | attrs: [{String.downcase(name), :exists} | seg.attrs]})

      _ ->
        :error
    end
  end

  defp do_parse_segment(<<":nth-of-type(", rest::binary>>, seg) do
    case Regex.run(~r/\A(\d+)\)(.*)\z/s, rest) do
      [_, n_str, tail] ->
        do_parse_segment(tail, %{seg | nth_of_type: String.to_integer(n_str)})

      _ ->
        :error
    end
  end

  defp do_parse_segment(<<":nth-child(", rest::binary>>, seg) do
    case Regex.run(~r/\A(\d+)\)(.*)\z/s, rest) do
      [_, n_str, tail] ->
        do_parse_segment(tail, %{seg | nth_child: String.to_integer(n_str)})

      _ ->
        :error
    end
  end

  defp do_parse_segment(raw, %{tag: nil} = seg) do
    case Regex.run(~r/\A([A-Za-z][A-Za-z0-9-]*)(.*)\z/s, raw) do
      [_, tag, tail] -> do_parse_segment(tail, %{seg | tag: String.downcase(tag)})
      _ -> :error
    end
  end

  defp do_parse_segment(_other, _seg), do: :error

  defp matches_reversed_chain?(_doc, _node, []), do: true

  defp matches_reversed_chain?(doc, node, [{comb, seg} | rest]) do
    if matches_segment?(doc, node, seg) do
      case rest do
        [] ->
          true

        _more ->
          case comb do
            :child ->
              case parent_node(doc, node) do
                nil -> false
                parent -> matches_reversed_chain?(doc, parent, rest)
              end

            :descendant ->
              matches_any_ancestor?(doc, parent_node(doc, node), rest)

            :root ->
              true
          end
      end
    else
      false
    end
  end

  defp matches_any_ancestor?(_doc, nil, _rest), do: false

  defp matches_any_ancestor?(doc, ancestor, rest) do
    if matches_reversed_chain?(doc, ancestor, rest) do
      true
    else
      matches_any_ancestor?(doc, parent_node(doc, ancestor), rest)
    end
  end

  defp parent_node(_doc, %{parent_id: nil}), do: nil
  defp parent_node(doc, %{parent_id: pid}), do: Map.get(doc.nodes, pid)

  defp matches_segment?(doc, node, seg) do
    (is_nil(seg.tag) or node.tag == seg.tag) and
      (is_nil(seg.id) or node.dom_id == seg.id) and
      Enum.all?(seg.classes, &(&1 in node.classes)) and
      Enum.all?(seg.attrs, fn
        {name, :exists} -> Map.has_key?(node.attr_map, name)
        {name, expected} -> match?(%{value: ^expected}, Map.get(node.attr_map, name))
      end) and
      (is_nil(seg.nth_of_type) or nth_of_type(doc, node) == seg.nth_of_type) and
      (is_nil(seg.nth_child) or nth_child(doc, node) == seg.nth_child)
  end

  defp nth_of_type(doc, node) do
    siblings =
      case parent_node(doc, node) do
        nil -> doc.root_ids
        parent -> parent.children
      end

    siblings
    |> Enum.map(&Map.fetch!(doc.nodes, &1))
    |> Enum.filter(&(&1.tag == node.tag))
    |> Enum.find_index(&(&1.id == node.id))
    |> case do
      nil -> 0
      idx -> idx + 1
    end
  end

  defp nth_child(doc, node) do
    siblings =
      case parent_node(doc, node) do
        nil -> doc.root_ids
        parent -> parent.children
      end

    siblings
    |> Enum.find_index(&(&1 == node.id))
    |> case do
      nil -> 0
      idx -> idx + 1
    end
  end

  # ---------------------------------------------------------------------------
  # Conflict-free Tailwind v4 utility classifier
  # ---------------------------------------------------------------------------

  defp split_variant_prefix(token) do
    case find_last_top_level_colon(token, 0, 0, nil) do
      nil ->
        {"", token}

      colon_idx ->
        prefix = binary_part(token, 0, colon_idx + 1)
        base = binary_part(token, colon_idx + 1, byte_size(token) - colon_idx - 1)
        {prefix, base}
    end
  end

  defp find_last_top_level_colon(<<>>, _pos, _depth, last), do: last

  defp find_last_top_level_colon(<<"[", rest::binary>>, pos, depth, last),
    do: find_last_top_level_colon(rest, pos + 1, depth + 1, last)

  defp find_last_top_level_colon(<<"]", rest::binary>>, pos, depth, last) when depth > 0,
    do: find_last_top_level_colon(rest, pos + 1, depth - 1, last)

  defp find_last_top_level_colon(<<":", rest::binary>>, pos, 0, _last),
    do: find_last_top_level_colon(rest, pos + 1, 0, pos)

  defp find_last_top_level_colon(<<_byte, rest::binary>>, pos, depth, last),
    do: find_last_top_level_colon(rest, pos + 1, depth, last)

  defp classify_base_utility(base) do
    cond do
      # Exact sets first
      MapSet.member?(@text_align_classes, base) -> :text_align
      MapSet.member?(@text_wrap_classes, base) -> :text_wrap
      MapSet.member?(@text_transform_classes, base) -> :text_transform
      MapSet.member?(@text_decoration_classes, base) -> :text_decoration
      MapSet.member?(@font_style_classes, base) -> :font_style
      MapSet.member?(@display_classes, base) -> :display
      MapSet.member?(@flex_dir_classes, base) -> :flex_dir
      MapSet.member?(@flex_wrap_classes, base) -> :flex_wrap
      MapSet.member?(@justify_classes, base) -> :justify
      MapSet.member?(@align_classes, base) -> :align
      MapSet.member?(@font_weight_classes, base) -> :font_weight
      MapSet.member?(@border_width_classes, base) -> :border_width
      MapSet.member?(@border_style_classes, base) -> :border_style
      MapSet.member?(@shadow_size_classes, base) -> :shadow
      base == "rounded" -> :radius
      # Prefix-disambiguated families
      String.starts_with?(base, "text-") -> classify_text_utility(base)
      String.starts_with?(base, "font-") -> classify_font_utility(base)
      String.starts_with?(base, "leading-") -> :leading
      String.starts_with?(base, "tracking-") -> :tracking
      String.starts_with?(base, "bg-") -> classify_bg_utility(base)
      String.starts_with?(base, "border-") -> classify_border_utility(base)
      String.starts_with?(base, "rounded-") -> classify_radius_utility(base)
      String.starts_with?(base, "opacity-") -> :opacity
      String.starts_with?(base, "shadow-") -> classify_shadow_utility(base)
      String.starts_with?(base, "gap-x-") -> :gap_x
      String.starts_with?(base, "gap-y-") -> :gap_y
      String.starts_with?(base, "gap-") -> :gap
      true -> classify_spacing_utility(base)
    end
  end

  defp classify_text_utility("text-shadow-" <> _), do: :text_shadow

  defp classify_text_utility("text-[" <> rest) do
    inner = String.trim_trailing(rest, "]")

    cond do
      String.starts_with?(inner, "length:") -> :font_size
      String.starts_with?(inner, "color:") -> :text_color
      Regex.match?(~r/\A[0-9.]+(px|rem|em|%|vw|vh|ch|ex|pt|cm|mm|in)\z/i, inner) -> :font_size
      String.starts_with?(inner, "clamp(") -> :font_size
      true -> :text_color
    end
  end

  defp classify_text_utility("text-" <> suffix) do
    # Handle size/leading shorthand like `text-sm/6` or `text-lg/tight`
    size_part =
      case String.split(suffix, "/", parts: 2) do
        [first, _] -> first
        [first] -> first
      end

    if MapSet.member?(@font_size_names, size_part) do
      :font_size
    else
      :text_color
    end
  end

  defp classify_font_utility("font-stretch-" <> _), do: :font_stretch

  defp classify_font_utility("font-[" <> rest) do
    inner = String.trim_trailing(rest, "]")

    if String.starts_with?(inner, "weight:") or Regex.match?(~r/\A[1-9]00\z/, inner) do
      :font_weight
    else
      :font_family
    end
  end

  defp classify_font_utility("font-" <> _), do: :font_family

  defp classify_bg_utility(base) do
    cond do
      MapSet.member?(@bg_non_color_exact, base) ->
        :bg_other

      Enum.any?(@bg_non_color_prefixes, &String.starts_with?(base, &1)) ->
        :bg_other

      String.starts_with?(base, "bg-[url(") or
        String.starts_with?(base, "bg-[length:") or
          String.starts_with?(base, "bg-[position:") ->
        :bg_other

      true ->
        :bg_color
    end
  end

  defp classify_border_utility("border-collapse"), do: :border_table
  defp classify_border_utility("border-separate"), do: :border_table
  defp classify_border_utility("border-spacing-" <> _), do: :border_table

  defp classify_border_utility("border-[" <> rest) do
    inner = String.trim_trailing(rest, "]")

    cond do
      String.starts_with?(inner, "length:") -> :border_width
      String.starts_with?(inner, "color:") -> :border_color
      Regex.match?(~r/\A[0-9.]+(px|rem|em|pt)\z/i, inner) -> :border_width
      true -> :border_color
    end
  end

  defp classify_border_utility("border-" <> suffix) do
    cond do
      Map.has_key?(@directional_border_width_atoms, suffix) ->
        Map.fetch!(@directional_border_width_atoms, suffix)

      Enum.any?(@directional_border_prefixes, &String.starts_with?(suffix, &1 <> "-")) ->
        [dir, rest] = String.split(suffix, "-", parts: 2)

        if rest in ["0", "2", "4", "8"] or
             Regex.match?(~r/\A\[[0-9.]+(px|rem|em|pt)\]\z/i, rest) do
          Map.fetch!(@directional_border_width_atoms, dir)
        else
          Map.fetch!(@directional_border_color_atoms, dir)
        end

      true ->
        :border_color
    end
  end

  defp classify_radius_utility("rounded-" <> suffix) do
    directional =
      Enum.find(@directional_radius_prefixes, fn dir ->
        suffix == dir or String.starts_with?(suffix, dir <> "-")
      end)

    case directional do
      nil -> :radius
      dir -> Map.fetch!(@directional_radius_atoms, dir)
    end
  end

  defp classify_shadow_utility("shadow-[" <> rest) do
    inner = String.trim_trailing(rest, "]")

    if String.starts_with?(inner, "color:") or
         Regex.match?(~r/\A(#[0-9a-fA-F]{3,8}|rgba?\(|hsla?\()/, inner) do
      :shadow_color
    else
      :shadow
    end
  end

  defp classify_shadow_utility(_base), do: :shadow_color

  defp classify_spacing_utility(base) do
    # Strip optional leading negative sign for negative margins (`-mt-4`, `-mx-2`)
    unsigned = String.trim_leading(base, "-")

    cond do
      Regex.match?(~r/\Ap-(?:\d+(?:\.\d+)?|px|auto|\[.+\]|\(--[A-Za-z0-9_-]+\))\z/, unsigned) ->
        :padding

      Regex.match?(~r/\Apx-(?:\d+(?:\.\d+)?|px|auto|\[.+\]|\(--[A-Za-z0-9_-]+\))\z/, unsigned) ->
        :padding_x

      Regex.match?(~r/\Apy-(?:\d+(?:\.\d+)?|px|auto|\[.+\]|\(--[A-Za-z0-9_-]+\))\z/, unsigned) ->
        :padding_y

      Regex.match?(~r/\Apt-(?:\d+(?:\.\d+)?|px|auto|\[.+\]|\(--[A-Za-z0-9_-]+\))\z/, unsigned) ->
        :padding_t

      Regex.match?(~r/\Apr-(?:\d+(?:\.\d+)?|px|auto|\[.+\]|\(--[A-Za-z0-9_-]+\))\z/, unsigned) ->
        :padding_r

      Regex.match?(~r/\Apb-(?:\d+(?:\.\d+)?|px|auto|\[.+\]|\(--[A-Za-z0-9_-]+\))\z/, unsigned) ->
        :padding_b

      Regex.match?(~r/\Apl-(?:\d+(?:\.\d+)?|px|auto|\[.+\]|\(--[A-Za-z0-9_-]+\))\z/, unsigned) ->
        :padding_l

      Regex.match?(~r/\Am-(?:\d+(?:\.\d+)?|px|auto|\[.+\]|\(--[A-Za-z0-9_-]+\))\z/, unsigned) ->
        :margin

      Regex.match?(~r/\Amx-(?:\d+(?:\.\d+)?|px|auto|\[.+\]|\(--[A-Za-z0-9_-]+\))\z/, unsigned) ->
        :margin_x

      Regex.match?(~r/\Amy-(?:\d+(?:\.\d+)?|px|auto|\[.+\]|\(--[A-Za-z0-9_-]+\))\z/, unsigned) ->
        :margin_y

      Regex.match?(~r/\Amt-(?:\d+(?:\.\d+)?|px|auto|\[.+\]|\(--[A-Za-z0-9_-]+\))\z/, unsigned) ->
        :margin_t

      Regex.match?(~r/\Amr-(?:\d+(?:\.\d+)?|px|auto|\[.+\]|\(--[A-Za-z0-9_-]+\))\z/, unsigned) ->
        :margin_r

      Regex.match?(~r/\Amb-(?:\d+(?:\.\d+)?|px|auto|\[.+\]|\(--[A-Za-z0-9_-]+\))\z/, unsigned) ->
        :margin_b

      Regex.match?(~r/\Aml-(?:\d+(?:\.\d+)?|px|auto|\[.+\]|\(--[A-Za-z0-9_-]+\))\z/, unsigned) ->
        :margin_l

      true ->
        nil
    end
  end

  # ---------------------------------------------------------------------------
  # Byte-span splicing (descending order so offsets never shift)
  # ---------------------------------------------------------------------------

  defp apply_splices(bin, []), do: bin

  defp apply_splices(bin, splices) do
    sorted = Enum.sort_by(splices, fn {start_pos, _end_pos, _rep} -> start_pos end, :desc)

    Enum.reduce(sorted, bin, fn {start_pos, end_pos, replacement}, acc ->
      prefix = binary_part(acc, 0, start_pos)
      suffix = binary_part(acc, end_pos, byte_size(acc) - end_pos)
      prefix <> replacement <> suffix
    end)
  end

  # ---------------------------------------------------------------------------
  # Normalization & human-readable fallback formatting
  # ---------------------------------------------------------------------------

  defp normalize_op(raw) when is_map(raw) do
    target = normalize_target(fetch_field(raw, :target))

    extra_targets =
      raw
      |> fetch_field(:extra_targets)
      |> case do
        list when is_list(list) -> Enum.map(list, &normalize_target/1) |> Enum.reject(&is_nil/1)
        _ -> []
      end

    apply_to_siblings? =
      case fetch_any_field(raw, [:apply_to_siblings?, :apply_to_siblings]) do
        val when is_boolean(val) -> val
        _ -> not is_nil(target && target.sibling_group)
      end

    add_cursor_pointer? =
      case fetch_any_field(raw, [:add_cursor_pointer?, :add_cursor_pointer]) do
        val when is_boolean(val) -> val
        _ -> true
      end

    link_screen =
      case fetch_any_field(raw, [:link_screen, :target_screen]) do
        "" -> nil
        val -> val
      end

    %{
      id: to_string_or_nil(fetch_field(raw, :id)) || "op",
      kind: normalize_kind(fetch_field(raw, :kind)),
      target: target,
      extra_targets: extra_targets,
      text: fetch_field(raw, :text),
      original_text: fetch_field(raw, :original_text),
      group: fetch_field(raw, :group),
      add_classes: normalize_string_list(fetch_field(raw, :add_classes)),
      remove_classes: normalize_string_list(fetch_field(raw, :remove_classes)),
      class: fetch_field(raw, :class),
      from: fetch_field(raw, :from),
      to: fetch_field(raw, :to),
      html: fetch_field(raw, :html),
      position: normalize_insert_position(fetch_field(raw, :position)),
      palette: fetch_field(raw, :palette),
      snap_fn: fetch_field(raw, :snap_fn),
      link_screen: link_screen,
      add_cursor_pointer?: add_cursor_pointer?,
      apply_to_siblings?: apply_to_siblings?,
      hidden?: fetch_any_field(raw, [:hidden?, :hidden]),
      direction: normalize_direction(fetch_field(raw, :direction)),
      to_index: fetch_field(raw, :to_index),
      needs_agent?: fetch_any_field(raw, [:needs_agent?, :needs_agent]) == true
    }
  end

  defp normalize_op(_other) do
    %{
      id: "op",
      kind: nil,
      target: nil,
      extra_targets: [],
      text: nil,
      original_text: nil,
      group: nil,
      add_classes: [],
      remove_classes: [],
      class: nil,
      from: nil,
      to: nil,
      html: nil,
      position: :append,
      palette: nil,
      snap_fn: nil,
      link_screen: nil,
      add_cursor_pointer?: true,
      apply_to_siblings?: false,
      hidden?: nil,
      direction: nil,
      to_index: nil,
      needs_agent?: false
    }
  end

  defp normalize_target(nil), do: nil

  defp normalize_target(raw) when is_map(raw) do
    body_path =
      case fetch_field(raw, :body_path) do
        list when is_list(list) ->
          if Enum.all?(list, &(is_integer(&1) and &1 >= 0)), do: list, else: nil

        _ ->
          nil
      end

    %{
      body_path: body_path,
      selector: to_string_or_nil(fetch_field(raw, :selector)),
      tag: normalize_tag(fetch_field(raw, :tag)),
      dom_id: to_string_or_nil(fetch_field(raw, :dom_id)),
      classes: normalize_target_classes(fetch_field(raw, :classes)),
      text_prefix: to_string_or_nil(fetch_field(raw, :text_prefix)),
      sibling_group: normalize_sibling_group(fetch_field(raw, :sibling_group))
    }
  end

  defp normalize_target(_other), do: nil

  defp normalize_target_classes(list) when is_list(list) do
    list
    |> Enum.filter(&valid_tailwind_class?/1)
    |> Enum.uniq()
  end

  defp normalize_target_classes(str) when is_binary(str) do
    if String.valid?(str) do
      str
      |> String.split(~r/\s+/u, trim: true)
      |> normalize_target_classes()
    else
      []
    end
  end

  defp normalize_target_classes(_other), do: []

  defp normalize_sibling_group(nil), do: nil

  defp normalize_sibling_group(raw) when is_map(raw) do
    parent_body_path =
      case fetch_field(raw, :parent_body_path) do
        list when is_list(list) ->
          if Enum.all?(list, &(is_integer(&1) and &1 >= 0)), do: list, else: nil

        _ ->
          nil
      end

    relative_path =
      case fetch_field(raw, :relative_path) do
        list when is_list(list) ->
          if Enum.all?(list, &(is_integer(&1) and &1 >= 0)), do: list, else: []

        _ ->
          []
      end

    sibling_selectors =
      case fetch_field(raw, :sibling_selectors) do
        list when is_list(list) -> Enum.filter(list, &is_binary/1)
        _ -> nil
      end

    %{
      parent_body_path: parent_body_path,
      parent_selector: to_string_or_nil(fetch_field(raw, :parent_selector)),
      item_tag: normalize_tag(fetch_field(raw, :item_tag)),
      relative_path: relative_path,
      sibling_count: fetch_field(raw, :sibling_count),
      sibling_selectors: sibling_selectors
    }
  end

  defp normalize_sibling_group(_other), do: nil

  defp normalize_kind(:set_text), do: :set_text
  defp normalize_kind("set_text"), do: :set_text
  defp normalize_kind(:set_classes), do: :set_classes
  defp normalize_kind("set_classes"), do: :set_classes
  defp normalize_kind(:set_visibility), do: :set_visibility
  defp normalize_kind("set_visibility"), do: :set_visibility
  defp normalize_kind(:duplicate), do: :duplicate
  defp normalize_kind("duplicate"), do: :duplicate
  defp normalize_kind(:duplicate_element), do: :duplicate
  defp normalize_kind("duplicate_element"), do: :duplicate
  defp normalize_kind(:reorder), do: :reorder
  defp normalize_kind("reorder"), do: :reorder
  defp normalize_kind(:move_element), do: :reorder
  defp normalize_kind("move_element"), do: :reorder
  defp normalize_kind(:delete), do: :delete
  defp normalize_kind("delete"), do: :delete
  defp normalize_kind(:delete_element), do: :delete
  defp normalize_kind("delete_element"), do: :delete
  defp normalize_kind(:add_class), do: :add_class
  defp normalize_kind("add_class"), do: :add_class
  defp normalize_kind(:remove_class), do: :remove_class
  defp normalize_kind("remove_class"), do: :remove_class
  defp normalize_kind(:swap_class), do: :swap_class
  defp normalize_kind("swap_class"), do: :swap_class
  defp normalize_kind(:insert_component), do: :insert_component
  defp normalize_kind("insert_component"), do: :insert_component
  defp normalize_kind(:snap_screen_to_theme), do: :snap_screen_to_theme
  defp normalize_kind("snap_screen_to_theme"), do: :snap_screen_to_theme
  defp normalize_kind(kind) when kind in [:set_link, "set_link"], do: :set_link_target
  defp normalize_kind(:set_link_target), do: :set_link_target
  defp normalize_kind("set_link_target"), do: :set_link_target
  defp normalize_kind(_other), do: nil

  defp normalize_insert_position(nil), do: :append
  defp normalize_insert_position(:append), do: :append
  defp normalize_insert_position("append"), do: :append
  defp normalize_insert_position(:inside), do: :append
  defp normalize_insert_position("inside"), do: :append
  defp normalize_insert_position(:prepend), do: :prepend
  defp normalize_insert_position("prepend"), do: :prepend
  defp normalize_insert_position(:after), do: :after
  defp normalize_insert_position("after"), do: :after
  defp normalize_insert_position(_other), do: :invalid

  defp normalize_direction(:up), do: :up
  defp normalize_direction("up"), do: :up
  defp normalize_direction(:down), do: :down
  defp normalize_direction("down"), do: :down
  defp normalize_direction(_other), do: nil

  defp normalize_group_name(nil), do: nil

  defp normalize_group_name(atom) when is_atom(atom),
    do: Map.get(@group_aliases, Atom.to_string(atom))

  defp normalize_group_name(str) when is_binary(str),
    do: Map.get(@group_aliases, String.downcase(str))

  defp normalize_group_name(_other), do: nil

  defp normalize_tag(tag) when is_binary(tag) and tag != "", do: String.downcase(String.trim(tag))

  defp normalize_tag(tag) when is_atom(tag) and not is_nil(tag),
    do: tag |> Atom.to_string() |> String.downcase()

  defp normalize_tag(_other), do: nil

  defp normalize_string_list(nil), do: []
  defp normalize_string_list(list) when is_list(list), do: list
  defp normalize_string_list(_other), do: :invalid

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

  defp to_string_or_nil(val) when is_binary(val) and val != "", do: val
  defp to_string_or_nil(_other), do: nil

  defp unresolved_entry(op, reason, summary) do
    %{
      id: op.id,
      kind: op.kind,
      reason: reason,
      summary: summary,
      op: op
    }
  end

  defp describe_set_classes_failure(op, reason) do
    classes =
      case op.add_classes do
        list when is_list(list) and list != [] -> Enum.join(Enum.map(list, &to_string/1), " ")
        _ -> op.group || "classes"
      end

    "Apply #{classes} to #{describe_target(op.target, nil)} (#{reason_label(reason)})"
  end

  defp describe_target(nil, nil), do: "element"

  defp describe_target(target, node) do
    cond do
      is_map(target) and is_binary(target.selector) and target.selector != "" ->
        target.selector

      is_map(target) and is_binary(target.dom_id) and target.dom_id != "" ->
        "#{target.tag || "element"}##{target.dom_id}"

      is_map(node) and is_binary(node.dom_id) ->
        "#{node.tag}##{node.dom_id}"

      is_map(target) and is_binary(target.tag) ->
        "<#{target.tag}>"

      is_map(node) ->
        "<#{node.tag}>"

      true ->
        "element"
    end
  end

  defp reason_label(:target_not_found), do: "target not found in static HTML"
  defp reason_label(:text_mismatch), do: "the original text differs from the static HTML"
  defp reason_label(:ambiguous_target), do: "ambiguous target in static HTML"
  defp reason_label(:protected_element), do: "protected structural element"
  defp reason_label(:complex_mixed_content), do: "complex mixed inline markup"
  defp reason_label(:sibling_mismatch), do: "linked siblings differ from static HTML"
  defp reason_label(:invalid_class_token), do: "invalid class token"
  defp reason_label(:cannot_reorder), do: "cannot reorder element in static HTML"
  defp reason_label(:cannot_delete_only_root), do: "cannot delete the sole root element in <body>"
  defp reason_label(:invalid_link_target), do: "invalid prototype link target"
  defp reason_label(:void_element), do: "void element cannot hold text"
  defp reason_label(:malformed_element), do: "unclosed or malformed element"
  defp reason_label(:cannot_insert_inside), do: "element cannot receive inner component markup"
  defp reason_label(:component_too_large), do: "component snippet exceeds 128 KiB limit"
  defp reason_label(:invalid_component_html), do: "invalid or empty component markup"
  defp reason_label(:file_too_large), do: "resulting document exceeds 512 KiB limit"
  defp reason_label(other), do: to_string(other)

  defp format_unresolved_item(%{summary: summary, op: op}) when is_binary(summary) do
    details = format_op_details(op)
    if details == "", do: summary, else: "#{summary} — #{details}"
  end

  defp format_unresolved_item(%{summary: summary}) when is_binary(summary), do: summary

  defp format_unresolved_item({:unresolved, id, reason}) do
    "Op #{id} failed deterministic patch (#{reason_label(reason)})"
  end

  defp format_unresolved_item(other), do: inspect(other, limit: 10)

  defp format_op_details(%{kind: :set_text, text: text}) when is_binary(text) do
    "desired text: #{inspect_short(text)}"
  end

  defp format_op_details(%{
         kind: :set_classes,
         add_classes: add,
         remove_classes: rem,
         apply_to_siblings?: sib?
       }) do
    parts = []

    parts =
      if is_list(add) and add != [], do: parts ++ ["add: #{Enum.join(add, " ")}"], else: parts

    parts =
      if is_list(rem) and rem != [], do: parts ++ ["remove: #{Enum.join(rem, " ")}"], else: parts

    parts = if sib?, do: parts ++ ["apply to linked siblings"], else: parts
    Enum.join(parts, "; ")
  end

  defp format_op_details(%{kind: :set_visibility, hidden?: hidden?}) when is_boolean(hidden?) do
    if hidden?, do: "set hidden", else: "make visible"
  end

  defp format_op_details(%{kind: :reorder, direction: dir}) when dir in [:up, :down] do
    "move #{dir} among siblings"
  end

  defp format_op_details(%{kind: :add_class, class: cls}) when is_binary(cls) do
    "add class #{cls}"
  end

  defp format_op_details(%{kind: :remove_class, class: cls}) when is_binary(cls) do
    "remove class #{cls}"
  end

  defp format_op_details(%{kind: :swap_class, from: from, to: to})
       when is_binary(from) and is_binary(to) do
    "swap class #{from} -> #{to}"
  end

  defp format_op_details(%{kind: :insert_component, position: pos}) do
    "insert component (#{pos})"
  end

  defp format_op_details(%{kind: :set_link_target, link_screen: target}) when is_binary(target) do
    "set prototype link to #{inspect_short(target)}"
  end

  defp format_op_details(%{kind: :set_link_target, link_screen: nil}) do
    "remove prototype link"
  end

  defp format_op_details(_other), do: ""

  defp inspect_short(val) when is_binary(val) do
    trimmed =
      if String.length(val) > 80 do
        String.slice(val, 0, 77) <> "..."
      else
        val
      end

    inspect(trimmed)
  end

  defp inspect_short(other), do: inspect(other)
end
