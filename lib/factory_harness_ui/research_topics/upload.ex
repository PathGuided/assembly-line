defmodule FactoryHarnessUi.ResearchTopics.Upload do
  @moduledoc """
  Bounded, create-only raw source upload validation for Workspace Research Topics.

  Ported from `RestoryBackend.ResearchUpload` admission rules and extended to
  support immutable PDFs, transcripts, Markdown captures, and images under
  `research/<slug>/sources/`.
  """

  @max_files 4
  @max_file_bytes 2_097_152
  @max_batch_bytes 4_194_304
  @max_filename_bytes 128

  @text_extensions [".md", ".markdown", ".txt"]
  @pdf_extension ".pdf"
  @image_extensions [".png", ".jpg", ".jpeg", ".webp"]

  @extension_mimes %{
    ".md" => ["text/markdown", "text/x-markdown", "text/plain"],
    ".markdown" => ["text/markdown", "text/x-markdown", "text/plain"],
    ".txt" => ["text/plain"],
    ".pdf" => ["application/pdf"],
    ".png" => ["image/png"],
    ".jpg" => ["image/jpeg"],
    ".jpeg" => ["image/jpeg"],
    ".webp" => ["image/webp"]
  }

  @type reason ::
          :unsupported_type
          | :invalid_filename
          | :invalid_content
          | :empty_file
          | :file_too_large
          | :too_many_files
          | :batch_too_large
          | :filename_conflict

  @type file :: %{
          name: String.t(),
          extension: String.t(),
          mime: String.t(),
          bytes: binary(),
          size_bytes: pos_integer(),
          sha256: String.t()
        }

  @type batch :: %{files: [file()], total_bytes: pos_integer()}

  def limits do
    %{
      max_files: @max_files,
      max_file_bytes: @max_file_bytes,
      max_batch_bytes: @max_batch_bytes,
      accepted_extensions: @text_extensions ++ [@pdf_extension] ++ @image_extensions
    }
  end

  def content_type_for(filename) when is_binary(filename) do
    case filename |> Path.extname() |> String.downcase() do
      ".md" -> "text/markdown; charset=utf-8"
      ".markdown" -> "text/markdown; charset=utf-8"
      ".txt" -> "text/plain; charset=utf-8"
      ".pdf" -> "application/pdf"
      ".png" -> "image/png"
      ".jpg" -> "image/jpeg"
      ".jpeg" -> "image/jpeg"
      ".webp" -> "image/webp"
      _ -> "application/octet-stream"
    end
  end

  @doc """
  Validates one batch of `%{name:, bytes:, mime:}` inputs without filesystem effects.
  """
  @spec admit_files(term()) :: {:ok, batch()} | {:error, reason()}
  def admit_files(files) do
    with {:ok, inputs} <- input_list(files),
         :ok <- file_count(inputs),
         {:ok, admitted} <- admit_each(inputs, []),
         :ok <- distinct_names(admitted),
         :ok <- batch_size(admitted) do
      files = Enum.reverse(admitted)
      {:ok, %{files: files, total_bytes: Enum.reduce(files, 0, &(&1.size_bytes + &2))}}
    end
  end

  defp input_list([_ | _] = files) when is_list(files), do: {:ok, files}
  defp input_list(_files), do: {:error, :invalid_content}

  defp file_count(inputs) when length(inputs) > @max_files, do: {:error, :too_many_files}
  defp file_count(_inputs), do: :ok

  defp admit_each([], acc), do: {:ok, acc}

  defp admit_each([input | rest], acc) do
    case admit_one(input) do
      {:ok, admitted} -> admit_each(rest, [admitted | acc])
      {:error, _} = err -> err
    end
  end

  defp admit_one(%{} = input) do
    with {:ok, raw_name} <- field(input, :name, :invalid_filename),
         {:ok, bytes} <- field(input, :bytes, :invalid_content),
         {:ok, mime} <- mime_field(input),
         {:ok, name} <- normalize_filename(raw_name),
         {:ok, extension} <- extension(name),
         :ok <- content_bytes(bytes),
         :ok <- byte_size_limit(bytes),
         :ok <- mime_compatible(mime, extension),
         :ok <- content_matches(bytes, extension) do
      {:ok,
       %{
         name: name,
         extension: extension,
         mime: mime || default_mime(extension),
         bytes: bytes,
         size_bytes: byte_size(bytes),
         sha256: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
       }}
    end
  end

  defp admit_one(_), do: {:error, :invalid_content}

  defp field(input, key, reason) do
    value =
      case Map.fetch(input, key) do
        {:ok, v} -> v
        :error -> Map.get(input, Atom.to_string(key))
      end

    if is_binary(value), do: {:ok, value}, else: {:error, reason}
  end

  defp mime_field(input) do
    value =
      case Map.fetch(input, :mime) do
        {:ok, v} -> v
        :error -> Map.get(input, "mime")
      end

    normalize_mime(value)
  end

  defp normalize_mime(nil), do: {:ok, nil}
  defp normalize_mime(""), do: {:ok, nil}

  defp normalize_mime(value) when is_binary(value) do
    mime =
      value
      |> String.downcase()
      |> String.split(";", parts: 2)
      |> hd()
      |> String.trim()

    if mime in ["", "application/octet-stream"], do: {:ok, nil}, else: {:ok, mime}
  end

  defp normalize_mime(_), do: {:error, :unsupported_type}

  defp normalize_filename(raw) when is_binary(raw) do
    with :ok <- reject_path_shape(raw),
         {:ok, normalized} <- nfkc(raw),
         :ok <- reject_path_shape(normalized),
         {:ok, stem, ext} <- split_extension(normalized),
         {:ok, stem} <- sanitize_stem(stem),
         ext = String.downcase(ext),
         name = stem <> ext,
         :ok <- validate_name(name),
         {:ok, _ext} <- extension(name) do
      {:ok, name}
    end
  end

  defp normalize_filename(_), do: {:error, :invalid_filename}

  defp reject_path_shape(raw) do
    trimmed = String.trim(raw)

    cond do
      not String.valid?(raw) -> {:error, :invalid_filename}
      trimmed == "" -> {:error, :invalid_filename}
      byte_size(raw) > 1024 -> {:error, :invalid_filename}
      String.contains?(raw, ["/", "\\"]) -> {:error, :invalid_filename}
      String.contains?(raw, "..") -> {:error, :invalid_filename}
      String.starts_with?(trimmed, ".") -> {:error, :invalid_filename}
      Regex.match?(~r/\A[A-Za-z]:/, trimmed) -> {:error, :invalid_filename}
      Regex.match?(~r/%[0-9A-Fa-f]{2}/, raw) -> {:error, :invalid_filename}
      control_bytes?(raw) -> {:error, :invalid_filename}
      true -> :ok
    end
  end

  defp nfkc(raw) do
    case :unicode.characters_to_nfkc_binary(String.trim(raw)) do
      normalized when is_binary(normalized) -> {:ok, normalized}
      _ -> {:error, :invalid_filename}
    end
  rescue
    _ -> {:error, :invalid_filename}
  end

  defp split_extension(name) do
    ext = Path.extname(name)
    stem = binary_part(name, 0, byte_size(name) - byte_size(ext))
    {:ok, stem, ext}
  end

  defp sanitize_stem(stem) do
    sanitized =
      stem
      |> String.replace(~r/[^\p{L}\p{N}_-]+/u, "-")
      |> String.replace(~r/[-_]{2,}/u, "-")
      |> String.trim_leading("-")
      |> String.trim_leading("_")
      |> String.trim_trailing("-")
      |> String.trim_trailing("_")

    if sanitized == "", do: {:error, :invalid_filename}, else: {:ok, sanitized}
  end

  defp validate_name(name) do
    cond do
      name in ["", ".", ".."] -> {:error, :invalid_filename}
      String.starts_with?(name, ".") -> {:error, :invalid_filename}
      String.downcase(name) in ["readme.md", "meta.json"] -> {:error, :invalid_filename}
      byte_size(name) > @max_filename_bytes -> {:error, :invalid_filename}
      control_bytes?(name) -> {:error, :invalid_filename}
      true -> :ok
    end
  end

  defp control_bytes?(value), do: Regex.match?(~r/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u, value)

  defp extension(name) do
    ext = name |> Path.extname() |> String.downcase()

    if Map.has_key?(@extension_mimes, ext),
      do: {:ok, ext},
      else: {:error, :unsupported_type}
  end

  defp content_bytes(bytes) when is_binary(bytes) and byte_size(bytes) == 0,
    do: {:error, :empty_file}

  defp content_bytes(bytes) when is_binary(bytes), do: :ok
  defp content_bytes(_), do: {:error, :invalid_content}

  defp byte_size_limit(bytes) when byte_size(bytes) <= @max_file_bytes, do: :ok
  defp byte_size_limit(_), do: {:error, :file_too_large}

  defp mime_compatible(nil, _ext), do: :ok

  defp mime_compatible(mime, ext) do
    if mime in Map.get(@extension_mimes, ext, []),
      do: :ok,
      else: {:error, :unsupported_type}
  end

  defp content_matches(bytes, ext) when ext in @text_extensions do
    if String.valid?(bytes) and not String.contains?(bytes, <<0>>),
      do: :ok,
      else: {:error, :invalid_content}
  end

  defp content_matches(<<"%PDF-", _::binary>>, @pdf_extension), do: :ok
  defp content_matches(_bytes, @pdf_extension), do: {:error, :invalid_content}

  defp content_matches(<<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, _::binary>>, ".png"),
    do: :ok

  defp content_matches(<<0xFF, 0xD8, 0xFF, _::binary>>, ext) when ext in [".jpg", ".jpeg"],
    do: :ok

  defp content_matches(<<"RIFF", _size::binary-size(4), "WEBP", _::binary>>, ".webp"),
    do: :ok

  defp content_matches(_, _), do: {:error, :invalid_content}

  defp distinct_names(admitted) do
    downcased = Enum.map(admitted, &String.downcase(&1.name))

    if length(downcased) == length(Enum.uniq(downcased)),
      do: :ok,
      else: {:error, :filename_conflict}
  end

  defp batch_size(admitted) do
    total = Enum.reduce(admitted, 0, &(&1.size_bytes + &2))
    if total <= @max_batch_bytes, do: :ok, else: {:error, :batch_too_large}
  end

  defp default_mime(ext) do
    @extension_mimes |> Map.fetch!(ext) |> hd()
  end
end
