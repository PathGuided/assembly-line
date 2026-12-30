defmodule FactoryHarnessUi.Design.DesignTokens do
  @moduledoc """
  Builds a palette of validated system tokens and Tailwind v4 primitives.
  Uses the same light-mode declarations and variable resolution as preview.
  """
  alias FactoryHarnessUi.Design.ThemeTokens

  @preview_color_regex ~r/\A(#[0-9a-fA-F]{3,8}|rgba?\([0-9.,\s%]+\)|hsla?\([0-9.,\s%deg]+\)|transparent)\z/
  @token_suffix_regex ~r/\A[a-z0-9][a-z0-9-]{0,47}\z/
  @spacing_suffix_regex ~r/\A[a-z0-9][a-z0-9.-]{0,31}\z/
  @max_tokens_per_section 48

  @curated_colors [
    %{
      token: "transparent",
      label: "Transparent",
      preview_color: "transparent",
      source: :tailwind_v4
    },
    %{token: "white", label: "White", preview_color: "#ffffff", source: :tailwind_v4},
    %{token: "black", label: "Black", preview_color: "#000000", source: :tailwind_v4},
    %{token: "slate-50", label: "Slate 50", preview_color: "#f8fafc", source: :tailwind_v4},
    %{token: "slate-100", label: "Slate 100", preview_color: "#f1f5f9", source: :tailwind_v4},
    %{token: "slate-200", label: "Slate 200", preview_color: "#e2e8f0", source: :tailwind_v4},
    %{token: "slate-400", label: "Slate 400", preview_color: "#94a3b8", source: :tailwind_v4},
    %{token: "slate-600", label: "Slate 600", preview_color: "#475569", source: :tailwind_v4},
    %{token: "slate-800", label: "Slate 800", preview_color: "#1e293b", source: :tailwind_v4},
    %{token: "slate-900", label: "Slate 900", preview_color: "#0f172a", source: :tailwind_v4},
    %{token: "zinc-100", label: "Zinc 100", preview_color: "#f4f4f5", source: :tailwind_v4},
    %{token: "zinc-500", label: "Zinc 500", preview_color: "#71717a", source: :tailwind_v4},
    %{token: "zinc-900", label: "Zinc 900", preview_color: "#18181b", source: :tailwind_v4},
    %{token: "emerald-600", label: "Emerald 600", preview_color: "#059669", source: :tailwind_v4},
    %{token: "teal-700", label: "Teal 700", preview_color: "#0f766e", source: :tailwind_v4},
    %{token: "blue-600", label: "Blue 600", preview_color: "#2563eb", source: :tailwind_v4},
    %{token: "indigo-600", label: "Indigo 600", preview_color: "#4f46e5", source: :tailwind_v4},
    %{token: "amber-500", label: "Amber 500", preview_color: "#f59e0b", source: :tailwind_v4},
    %{token: "rose-600", label: "Rose 600", preview_color: "#e11d48", source: :tailwind_v4},
    %{token: "red-600", label: "Red 600", preview_color: "#dc2626", source: :tailwind_v4}
  ]

  @curated_fonts [
    %{class: "font-sans", label: "Sans", source: :tailwind_v4},
    %{class: "font-serif", label: "Serif", source: :tailwind_v4},
    %{class: "font-mono", label: "Mono", source: :tailwind_v4}
  ]

  @curated_font_sizes [
    %{class: "text-xs", label: "12px"},
    %{class: "text-sm", label: "14px"},
    %{class: "text-base", label: "16px"},
    %{class: "text-lg", label: "18px"},
    %{class: "text-xl", label: "20px"},
    %{class: "text-2xl", label: "24px"},
    %{class: "text-3xl", label: "30px"},
    %{class: "text-4xl", label: "36px"},
    %{class: "text-5xl", label: "48px"}
  ]

  @curated_font_weights [
    %{class: "font-normal", label: "Regular (400)"},
    %{class: "font-medium", label: "Medium (500)"},
    %{class: "font-semibold", label: "Semibold (600)"},
    %{class: "font-bold", label: "Bold (700)"}
  ]

  @curated_leadings [
    %{class: "leading-none", label: "1.0"},
    %{class: "leading-tight", label: "1.25"},
    %{class: "leading-snug", label: "1.375"},
    %{class: "leading-normal", label: "1.5"},
    %{class: "leading-relaxed", label: "1.625"},
    %{class: "leading-loose", label: "2.0"}
  ]

  @curated_trackings [
    %{class: "tracking-tighter", label: "-0.05em"},
    %{class: "tracking-tight", label: "-0.025em"},
    %{class: "tracking-normal", label: "0em"},
    %{class: "tracking-wide", label: "0.025em"},
    %{class: "tracking-wider", label: "0.05em"}
  ]

  @curated_spacing [
    %{step: "0", label: "0px"},
    %{step: "1", label: "4px"},
    %{step: "1.5", label: "6px"},
    %{step: "2", label: "8px"},
    %{step: "3", label: "12px"},
    %{step: "4", label: "16px"},
    %{step: "5", label: "20px"},
    %{step: "6", label: "24px"},
    %{step: "8", label: "32px"},
    %{step: "10", label: "40px"},
    %{step: "12", label: "48px"},
    %{step: "16", label: "64px"}
  ]

  @curated_radii [
    %{class: "rounded-none", label: "0px", source: :tailwind_v4},
    %{class: "rounded-sm", label: "2px", source: :tailwind_v4},
    %{class: "rounded-md", label: "6px", source: :tailwind_v4},
    %{class: "rounded-lg", label: "8px", source: :tailwind_v4},
    %{class: "rounded-xl", label: "12px", source: :tailwind_v4},
    %{class: "rounded-2xl", label: "16px", source: :tailwind_v4},
    %{class: "rounded-full", label: "Full", source: :tailwind_v4}
  ]

  @curated_border_widths [
    %{class: "border-0", label: "0px"},
    %{class: "border", label: "1px"},
    %{class: "border-2", label: "2px"},
    %{class: "border-4", label: "4px"}
  ]

  @curated_opacities [
    %{class: "opacity-0", label: "0%"},
    %{class: "opacity-5", label: "5%"},
    %{class: "opacity-10", label: "10%"},
    %{class: "opacity-20", label: "20%"},
    %{class: "opacity-30", label: "30%"},
    %{class: "opacity-40", label: "40%"},
    %{class: "opacity-50", label: "50%"},
    %{class: "opacity-60", label: "60%"},
    %{class: "opacity-70", label: "70%"},
    %{class: "opacity-80", label: "80%"},
    %{class: "opacity-90", label: "90%"},
    %{class: "opacity-95", label: "95%"},
    %{class: "opacity-100", label: "100%"}
  ]

  @curated_shadows [
    %{class: "shadow-none", label: "None"},
    %{class: "shadow-sm", label: "SM"},
    %{class: "shadow-md", label: "MD"},
    %{class: "shadow-lg", label: "LG"}
  ]

  @type color_token :: %{
          token: String.t(),
          label: String.t(),
          preview_color: String.t(),
          source: :design_system | :tailwind_v4
        }

  @type font_token :: %{
          required(:class) => String.t(),
          required(:label) => String.t(),
          required(:source) => :brand_font | :design_system | :tailwind_v4,
          optional(:family) => String.t(),
          optional(:filename) => String.t()
        }

  @type radius_token :: %{
          class: String.t(),
          label: String.t(),
          source: :design_system | :tailwind_v4
        }

  @type palette :: %{
          design_system_name: String.t() | nil,
          colors: [color_token()],
          fonts: [font_token()],
          font_sizes: [%{class: String.t(), label: String.t()}],
          font_weights: [%{class: String.t(), label: String.t()}],
          leadings: [%{class: String.t(), label: String.t()}],
          trackings: [%{class: String.t(), label: String.t()}],
          spacing: [%{step: String.t(), label: String.t()}],
          radii: [radius_token()],
          border_widths: [%{class: String.t(), label: String.t()}],
          opacities: [%{class: String.t(), label: String.t()}],
          shadows: [%{class: String.t(), label: String.t()}]
        }

  @doc """
  Returns the default curated Tailwind v4 primitive palette (for unlinked designs).
  """
  @spec default_palette() :: palette()
  def default_palette do
    build_palette(nil, %{colors: [], fonts: [], radii: [], spacing: []})
  end

  @doc """
  Strictly validates a preview swatch color string against the allowed CSS color syntax.
  """
  @spec valid_preview_color?(term()) :: boolean()
  def valid_preview_color?(color) when is_binary(color) do
    trimmed = String.trim(color)

    if Regex.match?(@preview_color_regex, trimmed) do
      if String.starts_with?(trimmed, "#") do
        byte_size(trimmed) in [4, 5, 7, 9]
      else
        true
      end
    else
      false
    end
  end

  def valid_preview_color?(_other), do: false

  def extract_css_tokens(css), do: extract(ThemeTokens.extract_theme_bundle(css))

  def extract_html_style_tokens(html) do
    html |> ThemeTokens.extract_style_blocks() |> extract_css_tokens()
  end

  def palette(theme, name \\ nil), do: build_palette(name, extract(theme))

  defp extract(%{raw_theme: ordered_decls, light: var_lookup}) do
    Enum.reduce(
      ordered_decls,
      %{
        colors: [],
        fonts: [],
        radii: [],
        spacing: [],
        seen_colors: MapSet.new(),
        seen_fonts: MapSet.new(),
        seen_radii: MapSet.new(),
        seen_spacing: MapSet.new()
      },
      fn {name, raw_val}, acc ->
        ingest_custom_property(name, raw_val, var_lookup, acc)
      end
    )
    |> then(fn acc ->
      %{
        colors: acc.colors |> Enum.reverse() |> Enum.take(@max_tokens_per_section),
        fonts: acc.fonts |> Enum.reverse() |> Enum.take(@max_tokens_per_section),
        radii: acc.radii |> Enum.reverse() |> Enum.take(@max_tokens_per_section),
        spacing: acc.spacing |> Enum.reverse() |> Enum.take(@max_tokens_per_section)
      }
    end)
  end

  defp ingest_custom_property(name, raw_val, var_lookup, acc) do
    resolved = ThemeTokens.resolve_value(raw_val, var_lookup)

    if String.downcase(resolved) == "initial" do
      acc
    else
      case name do
        "--color-" <> suffix ->
          ingest_color(suffix, resolved, acc)

        "--font-" <> suffix ->
          ingest_font(suffix, resolved, acc)

        "--radius-" <> suffix ->
          ingest_radius(suffix, resolved, acc)

        "--spacing-" <> suffix ->
          ingest_spacing(suffix, resolved, acc)

        _other ->
          acc
      end
    end
  end

  defp ingest_color(suffix, resolved, acc) do
    norm = String.downcase(suffix)

    if Regex.match?(@token_suffix_regex, norm) and
         not MapSet.member?(acc.seen_colors, norm) and
         valid_preview_color?(resolved) do
      entry = %{
        token: norm,
        label: humanize_token(norm),
        preview_color: String.trim(resolved),
        source: :design_system
      }

      %{acc | colors: [entry | acc.colors], seen_colors: MapSet.put(acc.seen_colors, norm)}
    else
      acc
    end
  end

  defp ingest_font(suffix, resolved, acc) do
    norm = String.downcase(suffix)
    class_name = "font-#{norm}"

    # Skip Tailwind v4 font sub-properties like `--font-weight-*` or `--font-feature-*`
    sub_property? =
      String.starts_with?(norm, "weight-") or
        String.starts_with?(norm, "feature-") or
        String.starts_with?(norm, "variation-")

    if not sub_property? and
         Regex.match?(@token_suffix_regex, norm) and
         not MapSet.member?(acc.seen_fonts, class_name) do
      entry = %{
        class: class_name,
        label: format_font_label(norm, resolved),
        source: :design_system
      }

      %{acc | fonts: [entry | acc.fonts], seen_fonts: MapSet.put(acc.seen_fonts, class_name)}
    else
      acc
    end
  end

  defp ingest_radius(suffix, resolved, acc) do
    norm = String.downcase(suffix)
    class_name = "rounded-#{norm}"

    if Regex.match?(@token_suffix_regex, norm) and
         not MapSet.member?(acc.seen_radii, class_name) and
         safe_css_dimension?(resolved) do
      entry = %{
        class: class_name,
        label: format_dimension_label(norm, resolved),
        source: :design_system
      }

      %{acc | radii: [entry | acc.radii], seen_radii: MapSet.put(acc.seen_radii, class_name)}
    else
      acc
    end
  end

  defp ingest_spacing(suffix, resolved, acc) do
    norm = String.downcase(suffix)

    if Regex.match?(@spacing_suffix_regex, norm) and
         not MapSet.member?(acc.seen_spacing, norm) and
         safe_css_dimension?(resolved) do
      entry = %{
        step: norm,
        label: format_spacing_label(norm, resolved)
      }

      %{
        acc
        | spacing: [entry | acc.spacing],
          seen_spacing: MapSet.put(acc.seen_spacing, norm)
      }
    else
      acc
    end
  end

  # ---------------------------------------------------------------------------
  # Merging & formatting
  # ---------------------------------------------------------------------------

  defp build_palette(ds_name, extracted) do
    %{
      design_system_name: ds_name,
      colors: merge_by_key(extracted.colors, @curated_colors, :token),
      fonts: merge_by_key(extracted.fonts, @curated_fonts, :class),
      font_sizes: @curated_font_sizes,
      font_weights: @curated_font_weights,
      leadings: @curated_leadings,
      trackings: @curated_trackings,
      spacing: merge_by_key(extracted.spacing, @curated_spacing, :step),
      radii: merge_by_key(extracted.radii, @curated_radii, :class),
      border_widths: @curated_border_widths,
      opacities: @curated_opacities,
      shadows: @curated_shadows
    }
  end

  defp merge_by_key(primary, fallback, key) do
    primary_keys = MapSet.new(primary, &Map.fetch!(&1, key))

    kept_fallback =
      Enum.reject(fallback, fn item ->
        MapSet.member?(primary_keys, Map.fetch!(item, key))
      end)

    primary ++ kept_fallback
  end

  defp format_font_label(token, stack) do
    base = humanize_token(token)

    primary_family =
      stack
      |> String.split(",", parts: 2)
      |> List.first("")
      |> String.trim()
      |> String.trim("\"")
      |> String.trim("'")
      |> String.trim()

    if primary_family != "" and
         byte_size(primary_family) <= 40 and
         Regex.match?(~r/\A[A-Za-z0-9 _-]+\z/, primary_family) and
         String.downcase(primary_family) != String.downcase(base) and
         String.downcase(primary_family) not in ["sans-serif", "serif", "monospace", "system-ui"] do
      "#{base} (#{primary_family})"
    else
      base
    end
  end

  defp format_dimension_label(token, value) do
    base = humanize_token(token)
    clean_val = String.trim(value)
    "#{base} (#{clean_val})"
  end

  defp format_spacing_label(step, value) do
    clean_val = String.trim(value)

    if Regex.match?(~r/\A\d+(?:\.\d+)?\z/, step) do
      clean_val
    else
      "#{humanize_token(step)} (#{clean_val})"
    end
  end

  defp safe_css_dimension?(val) do
    trimmed = String.trim(val)

    byte_size(trimmed) in 1..32 and
      Regex.match?(~r/\A(?:0|[0-9]+(?:\.[0-9]+)?(?:px|rem|em|%|vw|vh|ch))\z/i, trimmed)
  end

  defp humanize_token(token) do
    token
    |> String.split(["-", "_"], trim: true)
    |> Enum.with_index()
    |> Enum.map(fn
      {word, 0} -> String.capitalize(word)
      {word, _} -> word
    end)
    |> Enum.join(" ")
  end
end
