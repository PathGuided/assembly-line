defmodule FactoryHarnessUi.UserTools.Runner do
  @moduledoc """
  Host-enforced execution engine for both tiers of Secret-Safe User Tools:

  - **Tier 1 (`tier: "http"`):** Declarative HTTP tool executed strictly inside
    the Elixir host. Resolves `{{secret:NAME}}` placeholders from `LocalVault`
    solely at the HTTP boundary, pins the destination to `allowed_domains`,
    validates every resolved DNS IP via `EgressProxy.public_ip?/1`, connects via
    `Mint.HTTP` to the numeric IP with SNI/Host bound to the hostname, refuses
    all 3xx redirects, and scrubs every secret value from the response body.
  - **Tier 2 (`tier: "exec"`):** Sandboxed local executable with a stripped env.
    Defaults to `secret_mode: "brokered_proxy"` (zero raw secrets in env). When
    explicitly opted into `secret_mode: "tool_env"`, injects ONLY secrets scoped
    `tool_env:<slug>`, binds an `EgressProxy` strictly to `allowed_domains`, and
    scrubs stdout/stderr before returning.

  Every invocation is recorded in `UserTools.Audit` (never logging secrets).
  """

  alias FactoryHarnessUi.{Secret, UserTools, WorkspaceSecrets}
  alias FactoryHarnessUi.Runtime.{EgressProxy, SandboxPolicy}
  alias FactoryHarnessUi.UserTools.Audit
  alias FactoryHarnessUi.Workspaces.Workspace

  @max_headers_bytes 32_768
  @default_safe_path "/usr/local/bin:/usr/bin:/bin:/opt/homebrew/bin"

  @doc """
  Executes a registered user tool `slug` for `workspace` with `args`.

  Options:
  - `:allow_write` (boolean, default `false`) — must be `true` to run `side_effects: "write"` tools
  - `:dry_run` (boolean, default `false`) — allows testing disabled drafts
  - `:caller` (string, default `"toolbox"`) — recorded in `tool_invocations`
  - `:thread_id` (integer | nil) — recorded in `tool_invocations`
  - `:cred_opts` (keyword) — forwarded to `WorkspaceSecrets` (useful in tests)
  - `:resolve` — injectable DNS resolver `fn host, timeout_ms -> {:ok, [ip_tuple]} end`
  - `:http_request` — injectable HTTP transport for deterministic Tier 1 tests
  - `:exec_fun` — injectable subprocess runner for deterministic Tier 2 tests
  """
  @spec execute(Workspace.t(), String.t(), map(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def execute(%Workspace{} = workspace, slug, args \\ %{}, opts \\ []) when is_map(args) do
    started_ms = System.monotonic_time(:millisecond)
    caller = Keyword.get(opts, :caller, if(opts[:dry_run], do: "dry_run", else: "toolbox"))
    thread_id = Keyword.get(opts, :thread_id)
    allow_write? = Keyword.get(opts, :allow_write, false)
    dry_run? = Keyword.get(opts, :dry_run, false)

    with {:ok, tool} <- UserTools.get_tool(workspace, slug, opts),
         :ok <- check_enabled(tool.manifest, dry_run?),
         :ok <- check_side_effects(tool.manifest, allow_write?),
         :ok <- reserve_call(tool.manifest, opts),
         args = apply_defaults(tool.manifest.input_schema, args),
         :ok <- validate_required_args(tool.manifest, args) do
      result =
        case tool.manifest.tier do
          "http" -> execute_http(workspace, tool.manifest, args, opts)
          "exec" -> execute_exec(workspace, tool, args, opts)
          other -> {:error, {:unsupported_tier, other}}
        end

      duration_ms = max(System.monotonic_time(:millisecond) - started_ms, 0)
      record_audit(workspace.id, thread_id, tool.manifest, caller, duration_ms, result)

      case result do
        {:ok, payload} ->
          {:ok, Map.put(payload, :duration_ms, duration_ms)}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  # --- Policy Guards ---

  defp check_enabled(%{enabled: true}, _dry_run?), do: :ok
  defp check_enabled(_manifest, true), do: :ok
  defp check_enabled(_manifest, false), do: {:error, :tool_disabled}

  defp check_side_effects(%{side_effects: "read_only"}, _allow_write?), do: :ok
  defp check_side_effects(%{side_effects: "write"}, true), do: :ok
  defp check_side_effects(%{side_effects: "write"}, false), do: {:error, :write_tool_not_allowed}

  defp reserve_call(manifest, opts) do
    case opts[:reserve_call] do
      reserve when is_function(reserve, 1) ->
        reserve.(manifest)

      nil ->
        if Keyword.get(opts, :prior_calls, 0) < manifest.limits.max_calls_per_turn,
          do: :ok,
          else: {:error, :call_limit_exceeded}
    end
  end

  defp apply_defaults(%{"properties" => properties}, args) when is_map(properties) do
    Enum.reduce(properties, args, fn
      {key, %{"default" => value}}, acc ->
        if fetch_arg(acc, key) == :error, do: Map.put(acc, key, value), else: acc

      _, acc ->
        acc
    end)
  end

  defp apply_defaults(_, args), do: args

  defp validate_required_args(%{input_schema: %{"required" => required}}, args)
       when is_list(required) do
    missing =
      Enum.reject(required, fn key ->
        val = Map.get(args, key) || Map.get(args, to_string(key))
        not is_nil(val) and val != ""
      end)

    if missing == [], do: :ok, else: {:error, {:missing_required_args, missing}}
  end

  defp validate_required_args(_, _), do: :ok

  # =========================================================================
  # Tier 1 — Declarative HTTP Tool (100% Secret-Blind Host Execution)
  # =========================================================================

  defp execute_http(workspace, manifest, args, opts) do
    cred_opts = Keyword.get(opts, :cred_opts, [])

    with {:ok, secrets_map} <-
           WorkspaceSecrets.resolve_for_tool(
             workspace,
             manifest.slug,
             manifest.secrets,
             Keyword.put(cred_opts, :tier, :http)
           ),
         {:ok, rendered_url} <- render_url(manifest.url, args),
         {:ok, target} <- validate_target_url(rendered_url, manifest.allowed_domains),
         {:ok, addresses} <- resolve_target_dns(target, manifest.limits.timeout_ms, opts),
         {:ok, address} <- select_public_ip(addresses, opts),
         {:ok, headers} <- render_headers(manifest.headers, args, secrets_map, target),
         {:ok, body_bin} <-
           render_body(manifest.method, manifest.body_template, args, secrets_map),
         {:ok, response} <-
           perform_http_request(
             %{
               method: manifest.method,
               scheme: target.scheme,
               address: address,
               port: target.port,
               host: target.host,
               host_header: target.host_header,
               target: target.target,
               headers: headers,
               body: body_bin,
               timeout_ms: manifest.limits.timeout_ms,
               max_response_bytes: manifest.limits.max_response_bytes
             },
             opts
           ),
         :ok <- check_http_status(response.status) do
      secret_values = Map.values(secrets_map)
      redacted_raw = WorkspaceSecrets.redact_binary(response.body, secret_values)

      {truncated_raw, truncated?} =
        truncate_bytes(redacted_raw, manifest.limits.max_response_bytes)

      data = project_response(truncated_raw, manifest.response_extract, secret_values)

      {:ok,
       %{
         tool: manifest.slug,
         tier: "http",
         side_effects: manifest.side_effects,
         status: response.status,
         untrusted_data: true,
         truncated: truncated?,
         response_bytes: byte_size(truncated_raw),
         data: data
       }}
    end
  end

  defp render_url(template, args) when is_binary(template) do
    rendered =
      Regex.replace(~r/\{\{arg\.([a-zA-Z0-9_]+)\}\}/, template, fn _, key ->
        val =
          case fetch_arg(args, key) do
            {:ok, v} -> v
            :error -> ""
          end

        URI.encode_www_form(to_string(val))
      end)

    if String.contains?(rendered, "{{secret:") do
      {:error, :secret_in_url_forbidden}
    else
      {:ok, rendered}
    end
  end

  defp validate_target_url(url, allowed_domains) do
    with true <- byte_size(url) <= 2_048 and String.valid?(url),
         false <- String.match?(url, ~r/[\s\x00-\x1F\x7F]/),
         %URI{scheme: scheme, host: host, port: port, userinfo: nil, fragment: nil} = uri
         when scheme in ["https", "http"] and is_binary(host) and host != "" <- URI.parse(url),
         down_host = String.downcase(host),
         true <- down_host in allowed_domains || {:error, :domain_not_allowed} do
      path = if is_binary(uri.path) and uri.path != "", do: uri.path, else: "/"

      target_path =
        if is_binary(uri.query) and uri.query != "", do: path <> "?" <> uri.query, else: path

      {:ok,
       %{
         scheme: String.to_atom(scheme),
         host: down_host,
         port: port || if(scheme == "https", do: 443, else: 80),
         host_header: down_host,
         target: target_path
       }}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :invalid_url}
    end
  end

  defp resolve_target_dns(%{host: host}, timeout_ms, opts) do
    resolver = Keyword.get(opts, :resolve, &default_resolve/2)
    task = Task.async(fn -> resolver.(host, min(timeout_ms, 5_000)) end)

    case Task.yield(task, min(timeout_ms, 5_000)) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, [_ | _] = addrs}} -> {:ok, addrs}
      {:ok, {:error, :timeout}} -> {:error, :timeout}
      _ -> {:error, :dns_unavailable}
    end
  end

  defp default_resolve(host, _timeout) do
    charlist = String.to_charlist(host)

    v4 =
      case :inet.getaddrs(charlist, :inet) do
        {:ok, list} -> list
        _ -> []
      end

    v6 =
      case :inet.getaddrs(charlist, :inet6) do
        {:ok, list} -> list
        _ -> []
      end

    case v4 ++ v6 do
      [] -> {:error, :nxdomain}
      addrs -> {:ok, addrs}
    end
  end

  defp select_public_ip(addresses, opts) do
    addrs = Enum.uniq(addresses)
    allow_private? = Keyword.get(opts, :allow_private_ips_for_test, false)

    if allow_private? or Enum.all?(addrs, &EgressProxy.public_ip?/1),
      do: {:ok, List.first(addrs)},
      else: {:error, :blocked_destination}
  end

  defp render_headers(headers_map, args, secrets_map, target) do
    rendered =
      Enum.map(headers_map || %{}, fn {k, v} ->
        {String.downcase(to_string(k)), interpolate_string(to_string(v), args, secrets_map)}
      end)

    has_host? = Enum.any?(rendered, fn {k, _} -> k == "host" end)
    has_enc? = Enum.any?(rendered, fn {k, _} -> k == "accept-encoding" end)

    extra =
      []
      |> then(fn acc -> if has_host?, do: acc, else: [{"host", target.host_header} | acc] end)
      |> then(fn acc -> if has_enc?, do: acc, else: [{"accept-encoding", "identity"} | acc] end)

    {:ok, extra ++ rendered}
  end

  defp render_body("GET", _template, _args, _secrets), do: {:ok, nil}
  defp render_body("POST", nil, args, _secrets), do: {:ok, Jason.encode!(args)}

  defp render_body("POST", template, args, secrets_map) do
    rendered = interpolate_json(template, args, secrets_map)
    {:ok, Jason.encode!(rendered)}
  end

  defp interpolate_json(map, args, secrets) when is_map(map) do
    Map.new(map, fn {k, v} -> {k, interpolate_json(v, args, secrets)} end)
  end

  defp interpolate_json(list, args, secrets) when is_list(list) do
    Enum.map(list, &interpolate_json(&1, args, secrets))
  end

  defp interpolate_json(str, args, secrets) when is_binary(str) do
    case Regex.run(~r/\A\{\{arg\.([a-zA-Z0-9_]+)\}\}\z/, str) do
      [_, key] ->
        case fetch_arg(args, key) do
          {:ok, val} -> val
          :error -> ""
        end

      _ ->
        interpolate_string(str, args, secrets)
    end
  end

  defp interpolate_json(other, _args, _secrets), do: other

  defp interpolate_string(str, args, secrets) do
    str
    |> then(fn s ->
      Regex.replace(~r/\{\{arg\.([a-zA-Z0-9_]+)\}\}/, s, fn _, key ->
        case fetch_arg(args, key) do
          {:ok, val} -> to_string(val)
          :error -> ""
        end
      end)
    end)
    |> then(fn s ->
      Regex.replace(~r/\{\{secret:([A-Z0-9_]+)\}\}/, s, fn _, key ->
        case Map.get(secrets, key) do
          %Secret{} = sec -> Secret.expose(sec)
          _ -> ""
        end
      end)
    end)
  end

  defp fetch_arg(args, key) do
    cond do
      Map.has_key?(args, key) ->
        {:ok, Map.get(args, key)}

      true ->
        Enum.find_value(args, :error, fn {k, v} ->
          if to_string(k) == key, do: {:ok, v}, else: nil
        end)
    end
  end

  defp perform_http_request(request, opts) do
    http_fun = Keyword.get(opts, :http_request, &mint_http_request/1)

    try do
      case http_fun.(request) do
        {:ok, %{status: status, headers: headers, body: body}}
        when is_integer(status) and is_list(headers) and is_binary(body) ->
          {:ok, %{status: status, headers: headers, body: body}}

        {:error, reason} ->
          {:error, reason}

        _ ->
          {:error, :http_failed}
      end
    rescue
      _ -> {:error, :http_failed}
    catch
      _, _ -> {:error, :http_failed}
    end
  end

  defp check_http_status(status) when status in 200..299, do: :ok
  defp check_http_status(status) when status in 300..399, do: {:error, :redirect_refused}
  defp check_http_status(status), do: {:error, {:http_status, status}}

  defp mint_http_request(req) do
    transport_opts =
      [timeout: req.timeout_ms] ++
        if req.scheme == :https do
          [
            verify: :verify_peer,
            server_name_indication: String.to_charlist(req.host),
            depth: 4
          ]
        else
          []
        end

    connect_opts = [
      hostname: req.host,
      mode: :passive,
      protocols: [:http1],
      transport_opts: transport_opts
    ]

    case Mint.HTTP.connect(req.scheme, req.address, req.port, connect_opts) do
      {:ok, conn} ->
        result = do_mint_exchange(conn, req)
        _ = Mint.HTTP.close(conn)
        result

      {:error, %Mint.TransportError{reason: :timeout}} ->
        {:error, :timeout}

      {:error, _} ->
        {:error, :http_failed}
    end
  end

  defp do_mint_exchange(conn, req) do
    case Mint.HTTP.request(conn, req.method, req.target, req.headers, req.body) do
      {:ok, conn, ref} ->
        deadline = System.monotonic_time(:millisecond) + req.timeout_ms

        mint_recv_loop(conn, ref, deadline, req.max_response_bytes, %{
          status: nil,
          headers: [],
          body: ""
        })

      {:error, _conn, %Mint.TransportError{reason: :timeout}} ->
        {:error, :timeout}

      {:error, _conn, _} ->
        {:error, :http_failed}
    end
  end

  defp mint_recv_loop(conn, ref, deadline, max_bytes, acc) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining <= 0 do
      {:error, :timeout}
    else
      case Mint.HTTP.recv(conn, 0, remaining) do
        {:ok, conn, responses} ->
          case consume_mint(responses, ref, max_bytes, acc) do
            {:done, acc} -> {:ok, acc}
            {:error, reason} -> {:error, reason}
            {:continue, acc} -> mint_recv_loop(conn, ref, deadline, max_bytes, acc)
          end

        {:error, _conn, %Mint.TransportError{reason: :timeout}, _} ->
          {:error, :timeout}

        {:error, _conn, _, _} ->
          {:error, :http_failed}
      end
    end
  end

  defp consume_mint(responses, ref, max_bytes, acc) do
    Enum.reduce_while(responses, {:continue, acc}, fn
      {:status, ^ref, status}, {:continue, acc} ->
        if status in 300..399 do
          {:halt, {:error, :redirect_refused}}
        else
          {:cont, {:continue, %{acc | status: status}}}
        end

      {:headers, ^ref, headers}, {:continue, acc} ->
        all = acc.headers ++ headers
        total = Enum.reduce(all, 0, fn {k, v}, sum -> sum + byte_size(k) + byte_size(v) end)

        if total > @max_headers_bytes,
          do: {:halt, {:error, :http_failed}},
          else: {:cont, {:continue, %{acc | headers: all}}}

      {:data, ^ref, data}, {:continue, acc} ->
        body = acc.body <> data

        if byte_size(body) > max_bytes * 2,
          do: {:halt, {:error, :response_too_large}},
          else: {:cont, {:continue, %{acc | body: body}}}

      {:done, ^ref}, {:continue, %{status: status} = acc} when is_integer(status) ->
        {:halt, {:done, acc}}

      {:error, ^ref, _}, _ ->
        {:halt, {:error, :http_failed}}

      _, {:continue, acc} ->
        {:cont, {:continue, acc}}
    end)
  end

  defp project_response(raw, extract_path, secret_values) do
    case Jason.decode(raw) do
      {:ok, decoded} ->
        projected =
          case extract_path do
            path when is_binary(path) and path != "" ->
              extract_dot_path(decoded, String.split(path, ".", trim: true))

            _ ->
              decoded
          end

        redact_term(projected, secret_values)

      _ ->
        raw
    end
  end

  defp extract_dot_path(term, []), do: term

  defp extract_dot_path(map, [key | rest]) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, val} -> extract_dot_path(val, rest)
      :error -> map
    end
  end

  defp extract_dot_path(term, _), do: term

  defp redact_term(bin, secrets) when is_binary(bin),
    do: WorkspaceSecrets.redact_binary(bin, secrets)

  defp redact_term(map, secrets) when is_map(map),
    do: Map.new(map, fn {k, v} -> {k, redact_term(v, secrets)} end)

  defp redact_term(list, secrets) when is_list(list),
    do: Enum.map(list, &redact_term(&1, secrets))

  defp redact_term(other, _secrets), do: other

  # =========================================================================
  # Tier 2 — Sandboxed Local Executable Tool
  # =========================================================================

  defp execute_exec(workspace, tool, args, opts) do
    manifest = tool.manifest
    cred_opts = Keyword.get(opts, :cred_opts, [])

    with {:ok, secrets_map} <- resolve_exec_secrets(workspace, manifest, cred_opts),
         {:ok, proxy_pid, port, proxy_env} <- maybe_start_tool_proxy(manifest) do
      try do
        base_env = [
          {"PATH", @default_safe_path},
          {"HOME", Path.dirname(tool.path)},
          {"PATHGUIDED_TOOL_SLUG", manifest.slug},
          {"PATHGUIDED_TOOL_ARGS", Jason.encode!(args)}
        ]

        broker_env =
          case {Keyword.get(opts, :broker_url), Keyword.get(opts, :broker_token)} do
            {u, t} when is_binary(u) and is_binary(t) ->
              [{"PATHGUIDED_TOOL_BROKER_URL", u}, {"PATHGUIDED_TOOL_BROKER_TOKEN", t}]

            _ ->
              []
          end

        secret_env =
          if manifest.secret_mode == "tool_env" do
            Enum.map(secrets_map, fn {k, %Secret{} = s} -> {k, Secret.expose(s)} end)
          else
            []
          end

        env = base_env ++ broker_env ++ proxy_env ++ secret_env
        cd = Path.dirname(tool.path)
        [exe | cmd_args] = manifest.command

        exec_fun = Keyword.get(opts, :exec_fun, &default_exec/4)

        case exec_fun.(exe, cmd_args, env,
               cd: cd,
               proxy_port: port,
               timeout_ms: manifest.limits.timeout_ms
             ) do
          {output, 0} when is_binary(output) ->
            all_secrets =
              Map.values(secrets_map) ++
                Enum.map(WorkspaceSecrets.resolve_for_run(workspace, cred_opts), &elem(&1, 1))

            redacted = WorkspaceSecrets.redact_binary(output, all_secrets)
            {truncated, truncated?} = truncate_bytes(redacted, manifest.limits.max_response_bytes)

            data =
              case Jason.decode(truncated) do
                {:ok, decoded} -> redact_term(decoded, all_secrets)
                _ -> truncated
              end

            {:ok,
             %{
               tool: manifest.slug,
               tier: "exec",
               side_effects: manifest.side_effects,
               status: 0,
               untrusted_data: true,
               truncated: truncated?,
               response_bytes: byte_size(truncated),
               data: data
             }}

          {output, code} when is_binary(output) and is_integer(code) ->
            {:error,
             {:exec_failed, code,
              String.slice(
                WorkspaceSecrets.redact_binary(output, Map.values(secrets_map)),
                0,
                400
              )}}

          {:error, reason} ->
            {:error, reason}
        end
      after
        EgressProxy.stop(proxy_pid)
      end
    end
  end

  defp resolve_exec_secrets(_workspace, %{secret_mode: "brokered_proxy"}, _cred_opts),
    do: {:ok, %{}}

  defp resolve_exec_secrets(workspace, %{secret_mode: "tool_env"} = manifest, cred_opts) do
    WorkspaceSecrets.resolve_for_tool(
      workspace,
      manifest.slug,
      manifest.secrets,
      Keyword.put(cred_opts, :tier, :exec)
    )
  end

  defp maybe_start_tool_proxy(%{allowed_domains: []}), do: {:ok, nil, nil, []}

  defp maybe_start_tool_proxy(%{allowed_domains: domains}) do
    policy = %SandboxPolicy{
      egress_mode: "proxy_allowlist",
      egress_presets: [],
      allowed_domains: domains
    }

    case EgressProxy.start_for_run(policy) do
      {:ok, pid, port} ->
        url = "http://127.0.0.1:#{port}"
        {:ok, pid, port, [{"HTTP_PROXY", url}, {"HTTPS_PROXY", url}]}

      _ ->
        {:error, :proxy_unavailable}
    end
  catch
    :exit, _ -> {:error, :proxy_unavailable}
  end

  defp default_exec(exe, cmd_args, env, opts) do
    cd = SandboxPolicy.canonicalize(opts[:cd])

    with {:ok, launcher, flags} <- sandbox(cd, opts[:proxy_port]) do
      # System.cmd merges env into the parent environment. Explicitly unset
      # every other variable, keeping tool credentials out of the command line.
      allowed = Map.new(env)

      clear =
        for key <- Map.keys(System.get_env()), not Map.has_key?(allowed, key), do: {key, nil}

      task =
        Task.async(fn ->
          try do
            System.cmd(launcher, flags ++ [exe | cmd_args],
              cd: cd,
              env: clear ++ env,
              stderr_to_stdout: true
            )
          rescue
            _ in [ArgumentError, ErlangError] -> {:error, :sandbox_launch_failed}
          end
        end)

      case Task.yield(task, opts[:timeout_ms]) || Task.shutdown(task, :brutal_kill) do
        {:ok, result} -> result
        _ -> {:error, :timeout}
      end
    end
  end

  # Scripts need read access to their own files and system runtimes, not
  # the writable project checkout granted to a build.
  defp sandbox(cd, port) do
    case SandboxPolicy.resolve_backend(%SandboxPolicy{}, []) do
      {:ok, :seatbelt} ->
        network =
          if is_integer(port),
            do: ~s|(allow network-outbound (remote tcp "localhost:#{port}"))|,
            else: ""

        profile = """
        (version 1)
        (deny default)
        (import "system.sb")
        (allow process-exec process-fork sysctl-read)
        (allow file-read-metadata)
        (allow file-read* (subpath (param "TOOL_DIR"))
          (subpath "/usr") (subpath "/bin")
          (subpath "/opt/homebrew") (subpath "/private/etc/ssl")
          (literal "/dev/null") (literal "/dev/urandom") (literal "/dev/random"))
        (allow file-write* (literal "/dev/null"))
        #{network}
        """

        {:ok, "/usr/bin/sandbox-exec", ["-D", "TOOL_DIR=" <> cd, "-p", profile]}

      {:ok, :bwrap} when is_nil(port) ->
        mounts =
          for dir <- ~w(/usr /bin /lib /lib64), File.dir?(dir), reduce: [] do
            flags -> flags ++ ["--ro-bind", dir, dir]
          end

        {:ok, "/usr/bin/bwrap",
         [
           "--unshare-all",
           "--die-with-parent",
           "--new-session",
           "--dev",
           "/dev",
           "--proc",
           "/proc"
         ] ++
           mounts ++
           ["--ro-bind", cd, cd, "--chdir", cd, "--"]}

      _ ->
        # An isolated Linux network namespace cannot reach the host proxy.
        {:error, :sandbox_unavailable}
    end
  end

  # --- Helpers ---

  defp truncate_bytes(bin, max_bytes) when byte_size(bin) <= max_bytes, do: {bin, false}

  defp truncate_bytes(bin, max_bytes) do
    {String.byte_slice(bin, 0, max_bytes), true}
  end

  defp record_audit(workspace_id, thread_id, manifest, caller, duration_ms, result) do
    attrs =
      case result do
        {:ok, payload} ->
          %{
            workspace_id: workspace_id,
            thread_id: thread_id,
            tool_slug: manifest.slug,
            tier: manifest.tier,
            side_effects: manifest.side_effects,
            caller: to_string(caller),
            status: "ok",
            duration_ms: duration_ms,
            response_bytes: payload[:response_bytes] || 0,
            error_reason: nil
          }

        {:error, reason} ->
          %{
            workspace_id: workspace_id,
            thread_id: thread_id,
            tool_slug: manifest.slug,
            tier: manifest.tier,
            side_effects: manifest.side_effects,
            caller: to_string(caller),
            status: "error",
            duration_ms: duration_ms,
            response_bytes: 0,
            error_reason: inspect(reason)
          }
      end

    _ = Audit.record(attrs)
    :ok
  rescue
    _ -> :ok
  end
end
