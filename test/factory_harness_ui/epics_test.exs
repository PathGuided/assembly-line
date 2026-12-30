defmodule FactoryHarnessUi.EpicsTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{Epics, Repo, SpecFiles, Threads, Workspaces}
  alias FactoryHarnessUi.Epics.Epic
  alias FactoryHarnessUi.Threads.{Run, Thread, Verification}

  setup do
    tmp_root =
      Path.join(System.tmp_dir!(), "fh_ui_epics_test_#{System.unique_integer([:positive])}")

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
      Workspaces.create_workspace(%{name: "Epics WS", repo_paths: [repo_dir]})

    %{tmp_root: tmp_root, state_dir: state_dir, repo_dir: repo_dir, workspace: workspace}
  end

  describe "Epic CRUD, unique slugs, and thread attachment" do
    test "creates, updates, deletes epics with workspace-unique slugs and nilifies thread epic_id on delete",
         %{workspace: workspace, repo_dir: repo_dir} do
      assert {:ok, %Epic{} = epic1} =
               Epics.create_epic(workspace, %{
                 title: "Session Reliability",
                 goal: "Harden auth session lifecycle across devices."
               })

      assert epic1.slug == "session-reliability"
      assert epic1.goal == "Harden auth session lifecycle across devices."
      assert Epics.get_epic_by_slug(workspace.id, "session-reliability").id == epic1.id

      # Same title in same workspace auto-deduplicates slug
      assert {:ok, epic2} = Epics.create_epic(workspace, %{title: "Session Reliability"})
      assert epic2.slug == "session-reliability-2"

      # Same slug allowed in a different workspace
      {:ok, other_ws} = Workspaces.create_workspace(%{name: "Other WS", repo_paths: [repo_dir]})
      assert {:ok, other_epic} = Epics.create_epic(other_ws, %{title: "Session Reliability"})
      assert other_epic.slug == "session-reliability"

      {:ok, thread} =
        Threads.create_thread(workspace, %{title: "Token refresh", repo_path: repo_dir})

      assert [%{id: tid}] = Epics.list_unassigned_threads(workspace.id)
      assert tid == thread.id

      # Rejects cross-workspace attachment
      assert {:error, :workspace_mismatch} = Epics.set_thread_epic(thread, other_epic)

      Threads.subscribe_thread(thread.id)
      Workspaces.subscribe(workspace.id)

      assert {:ok, attached} = Epics.attach_thread_to_epic(epic1, thread)
      assert attached.epic_id == epic1.id
      assert Epics.list_unassigned_threads(workspace.id) == []

      thread_id = thread.id
      ws_id = workspace.id
      assert_received {:thread_updated, ^thread_id}
      assert_received {:workspace_updated, ^ws_id}

      # Preloads :epic in Threads.get_thread_with_details!/1
      detailed = Threads.get_thread_with_details!(thread.id)
      assert detailed.epic.id == epic1.id

      # Update epic goal and blank-normalize
      assert {:ok, updated_epic} = Epics.update_epic(epic1, %{goal: "   "})
      assert updated_epic.goal == nil

      # Deleting epic nilifies thread.epic_id without deleting the thread
      assert {:ok, _} = Epics.delete_epic(updated_epic)
      reloaded = Threads.get_thread!(thread.id)
      assert reloaded.epic_id == nil

      # create_and_attach_epic creates and binds in one step
      assert {:ok, %{epic: created_epic, thread: reattached}} =
               Epics.create_and_attach_epic(workspace, reloaded, %{
                 title: "Auth Hardening",
                 goal: "Zero stale sessions"
               })

      assert created_epic.source_thread_id == thread.id
      assert reattached.epic_id == created_epic.id

      assert {:ok, detached} = Epics.detach_thread_from_epic(reattached)
      assert detached.epic_id == nil
    end
  end

  # mix test test/factory_harness_ui/epics_test.exs --only epic_workspace
  @tag :epic_workspace
  test "thread writes reject an epic from another workspace", %{workspace: ws, repo_dir: dir} do
    {:ok, other} = Workspaces.create_workspace(%{name: "Other", repo_paths: [dir]})
    {:ok, epic} = Epics.create_epic(other, %{title: "Other delivery"})
    {:ok, source} = Threads.create_thread(ws, %{thread_type: "research", title: "Research"})

    assert {:error, changeset} = Threads.spawn_spec_from_thread(source, %{epic_id: epic.id})
    assert changeset.errors[:epic_id]
    assert {:error, _} = Threads.update_thread(source, %{epic_id: epic.id})
    assert Threads.list_spawned_threads(source.id) == []
    assert Threads.get_thread!(source.id).epic_id == nil
  end

  # mix test test/factory_harness_ui/epics_test.exs --only epic_verdict
  @tag :epic_verdict
  test "an older verdict cannot classify an unverified run", %{workspace: ws} do
    {:ok, epic} = Epics.create_epic(ws, %{title: "Delivery"})

    {:ok, spec} =
      Threads.create_thread(ws, %{title: "Sessions", epic_id: epic.id, status: "review"})

    {:ok, first} = Threads.create_run(spec, %{status: "finished"})
    {:ok, _} = Threads.create_verification(spec, %{run_id: first.id, status: "safe"})
    assert [%{lane_counts: %{pr_open: 1}}] = Epics.list_epics_with_rollups(ws.id)

    {:ok, _} = Threads.create_run(spec, %{status: "finished"})
    assert [%{lane_counts: %{pr_open: 0}}] = Epics.list_epics_with_rollups(ws.id)
    assert [%{latest_verification: nil, lane: :explore_draft}] = Epics.build_epic_view(epic).items
  end

  describe "status_lane/2 canonical mapping" do
    test "classifies threads accurately across all 5 lanes" do
      base = %Thread{id: 1, thread_type: "spec", status: "draft"}

      assert Epics.status_lane(%{base | status: "merged"}, check_live: false) == :merged
      assert Epics.status_lane(%{base | status: "pr_open"}, check_live: false) == :pr_open

      # Spec in review with SAFE verification -> :pr_open
      assert Epics.status_lane(
               %{base | status: "review"},
               latest_verification: %Verification{status: "safe"},
               check_live: false
             ) == :pr_open

      # Needs you: blocked, waiting_decision, unsafe verification, or blocked/error latest run
      assert Epics.status_lane(%{base | status: "blocked"}, check_live: false) == :needs_you

      assert Epics.status_lane(%{base | status: "waiting_decision"}, check_live: false) ==
               :needs_you

      assert Epics.status_lane(
               %{base | status: "review"},
               latest_verification: %Verification{status: "unsafe"},
               check_live: false
             ) == :needs_you

      assert Epics.status_lane(
               %{base | status: "draft"},
               latest_run: %Run{status: "error"},
               check_live: false
             ) == :needs_you

      # Working / planning / live active
      assert Epics.status_lane(%{base | status: "working"}, check_live: false) == :working
      assert Epics.status_lane(%{base | status: "planning"}, check_live: false) == :working
      assert Epics.status_lane(%{base | status: "draft"}, active?: true) == :working

      # Explore & Draft for Research/Design and draft/review specs
      assert Epics.status_lane(%{base | thread_type: "research", status: "draft"},
               check_live: false
             ) == :explore_draft

      assert Epics.status_lane(%{base | thread_type: "design", status: "draft"},
               check_live: false
             ) == :explore_draft

      assert Epics.status_lane(%{base | thread_type: "research", status: "planning"},
               check_live: false
             ) == :working

      assert Epics.status_lane(%{base | status: "draft"}, check_live: false) == :explore_draft
    end
  end

  describe "thread_lineage_chain/1, rollups, and build_epic_view/1 DAG" do
    test "walks multi-hop lineage safely including cycle protection",
         %{workspace: workspace, repo_dir: repo_dir} do
      {:ok, research} =
        Threads.create_thread(workspace, %{
          title: "Auth session audit",
          slug: "auth-session-audit",
          thread_type: "research",
          repo_path: repo_dir
        })

      {:ok, design} =
        Threads.spawn_design_from_thread(research, %{
          title: "Session UX",
          slug: "session-ux"
        })

      {:ok, spec} =
        Threads.spawn_spec_from_thread(design, %{
          title: "Device revocation UI",
          slug: "device-revocation-ui"
        })

      chain = Epics.thread_lineage_chain(spec)

      assert Enum.map(chain, & &1.slug) == [
               "auth-session-audit",
               "session-ux",
               "device-revocation-ui"
             ]

      # Cycle safety: create an artificial 2-node cycle in DB and confirm bounded termination
      from(t in Thread, where: t.id == ^research.id)
      |> Repo.update_all(set: [source_thread_id: spec.id])

      cycled = Epics.thread_lineage_chain(Threads.get_thread!(spec.id))
      assert length(cycled) == 3
      assert List.last(cycled).id == spec.id
    end

    test "computes accurate workspace rollups and deterministic DAG with direct handoff and external ancestor",
         %{workspace: workspace, repo_dir: repo_dir} do
      {:ok, external_research} =
        Threads.create_thread(workspace, %{
          title: "External audit",
          slug: "external-audit",
          thread_type: "research",
          repo_path: repo_dir
        })

      {:ok, epic} =
        Epics.create_epic(workspace, %{
          title: "Session Reliability",
          slug: "session-reliability",
          goal: "Eliminate stale sessions across tabs and devices.",
          source_thread_id: external_research.id
        })

      # Design thread inside epic whose parent is outside the epic (external ancestor!)
      {:ok, design} =
        Threads.spawn_design_from_thread(external_research, %{
          title: "Session UX",
          slug: "session-ux",
          epic_id: epic.id
        })

      # Spec 1 from Design (merged)
      {:ok, spec_merged} =
        Threads.spawn_spec_from_thread(design, %{
          title: "Idle timeout",
          slug: "idle-timeout"
        })

      # Verifies spawn_spec_from_thread automatically inherited epic_id from design!
      assert spec_merged.epic_id == epic.id
      {:ok, spec_merged} = Threads.update_thread_status(spec_merged, "merged")
      {:ok, _} = Threads.create_run(spec_merged, %{status: "finished", cost_usd: 0.45})

      # Spec 2 from Design (needs_you via waiting_decision)
      {:ok, spec_decision} =
        Threads.spawn_spec_from_thread(design, %{
          title: "Device revocation",
          slug: "device-revocation"
        })

      {:ok, spec_decision} = Threads.update_thread_status(spec_decision, "waiting_decision")

      {:ok, _} =
        Threads.create_run(spec_decision, %{
          status: "waiting_decision",
          cost_usd: 0.30,
          decision_json: %{"request" => %{"headline" => "Keep current session active?"}}
        })

      # Spec 3 directly from external_research (Research -> Spec direct handoff!)
      {:ok, spec_direct} =
        Threads.spawn_spec_from_thread(external_research, %{
          title: "Token rotation backend",
          slug: "token-rotation-backend",
          epic_id: epic.id
        })

      {:ok, spec_direct} = Threads.update_thread_status(spec_direct, "pr_open")
      {:ok, run3} = Threads.create_run(spec_direct, %{status: "finished", cost_usd: 0.25})
      {:ok, _ver3} = Threads.create_verification(spec_direct, %{run_id: run3.id, status: "safe"})

      # Check list_epics_with_rollups/1
      assert [rollup] = Epics.list_epics_with_rollups(workspace.id)
      assert rollup.epic.id == epic.id
      assert rollup.total_threads == 4
      assert rollup.research_count == 0
      assert rollup.design_count == 1
      assert rollup.spec_count == 3
      assert rollup.specs_merged_count == 1
      assert rollup.specs_total_count == 3
      assert rollup.needs_you_count == 1
      assert rollup.working_count == 0
      assert_in_delta rollup.total_cost_usd, 1.0, 0.0001

      assert rollup.lane_counts == %{
               explore_draft: 1,
               working: 0,
               needs_you: 1,
               pr_open: 1,
               merged: 1
             }

      # Check build_epic_view/1 lanes + DAG
      view = Epics.build_epic_view(epic)
      assert length(view.lanes.explore_draft) == 1
      assert length(view.lanes.needs_you) == 1
      assert length(view.lanes.pr_open) == 1
      assert length(view.lanes.merged) == 1

      needs_item = hd(view.lanes.needs_you)
      assert needs_item.thread.id == spec_decision.id
      assert needs_item.stop_reason == "Keep current session active?"
      assert needs_item.parent_thread.id == design.id

      graph = view.graph
      assert graph.width == 936
      assert graph.height >= 320
      assert Enum.map(graph.columns, & &1.key) == ["research", "design", "spec"]

      # 4 epic threads + 1 external research ancestor = 5 nodes
      assert length(graph.nodes) == 5
      node_by_id = Map.new(graph.nodes, &{&1.id, &1})

      ext_node = node_by_id[external_research.id]
      assert ext_node.external? == true
      assert ext_node.col == 0
      assert design.id in ext_node.descendant_ids
      assert spec_merged.id in ext_node.descendant_ids
      assert spec_direct.id in ext_node.descendant_ids

      merged_node = node_by_id[spec_merged.id]
      assert merged_node.col == 2
      assert merged_node.ancestor_ids == [design.id, external_research.id]

      # Direct handoff edge Research -> Spec marked direct_handoff?: true
      direct_edge =
        Enum.find(
          graph.edges,
          &(&1.from_id == external_research.id and &1.to_id == spec_direct.id)
        )

      assert direct_edge != nil
      assert direct_edge.direct_handoff? == true
      assert String.starts_with?(direct_edge.path, "M ")
      assert is_integer(direct_edge.label_x) and is_integer(direct_edge.label_y)

      lowest_col1 =
        graph.nodes
        |> Enum.filter(&(&1.col == 1))
        |> Enum.map(&(&1.y + &1.height))
        |> Enum.max()

      assert direct_edge.label_y >= lowest_col1 + 24
      assert graph.height >= direct_edge.label_y + 40

      # Normal Design -> Spec edge is NOT direct_handoff?
      normal_edge =
        Enum.find(graph.edges, &(&1.from_id == design.id and &1.to_id == spec_merged.id))

      assert normal_edge != nil
      assert normal_edge.direct_handoff? == false
    end

    test "direct handoff label clears Design card bottom edge even when Research and Spec share row 0",
         %{workspace: workspace, repo_dir: repo_dir} do
      {:ok, epic} = Epics.create_epic(workspace, %{title: "Direct Clearance"})

      {:ok, research} =
        Threads.create_thread(workspace, %{
          title: "Billing research",
          thread_type: "research",
          repo_path: repo_dir,
          epic_id: epic.id
        })

      {:ok, _design} =
        Threads.spawn_design_from_thread(research, %{
          title: "Billing UX",
          slug: "billing-ux",
          epic_id: epic.id
        })

      {:ok, direct_spec} =
        Threads.spawn_spec_from_thread(research, %{
          title: "Webhook retry",
          slug: "webhook-retry",
          epic_id: epic.id
        })

      %{graph: graph} = Epics.build_epic_view(epic)

      lowest_col1 =
        graph.nodes
        |> Enum.filter(&(&1.col == 1))
        |> Enum.map(&(&1.y + &1.height))
        |> Enum.max()

      direct_edge =
        Enum.find(graph.edges, &(&1.from_id == research.id and &1.to_id == direct_spec.id))

      assert direct_edge != nil
      assert direct_edge.direct_handoff? == true
      assert direct_edge.label_y >= lowest_col1 + 24
      assert graph.height >= direct_edge.label_y + 40
    end
  end

  describe "spawn_epic_and_specs_from_thread/2 fan-out" do
    test "creates an epic, attaches design + unassigned research ancestor, and spawns multiple linked specs",
         %{workspace: workspace, repo_dir: repo_dir} do
      {:ok, research} =
        Threads.create_thread(workspace, %{
          title: "Auth research",
          slug: "auth-research",
          thread_type: "research",
          repo_path: repo_dir
        })

      {:ok, _} = SpecFiles.write_file(research, "findings.md", "# Findings\nRevoke on logout\n")

      {:ok, design} =
        Threads.spawn_design_from_thread(research, %{
          title: "Auth UX",
          slug: "auth-ux"
        })

      assert {:error, :no_specs_requested} =
               Epics.spawn_epic_and_specs_from_thread(design, %{
                 epic_title: "Empty",
                 specs: []
               })

      assert {:ok, %{epic: epic, specs: [s1, s2, s3]}} =
               Epics.spawn_epic_and_specs_from_thread(design, %{
                 "epic_title" => "Auth Sessions",
                 "epic_goal" => "Ship session timeout, device list, and logout revocation.",
                 "specs" => [
                   %{"title" => "Idle timeout banner", "slug" => "idle-timeout-banner"},
                   %{"title" => "Active devices list", "slug" => "active-devices-list"},
                   %{"title" => "Logout revocation API", "slug" => "logout-revocation-api"}
                 ]
               })

      assert epic.slug == "auth-sessions"
      assert epic.source_thread_id == design.id

      # Both source design thread AND its unassigned research ancestor were attached!
      assert Threads.get_thread!(design.id).epic_id == epic.id
      assert Threads.get_thread!(research.id).epic_id == epic.id

      for spec <- [s1, s2, s3] do
        assert spec.thread_type == "spec"
        assert spec.epic_id == epic.id
        assert spec.source_thread_id == design.id
        refute SpecFiles.spec_ready?(spec)
      end

      # Reusing existing epic_id works cleanly too
      assert {:ok, %{epic: same_epic, specs: [s4]}} =
               Epics.spawn_epic_and_specs_from_thread(design, %{
                 "epic_id" => epic.id,
                 "specs" => [%{"title" => "Session audit log", "slug" => "session-audit-log"}]
               })

      assert same_epic.id == epic.id
      assert s4.epic_id == epic.id
    end
  end
end
