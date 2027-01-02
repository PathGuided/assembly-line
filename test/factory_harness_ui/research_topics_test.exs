defmodule FactoryHarnessUi.ResearchTopicsTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{
    Journeys,
    ResearchTopics,
    Search,
    SpecFiles,
    Threads,
    Toolbox,
    WorkspaceDocs,
    WorkspaceIndex,
    Workspaces
  }

  alias FactoryHarnessUi.ResearchTopics.{SourceFetch, Upload}

  setup do
    tmp =
      Path.join(
        System.tmp_dir!(),
        "fhui_research_topics_test_#{System.unique_integer([:positive])}"
      )

    repo = Path.join(tmp, "repo")
    File.mkdir_p!(repo)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Meridian", repo_paths: [repo]})

    on_exit(fn ->
      File.rm_rf(WorkspaceDocs.workspace_dir(ws))
      File.rm_rf(tmp)
    end)

    {:ok, workspace: ws, tmp: tmp}
  end

  describe "slug validation and topic lifecycle" do
    test "validates slugs and rejects reserved or unsafe names" do
      assert {:ok, "prompt-caching"} = ResearchTopics.validate_slug("prompt-caching")
      assert {:error, :invalid_slug} = ResearchTopics.validate_slug("ideas")
      assert {:error, :invalid_slug} = ResearchTopics.validate_slug("links")
      assert {:error, :invalid_slug} = ResearchTopics.validate_slug("blogs")
      assert {:error, :invalid_slug} = ResearchTopics.validate_slug("../escape")
      assert {:error, :invalid_slug} = ResearchTopics.validate_slug("Upper_Case")
      assert {:error, :invalid_slug} = ResearchTopics.validate_slug("")
    end

    test "creates, lists, loads, and deletes a Research Topic with standard files", %{
      workspace: ws
    } do
      assert {:ok, topic} =
               ResearchTopics.create_topic(ws, %{
                 title: "Prompt Caching Economics",
                 question: "How much does stable prefix anchoring save?"
               })

      assert topic.slug == "prompt-caching-economics"
      assert topic.title == "Prompt Caching Economics"
      assert topic.doc_count == 3
      assert topic.source_count == 0
      assert Enum.map(topic.inventory.docs, & &1.name) == ["summary.md", "notes.md", "todo.md"]
      assert topic.open_todo_count == 1

      assert {:error, :already_exists} =
               ResearchTopics.create_topic(ws, %{
                 title: "Duplicate",
                 slug: "prompt-caching-economics"
               })

      assert [listed] = ResearchTopics.list_topics(ws)
      assert listed.slug == "prompt-caching-economics"

      assert :ok = ResearchTopics.delete_topic(ws, "prompt-caching-economics")
      assert ResearchTopics.list_topics(ws) == []
    end
  end

  describe "document CAS editing, section-level conflicts, and create-only notes" do
    test "digest-bound CAS save detects concurrent edits with affected section headings", %{
      workspace: ws
    } do
      {:ok, _} = ResearchTopics.create_topic(ws, %{title: "Cache Study", slug: "cache-study"})
      {:ok, initial} = ResearchTopics.read_document(ws, "cache-study", "notes.md")

      updated_v1 =
        "# Cache Study — Notes\n\n## Latency\n- Baseline is 420ms.\n\n## Cost\n- Cold prefix costs 3x.\n"

      assert {:ok, v1} =
               ResearchTopics.save_document(ws, "cache-study", "notes.md", %{
                 base: initial.content,
                 sha256: initial.sha256,
                 draft: updated_v1
               })

      # Simulate another writer changing the ## Cost section on disk
      external_v2 =
        "# Cache Study — Notes\n\n## Latency\n- Baseline is 420ms.\n\n## Cost\n- Cold prefix costs 4.5x on Opus.\n"

      assert {:ok, v2} =
               ResearchTopics.save_document(ws, "cache-study", "notes.md", %{
                 base: v1.content,
                 sha256: v1.sha256,
                 draft: external_v2
               })

      # Stale writer tries to save against v1's sha256
      stale_draft =
        "# Cache Study — Notes\n\n## Latency\n- Baseline dropped to 310ms.\n\n## Cost\n- Cold prefix costs 3x.\n"

      assert {:error, {:cas_conflict, conflict}} =
               ResearchTopics.save_document(ws, "cache-study", "notes.md", %{
                 base: v1.content,
                 sha256: v1.sha256,
                 draft: stale_draft
               })

      assert conflict.base_revision == v1.sha256
      assert conflict.external_revision == v2.sha256
      assert conflict.external_content == external_v2
      assert "Cost" in conflict.affected_sections
      assert length(conflict.hunks) == 1
    end

    test "create_document is create-only and refuses case-insensitive collisions or subpaths", %{
      workspace: ws
    } do
      {:ok, _} = ResearchTopics.create_topic(ws, %{title: "Eval Notes", slug: "eval-notes"})

      assert {:ok, created} =
               ResearchTopics.create_document(
                 ws,
                 "eval-notes",
                 "benchmarks.md",
                 "# Benchmarks\n\n- Run 1\n"
               )

      assert created.path == "benchmarks.md"

      assert {:error, :filename_conflict} =
               ResearchTopics.create_document(
                 ws,
                 "eval-notes",
                 "BENCHMARKS.MD",
                 "# Collision\n"
               )

      assert {:error, :unsupported_leaf} =
               ResearchTopics.create_document(ws, "eval-notes", "nested/file.md", "# No\n")

      assert {:error, :unsupported_leaf} =
               ResearchTopics.create_document(ws, "eval-notes", "script.js", "alert(1)")
    end
  end

  describe "SourceFetch SSRF & inert snapshot guarantees" do
    test "blocks localhost, private IPv4/IPv6, non-default ports, redirects, and bad media" do
      assert {:error, :blocked_destination} = SourceFetch.fetch("http://localhost/secret")
      assert {:error, :blocked_destination} = SourceFetch.fetch("https://app.internal/doc")
      assert {:error, :blocked_destination} = SourceFetch.fetch("http://127.0.0.1/admin")
      assert {:error, :blocked_destination} = SourceFetch.fetch("http://169.254.169.254/latest")
      assert {:error, :blocked_destination} = SourceFetch.fetch("http://10.0.0.8/metadata")
      assert {:error, :blocked_destination} = SourceFetch.fetch("http://[::1]/loopback")
      assert {:error, :invalid_url} = SourceFetch.fetch("https://user:pass@example.org/a")
      assert {:error, :invalid_url} = SourceFetch.fetch("https://example.org:8443/a")
      assert {:error, :invalid_url} = SourceFetch.fetch("https://example.org/a#frag")

      # Mixed public + private DNS answer must be rejected as a whole
      assert {:error, :blocked_destination} =
               SourceFetch.fetch("https://dual.example.org/post",
                 resolve: fn _host, _ms -> {:ok, [{93, 184, 216, 34}, {10, 0, 0, 1}]} end
               )

      # Redirect refused
      assert {:error, :redirect_refused} =
               SourceFetch.fetch("https://docs.example.org/old",
                 resolve: fn _host, _ms -> {:ok, [{93, 184, 216, 34}]} end,
                 http_get: fn _req ->
                   {:ok, %{status: 302, headers: [{"location", "https://other.org"}], body: ""}}
                 end
               )

      # Non-identity content encoding refused
      assert {:error, :invalid_content} =
               SourceFetch.fetch("https://docs.example.org/gz",
                 resolve: fn _host, _ms -> {:ok, [{93, 184, 216, 34}]} end,
                 http_get: fn _req ->
                   {:ok,
                    %{
                      status: 200,
                      headers: [
                        {"content-type", "text/plain"},
                        {"content-encoding", "gzip"}
                      ],
                      body: "hello"
                    }}
                 end
               )

      # Unsupported media type refused
      assert {:error, :unsupported_media} =
               SourceFetch.fetch("https://docs.example.org/bin",
                 resolve: fn _host, _ms -> {:ok, [{93, 184, 216, 34}]} end,
                 http_get: fn _req ->
                   {:ok,
                    %{
                      status: 200,
                      headers: [{"content-type", "application/octet-stream"}],
                      body: "binary"
                    }}
                 end
               )
    end

    test "captures inert escaped snapshot with separate captured_at and published_at and prevents overwrite",
         %{workspace: ws} do
      {:ok, _} = ResearchTopics.create_topic(ws, %{title: "Web Sources", slug: "web-sources"})

      html = """
      <html>
        <head>
          <meta property="article:published_time" content="2024-03-15T10:00:00Z" />
        </head>
        <body><script>alert(1)</script>[click](https://evil.test)</body>
      </html>
      """

      fetch_opts = [
        resolve: fn "blog.vendor.org", _ms -> {:ok, [{93, 184, 216, 34}]} end,
        http_get: fn req ->
          assert req.address == {93, 184, 216, 34}
          assert req.host == "blog.vendor.org"

          {:ok,
           %{
             status: 200,
             headers: [{"content-type", "text/html; charset=utf-8"}],
             body: html
           }}
        end
      ]

      assert {:ok, snap} =
               ResearchTopics.snapshot_source(
                 ws,
                 "web-sources",
                 "https://blog.vendor.org/posts/caching",
                 fetch_opts
               )

      assert String.starts_with?(snap.path, "sources/source-")
      assert snap.provenance.published_at == "2024-03-15T10:00:00Z"

      assert {:ok, doc} = ResearchTopics.read_document(ws, "web-sources", snap.path)
      assert doc.immutable? == true
      assert doc.editable? == false
      assert doc.content =~ "- Published: 2024-03-15T10:00:00Z"
      assert doc.content =~ "- Source: https://blog.vendor.org"
      # Raw HTML and Markdown syntax must be decimal-escaped
      refute doc.content =~ "<script>"
      refute doc.content =~ "[click]("

      # Immutable source cannot be edited via save_document
      assert {:error, :immutable_source} =
               ResearchTopics.save_document(ws, "web-sources", snap.path, %{
                 base: doc.content,
                 sha256: doc.sha256,
                 draft: "tampered"
               })

      # Duplicate snapshot URL refused create-only
      assert {:error, :filename_conflict} =
               ResearchTopics.snapshot_source(
                 ws,
                 "web-sources",
                 "https://blog.vendor.org/posts/caching",
                 fetch_opts
               )
    end
  end

  # mix test --only research_snapshot_search test/factory_harness_ui/research_topics_test.exs
  @tag :research_snapshot_search
  test "query-specific snapshots are searchable without storing the URL query", %{workspace: ws} do
    {:ok, _} = ResearchTopics.create_topic(ws, %{title: "News", slug: "news"})

    opts = [
      resolve: fn _, _ -> {:ok, [{93, 184, 216, 34}]} end,
      http_get: fn req ->
        body = if req.target == "/article?id=1", do: "Glacial sediment", else: "Tidal pools"
        {:ok, %{status: 200, headers: [{"content-type", "text/plain"}], body: body}}
      end
    ]

    url = "https://example.org/article?id="
    {:ok, first} = ResearchTopics.snapshot_source(ws, "news", url <> "1", opts)
    {:ok, second} = ResearchTopics.snapshot_source(ws, "news", url <> "2", opts)
    refute first.path == second.path

    assert {:error, :filename_conflict} =
             ResearchTopics.snapshot_source(ws, "news", url <> "1", opts)

    {:ok, general} = Threads.ensure_general_thread(ws)
    :ok = Search.Indexer.run_pass(general.id)
    {:ok, %{results: hits}} = Search.query(ws.id, "Glacial sediment", scope: :specs)
    assert Enum.any?(hits, &(&1.filename == "research:news:#{first.path}"))
    {:ok, doc} = ResearchTopics.read_document(ws, "news", first.path)
    refute doc.content =~ "Glacial sediment"
    refute doc.content =~ "id=1"
    assert first.provenance.path == "/article"
  end

  describe "immutable raw source uploads" do
    test "validates filenames, magic bytes, and writes create-only into sources/", %{
      workspace: ws
    } do
      {:ok, _} = ResearchTopics.create_topic(ws, %{title: "Uploads", slug: "uploads"})

      # Rejects mismatched PDF magic bytes
      assert {:error, :invalid_content} =
               Upload.admit_files([
                 %{name: "fake.pdf", mime: "application/pdf", bytes: "not a pdf"}
               ])

      # Rejects path traversal & disallowed extensions
      assert {:error, :invalid_filename} =
               Upload.admit_files([%{name: "../escape.md", bytes: "# hi"}])

      assert {:error, :unsupported_type} =
               Upload.admit_files([%{name: "page.html", bytes: "<html/>"}])

      png_bytes = <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0>>

      assert {:ok, %{saved: saved, failed: []}} =
               ResearchTopics.upload_sources(ws, "uploads", [
                 %{name: "Interview Notes.txt", mime: "text/plain", bytes: "Key quote from user"},
                 %{name: "Paper 2025.pdf", mime: "application/pdf", bytes: "%PDF-1.7\nbody"},
                 %{name: "diagram.png", mime: "image/png", bytes: png_bytes}
               ])

      assert Enum.map(saved, & &1.name) == [
               "Interview-Notes.txt",
               "Paper-2025.pdf",
               "diagram.png"
             ]

      # Re-uploading same name fails cleanly as duplicate without clobbering
      assert {:ok,
              %{saved: [], failed: [%{name: "interview-notes.txt", reason: :filename_conflict}]}} =
               ResearchTopics.upload_sources(ws, "uploads", [
                 %{name: "interview notes.txt", mime: "text/plain", bytes: "new bytes"}
               ])

      assert {:ok, %{bytes: ^png_bytes, content_type: "image/png"}} =
               ResearchTopics.read_source_binary(ws, "uploads", "diagram.png")
    end
  end

  describe "used_by links, thread handoff, summary refresh, WorkspaceIndex, Toolbox, and Search" do
    test "combines explicit and inferred used_by links and spawns a linked thread", %{
      workspace: ws
    } do
      {:ok, _} =
        ResearchTopics.create_topic(ws, %{
          title: "Proactive Memory",
          slug: "proactive-memory",
          question: "How should threads share summaries?"
        })

      {:ok, _} =
        WorkspaceDocs.write_initiatives(
          ws,
          "# Initiatives\n\n## Active\n- **Ambient Context** (`active`) — Grounded in research/proactive-memory.\n"
        )

      {:ok, links} =
        ResearchTopics.add_link(ws, "proactive-memory", %{
          kind: "epic",
          id: "epic-memory",
          slug: "epic-memory",
          title: "Memory Epic"
        })

      assert Enum.any?(links, &(&1.kind == "initiative" and &1.title == "Ambient Context"))
      assert Enum.any?(links, &(&1.kind == "epic" and &1.title == "Memory Epic"))

      assert {:ok, thread} =
               ResearchTopics.start_thread_from_topic(ws, "proactive-memory", %{
                 thread_type: "spec",
                 title: "Implement Context Sharing"
               })

      assert thread.thread_type == "spec"
      assert {:ok, notes} = SpecFiles.read_file(thread, "notes.md")
      assert notes =~ "research/proactive-memory"

      updated_links = ResearchTopics.used_by(ws, "proactive-memory")
      assert Enum.any?(updated_links, &(&1.kind == "thread" and &1.slug == thread.slug))
    end

    # mix test --only research_journey test/factory_harness_ui/research_topics_test.exs
    @tag :research_journey
    test "finds references stored in journey documents", %{workspace: ws} do
      {:ok, _} = ResearchTopics.create_topic(ws, %{title: "Signup", slug: "signup"})

      {:ok, _} =
        Journeys.upsert_journey(ws, %{
          "journey_id" => "JRNY-001",
          "title" => "Register",
          "research" => ["research/signup"]
        })

      assert [%{used_by: [%{kind: "journey", id: "JRNY-001", inferred?: true}]}] =
               ResearchTopics.list_topics(ws)
    end

    # mix test --only research_refresh_conflict test/factory_harness_ui/research_topics_test.exs
    @tag :research_refresh_conflict
    test "refresh preserves a summary saved during synthesis", %{workspace: ws} do
      {:ok, _} = ResearchTopics.create_topic(ws, %{title: "Costs", slug: "costs"})
      path = Path.join(ResearchTopics.topic_dir(ws, "costs"), "summary.md")

      http_fun = fn _, _, _, _ ->
        File.write!(path, "New findings")
        {:ok, 200, Jason.encode!(%{choices: [%{message: %{content: "Old findings"}}]})}
      end

      assert {:error, :summary_changed} =
               ResearchTopics.refresh_summary(ws, "costs",
                 http_fun: http_fun,
                 get_env: fn
                   "OPENROUTER_API_KEY" -> "sk-test-key"
                   _ -> nil
                 end
               )

      assert File.read!(path) == "New findings"
    end

    test "refresh_summary synthesizes via LLM or deterministic fallback", %{workspace: ws} do
      {:ok, _} = ResearchTopics.create_topic(ws, %{title: "Eval Loops", slug: "eval-loops"})

      # Deterministic offline fallback
      assert {:ok, det} = ResearchTopics.refresh_summary(ws, "eval-loops")
      assert det.mode == :deterministic
      assert det.content =~ "# Eval Loops — Summary"

      # LLM synthesis with mocked http_fun
      http_fun = fn _url, _headers, _body, _opts ->
        {:ok, 200,
         Jason.encode!(%{
           "choices" => [
             %{
               "message" => %{
                 "content" =>
                   "# Eval Loops — Summary\n\n**Status:** settled\n**Still true:** yes\n\n## Key takeaways\n- Offline replay beats ad-hoc vibes.\n"
               }
             }
           ]
         })}
      end

      assert {:ok, llm} =
               ResearchTopics.refresh_summary(ws, "eval-loops",
                 http_fun: http_fun,
                 get_env: fn
                   "OPENROUTER_API_KEY" -> "sk-test-key"
                   _ -> nil
                 end
               )

      assert llm.mode == :llm
      assert llm.content =~ "Offline replay beats ad-hoc vibes."
    end

    test "integrates with WorkspaceIndex, Toolbox read tools, and Search indexing", %{
      workspace: ws
    } do
      {:ok, _} =
        ResearchTopics.create_topic(ws, %{
          title: "Sandboxed Tool Gateway",
          slug: "sandboxed-tool-gateway",
          question: "How to keep secrets out of agent subprocesses?"
        })

      {:ok, notes_doc} = ResearchTopics.read_document(ws, "sandboxed-tool-gateway", "notes.md")

      {:ok, _} =
        ResearchTopics.save_document(ws, "sandboxed-tool-gateway", "notes.md", %{
          base: notes_doc.content,
          sha256: notes_doc.sha256,
          draft:
            notes_doc.content <>
              "\n- Host-only secret injection via loopback egress proxy eliminates env exfiltration.\n"
        })

      md = WorkspaceIndex.to_markdown(ws)
      assert md =~ "## Research Topics"
      assert md =~ "research/sandboxed-tool-gateway"
      assert md =~ "Sandboxed Tool Gateway"

      assert {:ok, %{topics: [listed]}} =
               Toolbox.execute_read_tool("list_research_topics", %{}, %{workspace: ws})

      assert listed.slug == "sandboxed-tool-gateway"

      assert {:ok, topic_res} =
               Toolbox.execute_read_tool(
                 "read_research_topic",
                 %{"slug" => "sandboxed-tool-gateway"},
                 %{workspace: ws}
               )

      assert topic_res.notes =~ "loopback egress proxy"

      # Search indexing via #general
      {:ok, general} = Threads.ensure_general_thread(ws)
      :ok = Search.Indexer.run_pass(general.id)

      assert {:ok, %{results: results}} =
               Search.query(ws.id, "loopback egress proxy", scope: :specs)

      assert Enum.any?(results, fn r ->
               r.source == :file and r.filename == "research:sandboxed-tool-gateway:notes.md"
             end)
    end
  end
end
