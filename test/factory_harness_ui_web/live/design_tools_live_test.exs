defmodule FactoryHarnessUiWeb.DesignToolsLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias FactoryHarnessUi.{Threads, Workspaces}
  alias FactoryHarnessUi.Design.Revisions

  @moduletag :tmp_dir
  @html "<!doctype html><body><button id=\"go\" class=\"p-2\">Save</button></body>"
  setup %{tmp_dir: dir, conn: conn} = context do
    old = Application.fetch_env(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, Path.join(dir, "state"))

    on_exit(fn ->
      case old do
        {:ok, value} -> Application.put_env(:factory_harness_ui, :state_dir, value)
        :error -> Application.delete_env(:factory_harness_ui, :state_dir)
      end

      File.rm_rf!(dir)
    end)

    repo = Path.join(dir, "repo")
    File.mkdir!(repo)
    design = Path.join(dir, "design")
    File.mkdir_p!(Path.join(design, "screens"))
    html = Map.get(context, :screen_html, @html)
    for id <- ~w(home billing), do: File.write!(Path.join(design, "screens/#{id}.html"), html)
    if context[:theme], do: File.write!(Path.join(design, "theme.css"), context.theme)
    {:ok, workspace} = Workspaces.create_workspace(%{name: "Shop", repo_paths: [repo]})

    {:ok, thread} =
      Threads.create_thread(workspace, %{
        title: "Checkout",
        thread_type: "design",
        design_package_path: design,
        repo_path: repo
      })

    {:ok, view, _} = live(conn, "/workspaces/#{workspace.id}/threads/#{thread.id}")
    render_click(view, :studio_expand, %{})
    %{view: view, thread: thread, design: design, tools: element(view, "#tools-#{thread.id}")}
  end

  defp activate(view) do
    element(view, "button[phx-click=focus][phx-value-id=home]") |> render_click()
    element(view, "button[phx-click=tool_mode][phx-value-mode=edit]") |> render_click()
    render(view)
  end

  defp select(tools, digest) do
    target = %{
      tag: "button",
      body_path: [0],
      dom_id: "go",
      classes: ["p-2"],
      text_prefix: "Save",
      box: [0, 0, 800, 1200]
    }

    render_hook(tools, "tool_target", %{kind: "select", digest: digest, data: %{target: target}})
  end

  @snippet String.replace(
             @html,
             "Save",
             ~s(<span class="bg-[#102131] dark:text-[#102131]">Save</span>)
           )
  @tag screen_html: @snippet,
       theme: "@theme { --color-ink: #102131; } .dark { --color-ink: #24222a; }"
  test "component Snap preserves a dark color that only matches the light theme", %{
    view: view,
    tools: tools
  } do
    activate(view)
    select(tools, Revisions.digest(@snippet))
    element(view, "button[phx-click=tool_snippet]") |> render_click()
    element(view, "button[phx-click=tool_snap]") |> render_click()
    assert has_element?(view, "form[phx-submit=tool_save] pre", "bg-ink dark:text-[#102131]")
    refute has_element?(view, "button[phx-click=tool_snap]")
  end

  # mix test --only visual_batch test/factory_harness_ui_web/live/design_tools_live_test.exs
  @tag :visual_batch
  test "requires batch confirmation, applies matching changes and undoes across both screens",
       %{view: view, tools: tools, design: design} do
    element(view, "input[phx-click=select][phx-value-id=billing]") |> render_click()
    activate(view)
    select(tools, Revisions.digest(@html))
    render_hook(tools, "tool_class", %{token: "p-4"})
    assert File.read!(Path.join(design, "screens/home.html")) == @html
    element(view, "button[phx-click=tool_apply]") |> render_click()
    render(view)

    for screen <- ~w(home billing) do
      assert File.read!(Path.join(design, "screens/#{screen}.html")) ==
               String.replace(@html, "p-2", "p-4")
    end

    render_click(view, :studio_undo, %{})

    for screen <- ~w(home billing),
        do: assert(File.read!(Path.join(design, "screens/#{screen}.html")) == @html)
  end

  # mix test --only visual_stale test/factory_harness_ui_web/live/design_tools_live_test.exs
  @tag :visual_stale
  test "stale frame proposals and external edits cannot overwrite screen bytes", %{
    view: view,
    tools: tools,
    design: design
  } do
    activate(view)
    path = Path.join(design, "screens/home.html")
    select(tools, "old")
    render_hook(tools, "tool_class", %{token: "p-4"})
    assert File.read!(path) == @html
    select(tools, Revisions.digest(@html))
    File.write!(path, "Updated outside")
    render_hook(tools, "tool_class", %{token: "p-4"})
    assert File.read!(path) == "Updated outside"
  end

  # mix test --only design_reference_upload test/factory_harness_ui_web/live/design_tools_live_test.exs
  @tag :design_reference_upload
  test "uploads through the nested stage to the linked package", %{
    view: view,
    thread: thread,
    design: design
  } do
    view |> element("button[phx-value-name=references]") |> render_click()
    bytes = <<137, "PNG", 13, 10, 26, 10, 13::32, "IHDR", 5::32, 1::32>>
    selector = "#tools-#{thread.id}-upload-references"

    file =
      file_input(view, selector, :reference, [
        %{name: "sample.png", type: "image/png", content: bytes}
      ])

    render_upload(file, "sample.png")
    view |> form(selector) |> render_submit()
    assert File.read!(Path.join(design, "references/sample.png")) == bytes
  end
end
