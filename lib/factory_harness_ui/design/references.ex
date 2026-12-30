defmodule FactoryHarnessUi.Design.References do
  @moduledoc "Validated, non-overwriting reference images inside a design package."

  alias FactoryHarnessUi.Design.LibraryFiles, as: Files
  @formats %{".jpg" => :jpeg, ".jpeg" => :jpeg, ".webp" => :webp, ".png" => :png}
  @max 5 * 1024 * 1024
  def extensions, do: Map.keys(@formats)
  def max_bytes, do: @max

  def list(package) when is_binary(package) do
    for name <- Files.entries(store(package)), {:ok, image} <- [get(package, name)], do: image
  end

  def list(_), do: []

  def get(package, name) do
    with {:ok, path} <- Files.path(store(package), name, @max),
         {:ok, bytes} <- File.read(path),
         :ok <- validate(name, bytes) do
      {:ok, %{name: name, path: path, sha256: Files.sha(bytes)}}
    end
  end

  def upload(package, filename, bytes)
      when is_binary(package) and is_binary(filename) and is_binary(bytes) do
    name = filename |> String.replace(" ", "-") |> String.downcase()
    with :ok <- validate(name, bytes), do: Files.put(store(package), name, bytes, 12)
  end

  def upload(_, _, _), do: {:error, :unavailable}

  def delete(package, name, sha) do
    if Files.leaf?(name) and Map.has_key?(@formats, Path.extname(name)),
      do: Files.delete(store(package), name, sha, @max),
      else: {:error, :invalid_image}
  end

  defp store(package), do: {package, ["references"]}

  defp validate(name, bytes) do
    if Files.leaf?(name) and byte_size(bytes) <= @max and
         raster_image?(@formats[Path.extname(name)], bytes),
       do: :ok,
       else: {:error, :invalid_image}
  end

  @raster_header_cap 65_536
  @jpeg_sof_markers [
    0xC0,
    0xC1,
    0xC2,
    0xC3,
    0xC5,
    0xC6,
    0xC7,
    0xC9,
    0xCA,
    0xCB,
    0xCD,
    0xCE,
    0xCF
  ]
  defp raster_image?(format, content) do
    header = binary_part(content, 0, min(byte_size(content), @raster_header_cap))

    case raster_dimensions(format, header) do
      {:ok, width, height} when width > 0 and height > 0 ->
        true

      _other ->
        false
    end
  end

  defp raster_dimensions(
         :png,
         <<0x89, ?P, ?N, ?G, 0x0D, 0x0A, 0x1A, 0x0A, 13::32, "IHDR", width::32, height::32,
           _rest::binary>>
       ),
       do: {:ok, width, height}

  defp raster_dimensions(:jpeg, <<0xFF, 0xD8, segments::binary>>), do: jpeg_dimensions(segments)

  # The 4-byte RIFF chunk size sits between the `WEBP` FourCC and every chunk
  # payload, so the chunk id is at offset 12, its size at 16 and the payload at
  # 20. Skipping it is what makes the real Pillow-encoded forms parse.
  defp raster_dimensions(
         :webp,
         <<"RIFF", _riff_size::little-32, "WEBP", chunk::binary-size(4), _chunk_size::little-32,
           payload::binary>>
       ),
       do: webp_dimensions(chunk, payload)

  defp raster_dimensions(_format, _header), do: :error

  # Marker segments carry a 16-bit length; fill bytes and standalone markers
  # carry none, and the frame header (SOF0/1/2/…) holds the intrinsic size.
  defp jpeg_dimensions(<<0xFF, rest::binary>>) do
    case skip_jpeg_fill(rest) do
      <<marker, body::binary>> when marker in @jpeg_sof_markers ->
        jpeg_frame_dimensions(body)

      <<marker, body::binary>>
      when marker in [0x01, 0xD0, 0xD1, 0xD2, 0xD3, 0xD4, 0xD5, 0xD6, 0xD7, 0xD8] ->
        jpeg_dimensions(body)

      <<marker, _body::binary>> when marker in [0xD9, 0xDA] ->
        :error

      <<_marker, body::binary>> ->
        jpeg_skip_segment(body)

      _other ->
        :error
    end
  end

  defp jpeg_dimensions(_other), do: :error

  defp skip_jpeg_fill(<<0xFF, rest::binary>>), do: skip_jpeg_fill(rest)
  defp skip_jpeg_fill(binary), do: binary

  defp jpeg_skip_segment(<<length::16, rest::binary>>) when length >= 2 do
    skipped = length - 2

    if byte_size(rest) >= skipped do
      <<_skipped::binary-size(skipped), body::binary>> = rest
      jpeg_dimensions(body)
    else
      :error
    end
  end

  defp jpeg_skip_segment(_other), do: :error

  defp jpeg_frame_dimensions(<<_length::16, _precision, height::16, width::16, _rest::binary>>),
    do: {:ok, width, height}

  defp jpeg_frame_dimensions(_other), do: :error

  # Extended (VP8X) canvas size, lossy (VP8 ) frame size and lossless (VP8L)
  # bit-packed size are the three ways a WebP states its intrinsic dimensions.
  defp webp_dimensions(
         "VP8X",
         <<_flags, _reserved::binary-size(3), width::little-24, height::little-24, _rest::binary>>
       ),
       do: {:ok, width + 1, height + 1}

  defp webp_dimensions(
         "VP8 ",
         <<_tag::binary-size(3), 0x9D, 0x01, 0x2A, width::little-16, height::little-16,
           _rest::binary>>
       ),
       do: {:ok, rem(width, 0x4000), rem(height, 0x4000)}

  # Both lossless fields are packed LSB-first into one little-endian 32-bit
  # word, so they are read from the word rather than from bit-syntax slices.
  defp webp_dimensions("VP8L", <<0x2F, packed::little-32, _rest::binary>>) do
    {:ok, rem(packed, 0x4000) + 1, rem(div(packed, 0x4000), 0x4000) + 1}
  end

  defp webp_dimensions(_chunk, _payload), do: :error
end
