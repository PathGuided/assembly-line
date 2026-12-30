defmodule FactoryHarnessUiWeb.ThreadLive.SearchSettings do
  use FactoryHarnessUiWeb, :live_component
  alias FactoryHarnessUi.LocalSearch.{Identity, IndexManager, Settings}

  @impl true
  def update(assigns, socket) do
    {:ok,
     socket
     |> assign(assigns)
     |> assign_new(:confirm, fn -> nil end)
     |> assign_new(:error, fn -> false end)
     |> refresh()}
  end

  defp refresh(socket) do
    ws = socket.assigns.workspace

    socket
    |> assign(:local, Settings.snapshot(ws))
    |> assign(:repos, Enum.sort(Identity.all_repositories(ws)))
  end

  @impl true
  def handle_event("choose", %{"action" => action}, socket)
      when action in ["delete", "rebuild", "cancel"] do
    {:noreply, assign(socket, :confirm, if(action != "cancel", do: action))}
  end

  def handle_event("choose", %{"action" => action} = params, socket) do
    %{workspace: ws, local: local, confirm: confirm} = socket.assigns

    result =
      case action do
        "enable" ->
          with :ok <-
                 Settings.change(
                   {:select, ws.id,
                    if(local.selected == [], do: ws.repo_paths, else: local.selected)}
                 ),
               do: Settings.change(:enable)

        "disable" ->
          Settings.change(:disable)

        "retry" ->
          Settings.change(:retry)

        "pause" ->
          Settings.change(:pause)

        "resume" ->
          Settings.change(:resume)

        "confirm" when confirm == "delete" ->
          Settings.change(:delete)

        "confirm" when confirm == "rebuild" ->
          Settings.change(:rebuild)

        "reindex" ->
          IndexManager.reindex(ws.id)

        "workspace" ->
          Settings.change({:select, ws.id, if(local.selected == [], do: ws.repo_paths, else: [])})

        "repo" ->
          path = Map.get(Identity.all_repositories(ws), params["repo"])

          paths =
            if path in local.selected,
              do: List.delete(local.selected, path),
              else: [path | local.selected]

          Settings.change({:select, ws.id, paths})

        _ ->
          :error
      end

    {:noreply, socket |> assign(confirm: nil, error: result != :ok) |> refresh()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <aside class="w-[318px] max-w-full shrink-0 overflow-y-auto border-l border-border bg-canvas px-5 py-6 text-[14px] text-ink max-[900px]:absolute max-[900px]:inset-y-0 max-[900px]:right-0 max-[900px]:z-20">
      <div class="flex items-center justify-between">
        <h2 class="text-lg font-semibold">Search settings</h2>
        <button
          phx-click="toggle_search_settings"
          class="size-9 text-xl text-muted"
          aria-label="Close settings"
        >×</button>
      </div>
      <p :if={@error} role="alert" class="my-3 text-error-fg">
        Couldn’t update search. Check access to local storage and try again.
      </p>
      <div class="mt-6 flex items-center justify-between">
        <h3 class="text-base font-semibold">Repository search</h3>
        <button
          role="switch"
          aria-checked={to_string(@local.enabled)}
          aria-label="Repository search"
          phx-click="choose"
          phx-target={@myself}
          phx-value-action={if @local.enabled, do: "disable", else: "enable"}
          class={[
            "flex h-6 w-10 rounded-full p-1",
            if(@local.enabled, do: "justify-end bg-pine", else: "bg-muted")
          ]}
        >
          <span class="size-4 rounded-full bg-white"></span>
        </button>
      </div>
      <p class="mt-2 leading-5 text-muted">
        <%= if @local.enabled do %>
          Index code and Markdown on this device. Agents can share matches with their models. Turning search off keeps all indexes.
        <% else %>
          Install the local engine and index this workspace. Agents can share matches with their models. This switch controls search across workspaces.
        <% end %>
      </p>
      <div :if={@local.enabled}>
        <div class="mt-5 border-t border-border pt-5">
          <label class="flex items-center justify-between gap-2 font-semibold">
            Index this workspace
            <input
              type="checkbox"
              class="size-4 accent-pine"
              checked={@local.selected != []}
              phx-click="choose"
              phx-value-action="workspace"
              phx-target={@myself}
            />
          </label>
          <div :for={{repo, path} <- @repos} class="mt-4">
            <% info = progress(@local, @workspace.id, repo) %>
            <label class="flex items-center gap-2" title={path}>
              <input
                type="checkbox"
                class="size-4 shrink-0 accent-pine"
                checked={path in @local.selected}
                phx-click="choose"
                phx-value-action="repo"
                phx-value-repo={repo}
                phx-target={@myself}
              />
              <span class="min-w-0 truncate font-mono text-[13px]">{repo}</span>
              <span
                :if={path in @local.selected}
                class={[
                  "ml-auto shrink-0",
                  if(info[:status] == :ready, do: "text-pine-fg", else: "text-muted")
                ]}
              >{label(info, @local, @model)}</span>
            </label>
            <div :if={path in @local.selected and (info[:total] || 0) > 0} class="ml-6 mt-2">
              <progress
                class="block h-1.5 w-full accent-pine"
                aria-label={repo}
                value={info.completed}
                max={info.total}
              ></progress>
              <p class="mt-2 text-muted">
                {info.completed} of {info.total} chunks
                <span :if={info.eta}>· About {info.eta} min left</span>
              </p>
            </div>
            <p
              :if={path in @local.selected and info[:checked_at]}
              class="mt-1 ml-6 text-[13px] text-muted"
            >
              Checked {Calendar.strftime(info.checked_at, "%H:%M UTC")}
            </p>
            <p :if={path in @local.selected and info[:status] == :error} class="mt-1 text-error-fg">
              {index_error(info[:last_error], "Repository")}
              <button
                phx-click="choose"
                phx-value-action="reindex"
                phx-target={@myself}
                class="underline"
              >Retry indexing</button>
            </p>
          </div>
        </div>
        <p
          :if={get_in(@local.indexes, [{@workspace.id, "workspace_docs"}, :status]) == :error}
          class="mt-4 text-error-fg"
        >
          {index_error(
            get_in(@local.indexes, [{@workspace.id, "workspace_docs"}, :last_error]),
            "Document"
          )}
          <button phx-click="choose" phx-value-action="reindex" phx-target={@myself} class="underline">Retry indexing</button>
        </p>
        <% {trimmed, oversized} = coverage(@local.indexes, @workspace.id) %>
        <div
          :if={trimmed + oversized > 0}
          role="status"
          class="mt-4 space-y-1 text-[13px] leading-5 text-muted"
        >
          <p :if={trimmed > 0}>
            Search covers the first 1 MiB of {trimmed} {if trimmed == 1,
              do: "large file",
              else: "large files"}.
          </p>
          <p :if={oversized > 0}>
            Skipped {oversized} {if oversized == 1, do: "file", else: "files"} over 16 MiB.
          </p>
        </div>
        <button
          phx-click="choose"
          phx-value-action={if @local.paused, do: "resume", else: "pause"}
          phx-target={@myself}
          class="mt-5 h-10 w-full rounded-control border border-border-strong bg-white font-semibold hover:bg-surface"
        >{if @local.paused, do: "Resume indexing", else: "Pause indexing"}</button>
        <p :if={@local.service == :unsupported} role="alert" class="mt-4 text-error-fg">
          Repository search requires Apple Silicon or Linux on x64 or ARM64. Thread search is still available.
        </p>
        <p
          :if={@local.service == :failed or @local.server == :unavailable}
          role="alert"
          class="mt-4 text-error-fg"
        >
          Check your network and free disk space.
          <button phx-click="choose" phx-target={@myself} phx-value-action="retry" class="underline">Retry installation</button>
        </p>
      </div>
      <dl class="mt-6 grid grid-cols-[1fr_auto] gap-y-3 border-y border-border py-5 [&_dd]:text-right [&_dt]:text-muted">
        <dt>Search service</dt><dd role="status">{service(@local)}</dd>
        <dt>Local model</dt><dd>BGE Small · {model_label(@model)}</dd>
        <dt>Index storage</dt><dd>{Float.round(@local.bytes / 1_048_576, 1)} MiB</dd>
      </dl>
      <div :if={is_nil(@confirm)} class="mt-3">
        <button
          :if={@local.enabled}
          phx-click="choose"
          phx-value-action="rebuild"
          phx-target={@myself}
          class="block h-10 font-semibold hover:underline"
        >Rebuild indexes</button>
        <button
          phx-click="choose"
          phx-value-action="delete"
          phx-target={@myself}
          class="block h-10 font-semibold text-error-fg hover:underline"
        >Delete indexes</button>
      </div>
      <div :if={@confirm} class="mt-5">
        <p>
          {if @confirm == "delete",
            do: "Turn off repository search and delete all local repository indexes?",
            else: "Replace all repository indexes? Searches will be limited while they rebuild."} This keeps your files, model and thread search.
        </p>
        <div class="mt-3 flex items-center gap-4">
          <button
            phx-click="choose"
            phx-value-action="confirm"
            phx-target={@myself}
            class="h-10 rounded-control bg-error-fg px-3 font-semibold text-white"
          >{if @confirm == "delete", do: "Delete indexes", else: "Rebuild indexes"}</button>
          <button phx-click="choose" phx-value-action="cancel" phx-target={@myself}>Cancel</button>
        </div>
      </div>
    </aside>
    """
  end

  defp coverage(indexes, id) do
    for {{^id, _}, info} <- indexes, reduce: {0, 0} do
      {trimmed, oversized} ->
        {trimmed + (info[:trimmed] || 0), oversized + (info[:oversized] || 0)}
    end
  end

  defp index_error(reason, _) when reason in ["gateway-413", "payload-too-large"],
    do: "A batch exceeded the search service’s upload limit."

  defp index_error("budget-exceeded", _),
    do: "The selected files exceed the index limit. Select fewer repositories."

  defp index_error(reason, _) when reason in ["checkout-unavailable", "threads-unavailable"],
    do: "A source folder is unavailable. Check its location and permissions."

  defp index_error(_, scope), do: "#{scope} indexing failed."

  defp progress(local, id, repo) do
    rows =
      for kind <- ["code", "architecture"],
          do: Map.get(local.indexes, {id, "#{kind}~#{repo}~main"}, %{})

    Enum.find(rows, &(&1[:status] == :error)) || Enum.find(rows, &(&1[:status] == :running)) ||
      Enum.find(rows, &(&1[:keyword_only] || &1 == %{})) || hd(rows)
  end

  defp label(_, %{paused: true}, _), do: "Paused"
  defp label(%{status: :error}, _, _), do: "Failed"
  defp label(%{status: :running, phase: :semantic}, _, _), do: "Ranking matches"
  defp label(%{keyword_only: true}, _, _), do: "Keywords ready"
  defp label(%{status: :ready}, _, _), do: "Ready"
  defp label(%{status: :running}, _, _), do: "Indexing"
  defp label(_, _, _), do: "Queued"
  defp model_label(:not_downloaded), do: "Not installed"
  defp model_label(model), do: String.capitalize(to_string(model))
  defp service(%{enabled: false}), do: "Off"
  defp service(%{service: :installed, server: :ready}), do: "Running"
  defp service(%{service: :installed, server: server}), do: String.capitalize(to_string(server))
  defp service(%{service: s}), do: String.capitalize(to_string(s))
end
