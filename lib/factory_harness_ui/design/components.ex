defmodule FactoryHarnessUi.Design.Components do
  @moduledoc "Workspace fragment library. Sanitize at both the storage and preview boundaries."
  alias FactoryHarnessUi.Design.LibraryFiles, as: Files

  @max_html_bytes 131_072
  @slug ~r/\A[a-z0-9][a-z0-9-]{0,63}\z/
  @reuse ~r/\A[A-Za-z0-9_.:\/-]{1,96}\z/
  # Keep static design markup and form controls, without active content or
  # submission URLs. MDEx uses Ammonia's HTML parser and URL policy.
  @component_html_policy [
    add_tags: ~w(main section button fieldset form input label legend select option textarea
                 svg g path circle ellipse rect line polyline polygon),
    add_clean_content_tags: ~w(iframe object applet noscript),
    add_generic_attributes: ~w(class style role id dir hidden tabindex data-component),
    add_generic_attribute_prefixes: ~w(aria-),
    add_tag_attributes: %{
      "button" => ~w(type disabled value),
      "input" => ~w(type disabled placeholder checked readonly required value min max step),
      "label" => ~w(for),
      "select" => ~w(disabled required multiple),
      "option" => ~w(value selected disabled),
      "textarea" => ~w(disabled placeholder readonly required rows cols),
      "svg" => ~w(viewBox width height fill stroke stroke-width stroke-linecap stroke-linejoin),
      "path" => ~w(d fill stroke stroke-width fill-rule clip-rule),
      "g" => ~w(transform fill stroke),
      "circle" => ~w(cx cy r fill stroke),
      "ellipse" => ~w(cx cy rx ry fill stroke),
      "rect" => ~w(x y width height rx ry fill stroke),
      "line" => ~w(x1 x2 y1 y2 stroke),
      "polyline" => ~w(points fill stroke),
      "polygon" => ~w(points fill stroke)
    },
    url_schemes: ~w(http https mailto tel)
  ]
  @spec sanitize_html(term()) :: {:ok, String.t()} | {:error, :file_too_large | :invalid_html}
  def sanitize_html(html) when is_binary(html) do
    cond do
      byte_size(html) > @max_html_bytes ->
        {:error, :file_too_large}

      not String.valid?(html) ->
        {:error, :invalid_html}

      :binary.match(html, <<0>>) != :nomatch ->
        {:error, :invalid_html}

      true ->
        cleaned =
          html
          |> MDEx.safe_html(
            sanitize: @component_html_policy,
            escape: [content: false, curly_braces_in_code: false]
          )
          |> String.trim()

        cond do
          cleaned == "" -> {:error, :invalid_html}
          byte_size(cleaned) > @max_html_bytes -> {:error, :file_too_large}
          true -> {:ok, cleaned}
        end
    end
  end

  def sanitize_html(_other), do: {:error, :invalid_html}

  def list(id) do
    with {:ok, items} <- index(store(id)) do
      for slug <- Enum.sort(Map.keys(items)),
          {:ok, item} <- [fetch(store(id), slug, items)],
          do: item
    else
      _ -> []
    end
  end

  def reuse_targets(id) do
    for item <- list(id), item.reuse != nil, do: Map.take(item, [:slug, :reuse, :system_id])
  end

  def get(id, slug) do
    with {:ok, items} <- index(store(id)), do: fetch(store(id), slug, items)
  end

  defp fetch(store, slug, items) do
    with true <- is_binary(slug) and Regex.match?(@slug, slug),
         %{"sha256" => sha, "reuse" => reuse, "system_id" => system} <- items[slug],
         true <- valid_reuse?(reuse) and (is_nil(system) or is_integer(system)),
         {:ok, html} <- Files.read(store, slug <> ".html", @max_html_bytes),
         true <- Files.sha(html) == sha,
         {:ok, clean} <- sanitize_html(html) do
      {:ok, %{slug: slug, html: clean, sha256: sha, reuse: reuse, system_id: system}}
    else
      _ -> {:error, :not_found}
    end
  end

  def save(id, slug, html, opts \\ []) do
    reuse = if opts[:reuse] != "", do: opts[:reuse]
    system = opts[:system_id]

    with true <- is_binary(slug) and Regex.match?(@slug, slug),
         true <- valid_reuse?(reuse) and (is_integer(system) or is_nil(system)),
         {:ok, clean} <- sanitize_html(html) do
      root = store(id)

      Files.lock(root, fn ->
        with {:ok, items} <- index(root),
             true <- map_size(items) < 48,
             {:ok, path} <- Files.create(root, slug <> ".html", clean) do
          entry = %{sha256: Files.sha(clean), reuse: reuse, system_id: system}

          case write_index(root, Map.put(items, slug, entry)) do
            :ok ->
              :ok

            error ->
              File.rm(path)
              error
          end
        else
          false -> {:error, :full}
          error -> error
        end
      end)
    else
      false -> {:error, :invalid_name}
      error -> error
    end
  end

  def delete(id, slug, sha) do
    root = store(id)

    Files.lock(root, fn ->
      with {:ok, items} <- index(root),
           {:ok, %{sha256: ^sha}} <- fetch(root, slug, items),
           :ok <- Files.delete(root, slug <> ".html", sha, @max_html_bytes) do
        write_index(root, Map.delete(items, slug))
      else
        _ -> {:error, :conflict}
      end
    end)
  end

  defp valid_reuse?(ref), do: is_nil(ref) or (is_binary(ref) and Regex.match?(@reuse, ref))
  defp store(id), do: Files.workspace(id, "design-components")

  defp index(root) do
    with {:ok, bytes} <- Files.read(root, "index.json", 32_768),
         {:ok, items} when is_map(items) and map_size(items) <= 48 <- Jason.decode(bytes) do
      {:ok, items}
    else
      {:error, :not_found} ->
        if "index.json" in Files.entries(root), do: {:error, :invalid_index}, else: {:ok, %{}}

      _ ->
        {:error, :invalid_index}
    end
  end

  defp write_index(root, items) do
    name = "index-" <> Base.url_encode64(:crypto.strong_rand_bytes(12)) <> ".json"

    with {:ok, tmp} <- Files.create(root, name, Jason.encode!(items)) do
      try do
        File.rename(tmp, Path.join(Path.dirname(tmp), "index.json"))
      after
        File.rm(tmp)
      end
    end
  end
end
