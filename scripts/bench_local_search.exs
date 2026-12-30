# Run from a prepared UI checkout with PHX_SERVER=true.
# mix run --no-start scripts/bench_local_search.exs -- "$UI_TARGET" ...
#
# The benchmark owns an isolated SQLite database and index next to the normal
# state directory's model cache. Reuse the same paths to measure a warm restart.
defmodule LocalSearchBench do
  alias FactoryHarnessUi.{Repo, Search, Workspaces}
  alias FactoryHarnessUi.LocalSearch.{Identity, IndexManager, Runtime, Server, Settings}

  def run(paths) do
    paths =
      paths
      |> Enum.reject(&(&1 == "--"))
      |> Enum.map(&Path.expand/1)
      |> Enum.uniq()
      |> Enum.sort()

    if paths == [] or not Enum.all?(paths, &File.exists?(Path.join(&1, ".git"))) do
      raise "Pass one or more Git checkout roots"
    end

    repos = Map.keys(Identity.all_repositories(%{repo_paths: paths}))

    unless Enum.all?(repos, &(&1 in ~w(assembly-line))) do
      raise "Pass a single checkout per target repository in the benchmark"
    end

    unless Phoenix.Endpoint.server?(
             :factory_harness_ui,
             FactoryHarnessUiWeb.Endpoint
           ) do
      raise "Set PHX_SERVER=true"
    end

    unless Search.Embedder.cache_complete?(), do: raise("Download the model in Search first")
    Logger.configure(level: :warning)
    state = Application.fetch_env!(:factory_harness_ui, :state_dir)
    root = FactoryHarnessUi.RuntimeConfig.ensure_state_dir!(Path.join(state, "search-benchmark"))
    cache = Path.join(root, "models")
    unless File.exists?(cache), do: File.ln_s!(Search.Embedder.cache_dir(), cache)
    Application.put_env(:factory_harness_ui, :state_dir, root)
    Application.put_env(:factory_harness_ui, :model_catalog, auto_refresh: false)
    Application.put_env(:factory_harness_ui, :reconcile_on_boot, false)
    Application.put_env(:factory_harness_ui, :run_migrations, true)
    config = Application.fetch_env!(:factory_harness_ui, Repo)

    Application.put_env(
      :factory_harness_ui,
      Repo,
      Keyword.put(config, :database, Path.join(root, "benchmark.db"))
    )

    sampler = Task.async(fn -> sample(0, 0.0) end)
    {:ok, _} = Application.ensure_all_started(:factory_harness_ui)

    ws =
      case Workspaces.list_workspaces() do
        [] ->
          {:ok, ws} =
            Workspaces.create_workspace(%{name: "Local search benchmark", repo_paths: paths})

          ws

        [%{repo_paths: ^paths} = ws] ->
          ws

        _ ->
          raise "Different benchmark checkouts. Use a separate FACTORY_HARNESS_UI_STATE_DIR"
      end

    IndexManager.subscribe()
    :ok = Settings.change({:select, ws.id, paths})
    :ok = Settings.change(:enable)
    IndexManager.reindex(ws.id)
    wait(ws.id, 2 * length(repos) + 1, System.monotonic_time(:millisecond))
    # A warm index can be ready before the model. Measure startup separately
    # and never count a keyword fallback as a hybrid benchmark.
    wait_for_model(System.monotonic_time(:millisecond))
    send(sampler.pid, :stop)
    IO.puts(:stderr, Jason.encode!(Task.await(sampler)))
    env = Map.to_list(Server.reader_env(ws))
    args = ["--no-env-file", "--no-install", Path.join(__DIR__, "bench_local_search.mjs")]
    args = args ++ Enum.flat_map(repos, &["--repo", &1])

    if System.get_env("SEARCH_BENCH_LOAD") == "1" do
      Task.start_link(fn ->
        for _ <- 1..6 do
          {:ok, _} =
            Search.Embedder.embed_documents(
              List.duplicate(String.duplicate("document ", 520), 24)
            )
        end
      end)

      Process.sleep(300)
    end

    {_, code} = System.cmd(Runtime.bun(), args, env: env, into: IO.stream())
    if code != 0, do: raise("Benchmark queries failed")
  end

  # Include erl_child_setup, the Bun server and any active indexing worker.
  defp sample(peak, busy) do
    case System.cmd("ps", ["-A", "-o", "pid=,ppid=,rss=,%cpu="]) do
      {text, 0} ->
        rows = text |> String.split("\n", trim: true) |> Enum.map(&String.split/1)
        tree = Enum.group_by(rows, &Enum.at(&1, 1))
        {rss, cpu} = usage(tree, Enum.find(rows, &(hd(&1) == System.pid())))

        receive do
          :stop ->
            %{peak_rss_kib: max(peak, rss), peak_cpu_percent: max(busy, cpu), end_rss_kib: rss}
        after
          1000 -> sample(max(peak, rss), max(busy, cpu))
        end

      _ ->
        %{resource_sampling: "ps unavailable"}
    end
  rescue
    ErlangError -> %{resource_sampling: "ps unavailable"}
  end

  defp usage(tree, [pid, _, rss, cpu]) do
    Enum.reduce(
      Map.get(tree, pid, []),
      {String.to_integer(rss), elem(Float.parse(cpu), 0)},
      fn child, {r, c} ->
        {kids, load} = usage(tree, child)
        {r + kids, c + load}
      end
    )
  end

  defp wait_for_model(start) do
    elapsed = System.monotonic_time(:millisecond) - start

    case Search.Embedder.model_state() do
      :ready ->
        IO.puts(:stderr, Jason.encode!(%{model_wait_ms: elapsed}))

      status when status in [:failed, :not_downloaded] or elapsed > 120_000 ->
        raise "Could not load the cached model"

      _ ->
        Process.sleep(100)
        wait_for_model(start)
    end
  end

  defp wait(id, count, start) do
    status = IndexManager.status()

    if System.monotonic_time(:millisecond) - start > :timer.hours(2) * count,
      do: raise("Timed out waiting for the local search index")

    if Enum.count(status, fn {{ws, _}, info} ->
         ws == id and info.status == :ready and !info[:keyword_only]
       end) == count do
      IO.puts(
        :stderr,
        Jason.encode!(%{
          index_ms: System.monotonic_time(:millisecond) - start,
          documents: Search.Embedder.document_stats()
        })
      )
    else
      receive do
        {:local_search_index, {^id, corpus}, info} ->
          IO.puts(
            :stderr,
            Jason.encode!(%{
              corpus: corpus,
              index: info,
              elapsed_ms: System.monotonic_time(:millisecond) - start,
              documents: Search.Embedder.document_stats()
            })
          )

          if info.status == :error, do: raise("Indexing failed for #{corpus}")
      after
        5000 ->
          if Server.status() == :unavailable or
               :ets.lookup_element(Settings, :status, 2, nil) in [:failed, :unsupported] or
               Search.Embedder.model_state() in [:failed, :not_downloaded],
             do: raise("Check Bun, server dependencies and the cached model")
      end

      wait(id, count, start)
    end
  end
end

LocalSearchBench.run(System.argv())
