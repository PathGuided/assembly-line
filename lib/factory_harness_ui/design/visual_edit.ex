defmodule FactoryHarnessUi.Design.VisualEdit do
  @moduledoc "Resolve frame proposals against the same source digest the operator saw."
  alias FactoryHarnessUi.Design.{HtmlDiff, HtmlScanner, Revisions, VisualPatch}

  defp read(path, screen) do
    with {:ok, bytes} <- Revisions.read_screen(path, screen.html_rel),
         true <- Revisions.digest(bytes) == screen.sha256 do
      {:ok, bytes}
    else
      _ -> {:error, :conflict}
    end
  end

  def layers(path, screen) do
    with {:ok, bytes} <- read(path, screen),
         {:ok, doc} <- HtmlScanner.scan(bytes) do
      doc.by_body_path
      |> Map.keys()
      |> Enum.filter(&(length(&1) in 1..32))
      |> Enum.sort()
      |> Enum.take(384)
      |> Enum.map(fn path ->
        node = HtmlScanner.node_at_body_path(doc, path)

        %{
          path: path,
          tag: node.tag,
          id: node.dom_id,
          classes: node.classes,
          hidden: "hidden" in node.classes
        }
      end)
    else
      _ -> []
    end
  end

  defp document(path, screen, target) do
    with {:ok, bytes} <- read(path, screen),
         {:ok, doc} <- HtmlScanner.scan(bytes),
         %{tag: tag, dom_id: id, classes: classes} = node <-
           HtmlScanner.node_at_body_path(doc, target.body_path),
         true <- tag == target.tag and id == target.dom_id and classes == target.classes do
      {:ok, doc, node}
    else
      {:error, :conflict} = error -> error
      _ -> {:error, :unresolved}
    end
  end

  def snippet(path, screen, target) do
    with {:ok, doc, node} <- document(path, screen, target) do
      {:ok, HtmlScanner.outer_html(doc, node)}
    end
  end

  # Find the nearest repeated item, retaining the selected descendant path
  # within that item. Restrict the fan-out to a source-verified structure.
  def siblings(path, screen, target) do
    with {:ok, doc, _} <- document(path, screen, target) do
      Enum.find_value(length(target.body_path)..1//-1, [], fn depth ->
        {item, suffix} = Enum.split(target.body_path, depth)
        parent = Enum.drop(item, -1)
        root = HtmlScanner.node_at_body_path(doc, item)

        children =
          if parent == [],
            do: doc.body_child_ids,
            else: HtmlScanner.node_at_body_path(doc, parent).structural_children

        matches =
          for child_id <- children,
              child = doc.nodes[child_id],
              child.tag == root.tag and child.classes == root.classes and child.id != root.id,
              child.body_path != nil,
              node = HtmlScanner.node_at_body_path(doc, child.body_path ++ suffix),
              node && node.tag == target.tag && node.classes == target.classes do
            %{
              tag: node.tag,
              body_path: node.body_path,
              dom_id: node.dom_id,
              classes: node.classes
            }
          end

        if length(matches) in 1..63, do: matches
      end)
    else
      _ -> []
    end
  end

  def prepare(package, screen, op, selected) do
    with {:ok, doc, _} <- document(package.path, screen, op.target),
         {:ok, result} <- VisualPatch.apply_ops(doc.html, [op]) do
      cond do
        result.unresolved != [] ->
          {:fallback,
           VisualPatch.format_fallback_prompt(screen.html_rel, result.unresolved, screen.sha256)}

        result.html == doc.html ->
          {:error, :unchanged}

        true ->
          main = change(screen, doc.html, result.html)

          if selected == [] or VisualPatch.classify_batch_ops([op]).eligible_count == 0 do
            {:ok, [main]}
          else
            siblings = for s <- package.screens, s.id != screen.id and s.id in selected, do: s
            batch(package.path, siblings, Map.delete(op, :extra_targets), [main])
          end
      end
    end
  end

  defp batch(_path, [], _op, edits), do: {:preview, Enum.reverse(edits)}

  defp batch(path, [screen | rest], op, edits) do
    with {:ok, bytes} <- read(path, screen),
         {:ok, result} <- VisualPatch.apply_batch_screen(bytes, [op]) do
      edit =
        if result.changed?,
          do: change(screen, bytes, result.html),
          else: %{screen_rel: screen.html_rel, html: nil}

      batch(path, rest, op, [edit | edits])
    end
  end

  defp change(screen, before, after_html) do
    {summary, excerpt} =
      case HtmlDiff.diff(before, after_html) do
        :too_large ->
          {"Large change", "Too many lines to preview."}

        diff ->
          excerpt =
            diff.hunks
            |> Stream.flat_map(& &1.lines)
            |> Stream.reject(&(elem(&1, 0) == :context))
            |> Enum.take(12)
            |> Enum.map_join("\n", fn {kind, _, _, line} ->
              if(kind == :added, do: "+ ", else: "- ") <> line
            end)

          {"+#{diff.added} −#{diff.removed}", excerpt}
      end

    %{
      screen_rel: screen.html_rel,
      expected_sha256: screen.sha256,
      html: after_html,
      summary: summary,
      excerpt: excerpt
    }
  end

  def commit(ws, path, [change]) do
    with {:ok, revision} <-
           Revisions.commit_screen_write(ws, path, change.screen_rel, change.html,
             source: "visual_edit",
             expected_sha256: change.expected_sha256
           ),
         do: {:ok, [revision]}
  end

  def commit(ws, path, changes),
    do: Revisions.commit_batch(ws, path, Enum.filter(changes, & &1.html), "visual_edit")
end
