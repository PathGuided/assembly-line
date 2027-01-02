defmodule FactoryHarnessUiWeb.ProviderUsageCapsuleTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{ProviderUsage, Workspaces}
  alias FactoryHarnessUi.ProviderUsage.Entry
  alias FactoryHarnessUiWeb.ProviderUsageCapsule

  @fixed_now ~U[2027-01-02 12:00:00Z]

  defp sample_entries do
    [
      %Entry{
        id: :claude,
        short_label: "Claude",
        label: "Claude Code",
        health: :ok,
        percent_remaining: 95,
        headline: "95% left",
        detail: "5h session resets in 50m · Weekly 91% left",
        updated_at: @fixed_now
      },
      %Entry{
        id: :codex,
        short_label: "Codex",
        label: "Codex",
        health: :warn,
        percent_remaining: 34,
        headline: "34% left",
        detail: "Session 61% left · Weekly resets in 3d 4h",
        updated_at: @fixed_now
      },
      %Entry{
        id: :openrouter,
        short_label: "OpenRouter",
        label: "OpenRouter",
        health: :ok,
        percent_remaining: nil,
        headline: "$19.30 credit",
        detail: "$5.80 spent this week · Prepaid balance",
        updated_at: @fixed_now
      },
      %Entry{
        id: :deepseek,
        short_label: "DeepSeek",
        label: "DeepSeek",
        health: :low,
        percent_remaining: nil,
        headline: "$0.75 credit",
        detail: "Prepaid balance",
        updated_at: @fixed_now
      }
    ]
  end

  describe "ProviderUsageCapsule component rendering" do
    test "renders quiet link to /accounts with zero fake data when 0 providers are connected" do
      html =
        render_component(&ProviderUsageCapsule.provider_usage_capsule/1,
          usage: %{providers: [], updated_at: nil, refreshing: false},
          accounts_path: "/accounts",
          now: @fixed_now
        )

      refute html =~ ~r/\sstyle=/i
      assert html =~ "Connect provider"
      assert html =~ ~s(href="/accounts")
      refute html =~ "Claude"
      refute html =~ "Codex"
      refute html =~ "OpenRouter"
      refute html =~ "<progress"
      refute html =~ "data-usage-popover"
    end

    test "renders single connected provider cleanly without chip divider" do
      [claude | _] = sample_entries()

      html =
        render_component(&ProviderUsageCapsule.provider_usage_capsule/1,
          usage: %{providers: [claude], updated_at: @fixed_now, refreshing: false},
          accounts_path: "/accounts",
          now: @fixed_now
        )

      refute html =~ ~r/\sstyle=/i
      assert html =~ ~s(data-usage-chip="claude")
      assert html =~ "Claude"
      assert html =~ "Claude Code"
      assert html =~ "95% left"
      assert html =~ "5h session resets in 50m · Weekly 91% left"
      assert html =~ ~s(value="95")
      assert html =~ ~s(max="100")
      assert html =~ "usage-meter-ok"
      assert html =~ "Updated just now"
      assert html =~ ~s(href="/accounts")
      assert html =~ "Accounts &amp; keys"
      assert html =~ "Refresh"
    end

    test "renders multi-provider healthy, warning, critical, prepaid, and neutral states with strict CSP" do
      neutral_entry = %Entry{
        id: :openrouter,
        short_label: "OpenRouter",
        label: "OpenRouter",
        health: :neutral,
        percent_remaining: nil,
        headline: "Connected",
        detail: "Balance unavailable",
        updated_at: @fixed_now
      }

      entries = [
        hd(sample_entries()),
        Enum.at(sample_entries(), 1),
        neutral_entry,
        Enum.at(sample_entries(), 3)
      ]

      html =
        render_component(&ProviderUsageCapsule.provider_usage_capsule/1,
          usage: %{
            providers: entries,
            updated_at: DateTime.add(@fixed_now, -180, :second),
            refreshing: false
          },
          accounts_path: "/accounts",
          now: @fixed_now
        )

      # Strict CSP: zero inline style= anywhere
      refute html =~ ~r/\sstyle=/i

      # Chips rendered for all connected providers
      for id <- ["claude", "codex", "openrouter", "deepseek"] do
        assert html =~ ~s(data-usage-chip="#{id}")
        assert html =~ ~s(data-usage-row="#{id}")
      end

      # Health dots & semantic meter classes
      assert html =~ "bg-[#34D399]"
      assert html =~ "bg-[#F59E0B]"
      assert html =~ "bg-[#F87171]"
      assert html =~ "bg-[#94A3B8]"
      assert html =~ "usage-meter-ok"
      assert html =~ "usage-meter-warn"

      # Headlines & details
      assert html =~ "95% left"
      assert html =~ "34% left"
      assert html =~ "Connected"
      assert html =~ "Balance unavailable"
      assert html =~ "$0.75 credit"
      assert html =~ "Updated 3m ago"

      # Progress bars ONLY for percentage providers (Claude & Codex), not OpenRouter/DeepSeek
      doc = LazyHTML.from_fragment(html)
      progress_els = LazyHTML.query(doc, "progress.usage-meter")
      assert Enum.count(progress_els) == 2
    end

    test "renders stateful Refreshing button state with zero toasts" do
      html =
        render_component(&ProviderUsageCapsule.provider_usage_capsule/1,
          usage: %{providers: [hd(sample_entries())], updated_at: @fixed_now, refreshing: true},
          accounts_path: "/accounts",
          now: @fixed_now
        )

      refute html =~ ~r/\sstyle=/i
      refute html =~ "flash-group"
      assert html =~ "Refreshing…"
      assert html =~ "disabled"
    end
  end

  describe "LiveView integration via ProviderUsageHook across WorkspaceShell LiveViews" do
    @describetag :tmp_dir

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

      {:ok, ws} = Workspaces.create_workspace(%{name: "Capsule Studio", repo_paths: [repo_app]})
      %{workspace: ws}
    end

    test "ThreadLive receives @provider_usage on mount, updates live on PubSub, and handles refresh_provider_usage",
         %{conn: conn, workspace: ws} do
      {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}")
      assert html =~ ~s(id="thread-live-shell-provider-usage")
      refute html =~ "flash-group"

      # Push a live PubSub update with connected providers
      updated_snap = %{
        providers: sample_entries(),
        updated_at: @fixed_now,
        refreshing: false
      }

      Phoenix.PubSub.broadcast(
        FactoryHarnessUi.PubSub,
        ProviderUsage.topic(),
        {:provider_usage_updated, updated_snap}
      )

      updated_html = render(view)
      assert updated_html =~ ~s(data-usage-chip="claude")
      assert updated_html =~ ~s(data-usage-chip="codex")
      assert updated_html =~ ~s(data-usage-chip="openrouter")
      assert updated_html =~ "95% left"
      assert updated_html =~ "$19.30 credit"
      assert updated_html =~ ~s(href="/accounts?workspace_id=#{ws.id}")

      # Trigger refresh_provider_usage handled globally by ProviderUsageHook
      view |> element("[data-usage-refresh-btn]") |> render_click()
      # Wait for the offline ProviderUsage GenServer broadcast to complete cleanly
      _ = :sys.get_state(ProviderUsage)
      final_html = render(view)
      assert final_html =~ ~s(id="thread-live-shell-provider-usage")
    end

    test "standalone SkillsLive receives live provider usage updates and handles refresh with zero inline styles",
         %{conn: conn, workspace: ws} do
      {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/skills")
      assert html =~ ~s(id="skills-page-provider-usage")
      refute html =~ ~r/\sstyle=/i

      updated_snap = %{
        providers: Enum.take(sample_entries(), 2),
        updated_at: @fixed_now,
        refreshing: false
      }

      Phoenix.PubSub.broadcast(
        FactoryHarnessUi.PubSub,
        ProviderUsage.topic(),
        {:provider_usage_updated, updated_snap}
      )

      rendered = render(view)
      refute rendered =~ ~r/\sstyle=/i
      assert rendered =~ "Claude Code"
      assert rendered =~ "95% left"
      assert rendered =~ "Codex"
      assert rendered =~ "34% left"
      assert rendered =~ ~s(href="/accounts")

      # Refresh event is handled seamlessly by ProviderUsageHook without any SkillsLive handler
      view |> element("[data-usage-refresh-btn]") |> render_click()
      _ = :sys.get_state(ProviderUsage)
      assert has_element?(view, "#skills-page-provider-usage")
    end
  end
end
