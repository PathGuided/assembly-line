defmodule FactoryHarnessUi.CredentialsTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Credentials

  setup do
    tmp = Path.join(System.tmp_dir!(), "fhui_creds_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf(tmp) end)

    creds_file = Path.join([tmp, ".config", "factory-harness-ui", "credentials.json"])
    pi_auth = Path.join([tmp, ".pi", "agent", "auth.json"])
    pi_models = Path.join([tmp, ".pi", "agent", "models.json"])
    File.mkdir_p!(Path.dirname(pi_auth))

    {:ok,
     tmp: tmp,
     creds_file: creds_file,
     pi_auth: pi_auth,
     pi_models: pi_models,
     base_opts: [
       credential_store: {:local_file, creds_file},
       pi_auth_path: pi_auth,
       pi_models_path: pi_models,
       get_env: fn _ -> nil end
     ]}
  end

  test "enforces precedence: app store > Pi auth.json > Pi models.json > env var", %{
    creds_file: creds_file,
    pi_auth: pi_auth,
    pi_models: pi_models,
    base_opts: base_opts
  } do
    env_opts =
      Keyword.put(base_opts, :get_env, fn
        "OPENROUTER_API_KEY" -> "sk-or-env-1111"
        _ -> nil
      end)

    # 1. Passive env var only
    assert {:ok, "sk-or-env-1111", :env} = Credentials.get_key(:openrouter, env_opts)

    # 2. Pi models.json overrides env var (supports both literal keys and env references)
    File.write!(
      pi_models,
      Jason.encode!(%{
        "providers" => %{
          "openrouter-meta" => %{"apiKey" => "sk-or-models-2222"}
        }
      })
    )

    assert {:ok, "sk-or-models-2222", :pi_models_json} =
             Credentials.get_key(:openrouter, env_opts)

    # 3. Pi auth.json overrides Pi models.json
    File.write!(
      pi_auth,
      Jason.encode!(%{
        "openrouter" => %{"type" => "api_key", "key" => "sk-or-auth-3333"}
      })
    )

    assert {:ok, "sk-or-auth-3333", :pi_auth_json} = Credentials.get_key(:openrouter, env_opts)

    # 4. App-managed secure store overrides Pi settings and env
    assert {:ok, :local_file} = Credentials.put_key(:openrouter, "sk-or-app-94f2", env_opts)
    assert {:ok, "sk-or-app-94f2", :local_file} = Credentials.get_key(:openrouter, env_opts)

    # Check atomic file permissions: dir 0700, file 0600
    {:ok, %File.Stat{mode: dir_mode}} = File.stat(Path.dirname(creds_file))
    {:ok, %File.Stat{mode: file_mode}} = File.stat(creds_file)
    assert Bitwise.band(dir_mode, 0o777) == 0o700
    assert Bitwise.band(file_mode, 0o777) == 0o600

    # Status exposes only masked suffix, never full key
    st = Credentials.status(:openrouter, env_opts)
    assert st.connected == true
    assert st.source == :local_file
    assert st.source_label == "Local credentials file"
    assert st.masked == "…94f2"
    assert st.stored_in_app == true
    refute inspect(st) =~ "sk-or-app-94f2"

    # Deleting from app store leaves Pi settings intact and falls back cleanly
    assert :ok = Credentials.delete_key(:openrouter, env_opts)
    assert {:ok, "sk-or-auth-3333", :pi_auth_json} = Credentials.get_key(:openrouter, env_opts)

    st_after = Credentials.status(:openrouter, env_opts)
    assert st_after.connected == true
    assert st_after.source == :pi_auth_json
    assert st_after.stored_in_app == false
    assert st_after.masked == "…3333"
  end

  test "resolves env-var references inside Pi models.json", %{
    pi_models: pi_models,
    base_opts: base_opts
  } do
    File.write!(
      pi_models,
      Jason.encode!(%{
        "providers" => %{
          "deepseek" => %{"apiKey" => "CUSTOM_DEEPSEEK_TOKEN"}
        }
      })
    )

    opts =
      Keyword.put(base_opts, :get_env, fn
        "CUSTOM_DEEPSEEK_TOKEN" -> "ds-secret-8899"
        _ -> nil
      end)

    assert {:ok, "ds-secret-8899", :pi_models_json} = Credentials.get_key(:deepseek, opts)
  end

  test "all_statuses returns openrouter, deepseek, and subq without leaking raw keys", %{
    base_opts: base_opts
  } do
    assert {:ok, :local_file} = Credentials.put_key(:deepseek, "sk-ds-abcd1234", base_opts)

    statuses = Credentials.all_statuses(base_opts)
    assert Enum.map(statuses, & &1.provider) == [:openrouter, :opencode_go, :deepseek, :subq]

    ds = Enum.find(statuses, &(&1.provider == :deepseek))
    assert ds.connected == true
    assert ds.masked == "…1234"
    assert ds.stored_in_app == true

    subq = Enum.find(statuses, &(&1.provider == :subq))
    assert subq.connected == false
    assert subq.masked == nil
    assert subq.source == nil
    assert subq.source_label == "Not connected"

    refute inspect(statuses) =~ "sk-ds-abcd1234"
  end

  # mix test test/factory_harness_ui/credentials_test.exs --only malformed_store
  @tag :malformed_store
  test "preserves malformed credential files on save and delete", %{
    creds_file: path,
    base_opts: opts
  } do
    original = ~s({"deepseek":"retained-key",)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, original)

    assert {:error, :invalid_credentials_file} = Credentials.put_key(:subq, "new-key", opts)
    assert {:error, :invalid_credentials_file} = Credentials.delete_key(:deepseek, opts)
    assert File.read!(path) == original
  end

  # mix test test/factory_harness_ui/credentials_test.exs --only secret_redaction
  @tag :secret_redaction
  test "hides short keys in status and event logs", %{base_opts: opts} do
    assert {:ok, :local_file} = Credentials.put_key(:subq, "abcd", opts)
    refute Credentials.status(:subq, opts).masked =~ "abcd"

    event = %{"credential" => %{"provider" => "subq", "secret" => "abcd"}}
    refute inspect(Phoenix.Logger.filter_values(event)) =~ "abcd"
  end

  test "rejects empty or newline-containing secrets", %{base_opts: base_opts} do
    assert {:error, :empty_secret} = Credentials.put_key(:openrouter, "   ", base_opts)
    assert {:error, :invalid_secret} = Credentials.put_key(:openrouter, "abc\ndef", base_opts)
  end

  test "macOS keychain backend builds security -i stdin command and never puts secret in args", %{tmp: tmp} do
    parent = self()

    stdin_runner = fn bin, args, stdin ->
      send(parent, {:stdin_cmd, bin, args, stdin})
      {"", 0}
    end

    cmd_runner = fn bin, args, _opts ->
      send(parent, {:cmd, bin, args})

      case args do
        ["find-generic-password" | _] -> {"sk-or-keychain-7777\n", 0}
        ["delete-generic-password" | _] -> {"", 0}
      end
    end

    opts = [
      credential_store: :keychain,
      credentials_dir: tmp,
      security_bin: "/usr/bin/security",
      stdin_cmd_runner: stdin_runner,
      cmd_runner: cmd_runner,
      pi_auth_path: "/nonexistent/auth.json",
      pi_models_path: "/nonexistent/models.json",
      get_env: fn _ -> nil end
    ]

    secret = ~s(sk-or-test-"quoted"-7777)
    assert {:ok, :keychain} = Credentials.put_key(:openrouter, secret, opts)

    assert_receive {:stdin_cmd, "/usr/bin/security", ["-i"], stdin_payload}

    assert stdin_payload ==
             ~s(add-generic-password -U -s "com.pathguided.assembly-line" -a "openrouter_api_key" -w "sk-or-test-\\"quoted\\"-7777"\n)

    assert {:ok, "sk-or-keychain-7777", :keychain} = Credentials.get_key(:openrouter, opts)

    assert_receive {:cmd, "/usr/bin/security",
                    [
                      "find-generic-password",
                      "-s",
                      "com.pathguided.assembly-line",
                      "-a",
                      "openrouter_api_key",
                      "-w"
                    ]}

    assert :ok = Credentials.delete_key(:openrouter, opts)

    assert_receive {:cmd, "/usr/bin/security",
                    [
                      "delete-generic-password",
                      "-s",
                      "com.pathguided.assembly-line",
                      "-a",
                      "openrouter_api_key"
                    ]}
  end

  test "removing a replacement leaves the legacy file intact without reviving it", %{tmp: tmp, creds_file: old} do
    opts = [home: tmp, credential_store: :local_file, get_env: fn _ -> nil end]
    assert {:ok, _} = Credentials.put_key(:openrouter, "archived-key", credentials_file: old, credential_store: :local_file)
    assert {:ok, "archived-key", _} = Credentials.get_stored_key(:openrouter, opts)
    assert {:ok, _} = Credentials.put_key(:openrouter, "replacement-key", opts)
    assert :ok = Credentials.delete_key(:openrouter, opts)
    assert :error = Credentials.get_stored_key(:openrouter, opts)
    assert {:ok, "archived-key", _} = Credentials.get_stored_key(:openrouter, credential_store: {:local_file, old})
  end

  # mix test test/factory_harness_ui/credentials_test.exs --only archived_store
  @tag :archived_store
  test "disconnect disables fallback without deleting the archived entry", %{tmp: tmp} do
    for backend <- [:keychain, :secret_service] do
      legacy = "com.pathguided.factory-harness-ui"
      {:ok, entries} = Agent.start_link(fn -> %{legacy => "archived-key"} end)

      runner = fn _, [verb, _, service, _, "openrouter_api_key" | _], _ ->
        case verb do
          read when read in ["lookup", "find-generic-password"] ->
            Agent.get(entries, &Map.fetch(&1, service))
            |> case do
              {:ok, key} -> {key, 0}
              :error -> {"", 1}
            end

          delete when delete in ["clear", "delete-generic-password"] ->
            case Agent.get_and_update(entries, &Map.pop(&1, service)) do
              nil when backend == :keychain -> {"", 44}
              nil -> {"", 1}
              _ -> {"", 0}
            end
        end
      end

      opts = [credential_store: backend, credentials_dir: Path.join(tmp, Atom.to_string(backend)), cmd_runner: runner, secret_tool_bin: "secret-tool"]
      assert {:ok, "archived-key", ^backend} = Credentials.get_stored_key(:openrouter, opts)
      assert :ok = Credentials.delete_key(:openrouter, opts)
      assert :error = Credentials.get_stored_key(:openrouter, opts)
      assert Agent.get(entries, &Map.get(&1, legacy)) == "archived-key"
      Agent.stop(entries)
    end
  end

  test "auto-detects storage backend per OS" do
    assert Credentials.storage_backend(
             credential_store: :auto,
             os_type: {:unix, :darwin},
             file_exists?: fn "/usr/bin/security" -> true end
           ) == :keychain

    assert Credentials.storage_backend(
             credential_store: :auto,
             os_type: {:unix, :linux},
             find_executable: fn "secret-tool" -> "/usr/bin/secret-tool" end
           ) == :secret_service

    assert Credentials.storage_backend(
             credential_store: :auto,
             os_type: {:unix, :linux},
             find_executable: fn "secret-tool" -> nil end
           ) == :local_file
  end
end
