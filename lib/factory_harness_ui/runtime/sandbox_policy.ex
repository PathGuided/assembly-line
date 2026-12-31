defmodule FactoryHarnessUi.Runtime.SandboxPolicy do
  @moduledoc """
  Declarative per-workspace local sandbox and egress policy.

  One policy definition compiles to:
  - **macOS Seatbelt (`.sb`)** profiles for `factory-harness --sandbox-profile`
  - **Loopback Egress Proxy** allowlist rules (`FactoryHarnessUi.Runtime.EgressProxy`)
  - **OpenShell YAML** policy previews for Linux execution hosts and cloud parity
  """

  @modes ~w(auto seatbelt bwrap disabled)
  @egress_modes ~w(proxy_allowlist offline unrestricted)
  @presets %{
    "package_registries" => [
      "registry.npmjs.org",
      "registry.yarnpkg.com",
      "nodejs.org",
      "repo.hex.pm",
      "builds.hex.pm",
      "crates.io",
      "static.crates.io",
      "index.crates.io",
      "pypi.org",
      "files.pythonhosted.org",
      "rubygems.org",
      "proxy.golang.org",
      "sum.golang.org"
    ],
    "github_readonly" => [
      "github.com",
      "codeload.github.com",
      "objects.githubusercontent.com",
      "raw.githubusercontent.com",
      "releases.githubusercontent.com"
    ]
  }
  @default_presets ~w(package_registries github_readonly)
  @private_host_suffixes ~w(.local .localhost .internal .ts.net .arpa .home .lan .corp)
  @seatbelt_bin "/usr/bin/sandbox-exec"
  @bwrap_bin "/usr/bin/bwrap"

  defstruct mode: "auto",
            egress_mode: "proxy_allowlist",
            egress_presets: @default_presets,
            allowed_domains: [],
            allow_loopback_tests: false

  @type t :: %__MODULE__{
          mode: String.t(),
          egress_mode: String.t(),
          egress_presets: [String.t()],
          allowed_domains: [String.t()],
          allow_loopback_tests: boolean()
        }

  @spec modes() :: [String.t()]
  def modes, do: @modes

  @spec egress_modes() :: [String.t()]
  def egress_modes, do: @egress_modes

  @spec preset_catalog() :: %{String.t() => [String.t()]}
  def preset_catalog, do: @presets

  @doc "Normalizes a persisted workspace `sandbox_policy` map (or nil) into a `%SandboxPolicy{}`."
  @spec from_map(map() | nil, keyword()) :: t()
  def from_map(map, opts \\ [])
  def from_map(%__MODULE__{} = policy, _opts), do: policy

  def from_map(map, opts) when is_map(map) do
    mode =
      pick_enum(map, "mode", @modes, nil) ||
        pick_enum(FactoryHarnessUi.LocalConfig.read(opts), "default_sandbox_mode", @modes, "auto")

    egress_mode = pick_enum(map, "egress_mode", @egress_modes, "proxy_allowlist")

    presets =
      case fetch_field(map, "egress_presets") do
        list when is_list(list) ->
          list
          |> Enum.map(&to_string/1)
          |> Enum.filter(&Map.has_key?(@presets, &1))
          |> Enum.uniq()

        nil ->
          @default_presets

        _ ->
          @default_presets
      end

    domains =
      case fetch_field(map, "allowed_domains") do
        list when is_list(list) ->
          list
          |> Enum.map(&normalize_domain/1)
          |> Enum.flat_map(fn
            {:ok, d} -> [d]
            :error -> []
          end)
          |> Enum.uniq()

        _ ->
          []
      end

    allow_loopback =
      case fetch_field(map, "allow_loopback_tests") do
        val when is_boolean(val) -> val
        "false" -> false
        "true" -> true
        _ -> false
      end

    %__MODULE__{
      mode: mode,
      egress_mode: egress_mode,
      egress_presets: presets,
      allowed_domains: domains,
      allow_loopback_tests: allow_loopback
    }
  end

  def from_map(_, opts), do: from_map(%{}, opts)

  @doc "Serializes a `%SandboxPolicy{}` into a string-keyed map suitable for SQLite JSON storage."
  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = policy) do
    %{
      "mode" => policy.mode,
      "egress_mode" => policy.egress_mode,
      "egress_presets" => policy.egress_presets,
      "allowed_domains" => policy.allowed_domains,
      "allow_loopback_tests" => policy.allow_loopback_tests
    }
  end

  @doc """
  Validates and normalizes a user-supplied custom egress domain.

  Accepts public hostnames (`builds.example.com`) and single-level wildcard
  domains (`*.example.com`). Rejects IPs, `localhost`, private/internal suffixes
  (`.local`, `.internal`, `.ts.net`, etc.), schemes, ports, and paths.
  """
  @spec normalize_domain(term()) :: {:ok, String.t()} | :error
  def normalize_domain(raw) when is_binary(raw) do
    candidate =
      raw
      |> String.trim()
      |> String.downcase()
      |> String.trim_trailing(".")

    cond do
      candidate == "" or byte_size(candidate) > 253 ->
        :error

      String.contains?(candidate, ["://", "/", ":", "@", " ", "\t", "\n", "\r", "\\"]) ->
        :error

      candidate == "localhost" or
          Enum.any?(@private_host_suffixes, &String.ends_with?(candidate, &1)) ->
        :error

      ip_literal?(candidate) ->
        :error

      String.starts_with?(candidate, "*.") ->
        rest = String.trim_leading(candidate, "*.")

        if valid_public_hostname?(rest) and String.contains?(rest, ".") do
          {:ok, "*." <> rest}
        else
          :error
        end

      valid_public_hostname?(candidate) and String.contains?(candidate, ".") ->
        {:ok, candidate}

      true ->
        :error
    end
  end

  def normalize_domain(_), do: :error

  @doc "Returns the complete list of allowed host patterns for this policy."
  @spec effective_allowed_domains(t()) :: [String.t()]
  def effective_allowed_domains(%__MODULE__{egress_mode: "offline"}), do: []

  def effective_allowed_domains(%__MODULE__{} = policy) do
    preset_hosts =
      policy.egress_presets
      |> Enum.flat_map(&Map.get(@presets, &1, []))

    (preset_hosts ++ policy.allowed_domains)
    |> Enum.uniq()
  end

  @doc "Checks whether `host` matches the policy's allowed domains."
  @spec domain_allowed?(t(), String.t()) :: boolean()
  def domain_allowed?(%__MODULE__{egress_mode: "unrestricted"}, host) when is_binary(host) do
    normalized = host |> String.trim() |> String.downcase() |> String.trim_trailing(".")
    normalized != "" and normalized != "localhost" and
      not Enum.any?(@private_host_suffixes, &String.ends_with?(normalized, &1))
  end

  def domain_allowed?(%__MODULE__{egress_mode: "offline"}, _host), do: false

  def domain_allowed?(%__MODULE__{} = policy, host) when is_binary(host) do
    normalized = host |> String.trim() |> String.downcase() |> String.trim_trailing(".")

    if normalized == "" or normalized == "localhost" or
         Enum.any?(@private_host_suffixes, &String.ends_with?(normalized, &1)) do
      false
    else
      Enum.any?(effective_allowed_domains(policy), fn pattern ->
        matches_domain?(normalized, pattern)
      end)
    end
  end

  def domain_allowed?(_, _), do: false

  @doc """
  Resolves the effective local sandbox backend for this host and harness binary.

  - `"disabled"` -> `{:ok, :disabled}`
  - `"auto"` -> `{:ok, :seatbelt}` on macOS when `/usr/bin/sandbox-exec` and
    `--sandbox-profile` are available; `{:ok, :bwrap}` on Linux when `/usr/bin/bwrap`
    and `--sandbox-bwrap` are available; else `{:ok, :disabled}`
  - `"seatbelt"` -> `{:ok, :seatbelt}` when supported, else `{:error, :seatbelt_unavailable}`
  - `"bwrap"` -> `{:ok, :bwrap}` when supported, else `{:error, :bwrap_unavailable}`
  """
  @spec resolve_backend(t(), keyword()) ::
          {:ok, :seatbelt | :bwrap | :disabled}
          | {:error, :seatbelt_unavailable | :bwrap_unavailable}
  def resolve_backend(%__MODULE__{mode: "disabled"}, _opts), do: {:ok, :disabled}

  def resolve_backend(%__MODULE__{mode: mode}, opts) do
    os_type = Keyword.get(opts, :os_type, :os.type())
    file_exists? = Keyword.get(opts, :file_exists?, &File.regular?/1)

    harness_seatbelt? =
      Keyword.get(opts, :harness_supports_seatbelt?, Keyword.get(opts, :harness_supports_sandbox?, true))

    harness_bwrap? = Keyword.get(opts, :harness_supports_bwrap?, true)

    seatbelt_ready? =
      os_type == {:unix, :darwin} and file_exists?.(@seatbelt_bin) and harness_seatbelt?

    bwrap_ready? =
      os_type == {:unix, :linux} and file_exists?.(@bwrap_bin) and harness_bwrap?

    case mode do
      "seatbelt" ->
        if seatbelt_ready?, do: {:ok, :seatbelt}, else: {:error, :seatbelt_unavailable}

      "bwrap" ->
        if bwrap_ready?, do: {:ok, :bwrap}, else: {:error, :bwrap_unavailable}

      "auto" ->
        cond do
          seatbelt_ready? -> {:ok, :seatbelt}
          bwrap_ready? -> {:ok, :bwrap}
          true -> {:ok, :disabled}
        end
    end
  end

  @doc "Returns whether Seatbelt (`/usr/bin/sandbox-exec`) is natively available on this host."
  @spec seatbelt_available?(keyword()) :: boolean()
  def seatbelt_available?(opts \\ []) do
    os_type = Keyword.get(opts, :os_type, :os.type())
    file_exists? = Keyword.get(opts, :file_exists?, &File.regular?/1)
    os_type == {:unix, :darwin} and file_exists?.(@seatbelt_bin)
  end

  @doc "Returns whether Linux bubblewrap (`/usr/bin/bwrap`) is natively available on this host."
  @spec bwrap_available?(keyword()) :: boolean()
  def bwrap_available?(opts \\ []) do
    os_type = Keyword.get(opts, :os_type, :os.type())
    file_exists? = Keyword.get(opts, :file_exists?, &File.regular?/1)
    os_type == {:unix, :linux} and file_exists?.(@bwrap_bin)
  end

  @doc """
  Compiles a `%SandboxPolicy{}` and concrete run paths into a macOS Seatbelt (`.sb`) profile.

  All paths are canonicalized (resolving `/var` -> `/private/var`, `/tmp` -> `/private/tmp`, etc.)
  so XNU Seatbelt subpath matching behaves deterministically.
  """
  @spec compile_seatbelt(t(), map()) :: String.t()
  def compile_seatbelt(%__MODULE__{} = policy, ctx) when is_map(ctx) do
    home = canonicalize(Map.fetch!(ctx, :home))
    checkout = canonicalize(Map.fetch!(ctx, :checkout_dir))
    run_dir = canonicalize(Map.fetch!(ctx, :run_dir))
    tmp_dir = canonicalize(Map.get(ctx, :tmp_dir) || Path.join(run_dir, "tmp"))
    cache_dir = canonicalize(Map.get(ctx, :cache_dir) || Path.join(run_dir, "cache"))
    state_dir = canonicalize(Map.get(ctx, :state_dir) || Path.join(home, ".local/state/factory-harness-ui"))
    creds_dir =
      canonicalize(
        Map.get(ctx, :credentials_dir) || Path.join(home, ".local/share/assembly-line/credentials")
      )

    workbench_dir = Path.join(run_dir, "workbench")
    scratch_dir = Path.join(run_dir, "scratch")
    git_common_dir = if dir = Map.get(ctx, :git_common_dir), do: canonicalize(dir), else: nil
    egress_port = Map.get(ctx, :egress_port)

    denied_reads =
      [
        Path.join(home, ".ssh"),
        Path.join(home, ".aws"),
        Path.join(home, ".gnupg"),
        Path.join(home, ".kube"),
        Path.join(home, ".config/gh"),
        Path.join(home, ".config/gcloud"),
        Path.join(home, ".pi"),
        Path.join(home, ".claude"),
        Path.join(home, ".codex"),
        Path.join(home, "Library/Keychains"),
        Path.join(home, ".config/assembly-line"),
        Path.join(home, ".config/factory-harness-ui"),
        Path.join(home, ".local/share/assembly-line/credentials"),
        Path.join(home, ".local/share/factory-harness-ui/credentials"),
        Path.join(home, ".local/share/pathguided/credentials"),
        creds_dir,
        state_dir,
        Path.join(home, "Documents")
      ]
      |> Enum.map(&canonicalize/1)
      |> Enum.uniq()

    allowed_read_overrides =
      [
        checkout,
        workbench_dir,
        scratch_dir,
        tmp_dir,
        cache_dir,
        git_common_dir
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    writable_subpaths =
      [
        checkout,
        workbench_dir,
        scratch_dir,
        tmp_dir,
        cache_dir
      ]
      |> Enum.uniq()

    parent_metadata_paths =
      allowed_read_overrides
      |> Enum.flat_map(&ancestor_paths/1)
      |> Enum.uniq()

    network_block =
      case policy.egress_mode do
        "unrestricted" ->
          """
          ;; Egress mode: unrestricted
          (allow network*)
          """

        "offline" ->
          if policy.allow_loopback_tests do
            """
            ;; Egress mode: offline (loopback test servers permitted)
            (allow network-bind (local ip "localhost:*"))
            (allow network-inbound (local ip "localhost:*"))
            (allow network-outbound (remote ip "localhost:*"))
            """
          else
            """
            ;; Egress mode: offline (all network denied)
            """
          end

        "proxy_allowlist" ->
          cond do
            policy.allow_loopback_tests ->
              """
              ;; Egress mode: proxy_allowlist (outbound internet restricted to loopback proxy;
              ;; loopback test servers permitted; Inference Proxy enforces fhl_ lease auth)
              (allow network-bind (local ip "localhost:*"))
              (allow network-inbound (local ip "localhost:*"))
              (allow network-outbound (remote ip "localhost:*"))
              """

            is_integer(egress_port) and egress_port > 0 ->
              """
              ;; Egress mode: proxy_allowlist (strictly pinned to run egress proxy TCP port;
              ;; all other localhost ports including Assembly Line UI / Inference Proxy are denied)
              (allow network-outbound (remote tcp "localhost:#{egress_port}"))
              """

            true ->
              """
              ;; Egress mode: proxy_allowlist (no egress port assigned; outbound denied)
              """
          end
      end

    """
    ;; Generated by PathGuided Assembly Line (SandboxPolicy)
    ;; Mode: seatbelt | Egress: #{policy.egress_mode}
    (version 1)
    (deny default)

    ;; Process lifecycle & basic macOS runtime IPC
    (allow process-exec process-fork signal)
    (allow sysctl-read mach-lookup ipc-posix-shm)
    (allow file-ioctl (literal "/dev/tty") (literal "/dev/dtracehelper"))

    ;; Read baseline so /usr, /System, /Library, Homebrew, mise, and system libs work
    (allow file-read*)

    ;; Deny sensitive user credentials, keychains, app state, and sibling repos
    (deny file-read*
    #{format_subpaths(denied_reads)})

    ;; Re-allow only this run's isolated checkout, workbench, scratch, temp, and build cache
    (allow file-read*
    #{format_subpaths(allowed_read_overrides)})

    ;; Allow stat/metadata traversal on parent directories (required by Node/Bun/Elixir)
    (allow file-read-metadata
    #{format_literals(parent_metadata_paths)})

    ;; Strict write allowlist: never allows writing <run_dir> root, events.jsonl, control.jsonl, or $HOME
    (allow file-write*
      (literal "/dev/null")
      (literal "/dev/tty")
      (literal "/dev/dtracehelper")
    #{format_subpaths(writable_subpaths)})

    #{String.trim(network_block)}
    """
  end

  @doc """
  Compiles a `%SandboxPolicy{}` and concrete run paths into a Linux `bubblewrap`
  JSON specification for `factory-harness --sandbox-bwrap <path>`.
  """
  @spec compile_bwrap(t(), map()) :: map()
  def compile_bwrap(%__MODULE__{} = policy, ctx) when is_map(ctx) do
    home = canonicalize(Map.fetch!(ctx, :home))
    checkout = canonicalize(Map.fetch!(ctx, :checkout_dir))
    run_dir = canonicalize(Map.fetch!(ctx, :run_dir))
    tmp_dir = canonicalize(Map.get(ctx, :tmp_dir) || Path.join(run_dir, "tmp"))
    cache_dir = canonicalize(Map.get(ctx, :cache_dir) || Path.join(run_dir, "cache"))
    git_common_dir = if dir = Map.get(ctx, :git_common_dir), do: canonicalize(dir), else: nil

    %{
      "version" => 1,
      "home" => home,
      "unshare_net" => policy.egress_mode == "offline",
      "writable_paths" =>
        Enum.uniq([
          checkout,
          Path.join(run_dir, "workbench"),
          Path.join(run_dir, "scratch"),
          tmp_dir,
          cache_dir
        ]),
      "readonly_paths" =>
        [git_common_dir]
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()
    }
  end

  @doc """
  Compiles the same `%SandboxPolicy{}` into an OpenShell-compatible YAML policy
  for Linux execution hosts and cloud parity preview.
  """
  @spec compile_openshell(t(), keyword()) :: String.t()
  def compile_openshell(%__MODULE__{} = policy, opts \\ []) do
    checkout = Keyword.get(opts, :checkout_dir, "/workspace")
    domains = effective_allowed_domains(policy)

    network_section =
      case policy.egress_mode do
        "offline" ->
          "  default: deny\n  endpoints: []"

        "unrestricted" ->
          "  default: allow\n  endpoints: []"

        "proxy_allowlist" ->
          endpoints =
            Enum.map_join(domains, "\n", fn host ->
              "    - host: #{inspect(host)}\n      ports: [443, 80]\n      access: read-only"
            end)

          "  default: deny\n  public_ips_only: true\n  endpoints:\n" <>
            if(endpoints == "", do: "    []", else: endpoints)
      end

    """
    # Equivalent OpenShell policy (Linux / Cloud parity)
    version: 1
    filesystem_policy:
      include_workdir: true
      read_write:
        - #{inspect(checkout)}
        - "/tmp"
      deny_credentials_root: true
    network_policy:
    #{network_section}
    """
  end

  @doc "Canonicalizes a path even when leaf directories do not yet exist."
  @spec canonicalize(String.t()) :: String.t()
  def canonicalize(path) when is_binary(path) do
    expanded = Path.expand(path)
    resolve_existing_prefix(expanded, [])
  end

  # --- Helpers ---

  defp resolve_existing_prefix("/", tail) do
    Path.join(["/" | tail])
  end

  defp resolve_existing_prefix(path, tail) do
    if File.exists?(path) do
      real = realpath_existing(path)
      Path.join([real | tail])
    else
      parent = Path.dirname(path)
      base = Path.basename(path)

      if parent == path do
        Path.join([path | tail])
      else
        resolve_existing_prefix(parent, [base | tail])
      end
    end
  end

  defp realpath_existing(path) do
    # Resolve symlinks iteratively from root down so /var -> /private/var and /tmp -> /private/tmp
    path
    |> Path.split()
    |> Enum.reduce("", fn
      "/", "" ->
        "/"

      segment, acc ->
        next = Path.join(acc, segment)
        follow_symlink(next, 0)
    end)
  end

  defp follow_symlink(path, depth) when depth > 16, do: path

  defp follow_symlink(path, depth) do
    case :file.read_link(String.to_charlist(path)) do
      {:ok, target_chars} ->
        target = List.to_string(target_chars)

        resolved =
          if Path.type(target) == :absolute do
            Path.expand(target)
          else
            Path.expand(target, Path.dirname(path))
          end

        follow_symlink(resolved, depth + 1)

      {:error, _} ->
        path
    end
  end

  defp ancestor_paths(path) do
    path
    |> Path.split()
    |> Enum.scan(fn
      segment, "/" -> "/" <> segment
      segment, acc -> Path.join(acc, segment)
    end)
    |> Enum.reject(&(&1 == path))
  end

  defp format_subpaths(paths) do
    Enum.map_join(paths, "\n", fn path ->
      "  (subpath \"#{escape_sb(path)}\")"
    end)
  end

  defp format_literals(paths) do
    Enum.map_join(paths, "\n", fn path ->
      "  (literal \"#{escape_sb(path)}\")"
    end)
  end

  defp escape_sb(path) do
    path
    |> String.replace("\\", "\\\\")
    |> String.replace("\"", "\\\"")
  end

  defp matches_domain?(host, "*." <> suffix) do
    String.ends_with?(host, "." <> suffix) and byte_size(host) > byte_size(suffix) + 1
  end

  defp matches_domain?(host, exact), do: host == exact

  defp valid_public_hostname?(host) do
    labels = String.split(host, ".")

    length(labels) >= 2 and
      Enum.all?(labels, fn label ->
        byte_size(label) in 1..63 and
          Regex.match?(~r/\A[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\z/, label)
      end) and
      not Regex.match?(~r/\A[0-9]+\z/, List.last(labels))
  end

  defp ip_literal?(host) do
    case :inet.parse_address(String.to_charlist(host)) do
      {:ok, _} -> true
      {:error, _} -> false
    end
  end

  defp pick_enum(map, key, allowed, default) do
    case fetch_field(map, key) do
      val when is_binary(val) ->
        trimmed = String.trim(val)
        if trimmed in allowed, do: trimmed, else: default

      val when is_atom(val) and not is_nil(val) ->
        str = Atom.to_string(val)
        if str in allowed, do: str, else: default

      _ ->
        default
    end
  end

  defp fetch_field(map, key) do
    cond do
      Map.has_key?(map, key) -> Map.get(map, key)
      Map.has_key?(map, String.to_atom(key)) -> Map.get(map, String.to_atom(key))
      true -> nil
    end
  end
end
