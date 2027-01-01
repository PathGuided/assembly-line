defmodule FactoryHarnessUi.Journeys.MaintenanceAndParityTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{Journeys, Repo, Workspaces}
  alias FactoryHarnessUi.Journeys.{Maintenance, Parity, SurfacePolish}

  @moduletag :tmp_dir

  # Minimal valid 1x1 PNG bytes
  @png_bytes <<137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 1, 0, 0, 0,
               1, 8, 6, 0, 0, 0, 31, 21, 196, 137, 0, 0, 0, 13, 73, 68, 65, 84, 120, 156, 99, 248,
               15, 4, 0, 9, 251, 3, 253, 167, 154, 129, 104, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66,
               96, 130>>

  setup %{tmp_dir: root} do
    repo_app = Path.join(root, "app")
    File.mkdir_p!(repo_app)

    previous = Application.fetch_env!(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, Path.join(root, "state"))
    on_exit(fn -> Application.put_env(:factory_harness_ui, :state_dir, previous) end)

    # Initialize a real local Git repo with an initial commit
    git!(repo_app, ["init", "-q", "-b", "main"])
    git!(repo_app, ["config", "user.email", "test@example.com"])
    git!(repo_app, ["config", "user.name", "Test User"])
    File.mkdir_p!(Path.join(repo_app, "lib/web"))
    File.write!(Path.join(repo_app, "lib/web/login_live.ex"), "defmodule LoginLive do end\n")
    git!(repo_app, ["add", "."])
    git!(repo_app, ["commit", "-q", "-m", "initial commit"])
    sha1 = git!(repo_app, ["rev-parse", "HEAD"]) |> String.trim()

    {:ok, ws} = Workspaces.create_workspace(%{name: "Living Graph", repo_paths: [repo_app]})

    {:ok, %{digest: d1}} =
      Journeys.upsert_surface(ws, %{
        "screen_id" => "SCRN-001",
        "slug" => "login",
        "name" => "Sign In",
        "repository" => "app",
        "route_pattern" => "/login",
        "implementation_status" => "live",
        "source_files" => ["lib/web/login_live.ex"],
        "polish" => %{"state" => "polished"}
      })

    {:ok, _} =
      Journeys.upsert_journey(ws, %{
        "journey_id" => "JRNY-001",
        "slug" => "signin",
        "title" => "Sign In Flow",
        "status" => "live",
        "steps" => [%{"order" => 1, "id" => "s1", "screen_id" => "SCRN-001"}]
      })

    %{workspace: ws, repo_app: repo_app, root: root, sha1: sha1, login_digest: d1}
  end

  test "SurfacePolish verifies expectations and classifies published, absent, and contradicted polish",
       %{workspace: ws, sha1: sha1, login_digest: d1} do
    assert :ok =
             SurfacePolish.expectations(ws, [%{surface_id: "SCRN-001", expected_digest: d1}])

    assert {:error, :stale} =
             SurfacePolish.expectations(ws, [
               %{surface_id: "SCRN-001", expected_digest: String.duplicate("0", 64)}
             ])

    assert {:error, :invalid_record} =
             SurfacePolish.verify(ws, "bad", ["SCRN-001"], "not-a-sha")

    # Pre-merge unpolished surface -> :absent
    {:ok, %{doc: doc, digest: d_now}} = Journeys.get_surface(ws.id, "SCRN-001")

    {:ok, _} =
      Journeys.upsert_surface(
        ws.id,
        Map.put(doc, "polish", %{"state" => "needs_polish"}),
        expected_sha256: d_now
      )

    assert {:error, :absent} = SurfacePolish.verify(ws, "ref-0001", ["SCRN-001"], sha1)

    # Published polish for sha1 + ref-0001 -> {:ok, paths}
    {:ok, %{doc: doc2, digest: d2}} = Journeys.get_surface(ws.id, "SCRN-001")

    {:ok, _} =
      Journeys.upsert_surface(
        ws.id,
        Map.put(doc2, "polish", %{
          "state" => "polished",
          "last_polished_commit" => sha1,
          "last_refinement_id" => "ref-0001",
          "dirty_since" => nil
        }),
        expected_sha256: d2
      )

    assert {:ok, ["surfaces/index.json", "surfaces/login/surface.json"]} =
             SurfacePolish.verify(ws, "ref-0001", ["SCRN-001"], sha1)

    # Wrong refinement or newer dirtying -> :stale (contradicted)
    assert {:error, :stale} = SurfacePolish.verify(ws, "ref-9999", ["SCRN-001"], sha1)
  end

  test "Maintenance detects post-merge Git drift, flags touched surfaces, and respects SurfacePolish verification",
       %{workspace: ws, repo_app: repo_app} do
    # Seed baseline commit state
    {:ok, baseline} = Maintenance.check_workspace(ws)
    assert baseline.checked_repos == 1

    # Reset polish to polished before simulating a new commit touching login_live.ex
    {:ok, %{doc: doc, digest: d}} = Journeys.get_surface(ws.id, "SCRN-001")

    {:ok, _} =
      Journeys.upsert_surface(ws.id, Map.put(doc, "polish", %{"state" => "polished"}),
        expected_sha256: d
      )

    File.write!(Path.join(repo_app, "lib/web/login_live.ex"), "defmodule LoginLive do :v2 end\n")
    git!(repo_app, ["add", "."])
    git!(repo_app, ["commit", "-q", "-m", "update login view"])
    sha2 = git!(repo_app, ["rev-parse", "HEAD"]) |> String.trim()

    {:ok, report} = Maintenance.check_workspace(ws)
    assert report.flagged_surfaces == ["SCRN-001"]
    assert report.affected_journeys == ["JRNY-001"]

    {:ok, %{record: updated, doc: updated_doc}} = Journeys.get_surface(ws.id, "SCRN-001")
    assert updated.polish_state == "needs_polish"
    assert "merge:#{sha2}" in get_in(updated_doc, ["polish", "dirty_by"])

    # Idempotent when no new commits arrived
    {:ok, repeat} = Maintenance.check_workspace(ws)
    assert repeat.flagged_surfaces == []

    # Consent review & enable/stop lifecycle
    {:ok, review} = Maintenance.review(ws)
    assert {:error, :scope_changed} = Maintenance.change(ws, {:enable, "bad-digest"})
    assert :ok = Maintenance.change(ws, {:enable, review.consent})
    assert Maintenance.status(ws).enabled == true
    assert :ok = Maintenance.change(ws, :stop)
    assert Maintenance.status(ws).enabled == false
  end

  test "Maintenance.attach_verification_capture and Parity vision triage update live capture and triage notes",
       %{workspace: ws, root: root} do
    # Write a fake verification PNG + design capture PNG
    live_src = Path.join(root, "verify-login.png")
    File.write!(live_src, @png_bytes)

    assert {:ok, %{capture_path: capture}} =
             Maintenance.attach_verification_capture(ws, "SCRN-001", live_src)

    assert String.starts_with?(capture, "captures/login-live-")
    # Without design capture, Parity reports :missing_captures
    assert {:error, :missing_captures} = Parity.analyze_surface(ws, "SCRN-001")

    # Add a confined design capture under product_graph/captures/
    {:ok, pg_root} = Journeys.root_dir(ws.id)
    File.write!(Path.join(pg_root, "captures/login-design.png"), @png_bytes)
    {:ok, %{doc: doc, digest: d}} = Journeys.get_surface(ws.id, "SCRN-001")

    {:ok, _} =
      Journeys.upsert_surface(
        ws.id,
        doc
        |> Map.put("design_capture", "captures/login-design.png")
        |> Map.put("ai_triage_count", 5),
        expected_sha256: d
      )

    stub_vision = fn _ws, _sys, question, opts ->
      assert question =~ "SCRN-001"
      assert length(opts[:images]) == 2

      {:ok,
       %{
         model: "stub/vision-1",
         content: """
         - Primary Sign In CTA is missing the right arrow icon shown in the design baseline.
         - Helper text below email input has lower contrast than the mockup.
         """
       }}
    end

    assert {:ok, %{surface: surface, notes: notes, model: "stub/vision-1"}} =
             Parity.analyze_surface(ws, "SCRN-001", complete_fn: stub_vision)

    assert length(notes) == 2
    assert surface.ai_triage_count == 2
    assert surface.polish_state == "needs_polish"

    invalid = fn _, _, _, _ -> {:ok, %{model: "stub/vision-1", content: ""}} end

    assert {:error, :invalid_response} =
             Parity.analyze_surface(ws, "SCRN-001", complete_fn: invalid)

    assert {:ok, %{record: %{ai_triage_count: 2}}} = Journeys.get_surface(ws, "SCRN-001")

    assert {:ok, %{capture_path: next}} =
             Maintenance.attach_verification_capture(ws, "SCRN-001", live_src, viewport: "1440")

    assert next != capture
    assert File.read!(Path.join(pg_root, capture)) == @png_bytes
    assert {:ok, _, :live} = Journeys.resolve_capture(ws, "SCRN-001", kind: :live, width: "1440")

    # Clean parity run clears notes
    clean_vision = fn _ws, _sys, _q, _opts ->
      {:ok, %{model: "stub/vision-1", content: "- No visual parity issues observed."}}
    end

    assert {:ok, %{surface: clean_surface, notes: []}} =
             Parity.analyze_surface(ws, "SCRN-001", complete_fn: clean_vision)

    assert clean_surface.ai_triage_count == 0

    change_capture = fn _, _, _, _ ->
      File.write!(Path.join(pg_root, next), @png_bytes <> "new")
      {:ok, %{model: "stub/vision-1", content: "- Changed"}}
    end

    assert {:error, :stale} = Parity.analyze_surface(ws, "SCRN-001", complete_fn: change_capture)
    File.rm!(Path.join(pg_root, "surfaces/login/surface.json"))
    assert {:error, :stale} = Maintenance.attach_verification_capture(ws, "SCRN-001", live_src)
    assert {:error, :stale} = Parity.analyze_surface(ws, "SCRN-001", complete_fn: stub_vision)
  end

  test "read-only linked workspaces fail closed on all mutating Product Graph operations", %{
    workspace: ws,
    root: root
  } do
    readonly_ws =
      ws
      |> Ecto.Changeset.change(
        sync_mode: "linked",
        cloud_workspace_id: "cw_1",
        cloud_user_id: "user_other",
        cloud_role: "viewer"
      )
      |> Repo.update!()

    assert {:error, :read_only} =
             Journeys.upsert_surface(readonly_ws, %{
               "screen_id" => "SCRN-099",
               "slug" => "blocked",
               "name" => "Blocked"
             })

    assert {:error, :read_only} = Journeys.prepare_discovery(ws)
    assert {:error, :read_only} = Maintenance.check_workspace(ws)
    assert {:error, :read_only} = Parity.analyze_surface(ws, "SCRN-001")
    assert {:error, :read_only} = Journeys.prepare_discovery(readonly_ws)
    assert {:error, :read_only} = Maintenance.check_workspace(readonly_ws)
    assert {:error, :read_only} = Parity.analyze_surface(readonly_ws, "SCRN-001")

    live_src = Path.join(root, "ro.png")
    File.write!(live_src, @png_bytes)

    assert {:error, :read_only} =
             Maintenance.attach_verification_capture(readonly_ws, "SCRN-001", live_src)
  end

  test "root commits are checked and work on a feature branch is not published drift", %{
    workspace: ws,
    repo_app: repo,
    sha1: sha
  } do
    assert {:ok, %{flagged_surfaces: ["SCRN-001"]}} = Maintenance.check_workspace(ws)
    git!(repo, ["checkout", "-qb", "draft"])
    File.write!(Path.join(repo, "lib/web/login_live.ex"), "draft")
    git!(repo, ["commit", "-qam", "Change draft login"])
    assert {:ok, %{flagged_surfaces: []}} = Maintenance.check_workspace(ws)
    assert Maintenance.status(ws).last_commits == %{"app" => sha}
  end

  test "partial checks leave omitted repositories for the next full scan", %{
    workspace: ws,
    root: root,
    sha1: sha
  } do
    other = Path.join(root, "other")
    File.mkdir_p!(other)
    ws = ws |> Ecto.Changeset.change(repo_paths: ws.repo_paths ++ [other]) |> Repo.update!()

    assert {:ok, %{checked_repos: 1}} =
             Maintenance.check_workspace(ws, changed_files: %{"other" => []}, commit_sha: sha)

    assert Maintenance.status(ws).last_commits == %{"other" => sha}

    assert {:ok, %{flagged_surfaces: ["SCRN-001"]}} =
             Maintenance.check_workspace(ws,
               changed_files: %{"app" => ["lib/web/login_live.ex"]},
               commit_sha: sha
             )

    assert Maintenance.status(ws).last_commits == %{"other" => sha, "app" => sha}
  end

  test "the first scan includes a merge relative to its first parent", %{
    workspace: ws,
    repo_app: repo
  } do
    git!(repo, ["checkout", "-qb", "change"])
    File.write!(Path.join(repo, "lib/web/login_live.ex"), "change")
    git!(repo, ["commit", "-qam", "Update login"])
    git!(repo, ["checkout", "-q", "main"])
    git!(repo, ["merge", "-q", "--no-ff", "change", "-m", "Merge login changes"])
    assert {:ok, %{flagged_surfaces: ["SCRN-001"]}} = Maintenance.check_workspace(ws)
  end

  test "an unreadable owner cannot consume the pending diff", %{workspace: ws} do
    {:ok, root} = Journeys.root_dir(ws)
    path = Path.join(root, "surfaces/login/surface.json")
    bytes = File.read!(path)
    File.rm!(path)
    assert {:error, _} = Maintenance.check_workspace(ws)
    assert Maintenance.status(ws).last_commits == %{}
    File.write!(path, bytes)
    assert {:ok, %{flagged_surfaces: ["SCRN-001"]}} = Maintenance.check_workspace(ws)
  end

  test "a failed repository check leaves the previous cursor in place", %{
    workspace: ws,
    repo_app: repo
  } do
    assert {:ok, _} = Maintenance.check_workspace(ws)
    before = Maintenance.status(ws).last_commits
    File.rename!(repo, repo <> "-away")
    assert {:error, _} = Maintenance.check_workspace(ws)
    assert Maintenance.status(ws).last_commits == before
  end

  test "a same-name replacement needs fresh approval even from an old tab", %{
    workspace: ws,
    root: root
  } do
    {:ok, old} = Maintenance.review(ws)
    other = Path.join(root, "other/app")
    File.mkdir_p!(other)
    updated = ws |> Ecto.Changeset.change(repo_paths: [other]) |> Repo.update!()
    {:ok, current} = Maintenance.review(updated)
    refute current.consent == old.consent
    assert {:error, :scope_changed} = Maintenance.change(ws, {:enable, old.consent})
  end

  defp git!(dir, args) do
    case System.cmd("git", ["-C", dir | args], stderr_to_stdout: true) do
      {out, 0} -> out
      {out, code} -> flunk("git #{Enum.join(args, " ")} failed (#{code}): #{out}")
    end
  end
end
