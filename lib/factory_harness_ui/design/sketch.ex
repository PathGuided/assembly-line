defmodule FactoryHarnessUi.Design.Sketch do
  @moduledoc """
  Pure validation, normalization, and structured prompt serialization for
  ephemeral Design Focus sketch & annotation overlays.

  Sketches never mutate prototype HTML or persist blobs to SQLite. They capture
  bounded normalized `[0..1000]` vector annotations (`rect`, `arrow`,
  `freehand`, `note`) in the three high-contrast ink colors (`pine`,
  `terracotta`, `steel`) and project deterministic spatial context lines for
  `PlannerRunner`.
  """

  @max_marks 24
  @min_freehand_points 2
  @max_freehand_points 48
  @max_note_bytes 160
  @max_meta_bytes 256
  @min_width_px 240
  @max_width_px 3840

  @allowed_tools ~w(rect arrow freehand note)
  @allowed_colors ~w(pine terracotta steel)
  @allowed_viewports ~w(desktop tablet mobile custom)

  @type color :: String.t()
  @type tool :: String.t()
  @type point :: %{x: 0..1000, y: 0..1000}

  @type mark ::
          %{tool: String.t(), color: color(), x: 0..1000, y: 0..1000, w: 1..1000, h: 1..1000}
          | %{
              tool: String.t(),
              color: color(),
              x1: 0..1000,
              y1: 0..1000,
              x2: 0..1000,
              y2: 0..1000
            }
          | %{tool: String.t(), color: color(), points: [point()]}
          | %{tool: String.t(), color: color(), x: 0..1000, y: 0..1000, text: String.t()}

  @type t :: %{
          id: String.t(),
          screen_id: String.t() | nil,
          screen_path: String.t() | nil,
          screen_step: pos_integer() | nil,
          viewport: String.t() | nil,
          width_px: pos_integer() | nil,
          mark_count: pos_integer(),
          marks: [mark()],
          summary: String.t(),
          prompt_lines: [String.t()]
        }

  @doc "Maximum number of marks permitted in a single sketch payload."
  @spec max_marks() :: pos_integer()
  def max_marks, do: @max_marks

  @doc "Maximum number of points permitted in a single freehand stroke."
  @spec max_freehand_points() :: pos_integer()
  def max_freehand_points, do: @max_freehand_points

  @doc "Maximum UTF-8 byte length permitted for a note annotation."
  @spec max_note_bytes() :: pos_integer()
  def max_note_bytes, do: @max_note_bytes

  @doc "Admitted drawing tool names."
  @spec allowed_tools() :: [String.t()]
  def allowed_tools, do: @allowed_tools

  @doc "Admitted sketch ink color names."
  @spec allowed_colors() :: [String.t()]
  def allowed_colors, do: @allowed_colors

  @doc """
  Validates and normalizes an untrusted sketch payload into a bounded `t()`.

  An optional server-trusted `context` map overrides screen metadata
  (`:screen_id`, `:screen_path`, `:screen_step`, `:viewport`, `:width_px`) so
  callers never rely on client-reported file paths.
  """
  @spec normalize(term(), map()) ::
          {:ok, t()} | {:error, :empty | :too_many_marks | :invalid_sketch}
  def normalize(raw_payload, context \\ %{})

  def normalize(raw_payload, context) when is_map(raw_payload) and is_map(context) do
    raw_marks = fetch(raw_payload, :marks)

    with {:ok, marks} <- normalize_marks(raw_marks) do
      screen_id = normalize_meta(fetch(context, :screen_id) || fetch(raw_payload, :screen_id))

      screen_path =
        normalize_meta(fetch(context, :screen_path) || fetch(raw_payload, :screen_path))

      screen_step =
        normalize_step(fetch(context, :screen_step) || fetch(raw_payload, :screen_step))

      viewport =
        normalize_viewport(fetch(context, :viewport) || fetch(raw_payload, :viewport))

      width_px =
        normalize_width_px(fetch(context, :width_px) || fetch(raw_payload, :width_px), viewport)

      base = %{
        screen_id: screen_id,
        screen_path: screen_path,
        screen_step: screen_step,
        viewport: viewport,
        width_px: width_px,
        mark_count: length(marks),
        marks: marks
      }

      sketch =
        base
        |> Map.put(:id, "sketch:" <> sketch_hash(base))
        |> Map.put(:summary, summarize_marks(marks))

      {:ok, Map.put(sketch, :prompt_lines, format_prompt_lines(sketch))}
    end
  end

  def normalize(_raw_payload, _context), do: {:error, :invalid_sketch}

  @doc """
  Compact composer chip label for an attached sketch, e.g.
  `"Sketch · 3 marks on 01"`.
  """
  @spec chip_label(map()) :: String.t()
  def chip_label(%{mark_count: n} = sketch) when is_integer(n) and n >= 1 do
    noun = if n == 1, do: "mark", else: "marks"

    case step_token(sketch) do
      nil -> "Sketch · #{n} #{noun}"
      token -> "Sketch · #{n} #{noun} on #{token}"
    end
  end

  def chip_label(%{marks: marks} = sketch) when is_list(marks) and marks != [] do
    chip_label(Map.put(sketch, :mark_count, length(marks)))
  end

  def chip_label(_sketch), do: "Sketch"

  @doc """
  Formats a normalized sketch into deterministic, single-line spatial context
  lines for `PlannerRunner`.
  """
  @spec format_prompt_lines(t() | map() | nil) :: [String.t()]
  def format_prompt_lines(%{marks: marks} = sketch) when is_list(marks) and marks != [] do
    target =
      normalize_meta(Map.get(sketch, :screen_path)) ||
        normalize_meta(Map.get(sketch, :screen_id)) ||
        "current screen"

    n = length(marks)
    mark_label = if n == 1, do: "1 mark", else: "#{n} marks"
    viewport_label = format_viewport_meta(Map.get(sketch, :viewport), Map.get(sketch, :width_px))

    meta =
      [viewport_label, mark_label]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(", ")

    header = "Sketch annotations on #{target} (#{meta}):"
    lines = Enum.map(marks, &format_mark_line/1)
    [header | lines]
  end

  def format_prompt_lines(_other), do: []

  # --- mark validation -------------------------------------------------------

  defp normalize_marks([]), do: {:error, :empty}

  defp normalize_marks(marks) when is_list(marks) do
    if length(marks) > @max_marks do
      {:error, :too_many_marks}
    else
      marks
      |> Enum.reduce_while({:ok, []}, fn raw, {:ok, acc} ->
        case normalize_mark(raw) do
          {:ok, mark} -> {:cont, {:ok, [mark | acc]}}
          :error -> {:halt, {:error, :invalid_sketch}}
        end
      end)
      |> case do
        {:ok, normalized} -> {:ok, Enum.reverse(normalized)}
        error -> error
      end
    end
  end

  defp normalize_marks(_other), do: {:error, :invalid_sketch}

  defp normalize_mark(raw) when is_map(raw) do
    with {:ok, tool} <- normalize_tool(fetch(raw, :tool)),
         {:ok, color} <- normalize_color(fetch(raw, :color)) do
      normalize_mark_geometry(tool, color, raw)
    else
      _error -> :error
    end
  end

  defp normalize_mark(_raw), do: :error

  defp normalize_mark_geometry("rect", color, raw) do
    with {:ok, x} <- normalize_coord(fetch(raw, :x)),
         {:ok, y} <- normalize_coord(fetch(raw, :y)),
         {:ok, w} <- normalize_span(fetch(raw, :w)),
         {:ok, h} <- normalize_span(fetch(raw, :h)),
         true <- x + w <= 1000 and y + h <= 1000 do
      {:ok, %{tool: "rect", color: color, x: x, y: y, w: w, h: h}}
    else
      _error -> :error
    end
  end

  defp normalize_mark_geometry("arrow", color, raw) do
    with {:ok, x1} <- normalize_coord(fetch(raw, :x1)),
         {:ok, y1} <- normalize_coord(fetch(raw, :y1)),
         {:ok, x2} <- normalize_coord(fetch(raw, :x2)),
         {:ok, y2} <- normalize_coord(fetch(raw, :y2)),
         true <- x1 != x2 or y1 != y2 do
      {:ok, %{tool: "arrow", color: color, x1: x1, y1: y1, x2: x2, y2: y2}}
    else
      _error -> :error
    end
  end

  defp normalize_mark_geometry("freehand", color, raw) do
    case fetch(raw, :points) do
      points
      when is_list(points) and length(points) >= @min_freehand_points and
             length(points) <= @max_freehand_points ->
        points
        |> Enum.reduce_while({:ok, []}, fn pt, {:ok, acc} ->
          case normalize_point(pt) do
            {:ok, normalized} -> {:cont, {:ok, [normalized | acc]}}
            :error -> {:halt, :error}
          end
        end)
        |> case do
          {:ok, normalized} ->
            {:ok, %{tool: "freehand", color: color, points: Enum.reverse(normalized)}}

          :error ->
            :error
        end

      _invalid ->
        :error
    end
  end

  defp normalize_mark_geometry("note", color, raw) do
    with {:ok, x} <- normalize_coord(fetch(raw, :x)),
         {:ok, y} <- normalize_coord(fetch(raw, :y)),
         {:ok, text} <- normalize_note_text(fetch(raw, :text)) do
      {:ok, %{tool: "note", color: color, x: x, y: y, text: text}}
    else
      _error -> :error
    end
  end

  defp normalize_point(pt) when is_map(pt) do
    with {:ok, x} <- normalize_coord(fetch(pt, :x)),
         {:ok, y} <- normalize_coord(fetch(pt, :y)) do
      {:ok, %{x: x, y: y}}
    else
      _error -> :error
    end
  end

  defp normalize_point([raw_x, raw_y]) do
    with {:ok, x} <- normalize_coord(raw_x),
         {:ok, y} <- normalize_coord(raw_y) do
      {:ok, %{x: x, y: y}}
    else
      _error -> :error
    end
  end

  defp normalize_point(_other), do: :error

  defp normalize_tool(tool) when tool in @allowed_tools, do: {:ok, tool}

  defp normalize_tool(tool) when tool in [:rect, :arrow, :freehand, :note],
    do: {:ok, Atom.to_string(tool)}

  defp normalize_tool(_tool), do: :error

  defp normalize_color(color) when color in @allowed_colors, do: {:ok, color}

  defp normalize_color(color) when color in [:pine, :terracotta, :steel],
    do: {:ok, Atom.to_string(color)}

  defp normalize_color(_color), do: :error

  defp normalize_coord(v) when is_integer(v) and v >= 0 and v <= 1000, do: {:ok, v}
  defp normalize_coord(v) when is_float(v) and v >= 0.0 and v <= 1000.0, do: {:ok, round(v)}
  defp normalize_coord(_v), do: :error

  defp normalize_span(v) when is_integer(v) and v >= 1 and v <= 1000, do: {:ok, v}

  defp normalize_span(v) when is_float(v) and v >= 1.0 and v <= 1000.0 do
    rounded = round(v)
    if rounded >= 1 and rounded <= 1000, do: {:ok, rounded}, else: :error
  end

  defp normalize_span(_v), do: :error

  defp normalize_note_text(text) when is_binary(text) do
    if String.valid?(text) do
      cleaned =
        text
        |> String.replace(~r/[\x00-\x1F\x7F]+/u, " ")
        |> String.replace(~r/\s+/u, " ")
        |> String.trim()

      size = byte_size(cleaned)

      if size >= 1 and size <= @max_note_bytes do
        {:ok, cleaned}
      else
        :error
      end
    else
      :error
    end
  end

  defp normalize_note_text(_text), do: :error

  # --- metadata normalization ------------------------------------------------

  defp normalize_meta(value) when is_binary(value) do
    if String.valid?(value) do
      cleaned =
        value
        |> String.replace(~r/[\x00-\x1F\x7F]+/u, " ")
        |> String.trim()

      if cleaned != "" and byte_size(cleaned) <= @max_meta_bytes, do: cleaned, else: nil
    end
  end

  defp normalize_meta(_value), do: nil

  defp normalize_step(step) when is_integer(step) and step > 0, do: step
  defp normalize_step(_step), do: nil

  defp normalize_viewport(vp) when vp in @allowed_viewports, do: vp

  defp normalize_viewport(vp) when vp in [:desktop, :tablet, :mobile, :custom],
    do: Atom.to_string(vp)

  defp normalize_viewport(_vp), do: nil

  defp normalize_width_px(w, _viewport)
       when is_integer(w) and w >= @min_width_px and w <= @max_width_px,
       do: w

  defp normalize_width_px(w, _viewport)
       when is_float(w) and w >= @min_width_px and w <= @max_width_px,
       do: round(w)

  defp normalize_width_px(_w, "desktop"), do: 1440
  defp normalize_width_px(_w, "tablet"), do: 768
  defp normalize_width_px(_w, "mobile"), do: 390
  defp normalize_width_px(_w, _viewport), do: nil

  defp fetch(map, key) when is_atom(key) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, Atom.to_string(key))
    end
  end

  # --- formatting & hashing --------------------------------------------------

  defp format_mark_line(%{tool: "rect", color: color, x: x, y: y, w: w, h: h}) do
    "- [#{color}] rect covering x=#{pct(x)}%..#{pct(x + w)}%, y=#{pct(y)}%..#{pct(y + h)}%"
  end

  defp format_mark_line(%{tool: "arrow", color: color, x1: x1, y1: y1, x2: x2, y2: y2}) do
    "- [#{color}] arrow from (#{pct(x1)}%, #{pct(y1)}%) to (#{pct(x2)}%, #{pct(y2)}%)"
  end

  defp format_mark_line(%{tool: "freehand", color: color, points: points}) do
    xs = Enum.map(points, & &1.x)
    ys = Enum.map(points, & &1.y)
    first = hd(points)
    last = List.last(points)

    "- [#{color}] freehand stroke (#{length(points)} pts) covering " <>
      "x=#{pct(Enum.min(xs))}%..#{pct(Enum.max(xs))}%, y=#{pct(Enum.min(ys))}%..#{pct(Enum.max(ys))}% " <>
      "from (#{pct(first.x)}%, #{pct(first.y)}%) to (#{pct(last.x)}%, #{pct(last.y)}%)"
  end

  defp format_mark_line(%{tool: "note", color: color, x: x, y: y, text: text}) do
    escaped = String.replace(text, "\"", "\\\"")
    "- [#{color}] note at (#{pct(x)}%, #{pct(y)}%): \"#{escaped}\""
  end

  defp pct(value) when is_integer(value), do: round(value / 10)

  defp format_viewport_meta(viewport, width_px)
       when is_binary(viewport) and is_integer(width_px),
       do: "#{viewport} #{width_px}px"

  defp format_viewport_meta(viewport, _width_px) when is_binary(viewport), do: viewport
  defp format_viewport_meta(_viewport, width_px) when is_integer(width_px), do: "#{width_px}px"
  defp format_viewport_meta(_viewport, _width_px), do: nil

  defp summarize_marks(marks) do
    counts = Enum.frequencies_by(marks, & &1.tool)

    [
      {"rect", "rect", "rects"},
      {"arrow", "arrow", "arrows"},
      {"freehand", "freehand", "freehand strokes"},
      {"note", "note", "notes"}
    ]
    |> Enum.flat_map(fn {tool, singular, plural} ->
      case Map.get(counts, tool, 0) do
        0 -> []
        1 -> ["1 #{singular}"]
        n -> ["#{n} #{plural}"]
      end
    end)
    |> Enum.join(", ")
  end

  defp step_token(%{screen_step: step}) when is_integer(step) and step > 0 do
    step |> Integer.to_string() |> String.pad_leading(2, "0")
  end

  defp step_token(%{screen_path: path}) when is_binary(path) and path != "" do
    base = path |> Path.basename() |> Path.rootname()

    case Regex.run(~r/\A(\d+)/, base) do
      [_, digits] -> String.pad_leading(digits, 2, "0")
      _other -> String.slice(base, 0, 24)
    end
  end

  defp step_token(_sketch), do: nil

  defp sketch_hash(base) do
    payload =
      Jason.encode!(%{
        screen_id: base.screen_id,
        screen_path: base.screen_path,
        screen_step: base.screen_step,
        viewport: base.viewport,
        width_px: base.width_px,
        marks: base.marks
      })

    :sha256
    |> :crypto.hash(payload)
    |> Base.encode16(case: :lower)
    |> binary_part(0, 12)
  end
end
