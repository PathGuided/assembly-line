defmodule FactoryHarnessUiWeb.DesignSystemsLive do
  @moduledoc "Workspace catalog, design system assignments and specimen workbench."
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
    {"package", "Link local package"},
    {"repo_paths", "Select repository files"},
    {"new", "Create new package"},
    {"url", "Extract from URL"},
    {"repository", "Extract from repository"}
  ]
  @tabs [{"specimens", "Specimens"}, {"docs", "Documentation"}, {"tokens", "Tokens"}]

  @impl true
  def mount(%{"workspace_id" => raw} = params, _session, socket) do
    with {id, ""} when id in 1..9_223_372_036_854_775_807 <- Integer.parse(raw),
         %{} = workspace <- Workspaces.get_workspace(id) do
      socket =
        assign(socket,
          workspace: workspace,
          modal: nil,
          choices: nil,
          error: nil,
          tab: "specimens",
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
          error: package.error
        }
      end

    assign(socket, systems: systems, cards: cards)
  end

  @impl true
  def handle_event("tab", %{"tab" => tab}, socket) when tab in ~w(specimens docs tokens) do
    {:noreply, assign(socket, tab: tab)}
  end

  def handle_event("refresh", _, %{assigns: %{system: system}} = socket)
      when not is_nil(system) do
    {:noreply,
     assign(socket,
       package: DesignSystems.inspect_system(system),
       refresh: socket.assigns.refresh + 1
     )}
  end

  def handle_event("add", params, socket) do
    attrs = %{
      "source" => params["source"] || "package",
      "repo_path" => hd(socket.assigns.workspace.repo_paths)
    }

    {:noreply, assign(socket, modal: :add, attrs: attrs, choices: nil, error: nil)}
  end

  def handle_event("edit", _, %{assigns: %{system: %DesignSystem{} = system}} = socket) do
    attrs = %{
      "source" => system.source_kind,
      "name" => system.name,
      "description" => system.description,
      "package_path" => system.package_path,
      "repo_path" => system.repo_path || hd(socket.assigns.workspace.repo_paths),
      "files" => Enum.join(system.artifact_paths, "\n")
    }

    {:noreply, assign(socket, modal: :edit, attrs: attrs, choices: nil, error: nil)}
  end

  def handle_event("cancel", _, socket), do: {:noreply, assign(socket, modal: nil, error: nil)}

  def handle_event("change", %{"system" => attrs}, socket) do
    prev = socket.assigns.attrs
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
    attrs = socket.assigns.attrs
    choices = socket.assigns.choices

    if is_list(choices) and path in choices do
      paths = String.split(attrs["files"] || "", "\n", trim: true)
      updated = if path in paths, do: List.delete(paths, path), else: paths ++ [path]
      {:noreply, assign(socket, attrs: Map.put(attrs, "files", Enum.join(updated, "\n")))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("save", %{"system" => attrs}, socket) do
    ws = socket.assigns.workspace

    with {:ok, prompt} <- extraction_prompt(ws, attrs),
         {:ok, system} <- save_system(socket.assigns.system, ws, attrs) do
      if prompt do
        start_thread(socket, system, attrs["repo_path"], prompt)
      else
        {:noreply, push_navigate(socket, to: "#{socket.assigns.catalog}/#{system.slug}")}
      end
    else
      {:error, reason} -> {:noreply, assign(socket, attrs: attrs, error: error(reason))}
    end
  end

  def handle_event("remove", _, %{assigns: %{system: %DesignSystem{} = system}} = socket) do
    case DesignSystems.delete(system) do
      {:ok, _} -> {:noreply, push_navigate(socket, to: socket.assigns.catalog)}
      _ -> {:noreply, assign(socket, error: "Could not remove this system. Try again.")}
    end
  end

  def handle_event("assign", %{"repo" => repo, "id" => value}, socket) do
    repo = if repo != "", do: repo

    id =
      Enum.find_value(socket.assigns.systems, fn system ->
        if to_string(system.id) == value, do: system.id
      end)

    with true <- value == "" or is_integer(id),
         {:ok, workspace} <- DesignSystems.assign_system(socket.assigns.workspace, repo, id) do
      {:noreply, assign(socket, workspace: workspace, error: nil)}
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
       when source in ["package", "repo_paths", "new"], do: {:ok, nil}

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
    repo = if repo_path in workspace.repo_paths, do: repo_path, else: hd(workspace.repo_paths)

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
      _ ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           "Could not start the Design thread. Check the package and try again."
         )
         |> push_navigate(to: "#{socket.assigns.catalog}/#{system.slug}")}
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

  @impl true
  def render(assigns) do
    ~H"""
    <main id="design-systems" class="ds-shell" phx-hook="DesignSwatches">
      <Layouts.flash_group flash={@flash} />
      <nav aria-label="Breadcrumb" class="ds-breadcrumb">
        <.link navigate={"/workspaces/#{@workspace.id}"}>{@workspace.name}</.link>
        <span aria-hidden="true">/</span>
        <.link :if={@system} navigate={@catalog}>Design systems</.link>
        <span :if={@system} aria-hidden="true">/</span>
        <span aria-current="page">{if @system, do: @system.name, else: "Design systems"}</span>
      </nav>
      <div class={["ds-body", @system && "ds-wide"]}>
        <p :if={@error && !@modal} class="ds-error" role="alert">{@error}</p>
        <%= if @system do %>
          <.workbench
            workspace={@workspace}
            system={@system}
            package={@package}
            refresh={@refresh}
            tab={@tab}
            tabs={@tabs}
          />
        <% else %>
          <.catalog cards={@cards} systems={@systems} workspace={@workspace} catalog={@catalog} />
        <% end %>
      </div>
      <.editor
        :if={@modal}
        modal={@modal}
        attrs={@attrs}
        workspace={@workspace}
        sources={@sources}
        \n
        choices={@choices}
        error={@error}
      />
    </main>
    """
  end

  defp catalog(assigns) do
    ~H"""
    <header class="ds-header">
      <h1>Design systems</h1>
      <button class="ds-button ds-primary" phx-click="add">Add design system</button>
    </header>
    <div class="ds-catalog">
      <section aria-label="Systems" class="ds-cards">
        <div :if={@cards == []} class="ds-empty">
          <h2>No design systems yet</h2>
          <p>
            Link a package or choose repository files to share specimens, guides and tokens across threads.
          </p>
        </div>
        <.link :for={card <- @cards} class="ds-card" navigate={"#{@catalog}/#{card.system.slug}"}>
          <div class="ds-swatches">
            <span :for={color <- card.swatches} data-swatch={color} title={color}></span>
          </div>
          <div class="ds-card-content">
            <h2>{card.system.name}</h2>
            <p :if={card.system.description}>{card.system.description}</p>
            <p :if={card.error} class="ds-error">{card.error}</p>
            <p :if={!card.error} class="ds-counts">
              {card.specimens} HTML specimens · {card.guides} Markdown guides · {card.tokens} CSS tokens
            </p>
          </div>
        </.link>
      </section>
      <aside>
        <section>
          <h2>Extract design system</h2>
          <p>Ask the designer to create a package from an existing product.</p>
          <div class="ds-actions">
            <button class="ds-button" phx-click="add" phx-value-source="repository">From repository</button>
            <button class="ds-button" phx-click="add" phx-value-source="url">From URL</button>
          </div>
        </section>
        <section :if={@systems != []}>
          <h2>Assignments</h2>
          <.assignment
            label="Workspace default"
            selected={@workspace.default_design_system_id}
            repo=""
            systems={@systems}
          />
          <.assignment
            :for={repo <- @workspace.repo_paths}
            repo={repo}
            label={repo}
            systems={@systems}
            selected={@workspace.repo_design_system_map[repo]}
          />
        </section>
      </aside>
    </div>
    """
  end

  defp assignment(assigns) do
    ~H"""
    <form
      class="ds-field"
      id={"ds-assignment-#{Base.url_encode64(@repo, padding: false)}"}
      phx-change="assign"
    >
      <input type="hidden" name="repo" value={@repo} />
      <label>
        {@label}
        <select name="id">
          <option value="">{if @repo == "", do: "None", else: "Use workspace default"}</option>
          <option :for={system <- @systems} value={system.id} selected={@selected == system.id}>
            {system.name}
          </option>
        </select>
      </label>
    </form>
    """
  end

  defp editor(assigns) do
    ~H"""
    <div class="ds-overlay" role="dialog" aria-modal="true" aria-labelledby="ds-form-title">
      <.focus_wrap
        id="ds-editor"
        phx-window-keydown="cancel"
        phx-key="Escape"
        phx-mounted={JS.focus_first()}
      >
        <form id="ds-form" phx-change="change" phx-submit="save">
          <h2 id="ds-form-title">
            {if @modal == :edit, do: "Edit design system", else: "Add design system"}
          </h2>
          <label class="ds-field">
            Name
            <input type="text" required name="system[name]" value={@attrs["name"]} maxlength="120" />
          </label>
          <label class="ds-field">
            Description (optional)
            <input
              type="text"
              name="system[description]"
              value={@attrs["description"]}
              maxlength="500"
            />
          </label>
          <label class="ds-field">
            Source
            <select name="system[source]">
              <option
                :for={{key, label} <- @sources}
                :if={@modal == :add or key in ["package", "repo_paths"]}
                value={key}
                selected={key == @attrs["source"]}
              >
                {label}
              </option>
            </select>
          </label>
          <label :if={@attrs["source"] == "package"} class="ds-field">
            Local package directory
            <input type="text" required name="system[package_path]" value={@attrs["package_path"]} />
          </label>
          <label :if={@attrs["source"] in ["repo_paths", "repository"]} class="ds-field">
            Repository
            <select name="system[repo_path]">
              <option
                :for={repo <- @workspace.repo_paths}
                selected={repo == @attrs["repo_path"]}
                value={repo}
              >
                {repo}
              </option>
            </select>
          </label>
          <label :if={@attrs["source"] == "repo_paths"} class="ds-field">
            Repository files <textarea
              required
              name="system[files]"
              rows="4"
              placeholder={"docs/DESIGN.md\nspecimens/index.html\ntheme.css"}
            >{@attrs["files"]}</textarea>
            <span>Enter one relative HTML, Markdown or CSS path per line.</span>
          </label>
          <div :if={@attrs["source"] == "repo_paths"}>
            <%= case @choices do %>
              <% nil -> %>
                <button type="button" class="ds-button" phx-click="browse">Browse files</button>
              <% :loading -> %>
                <p role="status">Loading files…</p>
              <% [] -> %>
                <p role="status">No matching files in this checkout. Enter relative paths above.</p>
              <% files -> %>
                <label class="ds-field">
                  Filter files
                  <input
                    type="search"
                    name="system[filter]"
                    value={@attrs["filter"]}
                    phx-debounce="200"
                  />
                </label>
                <% filter = String.downcase(@attrs["filter"] || "") %>
                <% selected = String.split(@attrs["files"] || "", "\n", trim: true) %>
                <% matches =
                  files
                  |> Stream.filter(&String.contains?(String.downcase(&1), filter))
                  |> Enum.take(101) %>
                <p :if={matches == []}>No matching files.</p>
                <div class="ds-options">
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
                <p :if={length(matches) > 100}>
                  Showing the first 100 matches. Filter to narrow the list.
                </p>
            <% end %>
          </div>
          <div :if={@attrs["source"] == "url"}>
            <label class="ds-field">
              Page URL
              <input type="url" name="system[url]" required value={@attrs["url"]} maxlength="2048" />
            </label>
            <label class="ds-field">
              Viewport
              <select name="system[viewport]">
                <option
                  :for={size <- UrlIntake.viewport_presets()}
                  value={size.width}
                  selected={to_string(size.width) == @attrs["viewport"]}
                >
                  {size.width} × {size.height}
                </option>
              </select>
            </label>
            <input type="hidden" name="system[local]" value="false" />
            <label class="ds-check">
              <input
                type="checkbox"
                name="system[local]"
                value="true"
                checked={@attrs["local"] == "true"}
              /> Capture local app
            </label>
            <p>Use public HTTPS or opt in to HTTP on localhost or 127.0.0.1 with a port.</p>
          </div>
          <p :if={@attrs["source"] in ["url", "repository"]}>
            This opens a Design thread and starts the configured planner.
          </p>
          <p :if={@attrs["source"] == "new"}>
            A new package will be created in this workspace’s local state directory.
          </p>
          <p :if={@error} class="ds-error" role="alert">{@error}</p>
          <footer class="ds-actions">
            <button type="button" class="ds-button" phx-click="cancel">Cancel</button>
            <button class="ds-button ds-primary" type="submit" phx-disable-with="Saving…">
              <%= cond do %>
                <% @modal == :edit -> %>
                  Save changes
                <% @attrs["source"] in ["url","repository"] -> %>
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

  defp workbench(assigns) do
    ~H"""
    <header class="ds-header">
      <div>
        <h1>{@system.name}</h1>
        <p :if={@system.description}>{@system.description}</p>
      </div>
      <div class="ds-actions">
        <button class="ds-button" phx-click="refresh">Refresh</button>
        <button class="ds-button" phx-click="edit">Edit system</button>
        <button
          class="ds-button"
          phx-click="remove"
          data-confirm={"Remove #{@system.name} and its assignments? The files will stay on disk."}
        >Remove system</button>
        <button
          :if={@package.valid?}
          class="ds-button ds-primary"
          phx-click="iterate"
          phx-disable-with="Opening…"
        >Iterate in Design thread</button>
      </div>
    </header>
    <p :if={@package.error} class="ds-error" role="alert">{@package.error}</p>
    <nav class="ds-tabs" aria-label="Design system">
      <button
        :for={{key, label} <- @tabs}
        phx-click="tab"
        phx-value-tab={key}
        aria-pressed={to_string(@tab == key)}
      >{label}</button>
    </nav>
    <%= case @tab do %>
      <% "docs" -> %>
        <section class="ds-docs">
          <p :if={@package.docs == []}>
            Add DESIGN.md, brief.md or Markdown guides to document this system.
          </p>
          <article :for={doc <- @package.docs}>
            <h2>{doc.rel}</h2>
            <Markdown.markdown content={doc.content} />
          </article>
        </section>
      <% "tokens" -> %>
        <.tokens theme={@package.theme} system={@system} brief={@package.brief_content} />
      <% _ -> %>
        <div class="ds-stage">
          <%= if @package.screens == [] do %>
            <div class="ds-empty">
              <h2>No specimens yet</h2>
              <p>Open a Design thread to create the first HTML specimen and its companion guide.</p>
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
    """
  end

  defp tokens(assigns) do
    assigns =
      assign(assigns,
        names: Map.keys(Map.merge(assigns.theme.light, assigns.theme.dark)) |> Enum.sort()
      )

    ~H"""
    <div class="ds-tokens">
      <section>
        <p :if={@names == []}>
          No CSS tokens found. You can still use this system’s specimens and guides.
        </p>
        <table :if={@names != []}>
          <thead>
            <tr>
              <th>Token</th><th>Light</th><th>Dark</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={name <- @names}>
              <th scope="row"><code>{name}</code></th>
              <td><.value value={@theme.light[name]} tokens={@theme.light} /></td>
              <td>
                <.value value={@theme.dark[name]} tokens={Map.merge(@theme.light, @theme.dark)} />
              </td>
            </tr>
          </tbody>
        </table>
      </section>
      <aside>
        <.export
          :if={@names != []}
          name="Tailwind @theme"
          id="theme-css"
          content={ThemeTokens.export_tailwind_theme(@system, @theme)}
        />
        <.export
          name="DESIGN.md"
          id="design-md"
          content={ThemeTokens.export_design_md(@system, @theme, @brief)}
        />
      </aside>
    </div>
    """
  end

  defp value(assigns) do
    color = if assigns.value, do: ThemeTokens.resolve_value(assigns.value, assigns.tokens)
    assigns = assign(assigns, color: if(DesignTokens.valid_preview_color?(color), do: color))

    ~H"""
    <span :if={@color} class="ds-chip" data-swatch={@color}></span>{@value || "—"}
    """
  end

  defp export(assigns) do
    ~H"""
    <section>
      <header class="ds-header">
        <h2>{@name}</h2>
        <button class="ds-button" data-copy-from={@id} aria-live="polite">Copy</button>
      </header>
      <textarea class="ds-code" readonly id={@id} aria-label={@name} rows="9">{@content}</textarea>
    </section>
    """
  end
end
