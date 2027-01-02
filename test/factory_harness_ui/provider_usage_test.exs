defmodule FactoryHarnessUi.ProviderUsageTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias FactoryHarnessUi.{Credentials, ProviderUsage}
  alias FactoryHarnessUi.ProviderUsage.Entry

  @fixed_now ~U[2027-01-02 12:00:00Z]

  setup do
    id = System.unique_integer([:positive])
    tmp_dir = Path.join(System.tmp_dir!(), "fh_provider_usage_#{id}")
    File.mkdir_p!(tmp_dir)
    creds_file = Path.join(tmp_dir, "providers.json")

    on_exit(fn -> File.rm_rf!(tmp_dir) end)

    %{
      name: :"provider_usage_test_#{id}",
      topic: "provider_usage_test_#{id}",
      tmp_dir: tmp_dir,
      creds_file: creds_file,
      credentials_opts: [
        credential_store: {:local_file, creds_file},
        get_env: fn _ -> nil end,
        pi_auth_path: Path.join(tmp_dir, "missing_auth.json"),
        pi_models_path: Path.join(tmp_dir, "missing_models.json")
      ]
    }
  end

  defp start_usage(ctx, opts \\ []) do
    defaults = [
      name: ctx.name,
      topic: ctx.topic,
      auto_refresh: false,
      offline: false,
      now_fun: fn -> @fixed_now end,
      credentials_opts: ctx.credentials_opts,
      claude_creds_reader: fn -> :signed_out end,
      claude_logged_in_fun: fn -> false end,
      codex_rpc_runner: fn _timeout -> :not_installed end
    ]

    merged = Keyword.merge(defaults, opts)
    {:ok, pid} = ProviderUsage.start_link(merged)

    on_exit(fn ->
      if Process.alive?(pid), do: Process.exit(pid, :kill)
    end)

    {pid, Keyword.fetch!(merged, :name)}
  end

  describe "health classification thresholds" do
    test "classifies remaining percentage boundaries accurately" do
      assert ProviderUsage.classify_percent_health(100) == :ok
      assert ProviderUsage.classify_percent_health(50) == :ok
      assert ProviderUsage.classify_percent_health(49) == :warn
      assert ProviderUsage.classify_percent_health(20) == :warn
      assert ProviderUsage.classify_percent_health(19) == :low
      assert ProviderUsage.classify_percent_health(0) == :low
      assert ProviderUsage.classify_percent_health(nil) == :neutral
    end

    test "classifies prepaid credit USD boundaries accurately" do
      assert ProviderUsage.classify_credit_health(14.20) == :ok
      assert ProviderUsage.classify_credit_health(5.00) == :ok
      assert ProviderUsage.classify_credit_health(4.99) == :warn
      assert ProviderUsage.classify_credit_health(1.00) == :warn
      assert ProviderUsage.classify_credit_health(0.99) == :low
      assert ProviderUsage.classify_credit_health(0.00) == :low
      assert ProviderUsage.classify_credit_health(nil) == :neutral
    end
  end

  describe "zero connected providers" do
    test "returns an empty provider list and never fabricates entries", ctx do
      {_pid, server} = start_usage(ctx)

      assert %{providers: [], updated_at: nil, refreshing: false} =
               ProviderUsage.snapshot(server)

      assert {:ok, snap} = ProviderUsage.refresh(server)
      assert snap.providers == []
      assert snap.updated_at == @fixed_now
      assert snap.refreshing == false
      assert ProviderUsage.snapshot(server) == snap
    end

    test "snapshot/1 returns default empty snapshot when server is not running" do
      assert %{providers: [], updated_at: nil, refreshing: false} =
               ProviderUsage.snapshot(:nonexistent_provider_usage_table)
    end
  end

  describe "provider normalization across healthy, warn, low, and neutral states" do
    test "normalizes Claude Code, Codex, OpenRouter, and DeepSeek together", ctx do
      assert {:ok, :local_file} =
               Credentials.put_key(
                 :openrouter,
                 "sk-or-v1-test-openrouter-secret-9999",
                 ctx.credentials_opts
               )

      assert {:ok, :local_file} =
               Credentials.put_key(
                 :deepseek,
                 "sk-deepseek-test-secret-8888",
                 ctx.credentials_opts
               )

      session_reset = DateTime.add(@fixed_now, 2 * 3600 + 14 * 60, :second)
      weekly_reset = DateTime.add(@fixed_now, 3 * 86_400 + 4 * 3600, :second)

      http_get = fn url, _headers, _timeout ->
        cond do
          url == "https://api.anthropic.com/api/oauth/usage" ->
            {:ok, 200,
             Jason.encode!(%{
               "five_hour" => %{
                 "utilization" => 22,
                 "resets_at" => DateTime.to_iso8601(session_reset)
               },
               "seven_day" => %{
                 "utilization" => 36,
                 "resets_at" => DateTime.to_iso8601(weekly_reset)
               }
             })}

          url == "https://openrouter.ai/api/v1/key" ->
            {:ok, 200, Jason.encode!(%{"data" => %{"usage_weekly" => 5.8, "usage_daily" => 1.2}})}

          url == "https://openrouter.ai/api/v1/credits" ->
            {:ok, 200,
             Jason.encode!(%{"data" => %{"total_credits" => 20.0, "total_usage" => 5.8}})}

          url == "https://api.deepseek.com/user/balance" ->
            {:ok, 200,
             Jason.encode!(%{
               "is_available" => true,
               "balance_infos" => [
                 %{
                   "currency" => "USD",
                   "total_balance" => "0.75",
                   "topped_up_balance" => "0.75",
                   "granted_balance" => "0.00"
                 }
               ]
             })}
        end
      end

      codex_rpc = fn _timeout ->
        {:ok,
         %{
           "rateLimits" => %{
             "planType" => "pro",
             "primary" => %{
               "windowDurationMins" => 300,
               "usedPercent" => 39,
               "resetsAt" => DateTime.to_unix(session_reset)
             },
             "secondary" => %{
               "windowDurationMins" => 10_080,
               "usedPercent" => 66,
               "resetsAt" => DateTime.to_unix(weekly_reset)
             }
           }
         }}
      end

      {_pid, server} =
        start_usage(ctx,
          http_get: http_get,
          claude_creds_reader: fn ->
            {:ok,
             %{
               "accessToken" => "sk-ant-oat01-super-secret-oauth-token",
               "subscriptionType" => "max",
               "expiresAt" => DateTime.to_unix(@fixed_now, :millisecond) + 3_600_000
             }}
          end,
          codex_rpc_runner: codex_rpc
        )

      assert {:ok, snap} = ProviderUsage.refresh(server)
      assert Enum.map(snap.providers, & &1.id) == [:claude, :codex, :openrouter, :deepseek]

      [claude, codex, openrouter, deepseek] = snap.providers

      assert %Entry{
               id: :claude,
               short_label: "Claude",
               label: "Claude Code",
               health: :ok,
               percent_remaining: 78,
               headline: "78% left",
               detail: "5h session resets in 2h 14m · Weekly 64% left",
               updated_at: @fixed_now
             } = claude

      # Codex weekly is 34% left (< 50%), so it drives the warn state and headline
      assert %Entry{
               id: :codex,
               short_label: "Codex",
               label: "Codex",
               health: :warn,
               percent_remaining: 34,
               headline: "34% left",
               detail: "Session 61% left · Weekly resets in 3d 4h",
               updated_at: @fixed_now
             } = codex

      assert %Entry{
               id: :openrouter,
               short_label: "OpenRouter",
               label: "OpenRouter",
               health: :ok,
               percent_remaining: nil,
               headline: "$14.20 credit",
               detail: "$5.80 spent this week · Prepaid balance",
               updated_at: @fixed_now
             } = openrouter

      assert %Entry{
               id: :deepseek,
               short_label: "DeepSeek",
               label: "DeepSeek",
               health: :low,
               percent_remaining: nil,
               headline: "$0.75 credit",
               detail: "Prepaid balance",
               updated_at: @fixed_now
             } = deepseek
    end

    test "handles Claude low quota (< 20%) and model-scoped limits[] payload", ctx do
      reset = DateTime.add(@fixed_now, 45 * 60, :second)

      http_get = fn _url, _headers, _timeout ->
        {:ok, 200,
         Jason.encode!(%{
           "limits" => [
             %{"kind" => "session", "percent" => 88, "resets_at" => DateTime.to_iso8601(reset)},
             %{"kind" => "weekly_all", "percent" => 40, "resets_at" => nil}
           ]
         })}
      end

      {_pid, server} =
        start_usage(ctx,
          http_get: http_get,
          claude_creds_reader: fn ->
            {:ok, %{"accessToken" => "sk-ant-oat01-token-abc", "subscriptionType" => "pro"}}
          end
        )

      assert {:ok, %{providers: [claude]}} = ProviderUsage.refresh(server)
      assert claude.health == :low
      assert claude.percent_remaining == 12
      assert claude.headline == "12% left"
      assert claude.detail == "5h session resets in 45m · Weekly 60% left"
    end

    test "handles tightest model-scoped weekly limit both with and without a session window",
         ctx do
      reset = DateTime.add(@fixed_now, 2 * 86_400 + 3 * 3600, :second)

      # Case 1: session == nil, only weekly_scoped limit present
      http_no_session = fn _url, _headers, _timeout ->
        {:ok, 200,
         Jason.encode!(%{
           "limits" => [
             %{
               "kind" => "weekly_scoped",
               "scope" => %{"model" => %{"display_name" => "Opus"}},
               "percent" => 82,
               "resets_at" => DateTime.to_iso8601(reset)
             }
           ]
         })}
      end

      {_pid, server1} =
        start_usage(ctx,
          name: :"#{ctx.name}_scoped_no_session",
          http_get: http_no_session,
          claude_creds_reader: fn ->
            {:ok, %{"accessToken" => "sk-ant-oat01-token-scoped-1", "subscriptionType" => "max"}}
          end
        )

      assert {:ok, %{providers: [claude1]}} = ProviderUsage.refresh(server1)
      assert claude1.health == :low
      assert claude1.percent_remaining == 18
      assert claude1.headline == "18% left"
      assert claude1.detail == "Weekly (Opus) resets in 2d 3h"

      # Case 2: session map present AND weekly_scoped is tighter (< 50%)
      http_with_session = fn _url, _headers, _timeout ->
        {:ok, 200,
         Jason.encode!(%{
           "limits" => [
             %{"kind" => "session", "percent" => 15, "resets_at" => nil},
             %{
               "kind" => "weekly_scoped",
               "scope" => %{"model" => %{"display_name" => "Sonnet"}},
               "percent" => 70,
               "resets_at" => DateTime.to_iso8601(reset)
             }
           ]
         })}
      end

      {_pid, server2} =
        start_usage(ctx,
          name: :"#{ctx.name}_scoped_with_session",
          http_get: http_with_session,
          claude_creds_reader: fn ->
            {:ok, %{"accessToken" => "sk-ant-oat01-token-scoped-2", "subscriptionType" => "max"}}
          end
        )

      assert {:ok, %{providers: [claude2]}} = ProviderUsage.refresh(server2)
      assert claude2.health == :warn
      assert claude2.percent_remaining == 30
      assert claude2.headline == "30% left"
      assert claude2.detail == "Session 85% left · Weekly (Sonnet) resets in 2d 3h"
    end

    test "does not mislabel OpenRouter key limit_remaining as prepaid credit when /credits fails",
         ctx do
      assert {:ok, :local_file} =
               Credentials.put_key(:openrouter, "sk-or-v1-restricted-key", ctx.credentials_opts)

      http_get = fn url, _headers, _timeout ->
        if String.ends_with?(url, "/credits") do
          {:ok, 403, ~s({"error":"forbidden"})}
        else
          {:ok, 200,
           Jason.encode!(%{
             "data" => %{
               "usage_weekly" => 3.25,
               "limit" => 50.0,
               "limit_remaining" => 42.5
             }
           })}
        end
      end

      {_pid, server} = start_usage(ctx, http_get: http_get)

      assert {:ok, %{providers: [openrouter]}} = ProviderUsage.refresh(server)
      assert openrouter.id == :openrouter
      assert openrouter.health == :neutral
      assert openrouter.percent_remaining == nil
      assert openrouter.headline == "Connected"
      refute openrouter.headline =~ "42.50"
      assert openrouter.detail == "$3.25 spent this week"
    end

    test "omits signed-out Claude and Codex cleanly", ctx do
      {_pid, server} =
        start_usage(ctx,
          claude_creds_reader: fn -> :signed_out end,
          claude_logged_in_fun: fn -> false end,
          codex_rpc_runner: fn _timeout -> :signed_out end
        )

      assert {:ok, %{providers: []}} = ProviderUsage.refresh(server)
    end

    test "shows Claude as Connected/neutral when OAuth token is expired without refreshing it",
         ctx do
      http_called? = :atomics.new(1, [])

      {_pid, server} =
        start_usage(ctx,
          http_get: fn _url, _headers, _timeout ->
            :atomics.add(http_called?, 1, 1)
            {:ok, 200, "{}"}
          end,
          claude_creds_reader: fn ->
            {:ok,
             %{
               "accessToken" => "sk-ant-oat01-expired-token",
               "expiresAt" => DateTime.to_unix(@fixed_now, :millisecond) - 1_000
             }}
          end
        )

      assert {:ok, %{providers: [claude]}} = ProviderUsage.refresh(server)
      assert claude.health == :neutral
      assert claude.percent_remaining == nil
      assert claude.headline == "Connected"
      assert claude.detail =~ "refreshes on next Claude Code use"
      assert :atomics.get(http_called?, 1) == 0
    end
  end

  describe "timeout, error fallback, and non-blocking reads" do
    test "gracefully falls back on HTTP/provider timeout and never blocks snapshot/1", ctx do
      assert {:ok, :local_file} =
               Credentials.put_key(:openrouter, "sk-or-v1-timeout-key", ctx.credentials_opts)

      parent = self()

      {_pid, server} =
        start_usage(ctx,
          timeout_ms: 150,
          fetchers: %{
            claude: fn ->
              send(parent, :claude_started)
              Process.sleep(1_500)
              {:ok, %{windows: []}}
            end,
            openrouter: fn -> {:error, :timeout} end,
            deepseek: fn -> raise "unexpected network failure" end
          }
        )

      ProviderUsage.subscribe(topic: ctx.topic)
      assert :ok = ProviderUsage.refresh_async(server)
      assert_receive :claude_started, 500

      # ETS read returns immediately while slow fetch is in flight
      {elapsed_us, mid_snap} = :timer.tc(fn -> ProviderUsage.snapshot(server) end)
      assert elapsed_us < 20_000
      assert mid_snap.refreshing == true

      # Wait for background refresh completion via PubSub
      assert_receive {:provider_usage_updated, snap}, 2_000
      assert snap.refreshing == false

      claude = Enum.find(snap.providers, &(&1.id == :claude))
      openrouter = Enum.find(snap.providers, &(&1.id == :openrouter))

      assert claude.health == :neutral
      assert claude.headline == "Connected"
      assert claude.detail == "Usage check timed out"

      assert openrouter.health == :neutral
      assert openrouter.headline == "Connected"
      assert openrouter.detail == "Usage check timed out"
    end

    test "degrades configured DeepSeek cleanly when endpoint returns 500", ctx do
      assert {:ok, :local_file} =
               Credentials.put_key(:deepseek, "sk-deepseek-err-key", ctx.credentials_opts)

      {_pid, server} =
        start_usage(ctx,
          http_get: fn _url, _headers, _timeout -> {:ok, 503, "Service Unavailable"} end
        )

      assert {:ok, %{providers: [deepseek]}} = ProviderUsage.refresh(server)
      assert deepseek.health == :neutral
      assert deepseek.percent_remaining == nil
      assert deepseek.headline == "Connected"
      assert deepseek.detail == "Balance unavailable"
    end

    test "does not stamp stale percentages or old reset strings as fresh after a failed refresh",
         ctx do
      step = :atomics.new(1, [])
      :atomics.put(step, 1, 1)

      session_reset = DateTime.add(@fixed_now, 50 * 60, :second)
      later_now = DateTime.add(@fixed_now, 15 * 60, :second)

      http_get = fn _url, _headers, _timeout ->
        if :atomics.get(step, 1) == 1 do
          {:ok, 200,
           Jason.encode!(%{
             "five_hour" => %{
               "utilization" => 22,
               "resets_at" => DateTime.to_iso8601(session_reset)
             }
           })}
        else
          {:ok, 429, ~s({"error":"rate_limited"})}
        end
      end

      codex_rpc = fn _timeout ->
        if :atomics.get(step, 1) == 1 do
          {:ok,
           %{
             "rateLimits" => %{
               "planType" => "pro",
               "primary" => %{
                 "windowDurationMins" => 300,
                 "usedPercent" => 12,
                 "resetsAt" => DateTime.to_unix(session_reset)
               }
             }
           }}
        else
          {:error, :timeout}
        end
      end

      {_pid, server} =
        start_usage(ctx,
          now_fun: fn -> if :atomics.get(step, 1) == 1, do: @fixed_now, else: later_now end,
          http_get: http_get,
          claude_creds_reader: fn ->
            {:ok, %{"accessToken" => "sk-ant-oat01-token-refresh", "subscriptionType" => "max"}}
          end,
          codex_rpc_runner: codex_rpc
        )

      assert {:ok, snap1} = ProviderUsage.refresh(server)

      assert [%{id: :claude, percent_remaining: 78}, %{id: :codex, percent_remaining: 88}] =
               snap1.providers

      # Second refresh fails for both Claude (429) and Codex (timeout)
      :atomics.put(step, 1, 2)
      assert {:ok, snap2} = ProviderUsage.refresh(server)
      assert snap2.updated_at == later_now

      [claude2, codex2] = snap2.providers
      assert claude2.health == :neutral
      assert claude2.percent_remaining == nil
      assert claude2.headline == "Connected"
      assert claude2.detail == "Usage temporarily rate-limited"

      assert codex2.health == :neutral
      assert codex2.percent_remaining == nil
      assert codex2.headline == "Connected"
      assert codex2.detail == "Usage check timed out"
    end

    test "bounds stalled credential/keychain lookups inside task timeout without retrying or blocking other providers",
         ctx do
      keychain_calls = :atomics.new(1, [])

      stalled_cred_opts = [
        credential_store: :keychain,
        cmd_runner: fn _bin, _args, _opts ->
          :atomics.add(keychain_calls, 1, 1)
          Process.sleep(10_000)
          {"", 1}
        end,
        get_env: fn _ -> nil end,
        pi_auth_path: Path.join(ctx.tmp_dir, "missing_auth.json"),
        pi_models_path: Path.join(ctx.tmp_dir, "missing_models.json")
      ]

      {_pid, server} =
        start_usage(ctx,
          timeout_ms: 120,
          credentials_opts: stalled_cred_opts,
          fetchers: %{
            claude: fn ->
              {:ok, %{windows: [%{name: "session", used_percent: 10, resets_at: nil}]}}
            end
          }
        )

      {elapsed_us, {:ok, snap}} = :timer.tc(fn -> ProviderUsage.refresh(server) end)
      # Must finish promptly (stream_timeout = 120 + 750 = 870ms) and never hang for 10s
      assert elapsed_us < 2_500_000
      assert snap.refreshing == false
      assert [%{id: :claude, percent_remaining: 90, headline: "90% left"}] = snap.providers

      # At most 1 call per API provider (:openrouter and :deepseek), zero fallback retries outside the bounded task
      assert :atomics.get(keychain_calls, 1) <= 2
    end
  end

  describe "TTL caching, deduplication, and PubSub broadcast" do
    test "honors cache TTL on refresh_async and refreshes once TTL elapses", ctx do
      calls = :atomics.new(1, [])
      clock = :atomics.new(1, [])
      :atomics.put(clock, 1, 10_000)

      {_pid, server} =
        start_usage(ctx,
          ttl_ms: 300_000,
          monotonic_now_fun: fn -> :atomics.get(clock, 1) end,
          fetchers: %{
            claude: fn ->
              count = :atomics.add_get(calls, 1, 1)

              {:ok,
               %{
                 windows: [
                   %{name: "session", used_percent: count * 10, resets_at: nil}
                 ]
               }}
            end
          }
        )

      ProviderUsage.subscribe(topic: ctx.topic)

      # First refresh executes
      assert :ok = ProviderUsage.refresh_async(server)
      assert_receive {:provider_usage_updated, snap1}, 1_000
      assert [%{id: :claude, percent_remaining: 90}] = snap1.providers
      assert :atomics.get(calls, 1) == 1

      # Within TTL: refresh_async is a no-op
      :atomics.put(clock, 1, 10_000 + 60_000)
      assert :ok = ProviderUsage.refresh_async(server)
      refute_receive {:provider_usage_updated, _}, 100
      assert :atomics.get(calls, 1) == 1

      # Sync refresh with force: false also respects TTL
      assert {:ok, ^snap1} = ProviderUsage.refresh(server: server, force: false)
      assert :atomics.get(calls, 1) == 1

      # After TTL expires: refresh_async runs again
      :atomics.put(clock, 1, 10_000 + 300_001)
      assert :ok = ProviderUsage.refresh_async(server)
      assert_receive {:provider_usage_updated, snap2}, 1_000
      assert [%{id: :claude, percent_remaining: 80}] = snap2.providers
      assert :atomics.get(calls, 1) == 2

      # force: true bypasses TTL immediately
      assert :ok = ProviderUsage.refresh_async(server: server, force: true)
      assert_receive {:provider_usage_updated, snap3}, 1_000
      assert [%{id: :claude, percent_remaining: 70}] = snap3.providers
      assert :atomics.get(calls, 1) == 3
    end

    test "deduplicates concurrent refresh_async calls into a single fetch", ctx do
      calls = :atomics.new(1, [])

      {_pid, server} =
        start_usage(ctx,
          fetchers: %{
            claude: fn ->
              :atomics.add(calls, 1, 1)
              Process.sleep(80)
              {:ok, %{windows: [%{name: "session", used_percent: 25, resets_at: nil}]}}
            end
          }
        )

      ProviderUsage.subscribe(topic: ctx.topic)

      for _ <- 1..5 do
        :ok = ProviderUsage.refresh_async(server)
      end

      assert_receive {:provider_usage_updated, snap}, 1_000
      refute_receive {:provider_usage_updated, _}, 150
      assert [%{id: :claude, percent_remaining: 75}] = snap.providers
      assert :atomics.get(calls, 1) == 1
    end
  end

  describe "zero secret leakage" do
    test "never exposes API keys or OAuth tokens in snapshots, inspect output, or logs", ctx do
      or_secret = "sk-or-v1-ultra-secret-value-424242"
      ds_secret = "sk-deepseek-ultra-secret-919191"
      claude_secret = "sk-ant-oat01-ultra-secret-777777"

      assert {:ok, :local_file} =
               Credentials.put_key(:openrouter, or_secret, ctx.credentials_opts)

      assert {:ok, :local_file} = Credentials.put_key(:deepseek, ds_secret, ctx.credentials_opts)

      http_get = fn url, headers, _timeout ->
        # Verify Bearer token was actually sent at the HTTP boundary
        auth = Enum.find_value(headers, fn {k, v} -> if k == "authorization", do: v end)
        assert is_binary(auth) and String.starts_with?(auth, "Bearer ")

        cond do
          String.contains?(url, "anthropic") ->
            {:ok, 500, "Upstream error echoing Bearer #{claude_secret}"}

          String.contains?(url, "openrouter") ->
            {:error, "connection failed with #{or_secret}"}

          String.contains?(url, "deepseek") ->
            raise "boom Bearer #{ds_secret}"
        end
      end

      {_pid, server} =
        start_usage(ctx,
          http_get: http_get,
          claude_creds_reader: fn ->
            {:ok, %{"accessToken" => claude_secret, "subscriptionType" => "max"}}
          end
        )

      log =
        capture_log(fn ->
          assert {:ok, snap} = ProviderUsage.refresh(server)
          inspected = inspect(snap)

          for secret <- [or_secret, ds_secret, claude_secret] do
            refute String.contains?(inspected, secret)
          end

          for entry <- snap.providers do
            for secret <- [or_secret, ds_secret, claude_secret] do
              refute String.contains?(inspect(entry), secret)
              refute String.contains?(to_string(entry.headline), secret)
              refute String.contains?(to_string(entry.detail), secret)
            end
          end
        end)

      for secret <- [or_secret, ds_secret, claude_secret] do
        refute String.contains?(log, secret)
      end
    end
  end

  describe "codex app-server RPC transport" do
    test "reads rateLimits over JSON-RPC and detects signed-out responses", ctx do
      ok_script = """
      #!/bin/sh
      read _init
      printf '%s\\n' '{"jsonrpc":"2.0","id":1,"result":{"userAgent":"codex/test"}}'
      read _initialized
      read _req
      printf '%s\\n' '{"jsonrpc":"2.0","id":2,"result":{"rateLimits":{"planType":"pro","primary":{"windowDurationMins":300,"usedPercent":15,"resetsAt":1800000000}}}}'
      sleep 5
      """

      ok_bin = Path.join(ctx.tmp_dir, "fake-codex-ok")
      File.write!(ok_bin, ok_script)
      File.chmod!(ok_bin, 0o755)

      assert {:ok, %{"rateLimits" => %{"planType" => "pro"}}} =
               ProviderUsage.run_codex_rate_limits_rpc(ok_bin, 2_000)

      signed_out_script = """
      #!/bin/sh
      read _init
      printf '%s\\n' '{"jsonrpc":"2.0","id":1,"result":{}}'
      read _initialized
      read _req
      printf '%s\\n' '{"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"Authentication required"}}'
      """

      so_bin = Path.join(ctx.tmp_dir, "fake-codex-signed-out")
      File.write!(so_bin, signed_out_script)
      File.chmod!(so_bin, 0o755)

      assert :signed_out = ProviderUsage.run_codex_rate_limits_rpc(so_bin, 2_000)
    end

    test "enforces strict timeout and kills hanging codex app-server process", ctx do
      pidfile = Path.join(ctx.tmp_dir, "codex_pid")

      hang_script = """
      #!/bin/sh
      echo $$ > #{pidfile}
      exec sleep 30
      """

      hang_bin = Path.join(ctx.tmp_dir, "fake-codex-hang")
      File.write!(hang_bin, hang_script)
      File.chmod!(hang_bin, 0o755)

      assert {:error, :timeout} = ProviderUsage.run_codex_rate_limits_rpc(hang_bin, 250)

      child_pid = pidfile |> File.read!() |> String.trim()
      {_, status} = System.cmd("kill", ["-0", child_pid], stderr_to_stdout: true)
      assert status != 0
    end
  end
end
