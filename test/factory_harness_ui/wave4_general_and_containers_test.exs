defmodule FactoryHarnessUi.Wave4GeneralAndContainersTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{
    ContainerGenerator,
    RunnerImages,
    Threads,
    WorkspaceDocs,
    Workspaces
  }

  setup do
    tmp = Path.join(System.tmp_dir!(), "pal_wave4_#{System.unique_integer([:positive])}")
    repo_elixir = Path.join(tmp, "web-app")
    repo_rust = Path.join(tmp, "harness-core")
    File.mkdir_p!(repo_elixir)
    File.mkdir_p!(repo_rust)
    File.write!(Path.join(repo_elixir, "mix.exs"), "defmodule WebApp.MixProject do end\n")
    File.write!(Path.join(repo_rust, "Cargo.toml"), "[package]\nname = \"harness-core\"\n")
    on_exit(fn -> File.rm_rf(tmp) end)

    {:ok, workspace} =
      Workspaces.create_workspace(%{name: "MultiRepo WS", repo_paths: [repo_elixir, repo_rust]})

    ws_doc_dir = WorkspaceDocs.workspace_dir(workspace)
    File.rm_rf!(ws_doc_dir)
    on_exit(fn -> File.rm_rf(ws_doc_dir) end)

    {:ok, workspace: workspace, tmp: tmp}
  end

  # mix test --only workspace_documents test/factory_harness_ui/wave4_general_and_containers_test.exs
  @tag :workspace_documents
  test "a spec with the general slug remains separate from the pinned channel", %{workspace: ws} do
    {:ok, spec} = Threads.create_thread(ws, %{title: "General"})
    {:ok, channel} = Threads.ensure_general_thread(ws)
    assert channel.thread_type == "general" and channel.pinned
    assert {:ok, ^channel} = Threads.ensure_general_thread(ws)
    assert Threads.get_thread_by_slug(ws.id, "general").id == spec.id
  end

  @tag :workspace_documents
  test "a moved checklist row cannot be toggled, promoted or overwritten by a pending proposal",
       %{conn: conn, workspace: ws} do
    {:ok, _} = WorkspaceDocs.write_todo(ws, "- [ ] Plan billing")
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/general")
    render_submit(view, "ai_edit_workspace_todo", %{"instruction" => "Review"})
    revised = "- [ ] Plan shipping\n- [ ] Plan billing"
    {:ok, _} = WorkspaceDocs.write_todo(ws, revised)
    render_click(view, "toggle_workspace_todo_item", %{"line" => "0"})
    render_click(view, "promote_todo_to_spec", %{"line" => "0"})
    render_click(view, "apply_todo_ai_proposal")
    assert WorkspaceDocs.read_todo(ws) == revised
    assert Threads.list_threads(ws.id, thread_type: :spec) == []
  end

  @tag :workspace_documents
  test "a container proposal cannot overwrite a newer recipe or follow a workspace switch", %{
    conn: conn,
    workspace: ws
  } do
    {:ok, other} = Workspaces.create_workspace(%{name: "Other", repo_paths: ws.repo_paths})
    on_exit(fn -> File.rm_rf(WorkspaceDocs.workspace_dir(other)) end)
    {:ok, _} = WorkspaceDocs.write_containerfile(ws, "FROM first")
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/environment")
    render_submit(view, "refine_workspace_containerfile", %{"instruction" => "Add tools"})
    {:ok, _} = WorkspaceDocs.write_containerfile(ws, "FROM second")
    render_click(view, "apply_containerfile_proposal")
    assert {:ok, "FROM second"} = WorkspaceDocs.read_containerfile(ws)
    {:ok, _} = WorkspaceDocs.write_containerfile(other, "FROM second")
    render_submit(view, "refine_workspace_containerfile", %{"instruction" => "Only for first"})
    render_patch(view, ~p"/workspaces/#{other.id}/environment")
    render_click(view, "apply_containerfile_proposal")
    assert {:ok, "FROM second"} = WorkspaceDocs.read_containerfile(other)
  end

  @tag :workspace_documents
  test "manifest excerpts ignore symlinks and stay valid at a multibyte boundary", %{
    workspace: ws,
    tmp: tmp
  } do
    [root | _] = ws.repo_paths
    outside = Path.join(tmp, "outside")
    File.write!(outside, "unrelated")
    File.ln_s!(outside, Path.join(root, "package.json"))
    File.write!(Path.join(root, "mix.exs"), String.duplicate("a", 1499) <> "π" <> "tail")
    [first | _] = ContainerGenerator.scan_workspace_manifests(ws)
    assert [%{file: "mix.exs", excerpt: text}] = first.manifests
    assert String.valid?(text)
    refute text =~ "tail"
  end

  @tag :workspace_documents
  test "offline repairs keep build output out of the recipe and multiline feedback inert", %{
    workspace: ws
  } do
    {:ok, _} = WorkspaceDocs.write_containerfile(ws, "FROM base")

    assert {:error, :repair_unavailable} =
             ContainerGenerator.repair_from_error(ws, "error\nSTEP 2")

    assert {:ok, %{proposed: "FROM base\n# Requested adjustment: one\n# two\n"}} =
             ContainerGenerator.refine(ws, "one\ntwo")
  end

  @tag :workspace_documents
  test "a build uses its original recipe in an empty context and retains only the end of a verbose log",
       %{workspace: ws} do
    {:ok, _} = WorkspaceDocs.write_containerfile(ws, "FROM base")

    run = fn _, ["build", "--file", recipe, "--tag", _, "--", dir], _ ->
      assert File.ls!(dir) == []
      {:ok, _} = WorkspaceDocs.write_containerfile(ws, "FROM newer")
      assert File.read!(recipe) == "FROM base"
      {:error, :build_failed, String.duplicate("x", 100_000) <> "last error"}
    end

    opts = [expected: "FROM base", podman: "stub", run_with_log: run]
    assert {:error, %{output: log}} = RunnerImages.build_workspace_local(ws, opts)
    assert byte_size(log) <= 65_536
    assert String.ends_with?(log, "last error")
    assert {:error, %{reason: :stale}} = RunnerImages.build_workspace_local(ws, opts)
  end

  describe "#general channel & Workspace todo.md" do
    test "provisions pinned #general, refuses archiving, edits todo.md directly & with AI, and promotes item to Spec", %{
      conn: conn,
      workspace: workspace
    } do
      {:ok, general} = Threads.ensure_general_thread(workspace)
      assert general.slug == "general"
      assert general.thread_type == "general"
      assert general.pinned == true
      assert {:error, :cannot_archive_general} = Threads.archive_thread(general)

      # Visiting /workspaces/:id/general opens #general with the Workspace Todo panel
      {:ok, view, html} = live(conn, ~p"/workspaces/#{workspace.id}/general")
      assert html =~ "Workspace Todo"
      assert html =~ "todo.md"

      # Edit todo.md directly via Markdown tab
      view |> element("button", "Edit Markdown") |> render_click()

      todo_md = """
      # Workspace Plan & Todo

      ## Next up
      - [ ] Ship OAuth PKCE flow
      - [ ] Benchmark Rust harness
      """

      view
      |> form("#workspace-todo-form", %{"content" => todo_md})
      |> render_submit()

      view |> element("button", "Checklist") |> render_click()
      assert render(view) =~ "Ship OAuth PKCE flow"

      # Toggle first checklist item
      items = WorkspaceDocs.parse_todo_items(WorkspaceDocs.read_todo(workspace))
      first = hd(items)
      view |> element("#todo-item-#{first.line_index} button[aria-pressed]") |> render_click()
      assert hd(WorkspaceDocs.parse_todo_items(WorkspaceDocs.read_todo(workspace))).checked? == true

      # Promote second unchecked item into a linked Spec thread
      second = Enum.at(items, 1)
      view |> element("#todo-item-#{second.line_index} button", "Create spec") |> render_click()
      updated_todo = WorkspaceDocs.read_todo(workspace)
      assert updated_todo =~ "#benchmark-rust-harness"
      assert Threads.get_thread_by_slug(workspace.id, "benchmark-rust-harness") != nil

      # AI edit proposal flow via Concept B collapsible Organize drawer -> Apply update
      refute has_element?(view, "#todo-ai-organizer-drawer")
      view |> element("#todo-organize-toggle") |> render_click()
      assert has_element?(view, "#todo-ai-organizer-drawer")

      view
      |> form("#workspace-todo-ai-form", %{"instruction" => "Audit SQLite WAL checkpoints"})
      |> render_submit()

      refute has_element?(view, "#todo-ai-organizer-drawer")
      assert render(view) =~ "AI proposed update to todo.md"
      assert render(view) =~ "Audit SQLite WAL checkpoints"
      view |> element("#todo-ai-proposal-card button", "Apply update") |> render_click()
      assert WorkspaceDocs.read_todo(workspace) =~ "Audit SQLite WAL checkpoints"
    end

    test "groups open items by section, collapses completed items, inserts quick-add into Next up, and runs Organize presets",
         %{conn: conn, workspace: workspace} do
      initial = """
      # Workspace Plan & Todo

      ## Next up
      - [ ] Ship reconnect banner

      ## Backlog
      - [ ] Export workspace cost CSV

      ## Completed
      - [x] Eliminate floating toasts
      """

      {:ok, _} = WorkspaceDocs.write_todo(workspace, initial)

      {:ok, view, html} = live(conn, ~p"/workspaces/#{workspace.id}/general")
      assert html =~ "2 open · 1 done"
      assert html =~ "Next up · 1"
      assert html =~ "Backlog · 1"
      assert html =~ "Completed · 1"

      # Completed items start collapsed until toggled open
      refute has_element?(view, "#workspace-todo-completed-list")
      view |> element("#todo-completed-toggle") |> render_click()
      assert has_element?(view, "#workspace-todo-completed-list")
      assert render(view) =~ "Eliminate floating toasts"

      # Quick-add inserts cleanly under Next up
      view
      |> form("#workspace-todo-quick-add-form", %{"text" => "Add keyboard shortcut modal"})
      |> render_submit()

      updated = WorkspaceDocs.read_todo(workspace)
      items = WorkspaceDocs.parse_todo_items(updated)
      added = Enum.find(items, &(&1.text == "Add keyboard shortcut modal"))
      assert added.section == "Next up"
      assert render(view) =~ "Next up · 2"

      # Single-composer focus: no bottom AI form until Organize is opened, then 1-click preset stages a diff
      refute has_element?(view, "#workspace-todo-ai-form")
      view |> element("#todo-organize-toggle") |> render_click()
      assert has_element?(view, "#workspace-todo-ai-form")
      view |> element("#todo-ai-organizer-drawer button", "Group by priority") |> render_click()
      assert has_element?(view, "#todo-ai-proposal-card")
    end
  end

  describe "Per-workspace Containerfile & Podman build" do
    test "scans multi-repo manifests, generates toolchain-only Containerfile, refines via AI, and builds locally", %{
      conn: conn,
      workspace: workspace,
      tmp: tmp
    } do
      scan = ContainerGenerator.scan_workspace_manifests(workspace)
      stacks = scan |> Enum.flat_map(& &1.stacks) |> Enum.uniq()
      assert "Elixir / Erlang" in stacks
      assert "Rust" in stacks

      {:ok, view, html} = live(conn, ~p"/workspaces/#{workspace.id}/environment")
      assert html =~ "No workspace Containerfile yet"
      assert html =~ "Elixir / Erlang"
      assert html =~ "Rust"

      # Generate initial workspace Containerfile
      view |> element("#generate-containerfile-btn") |> render_click()
      rendered = render(view)
      assert rendered =~ "FROM docker.io/library/debian:bookworm-slim"
      assert rendered =~ "WORKDIR /workspace"

      # Direct edit & save
      {:ok, current} = WorkspaceDocs.read_containerfile(workspace)
      edited = current <> "\nENV MIX_ENV=test\n"

      view
      |> form("#workspace-containerfile-form", %{"content" => edited})
      |> render_submit()

      {:ok, saved} = WorkspaceDocs.read_containerfile(workspace)
      assert saved =~ "ENV MIX_ENV=test"

      # AI refinement proposal -> Apply
      view
      |> form("#workspace-container-refine-form", %{"instruction" => "Install jq and ripgrep"})
      |> render_submit()

      assert render(view) =~ "AI proposed Containerfile update"
      view |> element("#container-ai-proposal-card button", "Apply Containerfile") |> render_click()
      {:ok, refined} = WorkspaceDocs.read_containerfile(workspace)
      assert refined =~ "jq and ripgrep"

      # Local Podman runner test with stubbed run_with_log
      state_dir = Path.join(tmp, "podman_state")
      {:ok, _} = WorkspaceDocs.write_containerfile(workspace, saved, state_dir: state_dir)

      assert {:ok, %{tag: tag, output: "STEP 1/2: OK"}} =
               RunnerImages.build_workspace_local(workspace,
                 state_dir: state_dir,
                 podman: "/usr/bin/podman",
                 run_with_log: fn _bin, args, _timeout ->
                   assert "build" in args
                   {:ok, "STEP 1/2: OK"}
                 end
               )

      assert tag == "localhost/pal-workspace-#{workspace.id}:latest"
    end
  end
end
