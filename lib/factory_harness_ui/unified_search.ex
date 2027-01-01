defmodule FactoryHarnessUi.UnifiedSearch do
  @moduledoc "Search the current workspace, keeping the two rankers independent."
  alias FactoryHarnessUi.{FileSearch, Search, Threads, Workspaces}
  alias FactoryHarnessUi.Journeys.Search, as: JourneySearch
  alias FactoryHarnessUi.LocalSearch.{Gateway, Identity, Settings}
  alias FactoryHarnessUi.Qa.Search, as: QaSearch
  alias FactoryHarnessUi.Skills.Search, as: SkillSearch

  def query(ws, text, scope) do
    text = String.trim(text)

    key =
      if scope in ["all", "code", "architecture", "documents"] and Settings.enabled?(ws),
        do: Identity.workspace_id(ws)

    local = if key, do: Task.async(fn -> repository_matches(ws, text, scope, key) end)
    {files, file_notice} = FileSearch.query(ws, text, scope)

    journeys =
      if scope in ["all", "journeys"],
        do: JourneySearch.query(ws.id, text) ++ QaSearch.query(ws, text),
        else: []

    skills =
      if scope in ["all", "documents"],
        do: SkillSearch.query(ws, text),
        else: []

    threads =
      if scope in ["all", "threads", "specs"],
        do: Search.query(ws.id, text, scope),
        else: {:ok, %{mode: :keyword, results: []}}

    {files, rows, notice} =
      if local do
        {rows, notice} = Task.await(local, :infinity)
        # A selection can change while either ranker or the file walker
        # is running. Recheck the complete result before returning it.
        if FileSearch.current?(Workspaces.get_workspace(ws.id), key) do
          {Enum.filter(files, &(&1.workspace_key == key)), rows, notice}
        else
          {[], [], :disabled}
        end
      else
        {if(scope == "files", do: files, else: []), [],
         if(scope in ["code", "architecture", "documents"] and skills == [], do: :disabled)}
      end

    case threads do
      {:ok, %{mode: mode, results: results}} ->
        {:ok,
         %{
           mode: mode,
           results: combine(ws.id, files, rows, results, journeys, skills),
           notice: file_notice || notice
         }}

      _ when rows != [] or files != [] or journeys != [] or skills != [] ->
        {:ok,
         %{
           mode: :keyword,
           results: combine(ws.id, files, rows, [], journeys, skills),
           notice: :threads_failed
         }}

      error ->
        error
    end
  end

  # Use a matching filename's rank but preserve the indexed snippet and
  # content hash. Prefer native spec results when both indexes found one.
  defp combine(_, files, [], results, journeys, skills),
    do: FileSearch.interleave([files, journeys, skills, results])

  defp combine(ws_id, files, rows, results, journeys, skills) do
    indexed = Map.new(rows, &{FileSearch.coordinates(&1.repo, &1.path), &1})

    files =
      Enum.map(files, fn
        %{source: :filename} = file -> Map.get(indexed, {file.repo, file.path}, file)
        guide -> guide
      end)

    specs = for %{source: :file} = spec <- results, do: spec

    rows =
      Enum.map(rows, fn row ->
        case FileSearch.coordinates(row.repo, row.path) do
          {:thread, slug, file} when specs != [] ->
            with %{id: id} <- Threads.get_thread_by_slug(ws_id, slug) do
              Enum.find(specs, row, &(&1.thread_id == id and &1.filename == file))
            else
              _ -> row
            end

          _ ->
            row
        end
      end)

    FileSearch.interleave([files, journeys, skills, rows, results])
  end

  defp repository_matches(ws, text, scope, id) do
    repos = Identity.repositories(ws)

    selectors =
      for kind <- ["code", "architecture"],
          scope in ["all", kind],
          repo <- Map.keys(repos),
          do: %{"corpus_kind" => kind, "repo_id" => repo}

    docs = if scope in ["all", "documents"], do: [%{"corpus_kind" => "workspace_docs"}], else: []
    requested = selectors ++ docs
    batches = Enum.chunk_every(requested, 32)
    responses = Enum.flat_map(batches, &fetch(ws, id, &1, text))
    snapshot = Settings.snapshot(ws)

    successes = for {:ok, result} <- responses, do: result

    allowed =
      MapSet.new(requested, fn
        %{"repo_id" => name, "corpus_kind" => kind} -> "#{kind}~#{name}~main"
        _ -> "workspace_docs"
      end)

    views =
      for r <- successes,
          view <- r["corpus_freshness"],
          view["corpus"]["corpus_id"] in allowed,
          into: %{},
          do: {view["corpus"]["corpus_id"], view}

    statuses = for key <- allowed, do: get_in(snapshot.indexes, [{ws.id, key}, :status])

    notice =
      cond do
        snapshot.paused ->
          :paused

        :error in statuses or snapshot.service in [:failed, :unsupported] ->
          :unavailable

        snapshot.service != :installed or snapshot.server == :starting ->
          :pending

        :unavailable in responses ->
          :unavailable

        :pending in responses ->
          :pending

        Enum.any?(successes, & &1["degraded"]) ->
          :keyword

        :running in statuses or
            Enum.any?(views, fn {_, v} -> v["freshness"] in ["partial", "stale"] end) ->
          :updating

        true ->
          nil
      end

    rows =
      for r <- successes do
        r["hits"]
        |> Enum.filter(&(Map.has_key?(views, &1["corpus_id"]) and selected_path?(&1, repos)))
        |> Enum.uniq_by(&{&1["corpus_id"], &1["path"]})
        |> Enum.map(&row(&1, views[&1["corpus_id"]], id))
      end

    {FileSearch.interleave(rows), notice}
  rescue
    _ -> {[], :unavailable}
  catch
    :exit, _ -> {[], :unavailable}
  end

  # Workspace documents share one corpus across all selected repositories.
  defp selected_path?(%{"corpus_id" => "workspace_docs", "path" => path}, repos) do
    case FileSearch.coordinates(nil, path) do
      {:thread, _, _} -> true
      {repo, _} -> Map.has_key?(repos, repo)
      _ -> false
    end
  end

  defp selected_path?(_, _), do: true

  # A missing first checkpoint rejects an entire request. Keep completed sources usable.
  defp fetch(ws, id, selectors, text) do
    case Gateway.search(ws, id, selectors, text) do
      :pending when length(selectors) > 1 ->
        selectors
        |> Task.async_stream(&Gateway.search(ws, id, [&1], text),
          max_concurrency: 4,
          timeout: 4000,
          on_timeout: :kill_task
        )
        |> Enum.map(fn
          {:ok, value} -> value
          _ -> :unavailable
        end)

      other ->
        [other]
    end
  end

  defp row(hit, view, id) do
    {label, repo} =
      case String.split(hit["corpus_id"], "~") do
        ["workspace_docs"] -> {"Document", nil}
        ["architecture", name, _] -> {"Architecture", name}
        ["code", name, _] -> {"Code", name}
      end

    revision = get_in(view, ["state", "source_revision", "value"]) || ""
    title = if hit["symbol"] in ["", nil], do: Path.basename(hit["path"]), else: hit["symbol"]

    %{
      source: :repository,
      hash: hit["content_hash"],
      workspace_key: id,
      label: label,
      repo: repo,
      path:
        if(label == "Architecture",
          do: String.replace_prefix(hit["path"], "analysis/", ""),
          else: hit["path"]
        ),
      title: title,
      start: hit["snippet_start_line"],
      last: hit["snippet_end_line"],
      excerpt: hit["snippet"],
      truncated: hit["snippet_truncated"],
      freshness: view["freshness"],
      revision: revision |> String.replace_prefix("sha256:", "") |> String.slice(0, 9)
    }
  end
end
