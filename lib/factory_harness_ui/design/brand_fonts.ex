defmodule FactoryHarnessUi.Design.BrandFonts do
  @moduledoc "Workspace fonts and their deterministic, preview-only utility classes."
  alias FactoryHarnessUi.Design.LibraryFiles, as: Files

  @magic %{
    ".woff" => ["wOFF"],
    ".woff2" => ["wOF2"],
    ".ttf" => [<<0, 1, 0, 0>>, "true"],
    ".otf" => ["OTTO"]
  }
  @max 5 * 1024 * 1024
  def extensions, do: Map.keys(@magic)
  def max_bytes, do: @max

  def upload(id, filename, bytes) when is_binary(filename) and is_binary(bytes) do
    name = filename |> String.replace(" ", "-") |> String.downcase()

    if valid?(name, bytes),
      do: Files.put(store(id), name, bytes, 16),
      else: {:error, :invalid_font}
  end

  def delete(id, name, digest) do
    if Files.leaf?(name) and Map.has_key?(@magic, Path.extname(name)),
      do: Files.delete(store(id), name, digest, @max),
      else: {:error, :invalid_font}
  end

  def path(id, name) do
    with {:ok, path} <- Files.path(store(id), name, @max),
         {:ok, signature} when is_binary(signature) <-
           File.open(path, [:read, :binary], &IO.binread(&1, 4)),
         true <- valid?(name, signature) do
      {:ok, path}
    else
      _ -> {:error, :not_found}
    end
  end

  def list(id) do
    for name <- Files.entries(store(id)),
        {:ok, data} <- [Files.read(store(id), name, @max)],
        valid?(name, data) do
      %{
        name: name,
        class: css_class(name),
        sha256: Files.sha(data)
      }
    end
  end

  defp css_class(name), do: "font-brand-" <> String.slice(Files.sha(name), 0, 12)

  def styles(id) do
    for name <- Files.entries(store(id)) |> Enum.take(16),
        {:ok, _} <- [path(id, name)],
        into: "" do
      class = css_class(name)

      ~s(<style id="pg-#{class}">@font-face{font-family:#{class};src:url\("/workspaces/#{id}/design-fonts/#{name}"\);font-display:swap}.#{class}{font-family:#{class},sans-serif}</style>)
    end
  end

  defp valid?(name, <<signature::binary-size(4), _::binary>> = bytes) do
    Files.leaf?(name) and byte_size(bytes) <= @max and
      signature in Map.get(@magic, Path.extname(name), [])
  end

  defp valid?(_, _), do: false
  defp store(id), do: Files.workspace(id, "design-fonts")
end
