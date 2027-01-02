defmodule FactoryHarnessUi.EmojisTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{Emojis, Workspaces}
  alias FactoryHarnessUi.Emojis.CustomEmoji

  @valid_png <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, "IHDR",
               0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00>>
  @valid_jpeg <<0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, "JFIF", 0x00, 0x01, 0x01>>
  @valid_gif <<"GIF89a", 0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00>>
  @valid_webp <<"RIFF", 0x1A, 0x00, 0x00, 0x00, "WEBP", "VP8 ", 0x00, 0x00, 0x00, 0x00>>

  setup do
    tmp = Path.join(System.tmp_dir!(), "pal_emojis_test_#{System.unique_integer([:positive])}")
    repo_dir = Path.join(tmp, "repo")
    File.mkdir_p!(repo_dir)
    old_state = Application.get_env(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, Path.join(tmp, "state"))

    on_exit(fn ->
      if old_state,
        do: Application.put_env(:factory_harness_ui, :state_dir, old_state),
        else: Application.delete_env(:factory_harness_ui, :state_dir)

      File.rm_rf!(tmp)
    end)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Emoji WS", repo_paths: [repo_dir]})
    %{ws: ws, tmp: tmp, repo_dir: repo_dir}
  end

  describe "curated standard catalog and search" do
    test "provides ~200+ emojis across all 7 Slack categories and required shortcodes" do
      assert Emojis.categories() == [
               "Quick",
               "Smileys",
               "Gestures",
               "Dev & Work",
               "Objects",
               "Symbols",
               "Celebration"
             ]

      catalog = Emojis.catalog()
      assert length(catalog) >= 190
      assert length(Emojis.quick_emojis()) >= 15

      for cat <- Emojis.categories() do
        assert length(Emojis.by_category(cat)) > 0, "expected emojis in #{cat}"
      end

      for sc <- ~w(rocket +1 thumbsup fire eyes tada white_check_mark 100 sparkles bug ship
                   pray thinking_face raised_hands heart warning zap wrench bulb mag clap
                   wave party_popper check x memo lock key link chart_with_upwards_trend) do
        assert {:unicode, emoji} = Emojis.lookup_shortcode(sc),
               "expected shortcode :#{sc}: in catalog"

        assert is_binary(emoji) and emoji != ""
      end
    end

    test "lookup_shortcode handles optional colons, case-insensitivity, and unknown codes" do
      assert {:unicode, "🚀"} = Emojis.lookup_shortcode("rocket")
      assert {:unicode, "🚀"} = Emojis.lookup_shortcode(":ROCKET:")
      assert {:unicode, "👍"} = Emojis.lookup_shortcode("thumbsup")
      assert {:unicode, "🎉"} = Emojis.lookup_shortcode("party_popper")
      assert :error = Emojis.lookup_shortcode("definitely_not_a_real_shortcode")
      assert :error = Emojis.lookup_shortcode("")
    end

    test "search finds standard and custom emojis by shortcode, alias, and keyword" do
      results = Emojis.search("rocket")
      assert Enum.any?(results, &(&1.shortcode == "rocket" and &1.emoji == "🚀"))

      alias_results = Emojis.search("thumbsup")
      assert Enum.any?(alias_results, &(&1.shortcode == "+1" and &1.emoji == "👍"))

      keyword_results = Emojis.search("deploy")
      assert Enum.any?(keyword_results, &(&1.shortcode in ["rocket", "ship"]))
    end
  end

  describe "reaction validation" do
    test "valid_reaction_token? accepts standard Unicode emojis and custom tokens, rejects unsafe inputs" do
      for good <- ["👍", "🚀", "🔥", "💯", "🧑‍💻", "🦀", "❤️", ":shipit:", ":a_b-1:"] do
        assert Emojis.valid_reaction_token?(good), "expected valid token #{inspect(good)}"
      end

      for bad <- [
            "",
            "hello",
            "👍 ",
            "a/b",
            "👍/evil",
            "<script>",
            ":BadUpper:",
            ":has space:",
            ":_starts_underscore:",
            ":" <> String.duplicate("a", 33) <> ":",
            String.duplicate("🚀", 10),
            "👍\n",
            nil,
            123
          ] do
        refute Emojis.valid_reaction_token?(bad), "expected invalid token #{inspect(bad)}"
      end
    end

    test "valid_reaction_emoji? checks custom emoji membership against workspace", %{ws: ws} do
      assert Emojis.valid_reaction_emoji?("🚀", ws.id)
      refute Emojis.valid_reaction_emoji?(":shipit:", ws.id)

      {:ok, ce} =
        Emojis.create_custom_emoji(ws, %{
          shortcode: "shipit",
          filename: "shipit.png",
          content_type: "image/png",
          bytes: @valid_png
        })

      assert Emojis.valid_reaction_emoji?(":shipit:", ws.id)
      assert Emojis.valid_reaction_emoji?(":shipit:", [ce])
      assert Emojis.valid_reaction_emoji?(":shipit:", %{"shipit" => ce})
      refute Emojis.valid_reaction_emoji?(":unknown:", [ce])
    end
  end

  describe "custom workspace emojis CRUD and security" do
    test "creates, lists, looks up, reads bytes, broadcasts PubSub, and deletes custom emojis", %{
      ws: ws
    } do
      Workspaces.subscribe(ws.id)

      assert {:ok, %CustomEmoji{} = ce} =
               Emojis.create_custom_emoji(ws, %{
                 shortcode: ":Ship_It:",
                 filename: "shipit.png",
                 content_type: "image/png",
                 bytes: @valid_png,
                 created_by: "Ryan"
               })

      ws_id = ws.id
      assert_receive {:custom_emojis_updated, ^ws_id}

      assert ce.shortcode == "shipit" |> Kernel.<>("") or ce.shortcode == "ship_it"
      assert ce.shortcode == "ship_it"
      assert ce.content_type == "image/png"
      assert ce.byte_size == byte_size(@valid_png)

      assert [^ce] = Emojis.list_custom_emojis(ws.id)
      assert {:custom, ^ce} = Emojis.lookup_shortcode("ship_it", ws.id)
      assert {:ok, @valid_png} = Emojis.read_custom_emoji_bytes(ce)

      # Search includes workspace custom emoji
      assert [%{kind: :custom, shortcode: "ship_it"} | _] = Emojis.search("ship_it", [ce])

      # Duplicate shortcode in same workspace fails and leaves no orphan
      assert {:error, %Ecto.Changeset{}} =
               Emojis.create_custom_emoji(ws, %{
                 shortcode: "ship_it",
                 filename: "dup.png",
                 content_type: "image/png",
                 bytes: @valid_png
               })

      assert {:ok, _deleted} = Emojis.delete_custom_emoji(ws.id, ce.id)
      assert_receive {:custom_emojis_updated, ^ws_id}
      assert Emojis.list_custom_emojis(ws.id) == []
      assert {:error, :file_missing} = Emojis.read_custom_emoji_bytes(ce)
    end

    test "accepts PNG, JPEG, GIF, and WebP raster formats", %{ws: ws} do
      cases = [
        {"png_one", "a.png", "image/png", @valid_png},
        {"jpg_one", "a.jpg", "image/jpeg", @valid_jpeg},
        {"gif_one", "a.gif", "image/gif", @valid_gif},
        {"webp_one", "a.webp", "image/webp", @valid_webp}
      ]

      for {sc, fname, mime, bytes} <- cases do
        assert {:ok, ce} =
                 Emojis.create_custom_emoji(ws, %{
                   shortcode: sc,
                   filename: fname,
                   content_type: mime,
                   bytes: bytes
                 })

        assert ce.content_type == mime
        assert {:ok, ^bytes} = Emojis.read_custom_emoji_bytes(ce)
      end
    end

    test "rejects SVG, HTML, mismatched magic bytes, empty files, oversized files, and invalid shortcodes",
         %{ws: ws} do
      svg = ~s|<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>|

      # Explicit SVG
      assert {:error, :unsupported_image_format} =
               Emojis.create_custom_emoji(ws, %{
                 shortcode: "xss",
                 filename: "xss.svg",
                 content_type: "image/svg+xml",
                 bytes: svg
               })

      # SVG spoofed as image/png
      assert {:error, :unsupported_image_format} =
               Emojis.create_custom_emoji(ws, %{
                 shortcode: "xss2",
                 filename: "xss.png",
                 content_type: "image/png",
                 bytes: svg
               })

      # Valid PNG bytes declared as image/gif -> mismatch
      assert {:error, :content_type_mismatch} =
               Emojis.create_custom_emoji(ws, %{
                 shortcode: "mismatch",
                 filename: "a.gif",
                 content_type: "image/gif",
                 bytes: @valid_png
               })

      # Empty file
      assert {:error, :empty_file} =
               Emojis.create_custom_emoji(ws, %{
                 shortcode: "empty",
                 filename: "a.png",
                 content_type: "image/png",
                 bytes: <<>>
               })

      # Oversized > 512 KB
      oversized = @valid_png <> :binary.copy(<<0>>, 512 * 1024)

      assert {:error, :file_too_large} =
               Emojis.create_custom_emoji(ws, %{
                 shortcode: "huge",
                 filename: "huge.png",
                 content_type: "image/png",
                 bytes: oversized
               })

      # Bad shortcodes
      for bad_sc <- ["", "_bad", "-bad", "has space", "bad!char", String.duplicate("a", 33)] do
        assert {:error, :invalid_shortcode} =
                 Emojis.create_custom_emoji(ws, %{
                   shortcode: bad_sc,
                   filename: "a.png",
                   content_type: "image/png",
                   bytes: @valid_png
                 })
      end
    end

    test "blocks path traversal when reading custom emoji bytes" do
      bad = %CustomEmoji{storage_path: "../../etc/passwd", content_type: "image/png"}
      assert {:error, :invalid_path} = Emojis.read_custom_emoji_bytes(bad)
    end
  end
end
