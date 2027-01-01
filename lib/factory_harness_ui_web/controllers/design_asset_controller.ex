defmodule FactoryHarnessUiWeb.DesignAssetController do
  @moduledoc "Confined assets and opaque-origin previews for the local design studio."
  use FactoryHarnessUiWeb, :controller
  alias FactoryHarnessUi.{DesignArtifacts, DesignSystems, Journeys, Threads, Workspaces}

  alias FactoryHarnessUi.Design.{
    BrandFonts,
    Components,
    HtmlScanner,
    Revisions,
    ThemeTokens,
    Variants
  }

  @content_types %{
    ".html" => "text/html; charset=utf-8",
    ".md" => "text/markdown; charset=utf-8",
    ".css" => "text/css; charset=utf-8",
    ".js" => "application/javascript; charset=utf-8",
    ".json" => "application/json; charset=utf-8",
    ".png" => "image/png",
    ".jpg" => "image/jpeg",
    ".jpeg" => "image/jpeg",
    ".webp" => "image/webp",
    ".svg" => "image/svg+xml",
    ".woff2" => "font/woff2"
  }

  def show(conn, %{"workspace_id" => ws, "thread_id" => id, "path" => path}) do
    with {:ok, w} <- positive(ws),
         {:ok, t} <- positive(id),
         %{workspace_id: ^w, thread_type: "design", design_package_path: root} = thread
         when is_binary(root) <- Threads.get_thread(t),
         {:ok, file} <- DesignArtifacts.resolve_asset_path(root, path) do
      asset(conn, w, file, fn -> thread_theme(thread) end)
    else
      reason -> denied(conn, reason)
    end
  end

  def system(conn, %{"workspace_id" => ws, "slug" => slug, "path" => path}) do
    with {:ok, w} <- positive(ws),
         %{} = system <- DesignSystems.get_by_slug(w, slug),
         {:ok, file} <- DesignSystems.resolve_asset_path(system, path) do
      asset(conn, w, file, fn -> DesignSystems.inspect_system(system).theme end)
    else
      reason -> denied(conn, reason)
    end
  end

  def font(conn, %{"workspace_id" => ws, "filename" => name}) do
    with {:ok, w} <- positive(ws), {:ok, file} <- BrandFonts.path(w, name) do
      send_asset(conn, file)
    else
      reason -> denied(conn, reason)
    end
  end

  def product_graph(conn, %{"workspace_id" => ws, "path" => path}) do
    with {:ok, w} <- positive(ws),
         %{} <- Workspaces.get_workspace(w),
         {:ok, file} <- Journeys.resolve_asset_path(w, path) do
      send_asset(conn, file)
    else
      reason -> denied(conn, reason)
    end
  end

  def surface_capture(conn, %{"workspace_id" => ws, "selector" => selector}) do
    kind =
      case conn.query_params["kind"] do
        "live" -> :live
        "design" -> :design
        _ -> :auto
      end

    with {:ok, w} <- positive(ws),
         %{} <- Workspaces.get_workspace(w),
         {:ok, file, provenance} <-
           Journeys.resolve_capture(w, selector, kind: kind, width: conn.query_params["width"]) do
      conn
      |> put_resp_header("x-capture-provenance", Atom.to_string(provenance))
      |> send_asset(file)
    else
      reason -> denied(conn, reason)
    end
  end

  def revision(conn, %{"workspace_id" => ws, "id" => id}) do
    with {:ok, w} <- positive(ws),
         {:ok, r} <- positive(id),
         %{} = revision <- Revisions.get(w, r) do
      historical(conn, w, revision, Revisions.html(revision))
    else
      reason -> denied(conn, reason)
    end
  end

  def variant(conn, %{"workspace_id" => ws, "id" => id}) do
    with {:ok, w} <- positive(ws),
         {:ok, v} <- positive(id),
         %{status: status} = variant when status in ["ready", "promoted"] <- Variants.get(w, v) do
      historical(conn, w, variant.batch, Variants.html(variant))
    else
      reason -> denied(conn, reason)
    end
  end

  defp historical(conn, w, record, html) do
    with {:ok, id} <- positive(conn.query_params["thread"]),
         %{workspace_id: ^w, thread_type: "design", design_package_path: path} = thread
         when is_binary(path) <- Threads.get_thread(id),
         true <- Map.get(record, :thread_id, id) == id,
         {:ok, root} when root == record.package_key <- DesignArtifacts.canonical_dir(path) do
      base = "/workspaces/#{w}/threads/#{id}/design-assets/screens/"
      preview(conn, w, html, thread_theme(thread), base)
    else
      reason -> denied(conn, reason)
    end
  end

  def component(conn, %{"workspace_id" => ws, "slug" => slug}) do
    with {:ok, w} <- positive(ws),
         {:ok, item} <- Components.get(w, slug) do
      system = item.system_id && Enum.find(DesignSystems.list(w), &(&1.id == item.system_id))
      package = system && DesignSystems.inspect_system(system)
      theme = if package, do: package.theme, else: ThemeTokens.extract_theme_bundle(item.html)

      head =
        if package do
          prefix = "/workspaces/#{w}/design-systems/#{system.slug}/assets/"

          runtime =
            if package.tailwind_path,
              do: ~s(<script src="#{prefix}#{escape(package.tailwind_path)}"></script>),
              else: ""

          runtime <>
            Enum.map_join(
              package.css_paths,
              &~s(<link rel="stylesheet" href="#{prefix}#{escape(&1)}">)
            )
        end

      preview(
        conn,
        w,
        "<!doctype html><html><head>#{head}</head><body>#{item.html}</body></html>",
        theme
      )
    else
      reason -> denied(conn, reason)
    end
  end

  defp thread_theme(thread) do
    case DesignSystems.resolve(thread) do
      nil -> DesignArtifacts.inspect_package(thread.design_package_path).theme
      system -> DesignSystems.inspect_system(system).theme
    end
  end

  defp asset(conn, w, file, theme) do
    if String.downcase(Path.extname(file)) == ".html" and Map.has_key?(conn.query_params, "mode") do
      with {:ok, %{size: size}} when size <= 524_288 <- File.stat(file),
           {:ok, html} <- File.read(file),
           true <- String.valid?(html) do
        # A source-mode grid should read each specimen once. Avoid re-inspecting
        # the entire bundle for every frame when no palette override is needed.
        palette = if conn.query_params["mode"] in ["light", "dark"], do: theme.()
        preview(conn, w, html, palette)
      else
        _ -> send_resp(conn, 422, "Preview unavailable")
      end
    else
      send_asset(conn, file)
    end
  end

  defp send_asset(conn, file) do
    ext = String.downcase(Path.extname(file))

    conn =
      if ext in BrandFonts.extensions(),
        do: put_resp_header(conn, "access-control-allow-origin", "null"),
        else: conn

    conn
    |> secure()
    |> put_resp_content_type(Map.get(@content_types, ext, MIME.from_path(file)), nil)
    |> send_file(200, file)
  end

  defp preview(conn, w, html, theme, base \\ nil) do
    digest = Base.encode16(:crypto.hash(:sha256, html), case: :lower)

    origin =
      %URI{scheme: Atom.to_string(conn.scheme), host: conn.host, port: conn.port}
      |> URI.to_string()

    script =
      ~s(<script src="/assets/js/design_frame_bridge.js" data-parent-origin="#{escape(origin)}" data-frame-digest="#{digest}" data-bridge-version="1" defer></script>)

    assets = if(base, do: ~s(<base href="#{base}">), else: "") <> script <> BrandFonts.styles(w)
    content = ThemeTokens.rewrite_preview_html(html, conn.query_params["mode"], theme)

    content =
      with {:ok, doc} <- HtmlScanner.scan(content),
           %{open_end: offset} <- doc.nodes[doc.head_id] do
        <<before::binary-size(offset), rest::binary>> = content
        before <> assets <> rest
      else
        _ ->
          Regex.replace(
            ~r/\A(?:\s*<!doctype[^>]*>)?(?:\s*<html(?:\s[^>]*)?>)?/i,
            content,
            &(&1 <> assets),
            global: false
          )
      end

    conn |> secure() |> put_resp_content_type("text/html") |> send_resp(200, content)
  end

  # Apply the opaque origin even on direct navigation to an HTML or SVG asset.
  defp secure(conn) do
    conn
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header(
      "content-security-policy",
      "sandbox allow-scripts; default-src 'none'; frame-ancestors 'self'; base-uri 'self'; form-action 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self' data:"
    )
  end

  defp escape(value), do: value |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  defp positive(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {n, ""} when n in 1..9_223_372_036_854_775_807 -> {:ok, n}
      _ -> :error
    end
  end

  defp positive(_), do: :error
  defp denied(conn, {:error, :forbidden}), do: send_resp(conn, 403, "Forbidden")
  defp denied(conn, _), do: send_resp(conn, 404, "Not found")
end
