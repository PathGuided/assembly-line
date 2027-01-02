defmodule FactoryHarnessUiWeb.SkillsLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Epics, Repo, Skills, Threads, WorkspaceSecrets, Workspaces}

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    repo_app = Path.join(root, "app")
    File.mkdir_p!(repo_app)

    prev_state = Application.fetch_env!(:factory_harness_ui, :state_dir)
    prev_creds = Application.get_env(:factory_harness_ui, :credentials_dir)
    Application.put_env(:factory_harness_ui, :state_dir, Path.join(root, "state"))
    Application.put_env(:factory_harness_ui, :credentials_dir, Path.join(root, "creds"))

    on_exit(fn ->
      Application.put_env(:factory_harness_ui, :state_dir, prev_state)

      if prev_creds,
        do: Application.put_env(:factory_harness_ui, :credentials_dir, prev_creds),
        else: Application.delete_env(:factory_harness_ui, :credentials_dir)
    end)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Skill Studio", repo_paths: [repo_app]})
    %{workspace: ws, repo_app: repo_app}
  end

  test "catalog lists built-in skills, creates a new workspace skill, validates live, manages secrets and files, diffs, promotes, and deletes",
       %{conn: conn, workspace: ws, repo_app: repo_app} do
    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/skills")
    assert html =~ "Create new skill"
    assert html =~ "Remix existing skill"
    refute html =~ "flash-group"
    refute html =~ ~r/\sstyle=/

    # Built-in skills appear
    assert has_element?(view, "#skills-filter-builtin")
    view |> element("#skills-filter-builtin") |> render_click()
    assert render(view) =~ "journey-map"

    # Create a new workspace skill via modal
    view |> element("#new-skill-btn") |> render_click()
    assert has_element?(view, "#new-skill-modal")

    view
    |> form("#new-skill-form", %{
      "skill" => %{
        "slug" => "release-audit",
        "scope" => "workspace",
        "description" => "Audit release checklist before tagging",
        "argument_hint" => "<version>",
        "secrets" => "RELEASE_TOKEN"
      }
    })
    |> render_submit()

    assert_patch(view, "/workspaces/#{ws.id}/skills/workspace/release-audit")
    assert has_element?(view, "#skill-studio-workbench")
    assert render(view) =~ "Missing in Workspace Secrets"

    # Configure secret and reload -> shows run_env readiness
    {:ok, _} = WorkspaceSecrets.put(ws, "RELEASE_TOKEN", "tok-123", scope: "run_env")
    view |> element("#reload-skill-btn") |> render_click()
    assert render(view) =~ "Configured (run_env)"

    # Live frontmatter validation blocks Save on invalid draft
    view |> element("#skill-tab-edit") |> render_click()

    view
    |> form("#skill-editor-form", %{
      "content" => "---\nname: wrong-slug\ndescription: oops\n---\n"
    })
    |> render_change()

    assert has_element?(view, "#skill-validation-banner")
    assert render(view) =~ "name-mismatch"
    assert has_element?(view, "#save-skill-btn[disabled]")

    # Revert clears error, declare a second secret, inspect Diff, and Save
    view |> element("#revert-draft-btn") |> render_click()
    refute has_element?(view, "#skill-validation-banner")

    view
    |> form("#declare-secret-form", %{"secret_name" => "NOTIFY_HOOK"})
    |> render_submit()

    assert has_element?(view, "#skill-dirty-badge")
    view |> element("#skill-tab-diff") |> render_click()
    assert has_element?(view, "#skill-diff-view")
    assert render(view) =~ "NOTIFY_HOOK"

    view |> element("#save-skill-btn") |> render_click()
    refute has_element?(view, "#skill-dirty-badge")

    # Add a supporting file in templates/ and verify duplicate creation does not clobber it
    view
    |> form("#create-support-file-form", %{"dir" => "templates", "name" => "notes.md"})
    |> render_submit()

    assert render(view) =~ "templates/notes.md"

    view
    |> form("#create-support-file-form", %{"dir" => "templates", "name" => "notes.md"})
    |> render_submit()

    assert render(view) =~ "already exists"

    # Simulate external disk change on SKILL.md -> CAS conflict message on Save
    view |> element("button[phx-click='select_file'][phx-value-rel='SKILL.md']") |> render_click()
    view |> element("#skill-tab-edit") |> render_click()
    {:ok, on_disk} = Skills.detail(ws, :workspace, "release-audit")
    File.write!(on_disk.source_path, on_disk.content <> "\n<!-- external edit -->\n")

    view
    |> form("#skill-editor-form", %{"content" => on_disk.content <> "\n<!-- stale edit -->\n"})
    |> render_change()

    view |> element("#save-skill-btn") |> render_click()
    assert render(view) =~ "changed on disk"
    view |> element("#reload-skill-btn") |> render_click()

    # Promote workspace skill into bound repo .agents/skills/release-audit/
    view |> element("#open-promote-modal-btn") |> render_click()
    assert has_element?(view, "#promote-skill-modal")
    view |> form("#promote-skill-form", %{"repo" => "app"}) |> render_submit()
    assert_patch(view, "/workspaces/#{ws.id}/skills/repo%3Aapp/release-audit")
    assert File.regular?(Path.join([repo_app, ".agents", "skills", "release-audit", "SKILL.md"]))

    # Delete the repo copy via modal
    view |> element("#open-delete-skill-btn") |> render_click()
    view |> element("#confirm-delete-skill-btn") |> render_click()
    assert_patch(view, "/workspaces/#{ws.id}/skills")
    refute File.exists?(Path.join([repo_app, ".agents", "skills", "release-audit", "SKILL.md"]))
  end

  # mix test test/factory_harness_ui_web/live/skills_live_test.exs --only studio_writes
  @tag :studio_writes
  test "add and upload preserve a supporting file created after opening the studio", %{
    conn: conn,
    workspace: ws
  } do
    slug = "release"
    {:ok, skill} = Skills.create(ws, :workspace, slug, Skills.starter_template(slug, "Release"))
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/skills/workspace/#{slug}")
    {:ok, _} = Skills.put_file(ws, :workspace, slug, "templates/notes.md", "other editor")
    path = Path.join(Path.dirname(skill.source_path), "templates/notes.md")

    view
    |> form("#create-support-file-form", %{"dir" => "templates", "name" => "notes.md"})
    |> render_submit()

    assert File.read!(path) == "other editor"

    input =
      file_input(view, "#upload-support-file-form", :support_file, [
        %{name: "notes.md", type: "text/markdown", content: "replacement"}
      ])

    render_upload(input, "notes.md")
    view |> form("#upload-support-file-form") |> render_submit()
    assert File.read!(path) == "other editor"
  end

  @tag :studio_writes
  test "an open editor cannot save after the workspace becomes read-only", %{
    conn: conn,
    workspace: ws
  } do
    original = Skills.starter_template("release", "Release")
    {:ok, skill} = Skills.create(ws, :workspace, "release", original)
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/skills/workspace/release")
    view |> element("#skill-tab-edit") |> render_click()
    view |> form("#skill-editor-form", %{"content" => original <> "change"}) |> render_change()

    ws
    |> Ecto.Changeset.change(
      sync_mode: "linked",
      cloud_workspace_id: "cw_ro",
      cloud_user_id: "someone_else",
      cloud_role: "viewer"
    )
    |> Repo.update!()

    view |> element("#save-skill-btn") |> render_click()
    assert File.read!(skill.source_path) == original
  end

  @tag :studio_writes
  test "file actions and promotion preserve an unsaved draft until saved", %{
    conn: conn,
    workspace: ws,
    repo_app: repo_app
  } do
    original = Skills.starter_template("release", "Release")
    {:ok, skill} = Skills.create(ws, :workspace, "release", original)
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/skills/workspace/release")
    view |> element("#skill-tab-edit") |> render_click()
    draft = original <> "draft"
    view |> form("#skill-editor-form", %{"content" => draft}) |> render_change()

    view |> element("button[phx-click='select_file'][phx-value-rel='SKILL.md']") |> render_click()

    view
    |> form("#create-support-file-form", %{"dir" => "templates", "name" => "notes.md"})
    |> render_submit()

    refute File.exists?(Path.join(Path.dirname(skill.source_path), "templates/notes.md"))
    render_submit(view, "confirm_promote", %{"repo" => "app"})
    refute File.exists?(Path.join(repo_app, ".agents/skills/release"))
    view |> element("#save-skill-btn") |> render_click()
    assert File.read!(skill.source_path) == draft
  end

  @tag :studio_writes
  test "promoting to a repository with spaces opens the same repository for edits", %{
    conn: conn,
    workspace: ws,
    tmp_dir: root
  } do
    repo = Path.join(root, "My App")
    File.mkdir_p!(repo)
    ws = ws |> Ecto.Changeset.change(repo_paths: [repo]) |> Repo.update!()
    original = Skills.starter_template("release", "Release")
    {:ok, _} = Skills.create(ws, :workspace, "release", original)
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/skills/workspace/release")
    view |> element("#open-promote-modal-btn") |> render_click()
    view |> form("#promote-skill-form", %{"repo" => "My App"}) |> render_submit()
    assert_patch(view, "/workspaces/#{ws.id}/skills/repo%3AMy%20App/release")
    view |> element("#skill-tab-edit") |> render_click()
    view |> form("#skill-editor-form", %{"content" => original <> "edit"}) |> render_change()
    view |> element("#save-skill-btn") |> render_click()
    assert File.read!(Path.join(repo, ".agents/skills/release/SKILL.md")) == original <> "edit"
  end

  test "rejects reserved secret names in the New Skill modal", %{conn: conn, workspace: ws} do
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/skills")
    view |> element("#new-skill-btn") |> render_click()

    view
    |> form("#new-skill-form", %{
      "skill" => %{
        "slug" => "bad-secret-skill",
        "scope" => "workspace",
        "description" => "Should reject reserved secret names",
        "secrets" => "PATH"
      }
    })
    |> render_submit()

    assert has_element?(view, "#new-skill-modal")
    assert render(view) =~ "reserved"
  end

  test "forks a built-in skill and hides mutations on read-only linked workspaces", %{
    conn: conn,
    workspace: ws
  } do
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/skills")
    view |> element("#fork-builtin-journey-map") |> render_click()
    assert_patch(view, "/workspaces/#{ws.id}/skills/workspace/journey-map")
    assert has_element?(view, "#skill-studio-workbench")

    readonly_ws =
      ws
      |> Ecto.Changeset.change(
        sync_mode: "linked",
        cloud_workspace_id: "cw_ro",
        cloud_user_id: "someone_else",
        cloud_role: "viewer"
      )
      |> Repo.update!()

    {:ok, ro_view, _html} = live(conn, ~p"/workspaces/#{readonly_ws.id}/skills")
    refute has_element?(ro_view, "#new-skill-btn")
    refute has_element?(ro_view, "#fork-builtin-journey-map")
  end

  test "workspace rail links to Skills Studio", %{conn: conn, workspace: ws} do
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}")
    assert has_element?(view, "#rail-skills")
  end

  test "prompt-first hero creates a skill, remixes a built-in skill, and toggles the studio drawer",
       %{conn: conn, workspace: ws} do
    prev_complete = Application.get_env(:factory_harness_ui, :skills_authoring_complete_fn)

    on_exit(fn ->
      if prev_complete,
        do:
          Application.put_env(:factory_harness_ui, :skills_authoring_complete_fn, prev_complete),
        else: Application.delete_env(:factory_harness_ui, :skills_authoring_complete_fn)
    end)

    Application.put_env(:factory_harness_ui, :skills_authoring_complete_fn, fn _ws,
                                                                               _sys,
                                                                               prompt,
                                                                               _opts ->
      slug =
        case Regex.run(~r/bundle slug `([a-z0-9-]+)`/, prompt) do
          [_, found] -> found
          _ -> "custom-skill"
        end

      {:ok,
       %{
         model: "stub/prompt-hero",
         content:
           "---\nname: #{slug}\ndescription: Prompt generated skill for #{slug}\n---\n\n# #{slug}\n\n- Follow prompt instructions.\n"
       }}
    end)

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/skills")

    # 1. Prompt-first Create from Hero
    view
    |> form("#skills-hero-form", %{
      "prompt" => "Audit Ecto migrations for table lock safety"
    })
    |> render_submit()

    assert_patch(view, "/workspaces/#{ws.id}/skills/workspace/audit-ecto-migrations-table")
    assert has_element?(view, "#skill-markdown-preview")
    assert has_element?(view, "#skill-assistant-drawer")
    assert render(view) =~ "Prompt generated skill for audit-ecto-migrations-table"

    # Toggle right-hand AI Diff & Files drawer closed and open
    view |> element("#close-drawer-btn") |> render_click()
    refute has_element?(view, "#skill-assistant-drawer")
    view |> element("#toggle-drawer-btn") |> render_click()
    assert has_element?(view, "#skill-assistant-drawer")

    # 2. Return to catalog, click Remix on a built-in skill, submit remix prompt
    {:ok, cat_view, _html} = live(conn, ~p"/workspaces/#{ws.id}/skills")
    cat_view |> element("#remix-skill-builtin-journey-map") |> render_click()
    assert has_element?(cat_view, "#hero-remix-selector")

    cat_view
    |> form("#skills-hero-form", %{
      "base" => "builtin|journey-map",
      "prompt" => "Focus strictly on checkout seams and Stripe webhooks"
    })
    |> render_submit()

    assert_patch(cat_view, "/workspaces/#{ws.id}/skills/workspace/journey-map")
    assert render(cat_view) =~ "Prompt generated skill for journey-map"

    # 3. Built-in Fork & Remix directly from the Workbench sticky refine bar
    {:ok, builtin_view, html} = live(conn, ~p"/workspaces/#{ws.id}/skills/builtin/journey-map")
    refute html =~ ~r/\sstyle=/
    assert render(builtin_view) =~ "Fork &amp; Remix →"

    builtin_view
    |> form("#ai-author-form", %{"prompt" => "Add mobile viewport checks"})
    |> render_submit()

    assert_patch(builtin_view, "/workspaces/#{ws.id}/skills/workspace/journey-map-2")
    assert has_element?(builtin_view, "#ai-candidate-diff")
    assert has_element?(builtin_view, "#apply-ai-candidate-btn")
  end

  test "mobile drawer toggle preserves unsaved-draft guard and surfaces missing-secret and usage handoffs",
       %{conn: conn, workspace: ws} do
    {:ok, content} =
      Skills.upsert_declared_secrets(
        "deploy-check",
        Skills.starter_template("deploy-check", "Verify deploy secrets before shipping",
          argument_hint: "<env>"
        ),
        ["DEPLOY_API_KEY"]
      )

    {:ok, _} = Skills.create(ws, :workspace, "deploy-check", content)

    # Catalog surfaces missing-secret callout + Environment/Accounts + #general usage links
    {:ok, cat_view, cat_html} = live(conn, ~p"/workspaces/#{ws.id}/skills")
    assert has_element?(cat_view, "#skills-missing-secrets-callout")
    assert cat_html =~ "/workspaces/#{ws.id}/environment"
    assert cat_html =~ "/accounts"
    assert has_element?(cat_view, "#skills-catalog-general-link")

    # Studio surfaces missing-secret handoff + usage link + clean mobile drawer toggle
    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/skills/workspace/deploy-check")
    refute html =~ ~r/\sstyle=/
    assert has_element?(view, "#skill-missing-secrets-handoff")
    assert has_element?(view, "#skill-try-general-link")
    assert has_element?(view, "#skills-page[data-file-dirty='false']")

    # Open mobile drawer sheet and close it
    view |> element("#mobile-drawer-toggle-btn") |> render_click()
    assert has_element?(view, "#mobile-drawer-toggle-btn[aria-pressed='true']")
    view |> element("#close-drawer-btn") |> render_click()
    refute has_element?(view, "#skill-assistant-drawer")

    # Reopen mobile drawer, dirty the draft, and verify unsaved-draft guard still holds
    view |> element("#skill-tab-edit") |> render_click()

    view
    |> form("#skill-editor-form", %{"content" => content <> "\n- Extra check\n"})
    |> render_change()

    assert has_element?(view, "#skills-page[data-file-dirty='true']")

    view |> element("#mobile-drawer-toggle-btn") |> render_click()
    assert has_element?(view, "#skill-assistant-drawer")

    view |> element("button[phx-click='select_file'][phx-value-rel='SKILL.md']") |> render_click()
    assert render(view) =~ "Save or revert your changes to SKILL.md first."
    assert has_element?(view, "#mobile-drawer-toggle-btn[aria-pressed='false']")
  end

  test "renders canonical Slate Ink workspace sidebar consistently and updates live on thread changes",
       %{conn: conn, workspace: ws, repo_app: repo_app} do
    {:ok, _epic} = Epics.create_epic(ws, %{title: "Skill Catalog", slug: "skill-catalog"})

    {:ok, active_thread} =
      Threads.create_thread(ws, %{
        title: "Refine Prompt",
        slug: "refine-prompt",
        thread_type: "spec",
        status: "waiting_decision",
        repo_path: repo_app
      })

    {:ok, finished_thread} =
      Threads.create_thread(ws, %{
        title: "Shipped Skill",
        slug: "shipped-skill",
        thread_type: "spec",
        status: "merged",
        repo_path: repo_app
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/skills")

    assert has_element?(
             view,
             "nav[aria-label='Workspaces'] a#rail-skills[href='/workspaces/#{ws.id}/skills'][aria-current='page']"
           )

    assert has_element?(
             view,
             "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}/general']"
           )

    assert has_element?(
             view,
             "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}/epics']"
           )

    assert has_element?(
             view,
             "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}/threads/#{active_thread.id}']"
           )

    assert has_element?(
             view,
             "aside[aria-label='Workspace navigation'] details#sidebar-finished-threads a[href='/workspaces/#{ws.id}/threads/#{finished_thread.id}']"
           )

    assert has_element?(
             view,
             "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}?view=changes']"
           )

    refute html =~ "Workspace Tools"

    {:ok, live_thread} =
      Threads.create_thread(ws, %{
        title: "Live Skill Thread",
        slug: "live-skill-thread",
        thread_type: "research",
        repo_path: repo_app
      })

    assert has_element?(
             view,
             "aside[aria-label='Workspace navigation'] a[href='/workspaces/#{ws.id}/threads/#{live_thread.id}']"
           )
  end

  # mix test --only sidebar_destinations test/factory_harness_ui_web/live/skills_live_test.exs
  describe "workspace sidebar destinations" do
    @describetag :sidebar_destinations

    setup %{conn: conn, workspace: ws} do
      {:ok, _thread} = Threads.create_thread(ws, %{title: "Existing conversation"})
      {:ok, skills, _} = live(conn, ~p"/workspaces/#{ws.id}/skills")
      %{skills: skills}
    end

    test "new thread opens a spec form with the workspace repository", %{
      conn: conn,
      skills: skills,
      repo_app: repo
    } do
      {:ok, view, _} =
        skills |> element("#sidebar-new-thread-link") |> render_click() |> follow_redirect(conn)

      assigns = :sys.get_state(view.pid).socket.assigns
      assert assigns.view_mode == :new_thread
      assert %{"thread_type" => "spec", "repo_path" => ^repo} = assigns.new_thread_form
    end

    test "Git Changes opens the workspace browser in changes mode", %{conn: conn, skills: skills} do
      {:ok, view, _} =
        skills |> element("#sidebar-git-changes-link") |> render_click() |> follow_redirect(conn)

      assigns = :sys.get_state(view.pid).socket.assigns
      assert assigns.view_mode == :changes
      assert %{mode: :changes} = assigns.browser_request
    end
  end
end
