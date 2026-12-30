defmodule FactoryHarnessUi.LocalSearch.SettingsTest do
  use FactoryHarnessUi.DataCase, async: false
  alias FactoryHarnessUi.LocalSearch.{Identity, Runtime, Settings}
  alias FactoryHarnessUi.Workspaces

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    previous = Application.fetch_env!(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, root)
    on_exit(fn -> Application.put_env(:factory_harness_ui, :state_dir, previous) end)
    start_supervised!(Settings)
    :ok
  end

  # mix test test/factory_harness_ui/local_search/settings_test.exs --only selection
  @tag :selection
  test "only consented checkout paths survive restart and a changed assignment invalidates prior readers",
       %{tmp_dir: root} do
    paths =
      for name <- ["first", "second"] do
        path = Path.join(root, name)
        File.mkdir!(path)
        path
      end

    {:ok, ws} = Workspaces.create_workspace(%{name: "Local", repo_paths: paths})
    refute Settings.enabled?(ws)
    assert :error = Settings.change({:select, ws.id, [root]})
    assert :ok = Settings.change({:select, ws.id, [hd(paths)]})
    first = Identity.workspace_id(ws)
    assert :ok = Settings.change(:pause)
    stop_supervised!(Settings)
    start_supervised!(Settings)
    assert Settings.paused?()
    assert Settings.selected(ws) == [hd(paths)]
    assert Identity.workspace_id(ws) == first
    assert :ok = Settings.change({:select, ws.id, paths})
    refute Identity.workspace_id(ws) == first
    assert :ok = Settings.change({:select, ws.id, []})
    assert Identity.repositories(ws) == %{}
  end

  # mix test test/factory_harness_ui/local_search/settings_test.exs --only deletion
  @tag :deletion
  test "disabling keeps the index and deletion preserves the runtime and model", %{tmp_dir: root} do
    model = Path.join(root, "models")
    cache = Path.join(Runtime.root(), "runtime")
    for dir <- [Runtime.data(), model, cache], do: File.mkdir_p!(dir)
    assert :ok = Settings.change(:disable)
    assert File.dir?(Runtime.data())
    assert :ok = Settings.change(:delete)
    refute File.exists?(Runtime.data())
    assert File.dir?(cache) and File.dir?(model)
    refute Settings.preferences()["enabled"]
  end

  # mix test test/factory_harness_ui/local_search/settings_test.exs --only platform
  @tag :platform
  test "only choose targets with matching Bun and LanceDB native binaries" do
    assert Runtime.platform("aarch64-apple-darwin23.6.0") == "darwin-aarch64"
    assert Runtime.platform("x86_64-pc-linux-gnu") == "linux-x64"
    assert Runtime.platform("aarch64-unknown-linux-gnu") == "linux-aarch64"
    refute Runtime.platform("x86_64-apple-darwin")
    refute Runtime.platform("x86_64-alpine-linux-musl")
  end
end
