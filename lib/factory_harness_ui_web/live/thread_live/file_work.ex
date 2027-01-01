defmodule FactoryHarnessUiWeb.ThreadLive.FileWork do
  @moduledoc false

  alias FactoryHarnessUi.{FileSearch, WorkspaceFiles}

  def file_result?(%{source: :filename}), do: true

  def file_result?(%{source: :repository, label: "Architecture", path: "components/" <> _}),
    do: false

  def file_result?(%{source: :repository, repo: repo, path: path}) do
    match?({_, _}, FileSearch.coordinates(repo, path))
  end

  def file_result?(_), do: false

  def from_result(ws, row, type) do
    with true <- file_result?(row),
         {:files, target} <- FileSearch.destination(ws, row) do
      lines =
        case target do
          %{line: first, last: last}
          when is_integer(first) and is_integer(last) and last > first ->
            "#{first}-#{last}"

          %{line: first} when is_integer(first) ->
            to_string(first)

          _ ->
            ""
        end

      open(ws, target.checkout_id, target.path, lines, type, target[:hash])
    else
      _ -> nil
    end
  end

  def open(ws, checkout_id, path, lines, type, hash) when is_binary(path) and is_binary(lines) do
    with {:ok, checkout, repo_path, file} <- source(ws.id, checkout_id, path),
         true <- is_nil(hash) or file.hash == hash do
      modal = %{
        workspace_id: ws.id,
        checkout_id: checkout_id,
        repo: checkout.repo,
        repo_path: repo_path,
        path: path,
        lines: lines,
        type: type,
        error: nil,
        hash: file.hash
      }

      Map.merge(modal, defaults(modal, type))
    else
      _ -> nil
    end
  end

  def current?(ws, modal) do
    with true <- ws.id == modal.workspace_id,
         {:ok, checkout, root, file} <- source(ws.id, modal.checkout_id, modal.path) do
      root == modal.repo_path and checkout.repo == modal.repo and
        (is_nil(modal.hash) or modal.hash == file.hash)
    else
      _ -> false
    end
  end

  defp source(workspace_id, checkout_id, path) do
    roots = WorkspaceFiles.workspace_checkouts(workspace_id)

    checkout =
      Enum.find(roots, &(&1.id == checkout_id)) ||
        Enum.find(WorkspaceFiles.checkouts(workspace_id), &(&1.id == checkout_id))

    # A run checkout belongs to the workspace repository with the same alias.
    with %{} <- checkout,
         %{} = source <- Enum.find(roots, &(&1.repo == checkout.repo)),
         {:ok, file} <- WorkspaceFiles.read(checkout, path),
         true <- checkout.id == source.id or matches_source?(source, path, file.hash) do
      {:ok, checkout, source.root, file}
    end
  end

  defp matches_source?(source, path, hash) do
    is_binary(hash) and match?({:ok, %{hash: ^hash}}, WorkspaceFiles.read(source, path))
  end

  def change(nil, _params), do: nil

  def change(modal, params) do
    %{
      modal
      | title: Map.get(params, "title", modal.title),
        prompt: Map.get(params, "prompt", modal.prompt),
        error: nil
    }
  end

  def switch_type(nil, _type), do: nil

  def switch_type(modal, type) do
    previous = defaults(modal, modal.type)
    next = defaults(modal, type)

    %{
      modal
      | type: type,
        error: nil,
        title: if(modal.title == previous.title, do: next.title, else: modal.title),
        prompt: if(modal.prompt == previous.prompt, do: next.prompt, else: modal.prompt)
    }
  end

  defp defaults(modal, type) do
    name = Path.basename(modal.path)
    ref = "@#{modal.repo}/#{modal.path}" <> if(modal.lines == "", do: "", else: ":#{modal.lines}")

    case type do
      "research" ->
        %{
          title: "Investigate #{name}",
          prompt: "Investigate #{ref} — document behavior, risks, and options."
        }

      "design" ->
        %{title: "Design #{name}", prompt: "Prototype UI improvements grounded in #{ref}."}

      "spec" ->
        %{title: "Update #{name}", prompt: "Anchored to #{ref} — "}
    end
  end
end
