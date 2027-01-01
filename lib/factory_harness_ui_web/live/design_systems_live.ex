defmodule FactoryHarnessUiWeb.DesignSystemsLive do
  @moduledoc """
  Workspace Design Systems Catalog, Repository Bindings & Visual Token Workbench
  (Concept A — Studio Ledger + Visual Token Workbench inside PAL's native shell).
  """
  use FactoryHarnessUiWeb, :live_view

  alias FactoryHarnessUi.{
    DesignArtifacts,
    DesignSystems,
    Runtime,
    Threads,
    WorkspaceFiles,
    Workspaces
  }

  alias FactoryHarnessUi.Design.{DesignSystem, DesignTokens, ThemeTokens, UrlIntake}
  alias FactoryHarnessUiWeb.Markdown

  @sources [
    {"package", "Link local package", "Connect an existing folder with specimens, DESIGN.md, and theme.css."},
    {"repo_paths", "Select repository files", "Pick specific HTML, CSS, or Markdown files from a repo checkout."},
    {"new", "Create new package", "Scaffold a fresh design system package in local workspace state."},
    {"url", "Extract from URL", "Capture a public webpage or local app and extract tokens & specimens."},
    {"repository", "Extract from repository", "Have the Designer inspect a repository and synthesize a design system."}
  ]

  @tabs [
    {"specimens", "Specimens"},
    {"tokens", "Tokens & Theme"},
    {"docs", "Documentation"},
    {"usage", "Repos & Threads"}
  ]

  @impl true
  def mount(%{"workspace_id" => raw} = params, _session, socket) do
    with {id, ""} when id in 1..9_223_372_036_854_775_807 <- Integer.parse(raw),
         %{} = workspace <- Workspaces.get_workspace(id) do
      workspaces = Workspaces.list_workspaces()
      threads = Threads.list_threads(workspace.id)
      design_threads = Enum.filter(threads, &(&1.thread_type == "design"))
      systems = DesignSystems.list(workspace)

      socket =
        assign(socket,
          workspace: workspace,
          workspaces: workspaces,
          threads: threads,
          design_threads: design_threads,
          systems: systems,
          modal: nil,
          choices: nil,
          error: nil,
          notice: nil,
          refreshed?: false,
          tab: "specimens",
          export_tab: "tailwind",
          refresh: 0,
          sources: @sources,
          tabs: @tabs,
          catalog: "/workspaces/#{id}/design-systems"
        )

      case params["slug"] do
        nil ->
          {:ok, socket |> assign(system: nil, page_title: "Design systems") |> reload_catalog()}

        slug ->
          case DesignSystems.get_by_slug(id, slug) do
            nil ->
              raise Ecto.NoResultsError, queryable: DesignSystem

            system ->
              {:ok,
               assign(socket,
                 system: system,
                 error: Phoenix.Flash.get(socket.assigns.flash, :error),
                 page_title: system.name,
                 package: DesignSystems.inspect_system(system)
               )}
          end
      end
    else
      _ -> raise Ecto.NoResultsError, queryable: FactoryHarnessUi.Workspaces.Workspace
    end
  end

  defp reload_catalog(socket) do
    systems = DesignSystems.list(socket.assigns.workspace)

    cards =
      for system <- systems do
        package = DesignSystems.inspect_system(system)

        %{
          system: system,
          swatches: package.theme.swatch_colors,
          tokens: package.theme.token_count,
          guides: length(package.docs),
          specimens: length(package.screens),
          display_font: extract_font_name(package.theme.light, ~w(--font-display --ds-display)),
          mono_font: extract_font_name(package.theme.light, ~w(--font-mono --ds-mono)),
          error: package.error
        }
      end

    assign(socket, systems: systems, cards: cards)
  end

  @impl true
  def handle_event("tab", %{"tab" => tab}, socket)
      when tab in ~w(specimens docs tokens usage) do
    {:noreply, assign(socket, tab: tab)}
  end

  def handle_event("export_tab", %{"tab" => tab}, socket) when tab in ~w(tailwind design_md) do
    {:noreply, assign(socket, export_tab: tab)}
  end

  def handle_event("refresh", _, %{assigns: %{system: system}} = socket)
      when not is_nil(system) do
    {:noreply,
     assign(socket,
       package: DesignSystems.inspect_system(system),
       refresh: socket.assigns.refresh + 1,
       refreshed?: true,
       notice: nil
     )}
  end

  def handle_event("add", params, socket) do
    default_repo = List.first(socket.assigns.workspace.repo_paths) || ""

    attrs = %{
      "source" => params["source"] || "package",
      "repo_path" => default_repo
    }

    {:noreply, assign(socket, modal: :add, attrs: attrs, choices: nil, error: nil)}
  end

  def handle_event("edit", _, %{assigns: %{system: %DesignSystem{} = system}} = socket) do
    default_repo = List.first(socket.assigns.workspace.repo_paths) || ""

    attrs = %{
      "source" => system.source_kind,
      "name" => system.name,
      "description" => system.description,
      "package_path" => system.package_path,
      "repo_path" => system.repo_path || default_repo,
      "files" => Enum.join(system.artifact_paths, "\n")
    }

    {:noreply, assign(socket, modal: :edit, attrs: attrs, choices: nil, error: nil)}
  end

  def handle_event("cancel", _, socket), do: {:noreply, assign(socket, modal: nil, error: nil)}

  def handle_event("pick_source", %{"source" => source}, socket) do
    attrs = Map.put(socket.assigns.attrs || %{}, "source", source)
    {:noreply, assign(socket, attrs: attrs, choices: nil, error: nil)}
  end

  def handle_event("change", %{"system" => attrs}, socket) do
    prev = socket.assigns.attrs || %{}
    attrs = Map.merge(prev, attrs)
    changed = attrs["repo_path"] != prev["repo_path"] or attrs["source"] != prev["source"]

    attrs =
      if attrs["repo_path"] != prev["repo_path"],
        do: Map.drop(attrs, ["files", "filter"]),
        else: attrs

    choices = unless changed, do: socket.assigns.choices
    {:noreply, assign(socket, attrs: attrs, choices: choices, error: nil)}
  end

  def handle_event("browse", _, socket) do
    workspace = socket.assigns.workspace
    repo = socket.assigns.attrs["repo_path"]

    socket =
      socket
      |> assign(choices: :loading)
      |> start_async({:files, repo}, fn ->
        with %{root: _} = checkout <-
               Enum.find(
                 WorkspaceFiles.workspace_checkouts(workspace.id),
                 &(&1.root == Path.expand(repo))
               ),
             {:ok, files} <- WorkspaceFiles.paths(checkout) do
          Enum.filter(files, fn rel ->
            String.downcase(Path.extname(rel)) in ~w(.html .md .css) and
              not Enum.any?(Path.split(rel), &String.starts_with?(&1, "."))
          end)
        else
          _ -> []
        end
      end)

    {:noreply, socket}
  end

  def handle_event("choose_file", %{"path" => path}, socket) do
    choices = socket.assigns.choices

    if is_list(choices) and path in choices do
      current =
        (socket.assigns.attrs["files"] || "")
        |> String.split("\n", trim: true)
        |> Enum.map(&String.trim/1)

      updated = if path in current, do: List.delete(current, path), else: current ++ [path]
      attrs = Map.put(socket.assigns.attrs, "files", Enum.join(updated, "\n"))
      {:noreply, assign(socket, attrs: attrs, error: nil)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("save", %{"system" => attrs}, socket) do
    attrs = Map.merge(socket.assigns.attrs || %{}, attrs)
    existing = if socket.assigns.modal == :edit, do: socket.assigns.system
    workspace = socket.assigns.workspace

    with {:ok, prompt} <- extraction_prompt(workspace, attrs),
         {:ok, system} <- save_system(existing, workspace, attrs) do
      if prompt do
        start_thread(socket, system, attrs["repo_path"], prompt)
      else
        {:noreply, push_navigate(socket, to: "#{socket.assigns.catalog}/#{system.slug}")}
      end
    else
      {:error, reason} ->
        {:noreply, assign(socket, attrs: attrs, error: error(reason))}
    end
  end

  def handle_event("remove", _, %{assigns: %{system: %DesignSystem{} = system}} = socket) do
    case DesignSystems.delete(system) do
      {:ok, _} -> {:noreply, push_navigate(socket, to: socket.assigns.catalog)}
      _ -> {:noreply, assign(socket, error: "Could not remove this system. Try again.")}
    end
  end

  def handle_event("assign", %{"repo" => repo, "id" => value}, socket) do
    repo_key = if repo != "", do: repo

    id =
      Enum.find_value(socket.assigns.systems, fn system ->
        if to_string(system.id) == value, do: system.id
      end)

    with true <- value == "" or is_integer(id),
         {:ok, workspace} <- DesignSystems.assign_system(socket.assigns.workspace, repo_key, id) do
      label = if repo_key, do: Path.basename(repo_key), else: "Workspace default"
      {:noreply, assign(socket, workspace: workspace, error: nil, notice: "Saved assignment for #{label}.")}
    else
      _ -> {:noreply, assign(socket, error: "Choose a design system in this workspace.")}
    end
  end

  def handle_event("iterate", _, %{assigns: %{system: %DesignSystem{} = system}} = socket) do
    start_thread(socket, system, system.repo_path, nil)
  end

  @impl true
  def handle_async({:files, repo}, result, socket) do
    if socket.assigns.choices == :loading and socket.assigns.attrs["repo_path"] == repo do
      choices =
        case result do
          {:ok, files} -> files
          _ -> []
        end

      {:noreply, assign(socket, choices: choices)}
    else
      {:noreply, socket}
    end
  end

  defp extraction_prompt(ws, %{"source" => "repository", "repo_path" => path}) do
    if path in ws.repo_paths,
      do: {:ok, UrlIntake.repository_prompt()},
      else: {:error, "Choose a repository in this workspace."}
  end

  defp extraction_prompt(_ws, %{"source" => "url"} = attrs) do
    UrlIntake.prompt(attrs["url"],
      type: :system,
      local: attrs["local"] == "true",
      viewport: attrs["viewport"] || "1440"
    )
  end

  defp extraction_prompt(_, %{"source" => source})
       when source in ["package", "repo_paths", "new"],
       do: {:ok, nil}

  defp extraction_prompt(_, _), do: {:error, "Choose a source."}

  defp save_system(existing, workspace, attrs) do
    source = attrs["source"]

    values = %{
      name: String.trim(attrs["name"] || ""),
      description: attrs["description"],
      source_kind: source
    }

    case source do
      "package" ->
        persist(existing, workspace, Map.put(values, :package_path, attrs["package_path"]))

      "repo_paths" ->
        files =
          (attrs["files"] || "")
          |> String.split("\n")
          |> Enum.map(&String.trim/1)
          |> Enum.reject(&(&1 == ""))

        persist(
          existing,
          workspace,
          Map.merge(values, %{repo_path: attrs["repo_path"], artifact_paths: files})
        )

      _ ->
        DesignSystems.create_package(workspace, values.name, values.description)
    end
  end

  defp persist(nil, workspace, attrs), do: DesignSystems.create(workspace, attrs)
  defp persist(system, _, attrs), do: DesignSystems.update(system, attrs)

  defp start_thread(socket, system, repo_path, prompt) do
    workspace = socket.assigns.workspace
    repo = if repo_path in workspace.repo_paths, do: repo_path, else: List.first(workspace.repo_paths)

    with {:ok, path} <- iteration_path(workspace, system),
         {:ok, thread} <-
           Threads.create_thread(workspace, %{
             title: system.name,
             thread_type: "design",
             repo_path: repo,
             design_system_id: system.id,
             design_package_path: path
           }) do
      socket = if prompt, do: dispatch(socket, thread, prompt), else: socket
      {:noreply, push_navigate(socket, to: "/workspaces/#{workspace.id}/threads/#{thread.id}")}
    else
      _ when not is_nil(prompt) ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           "Design system saved, but extraction could not start. Choose Iterate in Design thread and send the extraction request there."
         )
         |> push_navigate(to: "#{socket.assigns.catalog}/#{system.slug}")}

      _ ->
        {:noreply,
         assign(socket,
           error: "Could not start the Design thread. Check the package and try again."
         )}
    end
  end

  defp iteration_path(workspace, system) do
    package = DesignSystems.inspect_system(system)

    cond do
      !package.valid? ->
        {:error, :invalid}

      system.source_kind == "repo_paths" or
          DesignArtifacts.inside_repo?(package.path, workspace.repo_paths) ->
        DesignArtifacts.scaffold_package(workspace, %{
          title: system.name,
          design_type: :system,
          design_system: system.slug
        })

      true ->
        {:ok, package.path}
    end
  end

  defp dispatch(socket, thread, prompt) do
    runtime = Application.get_env(:factory_harness_ui, :runtime_module, Runtime)

    with {:ok, _} <-
           Threads.create_message(thread, %{
             role: "user",
             author: "You",
             kind: "chat",
             body: prompt
           }),
         {:ok, _} <- runtime.run_planner(thread, prompt, mode: :design) do
      socket
    else
      _ ->
        put_flash(
          socket,
          :error,
          "The designer could not start. Check the planner settings and resend the request."
        )
    end
  end

  defp error(%Ecto.Changeset{errors: [{:slug, {"has already been taken", _}} | _]}),
    do: "That name is in use. Choose a different name."

  defp error(%Ecto.Changeset{errors: [{:slug, _} | _]}),
    do: "Include a letter or number in the name."

  defp error(%Ecto.Changeset{errors: [{_, {msg, _}} | _]}), do: msg
  defp error(msg) when is_binary(msg), do: msg
  defp error(_), do: "Check the directory and try again."

  # --- Render (PAL Native 3-Column Shell, Zero Toasts) ---

  @impl true
  def render(assigns) do
    ~H"""
    <div
      id="design-systems"
      phx-hook="DesignSwatches"
      class="flex h-screen w-screen overflow-hidden bg-white text-ink antialiased"
    >
      <!-- 52px Workspace Rail -->
      <nav
        aria-label="Workspaces"
        class="flex w-[52px] shrink-0 flex-col items-center justify-between border-r border-border bg-surface py-3"
      >
        <div class="flex flex-col items-center gap-2">
          <.link
            navigate={~p"/"}
            title="Home"
            class="mb-1 flex h-8 w-8 items-center justify-center rounded-[9px]"
          >
            <.pal_brand_mark />
          </.link>
          <div :for={ws <- @workspaces} class="relative flex items-center justify-center">
            <span
              :if={ws.id == @workspace.id}
              class="absolute -left-[10px] h-4 w-[3px] rounded-r-full bg-pine"
              aria-hidden="true"
            >
            </span>
            <.link
              navigate={~p"/workspaces/#{ws.id}/design-systems"}
              title={ws.name}
              class={[
                "flex h-8 w-8 items-center justify-center rounded-[8px] border text-[11.5px] font-semibold transition-colors",
                ws.id == @workspace.id && "border-pine-border bg-white text-pine-fg",
                ws.id != @workspace.id &&
                  "border-border bg-canvas text-ink-2 hover:bg-white hover:text-ink"
              ]}
            >
              {workspace_initials(ws.name)}
            </.link>
          </div>
        </div>
        <div class="flex flex-col items-center gap-1.5">
          <.link
            navigate={~p"/models"}
            title="Models"
            class="flex h-8 w-8 items-center justify-center rounded-[8px] border border-border bg-white text-muted hover:bg-canvas hover:text-ink"
          >
            <.sliders_icon />
          </.link>
          <.link
            navigate={~p"/accounts"}
            title="Accounts & credentials"
            class="flex h-8 w-8 items-center justify-center rounded-[8px] border border-border bg-white text-muted hover:bg-canvas hover:text-ink"
          >
            <.key_icon />
          </.link>
        </div>
      </nav>

      <!-- 224px Workspace Sidebar -->
      <aside
        aria-label="Workspace navigation"
        class="hidden w-[224px] shrink-0 flex-col border-r border-border bg-canvas md:flex"
      >
        <div class="flex h-[52px] shrink-0 items-center justify-between gap-2 border-b border-border px-3.5">
          <.link
            navigate={~p"/workspaces/#{@workspace.id}"}
            class="truncate text-[15px] font-semibold tracking-[-0.02em] text-ink hover:text-pine-fg"
          >
            {@workspace.name}
          </.link>
          <span class="shrink-0 rounded-pill bg-white px-2 py-0.5 font-mono text-[10px] text-muted ring-1 ring-border">
            {length(@workspace.repo_paths)} {if length(@workspace.repo_paths) == 1, do: "repo", else: "repos"}
          </span>
        </div>

        <div class="min-h-0 flex-1 space-y-4 overflow-y-auto px-2 py-2.5 text-[13px]">
          <div class="space-y-0.5">
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/general"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              <span class="mr-1.5 font-mono text-muted">#</span>general
            </.link>
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/epics"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              Epics
            </.link>
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/journeys"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              Journeys
            </.link>
            <.link
              navigate={@catalog}
              class="flex h-8 items-center justify-between rounded-control border border-pine-border bg-pine-bg px-2.5 font-semibold text-pine-fg"
            >
              <span class="flex items-center gap-2">
                <.palette_icon />
                <span>Design Systems</span>
              </span>
              <span class="font-mono text-[10.5px]">{length(@systems)}</span>
            </.link>
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/environment"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              Environment
            </.link>
          </div>

          <div :if={@design_threads != []} class="border-t border-border pt-3">
            <div class="mb-1 px-2.5 text-[11px] font-semibold uppercase tracking-wide text-muted">
              Design Threads
            </div>
            <div class="space-y-0.5 text-[12.5px]">
              <.link
                :for={t <- Enum.take(@design_threads, 8)}
                navigate={~p"/workspaces/#{@workspace.id}/threads/#{t.id}"}
                class="flex h-7 items-center truncate rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
              >
                <span class="mr-1 font-mono text-muted">#</span>
                <span class="truncate">{t.slug || t.title}</span>
              </.link>
            </div>
          </div>
        </div>
      </aside>

      <!-- Main Stage -->
      <main class="relative flex min-h-0 min-w-0 flex-1 flex-col overflow-hidden bg-white">
        <%= if @system do %>
          <.workbench
            workspace={@workspace}
            system={@system}
            package={@package}
            catalog={@catalog}
            threads={@threads}
            refresh={@refresh}
            refreshed?={@refreshed?}
            tab={@tab}
            tabs={@tabs}
            export_tab={@export_tab}
            modal={@modal}
            error={@error}
            notice={@notice}
          />
        <% else %>
          <.catalog
            cards={@cards}
            systems={@systems}
            workspace={@workspace}
            catalog={@catalog}
            modal={@modal}
            error={@error}
            notice={@notice}
          />
        <% end %>

        <.editor
          :if={@modal}
          modal={@modal}
          attrs={@attrs}
          workspace={@workspace}
          sources={@sources}
          choices={@choices}
          error={@error}
        />
      </main>
    </div>
    """
  end

  # --- Catalog View ---

  defp catalog(assigns) do
    ~H"""
    <header class="flex h-[52px] shrink-0 items-center justify-between gap-3 border-b border-border px-6">
      <div class="flex min-w-0 items-center gap-2.5">
        <h1 class="truncate text-[17px] font-semibold tracking-[-0.02em] text-ink">
          Design systems
        </h1>
        <span class="shrink-0 rounded-pill bg-canvas px-2 py-0.5 font-mono text-[11px] text-muted">
          {length(@cards)} {if length(@cards) == 1, do: "package", else: "packages"}
        </span>
      </div>
      <div class="flex shrink-0 items-center gap-2">
        <button
          :if={@cards != []}
          type="button"
          phx-click="add"
          phx-value-source="repository"
          class="hidden h-8 cursor-pointer items-center gap-1.5 rounded-control border border-border-strong bg-white px-3 text-[12px] font-semibold text-ink-2 hover:bg-canvas sm:inline-flex"
        >
          <.repo_icon />
          <span>From repository</span>
        </button>
        <button
          :if={@cards != []}
          type="button"
          phx-click="add"
          phx-value-source="url"
          class="hidden h-8 cursor-pointer items-center gap-1.5 rounded-control border border-border-strong bg-white px-3 text-[12px] font-semibold text-ink-2 hover:bg-canvas sm:inline-flex"
        >
          <.globe_icon />
          <span>From URL</span>
        </button>
        <button
          type="button"
          phx-click="add"
          class={[
            "inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-control px-3.5 text-[12.5px] font-semibold",
            is_nil(@modal) && "bg-cta text-white hover:bg-cta-hover",
            not is_nil(@modal) && "border border-border-strong bg-white text-ink hover:bg-surface"
          ]}
        >
          <.plus_icon />
          <span>Add design system</span>
        </button>
      </div>
    </header>

    <div class="min-h-0 flex-1 overflow-y-auto px-6 py-6">
      <div class="mx-auto max-w-[1040px] space-y-6">
        <p
          :if={@error && !@modal}
          role="alert"
          class="border-l-[3px] border-l-error bg-error-bg/70 px-3.5 py-2 text-[12.5px] font-medium text-error-fg"
        >
          {@error}
        </p>
        <p
          :if={@notice && !@error}
          role="status"
          class="border-l-[3px] border-l-pine bg-pine-bg/60 px-3.5 py-2 text-[12.5px] font-medium text-pine-fg"
        >
          {@notice}
        </p>

        <%= if @cards == [] do %>
          <!-- Calm Prompt-First Blank Slate (zero dashed boxes) -->
          <section aria-label="Get started with design systems" class="mx-auto max-w-[680px] space-y-6 py-8">
            <div class="space-y-1.5">
              <div class="font-mono text-[11px] font-semibold uppercase tracking-wide text-pine-fg">
                Shared Visual Language
              </div>
              <h2 class="text-[21px] font-semibold tracking-[-0.02em] text-ink">
                No design systems yet
              </h2>
              <p class="text-[13.5px] leading-[1.6] text-muted">
                Link a package, choose repository files, or extract tokens and specimens from an existing product so Designer and Builder stay aligned across threads.
              </p>
            </div>

            <div class="divide-y divide-border border-y border-border">
              <button
                type="button"
                phx-click="add"
                phx-value-source="repository"
                class="flex w-full cursor-pointer items-center justify-between gap-4 px-2 py-4 text-left transition-colors hover:bg-canvas"
              >
                <div class="flex items-start gap-3">
                  <span class="mt-0.5 flex h-8 w-8 shrink-0 items-center justify-center rounded-control bg-pine-bg text-pine-fg">
                    <.repo_icon />
                  </span>
                  <div>
                    <div class="text-[14px] font-semibold text-ink">Extract from repository</div>
                    <div class="mt-0.5 text-[12.5px] text-muted">
                      Have the Designer inspect a workspace checkout and generate specimens, tokens, and DESIGN.md.
                    </div>
                  </div>
                </div>
                <span class="shrink-0 text-[12.5px] font-semibold text-pine-fg">From repository →</span>
              </button>

              <button
                type="button"
                phx-click="add"
                phx-value-source="url"
                class="flex w-full cursor-pointer items-center justify-between gap-4 px-2 py-4 text-left transition-colors hover:bg-canvas"
              >
                <div class="flex items-start gap-3">
                  <span class="mt-0.5 flex h-8 w-8 shrink-0 items-center justify-center rounded-control bg-pine-bg text-pine-fg">
                    <.globe_icon />
                  </span>
                  <div>
                    <div class="text-[14px] font-semibold text-ink">Extract from live URL</div>
                    <div class="mt-0.5 text-[12.5px] text-muted">
                      Capture a public page or local app at desktop or mobile viewport and synthesize a system package.
                    </div>
                  </div>
                </div>
                <span class="shrink-0 text-[12.5px] font-semibold text-pine-fg">From URL →</span>
              </button>

              <button
                type="button"
                phx-click="add"
                phx-value-source="repo_paths"
                class="flex w-full cursor-pointer items-center justify-between gap-4 px-2 py-4 text-left transition-colors hover:bg-canvas"
              >
                <div class="flex items-start gap-3">
                  <span class="mt-0.5 flex h-8 w-8 shrink-0 items-center justify-center rounded-control bg-surface text-ink-2">
                    <.folder_icon />
                  </span>
                  <div>
                    <div class="text-[14px] font-semibold text-ink">Select repository files or link a package</div>
                    <div class="mt-0.5 text-[12.5px] text-muted">
                      Point directly to existing HTML specimens, CSS tokens, or Markdown guides in your checkout.
                    </div>
                  </div>
                </div>
                <span class="shrink-0 text-[12.5px] font-semibold text-ink-2">Link files →</span>
              </button>
            </div>
          </section>
        <% else %>
          <!-- Inline Active Bindings Matrix -->
          <section aria-label="Assignments" class="border-y border-border bg-canvas/65 px-4 py-3">
            <div class="flex flex-wrap items-center justify-between gap-2">
              <div class="text-[11px] font-semibold uppercase tracking-wide text-muted">
                Active Bindings
                <span class="font-normal normal-case text-muted">
                  — injected automatically into Design &amp; Spec threads
                </span>
              </div>
              <span class="font-mono text-[10.5px] text-pine-fg">Auto-saved on change</span>
            </div>
            <div class="mt-2.5 grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
              <div :for={row <- assignment_rows(@workspace)}>
                <form id={row.id} phx-change="assign" class="block">
                  <input type="hidden" name="repo" value={row.repo} />
                  <label class="block">
                    <span
                      title={row.title}
                      class={[
                        "block truncate font-mono text-[11px]",
                        row.highlight? && "font-semibold text-pine-fg",
                        not row.highlight? && "text-muted"
                      ]}
                    >
                      {row.label}
                    </span>
                    <select
                      name="id"
                      class={[
                        "mt-1 h-8 w-full cursor-pointer rounded-control border bg-white px-2 text-[12.5px] text-ink focus:border-pine focus:outline-none",
                        row.highlight? && "border-pine-border font-medium",
                        not row.highlight? && "border-border-strong"
                      ]}
                    >
                      <option value="">{if row.repo == "", do: "None", else: "Inherit default"}</option>
                      <option :for={system <- @systems} value={system.id} selected={row.selected == system.id}>
                        {system.name}
                      </option>
                    </select>
                  </label>
                </form>
              </div>
            </div>
          </section>

          <!-- Open Square-Rail System Ledger -->
          <section aria-label="Systems">
            <div class="mb-2 flex items-center justify-between">
              <h2 class="font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
                Design System Packages ({length(@cards)})
              </h2>
              <span class="text-[12px] text-muted">
                Open any system to inspect specimens, grouped tokens &amp; exports
              </span>
            </div>

            <div class="divide-y divide-border border-y border-border">
              <div
                :for={card <- @cards}
                class={[
                  "border-l-[3px] py-4 pl-4 pr-3 transition-colors hover:bg-canvas/75",
                  @workspace.default_design_system_id == card.system.id &&
                    "border-l-pine bg-pine-bg/20",
                  @workspace.default_design_system_id != card.system.id && "border-l-transparent"
                ]}
              >
                <% bound = bound_repos_for(@workspace, card.system.id) %>
                <div class="flex flex-wrap items-start justify-between gap-4">
                  <.link
                    navigate={"#{@catalog}/#{card.system.slug}"}
                    class="min-w-0 flex-1 text-left"
                  >
                    <div class="flex flex-wrap items-center gap-2">
                      <span class="text-[15.5px] font-semibold text-ink">{card.system.name}</span>
                      <span
                        :if={@workspace.default_design_system_id == card.system.id}
                        class="rounded-pill bg-pine-bg px-2 py-0.5 font-mono text-[10.5px] font-semibold text-pine-fg"
                      >
                        Workspace default
                      </span>
                      <span class="rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[10.5px] text-muted">
                        {if card.system.source_kind == "repo_paths", do: "repo files", else: "package"}
                      </span>
                    </div>

                    <p :if={card.system.description} class="mt-1 max-w-[66ch] text-[13px] text-ink-2">
                      {card.system.description}
                    </p>
                    <p :if={card.error} class="mt-1 text-[12.5px] font-medium text-error-fg">
                      {card.error}
                    </p>

                    <div :if={!card.error} class="mt-2.5 flex flex-wrap items-center gap-3.5 text-[12px]">
                      <div :if={card.swatches != []} class="flex items-center gap-1" title="Palette tokens">
                        <span
                          :for={color <- Enum.take(card.swatches, 6)}
                          data-swatch={color}
                          title={color}
                          class="h-4 w-4 rounded-[4px] ring-1 ring-inset ring-ink/25"
                        >
                        </span>
                      </div>
                      <span
                        :if={card.display_font}
                        class="border-l border-border pl-3 text-[12px] text-ink-2"
                      >
                        <b class="font-semibold text-ink">Aa</b>
                        <span class="ml-1 text-muted">
                          {card.display_font}{if card.mono_font, do: " · #{card.mono_font}", else: ""}
                        </span>
                      </span>
                      <span class="font-mono text-[11.5px] tabular-nums text-muted">
                        <b class="text-ink">{card.specimens}</b>
                        HTML {if card.specimens == 1, do: "specimen", else: "specimens"} ·
                        <b class="text-ink">{card.guides}</b>
                        Markdown {if card.guides == 1, do: "guide", else: "guides"} ·
                        <b class="text-ink">{card.tokens}</b>
                        CSS {if card.tokens == 1, do: "token", else: "tokens"}
                      </span>
                    </div>

                    <div class="mt-2 flex flex-wrap items-center gap-1.5 font-mono text-[11px] text-muted">
                      <span>Bound:</span>
                      <%= if bound != [] do %>
                        <span
                          :for={repo <- bound}
                          class="rounded-badge bg-white px-1.5 py-0.5 text-ink-2 ring-1 ring-border"
                        >
                          {Path.basename(repo)}
                        </span>
                      <% else %>
                        <span>No repos bound</span>
                      <% end %>
                    </div>
                  </.link>

                  <div class="flex shrink-0 items-center gap-2 pt-0.5">
                    <.link
                      navigate={"#{@catalog}/#{card.system.slug}"}
                      class="inline-flex h-8 items-center gap-1 rounded-control border border-border-strong bg-white px-3 text-[12px] font-semibold text-ink hover:bg-surface"
                    >
                      <span>Inspect</span>
                      <.arrow_right_icon />
                    </.link>
                  </div>
                </div>
              </div>
            </div>
          </section>
        <% end %>
      </div>
    </div>
    """
  end

  # --- Workbench Detail View ---

  defp workbench(assigns) do
    bound_repos = bound_repos_for(assigns.workspace, assigns.system.id)
    linked_threads = Enum.filter(assigns.threads, &(&1.design_system_id == assigns.system.id))

    assigns =
      assigns
      |> assign(:bound_repos, bound_repos)
      |> assign(:linked_threads, linked_threads)

    ~H"""
    <header class="flex h-[52px] shrink-0 items-center justify-between gap-3 border-b border-border px-6">
      <div class="flex min-w-0 items-center gap-2">
        <.link
          navigate={@catalog}
          class="inline-flex h-7 shrink-0 items-center gap-1 rounded-control px-2 text-[12.5px] font-medium text-muted hover:bg-canvas hover:text-ink"
        >
          <.arrow_left_icon />
          <span>Design systems</span>
        </.link>
        <span class="text-border-strong" aria-hidden="true">/</span>
        <h1 class="truncate text-[16.5px] font-semibold tracking-[-0.02em] text-ink">
          {@system.name}
        </h1>
        <span
          :if={@system.source_kind == "repo_paths"}
          class="hidden shrink-0 rounded-pill bg-canvas px-2 py-0.5 font-mono text-[10.5px] text-muted lg:inline"
        >
          {length(@system.artifact_paths)} tracked files
        </span>
      </div>

      <div class="flex shrink-0 items-center gap-1.5">
        <button
          type="button"
          phx-click="refresh"
          class={[
            "inline-flex h-8 cursor-pointer items-center gap-1 rounded-control border px-2.5 text-[12px] font-medium",
            @refreshed? && "border-pine-border bg-pine-bg text-pine-fg font-semibold",
            not @refreshed? && "border-border-strong bg-white text-ink-2 hover:bg-canvas"
          ]}
        >
          <.refresh_icon />
          <span>{if @refreshed?, do: "Refreshed ✓", else: "Refresh"}</span>
        </button>
        <button
          type="button"
          phx-click="edit"
          class="inline-flex h-8 cursor-pointer items-center gap-1 rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-medium text-ink-2 hover:bg-canvas"
        >
          <.edit_icon />
          <span>Edit system</span>
        </button>
        <button
          type="button"
          phx-click="remove"
          data-confirm={"Remove #{@system.name} and its assignments? The files will stay on disk."}
          class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-medium text-muted hover:border-error-border hover:bg-error-bg/60 hover:text-error-fg"
        >
          Remove system
        </button>
        <button
          :if={@package.valid?}
          type="button"
          phx-click="iterate"
          phx-disable-with="Opening…"
          class={[
            "inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-control px-3.5 text-[12.5px] font-semibold",
            is_nil(@modal) && "bg-cta text-white hover:bg-cta-hover",
            not is_nil(@modal) && "border border-border-strong bg-white text-ink hover:bg-surface"
          ]}
        >
          <.spark_icon />
          <span>Iterate in Design thread</span>
        </button>
      </div>
    </header>

    <!-- Seam-aligned 40px underline tab bar -->
    <nav
      aria-label="Design system"
      class="flex h-[40px] shrink-0 items-center justify-between border-b border-border bg-canvas/55 px-6 text-[12.5px]"
    >
      <div class="flex h-full items-stretch gap-5">
        <button
          :for={{key, label} <- @tabs}
          type="button"
          phx-click="tab"
          phx-value-tab={key}
          aria-pressed={to_string(@tab == key)}
          class={[
            "relative flex h-full cursor-pointer items-center border-b-2 transition-colors",
            @tab == key && "border-pine font-semibold text-pine-fg",
            @tab != key && "border-transparent font-medium text-muted hover:text-ink"
          ]}
        >
          <span>{tab_label_with_count(key, label, @package, @bound_repos)}</span>
        </button>
      </div>
      <span :if={@system.description} class="hidden truncate pl-4 text-[12px] text-ink-2 xl:inline">
        {@system.description}
      </span>
    </nav>

    <div class="min-h-0 flex-1 overflow-y-auto px-6 py-4">
      <p
        :if={(@package.error || @error) && !@modal}
        role="alert"
        class="mb-4 border-l-[3px] border-l-error bg-error-bg/70 px-3.5 py-2 text-[12.5px] font-medium text-error-fg"
      >
        {@package.error || @error}
      </p>

      <%= case @tab do %>
        <% "docs" -> %>
          <section class="mx-auto max-w-[780px] space-y-6 py-2">
            <p :if={@package.docs == []} class="text-[13.5px] text-muted">
              Add DESIGN.md, brief.md or Markdown guides to document this system.
            </p>
            <article
              :for={doc <- @package.docs}
              class="border-l-[3px] border-l-pine pl-4 space-y-2"
            >
              <h2 class="font-mono text-[12.5px] font-semibold text-pine-fg">{doc.rel}</h2>
              <div class="prose prose-sm max-w-none text-ink-2">
                <Markdown.markdown content={doc.content} />
              </div>
            </article>
          </section>
        <% "tokens" -> %>
          <.tokens
            theme={@package.theme}
            system={@system}
            brief={@package.brief_content}
            export_tab={@export_tab}
          />
        <% "usage" -> %>
          <div class="mx-auto max-w-[780px] space-y-6 py-2">
            <section>
              <h2 class="mb-2 font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
                Bound Repositories ({length(@bound_repos)})
              </h2>
              <%= if @bound_repos == [] do %>
                <p class="text-[13px] text-muted">
                  No repositories currently use this system. Assign it from the
                  <.link navigate={@catalog} class="font-semibold text-pine-fg hover:underline">
                    Design systems catalog
                  </.link>.
                </p>
              <% else %>
                <div class="divide-y divide-border border-y border-border text-[13px]">
                  <div :for={repo <- @bound_repos} class="flex items-center justify-between py-2.5">
                    <span class="font-mono font-semibold text-ink">{Path.basename(repo)}</span>
                    <span class="text-[12px] text-muted">
                      {if (@workspace.repo_design_system_map || %{})[repo] == @system.id,
                        do: "Explicit repo binding",
                        else: "Inherits workspace default"}
                    </span>
                  </div>
                </div>
              <% end %>
            </section>

            <section>
              <h2 class="mb-2 font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
                Linked Threads ({length(@linked_threads)})
              </h2>
              <%= if @linked_threads == [] do %>
                <p class="text-[13px] text-muted">
                  No Design or Spec threads are bound to this system yet. Click
                  <b class="font-semibold text-ink">Iterate in Design thread</b> to start one.
                </p>
              <% else %>
                <div class="divide-y divide-border border-y border-border text-[13px]">
                  <.link
                    :for={t <- @linked_threads}
                    navigate={~p"/workspaces/#{@workspace.id}/threads/#{t.id}"}
                    class="flex items-center justify-between py-2.5 hover:bg-canvas px-2 -mx-2"
                  >
                    <span class="font-mono font-medium text-pine-fg">#{t.slug || t.title}</span>
                    <span class="text-[12px] text-muted">{t.thread_type} · {t.status}</span>
                  </.link>
                </div>
              <% end %>
            </section>
          </div>
        <% _specimens -> %>
          <div class="ds-stage">
            <%= if @package.screens == [] do %>
              <div class="mx-auto max-w-[520px] py-12 text-center space-y-2">
                <h2 class="text-[17px] font-semibold text-ink">No specimens yet</h2>
                <p class="text-[13.5px] text-muted">
                  Open a Design thread to create the first HTML specimen and its companion guide.
                </p>
              </div>
            <% else %>
              <.live_component
                module={FactoryHarnessUiWeb.DesignStage}
                id="system-stage"
                refresh={@refresh}
                package={@package}
                workspace={@workspace}
                system={@system}
                thread={nil}
              />
            <% end %>
          </div>
      <% end %>
    </div>
    """
  end

  # --- Grouped Visual Tokens + Tabbed Export Rail ---

  defp tokens(assigns) do
    names =
      Map.keys(Map.merge(assigns.theme.light, assigns.theme.dark))
      |> Enum.sort()

    groups = group_tokens(names, assigns.theme)
    tailwind_code = ThemeTokens.export_tailwind_theme(assigns.system, assigns.theme)
    design_md_code = ThemeTokens.export_design_md(assigns.system, assigns.theme, assigns.brief)

    assigns =
      assigns
      |> assign(:names, names)
      |> assign(:groups, groups)
      |> assign(:tailwind_code, tailwind_code)
      |> assign(:design_md_code, design_md_code)

    ~H"""
    <div class="grid gap-6 py-1 xl:grid-cols-[minmax(0,1fr)_410px]">
      <div class="min-w-0 space-y-5">
        <p :if={@names == []} class="text-[13.5px] text-muted">
          No CSS tokens found. You can still use this system’s specimens and guides.
        </p>

        <section :for={grp <- @groups}>
          <div class={[
            "mb-1.5 grid items-center gap-3 font-mono text-[10.5px] font-semibold uppercase tracking-wide text-muted",
            grp.mode_split? && "grid-cols-[minmax(0,1.25fr)_minmax(0,1fr)_minmax(0,1fr)]",
            not grp.mode_split? && "grid-cols-[minmax(0,1.25fr)_minmax(0,2fr)]"
          ]}>
            <h2>{grp.title}</h2>
            <span :if={grp.mode_split?}>Light</span>
            <span :if={grp.mode_split?}>Dark</span>
            <span :if={not grp.mode_split?}>Value</span>
          </div>
          <div class="divide-y divide-border border-y border-border">
            <div
              :for={item <- grp.items}
              class={[
                "grid items-center gap-3 py-2 text-[12.5px]",
                grp.mode_split? && "grid-cols-[minmax(0,1.25fr)_minmax(0,1fr)_minmax(0,1fr)]",
                not grp.mode_split? && "grid-cols-[minmax(0,1.25fr)_minmax(0,2fr)]"
              ]}
            >
              <code class="truncate font-mono text-[12px] font-semibold text-ink">{item.name}</code>
              <%= if grp.mode_split? do %>
                <div class="min-w-0 truncate font-mono text-[11.5px] text-ink-2">
                  <.token_value value={item.light} tokens={@theme.light} />
                </div>
                <div class="min-w-0 truncate font-mono text-[11.5px] text-muted">
                  <.token_value value={item.dark} tokens={Map.merge(@theme.light, @theme.dark)} />
                </div>
              <% else %>
                <div class="min-w-0 truncate font-mono text-[11.5px] text-ink-2">
                  <.token_value value={item.light || item.dark} tokens={@theme.light} />
                </div>
              <% end %>
            </div>
          </div>
        </section>
      </div>

      <!-- Tabbed Export Rail -->
      <aside class="min-w-0 space-y-3">
        <% active_export = if @names == [], do: "design_md", else: @export_tab %>
        <% export_id = if active_export == "tailwind", do: "theme-css", else: "design-md" %>
        <% export_content =
          if active_export == "tailwind", do: @tailwind_code, else: @design_md_code %>

        <div class="flex items-center justify-between border-b border-border pb-2">
          <div class="flex items-center gap-4 text-[12.5px]">
            <button
              :if={@names != []}
              type="button"
              phx-click="export_tab"
              phx-value-tab="tailwind"
              class={[
                "cursor-pointer",
                active_export == "tailwind" && "font-semibold text-pine-fg",
                active_export != "tailwind" && "font-medium text-muted hover:text-ink"
              ]}
            >
              Tailwind @theme
            </button>
            <button
              type="button"
              phx-click="export_tab"
              phx-value-tab="design_md"
              class={[
                "cursor-pointer",
                active_export == "design_md" && "font-semibold text-pine-fg",
                active_export != "design_md" && "font-medium text-muted hover:text-ink"
              ]}
            >
              DESIGN.md
            </button>
          </div>
          <button
            type="button"
            data-copy-from={export_id}
            aria-live="polite"
            class="inline-flex h-7 cursor-pointer items-center gap-1 rounded-control border border-border-strong bg-white px-2.5 text-[11.5px] font-semibold text-ink-2 hover:bg-canvas"
          >
            Copy
          </button>
        </div>

        <pre
          id={export_id}
          aria-label={if active_export == "tailwind", do: "Tailwind @theme", else: "DESIGN.md"}
          class="max-h-[460px] overflow-y-auto whitespace-pre-wrap break-words border-l-[3px] border-l-pine bg-canvas p-3.5 font-mono text-[11.5px] leading-[1.6] text-ink"
        ><code>{export_content}</code></pre>
      </aside>
    </div>
    """
  end

  defp token_value(assigns) do
    color = if assigns.value, do: ThemeTokens.resolve_value(assigns.value, assigns.tokens)
    assigns = assign(assigns, color: if(DesignTokens.valid_preview_color?(color), do: color))

    ~H"""
    <span class="inline-flex max-w-full items-center gap-2">
      <span
        :if={@color}
        data-swatch={@color}
        class="inline-block h-3.5 w-3.5 shrink-0 rounded-[3px] ring-1 ring-inset ring-ink/25"
      >
      </span>
      <span class="truncate">{@value || "—"}</span>
    </span>
    """
  end

  # --- Right-Hand Slide-Over Add / Edit / Extract Drawer ---

  defp editor(assigns) do
    ~H"""
    <div
      class="fixed inset-0 z-50 flex justify-end bg-dark/30"
      role="dialog"
      aria-modal="true"
      aria-labelledby="ds-form-title"
    >
      <.focus_wrap
        id="ds-editor"
        phx-window-keydown="cancel"
        phx-key="Escape"
        phx-mounted={JS.focus_first()}
        class="flex h-full w-full max-w-[480px] flex-col border-l border-border bg-white shadow-xl"
      >
        <form id="ds-form" phx-change="change" phx-submit="save" class="flex min-h-0 flex-1 flex-col">
          <header class="flex h-[52px] shrink-0 items-center justify-between border-b border-border px-5">
            <h2 id="ds-form-title" class="text-[15px] font-semibold text-ink">
              {if @modal == :edit, do: "Edit design system", else: "Add design system"}
            </h2>
            <button
              type="button"
              phx-click="cancel"
              aria-label="Close"
              class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-canvas hover:text-ink"
            >
              <.x_icon />
            </button>
          </header>

          <div class="min-h-0 flex-1 space-y-4 overflow-y-auto p-5 text-[13px]">
            <label class="block">
              <span class="block text-[12px] font-semibold text-ink">Name</span>
              <input
                type="text"
                required
                name="system[name]"
                value={@attrs["name"]}
                maxlength="120"
                class="mt-1 h-9 w-full rounded-control border border-input-border bg-white px-3 text-[13px] text-ink focus:border-pine focus:outline-none"
              />
            </label>

            <label class="block">
              <span class="block text-[12px] font-semibold text-ink">Description (optional)</span>
              <input
                type="text"
                name="system[description]"
                value={@attrs["description"]}
                maxlength="500"
                class="mt-1 h-9 w-full rounded-control border border-input-border bg-white px-3 text-[13px] text-ink focus:border-pine focus:outline-none"
              />
            </label>

            <label class="block">
              <span class="block text-[12px] font-semibold text-ink">Source</span>
              <select
                name="system[source]"
                class="mt-1 h-9 w-full cursor-pointer rounded-control border border-input-border bg-white px-2.5 text-[13px] text-ink focus:border-pine focus:outline-none"
              >
                <option
                  :for={{key, label, _desc} <- @sources}
                  :if={@modal == :add or key in ["package", "repo_paths"]}
                  value={key}
                  selected={key == @attrs["source"]}
                >
                  {label}
                </option>
              </select>
            </label>

            <label :if={@attrs["source"] == "package"} class="block">
              <span class="block text-[12px] font-semibold text-ink">Local package directory</span>
              <input
                type="text"
                required
                name="system[package_path]"
                value={@attrs["package_path"]}
                class="mt-1 h-9 w-full rounded-control border border-input-border bg-white px-3 font-mono text-[12px] text-ink focus:border-pine focus:outline-none"
              />
            </label>

            <label :if={@attrs["source"] in ["repo_paths", "repository"]} class="block">
              <span class="block text-[12px] font-semibold text-ink">Repository</span>
              <select
                name="system[repo_path]"
                class="mt-1 h-9 w-full cursor-pointer rounded-control border border-input-border bg-white px-2.5 font-mono text-[12px] text-ink focus:border-pine focus:outline-none"
              >
                <option
                  :for={repo <- @workspace.repo_paths}
                  selected={repo == @attrs["repo_path"]}
                  value={repo}
                >
                  {repo}
                </option>
              </select>
            </label>

            <div :if={@attrs["source"] == "repo_paths"} class="space-y-3">
              <label class="block">
                <span class="block text-[12px] font-semibold text-ink">Repository files</span>
                <textarea
                  required
                  name="system[files]"
                  rows="4"
                  placeholder={"docs/DESIGN.md\nspecimens/index.html\ntheme.css"}
                  class="mt-1 block w-full rounded-control border border-input-border bg-white px-3 py-2 font-mono text-[12px] text-ink focus:border-pine focus:outline-none"
                >{@attrs["files"]}</textarea>
                <span class="mt-1 block text-[11.5px] text-muted">
                  Enter one relative HTML, Markdown or CSS path per line.
                </span>
              </label>

              <%= case @choices do %>
                <% nil -> %>
                  <button
                    type="button"
                    phx-click="browse"
                    class="inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-control border border-border-strong bg-white px-3 text-[12px] font-semibold text-ink hover:bg-canvas"
                  >
                    <.folder_icon />
                    <span>Browse files</span>
                  </button>
                <% :loading -> %>
                  <p role="status" class="text-[12px] text-muted">Loading files…</p>
                <% [] -> %>
                  <p role="status" class="text-[12px] text-muted">
                    No matching files in this checkout. Enter relative paths above.
                  </p>
                <% files -> %>
                  <label class="block">
                    <span class="block text-[12px] font-semibold text-ink">Filter files</span>
                    <input
                      type="search"
                      name="system[filter]"
                      value={@attrs["filter"]}
                      phx-debounce="200"
                      class="mt-1 h-8 w-full rounded-control border border-input-border bg-white px-2.5 text-[12.5px] text-ink focus:border-pine focus:outline-none"
                    />
                  </label>
                  <% filter = String.downcase(@attrs["filter"] || "") %>
                  <% selected = String.split(@attrs["files"] || "", "\n", trim: true) %>
                  <% matches =
                    files
                    |> Stream.filter(&String.contains?(String.downcase(&1), filter))
                    |> Enum.take(101) %>
                  <p :if={matches == []} class="text-[12px] text-muted">No matching files.</p>
                  <div :if={matches != []} class="ds-options">
                    <button
                      :for={file <- Enum.take(matches, 100)}
                      type="button"
                      phx-click="choose_file"
                      phx-value-path={file}
                      aria-pressed={to_string(file in selected)}
                    >
                      {if file in selected, do: "✓ ", else: "+ "}{file}
                    </button>
                  </div>
                  <p :if={length(matches) > 100} class="text-[11.5px] text-muted">
                    Showing the first 100 matches. Filter to narrow the list.
                  </p>
              <% end %>
            </div>

            <div :if={@attrs["source"] == "url"} class="space-y-3">
              <label class="block">
                <span class="block text-[12px] font-semibold text-ink">Page URL</span>
                <input
                  type="url"
                  name="system[url]"
                  required
                  value={@attrs["url"]}
                  maxlength="2048"
                  class="mt-1 h-9 w-full rounded-control border border-input-border bg-white px-3 font-mono text-[12px] text-ink focus:border-pine focus:outline-none"
                />
              </label>

              <div class="grid grid-cols-2 gap-3">
                <label class="block">
                  <span class="block text-[12px] font-semibold text-ink">Viewport</span>
                  <select
                    name="system[viewport]"
                    class="mt-1 h-9 w-full rounded-control border border-input-border bg-white px-2 text-[12.5px] text-ink focus:border-pine focus:outline-none"
                  >
                    <option
                      :for={size <- UrlIntake.viewport_presets()}
                      value={size.width}
                      selected={to_string(size.width) == @attrs["viewport"]}
                    >
                      {size.width} × {size.height}
                    </option>
                  </select>
                </label>

                <div class="flex items-end pb-2">
                  <input type="hidden" name="system[local]" value="false" />
                  <label class="inline-flex cursor-pointer items-center gap-2 text-[12.5px] text-ink-2">
                    <input
                      type="checkbox"
                      name="system[local]"
                      value="true"
                      checked={@attrs["local"] == "true"}
                      class="h-4 w-4 accent-pine"
                    />
                    <span>Capture local app</span>
                  </label>
                </div>
              </div>
              <p class="text-[11.5px] text-muted">
                Use public HTTPS or opt in to HTTP on localhost or 127.0.0.1 with a port.
              </p>
            </div>

            <div
              :if={@attrs["source"] in ["url", "repository"]}
              class="border-l-[3px] border-l-pine bg-canvas px-3 py-2 text-[12px] text-ink-2"
            >
              This opens a linked Design thread and starts the configured planner to extract specimens and tokens.
            </div>
            <div
              :if={@attrs["source"] == "new"}
              class="border-l-[3px] border-l-border-strong bg-canvas px-3 py-2 text-[12px] text-ink-2"
            >
              A new package will be created in this workspace’s local state directory.
            </div>

            <p
              :if={@error}
              role="alert"
              class="border-l-[3px] border-l-error bg-error-bg/70 px-3 py-2 text-[12.5px] font-medium text-error-fg"
            >
              {@error}
            </p>
          </div>

          <footer class="flex shrink-0 items-center justify-end gap-2 border-t border-border bg-canvas px-5 py-3">
            <button
              type="button"
              phx-click="cancel"
              class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink-2 hover:bg-surface"
            >
              Cancel
            </button>
            <button
              type="submit"
              phx-disable-with="Saving…"
              class="inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover disabled:opacity-60"
            >
              <%= cond do %>
                <% @modal == :edit -> %>
                  Save changes
                <% @attrs["source"] in ["url", "repository"] -> %>
                  Extract design system
                <% @attrs["source"] == "new" -> %>
                  Create package
                <% true -> %>
                  Add design system
              <% end %>
            </button>
          </footer>
        </form>
      </.focus_wrap>
    </div>
    """
  end

  # --- Helpers ---

  defp assignment_rows(workspace) do
    default_row = %{
      id: "ds-assignment-default",
      label: "Workspace default",
      title: "Workspace default",
      repo: "",
      selected: workspace.default_design_system_id,
      highlight?: true
    }

    repo_rows =
      workspace.repo_paths
      |> List.wrap()
      |> Enum.with_index(1)
      |> Enum.map(fn {repo, idx} ->
        %{
          id: "ds-assignment-repo-#{idx}",
          label: Path.basename(repo),
          title: repo,
          repo: repo,
          selected: (workspace.repo_design_system_map || %{})[repo],
          highlight?: false
        }
      end)

    [default_row | repo_rows]
  end

  defp bound_repos_for(workspace, system_id) do
    map = workspace.repo_design_system_map || %{}

    Enum.filter(workspace.repo_paths || [], fn repo ->
      effective = Map.get(map, repo) || workspace.default_design_system_id
      effective == system_id
    end)
  end

  defp tab_label_with_count("specimens", label, package, _repos),
    do: "#{label} (#{length(package.screens)})"

  defp tab_label_with_count("tokens", label, package, _repos),
    do: "#{label} (#{package.theme.token_count})"

  defp tab_label_with_count("docs", label, package, _repos),
    do: "#{label} (#{length(package.docs)})"

  defp tab_label_with_count("usage", label, _package, repos),
    do: "#{label} (#{length(repos)})"

  defp tab_label_with_count(_, label, _, _), do: label

  defp group_tokens(names, theme) do
    merged = Map.merge(theme.light, theme.dark)

    categorized =
      Enum.group_by(names, fn name ->
        lower = String.downcase(name)

        cond do
          String.contains?(lower, ["font", "leading", "tracking", "text-size"]) ->
            :typography

          String.contains?(lower, ["radius", "space", "gap", "padding", "width", "height"]) ->
            :geometry

          String.contains?(lower, ["ink", "text", "muted", "fg", "sublabel"]) ->
            :ink

          String.contains?(lower, ["accent", "pine", "cta", "brand", "error", "warn", "caution", "status", "waypoint", "selection", "primary"]) ->
            :brand

          String.contains?(lower, ["bg", "surface", "canvas", "rail", "border", "white", "chrome", "panel", "paper"]) ->
            :surfaces

          true ->
            :other
        end
      end)

    [
      {:surfaces, "Surfaces & Chrome"},
      {:brand, "Brand & Semantic"},
      {:ink, "Ink & Text"},
      {:typography, "Typography"},
      {:geometry, "Radii & Spacing"},
      {:other, "Other Tokens"}
    ]
    |> Enum.flat_map(fn {key, title} ->
      case Map.get(categorized, key, []) do
        [] ->
          []

        list ->
          items =
            Enum.map(list, fn name ->
              %{name: name, light: theme.light[name], dark: theme.dark[name]}
            end)

          mode_split? =
            Enum.any?(items, fn i ->
              light_val = i.light && ThemeTokens.resolve_value(i.light, theme.light)
              dark_val = i.dark && ThemeTokens.resolve_value(i.dark, merged)

              (not is_nil(i.dark) and i.light != i.dark) or
                DesignTokens.valid_preview_color?(light_val) or
                DesignTokens.valid_preview_color?(dark_val)
            end)

          [%{title: title, items: items, mode_split?: mode_split?}]
      end
    end)
  end

  defp extract_font_name(tokens, keys) when is_map(tokens) do
    Enum.find_value(keys, fn k ->
      case Map.get(tokens, k) do
        val when is_binary(val) and val != "" ->
          val
          |> String.split(",")
          |> List.first()
          |> to_string()
          |> String.trim()
          |> String.trim("\"")
          |> String.trim("'")

        _ ->
          nil
      end
    end)
  end

  defp extract_font_name(_, _), do: nil

  defp workspace_initials(name) when is_binary(name) do
    name
    |> String.split(~r/[\s_-]+/, trim: true)
    |> Enum.take(2)
    |> Enum.map_join("", &String.first/1)
    |> String.upcase()
    |> case do
      "" -> "WS"
      abbr -> abbr
    end
  end

  defp workspace_initials(_), do: "WS"

  # --- Inline SVG Icons ---

  defp pal_brand_mark(assigns) do
    ~H"""
    <svg class="h-8 w-8 shrink-0 rounded-[9px]" viewBox="0 0 128 128" fill="none" aria-hidden="true">
      <rect width="128" height="128" rx="28" fill="#196456" />
      <g fill="none" stroke="#F4F1EA" stroke-width="9.5" stroke-linecap="round" stroke-linejoin="round">
        <path d="M28 62 V26 H43 C55 26 55 46 43 46 H28" />
        <path d="M74 62 L84 31 C86 25 90 25 92 31 L102 62" />
        <path d="M78 50 H98" />
        <path d="M28 76 V91 C28 100 35 104 47 104 H88 C96 104 100 99 102 92" />
      </g>
    </svg>
    """
  end

  defp palette_icon(assigns) do
    ~H"""
    <svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <path d="M8 2a6 6 0 1 0 0 12h1a1.5 1.5 0 0 0 1.2-2.4c-.3-.4-.1-1.1.5-1.1H12a2 2 0 0 0 2-2A6 6 0 0 0 8 2Z" />
      <circle cx="5.2" cy="6.5" r=".8" fill="currentColor" />
      <circle cx="8" cy="5" r=".8" fill="currentColor" />
      <circle cx="10.8" cy="6.5" r=".8" fill="currentColor" />
    </svg>
    """
  end

  defp plus_icon(assigns) do
    ~H"""
    <svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" aria-hidden="true">
      <path d="M8 3.2v9.6M3.2 8h9.6" />
    </svg>
    """
  end

  defp repo_icon(assigns) do
    ~H"""
    <svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <path d="M3.5 2.5h7.5a1.5 1.5 0 0 1 1.5 1.5v9.5l-2-.8h-7A1.5 1.5 0 0 1 2 11.2V4a1.5 1.5 0 0 1 1.5-1.5Z" />
      <path d="M5 6h5M5 8.8h3.5" />
    </svg>
    """
  end

  defp globe_icon(assigns) do
    ~H"""
    <svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <circle cx="8" cy="8" r="5.8" />
      <path d="M2.5 8h11M8 2.2c1.7 1.6 2.5 3.6 2.5 5.8S9.7 12.2 8 13.8C6.3 12.2 5.5 10.2 5.5 8S6.3 3.8 8 2.2Z" />
    </svg>
    """
  end

  defp folder_icon(assigns) do
    ~H"""
    <svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <path d="M2.2 4.2A1.2 1.2 0 0 1 3.4 3h2.8l1.4 1.6h5A1.2 1.2 0 0 1 13.8 5.8v6A1.2 1.2 0 0 1 12.6 13H3.4a1.2 1.2 0 0 1-1.2-1.2Z" />
    </svg>
    """
  end

  defp spark_icon(assigns) do
    ~H"""
    <svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <path d="M8 2.2 9.4 6.6 13.8 8 9.4 9.4 8 13.8 6.6 9.4 2.2 8 6.6 6.6Z" />
    </svg>
    """
  end

  defp refresh_icon(assigns) do
    ~H"""
    <svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <path d="M13 8a5 5 0 1 1-1.3-3.3M13 2.8v2.7h-2.7" />
    </svg>
    """
  end

  defp edit_icon(assigns) do
    ~H"""
    <svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <path d="M10.8 2.8 13.2 5.2 5.6 12.8H3.2v-2.4Z" />
    </svg>
    """
  end

  defp arrow_right_icon(assigns) do
    ~H"""
    <svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <path d="M3.5 8h9M9 4.5 12.5 8 9 11.5" />
    </svg>
    """
  end

  defp arrow_left_icon(assigns) do
    ~H"""
    <svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <path d="M12.5 8h-9M7 4.5 3.5 8 7 11.5" />
    </svg>
    """
  end

  defp sliders_icon(assigns) do
    ~H"""
    <svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" aria-hidden="true">
      <path d="M2.5 4.5h11M2.5 8h11M2.5 11.5h11" />
      <circle cx="5.5" cy="4.5" r="1.4" fill="white" />
      <circle cx="10.5" cy="8" r="1.4" fill="white" />
      <circle cx="6.5" cy="11.5" r="1.4" fill="white" />
    </svg>
    """
  end

  defp key_icon(assigns) do
    ~H"""
    <svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <circle cx="5.5" cy="8" r="2.7" />
      <path d="M8.2 8h5.3M11.5 8v2.2M13.5 8v1.5" />
    </svg>
    """
  end

  defp x_icon(assigns) do
    ~H"""
    <svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" aria-hidden="true">
      <path d="m4.5 4.5 7 7M11.5 4.5l-7 7" />
    </svg>
    """
  end
end
