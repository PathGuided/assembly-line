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

      # AI edit proposal flow (offline fallback appends item) -> Apply update
      view
      |> form("#workspace-todo-ai-form", %{"instruction" => "Audit SQLite WAL checkpoints"})
      |> render_submit()

      assert render(view) =~ "AI proposed update to todo.md"
      view |> element("#todo-ai-proposal-card button", "Apply update") |> render_click()
      assert WorkspaceDocs.read_todo(workspace) =~ "Audit SQLite WAL checkpoints"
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
