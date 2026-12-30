defmodule FactoryHarnessUi.SearchTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.Search
  alias FactoryHarnessUi.Threads.Message
  alias FactoryHarnessUi.Threads.Run
  alias FactoryHarnessUi.Threads.Thread

  setup do
    old = Application.get_env(:factory_harness_ui, :search, [])

    Application.put_env(
      :factory_harness_ui,
      :search,
      Keyword.merge(old, auto_index: true, window_ms: 5)
    )

    on_exit(fn -> Application.put_env(:factory_harness_ui, :search, old) end)
    :ok
  end

  test "validates queries and builds FTS5 expressions" do
    assert Search.fts_expression("resum") == ~s("resum" OR "resum"*)
    assert Search.fts_expression("fix REQ-4") == ~s("fix" OR "REQ-4" OR "REQ-4"*)
    assert Search.fts_expression("\"foo OR (") == "\"\"\"foo\" OR \"OR\" OR \"OR\"*"
    assert Search.fts_expression("!!!") == nil

    ws = workspace()
    assert Search.query(ws.id, "   ") == {:error, :empty_query}
    assert Search.query(ws.id, "a" <> String.duplicate("b", 500)) == {:error, :query_too_long}

    assert {:ok, %{results: []}} = Search.query(999_999, "resume")
    assert {:ok, %{results: []}} = Search.query(ws.id, "\0")
    assert {:ok, %{results: []}} = Search.query(ws.id, "!!!")
    assert {:ok, %{}} = Search.query(ws.id, String.duplicate("a", 500))
  end

  # mix test test/factory_harness_ui/search_test.exs --only unified_scope
  @tag :unified_scope
  test "spec and conversation searches stay scoped when repository search is off" do
    ws = workspace()
    t = thread(ws, "Deployment automation")
    {:ok, _} = FactoryHarnessUi.SpecFiles.write_file(t, "spec.md", "Deployment target")
    reindex(t)
    alias FactoryHarnessUi.UnifiedSearch
    assert {:ok, %{results: [%{source: :file}]}} = UnifiedSearch.query(ws, "deployment", "specs")

    assert {:ok, %{results: [%{source: :thread}]}} =
             UnifiedSearch.query(ws, "deployment", "threads")

    assert {:ok, %{results: [], notice: :disabled}} =
             UnifiedSearch.query(ws, "deployment", "code")

    assert {:ok, %{results: [_, _]}} = UnifiedSearch.query(ws, "deployment", "all")
  end

  test "keyword query returns metadata, run id and stable message time" do
    ws = workspace()
    thread = thread(ws, "Fix resume after restart")

    run =
      Repo.insert!(%Run{
        thread_id: thread.id,
        repo_path: "/tmp/repo",
        builder_model: "builder",
        budget_usd: 5.0,
        status: "finished"
      })

    message =
      Repo.insert!(%Message{
        thread_id: thread.id,
        role: "user",
        author: "tester",
        kind: "result",
        body: "Resuming a blocked run now keeps the checkout.",
        metadata: %{"run_id" => run.id}
      })

    reindex(thread)
    assert {:ok, %{results: results}} = Search.query(ws.id, "blocked run")

    result = Enum.find(results, &(&1.message_id == message.id))
    assert result.source == :message
    assert result.thread_id == thread.id
    assert result.thread_title == thread.title
    assert result.message_kind == "result"
    assert result.run_id == run.id
    assert result.filename == nil
    assert result.match == :keyword
    assert result.updated_at == message.inserted_at
    assert result.excerpt =~ "blocked run"

    assert Map.keys(result) |> Enum.sort() ==
             Enum.sort([
               :source,
               :thread_id,
               :thread_title,
               :message_id,
               :message_kind,
               :run_id,
               :filename,
               :excerpt,
               :updated_at,
               :match
             ])

    message
    |> Ecto.Changeset.change(metadata: %{"run_id" => run.id, "note" => "changed"})
    |> Repo.update!()

    reindex(thread)
    assert {:ok, %{results: results}} = Search.query(ws.id, "blocked run")
    result = Enum.find(results, &(&1.message_id == message.id))
    assert result.updated_at == message.inserted_at
  end

  test "excerpts use FTS match positions and strip markers" do
    ws = workspace()
    thread = thread(ws, "Thread")

    req_message =
      Repo.insert!(%Message{
        thread_id: thread.id,
        role: "user",
        author: "tester",
        kind: "chat",
        body: String.duplicate("x", 950) <> " req 4 tail"
      })

    resume_message =
      Repo.insert!(%Message{
        thread_id: thread.id,
        role: "user",
        author: "tester",
        kind: "chat",
        body: String.duplicate("y", 950) <> " Résumé"
      })

    reindex(thread)

    assert {:ok, %{results: results}} = Search.query(ws.id, "REQ-4")
    result = Enum.find(results, &(&1.message_id == req_message.id))
    assert result
    assert result.excerpt =~ "req 4"
    assert String.starts_with?(result.excerpt, "…")
    refute String.contains?(result.excerpt, <<1>>)
    refute String.contains?(result.excerpt, <<2>>)
    assert String.length(result.excerpt) <= 240

    assert {:ok, %{results: results}} = Search.query(ws.id, "resume")
    result = Enum.find(results, &(&1.message_id == resume_message.id))
    assert result
    assert result.excerpt =~ "Résumé"
    assert String.starts_with?(result.excerpt, "…")
    assert String.length(result.excerpt) <= 240
  end

  test "fuses keyword and semantic rankings and falls back on embedder failures" do
    ws = workspace()
    thread = thread(ws, "Thread")

    a = message(thread, "resume resume resume")
    c = message(thread, "resume restart")
    b = message(thread, "checkout")

    fake = %{
      model_id: "fake@1",
      cached?: false,
      embed_documents: fn texts ->
        Enum.map(texts, fn text ->
          cond do
            String.contains?(text, "checkout") -> vector([{0, 1.0}])
            String.contains?(text, "restart") -> vector([{0, 0.9}, {1, 0.1}])
            String.contains?(text, "resume") -> vector([{0, 0.5}, {1, 0.5}])
            true -> vector([{2, 1.0}])
          end
        end)
      end,
      embed_query: fn text ->
        if String.contains?(text, "resume"), do: vector([{0, 1.0}]), else: vector([{2, 1.0}])
      end
    }

    put_search_config(embedder: fake)
    on_exit(&cleanup_embedder/0)

    reindex(thread)
    assert :ok = Search.download_model()
    wait_until(fn -> Search.status().model == :ready and Search.status().pending == 0 end)

    assert {:ok, %{mode: :hybrid, results: results}} = Search.query(ws.id, "resume")
    ids = Enum.map(results, & &1.message_id)

    assert Enum.find_index(ids, &(&1 == a.id)) < Enum.find_index(ids, &(&1 == c.id))
    assert Enum.find_index(ids, &(&1 == c.id)) < Enum.find_index(ids, &(&1 == b.id))
    assert Enum.find(results, &(&1.message_id == a.id)).match == :both
    assert Enum.find(results, &(&1.message_id == c.id)).match == :both
    assert Enum.find(results, &(&1.message_id == b.id)).match == :semantic

    put_search_config(embedder: %{fake | embed_query: fn _text -> raise "boom" end})

    assert {:ok, %{mode: :keyword, results: error_results}} = Search.query(ws.id, "resume")
    assert Enum.any?(error_results, &(&1.message_id == a.id))

    put_search_config(
      embedder: %{
        fake
        | embed_query: fn _text ->
            Process.sleep(2_500)
            vector([{0, 1.0}])
          end
      }
    )

    assert {:ok, %{mode: :keyword, results: timeout_results}} = Search.query(ws.id, "resume")
    assert Enum.any?(timeout_results, &(&1.message_id == a.id))
  end

  defp workspace do
    {:ok, ws} =
      FactoryHarnessUi.Workspaces.create_workspace(%{name: "Search", repo_paths: ["/tmp/repo"]})

    ws
  end

  defp thread(ws, title) do
    slug = "thread-#{System.unique_integer([:positive])}"
    spec_dir = Path.join([System.tmp_dir!(), "search-test-specs", "#{ws.id}", slug])
    File.mkdir_p!(spec_dir)

    %Thread{}
    |> Thread.changeset(%{
      workspace_id: ws.id,
      slug: slug,
      title: title,
      repo_path: "/tmp/repo",
      spec_dir: spec_dir,
      planner: "claude:opus",
      builder: "tencent/hy4.1-flash",
      reviewer: "meta/muse-ember-1.1",
      status: "draft"
    })
    |> Repo.insert!()
  end

  defp message(thread, body) do
    Repo.insert!(%Message{
      thread_id: thread.id,
      role: "user",
      author: "tester",
      kind: "chat",
      body: body
    })
  end

  defp reindex(thread) do
    Search.reindex_thread(thread.id)
    wait_until(fn -> not Search.status().indexing end)
  end

  defp vector(entries) do
    base = List.duplicate(0.0, 384)

    entries
    |> Enum.reduce(base, fn {idx, value}, acc ->
      List.replace_at(acc, idx, value)
    end)
  end

  defp put_search_config(extra) do
    old = Application.get_env(:factory_harness_ui, :search, [])
    Application.put_env(:factory_harness_ui, :search, Keyword.merge(old, extra))
    old
  end

  defp cleanup_embedder do
    :persistent_term.put({Search.Embedder, :auto_load_attempted}, false)

    case Process.whereis(Search.Embedder) do
      nil ->
        :ok

      pid ->
        ref = Process.monitor(pid)
        Process.exit(pid, :kill)

        receive do
          {:DOWN, ^ref, :process, ^pid, _} -> :ok
        after
          1_000 -> :ok
        end

        wait_until(fn ->
          new_pid = Process.whereis(Search.Embedder)
          new_pid != nil and new_pid != pid and Search.status().model == :not_downloaded
        end)
    end
  end

  defp wait_until(fun, timeout \\ 4_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_wait_until(fun, deadline)
  end

  defp do_wait_until(fun, deadline) do
    cond do
      fun.() ->
        :ok

      System.monotonic_time(:millisecond) >= deadline ->
        flunk("condition not met before timeout")

      true ->
        Process.sleep(10)
        do_wait_until(fun, deadline)
    end
  end
end
