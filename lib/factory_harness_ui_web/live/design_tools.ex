defmodule FactoryHarnessUiWeb.DesignTools do
  @moduledoc "Focused screen tools. Only explicit operator actions can commit a frame proposal."
  use FactoryHarnessUiWeb, :live_component

  alias FactoryHarnessUi.Design.{
    BrandFonts,
    Components,
    ElementChips,
    References,
    Sketch,
    Skills,
    SuggestionChips,
    TailwindAudit,
    VisualEdit,
    VisualPatch
  }

  @modes %{"pick" => :pick, "sketch" => :sketch, "edit" => :edit}
  @panels ~w(components fonts references)
  @scale ~w(0 0.5 1 1.5 2 2.5 3 3.5 4 5 6 7 8 9 10 11 12 14 16 20 24 28 32 36 40 44 48 52 56 60 64 72 80 96)
  @scrub [
    {"p", "Padding", @scale},
    {"m", "Margin", @scale},
    {"gap", "Gap", @scale},
    {"rounded", "Radius", ~w(none xs sm md lg xl 2xl 3xl 4xl full)}
  ]

  attr :thread, :any, required: true
  attr :package, :any, required: true
  attr :breakpoint, :any, default: 1440
  attr :drift_count, :integer, default: 0

  def suggestions(assigns) do
    ~H"""
    <div class="dt-suggestions">
      <details>
        <summary>Skills</summary>
        <div>
          <button
            :for={skill <- Skills.catalog(@thread)}
            type="button"
            title={skill.description}
            phx-click="design_suggest"
            phx-value-slug={skill.invocation}
          >{skill.invocation}</button>
        </div>
      </details>
      <button
        :for={item <- SuggestionChips.list(@package, @breakpoint, @drift_count, @thread.workspace_id)}
        type="button"
        phx-click="design_suggest"
        phx-value-slug={item.slug}
      >{item.label}</button>
    </div>
    """
  end

  def suggestion(thread, "/" <> slug) do
    case Enum.find(Skills.catalog(thread), &(&1.slug == slug)) do
      nil -> :error
      skill -> {:ok, skill.invocation, "Active skill #{skill.invocation} — #{skill.directive}"}
    end
  end

  def suggestion(_, slug) do
    case SuggestionChips.get(slug) do
      {:ok, {label, text}} -> {:ok, label, text}
      :error -> :error
    end
  end

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> allow_upload(:reference,
       accept: References.extensions(),
       max_entries: 12,
       max_file_size: References.max_bytes()
     )
     |> allow_upload(:font,
       accept: BrandFonts.extensions(),
       max_entries: 16,
       max_file_size: BrandFonts.max_bytes()
     )
     |> assign(
       sketch_tools: Sketch.allowed_tools(),
       inks: Sketch.allowed_colors(),
       scrub: @scrub,
       library: [],
       fonts: [],
       refs: [],
       lightbox: nil,
       panel: nil
     )}
  end

  @impl true
  def update(attrs, socket) do
    scope =
      {attrs.package.path, attrs.screen && attrs.screen.html_rel,
       attrs.screen && attrs.screen.sha256, attrs.mode}

    socket = assign(socket, attrs)

    if scope == socket.assigns[:scope] do
      {:ok, socket}
    else
      layers =
        if attrs.mode == :edit && attrs.screen,
          do: VisualEdit.layers(attrs.package.path, attrs.screen),
          else: []

      target = restore_selection(socket.assigns[:restore], scope, layers)

      siblings =
        if target, do: VisualEdit.siblings(attrs.package.path, attrs.screen, target), else: []

      {:ok,
       assign(socket,
         scope: scope,
         restore: nil,
         targets: [],
         target: target,
         layers: layers,
         error: nil,
         batch: nil,
         linked: target != nil and socket.assigns.linked,
         siblings: siblings,
         copy: nil,
         fallback: nil,
         panel: nil,
         lightbox: nil,
         draft: nil,
         fonts: if(attrs.mode == :edit, do: BrandFonts.list(attrs.workspace.id), else: [])
       )}
    end
  end

  # Carry the selection over a class/visibility change made here, never
  # over a structural operation or an independently modified file.
  defp restore_selection({scope, target}, scope, layers) do
    with layer when not is_nil(layer) <- Enum.find(layers, &(&1.path == target.body_path)),
         true <- layer.tag == target.tag and layer.id == target.dom_id do
      %{target | classes: layer.classes}
    else
      _ -> nil
    end
  end

  defp restore_selection(_, _, _), do: nil

  @impl true
  def handle_event("tool_mode", %{"mode" => mode}, %{assigns: %{screen: %{}} = a} = socket)
      when is_map_key(@modes, mode) do
    next = if a.mode == @modes[mode], do: :view, else: @modes[mode]
    send(self(), {:design_mode, next})
    ok(assign(socket, panel: nil))
  end

  def handle_event(
        "tool_target",
        %{"digest" => digest, "data" => %{"target" => raw} = data, "kind" => kind},
        %{assigns: %{mode: mode, screen: %{sha256: digest}} = a} = socket
      )
      when mode in [:pick, :edit] do
    with {:ok, target} <- ElementChips.normalize(raw) do
      cond do
        mode == :pick and Enum.any?(a.targets, &(&1.body_path == target.body_path)) ->
          ok(socket)

        mode == :pick and length(a.targets) >= 8 ->
          fail(socket, "Remove a selection before adding another.")

        mode == :pick ->
          ok(assign(socket, targets: a.targets ++ [target]))

        true ->
          copy =
            if kind == "copy" and is_binary(data["text"]) and is_binary(data["original"]) and
                 byte_size(data["text"]) <= 16_384 and byte_size(data["original"]) <= 16_384,
               do: Map.take(data, ["text", "original"])

          siblings = VisualEdit.siblings(a.package.path, a.screen, target)

          ok(
            assign(socket,
              target: target,
              siblings: siblings,
              linked: false,
              batch: nil,
              copy: copy,
              fallback: nil
            )
          )
      end
    else
      _ -> fail(socket, "Select a smaller element.")
    end
  end

  def handle_event("remove_target", %{"index" => index}, socket) do
    ok(
      update(socket, :targets, fn items ->
        for {item, i} <- Enum.with_index(items), to_string(i) != index, do: item
      end)
    )
  end

  def handle_event("attach_targets", _, %{assigns: %{mode: :pick} = a} = socket) do
    for {target, i} <- Enum.with_index(a.targets, 1) do
      attach("##{i} #{target.tag}", ElementChips.format(target, a.screen, i))
    end

    ok(assign(socket, targets: []))
  end

  def handle_event(
        "target_prompt",
        %{"instruction" => text},
        %{assigns: %{mode: :pick, targets: [_ | _]} = a} = socket
      )
      when is_binary(text) and byte_size(text) in 1..4096 do
    context =
      a.targets
      |> Enum.with_index(1)
      |> Enum.map_join("\n", fn {target, i} -> ElementChips.format(target, a.screen, i) end)

    send(self(), {:design_prompt, text <> "\n\n" <> context})
    ok(assign(socket, targets: []))
  end

  def handle_event(
        "tool_sketch",
        %{"marks" => marks, "digest" => digest},
        %{assigns: %{mode: :sketch, screen: %{sha256: digest} = screen} = a} = socket
      ) do
    case Sketch.normalize(%{marks: marks}, %{
           screen_id: screen.id,
           screen_path: screen.html_rel,
           width_px: a.breakpoint
         }) do
      {:ok, sketch} ->
        attach(Sketch.chip_label(sketch), Enum.join(sketch.prompt_lines, "\n"))
        send(self(), {:design_mode, :view})
        ok(socket)

      _ ->
        fail(socket, "Draw up to 24 marks. Keep notes under 160 bytes.")
    end
  end

  def handle_event("tool_linked", _, socket), do: ok(update(socket, :linked, &(!&1)))

  def handle_event(
        "tool_copy",
        %{"text" => text},
        %{assigns: %{copy: %{"original" => original}}} = socket
      ) do
    edit(socket, %{kind: :set_text, text: text, original_text: original})
  end

  def handle_event("tool_class", %{"token" => token} = params, socket) when is_binary(token) do
    if VisualPatch.valid_tailwind_class?(token) do
      if params["remove"],
        do: edit(socket, %{kind: :set_classes, remove_classes: [token]}),
        else: edit(socket, %{kind: :set_classes, add_classes: [token]})
    else
      fail(socket, "Use one valid Tailwind utility.")
    end
  end

  def handle_event(
        "tool_link",
        %{"screen" => id},
        %{assigns: %{mode: :edit, screen: %{}} = a} = socket
      ) do
    if id in ["", "__back__"] or
         Enum.any?(a.package.screens, &(&1.id == id and id != a.screen.id)) do
      edit(socket, %{kind: :set_link, link_screen: id})
    else
      fail(socket, "Select an existing destination.")
    end
  end

  def handle_event("tool_structure", %{"op" => op}, %{assigns: %{target: %{}} = a} = socket)
      when op in ~w(visibility up down delete duplicate) do
    case op do
      "visibility" ->
        edit(socket, %{kind: :set_visibility, hidden?: "hidden" not in a.target.classes})

      "duplicate" ->
        edit(socket, %{kind: :duplicate})

      "delete" ->
        edit(socket, %{kind: :delete})

      direction ->
        edit(socket, %{kind: :reorder, direction: direction})
    end
  end

  def handle_event("tool_apply", _, %{assigns: %{batch: [_ | _] = edits, mode: :edit}} = socket),
    do: commit(socket, edits)

  def handle_event("tool_cancel", _, socket),
    do: ok(assign(socket, batch: nil, copy: nil, fallback: nil))

  def handle_event("tool_fallback", _, %{assigns: %{fallback: prompt}} = socket)
      when is_binary(prompt) do
    attach("Visual edit", prompt)
    ok(assign(socket, fallback: nil))
  end

  def handle_event("tool_panel", %{"name" => name}, socket) when name in @panels do
    socket |> assign(panel: name, draft: nil) |> reload_library() |> ok()
  end

  def handle_event("tool_close", _, socket),
    do: ok(assign(socket, panel: nil, draft: nil, lightbox: nil))

  def handle_event("tool_snippet", _, %{assigns: %{mode: :edit, target: %{}} = a} = socket) do
    with {:ok, raw} <- VisualEdit.snippet(a.package.path, a.screen, a.target),
         {:ok, html} <- Components.sanitize_html(raw) do
      socket |> assign(panel: "components") |> reload_library() |> draft(html) |> ok()
    else
      _ -> fail(socket, "Select a static element under 128 KiB.")
    end
  end

  def handle_event("tool_snap", _, %{assigns: %{draft: %{}} = a} = socket) do
    with {:ok, bytes, _} <- TailwindAudit.snap_to_theme(a.draft.html, a.theme),
         {:ok, html} <- Components.sanitize_html(bytes) do
      ok(draft(socket, html))
    else
      _ -> fail(socket, "No matching tokens were found.")
    end
  end

  def handle_event(
        "tool_save",
        %{"slug" => slug} = params,
        %{assigns: %{draft: %{}} = a} = socket
      ) do
    id = if params["bind"] && a.system, do: a.system.id

    case Components.save(a.workspace.id, slug, a.draft.html,
           reuse: params["reuse"],
           system_id: id
         ) do
      :ok ->
        socket |> assign(draft: nil) |> reload_library() |> ok()

      {:error, :invalid_name} ->
        fail(socket, "Use a lowercase slug and a short code reference such as Button.render/1.")

      error ->
        file_error(socket, error)
    end
  end

  def handle_event(
        "tool_component",
        %{"slug" => slug, "action" => action, "sha" => sha},
        %{assigns: a} = socket
      )
      when action in ~w(insert attach delete) do
    with {:ok, %{sha256: ^sha} = item} <- Components.get(a.workspace.id, slug) do
      case action do
        "insert" ->
          edit(assign(socket, panel: nil), %{
            kind: :insert_component,
            position: :after,
            html: item.html
          })

        "attach" ->
          attach(
            "@" <> slug,
            "Component @#{slug}\nReuse #{item.reuse || "this fragment"}\n" <>
              String.slice(item.html, 0, 4096)
          )

          ok(socket)

        "delete" ->
          deleted(socket, Components.delete(a.workspace.id, slug, sha))
      end
    else
      _ -> file_error(socket, {:error, :conflict})
    end
  end

  def handle_event("tool_validate", _, socket), do: ok(socket)

  def handle_event("tool_cancel_upload", %{"ref" => ref}, socket) do
    for name <- [:font, :reference],
        entry <- socket.assigns.uploads[name].entries,
        entry.ref == ref,
        reduce: socket do
      s -> cancel_upload(s, name, ref)
    end
    |> ok()
  end

  def handle_event("tool_upload", _, %{assigns: %{panel: panel} = a} = socket)
      when panel in ~w(fonts references) do
    {name, mod, root} =
      if panel == "fonts",
        do: {:font, BrandFonts, a.workspace.id},
        else: {:reference, References, a.package.path}

    results =
      consume_uploaded_entries(socket, name, fn %{path: path}, entry ->
        result =
          with {:ok, bytes} <- File.read(path), do: mod.upload(root, entry.client_name, bytes)

        {:ok, result}
      end)

    socket = reload_library(socket)

    case Enum.find(results, &match?({:error, _}, &1)) do
      nil ->
        if name == :font, do: send(self(), {:design_refresh, nil})
        ok(socket)

      error ->
        file_error(socket, error)
    end
  end

  def handle_event("tool_delete", %{"name" => name, "sha" => sha}, %{assigns: a} = socket) do
    case a.panel do
      "fonts" -> deleted(socket, BrandFonts.delete(a.workspace.id, name, sha))
      "references" -> deleted(socket, References.delete(a.package.path, name, sha))
      _ -> ok(socket)
    end
  end

  def handle_event("tool_lightbox", %{"name" => name}, socket) do
    ok(assign(socket, lightbox: Enum.find(socket.assigns.refs, &(&1.name == name))))
  end

  def handle_event("tool_refs", params, %{assigns: a} = socket) do
    selected = List.wrap(params["files"])

    for ref <- a.refs,
        ref.name in selected,
        {:ok, current} <- [References.get(a.package.path, ref.name)],
        current.sha256 == ref.sha256 do
      attach(ref.name, "Reference image #{current.path}")
    end

    ok(assign(socket, panel: nil, lightbox: nil))
  end

  def handle_event(_, _, socket), do: fail(socket, "Reopen this tool to refresh the selection.")

  defp edit(%{assigns: %{mode: :edit, target: %{}} = a} = socket, operation) do
    extra = if a.linked, do: a.siblings, else: []
    op = Map.merge(operation, %{target: a.target, extra_targets: extra})

    socket =
      assign(socket, :restore_after_write, operation.kind in [:set_classes, :set_visibility])

    case VisualEdit.prepare(a.package, a.screen, op, a.selected) do
      {:ok, edits} ->
        commit(socket, edits)

      {:preview, edits} ->
        ok(assign(socket, batch: edits))

      {:fallback, prompt} ->
        ok(assign(socket, fallback: prompt))

      {:error, :unresolved} ->
        prompt =
          ElementChips.format(a.target, a.screen, 1) <>
            "\nApply " <> inspect(operation, limit: 20, printable_limit: 512)

        ok(assign(socket, fallback: prompt))

      {:error, :unchanged} ->
        fail(socket, "This element already has that setting.")

      _ ->
        fail(socket, "The screen changed or could not be read. Reload it before editing.")
    end
  end

  defp edit(socket, _), do: fail(socket, "Select an element in Visual edit first.")

  defp commit(%{assigns: a} = socket, edits) do
    case VisualEdit.commit(a.workspace.id, a.package.path, edits) do
      {:ok, revisions} ->
        send(self(), {:design_refresh, revisions})

        restore =
          if a.restore_after_write do
            primary = Enum.find(revisions, &(&1.screen_rel == a.screen.html_rel))
            if primary, do: {{a.package.path, a.screen.html_rel, primary.sha256, :edit}, a.target}
          end

        ok(assign(socket, batch: nil, copy: nil, fallback: nil, restore: restore))

      _ ->
        fail(socket, "The screen changed or could not be saved. Reload and try again.")
    end
  end

  defp reload_library(%{assigns: a} = socket) do
    case a.panel do
      "fonts" -> assign(socket, fonts: BrandFonts.list(a.workspace.id))
      "references" -> assign(socket, refs: References.list(a.package.path), lightbox: nil)
      "components" -> assign(socket, library: Components.list(a.workspace.id))
    end
  end

  defp draft(socket, html),
    do:
      assign(socket,
        draft: %{html: html, audit: TailwindAudit.audit_html(html, socket.assigns.theme)}
      )

  defp deleted(socket, :ok), do: ok(reload_library(socket))
  defp deleted(socket, error), do: file_error(socket, error)

  defp file_error(socket, {:error, :full}),
    do: fail(socket, "The library is full. Delete an item and try again.")

  defp file_error(socket, {:error, :eexist}),
    do: fail(socket, "This name is already in use. Choose another name.")

  defp file_error(socket, {:error, :conflict}),
    do: fail(socket, "The file changed. Reopen the library and try again.")

  defp file_error(socket, _),
    do: fail(socket, "Check the file type, name and size, then try again.")

  defp attach(label, text), do: send(self(), {:design_attach, label, text})
  defp ok(socket), do: {:noreply, assign(socket, error: nil)}
  defp fail(socket, text), do: {:noreply, assign(socket, error: text)}

  defp ref_url(thread, name),
    do: "/workspaces/#{thread.workspace_id}/threads/#{thread.id}/design-assets/references/#{name}"

  defp colors(theme) do
    for {"--color-" <> name, color} <- Enum.sort(theme.light), is_binary(color), do: {name, color}
  end

  defp scale_index(group, classes, scale) do
    Enum.find_index(scale, &("#{group}-#{&1}" in classes)) || 0
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div
      class="dt-tools"
      id={@id}
      phx-hook="DesignTools"
      phx-target={@myself}
      data-mode={@mode}
      data-selection={@target && Jason.encode!(@target.body_path)}
    >
      <!-- Floating Bottom Tool Dock (Concept A Signature) -->
      <div class="dt-dock" role="toolbar" aria-label="Design studio tools">
        <%= if @screen do %>
          <button
            :for={
              {mode, label, hint} <- [
                {:pick, "Pick", "Pick elements"},
                {:sketch, "Sketch", "Sketch annotations"},
                {:edit, "Edit", "Visual edit"}
              ]
            }
            type="button"
            title={hint}
            phx-click="tool_mode"
            phx-target={@myself}
            phx-value-mode={mode}
            aria-pressed={to_string(mode == @mode)}
          >{label}</button>
          <span class="dt-dock-sep" aria-hidden="true"></span>
        <% end %>
        <button
          :for={name <- ~w(components references fonts)}
          type="button"
          phx-click="tool_panel"
          phx-value-name={name}
          phx-target={@myself}
          aria-pressed={to_string(name == @panel)}
        >{String.capitalize(name)}</button>
      </div>

      <p
        :if={@error && !@panel}
        class="studio-error absolute left-4 right-4 top-20 z-20 shadow-md"
        role="alert"
      >
        {@error}
      </p>

      <!-- Floating Pick Elements Bar -->
      <div :if={@mode == :pick} class="dt-floating-bar dt-pick">
        <span :if={@targets == []} class="text-[12px] text-muted">
          Click up to eight elements in the live preview to attach or target a change.
        </span>
        <button
          :for={{target, i} <- Enum.with_index(@targets)}
          type="button"
          phx-click="remove_target"
          data-ink={ElementChips.color(i)}
          phx-target={@myself}
          phx-value-index={i}
          title={"Remove " <> target.text_prefix}
        >#{i + 1} {target.tag} ×</button>
        <%= if @targets != [] do %>
          <button type="button" data-tool-action="parent">Select parent</button>
          <button type="button" phx-click="attach_targets" phx-target={@myself}>Attach to thread</button>
          <form class="dt-inline" phx-submit="target_prompt" phx-target={@myself}>
            <label class="text-[11.5px] font-medium text-muted">
              Change
              <input name="instruction" required maxlength="1024" placeholder="Describe change…" />
            </label>
            <button type="submit" class="dt-btn-primary">Send request</button>
          </form>
        <% end %>
      </div>

      <!-- Floating Sketch Bar -->
      <div :if={@mode == :sketch} class="dt-floating-bar">
        <label class="text-[11.5px] font-medium text-muted">
          Tool
          <select data-draw-tool>
            <option :for={tool <- @sketch_tools} value={tool}>{String.capitalize(tool)}</option>
          </select>
        </label>
        <label class="text-[11.5px] font-medium text-muted">
          Ink
          <select data-draw-color>
            <option :for={ink <- @inks} value={ink}>{String.capitalize(ink)}</option>
          </select>
        </label>
        <label class="text-[11.5px] font-medium text-muted">
          Note <input data-draw-note maxlength="160" size="14" placeholder="Text for pin" />
        </label>
        <button type="button" data-tool-action="undo">Undo mark</button>
        <button type="button" data-tool-action="clear">Clear marks</button>
        <button type="button" data-tool-action="attach" class="dt-btn-primary">Attach sketch</button>
      </div>

      <!-- Structured Vertical Right-Edge Visual Edit Inspector -->
      <aside :if={@mode == :edit} class="dt-editor" aria-label="Visual inspector">
        <div class="dt-editor-head">
          <span>Visual Edit</span>
          <button
            type="button"
            phx-click="tool_mode"
            phx-value-mode="edit"
            phx-target={@myself}
          >Done</button>
        </div>

        <div class="dt-editor-body">
          <p :if={!@target} class="text-[12.5px] leading-relaxed text-ink-2">
            Click an element in the preview, pick a layer below, or double-click text to edit copy inline.
          </p>

          <%= if @target do %>
            <div class="dt-inspector space-y-4">
              <div>
                <div class="dt-sec-title flex items-center justify-between gap-2">
                  <span>Selected Element</span>
                  <span class="truncate font-mono text-[11px] font-semibold text-pine-fg">
                    {@target.tag}{if @target.dom_id, do: "##{@target.dom_id}"}
                  </span>
                </div>
                <div class="dt-inline">
                  <button type="button" data-tool-action="parent">Select parent</button>
                  <button type="button" phx-click="tool_snippet" phx-target={@myself}>Save component</button>
                  <button
                    :for={
                      {op, label} <- [
                        {"visibility", if("hidden" in @target.classes, do: "Show", else: "Hide")},
                        {"duplicate", "Duplicate"},
                        {"up", "Move up"},
                        {"down", "Move down"},
                        {"delete", "Delete"}
                      ]
                    }
                    type="button"
                    phx-click="tool_structure"
                    phx-target={@myself}
                    phx-value-op={op}
                  >{label}</button>
                </div>
              </div>

              <form
                :if={@copy}
                class="space-y-2 border-l-[3px] border-l-pine bg-canvas p-2.5"
                phx-target={@myself}
                phx-submit="tool_copy"
              >
                <label class="dt-sec-title block" for={"#{@id}-text"}>Edited text</label>
                <textarea id={"#{@id}-text"} name="text" rows="2" class="w-full">{@copy["text"]}</textarea>
                <div class="dt-inline">
                  <button type="submit" class="dt-btn-primary">Save text</button>
                  <button type="button" phx-target={@myself} phx-click="tool_cancel">Cancel</button>
                </div>
              </form>

              <div>
                <div class="dt-sec-title">Spacing &amp; Radius (drag scrub)</div>
                <div class="dt-scrub-grid">
                  <%= for {group, label, values} <- @scrub do %>
                    <% index = scale_index(group, @target.classes, values) %>
                    <div class="dt-scrub-tile">
                      <span>{label}</span>
                      <button
                        type="button"
                        role="slider"
                        aria-label={label}
                        aria-valuemin="0"
                        aria-valuemax={length(values) - 1}
                        aria-valuenow={index}
                        data-scrub={Enum.join(values, " ")}
                        data-group={group}
                        data-start={index}
                        title="Drag or use the arrow keys"
                      >{Enum.at(values, index)}</button>
                    </div>
                  <% end %>
                </div>
              </div>

              <div :if={@theme && colors(@theme) != []} class="space-y-2">
                <div class="dt-sec-title">Theme Swatches</div>
                <div
                  :for={{kind, label} <- [{"text", "Text"}, {"bg", "Fill"}, {"border", "Border"}]}
                  class="space-y-1.5"
                >
                  <span class="block text-[11.5px] font-medium text-ink-2">{label}</span>
                  <div class="dt-inline">
                    <button
                      :for={{name, color} <- colors(@theme)}
                      type="button"
                      title={name}
                      aria-label={"#{label} #{name}"}
                      data-ve-swatch={color}
                      phx-click="tool_class"
                      phx-value-token={"#{kind}-#{name}"}
                      phx-target={@myself}
                    />
                  </div>
                </div>
              </div>

              <div class="space-y-2">
                <label class="dt-sec-title block" for={"#{@id}-utility"}>Tailwind Classes</label>
                <div class="dt-inline">
                  <button
                    :if={@siblings != []}
                    type="button"
                    phx-click="tool_linked"
                    phx-target={@myself}
                    aria-pressed={to_string(@linked)}
                  >Link {length(@siblings)} siblings</button>
                  <span :if={@selected != []} class="text-[11px] text-pine-fg">
                    Previewing on selected screens
                  </span>
                  <button
                    :for={class <- @target.classes}
                    type="button"
                    title={"Remove " <> class}
                    phx-target={@myself}
                    phx-click="tool_class"
                    phx-value-token={class}
                    phx-value-remove="true"
                  >{class} ×</button>
                </div>
                <form class="dt-inline" phx-submit="tool_class" phx-target={@myself}>
                  <input
                    id={"#{@id}-utility"}
                    name="token"
                    maxlength="64"
                    size="14"
                    required
                    placeholder="Add utility…"
                    class="flex-1"
                  />
                  <button type="submit">Add class</button>
                </form>
              </div>

              <form
                :if={@fonts != []}
                class="space-y-1.5"
                phx-submit="tool_class"
                phx-target={@myself}
              >
                <label class="dt-sec-title block" for={"#{@id}-font"}>Brand Font</label>
                <div class="dt-inline">
                  <select id={"#{@id}-font"} name="token" class="flex-1">
                    <option :for={font <- @fonts} value={font.class}>{font.name}</option>
                  </select>
                  <button type="submit">Apply font</button>
                </div>
              </form>

              <form class="space-y-1.5" phx-submit="tool_link" phx-target={@myself}>
                <label class="dt-sec-title block" for={"#{@id}-destination"}>Flow Destination</label>
                <div class="dt-inline">
                  <select id={"#{@id}-destination"} name="screen" class="flex-1">
                    <option value="">Remove link</option>
                    <option value="__back__">Previous screen</option>
                    <option :for={s <- @package.screens} :if={s.id != @screen.id} value={s.id}>
                      {s.title}
                    </option>
                  </select>
                  <button type="submit">Save link</button>
                </div>
              </form>
            </div>
          <% end %>

          <details class="dt-layers" open>
            <summary>Layers ({length(@layers)})</summary>
            <div class="space-y-0.5">
              <button
                :for={layer <- @layers}
                type="button"
                data-layer={Jason.encode!(layer.path)}
                data-tool-action="select"
                aria-pressed={to_string(@target != nil && @target.body_path == layer.path)}
              >
                {String.duplicate("· ", min(length(layer.path) - 1, 8))}{layer.tag}{if layer.id,
                  do: "##{layer.id}"}{if layer.hidden, do: " (hidden)"}
              </button>
            </div>
          </details>
        </div>
      </aside>

      <!-- Static HTML Fallback Bar -->
      <div :if={@fallback} class="dt-floating-bar">
        <span class="text-[12px] text-ink-2">Static HTML could not resolve this edit.</span>
        <button type="button" phx-click="tool_fallback" phx-target={@myself} class="dt-btn-primary">
          Attach to thread
        </button>
        <button type="button" phx-click="tool_cancel" phx-target={@myself}>Cancel</button>
      </div>

      <!-- Multi-Screen Batch Confirmation Bar -->
      <div :if={@batch} class="dt-floating-bar dt-batch">
        <div class="w-full space-y-1.5">
          <details :for={change <- @batch}>
            <summary class="cursor-pointer font-mono text-[11.5px] font-semibold text-ink">
              {change.screen_rel} · {if change.html, do: change.summary, else: "No match"}
            </summary>
            <pre :if={change.html} class="mt-1">{change.excerpt}</pre>
          </details>
        </div>
        <button type="button" phx-click="tool_apply" phx-target={@myself} class="dt-btn-primary">
          Apply changes
        </button>
        <button type="button" phx-click="tool_cancel" phx-target={@myself}>Cancel</button>
      </div>

      <!-- Right-Edge Library Slide-Over (Components / References / Fonts) -->
      <aside :if={@panel} role="dialog" aria-label={String.capitalize(@panel)} class="dt-panel">
        <header class="dt-inline">
          <strong>{String.capitalize(@panel)}</strong>
          <button type="button" phx-click="tool_close" phx-target={@myself}>Close library</button>
        </header>
        <p :if={@error} role="alert" class="studio-error">{@error}</p>
        <%= if @panel in ["references","fonts"] do %>
          <% upload = if @panel == "fonts", do: @uploads.font, else: @uploads.reference %>
          <form
            id={"#{@id}-upload-#{@panel}"}
            phx-submit="tool_upload"
            phx-change="tool_validate"
            phx-target={@myself}
          >
            <label class="text-[12px] text-ink-2">
              {if @panel == "fonts",
                do: "WOFF2, WOFF, TTF or OTF · up to 16 fonts",
                else: "PNG, JPEG or WebP · up to 12 references"} · 5 MiB each
              <.live_file_input upload={upload} />
            </label>
            <p :for={_ <- upload_errors(upload)} role="alert" class="studio-error">
              Choose fewer files.
            </p>
            <div :for={entry <- upload.entries} class="dt-inline">
              <span>{entry.client_name} · {entry.progress}%</span>
              <span :for={_ <- upload_errors(upload, entry)} role="alert" class="text-error-fg">
                Check the file size and format.
              </span>
              <button
                type="button"
                phx-click="tool_cancel_upload"
                phx-value-ref={entry.ref}
                phx-target={@myself}
              >Remove file</button>
            </div>
            <button
              :if={upload.entries != []}
              type="submit"
              phx-disable-with="Uploading…"
              class="dt-btn-primary"
            >Upload files</button>
          </form>
        <% end %>
        <%= if @panel == "references" do %>
          <form phx-submit="tool_refs" phx-target={@myself}>
            <div :for={ref <- @refs} class="dt-inline">
              <label><input type="checkbox" name="files[]" value={ref.name} /> {ref.name}</label>
              <button
                type="button"
                phx-click="tool_lightbox"
                phx-value-name={ref.name}
                phx-target={@myself}
              >
                <img src={ref_url(@thread, ref.name)} alt={"Enlarge " <> ref.name} width="80" />
              </button>
              <.delete_file file={ref} myself={@myself} />
            </div>
            <button :if={@refs != []} type="submit" class="dt-btn-primary">Attach references</button>
          </form>
          <button
            :if={@lightbox}
            type="button"
            class="dt-lightbox"
            phx-click="tool_lightbox"
            phx-target={@myself}
            phx-value-name=""
            aria-label="Close image"
          ><img src={ref_url(@thread, @lightbox.name)} alt={@lightbox.name} /></button>
        <% end %>
        <%= if @panel == "fonts" do %>
          <div :for={font <- @fonts} class="dt-inline justify-between">
            <span class="font-mono text-[12px] font-medium text-ink">{font.name}</span>
            <.delete_file file={font} myself={@myself} />
          </div>
        <% end %>
        <%= if @panel == "components" do %>
          <form :if={@draft} phx-submit="tool_save" phx-target={@myself}>
            <label>Slug <input name="slug" required pattern="[a-z0-9][a-z0-9-]*" maxlength="64" /></label>
            <label>Reuse target (optional)
            <input name="reuse" maxlength="96" placeholder="Button.render/1" /></label>
            <label :if={@system}><input type="checkbox" name="bind" checked /> Bind to {@system.name}</label>
            <pre>{String.slice(@draft.html,0,640)}</pre>
            <div class="dt-inline">
              <span class="font-mono text-[11px] text-muted">{@draft.audit.drift_count} drift findings</span>
              <button
                :if={@draft.audit.snappable_count > 0}
                type="button"
                phx-click="tool_snap"
                phx-target={@myself}
              >Snap to @theme</button>
              <button type="submit" class="dt-btn-primary">Save component</button>
            </div>
          </form>
          <p :if={!@draft} class="text-[12px] text-muted">
            In Visual edit, select an element to save it or insert a component after it.
          </p>
          <article :for={item <- @library} class="space-y-2">
            <div class="flex items-center justify-between gap-2">
              <strong class="font-mono text-[12.5px] text-ink">@{item.slug}</strong>
              <span :if={item.reuse} class="font-mono text-[11px] text-muted">Reuse {item.reuse}</span>
            </div>
            <div class="dt-inline">
              <div
                :for={mode <- ~w(light dark)}
                class="ds-preview"
                id={"#{@id}-#{item.slug}-#{mode}"}
                data-width="390"
                data-digest={item.sha256}
                phx-hook="DesignPreviewFrame"
              >
                <iframe
                  sandbox="allow-scripts"
                  loading="lazy"
                  referrerpolicy="no-referrer"
                  title={"#{item.slug} in #{mode} mode"}
                  src={"/workspaces/#{@workspace.id}/design-components/#{item.slug}/preview?mode=#{mode}&digest=#{item.sha256}"}
                ></iframe>
              </div>
            </div>
            <div class="dt-inline">
              <button
                :for={
                  {action, label} <- [
                    {"attach", "Attach"},
                    {"insert", "Insert after"},
                    {"delete", "Delete"}
                  ]
                }
                :if={action != "insert" || @target}
                type="button"
                phx-click="tool_component"
                phx-value-slug={item.slug}
                phx-value-sha={item.sha256}
                phx-value-action={action}
                phx-target={@myself}
                data-confirm={if action == "delete", do: "Delete #{item.slug} from this workspace?"}
              >{label}</button>
            </div>
          </article>
        <% end %>
      </aside>
    </div>
    """
  end

  defp delete_file(assigns) do
    ~H"""
    <button
      type="button"
      phx-click="tool_delete"
      phx-value-name={@file.name}
      phx-value-sha={@file.sha256}
      phx-target={@myself}
      data-confirm={"Delete #{@file.name} from disk?"}
    >Delete file</button>
    """
  end
end
