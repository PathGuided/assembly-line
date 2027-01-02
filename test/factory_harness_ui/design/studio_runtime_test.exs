defmodule FactoryHarnessUi.Design.StudioRuntimeTest do
  # mix test test/factory_harness_ui/design/studio_runtime_test.exs --only studio_runtime
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{DesignArtifacts, DesignSystems, Epics, Threads, Workspaces}
  alias FactoryHarnessUi.Design.{CanvasLayout, Revisions, Variants}
  alias FactoryHarnessUi.Runtime.PlannerRunner

  @moduletag :studio_runtime
  @moduletag :tmp_dir
  @rel "screens/one.html"
  @original "<p>Initial</p>\n"

  setup %{tmp_dir: root} do
    repo = Path.join(root, "repo")
    File.mkdir_p!(repo)
    state = Application.fetch_env!(:factory_harness_ui, :state_dir)

    on_exit(fn ->
      Application.put_env(:factory_harness_ui, :state_dir, state)
      File.rm_rf!(root)
    end)

    Application.put_env(:factory_harness_ui, :state_dir, root)

    {:ok, workspace} = Workspaces.create_workspace(%{name: "Studio", repo_paths: [repo]})
    {:ok, path} = DesignArtifacts.scaffold_package(workspace, %{title: "Studio"})
    file = Path.join(path, @rel)
    File.write!(file, @original)

    {:ok, thread} =
      Threads.create_thread(workspace, %{thread_type: "design", design_package_path: path})

    %{ws: workspace.id, workspace: workspace, path: path, screen_file: file, thread: thread}
  end

  test "linked design systems stay read-only and appear once in design and spec prompts", %{
    thread: thread,
    workspace: ws
  } do
    {:ok, system} = DesignSystems.create_package(ws, "Library", "Design language")
    File.write!(Path.join(system.package_path, "DESIGN.md"), "Use semantic colors")

    File.write!(
      Path.join(system.package_path, "theme.css"),
      "@theme { --color-accent: #7486af; }"
    )

    File.write!(Path.join(system.package_path, "screens/forms.html"), "<p>Field</p>")
    {:ok, _} = DesignSystems.assign_system(ws, thread.repo_path, system.id)

    system_thread = %{thread | design_package_path: system.package_path}

    for planner <- ["claude", "codex", "agy"] do
      args = PlannerRunner.cli_args(planner, thread, "Generate")
      refute system.package_path in args
      assert thread.design_package_path in args
      refute thread.repo_path in args

      assert system.package_path in PlannerRunner.cli_args(planner, system_thread, "Generate")
    end

    {:ok, spec} = Threads.spawn_spec_from_thread(thread, %{})
    assert spec.design_system_id == system.id

    for t <- [thread, spec] do
      prompt = PlannerRunner.build_prompt(t, "Design the form")
      assert length(String.split(prompt, "## Active Design System")) == 2
      assert prompt =~ "Use semantic colors"
      assert prompt =~ "screens/forms.html"
      assert prompt =~ "--color-accent"
    end
  end

  test "agent changes become revisions, restoration is reversible, and old versions expire",
       %{ws: ws, path: path, thread: thread, screen_file: file} do
    key = :design_revision_retention
    prior = Application.get_env(:factory_harness_ui, key)
    Application.put_env(:factory_harness_ui, key, 3)

    on_exit(fn ->
      if prior,
        do: Application.put_env(:factory_harness_ui, key, prior),
        else: Application.delete_env(:factory_harness_ui, key)
    end)

    agent = fn ctx ->
      if ctx.cd == thread.repo_path, do: raise("planner started in writable repository")
      File.write!(file, "<p>Edited</p>")
      File.write!(Path.join(path, "screens/two.html"), "<p>Second screen</p>")
      {:ok, "Done"}
    end

    {:ok, pid} = PlannerRunner.run(thread, "Update copy", planner_cmd_fun: agent)
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 2000
    assert [] == Revisions.observe(ws, path)
    progress = Enum.find(Threads.list_messages(thread.id), &(&1.kind == "progress"))
    assert progress.metadata["state"] == "completed"

    assert Enum.sort(Enum.map(progress.metadata["outputs"], & &1["screen_rel"])) ==
             [@rel, "screens/two.html"]

    assert [second, first] = Revisions.list(ws, path, @rel)
    assert second.source == "agent"
    assert {second.added_lines, second.removed_lines} == {1, 1}
    assert Revisions.diff(second) =~ "-<p>Initial</p>\n+<p>Edited</p>"
    assert Enum.any?(Threads.list_messages(thread.id), &(&1.body =~ "?revision=#{second.id}"))
    assert {:ok, %{version: 3}} = Revisions.restore_revision(ws, path, first.id, second.sha256)
    assert File.read!(file) == @original
    assert {:ok, %{version: 4, source: "undo"}} = Revisions.undo_last_write(ws, path, @rel)
    assert File.read!(file) == "<p>Edited</p>"
    assert is_nil(Revisions.get(ws, first.id))
    assert is_nil(Revisions.get(ws + 1, second.id))
  end

  test "stale batches and undos preserve every external edit", %{
    ws: ws,
    path: path,
    screen_file: file
  } do
    other = Path.join(path, "screens/two.html")
    File.write!(other, @original)

    writes =
      for rel <- [@rel, "screens/two.html"] do
        %{screen_rel: rel, expected_sha256: Revisions.digest(@original), html: "<div>New</div>"}
      end

    File.write!(other, "External")
    assert {:error, :conflict} = Revisions.commit_batch(ws, path, writes, "visual_edit")
    assert File.read!(file) == @original
    assert [] == Revisions.list(ws, path, @rel)
    File.write!(other, @original)
    assert {:ok, revisions} = Revisions.commit_batch(ws, path, writes, "visual_edit")
    File.write!(other, "External")
    assert {:error, :conflict} = Revisions.undo_batch(ws, path, revisions)
    assert File.read!(other) == "External"
    assert File.read!(file) == "<div>New</div>"
    File.write!(other, "<div>New</div>")
    assert {:ok, [_, _]} = Revisions.undo_batch(ws, path, revisions)
    assert File.read!(file) == @original
    assert File.read!(other) == @original
  end

  test "write limits and symlink confinement apply before a first snapshot",
       %{ws: ws, path: path, screen_file: file, tmp_dir: root} do
    opts = [expected_sha256: Revisions.digest(@original)]

    assert {:error, :too_large} =
             Revisions.commit_screen_write(ws, path, @rel, String.duplicate("x", 524_289), opts)

    outside = Path.join(root, "outside.html")
    File.rename!(file, outside)
    File.ln_s!(outside, file)
    assert {:error, :forbidden} = Revisions.commit_screen_write(ws, path, @rel, "changed", opts)
    assert File.read!(outside) == @original
    assert [] == Revisions.list(ws, path, @rel)
  end

  test "canvas order ignores missing screens and checks its digest on reset", %{path: path} do
    [one, two, three] = screens = for id <- ~w(one two three), do: %{id: id}
    assert {:ok, digest} = CanvasLayout.save(path, ~w(three three missing one), nil)
    assert {[^three, ^one, ^two], ^digest} = CanvasLayout.load(path, screens)
    assert {:error, :conflict} = CanvasLayout.save(path, [], nil)
    assert {:ok, nil} = CanvasLayout.save(path, [], digest)
    assert {^screens, nil} = CanvasLayout.load(path, screens)
  end

  test "three concurrent candidates are isolated through failure, discard, stale promotion and undo",
       %{thread: thread, ws: ws, path: path, screen_file: file} do
    owner = self()

    runner = fn %{slot: slot, mode: :variant, args: args} ->
      send(owner, {:ready, self(), slot, args})

      receive do
        :release when slot == "B" -> raise "failed slot"
        :release -> {:ok, "<p>#{slot}</p>"}
      after
        3000 -> {:error, :timeout}
      end
    end

    assert {:ok, _} = Variants.start(thread, @rel, count: 3, planner_cmd_fun: runner)

    pids =
      for _ <- 1..3 do
        assert_receive {:ready, pid, _, args}, 2000
        refute "--add-dir" in args
        pid
      end

    observer =
      Task.async(fn ->
        Threads.subscribe_thread(thread.id)
        send(owner, :subscribed)
        assert_receive {:design_variant_updated, id}, 2000
        id
      end)

    assert_receive :subscribed, 2000
    Enum.each(pids, &send(&1, :release))
    assert Task.await(observer) == thread.id
    for _ <- 1..3, do: assert_receive({:design_variant_updated, _}, 2000)
    assert File.read!(file) == @original
    assert [a, %{status: "failed"}, c] = Variants.list(thread, @rel)
    assert a.status == "ready"
    assert is_nil(Variants.get(ws + 1, a.id))
    assert {:ok, %{status: "discarded"}} = Variants.discard(thread, c.id)
    assert {:error, :not_ready} = Variants.promote(thread, c.id)
    File.write!(file, "External")
    assert {:error, :conflict} = Variants.promote(thread, a.id)
    assert File.read!(file) == "External"
    File.write!(file, @original)
    assert {:ok, %{source: "variant_promote"}} = Variants.promote(thread, a.id)
    assert File.read!(file) == "<p>A</p>"
    assert {:ok, _} = Revisions.undo_last_write(ws, path, @rel)
    assert File.read!(file) == @original
  end

  test "a missing selection never produces a partial handoff", %{thread: thread, path: path} do
    missing = "screens/missing.html"

    for ids <- [["design:" <> missing], ["design:" <> @rel, "design:" <> missing]] do
      assert {:error, changeset} =
               Threads.spawn_spec_from_thread(thread, %{selected_artifacts: ids})

      assert changeset.errors[:selected_artifacts]
    end

    assert Threads.list_spawned_threads(thread.id) == []

    assert {:error, :stale_selection} =
             FactoryHarnessUi.Design.Handoff.save_contract(thread, path,
               selected: [@rel, missing]
             )

    refute File.exists?(Path.join(path, "handoff-contract.json"))
    assert {:ok, spec} = Threads.spawn_spec_from_thread(thread, %{selected_artifacts: []})
    refute File.exists?(Path.join(spec.spec_dir, "handoff-contract.json"))
  end

  test "epic specs receive contracts only for their selected screens", %{
    thread: thread,
    path: path
  } do
    File.write!(Path.join(path, "screens/two.html"), "<p>Private</p>")
    attrs = %{specs: [%{title: "One", selected_artifacts: ["design:" <> @rel]}]}
    assert {:ok, %{specs: [spec]}} = Epics.spawn_epic_and_specs_from_thread(thread, attrs)
    json = File.read!(Path.join(spec.spec_dir, "handoff-contract.json"))
    assert %{"schema_version" => 1, "screens" => [%{"html_rel" => @rel}]} = Jason.decode!(json)
    refute json =~ "two.html"
    assert Threads.handoff_brief(spec) =~ "handoff-contract.json"
  end
end
