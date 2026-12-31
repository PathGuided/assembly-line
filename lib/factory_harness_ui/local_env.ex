defmodule FactoryHarnessUi.LocalEnv do
  @moduledoc """
  Detects local developer environment capabilities without blocking or crashing:
  - GitHub CLI authentication (`gh api user --jq .login` with `gh auth status` fallback)
  - Local planning CLIs (`claude`, `codex`, `agy`)
  - `factory-harness` binary path (`FACTORY_HARNESS_BIN`, `PATH`, local release checkout, or bundled `priv/bin`)
  - Inference provider credentials delegated to `FactoryHarnessUi.Credentials`
  """

  alias FactoryHarnessUi.{Credentials, LocalConfig}

  @default_timeout_ms 2_000

  @cli_specs [
    {:claude, "Claude Code", "claude"},
    {:codex, "Codex", "codex"},
    {:agy, "Antigravity", "agy"}
  ]

  @type github_status :: %{
          authenticated: boolean(),
          login: String.t() | nil,
          source: :gh | nil
        }

  @type cli_status :: %{
          name: String.t(),
          command: String.t(),
          installed: boolean(),
          path: String.t() | nil
        }

  @type openrouter_status :: %{
          present: boolean(),
          source: Credentials.source() | nil
        }

  @spec snapshot(keyword()) :: %{
          github: github_status(),
          clis: %{claude: cli_status(), codex: cli_status(), agy: cli_status()},
          factory_harness_bin: String.t() | nil,
          openrouter: openrouter_status(),
          credentials: [Credentials.status_map()]
        }
  def snapshot(opts \\ []) do
    %{
      github: github_user(opts),
      clis: planning_clis(opts),
      factory_harness_bin: factory_harness_bin(opts),
      openrouter: openrouter_key_status(opts),
      credentials: Credentials.all_statuses(opts)
    }
  end

  @doc """
  Detects the locally authenticated GitHub user via `gh`.
  Returns `%{authenticated: false, login: nil, source: nil}` gracefully on timeout,
  missing `gh`, or when probing is disabled in tests.
  """
  @spec github_user(keyword()) :: github_status()
  def github_user(opts \\ []) do
    probe? =
      Keyword.get(
        opts,
        :probe_github,
        Application.get_env(:factory_harness_ui, :local_env_probe_github, true)
      )

    if not probe? do
      %{authenticated: false, login: nil, source: nil}
    else
      find_exec = Keyword.get(opts, :find_executable, &System.find_executable/1)
      timeout_ms = Keyword.get(opts, :timeout_ms, @default_timeout_ms)
      cmd_runner = Keyword.get(opts, :cmd_runner, &default_cmd_runner/3)

      case find_exec.("gh") do
        nil ->
          %{authenticated: false, login: nil, source: nil}

        gh_path ->
          case run_with_timeout(
                 fn ->
                   cmd_runner.(gh_path, ["api", "user", "--jq", ".login"], stderr_to_stdout: true)
                 end,
                 timeout_ms
               ) do
            {:ok, {output, 0}} ->
              case clean_login(output) do
                nil -> fallback_gh_auth_status(gh_path, cmd_runner, timeout_ms)
                login -> %{authenticated: true, login: login, source: :gh}
              end

            _ ->
              fallback_gh_auth_status(gh_path, cmd_runner, timeout_ms)
          end
      end
    end
  end

  @doc """
  Detects installed local planning CLIs (`claude`, `codex`, `agy`).
  """
  @spec planning_clis(keyword()) :: %{
          claude: cli_status(),
          codex: cli_status(),
          agy: cli_status()
        }
  def planning_clis(opts \\ []) do
    Map.new(@cli_specs, fn {key, name, command} ->
      path = find_planner_executable(command, opts)
      {key, %{name: name, command: command, installed: is_binary(path), path: path}}
    end)
  end

  @doc false
  def find_planner_executable(cli, opts \\ []) when is_binary(cli) do
    find_exec = Keyword.get(opts, :find_executable, &System.find_executable/1)

    case find_exec.(cli) do
      path when is_binary(path) and path != "" ->
        path

      _ ->
        home =
          case Keyword.get(opts, :home) || System.get_env("HOME") do
            value when value in [nil, ""] -> System.user_home()
            value -> value
          end

        candidates =
          [
            home && Path.join([home, ".local", "bin", cli]),
            "/opt/homebrew/bin/#{cli}",
            "/usr/local/bin/#{cli}"
          ]
          |> Enum.reject(&is_nil/1)

        Enum.find(candidates, Keyword.get(opts, :executable_file?, &executable_file?/1))
    end
  end

  @spec available_planners(keyword()) :: [String.t()]
  def available_planners(opts \\ []) do
    opts
    |> planning_clis()
    |> Map.values()
    |> Enum.filter(& &1.installed)
    |> Enum.map(& &1.command)
  end

  @doc """
  Locates the `factory-harness` binary in priority order:
  1. `:factory_harness_bin` option or application config
  2. `FACTORY_HARNESS_BIN` environment variable
  3. `factory-harness` on `PATH`
  4. Newest local build between `~/Documents/factory-harness/target/release/factory-harness`
     and `~/Documents/factory-harness/target/debug/factory-harness` (by `mtime`, release wins ties)
  5. Bundled `priv/bin/factory-harness`
  """
  @spec factory_harness_bin(keyword()) :: String.t() | nil
  def factory_harness_bin(opts \\ []) do
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)
    find_exec = Keyword.get(opts, :find_executable, &System.find_executable/1)
    executable? = Keyword.get(opts, :executable_file?, &executable_file?/1)
    mtime_fun = Keyword.get(opts, :file_mtime, &file_mtime/1)

    bundled =
      try do
        Application.app_dir(:factory_harness_ui, "priv/bin/factory-harness")
      rescue
        _ -> nil
      end

    local_checkout_fallback = resolve_newest_local_harness(opts, executable?, mtime_fun)

    candidates = [
      Keyword.get(opts, :factory_harness_bin),
      Application.get_env(:factory_harness_ui, :factory_harness_bin),
      LocalConfig.get(:harness_bin, opts),
      get_env.("FACTORY_HARNESS_BIN"),
      find_exec.("factory-harness"),
      local_checkout_fallback,
      bundled
    ]

    Enum.find_value(candidates, fn
      path when is_binary(path) and path != "" ->
        expanded = Path.expand(path)
        if executable?.(expanded), do: expanded, else: nil

      _ ->
        nil
    end)
  end

  defp resolve_newest_local_harness(opts, executable?, mtime_fun) do
    cond do
      Keyword.has_key?(opts, :fallback_harness_bin) ->
        Keyword.get(opts, :fallback_harness_bin)

      is_list(Keyword.get(opts, :fallback_harness_bins)) ->
        pick_newest_executable(Keyword.get(opts, :fallback_harness_bins), executable?, mtime_fun)

      true ->
        home =
          case Keyword.get(opts, :home) || System.get_env("HOME") do
            value when value in [nil, ""] -> System.user_home()
            value -> value
          end

        candidates =
          if is_binary(home) do
            [
              Path.join(home, "Documents/factory-harness/target/release/factory-harness"),
              Path.join(home, "Documents/factory-harness/target/debug/factory-harness")
            ]
          else
            []
          end

        pick_newest_executable(candidates, executable?, mtime_fun)
    end
  end

  defp pick_newest_executable(paths, executable?, mtime_fun) do
    paths
    |> Enum.with_index()
    |> Enum.reduce([], fn {path, idx}, acc ->
      case path do
        p when is_binary(p) and p != "" ->
          expanded = Path.expand(p)

          if executable?.(expanded) do
            [{expanded, mtime_fun.(expanded) || 0, idx} | acc]
          else
            acc
          end

        _ ->
          acc
      end
    end)
    |> Enum.sort_by(fn {_path, mtime, idx} -> {-mtime, idx} end)
    |> case do
      [{newest, _, _} | _] -> newest
      [] -> nil
    end
  end

  defp file_mtime(path) do
    case File.stat(path, time: :posix) do
      {:ok, %File.Stat{mtime: mtime}} -> mtime
      _ -> 0
    end
  end

  @doc """
  Locates the local `@pathguided/verification-planning` CLI with zero required
  environment variables:

  1. Explicit `:verification_plan_cli` opt or `VERIFICATION_PLAN_CLI` env var.
  2. `verification-plan` on `PATH` (or `~/.local/bin/verification-plan`).
  3. Sibling local checkout `../verification-planning/src/cli.mjs` or
     `~/Documents/verification-planning/src/cli.mjs` (invoked via `node`).

  Returns `{:ok, %{exec: String.t(), prefix_args: [String.t()], version_or_path: String.t()}}`
  or `{:error, :not_found}`.
  """
  @spec verification_plan_cli(keyword()) ::
          {:ok, %{exec: String.t(), prefix_args: [String.t()], version_or_path: String.t()}}
          | {:error, :not_found}
  def verification_plan_cli(opts \\ []) do
    find_exec = Keyword.get(opts, :find_executable, &System.find_executable/1)
    get_env = Keyword.get(opts, :get_env, &System.get_env/1)
    cwd = Keyword.get(opts, :cwd, File.cwd!())

    home =
      Keyword.get(opts, :home) ||
        get_env.("HOME") ||
        System.user_home() ||
        ""

    explicit =
      Keyword.get(opts, :verification_plan_cli) ||
        get_env.("VERIFICATION_PLAN_CLI")

    cond do
      is_binary(explicit) and String.trim(explicit) != "" ->
        resolve_cli_candidate(String.trim(explicit), find_exec, home)

      path = find_verification_plan_bin(find_exec, home) ->
        {:ok, %{exec: path, prefix_args: [], version_or_path: path}}

      cli_mjs = find_local_verification_cli_mjs(cwd, home) ->
        case find_node_executable(find_exec, home) do
          node when is_binary(node) ->
            {:ok, %{exec: node, prefix_args: [cli_mjs], version_or_path: cli_mjs}}

          nil ->
            {:error, :not_found}
        end

      true ->
        {:error, :not_found}
    end
  end

  defp resolve_cli_candidate(candidate, find_exec, home) do
    expanded = Path.expand(candidate)

    cond do
      String.ends_with?(String.downcase(expanded), [".mjs", ".js"]) and File.regular?(expanded) ->
        case find_node_executable(find_exec, home) do
          node when is_binary(node) ->
            {:ok, %{exec: node, prefix_args: [expanded], version_or_path: expanded}}

          nil ->
            {:error, :not_found}
        end

      executable_file?(expanded) ->
        {:ok, %{exec: expanded, prefix_args: [], version_or_path: expanded}}

      true ->
        {:error, :not_found}
    end
  end

  defp find_verification_plan_bin(find_exec, home) do
    case find_exec.("verification-plan") do
      path when is_binary(path) and path != "" ->
        path

      _ ->
        candidates =
          [
            if(home != "", do: Path.join(home, ".local/bin/verification-plan")),
            "/opt/homebrew/bin/verification-plan",
            "/usr/local/bin/verification-plan"
          ]
          |> Enum.reject(&is_nil/1)

        Enum.find(candidates, &executable_file?/1)
    end
  end

  defp find_local_verification_cli_mjs(cwd, home) do
    candidates =
      [
        Path.expand("../verification-planning/src/cli.mjs", cwd),
        if(home != "", do: Path.join(home, "Documents/verification-planning/src/cli.mjs"))
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    Enum.find(candidates, &File.regular?/1)
  end

  defp find_node_executable(find_exec, home) do
    case find_exec.("node") do
      path when is_binary(path) and path != "" ->
        path

      _ ->
        candidates =
          [
            "/opt/homebrew/bin/node",
            "/usr/local/bin/node",
            if(home != "", do: Path.join(home, ".local/bin/node"))
          ]
          |> Enum.reject(&is_nil/1)

        Enum.find(candidates, &executable_file?/1)
    end
  end

  @doc """
  Checks whether an OpenRouter API key is available via `FactoryHarnessUi.Credentials`.
  Does not expose the raw secret value.
  """
  @spec openrouter_key_status(keyword()) :: openrouter_status()
  def openrouter_key_status(opts \\ []) do
    case Credentials.get_key(:openrouter, opts) do
      {:ok, _key, source} -> %{present: true, source: source}
      :error -> %{present: false, source: nil}
    end
  end

  @doc """
  Returns the detected OpenRouter API key string via `FactoryHarnessUi.Credentials`,
  or `nil` if unavailable.
  """
  @spec openrouter_api_key(keyword()) :: String.t() | nil
  def openrouter_api_key(opts \\ []) do
    case Credentials.get_key(:openrouter, opts) do
      {:ok, key, _source} -> key
      :error -> nil
    end
  end

  defp fallback_gh_auth_status(gh_path, cmd_runner, timeout_ms) do
    case run_with_timeout(
           fn -> cmd_runner.(gh_path, ["auth", "status"], stderr_to_stdout: true) end,
           timeout_ms
         ) do
      {:ok, {output, 0}} ->
        case parse_gh_auth_login(output) do
          nil -> %{authenticated: false, login: nil, source: nil}
          login -> %{authenticated: true, login: login, source: :gh}
        end

      _ ->
        %{authenticated: false, login: nil, source: nil}
    end
  end

  defp parse_gh_auth_login(output) when is_binary(output) do
    case Regex.run(~r/account\s+([A-Za-z0-9-]+)\b/, output) do
      [_, login] -> login
      _ -> nil
    end
  end

  defp clean_login(output) when is_binary(output) do
    login = output |> String.trim() |> String.split("\n") |> List.first("") |> String.trim()

    if login != "" and Regex.match?(~r/^[A-Za-z0-9-]+$/, login) do
      login
    else
      nil
    end
  end

  defp default_cmd_runner(bin, args, opts) do
    System.cmd(bin, args, opts)
  rescue
    _ -> {"", 1}
  end

  defp run_with_timeout(fun, timeout_ms) do
    task = Task.async(fun)

    case Task.yield(task, timeout_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> {:ok, result}
      _ -> :timeout
    end
  end

  defp executable_file?(path) do
    case File.stat(path) do
      {:ok, %File.Stat{type: :regular, mode: mode}} ->
        Bitwise.band(mode, 0o111) != 0

      _ ->
        false
    end
  end
end
