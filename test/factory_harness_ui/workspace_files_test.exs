defmodule FactoryHarnessUi.WorkspaceFilesTest do
  use FactoryHarnessUi.DataCase, async: true
  alias FactoryHarnessUi.{Threads, WorkspaceFiles, Workspaces}

  setup do
    tmp = Path.join(System.tmp_dir!(), "workspace-files-" <> Ecto.UUID.generate())
    on_exit(fn -> File.rm_rf!(tmp) end)
    root = Path.join(tmp, "client")
    File.mkdir_p!(root)
    git(root, ~w(init -q -b main))
    {:ok, ws} = Workspaces.create_workspace(%{name: "Example", repo_paths: [root]})
    [checkout] = WorkspaceFiles.checkouts(ws.id)
    %{root: root, tmp: tmp, ws: ws, checkout: checkout}
  end

  defp git(root, args) do
    {out, 0} =
      System.cmd(
        "git",
        [
          "-C",
          root,
          "-c",
          "user.email=fixture@example.org",
          "-c",
          "user.name=Fixture",
          "-c",
          "commit.gpgsign=false",
          "-c",
          "core.hooksPath=/dev/null" | args
        ],
        env: [{"GIT_CONFIG_GLOBAL", "/dev/null"}],
        stderr_to_stdout: true
      )

    out
  end

  defp write(root, name, contents) do
    path = Path.join(root, name)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, contents)
    path
  end

  # mix test test/factory_harness_ui/workspace_files_test.exs --only file_access
  @tag :file_access
  test "the tree, filename search, changes and direct access apply the same exclusions", %{
    checkout: c,
    root: root,
    tmp: tmp
  } do
    write(root, "tracked.js", "tracked")
    git(root, ~w(add -- tracked.js))
    write(root, ".gitignore", "private/\ntracked.js\n*.log\n")
    write(root, "docs/Read Me.md", "hello")
    write(root, "config.toml", "x = 1")
    write(tmp, "outside", "unrelated")
    File.ln_s!(Path.join(tmp, "outside"), Path.join(root, "link"))
    File.ln_s!(tmp, Path.join(root, "escape"))

    hidden = ~w(.env.local config.key .ssh/id_rsa secrets.json private/notes.txt docs/test.log)
    for path <- hidden, do: write(root, path, "secret")
    assert {:ok, children} = WorkspaceFiles.list(c, "")
    assert Enum.map(children, & &1.name) == ["docs", ".gitignore", "config.toml"]
    assert {:ok, [%{path: "docs/Read Me.md", directory?: false}]} = WorkspaceFiles.list(c, "docs")
    assert {:ok, paths} = WorkspaceFiles.paths(c)
    assert paths == [".gitignore", "config.toml", "docs/Read Me.md"]
    assert {:ok, changes} = WorkspaceFiles.changes(c)
    assert Enum.sort(Enum.map(changes, & &1.path)) == paths
    assert {:ok, %{content: "hello", kind: :text}} = WorkspaceFiles.read(c, "docs/Read Me.md")

    for path <-
          hidden ++
            ~w(tracked.js link escape/outside ../outside /etc/hosts .git/config docs/../config.toml) do
      assert {:error, _} = WorkspaceFiles.read(c, path)
      assert {:error, _} = WorkspaceFiles.save(c, path, nil, "changed")
    end

    assert {:error, _} = WorkspaceFiles.list(c, "private")
    assert {:error, _} = WorkspaceFiles.list(c, "escape")
    assert File.read!(Path.join(tmp, "outside")) == "unrelated"
  end

  # mix test test/factory_harness_ui/workspace_files_test.exs --only file_bindings
  @tag :file_bindings
  test "run, repository, branch and workspace bindings are checked again before reads and saves",
       %{tmp: tmp, root: root, ws: ws} do
    write(root, "README.md", "main")
    git(root, ~w(add README.md))
    git(root, ["commit", "-qm", "Add fixture documentation"])
    other = Path.join(tmp, "server")
    clone = Path.join(tmp, "copy")
    git(root, ~w(init -qb staging) ++ [other])
    git(root, ["clone", "-q", root, clone])
    git(clone, ~w(switch -qc feature))
    write(clone, "README.md", "working")
    {:ok, ws} = Workspaces.update_workspace(ws, %{repo_paths: [root, other]})

    {:ok, thread} =
      Threads.create_thread(ws, %{
        repo_path: root,
        title: "Build",
        spec_dir: Path.join(tmp, "spec")
      })

    {:ok, run} = Threads.create_run(thread, %{checkout_dir: clone})
    assert [client, server, isolated] = WorkspaceFiles.checkouts(ws.id)
    assert {client.branch, server.branch, isolated.branch} == {"main", "staging", "feature"}
    assert isolated.run_id == run.id
    assert Enum.map(WorkspaceFiles.workspace_checkouts(ws.id), & &1.id) == [client.id, server.id]
    assert {:ok, %{content: "working", hash: hash}} = WorkspaceFiles.read(isolated, "README.md")
    assert {:ok, %{content: "main"}} = WorkspaceFiles.read(client, "README.md")
    assert {:ok, []} = WorkspaceFiles.changes(client)
    assert {:ok, [%{path: "README.md"}]} = WorkspaceFiles.changes(isolated)
    assert {:error, :checkout_unavailable} = WorkspaceFiles.paths(%{client | root: other})
    git(clone, ~w(switch -qc another))
    assert [_, _, %{branch: "another"} = switched] = WorkspaceFiles.checkouts(ws.id)
    assert switched.id == isolated.id

    assert {:error, :checkout_unavailable} =
             WorkspaceFiles.save(isolated, "README.md", hash, "wrong branch")

    assert File.read!(Path.join(clone, "README.md")) == "working"
    git(clone, ~w(switch -q feature))
    {:ok, _} = Threads.update_run(run, %{checkout_dir: nil})

    assert {:error, :checkout_unavailable} =
             WorkspaceFiles.save(isolated, "README.md", hash, "bad")

    {:ok, _} = Workspaces.update_workspace(ws, %{repo_paths: [other]})
    assert {:error, :checkout_unavailable} = WorkspaceFiles.read(client, "README.md")
    File.rename!(other, other <> ".old")
    git(root, ~w(init -qb staging) ++ [other])
    assert {:error, :checkout_unavailable} = WorkspaceFiles.paths(server)
  end

  # mix test test/factory_harness_ui/workspace_files_test.exs --only file_diff
  @tag :file_diff
  test "status and unified patches keep staged, unstaged, renamed and deleted paths separate without writing Git's index",
       %{root: root, checkout: c} do
    write(root, "a.md", "base\n")
    write(root, "remove.md", "remove me\n")
    write(root, "old name.md", "line 1\nline 2\n")
    git(root, ~w(add .))
    git(root, ["commit", "-qm", "Record initial files for the diff fixture"])
    write(root, "a.md", "index\n")
    git(root, ~w(add a.md))
    write(root, "a.md", "tree\n")
    File.rm!(Path.join(root, "remove.md"))
    git(root, ["mv", "old name.md", "new name.md"])
    write(root, "-hello.md", "untracked\n")
    index = File.read!(Path.join(root, ".git/index"))

    assert {:ok, changes} = WorkspaceFiles.changes(c)
    assert length(changes) == 5
    assert {:ok, summary} = WorkspaceFiles.change_summary(c)
    assert Enum.sum(Enum.map(summary, & &1.additions)) == 3
    assert Enum.sum(Enum.map(summary, & &1.deletions)) == 3
    find = fn group, path -> Enum.find(changes, &(&1.group == group and &1.path == path)) end
    assert %{old_path: "old name.md", status: :renamed} = find.(:staged, "new name.md")

    for {group, path, marker} <- [
          {:staged, "new name.md", "rename from old name.md"},
          {:staged, "a.md", "-base\n+index"},
          {:unstaged, "a.md", "-index\n+tree"},
          {:unstaged, "remove.md", "-remove me"},
          {:untracked, "-hello.md", "+untracked"}
        ] do
      assert {:ok, patch} = WorkspaceFiles.diff(c, find.(group, path))
      assert patch =~ marker
    end

    assert File.read!(Path.join(root, ".git/index")) == index

    assert {:error, :change_unavailable} =
             WorkspaceFiles.diff(c, %{hd(changes) | path: "../unrelated"})
  end

  # mix test test/factory_harness_ui/workspace_files_test.exs --only file_edit
  @tag :file_edit
  test "saves compare original bytes, keep file mode and line endings and reject another writer's revision",
       %{root: root, checkout: c} do
    path = write(root, "run.sh", "first\r\nsecond\r\n")
    File.chmod!(path, 0o751)
    assert {:ok, %{hash: hash}} = WorkspaceFiles.read(c, "run.sh")
    File.write!(path, "agent\r\nsecond\r\n")
    assert {:error, :conflict} = WorkspaceFiles.save(c, "run.sh", hash, "draft\n")
    assert File.read!(path) == "agent\r\nsecond\r\n"
    assert {:ok, %{hash: current}} = WorkspaceFiles.read(c, "run.sh")

    assert {:ok, %{hash: saved, content: "resolved\r\n"}} =
             WorkspaceFiles.save(c, "run.sh", current, "resolved\n")

    assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o751
    assert File.read!(path) == "resolved\r\n"
    assert {:error, :invalid_content} = WorkspaceFiles.save(c, "run.sh", saved, <<0, 42>>)
    assert {:ok, %{hash: ^saved}} = WorkspaceFiles.read(c, "run.sh")
    assert Path.wildcard(Path.join(root, ".workspace-save-*")) == []

    File.write!(path, "one\r\ntwo\nthree")
    assert {:ok, %{hash: mixed}} = WorkspaceFiles.read(c, "run.sh")
    assert {:ok, _} = WorkspaceFiles.save(c, "run.sh", mixed, "one\r\ntwo\nlast")
    assert File.read!(path) == "one\r\ntwo\nlast"
  end

  # mix test test/factory_harness_ui/workspace_files_test.exs --only file_limits
  @tag :file_limits
  test "oversized text and binary files return metadata only, and image detection uses actual bytes",
       %{root: root, checkout: c} do
    write(root, "too-big.md", String.duplicate("a", 1_048_577))
    write(root, "small.bin", <<0, 1>>)
    write(root, "empty", "")
    write(root, "fake.png", "<svg />")

    png =
      Base.decode64!(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
      )

    write(root, "image.png", png)

    assert {:ok, %{kind: :large, content: nil, size: 1_048_577}} =
             WorkspaceFiles.read(c, "too-big.md")

    assert {:ok, %{kind: :binary, content: nil}} = WorkspaceFiles.read(c, "small.bin")
    assert {:ok, %{kind: :text, content: ""}} = WorkspaceFiles.read(c, "empty")
    assert {:ok, %{kind: :text}} = WorkspaceFiles.read(c, "fake.png")

    assert {:ok, %{kind: :image, mime: "image/png", content: ^png}} =
             WorkspaceFiles.read(c, "image.png")

    assert {:error, :not_text} = WorkspaceFiles.save(c, "small.bin", nil, "oops")
    assert {:error, :not_text} = WorkspaceFiles.save(c, "image.png", nil, "oops")
    assert {:error, :not_text} = WorkspaceFiles.save(c, "too-big.md", nil, "oops")
  end

  # mix test test/factory_harness_ui/workspace_files_test.exs --only file_concurrent
  @tag :file_concurrent
  test "two simultaneous saves based on one revision cannot both succeed", %{
    root: root,
    checkout: c
  } do
    path = write(root, "notes.md", "before")
    assert {:ok, %{hash: hash}} = WorkspaceFiles.read(c, "notes.md")

    writes =
      ["left", "right"]
      |> Enum.map(fn text ->
        Task.async(fn -> WorkspaceFiles.save(c, "notes.md", hash, text) end)
      end)
      |> Task.await_many()

    assert [{:ok, winner}] = Enum.filter(writes, &match?({:ok, _}, &1))
    assert {:error, :conflict} in writes
    assert File.read!(path) == winner.content
  end
end
