# mix test test/factory_harness_ui/file_search_test.exs:<line>
defmodule FactoryHarnessUi.FileSearchTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{
    FileSearch,
    SpecFiles,
    Threads,
    UnifiedSearch,
    WorkspaceFiles,
    Workspaces
  }

  alias FactoryHarnessUi.LocalSearch.{Identity, Server, Settings}

  test "exact names displace broad matches, including late and Unicode entries" do
    paths = for i <- 1..200, do: "routes/#{i}.ex"
    paths = paths ++ ["controllers/routes", "routes.ex", "web/my_routes.ex", "src/Écran.ex"]

    assert FileSearch.matches(paths, " Routes ", 3) ==
             ["controllers/routes", "routes.ex", "web/my_routes.ex"]

    assert FileSearch.matches(paths, "ROUTES/192", 1) == ["routes/192.ex"]
    assert FileSearch.matches(paths, "écran", 1) == ["src/Écran.ex"]
    assert FileSearch.matches(paths, " ", 20) == []
  end

  describe "workspace destinations" do
    setup do
      temp = Path.join(System.tmp_dir!(), "file-search-" <> Ecto.UUID.generate())
      on_exit(fn -> File.rm_rf!(temp) end)

      [alpha, beta] =
        roots =
        for name <- ["alpha", "beta"] do
          root = Path.join(temp, name)
          {_, 0} = System.cmd("git", ["init", "-q", root])
          File.write!(Path.join(root, "example.ex"), "defmodule Example do\nend")
          root
        end

      {:ok, ws} = Workspaces.create_workspace(%{name: "Two projects", repo_paths: roots})
      Process.register(self(), Settings)
      :ets.new(Settings, [:named_table, :protected])
      :ets.insert(Settings, {:status, :installed})
      select_repos(ws, [alpha])
      %{ws: ws, alpha: alpha, beta: beta, temp: temp}
    end

    test "matching guides leave room for an exact filename in All", %{ws: ws, alpha: root} do
      [checkout] = Enum.filter(WorkspaceFiles.checkouts(ws.id), &(&1.root == root))

      for n <- 1..20 do
        File.mkdir_p!(Path.join(root, "lib/m#{n}"))
        File.write!(Path.join(root, "lib/m#{n}/source.ex"), "source")

        :ok =
          FactoryHarnessUi.Architecture.Store.save(checkout, "module:lib/m#{n}", %{
            "content" => "example.ex",
            "failed" => true,
            "fingerprint" => nil
          })
      end

      {rows, nil} = FileSearch.query(ws, "example.ex", "all")
      assert [%{source: :filename, path: "example.ex"}, %{source: :guide} | _] = rows
      assert length(rows) == 20
    end

    test "Files works offline across checkouts while All respects selections and revocation", %{
      ws: ws,
      alpha: alpha
    } do
      File.write!(Path.join(alpha, ".gitignore"), "ignored-example.ex\n")
      File.write!(Path.join(alpha, "ignored-example.ex"), "ignored")
      File.ln_s!("example.ex", Path.join(alpha, "linked-example.ex"))

      assert {:ok, %{results: [%{repo: "alpha"} = row]}} =
               UnifiedSearch.query(ws, "example", "all")

      assert {:files, %{path: "example.ex"}} = FileSearch.destination(ws, row)

      select_repos(ws, [alpha], false)
      assert FileSearch.destination(ws, row) == :expired
      assert {:ok, %{results: []}} = UnifiedSearch.query(ws, "example", "all")

      assert {:ok, %{results: [], notice: :disabled}} =
               UnifiedSearch.query(ws, "example", "architecture")

      assert {:ok, %{results: files}} = UnifiedSearch.query(ws, "example", "files")
      assert Enum.map(files, & &1.repo) == ["alpha", "beta"]

      for file <- files do
        assert {:files, %{checkout_id: id, path: "example.ex"}} = FileSearch.destination(ws, file)
        assert id == file.checkout_id
      end
    end

    test "published architecture hits open the matching component only while selected and unchanged",
         %{ws: ws, alpha: root} do
      alias FactoryHarnessUi.Architecture.Publication
      alias FactoryHarnessUi.Architecture.Store
      c = Enum.find(WorkspaceFiles.workspace_checkouts(ws.id), &(&1.root == root))
      dir = Store.directory(c)
      on_exit(fn -> File.rm_rf!(dir) end)
      stage = {_, dest} = Publication.stage(c)
      text = "Cart checkout"
      file = Path.join(dest, "analysis/payments.md")
      File.write!(file, text)
      hash = Base.encode16(:crypto.hash(:sha256, text), case: :lower)
      target = %{"name" => "Payments", "dependencies" => [], "files" => %{}}

      Publication.publish(c, stage, %{"branch" => "main", "commit" => "abc"}, %{
        "targets" => %{"payments" => target}
      })

      upstream(ws, [hit("architecture~alpha~main", "analysis/components/payments.md", hash)])
      assert {:ok, %{results: [row]}} = UnifiedSearch.query(ws, "cart", "architecture")

      assert {:architecture, %{checkout_id: id, guide_id: "component:payments"}} =
               FileSearch.destination(ws, row)

      assert id == c.id
      assert :excerpt = FileSearch.destination(ws, %{row | hash: "older"})
      select_repos(ws, [])
      assert :expired = FileSearch.destination(ws, row)
    end

    test "indexed code, architecture and workspace documents retain hashes without duplicate filenames",
         %{ws: ws, alpha: root, beta: other} do
      for name <- ["docs/example.md", "plans/example.md"] do
        File.mkdir_p!(Path.join(root, Path.dirname(name)))
        File.write!(Path.join(root, name), "example")
      end

      checkout = Enum.find(WorkspaceFiles.workspace_checkouts(ws.id), &(&1.root == root))
      {:ok, %{hash: hash}} = WorkspaceFiles.read(checkout, "example.ex")

      upstream(ws, [
        hit("code~alpha~main", "example.ex", hash),
        hit("architecture~alpha~main", "analysis/docs/example.md"),
        hit("workspace_docs", "plans/alpha/example.md"),
        hit("workspace_docs", "plans/beta/example.md"),
        hit("code~beta~main", "example.ex")
      ])

      assert {:ok, %{results: rows}} = UnifiedSearch.query(ws, "example", "all")

      targets =
        for row <- rows do
          assert row.source == :repository
          assert {:files, target} = FileSearch.destination(ws, row)
          assert target.checkout_id == checkout.id
          target
        end

      assert Enum.sort(Enum.map(targets, & &1.path)) == [
               "docs/example.md",
               "example.ex",
               "plans/example.md"
             ]

      assert %{hash: ^hash, line: 1, last: 2} = Enum.find(targets, &(&1.path == "example.ex"))

      File.write!(Path.join(root, "example.ex"), "modified")
      {:ok, live} = WorkspaceFiles.read(checkout, "example.ex")
      refute live.hash == hash
      code = Enum.find(rows, &(&1.path == "example.ex"))
      assert {:files, %{hash: ^hash}} = FileSearch.destination(ws, code)
      select_repos(ws, [other])
      assert FileSearch.destination(ws, code) == :expired
    end

    test "thread documents open the workspace spec, deduplicate its native match and tolerate deletion",
         %{ws: ws, temp: temp} do
      old = Application.get_env(:factory_harness_ui, :state_dir)
      Application.put_env(:factory_harness_ui, :state_dir, Path.join(temp, "state"))

      on_exit(fn ->
        if old,
          do: Application.put_env(:factory_harness_ui, :state_dir, old),
          else: Application.delete_env(:factory_harness_ui, :state_dir)
      end)

      {:ok, thread} = Threads.create_thread(ws, %{title: "Release", repo_path: hd(ws.repo_paths)})
      {:ok, path} = SpecFiles.write_file(thread, "spec.md", "Retrospective")
      :ok = FactoryHarnessUi.Search.Indexer.run_pass(thread.id)
      upstream(ws, [hit("workspace_docs", "specs/threads/#{thread.slug}/spec/spec.md")])

      assert {:ok, %{results: [row]}} = UnifiedSearch.query(ws, "retrospective", "documents")
      assert {:spec, %{thread_id: id, filename: "spec.md"}} = FileSearch.destination(ws, row)
      assert id == thread.id

      assert {:ok, %{results: [%{source: :file, thread_id: ^id}]}} =
               UnifiedSearch.query(ws, "retrospective", "all")

      File.rm!(path)
      assert FileSearch.destination(ws, row) == :excerpt
    end
  end

  defp select_repos(ws, paths, enabled \\ true) do
    key = "#{ws.id}-#{DateTime.to_unix(ws.inserted_at)}"
    prefs = %{"enabled" => enabled, "paused" => false, "workspaces" => %{key => paths}}
    :ets.insert(Settings, {:preferences, prefs})
  end

  defp hit(corpus, path, hash \\ nil) do
    %{
      corpus_id: corpus,
      path: path,
      content_hash: hash,
      snippet: "example",
      snippet_start_line: 1,
      snippet_end_line: 2
    }
  end

  defp upstream(ws, hits) do
    response =
      Jason.encode!(%{
        workspace_id: Identity.workspace_id(ws),
        hits: hits,
        corpus_freshness:
          for(hit <- hits, do: %{corpus: %{corpus_id: hit.corpus_id}, freshness: "unknown"})
      })

    plug = fn conn, _ ->
      {:ok, _, conn} = Plug.Conn.read_body(conn)
      Plug.Conn.send_resp(conn, 200, response)
    end

    pid = start_supervised!({Bandit, plug: plug, ip: {127, 0, 0, 1}, port: 0, startup_log: false})
    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    :ets.new(Server, [:named_table, :protected])

    :ets.insert(Server, [
      {:status, :ready},
      {:secret, "fixture"},
      {:endpoint, "http://127.0.0.1:#{port}"}
    ])
  end
end
