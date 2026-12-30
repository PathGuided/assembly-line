defmodule FactoryHarnessUi.LocalEnvTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.LocalEnv

  test "github_user returns unauthenticated when probing is disabled" do
    assert LocalEnv.github_user(probe_github: false) == %{
             authenticated: false,
             login: nil,
             source: nil
           }
  end

  test "github_user parses gh api output and falls back to gh auth status" do
    ok_runner = fn
      "/usr/bin/gh", ["api", "user", "--jq", ".login"], _ -> {"alexrivera\n", 0}
    end

    assert LocalEnv.github_user(
             probe_github: true,
             find_executable: fn "gh" -> "/usr/bin/gh" end,
             cmd_runner: ok_runner
           ) == %{authenticated: true, login: "alexrivera", source: :gh}

    fallback_runner = fn
      "/usr/bin/gh", ["api", "user", "--jq", ".login"], _ ->
        {"network error", 1}

      "/usr/bin/gh", ["auth", "status"], _ ->
        {"github.com\n  ✓ Logged in to github.com account ryan-mahoney (keyring)\n", 0}
    end

    assert LocalEnv.github_user(
             probe_github: true,
             find_executable: fn "gh" -> "/usr/bin/gh" end,
             cmd_runner: fallback_runner
           ) == %{authenticated: true, login: "ryan-mahoney", source: :gh}
  end

  test "github_user handles timeouts gracefully" do
    slow_runner = fn _, _, _ ->
      Process.sleep(500)
      {"late", 0}
    end

    assert LocalEnv.github_user(
             probe_github: true,
             timeout_ms: 25,
             find_executable: fn "gh" -> "/usr/bin/gh" end,
             cmd_runner: slow_runner
           ) == %{authenticated: false, login: nil, source: nil}
  end

  test "planning_clis detects installed claude, codex, and agy" do
    clis =
      LocalEnv.planning_clis(
        home: "/test/home",
        executable_file?: fn path -> path == "/test/home/.local/bin/agy" end,
        find_executable: fn
          "claude" -> "/usr/local/bin/claude"
          "codex" -> nil
          "agy" -> nil
        end
      )

    assert clis.claude.installed == true
    assert clis.claude.path == "/usr/local/bin/claude"
    assert clis.codex.installed == false
    assert clis.agy.installed == true
    assert clis.agy.path == "/test/home/.local/bin/agy"
  end

  test "factory_harness_bin respects FACTORY_HARNESS_BIN before PATH and fallback" do
    assert LocalEnv.factory_harness_bin(
             get_env: fn "FACTORY_HARNESS_BIN" -> "/custom/factory-harness" end,
             find_executable: fn "factory-harness" -> "/usr/bin/factory-harness" end,
             executable_file?: fn path -> path == "/custom/factory-harness" end
           ) == "/custom/factory-harness"
  end

  test "factory_harness_bin picks the newer mtime between local target/release and target/debug" do
    release = "/fake/home/Documents/factory-harness/target/release/factory-harness"
    debug = "/fake/home/Documents/factory-harness/target/debug/factory-harness"

    # Debug is newer -> picks debug
    assert LocalEnv.factory_harness_bin(
             home: "/fake/home",
             get_env: fn _ -> nil end,
             find_executable: fn _ -> nil end,
             executable_file?: fn p -> p in [release, debug] end,
             file_mtime: fn
               ^release -> 1_700_000_100
               ^debug -> 1_700_000_500
             end
           ) == debug

    # Release is newer -> picks release
    assert LocalEnv.factory_harness_bin(
             home: "/fake/home",
             get_env: fn _ -> nil end,
             find_executable: fn _ -> nil end,
             executable_file?: fn p -> p in [release, debug] end,
             file_mtime: fn
               ^release -> 1_700_000_900
               ^debug -> 1_700_000_500
             end
           ) == release

    # Equal mtime -> prefers release over debug
    assert LocalEnv.factory_harness_bin(
             home: "/fake/home",
             get_env: fn _ -> nil end,
             find_executable: fn _ -> nil end,
             executable_file?: fn p -> p in [release, debug] end,
             file_mtime: fn _ -> 1_700_000_500 end
           ) == release
  end

  test "openrouter_key_status detects env, pi auth.json, and pi models.json" do
    tmp = Path.join(System.tmp_dir!(), "fhui_local_env_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf(tmp) end)

    auth_file = Path.join(tmp, "auth.json")
    models_file = Path.join(tmp, "models.json")
    creds_file = Path.join(tmp, "credentials.json")

    assert LocalEnv.openrouter_key_status(
             credential_store: {:local_file, creds_file},
             get_env: fn "OPENROUTER_API_KEY" -> "sk-or-test" end,
             pi_auth_path: auth_file,
             pi_models_path: models_file
           ) == %{present: true, source: :env}

    File.write!(
      auth_file,
      Jason.encode!(%{"openrouter" => %{"type" => "api_key", "key" => "sk-or-auth"}})
    )

    assert LocalEnv.openrouter_key_status(
             credential_store: {:local_file, creds_file},
             get_env: fn _ -> nil end,
             pi_auth_path: auth_file,
             pi_models_path: models_file
           ) == %{present: true, source: :pi_auth_json}

    File.rm!(auth_file)

    File.write!(
      models_file,
      Jason.encode!(%{"providers" => %{"openrouter-meta" => %{"apiKey" => "sk-or-models"}}})
    )

    assert LocalEnv.openrouter_key_status(
             credential_store: {:local_file, creds_file},
             get_env: fn _ -> nil end,
             pi_auth_path: auth_file,
             pi_models_path: models_file
           ) == %{present: true, source: :pi_models_json}
  end
end
