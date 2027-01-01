defmodule FactoryHarnessUi.Journeys.State do
  @moduledoc """
  Pure precedence, filtering, filmstrip grouping, positional step selection,
  4-lens map control, and repository-grouped refinement batch planner for
  Workspace User Journeys and Canonical Surfaces.

  Pure Elixir: reads no process, filesystem, or database state.
  """

  @type observation :: %{
          load: :pending | :ok | :unavailable,
          total: non_neg_integer(),
          scoped: non_neg_integer(),
          visible: non_neg_integer()
        }

  @type list_state ::
          :unavailable | :loading | :empty | :project_empty | :filtered_empty | :ready

  @type kind :: :journeys | :surfaces
  @type params :: %{optional(:query) => String.t() | nil, optional(:filter) => String.t() | nil}
  @type parsed_journey :: %{doc: map(), steps: [map()]}
  @type detail_read :: :invalid_id | {:ok, map(), binary()} | {:error, term()}
  @type detail_state :: {:ready, parsed_journey()} | :not_found | :unavailable | :access_lost

  @type step_selection_source :: :legacy | :position | :moved | :default | :empty
  @type step_selection_feedback ::
          :invalid_position
          | :missing_position
          | :missing_surface
          | :surface_mismatch
          | :surface_ambiguous
  @type step_selection :: %{
          step: map() | nil,
          source: step_selection_source(),
          feedback: step_selection_feedback() | nil
        }

  @type map_lens :: :reality | :polish | :intent | :build
  @type map_kind :: :live | :design
  @type map_controls :: %{
          lens: map_lens(),
          kind: map_kind(),
          viewport: {pos_integer(), pos_integer()}
        }

  @journey_filter_keys ~w(all live mixed planned hypothetical needs_polish cross_repo)
  @surface_filter_keys ~w(all needs_polish live merged planned hypothetical)
  @journey_primary_filters ~w(all live_mixed needs_polish cross_repo qa_failing uncovered)
  @surface_primary_filters ~w(all needs_polish live merged planned)
  @journey_statuses ~w(live mixed planned hypothetical)
  @surface_statuses ~w(live merged planned hypothetical)
  @live_mixed_statuses ~w(live mixed)
  @journey_query_fields ~w(id journey_id slug title actor)a
  @surface_query_fields ~w(id screen_id slug name route_pattern repository)a

  @shared_filters ~w(all live_mixed needs_polish cross_repo)
  @filmstrip_filters ~w(all live_mixed needs_polish cross_repo qa_p1)
  @filmstrip_group_titles [
    attention: "Needs attention",
    holding: "Holding",
    planned: "Not built yet"
  ]
  @planned_statuses ~w(planned hypothetical)

  @max_refinement_surfaces 16
  @surface_id_re ~r/\ASCRN-[0-9]{3,}\z/
  @journey_id_re ~r/\AJRNY-[0-9]{3,}\z/

  @map_lenses [:reality, :polish, :intent, :build]
  @map_kinds [:live, :design]
  @map_viewports [{1280, 900}, {1440, 900}, {1280, 720}, {390, 844}]
  @default_map_controls %{lens: :reality, kind: :live, viewport: {1280, 900}}
  @polish_states [:polished, :needs_polish, :planned, :in_refinement, :not_needed]
  @qa_states [:failing, :passing, :uncovered, :unassessed]
  @build_states Enum.uniq(@journey_statuses ++ @surface_statuses)
  @build_state_atoms Map.new(@build_states, fn state -> {state, String.to_atom(state)} end)

  # --- List precedence & filtering ----------------------------------------

  @spec list_state(observation()) :: list_state()
  def list_state(%{load: load, total: total, scoped: scoped, visible: visible})
      when load in [:pending, :ok, :unavailable] and is_integer(total) and total >= 0 and
             is_integer(scoped) and scoped >= 0 and is_integer(visible) and visible >= 0 and
             scoped <= total and visible <= scoped do
    cond do
      load == :unavailable -> :unavailable
      load == :pending -> :loading
      total == 0 -> :empty
      scoped == 0 -> :project_empty
      visible == 0 -> :filtered_empty
      true -> :ready
    end
  end

  def list_state(_observation), do: :unavailable

  @spec filter_items([map()], kind(), params()) :: [map()]
  def filter_items(items, kind, params)
      when is_list(items) and kind in [:journeys, :surfaces] and is_map(params) do
    query = normalize_query(Map.get(params, :query))
    filter = Map.get(params, :filter) || "all"

    Enum.filter(items, fn item ->
      is_map(item) and matches_filter?(item, kind, filter) and
        matches_query?(item, query_fields(kind), query)
    end)
  end

  def filter_items(_items, _kind, _params), do: []

  @spec filter_counts([map()], kind()) :: %{String.t() => non_neg_integer()}
  def filter_counts(items, kind) when is_list(items) and kind in [:journeys, :surfaces] do
    for filter <- filter_keys(kind), into: %{} do
      {filter, length(filter_items(items, kind, %{query: "", filter: filter}))}
    end
  end

  def filter_counts(_items, _kind), do: %{}

  @spec primary_filter_counts([map()], kind(), map() | nil) ::
          %{String.t() => non_neg_integer() | nil}
  def primary_filter_counts(items, kind, coverage \\ nil)

  def primary_filter_counts(items, kind, coverage)
      when is_list(items) and kind in [:journeys, :surfaces] do
    for filter <- primary_filter_keys(kind), into: %{} do
      {filter, primary_filter_count(items, kind, filter, coverage)}
    end
  end

  def primary_filter_counts(_items, _kind, _coverage), do: %{}

  # --- Canonical IDs & target resolution ----------------------------------

  @spec canonical_surface_id(term()) :: String.t() | nil
  def canonical_surface_id(row) when is_map(row) do
    [Map.get(row, :screen_id), Map.get(row, "screen_id"), Map.get(row, :id), Map.get(row, "id")]
    |> Enum.find_value(fn
      value when is_binary(value) -> if canonical_surface_id?(value), do: value
      _other -> nil
    end)
  end

  def canonical_surface_id(_row), do: nil

  @spec canonical_surface_id?(term()) :: boolean()
  def canonical_surface_id?(value) when is_binary(value),
    do: byte_size(value) <= 32 and Regex.match?(@surface_id_re, value)

  def canonical_surface_id?(_value), do: false

  @spec canonical_journey_id?(term()) :: boolean()
  def canonical_journey_id?(value) when is_binary(value),
    do: byte_size(value) <= 32 and Regex.match?(@journey_id_re, value)

  def canonical_journey_id?(_value), do: false

  @spec flagged_surface_ids(term()) :: [String.t()]
  def flagged_surface_ids(surfaces) when is_list(surfaces) do
    surfaces
    |> Enum.filter(&(is_map(&1) and row_polish_state(&1) == "needs_polish"))
    |> Enum.map(&canonical_surface_id/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  def flagged_surface_ids(_surfaces), do: []

  @spec flagged_count(term(), term()) :: non_neg_integer() | nil
  def flagged_count(surfaces, :ok), do: length(flagged_surface_ids(surfaces))
  def flagged_count(_surfaces, _load), do: nil

  @spec journey_target_surface_ids(term(), term()) :: [String.t()]
  def journey_target_surface_ids(journey, surfaces) when is_map(journey) and is_list(surfaces) do
    linked = journey_surface_ids(journey)

    ids =
      linked
      |> Enum.filter(&is_binary/1)
      |> Enum.flat_map(&resolve_linked_surface(surfaces, &1))
      |> Enum.uniq()

    flagged = flagged_surface_ids(surfaces)

    case Enum.filter(ids, &(&1 in flagged)) do
      [] -> ids
      targets -> targets
    end
  end

  def journey_target_surface_ids(_journey, _surfaces), do: []

  @spec journey_flagged_surface_ids(term(), term()) :: [String.t()]
  def journey_flagged_surface_ids(journey, surfaces)
      when is_map(journey) and is_list(surfaces) do
    flagged = flagged_surface_ids(surfaces)

    journey
    |> journey_surface_ids()
    |> Enum.filter(&is_binary/1)
    |> Enum.flat_map(&resolve_linked_surface(surfaces, &1))
    |> Enum.uniq()
    |> Enum.filter(&(&1 in flagged))
  end

  def journey_flagged_surface_ids(_journey, _surfaces), do: []

  @spec surface_target_ids(term(), term()) :: [String.t()]
  def surface_target_ids(surfaces, selector) when is_list(surfaces) and is_binary(selector) do
    case Enum.find(surfaces, &surface_matches?(&1, selector)) do
      nil -> []
      row -> List.wrap(canonical_surface_id(row))
    end
  end

  def surface_target_ids(_surfaces, _selector), do: []

  @spec surface_shared_journey_ids(term(), term(), term()) :: [String.t()]
  def surface_shared_journey_ids(journeys, surfaces, selector)
      when is_list(journeys) and is_list(surfaces) and is_binary(selector) do
    case Enum.find(surfaces, &surface_matches?(&1, selector)) do
      nil ->
        []

      row ->
        keys = surface_link_keys(row)

        journeys
        |> Enum.flat_map(fn journey ->
          links = journey_surface_ids(journey)
          if Enum.any?(links, &(&1 in keys)), do: [journey_id_of(journey)], else: []
        end)
        |> Enum.filter(&is_binary/1)
        |> Enum.uniq()
        |> Enum.sort()
    end
  end

  def surface_shared_journey_ids(_journeys, _surfaces, _selector), do: []

  # --- Repository-grouped refinement batch planner ------------------------

  @spec refinement_targets(term(), term(), keyword()) :: %{
          groups: [%{repository: String.t(), surface_ids: [String.t()]}],
          excluded: [%{surface_id: String.t(), reason: atom()}]
        }
  def refinement_targets(surfaces, surface_ids, opts \\ []) do
    bound = alias_list(Keyword.get(opts, :bound_repositories))

    rows =
      for row <- List.wrap(surfaces),
          id = canonical_surface_id(row),
          is_binary(id),
          into: %{},
          do: {id, row}

    {resolved, excluded} =
      surface_ids
      |> target_ids()
      |> Enum.reduce({[], []}, fn id, {resolved, excluded} ->
        case resolve_refinement_target(Map.get(rows, id), bound) do
          {:ok, repository} ->
            {[%{surface_id: id, repository: repository} | resolved], excluded}

          {:error, reason} ->
            {resolved, [%{surface_id: id, reason: reason} | excluded]}
        end
      end)

    %{groups: group_targets(Enum.reverse(resolved)), excluded: Enum.reverse(excluded)}
  end

  @spec refinement_plan(term(), term(), keyword()) ::
          {:ok,
           %{
             repository: String.t(),
             journey_id: String.t() | nil,
             surface_ids: [String.t()],
             excluded: [map()]
           }}
          | {:error, term()}
  def refinement_plan(surfaces, surface_ids, opts \\ []) do
    with {:ok, journey_id} <- refinement_journey_id(Keyword.get(opts, :journey_id)) do
      %{groups: groups, excluded: excluded} = refinement_targets(surfaces, surface_ids, opts)
      chosen = Keyword.get(opts, :repository)

      cond do
        groups == [] ->
          {:error, {:no_targets, excluded}}

        is_binary(chosen) ->
          case Enum.find(groups, &(&1.repository == chosen)) do
            nil -> {:error, {:invalid_repository, chosen}}
            group -> chosen_group_plan(group, groups, excluded, journey_id)
          end

        length(groups) > 1 ->
          {:error, {:choice_required, %{groups: groups, excluded: excluded}}}

        true ->
          [group] = groups
          chosen_group_plan(group, groups, excluded, journey_id)
      end
    end
  end

  @spec max_refinement_surfaces() :: pos_integer()
  def max_refinement_surfaces, do: @max_refinement_surfaces

  # --- Journey document decoding & positional step selection --------------

  @spec journey_document(binary()) :: {:ok, parsed_journey()} | {:error, :invalid_document}
  def journey_document(bytes) when is_binary(bytes) do
    case Jason.decode(bytes) do
      {:ok, doc} when is_map(doc) ->
        {:ok, %{doc: doc, steps: ordered_steps(Map.get(doc, "steps"))}}

      _other ->
        {:error, :invalid_document}
    end
  end

  def journey_document(_bytes), do: {:error, :invalid_document}

  @spec ordered_steps(term()) :: [map()]
  def ordered_steps(steps) when is_list(steps) do
    steps = Enum.filter(steps, &is_map/1)
    {ordered, unordered} = Enum.split_with(steps, &is_integer(Map.get(&1, "order")))
    Enum.sort_by(ordered, &Map.get(&1, "order")) ++ unordered
  end

  def ordered_steps(_steps), do: []

  @spec selected_step([map()], String.t() | nil) :: map() | nil
  def selected_step([], _step_param), do: nil

  def selected_step([first | _] = steps, step_param) when is_binary(step_param) do
    Enum.find(steps, first, &(Map.get(&1, "id") == step_param))
  end

  def selected_step([first | _], _step_param), do: first

  @spec select_step(term(), term()) :: step_selection()
  def select_step(steps, selection) when is_list(steps) do
    selection = if is_map(selection), do: selection, else: %{}
    step_param = Map.get(selection, :step) || Map.get(selection, "step")
    position_param = Map.get(selection, :position) || Map.get(selection, "position")
    surface_param = Map.get(selection, :surface) || Map.get(selection, "surface")

    cond do
      steps == [] ->
        %{step: nil, source: :empty, feedback: nil}

      is_binary(step_param) and step_param != "" ->
        %{
          step: Enum.find(steps, hd(steps), &(Map.get(&1, "id") == step_param)),
          source: :legacy,
          feedback: nil
        }

      true ->
        positional_step(steps, position_param, surface_param)
    end
  end

  def select_step(_steps, _selection), do: %{step: nil, source: :empty, feedback: nil}

  @spec journey_seams(term(), [map()]) :: [map()]
  def journey_seams(seam_ids, indexed_seams) when is_list(seam_ids) do
    seam_ids
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
    |> Enum.map(fn seam_id ->
      case Enum.find(List.wrap(indexed_seams), &(is_map(&1) and Map.get(&1, "id") == seam_id)) do
        nil -> %{"id" => seam_id}
        seam -> seam
      end
    end)
  end

  def journey_seams(_seam_ids, _indexed_seams), do: []

  @spec detail_state(detail_read()) :: detail_state()
  def detail_state(:invalid_id), do: :not_found
  def detail_state({:error, :not_found}), do: :not_found
  def detail_state({:error, :forbidden}), do: :access_lost

  def detail_state({:ok, _meta, bytes}) do
    case journey_document(bytes) do
      {:ok, parsed} -> {:ready, parsed}
      {:error, :invalid_document} -> :unavailable
    end
  end

  def detail_state(_read), do: :unavailable

  # --- 4-lens controls & step verdicts ------------------------------------

  @spec map_controls(term()) :: map_controls()
  def map_controls(%{} = controls) do
    %{
      lens: control_value(controls, :lens, @map_lenses, @default_map_controls.lens),
      kind: control_value(controls, :kind, @map_kinds, @default_map_controls.kind),
      viewport: control_value(controls, :viewport, @map_viewports, @default_map_controls.viewport)
    }
  end

  def map_controls(_controls), do: @default_map_controls

  @spec apply_map_control(term(), term(), term()) :: map_controls()
  def apply_map_control(controls, field, value) do
    current = map_controls(controls)

    case control_change(field, value) do
      {:ok, name, choice} -> Map.put(current, name, choice)
      :error -> current
    end
  end

  @spec step_lens(term(), map() | nil, map() | nil) :: %{
          lens: map_lens() | nil,
          state: atom() | nil,
          count: non_neg_integer() | nil,
          reference: term()
        }
  def step_lens(:reality, _step, %{} = surface) do
    %{
      lens: :reality,
      state: qa_state(Map.get(surface, :qa_status)),
      count: count_or_nil(Map.get(surface, :open_p1_count)),
      reference: Map.get(surface, :qa_latest_run)
    }
  end

  def step_lens(:reality, _step, _surface),
    do: %{lens: :reality, state: nil, count: nil, reference: nil}

  def step_lens(:polish, _step, %{} = surface) do
    case polish_state(row_polish_state(surface)) do
      nil ->
        %{lens: :polish, state: :unknown, count: nil, reference: nil}

      state ->
        %{
          lens: :polish,
          state: state,
          count: count_or_nil(Map.get(surface, :ai_triage_count)),
          reference: :canonical
        }
    end
  end

  def step_lens(:polish, step, _surface) do
    case step |> step_value("polish_state") |> polish_state() do
      nil -> %{lens: :polish, state: :unknown, count: nil, reference: nil}
      state -> %{lens: :polish, state: state, count: nil, reference: :document}
    end
  end

  def step_lens(:intent, step, surface) do
    baseline =
      row_value(surface, :design_baseline) ||
        row_value(surface, :design_package_path) ||
        step_value(step, "design_baseline")

    case baseline do
      %{} = b ->
        %{lens: :intent, state: :linked, count: nil, reference: b}

      p when is_binary(p) and p != "" ->
        %{lens: :intent, state: :linked, count: nil, reference: p}

      _other ->
        %{lens: :intent, state: :unknown, count: nil, reference: nil}
    end
  end

  def step_lens(:build, step, surface) do
    case build_status(row_value(surface, :implementation_status)) ||
           build_status(step_value(step, "status")) do
      nil -> %{lens: :build, state: :unknown, count: nil, reference: nil}
      state -> %{lens: :build, state: state, count: nil, reference: nil}
    end
  end

  def step_lens(_lens, _step, _surface),
    do: %{lens: nil, state: :unknown, count: nil, reference: nil}

  @spec flagged_step_targets([map()] | nil, [map()] | nil) :: %{
          count: non_neg_integer(),
          step_ids: [String.t()],
          surface_ids: [String.t()]
        }
  def flagged_step_targets(steps, surfaces) do
    rows = if is_list(surfaces), do: surfaces, else: []

    flagged =
      steps
      |> List.wrap()
      |> Enum.filter(&is_map/1)
      |> Enum.reduce([], fn step, acc ->
        with step_id when is_binary(step_id) and step_id != "" <- step_value(step, "id"),
             screen_id when is_binary(screen_id) <- step_screen_id(step),
             %{} = row <- Enum.find(rows, &surface_matches?(&1, screen_id)),
             true <- row_polish_state(row) == "needs_polish" do
          [{step_id, canonical_surface_id(row) || screen_id} | acc]
        else
          _other -> acc
        end
      end)

    step_ids = flagged |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> Enum.reverse()
    surface_ids = flagged |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> Enum.reverse()
    %{count: length(step_ids), step_ids: step_ids, surface_ids: surface_ids}
  end

  # --- Filmstrips view model ----------------------------------------------

  @spec filmstrip_view(term()) :: :filmstrips | :table | :map
  def filmstrip_view("table"), do: :table
  def filmstrip_view("map"), do: :map
  def filmstrip_view(_value), do: :filmstrips

  @spec filmstrip_filter_keys() :: [String.t()]
  def filmstrip_filter_keys, do: @filmstrip_filters

  @spec translate_filter(:filmstrips | :table | :map, term()) :: String.t()
  def translate_filter(:filmstrips, filter) when filter in @filmstrip_filters, do: filter
  def translate_filter(:filmstrips, _filter), do: "all"
  def translate_filter(:map, filter) when filter in @shared_filters, do: filter
  def translate_filter(:map, _filter), do: "all"
  def translate_filter(:table, filter) when filter in @shared_filters, do: filter
  def translate_filter(:table, filter) when filter in @filmstrip_filters, do: "all"
  def translate_filter(:table, filter) when is_binary(filter), do: filter
  def translate_filter(_view, _filter), do: "all"

  @spec filmstrip([map()], [map()], params(), map() | nil) :: %{
          entries: [map()],
          groups: [map()],
          visible: non_neg_integer(),
          counts: %{String.t() => non_neg_integer() | nil},
          frames: [map()]
        }
  def filmstrip(journeys, surfaces, params, coverage \\ nil) do
    if is_list(journeys) and is_list(surfaces) and is_map(params) do
      surfaces = Enum.filter(surfaces, &is_map/1)
      scoped = Enum.filter(journeys, &is_map/1)
      query = Map.get(params, :query)
      filter = Map.get(params, :filter) || "all"
      searched = filter_items(scoped, :journeys, %{query: query, filter: "all"})
      entries = Enum.map(searched, &filmstrip_entry(&1, surfaces, scoped))
      counts = filmstrip_counts(entries, coverage)
      visible = Enum.filter(entries, &filmstrip_matches?(&1, filter))
      groups = filmstrip_groups(visible)

      %{
        entries: visible,
        groups: groups,
        visible: length(visible),
        counts: counts,
        frames: filmstrip_capture_frames(groups)
      }
    else
      %{
        entries: [],
        groups: [],
        visible: 0,
        counts: filmstrip_counts([], nil),
        frames: []
      }
    end
  end

  # --- Private helpers ----------------------------------------------------

  defp filmstrip_entry(journey, surfaces, scoped) do
    status = journey_status_of(journey)
    planned? = status in @planned_statuses
    frames = filmstrip_frames(journey, surfaces, scoped)
    flagged = if planned?, do: [], else: frame_flagged_surface_ids(frames)
    p1 = count_or_nil(Map.get(journey, :open_p1_count))
    seam_count = Map.get(journey, :seam_count, 0) || 0

    entry = %{
      id: journey_id_of(journey),
      slug: Map.get(journey, :slug),
      title: Map.get(journey, :title),
      actor: Map.get(journey, :actor),
      status: status,
      planned?: planned?,
      steps_count:
        Map.get(journey, :step_count) || Map.get(journey, :steps_count) || length(frames),
      seam_count: seam_count,
      p1_count: p1,
      p1_positive?: positive_integer?(p1),
      flagged_count: length(flagged),
      flagged_surface_ids: flagged,
      frames: frames,
      continues_in: filmstrip_continues_in(journey, scoped),
      qa: %{
        status: Map.get(journey, :qa_status),
        latest_run: Map.get(journey, :qa_latest_run),
        scenario_count: Map.get(journey, :qa_scenario_count)
      }
    }

    Map.put(entry, :group, filmstrip_group(entry))
  end

  defp filmstrip_group(entry) do
    cond do
      entry.planned? -> :planned
      entry.p1_positive? or entry.flagged_count > 0 -> :attention
      true -> :holding
    end
  end

  defp filmstrip_frames(journey, surfaces, scoped) do
    journey
    |> journey_surface_ids()
    |> Enum.filter(&is_binary/1)
    |> Enum.with_index(1)
    |> Enum.map(fn {source, position} ->
      filmstrip_frame(source, position, surfaces, scoped, journey)
    end)
  end

  defp filmstrip_frame(source, position, surfaces, scoped, journey) do
    row = Enum.find(surfaces, &surface_matches?(&1, source))
    canonical = canonical_surface_id(row)
    polish = polish_state(row_polish_state(row))

    %{
      position: position,
      source: source,
      surface_id: canonical,
      slug: row_value(row, :slug),
      repository: row_value(row, :repository),
      link?: is_binary(canonical),
      capture?: is_binary(canonical),
      has_live_capture?: is_binary(row_value(row, :live_capture_path)),
      has_design_capture?:
        is_binary(row_value(row, :design_capture_path)) or
          is_binary(row_value(row, :design_package_path)),
      name: filmstrip_frame_name(row, source),
      route: row_value(row, :route_pattern),
      polish: polish,
      state_label: filmstrip_state_label(polish),
      shared: filmstrip_shared_ids(scoped, surfaces, journey, canonical)
    }
  end

  defp filmstrip_frame_name(%{} = row, source) do
    case Map.get(row, :name) do
      name when is_binary(name) and name != "" -> name
      _other -> source
    end
  end

  defp filmstrip_frame_name(_row, source), do: source

  defp filmstrip_state_label(:needs_polish), do: "Needs polish"
  defp filmstrip_state_label(:polished), do: "Polished"
  defp filmstrip_state_label(:planned), do: "Planned"
  defp filmstrip_state_label(:in_refinement), do: "In refinement"
  defp filmstrip_state_label(:not_needed), do: "Not needed"
  defp filmstrip_state_label(_state), do: "Polish unknown"

  defp filmstrip_shared_ids(_scoped, _surfaces, _journey, nil), do: []

  defp filmstrip_shared_ids(scoped, surfaces, journey, canonical) do
    id = journey_id_of(journey)

    scoped
    |> Enum.filter(&(journey_id_of(&1) != id))
    |> Enum.filter(&filmstrip_links_canonical?(&1, surfaces, canonical))
    |> Enum.map(&journey_id_of/1)
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp filmstrip_links_canonical?(journey, surfaces, canonical) do
    journey
    |> journey_surface_ids()
    |> Enum.any?(fn selector ->
      is_binary(selector) and
        (selector == canonical or canonical in resolve_linked_surface(surfaces, selector))
    end)
  end

  defp frame_flagged_surface_ids(frames) do
    frames
    |> Enum.filter(&(&1.capture? and &1.polish == :needs_polish))
    |> Enum.map(& &1.surface_id)
    |> Enum.uniq()
  end

  defp filmstrip_continues_in(journey, scoped) do
    titles = Map.new(scoped, fn row -> {journey_id_of(row), Map.get(row, :title)} end)

    raw_ids =
      List.wrap(Map.get(journey, :continues_in_json) || Map.get(journey, :continues_in)) ++
        continues_in_raw(Map.get(journey, :raw))

    raw_ids
    |> Enum.filter(&(is_binary(&1) and Map.has_key?(titles, &1)))
    |> Enum.uniq()
    |> Enum.map(&%{id: &1, title: Map.get(titles, &1)})
  end

  defp continues_in_raw(%{"continues_in" => ids}) when is_list(ids),
    do: Enum.filter(ids, &is_binary/1)

  defp continues_in_raw(_raw), do: []

  defp filmstrip_matches?(_entry, "all"), do: true
  defp filmstrip_matches?(entry, "live_mixed"), do: entry.status in @live_mixed_statuses
  defp filmstrip_matches?(entry, "needs_polish"), do: entry.flagged_count > 0
  defp filmstrip_matches?(entry, "cross_repo"), do: entry.seam_count > 0
  defp filmstrip_matches?(entry, "qa_p1"), do: entry.p1_positive? == true
  defp filmstrip_matches?(_entry, _filter), do: true

  defp filmstrip_counts(entries, coverage) do
    counts =
      for filter <- @filmstrip_filters, into: %{} do
        {filter, Enum.count(entries, &filmstrip_matches?(&1, filter))}
      end

    Map.put(counts, "qa_p1", filmstrip_qa_p1_count(counts["qa_p1"], coverage))
  end

  defp filmstrip_qa_p1_count(count, coverage) do
    if positive_integer?(count) or complete_qa_coverage?(coverage), do: count
  end

  defp filmstrip_groups(visible) do
    attention =
      visible |> Enum.filter(&(&1.group == :attention)) |> Enum.sort_by(&attention_rank/1)

    holding = Enum.filter(visible, &(&1.group == :holding))
    planned = Enum.filter(visible, &(&1.group == :planned))

    [
      filmstrip_group_row(:attention, attention, filmstrip_attention_copy(attention)),
      filmstrip_group_row(:holding, holding, filmstrip_holding_copy(holding)),
      filmstrip_group_row(
        :planned,
        planned,
        "Planned or hypothetical · designs only, nothing live to verify"
      )
    ]
    |> Enum.reject(&(&1.entries == []))
  end

  defp filmstrip_holding_copy(entries) do
    if Enum.all?(entries, &filmstrip_holding_supported?/1) do
      "Polished and passing"
    else
      "No open P1s or flagged screens"
    end
  end

  defp filmstrip_holding_supported?(entry) do
    entry.qa.status == :passing and entry.frames != [] and
      Enum.all?(entry.frames, &(&1.polish == :polished))
  end

  defp filmstrip_group_row(key, entries, description) do
    %{
      key: key,
      title: Keyword.fetch!(@filmstrip_group_titles, key),
      description: description,
      count: length(entries),
      entries: entries
    }
  end

  defp attention_rank(entry) do
    {-max(entry.p1_count || 0, 0), -entry.flagged_count, entry.id || ""}
  end

  defp filmstrip_attention_copy(entries) do
    p1_journeys = Enum.count(entries, & &1.p1_positive?)

    flagged_screens =
      entries
      |> Enum.flat_map(& &1.flagged_surface_ids)
      |> Enum.uniq()
      |> length()

    "#{count_copy(p1_journeys, "journey")} with P1s · #{count_copy(flagged_screens, "screen")} need polish"
  end

  defp count_copy(1, noun), do: "1 #{noun}"
  defp count_copy(n, noun), do: "#{n} #{noun}s"

  defp filmstrip_capture_frames(groups) do
    groups
    |> Enum.flat_map(& &1.entries)
    |> Enum.flat_map(& &1.frames)
    |> Enum.filter(& &1.capture?)
    |> Enum.uniq_by(& &1.surface_id)
    |> Enum.map(&%{key: &1.surface_id, position: &1.position, name: &1.name})
  end

  defp primary_filter_count(items, :surfaces, "all", _coverage),
    do: count_canonical_surfaces(items)

  defp primary_filter_count(items, :surfaces, filter, _coverage) do
    items |> filter_items(:surfaces, %{query: "", filter: filter}) |> count_canonical_surfaces()
  end

  defp primary_filter_count(items, _kind, "all", _coverage), do: length(items)

  defp primary_filter_count(items, kind, filter, coverage)
       when filter in ["qa_failing", "uncovered"] do
    count = length(filter_items(items, kind, %{query: "", filter: filter}))
    if positive_integer?(count) or complete_qa_coverage?(coverage), do: count
  end

  defp primary_filter_count(items, kind, filter, _coverage) do
    length(filter_items(items, kind, %{query: "", filter: filter}))
  end

  defp count_canonical_surfaces(rows) do
    rows |> Enum.uniq_by(&(canonical_surface_id(&1) || {:row, &1})) |> length()
  end

  defp complete_qa_coverage?(%{qa: :complete}), do: true
  defp complete_qa_coverage?(_coverage), do: false

  defp primary_filter_keys(:journeys), do: @journey_primary_filters
  defp primary_filter_keys(:surfaces), do: @surface_primary_filters

  defp filter_keys(:journeys), do: @journey_filter_keys
  defp filter_keys(:surfaces), do: @surface_filter_keys

  defp query_fields(:journeys), do: @journey_query_fields
  defp query_fields(:surfaces), do: @surface_query_fields

  defp normalize_query(query) when is_binary(query),
    do: query |> String.trim() |> String.downcase()

  defp normalize_query(_query), do: ""

  defp matches_query?(_item, _fields, ""), do: true

  defp matches_query?(item, fields, query) do
    Enum.any?(fields, fn field ->
      case Map.get(item, field) do
        value when is_binary(value) -> String.contains?(String.downcase(value), query)
        _other -> false
      end
    end)
  end

  defp matches_filter?(item, :journeys, filter) when is_binary(filter) do
    status = journey_status_of(item)

    case filter do
      "all" -> true
      "needs_polish" -> positive_integer?(Map.get(item, :needs_polish_count))
      "cross_repo" -> positive_integer?(Map.get(item, :seam_count))
      "live_mixed" -> status in @live_mixed_statuses
      "qa_failing" -> Map.get(item, :qa_failing?) == true
      "uncovered" -> Map.get(item, :qa_uncovered?) == true
      s when s in @journey_statuses -> status == s
      _unknown -> true
    end
  end

  defp matches_filter?(item, :surfaces, filter) when is_binary(filter) do
    case filter do
      "all" -> true
      "needs_polish" -> row_polish_state(item) == "needs_polish"
      s when s in @surface_statuses -> Map.get(item, :implementation_status) == s
      _unknown -> true
    end
  end

  defp matches_filter?(_item, _kind, _filter), do: true

  defp positional_step(steps, position_param, surface_param) do
    first = hd(steps)
    hint = surface_hint(surface_param)

    case parse_step_position(position_param, length(steps)) do
      {:ok, position} ->
        target = Enum.at(steps, position - 1)

        if is_binary(hint) and step_matches_hint?(target, hint) do
          %{step: target, source: :position, feedback: nil}
        else
          hint_fallback(steps, first, hint)
        end

      :error ->
        feedback =
          cond do
            not is_nil(position_param) -> :invalid_position
            is_binary(hint) -> :missing_position
            true -> nil
          end

        %{step: first, source: :default, feedback: feedback}
    end
  end

  defp hint_fallback(_steps, first, nil),
    do: %{step: first, source: :default, feedback: :missing_surface}

  defp hint_fallback(steps, first, hint) do
    case Enum.filter(steps, &step_matches_hint?(&1, hint)) do
      [step] -> %{step: step, source: :moved, feedback: nil}
      [_, _ | _] -> %{step: first, source: :default, feedback: :surface_ambiguous}
      [] -> %{step: first, source: :default, feedback: :surface_mismatch}
    end
  end

  defp step_matches_hint?(step, hint) do
    Map.get(step, "surface_id") == hint or Map.get(step, "screen_id") == hint
  end

  defp surface_hint(value) when is_binary(value) and value != "", do: value
  defp surface_hint(_value), do: nil

  defp parse_step_position(value, count) when is_binary(value) do
    if Regex.match?(~r/\A[0-9]+\z/, value) do
      case Integer.parse(value) do
        {position, ""} when position >= 1 and position <= count -> {:ok, position}
        _other -> :error
      end
    else
      :error
    end
  end

  defp parse_step_position(position, count)
       when is_integer(position) and position >= 1 and position <= count,
       do: {:ok, position}

  defp parse_step_position(_value, _count), do: :error

  defp resolve_refinement_target(nil, _bound), do: {:error, :stale_target}

  defp resolve_refinement_target(row, bound) do
    repos =
      (List.wrap(Map.get(row, :repositories)) ++ List.wrap(Map.get(row, :repository)))
      |> Enum.filter(&(is_binary(&1) and &1 != ""))
      |> Enum.uniq()

    cond do
      repos == [] ->
        {:error, :unbound_repository}

      bound == [] ->
        case repos do
          [repo] -> {:ok, repo}
          _many -> {:error, :ambiguous_repository}
        end

      true ->
        case Enum.filter(repos, &(&1 in bound)) do
          [repo] -> {:ok, repo}
          [] -> {:error, :unbound_repository}
          _many -> {:error, :ambiguous_repository}
        end
    end
  end

  defp chosen_group_plan(group, groups, excluded, journey_id) do
    others =
      groups
      |> Enum.reject(&(&1.repository == group.repository))
      |> Enum.flat_map(fn other ->
        Enum.map(other.surface_ids, &%{surface_id: &1, reason: :unselected_repository})
      end)

    excluded = excluded ++ others

    if length(group.surface_ids) <= @max_refinement_surfaces do
      {:ok,
       %{
         repository: group.repository,
         journey_id: journey_id,
         surface_ids: group.surface_ids,
         excluded: excluded
       }}
    else
      {:error,
       {:subset_required,
        %{
          repository: group.repository,
          count: length(group.surface_ids),
          surface_ids: group.surface_ids,
          excluded: excluded
        }}}
    end
  end

  defp refinement_journey_id(nil), do: {:ok, nil}

  defp refinement_journey_id(value) when is_binary(value) do
    if canonical_journey_id?(value), do: {:ok, value}, else: {:error, :invalid_journey_id}
  end

  defp refinement_journey_id(_), do: {:error, :invalid_journey_id}

  defp group_targets(resolved) do
    Enum.reduce(resolved, [], fn %{repository: repository, surface_id: id}, groups ->
      case Enum.find_index(groups, &(&1.repository == repository)) do
        nil -> groups ++ [%{repository: repository, surface_ids: [id]}]
        index -> List.update_at(groups, index, &%{&1 | surface_ids: &1.surface_ids ++ [id]})
      end
    end)
  end

  defp resolve_linked_surface(surfaces, selector) do
    case Enum.find(surfaces, &surface_matches?(&1, selector)) do
      nil -> []
      row -> List.wrap(canonical_surface_id(row))
    end
  end

  defp surface_matches?(row, selector) when is_map(row) do
    Map.get(row, :id) == selector or Map.get(row, :screen_id) == selector or
      Map.get(row, :slug) == selector
  end

  defp surface_matches?(_row, _selector), do: false

  defp surface_link_keys(row) do
    [Map.get(row, :id), Map.get(row, :screen_id), Map.get(row, :slug), canonical_surface_id(row)]
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
  end

  defp journey_surface_ids(journey) do
    Map.get(journey, :surface_ids) || Map.get(journey, :surface_ids_json) || []
  end

  defp journey_id_of(journey), do: Map.get(journey, :journey_id) || Map.get(journey, :id)

  defp journey_status_of(journey),
    do: Map.get(journey, :implementation_status) || Map.get(journey, :status)

  defp row_polish_state(%{} = row),
    do: Map.get(row, :polish_state) || Map.get(row, "polish_state")

  defp row_polish_state(_), do: nil

  defp control_change(:lens, value) when value in @map_lenses, do: {:ok, :lens, value}
  defp control_change(:kind, value) when value in @map_kinds, do: {:ok, :kind, value}
  defp control_change(:viewport, value) when value in @map_viewports, do: {:ok, :viewport, value}
  defp control_change(_field, _value), do: :error

  defp control_value(controls, field, allowed, default) do
    value = Map.get(controls, field)
    if value in allowed, do: value, else: default
  end

  defp polish_state(state) when state in @polish_states, do: state

  defp polish_state(state) when is_binary(state),
    do: Enum.find(@polish_states, &(Atom.to_string(&1) == state))

  defp polish_state(_), do: nil

  defp qa_state(state) when state in @qa_states, do: state
  defp qa_state(_), do: nil

  defp build_status(status) when is_binary(status), do: Map.get(@build_state_atoms, status)
  defp build_status(_), do: nil

  defp step_screen_id(step) do
    step_value(step, "screen_id") || step_value(step, "surface_id")
  end

  defp step_value(%{} = step, key), do: Map.get(step, key)
  defp step_value(_, _), do: nil

  defp row_value(%{} = row, key), do: Map.get(row, key)
  defp row_value(_, _), do: nil

  defp count_or_nil(count) when is_integer(count) and count >= 0, do: count
  defp count_or_nil(_), do: nil

  defp positive_integer?(value), do: is_integer(value) and value > 0
  defp alias_list(aliases) when is_list(aliases), do: Enum.filter(aliases, &is_binary/1)
  defp alias_list(_), do: []
  defp target_ids(ids) when is_list(ids), do: ids |> Enum.filter(&is_binary/1) |> Enum.uniq()
  defp target_ids(_), do: []
end
