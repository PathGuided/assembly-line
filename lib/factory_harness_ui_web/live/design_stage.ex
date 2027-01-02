defmodule FactoryHarnessUiWeb.DesignStage do
  @moduledoc "Shared, scaled specimen and screen viewer. Editing is scoped to a Design thread."
  use FactoryHarnessUiWeb, :live_component

  alias FactoryHarnessUi.{DesignArtifacts, Journeys, Threads, Workspaces}
  alias FactoryHarnessUi.Journeys.State
  alias FactoryHarnessUi.Design.{CanvasLayout, FlowLinks, JourneyBridge, Revisions, Variants}
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUiWeb.{DesignTools, Markdown}
  alias FactoryHarnessUiWeb.ThreadLive.Helpers

  @widths [1440, 1024, 768, 390]

  def mount(socket) do
    {:ok,
     assign(socket,
       mode: :view,
       color: "source",
       breakpoint: 1440,
       screen: nil,
       selected: [],
       trail: [],
       pulse: false,
       capture: false,
       shortcuts: false,
       revisions: [],
       revision: nil,
       variants: [],
       error: nil,
       compact: false,
       requested_revision: nil,
       refresh: 0,
       widths: @widths,
       directions: Variants.directions(),
       layout: nil,
       workspace_surfaces: [],
       journey_impact: nil,
       surface_preview: nil
     )}
  end

  def update(%{action: {:mode, mode}}, socket) do
    {:ok, if(socket.assigns.screen, do: set_mode(socket, mode), else: socket)}
  end

  def update(%{action: :variants}, socket), do: {:ok, variants(socket)}

  def update(%{package: package} = attrs, socket) do
    socket = assign(socket, attrs)
    a = socket.assigns

    {screens, layout} =
      if a.thread && !a.compact,
        do: CanvasLayout.load(package.path, package.screens),
        else: {package.screens, nil}

    current = if a.compact, do: a.focus_id, else: a.screen && a.screen.id
    screen = Enum.find(screens, &(&1.id == current))

    workspace_surfaces =
      if a.thread && a.workspace, do: Journeys.list_surfaces(a.workspace.id), else: []

    journey_impact =
      if a.thread && a.workspace && a[:audit] do
        attrs[:journey_impact] ||
          JourneyBridge.package_impact(a.workspace.id, package, a.audit.flow_graph)
      else
        nil
      end

    socket =
      assign(socket,
        screens: screens,
        screen: screen,
        layout: layout,
        workspace_surfaces: workspace_surfaces,
        journey_impact: journey_impact,
        selected: Enum.filter(a.selected, fn id -> Enum.any?(screens, &(&1.id == id)) end)
      )

    socket =
      cond do
        a.thread && attrs[:revision_id] && attrs.revision_id != a.requested_revision ->
          open_revision(socket, attrs.revision_id)

        is_nil(screen) ->
          set_mode(socket, :view)

        a.mode == :history ->
          history(socket, a.revision && a.revision.id)

        true ->
          socket
      end

    {:ok, socket}
  end

  defp open_revision(socket, id) do
    a = socket.assigns
    socket = assign(socket, :requested_revision, id)

    with %{package_key: key, screen_rel: rel} when key == a.package.path <-
           Revisions.get(a.workspace.id, id),
         screen when not is_nil(screen) <- Enum.find(a.screens, &(&1.html_rel == rel)) do
      socket |> assign(screen: screen, mode: :history) |> history(id)
    else
      _ -> assign(socket, :error, "This version is unavailable.")
    end
  end

  defp set_mode(socket, mode) do
    socket =
      assign(socket,
        mode: mode,
        capture: false,
        error: nil,
        trail: [],
        pulse: false,
        revisions: [],
        revision: nil,
        variants: [],
        surface_preview: nil
      )

    case mode do
      :history -> history(socket, nil)
      :variants -> variants(socket)
      _ -> socket
    end
  end

  defp history(socket, id) do
    a = socket.assigns
    revisions = Revisions.list(a.workspace.id, a.package.path, a.screen.html_rel)
    revision = Enum.find(revisions, &(&1.id == id)) || List.first(revisions)
    assign(socket, revisions: revisions, revision: revision)
  end

  defp variants(%{assigns: %{mode: :variants} = a} = socket) do
    assign(socket, :variants, Variants.list(a.thread, a.screen.html_rel))
  end

  defp variants(socket), do: socket

  def handle_event("focus", %{"id" => id}, socket) do
    screen = Enum.find(socket.assigns.screens, &(&1.id == id))
    {:noreply, socket |> set_mode(:view) |> assign(:screen, screen)}
  end

  def handle_event("step", %{"step" => step}, %{assigns: %{screen: %{} = screen} = a} = socket) do
    index = Enum.find_index(a.screens, &(&1.id == screen.id))
    next = Integer.mod(index + if(step == "next", do: 1, else: -1), length(a.screens))
    handle_event("focus", %{"id" => Enum.at(a.screens, next).id}, socket)
  end

  def handle_event("width", %{"width" => width}, socket) do
    width = Enum.find(@widths, 1440, &(to_string(&1) == width))
    if socket.assigns.thread && !socket.assigns.compact, do: send(self(), {:design_width, width})
    {:noreply, assign(socket, :breakpoint, width)}
  end

  def handle_event("color", %{"choice" => color}, socket)
      when color in ["source", "light", "dark"], do: {:noreply, assign(socket, :color, color)}

  def handle_event("shortcuts", _, socket), do: {:noreply, update(socket, :shortcuts, &(!&1))}
  def handle_event("capture", _, socket), do: {:noreply, update(socket, :capture, &(!&1))}

  def handle_event("design_escape", _, %{assigns: a} = socket) do
    cond do
      a.surface_preview -> handle_event("close_surface_preview", %{}, socket)
      a.shortcuts -> handle_event("shortcuts", %{}, socket)
      a.mode != :view -> {:noreply, set_mode(socket, :view)}
      a.compact -> {:noreply, socket}
      true -> handle_event("focus", %{"id" => ""}, socket)
    end
  end

  def handle_event(
        "mode",
        %{"choice" => value},
        %{assigns: %{screen: %{}, thread: %{}, compact: false} = a} = socket
      ) do
    mode =
      case value do
        "play" -> :play
        "history" -> :history
        "variants" -> :variants
        _ -> :view
      end

    {:noreply, set_mode(socket, if(a.mode == mode, do: :view, else: mode))}
  end

  def handle_event("pulse", _, socket), do: {:noreply, update(socket, :pulse, &(!&1))}

  def handle_event("design_flow", %{"screen" => target}, %{assigns: %{mode: :play} = a} = socket) do
    socket = assign(socket, :surface_preview, nil)

    case FlowLinks.resolve_target(target, a.screens, from_id: a.screen.id) do
      {:ok, :back} ->
        case a.trail do
          [id | rest] ->
            screen = Enum.find(a.screens, &(&1.id == id)) || a.screen
            {:noreply, assign(socket, screen: screen, trail: rest, error: nil)}

          _ ->
            {:noreply, socket}
        end

      {:ok, {:screen, screen}} ->
        {:noreply,
         assign(socket,
           screen: screen,
           trail: Enum.take([a.screen.id | a.trail], 100),
           error: nil
         )}

      _ ->
        {:noreply, assign(socket, :error, "This link has no matching screen.")}
    end
  end

  def handle_event(
        "design_surface_flow",
        %{"surface" => surface_id},
        %{assigns: %{mode: :play, workspace: ws}} = socket
      )
      when is_binary(surface_id) do
    case current_surface(ws.id, surface_id) do
      {:ok, surface} ->
        has_capture? = match?({:ok, _, _}, Journeys.resolve_capture(ws.id, surface.screen_id))

        {:noreply,
         assign(socket,
           surface_preview: %{surface: surface, has_capture?: has_capture?},
           error: nil
         )}

      _ ->
        {:noreply,
         assign(socket,
           surface_preview: nil,
           error: "Surface #{surface_id} is not registered in this workspace."
         )}
    end
  end

  def handle_event("close_surface_preview", _, socket) do
    {:noreply, assign(socket, :surface_preview, nil)}
  end

  def handle_event(
        "bind_surface",
        %{
          "surface_id" => target,
          "screen_id" => id,
          "previous" => previous,
          "package_key" => key
        },
        %{assigns: %{screen: %{} = screen, thread: %{} = thread, workspace: ws}} = socket
      ) do
    current = Threads.get_thread(thread.id)

    cond do
      not DocBridge.writable?(Workspaces.get_workspace(ws.id)) ->
        {:noreply, assign(socket, :error, "Workspace is read-only.")}

      key != Revisions.digest(socket.assigns.package.path) or id != screen.id or
        previous != (screen.surface_id || "") or is_nil(current) or
        current.workspace_id != ws.id or current.design_package_path != thread.design_package_path ->
        {:noreply,
         assign(socket, :error, "The design changed. Reload before binding this screen.")}

      target != "" and not match?({:ok, _}, current_surface(ws.id, target)) ->
        {:noreply, assign(socket, :error, "Choose a canonical surface from this workspace.")}

      true ->
        case DesignArtifacts.bind_screen_surface(thread.design_package_path, id, target,
               expected: screen.surface_id
             ) do
          :ok ->
            send(self(), {:design_refresh, nil})
            {:noreply, assign(socket, :error, nil)}

          _ ->
            {:noreply,
             assign(
               socket,
               :error,
               "Could not update design.json. Check the manifest and reload the design."
             )}
        end
    end
  end

  def handle_event("select", %{"id" => id}, %{assigns: a} = socket) do
    selected = if id in a.selected, do: List.delete(a.selected, id), else: [id | a.selected]

    {:noreply,
     assign(socket, :selected, Enum.filter(Enum.map(a.screens, & &1.id), &(&1 in selected)))}
  end

  def handle_event("attach", _, %{assigns: a} = socket) do
    rels = for screen <- a.screens, screen.id in a.selected, do: screen.html_rel

    send(
      self(),
      {:design_attach, "#{length(rels)} screens", "Target screens\n" <> Enum.join(rels, "\n")}
    )

    {:noreply, assign(socket, :selected, [])}
  end

  def handle_event("order", params, %{assigns: %{thread: %{}, compact: false} = a} = socket) do
    ids = Enum.map(a.screens, & &1.id)
    from = Enum.find_index(ids, &(&1 == params["from"]))
    to = Enum.find_index(ids, &(&1 == params["to"]))

    order =
      cond do
        params["reset"] == "true" -> []
        from && to -> ids |> List.delete_at(from) |> List.insert_at(to, params["from"])
        true -> ids
      end

    case CanvasLayout.save(a.package.path, order, a.layout) do
      {:ok, digest} ->
        {:noreply,
         assign(socket,
           layout: digest,
           screens: CanvasLayout.apply_order(a.package.screens, order),
           error: nil
         )}

      _ ->
        conflict(socket)
    end
  end

  def handle_event("version", %{"id" => id}, %{assigns: a} = socket) do
    {:noreply, assign(socket, :revision, Enum.find(a.revisions, &(to_string(&1.id) == id)))}
  end

  def handle_event(
        "restore",
        _,
        %{assigns: %{mode: :history, revision: %{} = revision} = a} = socket
      ) do
    result =
      Revisions.restore_revision(a.workspace.id, a.package.path, revision.id, a.screen.sha256)

    finish_write(socket, result)
  end

  def handle_event("explore", params, %{assigns: %{mode: :variants} = a} = socket) do
    opts = [
      expected_sha256: a.screen.sha256,
      count: Enum.find(2..4, 3, &(to_string(&1) == params["count"])),
      directions: Enum.filter(Variants.directions(), &(&1 in List.wrap(params["directions"]))),
      custom_direction: params["custom"],
      explore_boldly: params["bold"] == "on"
    ]

    case Variants.start(a.thread, a.screen.html_rel, opts) do
      {:ok, _} ->
        {:noreply, socket |> assign(:error, nil) |> variants()}

      _ ->
        {:noreply,
         assign(
           socket,
           :error,
           "Could not start variants. Check the screen and planner settings."
         )}
    end
  end

  def handle_event(
        "candidate",
        %{"id" => id, "action" => action},
        %{assigns: %{mode: :variants} = a} = socket
      ) do
    case Enum.find(a.variants, &(to_string(&1.id) == id)) do
      nil ->
        conflict(socket)

      variant when action == "promote" ->
        finish_write(socket, Variants.promote(a.thread, variant.id))

      variant ->
        case Variants.discard(a.thread, variant.id) do
          {:ok, _} -> {:noreply, variants(socket)}
          _ -> conflict(socket)
        end
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp current_surface(workspace_id, id) do
    with true <- State.canonical_surface_id?(id),
         {:ok, %{record: surface, doc: doc}} <- Journeys.get_surface(workspace_id, id),
         ^id <- State.canonical_surface_id(doc),
         {:ok, graph} <- Journeys.workspace_graph(workspace_id),
         true <- Map.has_key?(graph.nodes_by_id, id) do
      {:ok, surface}
    else
      _ -> :error
    end
  end

  defp finish_write(socket, {:ok, revision}) do
    send(self(), {:design_refresh, [revision]})
    {:noreply, set_mode(socket, :view)}
  end

  defp finish_write(socket, _), do: conflict(socket)

  defp conflict(socket),
    do:
      {:noreply,
       assign(socket, :error, "Could not apply changes. Reload the package and try again.")}

  defp asset(thread, _system, rel) when not is_nil(thread),
    do: Helpers.design_asset_url(thread, rel)

  defp asset(_, system, rel) do
    path =
      Enum.map_join(Path.split(rel), "/", &URI.encode(&1, fn c -> URI.char_unreserved?(c) end))

    "/workspaces/#{system.workspace_id}/design-systems/#{system.slug}/assets/#{path}"
  end

  defp stored(thread, kind, id),
    do: "/workspaces/#{thread.workspace_id}/design-#{kind}/#{id}/preview?thread=#{thread.id}"

  attr :id, :string, required: true
  attr :url, :string, required: true
  attr :digest, :string, required: true
  attr :title, :string, required: true
  attr :width, :integer, default: 1440
  attr :color, :string, default: "source"
  attr :tools, :string, default: nil
  attr :mode, :atom, default: :view
  attr :pulse, :boolean, default: false
  attr :target, :any, default: nil
  attr :refresh, :integer, default: 0
  attr :thumbnail, :boolean, default: false

  def frame(assigns) do
    ~H"""
    <div
      id={@id}
      phx-hook="DesignPreviewFrame"
      class="ds-preview"
      data-width={@width}
      data-digest={@digest}
      data-tools={@tools}
      data-play={to_string(@mode == :play)}
      data-pulse={to_string(@pulse)}
      phx-target={@target}
    >
      <iframe
        sandbox="allow-scripts"
        title={@title}
        referrerpolicy="no-referrer"
        tabindex={if @thumbnail, do: "-1"}
        loading={if @thumbnail, do: "lazy", else: "eager"}
        src={@url <> if(String.contains?(@url, "?"), do: "&", else: "?") <> URI.encode_query(mode: @color, digest: @digest, refresh: @refresh)}
      ></iframe>
      <svg
        :if={@tools}
        id={"#{@id}-sketch"}
        phx-update="ignore"
        class="ds-sketch"
        viewBox="0 0 1000 1000"
        preserveAspectRatio="none"
      ></svg>
    </div>
    """
  end

  def render(assigns) do
    ~H"""
    <section
      id={@id}
      phx-hook="DesignCanvas"
      class={[
        "studio",
        @compact && "studio-compact",
        @thread && !@compact && @screen && @mode == :edit && "studio-has-inspector"
      ]}
      data-focus={@screen && @screen.id}
      data-mode={@mode}
      data-compact={to_string(@compact)}
      data-editable={to_string(!is_nil(@thread))}
      phx-target={@myself}
      aria-label="Design stage"
    >
      <!-- Mobile Desktop-Recommended Guard (< 768px) for Interactive Design Studio Canvas -->
      <div
        :if={@thread && !@compact}
        id="design-studio-mobile-notice"
        role="status"
        class="flex flex-1 flex-col justify-center gap-4 border-l-[3px] border-l-pine bg-canvas px-5 py-6 md:hidden"
      >
        <div class="space-y-1.5">
          <p class="font-mono text-[11px] font-semibold uppercase tracking-wide text-pine-fg">
            Desktop Recommended
          </p>
          <h2 class="font-display text-[17px] font-semibold tracking-[-0.02em] text-ink">
            Best on desktop — switch to a wider screen to edit the visual canvas
          </h2>
          <p class="text-[13.5px] leading-[1.55] text-ink-2">
            The interactive Design Studio canvas, element picker, and visual inspector are tailored for screens 768px and wider. You can still review chat, handoff readiness, and token references from your phone.
          </p>
        </div>
        <div class="flex flex-wrap items-center gap-2.5">
          <button
            id="design-studio-mobile-back-btn"
            type="button"
            phx-click="studio_expand"
            phx-value-return="chat"
            class="inline-flex min-h-[44px] cursor-pointer items-center gap-1.5 rounded-control border border-pine-border bg-pine-bg px-3.5 text-[13px] font-semibold text-pine-fg transition-colors hover:bg-pine hover:text-white"
          >
            ← Back to thread chat
          </button>
          <.link
            :if={@workspace}
            id="design-studio-mobile-tokens-link"
            navigate={
              if @system,
                do: "/workspaces/#{@workspace.id}/design-systems/#{@system.slug}?tab=tokens",
                else: "/workspaces/#{@workspace.id}/design-systems"
            }
            class="inline-flex min-h-[44px] items-center gap-1.5 rounded-control border border-hairline-med bg-white px-3.5 text-[13px] font-semibold text-ink transition-colors hover:bg-surface"
          >
            Design Systems tokens →
          </.link>
        </div>
      </div>

      <div class={if @thread && !@compact, do: "hidden md:contents", else: "contents"}>
        <!-- Single 44px Top Canvas Bar -->
        <div class="studio-topbar flex-wrap border-b border-hairline">
          <div class="studio-topbar-group">
            <button
              :if={@screen && !@compact}
              type="button"
              class="studio-crumb-btn"
              phx-click="focus"
              phx-target={@myself}
              phx-value-id=""
            >
              Canvas · {length(@screens)}
            </button>
            <span
              :if={!@screen}
              class="px-1 font-mono text-[11.5px] font-semibold text-ink"
            >
              Canvas · {length(@screens)}
            </span>
            <%= if @screen && !@compact do %>
              <span class="text-hairline-med" aria-hidden="true">/</span>
              <button
                type="button"
                class="studio-crumb-btn"
                aria-label="Previous screen"
                title="Previous screen"
                phx-click="step"
                phx-target={@myself}
                phx-value-step="previous"
              >←</button>
              <strong class="studio-screen-title" title={@screen.title}>{@screen.title}</strong>
              <button
                type="button"
                class="studio-crumb-btn"
                aria-label="Next screen"
                title="Next screen"
                phx-click="step"
                phx-target={@myself}
                phx-value-step="next"
              >→</button>
            <% end %>
          </div>

          <div class="studio-topbar-group">
            <div class="studio-group" role="group" aria-label="Viewport width">
              <button
                :for={width <- @widths}
                type="button"
                phx-click="width"
                phx-target={@myself}
                phx-value-width={width}
                aria-pressed={to_string(@breakpoint == width)}
              >{width}</button>
            </div>
            <div class="studio-group" role="group" aria-label="Preview theme">
              <button
                :for={color <- ~w(source light dark)}
                type="button"
                phx-click="color"
                phx-target={@myself}
                phx-value-choice={color}
                aria-pressed={to_string(@color == color)}
              >{String.capitalize(color)}</button>
            </div>
            <button
              :if={
                @screen && @mode == :view && (@screen.capture_1440_rel || @screen.capture_1280_rel)
              }
              type="button"
              class="studio-crumb-btn"
              phx-click="capture"
              phx-target={@myself}
              aria-pressed={to_string(@capture)}
            >Capture</button>
            <button
              :if={!@compact}
              type="button"
              class="studio-crumb-btn"
              aria-label="Keyboard shortcuts"
              title="Keyboard shortcuts"
              phx-click="shortcuts"
              phx-target={@myself}
            >?</button>
          </div>
        </div>

        <!-- Slim 36px Focus Mode & Product-Graph Seam Subbar -->
        <div :if={@thread && !@compact && @screen} class="studio-subbar">
          <div class="studio-mode-tabs">
            <button
              type="button"
              class="studio-mode-tab"
              phx-click="mode"
              phx-target={@myself}
              phx-value-choice="view"
              aria-pressed={to_string(@mode in [:view, :pick, :sketch, :edit])}
            >Preview</button>
            <button
              :for={{mode, name} <- [play: "Play flow", variants: "Variants", history: "History"]}
              type="button"
              class="studio-mode-tab"
              phx-click="mode"
              phx-target={@myself}
              phx-value-choice={mode}
              aria-pressed={to_string(@mode == mode)}
            >{name}</button>
            <%= if @mode == :play do %>
              <div class="flex items-center gap-1.5 pl-1">
                <button
                  type="button"
                  disabled={@trail == []}
                  phx-click="design_flow"
                  phx-value-screen="__back__"
                  phx-target={@myself}
                  class="inline-flex h-6 cursor-pointer items-center rounded-control border border-hairline-med bg-white px-2 text-[11px] font-semibold text-ink-2 hover:bg-canvas disabled:opacity-45"
                >Back</button>
                <button
                  type="button"
                  phx-click="pulse"
                  phx-target={@myself}
                  aria-pressed={to_string(@pulse)}
                  class={[
                    "inline-flex h-6 cursor-pointer items-center rounded-control border px-2 text-[11px] font-semibold",
                    @pulse && "border-pine-border bg-pine-bg text-pine-fg",
                    !@pulse && "border-hairline-med bg-white text-ink-2 hover:bg-canvas"
                  ]}
                >Highlight hotspots</button>
              </div>
            <% end %>
          </div>

          <div class="flex flex-wrap items-center gap-2 py-1">
            <form
              :if={@workspace_surfaces != [] || @screen.surface_id}
              id={"design-surface-bind-form-#{@thread.id}"}
              phx-change="bind_surface"
              phx-auto-recover="ignore"
              phx-target={@myself}
              class="flex items-center gap-1.5 text-[11.5px]"
            >
              <input type="hidden" name="package_key" value={Revisions.digest(@package.path)} />
              <input type="hidden" name="screen_id" value={@screen.id} />
              <input type="hidden" name="previous" value={@screen.surface_id || ""} />
              <label for={"design-surface-select-#{@thread.id}"} class="font-medium text-muted">
                Surface
              </label>
              <select
                id={"design-surface-select-#{@thread.id}"}
                name="surface_id"
                disabled={!DocBridge.writable?(@workspace)}
                class="h-6 rounded-control border border-border-strong bg-white px-1.5 font-mono text-[11px] text-ink focus:border-pine focus:outline-none"
              >
                <option value="" selected={is_nil(@screen.surface_id)}>Unbound</option>
                <option
                  :if={
                    @screen.surface_id &&
                      !Enum.any?(@workspace_surfaces, &(&1.screen_id == @screen.surface_id))
                  }
                  selected
                  disabled
                  value={@screen.surface_id}
                >
                  {@screen.surface_id} · unavailable
                </option>
                <option
                  :for={surf <- @workspace_surfaces}
                  value={surf.screen_id}
                  selected={@screen.surface_id == surf.screen_id}
                >
                  {surf.screen_id} · {surf.name}
                </option>
              </select>
            </form>

            <.screen_connections_bar
              :if={
                @journey_impact &&
                  (@screen.surface_id ||
                     Map.has_key?(@audit.flow_graph.surface_links_by_path, @screen.html_rel))
              }
              workspace={@workspace}
              screen={@screen}
              impact={@journey_impact}
              exits={Map.get(@audit.flow_graph.surface_links_by_path, @screen.html_rel, [])}
            />
          </div>
        </div>

        <p :if={@error} class="studio-error" role="alert">{@error}</p>

        <div class="studio-scroll">
          <%= cond do %>
            <% @screens == [] -> %>
              <div class="mx-auto max-w-[460px] py-12 text-center space-y-1.5">
                <p class="text-[14px] font-semibold text-ink">
                  {if @thread,
                    do: "No screens in this studio yet",
                    else: "No HTML specimens in this system"}
                </p>
                <p class="text-[12.5px] text-muted">
                  {if @thread,
                    do: "Ask the Designer in chat to generate the first screen.",
                    else: "Open a Design thread to add specimens."}
                </p>
              </div>
            <% !@screen -> %>
              <div
                :if={@thread && (@selected != [] || @layout)}
                class="mb-4 flex items-center justify-between gap-2 border-l-[3px] border-l-pine bg-white px-3.5 py-2 text-[12px] shadow-2xs"
              >
                <span class="font-medium text-ink-2">
                  {if @selected != [],
                    do:
                      "#{length(@selected)} #{if length(@selected) == 1, do: "screen", else: "screens"} selected",
                    else: "Custom screen order active"}
                </span>
                <div class="flex items-center gap-2">
                  <button
                    :if={@selected != []}
                    type="button"
                    phx-target={@myself}
                    phx-click="attach"
                    class="inline-flex h-7 cursor-pointer items-center rounded-control bg-pine-bg px-2.5 text-[11.5px] font-semibold text-pine-fg hover:bg-pine hover:text-white"
                  >Attach {length(@selected)} screens</button>
                  <button
                    :if={@layout}
                    type="button"
                    phx-target={@myself}
                    phx-click="order"
                    phx-value-reset="true"
                    class="inline-flex h-7 cursor-pointer items-center rounded-control border border-hairline-med bg-white px-2.5 text-[11.5px] font-semibold text-ink-2 hover:bg-canvas"
                  >Reset order</button>
                </div>
              </div>
              <div class="studio-grid">
                <article
                  :for={{s, i} <- Enum.with_index(@screens)}
                  data-card={s.id}
                  draggable={to_string(!is_nil(@thread))}
                >
                  <.frame
                    id={"#{@id}-tile-#{i}"}
                    refresh={@refresh}
                    width={@breakpoint}
                    digest={s.sha256}
                    title={s.title}
                    color={@color}
                    url={asset(@thread, @system, s.html_rel)}
                    thumbnail
                  />
                  <div class="studio-card-bar">
                    <input
                      :if={@thread}
                      type="checkbox"
                      aria-label={"Select #{s.title}"}
                      checked={s.id in @selected}
                      phx-click="select"
                      phx-value-id={s.id}
                      phx-target={@myself}
                      class="relative z-10 h-4 w-4 accent-pine"
                    />
                    <button
                      type="button"
                      class="studio-open"
                      phx-click="focus"
                      phx-value-id={s.id}
                      phx-target={@myself}
                    >{s.title}</button>
                    <span
                      :if={s[:surface_id]}
                      class="shrink-0 rounded-badge bg-pine-bg px-1.5 py-0.5 font-mono text-[10px] font-semibold text-pine-fg"
                    >
                      {s.surface_id}
                    </span>
                  </div>
                  <div
                    :if={
                      @thread &&
                        Map.get(@audit.flow_graph.surface_links_by_path, s.html_rel, []) != []
                    }
                    class="flex flex-wrap gap-1 border-t border-hairline bg-canvas/50 px-2.5 py-1.5"
                  >
                    <span
                      :for={
                        exit_link <- Map.get(@audit.flow_graph.surface_links_by_path, s.html_rel, [])
                      }
                      class="rounded-pill border border-caution-border bg-caution-bg px-2 py-0.5 font-mono text-[10px] font-semibold text-caution-fg"
                    >
                      → {exit_link.to_surface_id}
                    </span>
                  </div>
                </article>
                <svg :if={@thread} class="studio-arrows" aria-hidden="true">
                  <defs>
                    <marker
                      id="arrow-end"
                      markerWidth="6"
                      markerHeight="6"
                      refX="5"
                      refY="3"
                      orient="auto"
                    >
                      <path d="M0 0L6 3L0 6Z" fill="currentColor" />
                    </marker>
                  </defs>
                  <path
                    :for={edge <- @audit.flow_graph.canvas_edges}
                    data-from={edge.from_id}
                    data-to={edge.to_id}
                    stroke="currentColor"
                    fill="none"
                    stroke-width="2"
                    marker-end="url(#arrow-end)"
                  />
                </svg>
              </div>
            <% @mode == :variants -> %>
              <.compare
                variants={@variants}
                thread={@thread}
                directions={@directions}
                myself={@myself}
                width={@breakpoint}
                color={@color}
              />
            <% true -> %>
              <div class={if @compact, do: "", else: "studio-focus-frame"}>
                <.frame
                  :if={!@capture}
                  id={"#{@id}-focus"}
                  refresh={@refresh}
                  target={@myself}
                  tools={if @thread && !@compact, do: "tools-#{@thread.id}"}
                  mode={@mode}
                  pulse={@pulse}
                  width={@breakpoint}
                  digest={@screen.sha256}
                  title={@screen.title}
                  color={@color}
                  url={asset(@thread, @system, @screen.html_rel)}
                />
                <img
                  :if={@capture}
                  alt={@screen.title}
                  src={asset(@thread, @system, @screen.capture_1440_rel || @screen.capture_1280_rel)}
                />
              </div>
              <.timeline
                :if={@mode == :history}
                revisions={@revisions}
                revision={@revision}
                thread={@thread}
                width={@breakpoint}
                color={@color}
                myself={@myself}
              />
              <section
                :if={@surface_preview}
                id="play-flow-surface-preview"
                role="dialog"
                aria-label="Cross-surface seam preview"
                class="absolute right-4 top-24 z-20 max-h-[65%] w-[min(380px,92%)] overflow-auto border border-pine-border border-l-[3px] border-l-pine bg-white p-4 shadow-lg"
              >
                <div class="flex items-start justify-between gap-2">
                  <div>
                    <span class="font-mono text-[11px] font-semibold text-pine-fg">
                      Cross-surface exit → {@surface_preview.surface.screen_id}
                    </span>
                    <h3 class="font-display text-[15.5px] font-semibold text-ink">
                      {@surface_preview.surface.name}
                    </h3>
                    <p class="font-mono text-[11.5px] text-muted">
                      {@surface_preview.surface.repository || "unassigned"} · {@surface_preview.surface.route_pattern ||
                        @surface_preview.surface.slug}
                    </p>
                  </div>
                  <button
                    type="button"
                    phx-click="close_surface_preview"
                    phx-target={@myself}
                    class="cursor-pointer rounded-control border border-hairline-med bg-white px-2.5 py-1 text-[11.5px] font-semibold text-ink hover:bg-canvas"
                  >
                    Close
                  </button>
                </div>
                <img
                  :if={@surface_preview.has_capture?}
                  src={"/workspaces/#{@workspace.id}/product-graph/surfaces/#{@surface_preview.surface.screen_id}/capture"}
                  alt={@surface_preview.surface.name}
                  class="mt-3 max-h-64 w-full rounded-control border border-hairline object-contain"
                />
                <div class="mt-3 flex flex-wrap gap-2 text-[12px]">
                  <.link
                    navigate={"/workspaces/#{@workspace.id}/journeys?view=map&surface=#{@surface_preview.surface.screen_id}"}
                    class="inline-flex h-7 items-center rounded-control border border-pine-border bg-pine-bg px-2.5 font-semibold text-pine-fg hover:bg-pine hover:text-white"
                  >
                    Inspect on Connection Map →
                  </.link>
                </div>
              </section>
              <details :if={!@compact && @screen.md_content} class="studio-guide">
                <summary>Interaction guide · {@screen.md_rel}</summary>
                <div class="prose prose-sm mt-2 max-w-none text-ink-2">
                  <Markdown.markdown content={@screen.md_content} />
                </div>
              </details>
          <% end %>
        </div>

        <.live_component
          :if={@thread && !@compact}
          module={DesignTools}
          id={"tools-#{@thread.id}"}
          stage_id={@id}
          workspace={@workspace}
          thread={@thread}
          package={@package}
          system={@system}
          screen={@screen}
          mode={@mode}
          selected={@selected}
          theme={@theme}
          audit={@audit}
          breakpoint={@breakpoint}
        />

        <section
          :if={@shortcuts}
          role="dialog"
          aria-label="Keyboard shortcuts"
          class="studio-shortcuts"
        >
          <div class="flex items-center justify-between">
            <strong class="text-[13px] font-semibold text-ink">Keyboard shortcuts</strong>
            <button type="button" phx-click="shortcuts" phx-target={@myself}>Close shortcuts</button>
          </div>
          <p class="text-ink-2">
            Arrow keys move between screens. Enter opens Focus. Escape leaves the active tool, then returns to Canvas.
          </p>
          <p :if={@thread} class="text-ink-2">
            Use Alt and an arrow key to reorder. Shift-click a screen to select it.
          </p>
        </section>
      </div>
    </section>
    """
  end

  defp screen_connections_bar(assigns) do
    hood = Map.get(assigns.impact.neighbors_by_screen, assigns.screen.html_rel)
    up_count = if hood, do: length(hood.upstream_edges), else: 0
    down_count = if hood, do: length(hood.downstream_edges), else: 0
    journeys = if hood, do: hood.journeys, else: []

    assigns =
      assigns
      |> assign(:up_count, up_count)
      |> assign(:down_count, down_count)
      |> assign(:journeys, journeys)

    ~H"""
    <div
      id="design-screen-connections-bar"
      class="flex flex-wrap items-center gap-1.5 text-[11px]"
    >
      <span :if={@screen.surface_id} class="font-mono text-muted">
        in {@up_count} · out {@down_count}
      </span>
      <.link
        :for={jid <- @journeys}
        navigate={"/workspaces/#{@workspace.id}/journeys/#{jid}?surface=#{@screen.surface_id}"}
        class="rounded-pill border border-pine-border bg-white px-2 py-0.5 font-mono text-[10.5px] font-semibold text-pine-fg hover:bg-pine hover:text-white"
      >
        {jid}
      </.link>
      <span
        :for={ex <- @exits}
        class="rounded-pill border border-caution-border bg-caution-bg px-2 py-0.5 font-mono text-[10.5px] font-semibold text-caution-fg"
      >
        Exit → {ex.to_surface_id}
      </span>
    </div>
    """
  end

  defp timeline(assigns) do
    ~H"""
    <aside class="studio-panel mb-16" aria-label="Revision history">
      <div class="studio-row">
        <button
          :for={r <- @revisions}
          phx-target={@myself}
          phx-click="version"
          phx-value-id={r.id}
          aria-pressed={to_string(@revision && @revision.id == r.id)}
        >
          v{r.version} · {r.source} · +{r.added_lines} −{r.removed_lines} · {Calendar.strftime(
            r.inserted_at,
            "%b %d %H:%M"
          )}
        </button>
      </div>
      <%= if @revision do %>
        <div class="studio-row">
          <strong>Version {@revision.version}</strong>
          <button phx-click="restore" phx-target={@myself}>Restore version</button>
        </div>
        <.frame
          id="historical-frame"
          title={"Version #{@revision.version}"}
          url={stored(@thread, "revisions", @revision.id)}
          digest={@revision.sha256}
          width={@width}
          color={@color}
        />
        <pre>{Revisions.diff(@revision)}</pre>
      <% else %>
        Reload the package to record its first version.
      <% end %>
    </aside>
    """
  end

  defp compare(assigns) do
    ~H"""
    <form class="studio-row" phx-submit="explore" phx-target={@myself}>
      <label>Variants
      <select name="count"><option :for={n <- 2..4} selected={n == 3}>{n}</option></select></label>
      <label :for={direction <- @directions}><input
        type="checkbox"
        name="directions[]"
        value={direction}
      /> {direction}</label>
      <label>Custom direction <input name="custom" maxlength="500" /></label>
      <label><input type="checkbox" name="bold" /> Explore boldly</label>
      <button phx-disable-with="Starting…">Generate variants</button>
    </form>
    <div class="studio-grid">
      <article :for={v <- @variants}>
        <div class="studio-row">
          <strong>{v.slot} · {v.status}</strong>
          <span :if={v.added_lines}>+{v.added_lines} −{v.removed_lines}</span>
        </div>
        <p :if={v.error} role="alert" class="studio-error">{v.error}</p>
        <.frame
          :if={v.status in ["ready", "promoted"]}
          id={"variant-#{v.id}"}
          title={"Variant #{v.slot}"}
          url={stored(@thread, "variants", v.id)}
          digest={v.sha256}
          width={@width}
          color={@color}
        />
        <div :if={v.status == "ready"} class="studio-row">
          <button
            :for={action <- ~w(promote discard)}
            phx-target={@myself}
            phx-click="candidate"
            phx-value-action={action}
            phx-value-id={v.id}
          >{String.capitalize(action)} {v.slot}</button>
        </div>
      </article>
    </div>
    """
  end
end
