defmodule FactoryHarnessUiWeb.ThreadLive.FileReader do
  @moduledoc "Shared viewer for repository files in a workspace or a run checkout."
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUiWeb.Markdown
  alias FactoryHarnessUiWeb.ThreadLive.Helpers

  attr :identity, :any, required: true
  attr :version, :integer, required: true
  attr :file, :map, required: true
  attr :path, :string, required: true
  attr :line, :integer, default: nil
  attr :last, :integer, default: nil
  attr :editing, :boolean, default: false
  attr :draft, :string, default: nil
  attr :target, :any, required: true

  def reader(assigns) do
    # A new file or a change between reading and editing must remount the
    # editor. Draft acknowledgements leave the selection and undo history alone.
    key =
      {assigns.identity, assigns.path, assigns.version, assigns.editing,
       !assigns.editing && assigns.file.hash}

    id = :crypto.hash(:sha256, :erlang.term_to_binary(key)) |> Base.url_encode64(padding: false)

    assigns =
      assigns
      |> assign(:id, "workspace-reader-" <> id)
      |> assign(:preview, preview(assigns.path, assigns.editing))

    ~H"""
    <section
      id={@id}
      phx-hook="WorkspaceFile"
      phx-update="ignore"
      data-kind={@file.kind}
      data-version={@version}
      data-target={@target}
      data-path={@path}
      data-line={@line}
      data-last={@last}
      data-editing={to_string(@editing)}
      data-preview={@preview}
      data-content={
        @file.kind == :text &&
          Jason.encode!(if(@editing, do: @draft || @file.content, else: @file.content))
      }
      aria-label={"Contents of #{@path}"}
      class="flex min-h-0 min-w-0 flex-1 flex-col overflow-hidden bg-white"
    >
      <%= cond do %>
        <% @file.kind == :text -> %>
          <div class={[
            "shrink-0 flex-wrap items-center gap-2 border-b border-hairline px-3 py-1.5 text-[13px] text-muted",
            @editing && "hidden md:flex",
            not @editing && "flex"
          ]}>
            <div
              :if={@preview}
              class="inline-flex items-center gap-0.5 rounded-control bg-surface p-0.5"
              aria-label="File view"
              role="group"
            >
              <button
                :for={{mode, title} <- [{"preview", "Preview"}, {"source", "Source"}]}
                type="button"
                data-mode={mode}
                class="rounded-[4px] px-2.5 py-1 font-medium hover:text-ink aria-pressed:bg-white aria-pressed:text-ink aria-pressed:shadow-sm focus-visible:outline-2 focus-visible:outline-pine"
              >{title}</button>
            </div>
            <div data-navigation class="ml-auto flex items-center gap-2">
              <label for={@id <> "-line"}>Line</label>
              <input
                id={@id <> "-line"}
                data-go
                type="number"
                inputmode="numeric"
                min="1"
                value={@line || 1}
                title="Go to line (Ctrl or Command + G)"
                class="h-7 w-[5.5rem] rounded-control border border-input-border bg-white px-2 font-mono text-xs text-ink focus:border-pine focus:outline-pine"
              />
              <span data-total class="tabular-nums"></span>
              <button
                type="button"
                data-jump
                aria-label="Go to line"
                class="h-7 rounded-control px-2 font-medium text-pine-fg hover:bg-pine-bg focus-visible:outline-2 focus-visible:outline-pine"
              >Go</button>
            </div>
          </div>
          <div
            :if={@editing}
            id="wb-mobile-editor-notice"
            class="flex min-h-0 flex-1 flex-col overflow-hidden md:hidden"
          >
            <div class="shrink-0 border-b border-hairline border-l-[3px] border-l-pine bg-canvas/70 px-4 py-3 text-[12.5px] leading-[1.5] text-ink-2">
              <p class="font-semibold text-ink">Best on desktop</p>
              <p class="mt-0.5">
                Code editing is best on a wider screen. Showing a stacked read-only preview below.
              </p>
            </div>
            <pre class="min-h-0 flex-1 overflow-auto bg-white p-4 font-mono text-[12px] leading-[1.6] text-ink"><code data-draft-preview>{@draft || @file.content}</code></pre>
          </div>
          <div
            data-source
            class={[
              "min-h-0 min-w-0 flex-1 overflow-hidden",
              @editing && "hidden md:block"
            ]}
          >
          </div>
          <div
            :if={@preview == "markdown"}
            data-rendered
            class="min-h-0 flex-1 overflow-auto px-4 py-5 sm:px-8"
          >
            <p :if={String.trim(@file.content) == ""} class="text-sm text-muted">
              This file is empty.
            </p>
            <Markdown.markdown content={@file.content} breaks={false} class="mx-auto max-w-3xl" />
          </div>
          <iframe
            :if={@preview == "sandbox"}
            data-rendered
            title={"Preview of #{@path}"}
            class="min-h-0 w-full flex-1 border-0"
            sandbox=""
            referrerpolicy="no-referrer"
          ></iframe>
        <% @file.kind == :image and @file.mime in ~w(image/png image/jpeg image/webp image/gif image/avif image/bmp) -> %>
          <div class="flex shrink-0 flex-wrap items-center gap-2 border-b border-hairline px-3 py-1.5 text-[13px] text-muted">
            <span data-dimensions role="status" class="tabular-nums"></span>
            <span>{Helpers.format_bytes(@file.size)}</span>
            <div class="ml-auto flex items-center gap-1">
              <button
                :for={
                  {action, label, icon} <- [
                    {"out", "Zoom out", "hero-minus"},
                    {"in", "Zoom in", "hero-plus"}
                  ]
                }
                type="button"
                data-zoom={action}
                aria-label={label}
                title={label}
                class="grid size-8 place-items-center rounded-control hover:bg-surface hover:text-ink disabled:opacity-40"
              ><.icon name={icon} class="size-4" /></button>
              <button
                type="button"
                data-zoom="actual"
                title="Actual size"
                class="min-w-14 rounded-control px-1 py-1.5 tabular-nums hover:bg-surface hover:text-ink"
              >100%</button>
              <button
                type="button"
                data-zoom="fit"
                class="rounded-control px-2 py-1.5 font-medium text-pine-fg hover:bg-pine-bg"
              >Fit</button>
            </div>
          </div>
          <div class="min-h-0 flex-1 overflow-auto bg-canvas p-4">
            <img
              data-image
              src={"data:#{@file.mime};base64,#{Base.encode64(@file.content)}"}
              alt={Path.basename(@path)}
              class="mx-auto h-auto max-w-full"
            />
          </div>
        <% true -> %>
          <div class="m-auto max-w-md p-6 text-center">
            <p class="font-semibold text-ink">
              {if @file.kind == :large,
                do: "This file exceeds the preview limit.",
                else: "Preview unavailable for this file type."}
            </p>
            <p class="mt-1 break-words text-sm text-muted">
              {@file.mime || "Binary file"} · {Helpers.format_bytes(@file.size)}
            </p>
            <p class="mt-3 text-sm text-muted">
              Open the file in the selected checkout to inspect it.
            </p>
          </div>
      <% end %>
    </section>
    """
  end

  defp preview(_, true), do: nil

  defp preview(path, _) do
    case String.downcase(Path.extname(path)) do
      ext when ext in ~w(.md .markdown .mdown) -> "markdown"
      ext when ext in ~w(.svg .html .htm) -> "sandbox"
      _ -> nil
    end
  end
end
