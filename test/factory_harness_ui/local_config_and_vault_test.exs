defmodule FactoryHarnessUi.LocalConfigAndVaultTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.{
    Credentials,
    LocalConfig,
    LocalEnv,
    LocalVault,
    RuntimeConfig,
    Secret,
    VerificationKeys,
    WorkspaceSecrets
  }

  setup do
    tmp = Path.join(System.tmp_dir!(), "al_cfg_vault_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf(tmp) end)
    {:ok, tmp: tmp}
  end

  test "LocalConfig stores non-secret local preferences, rejects secrets, and drives credentials_dir & harness_bin",
       %{tmp: tmp} do
    opts = [home: tmp, get_env: fn _ -> nil end]
    custom_creds = Path.join(tmp, "custom-creds")
    fake_bin = Path.join(tmp, "my-factory-harness")
    File.write!(fake_bin, "#!/bin/sh\nexit 0\n")
    File.chmod!(fake_bin, 0o755)

    # Refuses secret-looking keys and unknown keys
    assert {:error, :secrets_forbidden_in_config} =
             LocalConfig.put(%{"openrouter_api_key" => "sk-or-nope"}, opts)

    assert {:error, :unknown_config_key} =
             LocalConfig.put(%{"random_setting" => "123"}, opts)

    # Writes clean 0600 ~/.config/assembly-line/config.json
    assert {:ok, saved} =
             LocalConfig.put(
               %{
                 "credentials_dir" => custom_creds,
                 "default_sandbox_mode" => "seatbelt",
                 "harness_bin" => fake_bin
               },
               opts
             )

    assert saved["credentials_dir"] == custom_creds
    assert FactoryHarnessUi.Runtime.SandboxPolicy.from_map(%{}, opts).mode == "seatbelt"
    assert FactoryHarnessUi.Runtime.SandboxPolicy.from_map(%{"mode" => "auto"}, opts).mode == "auto"
    cfg_path = Path.join(tmp, ".config/assembly-line/config.json")
    assert File.regular?(cfg_path)
    {:ok, %File.Stat{mode: mode}} = File.stat(cfg_path)
    assert Bitwise.band(mode, 0o777) == 0o600

    # RuntimeConfig, Credentials, and LocalEnv pick up LocalConfig without custom env vars
    assert RuntimeConfig.default_credentials_dir(opts) == custom_creds

    assert Credentials.storage_backend(
             Keyword.merge(opts,
               credential_store: :auto,
               os_type: {:unix, :darwin},
               file_exists?: fn "/usr/bin/security" -> true end
             )
           ) == :local_file

    assert LocalEnv.factory_harness_bin(Keyword.merge(opts, find_executable: fn _ -> nil end)) ==
             fake_bin
  end

  test "LocalVault encrypts with AES-256-GCM, binds AAD to workspace/name, and supports key-ring rotation",
       %{tmp: tmp} do
    opts = [home: tmp, get_env: fn _ -> nil end]
    ctx = %{domain: "workspace_secret", workspace_id: "42", name: "NPM_TOKEN"}

    assert {:ok, %{key_id: "local_v1", ciphertext_b64: ct}} =
             LocalVault.encrypt("npm_super_secret_1234", ctx, opts)

    # Master wrapping key stored 0600 in ~/.local/share/assembly-line/credentials/vault.key
    key_path = Path.join(tmp, ".local/share/assembly-line/credentials/vault.key")
    assert File.regular?(key_path)
    {:ok, %File.Stat{mode: key_mode}} = File.stat(key_path)
    assert Bitwise.band(key_mode, 0o777) == 0o600

    # Decrypts cleanly with exact context
    assert {:ok, %Secret{} = secret} = LocalVault.decrypt_secret("local_v1", ct, ctx, opts)
    assert Secret.expose(secret) == "npm_super_secret_1234"
    refute inspect(secret) =~ "npm_super_secret_1234"

    # Transplanting ciphertext to another workspace or secret name fails AAD auth
    assert {:error, :decryption_failed} =
             LocalVault.decrypt("local_v1", ct, %{ctx | workspace_id: "99"}, opts)

    assert {:error, :decryption_failed} =
             LocalVault.decrypt("local_v1", ct, %{ctx | name: "OTHER_TOKEN"}, opts)

    # Tampering with ciphertext fails authentication
    raw = Base.decode64!(ct)
    <<first, rest::binary>> = raw
    tampered = Base.encode64(<<Bitwise.bxor(first, 0x01), rest::binary>>)
    assert {:error, :decryption_failed} = LocalVault.decrypt("local_v1", tampered, ctx, opts)

    # Key rotation: add local_v2 as primary while retaining local_v1
    ring = Jason.decode!(File.read!(key_path))
    k2 = Base.encode64(:crypto.strong_rand_bytes(32))

    rotated = %{
      "version" => 1,
      "primary_key_id" => "local_v2",
      "keys" => Map.put(ring["keys"], "local_v2", k2)
    }

    File.write!(key_path, Jason.encode!(rotated))

    assert {:ok, "npm_super_secret_1234"} = LocalVault.decrypt("local_v1", ct, ctx, opts)
    assert {:ok, %{key_id: "local_v2", ciphertext_b64: ct2}} = LocalVault.encrypt("new-val", ctx, opts)
    assert {:ok, "new-val"} = LocalVault.decrypt("local_v2", ct2, ctx, opts)
  end

  test "WorkspaceSecrets enforces reserved names, isolates host_only vs run_env, and stores only ciphertext on disk",
       %{tmp: tmp} do
    opts = [home: tmp, get_env: fn _ -> nil end]

    workspace = %FactoryHarnessUi.Workspaces.Workspace{id: 7, vault_id: Ecto.UUID.generate()}

    # Refuses invalid & reserved names
    assert {:error, :invalid_name} = WorkspaceSecrets.put(workspace, "lowercase_bad", "secret1234", opts)
    assert {:error, :reserved_name} = WorkspaceSecrets.put(workspace, "PATH", "/tmp/evil", opts)
    assert {:error, :reserved_name} = WorkspaceSecrets.put(workspace, "LD_PRELOAD", "/tmp/evil.so", opts)
    assert {:error, :reserved_name} = WorkspaceSecrets.put(workspace, "OPENROUTER_API_KEY", "sk-or-1", opts)
    assert {:error, :reserved_name} = WorkspaceSecrets.put(workspace, "HTTP_PROXY", "http://evil", opts)
    assert {:error, :reserved_name} = WorkspaceSecrets.put(workspace, "FACTORY_OPENROUTER_URL", "http://x", opts)

    # Stores host_only and run_env secrets encrypted
    assert {:ok, host_meta} =
             WorkspaceSecrets.put(workspace, "JIRA_API_TOKEN", "jira-secret-9999", Keyword.put(opts, :scope, "host_only"))

    assert host_meta.scope == "host_only"
    assert host_meta.masked == "…9999"

    assert {:ok, run_meta} =
             WorkspaceSecrets.put(workspace, "NPM_TOKEN", "npm-secret-4321", Keyword.put(opts, :scope, "run_env"))

    assert run_meta.scope == "run_env"
    assert run_meta.masked == "…4321"

    # Disk file contains zero plaintext
    store_file = WorkspaceSecrets.store_path(workspace, opts)
    raw_disk = File.read!(store_file)
    refute raw_disk =~ "jira-secret-9999"
    refute raw_disk =~ "npm-secret-4321"

    other = %{workspace | vault_id: Ecto.UUID.generate()}
    assert WorkspaceSecrets.list(other, opts) == []
    File.cp!(store_file, WorkspaceSecrets.store_path(other, opts))
    assert WorkspaceSecrets.resolve_for_run(other, opts) == []

    # list/2 returns metadata only (no plaintext)
    listed = WorkspaceSecrets.list(workspace, opts)
    assert Enum.map(listed, & &1.name) == ["JIRA_API_TOKEN", "NPM_TOKEN"]
    refute inspect(listed) =~ "jira-secret-9999"
    refute inspect(listed) =~ "npm-secret-4321"

    # resolve_for_run/2 returns ONLY run_env secrets
    resolved = WorkspaceSecrets.resolve_for_run(workspace, opts)
    assert [{"NPM_TOKEN", %Secret{} = npm_sec}] = resolved
    assert Secret.expose(npm_sec) == "npm-secret-4321"

    # delete/3 removes cleanly
    assert :ok = WorkspaceSecrets.delete(workspace, "NPM_TOKEN", opts)
    assert WorkspaceSecrets.resolve_for_run(workspace, opts) == []
  end

  test "VerificationKeys defaults to Tier-2 credentials_dir and migrates legacy state_dir keypairs",
       %{tmp: tmp} do
    legacy_state = Path.join(tmp, ".local/state/factory-harness-ui")
    legacy_dir = Path.join(legacy_state, "verification-keys")
    File.mkdir_p!(legacy_dir)

    opts = [home: tmp, get_env: fn _ -> nil end, cmd_fun: fn _, _, _ -> {"", 1} end]
    # Generate a keypair directly into legacy_dir first
    {:ok, legacy_keys} = VerificationKeys.ensure_keypair(Keyword.put(opts, :state_dir, legacy_state))
    orig_priv = File.read!(legacy_keys.private_key)

    # Now call without explicit :state_dir — should migrate into ~/.local/share/assembly-line/credentials/verification-keys
    prev_state = Application.get_env(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, legacy_state)

    try do
      {:ok, migrated} = VerificationKeys.ensure_keypair(opts)
      assert migrated.private_key ==
               Path.join(tmp, ".local/share/assembly-line/credentials/verification-keys/private.pem")

      assert File.read!(migrated.private_key) == orig_priv
    after
      if prev_state,
        do: Application.put_env(:factory_harness_ui, :state_dir, prev_state),
        else: Application.delete_env(:factory_harness_ui, :state_dir)
    end
  end
end
