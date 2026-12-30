defmodule FactoryHarnessUi.RestartScriptTest do
  use ExUnit.Case, async: true

  @repo_root Path.expand("../..", __DIR__)
  @launcher Path.join(@repo_root, "bin/factory-ui")
  @restart_script Path.join(@repo_root, "bin/factory-ui-restart")

  setup do
    tmp = Path.join(System.tmp_dir!(), "fhui_restart_test_#{System.unique_integer([:positive])}")
    bin = Path.join(tmp, "bin")
    state = Path.join(tmp, "state")
    File.mkdir_p!(bin)
    File.mkdir_p!(state)
    on_exit(fn -> File.rm_rf(tmp) end)

    # Never enumerate real servers or run builds in the developer's checkout.
    script = Path.join(bin, "factory-ui-restart")
    File.cp!(@restart_script, script)
    File.cp!(@launcher, Path.join(bin, "factory-ui"))
    executable(bin, "ps", "exit 0")
    executable(bin, "mix", ~S(echo "$*" >> mix.log))

    launcher =
      executable(bin, "stub-launcher", ~S(echo "STUB_LAUNCHER_STARTED $FACTORY_HARNESS_BIN"))

    env = [
      {"PATH", "#{bin}:#{System.get_env("PATH")}"},
      {"FACTORY_HARNESS_UI_STATE_DIR", state},
      {"FACTORY_UI_LAUNCHER", launcher},
      {"FACTORY_HARNESS_BIN", nil},
      {"MIX_HOME", tmp}
    ]

    {:ok, tmp: tmp, state: state, bin: bin, script: script, env: env}
  end

  defp executable(bin, name, body) do
    path = Path.join(bin, name)
    File.write!(path, "#!/usr/bin/env bash\n#{body}\n")
    File.chmod!(path, 0o755)
    path
  end

  test "both scripts pass bash -n syntax check and are executable" do
    assert File.exists?(@launcher)
    assert File.exists?(@restart_script)

    for script <- [@launcher, @restart_script] do
      {:ok, %File.Stat{mode: mode}} = File.stat(script)
      assert Bitwise.band(mode, 0o111) != 0, "#{script} should be executable"
      {output, status} = System.cmd("bash", ["-n", script], stderr_to_stdout: true)
      assert status == 0, "bash -n failed: #{output}"
    end
  end

  test "--help prints concise usage and exits 0" do
    {output, status} = System.cmd(@restart_script, ["--help"], stderr_to_stdout: true)
    assert status == 0
    assert output =~ "Usage: bin/factory-ui-restart"
    assert output =~ "--force"
    assert output =~ "--pull"
    assert output =~ "--no-harness"
    assert output =~ "--no-modulator"
    assert output =~ "--background"
    assert output =~ "--dry-run"
    assert output =~ "PI_MODULATOR_REPO"
    assert output =~ "DECISION_REQUESTS_REPO"
  end

  test "conditional factory-harness rebuild skips when up to date, rebuilds on newer source, and rebuilds on --force",
       %{tmp: tmp, bin: stub_bin_dir, script: script, env: env} do
    fake_harness = Path.join(tmp, "fake-factory-harness")
    cargo_log = Path.join(tmp, "cargo.log")
    env = [{"FACTORY_HARNESS_REPO", fake_harness} | env]

    File.mkdir_p!(Path.join(fake_harness, "src"))
    File.mkdir_p!(Path.join(fake_harness, "target/release"))

    cargo_toml = Path.join(fake_harness, "Cargo.toml")
    main_rs = Path.join(fake_harness, "src/main.rs")
    harness_bin = Path.join(fake_harness, "target/release/factory-harness")

    File.write!(cargo_toml, "[package]\nname = \"factory-harness\"\nversion = \"0.1.0\"\n")
    File.write!(main_rs, "fn main() {}\n")
    File.write!(harness_bin, "#!/usr/bin/env bash\nexit 0\n")
    File.chmod!(harness_bin, 0o755)

    # Set sources older than the release binary
    File.touch!(cargo_toml, {{2026, 1, 1}, {0, 0, 0}})
    File.touch!(main_rs, {{2026, 1, 1}, {0, 0, 0}})
    File.touch!(harness_bin, {{2026, 1, 2}, {0, 0, 0}})

    # Stub cargo records invocations and touches the release binary
    stub_cargo = Path.join(stub_bin_dir, "cargo")

    File.write!(stub_cargo, """
    #!/usr/bin/env bash
    set -euo pipefail
    printf '%s\\n' "$*" >> "#{cargo_log}"
    mkdir -p target/release
    printf '#!/usr/bin/env bash\\nexit 0\\n' > target/release/factory-harness
    chmod +x target/release/factory-harness
    """)

    File.chmod!(stub_cargo, 0o755)

    # 1. Binary newer than sources -> --dry-run reports up to date
    {out1, 0} = System.cmd(script, ["--dry-run"], env: env, stderr_to_stdout: true)
    assert out1 =~ "[harness] Up to date:"
    refute File.exists?(cargo_log)

    # 2. Touch src/main.rs newer than binary -> --dry-run reports would rebuild
    File.touch!(main_rs, {{2026, 1, 3}, {0, 0, 0}})
    {out2, 0} = System.cmd(script, ["--dry-run"], env: env, stderr_to_stdout: true)
    assert out2 =~ "[harness] [dry-run] Would rebuild"
    assert out2 =~ "src/main.rs"
    refute File.exists?(cargo_log)

    # 3. Real run with stub cargo -> rebuilds factory-harness and invokes stub launcher
    {out3, 0} = System.cmd(script, [], env: env, stderr_to_stdout: true)
    assert out3 =~ "[harness] Rebuilding factory-harness"
    assert out3 =~ "STUB_LAUNCHER_STARTED #{harness_bin}"
    assert File.read!(cargo_log) =~ "build --release"

    # 4. Now binary is newly rebuilt -> running again skips cargo rebuild
    File.rm!(cargo_log)
    File.touch!(main_rs, {{2026, 1, 1}, {0, 0, 0}})
    {out4, 0} = System.cmd(script, [], env: env, stderr_to_stdout: true)
    assert out4 =~ "[harness] Up to date:"
    assert out4 =~ "STUB_LAUNCHER_STARTED #{harness_bin}"
    refute File.exists?(cargo_log)

    # 5. --force triggers rebuild even when binary is newer than sources
    env = List.keystore(env, "FACTORY_HARNESS_BIN", 0, {"FACTORY_HARNESS_BIN", "/custom/bin"})
    {out5, 0} = System.cmd(script, ["--force"], env: env, stderr_to_stdout: true)
    assert out5 =~ "STUB_LAUNCHER_STARTED /custom/bin"
    assert out5 =~ "[harness] Rebuilding factory-harness (--force)"
    assert File.read!(cargo_log) =~ "build --release"
  end

  test "template-only changes redeploy Tailwind assets", %{tmp: tmp, script: script, env: env} do
    File.mkdir_p!(Path.join(tmp, "priv/static"))
    File.mkdir_p!(Path.join(tmp, "lib/factory_harness_ui_web"))
    File.touch!(Path.join(tmp, "priv/static/cache_manifest.json"), {{2026, 1, 1}, {0, 0, 0}})
    File.touch!(Path.join(tmp, "lib/factory_harness_ui_web/page.heex"), {{2026, 1, 2}, {0, 0, 0}})

    {_, 0} = System.cmd(script, ["--no-harness"], env: env)
    assert File.read!(Path.join(tmp, "mix.log")) =~ "assets.deploy"
  end

  test "gracefully stops the launcher's release but ignores a stale PID and release helpers",
       %{tmp: tmp, bin: bin, state: state, script: script, env: env} do
    release_bin = Path.join(tmp, "_build/prod/rel/factory_harness_ui/bin")
    File.mkdir_p!(release_bin)
    executable(release_bin, "factory_harness_ui", ~S(echo "$ERL_AFLAGS"))
    {flags, 0} = System.cmd(Path.join(bin, "factory-ui"), [], env: env)
    pid_file = Path.join(state, "factory-ui.pid")

    # Only this child can be seen by the restart script. Exercise real signals
    # while controlling the command that process inspection returns.
    port =
      Port.open({:spawn_executable, System.find_executable("sleep")}, [:exit_status, args: ["30"]])

    {:os_pid, pid} = Port.info(port, :os_pid)

    try do
      executable(bin, "ps", """
      case "$1" in
        -A) echo "#{pid} beam.smp" ;;
        -ww) echo "beam.smp beam.smp $FAKE_ARGS" ;;
      esac
      """)

      {root, 0} = System.cmd("pwd", ["-P"], cd: tmp)
      boot = "-boot #{String.trim(root)}/_build/prod/rel/factory_harness_ui/releases/0.1.0/start"
      server = "#{String.trim(flags)} #{boot}"

      for args <- [
            "-extra /bin/mix test",
            "#{server}_clean",
            "-factory_ui_instance other #{boot}"
          ] do
        File.write!(pid_file, "#{pid}\n")
        {_, 0} = System.cmd(script, ["--no-harness"], env: [{"FAKE_ARGS", args} | env])
        assert Port.info(port, :os_pid) == {:os_pid, pid}
        refute File.exists?(pid_file)
      end

      File.write!(pid_file, "#{pid}\n")
      {output, 0} = System.cmd(script, ["--no-harness"], env: [{"FAKE_ARGS", server} | env])
      assert output =~ "Sending SIGTERM to PID #{pid} (from"
      assert output =~ "exited cleanly"
      assert output =~ "STUB_LAUNCHER_STARTED"
      assert_receive {^port, {:exit_status, 143}}, 1_000
      refute File.exists?(pid_file)
    after
      if Port.info(port), do: System.cmd("kill", ["-TERM", to_string(pid)])
    end
  end

  test "legacy Mix discovery requires the exact checkout working directory",
       %{tmp: tmp, bin: bin, script: script, env: env} do
    executable(bin, "ps", """
    case "$1" in
      -A) echo "99999999 beam.smp" ;;
      -ww) echo "beam.smp beam.smp -- -extra /usr/bin/mix phx.server" ;;
    esac
    """)

    executable(bin, "lsof", ~S|echo "n$(pwd -P)$SUFFIX"|)
    env = [{"HOME", tmp} | List.keydelete(env, "FACTORY_HARNESS_UI_STATE_DIR", 0)]
    env = [{"FACTORY_HARNESS_UI_STATE_DIR", nil} | env]

    for {suffix, should_stop} <- [{"-other", false}, {"", true}] do
      {output, 0} =
        System.cmd(script, ["--dry-run", "--no-harness"], env: [{"SUFFIX", suffix} | env])

      assert output =~ "Would send SIGTERM to PID 99999999" == should_stop
    end
  end

  test "background startup requires a new listener even if the process stays alive",
       %{bin: bin, state: state, script: script, env: env} do
    bound = "Running FactoryHarnessUiWeb.Endpoint with Bandit 1.16.0 at 127.0.0.1:4001 (http)"
    File.write!(Path.join(state, "factory-ui.log"), bound <> "\n")
    executable(bin, "sleep", "exit 0")

    executable(bin, "stub-launcher", """
    echo $$ > "$FACTORY_HARNESS_UI_STATE_DIR/child"
    echo "$STARTUP_MESSAGE"
    exec /bin/sleep 30
    """)

    for {message, expected} <- [{"unrelated http://127.0.0.1:4001", 1}, {bound, 0}] do
      try do
        {output, status} =
          System.cmd(script, ["--no-harness", "-d"],
            env: [{"STARTUP_MESSAGE", message} | env],
            stderr_to_stdout: true
          )

        assert status == expected, output
      after
        pid = Path.join(state, "child") |> File.read!() |> String.trim()
        System.cmd("kill", ["-TERM", pid])
      end
    end
  end

  test "auto-updates bundled Modulator when sibling repos advance, triggers cargo rebuild, and respects --no-modulator, --force, and --dry-run",
       %{tmp: tmp, bin: stub_bin_dir, script: script, env: env} do
    repos_root = Path.join(tmp, "repos")
    fake_harness = Path.join(repos_root, "factory-harness")
    modulator_repo = Path.join(repos_root, "pi-modulator")
    decisions_repo = Path.join(repos_root, "decision-requests")
    update_log = Path.join(tmp, "update_engine.log")
    cargo_log = Path.join(tmp, "cargo.log")

    mod_sha1 = init_git_repo!(modulator_repo, "README.md", "# Modulator v1\n")
    dec_sha1 = init_git_repo!(decisions_repo, "README.md", "# Decisions v1\n")

    File.mkdir_p!(Path.join(fake_harness, "src"))
    File.mkdir_p!(Path.join(fake_harness, "engine"))
    File.mkdir_p!(Path.join(fake_harness, "scripts"))
    File.mkdir_p!(Path.join(fake_harness, "target/release"))

    cargo_toml = Path.join(fake_harness, "Cargo.toml")
    main_rs = Path.join(fake_harness, "src/main.rs")
    versions_json = Path.join(fake_harness, "engine/versions.json")
    modulator_mjs = Path.join(fake_harness, "engine/modulator.mjs")
    harness_bin = Path.join(fake_harness, "target/release/factory-harness")

    File.write!(cargo_toml, "[package]\nname = \"factory-harness\"\nversion = \"0.1.0\"\n")
    File.write!(main_rs, "fn main() {}\n")
    write_versions_json!(versions_json, mod_sha1, dec_sha1)
    File.write!(modulator_mjs, "// bundle v1\n")
    File.write!(harness_bin, "#!/usr/bin/env bash\nexit 0\n")
    File.chmod!(harness_bin, 0o755)

    for f <- [cargo_toml, main_rs, versions_json, modulator_mjs] do
      File.touch!(f, {{2026, 1, 1}, {0, 0, 0}})
    end

    File.touch!(harness_bin, {{2026, 1, 2}, {0, 0, 0}})

    # Stub bun, node, cargo, and scripts/update-engine.sh
    executable(stub_bin_dir, "bun", "echo '1.3.14'")
    executable(stub_bin_dir, "node", "exit 0")

    executable(stub_bin_dir, "cargo", """
    set -euo pipefail
    printf '%s\\n' "$*" >> "#{cargo_log}"
    mkdir -p target/release
    printf '#!/usr/bin/env bash\\nexit 0\\n' > target/release/factory-harness
    chmod +x target/release/factory-harness
    """)

    update_script = Path.join(fake_harness, "scripts/update-engine.sh")

    File.write!(update_script, """
    #!/usr/bin/env bash
    set -euo pipefail
    printf '%s %s\\n' "$1" "$2" >> "#{update_log}"
    mod="$(git -C "$1" rev-parse HEAD)"
    dec="$(git -C "$2" rev-parse HEAD)"
    printf '// updated %s\\n' "$mod" > engine/modulator.mjs
    cat > engine/versions.json <<EOF
    {
      "modulator": "$mod",
      "decision_requests": "$dec",
      "bun": "1.3.14"
    }
    EOF
    """)

    File.chmod!(update_script, 0o755)

    env = [
      {"HOME", tmp},
      {"FACTORY_HARNESS_REPO", fake_harness},
      {"PI_MODULATOR_REPO", nil},
      {"DECISION_REQUESTS_REPO", nil}
      | env
    ]

    # 1. Versions match HEAD -> skips update-engine.sh and cargo build
    {out1, 0} = System.cmd(script, [], env: env, stderr_to_stdout: true)
    assert out1 =~ "[modulator] Bundled Modulator up to date (#{String.slice(mod_sha1, 0, 8)})."
    assert out1 =~ "[harness] Up to date:"
    refute File.exists?(update_log)
    refute File.exists?(cargo_log)

    # 2. New commit in pi-modulator -> --dry-run reports planned update without running scripts
    mod_sha2 = commit_file!(modulator_repo, "src.txt", "v2\n", "Bump modulator")
    {out2, 0} = System.cmd(script, ["--dry-run"], env: env, stderr_to_stdout: true)
    assert out2 =~ "[modulator] [dry-run] Would run scripts/update-engine.sh"
    assert out2 =~ "#{String.slice(mod_sha1, 0, 8)}->#{String.slice(mod_sha2, 0, 8)}"
    assert out2 =~ "[harness] [dry-run] Would rebuild"
    refute File.exists?(update_log)
    refute File.exists?(cargo_log)

    # 3. --no-modulator skips update-engine.sh even while stale
    {out3, 0} = System.cmd(script, ["--no-modulator"], env: env, stderr_to_stdout: true)
    assert out3 =~ "[modulator] Skipped (--no-modulator)."
    assert out3 =~ "[harness] Up to date:"
    refute File.exists?(update_log)
    refute File.exists?(cargo_log)

    # 4. Real run executes update-engine.sh AND cascades into cargo build --release
    {out4, 0} = System.cmd(script, [], env: env, stderr_to_stdout: true)
    assert out4 =~ "[modulator] Updating bundled Modulator via scripts/update-engine.sh"
    assert out4 =~ "[harness] Rebuilding factory-harness"
    assert File.read!(update_log) =~ modulator_repo
    assert File.read!(update_log) =~ decisions_repo
    assert File.read!(cargo_log) =~ "build --release"
    assert File.read!(versions_json) =~ mod_sha2

    # 5. Re-running now that versions.json matches mod_sha2 skips both
    File.rm!(update_log)
    File.rm!(cargo_log)
    File.touch!(versions_json, {{2026, 1, 1}, {0, 0, 0}})
    File.touch!(modulator_mjs, {{2026, 1, 1}, {0, 0, 0}})
    File.touch!(harness_bin, {{2026, 1, 2}, {0, 0, 0}})
    {out5, 0} = System.cmd(script, [], env: env, stderr_to_stdout: true)
    assert out5 =~ "[modulator] Bundled Modulator up to date (#{String.slice(mod_sha2, 0, 8)})."
    assert out5 =~ "[harness] Up to date:"
    refute File.exists?(update_log)
    refute File.exists?(cargo_log)

    # 6. --force triggers both update-engine.sh and cargo build --release even when fresh
    {out6, 0} = System.cmd(script, ["--force"], env: env, stderr_to_stdout: true)
    assert out6 =~ "[modulator] Updating bundled Modulator via scripts/update-engine.sh (--force)"
    assert out6 =~ "[harness] Rebuilding factory-harness (--force)"
    assert File.exists?(update_log)
    assert File.read!(cargo_log) =~ "build --release"
  end

  test "restart preserves a newer bundle even when the other sibling advances",
       %{tmp: tmp, bin: bin, script: script, env: env} do
    harness = Path.join(tmp, "factory-harness")
    modulator = Path.join(tmp, "pi-modulator")
    decisions = Path.join(tmp, "decision-requests")
    older = init_git_repo!(modulator, "src.txt", "v1")
    bundled = commit_file!(modulator, "src.txt", "v2", "Advance bundled Modulator")
    dec_sha = init_git_repo!(decisions, "schema.json", "{}")
    {_, 0} = System.cmd("git", ["-C", modulator, "checkout", "-q", "--detach", older])

    File.mkdir_p!(Path.join(harness, "engine"))
    File.touch!(Path.join(harness, "Cargo.toml"))
    versions = Path.join(harness, "engine/versions.json")
    write_versions_json!(versions, bundled, dec_sha)
    bundle = Path.join(harness, "engine/modulator.mjs")
    File.write!(bundle, "newer bundle")
    scripts = Path.join(harness, "scripts")
    File.mkdir_p!(scripts)
    executable(scripts, "update-engine.sh", "echo refreshed > engine/modulator.mjs")
    for tool <- ["bun", "node", "cargo"], do: executable(bin, tool, "exit 0")

    env = [
      {"HOME", tmp},
      {"FACTORY_HARNESS_REPO", harness},
      {"PI_MODULATOR_REPO", modulator},
      {"DECISION_REQUESTS_REPO", decisions}
      | env
    ]

    {_, 0} = System.cmd(script, [], env: env, stderr_to_stdout: true)
    assert File.read!(bundle) == "newer bundle"

    newer_dec = commit_file!(decisions, "schema.json", ~s({"version":2}), "Advance decisions")
    {_, 0} = System.cmd(script, [], env: env, stderr_to_stdout: true)
    assert File.read!(bundle) == "newer bundle"

    # An advance in the first input must still check the second input.
    write_versions_json!(versions, older, newer_dec)
    {_, 0} = System.cmd("git", ["-C", modulator, "checkout", "-q", "--detach", bundled])
    {_, 0} = System.cmd("git", ["-C", decisions, "checkout", "-q", "--detach", dec_sha])
    {_, 0} = System.cmd(script, [], env: env, stderr_to_stdout: true)
    assert File.read!(bundle) == "newer bundle"

    {_, 0} = System.cmd(script, ["--force"], env: env, stderr_to_stdout: true)
    assert File.read!(bundle) == "refreshed\n"
  end

  test "gracefully skips Modulator update when sibling repos are absent or bun/node are missing",
       %{tmp: tmp, bin: stub_bin_dir, script: script, env: env} do
    fake_harness = Path.join(tmp, "standalone-harness")
    File.mkdir_p!(Path.join(fake_harness, "scripts"))
    File.mkdir_p!(Path.join(fake_harness, "target/release"))
    File.write!(Path.join(fake_harness, "Cargo.toml"), "[package]\nname = \"fh\"\n")

    File.write!(
      Path.join(fake_harness, "scripts/update-engine.sh"),
      "#!/usr/bin/env bash\nexit 0\n"
    )

    File.chmod!(Path.join(fake_harness, "scripts/update-engine.sh"), 0o755)
    harness_bin = Path.join(fake_harness, "target/release/factory-harness")
    File.write!(harness_bin, "#!/usr/bin/env bash\nexit 0\n")
    File.chmod!(harness_bin, 0o755)
    File.touch!(Path.join(fake_harness, "Cargo.toml"), {{2026, 1, 1}, {0, 0, 0}})
    File.touch!(harness_bin, {{2026, 1, 2}, {0, 0, 0}})

    isolated_env = [
      {"HOME", tmp},
      {"FACTORY_HARNESS_REPO", fake_harness},
      {"PI_MODULATOR_REPO", nil},
      {"DECISION_REQUESTS_REPO", nil}
      | env
    ]

    # 1. Absent sibling repos -> skips cleanly without failing restart
    {out1, 0} = System.cmd(script, [], env: isolated_env, stderr_to_stdout: true)
    assert out1 =~ "[modulator] Skipped: no local pi-modulator repository found."
    assert out1 =~ "STUB_LAUNCHER_STARTED"

    # 2. Sibling repos present, update needed, but bun/node missing on PATH -> warns and skips cleanly
    mod_repo = Path.join(tmp, "pi-modulator")
    dec_repo = Path.join(tmp, "decision-requests")
    _ = init_git_repo!(mod_repo, "a.txt", "1\n")
    _ = init_git_repo!(dec_repo, "b.txt", "1\n")

    # Restricted PATH containing only stub_bin_dir + /usr/bin + /bin (no bun)
    minimal_bin = Path.join(tmp, "minimal-bin")
    File.mkdir_p!(minimal_bin)

    for tool <- ["ps", "mix", "stub-launcher"] do
      File.cp!(Path.join(stub_bin_dir, tool), Path.join(minimal_bin, tool))
    end

    no_bun_env = [
      {"PATH", "#{minimal_bin}:/usr/bin:/bin"},
      {"HOME", tmp},
      {"FACTORY_HARNESS_REPO", fake_harness},
      {"PI_MODULATOR_REPO", mod_repo},
      {"DECISION_REQUESTS_REPO", dec_repo},
      {"FACTORY_HARNESS_UI_STATE_DIR", Path.join(tmp, "state")},
      {"FACTORY_UI_LAUNCHER", Path.join(minimal_bin, "stub-launcher")},
      {"FACTORY_HARNESS_BIN", nil},
      {"MIX_HOME", tmp}
    ]

    {out2, 0} = System.cmd(script, [], env: no_bun_env, stderr_to_stdout: true)
    assert out2 =~ "[modulator] Warning: bun and node are required"
    assert out2 =~ "STUB_LAUNCHER_STARTED"
  end

  test "--pull fast-forwards clean sibling repos (even with untracked files) and skips dirty tracked siblings without failing",
       %{tmp: tmp, script: script, env: env} do
    # Make tmp itself a clean git repo with an upstream so run_git_pull succeeds on $ROOT_DIR
    ui_upstream = Path.join(tmp, "ui-upstream.git")

    {_, 0} =
      System.cmd("git", ["init", "--bare", "-b", "main", ui_upstream], stderr_to_stdout: true)

    {_, 0} = System.cmd("git", ["init", "-b", "main", tmp], stderr_to_stdout: true)
    {_, 0} = System.cmd("git", ["-C", tmp, "config", "user.name", "Test User"])
    {_, 0} = System.cmd("git", ["-C", tmp, "config", "user.email", "test@example.com"])
    File.write!(Path.join(tmp, ".gitignore"), "*\n!.gitignore\n")
    {_, 0} = System.cmd("git", ["-C", tmp, "add", ".gitignore"])
    {_, 0} = System.cmd("git", ["-C", tmp, "commit", "-m", "init ui"])
    {_, 0} = System.cmd("git", ["-C", tmp, "remote", "add", "origin", ui_upstream])

    {_, 0} =
      System.cmd("git", ["-C", tmp, "push", "-u", "origin", "main"], stderr_to_stdout: true)

    # Create pi-modulator with an upstream commit ahead + an untracked file (should still pull!)
    mod_upstream = Path.join(tmp, "mod-upstream.git")
    mod_repo = Path.join(tmp, "mod-local")
    mod_other = Path.join(tmp, "mod-other")

    {_, 0} =
      System.cmd("git", ["init", "--bare", "-b", "main", mod_upstream], stderr_to_stdout: true)

    _ = init_git_repo!(mod_repo, "index.js", "v1\n")
    {_, 0} = System.cmd("git", ["-C", mod_repo, "remote", "add", "origin", mod_upstream])

    {_, 0} =
      System.cmd("git", ["-C", mod_repo, "push", "-u", "origin", "main"], stderr_to_stdout: true)

    {_, 0} = System.cmd("git", ["clone", mod_upstream, mod_other], stderr_to_stdout: true)
    {_, 0} = System.cmd("git", ["-C", mod_other, "config", "user.name", "Test User"])
    {_, 0} = System.cmd("git", ["-C", mod_other, "config", "user.email", "test@example.com"])
    pushed_sha = commit_file!(mod_other, "index.js", "v2\n", "Upstream modulator commit")

    {_, 0} =
      System.cmd("git", ["-C", mod_other, "push", "origin", "main"], stderr_to_stdout: true)

    # Add an untracked note file inside mod_repo (like coverage/*.md)
    File.write!(Path.join(mod_repo, "untracked-note.md"), "keep me\n")

    # Create decision-requests with a tracked dirty change (should skip pull with warning!)
    dec_repo = Path.join(tmp, "dec-local")
    _ = init_git_repo!(dec_repo, "schema.json", "{}\n")
    File.write!(Path.join(dec_repo, "schema.json"), "{\"dirty\": true}\n")

    # Minimal harness repo on detached HEAD (should skip pull with warning!)
    fake_harness = Path.join(tmp, "harness-local")
    harness_sha = init_git_repo!(fake_harness, "Cargo.toml", "[package]\nname = \"fh\"\n")

    {_, 0} =
      System.cmd("git", ["-C", fake_harness, "checkout", "--detach", harness_sha],
        stderr_to_stdout: true
      )

    File.mkdir_p!(Path.join(fake_harness, "target/release"))
    harness_bin = Path.join(fake_harness, "target/release/factory-harness")
    File.write!(harness_bin, "#!/usr/bin/env bash\nexit 0\n")
    File.chmod!(harness_bin, 0o755)

    pull_env = [
      {"HOME", tmp},
      {"FACTORY_HARNESS_REPO", fake_harness},
      {"PI_MODULATOR_REPO", mod_repo},
      {"DECISION_REQUESTS_REPO", dec_repo}
      | env
    ]

    {output, 0} = System.cmd(script, ["--pull"], env: pull_env, stderr_to_stdout: true)
    assert output =~ "[git] Skipping pull in #{fake_harness} (detached HEAD)."
    assert output =~ "[git] Pulling pi-modulator"
    assert output =~ "[git] Skipping pull in #{dec_repo} (tracked uncommitted changes)."
    assert output =~ "STUB_LAUNCHER_STARTED"

    # Confirm pi-modulator fast-forwarded to pushed_sha while preserving untracked file
    {actual_head, 0} = System.cmd("git", ["-C", mod_repo, "rev-parse", "HEAD"])
    assert String.trim(actual_head) == pushed_sha
    assert File.read!(Path.join(mod_repo, "untracked-note.md")) == "keep me\n"
  end

  defp init_git_repo!(dir, filename, content) do
    File.mkdir_p!(dir)
    {_, 0} = System.cmd("git", ["init", "-b", "main", dir], stderr_to_stdout: true)
    {_, 0} = System.cmd("git", ["-C", dir, "config", "user.name", "Test User"])
    {_, 0} = System.cmd("git", ["-C", dir, "config", "user.email", "test@example.com"])
    commit_file!(dir, filename, content, "Initial commit")
  end

  defp commit_file!(dir, filename, content, message) do
    File.write!(Path.join(dir, filename), content)
    {_, 0} = System.cmd("git", ["-C", dir, "add", filename])
    {_, 0} = System.cmd("git", ["-C", dir, "commit", "-m", message], stderr_to_stdout: true)
    {sha, 0} = System.cmd("git", ["-C", dir, "rev-parse", "HEAD"])
    String.trim(sha)
  end

  defp write_versions_json!(path, mod_sha, dec_sha) do
    File.write!(path, """
    {
      "modulator": "#{mod_sha}",
      "decision_requests": "#{dec_sha}",
      "bun": "1.3.14"
    }
    """)
  end
end
