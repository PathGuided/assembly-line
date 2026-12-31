defmodule FactoryHarnessUi.RuntimeConfig do
  @moduledoc """
  Zero-env runtime configuration helpers for local-first execution.

  Handles:
  - Private state directory creation (`~/.local/state/factory-harness-ui`, `0700`)
  - Default SQLite database path (`<state_dir>/factory_harness_ui.db`)
  - Automatic generation and reuse of `secret_key_base` (`0600`, atomic write)
  - Loopback port resolution (`127.0.0.1`, scanning `4000..4020` or ephemeral port when busy)
  - Production/dev server & reload flags
  """

  alias FactoryHarnessUi.LocalConfig

  @default_port 4000
  @default_port_span 20

  @spec default_state_dir(keyword()) :: String.t()
  def default_state_dir(opts \\ []) do
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)

    case Keyword.get(opts, :state_dir) || non_blank(get_env.("FACTORY_HARNESS_UI_STATE_DIR")) do
      dir when is_binary(dir) ->
        Path.expand(dir)

      _ ->
        Path.join(home_dir(opts, get_env), ".local/state/factory-harness-ui")
    end
  end

  @spec ensure_state_dir!(String.t()) :: String.t()
  def ensure_state_dir!(dir \\ default_state_dir()) when is_binary(dir) do
    expanded = Path.expand(dir)
    File.mkdir_p!(expanded)
    _ = File.chmod(expanded, 0o700)
    expanded
  end

  @doc """
  Resolves the Tier-2 credentials root with sensible defaults and zero custom
  environment variables required:
  1. Explicit `:credentials_dir` option (tests/internal callers)
  2. `CREDENTIALS_DIRECTORY` (Linux `systemd-creds` / `LoadCredentialEncrypted=`)
  3. `credentials_dir` in `~/.config/assembly-line/config.json`
  4. `$XDG_DATA_HOME/assembly-line/credentials` (when absolute)
  5. `~/.local/share/assembly-line/credentials`
  """
  @spec default_credentials_dir(keyword()) :: String.t()
  def default_credentials_dir(opts \\ []) do
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)
    app_creds = if Keyword.has_key?(opts, :home), do: nil, else: Application.get_env(:factory_harness_ui, :credentials_dir)

    cond do
      dir = non_blank(Keyword.get(opts, :credentials_dir)) ->
        Path.expand(dir)

      dir = non_blank(app_creds) ->
        Path.expand(dir)

      dir = non_blank(safe_get_env(get_env, "CREDENTIALS_DIRECTORY")) ->
        Path.expand(dir)

      dir = non_blank(LocalConfig.get(:credentials_dir, opts)) ->
        Path.expand(dir)

      xdg = non_blank(safe_get_env(get_env, "XDG_DATA_HOME")) ->
        if Path.type(xdg) == :absolute do
          Path.join([xdg, "assembly-line", "credentials"])
        else
          Path.join(home_dir(opts, get_env), ".local/share/assembly-line/credentials")
        end

      true ->
        Path.join(home_dir(opts, get_env), ".local/share/assembly-line/credentials")
    end
  end

  @doc "Legacy Tier-2 credentials dir from archived `factory-harness-ui` for read/migration fallback."
  @spec legacy_credentials_dir(keyword()) :: String.t()
  def legacy_credentials_dir(opts \\ []) do
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)
    Path.join(home_dir(opts, get_env), ".local/share/factory-harness-ui/credentials")
  end

  @spec ensure_credentials_dir!(String.t()) :: String.t()
  def ensure_credentials_dir!(dir \\ default_credentials_dir()) when is_binary(dir) do
    expanded = Path.expand(dir)
    refuse_symlink!(expanded)
    File.mkdir_p!(expanded)
    refuse_symlink!(expanded)
    _ = File.chmod(expanded, 0o700)
    expanded
  end

  @spec default_database_path(keyword()) :: String.t()
  def default_database_path(opts \\ []) do
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)

    case non_blank(get_env.("DATABASE_PATH")) do
      path when is_binary(path) ->
        expanded = Path.expand(path)
        File.mkdir_p!(Path.dirname(expanded))
        expanded

      nil ->
        state_dir = ensure_state_dir!(default_state_dir(opts))
        Path.join(state_dir, "factory_harness_ui.db")
    end
  end

  @doc """
  Resolves `secret_key_base` with zero required environment variables:
  1. Uses `SECRET_KEY_BASE` env var if explicitly set.
  2. Reuses `<credentials_dir>/secret_key_base` if present and valid (>= 64 bytes).
  3. Migrates legacy `<state_dir>/secret_key_base` into `<credentials_dir>/secret_key_base`
     if present and valid so existing installations preserve session keys.
  4. Generates 64 random bytes (Base64-encoded), writes atomically with `0600`
     permissions into `<credentials_dir>/secret_key_base`, and returns it.
  """
  @spec ensure_secret_key_base(keyword()) :: String.t()
  def ensure_secret_key_base(opts \\ []) do
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)

    case non_blank(get_env.("SECRET_KEY_BASE")) do
      secret when is_binary(secret) ->
        secret

      nil ->
        creds_dir = ensure_credentials_dir!(default_credentials_dir(opts))
        path = Path.join(creds_dir, "secret_key_base")

        legacy_paths = [
          Path.join(legacy_credentials_dir(opts), "secret_key_base"),
          Path.join(default_state_dir(opts), "secret_key_base")
        ]

        case read_existing_secret(path) do
          {:ok, existing} ->
            _ = File.chmod(path, 0o600)
            existing

          :error ->
            case Enum.find_value(legacy_paths, fn p ->
                   case read_existing_secret(p) do
                     {:ok, migrated} -> migrated
                     :error -> nil
                   end
                 end) do
              migrated when is_binary(migrated) ->
                atomic_write_private!(path, migrated <> "\n")
                migrated

              nil ->
                secret = :crypto.strong_rand_bytes(64) |> Base.encode64()
                atomic_write_private!(path, secret <> "\n")
                secret
            end
        end
    end
  end

  @doc """
  Resolves the loopback HTTP port on `127.0.0.1`.
  - If `PORT` env var is set, returns that integer directly.
  - Otherwise scans `preferred_port..(preferred_port + span)` (default `4000..4020`)
    for an available loopback port, falling back to an OS-assigned ephemeral port.
  """
  @spec resolve_loopback_port(keyword()) :: pos_integer()
  def resolve_loopback_port(opts \\ []) do
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)

    case non_blank(get_env.("PORT")) do
      port_str when is_binary(port_str) ->
        String.to_integer(port_str)

      nil ->
        preferred = Keyword.get(opts, :preferred_port, @default_port)
        span = Keyword.get(opts, :port_span, @default_port_span)
        port_available? = Keyword.get(opts, :port_available?, &loopback_port_available?/1)

        Enum.find(preferred..(preferred + span), port_available?) ||
          ephemeral_loopback_port()
    end
  end

  @spec loopback_port_available?(non_neg_integer()) :: boolean()
  def loopback_port_available?(port) when is_integer(port) and port > 0 do
    case :gen_tcp.listen(port, [:binary, ip: {127, 0, 0, 1}, active: false, reuseaddr: false]) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        true

      {:error, _reason} ->
        false
    end
  end

  @spec prod_host(keyword()) :: String.t()
  def prod_host(opts \\ []) do
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)
    non_blank(get_env.("PHX_HOST")) || "127.0.0.1"
  end

  @spec prod_server_enabled?(keyword()) :: boolean()
  def prod_server_enabled?(opts \\ []) do
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)

    case non_blank(get_env.("PHX_SERVER")) do
      nil -> true
      val -> String.downcase(val) not in ["false", "0", "no"]
    end
  end

  @spec dev_reload_enabled?(keyword()) :: boolean()
  def dev_reload_enabled?(opts \\ []) do
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)

    case non_blank(get_env.("DEV_RELOAD")) do
      val when is_binary(val) -> String.downcase(val) in ["true", "1", "yes"]
      nil -> false
    end
  end

  @spec atomic_write_private!(String.t(), iodata()) :: :ok
  def atomic_write_private!(path, content) when is_binary(path) do
    dir = Path.dirname(path)
    refuse_symlink!(dir)
    refuse_symlink!(path)
    File.mkdir_p!(dir)
    refuse_symlink!(dir)
    _ = File.chmod(dir, 0o700)

    tmp_path =
      Path.join(
        dir,
        ".#{Path.basename(path)}.tmp.#{System.unique_integer([:positive, :monotonic])}"
      )

    try do
      File.write!(tmp_path, "", [:exclusive])
      File.chmod!(tmp_path, 0o600)
      File.write!(tmp_path, content)
      File.rename!(tmp_path, path)
      :ok
    rescue
      error ->
        File.rm(tmp_path)
        reraise error, __STACKTRACE__
    end
  end

  defp refuse_symlink!(path) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :symlink}} ->
        raise File.Error, reason: :eloop, action: "refuse symlink secret path", path: path

      _ ->
        :ok
    end
  end

  defp read_existing_secret(path) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :regular}} ->
        case File.read(path) do
          {:ok, raw} ->
            trimmed = String.trim(raw)
            if byte_size(trimmed) >= 64, do: {:ok, trimmed}, else: :error

          {:error, _} ->
            :error
        end

      _ ->
        :error
    end
  end

  defp ephemeral_loopback_port do
    {:ok, socket} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    port
  end

  defp home_dir(opts, get_env) do
    Keyword.get(opts, :home) ||
      non_blank(safe_get_env(get_env, "HOME")) ||
      System.user_home!()
  end

  defp safe_get_env(get_env, key) do
    try do
      get_env.(key)
    rescue
      FunctionClauseError -> nil
    end
  end

  defp non_blank(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp non_blank(_), do: nil
end
