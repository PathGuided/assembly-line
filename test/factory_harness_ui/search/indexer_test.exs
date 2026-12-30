defmodule FactoryHarnessUi.Search.IndexerTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.Search
  alias FactoryHarnessUi.Search.Chunk
  alias FactoryHarnessUi.Threads.Message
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

  test "indexes eligible content, skips ineligible content and updates or deletes chunks" do
    ws = workspace()
    thread = thread(ws)
    spec_dir = thread.spec_dir
    File.mkdir_p!(spec_dir)

    chat = message(thread, "chat", "Initial searchable text")

    Repo.insert!(%Message{
      thread_id: thread.id,
      role: "user",
      author: "tester",
      kind: "progress",
      body: "hidden progress body"
    })

    Repo.insert!(%Message{
      thread_id: thread.id,
      role: "user",
      author: "tester",
      kind: "chat",
      body: "   "
    })

    spec_path = Path.join(spec_dir, "spec.md")
    File.write!(spec_path, "hello spec file")
    File.write!(Path.join(spec_dir, "note.txt"), "non markdown body")

    outside =
      Path.join(System.tmp_dir!(), "outside-search-#{System.unique_integer([:positive])}.md")

    File.write!(outside, "outside secret body")
    File.ln_s!(outside, Path.join(spec_dir, "linked.md"))

    reindex(thread)

    assert {:ok, %{results: results}} = Search.query(ws.id, "Initial")
    assert Enum.any?(results, &(&1.message_id == chat.id))

    assert {:ok, %{results: []}} = Search.query(ws.id, "hidden")
    assert {:ok, %{results: []}} = Search.query(ws.id, "outside")
    assert {:ok, %{results: []}} = Search.query(ws.id, "markdown")

    assert {:ok, %{results: results}} = Search.query(ws.id, "hello")
    assert Enum.any?(results, &(&1.source == :file and &1.filename == "spec.md"))

    before_ids = Repo.all(Chunk) |> Enum.map(& &1.id) |> Enum.sort()
    reindex(thread)
    assert Repo.all(Chunk) |> Enum.map(& &1.id) |> Enum.sort() == before_ids

    chat
    |> Ecto.Changeset.change(body: "Updated searchable content")
    |> Repo.update!()

    File.write!(spec_path, <<0xFF, 0xFE, 0x00>>)
    reindex(thread)

    assert {:ok, %{results: []}} = Search.query(ws.id, "Initial")
    assert {:ok, %{results: results}} = Search.query(ws.id, "Updated")
    assert Enum.any?(results, &(&1.message_id == chat.id))
    assert {:ok, %{results: []}} = Search.query(ws.id, "hello")

    Repo.delete!(thread)
    assert Repo.aggregate(Chunk, :count) == 0
    assert %{rows: [[0]]} = Repo.query!("SELECT count(*) FROM search_chunks_fts")
  end

  test "splitting large specs preserves line and heading order" do
    text = String.duplicate("first\nsecond\n# Heading\nlast\n\n", 5000)

    assert Search.Chunker.chunk(text) ==
             List.duplicate(["first\nsecond", "# Heading", "last"], 5000) |> List.flatten()
  end

  test "indexes a UTF-8 prefix of large specs and excludes binary or sensitive files" do
    ws = workspace()
    thread = thread(ws)
    spec_dir = thread.spec_dir
    File.mkdir_p!(spec_dir)

    boundary_word = "boundaryword"

    exact =
      String.duplicate("a", 1_048_576 - byte_size(boundary_word) - 1) <> " " <> boundary_word

    too_large =
      String.duplicate("b", 1_048_577 - byte_size("toolargeword") - 1) <>
        " " <> "toolargeword"

    File.write!(Path.join(spec_dir, "exact.md"), exact)
    File.write!(Path.join(spec_dir, "over.md"), too_large)

    prefix = "prefixword " <> String.duplicate(" ", 1_048_575 - byte_size("prefixword "))
    File.write!(Path.join(spec_dir, "partial.md"), prefix <> "文 tailword")
    File.write!(Path.join(spec_dir, "binary.md"), prefix <> <<0>>)
    File.write!(Path.join(spec_dir, "secrets.md"), "prefixword")

    reindex(thread)

    assert {:ok, %{results: [%{filename: "partial.md"}]}} = Search.query(ws.id, "prefixword")
    assert {:ok, %{results: []}} = Search.query(ws.id, "tailword")
    assert {:ok, %{results: results}} = Search.query(ws.id, boundary_word)
    assert Enum.any?(results, &(&1.source == :file and &1.filename == "exact.md"))
    assert {:ok, %{results: []}} = Search.query(ws.id, "toolargeword")
  end

  defp workspace do
    {:ok, ws} =
      FactoryHarnessUi.Workspaces.create_workspace(%{name: "Index", repo_paths: ["/tmp/repo"]})

    ws
  end

  defp thread(ws) do
    slug = "thread-#{System.unique_integer([:positive])}"
    spec_dir = Path.join([System.tmp_dir!(), "indexer-test-specs", "#{ws.id}", slug])
    File.mkdir_p!(spec_dir)

    %Thread{}
    |> Thread.changeset(%{
      workspace_id: ws.id,
      slug: slug,
      title: "Thread",
      repo_path: "/tmp/repo",
      spec_dir: spec_dir,
      planner: "claude:opus",
      builder: "tencent/hy4.1-flash",
      reviewer: "meta/muse-ember-1.1",
      status: "draft"
    })
    |> Repo.insert!()
  end

  defp message(thread, kind, body) do
    Repo.insert!(%Message{
      thread_id: thread.id,
      role: "user",
      author: "tester",
      kind: kind,
      body: body
    })
  end

  defp reindex(thread) do
    Search.reindex_thread(thread.id)
    wait_until(fn -> not Search.status().indexing end)
  end

  defp wait_until(fun, timeout \\ 10_000) do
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
