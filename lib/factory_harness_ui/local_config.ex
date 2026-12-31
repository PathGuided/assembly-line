defmodule FactoryHarnessUi.LocalConfig do
  @moduledoc """
  Non-secret machine-local configuration for PathGuided Assembly Line.

  Lives at `~/.config/assembly-line/config.json` (respecting `XDG_CONFIG_HOME`
  when set to an absolute path) with sensible defaults so users never have to
  manage custom environment variables for routine local setup.

  Security invariants:
  - Strictly Tier 5 (non-secret local preferences only). Refuses to write keys
    whose names look like secrets (`*_key`, `*_token`, `*_secret`, `*_password`).
  - Directory mode `0700`, file mode `0600`, physical non-symlink paths.
  - Malformed or missing files fall back cleanly to defaults without crashing boot.
  """

  alias FactoryHarnessUi.RuntimeConfig

  @allowed_keys ~w(credentials_dir default_sandbox_mode harness_bin)
  @secret_key_pattern ~r/(secret|token|password|api_key|private_key|credential_value)/i

  @spec config_dir(keyword()) :: String.t()
  def config_dir(opts \\ []) do
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)

    cond do
      dir = non_blank(Keyword.get(opts, :config_dir)) ->
        Path.expand(dir)

      xdg = non_blank(safe_get_env(get_env, "XDG_CONFIG_HOME")) ->
        if Path.type(xdg) == :absolute do
          Path.join(xdg, "assembly-line")
        else
          Path.join(resolve_home(opts, get_env), ".config/assembly-line")
        end

      true ->
        Path.join(resolve_home(opts, get_env), ".config/assembly-line")
    end
  end

  @spec config_path(keyword()) :: String.t()
  def config_path(opts \\ []) do
    case non_blank(Keyword.get(opts, :config_file)) do
      path when is_binary(path) -> Path.expand(path)
      nil -> Path.join(config_dir(opts), "config.json")
    end
  end

  @doc "Reads the local config map, returning `%{}` if absent or invalid."
  @spec read(keyword()) :: map()
  def read(opts \\ []) do
    path = config_path(opts)

    case File.lstat(path) do
      {:ok, %File.Stat{type: :regular}} ->
        with {:ok, raw} <- File.read(path),
             {:ok, decoded} when is_map(decoded) <- Jason.decode(raw) do
          Map.take(decoded, @allowed_keys)
        else
          _ -> %{}
        end

      _ ->
        %{}
    end
  end

  @doc "Returns one setting (`:credentials_dir`, `:default_sandbox_mode`, `:harness_bin`) or `default`."
  @spec get(atom() | String.t(), keyword(), term()) :: term()
  def get(key, opts \\ [], default \\ nil) do
    str_key = to_string(key)

    case Map.get(read(opts), str_key) do
      val when is_binary(val) ->
        non_blank(val) || default

      nil ->
        default

      val ->
        val
    end
  end

  @doc "Updates one or more allowed non-secret keys in `~/.config/assembly-line/config.json`."
  @spec put(map(), keyword()) :: {:ok, map()} | {:error, term()}
  def put(updates, opts \\ []) when is_map(updates) do
    normalized_updates =
      Map.new(updates, fn {k, v} -> {to_string(k), v} end)

    cond do
      Enum.any?(Map.keys(normalized_updates), &Regex.match?(@secret_key_pattern, &1)) ->
        {:error, :secrets_forbidden_in_config}

      not Enum.all?(Map.keys(normalized_updates), &(&1 in @allowed_keys)) ->
        {:error, :unknown_config_key}

      true ->
        path = config_path(opts)
        existing = read(opts)

        merged =
          Enum.reduce(normalized_updates, existing, fn
            {k, nil}, acc -> Map.delete(acc, k)
            {k, ""}, acc -> Map.delete(acc, k)
            {k, v}, acc when is_binary(v) -> Map.put(acc, k, String.trim(v))
            {k, v}, acc -> Map.put(acc, k, v)
          end)

        RuntimeConfig.atomic_write_private!(path, Jason.encode!(merged, pretty: true) <> "\n")
        {:ok, merged}
    end
  rescue
    error in [File.Error, File.RenameError] -> {:error, {:config_write_failed, error.reason}}
  end

  defp resolve_home(opts, get_env) do
    Keyword.get(opts, :home) ||
      non_blank(safe_get_env(get_env, "HOME")) ||
      System.user_home!()
  end

  defp safe_get_env(get_env, key) do
    try do
      non_blank(get_env.(key))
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
