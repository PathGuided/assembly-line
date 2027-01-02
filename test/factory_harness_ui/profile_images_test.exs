defmodule FactoryHarnessUi.ProfileImagesTest do
  use FactoryHarnessUi.DataCase, async: false

  @moduletag :profile_image

  alias FactoryHarnessUi.{ProfileImages, Repo, Threads, Workspaces}
  alias FactoryHarnessUi.ProfileImages.ProfileImage

  defp white, do: String.duplicate("/", 49_152)
  defp zeros, do: String.duplicate("A", 49_152)

  defp fresh_id, do: Ecto.UUID.generate()

  test "save, identical re-save is a silent no-op, replace and remove publish once each" do
    a = fresh_id()
    b = fresh_id()
    assert :ok = ProfileImages.subscribe()

    assert {:ok, v1} = ProfileImages.put(a, white())
    assert ProfileImages.valid_id?(v1)
    assert_received {:profile_image_changed, ^a}
    assert {:ok, %{^a => ^v1}} = ProfileImages.versions([a, b, a, nil])
    refute_received {:profile_image_changed, _}

    assert {:ok, ^v1} = ProfileImages.put(a, white())
    refute_received {:profile_image_changed, _}

    assert {:ok, png} = ProfileImages.fetch(v1)
    assert binary_part(png, 0, 8) == <<137, 80, 78, 71, 13, 10, 26, 10>>
    assert png =~ "IHDR"

    assert {:ok, v2} = ProfileImages.put(a, zeros())
    assert v2 != v1
    assert_received {:profile_image_changed, ^a}
    assert {:error, :not_found} = ProfileImages.fetch(v1)

    assert {:ok, nil} = ProfileImages.remove(a)
    assert_received {:profile_image_changed, ^a}
    assert {:ok, nil} = ProfileImages.remove(a)
    refute_received {:profile_image_changed, _}
    assert {:ok, %{}} = ProfileImages.versions([a, b])
    assert {:error, :not_found} = ProfileImages.fetch(v2)

    assert {:ok, v3} = ProfileImages.put(a, white())
    assert_received {:profile_image_changed, ^a}
    assert {:ok, %{^a => ^v3}} = ProfileImages.versions([a, b])
  end

  test "invalid owner is forbidden before image validation; bad pixels are invalid_image" do
    assert {:error, :forbidden} = ProfileImages.put("bad", nil)
    assert {:error, :forbidden} = ProfileImages.put(nil, white())
    assert {:error, :forbidden} = ProfileImages.remove("BAD")
    assert {:error, :forbidden} = ProfileImages.remove(nil)

    a = fresh_id()
    assert {:error, :invalid_image} = ProfileImages.put(a, nil)
    assert {:error, :invalid_image} = ProfileImages.put(a, "")
    assert {:error, :invalid_image} = ProfileImages.put(a, " ")
    assert {:error, :invalid_image} = ProfileImages.put(a, "0")
    assert {:error, :invalid_image} = ProfileImages.put(a, String.duplicate("/", 49_151))
    assert {:error, :invalid_image} = ProfileImages.put(a, String.duplicate("/", 49_153))
    assert {:error, :invalid_image} = ProfileImages.put(a, String.duplicate("-", 49_152))
    assert {:error, :invalid_image} = ProfileImages.put(a, String.duplicate("/", 49_148) <> "=")
    assert {:ok, %{}} = ProfileImages.versions([a])
  end

  test "versions ignores invalid members and corrupt rows; corrupt rows are replaceable and removable" do
    a = fresh_id()

    {:ok, _} =
      %ProfileImage{}
      |> ProfileImage.changeset(%{profile_id: a, version: "bad", pixels: Base.decode64!(white())})
      |> Repo.insert()

    assert {:ok, %{}} = ProfileImages.versions([a, nil, "junk"])
    assert {:ok, %{}} = ProfileImages.versions(nil)
    assert {:ok, %{}} = ProfileImages.versions([])
    assert {:error, :not_found} = ProfileImages.fetch("bad")

    assert :ok = ProfileImages.subscribe()
    assert {:ok, v1} = ProfileImages.put(a, white())
    assert_received {:profile_image_changed, ^a}
    assert {:ok, %{^a => ^v1}} = ProfileImages.versions([a])
    assert {:ok, ^v1} = ProfileImages.put(a, white())
    refute_received {:profile_image_changed, _}

    # Corrupt the row again: still removable.
    row = Repo.get!(ProfileImage, a)

    {:ok, _} =
      row |> ProfileImage.changeset(%{version: "also-bad", pixels: "short"}) |> Repo.update()

    assert {:ok, %{}} = ProfileImages.versions([a])
    assert {:ok, nil} = ProfileImages.remove(a)
    assert {:ok, %{}} = ProfileImages.versions([a])
  end

  test "fetch rejects malformed versions before lookup" do
    assert {:error, :not_found} = ProfileImages.fetch("bad")
    assert {:error, :not_found} = ProfileImages.fetch(nil)
    assert {:error, :not_found} = ProfileImages.fetch("")
    assert {:error, :not_found} = ProfileImages.fetch(String.upcase(fresh_id()))
  end

  test "PNG reproduces all saved bytes" do
    a = fresh_id()
    # Non-uniform pixels: distinct corners and alpha.
    pixels =
      for _row <- 1..96, reduce: <<>> do
        acc ->
          acc <> String.duplicate(<<10, 20, 30, 40>>, 96)
      end

    base64 = Base.encode64(pixels)
    assert String.length(base64) == 49_152
    {:ok, v1} = ProfileImages.put(a, base64)
    {:ok, png} = ProfileImages.fetch(v1)

    assert binary_part(png, 0, 8) == <<137, 80, 78, 71, 13, 10, 26, 10>>
    # Walk chunks, inflate IDAT, strip per-row filter bytes.
    <<_sig::binary-size(8), chunks::binary>> = png

    inflate_chunks(chunks, <<>>)
    |> then(&inflate_zlib/1)
    |> then(fn raw ->
      rebuilt =
        for row <- 0..95, into: <<>> do
          <<_filter, row_pixels::binary-size(384)>> = binary_part(raw, row * 385, 385)
          row_pixels
        end

      assert rebuilt == pixels
    end)
  end

  defp inflate_zlib(data) do
    z = :zlib.open()
    :zlib.inflateInit(z)
    result = z |> :zlib.inflate(data) |> IO.iodata_to_binary()
    :zlib.inflateEnd(z)
    :zlib.close(z)
    result
  end

  defp inflate_chunks(<<>>, acc), do: acc

  defp inflate_chunks(<<len::32, type::binary-size(4), rest::binary>>, acc) do
    <<payload::binary-size(len), _crc::32, tail::binary>> = rest

    acc = if type == "IDAT", do: acc <> payload, else: acc
    inflate_chunks(tail, acc)
  end

  test "message attribution validation and immutability" do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Attr WS", repo_paths: ["/tmp/attr"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Attr thread"})
    a = fresh_id()

    assert {:ok, msg} =
             Threads.create_message(thread, %{
               role: "user",
               author: "You",
               kind: "chat",
               body: "hi"
             })

    assert msg.author_profile_id == nil

    assert {:ok, msg2} =
             Threads.create_message(thread, %{
               role: "user",
               author: "You",
               author_profile_id: a,
               kind: "chat",
               body: "hi2"
             })

    assert msg2.author_profile_id == a

    for bad <- ["", " ", "0", 0, String.downcase(a) |> String.upcase(), "not-a-uuid", <<1::128>>] do
      assert {:error, changeset} =
               Threads.create_message(thread, %{
                 role: "user",
                 author: "You",
                 author_profile_id: bad,
                 kind: "chat",
                 body: "x"
               })

      assert {"is invalid", _} = changeset.errors[:author_profile_id]
    end

    # Valid ID on a non-user role is invalid.
    assert {:error, changeset} =
             Threads.create_message(thread, %{
               role: "planner",
               author: "P",
               author_profile_id: a,
               kind: "chat",
               body: "x"
             })

    assert {"is invalid", _} = changeset.errors[:author_profile_id]

    # Updates ignore attribution entirely and retain the stored value.
    other = fresh_id()

    assert {:ok, updated} =
             Threads.update_message(msg2, %{author_profile_id: other, body: "edited"})

    assert updated.author_profile_id == a
    assert updated.body == "edited"

    assert {:ok, updated2} = Threads.update_message(msg2, %{author_profile_id: nil})
    assert updated2.author_profile_id == a

    assert {:ok, updated3} = Threads.update_message(msg, %{author_profile_id: "junk"})
    assert updated3.author_profile_id == nil
  end

  test "migration shape: messages.author_profile_id nullable, profile_images table" do
    {:ok, ws} = Workspaces.create_workspace(%{name: "Mig WS", repo_paths: ["/tmp/mig"]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Mig thread"})
    {:ok, msg} = Threads.create_message(thread, %{role: "user", author: "You", body: "x"})
    assert msg.author_profile_id == nil

    profile_id = fresh_id()
    version = fresh_id()
    pixels = Base.decode64!(white())

    _ =
      Repo.query!("INSERT INTO profile_images (profile_id, version, pixels) VALUES (?, ?, ?)", [
        profile_id,
        version,
        pixels
      ])

    assert {:ok, %{^profile_id => ^version}} = ProfileImages.versions([profile_id])
  end
end
