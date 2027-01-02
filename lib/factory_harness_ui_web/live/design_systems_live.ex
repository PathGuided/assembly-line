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
  alias FactoryHarnessUiWeb.{Markdown, WorkspaceShell}

  @sources [
    {"package", "Link local package",
     "Connect an existing folder with specimens, DESIGN.md, and theme.css."},
    {"repo_paths", "Select repository files",
     "Pick specific HTML, CSS, or Markdown files from a repo checkout."},
    {"new", "Create new package",
     "Scaffold a fresh design system package in local workspace state."},
    {"url", "Extract from URL",
     "Capture a public webpage or local app and extract tokens & specimens."},
    {"repository", "Extract from repository",
     "Have the Designer inspect a repository and synthesize a design system."}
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

      initial_tab =
        if params["tab"] in ~w(specimens docs tokens usage),
          do: params["tab"],
          else: "specimens"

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
          tab: initial_tab,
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

      {:noreply,
       assign(socket, workspace: workspace, error: nil, notice: "Saved assignment for #{label}.")}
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

    repo =
      if repo_path in workspace.repo_paths, do: repo_path, else: List.first(workspace.repo_paths)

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
    <WorkspaceShell.workspace_shell
      id="design-systems"
      hook="DesignSwatches"
      workspaces={@workspaces}
      workspace={@workspace}
      active_nav={:design_systems}
      workspace_switch_suffix="/design-systems"
      sidebar_counts={%{design_systems: length(@systems)}}
      provider_usage={@provider_usage}
    >
      <:sidebar_extra :if={@design_threads != []}>
        <div class="mb-1 px-2.5 text-[11px] font-semibold uppercase tracking-wide text-chrome-muted">
          Design Threads
        </div>
        <div class="space-y-0.5 text-[12.5px]">
          <.link
            :for={t <- Enum.take(@design_threads, 8)}
            navigate={~p"/workspaces/#{@workspace.id}/threads/#{t.id}"}
            class="flex h-7 items-center truncate rounded-[7px] px-2.5 text-chrome-ink/85 hover:bg-white/[0.08] hover:text-white"
          >
            <span class="mr-1 font-mono text-chrome-muted">#</span>
            <span class="truncate">{t.slug || t.title}</span>
          </.link>
        </div>
      </:sidebar_extra>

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
    </WorkspaceShell.workspace_shell>
    """
  end

  # --- Catalog View ---

  defp catalog(assigns) do
    ~H"""
    <header class="flex min-h-[52px] shrink-0 flex-wrap items-center justify-between gap-2 border-b border-hairline px-4 py-2 sm:px-6 md:h-[52px] md:flex-nowrap md:py-0">
      <div class="flex min-w-0 items-center gap-2.5">
        <h1 class="truncate font-display text-[17px] font-semibold tracking-[-0.02em] text-ink">
          Design systems
        </h1>
        <span class="hidden shrink-0 rounded-pill bg-canvas px-2 py-0.5 font-mono text-[11px] text-muted ring-1 ring-hairline sm:inline-flex">
          {length(@cards)} {if length(@cards) == 1, do: "package", else: "packages"}
        </span>
      </div>
      <div class="flex shrink-0 items-center gap-2">
        <button
          :if={@cards != []}
          type="button"
          phx-click="add"
          phx-value-source="repository"
          class="hidden h-8 cursor-pointer items-center gap-1.5 rounded-control border border-hairline-med bg-white px-3 text-[12px] font-semibold text-ink-2 transition-colors hover:bg-canvas sm:inline-flex"
        >
          <.repo_icon />
          <span>From repository</span>
        </button>
        <button
          :if={@cards != []}
          type="button"
          phx-click="add"
          phx-value-source="url"
          class="hidden h-8 cursor-pointer items-center gap-1.5 rounded-control border border-hairline-med bg-white px-3 text-[12px] font-semibold text-ink-2 transition-colors hover:bg-canvas sm:inline-flex"
        >
          <.globe_icon />
          <span>From URL</span>
        </button>
        <button
          type="button"
          phx-click="add"
          class={[
            "inline-flex min-h-[40px] cursor-pointer items-center gap-1.5 rounded-control px-3.5 text-[12.5px] font-semibold transition-colors md:h-8 md:min-h-0",
            is_nil(@modal) && "bg-cta text-white hover:bg-cta-hover",
            not is_nil(@modal) && "border border-hairline-med bg-white text-ink hover:bg-surface"
          ]}
        >
          <.plus_icon />
          <span>Add design system</span>
        </button>
      </div>
    </header>

    <div class="min-h-0 flex-1 overflow-y-auto px-4 py-5 sm:px-6 sm:py-6">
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
          <section
            aria-label="Get started with design systems"
            class="mx-auto max-w-[680px] space-y-6 py-8"
          >
            <div class="space-y-1.5">
              <div class="font-mono text-[11px] font-semibold uppercase tracking-wide text-pine-fg">
                Shared Visual Language
              </div>
              <h2 class="font-display text-[21px] font-semibold tracking-[-0.02em] text-ink">
                No design systems yet
              </h2>
              <p class="text-[13.5px] leading-[1.6] text-ink-2">
                Link a package, choose repository files, or extract tokens and specimens from an existing product so Designer and Builder stay aligned across threads.
              </p>
            </div>

            <div class="divide-y divide-hairline border-y border-hairline">
              <button
                type="button"
                phx-click="add"
                phx-value-source="repository"
                class="flex min-h-[56px] w-full cursor-pointer flex-wrap items-center justify-between gap-3 px-2 py-4 text-left transition-colors hover:bg-canvas sm:flex-nowrap"
              >
                <div class="flex min-w-0 items-start gap-3">
                  <span class="mt-0.5 flex h-8 w-8 shrink-0 items-center justify-center rounded-control bg-pine-bg text-pine-fg">
                    <.repo_icon />
                  </span>
                  <div class="min-w-0">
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
                class="flex min-h-[56px] w-full cursor-pointer flex-wrap items-center justify-between gap-3 px-2 py-4 text-left transition-colors hover:bg-canvas sm:flex-nowrap"
              >
                <div class="flex min-w-0 items-start gap-3">
                  <span class="mt-0.5 flex h-8 w-8 shrink-0 items-center justify-center rounded-control bg-pine-bg text-pine-fg">
                    <.globe_icon />
                  </span>
                  <div class="min-w-0">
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
                class="flex min-h-[56px] w-full cursor-pointer flex-wrap items-center justify-between gap-3 px-2 py-4 text-left transition-colors hover:bg-canvas sm:flex-nowrap"
              >
                <div class="flex min-w-0 items-start gap-3">
                  <span class="mt-0.5 flex h-8 w-8 shrink-0 items-center justify-center rounded-control bg-surface text-ink-2">
                    <.folder_icon />
                  </span>
                  <div class="min-w-0">
                    <div class="text-[14px] font-semibold text-ink">
                      Select repository files or link a package
                    </div>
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
          <section aria-label="Assignments" class="border-y border-hairline bg-canvas/65 px-4 py-3.5">
            <div class="flex flex-wrap items-center justify-between gap-2">
              <div class="text-[11px] font-semibold uppercase tracking-wide text-muted">
                Active Bindings
                <span class="font-normal normal-case text-ink-2">
                  — injected automatically into Design &amp; Spec threads
                </span>
              </div>
              <span class="font-mono text-[11px] text-pine-fg">Auto-saved on change</span>
            </div>
            <div class="mt-2.5 grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
              <div :for={row <- assignment_rows(@workspace)}>
                <form id={row.id} phx-change="assign" class="block">
                  <input type="hidden" name="repo" value={row.repo} />
                  <label class="block">
                    <span
                      title={row.title}
                      class={[
                        "block truncate font-mono text-[11.5px]",
                        row.highlight? && "font-semibold text-pine-fg",
                        not row.highlight? && "font-medium text-ink-2"
                      ]}
                    >
                      {row.label}
                    </span>
                    <select
                      name="id"
                      class={[
                        "mt-1 min-h-[40px] w-full cursor-pointer rounded-control border bg-white px-2.5 text-[12.5px] text-ink focus:border-pine focus:outline-none md:h-8 md:min-h-0 md:px-2",
                        row.highlight? && "border-pine-border font-medium",
                        not row.highlight? && "border-hairline-med"
                      ]}
                    >
                      <option value="">
                        {if row.repo == "", do: "None", else: "Inherit default"}
                      </option>
                      <option
                        :for={system <- @systems}
                        value={system.id}
                        selected={row.selected == system.id}
                      >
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
            <div class="mb-2 flex flex-wrap items-center justify-between gap-2">
              <h2 class="font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
                Design System Packages ({length(@cards)})
              </h2>
              <span class="text-[12px] text-muted">
                Open any system to inspect specimens, grouped tokens &amp; exports
              </span>
            </div>

            <div class="divide-y divide-hairline border-y border-hairline">
              <div
                :for={card <- @cards}
                class={[
                  "border-l-[3px] py-4 pl-3.5 pr-2 transition-colors hover:bg-canvas/75 sm:pl-4 sm:pr-3",
                  @workspace.default_design_system_id == card.system.id &&
                    "border-l-pine bg-pine-bg/20",
                  @workspace.default_design_system_id != card.system.id && "border-l-transparent"
                ]}
              >
                <% bound = bound_repos_for(@workspace, card.system.id) %>
                <div class="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between sm:gap-4">
                  <.link
                    navigate={"#{@catalog}/#{card.system.slug}"}
                    class="min-w-0 flex-1 text-left"
                  >
                    <div class="flex flex-wrap items-center gap-2">
                      <span class="font-display text-[16px] font-semibold text-ink">{card.system.name}</span>
                      <span
                        :if={@workspace.default_design_system_id == card.system.id}
                        class="rounded-pill bg-pine-bg px-2 py-0.5 font-mono text-[11px] font-semibold text-pine-fg"
                      >
                        Workspace default
                      </span>
                      <span class="rounded-badge bg-surface px-1.5 py-0.5 font-mono text-[11px] text-ink-2">
                        {if card.system.source_kind == "repo_paths", do: "repo files", else: "package"}
                      </span>
                    </div>

                    <p
                      :if={card.system.description}
                      class="mt-1 max-w-[66ch] text-[13px] leading-relaxed text-ink-2"
                    >
                      {card.system.description}
                    </p>
                    <p :if={card.error} class="mt-1 text-[12.5px] font-medium text-error-fg">
                      {card.error}
                    </p>

                    <div
                      :if={!card.error}
                      class="mt-2.5 flex flex-wrap items-center gap-x-3.5 gap-y-2 text-[12px]"
                    >
                      <div
                        :if={card.swatches != []}
                        class="flex items-center gap-1"
                        title="Palette tokens"
                      >
                        <span
                          :for={color <- Enum.take(card.swatches, 6)}
                          data-swatch={color}
                          title={color}
                          class="h-4 w-4 rounded-[4px] ring-1 ring-inset ring-ink/20"
                        ></span>
                      </div>
                      <span
                        :if={card.display_font}
                        class="text-[12px] text-ink-2 sm:border-l sm:border-hairline-med sm:pl-3"
                      >
                        <b class="font-semibold text-ink">Aa</b>
                        <span class="ml-1 text-ink-2">
                          {card.display_font}{if card.mono_font, do: " · #{card.mono_font}", else: ""}
                        </span>
                      </span>
                      <span class="flex flex-wrap items-center gap-x-2 gap-y-0.5 font-mono text-[11.5px] tabular-nums text-ink-2">
                        <span class="whitespace-nowrap">
                          <b class="text-ink">{card.specimens}</b>
                          HTML {if card.specimens == 1, do: "specimen", else: "specimens"}
                        </span>
                        <span class="text-muted" aria-hidden="true">·</span>
                        <span class="whitespace-nowrap">
                          <b class="text-ink">{card.guides}</b>
                          Markdown {if card.guides == 1, do: "guide", else: "guides"}
                        </span>
                        <span class="text-muted" aria-hidden="true">·</span>
                        <span class="whitespace-nowrap">
                          <b class="text-ink">{card.tokens}</b>
                          CSS {if card.tokens == 1, do: "token", else: "tokens"}
                        </span>
                      </span>
                    </div>

                    <div class="mt-2 flex flex-wrap items-center gap-1.5 font-mono text-[11.5px] text-muted">
                      <span>Bound:</span>
                      <%= if bound != [] do %>
                        <span
                          :for={repo <- bound}
                          class="rounded-badge bg-white px-1.5 py-0.5 text-ink-2 ring-1 ring-hairline-med"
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
                      class="inline-flex min-h-[40px] w-full items-center justify-center gap-1 rounded-control border border-hairline-med bg-white px-3 text-[12.5px] font-semibold text-ink transition-colors hover:bg-surface sm:w-auto md:h-8 md:min-h-0 md:text-[12px]"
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
    <header class="flex min-h-[52px] shrink-0 flex-wrap items-center justify-between gap-2 border-b border-hairline px-4 py-2 sm:px-6 md:h-[52px] md:flex-nowrap md:py-0">
      <div class="flex min-w-0 items-center gap-2">
        <.link
          navigate={@catalog}
          class="inline-flex min-h-[40px] shrink-0 items-center gap-1 rounded-control px-2 text-[12.5px] font-medium text-muted transition-colors hover:bg-canvas hover:text-ink md:h-7 md:min-h-0"
        >
          <.arrow_left_icon />
          <span class="hidden sm:inline">Design systems</span>
          <span class="sm:hidden">Catalog</span>
        </.link>
        <span class="text-hairline-med" aria-hidden="true">/</span>
        <h1 class="truncate font-display text-[16.5px] font-semibold tracking-[-0.02em] text-ink">
          {@system.name}
        </h1>
        <span
          :if={@system.source_kind == "repo_paths"}
          class="hidden shrink-0 rounded-pill bg-canvas px-2 py-0.5 font-mono text-[11px] text-muted ring-1 ring-hairline lg:inline"
        >
          {length(@system.artifact_paths)} tracked files
        </span>
      </div>

      <div class="flex flex-wrap items-center gap-1.5 sm:shrink-0">
        <button
          type="button"
          phx-click="refresh"
          class={[
            "inline-flex min-h-[40px] cursor-pointer items-center gap-1 rounded-control border px-2.5 text-[12px] font-medium transition-colors md:h-8 md:min-h-0",
            @refreshed? && "border-pine-border bg-pine-bg font-semibold text-pine-fg",
            not @refreshed? && "border-hairline-med bg-white text-ink-2 hover:bg-canvas"
          ]}
        >
          <.refresh_icon />
          <span>{if @refreshed?, do: "Refreshed ✓", else: "Refresh"}</span>
        </button>
        <button
          type="button"
          phx-click="edit"
          class="inline-flex min-h-[40px] cursor-pointer items-center gap-1 rounded-control border border-hairline-med bg-white px-2.5 text-[12px] font-medium text-ink-2 transition-colors hover:bg-canvas md:h-8 md:min-h-0"
        >
          <.edit_icon />
          <span>Edit system</span>
        </button>
        <button
          type="button"
          phx-click="remove"
          data-confirm={"Remove #{@system.name} and its assignments? The files will stay on disk."}
          class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-2.5 text-[12px] font-medium text-muted transition-colors hover:border-error-border hover:bg-error-bg/60 hover:text-error-fg md:h-8 md:min-h-0"
        >
          Remove system
        </button>
        <button
          :if={@package.valid?}
          type="button"
          phx-click="iterate"
          phx-disable-with="Opening…"
          class={[
            "hidden h-8 cursor-pointer items-center gap-1.5 rounded-control px-3.5 text-[12.5px] font-semibold transition-colors md:inline-flex",
            is_nil(@modal) && "bg-cta text-white hover:bg-cta-hover",
            not is_nil(@modal) && "border border-hairline-med bg-white text-ink hover:bg-surface"
          ]}
        >
          <.spark_icon />
          <span>Iterate in Design thread</span>
        </button>
      </div>
    </header>

    <!-- Seam-aligned underline tab bar (wraps cleanly on phones with >= 40px tap targets) -->
    <nav
      aria-label="Design system"
      class="flex min-h-[42px] shrink-0 flex-wrap items-center justify-between gap-x-4 gap-y-1 border-b border-hairline bg-canvas/55 px-4 text-[12.5px] sm:px-6"
    >
      <div class="flex flex-wrap items-stretch gap-x-4 gap-y-0.5 sm:gap-x-5">
        <button
          :for={{key, label} <- @tabs}
          type="button"
          phx-click="tab"
          phx-value-tab={key}
          aria-pressed={to_string(@tab == key)}
          class={[
            "relative flex min-h-[40px] cursor-pointer items-center whitespace-nowrap border-b-2 transition-colors md:h-[42px] md:min-h-0",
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

    <div class="min-h-0 flex-1 overflow-y-auto px-4 py-4 sm:px-6">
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
              class="space-y-2 border-l-[3px] border-l-pine pl-4"
            >
              <h2 class="break-all font-mono text-[12.5px] font-semibold text-pine-fg">{doc.rel}</h2>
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
                  No repositories currently use this system. Assign it from the <.link
                    navigate={@catalog}
                    class="font-semibold text-pine-fg hover:underline"
                  >
                    Design systems catalog
                  </.link>.
                </p>
              <% else %>
                <div class="divide-y divide-hairline border-y border-hairline text-[13px]">
                  <div
                    :for={repo <- @bound_repos}
                    class="flex flex-wrap items-center justify-between gap-2 py-2.5"
                  >
                    <span class="font-mono font-semibold text-ink">{Path.basename(repo)}</span>
                    <span class="text-[12px] text-ink-2">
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
                  No Design or Spec threads are bound to this system yet.
                  <span class="hidden md:inline">
                    Click <b class="font-semibold text-ink">Iterate in Design thread</b> to start one.
                  </span>
                </p>
              <% else %>
                <div class="divide-y divide-hairline border-y border-hairline text-[13px]">
                  <.link
                    :for={t <- @linked_threads}
                    navigate={~p"/workspaces/#{@workspace.id}/threads/#{t.id}"}
                    class="-mx-2 flex min-h-[44px] flex-wrap items-center justify-between gap-2 px-2 py-2 transition-colors hover:bg-canvas md:min-h-0 md:py-2.5"
                  >
                    <span class="truncate font-mono font-medium text-pine-fg">
                      #{t.slug || t.title}
                    </span>
                    <span class="text-[12px] text-muted">{t.thread_type} · {t.status}</span>
                  </.link>
                </div>
              <% end %>
            </section>

            <section class="border-t border-hairline pt-4">
              <h2 class="mb-2 font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
                Related Surfaces
              </h2>
              <div class="flex flex-wrap items-center gap-2 text-[12.5px]">
                <.link
                  navigate={~p"/workspaces/#{@workspace.id}/journeys"}
                  class="inline-flex min-h-[40px] items-center rounded-control border border-hairline-med bg-white px-3 font-semibold text-ink-2 transition-colors hover:bg-canvas hover:text-ink md:h-8 md:min-h-0"
                >
                  Product Journeys →
                </.link>
                <.link
                  navigate={~p"/workspaces/#{@workspace.id}/qa"}
                  class="inline-flex min-h-[40px] items-center rounded-control border border-hairline-med bg-white px-3 font-semibold text-ink-2 transition-colors hover:bg-canvas hover:text-ink md:h-8 md:min-h-0"
                >
                  QA Workbench →
                </.link>
              </div>
            </section>
          </div>
        <% _specimens -> %>
          <div class="ds-stage">
            <%= if @package.screens == [] do %>
              <div class="mx-auto max-w-[520px] space-y-2 py-12 text-center">
                <h2 class="font-display text-[17px] font-semibold text-ink">No specimens yet</h2>
                <p class="text-[13.5px] text-muted">
                  Open a Design thread on desktop to create the first HTML specimen and its companion guide.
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

        <section :for={grp <- @groups} class="min-w-0">
          <div class="mb-1.5 flex items-center justify-between sm:hidden">
            <h2 class="font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
              {grp.title}
            </h2>
            <span class="font-mono text-[11px] text-muted">{length(grp.items)}</span>
          </div>
          <div class={[
            "mb-1.5 hidden items-center gap-3 font-mono text-[11px] font-semibold uppercase tracking-wide text-muted sm:grid",
            grp.mode_split? && "grid-cols-[minmax(0,1.25fr)_minmax(0,1fr)_minmax(0,1fr)]",
            not grp.mode_split? && "grid-cols-[minmax(0,1.25fr)_minmax(0,2fr)]"
          ]}>
            <h2>{grp.title}</h2>
            <span :if={grp.mode_split?}>Light</span>
            <span :if={grp.mode_split?}>Dark</span>
            <span :if={not grp.mode_split?}>Value</span>
          </div>
          <div class="divide-y divide-hairline border-y border-hairline">
            <div
              :for={item <- grp.items}
              class={[
                "flex flex-col gap-1.5 py-3 text-[12.5px] sm:grid sm:items-center sm:gap-3 sm:py-2.5",
                grp.mode_split? && "sm:grid-cols-[minmax(0,1.25fr)_minmax(0,1fr)_minmax(0,1fr)]",
                not grp.mode_split? && "sm:grid-cols-[minmax(0,1.25fr)_minmax(0,2fr)]"
              ]}
            >
              <code class="break-all font-mono text-[12.5px] font-semibold text-ink sm:truncate sm:text-[12px]">
                {item.name}
              </code>
              <%= if grp.mode_split? do %>
                <div class="grid grid-cols-1 gap-1.5 sm:contents">
                  <div class="flex min-w-0 items-center gap-2 font-mono text-[12px] text-ink-2 sm:block sm:truncate sm:text-[11.5px]">
                    <span class="w-10 shrink-0 font-sans text-[11px] font-medium text-muted sm:hidden">
                      Light
                    </span>
                    <.token_value value={item.light} tokens={@theme.light} />
                  </div>
                  <div class="flex min-w-0 items-center gap-2 font-mono text-[12px] text-ink-2 sm:block sm:truncate sm:text-[11.5px]">
                    <span class="w-10 shrink-0 font-sans text-[11px] font-medium text-muted sm:hidden">
                      Dark
                    </span>
                    <.token_value value={item.dark} tokens={Map.merge(@theme.light, @theme.dark)} />
                  </div>
                </div>
              <% else %>
                <div class="min-w-0 break-words font-mono text-[12px] text-ink-2 sm:truncate sm:text-[11.5px]">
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

        <div class="flex flex-wrap items-center justify-between gap-2 border-b border-hairline pb-2">
          <div class="flex items-center gap-4 text-[12.5px]">
            <button
              :if={@names != []}
              type="button"
              phx-click="export_tab"
              phx-value-tab="tailwind"
              class={[
                "inline-flex min-h-[40px] cursor-pointer items-center md:min-h-0",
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
                "inline-flex min-h-[40px] cursor-pointer items-center md:min-h-0",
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
            class="inline-flex min-h-[40px] cursor-pointer items-center gap-1 rounded-control border border-hairline-med bg-white px-3 text-[12px] font-semibold text-ink-2 transition-colors hover:bg-canvas md:h-7 md:min-h-0 md:px-2.5 md:text-[11.5px]"
          >
            Copy
          </button>
        </div>

        <pre
          id={export_id}
          aria-label={if active_export == "tailwind", do: "Tailwind @theme", else: "DESIGN.md"}
          class="max-h-[460px] max-w-full overflow-x-auto overflow-y-auto whitespace-pre-wrap break-all border-l-[3px] border-l-pine bg-canvas p-3.5 font-mono text-[11.5px] leading-[1.6] text-ink sm:break-words"
        ><code>{export_content}</code></pre>
      </aside>
    </div>
    """
  end

  defp token_value(assigns) do
    color = if assigns.value, do: ThemeTokens.resolve_value(assigns.value, assigns.tokens)
    assigns = assign(assigns, color: if(DesignTokens.valid_preview_color?(color), do: color))

    ~H"""
    <span class="inline-flex min-w-0 max-w-full items-center gap-2">
      <span
        :if={@color}
        data-swatch={@color}
        class="inline-block h-4 w-4 shrink-0 rounded-[4px] ring-1 ring-inset ring-ink/20"
      ></span>
      <span class="break-all sm:truncate">{@value || "—"}</span>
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
        class="flex h-full w-full max-w-[480px] flex-col border-l border-hairline bg-white shadow-xl"
      >
        <form id="ds-form" phx-change="change" phx-submit="save" class="flex min-h-0 flex-1 flex-col">
          <header class="flex h-[52px] shrink-0 items-center justify-between border-b border-hairline px-5">
            <h2 id="ds-form-title" class="font-display text-[15.5px] font-semibold text-ink">
              {if @modal == :edit, do: "Edit design system", else: "Add design system"}
            </h2>
            <button
              type="button"
              phx-click="cancel"
              aria-label="Close"
              class="flex h-10 w-10 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-canvas hover:text-ink md:h-7 md:w-7"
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

          <footer class="flex shrink-0 items-center justify-end gap-2 border-t border-hairline bg-canvas px-5 py-3">
            <button
              type="button"
              phx-click="cancel"
              class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3 text-[12.5px] font-semibold text-ink-2 hover:bg-surface md:h-8 md:min-h-0"
            >
              Cancel
            </button>
            <button
              type="submit"
              phx-disable-with="Saving…"
              class="inline-flex min-h-[40px] cursor-pointer items-center gap-1.5 rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover disabled:opacity-60 md:h-8 md:min-h-0"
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

          String.contains?(lower, [
            "accent",
            "pine",
            "cta",
            "brand",
            "error",
            "warn",
            "caution",
            "status",
            "waypoint",
            "selection",
            "primary"
          ]) ->
            :brand

          String.contains?(lower, [
            "bg",
            "surface",
            "canvas",
            "rail",
            "border",
            "white",
            "chrome",
            "panel",
            "paper"
          ]) ->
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

  # --- Inline SVG Icons ---

  defp plus_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      aria-hidden="true"
    >
      <path d="M8 3.2v9.6M3.2 8h9.6" />
    </svg>
    """
  end

  defp repo_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.5"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M3.5 2.5h7.5a1.5 1.5 0 0 1 1.5 1.5v9.5l-2-.8h-7A1.5 1.5 0 0 1 2 11.2V4a1.5 1.5 0 0 1 1.5-1.5Z" />
      <path d="M5 6h5M5 8.8h3.5" />
    </svg>
    """
  end

  defp globe_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.5"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <circle cx="8" cy="8" r="5.8" />
      <path d="M2.5 8h11M8 2.2c1.7 1.6 2.5 3.6 2.5 5.8S9.7 12.2 8 13.8C6.3 12.2 5.5 10.2 5.5 8S6.3 3.8 8 2.2Z" />
    </svg>
    """
  end

  defp folder_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.5"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M2.2 4.2A1.2 1.2 0 0 1 3.4 3h2.8l1.4 1.6h5A1.2 1.2 0 0 1 13.8 5.8v6A1.2 1.2 0 0 1 12.6 13H3.4a1.2 1.2 0 0 1-1.2-1.2Z" />
    </svg>
    """
  end

  defp spark_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.55"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M8 2.2 9.4 6.6 13.8 8 9.4 9.4 8 13.8 6.6 9.4 2.2 8 6.6 6.6Z" />
    </svg>
    """
  end

  defp refresh_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.6"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M13 8a5 5 0 1 1-1.3-3.3M13 2.8v2.7h-2.7" />
    </svg>
    """
  end

  defp edit_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.55"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M10.8 2.8 13.2 5.2 5.6 12.8H3.2v-2.4Z" />
    </svg>
    """
  end

  defp arrow_right_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.6"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M3.5 8h9M9 4.5 12.5 8 9 11.5" />
    </svg>
    """
  end

  defp arrow_left_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.6"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M12.5 8h-9M7 4.5 3.5 8 7 11.5" />
    </svg>
    """
  end

  defp x_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      aria-hidden="true"
    >
      <path d="m4.5 4.5 7 7M11.5 4.5l-7 7" />
    </svg>
    """
  end
end
