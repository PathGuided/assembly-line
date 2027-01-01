defmodule FactoryHarnessUi.FrozenData.CanonicalTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.FrozenData.Canonical

  test "canonical_json matches ECMAScript / bundle.mjs rules for numbers, UTF-16 sorting, and errors" do
    # -0.0 -> 0, integral floats -> integers, exponent thresholds (1e-7, 1e+21)
    assert {:ok, "0"} = Canonical.canonical_json(-0.0)
    assert {:ok, "1"} = Canonical.canonical_json(1.0)
    assert {:ok, "0.000001"} = Canonical.canonical_json(1.0e-6)
    assert {:ok, "1e-7"} = Canonical.canonical_json(1.0e-7)
    assert {:ok, "100000000000000000000"} = Canonical.canonical_json(1.0e20)
    assert {:ok, "1e+21"} = Canonical.canonical_json(1.0e21)

    # UTF-16 code unit sorting puts U+E000 (0xE000) AFTER U+1F600 (0xD83D 0xDE00)
    # whereas UTF-8 byte order puts U+E000 before U+1F600!
    assert {:ok, json} = Canonical.canonical_json(%{"\uE000" => 1, "\u{1F600}" => 2})
    assert json == ~s({"😀":2,"\uE000":1})

    # Unsupported values rejected cleanly
    assert {:error, :unsupported_value} = Canonical.canonical_json({:tuple, 1})
    assert {:error, :unsupported_value} = Canonical.canonical_json(%{:a => 1, "a" => 2})
    assert {:error, :unsupported_value} = Canonical.canonical_json(<<0xFF, 0xFE>>)
  end

  test "parse_ref handles both short and workspace-scoped refs and rejects malformed inputs" do
    rev = "0123456789abcdef"

    assert {:ok, %{workspace: nil, dataset_id: "checkout-seed", revision: ^rev}} =
             Canonical.parse_ref("frozen:checkout-seed@#{rev}")

    assert {:ok, %{workspace: "my-ws", dataset_id: "checkout-seed", revision: ^rev}} =
             Canonical.parse_ref("frozen:my-ws/checkout-seed@#{rev}")

    assert {:error, :invalid_ref} = Canonical.parse_ref("frozen:../escape@#{rev}")
    assert {:error, :invalid_ref} = Canonical.parse_ref("frozen:checkout-seed@short")
    assert {:error, :invalid_ref} = Canonical.parse_ref("not-a-ref")
  end

  test "build_manifest and verify_manifest validate full schema and reject tampering or unsafe paths" do
    sha = String.duplicate("a", 64)

    attrs = %{
      "id" => "checkout-seed",
      "description" => "Seeded checkout database with two accounts",
      "tags" => ["checkout", "billing"],
      "parameters" => %{"service_date" => "2027-01-01", "timezone" => "UTC"},
      "requirements" => %{"postgres" => %{"major_version" => 16}},
      "files" => [
        %{
          "path" => "payload/seed.sql",
          "role" => "data",
          "format" => "postgresql-sql",
          "sha256" => sha,
          "bytes" => 42
        }
      ]
    }

    assert {:ok, manifest, json} = Canonical.build_manifest(attrs)
    assert Canonical.revision?(manifest["revision"])
    assert manifest["requirements"]["postgres"] == %{"major" => 16, "extensions" => []}
    assert manifest["validation"]["status"] == "unverified"

    assert {:ok, ^manifest} =
             Canonical.verify_manifest(json, %{
               id: "checkout-seed",
               revision: manifest["revision"]
             })

    # Directory mismatch
    assert {:error, :id_mismatch} =
             Canonical.verify_manifest(json, %{id: "other-id", revision: manifest["revision"]})

    assert {:error, :revision_mismatch} =
             Canonical.verify_manifest(json, %{
               id: "checkout-seed",
               revision: String.duplicate("0", 16)
             })

    # Digest mismatch after tampering with description
    tampered = String.replace(json, "two accounts", "ten accounts")

    assert {:error, :digest_mismatch} =
             Canonical.verify_manifest(tampered, %{
               id: "checkout-seed",
               revision: manifest["revision"]
             })

    # PostgreSQL data file without requirements.postgres -> :invalid_manifest
    assert {:error, :invalid_manifest} =
             Canonical.build_manifest(Map.put(attrs, "requirements", %{}))

    # Unsafe file path -> :unsafe_path
    bad_file =
      put_in(attrs["files"], [
        %{
          "path" => "../evil.sql",
          "role" => "data",
          "format" => "sqlite",
          "sha256" => sha,
          "bytes" => 1
        }
      ])

    assert {:error, :unsafe_path} = Canonical.build_manifest(bad_file)
  end

  # mix test --only producer test/factory_harness_ui/frozen_data/canonical_test.exs
  @tag :producer
  test "accepts a producer manifest and preserves its canonical revision on rebuild" do
    # Canonical bytes from the producer, before it adds the revision field.
    input =
      ~S|{"consumer":null,"description":"Fixture","files":[{"bytes":0,"format":"markdown","path":"usage.md","role":"recipe","sha256":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}],"generator":{"kind":"deterministic","recipe":"seed","version":"1"},"id":"demo","parameters":{},"provenance":{},"requirements":{"postgres":null},"schema_version":1,"source":{"files":[],"revision":null},"tags":[],"validation":{"checked_by":"seed","detail":"OK","status":"passed"}}|

    revision = :crypto.hash(:sha256, input) |> Base.encode16(case: :lower) |> binary_part(0, 16)
    json = input |> Jason.decode!() |> Map.put("revision", revision) |> Jason.encode!()

    assert {:ok, manifest} = Canonical.verify_manifest(json, %{id: "demo"})
    assert {:ok, ^manifest, _} = Canonical.build_manifest(Map.delete(manifest, "revision"))
  end
end
