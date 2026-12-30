defmodule FactoryHarnessUi.LocalSearch.RuntimeTest do
  use ExUnit.Case, async: false
  alias FactoryHarnessUi.LocalSearch.Runtime

  @moduletag :tmp_dir
  @target "linux-x64"

  setup %{tmp_dir: root} do
    previous = Application.fetch_env!(:factory_harness_ui, :state_dir)
    active = :persistent_term.get(Runtime, nil)
    Application.put_env(:factory_harness_ui, :state_dir, root)
    :persistent_term.erase(Runtime)

    on_exit(fn ->
      Application.put_env(:factory_harness_ui, :state_dir, previous)
      if active, do: :persistent_term.put(Runtime, active), else: :persistent_term.erase(Runtime)
    end)

    source = Path.join(root, "source")
    File.mkdir!(source)
    engine = Application.app_dir(:factory_harness_ui, "priv/local_search/engine")

    for path <- ~w(bun.lock package.json contracts src client) do
      File.cp_r!(Path.join(engine, path), Path.join(source, path))
    end

    %{source: source}
  end

  # Exercise staging and activation without fetching packages or assuming
  # a native build is available on the machine running these checks.
  defp fixture(stage, @target) do
    bun = Path.join(stage, "bun")

    File.write!(bun, """
    #!/bin/sh
    set -eu
    if [ "$1" = "install" ]; then
      mkdir -p node_modules/@lancedb/lancedb
      printf '{}' > node_modules/@lancedb/lancedb/package.json
      printf native > node_modules/search.node
    else
      test -s src/main.ts
    fi
    """)

    File.chmod!(bun, 0o700)
  end

  defp offline(_, _), do: raise("network unavailable")

  # mix test test/factory_harness_ui/local_search/runtime_test.exs --only runtime_offline
  @tag :runtime_offline
  test "offline startup restores the previous runtime after an interrupted swap", %{
    source: source
  } do
    assert :ok = Runtime.install_from(source, @target, false, &fixture/2)
    dir = Runtime.directory()
    :persistent_term.erase(Runtime)
    File.rename!(dir, dir <> ".previous")
    File.mkdir!(dir <> ".installing")
    File.write!(Path.join(dir <> ".installing", "bun"), "partial")

    assert :ok = Runtime.install_from(source, @target, false, &offline/2)
    assert Runtime.directory() == dir
    assert File.read!(Runtime.cli()) == File.read!(Path.join(source, "client/cli.mjs"))
    refute File.exists?(dir <> ".installing")

    File.rename!(dir, dir <> ".previous")
    File.mkdir!(dir)
    File.write!(Path.join(dir, ".complete"), "invalid")
    assert :ok = Runtime.install_from(source, @target, false, &offline/2)
    assert File.regular?(Runtime.cli())
    refute File.exists?(dir <> ".previous")
  end

  # mix test test/factory_harness_ui/local_search/runtime_test.exs --only runtime_upgrade
  @tag :runtime_upgrade
  test "failed repair and incompatible upgrades leave the prior version available", %{
    source: source
  } do
    assert :ok = Runtime.install_from(source, @target, false, &fixture/2)
    first = Runtime.directory()

    assert {:error, {:install_failed, _}} =
             Runtime.install_from(source, @target, true, &offline/2)

    assert :ok = Runtime.install_from(source, @target, false, &offline/2)
    entry = Path.join(source, "src/main.ts")
    original = File.read!(entry)
    File.write!(entry, "")

    assert {:error, {:install_failed, _}} =
             Runtime.install_from(source, @target, false, &fixture/2)

    assert Runtime.directory() == first
    assert File.read!(Path.join(first, "src/main.ts")) == original

    File.write!(entry, original <> "\n")
    assert :ok = Runtime.install_from(source, @target, false, &fixture/2)
    refute Runtime.directory() == first
    assert File.dir?(first)
  end

  # mix test test/factory_harness_ui/local_search/runtime_test.exs --only runtime_repair
  @tag :runtime_repair
  test "a marker cannot hide damaged installed code, executable or native dependencies", %{
    source: source
  } do
    assert :ok = Runtime.install_from(source, @target, false, &fixture/2)

    for path <-
          ~w(bun src/main.ts client/index.mjs contracts/v1/schema.json node_modules/search.node) do
      file = Path.join(Runtime.directory(), path)
      original = File.read!(file)
      File.write!(file, "damaged")

      assert {:error, {:install_failed, _}} =
               Runtime.install_from(source, @target, false, &offline/2)

      assert :ok = Runtime.install_from(source, @target, false, &fixture/2)
      assert File.read!(file) == original
    end
  end

  # mix test test/factory_harness_ui/local_search/runtime_test.exs --only runtime_unsupported
  @tag :runtime_unsupported
  test "unsupported systems and incomplete release packages never start a download", %{
    source: source
  } do
    assert {:error, :unsupported} = Runtime.install_from(source, nil, false, &offline/2)
    File.rm!(Path.join(source, "client/cli.mjs"))

    assert {:error, {:install_failed, _}} =
             Runtime.install_from(source, @target, false, &fixture/2)

    refute File.exists?(Runtime.root())
  end
end
