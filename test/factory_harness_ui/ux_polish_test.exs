defmodule FactoryHarnessUi.UxPolishTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{
    Threads,
    WorkspaceDocs,
    Workspaces
  }

  alias FactoryHarnessUiWeb.ThreadLive.Components

  setup do
    tmp = Path.join(System.tmp_dir!(), "pal_ux_polish_#{System.unique_integer([:positive])}")
    repo_elixir = Path.join(tmp, "web-app")
    repo_rust = Path.join(tmp, "harness-core")
    File.mkdir_p!(repo_elixir)
    File.mkdir_p!(repo_rust)
    File.write!(Path.join(repo_elixir, "mix.exs"), "defmodule WebApp.MixProject do end\n")
    File.write!(Path.join(repo_rust, "Cargo.toml"), "[package]\nname = \"harness-core\"\n")
    on_exit(fn -> File.rm_rf(tmp) end)

    {:ok, workspace} =
      Workspaces.create_workspace(%{name: "Polish WS", repo_paths: [repo_elixir, repo_rust]})

    ws_doc_dir = WorkspaceDocs.workspace_dir(workspace)
    File.rm_rf!(ws_doc_dir)
    on_exit(fn -> File.rm_rf(ws_doc_dir) end)

    {:ok, workspace: workspace, repo_elixir: repo_elixir, repo_rust: repo_rust}
  end

  describe "/models catalog filters, refresh, and system role guidance" do
    test "filter chips narrow catalog rows and Refresh catalog triggers refresh flash", %{
      conn: conn,
      workspace: ws
    } do
      {:ok, view, html} = live(conn, ~p"/models?workspace_id=#{ws.id}")
      assert html =~ "Refresh catalog"

      catalog_html = view |> element("#models-tab-catalog") |> render_click()
      assert catalog_html =~ "models-filter-bar"
      assert catalog_html =~ "Preferred"
      assert catalog_html =~ "Vision"
      assert catalog_html =~ "OpenCode Go"

      filtered = render_click(view, "models_filter", %{"filter" => "preferred"})
      assert filtered =~ ~s(aria-pressed="true")

      vision_html = render_click(view, "models_filter", %{"filter" => "vision"})
      assert vision_html =~ "Vision"

      refreshed = render_click(view, "refresh_model_catalog")
      assert refreshed =~ "Refreshing OpenRouter, OpenCode Go, and local CLI model catalogs"
    end

    test "non-vision model selected for image analysis shows a caution notice", %{
      conn: conn,
      workspace: ws
    } do
      {:ok, _} = Workspaces.update_workspace(ws, %{default_vision: "deepseek/deepseek-chat-v3"})

      {:ok, view, _html} = live(conn, ~p"/models?workspace_id=#{ws.id}")
      expanded = view |> element("#models-system-roles-toggle") |> render_click()
      assert expanded =~ "not marked Vision-capable"
    end

    test "workspace rail surfaces freshness badge when alerts exist", %{workspace: ws} do
      html =
        render_component(&Components.workspace_rail/1,
          workspaces: [ws],
          active_workspace: ws,
          active_thread: nil,
          github_user: %{authenticated: false, login: nil, source: nil},
          view_mode: :thread,
          freshness_count: 2
        )

      assert html =~ "rail-models-freshness-badge"
      assert html =~ "Settings (2 model updates available)"
    end
  end

  describe "#general channel hygiene and Workspace Todo polish" do
    test "#general uses planning chrome without spec buttons and is not duplicated in sidebar", %{
      conn: conn,
      workspace: ws
    } do
      {:ok, spec} =
        Threads.create_thread(ws, %{
          title: "OAuth PKCE",
          repo_path: hd(ws.repo_paths),
          thread_type: "spec"
        })

      {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/general")

      assert html =~ "Workspace planning"
      assert has_element?(view, "#composer-roles-trigger")
      view |> element("#composer-roles-trigger") |> render_click()
      assert render(view) =~ "Conversation"
      refute html =~ "Create spec.md"
      refute html =~ "Switch to Build"
      assert html =~ spec.slug

      # Pinned general entry exists once cleanly and is not duplicated in active threads or todo self-links
      assert html =~ "sidebar-general-link"
      {:ok, general} = Threads.ensure_general_thread(ws)

      refute has_element?(
               view,
               "#left-sidebar a[href='/workspaces/#{ws.id}/threads/#{general.id}']"
             )

      refute html =~ ~s(href="/workspaces/#{ws.id}/threads/#{general.id}")
    end

    test "inline quick-add and AI update undo work cleanly on todo.md", %{
      conn: conn,
      workspace: ws
    } do
      initial = "# Polish WS — Todo\n\n- [ ] Existing task\n"
      {:ok, _} = WorkspaceDocs.write_todo(ws, initial)

      {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/general")
      assert html =~ "1 open · 0 done"

      added = render_submit(view, "quick_add_workspace_todo", %{"text" => "Ship onboarding tour"})
      assert added =~ "Ship onboarding tour"
      assert added =~ "2 open · 0 done"
      assert WorkspaceDocs.read_todo(ws) =~ "- [ ] Ship onboarding tour"

      before_ai = WorkspaceDocs.read_todo(ws)

      render_submit(view, "ai_edit_workspace_todo", %{
        "instruction" => "Add load testing benchmark"
      })

      applied = render_click(view, "apply_todo_ai_proposal")
      assert applied =~ "todo-undo-banner"
      assert applied =~ "Undo update"
      assert WorkspaceDocs.read_todo(ws) =~ "Add load testing benchmark"

      reverted = render_click(view, "undo_workspace_todo")
      refute reverted =~ "todo-undo-banner"
      assert WorkspaceDocs.read_todo(ws) == before_ai
    end
  end

  describe "Research and Design TipTap composer parity" do
    test "Research and Design threads render ChatComposer hook, upload input, and Conversation picker",
         %{conn: conn, workspace: ws} do
      {:ok, research} =
        Threads.create_thread(ws, %{
          title: "Explore token refresh",
          thread_type: "research",
          repo_path: hd(ws.repo_paths)
        })

      {:ok, design} =
        Threads.create_thread(ws, %{
          title: "Redesign models table",
          thread_type: "design",
          repo_path: hd(ws.repo_paths)
        })

      {:ok, _rview, rhtml} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{research.id}")
      assert rhtml =~ ~s(phx-hook="ChatComposer")
      assert rhtml =~ "data-catalog="
      assert rhtml =~ "Attach"
      assert rhtml =~ "Conversation"

      {:ok, _dview, dhtml} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{design.id}")
      assert dhtml =~ ~s(phx-hook="ChatComposer")
      assert dhtml =~ "data-catalog="
      assert dhtml =~ "Attach"
    end
  end

  describe "Message reference chips, manual compaction trigger, and doc-edit proposals" do
    test "renders typed reference chips on chat messages and offers manual compaction on long threads",
         %{conn: conn, workspace: ws} do
      {:ok, thread} =
        Threads.create_thread(ws, %{
          title: "Billing sync",
          repo_path: hd(ws.repo_paths),
          thread_type: "spec"
        })

      for idx <- 1..14 do
        {:ok, _} =
          Threads.create_message(thread, %{
            role: if(rem(idx, 2) == 1, do: "user", else: "planner"),
            author: if(rem(idx, 2) == 1, do: "Ryan", else: "Conversation"),
            kind: "chat",
            body: "Discussion turn #{idx} about OAuth refresh tokens.",
            metadata:
              if(idx == 14,
                do: %{
                  "references" => %{
                    "repos" => ["web-app"],
                    "threads" => ["general"],
                    "skills" => ["code-search"]
                  }
                },
                else: %{}
              )
          })
      end

      {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

      assert html =~ "@web-app"
      assert html =~ "#general"
      assert html =~ "/code-search"
      assert html =~ "thread-compact-trigger-banner"
      assert html =~ "Compact context"

      compacted = render_click(view, "compact_thread_now")
      assert compacted =~ "thread-compaction-banner"
      assert compacted =~ "Refresh summary"
    end

    # mix test --only workspace_edits test/factory_harness_ui/ux_polish_test.exs
    @tag :workspace_edits
    test "chat stages document edits for review and retries a missing recipe without losing the card",
         %{conn: conn, workspace: ws} do
      todo = "# Todo\n\n- [ ] Baseline\n"
      recipe = "FROM debian:bookworm-slim\n"
      {:ok, _} = WorkspaceDocs.write_todo(ws, todo)
      {:ok, thread} = Threads.create_thread(ws, %{title: "Infra planning", thread_type: "spec"})
      path = ~p"/workspaces/#{ws.id}/threads/#{thread.id}"
      {:ok, view, _} = live(conn, path)

      render_submit(view, "send_message", %{
        "composer" => %{"body" => "Add Redis migration to todo.md"}
      })

      [_, card] = Threads.list_messages(thread.id)
      assert card.metadata["kind"] == "edit_todo"
      render_click(view, "accept_action_proposal", %{"id" => to_string(card.id)})
      assert_patch(view, ~p"/workspaces/#{ws.id}/general")
      assert WorkspaceDocs.read_todo(ws) == todo
      render_click(view, "apply_todo_ai_proposal")
      assert WorkspaceDocs.read_todo(ws) =~ "Redis migration"

      {:ok, env_view, _} = live(conn, path)

      render_submit(env_view, "send_message", %{
        "composer" => %{"body" => "Install ffmpeg in the Containerfile"}
      })

      card = List.last(Threads.list_messages(thread.id))
      assert card.metadata["kind"] == "edit_containerfile"
      params = %{"id" => to_string(card.id)}
      render_click(env_view, "accept_action_proposal", params)
      assert Threads.Proposal.pending(thread, card.id)
      assert {:error, :not_found} = WorkspaceDocs.read_containerfile(ws)

      {:ok, _} = WorkspaceDocs.write_containerfile(ws, recipe)
      render_click(env_view, "accept_action_proposal", params)
      assert_patch(env_view, ~p"/workspaces/#{ws.id}/environment")
      refute Threads.Proposal.pending(thread, card.id)
      assert {:ok, ^recipe} = WorkspaceDocs.read_containerfile(ws)
      render_click(env_view, "apply_containerfile_proposal")
      assert {:ok, updated} = WorkspaceDocs.read_containerfile(ws)
      assert updated =~ "ffmpeg"
    end

    # mix test --only workspace_edits test/factory_harness_ui/ux_polish_test.exs
    @tag :workspace_edits
    test "old undo events preserve later checklist and recipe edits", %{conn: conn, workspace: ws} do
      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/general")
      render_submit(view, "ai_edit_workspace_todo", %{"instruction" => "Test billing"})
      render_click(view, "apply_todo_ai_proposal")
      render_submit(view, "quick_add_workspace_todo", %{"text" => "Ship billing"})
      render_click(view, "undo_workspace_todo")
      assert WorkspaceDocs.read_todo(ws) =~ "Ship billing"

      {:ok, _} = WorkspaceDocs.write_containerfile(ws, "FROM scratch\n")
      {:ok, env, _} = live(conn, ~p"/workspaces/#{ws.id}/environment")
      render_submit(env, "refine_workspace_containerfile", %{"instruction" => "Install jq"})
      render_click(env, "apply_containerfile_proposal")
      saved = "FROM alpine\n"
      render_submit(env, "save_workspace_containerfile", %{"content" => saved})
      render_click(env, "undo_workspace_containerfile")
      assert {:ok, ^saved} = WorkspaceDocs.read_containerfile(ws)
    end
  end

  describe "/environment manifest provenance, undo, and /accounts gateway guidance" do
    test "/environment displays per-repo manifests and supports undoing AI Containerfile updates",
         %{conn: conn, workspace: ws} do
      initial = "FROM debian:bookworm-slim\nRUN apt-get update\n"
      {:ok, _} = WorkspaceDocs.write_containerfile(ws, initial)

      {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/environment")
      assert html =~ "web-app"
      assert html =~ "mix.exs"
      assert html =~ "harness-core"
      assert html =~ "Cargo.toml"

      render_submit(view, "refine_workspace_containerfile", %{
        "instruction" => "Install ripgrep and jq"
      })

      applied = render_click(view, "apply_containerfile_proposal")
      assert applied =~ "container-undo-banner"
      assert applied =~ "Undo update"

      reverted = render_click(view, "undo_workspace_containerfile")
      refute reverted =~ "container-undo-banner"
      assert {:ok, ^initial} = WorkspaceDocs.read_containerfile(ws)
    end

    test "/accounts clearly labels OpenRouter and OpenCode Go gateway tiers", %{
      conn: conn,
      workspace: ws
    } do
      {:ok, view, _html} = live(conn, ~p"/accounts?workspace_id=#{ws.id}")
      html = render_async(view)
      assert html =~ "Primary gateway"
      assert html =~ "Low-cost gateway"
    end
  end
end
