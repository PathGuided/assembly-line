defmodule FactoryHarnessUi.Skills.AuthoringDryRunSearchTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Skills, Threads, UnifiedSearch, WorkspaceSecrets, Workspaces}

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    repo_app = Path.join(root, "app")
    File.mkdir_p!(repo_app)
    File.write!(Path.join(repo_app, "README.md"), "# Demo App\n")

    prev_state = Application.fetch_env!(:factory_harness_ui, :state_dir)
    prev_creds = Application.get_env(:factory_harness_ui, :credentials_dir)
    prev_author = Application.get_env(:factory_harness_ui, :skills_authoring_complete_fn)
    prev_dry = Application.get_env(:factory_harness_ui, :skills_dry_run_complete_fn)

    Application.put_env(:factory_harness_ui, :state_dir, Path.join(root, "state"))
    Application.put_env(:factory_harness_ui, :credentials_dir, Path.join(root, "creds"))

    on_exit(fn ->
      Application.put_env(:factory_harness_ui, :state_dir, prev_state)

      if prev_creds,
        do: Application.put_env(:factory_harness_ui, :credentials_dir, prev_creds),
        else: Application.delete_env(:factory_harness_ui, :credentials_dir)

      if prev_author,
        do: Application.put_env(:factory_harness_ui, :skills_authoring_complete_fn, prev_author),
        else: Application.delete_env(:factory_harness_ui, :skills_authoring_complete_fn)

      if prev_dry,
        do: Application.put_env(:factory_harness_ui, :skills_dry_run_complete_fn, prev_dry),
        else: Application.delete_env(:factory_harness_ui, :skills_dry_run_complete_fn)
    end)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Skill AI Lab", repo_paths: [repo_app]})

    starter =
      Skills.starter_template("release-check", "Verify release notes and changelog entries",
        secrets: ["RELEASE_AUDIT_KEY"]
      )

    {:ok, created} = Skills.create(ws, :workspace, "release-check", starter)
    {:ok, general} = Threads.ensure_general_thread(ws)

    %{workspace: ws, repo_app: repo_app, skill: created, general: general}
  end

  # mix test test/factory_harness_ui/skills/authoring_dryrun_search_test.exs --only local_secrets
  @tag :local_secrets
  test "refine and repair keep rejected secret assignments local", %{workspace: ws, skill: skill} do
    draft = String.replace(skill.content, "RELEASE_AUDIT_KEY", "RELEASE_AUDIT_KEY=fixture")
    opts = [complete_fn: fn _, _, _, _ -> flunk("sent a secret assignment to the model") end]

    assert {:error, :secret_assignment} =
             Skills.revise_draft(ws, skill.slug, draft, "Improve the steps", opts)

    crlf = String.replace("\n" <> draft, "\n", "\r\n")

    assert {:error, :secret_assignment} =
             Skills.fix_validation_errors(ws, skill.slug, crlf, opts)
  end

  # mix test test/factory_harness_ui/skills/authoring_dryrun_search_test.exs --only skill_remix
  @tag :skill_remix
  test "catalog remix keeps invalid source secret assignments local", %{
    conn: conn,
    workspace: ws,
    skill: skill
  } do
    {:ok, source} = Skills.create(ws, {:repo, "app"}, skill.slug, skill.content)

    File.write!(
      source.source_path,
      String.replace(skill.content, "RELEASE_AUDIT_KEY", "RELEASE_AUDIT_KEY=fixture")
    )

    owner = self()

    Application.put_env(:factory_harness_ui, :skills_authoring_complete_fn, fn _, _, _, _ ->
      send(owner, :called_model)
      {:error, :unexpected_request}
    end)

    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/skills")
    render_click(view, "set_hero_mode", %{"mode" => "remix"})

    render_submit(view, "submit_prompt_hero", %{
      "base" => "repo:app|release-check",
      "prompt" => "Shorten"
    })

    refute_received :called_model
  end

  @tag :skill_remix
  test "catalog remix keeps omitted metadata and files under a unique valid slug", %{
    conn: conn,
    workspace: ws
  } do
    slug = String.duplicate("a", 61) <> "-bc"
    target = String.duplicate("a", 61) <> "-3"

    original =
      Skills.starter_template(slug, "Release",
        argument_hint: "<version>",
        secrets: ["RELEASE_KEY"]
      )

    {:ok, _} = Skills.create(ws, :workspace, slug, original)
    {:ok, _} = Skills.put_file(ws, :workspace, slug, "templates/example.md", "template")
    taken = String.duplicate("a", 61) <> "-2"
    {:ok, _} = Skills.create(ws, :workspace, taken, Skills.starter_template(taken, "Taken"))

    Application.put_env(:factory_harness_ui, :skills_authoring_complete_fn, fn _, _, _, _ ->
      {:ok, %{model: "stub", content: Skills.starter_template(target, "Revised")}}
    end)

    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/skills")
    render_click(view, "set_hero_mode", %{"mode" => "remix"})

    render_submit(view, "submit_prompt_hero", %{
      "base" => "workspace|#{slug}",
      "prompt" => "Shorten"
    })

    assert_patch(view, "/workspaces/#{ws.id}/skills/workspace/#{target}")

    assert {:ok,
            %{
              description: "Revised",
              argument_hint: "<version>",
              declared_secrets: ["RELEASE_KEY"]
            }} =
             Skills.detail(ws, :workspace, target)

    assert {:ok, %{content: "template"}} =
             Skills.read_file(ws, :workspace, target, "templates/example.md")

    assert {:ok, %{content: ^original}} = Skills.detail(ws, :workspace, slug)
  end

  @tag :skill_remix
  test "built-in remix stops when workspace bindings change during or before generation", %{
    conn: conn,
    workspace: ws
  } do
    owner = self()

    Application.put_env(:factory_harness_ui, :skills_authoring_complete_fn, fn _, _, _, _ ->
      send(owner, :called_model)
      ws |> Ecto.Changeset.change(repo_paths: []) |> FactoryHarnessUi.Repo.update!()
      {:ok, %{model: "stub", content: Skills.starter_template("journey-map", "Revised")}}
    end)

    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/skills/builtin/journey-map")
    render_submit(view, "run_ai_revise", %{"prompt" => "Shorten"})
    assert_received :called_model
    assert {:error, _} = Skills.detail(ws, :workspace, "journey-map")
    render_submit(view, "run_ai_revise", %{"prompt" => "Retry"})
    refute_received :called_model
  end

  # mix test test/factory_harness_ui/skills/authoring_dryrun_search_test.exs --only preview_reads
  @tag :preview_reads
  test "dry-run sends only permitted text and clips at a UTF-8 boundary", %{
    workspace: ws,
    repo_app: root,
    skill: skill
  } do
    {_, 0} = System.cmd("git", ["-C", root, "init", "-q"])
    File.write!(Path.join(root, ".gitignore"), "local.txt\n")
    File.write!(Path.join(root, "local.txt"), "hidden")
    File.write!(Path.join(root, ".env"), "hidden")
    File.ln_s!(".env", Path.join(root, "alias.txt"))
    File.write!(Path.join(root, "asset.bin"), <<255>>)
    File.write!(Path.join(root, "notes.txt"), "ok€")

    calls =
      for path <- ~w(.env local.txt alias.txt asset.bin notes.txt) do
        args = Jason.encode!(%{path: path, max_bytes: 3})
        %{"id" => path, "function" => %{"name" => "read_repo_file", "arguments" => args}}
      end

    list = %{"id" => "list", "function" => %{"name" => "list_repo_files", "arguments" => "{}"}}

    complete = fn _, _, _, opts ->
      case opts[:messages] do
        [_, _] ->
          {:ok, %{content: "", tool_calls: [list | calls]}}

        messages ->
          results =
            for %{"role" => "tool"} = msg <- messages, into: %{} do
              {msg["tool_call_id"], Jason.decode!(msg["content"])}
            end

          for path <- ~w(.env local.txt alias.txt asset.bin) do
            assert %{"error" => _} = results[path]
            refute Map.has_key?(results[path], "content")
          end

          assert "notes.txt" in results["list"]["entries"]

          for name <- ~w(.env local.txt alias.txt .git),
              do: refute(name in results["list"]["entries"])

          assert %{"content" => "ok", "truncated" => true} = results["notes.txt"]
          {:ok, %{model: "stub", content: "done"}}
      end
    end

    assert {:ok, _} =
             Skills.dry_run(ws, skill.slug, skill.content, "Read files",
               enable_tools: true,
               complete_fn: complete
             )
  end

  # mix test test/factory_harness_ui/skills/authoring_dryrun_search_test.exs --only candidate_switch
  @tag :candidate_switch
  test "automatic file switches prevent a stale candidate overwriting a newer save", %{
    conn: conn,
    workspace: ws,
    skill: skill
  } do
    Application.put_env(:factory_harness_ui, :skills_authoring_complete_fn, fn _, _, _, _ ->
      {:ok, %{model: "stub", content: skill.content <> "\nCandidate\n"}}
    end)

    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/skills/workspace/#{skill.slug}")
    render_submit(view, "run_ai_revise", %{"prompt" => "Revise"})
    render_submit(view, "create_support_file", %{"dir" => "templates", "name" => "notes.md"})
    {:ok, file} = Skills.read_file(ws, :workspace, skill.slug, "templates/notes.md")
    updated = skill.content <> "\nNewer save\n"
    {:ok, _} = Skills.save_skill(ws, :workspace, skill.slug, updated, skill.sha256)
    render_click(view, "delete_support_file", %{"rel" => file.rel, "sha256" => file.sha256})
    render_click(view, "apply_ai_candidate")
    render_click(view, "save_file")
    assert {:ok, %{content: ^updated}} = Skills.detail(ws, :workspace, skill.slug)
  end

  # mix test test/factory_harness_ui/skills/authoring_dryrun_search_test.exs --only skill_path
  @tag :skill_path
  test "a repository skill URL round trips spaces and literal plus signs", %{
    tmp_dir: root,
    skill: skill
  } do
    name = "docs + examples"
    path = Path.join(root, name)
    File.mkdir_p!(path)
    {:ok, ws} = Workspaces.create_workspace(%{name: "Docs", repo_paths: [path]})
    {:ok, _} = Skills.create(ws, {:repo, name}, skill.slug, skill.content)
    [%{url: url}] = Skills.search(ws, skill.slug)
    scope = url |> String.split("/") |> Enum.at(-2) |> URI.decode()
    assert {:ok, {:repo, ^name}} = Skills.parse_scope(ws, scope)
  end

  test "Skills.Authoring validates AI outputs and rejects invalid candidates before returning", %{
    workspace: ws,
    skill: skill
  } do
    # Valid draft wrapped in markdown fences + CRLF is normalized and validated
    good_fn = fn _ws, _sys, _prompt, _opts ->
      {:ok,
       %{
         model: "stub/author-1",
         content:
           "```markdown\r\n---\r\nname: release-check\r\ndescription: Verify release notes and rollback steps\r\nsecrets: [RELEASE_AUDIT_KEY]\r\n---\r\n\r\n# Release Check\r\n1. Verify changelog.\r\n2. Verify rollback plan.\r\n```"
       }}
    end

    assert {:ok, %{content: candidate, diff: diff, model: "stub/author-1"}} =
             Skills.revise_draft(ws, "release-check", skill.content, "Add rollback plan",
               complete_fn: good_fn
             )

    assert candidate =~ "Verify rollback plan."
    assert Enum.any?(diff, &(&1.kind == :add))

    # Invalid candidate (reserved secret PATH) is rejected cleanly
    bad_fn = fn _ws, _sys, _prompt, _opts ->
      {:ok,
       %{
         model: "stub/author-1",
         content: "---\nname: release-check\ndescription: Bad\nsecrets: [PATH]\n---\nBody\n"
       }}
    end

    assert {:error, {:invalid_candidate, [%{code: "secret-name-reserved"}], _raw}} =
             Skills.draft_from_brief(ws, "release-check", "Do checks", complete_fn: bad_fn)

    # fix_validation_errors passes validator diagnostics to model
    fix_fn = fn _ws, _sys, prompt, _opts ->
      assert prompt =~ "name-mismatch"

      {:ok,
       %{
         model: "stub/fixer-1",
         content: "---\nname: release-check\ndescription: Repaired skill\n---\n\n# Repaired\n"
       }}
    end

    assert {:ok, %{document: %{name: "release-check"}}} =
             Skills.fix_validation_errors(
               ws,
               "release-check",
               "---\nname: wrong\ndescription: Broken\n---\n",
               complete_fn: fix_fn
             )
  end

  test "Skills.DryRun runs bounded read-only tools, refuses non-permitted tools, and never exposes secret values",
       %{workspace: ws, skill: skill} do
    {:ok, _} =
      WorkspaceSecrets.put(ws, "RELEASE_AUDIT_KEY", "SUPER_SECRET_VALUE_999", scope: "run_env")

    pid = self()

    stub_dry_run = fn _ws, _sys, _prompt, opts ->
      messages = opts[:messages]
      system_msg = hd(messages)["content"]
      send(pid, {:dry_run_system, system_msg})

      if length(messages) == 2 do
        # Round 1: invoke one allowed read-only tool and one forbidden write tool
        {:ok,
         %{
           model: "stub/dry-1",
           content: "",
           tool_calls: [
             %{
               "id" => "c1",
               "function" => %{"name" => "list_repo_files", "arguments" => ~s({"repo":"app"})}
             },
             %{
               "id" => "c2",
               "function" => %{"name" => "delete_everything", "arguments" => "{}"}
             }
           ]
         }}
      else
        # Verify tool responses fed back into Round 2
        tool_msgs = Enum.filter(messages, &(&1["role"] == "tool"))
        send(pid, {:tool_msgs, tool_msgs})

        {:ok,
         %{
           model: "stub/dry-1",
           content:
             "## Dry-Run Plan\nInspected `README.md` in `app`; ready to check release notes."
         }}
      end
    end

    assert {:ok, result} =
             Skills.dry_run(ws, "release-check", skill.content, "Check v1.2.0 release",
               repo: "app",
               enable_tools: true,
               complete_fn: stub_dry_run
             )

    assert_received {:dry_run_system, sys_text}
    refute sys_text =~ "SUPER_SECRET_VALUE_999"
    assert sys_text =~ "RELEASE_AUDIT_KEY"

    assert_received {:tool_msgs, tool_msgs}
    assert Enum.any?(tool_msgs, &(&1["content"] =~ "README.md"))
    assert Enum.any?(tool_msgs, &(&1["content"] =~ "tool_not_permitted_in_dry_run"))

    assert result.output =~ "Dry-Run Plan"
    assert result.secret_readiness.ready? == true
    assert result.tools_used == ["list_repo_files"]

    # Invalid SKILL.md is refused before dry-run
    assert {:error, {:validation, _}} =
             Skills.dry_run(ws, "release-check", "# No frontmatter", "Run test",
               complete_fn: stub_dry_run
             )
  end

  test "SkillsLive AI authoring drawer, Fix with AI, and Dry-Run sandbox work end-to-end", %{
    conn: conn,
    workspace: ws
  } do
    Application.put_env(:factory_harness_ui, :skills_authoring_complete_fn, fn _ws, _s, _p, _o ->
      {:ok,
       %{
         model: "stub/studio-ai",
         content:
           "---\nname: release-check\ndescription: AI refined release check\nsecrets: [RELEASE_AUDIT_KEY]\n---\n\n# AI Refined\n- Step 1\n"
       }}
    end)

    Application.put_env(:factory_harness_ui, :skills_dry_run_complete_fn, fn _ws, _s, _p, _o ->
      {:ok, %{model: "stub/dry-studio", content: "Simulated dry-run output for release-check."}}
    end)

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/skills/workspace/release-check")
    assert has_element?(view, "#skill-assistant-drawer")
    refute html =~ ~r/\sstyle=/

    # Refine with AI -> renders diff candidate -> Apply updates draft without auto-saving
    view
    |> form("#ai-author-form", %{"prompt" => "Tighten release checklist"})
    |> render_submit()

    assert has_element?(view, "#ai-candidate-diff")
    assert render(view) =~ "AI refined release check"

    view |> element("#apply-ai-candidate-btn") |> render_click()
    assert has_element?(view, "#skill-dirty-badge")
    refute has_element?(view, "#ai-candidate-diff")

    view |> element("#save-skill-btn") |> render_click()
    refute has_element?(view, "#skill-dirty-badge")

    # Introduce invalid frontmatter -> Fix with AI generates valid repair candidate
    view |> element("#skill-tab-edit") |> render_click()

    view
    |> form("#skill-editor-form", %{"content" => "---\nname: bad\ndescription: oops\n---\n"})
    |> render_change()

    assert has_element?(view, "#fix-with-ai-btn")
    view |> element("#fix-with-ai-btn") |> render_click()
    assert has_element?(view, "#ai-candidate-diff")
    view |> element("#apply-ai-candidate-btn") |> render_click()
    refute has_element?(view, "#skill-validation-banner")

    # Switch to Dry-Run tab and execute read-only sandbox
    view |> element("#assistant-tab-dryrun") |> render_click()

    view
    |> form("#dry-run-form", %{"prompt" => "Check v2.0", "repo" => "app"})
    |> render_submit()

    assert has_element?(view, "#dry-run-result")
    assert render(view) =~ "Simulated dry-run output for release-check."
  end

  test "UnifiedSearch finds skills in Documents and All scopes and navigates from ThreadLive Search",
       %{conn: conn, workspace: ws, general: general} do
    assert {:ok, %{results: doc_hits}} = UnifiedSearch.query(ws, "release-check", "documents")

    assert Enum.any?(
             doc_hits,
             &(&1.source == :skill and
                 &1.url == "/workspaces/#{ws.id}/skills/workspace/release-check")
           )

    assert {:ok, %{results: all_hits}} = UnifiedSearch.query(ws, "changelog entries", "all")
    assert Enum.any?(all_hits, &(&1.source == :skill and &1.badge == "/release-check"))

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{general.id}")
    view |> element("button[phx-click='open_search']") |> render_click()

    view
    |> element("button[phx-click='search_scope'][phx-value-scope='documents']")
    |> render_click()

    view
    |> form("#search-form", query: "changelog entries")
    |> render_submit()

    html = render_async(view)
    assert html =~ "Skills"
    assert html =~ "/release-check"

    view |> element("#search-preview-open-btn") |> render_click()
    assert_redirect(view, "/workspaces/#{ws.id}/skills/workspace/release-check")
  end
end
