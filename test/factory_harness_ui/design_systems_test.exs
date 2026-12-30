defmodule FactoryHarnessUi.DesignSystemsTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{DesignArtifacts, DesignSystems, Threads, Workspaces}
  alias FactoryHarnessUi.Design.{ThemeTokens, DesignTokens}

  @moduletag :tmp_dir
  setup %{tmp_dir: root} do
    on_exit(fn -> File.rm_rf!(root) end)
    repo = Path.join(root, "repo")
    File.mkdir!(repo)
    previous = Application.fetch_env!(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, Path.join(root, "state"))
    on_exit(fn -> Application.put_env(:factory_harness_ui, :state_dir, previous) end)

    {:ok, workspace} = Workspaces.create_workspace(%{name: "Studio", repo_paths: [repo]})
    %{repo: repo, workspace: workspace}
  end

  # mix test --only system_tokens test/factory_harness_ui/design_systems_test.exs
  @tag :system_tokens
  test "scaffolds a package once and reads a combined CSS and HTML palette", %{
    workspace: workspace
  } do
    attrs = %{
      slug: "editorial",
      title: "Editorial",
      design_type: :system,
      design_system: "reference"
    }

    assert {:ok, dir} = DesignArtifacts.scaffold_package(workspace, attrs)
    assert {:error, :eexist} = DesignArtifacts.scaffold_package(workspace, attrs)

    assert {:error, :forbidden} =
             DesignArtifacts.scaffold_package(workspace, %{slug: "../outside"})

    File.write!(Path.join(dir, "theme.css"), """
    :root { --pine: #175e53; }
    @theme { --color-brand: var(--pine); --font-body: "Public Sans", sans-serif; }
    .dark { --color-brand: #eee; }
    """)

    File.write!(Path.join(dir, "screens/list.html"), """
    <style type="text/tailwindcss">@theme { --radius-panel: 6px; }</style>
    <script>const source = '<style>:root { --hidden: 1; }</style>'</script>
    """)

    package = DesignArtifacts.inspect_package(dir)
    assert package.design_type == :system
    assert package.design_system == "reference"
    assert package.theme.primary_font == "Public Sans"
    assert package.theme.dark == %{"--color-brand" => "#eee"}
    assert package.theme.light["--radius-panel"] == "6px"
    refute package.theme.light["--hidden"]

    assert [%{token: "brand", preview_color: "#175e53", source: :design_system} | _] =
             package.palette.colors

    assert [%{class: "rounded-panel", source: :design_system} | _] = package.palette.radii
  end

  # mix test --only system_binding test/factory_harness_ui/design_systems_test.exs
  @tag :system_binding
  test "resolves overrides in order, denies cross-workspace bindings and clears deleted systems",
       %{workspace: ws, repo: repo} do
    File.write!(Path.join(repo, "DESIGN.md"), "Only approved colors")
    attrs = %{source_kind: "repo_paths", repo_path: repo, artifact_paths: ["DESIGN.md"]}
    {:ok, base} = DesignSystems.create(ws, Map.put(attrs, :name, "Base"))
    {:ok, special} = DesignSystems.create(ws, Map.put(attrs, :name, "Special"))
    {:ok, thread} = Threads.create_thread(ws, %{thread_type: "design", title: "Test"})
    {:ok, other} = Workspaces.create_workspace(%{name: "Other", repo_paths: [repo]})
    {:ok, foreign} = DesignSystems.create(other, Map.put(attrs, :name, "Base"))
    assert {:error, :invalid_system} = DesignSystems.assign_system(ws, nil, foreign.id)
    assert {:error, _} = DesignSystems.bind_thread(thread, foreign.id)
    {:ok, _} = DesignSystems.assign_system(ws, nil, base.id)
    assert DesignSystems.resolve(thread).id == base.id
    {:ok, _} = DesignSystems.assign_system(ws, repo, special.id)
    assert DesignSystems.resolve(thread).id == special.id
    {:ok, thread} = DesignSystems.bind_thread(thread, base.id)
    assert DesignSystems.resolve(thread).id == base.id
    assert {:ok, _} = DesignSystems.delete(base)
    assert is_nil(Threads.get_thread!(thread.id).design_system_id)
    assert is_nil(Workspaces.get_workspace!(ws.id).default_design_system_id)
    assert DesignSystems.resolve(thread).id == special.id
    assert {:ok, _} = DesignSystems.delete(special)
    assert Workspaces.get_workspace!(ws.id).repo_design_system_map == %{}
    assert File.exists?(Path.join(repo, "DESIGN.md"))
  end

  # mix test --only system_bundle test/factory_harness_ui/design_systems_test.exs
  @tag :system_bundle
  test "repository bundles confine links, guides and prompt context to selected files", %{
    repo: repo,
    workspace: ws,
    tmp_dir: root
  } do
    File.write!(Path.join(repo, "sample.html"), "<main>Demo</main>")
    File.write!(Path.join(repo, "sample.md"), "Unselected")
    File.write!(Path.join(repo, "README.md"), "Reference content")
    hidden = Path.join(root, "private.md")
    File.write!(hidden, "Outside")
    File.ln_s!(hidden, Path.join(repo, "link.md"))

    for rel <- ["../private.md", "link.md", ".secret.md", "/private.md", "source.ex"] do
      refute DesignArtifacts.inspect_repo_bundle(repo, ["README.md", rel]).valid?
    end

    {:ok, system} =
      DesignSystems.create(ws, %{
        name: "Library",
        source_kind: "repo_paths",
        repo_path: repo,
        artifact_paths: ["sample.html", "README.md"]
      })

    assert %{valid?: true, screens: [%{md_rel: nil}], theme: %{token_count: 0}} =
             DesignSystems.inspect_system(system)

    assert {:error, :forbidden} = DesignSystems.resolve_asset_path(system, "sample.md")

    context =
      DesignSystems.prompt_context(%{
        workspace_id: ws.id,
        repo_path: repo,
        design_system_id: system.id
      })

    assert context =~ "Reference content"
    assert context =~ "sample.html"
    refute context =~ "sample.md"
    refute context =~ "Unselected"
  end

  # mix test --only system_preview test/factory_harness_ui/design_systems_test.exs
  @tag :system_preview
  test "preview mode rewrites only the document root and managed style, filtering unsafe tokens" do
    theme =
      ThemeTokens.extract_theme_bundle("""
      @theme { --color-paper: #fff; --font-bad: url("font.woff"); }
      [data-theme="dark"] { --color-paper: #111; }
      """)

    assert theme.light == %{"--color-paper" => "#fff"}
    refute DesignTokens.valid_preview_color?("red; color: blue")

    source =
      ~s(<html class="page"><head></head><body><!-- <html> --><script>"<html>"</script></body></html>)

    assert ThemeTokens.rewrite_preview_html(source, :source, theme) == source
    dark = ThemeTokens.rewrite_preview_html(source, "dark", theme)
    assert dark =~ ~s(class="page dark" data-theme="dark")
    assert dark =~ "--color-paper: #111;"
    assert dark =~ ~s(<!-- <html> --><script>"<html>"</script>)
    assert ThemeTokens.rewrite_preview_html(dark, :dark, theme) == dark
    assert ThemeTokens.rewrite_preview_html(dark, :light, theme) =~ "--color-paper: #fff;"
    fragment = "<!doctype html><main>Component</main>"

    assert ThemeTokens.rewrite_preview_html(fragment, :dark, theme) =~
             ~s(<!doctype html><html class="dark" data-theme="dark">)

    assert ThemeTokens.export_tailwind_theme(%{name: "Theme"}, theme) =~ "@theme {"

    assert ThemeTokens.export_design_md(%{name: "Theme"}, theme, "Guide") =~
             "| `--color-paper` | `#fff` | `#111` |"
  end
end
