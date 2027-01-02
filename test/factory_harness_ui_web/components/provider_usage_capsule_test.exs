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

  describe "ProviderUsageCapsule component behavior" do
    test "renders quiet link to /accounts with zero fabricated providers when 0 providers are connected" do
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

    test "renders single connected provider with progress meter, reset detail, and /accounts link" do
      [claude | _] = sample_entries()

      html =
        render_component(&ProviderUsageCapsule.provider_usage_capsule/1,
          usage: %{providers: [claude], updated_at: @fixed_now, refreshing: false},
          accounts_path: "/accounts",
          now: @fixed_now
        )

      refute html =~ ~r/\sstyle=/i
      doc = LazyHTML.from_fragment(html)

      assert Enum.count(LazyHTML.query(doc, "[data-usage-chip]")) == 1
      assert Enum.count(LazyHTML.query(doc, "[data-usage-row]")) == 1
      assert Enum.count(LazyHTML.query(doc, ~s(progress[value="95"][max="100"]))) == 1

      assert Enum.count(LazyHTML.query(doc, ~s(a[href="/accounts"][data-usage-accounts-link]))) ==
               1

      assert html =~ "Claude Code"
      assert html =~ "95% left"
      assert html =~ "5h session resets in 50m · Weekly 91% left"
      assert html =~ "Updated just now"
      assert html =~ "Refresh"
    end

    test "renders multi-provider subscription, prepaid, and neutral states with progress bars only for percentage windows" do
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

      doc = LazyHTML.from_fragment(html)

      for id <- ["claude", "codex", "openrouter", "deepseek"] do
        assert Enum.count(LazyHTML.query(doc, ~s([data-usage-chip="#{id}"]))) == 1
        assert Enum.count(LazyHTML.query(doc, ~s([data-usage-row="#{id}"]))) == 1
      end

      # Progress bars ONLY for percentage providers (Claude & Codex), never prepaid/neutral
      assert Enum.count(LazyHTML.query(doc, "progress")) == 2
      assert Enum.count(LazyHTML.query(doc, ~s(progress[value="95"][max="100"]))) == 1
      assert Enum.count(LazyHTML.query(doc, ~s(progress[value="34"][max="100"]))) == 1

      # Readouts and timestamps
      assert html =~ "95% left"
      assert html =~ "34% left"
      assert html =~ "Connected"
      assert html =~ "Balance unavailable"
      assert html =~ "$0.75 credit"
      assert html =~ "Updated 3m ago"
    end

    test "disables refresh button with inline Refreshing feedback while refreshing and renders zero toasts" do
      html =
        render_component(&ProviderUsageCapsule.provider_usage_capsule/1,
          usage: %{providers: [hd(sample_entries())], updated_at: @fixed_now, refreshing: true},
          accounts_path: "/accounts",
          now: @fixed_now
        )

      refute html =~ ~r/\sstyle=/i
      refute html =~ "flash-group"

      doc = LazyHTML.from_fragment(html)
      assert Enum.count(LazyHTML.query(doc, "button[data-usage-refresh-btn][disabled]")) == 1
      assert html =~ "Refreshing…"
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

    test "ThreadLive mounts with @provider_usage, updates live on PubSub, navigates to /accounts, and handles refresh",
         %{conn: conn, workspace: ws} do
      {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}")
      assert html =~ ~s(id="thread-live-shell-provider-usage")
      refute html =~ "flash-group"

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
      _ = :sys.get_state(ProviderUsage)
      assert has_element?(view, "#thread-live-shell-provider-usage")

      # Re-broadcast populated usage and verify clicking Accounts & keys navigates to /accounts
      Phoenix.PubSub.broadcast(
        FactoryHarnessUi.PubSub,
        ProviderUsage.topic(),
        {:provider_usage_updated, updated_snap}
      )

      _ = render(view)
      view |> element("[data-usage-accounts-link]") |> render_click()
      assert_patch(view, ~p"/accounts?workspace_id=#{ws.id}")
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
      assert rendered =~ ~s(href="/accounts?workspace_id=#{ws.id}")

      view |> element("[data-usage-refresh-btn]") |> render_click()
      _ = :sys.get_state(ProviderUsage)
      assert has_element?(view, "#skills-page-provider-usage")
    end
  end
end
