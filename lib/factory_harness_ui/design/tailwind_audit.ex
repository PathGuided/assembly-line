defmodule FactoryHarnessUi.Design.TailwindAudit do
  @moduledoc """
  Pure, zero-I/O Tailwind v4 purity auditor and source-preserving byte-span
  theme snapper over `FactoryHarnessUi.Design.HtmlScanner`.

  Detects four Tailwind drift classes in one traversal of the scanned nodes.

    * `:inline_style` — non-empty `style="..."` attributes;
    * `:bespoke_style_block` — non-`type="text/tailwindcss"` `<style>` blocks
      with CSS selectors beyond `@font-face`, `@theme`, and `@custom-variant`
      (excluding managed `id="pg-font-brand-*"` and `data-pg-preview-mode` tags);
    * `:arbitrary_value` — Tailwind utility tokens containing `[...]` values;
    * `:off_palette_color` — raw Tailwind default color utilities whose hex
      value exactly matches an active Design System (`source: :design_system`)
      color token.

  `snap_to_theme/2` splices deterministic replacements directly onto UTF-8 byte
  spans without re-serializing HTML, leaving `<head>`, `<script>`, comments,
  indentation, and unmappable CSS intact byte-for-byte.
  """

  alias FactoryHarnessUi.Design.ThemeTokens
  alias FactoryHarnessUi.Design.VisualPatch
  alias FactoryHarnessUi.Design.HtmlScanner

  @max_bytes 524_288
  @max_samples 6
  @max_theme_tokens 24
  @max_summary_tokens 12

  @color_prefixes ~w(bg text border ring fill stroke)
  @color_prefix_set MapSet.new(@color_prefixes)

  @spacing_prefixes ~w(
    p px py pt pr pb pl ps pe
    m mx my mt mr mb ml ms me
    -m -mx -my -mt -mr -mb -ml -ms -me
    gap gap-x gap-y space-x space-y
    w h size min-w min-h max-w max-h
    top right bottom left inset inset-x inset-y
  )
  @spacing_prefix_set MapSet.new(@spacing_prefixes)

  @radius_prefixes ~w(
    rounded rounded-t rounded-r rounded-b rounded-l
    rounded-tl rounded-tr rounded-br rounded-bl
    rounded-s rounded-e rounded-ss rounded-se rounded-es rounded-ee
  )
  @radius_prefix_set MapSet.new(@radius_prefixes)

  # Curated canonical Tailwind v4 color hex <-> token lookup.
  # Primary canonical tokens come first so hex -> token resolution is deterministic.
  @tailwind_v4_colors [
    {"white", "#ffffff"},
    {"black", "#000000"},
    # Slate
    {"slate-50", "#f8fafc"},
    {"slate-100", "#f1f5f9"},
    {"slate-200", "#e2e8f0"},
    {"slate-300", "#cbd5e1"},
    {"slate-400", "#94a3b8"},
    {"slate-500", "#64748b"},
    {"slate-600", "#475569"},
    {"slate-700", "#334155"},
    {"slate-800", "#1e293b"},
    {"slate-900", "#0f172a"},
    {"slate-950", "#020617"},
    # Gray
    {"gray-50", "#f9fafb"},
    {"gray-100", "#f3f4f6"},
    {"gray-200", "#e5e7eb"},
    {"gray-300", "#d1d5db"},
    {"gray-400", "#9ca3af"},
    {"gray-500", "#6b7280"},
    {"gray-600", "#4b5563"},
    {"gray-700", "#374151"},
    {"gray-800", "#1f2937"},
    {"gray-900", "#111827"},
    {"gray-950", "#030712"},
    # Zinc
    {"zinc-50", "#fafafa"},
    {"zinc-100", "#f4f4f5"},
    {"zinc-200", "#e4e4e7"},
    {"zinc-300", "#d4d4d8"},
    {"zinc-400", "#a1a1aa"},
    {"zinc-500", "#71717a"},
    {"zinc-600", "#52525b"},
    {"zinc-700", "#3f3f46"},
    {"zinc-800", "#27272a"},
    {"zinc-900", "#18181b"},
    {"zinc-950", "#09090b"},
    # Neutral
    {"neutral-50", "#fafafa"},
    {"neutral-100", "#f5f5f5"},
    {"neutral-200", "#e5e5e5"},
    {"neutral-300", "#d4d4d4"},
    {"neutral-400", "#a3a3a3"},
    {"neutral-500", "#737373"},
    {"neutral-600", "#525252"},
    {"neutral-700", "#404040"},
    {"neutral-800", "#262626"},
    {"neutral-900", "#171717"},
    {"neutral-950", "#0a0a0a"},
    # Stone
    {"stone-50", "#fafaf9"},
    {"stone-100", "#f5f5f4"},
    {"stone-200", "#e7e5e4"},
    {"stone-300", "#d6d3d1"},
    {"stone-400", "#a8a29e"},
    {"stone-500", "#78716c"},
    {"stone-600", "#57534e"},
    {"stone-700", "#44403c"},
    {"stone-800", "#292524"},
    {"stone-900", "#1c1917"},
    {"stone-950", "#0c0a09"},
    # Red
    {"red-50", "#fef2f2"},
    {"red-100", "#fee2e2"},
    {"red-200", "#fecaca"},
    {"red-300", "#fca5a5"},
    {"red-400", "#f87171"},
    {"red-500", "#ef4444"},
    {"red-600", "#dc2626"},
    {"red-700", "#b91c1c"},
    {"red-800", "#991b1b"},
    {"red-900", "#7f1d1d"},
    {"red-950", "#450a0a"},
    # Orange
    {"orange-50", "#fff7ed"},
    {"orange-100", "#ffedd5"},
    {"orange-200", "#fed7aa"},
    {"orange-300", "#fdba74"},
    {"orange-400", "#fb923c"},
    {"orange-500", "#f97316"},
    {"orange-600", "#ea580c"},
    {"orange-700", "#c2410c"},
    {"orange-800", "#9a3412"},
    {"orange-900", "#7c2d12"},
    {"orange-950", "#431407"},
    # Amber
    {"amber-50", "#fffbeb"},
    {"amber-100", "#fef3c7"},
    {"amber-200", "#fde68a"},
    {"amber-300", "#fcd34d"},
    {"amber-400", "#fbbf24"},
    {"amber-500", "#f59e0b"},
    {"amber-600", "#d97706"},
    {"amber-700", "#b45309"},
    {"amber-800", "#92400e"},
    {"amber-900", "#78350f"},
    {"amber-950", "#451a03"},
    # Yellow
    {"yellow-50", "#fefce8"},
    {"yellow-100", "#fef9c3"},
    {"yellow-200", "#fef08a"},
    {"yellow-300", "#fde047"},
    {"yellow-400", "#facc15"},
    {"yellow-500", "#eab308"},
    {"yellow-600", "#ca8a04"},
    {"yellow-700", "#a16207"},
    {"yellow-800", "#854d0e"},
    {"yellow-900", "#713f12"},
    {"yellow-950", "#422006"},
    # Green
    {"green-50", "#f0fdf4"},
    {"green-100", "#dcfce7"},
    {"green-200", "#bbf7d0"},
    {"green-300", "#86efac"},
    {"green-400", "#4ade80"},
    {"green-500", "#22c55e"},
    {"green-600", "#16a34a"},
    {"green-700", "#15803d"},
    {"green-800", "#166534"},
    {"green-900", "#14532d"},
    {"green-950", "#052e16"},
    # Emerald
    {"emerald-50", "#ecfdf5"},
    {"emerald-100", "#d1fae5"},
    {"emerald-200", "#a7f3d0"},
    {"emerald-300", "#6ee7b7"},
    {"emerald-400", "#34d399"},
    {"emerald-500", "#10b981"},
    {"emerald-600", "#059669"},
    {"emerald-700", "#047857"},
    {"emerald-800", "#065f46"},
    {"emerald-900", "#064e3b"},
    {"emerald-950", "#022c22"},
    # Teal
    {"teal-50", "#f0fdfa"},
    {"teal-100", "#ccfbf1"},
    {"teal-200", "#99f6e4"},
    {"teal-300", "#5eead4"},
    {"teal-400", "#2dd4bf"},
    {"teal-500", "#14b8a6"},
    {"teal-600", "#0d9488"},
    {"teal-700", "#0f766e"},
    {"teal-800", "#115e59"},
    {"teal-900", "#134e4a"},
    {"teal-950", "#042f2e"},
    # Cyan
    {"cyan-50", "#ecfeff"},
    {"cyan-100", "#cffafe"},
    {"cyan-200", "#a5f3fc"},
    {"cyan-300", "#67e8f9"},
    {"cyan-400", "#22d3ee"},
    {"cyan-500", "#06b6d4"},
    {"cyan-600", "#0891b2"},
    {"cyan-700", "#0e7490"},
    {"cyan-800", "#155e75"},
    {"cyan-900", "#164e63"},
    {"cyan-950", "#083344"},
    # Sky
    {"sky-50", "#f0f9ff"},
    {"sky-100", "#e0f2fe"},
    {"sky-200", "#bae6fd"},
    {"sky-300", "#7dd3fc"},
    {"sky-400", "#38bdf8"},
    {"sky-500", "#0ea5e9"},
    {"sky-600", "#0284c7"},
    {"sky-700", "#0369a1"},
    {"sky-800", "#075985"},
    {"sky-900", "#0c4a6e"},
    {"sky-950", "#082f49"},
    # Blue
    {"blue-50", "#eff6ff"},
    {"blue-100", "#dbeafe"},
    {"blue-200", "#bfdbfe"},
    {"blue-300", "#93c5fd"},
    {"blue-400", "#60a5fa"},
    {"blue-500", "#3b82f6"},
    {"blue-600", "#2563eb"},
    {"blue-700", "#1d4ed8"},
    {"blue-800", "#1e40af"},
    {"blue-900", "#1e3a8a"},
    {"blue-950", "#172554"},
    # Indigo
    {"indigo-50", "#eef2ff"},
    {"indigo-100", "#e0e7ff"},
    {"indigo-200", "#c7d2fe"},
    {"indigo-300", "#a5b4fc"},
    {"indigo-400", "#818cf8"},
    {"indigo-500", "#6366f1"},
    {"indigo-600", "#4f46e5"},
    {"indigo-700", "#4338ca"},
    {"indigo-800", "#3730a3"},
    {"indigo-900", "#312e81"},
    {"indigo-950", "#1e1b4b"},
    # Violet
    {"violet-50", "#f5f3ff"},
    {"violet-100", "#ede9fe"},
    {"violet-200", "#ddd6fe"},
    {"violet-300", "#c4b5fd"},
    {"violet-400", "#a78bfa"},
    {"violet-500", "#8b5cf6"},
    {"violet-600", "#7c3aed"},
    {"violet-700", "#6d28d9"},
    {"violet-800", "#5b21b6"},
    {"violet-900", "#4c1d95"},
    {"violet-950", "#2e1065"},
    # Purple
    {"purple-50", "#faf5ff"},
    {"purple-100", "#f3e8ff"},
    {"purple-200", "#e9d5ff"},
    {"purple-300", "#d8b4fe"},
    {"purple-400", "#c084fc"},
    {"purple-500", "#a855f7"},
    {"purple-600", "#9333ea"},
    {"purple-700", "#7e22ce"},
    {"purple-800", "#6b21a8"},
    {"purple-900", "#581c87"},
    {"purple-950", "#3b0764"},
    # Pink
    {"pink-50", "#fdf2f8"},
    {"pink-100", "#fce7f3"},
    {"pink-200", "#fbcfe8"},
    {"pink-300", "#f9a8d4"},
    {"pink-400", "#f472b6"},
    {"pink-500", "#ec4899"},
    {"pink-600", "#db2777"},
    {"pink-700", "#be185d"},
    {"pink-800", "#9d174d"},
    {"pink-900", "#831843"},
    {"pink-950", "#500724"},
    # Rose
    {"rose-50", "#fff1f2"},
    {"rose-100", "#ffe4e6"},
    {"rose-200", "#fecdd3"},
    {"rose-300", "#fda4af"},
    {"rose-400", "#fb7185"},
    {"rose-500", "#f43f5e"},
    {"rose-600", "#e11d48"},
    {"rose-700", "#be123c"},
    {"rose-800", "#9f1239"},
    {"rose-900", "#881337"},
    {"rose-950", "#4c0519"}
  ]

  @tailwind_v4_token_to_hex Map.new(@tailwind_v4_colors)
  @tailwind_v4_hex_to_token Enum.reduce(@tailwind_v4_colors, %{}, fn {token, hex}, acc ->
                              Map.put_new(acc, hex, token)
                            end)

  @tailwind_radii_by_length %{
    "0" => "none",
    "0px" => "none",
    "0rem" => "none",
    "2px" => "xs",
    "0.125rem" => "xs",
    "4px" => "sm",
    "0.25rem" => "sm",
    "6px" => "md",
    "0.375rem" => "md",
    "8px" => "lg",
    "0.5rem" => "lg",
    "12px" => "xl",
    "0.75rem" => "xl",
    "16px" => "2xl",
    "1rem" => "2xl",
    "24px" => "3xl",
    "1.5rem" => "3xl",
    "9999px" => "full",
    "50%" => "full"
  }

  @tailwind_spacing_by_length %{
    "0" => "0",
    "0px" => "0",
    "0rem" => "0",
    "1px" => "px",
    "2px" => "0.5",
    "0.125rem" => "0.5",
    "4px" => "1",
    "0.25rem" => "1",
    "6px" => "1.5",
    "0.375rem" => "1.5",
    "8px" => "2",
    "0.5rem" => "2",
    "10px" => "2.5",
    "0.625rem" => "2.5",
    "12px" => "3",
    "0.75rem" => "3",
    "14px" => "3.5",
    "0.875rem" => "3.5",
    "16px" => "4",
    "1rem" => "4",
    "20px" => "5",
    "1.25rem" => "5",
    "24px" => "6",
    "1.5rem" => "6",
    "28px" => "7",
    "1.75rem" => "7",
    "32px" => "8",
    "2rem" => "8",
    "36px" => "9",
    "2.25rem" => "9",
    "40px" => "10",
    "2.5rem" => "10",
    "44px" => "11",
    "2.75rem" => "11",
    "48px" => "12",
    "3rem" => "12",
    "56px" => "14",
    "3.5rem" => "14",
    "64px" => "16",
    "4rem" => "16",
    "80px" => "20",
    "5rem" => "20",
    "96px" => "24",
    "6rem" => "24",
    "112px" => "28",
    "7rem" => "28",
    "128px" => "32",
    "8rem" => "32"
  }

  @tailwind_font_sizes_by_length %{
    "12px" => "text-xs",
    "0.75rem" => "text-xs",
    "14px" => "text-sm",
    "0.875rem" => "text-sm",
    "16px" => "text-base",
    "1rem" => "text-base",
    "18px" => "text-lg",
    "1.125rem" => "text-lg",
    "20px" => "text-xl",
    "1.25rem" => "text-xl",
    "24px" => "text-2xl",
    "1.5rem" => "text-2xl",
    "30px" => "text-3xl",
    "1.875rem" => "text-3xl",
    "36px" => "text-4xl",
    "2.25rem" => "text-4xl",
    "48px" => "text-5xl",
    "3rem" => "text-5xl"
  }

  @font_weights %{
    "100" => "font-thin",
    "200" => "font-extralight",
    "300" => "font-light",
    "400" => "font-normal",
    "normal" => "font-normal",
    "500" => "font-medium",
    "600" => "font-semibold",
    "700" => "font-bold",
    "bold" => "font-bold",
    "800" => "font-extrabold",
    "900" => "font-black"
  }

  @opacities %{
    "0" => "opacity-0",
    "0.0" => "opacity-0",
    "0.05" => "opacity-5",
    ".05" => "opacity-5",
    "0.1" => "opacity-10",
    "0.10" => "opacity-10",
    ".1" => "opacity-10",
    "0.2" => "opacity-20",
    "0.20" => "opacity-20",
    ".2" => "opacity-20",
    "0.25" => "opacity-25",
    ".25" => "opacity-25",
    "0.3" => "opacity-30",
    "0.30" => "opacity-30",
    ".3" => "opacity-30",
    "0.4" => "opacity-40",
    "0.40" => "opacity-40",
    ".4" => "opacity-40",
    "0.5" => "opacity-50",
    "0.50" => "opacity-50",
    ".5" => "opacity-50",
    "0.6" => "opacity-60",
    "0.60" => "opacity-60",
    ".6" => "opacity-60",
    "0.7" => "opacity-70",
    "0.70" => "opacity-70",
    ".7" => "opacity-70",
    "0.75" => "opacity-75",
    ".75" => "opacity-75",
    "0.8" => "opacity-80",
    "0.80" => "opacity-80",
    ".8" => "opacity-80",
    "0.9" => "opacity-90",
    "0.90" => "opacity-90",
    ".9" => "opacity-90",
    "0.95" => "opacity-95",
    ".95" => "opacity-95",
    "1" => "opacity-100",
    "1.0" => "opacity-100"
  }

  @text_aligns %{
    "left" => "text-left",
    "center" => "text-center",
    "right" => "text-right",
    "justify" => "text-justify",
    "start" => "text-start",
    "end" => "text-end"
  }

  @displays %{
    "block" => "block",
    "inline-block" => "inline-block",
    "inline" => "inline",
    "flex" => "flex",
    "inline-flex" => "inline-flex",
    "grid" => "grid",
    "inline-grid" => "inline-grid",
    "none" => "hidden",
    "table" => "table",
    "contents" => "contents"
  }

  @hex3_regex ~r/\A#([0-9a-fA-F])([0-9a-fA-F])([0-9a-fA-F])\z/
  @hex6_regex ~r/\A#([0-9a-fA-F]{6})\z/
  @rgb_regex ~r/\Argb\(\s*([0-9]{1,3})\s*[,\s]\s*([0-9]{1,3})\s*[,\s]\s*([0-9]{1,3})\s*\)\z/i
  @arbitrary_utility_regex ~r/\A(-?[a-z][a-z0-9-]*)-\[([^\]]+)\](?:\/([0-9]{1,3}|\[[^\]]+\]))?\z/
  @color_utility_regex ~r/\A(bg|text|border|ring|fill|stroke)-([a-z0-9-]+)(?:\/([0-9]{1,3}|\[[^\]]+\]))?\z/
  @token_suffix_regex ~r/\A[a-z0-9][a-z0-9-]{0,47}\z/

  @type issue_kind ::
          :inline_style | :bespoke_style_block | :arbitrary_value | :off_palette_color

  @type issue :: %{
          kind: issue_kind(),
          count: pos_integer(),
          snappable_count: non_neg_integer(),
          samples: [String.t()],
          summary: String.t()
        }

  @type audit_result :: %{
          status: :clean | :drift,
          drift_count: non_neg_integer(),
          snappable_count: non_neg_integer(),
          theme_tokens_used: [String.t()],
          issues: [issue()]
        }

  @type snap_change :: %{
          from: String.t(),
          to: String.t(),
          kind: :arbitrary_value | :off_palette_color | :inline_style
        }

  @type snap_summary :: %{
          changes: [snap_change()],
          before_count: non_neg_integer(),
          after_count: non_neg_integer(),
          audit: audit_result()
        }

  @doc """
  Audits an HTML document or component snippet for Tailwind v4 drift in a single
  `HtmlScanner.scan/1` pass with no file I/O.

  Accepts an optional `palette_or_tokens` argument:
    * `DesignTokens.palette()` (`%{colors: [...], radii: [...], ...}`),
    * `ThemeTokens.theme_bundle()` (`%{light: %{...}, dark: %{...}}`),
    * a raw CSS custom-property map (`%{"--color-surface" => "#fcfbf8", ...}`), or
    * `nil` (defaults to `DesignTokens.default_palette()` merged with any
      `@theme` / `:root` declarations inside `html`).
  """
  @spec audit_html(binary(), term()) :: audit_result()
  def audit_html(html, palette_or_tokens \\ nil)

  def audit_html(html, palette_or_tokens) when is_binary(html) do
    case HtmlScanner.scan(html) do
      {:ok, doc} ->
        index = build_index(html, palette_or_tokens)
        run_audit(doc, index)

      {:error, _reason} ->
        empty_audit()
    end
  end

  def audit_html(_html, _palette_or_tokens), do: empty_audit()

  @doc """
  Deterministically snaps exact-mappable arbitrary values, Design System
  off-palette default colors, and simple inline `style="..."` declarations into
  idiomatic Tailwind v4 utilities using source-preserving UTF-8 byte spans.

  Color matching uses light values for base utilities and inline styles,
  and effective dark values for utilities with a `dark:` variant.

  Returns `{:ok, snapped_html, snap_summary}` or
  `{:error, :unchanged | :invalid_html | :file_too_large}`.
  """
  @spec snap_to_theme(binary(), term()) ::
          {:ok, String.t(), snap_summary()}
          | {:error, :unchanged | :invalid_html | :file_too_large}
  def snap_to_theme(html, palette_or_tokens \\ nil)

  def snap_to_theme(html, palette_or_tokens) when is_binary(html) do
    with {:ok, doc} <- HtmlScanner.scan(html) do
      index = build_index(html, palette_or_tokens)
      before_audit = run_audit(doc, index)
      {edits, changes} = collect_snap_edits(doc, index)

      if edits == [] do
        {:error, :unchanged}
      else
        snapped = apply_edits(html, edits)

        cond do
          byte_size(snapped) > @max_bytes ->
            {:error, :file_too_large}

          snapped == html ->
            {:error, :unchanged}

          true ->
            after_audit = audit_html(snapped, palette_or_tokens)

            {:ok, snapped,
             %{
               changes: changes,
               before_count: before_audit.drift_count,
               after_count: after_audit.drift_count,
               audit: after_audit
             }}
        end
      end
    end
  end

  def snap_to_theme(_html, _palette_or_tokens), do: {:error, :invalid_html}

  @doc """
  Produces a compact, JSON-safe summary map suitable for storing in
  `captures/design-components/index.json`.
  """
  @spec summary(audit_result() | map()) :: map()
  def summary(%{status: status, drift_count: drift, snappable_count: snappable} = audit) do
    tokens =
      audit
      |> Map.get(:theme_tokens_used, [])
      |> Enum.filter(&is_binary/1)
      |> Enum.take(@max_summary_tokens)

    %{
      "status" => if(status == :drift or drift > 0, do: "drift", else: "clean"),
      "drift_count" => max(0, drift),
      "snappable_count" => max(0, snappable),
      "theme_tokens_used" => tokens
    }
  end

  def summary(_other) do
    %{
      "status" => "clean",
      "drift_count" => 0,
      "snappable_count" => 0,
      "theme_tokens_used" => []
    }
  end

  @doc """
  Formats a deterministic Pi cleanup prompt listing the exact detected bespoke
  selectors, inline styles, arbitrary values, and off-palette colors.
  """
  @spec format_fix_prompt(String.t(), audit_result()) :: String.t()
  def format_fix_prompt(screen_path, audit)
      when is_binary(screen_path) and is_map(audit) do
    path = String.trim(screen_path)
    issues = Map.get(audit, :issues, [])

    if issues == [] do
      "Review #{path} and confirm it uses idiomatic Tailwind v4 @theme tokens and utility classes without bespoke CSS."
    else
      bullets =
        Enum.map_join(issues, "\n", fn issue ->
          samples =
            case Map.get(issue, :samples, []) do
              [] -> ""
              list -> " (e.g. " <> Enum.join(list, ", ") <> ")"
            end

          "- #{issue_prompt_label(issue.kind)} (#{issue.count}):#{samples}"
        end)

      """
      Refactor #{path} to replace bespoke CSS and Tailwind drift with idiomatic Tailwind v4 @theme tokens and utility classes while preserving the exact visual appearance:
      #{bullets}

      Move any custom design tokens into <style type="text/tailwindcss"> @theme { ... }, remove redundant bespoke <style> rules and inline style="" attributes, and use semantic @theme utilities instead of arbitrary [...] values where possible.\
      """
    end
  end

  def format_fix_prompt(_screen_path, _audit) do
    "Refactor this screen to use idiomatic Tailwind v4 @theme tokens and utility classes while preserving visual appearance."
  end

  # ---------------------------------------------------------------------------
  # Palette / token index normalization
  # ---------------------------------------------------------------------------

  defp build_index(html, palette_or_tokens) do
    base = empty_index()

    case palette_or_tokens do
      nil ->
        # Merge inline @theme / :root declarations from `html` ahead of default Tailwind palette.
        inline_bundle = ThemeTokens.extract_theme_bundle(html)
        base |> merge_theme_bundle(inline_bundle)

      %{colors: colors} = palette when is_list(colors) ->
        merge_design_tokens_palette(base, palette)

      %{light: light} = bundle when is_map(light) ->
        merge_theme_bundle(base, bundle)

      %{} = raw_css_map ->
        merge_css_token_map(base, raw_css_map)

      _other ->
        base
    end
    |> finalize_index()
  end

  defp empty_index do
    %{
      ds_colors_by_hex: %{},
      ds_dark_colors_by_hex: nil,
      ds_color_tokens: MapSet.new(),
      ds_radii_by_length: %{},
      ds_radius_classes: MapSet.new(),
      ds_spacing_by_length: %{},
      ds_spacing_tokens: MapSet.new(),
      ds_font_classes: MapSet.new(),
      ds_shadow_classes: MapSet.new(),
      radii_by_length: @tailwind_radii_by_length,
      spacing_by_length: @tailwind_spacing_by_length
    }
  end

  defp merge_design_tokens_palette(index, palette) do
    index =
      palette
      |> Map.get(:colors, [])
      |> Enum.reduce(index, fn
        %{source: :design_system, token: token, preview_color: color}, acc
        when is_binary(token) and is_binary(color) ->
          register_ds_color(acc, token, color)

        _other, acc ->
          acc
      end)

    index =
      palette
      |> Map.get(:radii, [])
      |> Enum.reduce(index, fn
        %{source: :design_system, class: "rounded-" <> suffix = cls, label: label}, acc ->
          acc = %{acc | ds_radius_classes: MapSet.put(acc.ds_radius_classes, cls)}

          case normalize_length(label) do
            nil -> acc
            len -> %{acc | ds_radii_by_length: Map.put_new(acc.ds_radii_by_length, len, suffix)}
          end

        _other, acc ->
          acc
      end)

    index =
      palette
      |> Map.get(:fonts, [])
      |> Enum.reduce(index, fn
        %{source: source, class: cls}, acc
        when source in [:design_system, :brand_font] and is_binary(cls) ->
          %{acc | ds_font_classes: MapSet.put(acc.ds_font_classes, cls)}

        _other, acc ->
          acc
      end)

    index =
      palette
      |> Map.get(:spacing, [])
      |> Enum.reduce(index, fn
        %{step: step, label: label}, acc when is_binary(step) and is_binary(label) ->
          if not standard_spacing_step?(step) do
            acc = %{acc | ds_spacing_tokens: MapSet.put(acc.ds_spacing_tokens, step)}

            case normalize_length(label) do
              nil ->
                acc

              len ->
                %{acc | ds_spacing_by_length: Map.put_new(acc.ds_spacing_by_length, len, step)}
            end
          else
            acc
          end

        _other, acc ->
          acc
      end)

    palette
    |> Map.get(:shadows, [])
    |> Enum.reduce(index, fn
      %{source: :design_system, class: cls}, acc when is_binary(cls) ->
        %{acc | ds_shadow_classes: MapSet.put(acc.ds_shadow_classes, cls)}

      _other, acc ->
        acc
    end)
  end

  defp merge_theme_bundle(index, bundle) do
    light = Map.get(bundle, :light) || Map.get(bundle, :light_tokens) || %{}
    dark = Map.get(bundle, :dark) || Map.get(bundle, :dark_tokens) || %{}
    dark = if is_map(dark), do: dark, else: %{}

    light_index = merge_css_token_map(index, light)
    dark_index = merge_css_token_map(index, Map.merge(light, dark))
    combined = merge_css_token_map(light_index, dark)

    %{
      combined
      | ds_colors_by_hex: light_index.ds_colors_by_hex,
        ds_dark_colors_by_hex: dark_index.ds_colors_by_hex
    }
  end

  defp merge_css_token_map(index, map) when is_map(map) do
    # Sort deterministically so tie-breaking on duplicate hex values is stable.
    map
    |> Enum.sort_by(fn {k, _v} -> to_string(k) end)
    |> Enum.reduce(index, fn {raw_prop, raw_val}, acc ->
      prop = if is_binary(raw_prop), do: String.trim(raw_prop), else: ""
      val = if is_binary(raw_val), do: String.trim(raw_val), else: ""
      register_css_property(acc, prop, val)
    end)
  end

  defp merge_css_token_map(index, _other), do: index

  defp register_css_property(index, "--color-" <> suffix, val) do
    token = String.downcase(suffix)

    if Regex.match?(@token_suffix_regex, token) do
      register_ds_color(index, token, val)
    else
      index
    end
  end

  defp register_css_property(index, "--radius-" <> suffix, val) do
    token = String.downcase(suffix)

    if Regex.match?(@token_suffix_regex, token) do
      index = %{
        index
        | ds_radius_classes: MapSet.put(index.ds_radius_classes, "rounded-" <> token)
      }

      case normalize_length(val) do
        nil -> index
        len -> %{index | ds_radii_by_length: Map.put_new(index.ds_radii_by_length, len, token)}
      end
    else
      index
    end
  end

  defp register_css_property(index, "--spacing-" <> suffix, val) do
    token = String.downcase(suffix)

    if Regex.match?(@token_suffix_regex, token) do
      index = %{index | ds_spacing_tokens: MapSet.put(index.ds_spacing_tokens, token)}

      case normalize_length(val) do
        nil ->
          index

        len ->
          %{index | ds_spacing_by_length: Map.put_new(index.ds_spacing_by_length, len, token)}
      end
    else
      index
    end
  end

  defp register_css_property(index, "--font-" <> suffix, _val) do
    token = String.downcase(suffix)

    if Regex.match?(@token_suffix_regex, token) do
      %{index | ds_font_classes: MapSet.put(index.ds_font_classes, "font-" <> token)}
    else
      index
    end
  end

  defp register_css_property(index, "--shadow-" <> suffix, _val) do
    token = String.downcase(suffix)

    if Regex.match?(@token_suffix_regex, token) do
      %{index | ds_shadow_classes: MapSet.put(index.ds_shadow_classes, "shadow-" <> token)}
    else
      index
    end
  end

  defp register_css_property(index, _prop, _val), do: index

  defp register_ds_color(index, token, raw_color) do
    index = %{index | ds_color_tokens: MapSet.put(index.ds_color_tokens, token)}

    case canonical_hex(raw_color) do
      nil ->
        index

      hex ->
        %{index | ds_colors_by_hex: Map.put_new(index.ds_colors_by_hex, hex, token)}
    end
  end

  defp finalize_index(index) do
    %{
      index
      | radii_by_length: Map.merge(@tailwind_radii_by_length, index.ds_radii_by_length),
        spacing_by_length: Map.merge(@tailwind_spacing_by_length, index.ds_spacing_by_length)
    }
  end

  defp standard_spacing_step?(step) do
    step in ~w(0 px 0.5 1 1.5 2 2.5 3 3.5 4 5 6 7 8 9 10 11 12 14 16 20 24 28 32)
  end

  # ---------------------------------------------------------------------------
  # Audit pass
  # ---------------------------------------------------------------------------

  defp run_audit(doc, index) do
    ordered_nodes =
      doc.nodes
      |> Map.values()
      |> Enum.sort_by(& &1.open_start)

    acc = %{
      inline_count: 0,
      inline_snappable: 0,
      inline_samples: [],
      bespoke_count: 0,
      bespoke_samples: [],
      arbitrary_count: 0,
      arbitrary_snappable: 0,
      arbitrary_samples: [],
      off_palette_count: 0,
      off_palette_snappable: 0,
      off_palette_samples: [],
      tokens_used: MapSet.new()
    }

    acc =
      Enum.reduce(ordered_nodes, acc, fn node, state ->
        state
        |> audit_style_tag(doc, node)
        |> audit_inline_style(node, index)
        |> audit_classes(node, index)
      end)

    issues =
      []
      |> maybe_add_issue(
        :bespoke_style_block,
        acc.bespoke_count,
        0,
        Enum.reverse(acc.bespoke_samples)
      )
      |> maybe_add_issue(
        :inline_style,
        acc.inline_count,
        acc.inline_snappable,
        Enum.reverse(acc.inline_samples)
      )
      |> maybe_add_issue(
        :arbitrary_value,
        acc.arbitrary_count,
        acc.arbitrary_snappable,
        Enum.reverse(acc.arbitrary_samples)
      )
      |> maybe_add_issue(
        :off_palette_color,
        acc.off_palette_count,
        acc.off_palette_snappable,
        Enum.reverse(acc.off_palette_samples)
      )
      |> Enum.reverse()

    drift_count = Enum.reduce(issues, 0, fn i, sum -> sum + i.count end)
    snappable_count = Enum.reduce(issues, 0, fn i, sum -> sum + i.snappable_count end)

    tokens_used =
      acc.tokens_used
      |> MapSet.to_list()
      |> Enum.sort()
      |> Enum.take(@max_theme_tokens)

    %{
      status: if(drift_count == 0, do: :clean, else: :drift),
      drift_count: drift_count,
      snappable_count: snappable_count,
      theme_tokens_used: tokens_used,
      issues: issues
    }
  end

  defp audit_style_tag(state, doc, %{tag: "style"} = node) do
    if tailwind_or_managed_style?(node) do
      state
    else
      css = HtmlScanner.inner_html(doc, node)
      selectors = extract_bespoke_selectors(css)

      case selectors do
        [] ->
          state

        list ->
          samples = add_samples(state.bespoke_samples, list)
          %{state | bespoke_count: state.bespoke_count + length(list), bespoke_samples: samples}
      end
    end
  end

  defp audit_style_tag(state, _doc, _node), do: state

  defp tailwind_or_managed_style?(node) do
    type_val =
      case Map.get(node.attr_map, "type") do
        %{value: v} when is_binary(v) -> v |> String.trim() |> String.downcase()
        _other -> nil
      end

    id_val = node.dom_id || ""
    preview_managed? = Map.has_key?(node.attr_map, "data-pg-preview-mode")

    type_val == "text/tailwindcss" or id_val == "pg-theme-override-css" or
      String.starts_with?(id_val, "pg-font-brand-") or
      preview_managed?
  end

  defp audit_inline_style(state, node, index) do
    case Map.get(node.attr_map, "style") do
      %{value: val} when is_binary(val) ->
        trimmed = String.trim(val)

        if trimmed == "" do
          state
        else
          decls = inline_plan(trimmed, node.classes, index)

          case decls do
            [] ->
              %{
                state
                | inline_count: state.inline_count + 1,
                  inline_samples: add_samples(state.inline_samples, [truncate_sample(trimmed)])
              }

            list ->
              Enum.reduce(list, state, fn {raw, mapping}, acc ->
                snappable? = match?({:ok, _classes}, mapping)

                %{
                  acc
                  | inline_count: acc.inline_count + 1,
                    inline_snappable: acc.inline_snappable + if(snappable?, do: 1, else: 0),
                    inline_samples: add_samples(acc.inline_samples, [truncate_sample(raw)])
                }
              end)
          end
        end

      _none ->
        state
    end
  end

  defp audit_classes(state, %{classes: []}, _index), do: state

  defp audit_classes(state, %{classes: classes}, index) do
    Enum.reduce(classes, state, fn token, acc ->
      {variants, utility} = split_variants(token)

      acc =
        case detect_theme_token_used(utility, index) do
          nil -> acc
          used -> %{acc | tokens_used: MapSet.put(acc.tokens_used, used)}
        end

      cond do
        arbitrary_utility?(utility) ->
          snappable? = match?({:ok, _replacement}, snap_arbitrary_class(variants, utility, index))

          %{
            acc
            | arbitrary_count: acc.arbitrary_count + 1,
              arbitrary_snappable: acc.arbitrary_snappable + if(snappable?, do: 1, else: 0),
              arbitrary_samples: add_samples(acc.arbitrary_samples, [token])
          }

        MapSet.size(index.ds_color_tokens) > 0 ->
          case snap_off_palette_color(variants, utility, index) do
            {:ok, _replacement} ->
              %{
                acc
                | off_palette_count: acc.off_palette_count + 1,
                  off_palette_snappable: acc.off_palette_snappable + 1,
                  off_palette_samples: add_samples(acc.off_palette_samples, [token])
              }

            :nomatch ->
              acc
          end

        true ->
          acc
      end
    end)
  end

  defp maybe_add_issue(issues, _kind, 0, _snappable, _samples), do: issues

  defp maybe_add_issue(issues, kind, count, snappable, samples) do
    issue = %{
      kind: kind,
      count: count,
      snappable_count: snappable,
      samples: samples,
      summary: issue_summary(kind, count, snappable)
    }

    [issue | issues]
  end

  defp issue_summary(:inline_style, 1, snappable) when snappable > 0,
    do: "1 inline style (snappable to Tailwind)"

  defp issue_summary(:inline_style, 1, _), do: "1 inline style"

  defp issue_summary(:inline_style, count, snappable) when snappable > 0,
    do: "#{count} inline styles (#{snappable} snappable)"

  defp issue_summary(:inline_style, count, _), do: "#{count} inline styles"

  defp issue_summary(:bespoke_style_block, 1, _), do: "1 bespoke CSS rule in <style>"
  defp issue_summary(:bespoke_style_block, count, _), do: "#{count} bespoke CSS rules in <style>"

  defp issue_summary(:arbitrary_value, 1, snappable) when snappable > 0,
    do: "1 arbitrary value (snappable to @theme)"

  defp issue_summary(:arbitrary_value, 1, _), do: "1 arbitrary value"

  defp issue_summary(:arbitrary_value, count, snappable) when snappable > 0,
    do: "#{count} arbitrary values (#{snappable} snappable)"

  defp issue_summary(:arbitrary_value, count, _), do: "#{count} arbitrary values"

  defp issue_summary(:off_palette_color, 1, _),
    do: "1 raw Tailwind color matching a Design System token"

  defp issue_summary(:off_palette_color, count, _),
    do: "#{count} raw Tailwind colors matching Design System tokens"

  defp issue_prompt_label(:bespoke_style_block), do: "Bespoke <style> selectors"
  defp issue_prompt_label(:inline_style), do: "Inline style=\"\" declarations"
  defp issue_prompt_label(:arbitrary_value), do: "Arbitrary [...] Tailwind values"
  defp issue_prompt_label(:off_palette_color), do: "Raw Tailwind colors with DS token matches"

  defp add_samples(existing, _new) when length(existing) >= @max_samples, do: existing

  defp add_samples(existing, new_items) do
    Enum.reduce_while(new_items, existing, fn item, acc ->
      cond do
        length(acc) >= @max_samples -> {:halt, acc}
        item in acc -> {:cont, acc}
        true -> {:cont, [item | acc]}
      end
    end)
  end

  defp truncate_sample(str) do
    if String.length(str) > 64 do
      String.slice(str, 0, 61) <> "..."
    else
      str
    end
  end

  defp empty_audit do
    %{
      status: :clean,
      drift_count: 0,
      snappable_count: 0,
      theme_tokens_used: [],
      issues: []
    }
  end

  # ---------------------------------------------------------------------------
  # Source-preserving byte-span snapping
  # ---------------------------------------------------------------------------

  defp collect_snap_edits(doc, index) do
    ordered_nodes =
      doc.nodes
      |> Map.values()
      |> Enum.sort_by(& &1.open_start)

    {edits_rev, changes_rev} =
      Enum.reduce(ordered_nodes, {[], []}, fn node, {edits_acc, changes_acc} ->
        {node_edits, node_changes} = snap_node(doc.html, node, index)
        {Enum.reverse(node_edits, edits_acc), Enum.reverse(node_changes, changes_acc)}
      end)

    {Enum.reverse(edits_rev), Enum.reverse(changes_rev)}
  end

  defp snap_node(html, node, index) do
    {snapped_classes, class_changes, class_changed?} = snap_node_classes(node.classes, index)

    {promoted_classes, remaining_style_decls, style_changes, style_attr, style_changed?} =
      snap_node_inline_style(node, index)

    if not class_changed? and not style_changed? do
      {[], []}
    else
      merged_classes = merge_unique_classes(snapped_classes, promoted_classes)
      merged_class_str = Enum.join(merged_classes, " ")
      all_changes = class_changes ++ style_changes

      edits =
        build_node_edits(
          html,
          node.class_attr,
          style_attr,
          merged_class_str,
          remaining_style_decls,
          class_changed?,
          style_changed?
        )

      {edits, all_changes}
    end
  end

  defp snap_node_classes([], _index), do: {[], [], false}

  defp snap_node_classes(classes, index) do
    {rev_classes, rev_changes, changed?} =
      Enum.reduce(classes, {[], [], false}, fn token, {cls_acc, chg_acc, chg?} ->
        {variants, utility} = split_variants(token)

        cond do
          arbitrary_utility?(utility) ->
            case snap_arbitrary_class(variants, utility, index) do
              {:ok, replacement} when replacement != token ->
                change = %{from: token, to: replacement, kind: :arbitrary_value}
                {[replacement | cls_acc], [change | chg_acc], true}

              _unmatched ->
                {[token | cls_acc], chg_acc, chg?}
            end

          MapSet.size(index.ds_color_tokens) > 0 ->
            case snap_off_palette_color(variants, utility, index) do
              {:ok, replacement} when replacement != token ->
                change = %{from: token, to: replacement, kind: :off_palette_color}
                {[replacement | cls_acc], [change | chg_acc], true}

              _unmatched ->
                {[token | cls_acc], chg_acc, chg?}
            end

          true ->
            {[token | cls_acc], chg_acc, chg?}
        end
      end)

    {Enum.reverse(rev_classes), Enum.reverse(rev_changes), changed?}
  end

  defp snap_node_inline_style(node, index) do
    case Map.get(node.attr_map, "style") do
      %{value: val} = style_attr when is_binary(val) ->
        trimmed = String.trim(val)

        if trimmed == "" do
          {[], [], [], style_attr, false}
        else
          decls = inline_plan(trimmed, node.classes, index)

          {promoted_rev, kept_rev, changes_rev, changed?} =
            Enum.reduce(decls, {[], [], [], false}, fn {raw, mapping},
                                                       {p_acc, k_acc, c_acc, chg?} ->
              case mapping do
                {:ok, tw_classes} ->
                  change = %{from: raw, to: Enum.join(tw_classes, " "), kind: :inline_style}
                  {Enum.reverse(tw_classes, p_acc), k_acc, [change | c_acc], true}

                :nomatch ->
                  {p_acc, [raw | k_acc], c_acc, chg?}
              end
            end)

          {Enum.reverse(promoted_rev), Enum.reverse(kept_rev), Enum.reverse(changes_rev),
           style_attr, changed?}
        end

      _none ->
        {[], [], [], nil, false}
    end
  end

  defp build_node_edits(
         html,
         class_attr,
         style_attr,
         merged_class_str,
         remaining_style_decls,
         class_changed?,
         style_changed?
       ) do
    cond do
      # Case 1: Only existing `class` changed (no style changes).
      class_changed? and not style_changed? ->
        [class_attr_edit(class_attr, merged_class_str)]

      # Case 2: Style changed, and element already has a `class` attribute.
      style_changed? and not is_nil(class_attr) ->
        class_edit = class_attr_edit(class_attr, merged_class_str)
        style_edit = style_attr_edit(html, style_attr, remaining_style_decls, class_attr)
        Enum.sort_by([class_edit, style_edit], &elem(&1, 0))

      # Case 3: Style changed, and element has NO `class` attribute yet.
      style_changed? and is_nil(class_attr) ->
        replacement =
          case remaining_style_decls do
            [] ->
              ~s(class="#{merged_class_str}")

            kept ->
              quote = style_attr.quote || "\""
              ~s(class="#{merged_class_str}" style=#{quote}#{Enum.join(kept, "; ")}#{quote})
          end

        [{style_attr.attr_start, style_attr.attr_end, replacement}]

      true ->
        []
    end
  end

  defp class_attr_edit(%{quote: nil, attr_start: s, attr_end: e}, merged_str) do
    {s, e, ~s(class="#{merged_str}")}
  end

  defp class_attr_edit(%{value_start: s, value_end: e}, merged_str)
       when is_integer(s) and is_integer(e) do
    {s, e, merged_str}
  end

  defp style_attr_edit(html, style_attr, [], class_attr) do
    # Remove the empty style attribute cleanly, consuming one preceding space/tab
    # as long as it does not overlap `class_attr`.
    start_pos =
      if style_attr.attr_start > 0 and
           binary_part(html, style_attr.attr_start - 1, 1) in [" ", "\t"] and
           (is_nil(class_attr) or class_attr.attr_end <= style_attr.attr_start - 1) do
        style_attr.attr_start - 1
      else
        style_attr.attr_start
      end

    {start_pos, style_attr.attr_end, ""}
  end

  defp style_attr_edit(_html, %{quote: nil, attr_start: s, attr_end: e}, kept, _class_attr) do
    {s, e, ~s(style="#{Enum.join(kept, "; ")}")}
  end

  defp style_attr_edit(_html, %{value_start: s, value_end: e}, kept, _class_attr) do
    {s, e, Enum.join(kept, "; ")}
  end

  defp apply_edits(html, edits) do
    sorted = Enum.sort_by(edits, &elem(&1, 0))

    {chunks_rev, cursor} =
      Enum.reduce(sorted, {[], 0}, fn {start_pos, end_pos, replacement}, {acc, pos} ->
        if start_pos < pos do
          # Defensive guard against overlapping edits
          {acc, pos}
        else
          prefix = binary_part(html, pos, start_pos - pos)
          {[replacement, prefix | acc], end_pos}
        end
      end)

    tail = binary_part(html, cursor, byte_size(html) - cursor)
    IO.iodata_to_binary(Enum.reverse([tail | chunks_rev]))
  end

  defp merge_unique_classes(base, promoted) do
    {rev, _seen} =
      Enum.reduce(base ++ promoted, {[], MapSet.new()}, fn cls, {acc, seen} ->
        if MapSet.member?(seen, cls) do
          {acc, seen}
        else
          {[cls | acc], MapSet.put(seen, cls)}
        end
      end)

    Enum.reverse(rev)
  end

  # ---------------------------------------------------------------------------
  # Utility & inline declaration mappers
  # ---------------------------------------------------------------------------

  defp snap_arbitrary_class(variants, utility, index) do
    case Regex.run(@arbitrary_utility_regex, utility) do
      [_, prefix, raw_val] ->
        snap_arbitrary_parts(variants, prefix, raw_val, "", index)

      [_, prefix, raw_val, ""] ->
        snap_arbitrary_parts(variants, prefix, raw_val, "", index)

      [_, prefix, raw_val, opacity] ->
        snap_arbitrary_parts(variants, prefix, raw_val, "/" <> opacity, index)

      _other ->
        :nomatch
    end
  end

  defp snap_arbitrary_parts(variants, prefix, raw_val, opacity_suffix, index) do
    val = raw_val |> String.replace("_", " ") |> String.trim()

    cond do
      # 1. Color utilities (e.g. bg-[#1c1a17], hover:text-[rgb(255,255,255)]/80)
      MapSet.member?(@color_prefix_set, prefix) and not length_like?(val) ->
        case lookup_color_token(val, colors_for_variants(index, variants), false) do
          {:ok, token} -> {:ok, "#{variants}#{prefix}-#{token}#{opacity_suffix}"}
          :nomatch -> :nomatch
        end

      # 2. Font size (`text-[14px]`, `text-[1rem]`)
      prefix == "text" and opacity_suffix == "" ->
        case Map.get(@tailwind_font_sizes_by_length, normalize_length(val)) do
          nil -> :nomatch
          size_cls -> {:ok, "#{variants}#{size_cls}"}
        end

      # 3. Border radius (`rounded-[12px]`, `rounded-t-[8px]`)
      MapSet.member?(@radius_prefix_set, prefix) and opacity_suffix == "" ->
        case Map.get(index.radii_by_length, normalize_length(val)) do
          nil -> :nomatch
          rad_suffix -> {:ok, "#{variants}#{prefix}-#{rad_suffix}"}
        end

      # 4. Spacing scale (`p-[16px]`, `gap-[8px]`, `mt-[1.5rem]`, `-mt-[8px]`)
      MapSet.member?(@spacing_prefix_set, prefix) and opacity_suffix == "" ->
        case Map.get(index.spacing_by_length, normalize_length(val)) do
          nil -> :nomatch
          step -> {:ok, "#{variants}#{prefix}-#{step}"}
        end

      true ->
        :nomatch
    end
  end

  defp snap_off_palette_color(variants, utility, index) do
    case Regex.run(@color_utility_regex, utility) do
      [_, prefix, color_name] ->
        match_off_palette_color(variants, prefix, color_name, "", index)

      [_, prefix, color_name, ""] ->
        match_off_palette_color(variants, prefix, color_name, "", index)

      [_, prefix, color_name, opacity] ->
        match_off_palette_color(variants, prefix, color_name, "/" <> opacity, index)

      _other ->
        :nomatch
    end
  end

  defp match_off_palette_color(variants, prefix, color_name, opacity_suffix, index) do
    with hex when is_binary(hex) <- Map.get(@tailwind_v4_token_to_hex, color_name),
         ds_token when is_binary(ds_token) <- Map.get(colors_for_variants(index, variants), hex),
         true <- ds_token != color_name do
      {:ok, "#{variants}#{prefix}-#{ds_token}#{opacity_suffix}"}
    else
      _other -> :nomatch
    end
  end

  defp map_inline_declaration(prop, raw_val, index) do
    val = String.trim(raw_val)

    if String.contains?(String.downcase(val), "!important") do
      :nomatch
    else
      do_map_inline_declaration(prop, val, index)
    end
  end

  defp do_map_inline_declaration("color", val, index) do
    case lookup_color_token(val, index.ds_colors_by_hex, true) do
      {:ok, token} -> {:ok, ["text-" <> token]}
      :nomatch -> :nomatch
    end
  end

  defp do_map_inline_declaration("background-color", val, index) do
    case lookup_color_token(val, index.ds_colors_by_hex, true) do
      {:ok, token} -> {:ok, ["bg-" <> token]}
      :nomatch -> :nomatch
    end
  end

  defp do_map_inline_declaration("background", val, index) do
    # Only snap `background` when it is strictly a single pure color value.
    case lookup_color_token(val, index.ds_colors_by_hex, true) do
      {:ok, token} -> {:ok, ["bg-" <> token]}
      :nomatch -> :nomatch
    end
  end

  defp do_map_inline_declaration("border-color", val, index) do
    case lookup_color_token(val, index.ds_colors_by_hex, true) do
      {:ok, token} -> {:ok, ["border-" <> token]}
      :nomatch -> :nomatch
    end
  end

  defp do_map_inline_declaration("padding", val, index),
    do: map_box_shorthand("p", val, index, false)

  defp do_map_inline_declaration("padding-top", val, index),
    do: map_single_spacing("pt", val, index, false)

  defp do_map_inline_declaration("padding-right", val, index),
    do: map_single_spacing("pr", val, index, false)

  defp do_map_inline_declaration("padding-bottom", val, index),
    do: map_single_spacing("pb", val, index, false)

  defp do_map_inline_declaration("padding-left", val, index),
    do: map_single_spacing("pl", val, index, false)

  defp do_map_inline_declaration("margin", val, index),
    do: map_box_shorthand("m", val, index, true)

  defp do_map_inline_declaration("margin-top", val, index),
    do: map_single_spacing("mt", val, index, true)

  defp do_map_inline_declaration("margin-right", val, index),
    do: map_single_spacing("mr", val, index, true)

  defp do_map_inline_declaration("margin-bottom", val, index),
    do: map_single_spacing("mb", val, index, true)

  defp do_map_inline_declaration("margin-left", val, index),
    do: map_single_spacing("ml", val, index, true)

  defp do_map_inline_declaration("gap", val, index),
    do: map_single_spacing("gap", val, index, false)

  defp do_map_inline_declaration("row-gap", val, index),
    do: map_single_spacing("gap-y", val, index, false)

  defp do_map_inline_declaration("column-gap", val, index),
    do: map_single_spacing("gap-x", val, index, false)

  defp do_map_inline_declaration("border-radius", val, index) do
    case Map.get(index.radii_by_length, normalize_length(val)) do
      nil -> :nomatch
      suffix -> {:ok, ["rounded-" <> suffix]}
    end
  end

  defp do_map_inline_declaration("font-size", val, _index) do
    case Map.get(@tailwind_font_sizes_by_length, normalize_length(val)) do
      nil -> :nomatch
      cls -> {:ok, [cls]}
    end
  end

  defp do_map_inline_declaration("font-weight", val, _index) do
    case Map.get(@font_weights, String.downcase(val)) do
      nil -> :nomatch
      cls -> {:ok, [cls]}
    end
  end

  defp do_map_inline_declaration("opacity", val, _index) do
    case Map.get(@opacities, val) do
      nil -> :nomatch
      cls -> {:ok, [cls]}
    end
  end

  defp do_map_inline_declaration("text-align", val, _index) do
    case Map.get(@text_aligns, String.downcase(val)) do
      nil -> :nomatch
      cls -> {:ok, [cls]}
    end
  end

  defp do_map_inline_declaration("display", val, _index) do
    case Map.get(@displays, String.downcase(val)) do
      nil -> :nomatch
      cls -> {:ok, [cls]}
    end
  end

  defp do_map_inline_declaration(_prop, _val, _index), do: :nomatch

  defp map_single_spacing(prefix, val, index, allow_auto?) do
    case spacing_step(val, index, allow_auto?) do
      {:ok, step} -> {:ok, ["#{prefix}-#{step}"]}
      :nomatch -> :nomatch
    end
  end

  defp map_box_shorthand(base, val, index, allow_auto?) do
    parts = String.split(val, ~r/\s+/, trim: true)

    case parts do
      [one] ->
        case spacing_step(one, index, allow_auto?) do
          {:ok, s} -> {:ok, ["#{base}-#{s}"]}
          :nomatch -> :nomatch
        end

      [vert, horiz] ->
        with {:ok, sv} <- spacing_step(vert, index, allow_auto?),
             {:ok, sh} <- spacing_step(horiz, index, allow_auto?) do
          if sv == sh do
            {:ok, ["#{base}-#{sv}"]}
          else
            {:ok, ["#{base}y-#{sv}", "#{base}x-#{sh}"]}
          end
        else
          _ -> :nomatch
        end

      [top, right, bottom, left] ->
        with {:ok, st} <- spacing_step(top, index, allow_auto?),
             {:ok, sr} <- spacing_step(right, index, allow_auto?),
             {:ok, sb} <- spacing_step(bottom, index, allow_auto?),
             {:ok, sl} <- spacing_step(left, index, allow_auto?) do
          cond do
            st == sr and sr == sb and sb == sl ->
              {:ok, ["#{base}-#{st}"]}

            st == sb and sr == sl ->
              {:ok, ["#{base}y-#{st}", "#{base}x-#{sr}"]}

            true ->
              {:ok, ["#{base}t-#{st}", "#{base}r-#{sr}", "#{base}b-#{sb}", "#{base}l-#{sl}"]}
          end
        else
          _ -> :nomatch
        end

      _other ->
        :nomatch
    end
  end

  defp spacing_step(val, index, allow_auto?) do
    down = String.downcase(String.trim(val))

    cond do
      allow_auto? and down == "auto" ->
        {:ok, "auto"}

      true ->
        case Map.get(index.spacing_by_length, normalize_length(down)) do
          nil -> :nomatch
          step -> {:ok, step}
        end
    end
  end

  # ---------------------------------------------------------------------------
  # Color, length, variant & CSS helpers
  # ---------------------------------------------------------------------------

  defp colors_for_variants(%{ds_dark_colors_by_hex: nil} = index, _variants),
    do: index.ds_colors_by_hex

  defp colors_for_variants(index, variants) do
    if dark_variant?(variants), do: index.ds_dark_colors_by_hex, else: index.ds_colors_by_hex
  end

  defp dark_variant?(""), do: false

  defp dark_variant?(variants) do
    case variants |> String.trim_trailing(":") |> split_variants() do
      {_prefix, "dark"} -> true
      {prefix, _variant} -> dark_variant?(prefix)
    end
  end

  defp lookup_color_token(raw_val, colors_by_hex, allow_named_css?) do
    down = String.downcase(String.trim(raw_val))

    cond do
      down == "transparent" ->
        {:ok, "transparent"}

      allow_named_css? and down == "white" ->
        {:ok, Map.get(colors_by_hex, "#ffffff", "white")}

      allow_named_css? and down == "black" ->
        {:ok, Map.get(colors_by_hex, "#000000", "black")}

      true ->
        case canonical_hex(down) do
          nil ->
            :nomatch

          hex ->
            case Map.get(colors_by_hex, hex, Map.get(@tailwind_v4_hex_to_token, hex)) do
              nil -> :nomatch
              token -> {:ok, token}
            end
        end
    end
  end

  defp canonical_hex(raw) when is_binary(raw) do
    trimmed = String.trim(raw)

    cond do
      match = Regex.run(@hex6_regex, trimmed) ->
        "#" <> String.downcase(Enum.at(match, 1))

      match = Regex.run(@hex3_regex, trimmed) ->
        [_, r, g, b] = match
        "#" <> String.downcase("#{r}#{r}#{g}#{g}#{b}#{b}")

      match = Regex.run(@rgb_regex, trimmed) ->
        [_, r_s, g_s, b_s] = match
        r = String.to_integer(r_s)
        g = String.to_integer(g_s)
        b = String.to_integer(b_s)

        if r <= 255 and g <= 255 and b <= 255 do
          "#" <> Base.encode16(<<r, g, b>>, case: :lower)
        else
          nil
        end

      true ->
        nil
    end
  end

  defp canonical_hex(_other), do: nil

  defp normalize_length(raw) when is_binary(raw) do
    trimmed = raw |> String.trim() |> String.downcase()

    cond do
      trimmed in ["0", "0px", "0rem", "0em"] -> "0px"
      Regex.match?(~r/\A[0-9]+(?:\.[0-9]+)?(?:px|rem|%)\z/, trimmed) -> trimmed
      true -> nil
    end
  end

  defp normalize_length(_other), do: nil

  defp length_like?(val) do
    Regex.match?(~r/\A-?[0-9]+(?:\.[0-9]+)?(?:px|rem|em|%|vw|vh|ch|ex)\z/i, val)
  end

  # Splits `"hover:dark:bg-[#fff]/80"` into `{"hover:dark:", "bg-[#fff]/80"}`,
  # ignoring `:` inside `[...]` so arbitrary variants like `data-[state=open]:bg-surface`
  # stay in the variant prefix.
  defp split_variants(token) when is_binary(token) do
    case last_top_level_colon(token, 0, 0, nil) do
      nil ->
        {"", token}

      idx ->
        {binary_part(token, 0, idx + 1), binary_part(token, idx + 1, byte_size(token) - idx - 1)}
    end
  end

  defp last_top_level_colon(<<>>, _pos, _depth, last), do: last

  defp last_top_level_colon(<<"[", rest::binary>>, pos, depth, last) do
    last_top_level_colon(rest, pos + 1, depth + 1, last)
  end

  defp last_top_level_colon(<<"]", rest::binary>>, pos, depth, last) do
    last_top_level_colon(rest, pos + 1, max(0, depth - 1), last)
  end

  defp last_top_level_colon(<<":", rest::binary>>, pos, 0, _last) do
    last_top_level_colon(rest, pos + 1, 0, pos)
  end

  defp last_top_level_colon(<<_byte, rest::binary>>, pos, depth, last) do
    last_top_level_colon(rest, pos + 1, depth, last)
  end

  defp arbitrary_utility?(utility) do
    String.contains?(utility, "[") and String.contains?(utility, "]")
  end

  defp detect_theme_token_used(utility, index) do
    base =
      case String.split(utility, "/", parts: 2) do
        [head, _opacity] -> head
        [head] -> head
      end

    cond do
      String.starts_with?(base, "font-brand-") ->
        base

      MapSet.member?(index.ds_radius_classes, base) ->
        base

      MapSet.member?(index.ds_font_classes, base) ->
        base

      MapSet.member?(index.ds_shadow_classes, base) ->
        base

      true ->
        detect_prefixed_ds_token(base, index)
    end
  end

  defp detect_prefixed_ds_token(base, index) do
    case String.split(base, "-", parts: 2) do
      [prefix, token] when prefix in @color_prefixes ->
        if MapSet.member?(index.ds_color_tokens, token), do: base, else: nil

      [prefix, token] ->
        if MapSet.member?(@spacing_prefix_set, prefix) and
             MapSet.member?(index.ds_spacing_tokens, token) do
          base
        else
          nil
        end

      _other ->
        nil
    end
  end

  # Audit and Snap must agree on which declarations can leave the inline
  # cascade. Keep ambiguous shorthands, competing utilities and duplicate
  # declarations inline. Never reserialize an unmapped property or value.
  defp inline_plan(style, classes, index) do
    if String.contains?(style, ["/*", "\\", "&", "{", "}"]) do
      # CSS escapes, comments, blocks and HTML entities can hide delimiters.
      [{style, :nomatch}]
    else
      declarations =
        style
        |> split_declarations(0, nil, <<>>, [])
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == ""))
        |> Enum.map(fn raw ->
          case String.split(raw, ":", parts: 2) do
            [key, value] -> {raw, String.downcase(String.trim(key)), value}
            _ -> {raw, "", ""}
          end
        end)

      counts = Enum.frequencies_by(declarations, fn {_, prop, _} -> property_family(prop) end)
      utilities = Enum.group_by(classes, &utility_family/1)

      Enum.map(declarations, fn {raw, prop, value} ->
        family = property_family(prop)

        with 1 <- counts[family],
             false <- Map.has_key?(counts, "all") or Map.has_key?(utilities, "all"),
             false <-
               family in ["font-size", "font-weight"] and
                 (Map.has_key?(counts, "font") or Map.has_key?(utilities, "font")),
             {:ok, tokens} <- map_inline_declaration(prop, value, index),
             [] <- Map.get(utilities, family, []) -- tokens do
          {raw, {:ok, tokens}}
        else
          _ -> {raw, :nomatch}
        end
      end)
    end
  end

  defp property_family("padding" <> _), do: "padding"
  defp property_family("margin" <> _), do: "margin"
  defp property_family("background" <> _), do: "background"

  defp property_family("border" <> suffix) do
    if String.ends_with?(suffix, "-radius"), do: "border-radius", else: "border"
  end

  defp property_family(prop) when prop in ["column-gap", "row-gap"], do: "gap"
  defp property_family(prop), do: prop

  defp utility_family(token) do
    {_, base} = split_variants(token)
    base = String.trim(base, "!")

    cond do
      Regex.match?(~r/\Ap[xytrblse]?-/, base) ->
        "padding"

      Regex.match?(~r/\A-?m[xytrblse]?-/, base) ->
        "margin"

      String.starts_with?(base, "gap-") ->
        "gap"

      String.starts_with?(base, "bg-") ->
        "background"

      String.starts_with?(base, "rounded") ->
        "border-radius"

      String.starts_with?(base, "border") ->
        "border"

      String.starts_with?(base, "[") ->
        base
        |> String.trim_leading("[")
        |> String.split(":", parts: 2)
        |> hd()
        |> property_family()

      true ->
        case VisualPatch.classify_class(base) do
          {_, :text_color} -> "color"
          {_, :text_align} -> "text-align"
          {_, :font_size} -> "font-size"
          {_, :font_weight} -> "font-weight"
          {_, :display} -> "display"
          {_, :opacity} -> "opacity"
          _ -> nil
        end
    end
  end

  defp split_declarations(<<>>, _paren, _quote, current, acc) do
    Enum.reverse([current | acc])
  end

  defp split_declarations(<<";", rest::binary>>, 0, nil, current, acc) do
    split_declarations(rest, 0, nil, <<>>, [current | acc])
  end

  defp split_declarations(<<q, rest::binary>>, paren, nil, current, acc) when q in [?", ?'] do
    split_declarations(rest, paren, q, <<current::binary, q>>, acc)
  end

  defp split_declarations(<<q, rest::binary>>, paren, q, current, acc) do
    split_declarations(rest, paren, nil, <<current::binary, q>>, acc)
  end

  defp split_declarations(<<"(", rest::binary>>, paren, nil, current, acc) do
    split_declarations(rest, paren + 1, nil, <<current::binary, ?(>>, acc)
  end

  defp split_declarations(<<")", rest::binary>>, paren, nil, current, acc) do
    split_declarations(rest, max(0, paren - 1), nil, <<current::binary, ?)>>, acc)
  end

  defp split_declarations(<<c, rest::binary>>, paren, quote, current, acc) do
    split_declarations(rest, paren, quote, <<current::binary, c>>, acc)
  end

  # Extracts bespoke CSS selectors from non-Tailwind `<style>` content, ignoring
  # `@font-face`, `@theme`, `@custom-variant`, and `@charset`.
  defp extract_bespoke_selectors(css) do
    css
    |> strip_css_comments()
    |> scan_css_selectors([])
    |> Enum.reverse()
    |> Enum.uniq()
  end

  defp strip_css_comments(css) do
    Regex.replace(~r/\/\*[\s\S]*?\*\//, css, "")
  end

  defp scan_css_selectors(css, acc) do
    trimmed = String.trim_leading(css)

    if trimmed == "" do
      acc
    else
      case take_selector_or_at_rule(trimmed) do
        {:at_statement, rest} ->
          scan_css_selectors(rest, acc)

        {:block, header, inner, rest} ->
          down_header = header |> String.trim() |> String.downcase()

          acc =
            cond do
              String.starts_with?(down_header, "@font-face") or
                String.starts_with?(down_header, "@theme") or
                  String.starts_with?(down_header, "@custom-variant") ->
                acc

              String.starts_with?(down_header, "@media") or
                String.starts_with?(down_header, "@supports") or
                  String.starts_with?(down_header, "@layer") ->
                scan_css_selectors(inner, acc)

              String.starts_with?(down_header, "@keyframes") or
                  String.starts_with?(down_header, "@-webkit-keyframes") ->
                [collapse_ws(header) | acc]

              String.starts_with?(down_header, "@") ->
                acc

              true ->
                selectors =
                  header
                  |> String.split(",", trim: true)
                  |> Enum.map(&collapse_ws/1)
                  |> Enum.reject(&(&1 == ""))

                Enum.reverse(selectors, acc)
            end

          scan_css_selectors(rest, acc)

        :done ->
          acc
      end
    end
  end

  defp take_selector_or_at_rule(bin) do
    case find_header_delimiter(bin, 0, nil) do
      {:semicolon, idx} ->
        rest = binary_part(bin, idx + 1, byte_size(bin) - idx - 1)
        {:at_statement, rest}

      {:open_brace, idx} ->
        header = binary_part(bin, 0, idx)
        after_open = binary_part(bin, idx + 1, byte_size(bin) - idx - 1)
        {inner, rest} = extract_balanced_braces(after_open, 1, nil, <<>>)
        {:block, header, inner, rest}

      :none ->
        :done
    end
  end

  defp find_header_delimiter(<<>>, _pos, _quote), do: :none

  defp find_header_delimiter(<<";", _rest::binary>>, pos, nil), do: {:semicolon, pos}
  defp find_header_delimiter(<<"{", _rest::binary>>, pos, nil), do: {:open_brace, pos}

  defp find_header_delimiter(<<q, rest::binary>>, pos, nil) when q in [?", ?'] do
    find_header_delimiter(rest, pos + 1, q)
  end

  defp find_header_delimiter(<<q, rest::binary>>, pos, q) do
    find_header_delimiter(rest, pos + 1, nil)
  end

  defp find_header_delimiter(<<_c, rest::binary>>, pos, quote) do
    find_header_delimiter(rest, pos + 1, quote)
  end

  defp extract_balanced_braces(<<>>, _depth, _quote, acc), do: {acc, <<>>}

  defp extract_balanced_braces(<<"}", rest::binary>>, 1, nil, acc), do: {acc, rest}

  defp extract_balanced_braces(<<"}", rest::binary>>, depth, nil, acc) do
    extract_balanced_braces(rest, depth - 1, nil, <<acc::binary, ?}>>)
  end

  defp extract_balanced_braces(<<"{", rest::binary>>, depth, nil, acc) do
    extract_balanced_braces(rest, depth + 1, nil, <<acc::binary, ?{>>)
  end

  defp extract_balanced_braces(<<q, rest::binary>>, depth, nil, acc) when q in [?", ?'] do
    extract_balanced_braces(rest, depth, q, <<acc::binary, q>>)
  end

  defp extract_balanced_braces(<<q, rest::binary>>, depth, q, acc) do
    extract_balanced_braces(rest, depth, nil, <<acc::binary, q>>)
  end

  defp extract_balanced_braces(<<c, rest::binary>>, depth, quote, acc) do
    extract_balanced_braces(rest, depth, quote, <<acc::binary, c>>)
  end

  defp collapse_ws(str) do
    str |> String.replace(~r/\s+/, " ") |> String.trim()
  end
end
