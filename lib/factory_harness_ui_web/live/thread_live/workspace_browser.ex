defmodule FactoryHarnessUiWeb.ThreadLive.WorkspaceBrowser do
  @moduledoc "One checkout and reader shared by the Files, Changes and Architecture views."
  use FactoryHarnessUiWeb, :live_component

  alias FactoryHarnessUi.{Architecture, FileSearch, Workspaces}
  alias FactoryHarnessUi.Architecture.{Maintenance, Publication}
  alias FactoryHarnessUi.WorkspaceFiles, as: Files
  alias FactoryHarnessUiWeb.ThreadLive.WorkspacePanels

  @impl true
  def update(%{monitor: token}, socket) do
    if socket.assigns[:monitor] == token do
      c = socket.assigns.checkout
      previous = Enum.find_value(socket.assigns.guides, & &1[:generation])
      socket = monitor(socket)

      current_gen =
        socket.assigns.maintenance && socket.assigns.maintenance.publication["generation"]

      if previous != current_gen do
        guides = Publication.entries(c)
        socket = assign(socket, guides: guides)

        cond do
          is_binary(socket.assigns.path) ->
            {:ok, socket}

          match?(%{id: _, status: :published}, socket.assigns.entry) ->
            id = socket.assigns.entry.id

            next_id =
              if Enum.any?(guides, &(&1.id == id)), do: id, else: default_guide_id(guides)

            {:ok, if(next_id, do: select_guide(socket, next_id), else: clear(socket))}

          is_nil(socket.assigns.entry) and guides != [] ->
            {:ok, select_guide(socket, default_guide_id(guides))}

          true ->
            {:ok, socket}
        end
      else
        {:ok, socket}
      end
    else
      {:ok, socket}
    end
  end

  def update(%{request: request} = attrs, socket) do
    previous = socket.assigns[:request]
    socket = assign(socket, attrs)

    if previous == request do
      {:ok, socket}
    else
      # Switching panels keeps the checkout, including isolated runs.
      checkout = socket.assigns[:checkout]
      target = request.target || (checkout && %{checkout_id: checkout.id})

      {:ok,
       socket
       |> assign(mode: request.mode, collapsed: false, generating: nil)
       |> load(target)}
    end
  end

  defp clear(socket) do
    assign(socket,
      file: nil,
      path: nil,
      line: nil,
      last: nil,
      diff: nil,
      change: nil,
      entry: nil,
      guide: nil,
      review: false,
      editing: false,
      draft: nil,
      conflict: nil,
      error: nil,
      note: nil,
      excerpt: nil,
      start_work_menu: false,
      version: System.unique_integer([:positive])
    )
  end

  defp load(socket, target) do
    ws_id = socket.assigns.workspace.id
    mode = socket.assigns.mode
    token = make_ref()

    socket
    |> clear()
    |> assign(
      loading: token,
      maintenance: nil,
      approval: nil,
      monitor: nil,
      checkout: nil,
      checkouts: [],
      directories: %{},
      filter: "",
      guide_filter: "",
      matches: [],
      paths: nil,
      guides: [],
      source_status: nil,
      arch_model: nil,
      search_index: nil,
      changes: [],
      statuses: %{},
      status_error: false
    )
    |> start_async({:load, token, target}, fn ->
      checkouts = Files.checkouts(ws_id)

      selected =
        if target,
          do: Enum.find(checkouts, &(&1.id == target.checkout_id)),
          else: List.first(checkouts)

      panel =
        case {selected, mode} do
          {nil, _} ->
            {:error, :checkout_unavailable}

          {c, :files} ->
            {Files.list(c, ""), Files.changes(c)}

          {c, :changes} ->
            Files.changes(c)

          {c, :architecture} ->
            ws = Workspaces.get_workspace(ws_id)

            {:ok,
             %{
               guides: Publication.entries(c),
               source_status: Architecture.source_status(c),
               arch_model: Architecture.model(c),
               search_index: Architecture.search_index_status(ws, c)
             }}
        end

      {checkouts, selected, panel}
    end)
  end

  @impl true
  def handle_async({:load, token, target}, reply, %{assigns: %{loading: token}} = socket) do
    socket = assign(socket, loading: nil)

    case reply do
      {:ok, {checkouts, selected, panel}} ->
        socket = assign(socket, checkouts: checkouts, checkout: selected)

        socket =
          case {socket.assigns.mode, panel} do
            {_, {:error, error}} ->
              fail(socket, error)

            {:files, {root, changes}} ->
              socket = statuses(socket, changes)

              case root do
                {:ok, children} -> assign(socket, directories: %{"" => children})
                {:error, error} -> fail(socket, error)
              end

            {:changes, changes} ->
              statuses(socket, changes)

            {:architecture, {:ok, %{guides: guides} = info}} ->
              socket =
                assign(socket,
                  guides: guides,
                  source_status: info.source_status,
                  arch_model: info.arch_model,
                  search_index: info.search_index
                )

              if selected.run_id, do: socket, else: monitor(socket)
          end

        socket =
          cond do
            selected && target &&
                (Map.has_key?(target, :guide_id) || Map.has_key?(target, :path) ||
                   Map.has_key?(target, :change)) ->
              restore(socket, target)

            socket.assigns.mode == :architecture && socket.assigns.guides != [] ->
              select_guide(socket, default_guide_id(socket.assigns.guides))

            true ->
              socket
          end

        {:noreply, socket}

      _ ->
        {:noreply, fail(socket, :unavailable)}
    end
  end

  def handle_async(
        {:paths, id},
        reply,
        %{assigns: %{checkout: %{id: id}, paths: :loading}} = socket
      ) do
    case reply do
      {:ok, {:ok, paths}} ->
        {:noreply, filter(assign(socket, paths: paths), socket.assigns.filter)}

      _ ->
        {:noreply, fail(assign(socket, paths: nil), :unavailable)}
    end
  end

  def handle_async({:generate, token}, reply, %{assigns: %{generating: token}} = socket) do
    %{checkout: checkout, entry: entry} = socket.assigns
    socket = assign(socket, generating: nil)

    socket =
      case Architecture.list(checkout) do
        {:ok, guides} -> select_guide(assign(socket, guides: guides), entry.id)
        _ -> fail(socket, :unavailable)
      end

    case reply do
      {:ok, :ok} -> {:noreply, socket}
      {:ok, {:error, reason}} -> {:noreply, fail(socket, reason)}
      _ -> {:noreply, fail(socket, :provider_unavailable)}
    end
  end

  def handle_async(_, _, socket), do: {:noreply, socket}

  defp monitor(socket) do
    token = make_ref()
    c = socket.assigns.checkout
    status = Maintenance.status(c)
    ws = socket.assigns[:workspace] && Workspaces.get_workspace(socket.assigns.workspace.id)

    if connected?(socket) do
      send_update_after(
        __MODULE__,
        [id: socket.assigns.id, monitor: token],
        if(status.enabled, do: 2000, else: 10000)
      )
    end

    assign(socket,
      monitor: token,
      maintenance: status,
      search_index: Architecture.search_index_status(ws, c)
    )
  end

  defp default_guide_id(guides) do
    case Enum.find(guides, &(&1.id == "component:index")) || List.first(guides) do
      %{id: id} -> id
      _ -> nil
    end
  end

  defp restore(socket, %{guide_id: id}), do: select_guide(socket, id)

  defp restore(socket, %{path: path} = target) do
    socket = if socket.assigns.mode == :files, do: reveal(socket, path), else: socket
    socket = open(socket, path, target)

    if target[:edit] == true and socket.assigns.mode == :files and
         is_nil(socket.assigns.error) and is_nil(socket.assigns.note) and
         match?(%{kind: :text}, socket.assigns.file) do
      assign(socket,
        editing: true,
        draft: socket.assigns.file.content,
        start_work_menu: false,
        note: nil,
        error: nil
      )
    else
      socket
    end
  end

  defp restore(socket, %{change: change}) do
    case Enum.find(socket.assigns.changes, &(&1.path == change.path and &1.group == change.group)) do
      nil -> socket
      updated -> show_diff(socket, updated)
    end
  end

  defp restore(socket, _), do: socket

  defp reveal(socket, path) do
    Path.split(path)
    |> Enum.drop(-1)
    |> Enum.take(20)
    |> Enum.reduce_while({socket, ""}, fn segment, {s, dir} ->
      child = Path.join(dir, segment)

      if Enum.any?(s.assigns.directories[dir] || [], &(&1.directory? and &1.path == child)) do
        {:cont, {expand(s, child), child}}
      else
        {:halt, {s, dir}}
      end
    end)
    |> elem(0)
  end

  defp statuses(socket, {:ok, changes}) do
    statuses = Map.new(changes, &{&1.path, &1.status})
    assign(socket, changes: changes, statuses: statuses, status_error: false)
  end

  defp statuses(socket, _), do: assign(socket, status_error: true, changes: [], statuses: %{})

  @impl true
  def handle_event("collapse", _, socket), do: {:noreply, update(socket, :collapsed, &(!&1))}

  def handle_event(
        "file_draft",
        %{"content" => text, "version" => v},
        %{assigns: %{editing: true, version: v}} = socket
      )
      when is_binary(text) do
    {:noreply, assign(socket, draft: text)}
  end

  def handle_event(
        "file_save",
        %{"reviewed" => hash} = params,
        %{assigns: %{conflict: %{hash: hash}}} = socket
      ),
      do: save(params, socket)

  def handle_event("file_save", params, %{assigns: %{conflict: nil}} = socket),
    do: save(params, socket)

  def handle_event("file_save", _, socket), do: {:noreply, socket}

  def handle_event("discard", _, %{assigns: %{editing: true}} = socket) do
    {:noreply, open(clear(socket), socket.assigns.path, %{})}
  end

  def handle_event(_, _, %{assigns: %{editing: true}} = socket),
    do: {:noreply, fail(socket, :editing)}

  # Automatic analysis runs independently of manual guide generation.
  def handle_event(
        "review_analysis",
        _,
        %{assigns: %{mode: :architecture, checkout: %{run_id: nil} = c}} = socket
      ) do
    case Maintenance.review(c) do
      {:ok, approval} -> {:noreply, assign(socket, approval: approval, error: nil)}
      {:error, reason} -> {:noreply, fail(socket, reason)}
    end
  end

  def handle_event("dismiss_analysis", _, socket), do: {:noreply, assign(socket, approval: nil)}

  def handle_event("start_analysis", _, %{assigns: %{approval: %{consent: consent}}} = socket),
    do: maintenance(socket, {:enable, consent})

  def handle_event(
        event,
        _,
        %{assigns: %{mode: :architecture, checkout: %{run_id: nil}}} = socket
      )
      when event in ["check_analysis", "stop_analysis"] do
    maintenance(socket, if(event == "stop_analysis", do: :stop, else: :check))
  end

  def handle_event(_, _, %{assigns: %{generating: ref}} = socket) when not is_nil(ref),
    do: {:noreply, socket}

  def handle_event("reload", _, %{assigns: a} = socket) do
    target =
      cond do
        !a.checkout -> a.request.target
        a.entry -> %{checkout_id: a.checkout.id, guide_id: a.entry.id}
        a.change -> %{checkout_id: a.checkout.id, change: a.change}
        a.path -> %{checkout_id: a.checkout.id, path: a.path}
        true -> %{checkout_id: a.checkout.id}
      end

    {:noreply, load(socket, target)}
  end

  def handle_event("checkout", %{"checkout" => id}, socket) do
    if Enum.any?(socket.assigns.checkouts, &(&1.id == id)) do
      {:noreply, load(socket, %{checkout_id: id})}
    else
      {:noreply, fail(socket, :checkout_unavailable)}
    end
  end

  def handle_event(_, _, %{assigns: %{checkout: nil}} = socket), do: {:noreply, socket}
  def handle_event("filter", %{"term" => term}, socket), do: {:noreply, filter(socket, term)}

  def handle_event("filter_guides", %{"term" => term}, socket),
    do: {:noreply, assign(socket, guide_filter: term)}

  def handle_event("switch_to_workspace_repo", _, socket) do
    %{checkout: current, checkouts: checkouts} = socket.assigns

    target =
      Enum.find(checkouts, &(is_nil(&1.run_id) and &1.repo == current.repo)) ||
        Enum.find(checkouts, &is_nil(&1.run_id))

    if target do
      {:noreply, load(socket, %{checkout_id: target.id})}
    else
      {:noreply, socket}
    end
  end

  def handle_event("folder", %{"path" => path}, %{assigns: a} = socket) do
    if Map.has_key?(a.directories, path) do
      {:noreply, assign(socket, directories: Map.delete(a.directories, path))}
    else
      {:noreply, expand(socket, path)}
    end
  end

  def handle_event("read_file", %{"path" => path}, socket),
    do: {:noreply, open(clear(socket), path, %{})}

  def handle_event("edit", _, %{assigns: %{file: %{kind: :text} = file, mode: :files}} = socket),
    do:
      {:noreply,
       assign(socket,
         editing: true,
         draft: file.content,
         start_work_menu: false,
         note: nil,
         error: nil
       )}

  def handle_event("toggle_start_work_menu", _, socket),
    do: {:noreply, update(socket, :start_work_menu, &(!&1))}

  def handle_event("close_start_work_menu", _, socket),
    do: {:noreply, assign(socket, :start_work_menu, false)}

  def handle_event("diff", %{"group" => group, "path" => path}, socket) do
    case Enum.find(socket.assigns.changes, &(&1.path == path and to_string(&1.group) == group)) do
      nil -> {:noreply, fail(socket, :change_unavailable)}
      change -> {:noreply, show_diff(socket, change)}
    end
  end

  def handle_event("working_doc", _, %{assigns: %{entry: %{path: path}}} = socket)
      when is_binary(path), do: {:noreply, open(socket, path, %{line: 1})}

  def handle_event("working_file", _, %{assigns: %{change: %{path: path}}} = socket),
    do: {:noreply, open(socket, path, %{})}

  def handle_event("guide", %{"id" => id}, socket), do: {:noreply, select_guide(socket, id)}

  def handle_event(
        "cite",
        %{"path" => path, "line" => line},
        %{assigns: %{guide: %{citations: citations}}} = socket
      ) do
    case Enum.find(citations, &(&1.path == path and to_string(&1.line) == line)) do
      nil -> {:noreply, socket}
      cite -> {:noreply, open(socket, path, cite)}
    end
  end

  def handle_event("back", _, %{assigns: %{entry: %{id: id}}} = socket),
    do: {:noreply, select_guide(socket, id)}

  def handle_event("back", _, %{assigns: %{change: %{} = change}} = socket),
    do: {:noreply, show_diff(socket, change)}

  def handle_event("review", _, socket), do: {:noreply, update(socket, :review, &(!&1))}

  def handle_event(
        "generate",
        _,
        %{assigns: %{entry: %{consent: _} = entry, review: true, checkout: c}} = socket
      ) do
    token = make_ref()

    {:noreply,
     socket
     |> assign(generating: token, review: false, error: nil)
     |> start_async({:generate, token}, fn -> Architecture.refresh(c, entry) end)}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp maintenance(socket, action) do
    case Maintenance.change(socket.assigns.checkout, action) do
      :ok -> {:noreply, socket |> assign(approval: nil, error: nil) |> monitor()}
      {:error, reason} -> {:noreply, fail(assign(socket, approval: nil), reason)}
    end
  end

  defp save(
         %{"content" => text, "version" => v},
         %{assigns: %{editing: true, version: v}} = socket
       )
       when is_binary(text) do
    %{checkout: c, path: path, file: file, conflict: conflict} = socket.assigns
    socket = assign(socket, draft: text, error: nil)
    hash = if conflict, do: conflict.hash, else: file.hash

    case Files.save(c, path, hash, text) do
      {:ok, updated} ->
        {:noreply,
         socket
         |> clear()
         |> assign(path: path, file: updated, note: "Saved")
         |> statuses(Files.changes(c))}

      {:error, :conflict} ->
        case Files.read(c, path) do
          {:ok, %{kind: :text} = disk} -> {:noreply, assign(socket, conflict: disk)}
          _ -> {:noreply, fail(socket, :conflict)}
        end

      {:error, reason} ->
        {:noreply, fail(socket, reason)}
    end
  end

  defp save(_, socket), do: {:noreply, socket}

  defp filter(socket, term) do
    %{paths: paths, checkout: c} = socket.assigns
    socket = assign(socket, filter: term)

    cond do
      String.trim(term) == "" ->
        assign(socket, matches: [])

      paths == nil ->
        socket |> assign(paths: :loading) |> start_async({:paths, c.id}, fn -> Files.paths(c) end)

      paths == :loading ->
        socket

      true ->
        assign(socket, matches: FileSearch.matches(paths, term, 100))
    end
  end

  defp expand(socket, path) do
    case Files.list(socket.assigns.checkout, path) do
      {:ok, entries} -> update(socket, :directories, &Map.put(&1, path, entries))
      {:error, reason} -> fail(socket, reason)
    end
  end

  defp open(socket, path, target) do
    socket =
      assign(socket,
        path: path,
        file: nil,
        error: nil,
        note: nil,
        version: System.unique_integer([:positive])
      )

    case Files.read(socket.assigns.checkout, path) do
      {:ok, %{kind: :large} = file} ->
        assign(socket,
          file: file,
          line: nil,
          last: nil,
          excerpt: target[:excerpt],
          note:
            if(target[:excerpt],
              do: "This file exceeds the preview limit. Search covers up to the first 1 MiB."
            )
        )

      {:ok, file} ->
        if Map.has_key?(target, :hash) and (is_nil(file.hash) or file.hash != target.hash) do
          assign(socket,
            file: file,
            line: nil,
            last: nil,
            note: "This file changed since indexing. Showing the current version.",
            excerpt: target.excerpt
          )
        else
          assign(socket, file: file, line: target[:line], last: target[:last])
        end

      {:error, reason} ->
        socket |> assign(excerpt: target[:excerpt]) |> fail(reason)
    end
  end

  defp show_diff(socket, change) do
    socket = socket |> clear() |> assign(change: change)

    case Files.diff(socket.assigns.checkout, change) do
      {:ok, diff} -> assign(socket, diff: diff)
      {:error, reason} -> fail(socket, reason)
    end
  end

  defp select_guide(socket, id) do
    socket = clear(socket)

    entry =
      Enum.find(socket.assigns.guides, &(&1.id == id)) ||
        fallback_guide_entry(socket.assigns.checkout, id)

    case entry do
      nil ->
        fail(socket, :unavailable)

      entry ->
        socket = assign(socket, entry: entry)

        case Architecture.read(socket.assigns.checkout, entry) do
          {:ok, guide} -> assign(socket, guide: guide)
          {:error, :missing} -> socket
          {:error, reason} -> fail(socket, reason)
        end
    end
  end

  defp fallback_guide_entry(checkout, id) when is_binary(id) do
    if String.starts_with?(id, ["doc:", "module:"]) do
      case Architecture.list(checkout) do
        {:ok, all} -> Enum.find(all, &(&1.id == id))
        _ -> nil
      end
    end
  end

  defp fallback_guide_entry(_, _), do: nil

  defp fail(socket, reason), do: assign(socket, error: reason)

  @impl true
  def render(assigns), do: WorkspacePanels.browser(assigns)
end
