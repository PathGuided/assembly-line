defmodule FactoryHarnessUi.Runtime.EgressProxyTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Runtime.{EgressProxy, SandboxPolicy}

  test "public_ip? blocks loopback, RFC1918, CGNAT/Tailscale, IMDS link-local, multicast, and IPv4-mapped IPv6" do
    # Blocked IPv4
    refute EgressProxy.public_ip?({127, 0, 0, 1})
    refute EgressProxy.public_ip?({10, 0, 0, 1})
    refute EgressProxy.public_ip?({172, 16, 0, 1})
    refute EgressProxy.public_ip?({172, 31, 255, 255})
    refute EgressProxy.public_ip?({192, 168, 1, 10})
    refute EgressProxy.public_ip?({169, 254, 169, 254})
    refute EgressProxy.public_ip?({100, 64, 0, 1})
    refute EgressProxy.public_ip?({100, 127, 255, 254})
    refute EgressProxy.public_ip?({0, 0, 0, 0})
    refute EgressProxy.public_ip?({224, 0, 0, 1})

    # Allowed public IPv4
    assert EgressProxy.public_ip?({1, 1, 1, 1})
    assert EgressProxy.public_ip?({8, 8, 8, 8})
    assert EgressProxy.public_ip?({140, 82, 121, 4})
    assert EgressProxy.public_ip?({100, 63, 255, 255})

    # Blocked IPv6 & IPv4-mapped IPv6
    refute EgressProxy.public_ip?({0, 0, 0, 0, 0, 0, 0, 1})
    refute EgressProxy.public_ip?({0, 0, 0, 0, 0, 0, 0, 0})
    refute EgressProxy.public_ip?({0xFC00, 0, 0, 0, 0, 0, 0, 1})
    refute EgressProxy.public_ip?({0xFE80, 0, 0, 0, 0, 0, 0, 1})
    # ::ffff:127.0.0.1
    refute EgressProxy.public_ip?({0, 0, 0, 0, 0, 0xFFFF, 0x7F00, 0x0001})
    # ::ffff:169.254.169.254
    refute EgressProxy.public_ip?({0, 0, 0, 0, 0, 0xFFFF, 0xA9FE, 0xA9FE})
    # ::ffff:1.1.1.1
    assert EgressProxy.public_ip?({0, 0, 0, 0, 0, 0xFFFF, 0x0101, 0x0101})
    # 2606:4700::1111
    assert EgressProxy.public_ip?({0x2606, 0x4700, 0, 0, 0, 0, 0, 0x1111})
  end

  test "CONNECT proxy denies disallowed domains, disallowed ports, and SSRF private IPs" do
    policy =
      SandboxPolicy.from_map(%{
        "egress_mode" => "proxy_allowlist",
        "egress_presets" => ["package_registries"],
        "allowed_domains" => ["rebind.example.com"]
      })

    dns_resolver = fn
      "rebind.example.com" -> {:ok, [{127, 0, 0, 1}]}
      "repo.hex.pm" -> {:ok, [{169, 254, 169, 254}]}
      _ -> {:error, :nxdomain}
    end

    {:ok, proxy_pid, port} = EgressProxy.start_for_run(policy, dns_resolver: dns_resolver)
    on_exit(fn -> EgressProxy.stop(proxy_pid) end)

    # 1. Disallowed domain
    resp1 = send_raw_proxy_request(port, "CONNECT evil.example.net:443 HTTP/1.1\r\nHost: evil.example.net:443\r\n\r\n")
    assert resp1 =~ "HTTP/1.1 403 Forbidden"
    assert resp1 =~ "X-AssemblyLine-Egress-Denied: domain_not_allowed"

    # 2. Disallowed port
    resp2 = send_raw_proxy_request(port, "CONNECT repo.hex.pm:22 HTTP/1.1\r\nHost: repo.hex.pm:22\r\n\r\n")
    assert resp2 =~ "HTTP/1.1 403 Forbidden"
    assert resp2 =~ "X-AssemblyLine-Egress-Denied: port_not_allowed"

    # 3. Allowed domain resolving to loopback (DNS rebinding / SSRF)
    resp3 = send_raw_proxy_request(port, "CONNECT rebind.example.com:443 HTTP/1.1\r\nHost: rebind.example.com:443\r\n\r\n")
    assert resp3 =~ "HTTP/1.1 403 Forbidden"
    assert resp3 =~ "X-AssemblyLine-Egress-Denied: private_ip_blocked"

    # 4. Preset domain resolving to AWS IMDS 169.254.169.254
    resp4 = send_raw_proxy_request(port, "CONNECT repo.hex.pm:443 HTTP/1.1\r\nHost: repo.hex.pm:443\r\n\r\n")
    assert resp4 =~ "HTTP/1.1 403 Forbidden"
    assert resp4 =~ "X-AssemblyLine-Egress-Denied: private_ip_blocked"

    stats = EgressProxy.stats(proxy_pid)
    assert stats.blocked_count == 4
    assert length(stats.recent_blocked) == 4
  end

  test "CONNECT proxy tunnels allowed domain traffic bidirectionally end-to-end" do
    # Start a tiny echo target on loopback
    {:ok, target_listen} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, reuseaddr: true])
    {:ok, target_port} = :inet.port(target_listen)

    target_task =
      Task.async(fn ->
        {:ok, sock} = :gen_tcp.accept(target_listen, 5_000)
        {:ok, msg} = :gen_tcp.recv(sock, 0, 5_000)
        :ok = :gen_tcp.send(sock, "ECHO:" <> msg)
        :gen_tcp.close(sock)
        :gen_tcp.close(target_listen)
      end)

    policy =
      SandboxPolicy.from_map(%{
        "egress_mode" => "proxy_allowlist",
        "allowed_domains" => ["registry.example.test"]
      })

    {:ok, proxy_pid, proxy_port} =
      EgressProxy.start_for_run(policy,
        allowed_ports: [target_port],
        allow_private_ips_for_test: true,
        dns_resolver: fn "registry.example.test" -> {:ok, [{127, 0, 0, 1}]} end
      )

    on_exit(fn -> EgressProxy.stop(proxy_pid) end)

    {:ok, sock} = :gen_tcp.connect({127, 0, 0, 1}, proxy_port, [:binary, active: false], 2_000)

    try do
      :ok =
        :gen_tcp.send(
          sock,
          "CONNECT registry.example.test:#{target_port} HTTP/1.1\r\nHost: registry.example.test:#{target_port}\r\n\r\n"
        )

      {:ok, established} = :gen_tcp.recv(sock, 0, 2_000)
      assert established =~ "HTTP/1.1 200 Connection Established"

      :ok = :gen_tcp.send(sock, "hello-through-tunnel")
      {:ok, echoed} = :gen_tcp.recv(sock, 0, 2_000)
      assert echoed == "ECHO:hello-through-tunnel"
    after
      :gen_tcp.close(sock)
    end

    Task.await(target_task, 5_000)
  end

  defp send_raw_proxy_request(port, payload) do
    {:ok, sock} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false], 2_000)

    try do
      :ok = :gen_tcp.send(sock, payload)
      {:ok, resp} = :gen_tcp.recv(sock, 0, 2_000)
      resp
    after
      :gen_tcp.close(sock)
    end
  end
end
