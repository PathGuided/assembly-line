defmodule FactoryHarnessUi.MultiTypeThreadsTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{DesignArtifacts, Runtime, Search, SpecFiles, Threads, Workspaces}
  alias FactoryHarnessUi.Runtime.PlannerRunner
  alias FactoryHarnessUi.Search.Indexer
  alias FactoryHarnessUi.Threads.Thread

  setup do
    tmp_root =
      Path.join(System.tmp_dir!(), "fh_ui_thread_types_#{System.unique_integer([:positive])}")

    state_dir = Path.join(tmp_root, "state")
    repo_dir = Path.join(tmp_root, "repo")
    File.mkdir_p!(state_dir)
    File.mkdir_p!(repo_dir)

    prev_state_dir = Application.get_env(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, state_dir)

    on_exit(fn ->
      case prev_state_dir do
        nil -> Application.delete_env(:factory_harness_ui, :state_dir)
        val -> Application.put_env(:factory_harness_ui, :state_dir, val)
      end

      File.rm_rf!(tmp_root)
    end)

    {:ok, workspace} =
      Workspaces.create_workspace(%{name: "Multi-Type WS", repo_paths: [repo_dir]})

    %{tmp_root: tmp_root, state_dir: state_dir, repo_dir: repo_dir, workspace: workspace}
  end

  describe "Thread schema, migration, and query helpers" do
    test "defaults thread_type to spec, validates allowed types, and supports source_thread_id and design_package_path",
         %{workspace: workspace, repo_dir: repo_dir} do
      assert Thread.thread_types() == ["spec", "research", "design", "general"]

      {:ok, spec_thread} =
        Threads.create_thread(workspace, %{title: "Auth refresh", repo_path: repo_dir})

      assert spec_thread.thread_type == "spec"
      assert File.dir?(spec_thread.spec_dir)

      {:ok, research_thread} =
        Threads.create_thread(workspace, %{
          title: "Auth token lifecycle",
          thread_type: "research",
          repo_path: repo_dir
        })

      assert research_thread.thread_type == "research"
      assert File.dir?(research_thread.spec_dir)

      {:ok, design_thread} =
        Threads.create_thread(workspace, %{
          title: "Thread types UX",
          thread_type: "design",
          repo_path: repo_dir,
          design_package_path: "  /tmp/my-design  "
        })

      assert design_thread.thread_type == "design"
      assert design_thread.design_package_path == "/tmp/my-design"
      assert File.dir?(design_thread.spec_dir)

      # Invalid thread_type rejected
      assert {:error, changeset} =
               Threads.create_thread(workspace, %{
                 title: "Invalid",
                 thread_type: "unknown",
                 repo_path: repo_dir
               })

      assert "is invalid" in errors_on(changeset).thread_type

      # Self-referencing source_thread_id rejected
      assert {:error, self_cs} =
               Threads.update_thread(research_thread, %{source_thread_id: research_thread.id})

      assert "cannot reference itself" in errors_on(self_cs).source_thread_id

      # update_design_package_path trims and normalizes blanks to nil
      {:ok, updated_design} =
        Threads.update_design_package_path(design_thread, " /tmp/updated-pkg ")

      assert updated_design.design_package_path == "/tmp/updated-pkg"

      {:ok, cleared_design} = Threads.update_design_package_path(updated_design, "   ")
      assert cleared_design.design_package_path == nil

      # list_threads 1-arity and filtered 2-arity
      assert length(Threads.list_threads(workspace.id)) == 3
      assert length(Threads.list_threads(workspace.id, thread_type: :all)) == 3
      assert [%{id: spec_id}] = Threads.list_threads(workspace.id, thread_type: "spec")
      assert spec_id == spec_thread.id
      assert [%{id: res_id}] = Threads.list_threads(workspace.id, thread_type: "research")
      assert res_id == research_thread.id
      assert [%{id: des_id}] = Threads.list_threads(workspace.id, thread_type: :design)
      assert des_id == design_thread.id
    end

    test "deleting a source thread nilifies source_thread_id on spawned threads",
         %{workspace: workspace, repo_dir: repo_dir} do
      {:ok, research} =
        Threads.create_thread(workspace, %{
          title: "Token audit",
          thread_type: "research",
          repo_path: repo_dir
        })

      {:ok, spawned} = Threads.spawn_spec_from_thread(research, %{title: "Token rotation"})
      assert spawned.source_thread_id == research.id
      assert Threads.get_source_thread(spawned).id == research.id
      assert [%{id: spawned_id}] = Threads.list_spawned_threads(research.id)
      assert spawned_id == spawned.id

      assert {:ok, _} = Threads.delete_thread(research)
      reloaded = Threads.get_thread!(spawned.id)
      assert reloaded.source_thread_id == nil
      assert Threads.get_source_thread(reloaded) == nil
    end
  end

  describe "SpecFiles.append_to_file/3 and create_note/3" do
    test "appends cleanly with separators, creates notes without clobbering, and blocks traversal",
         %{workspace: workspace, repo_dir: repo_dir} do
      {:ok, thread} =
        Threads.create_thread(workspace, %{
          title: "Research notes",
          thread_type: "research",
          repo_path: repo_dir
        })

      assert {:ok, path} =
               SpecFiles.append_to_file(thread, "findings.md", "## Finding 1\n`lib/auth.ex:42`")

      assert Path.basename(path) == "findings.md"

      assert {:ok, "## Finding 1\n`lib/auth.ex:42`\n"} =
               SpecFiles.read_file(thread, "findings.md")

      assert {:ok, _} =
               SpecFiles.append_to_file(thread, "findings.md", "## Finding 2\nRevocation")

      assert {:ok, content} = SpecFiles.read_file(thread, "findings.md")
      assert content == "## Finding 1\n`lib/auth.ex:42`\n\n---\n\n## Finding 2\nRevocation\n"

      # Rejects blank content, non-.md files, and traversal
      assert {:error, :empty_content} = SpecFiles.append_to_file(thread, "findings.md", "   \n ")
      assert {:error, :invalid_filename} = SpecFiles.append_to_file(thread, "notes.txt", "hello")
      assert {:error, :invalid_filename} = SpecFiles.append_to_file(thread, "../evil.md", "hello")
      assert {:error, :invalid_filename} = SpecFiles.append_to_file(thread, ".secret.md", "hello")

      # create_note auto-appends .md and never clobbers existing files
      assert {:ok, note_path} = SpecFiles.create_note(thread, "code-refs", "# Code refs\n")
      assert Path.basename(note_path) == "code-refs.md"
      assert {:error, :eexist} = SpecFiles.create_note(thread, "code-refs.md", "overwrite")
      assert {:error, :invalid_filename} = SpecFiles.create_note(thread, "../escape", "nope")
      assert {:error, :invalid_filename} = SpecFiles.create_note(thread, "", "nope")
    end
  end

  describe "DesignArtifacts" do
    # mix test --only linked_handoff test/factory_harness_ui/multi_type_threads_test.exs
    @tag :linked_handoff
    test "a standalone HTML screen gets its title from the filename", %{tmp_root: root} do
      File.mkdir_p!(Path.join(root, "screens"))
      File.write!(Path.join(root, "screens/01-sign_in.html"), "<main>Login</main>")

      assert %{valid?: true, screens: [%{id: "01-sign_in", title: "Sign In"}]} =
               DesignArtifacts.inspect_package(root)
    end

    test "inspect_package discovers brief.md, design.json titles, screens, .md guides, and captures",
         %{tmp_root: tmp_root} do
      pkg = create_sample_design_package!(tmp_root)

      info = DesignArtifacts.inspect_package(pkg)
      assert info.valid? == true
      assert info.error == nil
      assert info.brief_path == Path.join(info.path, "brief.md")
      assert info.brief_content =~ "Sample Design Brief"

      assert [screen1, screen2] = info.screens
      assert screen1.id == "01-overview"
      assert screen1.title == "Workspace Overview Screen"
      assert screen1.html_rel == "screens/01-overview.html"
      assert screen1.md_rel == "screens/01-overview.md"
      assert screen1.md_content =~ "Click primary button"
      assert screen1.capture_1280_rel == "captures/01-overview@1280.png"
      assert screen1.capture_1440_rel == "captures/01-overview@1440.png"

      assert screen2.id == "02-detail-view"
      assert screen2.title == "Detail View Heading"
      assert screen2.html_rel == "screens/02-detail-view.html"
      assert screen2.md_rel == "screens/02-detail-view.md"
      assert screen2.capture_1280_rel == nil
      assert screen2.capture_1440_rel == nil

      # Missing / unlinked packages return clean error info
      assert %{valid?: false, screens: [], error: _} = DesignArtifacts.inspect_package(nil)

      assert %{valid?: false, screens: [], error: _} =
               DesignArtifacts.inspect_package(Path.join(tmp_root, "nonexistent"))
    end

    test "resolve_asset_path allows valid assets and blocks traversal, dotfiles, bad extensions, and escaping symlinks",
         %{tmp_root: tmp_root} do
      pkg = create_sample_design_package!(tmp_root)
      outside_secret = Path.join(tmp_root, "outside-secret.md")
      File.write!(outside_secret, "TOP SECRET\n")

      # Symlink inside screens/ pointing outside package root
      escaping_link = Path.join([pkg, "screens", "escape.md"])
      File.ln_s!(outside_secret, escaping_link)

      # Disallowed extension inside package
      File.write!(Path.join([pkg, "screens", "script.sh"]), "echo hi\n")
      File.write!(Path.join([pkg, "screens", ".hidden.md"]), "hidden\n")

      # Allowed assets (string and segment list forms)
      assert {:ok, resolved_html} =
               DesignArtifacts.resolve_asset_path(pkg, "screens/01-overview.html")

      assert String.ends_with?(resolved_html, "/screens/01-overview.html")

      assert {:ok, resolved_png} =
               DesignArtifacts.resolve_asset_path(pkg, ["captures", "01-overview@1280.png"])

      assert String.ends_with?(resolved_png, "/captures/01-overview@1280.png")

      assert {:ok, _} = DesignArtifacts.resolve_asset_path(pkg, "brief.md")
      assert {:ok, _} = DesignArtifacts.resolve_asset_path(pkg, "vendor/styles.css")

      # Forbidden cases
      assert {:error, :forbidden} =
               DesignArtifacts.resolve_asset_path(pkg, "../outside-secret.md")

      assert {:error, :forbidden} =
               DesignArtifacts.resolve_asset_path(pkg, [
                 "screens",
                 "..",
                 "..",
                 "outside-secret.md"
               ])

      assert {:error, :forbidden} = DesignArtifacts.resolve_asset_path(pkg, outside_secret)
      assert {:error, :forbidden} = DesignArtifacts.resolve_asset_path(pkg, "screens/escape.md")
      assert {:error, :forbidden} = DesignArtifacts.resolve_asset_path(pkg, "screens/script.sh")
      assert {:error, :forbidden} = DesignArtifacts.resolve_asset_path(pkg, "screens/.hidden.md")
      assert {:error, :forbidden} = DesignArtifacts.resolve_asset_path(pkg, "screens")
      assert {:error, :forbidden} = DesignArtifacts.resolve_asset_path(pkg, "")

      # Missing valid-extension file -> :not_found
      assert {:error, :not_found} =
               DesignArtifacts.resolve_asset_path(pkg, "screens/missing.html")
    end
  end

  describe "Non-destructive handoff (distill, list_artifacts, spawn_spec, spawn_design)" do
    @tag :linked_handoff
    test "linked planners receive the edited brief and current request without unrelated system chat",
         %{workspace: workspace} do
      {:ok, source} =
        Threads.create_thread(workspace, %{title: "Source", thread_type: "research"})

      attrs = %{summary: "Use the monthly ledger.", selected_artifacts: []}
      {:ok, spec} = Threads.spawn_spec_from_thread(source, attrs)
      {:ok, design} = Threads.spawn_design_from_thread(source, attrs)

      for child <- [spec, design] do
        {:ok, _} =
          Threads.create_message(child, %{
            role: "system",
            author: "Workspace",
            body: "Internal status"
          })
      end

      for {child, mode} <- [{spec, :full}, {spec, :fast}, {design, :design}] do
        prompt = PlannerRunner.build_prompt(child, "Include refunds.", mode: mode)
        assert prompt =~ "Use the monthly ledger."
        assert prompt =~ "Include refunds."
        refute prompt =~ "Internal status"
      end
    end

    @tag :linked_handoff
    test "excluded notes and screens stay out of handoff context even when the summary is cleared",
         %{workspace: workspace, tmp_root: root} do
      {:ok, source} =
        Threads.create_thread(workspace, %{
          title: "Design",
          thread_type: "design",
          design_package_path: create_sample_design_package!(root)
        })

      {:ok, _} = SpecFiles.write_file(source, "private.md", "Unpublished draft")

      {:ok, selected} =
        Threads.spawn_spec_from_thread(source, %{
          selected_artifacts: ["design:screens/01-overview.html"]
        })

      prompt = PlannerRunner.build_prompt(selected, "Implement", mode: :fast)
      assert prompt =~ "01-overview.html"
      refute prompt =~ "02-detail-view.html"
      refute prompt =~ "Unpublished draft"
      refute prompt =~ "Sample Design Brief"

      {:ok, empty} =
        Threads.spawn_spec_from_thread(source, %{
          title: "Empty",
          summary: "",
          selected_artifacts: []
        })

      assert [seed] = Threads.list_messages(empty.id)
      assert seed.body == ""
      refute Map.has_key?(seed.metadata, "design_package_path")
    end

    test "spawns linked Spec and Design threads from Research with copied notes and bidirectional backlinks",
         %{workspace: workspace, repo_dir: repo_dir} do
      {:ok, research} =
        Threads.create_thread(workspace, %{
          title: "Auth token lifecycle",
          slug: "auth-token-lifecycle",
          thread_type: "research",
          repo_path: repo_dir
        })

      {:ok, _} = SpecFiles.write_file(research, "findings.md", "# Findings\n- Rotate tokens\n")
      {:ok, _} = SpecFiles.write_file(research, "notes.md", "# Scratch\n- Keep private\n")
      {:ok, _} = SpecFiles.write_file(research, "spec.md", "# Should never copy\n")

      {:ok, _} =
        Threads.create_message(research, %{
          role: "user",
          author: "You",
          kind: "chat",
          body: "How does refresh token revocation work?"
        })

      {:ok, _} =
        Threads.create_message(research, %{
          role: "planner",
          author: "Claude",
          kind: "chat",
          body: "Tokens rotate in `lib/auth/tokens.ex:88`."
        })

      summary = Threads.distill_handoff_summary(research)
      assert summary =~ "Auth token lifecycle"
      assert summary =~ "findings.md"
      assert summary =~ "lib/auth/tokens.ex:88"

      artifacts = Threads.list_handoff_artifacts(research)
      artifact_names = Enum.map(artifacts, & &1.name)
      assert "findings.md" in artifact_names
      assert "notes.md" in artifact_names
      refute "spec.md" in artifact_names

      Threads.subscribe_thread(research.id)
      Workspaces.subscribe(workspace.id)

      assert {:ok, spawned_spec} =
               Threads.spawn_spec_from_thread(research, %{
                 title: "Token refresh spec",
                 slug: "token-refresh-spec",
                 summary: "Implement sliding refresh token revocation.",
                 selected_artifacts: ["note:findings.md"]
               })

      assert spawned_spec.thread_type == "spec"
      assert spawned_spec.slug == "token-refresh-spec"
      assert spawned_spec.source_thread_id == research.id
      assert spawned_spec.status == "draft"
      # Never copies spec.md -> Run spec stays gated until Write spec / Fast spec runs!
      refute SpecFiles.spec_ready?(spawned_spec)

      assert {:ok, "# Findings\n- Rotate tokens\n"} =
               SpecFiles.read_file(spawned_spec, "findings.md")

      refute SpecFiles.file_exists?(spawned_spec, "notes.md")

      # Seed brief message carries handoff provenance metadata
      assert [seed_msg] = Threads.list_messages(spawned_spec.id)
      assert seed_msg.body =~ "Implement sliding refresh token revocation."
      assert seed_msg.body =~ "`findings.md`"
      assert seed_msg.metadata["handoff_from_thread_id"] == research.id
      assert seed_msg.metadata["handoff_from_slug"] == "auth-token-lifecycle"
      assert seed_msg.metadata["handoff_from_type"] == "research"
      assert seed_msg.metadata["carried_files"] == ["findings.md"]

      # Source thread stays intact and receives system backlink message
      reloaded_research = Threads.get_thread!(research.id)
      assert reloaded_research.thread_type == "research"
      assert reloaded_research.status == "draft"

      backlink =
        research.id
        |> Threads.list_messages()
        |> Enum.find(&(&1.metadata["event"] == "handoff"))

      assert backlink.role == "system"
      assert backlink.author == "Workspace"
      assert backlink.body == "Spawned spec: #token-refresh-spec"
      assert backlink.metadata["spawned_thread_id"] == spawned_spec.id
      assert backlink.metadata["spawned_slug"] == "token-refresh-spec"
      assert backlink.metadata["spawned_type"] == "spec"

      research_id = research.id
      workspace_id = workspace.id
      assert_received {:thread_updated, ^research_id}
      assert_received {:workspace_updated, ^workspace_id}

      # Same Research thread can also spawn a linked Design thread
      assert {:ok, spawned_design} =
               Threads.spawn_design_from_thread(research, %{
                 title: "Token settings UX",
                 slug: "token-settings-ux",
                 selected_artifacts: ["findings.md"]
               })

      assert spawned_design.thread_type == "design"
      assert spawned_design.source_thread_id == research.id
      assert SpecFiles.file_exists?(spawned_design, "findings.md")

      spawned_ids = research.id |> Threads.list_spawned_threads() |> Enum.map(& &1.id)
      assert spawned_spec.id in spawned_ids
      assert spawned_design.id in spawned_ids
    end

    test "spawning a Spec from a Design thread includes design package brief, screen paths, and captures",
         %{tmp_root: tmp_root, workspace: workspace, repo_dir: repo_dir} do
      pkg = create_sample_design_package!(tmp_root)

      {:ok, design} =
        Threads.create_thread(workspace, %{
          title: "Thread types UX",
          slug: "thread-types-ux",
          thread_type: "design",
          repo_path: repo_dir,
          design_package_path: pkg
        })

      artifacts = Threads.list_handoff_artifacts(design)
      assert Enum.any?(artifacts, &(&1.kind == "design_brief"))
      assert Enum.any?(artifacts, &(&1.kind == "design_screen" and &1.name == "01-overview"))

      summary = Threads.distill_handoff_summary(design)
      assert summary =~ "Sample Design Brief"
      assert summary =~ "01-overview.html"
      assert summary =~ "01-overview@1280.png"

      assert {:ok, spec} =
               Threads.spawn_spec_from_thread(design, %{
                 title: "Implement thread types",
                 slug: "implement-thread-types"
               })

      assert spec.thread_type == "spec"
      assert spec.source_thread_id == design.id
      refute SpecFiles.spec_ready?(spec)
      assert SpecFiles.file_exists?(spec, "brief.md")

      assert [seed_msg] = Threads.list_messages(spec.id)
      assert seed_msg.metadata["handoff_from_type"] == "design"
      assert seed_msg.metadata["design_package_path"] == pkg
      assert "brief.md" in seed_msg.metadata["carried_files"]
      assert seed_msg.body =~ Path.join(Path.expand(pkg), "screens/01-overview.html")
      assert seed_msg.body =~ Path.join(Path.expand(pkg), "captures/01-overview@1280.png")
    end
  end

  describe "Thread-type-aware runtime and search indexing" do
    test "PlannerRunner uses tailored Research and Design prompts without requiring spec.md or posting spec_card",
         %{tmp_root: tmp_root, workspace: workspace, repo_dir: repo_dir} do
      pkg = create_sample_design_package!(tmp_root)

      {:ok, research} =
        Threads.create_thread(workspace, %{
          title: "Session caching",
          thread_type: "research",
          repo_path: repo_dir
        })

      {:ok, _} = SpecFiles.write_file(research, "findings.md", "# Notes\nETS cache\n")

      research_prompt = PlannerRunner.build_prompt(research, "Where is the ETS table created?")
      assert research_prompt =~ "Codebase Research"
      assert research_prompt =~ "READ-ONLY"
      assert research_prompt =~ "file:line"
      assert research_prompt =~ "Do NOT create `spec.md`"
      assert research_prompt =~ "ETS cache"

      test_pid = self()

      cmd_fun = fn ctx ->
        send(test_pid, {:planner_ctx, ctx.mode, ctx.full_prompt, ctx.args})
        {:ok, "ETS table is initialized in `lib/cache.ex:14`."}
      end

      assert {:ok, _pid} =
               PlannerRunner.run(research, "Where is the ETS table created?",
                 planner_cmd_fun: cmd_fun
               )

      assert_receive {:planner_ctx, :research, received_prompt, _args}, 2_000
      assert received_prompt =~ "Codebase Research"
      wait_until(fn -> not PlannerRunner.active?(research.id) end)

      refute SpecFiles.spec_ready?(research)
      assert Threads.get_thread!(research.id).status == "draft"
      msgs = Threads.list_messages(research.id)
      assert Enum.any?(msgs, &(&1.kind == "chat" and &1.body =~ "lib/cache.ex:14"))
      refute Enum.any?(msgs, &(&1.kind == "spec_card"))

      # Design thread prompt + --add-dir for design package
      {:ok, design} =
        Threads.create_thread(workspace, %{
          title: "Navigation polish",
          thread_type: "design",
          repo_path: repo_dir,
          design_package_path: pkg
        })

      assert {:ok, _pid} =
               PlannerRunner.run(design, "Review spacing on overview screen",
                 planner_cmd_fun: cmd_fun
               )

      assert_receive {:planner_ctx, :design, design_prompt, design_args}, 2_000
      assert design_prompt =~ "Design Exploration"
      assert design_prompt =~ "Sample Design Brief"
      assert design_prompt =~ "screens/01-overview.html"
      assert Path.expand(pkg) in design_args
      wait_until(fn -> not PlannerRunner.active?(design.id) end)

      refute SpecFiles.spec_ready?(design)
      refute Enum.any?(Threads.list_messages(design.id), &(&1.kind == "spec_card"))
    end

    test "RunServer rejects starting runs on research and design threads",
         %{workspace: workspace, repo_dir: repo_dir} do
      for type <- ["research", "design"] do
        {:ok, thread} =
          Threads.create_thread(workspace, %{
            title: "Non-spec #{type}",
            thread_type: type,
            repo_path: repo_dir
          })

        {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Even with spec.md\n")
        assert {:error, :not_a_spec_thread} = Runtime.start_run(thread)
      end

      assert Runtime.format_error(:not_a_spec_thread) =~ "Only Spec threads"
    end

    test "Search.Indexer indexes Research and Design threads, messages, and .md notes cleanly",
         %{workspace: workspace, repo_dir: repo_dir} do
      {:ok, research} =
        Threads.create_thread(workspace, %{
          title: "Token rotation study",
          thread_type: "research",
          repo_path: repo_dir
        })

      {:ok, _} =
        SpecFiles.write_file(
          research,
          "findings.md",
          "# Findings\nUnique needle: phoenix_ephemeral_token_window\n"
        )

      {:ok, design} =
        Threads.create_thread(workspace, %{
          title: "Sidebar drawer exploration",
          thread_type: "design",
          repo_path: repo_dir
        })

      {:ok, _} =
        Threads.create_message(design, %{
          role: "planner",
          author: "Claude",
          kind: "chat",
          body: "Use pine accent token for active_design_rail_pill."
        })

      assert :ok = Indexer.run_pass(research.id)
      assert :ok = Indexer.run_pass(design.id)

      assert {:ok, %{results: research_hits}} =
               Search.query(workspace.id, "phoenix_ephemeral_token_window")

      assert Enum.any?(research_hits, &(&1.thread_id == research.id))

      assert {:ok, %{results: design_hits}} =
               Search.query(workspace.id, "active_design_rail_pill")

      assert Enum.any?(design_hits, &(&1.thread_id == design.id))
    end
  end

  defp create_sample_design_package!(tmp_root) do
    pkg = Path.join(tmp_root, "sample-design-pkg")
    File.mkdir_p!(Path.join(pkg, "screens"))
    File.mkdir_p!(Path.join(pkg, "captures"))
    File.mkdir_p!(Path.join(pkg, "vendor"))

    File.write!(
      Path.join(pkg, "brief.md"),
      "# Sample Design Brief\n\nExplore workspace layout.\n"
    )

    File.write!(
      Path.join(pkg, "design.json"),
      Jason.encode!(%{
        "schema_version" => 1,
        "screens" => [
          %{"step" => 1, "id" => "overview", "title" => "Workspace Overview Screen"}
        ]
      })
    )

    File.write!(
      Path.join([pkg, "screens", "01-overview.html"]),
      "<html><body>Overview</body></html>\n"
    )

    File.write!(
      Path.join([pkg, "screens", "01-overview.md"]),
      "# Overview\nClick primary button.\n"
    )

    File.write!(
      Path.join([pkg, "screens", "02-detail-view.html"]),
      "<html><body>Detail</body></html>\n"
    )

    File.write!(
      Path.join([pkg, "screens", "02-detail-view.md"]),
      "# Detail View Heading\nDetails.\n"
    )

    File.write!(Path.join([pkg, "captures", "01-overview@1280.png"]), <<137, 80, 78, 71>>)
    File.write!(Path.join([pkg, "captures", "01-overview@1440.png"]), <<137, 80, 78, 71>>)
    File.write!(Path.join([pkg, "vendor", "styles.css"]), "body { color: #111; }\n")
    pkg
  end

  defp wait_until(fun, attempts \\ 80)
  defp wait_until(_fun, 0), do: flunk("Condition not met in time")

  defp wait_until(fun, attempts) do
    if fun.() do
      :ok
    else
      Process.sleep(25)
      wait_until(fun, attempts - 1)
    end
  end
end
