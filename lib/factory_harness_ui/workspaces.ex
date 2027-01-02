defmodule FactoryHarnessUi.Workspaces do
  @moduledoc """
  Context for managing workspaces, tracked local repositories, and sticky model defaults.
  """

  require Logger
  import Ecto.Query, warn: false

  alias FactoryHarnessUi.{ModelCatalog, Models, PlannerSelection, Reasoning}
  alias FactoryHarnessUi.Repo
  alias FactoryHarnessUi.Runtime.SandboxPolicy
  alias FactoryHarnessUi.Workspaces.Workspace

  @pubsub FactoryHarnessUi.PubSub

  def workspace_topic(workspace_id), do: "workspace:#{workspace_id}"

  def subscribe(workspace_id) do
    Phoenix.PubSub.subscribe(@pubsub, workspace_topic(workspace_id))
  end

  def broadcast(workspace_id, message) do
    Phoenix.PubSub.broadcast(@pubsub, workspace_topic(workspace_id), message)
  end

  def list_workspaces do
    user_id =
      case FactoryHarnessUi.CloudAuth.identity() do
        %{user: %{"id" => id}} -> id
        _ -> ""
      end

    Workspace
    |> where([w], w.sync_mode == "local" or w.cloud_user_id == ^user_id)
    |> order_by([w], asc: w.inserted_at, asc: w.id)
    |> Repo.all()
  end

  def get_workspace(id), do: Repo.get(Workspace, id)

  def get_workspace!(id), do: Repo.get!(Workspace, id)

  @doc """
  Returns the workspace's configured General / Utility model ID, falling back
  to `Models.default_utility_model/0` when unset.
  """
  @spec effective_utility_model(Workspace.t() | nil) :: String.t()
  def effective_utility_model(%Workspace{default_utility: model})
      when is_binary(model) do
    trimmed = String.trim(model)
    if trimmed == "", do: Models.default_utility_model(), else: trimmed
  end

  def effective_utility_model(_), do: Models.default_utility_model()

  @doc """
  Returns the workspace's configured General / Utility reasoning level, or `nil`.
  """
  @spec effective_utility_reasoning(Workspace.t() | nil) :: String.t() | nil
  def effective_utility_reasoning(%Workspace{default_utility_reasoning: level})
      when is_binary(level) do
    trimmed = String.trim(level)
    if trimmed == "", do: nil, else: trimmed
  end

  def effective_utility_reasoning(_), do: nil

  @spec effective_conversation_model(Workspace.t() | nil) :: String.t()
  def effective_conversation_model(%Workspace{default_conversation: model})
      when is_binary(model) do
    trimmed = String.trim(model)
    if trimmed == "", do: Models.default_conversation_model(), else: trimmed
  end

  def effective_conversation_model(_), do: Models.default_conversation_model()

  @spec effective_conversation_reasoning(Workspace.t() | nil) :: String.t() | nil
  def effective_conversation_reasoning(%Workspace{default_conversation_reasoning: level})
      when is_binary(level) do
    trimmed = String.trim(level)
    if trimmed == "", do: nil, else: trimmed
  end

  def effective_conversation_reasoning(_), do: nil

  @spec effective_decision_model(Workspace.t() | nil) :: String.t()
  def effective_decision_model(%Workspace{default_decision: model}) when is_binary(model) do
    trimmed = String.trim(model)
    if trimmed == "", do: Models.default_decision_model(), else: trimmed
  end

  def effective_decision_model(_), do: Models.default_decision_model()

  @spec effective_vision_model(Workspace.t() | nil) :: String.t()
  def effective_vision_model(%Workspace{default_vision: model}) when is_binary(model) do
    trimmed = String.trim(model)
    if trimmed == "", do: Models.default_vision_model(), else: trimmed
  end

  def effective_vision_model(_), do: Models.default_vision_model()

  @spec effective_judgement_model(Workspace.t() | nil) :: String.t()
  def effective_judgement_model(%Workspace{default_judgement: model} = workspace)
      when is_binary(model) do
    trimmed = String.trim(model)
    if trimmed == "", do: effective_decision_model(workspace), else: trimmed
  end

  def effective_judgement_model(%Workspace{} = workspace), do: effective_decision_model(workspace)
  def effective_judgement_model(_), do: Models.default_decision_model()

  def create_workspace(attrs) do
    %Workspace{}
    |> Workspace.changeset(attrs)
    |> Repo.insert()
  end

  def update_workspace(%Workspace{} = workspace, attrs) do
    with {:ok, updated} <- workspace |> Workspace.changeset(attrs) |> Repo.update() do
      broadcast(updated.id, {:workspace_updated, updated.id})
      {:ok, updated}
    end
  end

  # --- Workspace Repository Management ---

  @git_status_timeout_ms 2_000
  @git_output_limit_bytes 262_144

  @doc """
  Inspects every local repository path bound to `workspace` and returns status
  metadata (filesystem existence, Git state, branch, origin remote, dirty flag,
  and open/total thread counts). Safe and bounded even when paths are missing.
  """
  @spec list_repo_statuses(Workspace.t()) :: [map()]
  def list_repo_statuses(%Workspace{} = workspace) do
    counts_by_path = thread_counts_by_repo_path(workspace.id)

    Enum.map(workspace.repo_paths || [], fn path ->
      exists? = is_binary(path) and path != "" and File.dir?(path)
      git_info = if exists?, do: inspect_git_repo(path), else: missing_git_info()
      {active_count, total_count} = Map.get(counts_by_path, path, {0, 0})

      %{
        path: path,
        basename: repo_basename(path),
        exists?: exists?,
        git_repo?: git_info.git_repo?,
        branch: git_info.branch,
        remote_url: git_info.remote_url,
        dirty?: git_info.dirty?,
        active_thread_count: active_count,
        total_thread_count: total_count
      }
    end)
  end

  @doc """
  Normalizes and adds `raw_path` to `workspace.repo_paths` after validating
  that the directory exists on disk and is not already linked.
  """
  @spec add_repo_path(Workspace.t(), String.t()) ::
          {:ok, Workspace.t()} | {:error, atom() | Ecto.Changeset.t()}
  def add_repo_path(%Workspace{} = workspace, raw_path) do
    with {:ok, path} <- normalize_local_path(raw_path),
         :ok <- validate_directory_exists(path) do
      edit_local_repos(workspace, fn existing ->
        with :ok <- validate_not_linked(path, existing), do: {:ok, existing ++ [path]}
      end)
    end
  end

  @doc """
  Atomically replaces `old_path` with `new_path` in `workspace.repo_paths`
  (preserving position). When `retarget_threads: true` (the default), all
  non-archived non-general threads in `workspace` pointing at `old_path` are
  updated to `new_path` in the same transaction.
  """
  @spec replace_repo_path(Workspace.t(), String.t(), String.t(), keyword()) ::
          {:ok, Workspace.t(), non_neg_integer()} | {:error, atom() | Ecto.Changeset.t()}
  def replace_repo_path(%Workspace{} = workspace, old_path, new_path, opts \\ []) do
    with {:ok, path} <- normalize_local_path(new_path),
         :ok <- validate_directory_exists(path) do
      replace = fn existing ->
        with :ok <- validate_present_in_workspace(old_path, existing),
             :ok <- validate_not_linked(path, List.delete(existing, old_path)) do
          {:ok,
           Enum.map(existing, fn current -> if current == old_path, do: path, else: current end)}
        end
      end

      retarget = fn ->
        if Keyword.get(opts, :retarget_threads, true) and old_path != path do
          retarget_open_threads_in_tx(workspace.id, old_path, path)
        else
          []
        end
      end

      edit_local_repos(workspace, replace, retarget)
    end
  end

  @doc """
  Removes `target_path` from `workspace.repo_paths`, refusing with
  `{:error, :last_repository}` when only one repository remains.
  """
  @spec remove_repo_path(Workspace.t(), String.t()) ::
          {:ok, Workspace.t()} | {:error, atom() | Ecto.Changeset.t()}
  def remove_repo_path(%Workspace{} = workspace, target_path) do
    edit_local_repos(workspace, fn existing ->
      with :ok <- validate_present_in_workspace(target_path, existing) do
        if length(existing) <= 1,
          do: {:error, :last_repository},
          else: {:ok, List.delete(existing, target_path)}
      end
    end)
  end

  # Linking binds aliases to local paths. Serialize with Sync.Link.create/2 and
  # check the persisted mode and paths even when the page predates the link.
  defp edit_local_repos(workspace, edit, retarget \\ nil) do
    result =
      Repo.transact(
        fn ->
          case Repo.get(Workspace, workspace.id) do
            %Workspace{sync_mode: "local"} = current ->
              with {:ok, paths} <- edit.(current.repo_paths),
                   {:ok, updated} <-
                     current |> Workspace.changeset(%{repo_paths: paths}) |> Repo.update() do
                {:ok, {updated, if(retarget, do: retarget.(), else: [])}}
              end

            nil ->
              {:error, :not_found}

            _ ->
              {:error, :linked_workspace}
          end
        end,
        mode: :immediate
      )

    with {:ok, {updated, thread_ids}} <- result do
      broadcast(updated.id, {:workspace_updated, updated.id})

      Enum.each(thread_ids, fn thread_id ->
        FactoryHarnessUi.Threads.broadcast_thread_updated({thread_id, updated.id})
      end)

      if retarget, do: {:ok, updated, length(thread_ids)}, else: {:ok, updated}
    end
  end

  defp thread_counts_by_repo_path(workspace_id) do
    from(t in FactoryHarnessUi.Threads.Thread,
      where: t.workspace_id == ^workspace_id and t.thread_type != "general",
      group_by: t.repo_path,
      select: {
        t.repo_path,
        count(t.id),
        fragment("SUM(CASE WHEN ? IS NULL THEN 1 ELSE 0 END)", t.archived_at)
      }
    )
    |> Repo.all()
    |> Map.new(fn {path, total, active} ->
      {path, {active || 0, total || 0}}
    end)
  end

  defp retarget_open_threads_in_tx(workspace_id, old_path, new_path) do
    query =
      from(t in FactoryHarnessUi.Threads.Thread,
        where:
          t.workspace_id == ^workspace_id and
            t.repo_path == ^old_path and
            is_nil(t.archived_at) and
            t.thread_type != "general"
      )

    thread_ids = query |> select([t], t.id) |> Repo.all()

    if thread_ids != [] do
      if FactoryHarnessUi.Threads.any_run_active?(thread_ids), do: Repo.rollback(:run_active)

      now = DateTime.utc_now() |> DateTime.truncate(:second)

      from(t in FactoryHarnessUi.Threads.Thread, where: t.id in ^thread_ids)
      |> Repo.update_all(set: [repo_path: new_path, updated_at: now])
    end

    thread_ids
  end

  defp normalize_local_path(raw) when is_binary(raw) do
    case String.trim(raw) do
      "" ->
        {:error, :blank_path}

      trimmed ->
        expanded = Path.expand(trimmed)
        normalized = if expanded == "/", do: "/", else: String.trim_trailing(expanded, "/")
        {:ok, normalized}
    end
  end

  defp normalize_local_path(_), do: {:error, :blank_path}

  defp validate_directory_exists(path) do
    if File.dir?(path), do: :ok, else: {:error, :not_a_directory}
  end

  defp validate_not_linked(path, existing) do
    if path in existing, do: {:error, :already_linked}, else: :ok
  end

  defp validate_present_in_workspace(path, existing) do
    if is_binary(path) and path in existing, do: :ok, else: {:error, :not_found}
  end

  defp repo_basename(path) when is_binary(path) and path != "" do
    path |> String.trim_trailing("/") |> Path.basename()
  end

  defp repo_basename(_), do: ""

  defp missing_git_info do
    %{git_repo?: false, branch: nil, remote_url: nil, dirty?: false}
  end

  defp inspect_git_repo(path) do
    case run_git_bounded(path, ["rev-parse", "--is-inside-work-tree"]) do
      {:ok, out} ->
        if String.trim(out) == "true" do
          %{
            git_repo?: true,
            branch: git_branch(path),
            remote_url: git_remote_url(path),
            dirty?: git_dirty?(path)
          }
        else
          missing_git_info()
        end

      _ ->
        missing_git_info()
    end
  end

  defp git_branch(path) do
    case run_git_bounded(path, ["symbolic-ref", "--short", "HEAD"]) do
      {:ok, out} ->
        case String.trim(out) do
          "" -> git_detached_head(path)
          branch -> branch
        end

      _ ->
        git_detached_head(path)
    end
  end

  defp git_detached_head(path) do
    case run_git_bounded(path, ["rev-parse", "--short", "HEAD"]) do
      {:ok, out} ->
        case String.trim(out) do
          "" -> nil
          sha -> "detached@" <> sha
        end

      _ ->
        nil
    end
  end

  defp git_remote_url(path) do
    case run_git_bounded(path, ["remote", "get-url", "origin"]) do
      {:ok, out} ->
        case String.trim(out) do
          "" -> nil
          url -> display_remote(url)
        end

      _ ->
        nil
    end
  end

  defp display_remote(url) do
    if String.contains?(url, "://") do
      case URI.new(url) do
        {:ok, uri} ->
          URI.to_string(%{uri | authority: nil, userinfo: nil, query: nil, fragment: nil})

        {:error, _} ->
          nil
      end
    else
      # Preserve Git's scp-style origins, e.g. git@host:team/repo.git.
      url
    end
  end

  defp git_dirty?(path) do
    case run_git_bounded(path, ["status", "--porcelain=v1", "--ignore-submodules=all"]) do
      {:ok, out} -> String.trim(out) != ""
      _ -> nil
    end
  end

  defp run_git_bounded(path, args, timeout \\ @git_status_timeout_ms) do
    case System.find_executable("git") do
      nil ->
        {:error, :git_missing}

      git_bin ->
        port =
          Port.open({:spawn_executable, git_bin}, [
            :binary,
            :exit_status,
            :stderr_to_stdout,
            args: [
              "--no-pager",
              "--no-optional-locks",
              "-c",
              "core.fsmonitor=false",
              "-c",
              "core.hooksPath=/dev/null",
              "-C",
              path
              | args
            ],
            env: [{~c"GIT_TERMINAL_PROMPT", ~c"0"}, {~c"GIT_NO_LAZY_FETCH", ~c"1"}]
          ])

        try do
          collect_git_output(
            port,
            @git_output_limit_bytes,
            System.monotonic_time(:millisecond) + timeout,
            []
          )
        after
          if Port.info(port), do: Port.close(port)
        end
    end
  rescue
    _ -> {:error, :git_failed}
  end

  defp collect_git_output(port, remaining, deadline, chunks) do
    receive do
      {^port, {:data, bytes}} when byte_size(bytes) <= remaining ->
        collect_git_output(port, remaining - byte_size(bytes), deadline, [bytes | chunks])

      {^port, {:data, _bytes}} ->
        {:error, :too_large}

      {^port, {:exit_status, 0}} ->
        {:ok, chunks |> Enum.reverse() |> IO.iodata_to_binary()}

      {^port, {:exit_status, _code}} ->
        {:error, :git_failed}
    after
      max(0, deadline - System.monotonic_time(:millisecond)) ->
        {:error, :timeout}
    end
  end

  @doc "Returns the normalized `%SandboxPolicy{}` for `workspace`."
  @spec sandbox_policy(Workspace.t() | nil, keyword()) :: SandboxPolicy.t()
  def sandbox_policy(workspace, opts \\ [])
  def sandbox_policy(%Workspace{sandbox_policy: map}, opts), do: SandboxPolicy.from_map(map, opts)
  def sandbox_policy(_, opts), do: SandboxPolicy.from_map(%{}, opts)

  @doc "Normalizes and persists a workspace's local sandbox and egress policy."
  @spec update_sandbox_policy(Workspace.t(), map() | SandboxPolicy.t()) ::
          {:ok, Workspace.t()} | {:error, Ecto.Changeset.t()}
  def update_sandbox_policy(%Workspace{} = workspace, attrs) do
    policy_map = attrs |> SandboxPolicy.from_map() |> SandboxPolicy.to_map()
    update_workspace(workspace, %{sandbox_policy: policy_map})
  end

  @doc """
  Persists the latest planner/builder/reviewer/utility defaults on the workspace
  so newly created threads and utility tasks inherit them automatically.
  A workhorse planner is an explicit choice for one thread and never replaces
  the local default.
  """
  def update_model_defaults(%Workspace{} = workspace, attrs) when is_map(attrs) do
    planner =
      fetch_non_blank(attrs, [:default_planner, "default_planner", :planner, "planner"]) ||
        workspace.default_planner

    builder =
      fetch_non_blank(attrs, [:default_builder, "default_builder", :builder, "builder"]) ||
        workspace.default_builder

    reviewer =
      fetch_non_blank(attrs, [:default_reviewer, "default_reviewer", :reviewer, "reviewer"]) ||
        workspace.default_reviewer

    utility_keys = [:default_utility, "default_utility", :utility, "utility"]

    utility =
      if has_any_key?(attrs, utility_keys) do
        fetch_non_blank(attrs, utility_keys)
      else
        workspace.default_utility
      end

    conversation =
      optional_role_update(
        attrs,
        [
          :default_conversation,
          "default_conversation",
          :conversation,
          "conversation",
          :conversation_model,
          "conversation_model"
        ],
        workspace.default_conversation
      )

    decision =
      optional_role_update(
        attrs,
        [:default_decision, "default_decision", :decision, "decision"],
        workspace.default_decision
      )

    vision =
      optional_role_update(
        attrs,
        [:default_vision, "default_vision", :vision, "vision"],
        workspace.default_vision
      )

    judgement =
      optional_role_update(
        attrs,
        [:default_judgement, "default_judgement", :judgement, "judgement"],
        workspace.default_judgement
      )

    with {:ok, conversation_reasoning} <- resolve_workspace_level(workspace, :conversation, attrs),
         {:ok, planner_reasoning} <- resolve_workspace_level(workspace, :planner, attrs),
         {:ok, builder_reasoning} <- resolve_workspace_level(workspace, :builder, attrs),
         {:ok, reviewer_reasoning} <- resolve_workspace_level(workspace, :reviewer, attrs),
         {:ok, utility_reasoning} <- resolve_workspace_level(workspace, :utility, attrs) do
      pi_planner? = PlannerSelection.harness(planner) == "pi"

      normalized = %{
        default_conversation: conversation,
        default_conversation_reasoning: conversation_reasoning,
        default_planner: if(pi_planner?, do: workspace.default_planner, else: planner),
        default_planner_reasoning:
          if(pi_planner?, do: workspace.default_planner_reasoning, else: planner_reasoning),
        default_builder: builder,
        default_builder_reasoning: builder_reasoning,
        default_reviewer: reviewer,
        default_reviewer_reasoning: reviewer_reasoning,
        default_utility: utility,
        default_utility_reasoning: utility_reasoning,
        default_decision: decision,
        default_vision: vision,
        default_judgement: judgement
      }

      unchanged? =
        normalized.default_conversation == workspace.default_conversation and
          normalized.default_conversation_reasoning == workspace.default_conversation_reasoning and
          normalized.default_planner == workspace.default_planner and
          normalized.default_planner_reasoning == workspace.default_planner_reasoning and
          normalized.default_builder == workspace.default_builder and
          normalized.default_builder_reasoning == workspace.default_builder_reasoning and
          normalized.default_reviewer == workspace.default_reviewer and
          normalized.default_reviewer_reasoning == workspace.default_reviewer_reasoning and
          normalized.default_utility == workspace.default_utility and
          normalized.default_utility_reasoning == workspace.default_utility_reasoning and
          normalized.default_decision == workspace.default_decision and
          normalized.default_vision == workspace.default_vision and
          normalized.default_judgement == workspace.default_judgement

      if unchanged? do
        {:ok, workspace}
      else
        with {:ok, updated} <-
               workspace |> Workspace.model_defaults_changeset(normalized) |> Repo.update() do
          broadcast(updated.id, {:workspace_updated, updated.id})
          {:ok, updated}
        end
      end
    end
  end

  @doc """
  Alias for `update_model_defaults/2`.
  """
  def update_workspace_defaults(%Workspace{} = workspace, attrs) when is_map(attrs) do
    update_model_defaults(workspace, attrs)
  end

  @doc """
  Sets one role's default model and/or reasoning level on `/models`,
  applying the reasoning write rules. Stores a Pi planner default and
  refuses an unsupported Builder or Reviewer.
  """
  def set_role_default(%Workspace{} = workspace, role, attrs)
      when role in [
             :conversation,
             :planner,
             :builder,
             :reviewer,
             :utility,
             :decision,
             :vision,
             :judgement
           ] and
             is_map(attrs) do
    set_role_defaults(workspace, %{role => attrs})
  end

  @doc "Validates all role assignments before saving and broadcasting one workspace change."
  def set_role_defaults(%Workspace{} = workspace, assignments) do
    catalog = ModelCatalog.snapshot()

    result =
      Enum.reduce_while(assignments, {:ok, %{}}, fn {role, attrs}, {:ok, changes} ->
        case role_default_fields(workspace, role, attrs, catalog) do
          {:ok, fields} -> {:cont, {:ok, Map.merge(changes, fields)}}
          {:error, _} = error -> {:halt, error}
        end
      end)

    with {:ok, fields} <- result,
         false <- Map.take(workspace, Map.keys(fields)) == fields,
         {:ok, updated} <-
           workspace |> Workspace.model_defaults_changeset(fields) |> Repo.update() do
      broadcast(updated.id, {:workspace_updated, updated.id})
      {:ok, updated}
    else
      true -> {:ok, workspace}
      {:error, _} = error -> error
    end
  end

  defp role_default_fields(workspace, role, attrs, catalog) do
    supplied_model =
      if has_any_key?(attrs, [:model, "model"]),
        do: fetch_raw(attrs, [:model, "model"]),
        else: :absent

    supplied_level =
      if has_any_key?(attrs, [:reasoning, "reasoning"]),
        do: fetch_raw(attrs, [:reasoning, "reasoning"]),
        else: :absent

    cond do
      supplied_model == :absent and supplied_level == :absent ->
        {:ok, %{}}

      role in [:decision, :vision, :judgement] ->
        field = model_field(role)
        model = if supplied_model == :absent, do: Map.get(workspace, field), else: supplied_model
        normalized = if is_binary(model) and String.trim(model) != "", do: String.trim(model)
        {:ok, %{field => normalized}}

      true ->
        stored_model =
          case role do
            :utility -> effective_utility_model(workspace)
            :conversation -> effective_conversation_model(workspace)
            _ -> Map.get(workspace, model_field(role))
          end

        stored_level = Map.get(workspace, reasoning_field(role))

        case Reasoning.resolve_write(
               role,
               stored_model,
               stored_level,
               supplied_model,
               supplied_level,
               catalog
             ) do
          {:ok, model, level} ->
            if role in [:builder, :reviewer] and not Models.harness_supported?(model, catalog) do
              {:error, changeset_error(workspace, model_field(role), "is not supported")}
            else
              {:ok, %{model_field(role) => model, reasoning_field(role) => level}}
            end

          {:error, field, message} ->
            {:error, changeset_error(workspace, workspace_field(field), message)}
        end
    end
  end

  defp optional_role_update(attrs, keys, fallback) do
    if has_any_key?(attrs, keys) do
      fetch_non_blank(attrs, keys)
    else
      fallback
    end
  end

  defp resolve_workspace_level(workspace, role, attrs) do
    keys = [
      String.to_atom("default_#{role}_reasoning"),
      "default_#{role}_reasoning",
      String.to_atom("#{role}_reasoning"),
      "#{role}_reasoning"
    ]

    if has_any_key?(attrs, keys) do
      value = fetch_raw(attrs, keys)

      case Reasoning.parse_level(value) do
        {:ok, level} ->
          {:ok, level}

        :error ->
          field = String.to_atom("default_#{role}_reasoning")
          {:error, changeset_error(workspace, field, "is invalid")}
      end
    else
      {:ok, Map.get(workspace, reasoning_field(role))}
    end
  end

  defp model_field(:conversation), do: :default_conversation
  defp model_field(:planner), do: :default_planner
  defp model_field(:builder), do: :default_builder
  defp model_field(:reviewer), do: :default_reviewer
  defp model_field(:utility), do: :default_utility
  defp model_field(:decision), do: :default_decision
  defp model_field(:vision), do: :default_vision
  defp model_field(:judgement), do: :default_judgement

  defp reasoning_field(:conversation), do: :default_conversation_reasoning
  defp reasoning_field(:planner), do: :default_planner_reasoning
  defp reasoning_field(:builder), do: :default_builder_reasoning
  defp reasoning_field(:reviewer), do: :default_reviewer_reasoning
  defp reasoning_field(:utility), do: :default_utility_reasoning

  defp workspace_field(:conversation), do: :default_conversation
  defp workspace_field(:planner), do: :default_planner
  defp workspace_field(:builder), do: :default_builder
  defp workspace_field(:reviewer), do: :default_reviewer
  defp workspace_field(:utility), do: :default_utility
  defp workspace_field(:decision), do: :default_decision
  defp workspace_field(:vision), do: :default_vision
  defp workspace_field(:judgement), do: :default_judgement
  defp workspace_field(:conversation_reasoning), do: :default_conversation_reasoning
  defp workspace_field(:planner_reasoning), do: :default_planner_reasoning
  defp workspace_field(:builder_reasoning), do: :default_builder_reasoning
  defp workspace_field(:reviewer_reasoning), do: :default_reviewer_reasoning
  defp workspace_field(:utility_reasoning), do: :default_utility_reasoning
  defp workspace_field(other), do: other

  defp changeset_error(workspace, field, message) do
    workspace
    |> Workspace.model_defaults_changeset(%{})
    |> Ecto.Changeset.add_error(field, message)
  end

  defp has_any_key?(map, keys), do: Enum.any?(keys, &Map.has_key?(map, &1))

  defp fetch_raw(map, keys) do
    Enum.find_value(keys, fn key ->
      if Map.has_key?(map, key), do: {:ok, Map.get(map, key)}
    end)
    |> case do
      {:ok, value} -> value
      _ -> nil
    end
  end

  def delete_workspace(%Workspace{} = workspace) do
    # A cascade would discard the only handles for cleaning up live databases.
    result =
      Repo.transact(
        fn ->
          case FactoryHarnessUi.FrozenData.list_active_runs(workspace) do
            [] ->
              ids =
                Repo.all(
                  from s in FactoryHarnessUi.Qa.Site,
                    where: s.workspace_id == ^workspace.id,
                    select: s.id
                )

              with {:ok, deleted} <- Repo.delete(workspace), do: {:ok, {deleted, ids}}

            _ ->
              {:error, :active_frozen_runs}
          end
        end,
        mode: :immediate
      )

    with {:ok, {deleted, site_ids}} <- result do
      # Clean up only after the cascade commits so a rejected deletion keeps every profile.
      Enum.each(site_ids, fn id ->
        case FactoryHarnessUi.Qa.AuthProfile.remove_file_only(id) do
          :ok ->
            :ok

          {:error, reason} ->
            Logger.warning(
              "QA profile cleanup failed for deleted site #{id} (#{inspect(reason)})"
            )
        end
      end)

      {:ok, deleted}
    end
  end

  def change_workspace(%Workspace{} = workspace, attrs \\ %{}) do
    Workspace.changeset(workspace, attrs)
  end

  defp fetch_non_blank(map, keys) do
    Enum.find_value(keys, fn key ->
      case Map.get(map, key) do
        val when is_binary(val) ->
          trimmed = String.trim(val)
          if trimmed != "", do: trimmed, else: nil

        _ ->
          nil
      end
    end)
  end
end
