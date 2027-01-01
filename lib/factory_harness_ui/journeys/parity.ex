defmodule FactoryHarnessUi.Journeys.Parity do
  @moduledoc """
  Vision-assisted Design-vs-Live parity triage for Canonical Surfaces (`SCRN-###`).

  Reuses PAL's workspace Image Analysis (Vision) model (`UtilityModel.complete/4`)
  to compare a surface's `design_baseline` capture against its `live_capture` and
  persist grounded, factual `ai_triage_notes` via CAS `Journeys.upsert_surface/3`.
  """

  alias FactoryHarnessUi.{Journeys, UtilityModel, Workspaces}
  alias FactoryHarnessUi.Workspaces.Workspace

  @max_image_bytes 10_485_760
  @max_notes 8

  @system_prompt """
  You compare two screenshots of the same product UI screen:
  - Image 1 is the Design Baseline mockup.
  - Image 2 is the Live Implementation capture.

  Produce 1 to 5 concise, factual bullet points (each starting with "- ") listing concrete
  visual parity issues observable directly in the two images (missing elements, broken
  layout or alignment, contrast/typography drift, clipped copy, or mismatched hierarchy).
  If the two images match closely with no material drift, respond with a single bullet:
  "- No visual parity issues observed."
  Never fabricate details that are not visibly present in the two images.
  """

  @doc """
  Compares the surface's `design` and `live` captures using the workspace Vision model
  and persists `ai_triage_notes` + `ai_triage_count` on the canonical surface owner.

  Options:
  - `:viewport` — `"original" | "1280" | "1440" | "390"` (default `"original"`)
  - `:model` — override Vision model key
  - `:complete_fn` — optional 4-arity `(workspace, system, question, opts)` override for tests
  - `:persist` — boolean (default `true`); when `false`, returns notes without writing
  """
  @spec analyze_surface(Workspace.t() | pos_integer(), String.t(), keyword()) ::
          {:ok, %{surface: map(), notes: [String.t()], model: String.t()}}
          | {:error, term()}
  def analyze_surface(ws_or_id, selector, opts \\ [])

  def analyze_surface(ws_id, selector, opts) when is_integer(ws_id) do
    case Workspaces.get_workspace(ws_id) do
      %Workspace{} = ws -> analyze_surface(ws, selector, opts)
      nil -> {:error, :not_found}
    end
  end

  def analyze_surface(%Workspace{} = ws, selector, opts) when is_binary(selector) do
    with {:ok, ws} <- Journeys.writable_workspace(ws.id) do
      persist? = Keyword.get(opts, :persist, true)
      viewport = Keyword.get(opts, :viewport, "original")
      vision_model = Keyword.get(opts, :model) || Workspaces.effective_vision_model(ws)
      complete_fn = Keyword.get(opts, :complete_fn, &UtilityModel.complete/4)

      with {:ok, %{record: surface, doc: doc, digest: digest}} <-
             Journeys.surface_owner(ws.id, selector),
           {:ok, design_path, :design_fallback} <-
             Journeys.resolve_capture(ws.id, surface.screen_id,
               kind: :design,
               width: viewport
             ),
           {:ok, live_path, :live} <-
             Journeys.resolve_capture(ws.id, surface.screen_id, kind: :live, width: viewport),
           {:ok, design_img} <- read_image(design_path),
           {:ok, live_img} <- read_image(live_path),
           question = build_question(surface),
           {:ok, %{content: content, model: used_model}} <-
             complete_fn.(
               ws,
               String.trim(@system_prompt),
               question,
               opts
               |> Keyword.drop([:complete_fn, :persist, :viewport])
               |> Keyword.put(:model, vision_model)
               |> Keyword.put_new(:reasoning, nil)
               |> Keyword.put(:images, [design_img, live_img])
               |> Keyword.put_new(:max_tokens, 600)
             ),
           {:ok, notes} <- validated_notes(content) do
        if persist? do
          with {:ok, ^design_img} <- read_image(design_path),
               {:ok, ^live_img} <- read_image(live_path),
               {:ok, %{digest: ^digest}} <- Journeys.surface_owner(ws.id, selector) do
            persist_notes(ws.id, doc, digest, notes, used_model)
          else
            _ -> {:error, :stale}
          end
        else
          {:ok, %{surface: surface, notes: notes, model: used_model}}
        end
      else
        {:error, :not_found} -> {:error, :missing_captures}
        {:error, reason} -> {:error, reason}
        _ -> {:error, :missing_captures}
      end
    end
  end

  def analyze_surface(_, _, _), do: {:error, :invalid_id}

  @doc "Parses bulleted Vision output into bounded, clean triage notes."
  @spec parse_notes(String.t() | nil) :: [String.t()]
  def parse_notes(content) when is_binary(content) do
    notes =
      content
      |> String.split("\n")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.map(fn line ->
        line
        |> String.replace(~r/\A(?:[-*•]|\d+[.)])\s+/, "")
        |> String.trim()
      end)
      |> Enum.reject(&(&1 == ""))
      |> Enum.reject(fn line ->
        String.downcase(line) =~ "no visual parity issues observed"
      end)
      |> Enum.uniq()
      |> Enum.take(@max_notes)

    notes
  end

  def parse_notes(_), do: []

  defp validated_notes(content) when is_binary(content) do
    lines =
      String.split(content, "\n", trim: true)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    cond do
      lines == ["- No visual parity issues observed."] ->
        {:ok, []}

      lines != [] and Enum.all?(lines, &Regex.match?(~r/^(?:[-*•]|\d+[.)])\s+\S/, &1)) and
          parse_notes(content) != [] ->
        {:ok, parse_notes(content)}

      true ->
        {:error, :invalid_response}
    end
  end

  defp validated_notes(_), do: {:error, :invalid_response}

  defp persist_notes(workspace_id, doc, digest, notes, used_model) do
    now_iso = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    polish = if is_map(doc["polish"]), do: doc["polish"], else: %{}

    next_polish =
      polish
      |> Map.put("ai_triage_notes", notes)
      |> Map.put("ai_triage_count", length(notes))
      |> Map.put("last_parity_checked_at", now_iso)
      |> Map.put("last_parity_model", used_model)
      |> then(fn p ->
        if notes != [] and p["state"] in [nil, "planned", "polished"] do
          Map.put(p, "state", "needs_polish")
        else
          p
        end
      end)

    next_doc =
      doc
      |> Map.put("polish", next_polish)
      |> Map.put("ai_triage_count", length(notes))
      |> Map.put("ai_triage_notes", notes)

    case Journeys.upsert_surface(workspace_id, next_doc, expected_sha256: digest) do
      {:ok, %{surface: updated}} ->
        {:ok, %{surface: updated, notes: notes, model: used_model}}

      error ->
        error
    end
  end

  defp build_question(surface) do
    route = if surface.route_pattern, do: " (route #{surface.route_pattern})", else: ""

    "Compare Image 1 (Design Baseline) against Image 2 (Live Capture) for #{surface.screen_id} \"#{surface.name}\"#{route}. List concrete visual parity differences."
  end

  defp read_image(path) do
    with {:ok, %{type: :regular, size: size}} when size > 0 and size <= @max_image_bytes <-
           File.lstat(path),
         {:ok, bytes} when byte_size(bytes) <= @max_image_bytes <- File.read(path) do
      {:ok, %{content_type: content_type_for(path), bytes: bytes}}
    else
      _ -> {:error, :unreadable_capture}
    end
  end

  defp content_type_for(path) do
    case path |> Path.extname() |> String.downcase() do
      ".png" -> "image/png"
      ".webp" -> "image/webp"
      ".jpg" -> "image/jpeg"
      ".jpeg" -> "image/jpeg"
      _ -> "application/octet-stream"
    end
  end
end
