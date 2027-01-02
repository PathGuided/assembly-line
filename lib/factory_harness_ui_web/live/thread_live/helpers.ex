defmodule FactoryHarnessUiWeb.ThreadLive.Helpers do
  @moduledoc """
  Pure formatting, parsing, and view-model helpers for `FactoryHarnessUiWeb.ThreadLive`.
  """

  alias FactoryHarnessUi.{ModelCatalog, Models, PlannerSelection, SpecSkills}
  alias FactoryHarnessUi.Runtime.{GitPr, VerificationServer}
  alias FactoryHarnessUi.Threads.{Message, Run, Thread}
  alias FactoryHarnessUiWeb.Markdown

  @planner_options [
    {"Claude Code", "claude"},
    {"Codex", "codex"},
    {"Antigravity", "agy"}
  ]

  def planner_options, do: @planner_options

  @doc """
  Returns the speakable summary for an eligible saved planner reply, or `nil`.

  Eligibility is decided only from the saved row: a persisted planner chat
  message with a positive integer id, map metadata, an integer `0` exit code,
  no non-nil `run_id`, and no handoff event. No storage read is performed.
  """
  def readback_summary(
        %Message{id: id, role: "planner", kind: "chat", metadata: metadata} = message
      )
      when is_integer(id) and id > 0 and is_map(metadata) do
    exit_code = Map.get(metadata, "exit_code")
    run_id = Map.get(metadata, "run_id")

    cond do
      not (is_integer(exit_code) and exit_code == 0) ->
        nil

      Map.has_key?(metadata, "run_id") and not is_nil(run_id) ->
        nil

      Map.get(metadata, "event") == "handoff" ->
        nil

      true ->
        Markdown.spoken_summary(message.body)
    end
  end

  def readback_summary(_), do: nil

  @doc "Route to the Models page for a workspace, keeping an open thread."
  def models_path(nil, _thread), do: "/models"

  def models_path(workspace, %{id: thread_id}) do
    "/models?workspace_id=#{workspace.id}&thread_id=#{thread_id}"
  end

  def models_path(workspace, _thread) do
    "/models?workspace_id=#{workspace.id}"
  end

  def builder_options(current_value \\ nil) do
    Models.select_options(current_value)
  end

  def reviewer_options(current_value \\ nil) do
    Models.select_options(current_value)
  end

  @doc """
  The legacy bare options, kept for compatibility. The planner menu
  itself is built from the model catalog (see `planner_menu_groups/2`).
  """
  def planner_options(_selected, _catalog), do: @planner_options

  @doc "Menu groups for the shared planner select (see ModelCatalog.menu_groups/2)."
  def planner_menu_groups(selected, catalog \\ nil) do
    ModelCatalog.menu_groups(selected, catalog)
  end

  def planner_harness_label(value), do: PlannerSelection.harness_name(value)

  @doc """
  Label for a stored planner value without catalog knowledge: the model
  when one is named, otherwise "Default model · <Harness>" because the
  harness default cannot be determined here.
  """
  def planner_label(value) do
    selection = PlannerSelection.parse!(value)

    case selection.model do
      nil -> "Default model · " <> PlannerSelection.harness_name(selection.harness)
      model -> planner_model_display_name(selection.harness, model)
    end
  end

  @doc """
  Catalog-aware planner label. A named model shows its catalog label
  (falling back to a derived name); a bare value shows the default
  model's name when the catalog reports it, else
  "Default model · <Harness>".
  """
  def planner_model_label(value, catalog \\ nil)

  def planner_model_label(value, nil) do
    planner_label(value)
  end

  def planner_model_label(value, catalog) do
    selection = PlannerSelection.parse!(value)
    entry = catalog_entry(catalog, selection.harness)

    case selection.model do
      nil ->
        case entry[:default_model] do
          %{label: label} when is_binary(label) and label != "" -> label
          _ -> "Default model · " <> PlannerSelection.harness_name(selection.harness)
        end

      model ->
        case Enum.find(entry[:models] || [], &(&1.id == model)) do
          %{label: label} -> label
          nil -> planner_model_display_name(selection.harness, model)
        end
    end
  end

  @doc "Model label plus harness, e.g. Opus · Claude Code (where space allows)."
  def planner_label_with_harness(value, catalog \\ nil) do
    selection = PlannerSelection.parse!(value)
    label = planner_model_label(value, catalog)

    if String.starts_with?(label, "Default model ·") do
      label
    else
      label <> " · " <> PlannerSelection.harness_name(selection.harness)
    end
  end

  @doc "Two-letter monogram for the compact planner chip."
  def planner_short_badge(value, catalog \\ nil) do
    selection = PlannerSelection.parse!(value)
    label = planner_model_label(value, catalog)

    cond do
      String.starts_with?(label, "Default model") ->
        case selection.harness do
          "claude" -> "CC"
          "codex" -> "CX"
          "agy" -> "AG"
          "pi" -> "PI"
          other -> other |> String.slice(0, 2) |> String.upcase()
        end

      true ->
        # Preset workhorse models keep their canonical badges (HY, DS, ...).
        case Models.find(workhorse_tail(selection)) do
          %{badge: badge} -> badge
          _ -> monogram_for(label)
        end
    end
  end

  defp workhorse_tail(%{harness: "pi", model: model}) when is_binary(model) do
    String.replace_prefix(model, "openrouter/", "")
  end

  defp workhorse_tail(_selection), do: nil

  defp monogram_for(label) do
    words =
      label
      |> String.replace(~r/[^A-Za-z0-9]+/u, " ")
      |> String.split(~r/\s+/, trim: true)

    case words do
      [] -> "AI"
      [single] -> single |> String.slice(0, 2) |> String.upcase()
      [first, second | _] -> (String.first(first) <> String.first(second)) |> String.upcase()
    end
  end

  defp planner_model_display_name("pi", model) do
    tail = String.replace_prefix(model, "openrouter/", "")

    case Models.find(tail) do
      %{short_label: label} -> label
      _ -> ModelCatalog.humanize_model_id(tail)
    end
  end

  defp planner_model_display_name(_harness, model) do
    ModelCatalog.humanize_model_id(model)
  end

  @doc "Catalog entry for a harness from a snapshot map (defaults when absent)."
  def model_catalog_entry(catalog, harness), do: catalog_entry(catalog, harness)

  defp catalog_entry(catalog, harness) when is_map(catalog) do
    harnesses = catalog[:harnesses] || catalog["harnesses"] || catalog

    entry =
      cond do
        is_map(harnesses) and Map.has_key?(harnesses, harness) ->
          harnesses[harness]

        is_map(harnesses) and Map.has_key?(harnesses, safe_atom(harness)) ->
          harnesses[safe_atom(harness)]

        true ->
          nil
      end

    case entry do
      %{} = raw -> normalize_catalog_entry(harness, raw)
      _ -> ModelCatalog.default_entry(harness)
    end
  end

  defp catalog_entry(_catalog, harness), do: ModelCatalog.default_entry(harness)

  defp normalize_catalog_entry(harness, raw) do
    base = ModelCatalog.default_entry(harness)

    models =
      Enum.map(raw[:models] || raw["models"] || [], fn model ->
        %{
          id: model[:id] || model["id"] || model[:value] || model["value"],
          label: model[:label] || model["label"] || model[:displayName] || model["displayName"],
          default:
            (model[:default] || model["default"] || model[:isDefault] || model["isDefault"]) ==
              true,
          reasoning_levels:
            FactoryHarnessUi.Reasoning.normalize_levels(
              model[:reasoning_levels] || model["reasoning_levels"] || []
            )
        }
      end)
      |> Enum.reject(&is_nil(&1.id))
      |> Enum.map(fn m -> %{m | label: m.label || m.id} end)

    default_model = raw[:default_model] || raw["default_model"]

    default_model =
      case default_model do
        %{label: label} -> %{id: default_model[:id] || default_model["id"], label: label}
        %{"label" => label} -> %{id: default_model["id"], label: label}
        _ -> nil
      end

    %{
      base
      | installed: Map.get(raw, :installed, raw["installed"]) != false,
        models: if(models == [], do: base.models, else: models),
        default_model: default_model,
        refreshed_at: raw[:refreshed_at] || raw["refreshed_at"],
        last_error: raw[:last_error] || raw["last_error"]
    }
  end

  defp safe_atom(value) do
    try do
      String.to_existing_atom(value)
    rescue
      _ -> nil
    end
  end

  @doc "Status line for an installed CLI row on the Accounts page."
  def catalog_status_text(entry) do
    cond do
      entry[:last_error] && entry[:refreshed_at] ->
        "Couldn't refresh models. Showing the list from #{format_catalog_time(entry[:refreshed_at])}."

      entry[:last_error] ->
        "Couldn't refresh models."

      entry[:refreshed_at] ->
        "#{length(entry[:models] || [])} models · refreshed #{format_catalog_time(entry[:refreshed_at])}"

      true ->
        "Models refresh pending"
    end
  end

  @doc "Formats a catalog refresh timestamp for the Accounts page."
  def format_catalog_time(%DateTime{} = dt) do
    Calendar.strftime(dt, "%b %d, %H:%M")
  end

  def format_catalog_time(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _offset} -> format_catalog_time(dt)
      _ -> value
    end
  end

  def format_catalog_time(_other), do: ""

  def model_display_name(model_id), do: Models.display_name(model_id)

  def short_model_name(model_id), do: model_display_name(model_id)

  def model_short_badge(model_id) do
    selection = PlannerSelection.parse!(model_id)

    if selection.model != nil and PlannerSelection.known_harness?(selection.harness) do
      planner_short_badge(model_id)
    else
      Models.short_badge(model_id)
    end
  end

  def model_short_code(model_id), do: model_short_badge(model_id)

  def monogram(nil), do: "FH"
  def monogram(""), do: "FH"

  def monogram(name) when is_binary(name) do
    words =
      name
      |> String.replace(~r/[^A-Za-z0-9\s-]/u, " ")
      |> String.split(~r/[\s-]+/, trim: true)

    case words do
      [first, second | _] ->
        String.upcase(String.first(first) || "") <> String.upcase(String.first(second) || "")

      [single] ->
        case String.length(single) do
          0 -> "FH"
          1 -> String.upcase(single)
          _ -> String.upcase(String.at(single, 0)) <> String.downcase(String.at(single, 1))
        end

      _ ->
        "FH"
    end
  end

  @doc """
  Displayed author label. Only exact stored `You` user rows attributed to a
  different valid profile are shown as Participant.
  """
  def display_author(message, viewer_profile_id) do
    author_id = Map.get(message, :author_profile_id)

    if Map.get(message, :role) == "user" and Map.get(message, :author) == "You" and
         FactoryHarnessUi.ProfileImages.valid_id?(viewer_profile_id) and
         FactoryHarnessUi.ProfileImages.valid_id?(author_id) and
         author_id != viewer_profile_id do
      "Participant"
    else
      Map.get(message, :author)
    end
  end

  @doc "Current image version for a user message's author, if any."
  def profile_image_version(message, versions) when is_map(versions) do
    author_id = Map.get(message, :author_profile_id)

    if Map.get(message, :role) == "user" and
         FactoryHarnessUi.ProfileImages.valid_id?(author_id) do
      Map.get(versions, author_id)
    else
      nil
    end
  end

  def profile_image_version(_message, _versions), do: nil

  def repo_basename(nil), do: "All repos"
  def repo_basename(""), do: "All repos"

  def repo_basename(path) when is_binary(path) do
    path |> String.trim_trailing("/") |> Path.basename()
  end

  def thread_type(%Thread{thread_type: type})
      when type in ["spec", "research", "design", "general"],
      do: type

  def thread_type(_), do: "spec"

  def spec_thread?(thread), do: thread_type(thread) == "spec"
  def research_thread?(thread), do: thread_type(thread) == "research"
  def design_thread?(thread), do: thread_type(thread) == "design"
  def general_thread?(thread), do: thread_type(thread) == "general"

  def thread_type_label("research"), do: "Research"
  def thread_type_label("design"), do: "Design"
  def thread_type_label("general"), do: "General"
  def thread_type_label(_), do: "Spec"

  @doc """
  Returns `{prefix, name}` for uniform `#` channel rendering with automatic
  type prefixes (`spec-`, `research-`, `design-`). Avoids double-prefixing
  slugs that already begin with their type prefix.
  """
  def display_thread_parts(%Thread{slug: slug} = thread) when is_binary(slug) do
    case thread_type(thread) do
      "general" ->
        {"", slug}

      type when type in ["spec", "research", "design"] ->
        prefix = "#{type}-"

        if String.starts_with?(slug, prefix) do
          {prefix, String.replace_prefix(slug, prefix, "")}
        else
          {prefix, slug}
        end
    end
  end

  def display_thread_parts(_), do: {"", ""}

  def git_change_letter(:added), do: "A"
  def git_change_letter(:untracked), do: "A"
  def git_change_letter(:deleted), do: "D"
  def git_change_letter(:renamed), do: "R"
  def git_change_letter(:copied), do: "C"
  def git_change_letter(:conflicted), do: "U"
  def git_change_letter("A"), do: "A"
  def git_change_letter("D"), do: "D"
  def git_change_letter("R"), do: "R"
  def git_change_letter(_), do: "M"

  def needs_attention?(%Thread{thread_type: type}) when type in ["research", "design", "general"],
    do: false

  def needs_attention?(%Thread{alert_cleared_at: %DateTime{}}), do: false

  def needs_attention?(%Thread{status: status}) do
    status in ["waiting_decision", "review", "blocked"]
  end

  def finished_thread?(%Thread{thread_type: type}) when type in ["research", "design"], do: false
  def finished_thread?(%Thread{status: status}) when status in ["merged", "closed"], do: true
  def finished_thread?(_), do: false

  def working_thread?(%Thread{thread_type: type}, _live_working_ids)
      when type in ["research", "design"],
      do: false

  def working_thread?(%Thread{status: "working", id: id}, live_working_ids) do
    MapSet.member?(live_working_ids, id)
  end

  def working_thread?(%Thread{status: "planning"}, _live_working_ids), do: true
  def working_thread?(_, _), do: false

  @doc "Extracts unique file:line references from a Research message body (up to 6)."
  def extract_code_refs(body) when is_binary(body) do
    ~r/(?<![A-Za-z0-9_\/\.-])([A-Za-z0-9_][A-Za-z0-9_\/\.-]*\.[A-Za-z0-9]{1,8}:\d+(?:[-–]\d+)?)/u
    |> Regex.scan(body, capture: :all_but_first)
    |> List.flatten()
    |> Enum.reject(&String.starts_with?(&1, "http"))
    |> Enum.uniq()
    |> Enum.take(6)
  end

  def extract_code_refs(_), do: []

  @doc "Builds the safe controller URL for an asset inside a Design thread's package."
  def design_asset_url(%Thread{} = thread, rel_path)
      when is_binary(rel_path) and rel_path != "" do
    encoded =
      rel_path
      |> String.trim_leading("/")
      |> String.split("/", trim: true)
      |> Enum.map_join("/", &URI.encode(&1, fn c -> URI.char_unreserved?(c) end))

    "/workspaces/#{thread.workspace_id}/threads/#{thread.id}/design-assets/#{encoded}"
  end

  def design_asset_url(_, _), do: nil

  def format_bytes(bytes) when is_integer(bytes) and bytes >= 1024 do
    "#{:erlang.float_to_binary(bytes / 1024, decimals: 1)} KB"
  end

  def format_bytes(bytes) when is_integer(bytes) and bytes >= 0, do: "#{bytes} B"
  def format_bytes(_), do: nil

  def effective_thread_status(%Thread{status: "working", id: id}, live_working_ids) do
    if MapSet.member?(live_working_ids, id), do: "working", else: "interrupted"
  end

  def effective_thread_status(%Thread{status: status}, _live_working_ids), do: status

  def status_label("draft"), do: "Draft"
  def status_label("planning"), do: "Planning"
  def status_label("working"), do: "Working"
  def status_label("interrupted"), do: "Stopped"
  def status_label("waiting_decision"), do: "Answer"
  def status_label("review"), do: "Review"
  def status_label("blocked"), do: "Blocked"
  def status_label("pr_open"), do: "PR open"
  def status_label("merged"), do: "Merged"
  def status_label("closed"), do: "Closed"
  def status_label(other) when is_binary(other), do: String.capitalize(other)
  def status_label(_), do: "Draft"

  def status_badge_class(status, active?) do
    case status do
      s when s in ["waiting_decision", "review"] ->
        "rounded-pill bg-caution-bg px-2 text-[12px] font-semibold leading-5 text-caution-fg"

      s when s in ["blocked", "interrupted"] ->
        "rounded-pill bg-error-bg px-2 text-[12px] font-semibold leading-5 text-error-fg"

      s when s in ["working", "planning"] ->
        if active? do
          "rounded-pill bg-white px-2 text-[12px] font-semibold leading-5 text-pine-fg"
        else
          "rounded-pill bg-pine-bg px-2 text-[12px] font-medium leading-5 text-pine-fg"
        end

      "pr_open" ->
        if active? do
          "rounded-pill bg-white px-2 text-[12px] font-semibold leading-5 text-pine-fg"
        else
          "rounded-pill bg-pine-bg px-2 text-[12px] font-medium leading-5 text-pine-fg"
        end

      "merged" ->
        if active? do
          "rounded-pill bg-white px-2 text-[12px] font-semibold leading-5 text-pine-fg"
        else
          "rounded-pill bg-pine-bg px-2 text-[12px] font-semibold leading-5 text-pine-fg"
        end

      "closed" ->
        if active? do
          "rounded-pill bg-white/80 px-2 text-[12px] font-medium leading-5 text-muted"
        else
          "rounded-pill bg-surface-2 px-2 text-[12px] font-medium leading-5 text-muted"
        end

      _ ->
        if active? do
          "text-[12px] text-pine-fg/80"
        else
          "text-[12px] text-muted"
        end
    end
  end

  def header_status_text(
        %Thread{} = thread,
        latest_run,
        sidebar_mode,
        spec_ready? \\ true,
        catalog \\ nil,
        run_active? \\ true
      ) do
    cond do
      sidebar_mode == :file_edit ->
        "Editing spec file"

      thread.status == "merged" and thread.pr_number ->
        "Merged · PR ##{thread.pr_number}"

      thread.status == "merged" ->
        "Merged"

      thread.status == "closed" and thread.pr_number ->
        "Closed · PR ##{thread.pr_number}"

      thread.status == "closed" ->
        "Closed"

      thread.status == "pr_open" and thread.pr_number ->
        "PR ##{thread.pr_number} open"

      thread.status == "planning" ->
        "Planning with #{planner_label_with_harness(thread.planner, catalog)}…"

      thread.status == "waiting_decision" ->
        "Waiting for answer" <> run_cost_suffix(latest_run)

      thread.status == "working" and run_active? ->
        "Running" <> run_cost_suffix(latest_run)

      thread.status == "working" ->
        "Stopped · not running" <> total_cost_suffix(latest_run)

      thread.status == "review" ->
        "Ready to review" <> total_cost_suffix(latest_run)

      thread.status == "blocked" ->
        "Blocked" <> total_cost_suffix(latest_run)

      not spec_ready? ->
        "Needs spec · not runnable yet"

      true ->
        "Draft · not run yet"
    end
  end

  defp run_cost_suffix(%Run{cost_usd: cost, budget_usd: budget})
       when is_number(cost) and is_number(budget) do
    " · #{format_cost(cost)} of #{format_cost(budget)}"
  end

  defp run_cost_suffix(_), do: ""

  defp total_cost_suffix(%Run{cost_usd: cost}) when is_number(cost) and cost > 0 do
    " · #{format_cost(cost)} total"
  end

  defp total_cost_suffix(_), do: ""

  def format_cost(amount) when is_integer(amount), do: format_cost(amount * 1.0)

  def format_cost(amount) when is_float(amount) do
    "$#{:erlang.float_to_binary(amount, decimals: 2)}"
  end

  def format_cost(amount) when is_binary(amount) do
    case Float.parse(amount) do
      {num, _} -> format_cost(num)
      :error -> "$0.00"
    end
  end

  def format_cost(_), do: "$0.00"

  def format_time(%DateTime{} = dt) do
    Calendar.strftime(dt, "%H:%M")
  end

  def format_time(%NaiveDateTime{} = dt) do
    Calendar.strftime(dt, "%H:%M")
  end

  def format_time(_), do: ""

  def line_count(nil), do: 0
  def line_count(""), do: 1

  def line_count(content) when is_binary(content) do
    content |> String.split("\n") |> length()
  end

  def format_duration_ms(nil), do: nil

  def format_duration_ms(ms) when is_integer(ms) and ms < 1_000 do
    "#{max(ms, 0)}ms"
  end

  def format_duration_ms(ms) when is_integer(ms) and ms < 60_000 do
    "#{:erlang.float_to_binary(ms / 1_000, decimals: 1)}s"
  end

  def format_duration_ms(ms) when is_integer(ms) do
    mins = div(ms, 60_000)
    secs = div(rem(ms, 60_000), 1_000)
    "#{mins}m #{secs}s"
  end

  def format_duration_ms(_), do: nil

  def spec_lifecycle_card?(%Message{kind: "progress", metadata: %{"kind" => "spec_lifecycle"}}),
    do: true

  def spec_lifecycle_card?(_), do: false

  def lifecycle_mode_title("research"), do: "Research"
  def lifecycle_mode_title(:research), do: "Research"
  def lifecycle_mode_title("design"), do: "Design exploration"
  def lifecycle_mode_title(:design), do: "Design exploration"

  def lifecycle_mode_title(mode) do
    SpecSkills.mode_label(mode || "full")
  rescue
    ArgumentError -> "Write spec"
  end

  def lifecycle_stop_label("research"), do: "Stop research"
  def lifecycle_stop_label(:research), do: "Stop research"
  def lifecycle_stop_label("design"), do: "Stop design"
  def lifecycle_stop_label(:design), do: "Stop design"
  def lifecycle_stop_label(_), do: "Stop planning"

  def tool_activity_kind_label("command"), do: "Command"
  def tool_activity_kind_label("edit"), do: "Edit"
  def tool_activity_kind_label("search"), do: "Search"
  def tool_activity_kind_label("tool"), do: "Tool"
  def tool_activity_kind_label(other) when is_binary(other), do: String.capitalize(other)
  def tool_activity_kind_label(_), do: "Tool"

  def lifecycle_state_label("running"), do: "Running"
  def lifecycle_state_label("completed"), do: "Completed"
  def lifecycle_state_label("failed"), do: "Failed"
  def lifecycle_state_label("cancelled"), do: "Stopped"
  def lifecycle_state_label(other) when is_binary(other), do: String.capitalize(other)
  def lifecycle_state_label(_), do: "Running"

  def lifecycle_state_badge_class("completed"), do: "bg-pine-bg text-pine-fg"
  def lifecycle_state_badge_class("running"), do: "bg-pine-bg text-pine-fg"
  def lifecycle_state_badge_class("failed"), do: "bg-error-bg text-error-fg"
  def lifecycle_state_badge_class("cancelled"), do: "bg-caution-bg text-caution-fg"
  def lifecycle_state_badge_class(_), do: "bg-surface text-ink-2"

  @doc """
  Determines the single active solid Ink primary CTA (`bg-cta text-white`)
  for the current view state so at most one primary button appears on screen.
  """
  def primary_cta_slot(assigns) do
    spec_ready? = Map.get(assigns, :spec_ready?, false)
    planner_active? = Map.get(assigns, :planner_active?, false)
    latest_run = Map.get(assigns, :latest_run)
    messages = Map.get(assigns, :messages, [])
    run_active? = Map.get(assigns, :run_active?, false)
    sidebar_mode = Map.get(assigns, :sidebar_mode)
    active_thread = Map.get(assigns, :active_thread)
    pane_latest? = latest_run_pane_open?(assigns, latest_run)
    pending_decision? = run_active? and has_pending_decision?(messages, latest_run)

    cond do
      Map.get(assigns, :view_mode) == :accounts ->
        if Map.get(assigns, :editing_credential_provider),
          do: :save_credential,
          else: :accounts_none

      Map.get(assigns, :workspaces, []) == [] ->
        :onboarding_create_workspace

      Map.get(assigns, :show_workspace_modal) ->
        :modal_create_workspace

      Map.get(assigns, :handoff_modal_open) ->
        :handoff_modal_submit

      Map.get(assigns, :new_epic_modal_open) ->
        :create_epic_submit

      Map.get(assigns, :spawn_epic_modal_open) ->
        :spawn_epic_submit

      Map.get(assigns, :view_mode) == :epics ->
        :new_epic

      Map.get(assigns, :view_mode) == :epic ->
        if Map.get(assigns, :epic_tab) == :lineage and
             not is_nil(Map.get(assigns, :selected_lineage_node_id)),
           do: :epic_open_selected_thread,
           else: :epic_add_spec

      Map.get(assigns, :view_mode) == :models ->
        :models_none

      Map.get(assigns, :view_mode) == :new_thread ->
        :write_spec_new_thread

      Map.get(assigns, :view_mode) in [:search, :files, :changes, :architecture] ->
        :search_none

      active_thread == nil ->
        :empty_start_thread

      sidebar_mode == :file_edit ->
        :sidebar_save_file

      sidebar_mode == :file_view and editor_dirty?(assigns) ->
        :sidebar_save_file

      sidebar_mode == :design_preview ->
        :design_open_browser

      sidebar_mode == :verification_plan ->
        :verification_save_plan

      not spec_thread?(active_thread) ->
        if planner_active?, do: :planning_none, else: :handoff_create_spec

      Map.get(assigns, :pr_form_open) ->
        :confirm_open_pr

      pane_latest? and Map.get(assigns, :follow_up_form_open, false) and not run_active? ->
        :submit_follow_up_run

      pending_decision? ->
        if pane_latest?, do: :decision_answer, else: :open_decision_thread

      active_thread.status not in ["merged", "pr_open", "closed", "finished"] and
          resumable_run?(latest_run, run_active?, planner_active?) ->
        if pane_latest?, do: :thread_resume_run, else: :resume_run

      not pane_latest? and
          verification_cta_slot(
            assigns,
            active_thread,
            messages,
            latest_run,
            run_active?,
            planner_active?
          ) !=
            nil ->
        verification_cta_slot(
          assigns,
          active_thread,
          messages,
          latest_run,
          run_active?,
          planner_active?
        )

      has_open_pr_action?(active_thread, messages, latest_run) ->
        if pane_latest?, do: :thread_open_pr, else: :open_pr

      pane_latest? and live_run?(latest_run, latest_run, run_active?) and
          latest_run.status in ["working", "waiting_decision"] ->
        :builder_send

      planner_active? ->
        :planning_none

      not spec_ready? ->
        :thread_write_spec

      sidebar_mode == :file_view and Map.get(assigns, :sidebar_file) == "spec.md" ->
        :sidebar_run_spec

      active_thread.status in ["merged", "closed"] ->
        :composer_send

      run_active? ->
        :composer_send

      pane_latest? and not planner_active? and spec_ready? and
        not is_nil(latest_run) and latest_run.status in ["error", "cancelled"] ->
        :pane_retry_run

      spec_ready? ->
        :spec_card_run

      true ->
        :composer_send
    end
  end

  defp editor_dirty?(assigns) do
    Map.get(assigns, :editor_new?, false) or
      Map.get(assigns, :editor_content, "") != Map.get(assigns, :editor_saved_content, "")
  end

  @doc "True when the open drawer is the latest run's thread pane."
  def latest_run_pane_open?(assigns, latest_run) do
    sidebar_mode = Map.get(assigns, :sidebar_mode)

    pane_id =
      Map.get(assigns, :run_thread_id) || Map.get(assigns, :sidebar_run_id) ||
        pane_run_id(Map.get(assigns, :run_thread_run))

    sidebar_mode == :run_thread and not is_nil(latest_run) and
      (pane_id == latest_run.id or
         (is_nil(pane_id) and Map.get(assigns, :pane_latest_open?, true)))
  end

  defp pane_run_id(%{id: id}), do: id
  defp pane_run_id(id) when is_integer(id), do: id
  defp pane_run_id(_), do: nil

  def has_pending_decision?(messages, latest_run \\ nil) do
    if latest_run do
      Enum.any?(messages, &pending_decision?(&1, latest_run))
    else
      false
    end
  end

  def decision_answered?(%Message{metadata: meta}) when is_map(meta) do
    meta["answered"] == true or is_binary(meta["answer_summary"])
  end

  def decision_answered?(_), do: false

  defp has_open_pr_action?(%Thread{status: status}, _messages, _run)
       when status in ["merged", "pr_open", "closed"],
       do: false

  defp has_open_pr_action?(%Thread{pr_url: url}, _messages, _run)
       when is_binary(url) and url != "",
       do: false

  defp has_open_pr_action?(%Thread{}, messages, %{status: "finished", id: id}) do
    Enum.any?(messages, &(&1.kind == "result" and &1.metadata["run_id"] == id))
  end

  defp has_open_pr_action?(_, _, _), do: false

  def resumable_run?(%Run{status: status} = run, run_active?, planner_active?)
      when status in ["blocked", "error", "waiting_decision", "cancelled"] and not run_active? and
             not planner_active? do
    # A process can exit while waiting, before it emits a result.
    case run.result_json do
      %{"resumable" => flag} ->
        flag == true

      _ ->
        status == "waiting_decision" and
          FactoryHarnessUi.Runtime.Reconciler.resumable_saved_run?(run)
    end
  end

  def resumable_run?(_, _, _), do: false

  def latest_result_id(nil, _messages), do: nil

  def latest_result_id(run, messages) do
    case latest_result(run, messages) do
      nil -> nil
      message -> message.id
    end
  end

  defp latest_result(run, messages) do
    messages
    |> Enum.reverse()
    |> Enum.find(&(&1.kind == "result" and (&1.metadata || %{})["run_id"] == run.id))
  end

  @doc """
  Normalizes review status into a display label and semantic tone (`:pine` or `:caution`).
  """
  def review_status_pill(reviewed, reviews, verdict) do
    rounds = if is_integer(reviews), do: reviews, else: 0

    cond do
      reviewed != true and rounds == 0 ->
        %{label: "Not reviewed yet", tone: :caution}

      verdict == "pass" ->
        rounds_suffix =
          if rounds > 0 do
            " · #{rounds} #{if rounds == 1, do: "round", else: "rounds"}"
          else
            ""
          end

        %{label: "Review passed#{rounds_suffix}", tone: :pine}

      true ->
        label =
          if rounds > 0 do
            base = "Reviewed · #{rounds} #{if rounds == 1, do: "round", else: "rounds"}"
            if verdict, do: "#{base} (#{verdict})", else: base
          else
            if verdict, do: "Review: #{verdict}", else: "Reviewed"
          end

        %{label: label, tone: :caution}
    end
  end

  @doc """
  Builds the channel-level blocked/error notice for `thread` and `latest_run`.

  Returns `nil` when `thread` is missing, already resolved
  (`merged`/`pr_open`/`closed`/`finished`), or neither blocked nor backed by a
  blocked/errored latest run.
  """
  def blocked_run_notice(nil, _latest_run, _messages), do: nil

  def blocked_run_notice(%Thread{thread_type: type}, _latest_run, _messages)
      when type in ["research", "design"],
      do: nil

  def blocked_run_notice(%Thread{status: status}, _latest_run, _messages)
      when status in ["merged", "pr_open", "closed", "finished"],
      do: nil

  def blocked_run_notice(%Thread{alert_cleared_at: %DateTime{}}, _latest_run, _messages), do: nil

  def blocked_run_notice(%Thread{} = thread, %Run{status: status} = run, messages)
      when status in ["blocked", "error"] or thread.status == "blocked" do
    build_blocked_run_notice(run, messages)
  end

  def blocked_run_notice(%Thread{status: "blocked"}, nil, _messages) do
    %{
      outcome: "blocked",
      outcome_label: outcome_label("blocked"),
      reason: default_outcome_reason("blocked"),
      reason_format: :markdown,
      turns: nil,
      resumable?: false,
      reviewed?: false,
      reviews: 0,
      verdict: nil,
      review_pill: review_status_pill(false, 0, nil),
      files: []
    }
  end

  def blocked_run_notice(%Thread{}, _latest_run, _messages), do: nil

  def blocked_run_notice(%Run{status: status} = run, messages)
      when status in ["blocked", "error"] do
    build_blocked_run_notice(run, messages)
  end

  def blocked_run_notice(_, _), do: nil

  defp build_blocked_run_notice(%Run{status: status} = run, messages) do
    res = if is_map(run.result_json), do: run.result_json, else: %{}
    result_msg = latest_result(run, messages)
    meta = if result_msg && is_map(result_msg.metadata), do: result_msg.metadata, else: %{}

    # A failed resume can leave the previous saved result intact for retry.
    failed? = status == "error" and not is_nil(non_blank_str(run.error_message))
    fallback_outcome = if status in ["blocked", "error"], do: status, else: "blocked"
    outcome = if failed?, do: "error", else: meta["outcome"] || res["outcome"] || fallback_outcome

    reason =
      non_blank_str(run.error_message) ||
        non_blank_str(meta["reason"]) ||
        non_blank_str(res["reason"]) ||
        default_outcome_reason(outcome)

    turns = unless failed?, do: meta["turns"] || res["turns"]
    resumable? = res["resumable"] == true or meta["resumable"] == true
    reviewed? = Map.get(meta, "reviewed", Map.get(res, "reviewed")) == true
    reviews = meta["reviews"] || res["reviews"] || 0
    verdict = Map.get(meta, "verdict", res["verdict"])

    files =
      normalize_files(
        meta["files"] || meta["diff_files"] || res["files"] || res["diff_files"] || []
      )

    %{
      outcome: to_string(outcome),
      outcome_label: outcome_label(to_string(outcome)),
      reason: reason,
      reason_format: if(to_string(outcome) == "error", do: :plain, else: :markdown),
      turns: turns,
      resumable?: resumable?,
      reviewed?: reviewed?,
      reviews: reviews,
      verdict: verdict,
      review_pill: review_status_pill(reviewed?, reviews, verdict),
      files: files
    }
  end

  @doc """
  Concise 1-line stop reason snippet for a blocked or errored run card, or `nil`
  for non-blocked runs.
  """
  def run_stop_reason(%Run{status: status} = run, messages) when status in ["blocked", "error"] do
    notice = build_blocked_run_notice(run, messages)

    if status == "error" or notice.reason_format == :plain do
      plain_preview_line(notice.reason)
    else
      markdown_preview_line(notice.reason) || default_outcome_reason(notice.outcome)
    end
  end

  def run_stop_reason(_, _), do: nil

  def outcome_label("finished"), do: "Finished"
  def outcome_label("blocked"), do: "Blocked"
  def outcome_label("interrupted"), do: "Interrupted"
  def outcome_label("turn-limit"), do: "Turn limit reached"
  def outcome_label("out-of-budget"), do: outcome_label("budget")
  def outcome_label("budget"), do: "Budget cap reached"
  def outcome_label("time-limit"), do: "Time limit reached"
  def outcome_label("needs-decision"), do: "Waiting for decision"
  def outcome_label("cancelled"), do: "Cancelled"
  def outcome_label("error"), do: "Run error"
  def outcome_label(other) when is_binary(other), do: String.capitalize(other)
  def outcome_label(_), do: "Stopped"

  # --- Run threads (C1, C5, C6) ---

  @doc "Channel feed: unscoped messages, one Run card per run, and run results/PRs."
  def channel_feed(messages, runs) when is_list(messages) and is_list(runs) do
    run_ids = MapSet.new(runs, & &1.id)

    items =
      Enum.map(runs, &{:run, &1}) ++
        (messages
         |> Enum.filter(&channel_message?(&1, run_ids))
         |> Enum.map(&{:message, &1}))

    Enum.sort_by(items, fn
      {:run, run} ->
        {second_key(run.inserted_at), 1, run.id}

      {:message, msg} ->
        priority =
          cond do
            msg.kind == "verification" and known_run_id?(msg, run_ids) -> 3
            known_run_id?(msg, run_ids) -> 2
            true -> 0
          end

        {second_key(msg.inserted_at), priority, msg.id}
    end)
  end

  def channel_feed(_, _), do: []

  @doc "Messages shown inside a run's thread, in ascending order."
  def run_thread_messages(messages, %Run{id: run_id}) when is_list(messages) do
    messages
    |> Enum.filter(&thread_message_for_run?(&1, run_id))
    |> Enum.sort_by(fn msg -> {microsecond_key(msg.inserted_at), msg.id} end)
  end

  def run_thread_messages(_, _), do: []

  @doc "A run is live only when it is the latest run, the runtime is active, and status is live."
  def live_run?(%Run{id: id, status: status}, %Run{id: id}, true)
      when status in ["starting", "working", "waiting_decision"],
      do: true

  def live_run?(_, _, _), do: false

  @doc "Status label for a run card, pane header, or activity bar."
  def run_status_label(%Run{status: "finished"}, _messages, _live?), do: "Finished"
  def run_status_label(%Run{status: "blocked"}, _messages, _live?), do: "Blocked"
  def run_status_label(%Run{status: "error"}, _messages, _live?), do: "Error"
  def run_status_label(%Run{status: "cancelled"}, _messages, _live?), do: "Cancelled"

  def run_status_label(%Run{status: "waiting_decision"}, _messages, _live?),
    do: "Waiting for decision"

  def run_status_label(%Run{status: status}, _messages, false)
      when status in ["starting", "working"],
      do: "Stopped"

  def run_status_label(%Run{status: "starting"}, _messages, true), do: "Starting"

  def run_status_label(%Run{status: "working"} = run, messages, true) do
    if reviewing_run?(run, messages), do: "Reviewing", else: "Working"
  end

  def run_status_label(%Run{status: status}, _messages, _live?) when is_binary(status) do
    String.capitalize(status)
  end

  def run_status_label(_, _messages, _live?), do: "Stopped"

  @doc "Compact progress strip for a run's step entries, or nil."
  def step_strip(%Run{steps_json: steps} = run, messages, live?)
      when is_list(steps) and steps != [] do
    entries = Enum.sort_by(steps, &entry_step_number/1)
    total = length(entries)
    done = Enum.count(entries, &(&1["status"] == "done"))
    skipped = Enum.count(entries, &(&1["status"] == "skipped"))

    progress =
      "#{done} of #{total} complete" <> if(skipped > 0, do: " · #{skipped} skipped", else: "")

    running = Enum.filter(entries, &(&1["status"] == "running"))
    failed = Enum.filter(entries, &(&1["status"] in ["failed", "blocked"]))

    cond do
      live? and running != [] ->
        entry = hd(running)
        parallel = if length(running) > 1, do: "#{length(running)} running in parallel", else: nil

        number = entry_step_number(entry)

        step =
          if Enum.with_index(entries, 1) |> Enum.all?(fn {e, i} -> entry_step_number(e) == i end),
            do: "Step #{number} of #{total}",
            else: "Step #{number} · #{progress}"

        %{
          text: step <> step_name_suffix(entry),
          parallel: parallel,
          done: done,
          total: total
        }

      failed != [] ->
        entry = hd(failed)

        %{
          text: "Step #{entry_step_number(entry)} #{entry["status"]} · #{progress}",
          parallel: nil,
          done: done,
          total: total
        }

      done == total ->
        text =
          if run_status_label(run, messages, live?) == "Reviewing" do
            "All #{total} steps complete · Review ##{review_number(messages)} in progress"
          else
            "All #{total} steps complete"
          end

        %{text: text, parallel: nil, done: done, total: total}

      true ->
        %{text: progress, parallel: nil, done: done, total: total}
    end
  end

  def step_strip(_, _, _), do: nil

  @doc "Elapsed milliseconds for a run header, or nil when unavailable."
  def run_elapsed_ms(%Run{inserted_at: inserted}, messages, live?, now) do
    end_time =
      if live? do
        now
      else
        latest_message_updated_at(messages)
      end

    if is_nil(end_time) or is_nil(inserted) do
      nil
    else
      max(datetime_to_ms(end_time) - datetime_to_ms(inserted), 0)
    end
  end

  def run_elapsed_ms(_, _, _, _), do: nil

  @doc "True when a decision message is the active pending decision for the latest run."
  def pending_decision?(%Message{} = message, %Run{} = latest_run) do
    meta = Map.get(message, :metadata) || %{}

    message.kind == "decision" and not decision_answered?(message) and
      meta["run_id"] == latest_run.id and latest_run.status == "waiting_decision" and
      not is_nil(decision_request_id(message, latest_run))
  end

  def pending_decision?(_, _), do: false

  def active_decision_message(messages, latest_run) do
    messages
    |> Enum.filter(&pending_decision?(&1, latest_run))
    |> List.last()
  end

  def run_reply_count_text(0), do: "No replies yet"
  def run_reply_count_text(1), do: "1 reply"
  def run_reply_count_text(count) when is_integer(count), do: "#{count} replies"
  def run_reply_count_text(_), do: "No replies yet"

  @doc "Separates the process diagnostic appended by RunServer from the review summary."
  def chat_parts(%{role: "reviewer", body: body, metadata: %{"error" => error}})
      when is_binary(body) and is_binary(error) and error != "" do
    suffix = "\n\n" <> error

    cond do
      body == error -> {nil, error}
      String.ends_with?(body, suffix) -> {String.replace_suffix(body, suffix, ""), error}
      true -> {body, nil}
    end
  end

  def chat_parts(%{body: body}), do: {body, nil}

  def run_latest_activity(run, messages) when is_list(messages) do
    activity =
      messages
      |> List.last()
      |> case do
        %Message{body: body} when run.status == "error" ->
          plain_preview_line(body)

        %Message{kind: "chat", body: body} when is_binary(body) ->
          markdown_preview_line(body)

        %Message{body: body} when is_binary(body) ->
          plain_preview_line(body)

        _ ->
          nil
      end

    activity || run_error_message(run)
  end

  def run_latest_activity(run, _messages), do: run_error_message(run)

  def plain_preview_line(body) when is_binary(body) do
    body
    |> String.split(~r/\r?\n/)
    |> Enum.find_value(fn line ->
      trimmed = String.trim(line)
      if trimmed == "", do: nil, else: trimmed
    end)
  end

  def plain_preview_line(_), do: nil

  defp run_error_message(%Run{error_message: message}), do: plain_preview_line(message)

  defp run_error_message(_), do: nil

  def run_relative_time(%Run{} = run, messages, now) do
    time = latest_message_updated_at(messages) || run.inserted_at
    relative_time(time, now)
  end

  def relative_time(nil, _now), do: nil

  def relative_time(time, now) do
    ms = max(datetime_to_ms(now) - datetime_to_ms(time), 0)

    cond do
      ms < 60_000 -> "just now"
      ms < 3_600_000 -> "#{div(ms, 60_000)}m ago"
      ms < 86_400_000 -> "#{div(ms, 3_600_000)}h ago"
      true -> "#{div(ms, 86_400_000)}d ago"
    end
  end

  def run_cost_label(%Run{budget_usd: budget, cost_usd: cost})
      when is_number(cost) and cost > 0 do
    "#{format_cost(cost)} of #{format_cost(budget)}"
  end

  def run_cost_label(%Run{budget_usd: budget}), do: "Budget #{format_cost(budget)}"
  def run_cost_label(_), do: nil

  def run_activity_bar(%Run{} = run, messages, live?, now) do
    label = run_status_label(run, messages, live?)
    tool_count = run_tool_count(messages)
    cost = run.cost_usd
    elapsed = run_elapsed_ms(run, messages, live?, now)

    parts =
      [label] ++
        if(tool_count > 0,
          do: [if(tool_count == 1, do: "1 tool step", else: "#{tool_count} tool steps")],
          else: []
        ) ++
        if(is_number(cost) and cost > 0, do: [format_cost(cost)], else: []) ++
        if(is_integer(elapsed) and elapsed > 0,
          do: [format_duration_ms(elapsed)],
          else: []
        )

    Enum.reject(parts, &is_nil/1) |> Enum.join(" · ")
  end

  def run_tool_count(messages) when is_list(messages) do
    Enum.reduce(messages, 0, fn
      %Message{kind: "progress", metadata: %{"tool_count" => count}}, acc
      when is_integer(count) and count > 0 ->
        acc + count

      _, acc ->
        acc
    end)
  end

  def run_review_number(messages), do: review_number(messages)

  def delivery_state_label("delivered"), do: "Sent to harness"
  def delivery_state_label("queued"), do: "Queued"
  def delivery_state_label("failed"), do: "Not delivered"
  def delivery_state_label(_), do: nil

  defp review_number(messages) do
    case messages
         |> Enum.filter(fn msg ->
           is_map(msg.metadata) and msg.metadata["phase"] == "review_start"
         end)
         |> List.last() do
      %Message{metadata: %{"review_number" => number}} when is_integer(number) and number > 0 ->
        number

      _ ->
        1
    end
  end

  defp reviewing_run?(_run, messages) when is_list(messages) do
    newest =
      messages
      |> Enum.filter(&review_marker?/1)
      |> List.last()

    case newest do
      %Message{metadata: %{"phase" => "review_start"}} -> true
      _ -> false
    end
  end

  defp reviewing_run?(_run, _messages), do: false

  defp review_marker?(%Message{metadata: meta, role: role}) when is_map(meta) do
    meta["phase"] == "review_start" or (role == "reviewer" and Map.has_key?(meta, "verdict")) or
      meta["phase"] == "resume"
  end

  defp review_marker?(_), do: false

  defp decision_request_id(%Message{metadata: meta}, %Run{} = run) do
    meta = if is_map(meta), do: meta, else: %{}
    run_dec = if is_map(run.decision_json), do: run.decision_json, else: %{}
    run_request = normalize_request_id(run_dec["request_id"])

    message_request =
      normalize_request_id(
        meta["request_id"] ||
          (is_map(meta["request"]) && meta["request"]["request_id"])
      )

    if not is_nil(run_request) and message_request == run_request do
      run_request
    end
  end

  defp normalize_request_id(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp normalize_request_id(value) when is_integer(value), do: Integer.to_string(value)
  defp normalize_request_id(_), do: nil

  defp entry_step_number(%{"step" => step}) when is_integer(step), do: step
  defp entry_step_number(_), do: 0

  defp step_name_suffix(%{"name" => name}) when is_binary(name) do
    trimmed = String.trim(name)
    if trimmed == "", do: "", else: " · #{trimmed}"
  end

  defp step_name_suffix(_), do: ""

  defp latest_message_updated_at(messages) when is_list(messages) do
    messages
    |> Enum.map(& &1.updated_at)
    |> Enum.reject(&is_nil/1)
    |> Enum.max_by(&datetime_to_ms/1, fn -> nil end)
  end

  defp latest_message_updated_at(_), do: nil

  defp second_key(%DateTime{} = dt), do: DateTime.to_unix(dt, :second)

  defp second_key(%NaiveDateTime{} = ndt),
    do: NaiveDateTime.diff(ndt, ~N[1970-01-01 00:00:00], :second)

  defp second_key(other), do: other

  defp microsecond_key(%DateTime{} = dt), do: DateTime.to_unix(dt, :microsecond)

  defp microsecond_key(%NaiveDateTime{} = ndt),
    do: NaiveDateTime.diff(ndt, ~N[1970-01-01 00:00:00], :microsecond)

  defp microsecond_key(other), do: other

  defp datetime_to_ms(%DateTime{} = dt), do: DateTime.to_unix(dt, :millisecond)

  defp datetime_to_ms(%NaiveDateTime{} = ndt),
    do: NaiveDateTime.diff(ndt, ~N[1970-01-01 00:00:00], :millisecond)

  defp datetime_to_ms(ms) when is_integer(ms), do: ms

  @doc "Replies belonging to a specific parent message thread, in ascending order."
  def message_thread_replies(messages, parent_id)
      when is_list(messages) and is_integer(parent_id) do
    messages
    |> Enum.filter(fn msg ->
      is_nil(msg.deleted_at) and
        (Map.get(msg, :metadata) || %{})["reply_to_message_id"] == parent_id
    end)
    |> Enum.sort_by(fn msg -> {microsecond_key(msg.inserted_at), msg.id} end)
  end

  def message_thread_replies(_, _), do: []

  @doc "Map of parent_message_id => non-deleted thread replies."
  def message_threads_by_parent(messages) when is_list(messages) do
    messages
    |> Enum.filter(fn msg ->
      is_nil(msg.deleted_at) and
        is_integer((Map.get(msg, :metadata) || %{})["reply_to_message_id"])
    end)
    |> Enum.sort_by(fn msg -> {microsecond_key(msg.inserted_at), msg.id} end)
    |> Enum.group_by(fn msg -> (Map.get(msg, :metadata) || %{})["reply_to_message_id"] end)
  end

  def message_threads_by_parent(_), do: %{}

  @doc "Normalized reaction entries for a message (combines linked Sync reactions or local metadata reactions)."
  def message_reactions(%Message{} = message, shared_reactions) when is_list(shared_reactions) do
    if shared_reactions != [] do
      shared_reactions
    else
      local = (Map.get(message, :metadata) || %{})["local_reactions"]

      if is_map(local) do
        Enum.flat_map(local, fn
          {emoji, actors} when is_binary(emoji) and is_list(actors) ->
            Enum.map(actors, fn actor ->
              %{
                emoji: emoji,
                actor_user_id: actor["id"] || "local",
                actor_name: actor["name"] || "You"
              }
            end)

          _ ->
            []
        end)
      else
        []
      end
    end
  end

  def message_reactions(_, _), do: []

  defp channel_message?(%Message{} = msg, run_ids) do
    meta = Map.get(msg, :metadata) || %{}
    run_id = meta["run_id"]

    thread_reply_only? =
      is_integer(meta["reply_to_message_id"]) and meta["also_send_to_channel"] != true

    cond do
      thread_reply_only? -> false
      is_nil(run_id) or not MapSet.member?(run_ids, run_id) -> true
      msg.kind == "pr" -> true
      msg.kind == "result" -> true
      msg.kind == "verification" -> true
      true -> false
    end
  end

  defp thread_message_for_run?(%Message{} = msg, run_id) do
    meta = Map.get(msg, :metadata) || %{}
    meta["run_id"] == run_id and msg.kind not in ["pr", "verification"]
  end

  defp known_run_id?(%Message{} = msg, run_ids) do
    meta = Map.get(msg, :metadata) || %{}
    MapSet.member?(run_ids, meta["run_id"])
  end

  def isolation_label("isolated_clone"), do: "Isolated clone"
  def isolation_label("worktree"), do: "Worktree"
  def isolation_label("missing"), do: "Checkout missing"
  def isolation_label(other) when is_binary(other), do: String.capitalize(other)
  def isolation_label(_), do: "Checkout"

  defp default_outcome_reason("interrupted"),
    do: "Server restarted while run was in progress."

  defp default_outcome_reason("turn-limit"),
    do: "Reached the turn limit before finishing verification."

  defp default_outcome_reason(outcome) when outcome in ["budget", "out-of-budget"],
    do: "Reached the run budget cap before finishing."

  defp default_outcome_reason("time-limit"),
    do: "Reached the run time limit before finishing."

  defp default_outcome_reason(_),
    do: "Run stopped without a detailed reason — open the run thread to inspect."

  defp non_blank_str(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp non_blank_str(_), do: nil

  def has_spec_file?(spec_files) do
    Enum.any?(spec_files, &(&1.name == "spec.md"))
  end

  @doc """
  Extracts title, summary paragraph, and `REQ-N` items from `spec.md` text.
  """
  def parse_spec_summary(nil, fallback_title) do
    %{title: fallback_title, summary: nil, requirements: []}
  end

  def parse_spec_summary(content, fallback_title) when is_binary(content) do
    lines = String.split(content, "\n")

    title =
      Enum.find_value(lines, fallback_title, fn line ->
        case Regex.run(~r/^\s*#\s+(.+)$/, line) do
          [_, heading] -> String.trim(heading)
          _ -> nil
        end
      end)

    summary =
      lines
      |> Enum.map(&String.trim/1)
      |> Enum.reject(fn line ->
        line == "" or
          String.starts_with?(line, "#") or
          String.starts_with?(line, "-") or
          String.starts_with?(line, "*") or
          String.starts_with?(line, "```") or
          Regex.match?(~r/^REQ-\d+/i, line)
      end)
      |> List.first()

    requirements =
      lines
      |> Enum.flat_map(fn line ->
        case Regex.run(~r/(.*?)(REQ-\d+)[:\s\-–—]+(.+)$/i, String.trim(line)) do
          [_, prefix, id, text] ->
            cleaned =
              text
              |> maybe_remove_req_label_bold(String.ends_with?(prefix, "**"))
              |> String.trim()

            [%{id: String.upcase(id), text: cleaned}]

          _ ->
            []
        end
      end)
      |> Enum.take(6)

    %{title: title, summary: summary, requirements: requirements}
  end

  defp maybe_remove_req_label_bold(text, true) do
    # The closing pair follows the label or wraps the whole requirement.
    if Regex.match?(~r/^\*\*(?:\s|$)/, text) do
      String.replace_prefix(text, "**", "")
    else
      String.replace_suffix(text, "**", "")
    end
  end

  defp maybe_remove_req_label_bold(text, false), do: text

  @doc """
  Returns a single-line plain-text preview of Markdown content, or `nil`.
  """
  def markdown_preview_line(nil), do: nil

  def markdown_preview_line(content) when is_binary(content) do
    line =
      content
      |> String.split(~r/\r?\n/)
      |> Enum.map(&String.trim/1)
      |> Enum.find(fn line -> not skip_preview_line?(line) end)

    case line do
      nil ->
        nil

      line ->
        line
        |> strip_preview_markers()
        |> strip_bold_pairs()
        |> String.replace("`", "")
    end
  end

  def markdown_preview_line(_), do: nil

  defp skip_preview_line?(line) do
    line == "" or
      String.starts_with?(line, "```") or
      String.starts_with?(line, "~~~") or
      Regex.match?(~r/^[\s#>\-*+_`~=|:]+$/, line)
  end

  defp strip_preview_markers(line) do
    trimmed = String.trim_leading(line)

    cond do
      String.starts_with?(trimmed, ">") ->
        trimmed
        |> String.replace_prefix(">", "")
        |> strip_preview_markers()

      Regex.match?(~r/^[#]{1,6}\s+/, trimmed) ->
        trimmed
        |> String.replace(~r/^[#]{1,6}\s+/, "", global: false)
        |> strip_preview_markers()

      Regex.match?(~r/^[-*+]\s+/, trimmed) ->
        trimmed
        |> String.replace(~r/^[-*+]\s+/, "", global: false)
        |> strip_preview_markers()

      Regex.match?(~r/^\d+[.)]\s+/, trimmed) ->
        trimmed
        |> String.replace(~r/^\d+[.)]\s+/, "", global: false)
        |> strip_preview_markers()

      true ->
        trimmed
    end
  end

  defp strip_bold_pairs(text) do
    Regex.replace(~r/\*\*(\S(?:(?!\*\*).)*\S|\S)\*\*/, text, "\\1")
  end

  @doc """
  Normalizes a decision message's metadata and/or `Run.decision_json` for UI rendering.
  """
  def decision_data(%Message{} = msg, latest_run) do
    meta = msg.metadata || %{}

    run_dec =
      if latest_run && is_map(latest_run.decision_json), do: latest_run.decision_json, else: %{}

    req = meta["request"] || run_dec["request"] || meta

    request_id =
      meta["request_id"] || run_dec["request_id"] || req["request_id"] || "decision-#{msg.id}"

    headline =
      req["headline"] || req["question"] || meta["question"] || msg.body || "Decision requested"

    situation =
      req["situation"] ||
        if(req["headline"] && req["question"] && req["headline"] != req["question"],
          do: req["question"],
          else: nil
        ) ||
        if(msg.body && msg.body != "" && msg.body != headline, do: msg.body, else: nil)

    recommendation = req["recommendation"] || meta["recommendation"]

    raw_alts = req["alternatives"] || meta["options"] || meta["alternatives"] || []

    alternatives =
      raw_alts
      |> Enum.with_index(1)
      |> Enum.map(fn {alt, idx} ->
        normalize_alternative(alt, idx, recommendation)
      end)

    default_choice =
      case Enum.find(alternatives, & &1.recommended?) do
        %{index: idx} -> idx
        nil -> if(alternatives != [], do: 1, else: nil)
      end

    answer_summary =
      case meta["answer_summary"] || meta["answer_label"] do
        value when is_binary(value) ->
          if String.trim(value) == "", do: nil, else: value

        _ ->
          nil
      end

    %{
      request_id: to_string(request_id),
      headline: headline,
      situation: situation,
      alternatives: alternatives,
      default_choice: default_choice,
      answered?: decision_answered?(msg),
      answer_summary: answer_summary,
      until: meta["until"] || run_dec["until"]
    }
  end

  defp normalize_alternative(alt, idx, recommendation) when is_map(alt) do
    label =
      alt["label"] || alt["title"] || alt["name"] || alt["option"] || alt["summary"] ||
        "Option #{idx}"

    detail =
      alt["summary"] || alt["description"] || alt["impact"] || alt["tradeoffs"] || alt["pros"] ||
        ""

    reversible =
      case alt["reversible"] do
        true -> "Yes"
        false -> "No"
        val when is_binary(val) and val != "" -> val
        _ -> "—"
      end

    recommended? =
      alt["recommended"] == true or
        recommendation == idx or
        (is_binary(recommendation) and
           (String.downcase(String.trim(recommendation)) == String.downcase(String.trim(label)) or
              String.contains?(String.downcase(recommendation), String.downcase(label))))

    %{
      index: idx,
      label: to_string(label),
      detail: to_string(detail),
      reversible: reversible,
      recommended?: recommended?
    }
  end

  defp normalize_alternative(alt, idx, recommendation) do
    label = to_string(alt)

    recommended? =
      recommendation == idx or
        (is_binary(recommendation) and
           String.downcase(String.trim(recommendation)) == String.downcase(String.trim(label)))

    %{
      index: idx,
      label: label,
      detail: "",
      reversible: "—",
      recommended?: recommended?
    }
  end

  @doc """
  Normalizes a finished `result` message and/or `Run.result_json` for UI rendering.
  """
  def result_data(%Message{} = msg, run) do
    meta = msg.metadata || %{}
    run_res = if run && is_map(run.result_json), do: run.result_json, else: %{}

    outcome = meta["outcome"] || run_res["outcome"] || (run && run.status) || "finished"
    reviewed = Map.get(meta, "reviewed", Map.get(run_res, "reviewed"))
    reviews = meta["reviews"] || run_res["reviews"] || 0
    verdict = Map.get(meta, "verdict", run_res["verdict"])
    turns = meta["turns"] || run_res["turns"]

    meta_reason = non_blank_str(meta["reason"])
    run_result_reason = non_blank_str(run_res["reason"])
    error_message_reason = non_blank_str(run && run.error_message)

    reason =
      meta_reason ||
        run_result_reason ||
        error_message_reason

    reason_from_error_message? =
      is_nil(meta_reason) and is_nil(run_result_reason) and not is_nil(error_message_reason)

    reason_format =
      if to_string(outcome) == "error" or
           (reason_from_error_message? and not is_nil(run) and run.status == "error"),
         do: :plain,
         else: :markdown

    resumable? = run_res["resumable"] == true or meta["resumable"] == true

    blocked_or_incomplete? =
      to_string(outcome) not in ["finished", "passed"] or
        (not is_nil(run) and run.status in ["blocked", "error", "cancelled"])

    cost_usd =
      meta["total_cost_usd"] || meta["cost_usd"] || run_res["total_cost_usd"] ||
        run_res["cost_usd"] || (run && run.cost_usd) || 0.0

    findings = normalize_findings(meta["findings"] || run_res["findings"] || [])

    files =
      normalize_files(
        meta["files"] || meta["diff_files"] || run_res["files"] || run_res["diff_files"] || []
      )

    report_from_body? = is_nil(meta["report"]) and is_nil(run_res["report"])
    report = meta["report"] || run_res["report"] || msg.body

    report_format =
      if to_string(outcome) == "error" and report_from_body?, do: :plain, else: :markdown

    %{
      outcome: to_string(outcome),
      outcome_label: outcome_label(to_string(outcome)),
      blocked_or_incomplete?: blocked_or_incomplete?,
      reason:
        reason || if(blocked_or_incomplete?, do: default_outcome_reason(to_string(outcome))),
      reason_format: reason_format,
      turns: turns,
      resumable?: resumable?,
      reviewed: reviewed == true,
      reviews: reviews,
      verdict: verdict,
      cost_usd: cost_usd,
      findings: findings,
      files: files,
      report: report,
      report_format: report_format
    }
  end

  defp normalize_findings(findings) when is_list(findings) do
    Enum.map(findings, fn
      f when is_map(f) ->
        %{
          severity: f["severity"] || f[:severity] || "note",
          summary: f["summary"] || f[:summary] || f["message"] || inspect(f),
          path: f["path"] || f[:path],
          line: f["line"] || f[:line]
        }

      other ->
        %{severity: "note", summary: to_string(other), path: nil, line: nil}
    end)
  end

  defp normalize_findings(_), do: []

  defp normalize_files(files) when is_list(files) do
    Enum.flat_map(files, fn
      f when is_map(f) ->
        case f["path"] || f[:path] do
          path when is_binary(path) ->
            if String.trim(path) == "" do
              []
            else
              [
                %{
                  path: path,
                  additions: normalize_nonneg_integer(f["additions"] || f[:additions]),
                  deletions: normalize_nonneg_integer(f["deletions"] || f[:deletions])
                }
              ]
            end

          _ ->
            []
        end

      path when is_binary(path) ->
        if String.trim(path) == "" do
          []
        else
          [%{path: path, additions: 0, deletions: 0}]
        end

      _ ->
        []
    end)
  end

  defp normalize_files(_), do: []

  defp normalize_nonneg_integer(value) when is_integer(value) and value >= 0, do: value
  defp normalize_nonneg_integer(_), do: 0

  @doc """
  Parses raw unified diff text into per-file sections with line numbers and line types.
  """
  def parse_unified_diff(nil), do: []
  def parse_unified_diff(""), do: []

  def parse_unified_diff(raw) when is_binary(raw) do
    raw
    |> String.replace("\r\n", "\n")
    |> String.split(~r/(?=^diff --git )/m, trim: true)
    |> Enum.map(&parse_diff_section/1)
  end

  defp parse_diff_section(section) do
    lines = String.split(section, "\n")

    path =
      case List.first(lines) do
        <<"diff --git a/", rest::binary>> ->
          case String.split(rest, " b/", parts: 2) do
            [_a, b] -> String.trim(b)
            _ -> String.trim(rest)
          end

        _ ->
          "changes.diff"
      end

    {parsed_lines, _old_ln, _new_ln, additions, deletions} =
      Enum.reduce(lines, {[], 0, 0, 0, 0}, fn line, {acc, old_ln, new_ln, adds, dels} ->
        cond do
          String.starts_with?(line, "diff --git ") or
            String.starts_with?(line, "index ") or
            String.starts_with?(line, "--- ") or
            String.starts_with?(line, "+++ ") or
            String.starts_with?(line, "new file mode") or
              String.starts_with?(line, "deleted file mode") ->
            {acc, old_ln, new_ln, adds, dels}

          String.starts_with?(line, "@@") ->
            {o, n} = parse_hunk_header(line)
            entry = %{kind: :hunk, line_no: "", prefix: "", text: line}
            {[entry | acc], o, n, adds, dels}

          String.starts_with?(line, "+") ->
            entry = %{
              kind: :add,
              line_no: to_string(new_ln),
              prefix: "+",
              text: String.slice(line, 1..-1//1)
            }

            {[entry | acc], old_ln, new_ln + 1, adds + 1, dels}

          String.starts_with?(line, "-") ->
            entry = %{
              kind: :del,
              line_no: to_string(old_ln),
              prefix: "−",
              text: String.slice(line, 1..-1//1)
            }

            {[entry | acc], old_ln + 1, new_ln, adds, dels + 1}

          String.starts_with?(line, " ") ->
            entry = %{
              kind: :ctx,
              line_no: to_string(new_ln),
              prefix: " ",
              text: String.slice(line, 1..-1//1)
            }

            {[entry | acc], old_ln + 1, new_ln + 1, adds, dels}

          line == "" ->
            {acc, old_ln, new_ln, adds, dels}

          true ->
            entry = %{kind: :meta, line_no: "", prefix: "", text: line}
            {[entry | acc], old_ln, new_ln, adds, dels}
        end
      end)

    %{
      path: path,
      additions: additions,
      deletions: deletions,
      lines: Enum.reverse(parsed_lines)
    }
  end

  defp parse_hunk_header(line) do
    case Regex.run(~r/@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/, line) do
      [_, o, n] -> {String.to_integer(o), String.to_integer(n)}
      _ -> {1, 1}
    end
  end

  def default_pr_title(%Thread{} = thread, spec_content) do
    summary = parse_spec_summary(spec_content, thread.title)
    summary.title || thread.title
  end

  def default_pr_body(%Thread{} = thread, spec_content, latest_run, verification \\ nil) do
    summary = parse_spec_summary(spec_content, thread.title)

    req_lines =
      case summary.requirements do
        [] -> ""
        reqs -> "\n\n### Requirements\n" <> Enum.map_join(reqs, "\n", &"- #{&1.id}: #{&1.text}")
      end

    cost_line =
      if latest_run && is_number(latest_run.cost_usd) do
        "\n\nRun cost: #{format_cost(latest_run.cost_usd)} (Builder: `#{thread.builder}`, Reviewer: `#{thread.reviewer}`)"
      else
        ""
      end

    intro = summary.summary || "Implements spec `#{thread.slug}`."

    verification_section = VerificationServer.format_verification_markdown(verification)

    [
      GitPr.blocked_note(latest_run),
      String.trim(intro <> req_lines <> cost_line),
      verification_section
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  defp verification_cta_slot(
         assigns,
         active_thread,
         messages,
         latest_run,
         run_active?,
         planner_active?
       ) do
    v = Map.get(assigns, :latest_verification)

    pr_open? =
      (is_binary(active_thread.pr_url) and active_thread.pr_url != "") or
        active_thread.status in ["pr_open", "merged", "closed"]

    has_card? =
      not is_nil(v) and
        Enum.any?(messages, fn msg ->
          msg.kind == "verification" and (msg.metadata || %{})["verification_id"] == v.id
        end)

    matches_latest_run? =
      not is_nil(latest_run) and latest_run.status == "finished" and v != nil and
        v.run_id == latest_run.id

    cond do
      pr_open? or run_active? or planner_active? or not has_card? or not matches_latest_run? ->
        nil

      v.status == "planned" ->
        :verification_run

      v.status in ["planning", "running"] ->
        :verification_none

      v.status == "unsafe" ->
        :verification_fix_gates

      v.status in ["safe", "incomplete", "unavailable", "error"] ->
        :verification_open_pr

      true ->
        nil
    end
  end

  # --- Run stream tool segments ---

  @tool_states ~w(started ok error unknown)
  @exploration_tools ~w(read grep find ls)

  @doc """
  Returns the ID of the currently eligible detailed tool segment that may show
  live activity, or nil. Eligibility requires live_working? to be exactly true
  and the latest qualifying message to be an unresolved detailed tool segment.
  """
  def active_tool_message_id(messages, live_working?) when is_list(messages) do
    if live_working? == true do
      candidate =
        messages
        |> Enum.filter(&tool_activity_candidate?/1)
        |> List.last()

      case candidate do
        %Message{} = msg ->
          meta = if is_map(msg.metadata), do: msg.metadata, else: %{}

          with {:ok, detail} <- tool_detail(msg),
               true <- msg.role == "builder" and msg.kind == "progress",
               true <- blank_phase?(meta),
               true <- not Map.has_key?(meta, "warning"),
               true <- Enum.any?(detail.steps, &(&1["state"] == "started")) do
            msg.id
          else
            _ -> nil
          end

        _ ->
          nil
      end
    else
      nil
    end
  end

  def active_tool_message_id(_, _), do: nil

  defp tool_activity_candidate?(%Message{} = msg) do
    meta = msg.metadata || %{}

    msg.role in ["builder", "reviewer"] or msg.kind in ["decision", "error", "result"] or
      (is_map(meta) and meta["phase"] == "resume")
  end

  defp tool_activity_candidate?(_), do: false

  @doc "Returns {:ok, detail} when metadata carries valid detailed tool steps."
  def tool_detail(%Message{metadata: meta}), do: tool_detail(meta)

  def tool_detail(%{} = meta) do
    count = meta["tool_count"]
    completed = meta["completed_count"]
    steps = meta["tool_steps"]

    with true <- is_integer(count) and count > 0,
         true <- is_integer(completed),
         true <- is_list(steps),
         true <- length(steps) == count,
         {:ok, parsed} <- parse_tool_steps(steps),
         true <- Enum.count(parsed, &(&1["state"] != "started")) == completed do
      {:ok, %{count: count, completed: completed, steps: parsed}}
    else
      _ -> :invalid
    end
  end

  def tool_detail(_), do: :invalid

  defp parse_tool_steps(steps) do
    Enum.reduce_while(steps, {:ok, []}, fn step, {:ok, acc} ->
      case parse_tool_step(step) do
        {:ok, parsed} -> {:cont, {:ok, acc ++ [parsed]}}
        :error -> {:halt, :invalid}
      end
    end)
  end

  defp parse_tool_step(%{} = step) do
    keys = step |> Map.keys() |> Enum.sort()
    name = step["name"]
    state = step["state"]

    if keys == ["name", "state"] and is_binary(name) and String.trim(name) != "" and
         state in @tool_states do
      {:ok, %{"name" => name, "state" => state}}
    else
      :error
    end
  end

  defp parse_tool_step(_), do: :error

  defp blank_phase?(%{} = meta) do
    case meta["phase"] do
      nil -> true
      value when is_binary(value) -> String.trim(value) == ""
      _ -> false
    end
  end

  defp blank_phase?(_), do: true

  @doc "Fallback neutral summary for an aggregate or invalid tool segment."
  def fallback_tool_summary(%Message{} = msg) do
    body = msg.body

    if is_binary(body) and String.trim(body) != "" do
      body
    else
      meta = if is_map(msg.metadata), do: msg.metadata, else: %{}
      count = if is_integer(meta["tool_count"]), do: meta["tool_count"], else: 0
      completed = meta["completed_count"]
      steps_text = if count == 1, do: "1 tool step", else: "#{count} tool steps"

      completed_text =
        if is_integer(completed) and completed >= 0 and completed <= count,
          do: " · #{completed} completed",
          else: ""

      names =
        case meta["recent_tools"] do
          list when is_list(list) ->
            list
            |> Enum.filter(&(is_binary(&1) and String.trim(&1) != ""))
            |> Enum.take(-5)

          _ ->
            []
        end

      names_text = if names != [], do: " (#{Enum.join(names, ", ")})", else: ""
      steps_text <> completed_text <> names_text
    end
  end

  @doc "Splits a detailed tool segment into standalone steps and exploration trees."
  def tool_entries(%Message{} = msg, active_message_id) do
    case tool_detail(msg) do
      {:ok, detail} ->
        eligible? = active_message_id != nil and msg.id == active_message_id
        fold_tool_entries(detail.steps, msg.id, eligible?)

      :invalid ->
        [%{kind: :summary, text: fallback_tool_summary(msg), scopes: [:tools]}]
    end
  end

  defp fold_tool_entries(steps, message_id, eligible?) do
    steps
    |> Enum.with_index()
    |> do_fold_entries(message_id, eligible?, [])
  end

  defp do_fold_entries([], _message_id, _eligible?, acc), do: Enum.reverse(acc)

  defp do_fold_entries([{step, idx} | rest], message_id, eligible?, acc) do
    if exploration_success?(step) do
      {run, remaining} =
        Enum.split_while([{step, idx} | rest], fn {s, _} -> exploration_success?(s) end)

      case run do
        [{single, _}] ->
          entry = step_entry(single, eligible?)
          do_fold_entries(remaining, message_id, eligible?, [entry | acc])

        many ->
          items = Enum.map(many, fn {s, _} -> s end)
          first_idx = elem(hd(run), 1)

          entry = %{
            kind: :tree,
            key: "#{message_id}:#{first_idx}",
            message_id: message_id,
            items: items,
            scopes: [:tools]
          }

          do_fold_entries(remaining, message_id, eligible?, [entry | acc])
      end
    else
      entry = step_entry(step, eligible?)
      do_fold_entries(rest, message_id, eligible?, [entry | acc])
    end
  end

  defp step_entry(step, eligible?) do
    state = step["state"]
    name = step["name"]
    down = String.downcase(name)

    scopes =
      cond do
        state == "error" -> [:tools, :errors]
        state == "ok" and down == "write" -> [:tools, :diffs]
        true -> [:tools]
      end

    %{
      kind: :step,
      step: step,
      eligible: eligible?,
      scopes: scopes
    }
  end

  defp exploration_success?(%{"state" => "ok", "name" => name}) when is_binary(name) do
    String.downcase(name) in @exploration_tools
  end

  defp exploration_success?(_), do: false

  @doc "True when a tool step is a successful exploration call."
  def exploration_tool?(%{"name" => name}) when is_binary(name),
    do: String.downcase(name) in @exploration_tools

  def exploration_tool?(_), do: false

  @doc "Compact exploration counts in read, grep, find, ls order."
  def exploration_counts(items) do
    names = Enum.map(items, &String.downcase(&1["name"]))

    Enum.flat_map(@exploration_tools, fn tool ->
      case Enum.count(names, &(&1 == tool)) do
        0 -> []
        n -> ["#{n} #{tool}"]
      end
    end)
    |> Enum.join(", ")
  end
end
