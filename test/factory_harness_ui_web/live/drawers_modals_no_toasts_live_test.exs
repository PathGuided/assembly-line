defmodule FactoryHarnessUiWeb.DrawersModalsNoToastsLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{SpecFiles, Threads, Workspaces}

  setup do
    tmp = Path.join(System.tmp_dir!(), "pal_drawers_modals_#{System.unique_integer([:positive])}")
    repo_dir = Path.join(tmp, "factory-ui")
    File.mkdir_p!(repo_dir)
    old_state = Application.get_env(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, Path.join(tmp, "state"))

    on_exit(fn ->
      if old_state,
        do: Application.put_env(:factory_harness_ui, :state_dir, old_state),
        else: Application.delete_env(:factory_harness_ui, :state_dir)

      File.rm_rf!(tmp)
    end)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Factory UI", repo_paths: [repo_dir]})
    %{ws: ws, repo_dir: repo_dir}
  end

  test "spec.md drawer uses seam-aligned 52px/40px chrome, sticky bottom save bar, stateful buttons, and zero floating toasts",
       %{conn: conn, ws: ws, repo_dir: repo_dir} do
    {:ok, thread} = Threads.create_thread(ws, %{title: "App voice", repo_path: repo_dir})
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# App voice\n\nSpeak summaries.\n")

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Zero floating toasts anywhere in the rendered page
    refute html =~ "fh-flash-group"
    refute html =~ "toast-top"
    refute html =~ "fixed right-4 top-4"

    # Open spec.md drawer from the header bookmark strip
    view
    |> element("header button[phx-click='open_file'][phx-value-filename='spec.md']")
    |> render_click()

    assert has_element?(view, "#right-sidebar header.h-\\[52px\\]")
    assert has_element?(view, "#sidebar-file-save-state", "Saved")
    refute has_element?(view, "#sidebar-file-save-footer")

    # Switch to Edit Markdown and modify content -> sticky Save footer appears cleanly at bottom
    view |> element("#right-sidebar button[phx-click='switch_to_edit']") |> render_click()

    view
    |> form("#spec-file-editor-form", %{"file" => %{"content" => "# App voice\n\nUpdated.\n"}})
    |> render_change()

    assert has_element?(view, "#sidebar-file-save-state", "Unsaved changes")
    assert has_element?(view, "#sidebar-file-save-footer")
    assert has_element?(view, "#sidebar-file-save-footer button[phx-disable-with='Saving…']", "Save changes")

    # Clicking Discard opens frosted discard confirmation with distinct destructive styling
    view |> element("#sidebar-file-save-footer button[phx-click='discard_file_edits']") |> render_click()
    assert has_element?(view, "#discard-confirmation.backdrop-blur-\\[2px\\]")
    assert has_element?(view, "#discard-confirm.bg-error-bg.text-error-fg[phx-disable-with='Discarding…']")
    assert has_element?(view, "#discard-cancel", "Keep editing")

    # Keep editing -> save changes -> settles to inline Saved state with zero floating toast
    view |> element("#discard-cancel") |> render_click()
    view |> form("#spec-file-editor-form") |> render_submit()

    saved_html = render(view)
    assert has_element?(view, "#sidebar-file-save-state", "Saved")
    refute has_element?(view, "#sidebar-file-save-footer")
    refute saved_html =~ "fh-flash-group"
    refute saved_html =~ "flash-info"
    refute saved_html =~ "toast-top"
  end

  test "create workspace modal has frosted backdrop, 52px header, and stateful submit button", %{
    conn: conn,
    ws: ws,
    repo_dir: repo_dir
  } do
    {:ok, thread} = Threads.create_thread(ws, %{title: "Modal test", repo_path: repo_dir})
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    view |> element("button[phx-click='open_workspace_modal']") |> render_click()

    assert has_element?(view, "#create-workspace-modal.backdrop-blur-\\[2px\\]")
    assert has_element?(view, "#modal-workspace-form button[type='submit'][phx-disable-with='Creating…']", "Create workspace")
  end

  test "CoreComponents.flash renders no floating toast overlays for info or error" do
    info_html =
      render_component(&FactoryHarnessUiWeb.CoreComponents.flash/1,
        kind: :info,
        flash: %{"info" => "Saved spec.md"}
      )

    assert info_html =~ "sr-only"
    refute info_html =~ "toast"
    refute info_html =~ "fixed"

    error_html =
      render_component(&FactoryHarnessUiWeb.CoreComponents.flash/1,
        kind: :error,
        flash: %{"error" => "Could not save file."}
      )

    assert error_html =~ "Could not save file."
    assert error_html =~ "border-l-[3px]"
    refute error_html =~ "toast"
    refute error_html =~ "fixed"
  end
end
