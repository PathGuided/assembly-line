defmodule FactoryHarnessUi.Skills.StoreTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{Repo, Skills, Toolbox, WorkspaceSecrets, Workspaces}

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

    {:ok, ws} = Workspaces.create_workspace(%{name: "Skill Lab", repo_paths: [repo_app]})
    %{workspace: ws, repo_app: repo_app, root: root}
  end

  test "creates, reads, updates with CAS, attaches supporting files, and checks secret readiness",
       %{
         workspace: ws
       } do
    content =
      Skills.starter_template("deploy-check", "Verify deployment readiness before shipping",
        secrets: ["DEPLOY_AUDIT_TOKEN", "SENTRY_AUTH_TOKEN"]
      )

    assert {:ok, created} = Skills.create(ws, :workspace, "deploy-check", content)
    assert created.slug == "deploy-check"
    assert created.valid? == true
    assert created.secret_readiness.ready? == false
    assert created.secret_readiness.missing == ["DEPLOY_AUDIT_TOKEN", "SENTRY_AUTH_TOKEN"]

    # Creating again fails with :already_exists
    assert {:error, :already_exists} = Skills.create(ws, :workspace, "deploy-check", content)

    # Configure one secret in WorkspaceSecrets -> readiness reflects partial configuration
    {:ok, _} = WorkspaceSecrets.put(ws, "DEPLOY_AUDIT_TOKEN", "secret-val", scope: "run_env")
    {:ok, refreshed} = Skills.detail(ws, :workspace, "deploy-check")
    assert refreshed.secret_readiness.configured == ["DEPLOY_AUDIT_TOKEN"]
    assert refreshed.secret_readiness.run_env == ["DEPLOY_AUDIT_TOKEN"]
    assert refreshed.secret_readiness.missing == ["SENTRY_AUTH_TOKEN"]

    # CAS mismatch is rejected; valid CAS succeeds
    updated_content = content <> "\n## Extra check\nVerify health endpoint.\n"

    assert {:error, :conflict} =
             Skills.save_skill(ws, :workspace, "deploy-check", updated_content, "wrong-sha")

    assert {:ok, saved} =
             Skills.save_skill(ws, :workspace, "deploy-check", updated_content, created.sha256)

    assert saved.sha256 != created.sha256

    # Supporting file upload + confined read + CAS delete
    assert {:error, :invalid_path} =
             Skills.put_file(ws, :workspace, "deploy-check", "../escape.txt", "nope")

    assert {:error, :invalid_path} =
             Skills.put_file(ws, :workspace, "deploy-check", "templates/SKILL.md", "nope")

    assert {:error, :invalid_path} =
             Skills.put_file(ws, :workspace, "deploy-check", "random/file.txt", "nope")

    assert {:ok, with_file} =
             Skills.put_file(
               ws,
               :workspace,
               "deploy-check",
               "templates/checklist.md",
               "# Checklist\n- Health OK\n"
             )

    assert with_file.files_count == 2

    assert {:ok, %{content: "# Checklist\n- Health OK\n", sha256: file_sha}} =
             Skills.read_file(ws, :workspace, "deploy-check", "templates/checklist.md")

    assert {:error, :conflict} =
             Skills.delete_file(ws, :workspace, "deploy-check", "templates/checklist.md", "bad")

    assert {:ok, after_del} =
             Skills.delete_file(
               ws,
               :workspace,
               "deploy-check",
               "templates/checklist.md",
               file_sha
             )

    assert after_del.files_count == 1
  end

  test "promotes workspace skill to repo, forks built-in skills, and integrates with Toolbox", %{
    workspace: ws,
    repo_app: repo_app
  } do
    content =
      Skills.starter_template("smoke-check", "Run smoke checks after deploy",
        argument_hint: "<env>",
        secrets: ["SMOKE_API_KEY"]
      )

    {:ok, _} = Skills.create(ws, :workspace, "smoke-check", content)

    {:ok, _} =
      Skills.put_file(
        ws,
        :workspace,
        "smoke-check",
        "references/urls.md",
        "https://example.com\n"
      )

    # Toolbox discovers workspace skill with parsed description + missing secret warning
    found = Toolbox.find("smoke-check", ws)
    assert found != nil
    assert found.description =~ "Run smoke checks after deploy"
    assert found.description =~ "missing secrets: SMOKE_API_KEY"

    # Promote to repo .agents/skills/smoke-check/
    assert {:ok, promoted} = Skills.promote_to_repo(ws, "smoke-check", "app")
    assert promoted.scope == {:repo, "app"}
    assert File.regular?(Path.join([repo_app, ".agents", "skills", "smoke-check", "SKILL.md"]))

    assert File.regular?(
             Path.join([repo_app, ".agents", "skills", "smoke-check", "references", "urls.md"])
           )

    assert {:error, :already_exists} = Skills.promote_to_repo(ws, "smoke-check", "app")

    # Fork a built-in skill from priv/skills/
    builtins = Skills.list(ws, scope: :builtin)
    assert builtins != []
    first_builtin = hd(builtins)

    assert {:ok, forked} = Skills.fork_builtin(ws, first_builtin.slug, "custom-fork")
    assert forked.scope == :workspace
    assert forked.valid? == true
    assert forked.slug == "custom-fork"
  end

  test "refuses symlinks and read-only linked workspaces", %{workspace: ws, root: root} do
    content = Skills.starter_template("safe-skill", "Verify symlink safety")
    {:ok, created} = Skills.create(ws, :workspace, "safe-skill", content)

    # Plant a symlink inside templates/ pointing outside the bundle
    outside = Path.join(root, "secret.txt")
    File.write!(outside, "top-secret")
    bundle_dir = Path.dirname(created.source_path)
    File.mkdir_p!(Path.join(bundle_dir, "templates"))
    File.ln_s!(outside, Path.join(bundle_dir, "templates/leak.txt"))

    assert {:error, :forbidden} = Skills.detail(ws, :workspace, "safe-skill")

    assert {:error, :forbidden} =
             Skills.read_file(ws, :workspace, "safe-skill", "templates/leak.txt")

    readonly_ws =
      ws
      |> Ecto.Changeset.change(
        sync_mode: "linked",
        cloud_workspace_id: "cw_1",
        cloud_user_id: "other_user",
        cloud_role: "viewer"
      )
      |> Repo.update!()

    assert {:error, :read_only} = Skills.create(readonly_ws, :workspace, "blocked", content)
    assert {:error, :read_only} = Skills.fork_builtin(readonly_ws, "journey-map", "fork-ro")
  end

  # mix test test/factory_harness_ui/skills/store_test.exs --only skill_remix
  @tag :skill_remix
  test "a supporting file that cannot be copied leaves no workspace fork", %{workspace: ws} do
    original = Skills.starter_template("demo", "Original")
    {:ok, source} = Skills.create(ws, {:repo, "app"}, "demo", original)
    File.write!(Path.join(Path.dirname(source.source_path), "README.md"), "Extra file")
    assert {:error, :invalid_path} = Skills.fork_skill(ws, {:repo, "app"}, "demo", "copy")

    assert {:ok, _} =
             Skills.create(ws, :workspace, "copy", Skills.starter_template("copy", "Retry"))
  end

  # mix test test/factory_harness_ui/skills/store_test.exs --only skill_save_cap
  @tag :skill_save_cap
  test "over-limit saves and forks leave the original intact and no partial copy", %{
    workspace: ws
  } do
    content = Skills.starter_template("full", "Full bundle")
    {:ok, skill} = Skills.create(ws, :workspace, "full", content)
    dir = Path.join(Path.dirname(skill.source_path), "references")
    File.mkdir!(dir)
    chunk = :binary.copy("x", 2_097_152)
    for i <- 1..3, do: File.write!(Path.join(dir, "part-#{i}"), chunk)

    File.write!(
      Path.join(dir, "last"),
      binary_part(chunk, 0, byte_size(chunk) - byte_size(content))
    )

    assert {:error, :bundle_too_large} =
             Skills.save_skill(ws, :workspace, "full", content <> "x", skill.sha256)

    revision = String.replace(content, "name: full", "name: copy") <> "x"

    assert {:error, :bundle_too_large} =
             Skills.fork_skill(ws, :workspace, "full", "copy",
               content: revision,
               expected_sha256: skill.sha256
             )

    refute File.exists?(Path.expand("../../copy", skill.source_path))
    assert File.read!(skill.source_path) == content
    assert {:ok, %{content: ^content}} = Skills.detail(ws, :workspace, "full")
  end

  # mix test test/factory_harness_ui/skills/store_test.exs --only skill_promotion_conflict
  @tag :skill_promotion_conflict
  test "failed promotion preserves the repository document and earlier support files", %{
    workspace: ws
  } do
    original = Skills.starter_template("demo", "Repo version")
    repo = {:repo, "app"}
    {:ok, skill} = Skills.create(ws, repo, "demo", original)
    {:ok, _} = Skills.put_file(ws, repo, "demo", "references/a", "original")
    File.write!(Path.join(Path.dirname(skill.source_path), "templates"), "occupied")

    {:ok, _} =
      Skills.create(ws, :workspace, "demo", Skills.starter_template("demo", "New version"))

    {:ok, _} = Skills.put_file(ws, :workspace, "demo", "references/a", "new")
    {:ok, _} = Skills.put_file(ws, :workspace, "demo", "templates/a", "new")

    assert {:error, :forbidden} = Skills.promote_to_repo(ws, "demo", "app", overwrite: true)
    assert File.read!(skill.source_path) == original
    assert {:ok, %{content: "original"}} = Skills.read_file(ws, repo, "demo", "references/a")
  end

  # mix test test/factory_harness_ui/skills/store_test.exs --only skill_promotion_limit
  @tag :skill_promotion_limit
  test "promotion counts retained repo files and permits replacing files at the limit", %{
    workspace: ws
  } do
    original = Skills.starter_template("demo", "Repo version")
    {:ok, skill} = Skills.create(ws, {:repo, "app"}, "demo", original)
    dir = Path.join(Path.dirname(skill.source_path), "references")
    File.mkdir!(dir)
    for i <- 1..127, do: File.write!(Path.join(dir, "file-#{i}"), "keep")

    updated = Skills.starter_template("demo", "Workspace version")
    {:ok, _} = Skills.create(ws, :workspace, "demo", updated)
    {:ok, _} = Skills.put_file(ws, :workspace, "demo", "references/file-128", "new")
    assert {:error, :too_many_files} = Skills.promote_to_repo(ws, "demo", "app", overwrite: true)
    assert File.read!(skill.source_path) == original
    refute File.exists?(Path.join(dir, "file-128"))

    File.rename!(Path.join(dir, "file-127"), Path.join(dir, "file-128"))

    assert {:ok, %{files_count: 128, content: ^updated}} =
             Skills.promote_to_repo(ws, "demo", "app", overwrite: true)

    assert File.read!(Path.join(dir, "file-1")) == "keep"
    assert File.read!(Path.join(dir, "file-128")) == "new"
  end

  # mix test test/factory_harness_ui/skills/store_test.exs --only skill_support_path
  @tag :skill_support_path
  test "reserved names cannot hide nested support files", %{workspace: ws} do
    {:ok, _} = Skills.create(ws, :workspace, "demo", Skills.starter_template("demo", "Demo"))

    assert {:error, :invalid_path} =
             Skills.put_file(ws, :workspace, "demo", "references/skill.json/guide.md", "notes")
  end

  # mix test test/factory_harness_ui/skills/store_test.exs --only skill_script_mode
  @tag :skill_script_mode
  test "editing a script preserves its executable and private permissions", %{workspace: ws} do
    repo = {:repo, "app"}
    {:ok, skill} = Skills.create(ws, repo, "demo", Skills.starter_template("demo", "Demo"))
    {:ok, _} = Skills.put_file(ws, repo, "demo", "scripts/run.sh", "exit 1")
    script = Path.join(Path.dirname(skill.source_path), "scripts/run.sh")
    File.chmod!(script, 0o700)
    {:ok, file} = Skills.read_file(ws, repo, "demo", "scripts/run.sh")

    assert {:ok, _} =
             Skills.put_file(ws, repo, "demo", "scripts/run.sh", "exit 0",
               expected_sha256: file.sha256
             )

    assert Bitwise.band(File.stat!(script).mode, 0o777) == 0o700
  end
end
