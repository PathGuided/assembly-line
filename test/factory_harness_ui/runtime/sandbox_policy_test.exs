defmodule FactoryHarnessUi.Runtime.SandboxPolicyTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Runtime.SandboxPolicy

  test "normalizes workspace sandbox_policy maps and validates custom domains" do
    policy =
      SandboxPolicy.from_map(%{
        "mode" => "seatbelt",
        "egress_mode" => "proxy_allowlist",
        "egress_presets" => ["package_registries", "bogus_preset"],
        "allowed_domains" => [
          "Builds.Example.COM.",
          "*.cdn.example.org",
          "localhost",
          "127.0.0.1",
          "foo.internal",
          "bar.ts.net",
          "https://bad.example.com/path"
        ],
        "allow_loopback_tests" => false
      })

    assert policy.mode == "seatbelt"
    assert policy.egress_mode == "proxy_allowlist"
    assert policy.egress_presets == ["package_registries"]
    assert policy.allowed_domains == ["builds.example.com", "*.cdn.example.org"]
    assert policy.allow_loopback_tests == false

    assert SandboxPolicy.domain_allowed?(policy, "repo.hex.pm")
    assert SandboxPolicy.domain_allowed?(policy, "builds.example.com")
    assert SandboxPolicy.domain_allowed?(policy, "assets.cdn.example.org")
    refute SandboxPolicy.domain_allowed?(policy, "cdn.example.org")
    refute SandboxPolicy.domain_allowed?(policy, "evil.example.net")
    refute SandboxPolicy.domain_allowed?(policy, "localhost")
    refute SandboxPolicy.domain_allowed?(policy, "host.openshell.internal")
  end

  test "resolve_backend fails closed when seatbelt is explicitly requested and unavailable" do
    strict = %SandboxPolicy{mode: "seatbelt"}
    auto = %SandboxPolicy{mode: "auto"}
    disabled = %SandboxPolicy{mode: "disabled"}

    assert {:ok, :seatbelt} =
             SandboxPolicy.resolve_backend(strict,
               os_type: {:unix, :darwin},
               file_exists?: fn "/usr/bin/sandbox-exec" -> true end,
               harness_supports_sandbox?: true
             )

    assert {:error, :seatbelt_unavailable} =
             SandboxPolicy.resolve_backend(strict,
               os_type: {:unix, :linux},
               file_exists?: fn _ -> false end,
               harness_supports_sandbox?: true
             )

    assert {:error, :seatbelt_unavailable} =
             SandboxPolicy.resolve_backend(strict,
               os_type: {:unix, :darwin},
               file_exists?: fn "/usr/bin/sandbox-exec" -> true end,
               harness_supports_sandbox?: false
             )

    assert {:ok, :disabled} =
             SandboxPolicy.resolve_backend(auto,
               os_type: {:unix, :linux},
               file_exists?: fn _ -> false end,
               harness_supports_sandbox?: true
             )

    assert {:ok, :disabled} =
             SandboxPolicy.resolve_backend(disabled,
               os_type: {:unix, :darwin},
               file_exists?: fn _ -> true end,
               harness_supports_sandbox?: true
             )
  end

  test "compile_seatbelt produces a valid profile with canonicalized paths and compiles OpenShell YAML" do
    tmp = Path.join(System.tmp_dir!(), "fhui_sb_pol_#{System.unique_integer([:positive])}")
    checkout = Path.join(tmp, "checkout")
    run_dir = Path.join(tmp, "run")
    home = Path.join(tmp, "home")
    File.mkdir_p!(checkout)
    File.mkdir_p!(run_dir)
    File.mkdir_p!(home)
    on_exit(fn -> File.rm_rf(tmp) end)

    policy =
      SandboxPolicy.from_map(%{
        "mode" => "seatbelt",
        "egress_mode" => "proxy_allowlist",
        "allowed_domains" => ["downloads.example.com"],
        "allow_loopback_tests" => false
      })

    sb =
      SandboxPolicy.compile_seatbelt(policy, %{
        home: home,
        checkout_dir: checkout,
        run_dir: run_dir,
        egress_port: 49123
      })

    canonical_checkout = SandboxPolicy.canonicalize(checkout)
    canonical_run = SandboxPolicy.canonicalize(run_dir)
    canonical_home = SandboxPolicy.canonicalize(home)

    assert sb =~ "(version 1)"
    assert sb =~ "(deny default)"
    assert sb =~ ~s{(subpath "#{Path.join(canonical_home, ".ssh")}")}
    assert sb =~ ~s{(subpath "#{Path.join(canonical_home, "Library/Keychains")}")}
    assert sb =~ ~s{(subpath "#{canonical_checkout}")}
    assert sb =~ ~s{(subpath "#{Path.join(canonical_run, "workbench")}")}
    assert sb =~ ~s{(subpath "#{Path.join(canonical_run, "scratch")}")}
    refute sb =~ ~s{(subpath "#{canonical_run}")}
    assert sb =~ ~s{(allow network-outbound (remote tcp "localhost:49123"))}

    bwrap =
      SandboxPolicy.compile_bwrap(policy, %{
        home: home,
        checkout_dir: checkout,
        run_dir: run_dir
      })

    assert bwrap["version"] == 1
    assert bwrap["unshare_net"] == false
    assert canonical_checkout in bwrap["writable_paths"]

    yaml = SandboxPolicy.compile_openshell(policy, checkout_dir: "/workspace")
    assert yaml =~ "version: 1"
    assert yaml =~ "public_ips_only: true"
    assert yaml =~ ~s("downloads.example.com")
    assert yaml =~ ~s("repo.hex.pm")

    # On macOS, verify the generated profile actually parses and runs under /usr/bin/sandbox-exec!
    if SandboxPolicy.seatbelt_available?() do
      sb_path = Path.join(run_dir, "sandbox.sb")
      File.write!(sb_path, sb)

      {out, 0} =
        System.cmd("/usr/bin/sandbox-exec", ["-f", sb_path, "--", "/bin/sh", "-c", "printf ok > \"$1/p.txt\"", "_", canonical_checkout],
          stderr_to_stdout: true
        )

      assert out == ""
      assert File.read!(Path.join(canonical_checkout, "p.txt")) == "ok"

      # Writing directly to run_dir root (e.g. forging control.jsonl) is denied
      {_err, status} =
        System.cmd("/usr/bin/sandbox-exec", ["-f", sb_path, "--", "/bin/sh", "-c", "printf forged > \"$1/control.jsonl\"", "_", canonical_run],
          stderr_to_stdout: true
        )

      assert status != 0
      refute File.exists?(Path.join(canonical_run, "control.jsonl"))
    end
  end
end
