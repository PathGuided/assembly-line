defmodule FactoryHarnessUi.Design.LibraryTest do
  use ExUnit.Case, async: false
  alias FactoryHarnessUi.Design.{BrandFonts, Components, ElementChips, References, Skills}

  @moduletag :tmp_dir
  setup %{tmp_dir: root} do
    old = Application.fetch_env(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, root)

    on_exit(fn ->
      case old do
        {:ok, value} -> Application.put_env(:factory_harness_ui, :state_dir, value)
        :error -> Application.delete_env(:factory_harness_ui, :state_dir)
      end

      File.rm_rf!(root)
    end)
  end

  # mix test --only design_raster test/factory_harness_ui/design/library_test.exs
  @tag :design_raster
  test "only accepts matching image signatures with nonzero intrinsic size and no overwrite", %{
    tmp_dir: root
  } do
    png = <<137, "PNG", 13, 10, 26, 10, 13::32, "IHDR", 5::32, 1::32>>
    jpg = <<255, 216, 255, 192, 8::16, 8, 1::16, 1::16, 1>>
    webp = <<"RIFF", 32::little-32, "WEBPVP8X", 10::little-32, 0::80>>

    assert {:error, :invalid_image} =
             References.upload(
               root,
               "zero.png",
               <<137, "PNG", 13, 10, 26, 10, 13::32, "IHDR", 0::32, 1::32>>
             )

    assert {:error, :invalid_image} = References.upload(root, "wrong.jpg", png)
    assert {:error, :invalid_image} = References.upload(root, "../escape.png", png)
    assert {:ok, _} = References.upload(root, "photo.JPG", jpg)
    assert {:ok, _} = References.upload(root, "header.webp", webp)
    assert {:ok, _} = References.upload(root, "cover.png", png)
    assert {:error, :eexist} = References.upload(root, "cover.png", png)
    for i <- 1..9, do: assert({:ok, _} = References.upload(root, "extra-#{i}.png", png))
    assert {:error, :full} = References.upload(root, "last.png", png)
    {:ok, ref} = References.get(root, "cover.png")
    File.write!(ref.path, "edited")
    assert {:error, :conflict} = References.delete(root, ref.name, ref.sha256)
  end

  # mix test --only design_assets test/factory_harness_ui/design/library_test.exs
  @tag :design_assets
  test "confines font and image folders and rejects a mismatched font signature", %{tmp_dir: root} do
    File.ln_s!(root, Path.join(root, "references"))
    assert [] = References.list(root)

    assert {:error, :unavailable} =
             References.upload(
               root,
               "file.jpg",
               <<255, 216, 255, 192, 8::16, 8, 1::16, 1::16, 1>>
             )

    assert {:error, :invalid_font} = BrandFonts.upload(1, "book.woff", "OTTOdata")
    assert {:ok, path} = BrandFonts.upload(1, "Book.woff2", "wOF2data")
    assert {:ok, ^path} = BrandFonts.path(1, "book.woff2")
    assert {:error, _} = BrandFonts.path(2, "book.woff2")
    assert {:error, _} = BrandFonts.path(1, "../book.woff2")

    for i <- 1..15 do
      assert {:ok, _} = BrandFonts.upload(1, "face-#{i}.otf", "OTTOdata")
    end

    assert {:error, :full} = BrandFonts.upload(1, "extra.otf", "OTTOdata")
  end

  # mix test --only design_components test/factory_harness_ui/design/library_test.exs
  @tag :design_components
  test "persists sanitized fragments and reuse metadata, refusing stale deletion" do
    html = ~s(<button onclick='bad'>Buy</button><script>alert</script>)
    assert :ok = Components.save(1, "purchase", html, reuse: "Buttons.buy/1", system_id: 4)
    assert {:ok, item} = Components.get(1, "purchase")
    assert item.html == "<button>Buy</button>"

    assert [%{slug: "purchase", reuse: "Buttons.buy/1", system_id: 4}] =
             Components.reuse_targets(1)

    assert {:error, _} = Components.get(2, "purchase")
    assert {:error, :conflict} = Components.delete(1, "purchase", "stale")
    assert :ok = Components.delete(1, "purchase", item.sha256)
    assert [] = Components.list(1)
  end

  # mix test --only design_context test/factory_harness_ui/design/library_test.exs
  @tag :design_context
  test "keeps descriptors bounded and excludes symlinked local skills", %{tmp_dir: root} do
    target = %{
      "tag" => "button",
      "dom_id" => "save",
      "classes" => ["primary"],
      "text_prefix" => "Save",
      "body_path" => [0, 1],
      "box" => [0, 0, 20, 40]
    }

    assert {:ok, %{dom_id: "save"}} = ElementChips.normalize(target)
    assert :error = ElementChips.normalize(Map.put(target, "box", [0, 1, 2, 10001]))

    assert :error =
             ElementChips.normalize(Map.put(target, "text_prefix", String.duplicate("a", 481)))

    folder = Path.join(root, ".agents/skills")
    File.mkdir_p!(Path.join(folder, "local-design-test"))
    File.write!(Path.join(folder, "local-design-test/SKILL.md"), "Test")
    File.ln_s!(Path.join(folder, "local-design-test"), Path.join(folder, "symlink-design-test"))
    skills = Skills.catalog(%{workspace_id: 1, repo_path: root})
    assert Enum.any?(skills, &(&1.slug == "local-design-test"))
    refute Enum.any?(skills, &(&1.slug == "symlink-design-test"))
  end
end
