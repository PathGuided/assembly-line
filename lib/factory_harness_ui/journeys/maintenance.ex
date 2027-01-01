defmodule FactoryHarnessUi.Journeys.Maintenance do
  @moduledoc """
  Opt-in, serialized post-merge drift monitor for workspace Product Graphs.

  Mirrors `FactoryHarnessUi.Architecture.Maintenance`:
  - Checks default-branch / HEAD Git commits across each bound repository.
  - Matches changed files against canonical `SCRN-###` surfaces' `source_files`.
  - Runs `Journeys.SurfacePolish.verify/4` when a refinement ID is supplied;
    otherwise flags touched surfaces as `needs_polish` (`dirty_by: ["merge:<sha>"]`)
    through CAS `Journeys.upsert_surface/3` writes.
  - Also provides `attach_verification_capture/4` to safely persist a fresh
    verification screenshot as a surface's `live_capture`.
  """
  use GenServer

  alias FactoryHarnessUi.{DesignArtifacts, Journeys, Workspaces}
  alias FactoryHarnessUi.Journeys.{Graph, Store, SurfacePolish}
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUi.Workspaces.Workspace

  @interval :timer.minutes(5)
  @policy_file "maintenance.json"
  @max_capture_bytes 10_485_760
  @allowed_image_exts ~w(.png .jpg .jpeg .webp)
  @sha_re ~r/\A[0-9a-f]{40}\z/

  # --- Public API ---------------------------------------------------------

  def start_link(_), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)

  @spec review(Workspace.t()) :: {:ok, map()} | {:error, term()}
  def review(%Workspace{} = ws) do
    repos = Enum.map(ws.repo_paths || [], &Path.basename/1) |> Enum.sort()
    consent = consent_digest(ws.id, repos)
    {:ok, %{workspace_id: ws.id, repos: repos, consent: consent}}
  end

  @spec status(Workspace.t()) :: map()
  def status(%Workspace{} = ws) do
    policy = load_policy(ws)

    state =
      if Process.whereis(__MODULE__),
        do: GenServer.call(__MODULE__, {:state, ws.id}),
        else: :idle

    %{
      enabled: policy["enabled"] == true,
      state: state || :idle,
      last_checked_at: policy["last_checked_at"],
      last_commits: policy["last_commits"] || %{}
    }
  end

  @spec change(Workspace.t(), {:enable, String.t()} | :check | :stop) :: :ok | {:error, term()}
  def change(%Workspace{} = ws, action) do
    if not DocBridge.writable?(ws) do
      {:error, :read_only}
    else
      if Process.whereis(__MODULE__) do
        GenServer.call(__MODULE__, {:change, ws, action}, 20_000)
      else
        apply_direct_change(ws, action)
      end
    end
  end

  @doc """
  Synchronously inspects bound repository changes against mapped surfaces and
  flags touched surfaces as `needs_polish` (`dirty_by: ["merge:<sha>"]`).

  Options:
  - `:changed_files` — `%{repo_basename => [rel_path, ...]}` override (useful for
    tests or callers that already computed a PR diff).
  - `:commit_sha` — explicit 40-char commit SHA (or `%{repo_basename => sha}`).
  - `:refinement_id` — if provided, verifies canonical polish publication via
    `SurfacePolish.verify/4` before flagging.
  """
  @spec check_workspace(Workspace.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def check_workspace(%Workspace{} = ws, opts \\ []) do
    if not DocBridge.writable?(ws) do
      {:error, :read_only}
    else
      policy = load_policy(ws)
      last_commits = policy["last_commits"] || %{}
      surfaces = Journeys.list_surfaces(ws.id)
      refinement_id = Keyword.get(opts, :refinement_id)

      {repo_changes, next_commits} =
        collect_repo_changes(ws, last_commits, opts)

      {flagged, verified, errors} =
        evaluate_surfaces(ws, surfaces, repo_changes, refinement_id)

      affected_journeys =
        case Journeys.workspace_graph(ws.id) do
          {:ok, graph} -> Graph.blast_radius(graph, flagged).affected_journeys
          _ -> []
        end

      now_iso = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

      _ =
        save_policy(
          ws,
          policy
          |> Map.put("last_checked_at", now_iso)
          |> Map.put("last_commits", next_commits)
        )

      {:ok,
       %{
         checked_repos: map_size(next_commits),
         flagged_surfaces: Enum.uniq(flagged),
         verified_polished: Enum.uniq(verified),
         affected_journeys: affected_journeys,
         errors: errors
       }}
    end
  end

  @doc """
  Copies a verified local screenshot into the workspace Product Graph's confined
  `captures/` directory and attaches it as the surface's `live_capture` via CAS.
  """
  @spec attach_verification_capture(Workspace.t(), String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def attach_verification_capture(%Workspace{} = ws, selector, source_path, opts \\ [])
      when is_binary(selector) and is_binary(source_path) do
    if not DocBridge.writable?(ws) do
      {:error, :read_only}
    else
      ext = source_path |> Path.extname() |> String.downcase()
      viewport = Keyword.get(opts, :viewport, "original")

      with true <- ext in @allowed_image_exts,
           {:ok, %{type: :regular, size: size}} when size > 0 and size <= @max_capture_bytes <-
             File.lstat(source_path),
           {:ok, bytes} when byte_size(bytes) <= @max_capture_bytes <- File.read(source_path),
           {:ok, root} <- Journeys.root_dir(ws.id),
           {:ok, %{record: surface, doc: doc, digest: digest}} <-
             Journeys.get_surface(ws.id, selector),
           :ok <- File.mkdir_p(Path.join(root, "captures")),
           {:ok, canonical_captures} <- DesignArtifacts.canonical_dir(Path.join(root, "captures")),
           true <- String.starts_with?(canonical_captures, root <> "/") do
        suffix = if viewport in ["1280", "1440", "390"], do: "-#{viewport}", else: ""
        filename = "#{surface.slug}-live#{suffix}#{ext}"
        rel_path = "captures/#{filename}"
        dest = Path.join(canonical_captures, filename)
        tmp = "#{dest}.tmp.#{System.unique_integer([:positive])}"

        with true <- regular_or_missing?(dest),
             :ok <- File.write(tmp, bytes, [:exclusive]),
             :ok <- File.rename(tmp, dest) do
          now_iso = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

          updated_doc =
            doc
            |> Map.put("live_capture", rel_path)
            |> Map.put("last_captured_at", now_iso)

          case Journeys.upsert_surface(ws.id, updated_doc, expected_sha256: digest) do
            {:ok, %{surface: updated}} ->
              {:ok, %{surface: updated, capture_path: rel_path}}

            error ->
              error
          end
        else
          err ->
            File.rm(tmp)
            err
        end
      else
        false -> {:error, :invalid_capture}
        {:ok, _} -> {:error, :invalid_capture}
        error -> error
      end
    end
  end

  # --- GenServer Implementation -------------------------------------------

  @impl true
  def init(_) do
    send(self(), :poll)
    {:ok, %{active: nil, queue: [], states: %{}}}
  end

  @impl true
  def handle_call({:state, id}, _, state), do: {:reply, state.states[id], state}

  def handle_call({:change, ws, :stop}, _, state) do
    policy = load_policy(ws) |> Map.put("enabled", false)

    case save_policy(ws, policy) do
      :ok ->
        state =
          case state.active do
            {%{id: id}, task} when id == ws.id ->
              Task.shutdown(task, :brutal_kill)
              %{state | active: nil}

            _ ->
              state
          end

        state = %{
          state
          | queue: Enum.reject(state.queue, &(&1.id == ws.id)),
            states: Map.delete(state.states, ws.id)
        }

        {:reply, :ok, dispatch(state)}

      error ->
        {:reply, error, state}
    end
  end

  def handle_call({:change, ws, action}, _, state) do
    case approve(ws, action) do
      :ok -> {:reply, :ok, enqueue(state, ws) |> dispatch()}
      error -> {:reply, error, state}
    end
  end

  @impl true
  def handle_info(:poll, state) do
    Process.send_after(self(), :poll, @interval)

    jobs =
      for ws <- Workspaces.list_workspaces(),
          DocBridge.writable?(ws),
          load_policy(ws)["enabled"] == true,
          do: ws

    {:noreply, Enum.reduce(jobs, state, &enqueue(&2, &1)) |> dispatch()}
  end

  def handle_info({ref, result}, %{active: {ws, %{ref: ref}}} = state) do
    Process.demonitor(ref, [:flush])
    state = put_in(state.states[ws.id], result)
    {:noreply, dispatch(%{state | active: nil})}
  end

  def handle_info(_, state), do: {:noreply, state}

  defp apply_direct_change(ws, :stop) do
    save_policy(ws, load_policy(ws) |> Map.put("enabled", false))
  end

  defp apply_direct_change(ws, action) do
    with :ok <- approve(ws, action),
         {:ok, _} <- check_workspace(ws) do
      :ok
    end
  end

  defp approve(ws, {:enable, consent}) do
    with {:ok, %{consent: ^consent}} <- review(ws) do
      policy =
        load_policy(ws)
        |> Map.put("enabled", true)
        |> Map.put("consent", consent)

      save_policy(ws, policy)
    else
      _ -> {:error, :scope_changed}
    end
  end

  defp approve(ws, :check) do
    if load_policy(ws)["enabled"] == true, do: :ok, else: {:error, :scope_changed}
  end

  defp approve(_, _), do: {:error, :invalid_action}

  defp enqueue(state, ws) do
    if match?({%{id: id}, _} when id == ws.id, state.active) or
         Enum.any?(state.queue, &(&1.id == ws.id)) do
      state
    else
      %{state | queue: state.queue ++ [ws], states: Map.put(state.states, ws.id, :queued)}
    end
  end

  defp dispatch(%{active: nil, queue: [ws | rest]} = state) do
    task =
      Task.async(fn ->
        case check_workspace(ws) do
          {:ok, _} -> :checked
          {:error, reason} -> {:error, reason}
        end
      end)

    %{state | active: {ws, task}, queue: rest, states: Map.put(state.states, ws.id, :checking)}
  end

  defp dispatch(state), do: state

  # --- Git Inspection & Surface Matching ----------------------------------

  defp collect_repo_changes(ws, last_commits, opts) do
    override_files = Keyword.get(opts, :changed_files)
    override_sha = Keyword.get(opts, :commit_sha)

    Enum.reduce(ws.repo_paths || [], {%{}, last_commits}, fn repo_path,
                                                             {changes_acc, commits_acc} ->
      repo_name = Path.basename(repo_path)

      head_sha =
        cond do
          is_map(override_sha) and is_binary(override_sha[repo_name]) ->
            override_sha[repo_name]

          is_binary(override_sha) ->
            override_sha

          true ->
            git_head_sha(repo_path)
        end

      files =
        cond do
          is_map(override_files) ->
            Map.get(override_files, repo_name, [])

          is_binary(head_sha) ->
            prev_sha = Map.get(last_commits, repo_name)
            git_changed_files(repo_path, prev_sha, head_sha)

          true ->
            []
        end

      next_commits =
        if is_binary(head_sha), do: Map.put(commits_acc, repo_name, head_sha), else: commits_acc

      next_changes =
        if files != [] and is_binary(head_sha) do
          Map.put(changes_acc, repo_name, %{
            sha: head_sha,
            files: Enum.map(files, &normalize_path/1)
          })
        else
          changes_acc
        end

      {next_changes, next_commits}
    end)
  end

  defp evaluate_surfaces(ws, surfaces, repo_changes, refinement_id) do
    Enum.reduce(surfaces, {[], [], []}, fn surface, {flagged, verified, errs} ->
      repo_name = surface.repository

      case Map.get(repo_changes, repo_name) do
        %{sha: sha, files: changed_files} ->
          if surface_touched?(surface, changed_files) do
            handle_touched_surface(ws, surface, sha, refinement_id, {flagged, verified, errs})
          else
            {flagged, verified, errs}
          end

        nil ->
          {flagged, verified, errs}
      end
    end)
  end

  defp handle_touched_surface(ws, surface, sha, refinement_id, {flagged, verified, errs}) do
    if is_binary(refinement_id) and
         match?({:ok, _}, SurfacePolish.verify(ws.id, refinement_id, [surface.screen_id], sha)) do
      {flagged, [surface.screen_id | verified], errs}
    else
      case mark_surface_dirty(ws.id, surface.screen_id, sha) do
        :ok -> {[surface.screen_id | flagged], verified, errs}
        :unchanged -> {flagged, verified, errs}
        {:error, reason} -> {flagged, verified, [{surface.screen_id, reason} | errs]}
      end
    end
  end

  defp mark_surface_dirty(workspace_id, screen_id, sha) do
    marker = "merge:#{sha}"

    with {:ok, %{doc: doc, digest: digest}} <- Journeys.get_surface(workspace_id, screen_id) do
      polish = if is_map(doc["polish"]), do: doc["polish"], else: %{}
      existing_dirty = List.wrap(polish["dirty_by"])

      if marker in existing_dirty and polish["state"] == "needs_polish" do
        :unchanged
      else
        now_iso = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

        next_polish =
          polish
          |> Map.put("state", "needs_polish")
          |> Map.put("dirty_since", now_iso)
          |> Map.put("dirty_by", Enum.uniq(existing_dirty ++ [marker]))

        next_doc = Map.put(doc, "polish", next_polish)

        case Journeys.upsert_surface(workspace_id, next_doc, expected_sha256: digest) do
          {:ok, _} -> :ok
          error -> error
        end
      end
    end
  end

  defp surface_touched?(surface, changed_files) do
    mapped =
      (surface.source_files_json || [])
      |> Enum.map(&normalize_path/1)
      |> Enum.reject(&(&1 == ""))

    Enum.any?(changed_files, fn changed ->
      Enum.any?(mapped, fn src ->
        changed == src or String.ends_with?(changed, "/" <> src)
      end)
    end)
  end

  defp normalize_path(path) when is_binary(path) do
    path |> String.trim() |> String.replace("\\", "/") |> String.trim_leading("./")
  end

  defp normalize_path(_), do: ""

  defp git_head_sha(repo_path) do
    if File.dir?(repo_path) do
      case System.cmd("git", ["-C", repo_path, "rev-parse", "HEAD"], stderr_to_stdout: true) do
        {out, 0} ->
          sha = String.trim(out)
          if Regex.match?(~r/\A[0-9a-f]{40}\z/, sha), do: sha, else: nil

        _ ->
          nil
      end
    end
  rescue
    _ -> nil
  end

  defp git_changed_files(_repo_path, prev_sha, head_sha) when prev_sha == head_sha, do: []

  defp git_changed_files(repo_path, prev_sha, head_sha)
       when is_binary(prev_sha) and is_binary(head_sha) do
    if Regex.match?(@sha_re, prev_sha) and Regex.match?(@sha_re, head_sha) do
      args = ["-C", repo_path, "diff", "--name-only", "#{prev_sha}..#{head_sha}", "--"]

      case System.cmd("git", args, stderr_to_stdout: true) do
        {out, 0} -> String.split(out, "\n", trim: true)
        _ -> git_changed_files(repo_path, nil, head_sha)
      end
    else
      git_changed_files(repo_path, nil, head_sha)
    end
  rescue
    _ -> []
  end

  defp git_changed_files(repo_path, _prev, head_sha) when is_binary(head_sha) do
    if Regex.match?(@sha_re, head_sha) do
      args = ["-C", repo_path, "diff-tree", "--no-commit-id", "--name-only", "-r", head_sha]

      case System.cmd("git", args, stderr_to_stdout: true) do
        {out, 0} -> String.split(out, "\n", trim: true)
        _ -> []
      end
    else
      []
    end
  rescue
    _ -> []
  end

  defp git_changed_files(_, _, _), do: []

  # --- Confined Policy Storage --------------------------------------------

  defp policy_path(ws) do
    case Journeys.root_dir(ws.id) do
      {:ok, root} -> {:ok, Path.join(root, @policy_file)}
      error -> error
    end
  end

  defp load_policy(ws) do
    with {:ok, root} <- Journeys.root_dir(ws.id),
         {:ok, path} <- Store.resolve_asset_path(root, @policy_file),
         {:ok, bytes} when byte_size(bytes) <= 65_536 <- File.read(path),
         {:ok, map} when is_map(map) <- Jason.decode(bytes) do
      map
    else
      _ -> %{}
    end
  end

  defp save_policy(ws, map) when is_map(map) do
    with {:ok, path} <- policy_path(ws),
         :ok <- File.mkdir_p(Path.dirname(path)),
         true <- regular_or_missing?(path),
         bytes <- Jason.encode!(map, pretty: true) <> "\n" do
      tmp = "#{path}.tmp.#{System.unique_integer([:positive])}"

      with :ok <- File.write(tmp, bytes, [:exclusive]),
           :ok <- File.rename(tmp, path) do
        :ok
      else
        err ->
          File.rm(tmp)
          err
      end
    else
      false -> {:error, :forbidden}
      error -> error
    end
  end

  defp regular_or_missing?(path) do
    case File.lstat(path) do
      {:error, :enoent} -> true
      {:ok, %{type: :regular}} -> true
      _ -> false
    end
  end

  defp consent_digest(workspace_id, repos) do
    :crypto.hash(:sha256, :erlang.term_to_binary({workspace_id, repos}))
    |> Base.encode16(case: :lower)
  end
end
