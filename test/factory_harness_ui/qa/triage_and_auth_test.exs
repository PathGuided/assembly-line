defmodule FactoryHarnessUi.Qa.TriageAndAuthTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{Qa, Repo, Secret, Workspaces}
  alias FactoryHarnessUi.Qa.{AuthProfile, Site, Triage}

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    repo_dir = Path.join(root, "app")
    creds_dir = Path.join(root, "creds")
    File.mkdir_p!(repo_dir)
    File.mkdir_p!(creds_dir)

    prev_creds = Application.get_env(:factory_harness_ui, :credentials_dir)
    Application.put_env(:factory_harness_ui, :credentials_dir, creds_dir)

    on_exit(fn ->
      if prev_creds == nil,
        do: Application.delete_env(:factory_harness_ui, :credentials_dir),
        else: Application.put_env(:factory_harness_ui, :credentials_dir, prev_creds)
    end)

    {:ok, ws} = Workspaces.create_workspace(%{name: "QA Lab", repo_paths: [repo_dir]})
    {:ok, other_ws} = Workspaces.create_workspace(%{name: "Foreign Lab", repo_paths: [repo_dir]})

    %{ws: ws, other_ws: other_ws, creds_dir: creds_dir, root: root}
  end

  defp fixture_run(ws) do
    {:ok, site} =
      Qa.create_site(ws, %{slug: "app", name: "App", base_url: "http://localhost:4000"})

    {:ok, suite} = Qa.create_suite(ws, %{site_id: site.id, slug: "checkout", title: "Checkout"})
    {:ok, run} = Qa.create_run(ws, suite)
    {site, suite, run}
  end

  defp links(ws, root) do
    alias FactoryHarnessUi.Threads
    {:ok, thread} = Threads.ensure_general_thread(ws)
    {:ok, run} = Threads.create_run(thread, %{run_dir: root, repo_path: root, status: "working"})
    verification = Repo.insert!(%Threads.Verification{thread_id: thread.id, run_id: run.id})

    frozen =
      Repo.insert!(%FactoryHarnessUi.FrozenData.Run{
        workspace_id: ws.id,
        dataset_id: "demo",
        revision: "one",
        format: "sqlite",
        engine: "sqlite_clone",
        status: "stopped"
      })

    %{verification_id: verification.id, frozen_run_id: frozen.id}
  end

  test "run updates and scenario writes recheck the workspace role", %{ws: ws} do
    {_, _, run} = fixture_run(ws)

    Repo.update!(
      Ecto.Changeset.change(ws, sync_mode: "linked", cloud_user_id: "u-1", cloud_role: "viewer")
    )

    assert {:error, :read_only} = Qa.update_run(run, %{status: "running"})

    assert {:error, :read_only} =
             Qa.record_scenario_result(run, %{scenario_id: "cart", title: "Cart"})

    assert %{status: "queued", scenario_results: []} = Qa.get_run(ws, run.id)
  end

  test "related records must belong to the run workspace", %{ws: ws, other_ws: other, root: root} do
    {_, suite, run} = fixture_run(ws)
    local = links(ws, root)
    foreign = links(other, root)
    assert {:ok, linked} = Qa.update_run(run, local)
    assert linked.verification_id == local.verification_id
    assert linked.frozen_run_id == local.frozen_run_id

    for {field, id} <- foreign do
      assert {:error, _} = Qa.create_run(ws, suite, %{field => id})
      assert {:error, _} = Qa.update_run(run, %{to_string(field) => to_string(id)})
    end
  end

  test "new runs follow the current suite while old runs retain their site", %{ws: ws} do
    {original, suite, run} = fixture_run(ws)

    {:ok, next} =
      Qa.create_site(ws, %{slug: "next", name: "Next", base_url: "http://localhost:5000"})

    {:ok, _} = Qa.update_suite(ws, suite, %{site_id: next.id})
    assert {:ok, fresh} = Qa.create_run(ws, suite)
    assert fresh.site_id == next.id
    assert {:ok, updated} = Qa.update_run(run, %{"site_id" => next.id, "status" => "running"})
    assert updated.site_id == original.id
    {:ok, _} = Qa.delete_site(ws, next)
    assert {:error, _} = Qa.update_site(ws, next, %{name: "New"})
    assert {:error, _} = Qa.delete_suite(ws, suite)
    assert {:error, _} = Qa.create_run(ws, suite)
    assert {:error, _} = Qa.record_scenario_result(run, %{scenario_id: "cart", title: "Cart"})
  end

  test "null values for required fields return changeset errors", %{ws: ws} do
    {_, suite, run} = fixture_run(ws)

    for key <- [:scenarios_json, :surface_ids_json, :include_in_verification] do
      assert {:error, %Ecto.Changeset{}} = Qa.update_suite(ws, suite, %{key => nil})
    end

    assert {:error, %Ecto.Changeset{}} = Qa.update_run(run, %{open_p1_count: nil})

    assert {:error, %Ecto.Changeset{}} =
             Qa.record_scenario_result(run, %{scenario_id: "cart", title: "Cart", pins_json: nil})
  end

  test "failed profile changes preserve both the saved file and current status", %{ws: ws} do
    {site, _, _} = fixture_run(ws)
    data = %{"cookies" => [], "origins" => []}
    {:ok, _} = Qa.put_auth_profile(ws, site, data)
    path = AuthProfile.profile_path(site)
    before = File.read!(path)
    assert {:error, _} = Qa.put_auth_profile(ws, site, data, status: "unknown")
    assert File.read!(path) == before
    File.rename!(path, path <> ".saved")
    File.mkdir!(path)
    assert {:error, _} = Qa.delete_auth_profile(ws, site)
    assert {:error, _} = Qa.delete_site(ws, site)
    assert Qa.get_site(ws, site.id).auth_profile_status == "valid"
    File.rmdir!(path)
    File.rename!(path <> ".saved", path)
    assert {:ok, _} = Qa.delete_site(ws, site)
    refute File.exists?(path)
    assert {:error, _} = Qa.put_auth_profile(ws, site, data)
    refute File.exists?(path)
  end

  test "sign-in checks use current site settings and discard a stale probe", %{ws: ws} do
    {site, _, _} = fixture_run(ws)
    {:ok, _} = Qa.put_auth_profile(ws, site, %{"cookies" => [], "origins" => []})
    {:ok, _} = Qa.update_site(ws, site, %{health_path: "/new"})

    probe = fn "http://localhost:4000/new", true ->
      {:ok, _} = Qa.delete_auth_profile(ws, site)
      {:ok, :valid}
    end

    assert {:error, :site_changed} = Qa.check_site_sign_in(ws, site, probe_fun: probe)
    assert Qa.get_site(ws, site.id).auth_profile_status == "none"
  end

  test "error takes precedence over failures and incomplete runs contribute no P1s" do
    errored = %{"status" => "fail", "pillars" => %{"console" => "error"}}
    assert %{status: "error", open_p1_count: 0} = Triage.summarize_run([errored])

    assert %{status: "error", open_p1_count: 0} =
             Triage.summarize_run([%{status: "fail"}, %{status: "error"}])
  end

  test "selection accepts partial maps and failure summaries respect UTF-8 byte limits" do
    rows = [%{scenario_id: "cart", status: "fail", route: "/" <> String.duplicate("界", 200)}]
    assert %{scenario_id: "cart"} = Triage.scenario_selection(rows, %{})
    assert %{"scenario_id" => "cart"} = Triage.scenario_selection(rows, %{"scenario_id" => "old"})
    assert [group] = Triage.group_failures(rows)
    assert String.valid?(group.key) and byte_size(group.key) <= 96
    assert String.valid?(group.summary) and byte_size(group.summary) <= 160
  end

  defp fake_png(width, height) do
    <<137, 80, 78, 71, 13, 10, 26, 10, 13::unsigned-big-32, "IHDR", width::unsigned-big-32,
      height::unsigned-big-32, 8, 2, 0, 0, 0, 0::32>>
  end

  describe "Qa.Triage pure 4-pillar grading & honest :unassessed" do
    test "returns :pass only when all required pillars explicitly pass" do
      res =
        Triage.grade_pillars(%{
          "functional" => %{"state" => "pass"},
          "visual" => %{"state" => "pass"},
          "console" => %{"state" => "pass"},
          "a11y" => %{"state" => "pass"}
        })

      assert res.status == :pass
      assert res.failing_pillars == []
      assert res.unassessed_pillars == []
    end

    test "coerces missing or skipped required pillars to :unassessed, never :pass" do
      res =
        Triage.grade_pillars(%{
          "functional" => %{"state" => "pass"},
          "visual" => %{"state" => "skipped"},
          "console" => %{"state" => "pass"}
        })

      assert res.status == :unassessed
      assert Enum.sort(res.unassessed_pillars) == [:a11y, :visual]
    end

    test "failing pillar takes precedence over unassessed; error takes precedence over fail" do
      fail_res =
        Triage.grade_pillars(%{
          functional: :fail,
          visual: :unassessed
        })

      assert fail_res.status == :fail
      assert fail_res.failing_pillars == [:functional]

      err_res =
        Triage.grade_pillars(%{
          functional: :fail,
          console: :error
        })

      assert err_res.status == :error
    end

    test "summarize_run marks empty runs :unassessed and counts open_p1_count strictly on completed runs" do
      assert Triage.summarize_run([]).status == "unassessed"

      summary =
        Triage.summarize_run([
          %{
            status: "pass",
            pillars_json: %{
              "functional" => %{"state" => "pass"},
              "visual" => %{"state" => "pass"},
              "console" => %{"state" => "pass"},
              "a11y" => %{"state" => "pass"}
            }
          },
          %{
            status: "fail",
            pillars_json: %{
              "functional" => %{"state" => "pass"},
              "visual" => %{"state" => "fail"},
              "console" => %{"state" => "pass"},
              "a11y" => %{"state" => "pass"}
            }
          }
        ])

      assert summary.status == "failed"
      assert summary.open_p1_count == 1
      assert summary.pillars_summary["visual"]["fail"] == 1

      # Active or cancelled runs must not contribute to open_p1_count
      assert Triage.open_p1_count([
               %{status: "failed", open_p1_count: 3},
               %{status: "running", open_p1_count: 5},
               %{status: "cancelled", open_p1_count: 2},
               %{status: "error", open_p1_count: 4}
             ]) == 3
    end
  end

  describe "Qa.Triage PNG IHDR parser & verified_pins/2" do
    test "parses valid PNG IHDR dimensions and rejects non-PNG bytes" do
      assert {:ok, {1440, 900}} = Triage.png_dimensions(fake_png(1440, 900))
      assert :error = Triage.png_dimensions(binary_part(fake_png(1440, 900), 0, 24))
      assert :error = Triage.png_dimensions("not a png")
      assert :error = Triage.png_dimensions(fake_png(0, 900))
    end

    test "admits only verified, exact-capture-bound, in-bounds pins and drops all others" do
      preview = %{name: "captures/checkout.png", width: 1280, height: 720}

      detail = %{
        selected_capture: "captures/checkout.png",
        capture_selection: :full,
        pillars: %{
          visual: %{
            state: :fail,
            verified: true,
            pins_source: "parity",
            capture: "captures/checkout.png",
            defects: [
              %{number: 1, x: 100, y: 200, severity: "p1", label: "Clipped CTA"},
              %{number: 2, x: 1280, y: 100, severity: "p1", label: "Out of width"},
              %{number: 3, x: -1, y: 50, severity: "p2", label: "Negative x"},
              %{number: 4, x: 640, y: 720, severity: "p1", label: "Out of height"}
            ]
          }
        }
      }

      assert [%{number: 1, x: 100, y: 200, severity: "p1", label: "Clipped CTA"}] =
               Triage.verified_pins(detail, preview)

      # Unverified grade -> []
      assert [] ==
               Triage.verified_pins(
                 put_in(detail, [:pillars, :visual, :verified], false),
                 preview
               )

      # see-report source -> []
      assert [] ==
               Triage.verified_pins(
                 put_in(detail, [:pillars, :visual, :pins_source], "see-report"),
                 preview
               )

      # Mismatched capture filename -> []
      assert [] ==
               Triage.verified_pins(
                 put_in(detail, [:pillars, :visual, :capture], "captures/other.png"),
                 preview
               )

      sheet = %{detail | capture_selection: :contact_sheet} |> Jason.encode!() |> Jason.decode!()
      assert [] == Triage.verified_pins(sheet, preview)

      # Contact sheet preview -> []
      assert [] ==
               Triage.verified_pins(Map.put(detail, :capture_selection, :contact_sheet), preview)
    end
  end

  describe "Qa.Triage focal ordering & failure grouping" do
    test "orders failing suites first and groups failures deterministically up to cap 20" do
      entries = [
        %{id: 1, slug: "alpha", latest_run: %{id: 10, status: "passed"}},
        %{id: 2, slug: "beta", latest_run: %{id: 11, status: "failed"}},
        %{id: 3, slug: "gamma", latest_run: %{id: 12, status: "unassessed"}},
        %{id: 4, slug: "delta", latest_run: nil}
      ]

      assert [2, 3, 1, 4] == entries |> Triage.order_suites() |> Enum.map(& &1.id)
      assert %{suite_id: 2, run_id: 11, scenario_id: nil} = Triage.focal_selection(entries)

      rows = [
        %{
          scenario_id: "s1",
          title: "Checkout",
          status: "fail",
          route: "/orders/123",
          console_errors_json: [%{"status" => 500, "url" => "https://app.test/api/orders/987"}]
        },
        %{
          scenario_id: "s2",
          title: "Order detail",
          status: "fail",
          route: "/orders/456",
          console_errors_json: [%{"status" => 500, "url" => "https://app.test/api/orders/555"}]
        },
        %{scenario_id: "s3", title: "Home", status: "pass", route: "/"}
      ]

      [group] = Triage.group_failures(rows)
      assert group.key == "http:500:/api/orders/:id"
      assert group.count == 2
      assert Enum.map(group.scenarios, & &1.scenario_id) == ["s1", "s2"]
    end
  end

  describe "Qa.Site origin validation, CRUD & read-only gating" do
    test "accepts loopback http and https origins and refuses dangerous schemes/hosts", %{ws: ws} do
      assert {:ok, "http://localhost:4000"} = Site.validate_origin("http://localhost:4000/")
      assert {:ok, "http://127.0.0.1:5173"} = Site.validate_origin("http://127.0.0.1:5173")

      assert {:ok, "https://staging.example.com"} =
               Site.validate_origin("https://staging.example.com/")

      for bad <- [
            "file:///etc/passwd",
            "javascript:alert(1)",
            "http://example.com",
            "https://user:pass@example.com",
            "https://169.254.169.254",
            "https://metadata.google.internal",
            "http://0.0.0.0:4000",
            "https://example.com?foo=bar"
          ] do
        assert {:error, _} = Site.validate_origin(bad), "expected #{bad} to be rejected"
      end

      assert {:ok, site} =
               Qa.create_site(ws, %{
                 slug: "local-dev",
                 name: "Local Dev",
                 base_url: "http://localhost:4000/",
                 health_path: "/healthz"
               })

      assert site.base_url == "http://localhost:4000"
      assert site.auth_profile_status == "none"

      # Suite creation validates SCRN/JRNY ids and site workspace ownership
      assert {:ok, suite} =
               Qa.create_suite(ws, %{
                 site_id: site.id,
                 slug: "checkout-e2e",
                 title: "Checkout E2E",
                 journey_id: "JRNY-001",
                 surface_ids_json: ["SCRN-001", "SCRN-002"],
                 include_in_verification: true,
                 scenarios_json: [
                   %{
                     "id" => "cart",
                     "name" => "Cart loads",
                     "route" => "/cart",
                     "screen_id" => "SCRN-001"
                   }
                 ]
               })

      assert [%{id: suite_id}] = Qa.list_verification_suites(ws, ["SCRN-002"])
      assert suite_id == suite.id
      assert [] == Qa.list_verification_suites(ws, ["SCRN-999"])
    end

    test "enforces read-only workspace check and cross-workspace ownership", %{
      ws: ws,
      other_ws: other_ws
    } do
      {:ok, site} =
        Qa.create_site(ws, %{slug: "app", name: "App", base_url: "https://app.example.com"})

      # Foreign workspace cannot attach a suite to another workspace's site
      assert {:error, :site_not_found} =
               Qa.create_suite(other_ws, %{site_id: site.id, slug: "hijack", title: "Hijack"})

      # Downgrade ws to read-only linked viewer
      Repo.update!(
        Ecto.Changeset.change(ws,
          sync_mode: "linked",
          cloud_user_id: "u-1",
          cloud_role: "viewer"
        )
      )

      assert {:error, :read_only} =
               Qa.create_site(ws, %{
                 slug: "blocked",
                 name: "Blocked",
                 base_url: "http://localhost:4000"
               })

      assert {:error, :read_only} =
               Qa.put_auth_profile(ws, site, %{"cookies" => [], "origins" => []})
    end
  end

  describe "Qa.AuthProfile encrypted LocalVault storage & ephemeral temp file" do
    test "encrypts with AAD binding, refuses symlinks, decrypts to 0600 temp file and cleans up on crash",
         %{ws: ws, other_ws: other_ws, creds_dir: creds_dir} do
      {:ok, site} =
        Qa.create_site(ws, %{
          slug: "staging",
          name: "Staging",
          base_url: "https://staging.example.com",
          health_path: "/dashboard"
        })

      payload = %{
        "cookies" => [%{"name" => "session_id", "value" => "super-secret-cookie-xyz"}],
        "origins" => []
      }

      assert {:ok, updated} = Qa.put_auth_profile(ws, site, payload)
      assert updated.auth_profile_status == "valid"
      assert Qa.auth_profile_exists?(updated)

      # On-disk file is encrypted (no plaintext cookie value) and mode 0600
      path = AuthProfile.profile_path(updated, credentials_dir: creds_dir)
      raw = File.read!(path)
      refute raw =~ "super-secret-cookie-xyz"
      assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o600

      # Wrong workspace cannot decrypt (AAD + workspace check)
      assert {:error, :workspace_mismatch} = Qa.load_auth_profile(other_ws, updated)

      # Proper workspace decrypts into opaque %Secret{}
      assert {:ok, %Secret{} = secret} = Qa.load_auth_profile(ws, updated)
      assert Secret.expose(secret) =~ "super-secret-cookie-xyz"

      # Ephemeral temp file has 0600 permissions and is deleted even when callback raises
      captured_path =
        try do
          Qa.with_ephemeral_auth_profile(ws, updated, [], fn tmp_file ->
            assert File.regular?(tmp_file)
            assert Bitwise.band(File.stat!(tmp_file).mode, 0o777) == 0o600
            assert File.read!(tmp_file) =~ "super-secret-cookie-xyz"
            send(self(), {:tmp_path, tmp_file})
            raise "boom"
          end)
        rescue
          RuntimeError ->
            assert_receive {:tmp_path, p}
            p
        end

      refute File.exists?(captured_path)
      refute File.exists?(Path.dirname(captured_path))

      # Non-destructive check_sign_in updates status cleanly
      assert {:ok, %{status: "expired", site: checked}} =
               Qa.check_site_sign_in(ws, updated, probe_fun: fn _url, true -> {:ok, :expired} end)

      assert checked.auth_profile_status == "expired"

      # Delete removes encrypted file and resets status
      assert {:ok, cleared} = Qa.delete_auth_profile(ws, checked)
      assert cleared.auth_profile_status == "none"
      refute File.exists?(path)

      # Symlink at profile path is refused
      target = Path.join(creds_dir, "decoy.json")
      File.write!(target, "{}")
      File.ln_s!(target, path)
      assert {:error, :unsafe_path} = Qa.put_auth_profile(ws, cleared, payload)

      # Deleting a workspace removes its sites' encrypted auth files on disk
      File.rm!(path)
      assert {:ok, _} = Qa.put_auth_profile(ws, cleared, payload)
      assert File.regular?(path)
      assert {:ok, _} = Workspaces.delete_workspace(ws)
      refute File.exists?(path)
    end
  end
end
