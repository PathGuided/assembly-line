defmodule FactoryHarnessUi.Runtime.EgressProxy do
  @moduledoc """
  Per-run loopback HTTP + HTTPS `CONNECT` allowlist proxy with SSRF protection.

  Each sandboxed run gets a lightweight `:gen_tcp` listener bound strictly to
  `127.0.0.1` under `FactoryHarnessUi.Runtime.EgressProxy.Supervisor`.

  Security invariants:
  - Enforces the workspace's `SandboxPolicy` domain allowlist and port allowlist (`443`, `80`).
  - Resolves DNS on the host and verifies that the target IP is strictly a public
    routable address before connecting (blocking loopback, RFC1918, CGNAT/Tailscale,
    link-local/cloud metadata `169.254.169.254`, multicast, and IPv4-mapped IPv6).
  - Connects directly to the verified IP tuple so DNS rebinding between check and
    connect cannot bypass the SSRF guard.
  - Zero TLS MITM required: HTTPS traffic tunnels end-to-end via `CONNECT`.
  """

  use GenServer

  require Logger

  alias FactoryHarnessUi.Runtime.SandboxPolicy

  @default_allowed_ports [443, 80]
  @header_timeout_ms 10_000
  @connect_timeout_ms 10_000
  @max_header_bytes 32_768
  @max_blocked_history 25

  defstruct [
    :listen_socket,
    :port,
    :run_id,
    :policy,
    :allowed_ports,
    :dns_resolver,
    :allow_private_ips_for_test,
    blocked_count: 0,
    recent_blocked: []
  ]

  # --- Public API ---

  @doc "Starts a supervised per-run egress proxy listener on `127.0.0.1`."
  @spec start_for_run(SandboxPolicy.t(), keyword()) :: {:ok, pid(), pos_integer()} | {:error, term()}
  def start_for_run(%SandboxPolicy{} = policy, opts \\ []) do
    spec = {__MODULE__, Keyword.put(opts, :policy, policy)}

    case DynamicSupervisor.start_child(FactoryHarnessUi.Runtime.EgressProxy.Supervisor, spec) do
      {:ok, pid} ->
        {:ok, pid, port(pid)}

      {:error, _} = error ->
        error
    end
  end

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts)
  end

  @doc "Stops a running egress proxy cleanly."
  @spec stop(pid() | nil) :: :ok
  def stop(nil), do: :ok

  def stop(pid) when is_pid(pid) do
    if Process.alive?(pid) do
      try do
        DynamicSupervisor.terminate_child(FactoryHarnessUi.Runtime.EgressProxy.Supervisor, pid)
      catch
        :exit, _ -> :ok
      end
    end

    :ok
  end

  @doc "Returns the bound loopback port of the proxy."
  @spec port(pid()) :: pos_integer()
  def port(pid), do: GenServer.call(pid, :port)

  @doc "Returns blocked-request diagnostics (count and recent denied hosts/reasons)."
  @spec stats(pid()) :: %{port: pos_integer(), blocked_count: non_neg_integer(), recent_blocked: [map()]}
  def stats(pid), do: GenServer.call(pid, :stats)

  @doc "Returns true only for globally routable public IPv4/IPv6 addresses."
  @spec public_ip?(:inet.ip_address()) :: boolean()
  def public_ip?({a, b, c, d}) when a in 0..255 and b in 0..255 and c in 0..255 and d in 0..255 do
    cond do
      # 0.0.0.0/8 ("this" network)
      a == 0 -> false
      # 10.0.0.0/8 (RFC1918)
      a == 10 -> false
      # 100.64.0.0/10 (RFC6598 CGNAT / Tailscale)
      a == 100 and b in 64..127 -> false
      # 127.0.0.0/8 (loopback)
      a == 127 -> false
      # 169.254.0.0/16 (link-local / cloud metadata)
      a == 169 and b == 254 -> false
      # 172.16.0.0/12 (RFC1918)
      a == 172 and b in 16..31 -> false
      # 192.0.0.0/24 (IETF protocol assignments)
      a == 192 and b == 0 and c == 0 -> false
      # 192.0.2.0/24 (TEST-NET-1)
      a == 192 and b == 0 and c == 2 -> false
      # 192.168.0.0/16 (RFC1918)
      a == 192 and b == 168 -> false
      # 198.18.0.0/15 (benchmarking)
      a == 198 and b in 18..19 -> false
      # 198.51.100.0/24 & 203.0.113.0/24 (TEST-NET-2/3)
      a == 198 and b == 51 and c == 100 -> false
      a == 203 and b == 0 and c == 113 -> false
      # 224.0.0.0/4 multicast & 240.0.0.0/4 reserved/broadcast
      a >= 224 -> false
      true -> true
    end
  end

  def public_ip?({0, 0, 0, 0, 0, 0, 0, 0}), do: false
  def public_ip?({0, 0, 0, 0, 0, 0, 0, 1}), do: false

  # IPv4-mapped IPv6 (::ffff:a.b.c.d) -> check underlying IPv4!
  def public_ip?({0, 0, 0, 0, 0, 0xFFFF, hi, lo}) do
    a = Bitwise.bsr(hi, 8)
    b = Bitwise.band(hi, 0xFF)
    c = Bitwise.bsr(lo, 8)
    d = Bitwise.band(lo, 0xFF)
    public_ip?({a, b, c, d})
  end

  def public_ip?({w1, _w2, _w3, _w4, _w5, _w6, _w7, _w8}) do
    cond do
      # fc00::/7 (Unique Local Address)
      Bitwise.band(w1, 0xFE00) == 0xFC00 -> false
      # fe80::/10 (Link-Local)
      Bitwise.band(w1, 0xFFC0) == 0xFE80 -> false
      # ff00::/8 (Multicast)
      Bitwise.band(w1, 0xFF00) == 0xFF00 -> false
      # 2001:db8::/32 (Documentation)
      w1 == 0x2001 -> true
      # Only Global Unicast 2000::/3
      Bitwise.band(w1, 0xE000) == 0x2000 -> true
      true -> false
    end
  end

  def public_ip?(_), do: false

  # --- GenServer callbacks ---

  @impl true
  def init(opts) do
    policy = Keyword.fetch!(opts, :policy)
    requested_port = Keyword.get(opts, :port, 0)

    listen_opts = [:binary, ip: {127, 0, 0, 1}, active: false, reuseaddr: true, backlog: 64]

    case :gen_tcp.listen(requested_port, listen_opts) do
      {:ok, listen_socket} ->
        {:ok, bound_port} = :inet.port(listen_socket)

        state = %__MODULE__{
          listen_socket: listen_socket,
          port: bound_port,
          run_id: Keyword.get(opts, :run_id),
          policy: policy,
          allowed_ports: Keyword.get(opts, :allowed_ports, @default_allowed_ports),
          dns_resolver: Keyword.get(opts, :dns_resolver, &default_dns_resolve/1),
          allow_private_ips_for_test: Keyword.get(opts, :allow_private_ips_for_test, false)
        }

        proxy_pid = self()
        Task.start_link(fn -> accept_loop(listen_socket, proxy_pid, state) end)
        {:ok, state}

      {:error, reason} ->
        {:stop, {:listen_failed, reason}}
    end
  end

  @impl true
  def handle_call(:port, _from, state), do: {:reply, state.port, state}

  def handle_call(:stats, _from, state) do
    {:reply,
     %{
       port: state.port,
       blocked_count: state.blocked_count,
       recent_blocked: Enum.reverse(state.recent_blocked)
     }, state}
  end

  @impl true
  def handle_cast({:record_blocked, entry}, state) do
    recent = [entry | state.recent_blocked] |> Enum.take(@max_blocked_history)
    {:noreply, %{state | blocked_count: state.blocked_count + 1, recent_blocked: recent}}
  end

  @impl true
  def terminate(_reason, %{listen_socket: sock}) when not is_nil(sock) do
    :gen_tcp.close(sock)
    :ok
  end

  def terminate(_reason, _state), do: :ok

  # --- Accept & connection handling ---

  defp accept_loop(listen_socket, proxy_pid, config) do
    case :gen_tcp.accept(listen_socket) do
      {:ok, client_sock} ->
        {:ok, handler} =
          Task.start(fn ->
            receive do
              :socket_ready -> handle_client(client_sock, proxy_pid, config)
            after
              2_000 -> :gen_tcp.close(client_sock)
            end
          end)

        case :gen_tcp.controlling_process(client_sock, handler) do
          :ok -> send(handler, :socket_ready)
          {:error, _} -> :gen_tcp.close(client_sock)
        end

        accept_loop(listen_socket, proxy_pid, config)

      {:error, :closed} ->
        :ok

      {:error, _reason} ->
        Process.sleep(50)
        accept_loop(listen_socket, proxy_pid, config)
    end
  end

  defp handle_client(client_sock, proxy_pid, config) do
    try do
      case read_http_head(client_sock, "") do
        {:ok, head, rest} ->
          dispatch_request(client_sock, head, rest, proxy_pid, config)

        {:error, _} ->
          :ok
      end
    after
      :gen_tcp.close(client_sock)
    end
  end

  defp dispatch_request(client_sock, head, rest, proxy_pid, config) do
    case String.split(head, "\r\n", parts: 2) do
      [request_line | header_tail] ->
        raw_headers = List.first(header_tail) || ""

        case String.split(request_line, " ", parts: 3) do
          ["CONNECT", authority, version] when version in ["HTTP/1.1", "HTTP/1.0"] ->
            handle_connect(client_sock, authority, rest, proxy_pid, config)

          [method, target, version]
          when version in ["HTTP/1.1", "HTTP/1.0"] and is_binary(target) ->
            handle_plain_http(client_sock, method, target, version, raw_headers, rest, proxy_pid, config)

          _ ->
            send_error(client_sock, 400, "Bad Request", "malformed_request_line")
        end

      _ ->
        send_error(client_sock, 400, "Bad Request", "malformed_request")
    end
  end

  defp handle_connect(client_sock, authority, buffered_rest, proxy_pid, config) do
    with {:ok, host, port} <- parse_authority(authority, 443),
         {:ok, verified_ip} <- authorize_and_resolve(host, port, proxy_pid, config),
         {:ok, upstream} <-
           :gen_tcp.connect(
             verified_ip,
             port,
             [:binary, active: false, packet: :raw],
             @connect_timeout_ms
           ) do
      try do
        :ok = :gen_tcp.send(client_sock, "HTTP/1.1 200 Connection Established\r\n\r\n")

        if byte_size(buffered_rest) > 0 do
          :ok = :gen_tcp.send(upstream, buffered_rest)
        end

        relay_bidirectional(client_sock, upstream)
      after
        :gen_tcp.close(upstream)
      end
    else
      {:error, {:denied, reason}} ->
        send_error(client_sock, 403, "Forbidden", reason)

      {:error, :invalid_authority} ->
        send_error(client_sock, 400, "Bad Request", "invalid_authority")

      {:error, _reason} ->
        send_error(client_sock, 502, "Bad Gateway", "upstream_connect_failed")
    end
  end

  defp handle_plain_http(client_sock, method, target, version, raw_headers, rest, proxy_pid, config) do
    with {:ok, %URI{scheme: "http", host: host, port: port} = uri} when is_binary(host) <-
           URI.new(target),
         port = port || 80,
         {:ok, verified_ip} <- authorize_and_resolve(host, port, proxy_pid, config),
         {:ok, upstream} <-
           :gen_tcp.connect(
             verified_ip,
             port,
             [:binary, active: false, packet: :raw],
             @connect_timeout_ms
           ) do
      try do
        origin_path = (uri.path || "/") <> if(uri.query, do: "?" <> uri.query, else: "")
        cleaned_headers = strip_proxy_headers(raw_headers)
        outbound = "#{method} #{origin_path} #{version}\r\n#{cleaned_headers}\r\n\r\n" <> rest
        :ok = :gen_tcp.send(upstream, outbound)
        relay_bidirectional(client_sock, upstream)
      after
        :gen_tcp.close(upstream)
      end
    else
      {:error, {:denied, reason}} ->
        send_error(client_sock, 403, "Forbidden", reason)

      {:error, _} ->
        send_error(client_sock, 400, "Bad Request", "invalid_http_target")

      _ ->
        send_error(client_sock, 400, "Bad Request", "invalid_http_target")
    end
  end

  defp authorize_and_resolve(host, port, proxy_pid, config) do
    normalized_host = host |> String.trim() |> String.downcase() |> String.trim_trailing(".")

    cond do
      port not in config.allowed_ports ->
        record_blocked(proxy_pid, normalized_host, port, "port_not_allowed")
        {:error, {:denied, "port_not_allowed"}}

      not SandboxPolicy.domain_allowed?(config.policy, normalized_host) ->
        record_blocked(proxy_pid, normalized_host, port, "domain_not_allowed")
        {:error, {:denied, "domain_not_allowed"}}

      true ->
        case resolve_verified_ip(normalized_host, config) do
          {:ok, ip} ->
            {:ok, ip}

          {:error, reason} ->
            record_blocked(proxy_pid, normalized_host, port, reason)
            {:error, {:denied, reason}}
        end
    end
  end

  defp resolve_verified_ip(host, config) do
    # Reject raw IP literals unless explicitly bypassed in unit tests
    case :inet.parse_address(String.to_charlist(host)) do
      {:ok, ip} ->
        if config.allow_private_ips_for_test or public_ip?(ip) do
          if config.allow_private_ips_for_test, do: {:ok, ip}, else: {:error, "ip_literal_not_allowed"}
        else
          {:error, "private_ip_blocked"}
        end

      {:error, _} ->
        case config.dns_resolver.(host) do
          {:ok, ips} when is_list(ips) and ips != [] ->
            cond do
              config.allow_private_ips_for_test ->
                {:ok, hd(ips)}

              Enum.all?(ips, &public_ip?/1) ->
                {:ok, hd(ips)}

              true ->
                {:error, "private_ip_blocked"}
            end

          _ ->
            {:error, "dns_resolution_failed"}
        end
    end
  end

  defp default_dns_resolve(host) do
    char_host = String.to_charlist(host)

    v4 =
      case :inet.getaddrs(char_host, :inet) do
        {:ok, addrs} -> addrs
        _ -> []
      end

    v6 =
      case :inet.getaddrs(char_host, :inet6) do
        {:ok, addrs} -> addrs
        _ -> []
      end

    case v4 ++ v6 do
      [] -> {:error, :nxdomain}
      addrs -> {:ok, addrs}
    end
  end

  defp parse_authority(authority, default_port) do
    case String.split(authority, ":", parts: 2) do
      [host, port_str] when host != "" ->
        case Integer.parse(port_str) do
          {port, ""} when port in 1..65_535 -> {:ok, host, port}
          _ -> {:error, :invalid_authority}
        end

      [host] when host != "" ->
        {:ok, host, default_port}

      _ ->
        {:error, :invalid_authority}
    end
  end

  defp strip_proxy_headers(raw_headers) do
    raw_headers
    |> String.split("\r\n", trim: true)
    |> Enum.reject(fn line ->
      lower = String.downcase(line)
      String.starts_with?(lower, "proxy-connection:") or String.starts_with?(lower, "proxy-authorization:")
    end)
    |> Enum.join("\r\n")
  end

  defp read_http_head(sock, acc) when byte_size(acc) > @max_header_bytes do
    _ = sock
    {:error, :header_too_large}
  end

  defp read_http_head(sock, acc) do
    case :binary.match(acc, "\r\n\r\n") do
      {pos, 4} ->
        head = binary_part(acc, 0, pos)
        rest = binary_part(acc, pos + 4, byte_size(acc) - pos - 4)
        {:ok, head, rest}

      :nomatch ->
        case :gen_tcp.recv(sock, 0, @header_timeout_ms) do
          {:ok, chunk} -> read_http_head(sock, acc <> chunk)
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp relay_bidirectional(client_sock, upstream_sock) do
    parent = self()

    t1 =
      spawn_link(fn ->
        pump_bytes(client_sock, upstream_sock)
        send(parent, {:done, :c2u})
      end)

    t2 =
      spawn_link(fn ->
        pump_bytes(upstream_sock, client_sock)
        send(parent, {:done, :u2c})
      end)

    receive do
      {:done, _} ->
        _ = :gen_tcp.shutdown(client_sock, :read_write)
        _ = :gen_tcp.shutdown(upstream_sock, :read_write)
        Process.exit(t1, :kill)
        Process.exit(t2, :kill)
        :ok
    end
  end

  defp pump_bytes(src, dst) do
    case :gen_tcp.recv(src, 0, 60_000) do
      {:ok, data} ->
        case :gen_tcp.send(dst, data) do
          :ok -> pump_bytes(src, dst)
          {:error, _} -> :ok
        end

      {:error, _} ->
        :ok
    end
  end

  defp send_error(sock, code, reason_phrase, deny_code) do
    body = "Egress blocked by Assembly Line sandbox policy (#{deny_code}).\n"

    resp =
      "HTTP/1.1 #{code} #{reason_phrase}\r\n" <>
        "Content-Type: text/plain\r\n" <>
        "Content-Length: #{byte_size(body)}\r\n" <>
        "X-AssemblyLine-Egress-Denied: #{deny_code}\r\n" <>
        "Connection: close\r\n\r\n" <>
        body

    _ = :gen_tcp.send(sock, resp)
    :ok
  end

  defp record_blocked(proxy_pid, host, port, reason) do
    GenServer.cast(proxy_pid, {:record_blocked, %{host: host, port: port, reason: reason}})
  end
end
