defmodule FactoryHarnessUiWeb.InternalEmbeddingControllerTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  alias FactoryHarnessUi.LocalSearch.Server
  alias FactoryHarnessUi.Search
  alias FactoryHarnessUi.Search.Embedder

  @path "/internal/embeddings"
  @token "local-embedding-token"

  setup do
    :ets.new(Server, [:named_table, :protected])
    :ets.insert(Server, {:embedding, @token})
    :ok
  end

  # mix test --only local_embedding_auth test/factory_harness_ui_web/controllers/internal_embedding_controller_test.exs
  @tag :local_embedding_auth
  test "authenticates loopback before disclosing model state", %{conn: conn} do
    params = %{kind: "query", inputs: ["run"]}
    assert json_response(post(conn, @path, params), 401)
    assert json_response(post(authorize(conn, "invalid"), @path, params), 401)
    remote = %{conn | remote_ip: {192, 0, 2, 1}}
    assert json_response(post(authorize(remote), @path, params), 401)

    assert %{"error" => "model_not_ready", "state" => "not_downloaded"} =
             json_response(post(authorize(conn), @path, params), 503)
  end

  # mix test --only local_embedding_api test/factory_harness_ui_web/controllers/internal_embedding_controller_test.exs
  @tag :local_embedding_api
  test "applies the BGE prefix exactly once to queries and normalizes ordered documents", %{
    conn: conn
  } do
    parent = self()

    ready(fn texts ->
      send(parent, {:texts, texts})

      Enum.map(texts, fn text ->
        if text == "second", do: vector(0, 3), else: vector(3, 4)
      end)
    end)

    query = %{kind: "query", inputs: ["auth"]}

    assert %{"model" => "BAAI/bge-small-en-v1.5", "dimensions" => 384, "embeddings" => [first]} =
             json_response(post(authorize(conn), @path, query), 200)

    assert_receive {:texts, ["Represent this sentence for searching relevant passages: auth"]}
    assert first == vector(0.6, 0.8)

    docs = %{kind: "document", inputs: ["auth", "second"]}

    assert %{"embeddings" => [^first, second]} =
             json_response(post(authorize(conn), @path, docs), 200)

    assert_receive {:texts, ["auth", "second"]}
    assert second == vector(0.0, 1.0)
    assert Enum.all?(first ++ second, &is_float/1)

    for invalid <- [[], [42], List.duplicate("doc", 33)] do
      assert json_response(post(authorize(conn), @path, %{docs | inputs: invalid}), 400)
    end
  end

  # mix test --only local_embedding_shape test/factory_harness_ui_web/controllers/internal_embedding_controller_test.exs
  @tag :local_embedding_shape
  test "rejects a malformed document vector before it reaches the vector cache", %{conn: conn} do
    ready(fn
      ["short"] -> [[1.0, 2.0]]
      ["zero"] -> [vector(0, 0)]
      ["invalid"] -> [vector(1, :nan)]
    end)

    for text <- ["short", "zero", "invalid"] do
      params = %{kind: "document", inputs: [text]}

      assert %{"error" => "embedding_unavailable"} =
               json_response(post(authorize(conn), @path, params), 503)
    end
  end

  # mix test --only local_embedding_priority test/factory_harness_ui_web/controllers/internal_embedding_controller_test.exs
  @tag :local_embedding_priority
  test "an interactive query overtakes queued documents at the next batch boundary" do
    parent = self()

    ready(fn texts ->
      send(parent, {:batch, texts, self()})

      receive do
        :release -> Enum.map(texts, fn _ -> vector(1.0, 0.0) end)
      after
        2_000 -> raise "batch never released"
      end
    end)

    bulk = Task.async(fn -> Embedder.embed_documents(List.duplicate("bulk", 9)) end)
    assert_receive {:batch, inputs, first}
    assert inputs == List.duplicate("bulk", 8)
    other = Task.async(fn -> Embedder.embed_documents(["other"]) end)
    wait_for_queue(:doc_queue)
    interactive = Task.async(fn -> Embedder.embed_query("search") end)
    wait_for_queue(:query_queue)
    send(first, :release)
    assert_receive {:batch, [next], query}
    assert next == Embedder.query_prefix() <> "search"
    send(query, :release)
    assert {:ok, _} = Task.await(interactive)

    for _ <- 1..2 do
      assert_receive {:batch, [_], worker}
      send(worker, :release)
    end

    assert {:ok, nine} = Task.await(bulk)
    assert length(nine) == 9
    assert {:ok, [_]} = Task.await(other)
  end

  defp authorize(conn, token \\ @token),
    do: put_req_header(conn, "authorization", "Bearer " <> token)

  defp vector(x, y), do: [x, y | List.duplicate(0.0, 382)]

  defp wait_for_queue(queue) do
    assert Enum.any?(1..500, fn _ -> :sys.get_state(Embedder)[queue] != [] end)
  end

  defp ready(embed) do
    previous = Application.fetch_env!(:factory_harness_ui, :search)
    attempted = :persistent_term.get({Embedder, :auto_load_attempted})

    Application.put_env(
      :factory_harness_ui,
      :search,
      Keyword.put(previous, :embedder, %{embed: embed})
    )

    on_exit(fn ->
      :ok = Supervisor.terminate_child(Search.Supervisor, Embedder)
      Application.put_env(:factory_harness_ui, :search, previous)
      :persistent_term.put({Embedder, :auto_load_attempted}, attempted)
      {:ok, _} = Supervisor.restart_child(Search.Supervisor, Embedder)
    end)

    :ok = Search.download_model()
    assert :sys.get_state(Embedder).model_state == :ready
  end
end
