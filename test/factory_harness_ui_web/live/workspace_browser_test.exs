defmodule FactoryHarnessUiWeb.WorkspaceBrowserTest do
  use FactoryHarnessUi.DataCase, async: true
  alias FactoryHarnessUi.{WorkspaceFiles, Workspaces}
  alias FactoryHarnessUiWeb.ThreadLive.WorkspaceBrowser

  setup do
    root = Path.join(System.tmp_dir!(), "browser-" <> Ecto.UUID.generate())
    on_exit(fn -> File.rm_rf!(root) end)
    File.mkdir_p!(root)
    {_, 0} = System.cmd("git", ~w(init -q -b main), cd: root)
    path = Path.join(root, "sample.ex")
    File.write!(path, "one\ntwo\n")
    {:ok, ws} = Workspaces.create_workspace(%{name: "Browser", repo_paths: [root]})
    [c] = WorkspaceFiles.checkouts(ws.id)
    {:ok, file} = WorkspaceFiles.read(c, "sample.ex")

    target = %{
      checkout_id: c.id,
      path: "sample.ex",
      line: 2,
      last: 2,
      excerpt: "two",
      hash: file.hash
    }

    %{path: path, checkout: c, target: target}
  end

  defp loaded(%{checkout: c, target: target}) do
    request = %{mode: :files, target: target, token: make_ref()}

    {:ok, socket} =
      WorkspaceBrowser.update(
        %{request: request, workspace: %{id: c.workspace_id}},
        %Phoenix.LiveView.Socket{}
      )

    ref = socket.assigns.loading
    panel = {WorkspaceFiles.list(c, ""), WorkspaceFiles.changes(c)}

    {:noreply, socket} =
      WorkspaceBrowser.handle_async({:load, ref, target}, {:ok, {[c], c, panel}}, socket)

    socket
  end

  defp event(socket, name, params) do
    {:noreply, socket} = WorkspaceBrowser.handle_event(name, params, socket)
    socket
  end

  # mix test test/factory_harness_ui_web/live/workspace_browser_test.exs --only architecture_refresh
  @tag :architecture_refresh
  test "a failed manual refresh keeps the search target separate from published guides", %{
    checkout: checkout
  } do
    File.write!(Path.join(checkout.root, "README.md"), "# Project")
    token = make_ref()
    id = "module:Repository root"

    socket =
      Phoenix.Component.assign(%Phoenix.LiveView.Socket{},
        mode: :architecture,
        checkout: checkout,
        guides: [],
        entry: %{id: id},
        generating: token
      )

    assert {:noreply, updated} =
             WorkspaceBrowser.handle_async(
               {:generate, token},
               {:ok, {:error, :invalid_guide}},
               socket
             )

    assert updated.assigns.error == :invalid_guide
    assert updated.assigns.entry.id == id
    assert updated.assigns.guides == []
  end

  test "an indexed line is used only while the live file matches", ctx do
    ctx = %{ctx | target: Map.put(ctx.target, :edit, true)}
    editor = loaded(ctx).assigns
    assert editor.line == 2
    assert editor.editing
    assert editor.draft == File.read!(ctx.path)
    File.write!(ctx.path, "other")
    changed = loaded(ctx).assigns
    assert changed.file.content == "other"
    refute changed.editing
    assert changed.line == nil
    assert changed.excerpt == "two"
    File.rm!(ctx.path)
    missing = loaded(ctx).assigns
    assert missing.error == :enoent
    assert missing.file == nil
    assert missing.excerpt == "two"
  end

  test "a conflict keeps the draft and each replacement needs the last reviewed hash", ctx do
    editing = loaded(ctx) |> event("edit", %{})
    params = %{"version" => editing.assigns.version, "content" => "draft"}
    File.write!(ctx.path, "external")
    conflict = event(editing, "file_save", params)
    assert conflict.assigns.draft == "draft"
    assert conflict.assigns.conflict.content == "external"
    assert event(conflict, "read_file", %{"path" => "elsewhere"}).assigns.draft == "draft"
    event(conflict, "file_save", params)
    assert File.read!(ctx.path) == "external"

    reviewed = Map.put(params, "reviewed", conflict.assigns.conflict.hash)
    File.write!(ctx.path, "second")
    again = event(conflict, "file_save", reviewed)
    assert again.assigns.conflict.content == "second"
    event(again, "file_save", reviewed)
    assert File.read!(ctx.path) == "second"

    saved = event(again, "file_save", Map.put(params, "reviewed", again.assigns.conflict.hash))
    refute saved.assigns.editing
    assert File.read!(ctx.path) == "draft"
    fresh = event(saved, "edit", %{})
    event(fresh, "file_save", Map.put(params, "content", "delayed"))
    assert File.read!(ctx.path) == "draft"
  end
end
