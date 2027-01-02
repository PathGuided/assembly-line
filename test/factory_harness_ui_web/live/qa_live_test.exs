defmodule FactoryHarnessUiWeb.QaLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Epics, Journeys, Qa, Repo, Threads, Workspaces}
  alias FactoryHarnessUi.Qa.Runner

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    repo_web = Path.join(root, "marketing")
    repo_app = Path.join(root, "app")
    state_dir = Path.join(root, "state")
    creds_dir = Path.join(root, "creds")
    File.mkdir_p!(repo_web)
    File.mkdir_p!(repo_app)
    File.mkdir_p!(state_dir)
    File.mkdir_p!(creds_dir)

    prev_state = Application.get_env(:factory_harness_ui, :state_dir)
    prev_creds = Application.get_env(:factory_harness_ui, :credentials_dir)
    prev_probe = Application.get_env(:factory_harness_ui, :qa_sign_in_probe_opts)

    Application.put_env(:factory_harness_ui, :state_dir, state_dir)
    Application.put_env(:factory_harness_ui, :credentials_dir, creds_dir)

    on_exit(fn ->
      restore_env(:state_dir, prev_state)
      restore_env(:credentials_dir, prev_creds)
      restore_env(:qa_sign_in_probe_opts, prev_probe)
    end)

    {:ok, ws} =
      Workspaces.create_workspace(%{name: "QA Studio", repo_paths: [repo_web, repo_app]})

    {:ok, other_ws} =
      Workspaces.create_workspace(%{name: "Foreign Studio", repo_paths: [repo_app]})

    %{ws: ws, other_ws: other_ws, root: root, state_dir: state_dir, creds_dir: creds_dir}
  end

  defp restore_env(key, nil), do: Application.delete_env(:factory_harness_ui, key)
  defp restore_env(key, val), do: Application.put_env(:factory_harness_ui, key, val)

  defp sample_png(width, height) do
    <<137, 80, 78, 71, 13, 10, 26, 10, 13::unsigned-big-32, "IHDR", width::unsigned-big-32,
      height::unsigned-big-32, 8, 2, 0, 0, 0, 0::32>>
  end

  describe "DesignAssetController.qa_capture confinement" do
    test "serves confined PNG with nosniff and refuses traversal, symlinks, non-images, and cross-workspace runs",
         %{conn: conn, ws: ws, other_ws: other_ws, root: root} do
      {:ok, site} =
        Qa.create_site(ws, %{slug: "app", name: "App", base_url: "http://localhost:4000"})

      {:ok, suite} =
        Qa.create_suite(ws, %{
          site_id: site.id,
          slug: "smoke",
          title: "Smoke",
          scenarios_json: [%{"id" => "s1", "name" => "Home", "route" => "/"}]
        })

      {:ok, run} = Qa.create_run(ws, suite, %{status: "failed"})

      captures_dir = Runner.captures_dir_for_run(ws.id, run.id)
      File.mkdir_p!(captures_dir)
      png = sample_png(1280, 720)
      File.write!(Path.join(captures_dir, "home.png"), png)
      File.write!(Path.join(captures_dir, "secret.txt"), "nope")

      outside = Path.join(root, "outside.png")
      File.write!(outside, png)
      File.ln_s!(outside, Path.join(captures_dir, "link.png"))

      # Valid capture serves cleanly with nosniff & no-store
      ok_conn = get(conn, "/workspaces/#{ws.id}/qa-runs/#{run.id}/captures/home.png")
      assert ok_conn.status == 200
      assert get_resp_header(ok_conn, "x-content-type-options") == ["nosniff"]
      assert get_resp_header(ok_conn, "cache-control") == ["no-store"]
      assert ok_conn.resp_body == png

      # Non-image rejected
      assert get(conn, "/workspaces/#{ws.id}/qa-runs/#{run.id}/captures/secret.txt").status == 403

      # Symlink rejected
      assert get(conn, "/workspaces/#{ws.id}/qa-runs/#{run.id}/captures/link.png").status == 403

      # Nested/traversal path rejected
      assert get(conn, "/workspaces/#{ws.id}/qa-runs/#{run.id}/captures/sub/home.png").status ==
               403

      # Cross-workspace run id rejected
      assert get(conn, "/workspaces/#{other_ws.id}/qa-runs/#{run.id}/captures/home.png").status ==
               404
    end
  end

  describe "QaLive Sites & Sign-In tab" do
    # mix test test/factory_harness_ui_web/live/qa_live_test.exs --only qa_session_log
    @tag :qa_session_log
    test "LiveView parameter logging redacts the submitted browser session" do
      params = %{"storage_state" => ~s({"cookies":[{"name":"sid","value":"example"}]})}
      assert Phoenix.Logger.filter_values(params) == %{"storage_state" => "[FILTERED]"}
    end

    test "registers site, rejects invalid origin, encrypts auth session, checks sign-in, and clears auth",
         %{conn: conn, ws: ws} do
      Application.put_env(:factory_harness_ui, :qa_sign_in_probe_opts,
        probe_fun: fn _url, true -> {:ok, :valid} end
      )

      {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/qa?tab=sites")
      refute html =~ ~r/\sstyle=/i
      assert has_element?(view, "#qa-sites-empty")

      view |> element("#open-new-site-btn") |> render_click()
      assert has_element?(view, "#qa-new-site-modal")

      # Dangerous origin rejected
      view
      |> form("#qa-new-site-form", %{
        "site" => %{
          "slug" => "bad-site",
          "name" => "Bad Site",
          "base_url" => "file:///etc/passwd",
          "health_path" => "/"
        }
      })
      |> render_submit()

      assert has_element?(view, "#qa-site-modal-error")

      # Valid localhost site succeeds
      view
      |> form("#qa-new-site-form", %{
        "site" => %{
          "slug" => "local-dev",
          "name" => "Local Dev",
          "base_url" => "http://localhost:4000",
          "health_path" => "/health",
          "repository" => "app"
        }
      })
      |> render_submit()

      refute has_element?(view, "#qa-new-site-modal")
      [site] = Qa.list_sites(ws.id)
      assert has_element?(view, "#qa-site-card-#{site.id}")

      # Save encrypted auth session
      view |> element("#open-auth-modal-#{site.id}") |> render_click()
      assert has_element?(view, "#qa-auth-modal")

      view
      |> form("#qa-auth-session-form", %{
        "storage_state" => ~s({"cookies":[{"name":"sid","value":"secret-123"}],"origins":[]})
      })
      |> render_submit()

      refute has_element?(view, "#qa-auth-modal")
      assert Qa.auth_profile_exists?(site)

      # Check sign-in
      view |> element("#check-sign-in-#{site.id}") |> render_click()
      assert render(view) =~ "auth: valid"

      # Clear auth
      view |> element("#clear-auth-#{site.id}") |> render_click()
      refute Qa.auth_profile_exists?(site)
    end
  end

  describe "QaLive Suites & Triage tab, SVG pins, and Spec/Epic handoffs" do
    test "a direct link to a missing run carries an error through the redirect", %{
      conn: conn,
      ws: ws
    } do
      conn = get(conn, ~p"/workspaces/#{ws.id}/qa/runs/999")
      assert redirected_to(conn) == ~p"/workspaces/#{ws.id}/qa"
      assert is_binary(Phoenix.Flash.get(conn.assigns.flash, :error))
    end

    # mix test test/factory_harness_ui_web/live/qa_live_test.exs --only qa_screen_binding
    @tag :qa_screen_binding
    test "creating a suite binds the scenario to its screen and retains other coverage",
         %{conn: conn, ws: ws} do
      {:ok, _site} =
        Qa.create_site(ws, %{slug: "app", name: "App", base_url: "http://localhost:4000"})

      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/qa")
      view |> element("#open-new-suite-btn") |> render_click()

      view
      |> form("#qa-new-suite-form", %{
        "suite" => %{
          "slug" => "signup",
          "title" => "Signup",
          "surface_ids" => "SCRN-001",
          "scenario_screen_id" => "SCRN-002"
        }
      })
      |> render_submit()

      suite = Qa.get_suite_by_slug(ws, "signup")
      assert [%{"screen_id" => "SCRN-002"}] = suite.scenarios_json
      assert Enum.sort(suite.surface_ids_json) == ["SCRN-001", "SCRN-002"]
    end

    test "renders KPIs, SVG verified pins, inspector tabs, Spec vs Epic handoffs, and read-only guard",
         %{conn: conn, ws: ws} do
      {:ok, _} =
        Journeys.upsert_surface(ws, %{
          "screen_id" => "SCRN-001",
          "slug" => "pricing",
          "name" => "Pricing",
          "repository" => "marketing",
          "route_pattern" => "/pricing",
          "implementation_status" => "live"
        })

      {:ok, _} =
        Journeys.upsert_surface(ws, %{
          "screen_id" => "SCRN-002",
          "slug" => "signup",
          "name" => "Sign Up",
          "repository" => "app",
          "route_pattern" => "/signup",
          "implementation_status" => "live"
        })

      {:ok, _} =
        Journeys.upsert_surface(ws, %{
          "screen_id" => "SCRN-003",
          "slug" => "settings",
          "name" => "Settings",
          "repository" => "app",
          "route_pattern" => "/settings",
          "implementation_status" => "live"
        })

      {:ok, _} =
        Journeys.upsert_journey(ws, %{
          "journey_id" => "JRNY-001",
          "slug" => "trial-signup",
          "title" => "Trial Signup",
          "status" => "live",
          "steps" => [
            %{"order" => 1, "id" => "s1", "screen_id" => "SCRN-001", "trigger_cta" => "Start"},
            %{"order" => 2, "id" => "s2", "screen_id" => "SCRN-002"}
          ]
        })

      {:ok, site} =
        Qa.create_site(ws, %{
          slug: "app-dev",
          name: "App Dev",
          base_url: "http://localhost:4000",
          repository: "app"
        })

      {:ok, suite} =
        Qa.create_suite(ws, %{
          site_id: site.id,
          slug: "signup-e2e",
          title: "Signup E2E",
          journey_id: "JRNY-001",
          surface_ids_json: ["SCRN-001", "SCRN-002", "SCRN-003"],
          include_in_verification: true,
          scenarios_json: [
            %{
              "id" => "seam-step",
              "name" => "Signup handoff",
              "route" => "/signup",
              "screen_id" => "SCRN-002"
            },
            %{
              "id" => "settings-step",
              "name" => "Settings form",
              "route" => "/settings",
              "screen_id" => "SCRN-003"
            }
          ]
        })

      {:ok, run} =
        Qa.create_run(ws, suite, %{
          status: "failed",
          open_p1_count: 2,
          pillars_summary_json: %{
            "functional" => %{"pass" => 1, "fail" => 1, "unassessed" => 0, "error" => 0},
            "visual" => %{"pass" => 0, "fail" => 1, "unassessed" => 1, "error" => 0},
            "console" => %{"pass" => 1, "fail" => 1, "unassessed" => 0, "error" => 0},
            "a11y" => %{"pass" => 2, "fail" => 0, "unassessed" => 0, "error" => 0}
          }
        })

      {:ok, _} =
        Qa.record_scenario_result(run, %{
          scenario_id: "seam-step",
          title: "Signup handoff",
          screen_id: "SCRN-002",
          route: "/signup",
          status: "fail",
          capture_rel_path: "captures/signup.png",
          capture_width: 1280,
          capture_height: 800,
          pillars_json: %{
            "functional" => %{"state" => "pass", "reason" => "200 OK"},
            "visual" => %{
              "state" => "fail",
              "verified" => true,
              "pins_source" => "parity",
              "capture" => "captures/signup.png",
              "reason" => "Primary CTA clipped"
            },
            "console" => %{"state" => "fail", "reason" => "1 error"},
            "a11y" => %{"state" => "pass", "reason" => "OK"}
          },
          pins_json: [
            %{
              "number" => 1,
              "x" => 320,
              "y" => 180,
              "severity" => "p1",
              "label" => "Clipped CTA"
            },
            %{
              "number" => 2,
              "x" => 9999,
              "y" => 10,
              "severity" => "p1",
              "label" => "Out of bounds"
            }
          ],
          console_errors_json: [
            %{"kind" => "console", "message" => "TypeError: plan is undefined"}
          ],
          failure_group_key: "console:typeerror-plan-is-undefined"
        })

      {:ok, _} =
        Qa.record_scenario_result(run, %{
          scenario_id: "settings-step",
          title: "Settings form",
          screen_id: "SCRN-003",
          route: "/settings",
          status: "fail",
          pillars_json: %{
            "functional" => %{"state" => "fail", "reason" => "HTTP 500"}
          },
          failure_group_key: "route:/settings:functional"
        })

      {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/qa")
      refute html =~ ~r/\sstyle=/i
      assert html =~ "Signup E2E"
      assert html =~ "Q2 Gate"
      assert has_element?(view, "#qa-kpi-open-p1s", "2")
      assert has_element?(view, "#qa-failure-triage-summary", "Primary CTA clipped")
      assert has_element?(view, "#qa-failure-triage-summary", "TypeError: plan is undefined")

      # Verified pin SVG renders ONLY the in-bounds pin (x=320, y=180), dropping x=9999
      assert has_element?(view, "#qa-verified-pins-svg")
      assert html =~ ~s(viewBox="0 0 1280 800")
      assert html =~ ~s(cx="320")
      refute html =~ ~s(cx="9999")

      # Toggle pins off/on
      view |> element("#qa-toggle-pins-btn") |> render_click()
      refute has_element?(view, "#qa-verified-pins-svg")
      view |> element("#qa-toggle-pins-btn") |> render_click()
      assert has_element?(view, "#qa-verified-pins-svg")

      # Switch inspector tabs
      view |> element("#qa-inspector-tab-console") |> render_click()
      assert render(view) =~ "TypeError: plan is undefined"

      view |> element("#qa-inspector-tab-context") |> render_click()
      assert render(view) =~ "JRNY-001"

      # Cross-repo seam CTA says "Fix failure → Create Epic" and navigates to Epic
      assert has_element?(view, "#qa-spawn-fix-btn", "Create Epic")

      assert {:error, {:live_redirect, %{to: epic_path}}} =
               view |> element("#qa-spawn-fix-btn") |> render_click()

      assert epic_path =~ "/workspaces/#{ws.id}/epics/"

      # Single-repo scenario (SCRN-003) CTA says "Create Spec"
      {:ok, view2, _} =
        live(conn, ~p"/workspaces/#{ws.id}/qa/runs/#{run.id}?scenario=settings-step")

      assert has_element?(view2, "#qa-spawn-fix-btn", "Create Spec")

      # Read-only downgrade blocks mutation after mount
      Repo.update!(
        Ecto.Changeset.change(ws,
          sync_mode: "linked",
          cloud_user_id: "u-1",
          cloud_role: "viewer"
        )
      )

      blocked_html = view2 |> element("#qa-spawn-fix-btn") |> render_click()
      assert blocked_html =~ "read-only"
      refute has_element?(view2, "#flash-group")
      assert has_element?(view2, "button[phx-click=dismiss_notice]")
      view2 |> element("button[phx-click=dismiss_notice]") |> render_click()
      refute has_element?(view2, "button[phx-click=dismiss_notice]")
    end

    test "Concept A shell: native PAL 3-column navigation, zero flash toasts, strict CSP, and single h1/CTA",
         %{conn: conn, ws: ws} do
      repo_path = List.first(ws.repo_paths)
      {:ok, _epic} = Epics.create_epic(ws, %{title: "QA Rollout", slug: "qa-rollout"})

      {:ok, active_thread} =
        Threads.create_thread(ws, %{
          title: "Checkout Triage",
          slug: "checkout-triage",
          thread_type: "spec",
          repo_path: repo_path
        })

      {:ok, finished_thread} =
        Threads.create_thread(ws, %{
          title: "Fixed Auth",
          slug: "fixed-auth",
          thread_type: "spec",
          status: "merged",
          repo_path: repo_path
        })

      # Empty suites state
      {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/qa")
      refute html =~ ~r/\sstyle=/i
      refute has_element?(view, "#flash-group")

      assert has_element?(
               view,
               "nav[aria-label='Workspaces'] a[href='/models?workspace_id=#{ws.id}']"
             )

      assert has_element?(
               view,
               "nav[aria-label='Workspaces'] a[href='/accounts?workspace_id=#{ws.id}']"
             )

      assert has_element?(
               view,
               "nav[aria-label='Workspaces'] a#rail-qa[href='/workspaces/#{ws.id}/qa'][aria-current='page']"
             )

      assert has_element?(
               view,
               "nav[aria-label='Workspaces'] a#rail-journeys[href='/workspaces/#{ws.id}/journeys']"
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

      assert_single_h1_and_cta(html)

      # Empty sites state
      {:ok, sites_view, sites_html} = live(conn, ~p"/workspaces/#{ws.id}/qa?tab=sites")
      refute sites_html =~ ~r/\sstyle=/i
      refute has_element?(sites_view, "#flash-group")
      assert_single_h1_and_cta(sites_html)

      # Populated failing run -> Fix failure button owns the sole solid primary CTA
      {:ok, site} =
        Qa.create_site(ws, %{slug: "app", name: "App", base_url: "http://localhost:4000"})

      {:ok, suite} =
        Qa.create_suite(ws, %{
          site_id: site.id,
          slug: "checkout",
          title: "Checkout",
          scenarios_json: [%{"id" => "s1", "name" => "Summary", "route" => "/checkout"}]
        })

      {:ok, run} = Qa.create_run(ws, suite, %{status: "failed", open_p1_count: 1})

      {:ok, _} =
        Qa.record_scenario_result(run, %{
          scenario_id: "s1",
          title: "Summary",
          route: "/checkout",
          status: "fail",
          pillars_json: %{"functional" => %{"state" => "fail", "reason" => "HTTP 500"}}
        })

      {:ok, fail_view, fail_html} = live(conn, ~p"/workspaces/#{ws.id}/qa")
      refute fail_html =~ ~r/\sstyle=/i
      refute has_element?(fail_view, "#flash-group")
      assert_single_h1_and_cta(fail_html)
    end

    test "links QA sites and suites directly to their bound Frozen Data revision", %{
      conn: conn,
      ws: ws
    } do
      ref = "frozen:orders-seed@0123456789abcdef"

      {:ok, site} =
        Qa.create_site(ws, %{
          slug: "orders-app",
          name: "Orders App",
          base_url: "http://localhost:4000",
          frozen_dataset_ref: ref
        })

      {:ok, suite} =
        Qa.create_suite(ws, %{
          site_id: site.id,
          slug: "orders-smoke",
          title: "Orders Smoke",
          frozen_dataset_ref: ref,
          scenarios_json: [%{"id" => "s1", "name" => "Orders list", "route" => "/orders"}]
        })

      {:ok, run} = Qa.create_run(ws, suite, %{status: "passed", open_p1_count: 0})

      {:ok, _} =
        Qa.record_scenario_result(run, %{
          scenario_id: "s1",
          title: "Orders list",
          route: "/orders",
          status: "pass"
        })

      expected_href = "/workspaces/#{ws.id}/frozen-data/orders-seed?revision=0123456789abcdef"

      {:ok, sites_view, _} = live(conn, ~p"/workspaces/#{ws.id}/qa?tab=sites")
      assert has_element?(sites_view, "#qa-site-card-#{site.id} a[href='#{expected_href}']")

      {:ok, suites_view, _} = live(conn, ~p"/workspaces/#{ws.id}/qa")
      assert has_element?(suites_view, "#qa-suite-frozen-link[href='#{expected_href}']")
    end
  end

  defp assert_single_h1_and_cta(html) do
    doc = LazyHTML.from_fragment(html)
    assert length(Enum.to_list(LazyHTML.query(doc, "h1"))) == 1
    assert length(Enum.to_list(LazyHTML.query(doc, "button.bg-cta.text-white"))) <= 1
  end
end
