defmodule FactoryHarnessUi.Qa.Triage do
  @moduledoc """
  Pure QA triage, 4-pillar grading, PNG IHDR dimension parsing, verified visual
  pin filtering, and deterministic failure grouping.

  Invariants:
  - Honest `:unassessed` semantics: any missing, nil, skipped, or unrecognized
    required pillar produces `:unassessed` — never coerced into `:pass`.
  - Verified pin overlays (`verified_pins/2`): a pin may render ONLY when the
    visual grade explicitly failed with `verified: true`, is not from
    `"see-report"`, names the exact displayed capture filename, and `(x, y)`
    falls strictly within the capture's measured PNG IHDR width and height.
  - Open P1s are counted ONLY from fresh, completed runs (`passed`, `failed`,
    `unassessed`) — never from `queued`, `running`, `cancelled`, or `error` runs.
  """

  @required_pillars [:functional, :visual, :console, :a11y]
  @pillar_strings %{
    "functional" => :functional,
    "visual" => :visual,
    "console" => :console,
    "a11y" => :a11y
  }
  @png_signature <<137, 80, 78, 71, 13, 10, 26, 10>>
  @max_png_dim 32_768
  @max_failure_groups 20
  @max_key_bytes 96
  @max_summary_bytes 160
  @completed_run_statuses ~w(passed failed unassessed)

  # --- PNG IHDR Dimension Parser ------------------------------------------

  @doc """
  Parses PNG IHDR dimensions directly from raw PNG bytes.
  Returns `{:ok, {width, height}}` or `:error`.
  """
  @spec png_dimensions(term()) :: {:ok, {pos_integer(), pos_integer()}} | :error
  def png_dimensions(
        <<@png_signature, 13::unsigned-big-32, "IHDR", width::unsigned-big-32,
          height::unsigned-big-32, _rest::binary>>
      )
      when width in 1..@max_png_dim and height in 1..@max_png_dim do
    {:ok, {width, height}}
  end

  def png_dimensions(_), do: :error

  # --- 4-Pillar Fail-Closed Grading ---------------------------------------

  @doc """
  Grades a scenario's 4 pillars (`functional`, `visual`, `console`, `a11y`).

  Options:
  - `:required` — list of required pillar atoms (defaults to all four).

  Rollup priority:
  1. Any pillar `:error` -> `:error`
  2. Any pillar `:fail` -> `:fail`
  3. Any required pillar missing or `:unassessed` -> `:unassessed`
  4. All required pillars explicitly `:pass` -> `:pass`
  """
  @spec grade_pillars(map() | nil, keyword()) :: %{
          status: :pass | :fail | :unassessed | :error,
          pillars: %{required(atom()) => map()},
          failing_pillars: [atom()],
          unassessed_pillars: [atom()]
        }
  def grade_pillars(raw_pillars, opts \\ []) do
    required = Keyword.get(opts, :required, @required_pillars)
    raw = if is_map(raw_pillars), do: raw_pillars, else: %{}

    normalized =
      Map.new(@required_pillars, fn pillar ->
        entry = fetch_pillar(raw, pillar)
        {pillar, normalize_pillar_entry(entry)}
      end)

    failing =
      Enum.filter(@required_pillars, fn p -> normalized[p].state == :fail end)

    errored =
      Enum.filter(@required_pillars, fn p -> normalized[p].state == :error end)

    unassessed =
      Enum.filter(required, fn p ->
        case Map.get(normalized, p) do
          %{state: :pass} -> false
          %{state: :fail} -> false
          %{state: :error} -> false
          _ -> true
        end
      end)

    status =
      cond do
        errored != [] -> :error
        failing != [] -> :fail
        unassessed != [] -> :unassessed
        required == [] -> :unassessed
        true -> :pass
      end

    %{
      status: status,
      pillars: normalized,
      failing_pillars: failing,
      unassessed_pillars: unassessed
    }
  end

  @doc """
  Summarizes a list of scenario results into an overall run status and per-pillar
  pass/fail/unassessed counts. An empty list is always `:unassessed`, never `:passed`.
  """
  @spec summarize_run([map()]) :: %{
          status: String.t(),
          open_p1_count: non_neg_integer(),
          pillars_summary: map()
        }
  def summarize_run(results) when is_list(results) do
    graded =
      Enum.map(results, fn r ->
        pillars_map =
          Map.get(r, :pillars_json) || Map.get(r, "pillars_json") || Map.get(r, :pillars) || %{}

        status =
          normalize_scenario_status(Map.get(r, :status) || Map.get(r, "status"), pillars_map)

        %{status: status, grade: grade_pillars(pillars_map)}
      end)

    pillars_summary =
      Map.new(@required_pillars, fn pillar ->
        counts =
          Enum.reduce(
            graded,
            %{"pass" => 0, "fail" => 0, "unassessed" => 0, "error" => 0},
            fn item, acc ->
              key = Atom.to_string(item.grade.pillars[pillar].state)
              Map.update!(acc, key, &(&1 + 1))
            end
          )

        {Atom.to_string(pillar), counts}
      end)

    fail_count = Enum.count(graded, &(&1.status == :fail))
    error_count = Enum.count(graded, &(&1.status == :error))
    unassessed_count = Enum.count(graded, &(&1.status == :unassessed))

    run_status =
      cond do
        graded == [] -> "unassessed"
        error_count > 0 -> "error"
        fail_count > 0 -> "failed"
        unassessed_count > 0 -> "unassessed"
        true -> "passed"
      end

    %{
      status: run_status,
      open_p1_count: fail_count,
      pillars_summary: pillars_summary
    }
  end

  # --- Verified Visual Pin Filtering --------------------------------------

  @doc """
  Returns only the verified pins that may overlay `preview`, or `[]`.

  Every pin must satisfy ALL invariants:
  - `detail` names a non-contact-sheet `selected_capture` matching `preview.name`
  - Visual grade has `state: :fail` (or `"fail"`), `verified: true`, and `pins_source != "see-report"`
  - Visual grade names its own `capture` matching `selected_capture` verbatim
  - `preview` provides measured positive integer PNG IHDR `width` and `height`
  - Each pin has numeric `x`, `y` with `0 <= x < width` and `0 <= y < height`
  """
  @spec verified_pins(map() | nil, map() | nil) :: [map()]
  def verified_pins(%{} = detail, %{} = preview) do
    with true <- same_capture?(detail, preview),
         %{} = grade <- visual_grade(detail),
         true <- normalize_state(fetch_key(grade, :state)) == :fail,
         true <- fetch_key(grade, :verified) == true,
         true <- fetch_key(grade, :pins_source) != "see-report",
         true <- bound_capture?(detail, grade),
         width when is_integer(width) and width > 0 <- fetch_key(preview, :width),
         height when is_integer(height) and height > 0 <- fetch_key(preview, :height) do
      raw_pins = fetch_key(grade, :defects) || fetch_key(detail, :pins) || []

      if is_list(raw_pins) do
        raw_pins
        |> Enum.filter(&in_bounds?(&1, width, height))
        |> Enum.with_index(1)
        |> Enum.map(fn {pin, idx} ->
          %{
            number: fetch_key(pin, :number) || idx,
            x: fetch_key(pin, :x),
            y: fetch_key(pin, :y),
            severity: fetch_key(pin, :severity) || "p1",
            label: fetch_key(pin, :label) || fetch_key(pin, :summary)
          }
        end)
      else
        []
      end
    else
      _ -> []
    end
  end

  def verified_pins(_, _), do: []

  # --- Focal Ordering & Open P1 Accounting --------------------------------

  @doc """
  Orders suite triage entries deterministically by severity:
  failed/error first -> unassessed -> running/queued -> passed -> no run,
  tie-breaking by suite slug/id.
  """
  @spec order_suites([map()]) :: [map()]
  def order_suites(entries) when is_list(entries) do
    Enum.sort_by(entries, fn entry ->
      status = latest_run_status(entry)
      slug = fetch_key(entry, :slug) || to_string(fetch_key(entry, :id) || "")
      {suite_severity_rank(status), slug}
    end)
  end

  def order_suites(_), do: []

  @doc """
  Selects the initial focal suite/run from ordered suite entries:
  first failing suite, else first suite with any run, else `nil`.
  """
  @spec focal_selection([map()]) :: %{suite_id: term(), run_id: term(), scenario_id: nil} | nil
  def focal_selection(entries) when is_list(entries) do
    ordered = order_suites(entries)

    chosen =
      Enum.find(ordered, &(latest_run_status(&1) == "failed")) ||
        Enum.find(ordered, &(latest_run_id(&1) != nil))

    case chosen do
      nil ->
        nil

      entry ->
        %{
          suite_id: fetch_key(entry, :id),
          run_id: latest_run_id(entry),
          scenario_id: nil
        }
    end
  end

  def focal_selection(_), do: nil

  @doc """
  Selects the focal scenario within a run's scenario result rows:
  keeps `selection.scenario_id` if still present, else first `:fail`, else first row.
  """
  @spec scenario_selection([map()], map() | nil) :: map() | nil
  def scenario_selection(rows, selection) when is_list(rows) and is_map(selection) do
    ids = Enum.map(rows, &scenario_id_of/1) |> Enum.reject(&is_nil/1)
    current = Map.get(selection, :scenario_id)

    cond do
      is_binary(current) and current in ids ->
        selection

      true ->
        chosen =
          Enum.find(rows, &(normalize_state(fetch_key(&1, :status)) == :fail)) ||
            List.first(rows)

        %{selection | scenario_id: chosen && scenario_id_of(chosen)}
    end
  end

  def scenario_selection(_, selection), do: selection

  @doc """
  Counts open P1 failures strictly from fresh, completed runs (`passed`, `failed`,
  `unassessed`). Active, cancelled, or errored runs contribute 0.
  """
  @spec open_p1_count([map()]) :: non_neg_integer()
  def open_p1_count(latest_runs) when is_list(latest_runs) do
    latest_runs
    |> Enum.filter(fn run -> fetch_key(run, :status) in @completed_run_statuses end)
    |> Enum.reduce(0, fn run, acc ->
      count = fetch_key(run, :open_p1_count) || 0
      if is_integer(count) and count > 0, do: acc + count, else: acc
    end)
  end

  def open_p1_count(_), do: 0

  # --- Deterministic Failure Grouping -------------------------------------

  @doc """
  Groups failing scenarios by shared root cause, capped at #{@max_failure_groups}
  groups sorted by descending count then ascending key.
  """
  @spec group_failures([map()]) :: [map()]
  def group_failures(results) when is_list(results) do
    results
    |> Enum.filter(&(normalize_state(fetch_key(&1, :status)) == :fail))
    |> Enum.reduce(%{}, fn row, acc ->
      sig = failure_signature(row)

      entry = %{
        scenario_id: scenario_id_of(row),
        title: fetch_key(row, :title) || scenario_id_of(row),
        screen_id: fetch_key(row, :screen_id)
      }

      Map.update(
        acc,
        sig.key,
        %{key: sig.key, kind: sig.kind, summary: sig.summary, scenarios: [entry]},
        fn existing -> %{existing | scenarios: [entry | existing.scenarios]} end
      )
    end)
    |> Map.values()
    |> Enum.map(fn g ->
      scenarios = Enum.reverse(g.scenarios)
      %{g | scenarios: scenarios} |> Map.put(:count, length(scenarios))
    end)
    |> Enum.sort_by(fn g -> {-g.count, g.key} end)
    |> Enum.take(@max_failure_groups)
  end

  def group_failures(_), do: []

  @doc "Computes a deterministic failure group key for a single failing scenario."
  @spec failure_group_key(map()) :: String.t() | nil
  def failure_group_key(row) when is_map(row) do
    if normalize_state(fetch_key(row, :status)) == :fail do
      failure_signature(row).key
    else
      nil
    end
  end

  def failure_group_key(_), do: nil

  # --- Private Helpers ----------------------------------------------------

  defp fetch_pillar(map, atom_key) do
    Map.get(map, atom_key) || Map.get(map, Atom.to_string(atom_key))
  end

  defp normalize_pillar_entry(nil), do: %{state: :unassessed, reason: nil}

  defp normalize_pillar_entry(state) when is_atom(state) or is_binary(state) do
    %{state: normalize_state(state), reason: nil}
  end

  defp normalize_pillar_entry(%{} = map) do
    state = normalize_state(fetch_key(map, :state) || fetch_key(map, :status))
    reason = fetch_key(map, :reason) || fetch_key(map, :summary)

    map
    |> Map.put(:state, state)
    |> Map.put(:reason, reason)
  end

  defp normalize_pillar_entry(_), do: %{state: :unassessed, reason: nil}

  defp normalize_state(:pass), do: :pass
  defp normalize_state("pass"), do: :pass
  defp normalize_state("passed"), do: :pass
  defp normalize_state(:fail), do: :fail
  defp normalize_state("fail"), do: :fail
  defp normalize_state("failed"), do: :fail
  defp normalize_state(:error), do: :error
  defp normalize_state("error"), do: :error
  defp normalize_state(_), do: :unassessed

  defp normalize_scenario_status(explicit, pillars_map) do
    case explicit do
      s when s in [:error, "error"] ->
        :error

      _ ->
        graded = grade_pillars(pillars_map)

        case {normalize_state(explicit), graded.status} do
          {:fail, _} -> :fail
          {_, :fail} -> :fail
          {_, :error} -> :error
          {:pass, :pass} -> :pass
          _ -> :unassessed
        end
    end
  end

  defp same_capture?(detail, preview) do
    selected = fetch_key(detail, :selected_capture) || fetch_key(detail, :capture_rel_path)
    kind = fetch_key(detail, :capture_selection)
    preview_name = fetch_key(preview, :name)

    kind != :contact_sheet and
      is_binary(selected) and selected != "" and
      is_binary(preview_name) and preview_name == selected
  end

  defp visual_grade(detail) do
    pillars = fetch_key(detail, :pillars) || fetch_key(detail, :pillars_json)

    case pillars do
      %{} -> Map.get(pillars, :visual) || Map.get(pillars, "visual")
      _ -> nil
    end
  end

  defp bound_capture?(detail, grade) do
    selected = fetch_key(detail, :selected_capture) || fetch_key(detail, :capture_rel_path)
    capture = fetch_key(grade, :capture)
    is_binary(capture) and capture != "" and capture == selected
  end

  defp in_bounds?(pin, width, height) when is_map(pin) do
    x = fetch_key(pin, :x)
    y = fetch_key(pin, :y)
    is_number(x) and is_number(y) and x >= 0 and y >= 0 and x < width and y < height
  end

  defp in_bounds?(_, _, _), do: false

  defp latest_run_status(entry) do
    case fetch_key(entry, :latest_run) do
      %{} = run -> fetch_key(run, :status)
      _ -> nil
    end
  end

  defp latest_run_id(entry) do
    case fetch_key(entry, :latest_run) do
      %{} = run -> fetch_key(run, :id)
      _ -> nil
    end
  end

  defp suite_severity_rank("failed"), do: 0
  defp suite_severity_rank("error"), do: 1
  defp suite_severity_rank("unassessed"), do: 2
  defp suite_severity_rank("running"), do: 3
  defp suite_severity_rank("queued"), do: 4
  defp suite_severity_rank("passed"), do: 5
  defp suite_severity_rank("cancelled"), do: 6
  defp suite_severity_rank(_), do: 7

  defp scenario_id_of(row), do: fetch_key(row, :scenario_id) || fetch_key(row, :id)

  defp failure_signature(row) do
    errors = fetch_key(row, :console_errors_json) || fetch_key(row, :console_errors) || []

    cond do
      http_err = find_http_error(errors) ->
        status = fetch_key(http_err, :status)
        path = sanitize_path(fetch_key(http_err, :url) || fetch_key(http_err, :path) || "/")
        key = truncate_bytes("http:#{status}:#{path}", @max_key_bytes)

        %{
          key: key,
          kind: :http,
          summary: truncate_bytes("HTTP #{status} on #{path}", @max_summary_bytes)
        }

      msg = first_console_message(errors) ->
        slug = slugify_sig(msg)
        key = truncate_bytes("console:#{slug}", @max_key_bytes)
        %{key: key, kind: :console, summary: truncate_bytes(msg, @max_summary_bytes)}

      true ->
        route = sanitize_path(fetch_key(row, :route) || "/")
        pillar = primary_failing_pillar(row)
        key = truncate_bytes("route:#{route}:#{pillar}", @max_key_bytes)

        %{
          key: key,
          kind: :pillar,
          summary: truncate_bytes("#{pillar} failure on #{route}", @max_summary_bytes)
        }
    end
  end

  defp find_http_error(errors) when is_list(errors) do
    Enum.find(errors, fn
      %{} = e ->
        status = fetch_key(e, :status)
        is_integer(status) and status >= 400

      _ ->
        false
    end)
  end

  defp find_http_error(_), do: nil

  defp first_console_message(errors) when is_list(errors) do
    Enum.find_value(errors, fn
      %{} = e ->
        case fetch_key(e, :message) || fetch_key(e, :text) do
          m when is_binary(m) and m != "" -> String.trim(m)
          _ -> nil
        end

      m when is_binary(m) and m != "" ->
        String.trim(m)

      _ ->
        nil
    end)
  end

  defp first_console_message(_), do: nil

  defp primary_failing_pillar(row) do
    pillars = fetch_key(row, :pillars_json) || fetch_key(row, :pillars) || %{}

    case grade_pillars(pillars).failing_pillars do
      [first | _] -> Atom.to_string(first)
      [] -> "functional"
    end
  end

  defp sanitize_path(url_or_path) when is_binary(url_or_path) do
    path =
      case URI.parse(url_or_path) do
        %URI{path: p} when is_binary(p) and p != "" -> p
        _ -> url_or_path
      end

    path
    |> String.replace(~r/\b[0-9a-f]{8,}\b/i, ":id")
    |> String.replace(~r/\/\d+(?=\/|$)/, "/:id")
  end

  defp sanitize_path(_), do: "/"

  defp slugify_sig(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
    |> case do
      "" -> "error"
      slug -> slug
    end
  end

  defp truncate_bytes(str, max) when byte_size(str) <= max, do: str

  defp truncate_bytes(str, max) do
    str
    |> String.slice(0, max)
    |> String.trim_trailing()
  end

  defp fetch_key(map, atom_key) when is_map(map) do
    case Map.fetch(map, atom_key) do
      {:ok, val} -> val
      :error -> Map.get(map, Atom.to_string(atom_key))
    end
  end

  defp fetch_key(_, _), do: nil

  @doc false
  def pillar_atom(key) when key in @required_pillars, do: key
  def pillar_atom(key) when is_binary(key), do: Map.get(@pillar_strings, key)
  def pillar_atom(_), do: nil
end
