defmodule FactoryHarnessUi.Credentials do
  @moduledoc """
  Secure local credential resolution and storage for inference providers
  (`:openrouter`, `:deepseek`, `:subq`, and extensible custom providers).

  ## Security properties
  - API keys are NEVER stored in SQLite.
  - LiveView / UI callers should consume `status/2` or `all_statuses/1`, which
    expose only masked suffixes (e.g. `"…94f2"`), never raw keys.
  - macOS Keychain writes pass commands over stdin (`security -i`) so secrets
    never appear in process argument lists (`ps`).
  - Local file fallback uses directory mode `0700`, file mode `0600`, and
    atomic temp-file + chmod + rename.

  ## Read precedence
  1. App-managed secure store (`:keychain`, `:secret_service`, or `:local_file`)
  2. Common local Pi settings (`~/.pi/agent/auth.json`, then `~/.pi/agent/models.json`)
  3. Passive environment variables (`OPENROUTER_API_KEY`, `DEEPSEEK_API_KEY`, `SUBQ_API_KEY`)
  """

  alias FactoryHarnessUi.{LocalConfig, RuntimeConfig, Secret}

  @service_name "com.pathguided.assembly-line"
  @legacy_service_name "com.pathguided.factory-harness-ui"
  @default_providers [:openrouter, :opencode_go, :deepseek, :subq]

  @provider_meta %{
    openrouter: %{
      id: :openrouter,
      name: "OpenRouter",
      env_var: "OPENROUTER_API_KEY",
      pi_auth_key: "openrouter",
      pi_model_prefix: "openrouter"
    },
    opencode_go: %{
      id: :opencode_go,
      name: "OpenCode Go",
      env_var: "OPENCODE_GO_API_KEY",
      pi_auth_key: "opencode-go",
      pi_model_prefix: "opencode-go"
    },
    deepseek: %{
      id: :deepseek,
      name: "DeepSeek",
      env_var: "DEEPSEEK_API_KEY",
      pi_auth_key: "deepseek",
      pi_model_prefix: "deepseek"
    },
    subq: %{
      id: :subq,
      name: "SubQ",
      env_var: "SUBQ_API_KEY",
      pi_auth_key: "subq",
      pi_model_prefix: "subq"
    }
  }

  @known_external_providers %{
    "anthropic" => %{
      name: "Anthropic",
      env_var: "ANTHROPIC_API_KEY",
      models_url: "https://api.anthropic.com/v1/models",
      api: "anthropic",
      base_url: "https://api.anthropic.com/v1"
    },
    "openai" => %{
      name: "OpenAI",
      env_var: "OPENAI_API_KEY",
      models_url: "https://api.openai.com/v1/models",
      api: "openai-completions",
      base_url: "https://api.openai.com/v1"
    },
    "google" => %{
      name: "Google Gemini",
      env_var: "GEMINI_API_KEY",
      models_url: "https://generativelanguage.googleapis.com/v1beta/models",
      api: "google",
      base_url: "https://generativelanguage.googleapis.com/v1beta"
    },
    "deepseek" => %{
      name: "DeepSeek",
      env_var: "DEEPSEEK_API_KEY",
      models_url: "https://api.deepseek.com/models",
      api: "openai-completions",
      base_url: "https://api.deepseek.com"
    },
    "subq" => %{
      name: "SubQ",
      env_var: "SUBQ_API_KEY",
      models_url: "https://api.subq.ai/v1/models",
      api: "openai-completions",
      base_url: "https://api.subq.ai/v1"
    },
    "fireworks" => %{
      name: "Fireworks",
      env_var: "FIREWORKS_API_KEY",
      models_url: "https://api.fireworks.ai/inference/v1/models",
      api: "openai-completions",
      base_url: "https://api.fireworks.ai/inference/v1"
    },
    "moonshotai" => %{
      name: "Moonshot AI",
      env_var: "MOONSHOT_API_KEY",
      models_url: "https://api.moonshot.ai/v1/models",
      api: "openai-completions",
      base_url: "https://api.moonshot.ai/v1"
    },
    "zai" => %{
      name: "Z.ai",
      env_var: "ZAI_API_KEY",
      models_url: "https://api.z.ai/api/paas/v4/models",
      api: "openai-completions",
      base_url: "https://api.z.ai/api/paas/v4"
    },
    "xai" => %{
      name: "xAI",
      env_var: "XAI_API_KEY",
      models_url: "https://api.x.ai/v1/models",
      api: "openai-completions",
      base_url: "https://api.x.ai/v1"
    },
    "groq" => %{
      name: "Groq",
      env_var: "GROQ_API_KEY",
      models_url: "https://api.groq.com/openai/v1/models",
      api: "openai-completions",
      base_url: "https://api.groq.com/openai/v1"
    },
    "isoquant" => %{
      name: "Isoquant",
      env_var: "ISOQUANT_API_KEY",
      models_url: "https://api.isoquant.ai/v1/models",
      api: "openai-completions",
      base_url: "https://api.isoquant.ai/v1"
    },
    "xiaomi" => %{
      name: "Xiaomi MiMo",
      env_var: "XIAOMI_API_KEY",
      models_url: nil,
      api: "openai-completions",
      base_url: "https://api.xiaomimimo.com/v1"
    },
    "minimax" => %{
      name: "MiniMax",
      env_var: "MINIMAX_API_KEY",
      models_url: nil,
      api: "openai-completions",
      base_url: "https://api.minimax.io/v1"
    }
  }

  @type provider :: atom() | String.t()
  @type source ::
          :keychain
          | :secret_service
          | :local_file
          | :pi_auth_json
          | :pi_models_json
          | :env

  @type status_map :: %{
          provider: atom(),
          name: String.t(),
          connected: boolean(),
          source: source() | nil,
          source_label: String.t(),
          masked: String.t() | nil,
          stored_in_app: boolean()
        }

  @spec providers() :: [atom()]
  def providers, do: @default_providers

  @spec provider_info(provider()) :: %{
          id: atom() | String.t(),
          name: String.t(),
          env_var: String.t(),
          pi_auth_key: String.t(),
          pi_model_prefix: String.t(),
          account_name: String.t()
        }
  def provider_info(provider) do
    id = normalize_provider_key!(provider)
    id_str = provider_id_string(id)

    base =
      case id do
        atom when is_atom(atom) -> Map.get(@provider_meta, atom)
        _ -> nil
      end ||
        case Map.get(@known_external_providers, id_str) do
          %{name: name, env_var: env_var} ->
            %{
              id: id,
              name: name,
              env_var: env_var,
              pi_auth_key: id_str,
              pi_model_prefix: id_str
            }

          nil ->
            %{
              id: id,
              name: humanize_provider_name(id_str),
              env_var:
                "#{id_str |> String.replace("-", "_") |> String.upcase()}_API_KEY",
              pi_auth_key: id_str,
              pi_model_prefix: id_str
            }
        end

    Map.put(base, :account_name, "#{String.replace(id_str, "-", "_")}_api_key")
  end

  @doc """
  Returns metadata for all known built-in external provider definitions.
  """
  @spec known_external_providers() :: map()
  def known_external_providers, do: @known_external_providers

  @doc """
  Discovers all providers registered on this machine across:
  1. App-managed credential store (OpenRouter, OpenCode Go, DeepSeek, SubQ, and any saved custom providers)
  2. Local Pi settings (`~/.pi/agent/auth.json` and `~/.pi/agent/models.json`)
  3. Passive environment variables for known providers

  Never exposes raw API keys or tokens — returns only provider metadata,
  connection status, `base_url`, `api`, custom `headers`, and static `models`
  declared in `models.json`.
  """
  @spec discover_registered_providers(keyword()) :: [map()]
  def discover_registered_providers(opts \\ []) do
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)
    auth_map = read_pi_auth_map(opts, get_env)
    models_providers = read_pi_models_providers(opts)

    known_ids =
      Enum.map(@default_providers, &provider_id_string/1) ++
        Map.keys(@known_external_providers)

    auth_ids = Map.keys(auth_map)
    models_ids = Map.keys(models_providers)

    all_ids =
      (known_ids ++ auth_ids ++ models_ids)
      |> Enum.map(&canonical_discovered_id/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    all_ids
    |> Enum.map(fn id ->
      build_discovered_provider(id, auth_map, models_providers, opts)
    end)
    |> Enum.filter(fn entry ->
      entry.connected or entry.static_models != [] or entry.builtin?
    end)
  end

  @doc """
  Returns routing configuration (`base_url`, `api`, `headers`, `name`, `models`)
  for a registered provider from `~/.pi/agent/models.json` or known defaults.
  Never exposes API keys.
  """
  @spec provider_route_config(provider(), keyword()) :: {:ok, map()} | :error
  def provider_route_config(provider, opts \\ []) do
    id_str =
      case provider do
        :opencode_go -> "opencode-go"
        atom when is_atom(atom) -> Atom.to_string(atom)
        bin when is_binary(bin) -> bin |> String.trim() |> String.downcase()
        _ -> ""
      end

    cond do
      id_str == "" ->
        :error

      true ->
        pi_providers = read_pi_models_providers(opts)
        pi_cfg = Map.get(pi_providers, id_str) || Map.get(pi_providers, String.replace(id_str, "_", "-"))
        known = Map.get(@known_external_providers, id_str)

        base_url = non_blank(pi_cfg && pi_cfg["baseUrl"]) || (known && known.base_url)
        api = non_blank(pi_cfg && pi_cfg["api"]) || (known && known.api)
        name = non_blank(pi_cfg && pi_cfg["name"]) || (known && known.name) || humanize_provider_name(id_str)
        headers = sanitize_provider_headers(pi_cfg && pi_cfg["headers"])
        models = if is_map(pi_cfg) and is_list(pi_cfg["models"]), do: pi_cfg["models"], else: []

        if is_binary(base_url) or known != nil or is_map(pi_cfg) do
          {:ok,
           %{
             id: id_str,
             name: name,
             base_url: base_url,
             api: api,
             headers: headers,
             models: models,
             models_url: known && known.models_url
           }}
        else
          :error
        end
    end
  end

  defp canonical_discovered_id(raw) when is_binary(raw) do
    id = raw |> String.trim() |> String.downcase()

    cond do
      id == "" -> nil
      id in ["opencode-go", "opencode_go"] -> "opencode_go"
      # Skip OpenRouter single-provider pin wrappers (e.g. openrouter-tencent, openrouter-pareto)
      # because those models already belong to the openrouter catalog.
      String.starts_with?(id, "openrouter-") -> nil
      Regex.match?(~r/^[a-z][a-z0-9_-]*$/, id) -> id
      true -> nil
    end
  end

  defp canonical_discovered_id(_), do: nil

  defp build_discovered_provider(id, auth_map, models_providers, opts) do
    pi_key = if id == "opencode_go", do: "opencode-go", else: id
    pi_cfg = Map.get(models_providers, pi_key) || Map.get(models_providers, id) || %{}
    known = Map.get(@known_external_providers, id)
    auth_entry = Map.get(auth_map, pi_key) || Map.get(auth_map, id)

    builtin? = id in ["openrouter", "opencode_go", "deepseek", "subq"]
    lookup_id = if builtin?, do: String.to_existing_atom(id), else: id
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)

    key_result =
      if builtin? do
        get_key(lookup_id, opts)
      else
        discover_external_provider_key(id, auth_entry, pi_cfg, known, get_env)
      end
    has_api_key? = match?({:ok, _, _}, key_result)
    oauth_connected? = is_map(auth_entry) and auth_entry["type"] == "oauth" and non_blank(auth_entry["access"]) != nil
    connected? = has_api_key? or oauth_connected?

    source =
      case key_result do
        {:ok, _, src} -> src
        :error -> if oauth_connected?, do: :pi_auth_json, else: nil
      end

    base_url = non_blank(pi_cfg["baseUrl"]) || (known && known.base_url)
    api = non_blank(pi_cfg["api"]) || (known && known.api)
    name =
      cond do
        builtin? -> provider_info(lookup_id).name
        is_binary(non_blank(pi_cfg["name"])) -> non_blank(pi_cfg["name"])
        known != nil -> known.name
        true -> humanize_provider_name(id)
      end

    static_models =
      cond do
        is_list(pi_cfg["models"]) and pi_cfg["models"] != [] ->
          pi_cfg["models"]

        is_map(auth_entry) and is_list(auth_entry["availableModelIds"]) ->
          Enum.map(auth_entry["availableModelIds"], &%{"id" => &1, "name" => &1})

        true ->
          []
      end

    %{
      id: id,
      name: name,
      builtin?: builtin?,
      connected: connected?,
      has_api_key?: has_api_key?,
      auth_type: if(has_api_key?, do: :api_key, else: if(oauth_connected?, do: :oauth, else: nil)),
      source: source,
      base_url: base_url,
      api: api,
      models_url: known && known.models_url,
      headers: sanitize_provider_headers(pi_cfg["headers"]),
      static_models: static_models
    }
  end

  defp discover_external_provider_key(id, auth_entry, pi_cfg, known, get_env) do
    auth_secret = extract_auth_key(auth_entry)

    models_secret =
      if is_map(pi_cfg),
        do: resolve_models_api_key(pi_cfg["apiKey"] || pi_cfg["api_key"], get_env),
        else: nil

    known_env_secret =
      if known != nil, do: safe_get_env(get_env, known.env_var), else: nil

    fallback_env_secret =
      safe_get_env(
        get_env,
        "#{id |> String.replace("-", "_") |> String.upcase()}_API_KEY"
      )

    cond do
      is_binary(auth_secret) -> {:ok, auth_secret, :pi_auth_json}
      is_binary(models_secret) -> {:ok, models_secret, :pi_models_json}
      is_binary(known_env_secret) -> {:ok, known_env_secret, :env}
      is_binary(fallback_env_secret) -> {:ok, fallback_env_secret, :env}
      true -> :error
    end
  end

  defp read_pi_auth_map(opts, get_env) do
    auth_path =
      Keyword.get_lazy(opts, :pi_auth_path, fn ->
        Path.join(resolve_home(opts, get_env), ".pi/agent/auth.json")
      end)

    with path when is_binary(path) <- auth_path,
         {:ok, raw} <- File.read(path),
         {:ok, data} when is_map(data) <- Jason.decode(raw) do
      data
    else
      _ -> %{}
    end
  end

  defp read_pi_models_providers(opts) do
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)

    models_path =
      Keyword.get_lazy(opts, :pi_models_path, fn ->
        Path.join(resolve_home(opts, get_env), ".pi/agent/models.json")
      end)

    with path when is_binary(path) <- models_path,
         {:ok, raw} <- File.read(path),
         {:ok, %{"providers" => providers}} when is_map(providers) <- Jason.decode(raw) do
      providers
    else
      _ -> %{}
    end
  end

  defp sanitize_provider_headers(%{} = headers) do
    headers
    |> Enum.reduce([], fn {k, v}, acc ->
      ks = k |> to_string() |> String.trim()
      vs = v |> to_string() |> String.trim()
      lower = String.downcase(ks)

      if ks != "" and vs != "" and lower not in ["authorization", "content-type", "accept"] do
        [{ks, vs} | acc]
      else
        acc
      end
    end)
    |> Enum.reverse()
  end

  defp sanitize_provider_headers(_), do: []

  defp provider_id_string(atom) when is_atom(atom), do: Atom.to_string(atom)
  defp provider_id_string(bin) when is_binary(bin), do: bin

  defp humanize_provider_name(id) when is_binary(id) do
    id
    |> String.split(~r/[-_]+/, trim: true)
    |> Enum.map_join(" ", fn
      "ai" -> "AI"
      "sgp" -> "SGP"
      "api" -> "API"
      "zai" -> "Z.ai"
      "github" -> "GitHub"
      "openai" -> "OpenAI"
      "longcat" -> "LongCat"
      word -> String.capitalize(word)
    end)
  end

  @spec storage_backend(keyword()) :: :keychain | :secret_service | :local_file
  def storage_backend(opts \\ []) do
    case resolve_backend(opts) do
      {:local_file, _path} -> :local_file
      backend -> backend
    end
  end

  @spec storage_description(keyword()) :: String.t()
  def storage_description(opts \\ []) do
    case resolve_backend(opts) do
      :keychain ->
        "macOS Keychain (service #{@service_name})"

      :secret_service ->
        "System keyring via secret-tool (libsecret)"

      {:local_file, path} ->
        "Local credentials file (#{display_path(path)}, 0600)"
    end
  end

  @doc """
  Resolves the secret for `provider` using read precedence:
  1. App-managed secure store
  2. Pi settings (`auth.json`, then `models.json`)
  3. Passive environment variable
  """
  @spec get_key(provider(), keyword()) :: {:ok, String.t(), source()} | :error
  def get_key(provider, opts \\ []) do
    info = provider_info(provider)

    if info.id in @default_providers or match?({:local_file, _}, resolve_backend(opts)) do
      with :error <- read_app_store(info, opts),
           :error <- read_pi_settings(info, opts),
           :error <- read_env(info, opts) do
        :error
      end
    else
      with :error <- read_pi_settings(info, opts),
           :error <- read_env(info, opts),
           :error <- read_app_store(info, opts) do
        :error
      end
    end
  end

  @doc "Reads an app-managed secret without provider or environment fallbacks."
  def get_stored_key(provider, opts \\ []) do
    read_app_store(provider_info(provider), opts)
  end

  @doc """
  Resolves the credential for `provider` wrapped in an opaque `FactoryHarnessUi.Secret`
  so callers can pass it safely without accidental `Inspect` or JSON leaks.
  """
  @spec get_secret(provider(), keyword()) :: {:ok, Secret.t(), source()} | :error
  def get_secret(provider, opts \\ []) do
    with {:ok, raw, source} <- get_key(provider, opts),
         {:ok, secret} <- Secret.new(raw) do
      {:ok, secret, source}
    else
      _ -> :error
    end
  end

  @doc "Reads an app-managed credential wrapped in an opaque `FactoryHarnessUi.Secret`."
  @spec get_stored_secret(provider(), keyword()) :: {:ok, Secret.t(), source()} | :error
  def get_stored_secret(provider, opts \\ []) do
    with {:ok, raw, source} <- get_stored_key(provider, opts),
         {:ok, secret} <- Secret.new(raw) do
      {:ok, secret, source}
    else
      _ -> :error
    end
  end

  @doc """
  Saves `secret` for `provider` in the configured app-managed secure store.
  Never writes to SQLite or Pi config files.
  """
  @spec put_key(provider(), String.t(), keyword()) :: {:ok, source()} | {:error, term()}
  def put_key(provider, secret, opts \\ [])

  def put_key(provider, secret, opts) when is_binary(secret) do
    info = provider_info(provider)
    trimmed = String.trim(secret)

    cond do
      trimmed == "" ->
        {:error, :empty_secret}

      String.contains?(trimmed, ["\n", "\r", <<0>>]) ->
        {:error, :invalid_secret}

      true ->
        case resolve_backend(opts) do
          :keychain ->
            write_keychain(info, trimmed, opts)

          :secret_service ->
            write_secret_service(info, trimmed, opts)

          {:local_file, path} ->
            write_local_file(path, info, trimmed)
        end
    end
  end

  def put_key(_provider, _secret, _opts), do: {:error, :invalid_secret}

  @doc """
  Removes a saved key for `provider` from the app-managed secure store.
  Does not modify Pi settings or environment variables.
  """
  @spec delete_key(provider(), keyword()) :: :ok | {:error, term()}
  def delete_key(provider, opts \\ []) do
    info = provider_info(provider)

    backend = resolve_backend(opts)

    with :ok <- disable_legacy_fallback(backend, info, opts) do
      case backend do
        :keychain -> delete_keychain(info, @service_name, opts)
        :secret_service -> delete_secret_service(info, @service_name, opts)
        {:local_file, path} -> delete_local_file(path, info)
      end
    end
  end

  # A disconnect belongs to this installation. The archived app may still use its own key.
  defp disable_legacy_fallback({:local_file, path}, info, opts) do
    if local_store_paths(path, opts) == [path],
      do: :ok,
      else: disable_legacy_fallback(:default, info, opts)
  end

  defp disable_legacy_fallback(_, info, opts) do
    RuntimeConfig.atomic_write_private!(disconnect_marker(info, opts), "")
  rescue
    _ in [ArgumentError, File.Error] -> {:error, :invalid_credentials_file}
  end

  defp disconnect_marker(info, opts) do
    Path.join(RuntimeConfig.default_credentials_dir(opts), "disconnected-" <> info.account_name)
  end

  defp legacy_read(info, opts, read) do
    if File.exists?(disconnect_marker(info, opts)), do: :error, else: read.()
  end

  @doc """
  Returns connection status, source provenance, and masked suffix (never the raw key).
  """
  @spec status(provider(), keyword()) :: status_map()
  def status(provider, opts \\ []) do
    info = provider_info(provider)
    app_result = read_app_store(info, opts)
    stored_in_app? = match?({:ok, _, _}, app_result)

    effective =
      case app_result do
        {:ok, _, _} = ok ->
          ok

        :error ->
          with :error <- read_pi_settings(info, opts),
               :error <- read_env(info, opts) do
            :error
          end
      end

    case effective do
      {:ok, secret, source} ->
        %{
          provider: info.id,
          name: info.name,
          connected: true,
          source: source,
          source_label: format_source_label(source, info),
          masked: mask_secret(secret),
          stored_in_app: stored_in_app?
        }

      :error ->
        %{
          provider: info.id,
          name: info.name,
          connected: false,
          source: nil,
          source_label: "Not connected",
          masked: nil,
          stored_in_app: false
        }
    end
  end

  @spec all_statuses(keyword()) :: [status_map()]
  def all_statuses(opts \\ []) do
    Enum.map(@default_providers, &status(&1, opts))
  end

  @doc """
  Builds the exact `security -i` stdin command line for macOS Keychain updates.
  Exposed for deterministic unit testing.
  """
  @spec build_keychain_add_command(atom() | String.t(), String.t()) :: String.t()
  def build_keychain_add_command(provider, secret) when is_binary(secret) do
    info = provider_info(provider)
    escaped = escape_security_arg(secret)

    ~s(add-generic-password -U -s "#{@service_name}" -a "#{info.account_name}" -w "#{escaped}"\n)
  end

  @spec mask_secret(String.t()) :: String.t()
  def mask_secret(secret) when is_binary(secret) do
    trimmed = String.trim(secret)

    if String.length(trimmed) > 4 do
      "…" <> String.slice(trimmed, -4, 4)
    else
      "••••"
    end
  end

  # --- Backend resolution ---

  defp resolve_backend(opts) do
    configured =
      Keyword.get(
        opts,
        :credential_store,
        Application.get_env(:factory_harness_ui, :credential_store, :auto)
      )

    case configured do
      :keychain ->
        :keychain

      :secret_service ->
        :secret_service

      :local_file ->
        {:local_file, local_credentials_path(opts)}

      {:local_file, path} when is_binary(path) ->
        {:local_file, Path.expand(path)}

      :auto ->
        auto_detect_backend(opts)
    end
  end

  defp auto_detect_backend(opts) do
    os_type = Keyword.get(opts, :os_type, :os.type())
    find_exec = Keyword.get(opts, :find_executable, &System.find_executable/1)
    file_exists? = Keyword.get(opts, :file_exists?, &File.exists?/1)
    security_bin = Keyword.get(opts, :security_bin, "/usr/bin/security")
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)

    creds_dir_override? =
      is_binary(safe_get_env(get_env, "CREDENTIALS_DIRECTORY")) or
        is_binary(LocalConfig.get(:credentials_dir, opts))

    headless_ssh? =
      is_binary(safe_get_env(get_env, "SSH_CONNECTION")) and
        is_nil(safe_get_env(get_env, "DBUS_SESSION_BUS_ADDRESS"))

    cond do
      os_type == {:unix, :darwin} and not creds_dir_override? and file_exists?.(security_bin) ->
        :keychain

      os_type == {:unix, :linux} and not creds_dir_override? and not headless_ssh? and
        Keyword.get(opts, :headless, false) != true and
          is_binary(find_exec.("secret-tool")) ->
        :secret_service

      true ->
        {:local_file, local_credentials_path(opts)}
    end
  end

  defp local_credentials_path(opts) do
    case Keyword.get(opts, :credentials_file) do
      path when is_binary(path) ->
        Path.expand(path)

      _ ->
        Path.join(RuntimeConfig.default_credentials_dir(opts), "providers.json")
    end
  end

  defp local_store_paths(path, opts) do
    store = Keyword.get(opts, :credential_store, Application.get_env(:factory_harness_ui, :credential_store))

    if Keyword.has_key?(opts, :credentials_file) or match?({:local_file, _}, store) do
      [path]
    else
      Enum.uniq([path | legacy_credentials_paths(opts)])
    end
  end

  defp legacy_credentials_paths(opts) do
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)
    home = resolve_home(opts, get_env)

    [
      Path.join(RuntimeConfig.legacy_credentials_dir(opts), "providers.json"),
      Path.join(home, ".config/factory-harness-ui/credentials.json")
    ]
  end

  # --- App store read/write/delete ---

  defp read_app_store(info, opts) do
    case resolve_backend(opts) do
      :keychain ->
        read_keychain(info, opts)

      :secret_service ->
        read_secret_service(info, opts)

      {:local_file, path} ->
        case read_local_file(path, info) do
          {:ok, _, _} = ok -> ok
          :error ->
            legacy_read(info, opts, fn ->
              Enum.find_value(tl(local_store_paths(path, opts)), :error, fn file ->
                case read_local_file(file, info) do
                  {:ok, _, _} = ok -> ok
                  :error -> nil
                end
              end)
            end)
        end
    end
  end

  defp read_keychain(info, opts) do
    security_bin = Keyword.get(opts, :security_bin, "/usr/bin/security")
    cmd_runner = Keyword.get(opts, :cmd_runner, &default_cmd_runner/3)

    case read_keychain_service(cmd_runner, security_bin, @service_name, info.account_name) do
      {:ok, _, _} = ok ->
        ok

      :error ->
        legacy_read(info, opts, fn -> read_keychain_service(cmd_runner, security_bin, @legacy_service_name, info.account_name) end)
    end
  end

  defp read_keychain_service(cmd_runner, security_bin, service, account) do
    case cmd_runner.(
           security_bin,
           ["find-generic-password", "-s", service, "-a", account, "-w"],
           stderr_to_stdout: true
         ) do
      {output, 0} ->
        case non_blank(output) do
          nil -> :error
          secret -> {:ok, secret, :keychain}
        end

      _ ->
        :error
    end
  end

  defp write_keychain(info, secret, opts) do
    security_bin = Keyword.get(opts, :security_bin, "/usr/bin/security")
    stdin_runner = Keyword.get(opts, :stdin_cmd_runner, &default_stdin_cmd_runner/3)
    stdin_payload = build_keychain_add_command(info.id, secret)

    case stdin_runner.(security_bin, ["-i"], stdin_payload) do
      {_output, 0} -> {:ok, :keychain}
      {output, code} -> {:error, {:keychain_write_failed, code, sanitize_error(output, secret)}}
    end
  end

  defp delete_keychain(info, service, opts) do
    security_bin = Keyword.get(opts, :security_bin, "/usr/bin/security")
    cmd_runner = Keyword.get(opts, :cmd_runner, &default_cmd_runner/3)

    case cmd_runner.(
           security_bin,
           ["delete-generic-password", "-s", service, "-a", info.account_name],
           stderr_to_stdout: true
         ) do
      {_output, 0} -> :ok
      # Exit code 44 is errSecItemNotFound — treat delete as idempotent
      {_output, 44} -> :ok
      {output, code} -> {:error, {:keychain_delete_failed, code, String.trim(output)}}
    end
  end

  defp read_secret_service(info, opts) do
    find_exec = Keyword.get(opts, :find_executable, &System.find_executable/1)
    cmd_runner = Keyword.get(opts, :cmd_runner, &default_cmd_runner/3)

    case Keyword.get(opts, :secret_tool_bin) || find_exec.("secret-tool") do
      bin when is_binary(bin) ->
        case read_secret_service_entry(cmd_runner, bin, @service_name, info.account_name) do
          {:ok, _, _} = ok -> ok
          :error -> legacy_read(info, opts, fn -> read_secret_service_entry(cmd_runner, bin, @legacy_service_name, info.account_name) end)
        end

      _ ->
        :error
    end
  end

  defp read_secret_service_entry(cmd_runner, bin, service, account) do
    case cmd_runner.(
           bin,
           ["lookup", "service", service, "account", account],
           stderr_to_stdout: true
         ) do
      {output, 0} ->
        case non_blank(output) do
          nil -> :error
          secret -> {:ok, secret, :secret_service}
        end

      _ ->
        :error
    end
  end

  defp write_secret_service(info, secret, opts) do
    find_exec = Keyword.get(opts, :find_executable, &System.find_executable/1)
    stdin_runner = Keyword.get(opts, :stdin_cmd_runner, &default_stdin_cmd_runner/3)

    case Keyword.get(opts, :secret_tool_bin) || find_exec.("secret-tool") do
      bin when is_binary(bin) ->
        args = [
          "store",
          "--label=Factory Harness UI (#{info.name})",
          "service",
          @service_name,
          "account",
          info.account_name
        ]

        case stdin_runner.(bin, args, secret) do
          {_output, 0} ->
            {:ok, :secret_service}

          {output, code} ->
            {:error, {:secret_service_write_failed, code, sanitize_error(output, secret)}}
        end

      _ ->
        {:error, :secret_tool_not_found}
    end
  end

  defp delete_secret_service(info, service, opts) do
    find_exec = Keyword.get(opts, :find_executable, &System.find_executable/1)
    cmd_runner = Keyword.get(opts, :cmd_runner, &default_cmd_runner/3)

    case Keyword.get(opts, :secret_tool_bin) || find_exec.("secret-tool") do
      bin when is_binary(bin) ->
        case cmd_runner.(
               bin,
               ["clear", "service", service, "account", info.account_name],
               stderr_to_stdout: true
             ) do
          {_output, 0} -> :ok
          {"", 1} -> :ok  # secret-tool found no matching item
          {output, code} -> {:error, {:secret_service_delete_failed, code, String.trim(output)}}
        end

      _ ->
        :ok
    end
  end

  defp read_local_file(path, info) do
    with {:ok, data} <- load_local_store(path),
         secret when is_binary(secret) <- non_blank(Map.get(data, provider_id_string(info.id))) do
      {:ok, secret, :local_file}
    else
      _ -> :error
    end
  end

  defp write_local_file(path, info, secret) do
    with {:ok, existing} <- load_local_store(path) do
      updated = Map.put(existing, provider_id_string(info.id), secret)
      save_local_store!(path, updated)
      {:ok, :local_file}
    end
  rescue
    error in [File.Error, File.RenameError] -> {:error, {:local_file_write_failed, error.reason}}
  end

  defp delete_local_file(path, info) do
    with {:ok, existing} <- load_local_store(path) do
      key = provider_id_string(info.id)

      if Map.has_key?(existing, key) do
        save_local_store!(path, Map.delete(existing, key))
      end

      :ok
    end
  rescue
    error in [File.Error, File.RenameError] -> {:error, {:local_file_delete_failed, error.reason}}
  end

  defp load_local_store(path) do
    case File.read(path) do
      {:ok, raw} ->
        case Jason.decode(raw) do
          {:ok, data} when is_map(data) -> {:ok, data}
          _ -> {:error, :invalid_credentials_file}
        end

      {:error, :enoent} ->
        {:ok, %{}}

      {:error, reason} ->
        {:error, {:local_file_read_failed, reason}}
    end
  end

  defp save_local_store!(path, data) do
    RuntimeConfig.atomic_write_private!(path, Jason.encode!(data, pretty: true) <> "\n")
  end

  # --- Common local Pi settings (read-only piggyback) ---

  defp read_pi_settings(info, opts) do
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)

    auth_path =
      Keyword.get_lazy(opts, :pi_auth_path, fn ->
        Path.join(resolve_home(opts, get_env), ".pi/agent/auth.json")
      end)

    models_path =
      Keyword.get_lazy(opts, :pi_models_path, fn ->
        Path.join(resolve_home(opts, get_env), ".pi/agent/models.json")
      end)

    with :error <- read_pi_auth_json(auth_path, info),
         :error <- read_pi_models_json(models_path, info, get_env) do
      :error
    end
  end

  defp resolve_home(opts, get_env) do
    Keyword.get(opts, :home) ||
      safe_get_env(get_env, "HOME") ||
      System.user_home!()
  end

  defp safe_get_env(get_env, key) do
    try do
      non_blank(get_env.(key))
    rescue
      FunctionClauseError -> nil
    end
  end

  defp read_pi_auth_json(path, info) when is_binary(path) do
    with {:ok, raw} <- File.read(path),
         {:ok, data} when is_map(data) <- Jason.decode(raw),
         entry <- Map.get(data, info.pi_auth_key),
         secret when is_binary(secret) <- extract_auth_key(entry) do
      {:ok, secret, :pi_auth_json}
    else
      _ -> :error
    end
  end

  defp read_pi_auth_json(_, _), do: :error

  defp extract_auth_key(val) when is_binary(val), do: non_blank(val)

  defp extract_auth_key(%{} = map) do
    non_blank(map["key"] || map["apiKey"] || map["api_key"])
  end

  defp extract_auth_key(_), do: nil

  defp read_pi_models_json(path, info, get_env) when is_binary(path) do
    prefix = info.pi_model_prefix
    dashed = prefix <> "-"

    with {:ok, raw} <- File.read(path),
         {:ok, %{"providers" => providers}} when is_map(providers) <- Jason.decode(raw) do
      entries =
        providers
        |> Enum.filter(fn {k, v} ->
          is_map(v) and (k == prefix or String.starts_with?(k, dashed))
        end)
        |> Enum.sort_by(fn {k, _} -> if(k == prefix, do: 0, else: 1) end)

      Enum.find_value(entries, :error, fn {_name, cfg} ->
        case resolve_models_api_key(cfg["apiKey"] || cfg["api_key"], get_env) do
          nil -> nil
          secret -> {:ok, secret, :pi_models_json}
        end
      end)
    else
      _ -> :error
    end
  end

  defp read_pi_models_json(_, _, _), do: :error

  defp resolve_models_api_key(val, get_env) when is_binary(val) do
    trimmed = String.trim(val)

    cond do
      trimmed == "" ->
        nil

      # Pi models.json can reference an env var by name (e.g. "OPENROUTER_API_KEY")
      Regex.match?(~r/^[A-Z][A-Z0-9_]{2,}$/, trimmed) ->
        non_blank(get_env.(trimmed))

      true ->
        trimmed
    end
  end

  defp resolve_models_api_key(_, _), do: nil

  # --- Passive environment fallback ---

  defp read_env(info, opts) do
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)

    case non_blank(get_env.(info.env_var)) do
      nil -> :error
      secret -> {:ok, secret, :env}
    end
  end

  # --- Command execution helpers ---

  defp default_cmd_runner(bin, args, opts) do
    System.cmd(bin, args, opts)
  rescue
    _ -> {"", 1}
  end

  # Passes stdin via a private 0600 temp file so secrets never appear in `ps` args.
  defp default_stdin_cmd_runner(bin, args, stdin_data) when is_binary(stdin_data) do
    nonce = Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
    tmp_dir = Path.join(System.tmp_dir!(), "fhui-cred-" <> nonce)
    tmp_file = Path.join(tmp_dir, "stdin")

    # Only clean up a directory that this call created exclusively.
    File.mkdir!(tmp_dir)

    try do
      File.chmod!(tmp_dir, 0o700)
      File.write!(tmp_file, "", [:exclusive])
      File.chmod!(tmp_file, 0o600)
      File.write!(tmp_file, stdin_data)

      System.cmd(
        "/bin/sh",
        [
          "-c",
          ~s(input="$1"; bin="$2"; shift 2; exec "$bin" "$@" < "$input"),
          "_",
          tmp_file,
          bin | args
        ],
        stderr_to_stdout: true
      )
    after
      File.rm(tmp_file)
      File.rmdir(tmp_dir)
    end
  rescue
    _ -> {"Could not pass input to credential store", 1}
  end

  # --- Formatting & validation helpers ---

  defp format_source_label(:keychain, _info), do: "Keychain"
  defp format_source_label(:secret_service, _info), do: "System keyring"
  defp format_source_label(:local_file, _info), do: "Local credentials file"
  defp format_source_label(:pi_auth_json, _info), do: "Pi settings (~/.pi/agent/auth.json)"
  defp format_source_label(:pi_models_json, _info), do: "Pi settings (~/.pi/agent/models.json)"
  defp format_source_label(:env, info), do: "Environment (#{info.env_var})"

  defp normalize_provider_key!(provider) when is_atom(provider) do
    if provider == nil do
      raise ArgumentError, "provider cannot be nil"
    else
      provider
    end
  end

  defp normalize_provider_key!(provider) when is_binary(provider) do
    normalized = provider |> String.trim() |> String.downcase()

    cond do
      normalized == "openrouter" -> :openrouter
      normalized in ["opencode_go", "opencode-go"] -> :opencode_go
      normalized == "deepseek" -> :deepseek
      normalized == "subq" -> :subq
      Regex.match?(~r/^[a-z][a-z0-9_-]*$/, normalized) -> normalized
      true -> raise ArgumentError, "invalid provider name: #{inspect(provider)}"
    end
  end

  defp escape_security_arg(value) do
    value
    |> String.replace("\\", "\\\\")
    |> String.replace("\"", "\\\"")
  end

  defp sanitize_error(output, secret) do
    output
    |> String.replace(secret, "[REDACTED]")
    |> String.trim()
  end

  defp display_path(path) do
    home = System.user_home() || ""

    if home != "" and String.starts_with?(path, home) do
      "~" <> String.replace_prefix(path, home, "")
    else
      path
    end
  end

  defp non_blank(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp non_blank(_), do: nil
end
