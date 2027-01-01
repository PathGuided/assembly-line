defmodule FactoryHarnessUi.WorkspaceFiles.Contents do
  @moduledoc false
  alias FactoryHarnessUi.WorkspaceFiles.Paths

  @text_limit 1_048_576
  @image_limit 5 * @text_limit
  @raster ~w(image/png image/jpeg image/webp image/gif image/bmp image/avif)

  def read(root, path, mode \\ :checkout) do
    with {:ok, stat} <- Paths.file(root, path, mode) do
      limit = if MIME.from_path(path) in @raster, do: @image_limit, else: @text_limit

      if stat.size > limit do
        {:ok, metadata(:large, stat.size, MIME.from_path(path))}
      else
        with {:ok, bytes} <- capture(root, path, stat) do
          {:ok, describe(path, bytes)}
        end
      end
    end
  end

  defp metadata(kind, size, mime),
    do: %{kind: kind, size: size, mime: mime, hash: nil, content: nil}

  defp describe(path, bytes) do
    size = byte_size(bytes)

    cond do
      mime = image(bytes) ->
        %{metadata(:image, size, mime) | content: bytes, hash: hash(bytes)}

      size > @text_limit ->
        metadata(:large, size, MIME.from_path(path))

      text?(bytes) ->
        mime =
          case MIME.from_path(path) do
            "application/octet-stream" -> "text/plain"
            type -> type
          end

        %{metadata(:text, size, mime) | content: bytes, hash: hash(bytes)}

      true ->
        metadata(:binary, size, "application/octet-stream")
    end
  end

  defp image(<<137, "PNG", 13, 10, 26, 10, _::binary>>), do: "image/png"
  defp image(<<255, 216, 255, _::binary>>), do: "image/jpeg"
  defp image(<<"GIF8", version, "a", _::binary>>) when version in [?7, ?9], do: "image/gif"
  defp image(<<"RIFF", _::32, "WEBP", _::binary>>), do: "image/webp"
  defp image(<<"BM", _::32-little, 0, 0, 0, 0, _::32-little, _::binary>>), do: "image/bmp"

  defp image(<<_::32, "ftyp", brand::binary-size(4), _::binary>>) when brand in ["avif", "avis"],
    do: "image/avif"

  defp image(_), do: nil

  defp text?(bytes), do: String.valid?(bytes) and not String.contains?(bytes, <<0>>)
  defp hash(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

  # Check the opened descriptor, not only the path, and cap the read at
  # the observed size so a growing or replaced file cannot exhaust memory.
  defp capture(root, path, stat) do
    file = Path.join(root, path)

    with {:ok, io} <- File.open(file, [:read, :raw, :binary]) do
      try do
        with {:ok, info} <- :file.read_file_info(io, time: :posix),
             true <- same?(stat, File.Stat.from_record(info)),
             {:ok, bytes} <- bytes(io, stat.size),
             :ok <- Paths.parents(root, Path.dirname(path)),
             {:ok, current} <- File.lstat(file, time: :posix),
             true <- same?(stat, current) do
          {:ok, bytes}
        else
          _ -> {:error, :conflict}
        end
      after
        File.close(io)
      end
    end
  end

  defp bytes(io, size) do
    case :file.read(io, size + 1) do
      :eof when size == 0 -> {:ok, ""}
      {:ok, data} when byte_size(data) == size -> {:ok, data}
      _ -> {:error, :conflict}
    end
  end

  defp same?(a, b) do
    b.type == :regular and a.inode == b.inode and a.major_device == b.major_device and
      a.size == b.size and a.mode == b.mode and a.mtime == b.mtime and a.ctime == b.ctime
  end

  def save(root, path, expected, content, validate)
      when is_binary(content) and byte_size(content) <= @text_limit do
    with {:ok, %{kind: :text, hash: ^expected} = original} <- read(root, path),
         true <- text?(content),
         bytes = line_endings(original.content, content),
         true <- byte_size(bytes) <= @text_limit,
         :ok <- replace(root, path, expected, bytes, validate) do
      {:ok, describe(path, bytes)}
    else
      {:ok, %{kind: :text}} -> {:error, :conflict}
      {:ok, _} -> {:error, :not_text}
      {:error, :enoent} -> {:error, :conflict}
      false -> {:error, :invalid_content}
      error -> error
    end
  end

  def save(_, _, _, _, _), do: {:error, :invalid_content}

  defp line_endings(original, content) do
    # The editor preserves the separators of untouched lines in mixed files.
    bare = String.replace(original, "\r\n", "")

    cond do
      bare != original and not String.contains?(bare, ["\r", "\n"]) ->
        content |> String.replace("\r\n", "\n") |> String.replace("\n", "\r\n")

      String.contains?(original, "\r") and not String.contains?(original, "\n") ->
        String.replace(content, "\n", "\r")

      true ->
        content
    end
  end

  # Write the draft to a private sibling so replacement stays on the same
  # filesystem. Compare live bytes again after flushing the draft.
  defp replace(root, path, expected, bytes, validate) do
    target = Path.join(root, path)
    tmp = Path.join(Path.dirname(target), ".workspace-save-" <> Ecto.UUID.generate())

    with :ok <- validate.(),
         :ok <- Paths.parents(root, Path.dirname(path)),
         {:ok, io} <- File.open(tmp, [:write, :raw, :binary, :exclusive]) do
      try do
        with :ok <- flush(tmp, io, bytes),
             :ok <- validate.(),
             {:ok, stat} <- Paths.file(root, path),
             true <- stat.size <= @text_limit,
             :ok <- if(stat.access == :read_write, do: :ok, else: {:error, :eacces}),
             {:ok, current} <- capture(root, path, stat),
             true <- hash(current) == expected,
             :ok <- File.chmod(tmp, Bitwise.band(stat.mode, 0o777)) do
          File.rename(tmp, target)
        else
          false -> {:error, :conflict}
          error -> error
        end
      after
        File.rm(tmp)
      end
    end
  end

  defp flush(path, io, bytes) do
    try do
      with :ok <- File.chmod(path, 0o600), :ok <- :file.write(io, bytes), do: :file.sync(io)
    after
      File.close(io)
    end
  end
end
