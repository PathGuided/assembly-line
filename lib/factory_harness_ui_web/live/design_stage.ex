defmodule FactoryHarnessUiWeb.DesignStage do
  @moduledoc "Shared, scaled specimen and screen viewer. Editing is scoped to a Design thread."
  use FactoryHarnessUiWeb, :live_component

  alias FactoryHarnessUi.Design.{CanvasLayout, FlowLinks, Revisions, Variants}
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
       layout: nil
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

    socket =
      assign(socket,
        screens: screens,
        screen: screen,
        layout: layout,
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
        variants: []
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
      class={["studio", @compact && "studio-compact"]}
      data-focus={@screen && @screen.id}
      data-mode={@mode}
      data-compact={to_string(@compact)}
      data-editable={to_string(!is_nil(@thread))}
      phx-target={@myself}
      aria-label="Design stage"
    >
      <div class="studio-row">
        <button :if={@screen && !@compact} phx-click="focus" phx-target={@myself} phx-value-id="">Canvas</button>
        <strong :if={!@screen}>Canvas · {length(@screens)}</strong>
        <%= if @screen && !@compact do %>
          <button
            aria-label="Previous screen"
            title="Previous screen"
            phx-click="step"
            phx-target={@myself}
            phx-value-step="previous"
          >←</button>
          <strong title={@screen.title}>{@screen.title}</strong>
          <button
            aria-label="Next screen"
            title="Next screen"
            phx-click="step"
            phx-target={@myself}
            phx-value-step="next"
          >→</button>
        <% end %>
        <div class="studio-group" role="group" aria-label="Viewport width">
          <button
            :for={width <- @widths}
            phx-click="width"
            phx-target={@myself}
            phx-value-width={width}
            aria-pressed={to_string(@breakpoint == width)}
          >{width}</button>
        </div>
        <div class="studio-group" role="group" aria-label="Preview theme">
          <button
            :for={color <- ~w(source light dark)}
            phx-click="color"
            phx-target={@myself}
            phx-value-choice={color}
            aria-pressed={to_string(@color == color)}
          >{String.capitalize(color)}</button>
        </div>
        <button
          :if={@screen && @mode == :view && (@screen.capture_1440_rel || @screen.capture_1280_rel)}
          phx-click="capture"
          phx-target={@myself}
          aria-pressed={to_string(@capture)}
        >Capture</button>
        <button
          :if={!@compact}
          aria-label="Keyboard shortcuts"
          title="Keyboard shortcuts"
          phx-click="shortcuts"
          phx-target={@myself}
        >?</button>
      </div>
      <p :if={@error} class="studio-error" role="alert">{@error}</p>

      <%= if @thread && !@compact do %>
        <div :if={@screen} class="studio-row">
          <button
            :for={{mode, name} <- [play: "Play flow", variants: "Variants", history: "History"]}
            phx-click="mode"
            phx-target={@myself}
            phx-value-choice={mode}
            aria-pressed={to_string(@mode == mode)}
          >{name}</button>
          <%= if @mode == :play do %>
            <button
              disabled={@trail == []}
              phx-click="design_flow"
              phx-value-screen="__back__"
              phx-target={@myself}
            >Back</button>
            <button phx-click="pulse" phx-target={@myself} aria-pressed={to_string(@pulse)}>Highlight hotspots</button>
          <% end %>
        </div>
        <.live_component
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
      <% end %>

      <div class="studio-scroll">
        <%= cond do %>
          <% @screens == [] -> %>
            <p class="studio-empty">
              {if @thread,
                do: "Ask the Designer to create the first screen.",
                else: "No HTML specimens in this system."}
            </p>
          <% !@screen -> %>
            <div :if={@thread && (@selected != [] || @layout)} class="studio-row">
              <button :if={@selected != []} phx-target={@myself} phx-click="attach">Attach {length(
                @selected
              )} screens</button>
              <button :if={@layout} phx-target={@myself} phx-click="order" phx-value-reset="true">Reset order</button>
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
                <div class="studio-row">
                  <input
                    :if={@thread}
                    type="checkbox"
                    aria-label={"Select #{s.title}"}
                    checked={s.id in @selected}
                    phx-click="select"
                    phx-value-id={s.id}
                    phx-target={@myself}
                  />
                  <button
                    class="studio-open"
                    phx-click="focus"
                    phx-value-id={s.id}
                    phx-target={@myself}
                  >{s.title}</button>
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
            <.timeline
              :if={@mode == :history}
              revisions={@revisions}
              revision={@revision}
              thread={@thread}
              width={@breakpoint}
              color={@color}
              myself={@myself}
            />
            <details :if={!@compact && @screen.md_content} class="studio-guide">
              <summary>Interaction guide · {@screen.md_rel}</summary>
              <Markdown.markdown content={@screen.md_content} />
            </details>
        <% end %>
      </div>
      <section :if={@shortcuts} role="dialog" aria-label="Keyboard shortcuts" class="studio-shortcuts">
        <strong>Keyboard shortcuts</strong>
        <p>
          Arrow keys move between screens. Enter opens Focus. Escape leaves the active tool, then returns to Canvas.
        </p>
        <p :if={@thread}>Use Alt and an arrow key to reorder. Shift-click a screen to select it.</p>
        <button phx-click="shortcuts" phx-target={@myself}>Close shortcuts</button>
      </section>
    </section>
    """
  end

  defp timeline(assigns) do
    ~H"""
    <aside class="studio-panel" aria-label="Revision history">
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
