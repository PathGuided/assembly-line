defmodule FactoryHarnessUi.RuntimeConfigTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.RuntimeConfig

  setup do
    tmp = Path.join(System.tmp_dir!(), "fhui_rtcfg_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf(tmp) end)
    {:ok, tmp: tmp}
  end

  test "creates state dir with 0700 permissions and defaults database path inside it", %{tmp: tmp} do
    state_dir = Path.join(tmp, ".local/state/factory-harness-ui")

    db_path =
      RuntimeConfig.default_database_path(
        home: tmp,
        get_env: fn _ -> nil end
      )

    assert db_path == Path.join(state_dir, "factory_harness_ui.db")
    assert File.dir?(state_dir)

    {:ok, %File.Stat{mode: mode}} = File.stat(state_dir)
    assert Bitwise.band(mode, 0o777) == 0o700
  end

  test "respects DATABASE_PATH env var override when set", %{tmp: tmp} do
    custom_db = Path.join([tmp, "custom", "my.db"])

    assert RuntimeConfig.default_database_path(
             home: tmp,
             get_env: fn
               "DATABASE_PATH" -> custom_db
               _ -> nil
             end
           ) == custom_db

    assert File.dir?(Path.dirname(custom_db))
  end

  test "auto-generates secret_key_base in credentials_dir with 0600 permissions and reuses it across boots",
       %{
         tmp: tmp
       } do
    secret1 = RuntimeConfig.ensure_secret_key_base(home: tmp, get_env: fn _ -> nil end)
    assert is_binary(secret1)
    assert byte_size(secret1) >= 64

    creds_dir = Path.join(tmp, ".local/share/factory-harness-ui/credentials")
    secret_path = Path.join(creds_dir, "secret_key_base")
    assert File.regular?(secret_path)
    refute File.exists?(Path.join(tmp, ".local/state/factory-harness-ui/secret_key_base"))

    {:ok, %File.Stat{mode: dir_mode}} = File.stat(creds_dir)
    {:ok, %File.Stat{mode: mode}} = File.stat(secret_path)
    assert Bitwise.band(dir_mode, 0o777) == 0o700
    assert Bitwise.band(mode, 0o777) == 0o600

    # Subsequent boot reuses the exact same secret
    secret2 = RuntimeConfig.ensure_secret_key_base(home: tmp, get_env: fn _ -> nil end)
    assert secret2 == secret1

    # Explicit SECRET_KEY_BASE env var acts as a silent override
    override = String.duplicate("x", 64)

    assert RuntimeConfig.ensure_secret_key_base(
             home: tmp,
             get_env: fn
               "SECRET_KEY_BASE" -> override
               _ -> nil
             end
           ) == override
  end

  test "migrates legacy state_dir secret_key_base into credentials_dir", %{tmp: tmp} do
    legacy_dir = Path.join(tmp, ".local/state/factory-harness-ui")
    legacy_path = Path.join(legacy_dir, "secret_key_base")
    legacy_secret = String.duplicate("a", 80)
    File.mkdir_p!(legacy_dir)
    File.write!(legacy_path, legacy_secret <> "\n")

    resolved = RuntimeConfig.ensure_secret_key_base(home: tmp, get_env: fn _ -> nil end)
    assert resolved == legacy_secret

    migrated_path = Path.join(tmp, ".local/share/factory-harness-ui/credentials/secret_key_base")
    assert File.regular?(migrated_path)
    assert String.trim(File.read!(migrated_path)) == legacy_secret
  end

  test "default_credentials_dir respects env precedence and refuses symlink directories", %{
    tmp: tmp
  } do
    assert RuntimeConfig.default_credentials_dir(
             home: tmp,
             get_env: fn
               "FACTORY_HARNESS_UI_CREDENTIALS_DIR" -> Path.join(tmp, "explicit-creds")
               "CREDENTIALS_DIRECTORY" -> Path.join(tmp, "systemd-creds")
               _ -> nil
             end
           ) == Path.join(tmp, "explicit-creds")

    assert RuntimeConfig.default_credentials_dir(
             home: tmp,
             get_env: fn
               "CREDENTIALS_DIRECTORY" -> Path.join(tmp, "systemd-creds")
               _ -> nil
             end
           ) == Path.join(tmp, "systemd-creds")

    target = Path.join(tmp, "real_dir")
    link = Path.join(tmp, "symlink_creds")
    File.mkdir_p!(target)
    File.ln_s!(target, link)

    assert_raise File.Error, fn ->
      RuntimeConfig.ensure_credentials_dir!(link)
    end
  end

  test "resolve_loopback_port skips busy ports on 127.0.0.1 and respects explicit PORT" do
    # Explicit PORT override wins
    assert RuntimeConfig.resolve_loopback_port(
             get_env: fn
               "PORT" -> "4567"
               _ -> nil
             end
           ) == 4567

    # Bind an actual loopback port so we prove real TCP probing skips it
    {:ok, occupied_sock} =
      :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, reuseaddr: false])

    {:ok, occupied_port} = :inet.port(occupied_sock)

    try do
      chosen =
        RuntimeConfig.resolve_loopback_port(
          get_env: fn _ -> nil end,
          preferred_port: occupied_port,
          port_span: 10
        )

      assert chosen != occupied_port
      assert chosen > occupied_port
    after
      :gen_tcp.close(occupied_sock)
    end
  end

  test "prod_host, prod_server_enabled?, and dev_reload_enabled? defaults" do
    no_env = fn _ -> nil end

    assert RuntimeConfig.prod_host(get_env: no_env) == "127.0.0.1"
    assert RuntimeConfig.prod_server_enabled?(get_env: no_env) == true
    assert RuntimeConfig.dev_reload_enabled?(get_env: no_env) == false

    assert RuntimeConfig.prod_server_enabled?(
             get_env: fn
               "PHX_SERVER" -> "false"
               _ -> nil
             end
           ) == false

    assert RuntimeConfig.dev_reload_enabled?(
             get_env: fn
               "DEV_RELOAD" -> "true"
               _ -> nil
             end
           ) == true
  end
end
