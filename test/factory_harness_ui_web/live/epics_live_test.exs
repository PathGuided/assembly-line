defmodule FactoryHarnessUiWeb.EpicsLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Epics, Repo, Threads, Workspaces}
  alias FactoryHarnessUi.Threads.Run

  defmodule StubEpicsRuntime do
    def run_active?(_thread_id), do: false
    def planner_active?(_thread_id), do: false
    def verification_active?(_thread_id), do: false
    def checkout_info(_thread, _run \\ nil), do: nil
    def diff_summary(_run), do: {:ok, %{files: [], raw: ""}}
    def draft_summary(_run), do: {:ok, %{files: [], raw: ""}}
    def sync_pr_status(_thread), do: {:ok, :unchanged}
    def format_error(reason) when is_binary(reason), do: reason
    def format_error(reason), do: inspect(reason)
  end

  setup do
    tmp_root =
      Path.join(System.tmp_dir!(), "fh_ui_epics_live_#{System.unique_integer([:positive])}")

    state_dir = Path.join(tmp_root, "state")
    repo_dir = Path.join(tmp_root, "repo")
    File.mkdir_p!(state_dir)
    File.mkdir_p!(repo_dir)

    prev_state_dir = Application.get_env(:factory_harness_ui, :state_dir)
    prev_runtime = Application.get_env(:factory_harness_ui, :runtime_module)

    Application.put_env(:factory_harness_ui, :state_dir, state_dir)
    Application.put_env(:factory_harness_ui, :runtime_module, StubEpicsRuntime)

    on_exit(fn ->
      restore_env(:state_dir, prev_state_dir)
      restore_env(:runtime_module, prev_runtime)
      File.rm_rf!(tmp_root)
    end)

    {:ok, workspace} =
      Workspaces.create_workspace(%{name: "Harbor Auth", repo_paths: [repo_dir]})

    %{tmp_root: tmp_root, repo_dir: repo_dir, workspace: workspace}
  end

  defp restore_env(key, nil), do: Application.delete_env(:factory_harness_ui, key)
  defp restore_env(key, val), do: Application.put_env(:factory_harness_ui, key, val)

  defp assert_single_h1_and_single_primary_cta(html) do
    h1_count = Regex.scan(~r/<h1[\s>]/, html) |> length()
    assert h1_count == 1, "expected exactly 1 <h1>, got #{h1_count}"

    cta_count = Regex.scan(~r/bg-cta text-white/, html) |> length()

    assert cta_count <= 1,
           "expected at most 1 solid Ink CTA (bg-cta text-white), got #{cta_count}"
  end

  defp create_temp_design_package(root) do
    dir = Path.join(root, "design-pkg")
    File.mkdir_p!(Path.join(dir, "screens"))

    File.write!(Path.join(dir, "brief.md"), "# Session Flows\n\nAuth session UX screens.\n")

    File.write!(
      Path.join(dir, "screens/01-token-rotation.html"),
      "<!doctype html><html><body><h1>Token rotation</h1></body></html>"
    )

    File.write!(
      Path.join(dir, "screens/02-device-revocation.html"),
      "<!doctype html><html><body><h1>Device revocation</h1></body></html>"
    )

    File.write!(
      Path.join(dir, "screens/03-audit-log.html"),
      "<!doctype html><html><body><h1>Audit log</h1></body></html>"
    )

    dir
  end

  describe "Epics index & creation modal" do
    test "renders empty state, creates an epic via modal, and navigates to epic detail", %{
      conn: conn,
      workspace: ws
    } do
      {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/epics")

      assert html =~ "No epics in #{ws.name} yet"
      assert has_element?(view, "#sidebar-epics-link")
      assert_single_h1_and_single_primary_cta(html)

      view |> element("#new-epic-btn") |> render_click()
      modal_html = render(view)
      assert has_element?(view, "#new-epic-modal")
      assert_single_h1_and_single_primary_cta(modal_html)

      view
      |> form("#new-epic-form",
        epic: %{
          title: "Session Reliability",
          slug: "session-reliability",
          goal: "Harden auth token rotation and device revocation."
        }
      )
      |> render_submit()

      assert_patch(view, ~p"/workspaces/#{ws.id}/epics/session-reliability")
      detail_html = render(view)
      assert detail_html =~ "Session Reliability"
      assert detail_html =~ "Harden auth token rotation and device revocation."
      assert_single_h1_and_single_primary_cta(detail_html)
    end

    test "filters epics by All, Needs you, Active, and Shipped with rollup progress", %{
      conn: conn,
      workspace: ws,
      repo_dir: repo_dir
    } do
      {:ok, epic_needs} =
        Epics.create_epic(ws, %{
          title: "Session Reliability",
          goal: "Auth hardening"
        })

      {:ok, epic_shipped} =
        Epics.create_epic(ws, %{
          title: "Webhook Retry",
          goal: "Backoff queue"
        })

      {:ok, blocked_spec} =
        Threads.create_thread(ws, %{
          title: "Token rotation",
          repo_path: repo_dir,
          status: "waiting_decision",
          epic_id: epic_needs.id
        })

      {:ok, merged_spec} =
        Threads.create_thread(ws, %{
          title: "Webhook queue",
          repo_path: repo_dir,
          status: "merged",
          epic_id: epic_shipped.id
        })

      assert blocked_spec.epic_id == epic_needs.id
      assert merged_spec.epic_id == epic_shipped.id

      {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/epics")
      assert has_element?(view, "#epic-card-#{epic_needs.slug}")
      assert has_element?(view, "#epic-card-#{epic_shipped.slug}")
      assert_single_h1_and_single_primary_cta(html)

      # Needs you filter
      view |> element("#epics-filter-needs_you") |> render_click()
      assert has_element?(view, "#epic-card-#{epic_needs.slug}")
      refute has_element?(view, "#epic-card-#{epic_shipped.slug}")

      # Shipped filter
      view |> element("#epics-filter-shipped") |> render_click()
      refute has_element?(view, "#epic-card-#{epic_needs.slug}")
      assert has_element?(view, "#epic-card-#{epic_shipped.slug}")

      # Back to All
      view |> element("#epics-filter-all") |> render_click()
      assert has_element?(view, "#epic-card-#{epic_needs.slug}")
      assert has_element?(view, "#epic-card-#{epic_shipped.slug}")
    end
  end

  describe "Epic detail: By status board, Interactive Lineage DAG + Inspector, and List tab" do
    setup %{workspace: ws, repo_dir: repo_dir} do
      {:ok, epic} =
        Epics.create_epic(ws, %{
          title: "Session Reliability",
          goal: "Eliminate stale sessions and harden device revocation."
        })

      {:ok, research} =
        Threads.create_thread(ws, %{
          thread_type: "research",
          title: "Auth failure audit",
          repo_path: repo_dir,
          status: "draft",
          epic_id: epic.id
        })

      {:ok, design} =
        Threads.create_thread(ws, %{
          thread_type: "design",
          title: "Session UX flows",
          repo_path: repo_dir,
          status: "draft",
          source_thread_id: research.id,
          epic_id: epic.id
        })

      {:ok, spec_needs} =
        Threads.create_thread(ws, %{
          thread_type: "spec",
          title: "Token rotation",
          repo_path: repo_dir,
          status: "waiting_decision",
          source_thread_id: design.id,
          epic_id: epic.id
        })

      {:ok, spec_direct} =
        Threads.create_thread(ws, %{
          thread_type: "spec",
          title: "Audit log backfill",
          repo_path: repo_dir,
          status: "pr_open",
          pr_number: 412,
          source_thread_id: research.id,
          epic_id: epic.id
        })

      {:ok, _run} =
        %Run{}
        |> Run.changeset(%{
          thread_id: spec_needs.id,
          repo_path: repo_dir,
          builder_model: "deepseek/deepseek-v3.2",
          status: "blocked",
          cost_usd: 1.42,
          summary: "Waiting on token grace-window choice"
        })
        |> Repo.insert()

      {:ok, unassigned} =
        Threads.create_thread(ws, %{
          thread_type: "spec",
          title: "Unassigned cleanup",
          repo_path: repo_dir,
          status: "draft"
        })

      %{
        epic: epic,
        research: research,
        design: design,
        spec_needs: spec_needs,
        spec_direct: spec_direct,
        unassigned: unassigned
      }
    end

    # mix test test/factory_harness_ui_web/live/epics_live_test.exs --only epic_move
    @tag :epic_move
    test "a stale detach preserves a thread moved to another epic",
         %{conn: conn, workspace: ws, epic: epic, design: design} do
      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/epics/#{epic.slug}")
      {:ok, other} = Epics.create_epic(ws, %{title: "New group"})
      {:ok, _} = Epics.set_thread_epic(design, other)
      render_click(view, "detach_thread_from_epic", %{"thread_id" => to_string(design.id)})
      assert Threads.get_thread!(design.id).epic_id == other.id
    end

    # mix test test/factory_harness_ui_web/live/epics_live_test.exs --only inspector_handoff
    @tag :inspector_handoff
    test "the inspector starts a spec handoff from the selected source",
         %{conn: conn, workspace: ws, epic: epic, design: design} do
      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/epics/#{epic.slug}?tab=lineage")
      view |> element("#lineage-node-#{design.id}") |> render_click()
      view |> element("#inspector-spawn-child-btn") |> render_click()
      assert_patch(view, ~p"/workspaces/#{ws.id}/threads/#{design.id}")
      view |> form("#handoff-modal-form", handoff: %{title: "Renewal"}) |> render_submit()
      child = Threads.get_thread_by_slug(ws.id, "renewal")
      assert child.source_thread_id == design.id
      assert child.epic_id == epic.id
      assert child.thread_type == "spec"
    end

    test "opens the selected thread from its status lane",
         %{conn: conn, workspace: ws, epic: epic, spec_needs: spec} do
      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/epics/#{epic.slug}")

      view |> element("#epic-lane-needs_you #status-card-#{spec.id}") |> render_click()
      assert_patch(view, ~p"/workspaces/#{ws.id}/threads/#{spec.id}")
    end

    test "switches from the status board to lineage, highlights the path and opens the inspector",
         %{
           conn: conn,
           workspace: ws,
           epic: epic,
           research: research,
           design: design,
           spec_needs: spec_needs,
           spec_direct: spec_direct
         } do
      {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/epics/#{epic.slug}")

      # Default tab is By status with all 5 lanes
      assert has_element?(view, "#epic-lane-explore_draft")
      assert has_element?(view, "#epic-lane-working")
      assert has_element?(view, "#epic-lane-needs_you")
      assert has_element?(view, "#epic-lane-pr_open")
      assert has_element?(view, "#epic-lane-merged")
      assert html =~ spec_needs.slug
      assert html =~ "PR #412"
      assert_single_h1_and_single_primary_cta(html)

      # Switch to Lineage tab
      view |> element("#epic-tab-lineage") |> render_click()
      dag_html = render(view)
      assert has_element?(view, "#epic-lineage-svg")
      assert has_element?(view, "#lineage-node-#{research.id}")
      assert has_element?(view, "#lineage-node-#{design.id}")
      assert has_element?(view, "#lineage-node-#{spec_needs.id}")
      assert has_element?(view, "#lineage-node-#{spec_direct.id}")
      assert dag_html =~ "direct handoff"
      assert_single_h1_and_single_primary_cta(dag_html)

      # Click spec_needs node -> highlights full upstream path (research -> design -> spec_needs) and opens inspector
      view |> element("#lineage-node-#{spec_needs.id}") |> render_click()
      inspected_html = render(view)
      assert has_element?(view, "#lineage-inspector")

      assert has_element?(
               view,
               "#lineage-node-#{spec_needs.id}[aria-pressed='true'][data-on-path='true']"
             )

      assert has_element?(view, "#lineage-node-#{design.id}[data-on-path='true']")
      assert has_element?(view, "#lineage-node-#{research.id}[data-on-path='true']")
      assert has_element?(view, "#lineage-node-#{spec_direct.id}[data-on-path='false']")
      assert has_element?(view, "#epic-lineage-svg path[data-active='true']")
      assert has_element?(view, "#epic-lineage-svg path[data-active='false']")

      # Inspector shows upstream provenance (2 hops), sibling specs, and sole solid-Ink Open thread CTA
      assert inspected_html =~ "Upstream provenance (2 hops)"
      assert inspected_html =~ research.slug
      assert inspected_html =~ design.slug
      assert inspected_html =~ "Sibling specs"
      assert inspected_html =~ spec_direct.slug
      assert has_element?(view, "#inspector-open-thread-btn")
      assert_single_h1_and_single_primary_cta(inspected_html)

      # Close inspector
      view |> element("#close-lineage-inspector-btn") |> render_click()
      refute has_element?(view, "#lineage-inspector")
      assert_single_h1_and_single_primary_cta(render(view))
    end

    test "supports inline goal editing, List tab, attaching an unassigned thread, and detaching a thread",
         %{
           conn: conn,
           workspace: ws,
           epic: epic,
           spec_direct: spec_direct,
           unassigned: unassigned
         } do
      {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/epics/#{epic.slug}")

      # Edit goal inline
      view |> element("#edit-epic-goal-btn") |> render_click()

      view
      |> form("#edit-epic-goal-form", goal: "Ship zero-downtime token rotation.")
      |> render_submit()

      assert render(view) =~ "Ship zero-downtime token rotation."
      assert Epics.get_epic(epic.id).goal == "Ship zero-downtime token rotation."

      # Switch to List tab
      view |> element("#epic-tab-list") |> render_click()
      assert has_element?(view, "#epic-list-row-#{spec_direct.id}")
      refute has_element?(view, "#epic-list-row-#{unassigned.id}")

      # Attach unassigned thread
      view |> element("#attach-thread-toggle") |> render_click()
      assert has_element?(view, "#attach-thread-popover")
      view |> element("#attach-thread-option-#{unassigned.id}") |> render_click()

      assert has_element?(view, "#epic-list-row-#{unassigned.id}")
      assert Threads.get_thread!(unassigned.id).epic_id == epic.id

      # Detach thread from epic
      view |> element("#detach-thread-btn-#{unassigned.id}") |> render_click()
      refute has_element?(view, "#epic-list-row-#{unassigned.id}")
      assert Threads.get_thread!(unassigned.id).epic_id == nil
    end

    test "Add spec from epic detail attaches the newly created spec thread to the epic", %{
      conn: conn,
      workspace: ws,
      epic: epic,
      repo_dir: repo_dir
    } do
      {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/epics/#{epic.slug}")

      view |> element("#epic-add-spec-btn") |> render_click()
      assert has_element?(view, "#new-thread-form")

      view
      |> form("#new-thread-form",
        thread: %{
          title: "Session timeout banner",
          repo_path: repo_dir
        }
      )
      |> render_submit()

      created =
        Threads.list_threads(ws.id)
        |> Enum.find(&(&1.title == "Session timeout banner"))

      assert created != nil
      assert created.epic_id == epic.id
    end

    test "uses research/design/spec prefixes, collapses empty lanes, surfaces PR links and proof verdicts, and provides mobile Lineage fallback",
         %{
           conn: conn,
           workspace: ws,
           epic: epic,
           research: research,
           design: design,
           spec_needs: spec_needs,
           spec_direct: spec_direct,
           repo_dir: repo_dir
         } do
      {:ok, spec_direct} =
        Threads.update_thread(spec_direct, %{
          pr_url: "https://github.com/PathGuided/harbor-auth/pull/412"
        })

      {:ok, run_pr} =
        %Run{}
        |> Run.changeset(%{
          thread_id: spec_direct.id,
          repo_path: repo_dir,
          builder_model: "claude-sonnet-4-6",
          status: "finished"
        })
        |> Repo.insert()

      {:ok, _v_safe} =
        Threads.create_verification(spec_direct, %{
          run_id: run_pr.id,
          status: "safe",
          plan_json: %{"gates" => []},
          verdict_json: %{"verdict" => "SAFE", "gates" => []}
        })

      {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/epics/#{epic.slug}")

      # Clean prefix naming without per-type icons
      assert html =~ "research/"
      assert html =~ research.slug
      assert html =~ "design/"
      assert html =~ design.slug
      assert html =~ "spec/"
      assert html =~ spec_needs.slug

      # Empty lanes (Working, Merged) collapse into one quiet summary strip
      assert has_element?(
               view,
               "#epic-empty-lanes-summary #epic-lane-working[data-empty-lane='true']"
             )

      assert has_element?(
               view,
               "#epic-empty-lanes-summary #epic-lane-merged[data-empty-lane='true']"
             )

      # Inline clickable PR link & SAFE proof verdict right on the member row
      assert has_element?(
               view,
               "a[href='https://github.com/PathGuided/harbor-auth/pull/412']",
               "PR #412"
             )

      assert html =~ "SAFE"

      # Strict CSP: zero inline style=
      refute html =~ "style=\""

      # Deep-linking to Lineage exposes a calm mobile fallback notice that switches back to By status
      view |> element("#epic-tab-lineage") |> render_click()
      lineage_html = render(view)
      assert has_element?(view, "#epic-lineage-mobile-notice")
      refute lineage_html =~ "style=\""
      assert_single_h1_and_single_primary_cta(lineage_html)

      view |> element("#epic-lineage-mobile-switch-status") |> render_click()
      assert has_element?(view, "#epic-status-board")
    end
  end

  describe "In-thread epic label picker & multi-hop lineage breadcrumb strip" do
    # mix test test/factory_harness_ui_web/live/epics_live_test.exs --only epic_picker_enter
    @tag :epic_picker_enter
    test "submitting an exact picker match uses the existing epic",
         %{conn: conn, workspace: ws} do
      {:ok, epic} = Epics.create_epic(ws, %{title: "Session Reliability"})
      {:ok, thread} = Threads.create_thread(ws, %{title: "Timeout"})
      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
      view |> element("#thread-epic-pill") |> render_click()
      view |> form("#epic-picker-filter-form", query: "session reliability") |> render_submit()
      assert Threads.get_thread!(thread.id).epic_id == epic.id
      assert [existing] = Epics.list_epics(ws.id)
      assert existing.id == epic.id
    end

    test "assigns epic, creates a new epic inline, removes epic label, and shows multi-hop lineage strip",
         %{conn: conn, workspace: ws, repo_dir: repo_dir} do
      {:ok, epic} = Epics.create_epic(ws, %{title: "Session Reliability"})

      {:ok, research} =
        Threads.create_thread(ws, %{
          thread_type: "research",
          title: "Auth failure audit",
          repo_path: repo_dir,
          epic_id: epic.id
        })

      {:ok, design} =
        Threads.create_thread(ws, %{
          thread_type: "design",
          title: "Session UX flows",
          repo_path: repo_dir,
          source_thread_id: research.id,
          epic_id: epic.id
        })

      {:ok, spec} =
        Threads.create_thread(ws, %{
          thread_type: "spec",
          title: "Token rotation",
          repo_path: repo_dir,
          source_thread_id: design.id
        })

      {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{spec.id}")

      # Unlabeled initially, but Lineage popover on Row 2 shows Research -> Design -> #spec
      assert has_element?(view, "#thread-epic-pill", "+ Add to epic")
      assert has_element?(view, "#thread-lineage-trigger")
      view |> element("#thread-lineage-trigger") |> render_click()
      lineage_html = render(view)
      assert has_element?(view, "#thread-lineage-popover")
      assert lineage_html =~ research.slug
      assert lineage_html =~ design.slug

      # Open popover and attach existing epic
      view |> element("#thread-epic-pill") |> render_click()
      assert has_element?(view, "#epic-picker-popover")

      view
      |> element(
        "#epic-picker-popover button[phx-click='set_thread_epic'][phx-value-epic_id='#{epic.id}']"
      )
      |> render_click()

      assert has_element?(view, "#thread-epic-pill", "epic: #{epic.slug}")
      view |> element("#thread-lineage-trigger") |> render_click()
      assert render(view) =~ "View epic"
      assert Threads.get_thread!(spec.id).epic_id == epic.id

      # Create & attach a brand new epic inline from the popover
      view |> element("#thread-epic-pill") |> render_click()

      view
      |> form("#epic-picker-filter-form", query: "billing-v2")
      |> render_change()

      view |> element("#epic-picker-create-btn") |> render_click()

      assert has_element?(view, "#thread-epic-pill", "epic: billing-v2")
      reloaded = Threads.get_thread_with_details!(spec.id)
      assert reloaded.epic.slug == "billing-v2"

      # Remove epic label
      view |> element("#thread-epic-pill") |> render_click()
      view |> element("#epic-picker-remove-btn") |> render_click()
      assert has_element?(view, "#thread-epic-pill", "+ Add to epic")
      assert Threads.get_thread!(spec.id).epic_id == nil
    end
  end

  describe "Design/Research -> Create Epic & Multiple Specs fan-out modal" do
    # mix test test/factory_harness_ui_web/live/epics_live_test.exs --only epic_navigation
    @tag :epic_navigation
    test "a pending fan-out cannot be submitted against a different thread",
         %{conn: conn, workspace: ws} do
      {:ok, source} = Threads.create_thread(ws, %{thread_type: "research", title: "First"})
      {:ok, other} = Threads.create_thread(ws, %{thread_type: "research", title: "Second"})
      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{source.id}")
      view |> element("#research-handoff-menu-btn") |> render_click()
      view |> element("#research-create-epic-btn") |> render_click()
      render_patch(view, ~p"/workspaces/#{ws.id}/threads/#{other.id}")
      render_submit(view, "submit_spawn_epic", %{"spawn" => %{"epic_title" => "First"}})
      assert Epics.list_epics(ws.id) == []
      assert Threads.list_spawned_threads(other.id) == []
    end

    # mix test test/factory_harness_ui_web/live/epics_live_test.exs --only epic_brief
    @tag :epic_brief
    test "a blank scope note keeps the research discussion in the spec brief",
         %{conn: conn, workspace: ws} do
      {:ok, source} = Threads.create_thread(ws, %{thread_type: "research", title: "Sessions"})

      {:ok, _} =
        Threads.create_message(source, %{role: "user", author: "User", body: "Expire on sign-out"})

      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{source.id}")
      view |> element("#research-handoff-menu-btn") |> render_click()
      view |> element("#research-create-epic-btn") |> render_click()
      view |> form("#spawn-epic-form") |> render_submit()
      [first, second] = Threads.list_spawned_threads(source.id)
      assert Threads.handoff_brief(first) =~ "Expire on sign-out"
      assert Threads.handoff_brief(second) =~ "Expire on sign-out"
    end

    test "pre-populates specs from design screens, allows toggling/adding rows, and spawns epic + linked specs",
         %{conn: conn, workspace: ws, repo_dir: repo_dir, tmp_root: tmp_root} do
      pkg_dir = create_temp_design_package(tmp_root)

      {:ok, design} =
        Threads.create_thread(ws, %{
          thread_type: "design",
          title: "Session UX flows",
          repo_path: repo_dir,
          design_package_path: pkg_dir
        })

      {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{design.id}")

      # Open fan-out modal from Design header split handoff menu
      view |> element("#design-handoff-menu-btn") |> render_click()
      view |> element("#design-create-epic-btn") |> render_click()
      modal_html = render(view)
      assert has_element?(view, "#spawn-epic-modal")
      assert modal_html =~ "01-token-rotation.html"
      assert modal_html =~ "02-device-revocation.html"
      assert modal_html =~ "03-audit-log.html"
      assert_single_h1_and_single_primary_cta(modal_html)

      # Add a 4th spec row and uncheck the 3rd row
      view |> element("#add-spawn-epic-spec-row-btn") |> render_click()

      view
      |> form("#spawn-epic-form",
        spawn: %{
          epic_title: "Session Hardening",
          epic_goal: "Deliver all three auth UX flows.",
          repo_path: repo_dir,
          specs: %{
            "0" => %{
              "selected" => "true",
              "title" => "Token rotation API",
              "summary" => "Rotate refresh tokens"
            },
            "1" => %{
              "selected" => "true",
              "title" => "Device revocation UI",
              "summary" => "Kill active sessions"
            },
            "2" => %{"selected" => "false", "title" => "Audit log", "summary" => ""},
            "3" => %{
              "selected" => "true",
              "title" => "Session timeout toast",
              "summary" => "Warn before expiry"
            }
          }
        }
      )
      |> render_submit()

      assert_patch(view, ~p"/workspaces/#{ws.id}/epics/session-hardening?tab=lineage")

      # Verify epic & 3 linked specs were created with source_thread_id == design.id
      epic = Epics.get_epic_by_slug(ws.id, "session-hardening")
      assert epic != nil
      assert epic.source_thread_id == design.id
      assert Threads.get_thread!(design.id).epic_id == epic.id

      spawned = Threads.list_spawned_threads(design.id)
      titles = Enum.map(spawned, & &1.title) |> Enum.sort()
      assert titles == ["Device revocation UI", "Session timeout toast", "Token rotation API"]
      assert Enum.all?(spawned, &(&1.epic_id == epic.id))

      # Lineage DAG shows the Design parent + all 3 spawned specs
      lineage_html = render(view)
      assert has_element?(view, "#epic-lineage-svg")
      assert has_element?(view, "#lineage-node-#{design.id}")

      for spec <- spawned do
        assert has_element?(view, "#lineage-node-#{spec.id}")
      end

      assert_single_h1_and_single_primary_cta(lineage_html)
    end

    test "switches modal heading, inputs, and CTA cleanly when appending to an existing epic vs creating a new one",
         %{conn: conn, workspace: ws, repo_dir: repo_dir} do
      {:ok, existing_epic} = Epics.create_epic(ws, %{title: "Session Reliability"})

      {:ok, research} =
        Threads.create_thread(ws, %{
          thread_type: "research",
          title: "Auth failure audit",
          repo_path: repo_dir,
          epic_id: existing_epic.id
        })

      {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{research.id}")

      view |> element("#research-handoff-menu-btn") |> render_click()
      view |> element("#research-create-epic-btn") |> render_click()
      html = render(view)
      assert html =~ "Add specs to Session Reliability"
      assert has_element?(view, "#spawn-epic-submit-btn", "Add 2 specs to epic")
      refute has_element?(view, "#spawn-epic-title")
      assert_single_h1_and_single_primary_cta(html)

      # Switching Target epic to "" reveals new-epic title input and switches CTA to Create epic & 2 specs
      view
      |> form("#spawn-epic-form", spawn: %{epic_id: ""})
      |> render_change()

      create_html = render(view)
      assert has_element?(view, "#spawn-epic-title")
      assert has_element?(view, "#spawn-epic-submit-btn", "Create epic & 2 specs")
      assert_single_h1_and_single_primary_cta(create_html)
    end
  end
end
