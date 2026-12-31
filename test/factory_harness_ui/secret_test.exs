defmodule FactoryHarnessUi.SecretTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.{Credentials, Secret}

  test "Secret hides raw value in Inspect and refuses JSON encoding" do
    raw = "sk-or-v1-super-sensitive-9988"
    assert {:ok, %Secret{} = secret} = Secret.new(raw)

    assert inspect(secret) == "#FactoryHarnessUi.Secret<>"
    refute inspect(secret) =~ raw
    assert Secret.expose(secret) == raw
    assert Secret.mask(secret) == "…9988"
    assert Secret.secure_compare(secret, raw)
    refute Secret.secure_compare(secret, "sk-or-v1-other")

    assert_raise ArgumentError, ~r/cannot be serialized to JSON/, fn ->
      Jason.encode!(%{key: secret})
    end
  end

  test "Secret rejects invalid inputs without echoing them" do
    assert {:error, :invalid_secret} = Secret.new("")
    assert {:error, :invalid_secret} = Secret.new("   ")
    assert {:error, :invalid_secret} = Secret.new("line1\nline2")
    assert {:error, :invalid_secret} = Secret.new("abc\0def")
    assert {:error, :invalid_secret} = Secret.new(nil)
    assert {:error, :invalid_secret} = Secret.new(123)
  end

  test "Credentials.get_secret returns opaque Secret and reads legacy ~/.config fallback" do
    tmp = Path.join(System.tmp_dir!(), "fhui_secret_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf(tmp) end)

    legacy_path = Path.join(tmp, ".config/factory-harness-ui/credentials.json")
    File.mkdir_p!(Path.dirname(legacy_path))
    File.write!(legacy_path, Jason.encode!(%{"openrouter" => "sk-or-legacy-1234", "subq" => "keep-me"}))

    opts = [
      credential_store: :local_file,
      home: tmp,
      pi_auth_path: Path.join(tmp, "none-auth.json"),
      pi_models_path: Path.join(tmp, "none-models.json"),
      get_env: fn _ -> nil end
    ]

    # Falls back cleanly to legacy ~/.config file for reads
    assert {:ok, %Secret{} = secret, :local_file} = Credentials.get_secret(:openrouter, opts)
    assert Secret.expose(secret) == "sk-or-legacy-1234"
    refute inspect(secret) =~ "sk-or-legacy-1234"

    # Writes go to the new Tier-2 credentials_dir, not ~/.config
    assert {:ok, :local_file} = Credentials.put_key(:openrouter, "sk-or-tier2-5678", opts)
    new_path = Path.join(tmp, ".local/share/assembly-line/credentials/providers.json")
    assert File.regular?(new_path)
    assert {:ok, %Secret{} = updated, :local_file} = Credentials.get_secret(:openrouter, opts)
    assert Secret.expose(updated) == "sk-or-tier2-5678"

    assert :ok = Credentials.delete_key(:openrouter, opts)
    assert :error = Credentials.get_stored_key(:openrouter, opts)
    assert {:ok, "keep-me", :local_file} = Credentials.get_stored_key(:subq, opts)
  end

  test "Credentials prefers local_file on Linux when CREDENTIALS_DIRECTORY or headless SSH is active" do
    assert Credentials.storage_backend(
             credential_store: :auto,
             os_type: {:unix, :linux},
             find_executable: fn "secret-tool" -> "/usr/bin/secret-tool" end,
             get_env: fn
               "CREDENTIALS_DIRECTORY" -> "/run/credentials/assembly-line"
               _ -> nil
             end
           ) == :local_file

    assert Credentials.storage_backend(
             credential_store: :auto,
             os_type: {:unix, :linux},
             find_executable: fn "secret-tool" -> "/usr/bin/secret-tool" end,
             get_env: fn
               "SSH_CONNECTION" -> "10.0.0.1 55555 10.0.0.2 22"
               _ -> nil
             end
           ) == :local_file
  end
end
