defmodule FactoryHarnessUiWeb.ThreadLive.DesignStudio do
  @moduledoc "Thread-level design context, composer attachments and handoff actions."
  use FactoryHarnessUiWeb, :html
  import Phoenix.LiveView, only: [put_flash: 3]
  alias FactoryHarnessUi.{DesignArtifacts, DesignSystems, Threads}
  alias FactoryHarnessUi.Design.{Handoff, JourneyBridge, Revisions, UrlIntake}
  alias FactoryHarnessUiWeb.DesignTools

  def reset(socket) do
    assign(socket,
      design_stage: false,
      design_refresh: 0,
      design_readiness: false,
      design_revision: nil,
      design_system: nil,
      design_systems: [],
      design_chips: [],
      design_audit: nil,
      design_journey_impact: nil,
      design_theme: nil,
      design_width: 1440,
      design_undo: nil
    )
  end

  def load(socket, thread, package) do
    if package do
      system = DesignSystems.resolve(thread)
      bundle = if system, do: DesignSystems.inspect_system(system), else: package

      audit =
        if socket.assigns.design_package == package && socket.assigns.design_theme == bundle.theme &&
             socket.assigns.design_audit do
          socket.assigns.design_audit
        else
          Handoff.audit_package(package, bundle.theme)
        end

      impact = JourneyBridge.package_impact(thread.workspace_id, package, audit.flow_graph)

      assign(socket,
        design_package: package,
        design_system: system,
        design_systems: DesignSystems.list(thread.workspace_id),
        design_theme: bundle.theme,
        design_audit: audit,
        design_journey_impact: impact
      )
    else
      socket
      |> reset()
      |> assign(design_package: nil, design_system: DesignSystems.resolve(thread))
    end
  end

  def reload(%{assigns: %{active_thread: %{thread_type: "design"} = t}} = socket) do
    Revisions.observe(t.workspace_id, t.design_package_path)
    load(socket, t, DesignArtifacts.inspect_package(t.design_package_path))
  end

  def reload(socket), do: socket

  def prepare(ws, %{"thread_type" => "design"} = attrs, prompt, params) do
    with {:ok, prompt} <- intake(prompt, params) do
      if String.trim(attrs["design_package_path"] || "") == "" do
        system = DesignSystems.resolve(%{workspace_id: ws.id, repo_path: attrs["repo_path"]})

        case DesignArtifacts.scaffold_package(ws, %{
               title: attrs["title"],
               design_system: system && system.slug
             }) do
          {:ok, path} -> {:ok, Map.put(attrs, "design_package_path", path), prompt}
          _ -> {:error, "Could not create the package. Check the workspace storage directory."}
        end
      else
        {:ok, attrs, prompt}
      end
    end
  end

  def prepare(_, attrs, prompt, _), do: {:ok, attrs, prompt}

  defp intake(prompt, params) do
    case String.trim(params["design_url"] || "") do
      "" ->
        {:ok, prompt}

      url ->
        with {:ok, text} <-
               UrlIntake.prompt(url,
                 local: params["design_local"] == "true",
                 viewport: params["design_width"] || 1440
               ) do
          {:ok, String.trim(prompt <> "\n\n" <> text)}
        end
    end
  end

  def event(_, _, %{assigns: %{design_package: nil}} = socket), do: socket

  def event("expand", _, socket) do
    socket |> reload() |> assign(design_stage: !socket.assigns.design_stage, sidebar_mode: nil)
  end

  def event("reload", _, socket), do: socket |> reload() |> update(:design_refresh, &(&1 + 1))
  def event("observe", _, socket), do: reload(socket)

  def event("readiness", _, socket),
    do: assign(socket, :design_readiness, !socket.assigns.design_readiness)

  def event("create", _, %{assigns: a} = socket) do
    with nil <- a.active_thread.design_package_path,
         {:ok, path} <-
           DesignArtifacts.scaffold_package(a.active_workspace, %{
             title: a.active_thread.title,
             design_system: a.design_system && a.design_system.slug
           }),
         {:ok, t} <- Threads.update_design_package_path(a.active_thread, path) do
      socket
      |> assign(
        active_thread: t,
        design_path_input: path,
        editing_design_path?: false,
        design_stage: true
      )
      |> reload()
    else
      _ -> put_flash(socket, :error, "Could not create a package. Check the workspace directory.")
    end
  end

  def event("bind", %{"system" => raw}, %{assigns: a} = socket) do
    system = Enum.find(a.design_systems, &(to_string(&1.id) == raw))

    with true <- raw == "" || !is_nil(system),
         {:ok, thread} <- DesignSystems.bind_thread(a.active_thread, system && system.id) do
      socket |> assign(:active_thread, thread) |> reload() |> update(:design_refresh, &(&1 + 1))
    else
      _ -> put_flash(socket, :error, "Choose a system from this workspace.")
    end
  end

  def event("snap", _, %{assigns: a} = socket) do
    case Handoff.snap_all_screens(
           a.active_workspace.id,
           a.design_package,
           a.design_theme,
           a.design_audit
         ) do
      {:ok, [_ | _] = revisions} ->
        ref = make_ref()
        Process.send_after(self(), {:expire_snap, ref}, 8_000)
        socket |> reload() |> assign(:design_undo, {ref, revisions})

      _ ->
        put_flash(
          socket,
          :error,
          "Could not snap these screens. Reload the package to check for changes."
        )
    end
  end

  def event("undo", _, %{assigns: %{design_undo: {_, revisions}} = a} = socket) do
    case Handoff.undo_batch_snap(a.active_workspace.id, a.design_package.path, revisions) do
      {:ok, _} ->
        socket |> reload() |> assign(:design_undo, nil)

      _ ->
        put_flash(socket, :error, "The screens changed again. Reload and review their history.")
    end
  end

  def event("remove", %{"id" => id}, socket) do
    update(socket, :design_chips, &Enum.reject(&1, fn chip -> chip.id == id end))
  end

  def event("suggest", %{"slug" => slug}, socket) do
    case DesignTools.suggestion(socket.assigns.active_thread, slug) do
      {:ok, label, text} -> attach(socket, label, text)
      _ -> socket
    end
  end

  def event(_, _, socket), do: socket

  def attach(%{assigns: %{design_package: nil}} = socket, _, _), do: socket

  def attach(socket, label, text) do
    chips = socket.assigns.design_chips
    chip = %{label: label, context: text, id: Ecto.UUID.generate()}

    cond do
      Enum.any?(chips, &(&1.context == text)) ->
        socket

      length(chips) >= 24 ->
        put_flash(socket, :error, "Remove an attachment before adding another.")

      true ->
        assign(socket, :design_chips, chips ++ [chip])
    end
  end

  def prompt(body, []), do: body
  def prompt(body, chips), do: body <> "\n\n" <> Enum.map_join(chips, "\n\n", & &1.context)

  def status(assigns) do
    ~H"""
    <div :if={@audit} class="studio-row">
      <strong>{Handoff.status(@audit)}</strong>
      <button :if={@audit.snappable_count > 0} type="button" phx-click="studio_snap">Snap before handoff</button>
      <.undo undo={@undo} />
    </div>
    """
  end

  def undo(assigns) do
    ~H"""
    <button :if={@undo} type="button" phx-click="studio_undo">{if elem(@undo, 0),
      do: "Undo batch snap",
      else: "Undo"}</button>
    """
  end

  attr :audit, :map, required: true
  attr :theme, :map, required: true
  attr :undo, :any, default: nil
  attr :journey_impact, :map, default: nil
  attr :workspace_id, :integer, default: nil

  def readiness(assigns) do
    ~H"""
    <aside
      class="studio-readiness"
      phx-window-keydown="studio_readiness"
      phx-key="Escape"
      role="dialog"
      aria-label="Handoff readiness"
    >
      <div class="studio-row">
        <h2 class="text-base font-semibold">Handoff readiness</h2>
        <button phx-click="studio_readiness">Close</button>
      </div>
      <strong>{Handoff.status(@audit)}</strong>
      <p>Review differences before creating a spec or epic. You can hand off any design.</p>
      <section
        :if={
          @journey_impact &&
            (@journey_impact.affected_journeys != [] ||
               @journey_impact.cross_surface_links != [] ||
               @journey_impact.surface_bindings != %{})
        }
        id="handoff-journey-impact"
        class="rounded-control border border-pine-border bg-pine-bg/40 p-3 text-[12.5px] space-y-1.5"
      >
        <p class="font-semibold text-pine-fg">
          Journey &amp; Seam Impact · {length(@journey_impact.affected_journeys)}
          {if length(@journey_impact.affected_journeys) == 1, do: "journey", else: "journeys"}
        </p>
        <p :if={@journey_impact.multi_repo_impact?} class="font-medium text-caution-fg">
          Cross-repo seams touched ({Enum.join(
            @journey_impact.blast_radius.touched_repositories,
            ", "
          )}) — consider creating an Epic.
        </p>
        <div :if={@journey_impact.affected_journeys != []} class="flex flex-wrap gap-1.5">
          <.link
            :for={jid <- @journey_impact.affected_journeys}
            navigate={if @workspace_id, do: "/workspaces/#{@workspace_id}/journeys/#{jid}", else: "#"}
            class="rounded-pill border border-pine-border bg-white px-2 py-0.5 font-mono text-[11px] font-semibold text-pine-fg hover:bg-pine hover:text-white"
          >
            {jid}
          </.link>
        </div>
      </section>
      <div class="flex flex-wrap gap-1">
        <code
          :for={key <- Map.keys(@theme.light) |> Enum.sort()}
          class="rounded bg-pine-bg p-1 text-xs text-pine-fg"
        >{key}</code>
      </div>
      <div class="studio-row">
        <button :if={@audit.snappable_count > 0} phx-click="studio_snap">Snap all screens to @theme</button>
        <.undo undo={@undo} />
      </div>
      <section :for={s <- @audit.screens} class="border-b border-border pb-3">
        <h3 class="font-semibold">{s.title}</h3>
        <%= if s.audit do %>
          <span :if={s.audit.drift_count == 0}>Clean</span>
          <p :for={issue <- s.audit.issues}>
            {issue.summary} <code>{Enum.join(issue.samples, ", ")}</code>
          </p>
        <% else %>
          Could not read screen. Reload the package.
        <% end %>
      </section>
    </aside>
    """
  end
end
