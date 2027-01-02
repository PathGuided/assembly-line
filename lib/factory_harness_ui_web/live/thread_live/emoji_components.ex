defmodule FactoryHarnessUiWeb.ThreadLive.EmojiComponents do
  @moduledoc """
  Slack-style searchable Emoji Picker popover and Add Custom Emoji workspace modal.
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUi.Emojis

  @category_tabs [
    {"Quick", "⚡", "Quick reactions"},
    {"Smileys", "😀", "Smileys"},
    {"Gestures", "👍", "Gestures"},
    {"Dev & Work", "🚀", "Dev & Work"},
    {"Objects", "☕", "Objects"},
    {"Symbols", "✅", "Symbols"},
    {"Celebration", "🎉", "Celebration"},
    {"Custom", "✨", "Custom workspace emojis"}
  ]

  attr :message, :map, required: true
  attr :custom_emojis, :list, default: []

  def reaction_picker(assigns) do
    assigns =
      assigns
      |> assign(:tabs, @category_tabs)
      |> assign(:catalog, Emojis.catalog())

    ~H"""
    <div
      id={"reaction-picker-#{@message.id}"}
      phx-hook="EmojiPicker"
      data-message-id={@message.id}
      role="dialog"
      aria-label="Choose a reaction"
      class="fixed inset-x-3 bottom-3 z-50 mx-auto flex w-[calc(100vw-24px)] max-w-[336px] flex-col rounded-panel border border-border-strong bg-white shadow-[0_12px_32px_rgba(19,32,48,0.16)] sm:absolute sm:inset-auto sm:left-0 sm:top-full sm:mt-1.5 sm:w-[336px]"
    >
      <!-- Search input -->
      <div class="border-b border-border px-2.5 py-2">
        <div class="flex items-center gap-1.5 rounded-control border border-input-border bg-canvas/55 px-2.5 py-1.5 focus-within:border-pine focus-within:bg-white">
          <svg
            class="h-3.5 w-3.5 shrink-0 text-muted"
            viewBox="0 0 16 16"
            fill="none"
            stroke="currentColor"
            stroke-width="1.6"
            stroke-linecap="round"
            aria-hidden="true"
          >
            <circle cx="7" cy="7" r="4.5" />
            <path d="m10.5 10.5 3 3" />
          </svg>
          <input
            type="search"
            data-emoji-search="true"
            placeholder="Search emoji…"
            aria-label="Search emoji"
            autocomplete="off"
            class="w-full border-0 bg-transparent text-[13px] text-ink placeholder:text-muted outline-none"
          />
        </div>
      </div>

      <!-- Category tabs -->
      <div
        role="tablist"
        aria-label="Emoji categories"
        class="flex items-center justify-between gap-0.5 border-b border-border px-2 py-1"
      >
        <button
          :for={{cat, icon, label} <- @tabs}
          type="button"
          role="tab"
          data-emoji-tab={cat}
          aria-selected={if cat == "Quick", do: "true", else: "false"}
          title={label}
          aria-label={label}
          class={[
            "flex h-7 flex-1 cursor-pointer items-center justify-center rounded-control text-[14px] transition-colors",
            cat == "Quick" && "bg-pine-bg text-pine-fg",
            cat != "Quick" && "text-muted hover:bg-canvas hover:text-ink"
          ]}
        >
          <span aria-hidden="true">{icon}</span>
        </button>
      </div>

      <!-- Scrollable emoji grid -->
      <div data-emoji-scroll="true" class="max-h-[224px] overflow-y-auto px-2 py-2">
        <div
          data-emoji-section-label="true"
          class="mb-1.5 px-1 font-mono text-[10.5px] font-semibold uppercase tracking-wide text-ink-2"
        >
          Quick
        </div>

        <div data-emoji-grid="true" class="grid grid-cols-8 gap-0.5">
          <!-- Workspace custom emojis -->
          <button
            :for={ce <- @custom_emojis}
            type="button"
            phx-click="toggle_reaction"
            phx-value-message={@message.id}
            phx-value-emoji={":#{ce.shortcode}:"}
            data-emoji-item="true"
            data-emoji-kind="custom"
            data-category="Custom"
            data-quick="false"
            data-shortcode={ce.shortcode}
            data-preview-url={"/custom-emojis/#{ce.id}"}
            data-search={String.downcase("#{ce.shortcode} custom")}
            title={":#{ce.shortcode}:"}
            aria-label={"React :#{ce.shortcode}:"}
            class="flex h-9 w-9 cursor-pointer items-center justify-center rounded-control hover:bg-pine-bg focus-visible:outline-2 focus-visible:outline-pine"
          >
            <img
              src={"/custom-emojis/#{ce.id}"}
              alt={":#{ce.shortcode}:"}
              class="h-5 w-5 object-contain"
              loading="lazy"
            />
          </button>

          <!-- Curated standard emojis (each unique emoji rendered once) -->
          <button
            :for={entry <- @catalog}
            type="button"
            phx-click="toggle_reaction"
            phx-value-message={@message.id}
            phx-value-emoji={entry.emoji}
            data-emoji-item="true"
            data-emoji-kind="standard"
            data-category={entry.category}
            data-quick={if entry.quick?, do: "true", else: "false"}
            data-shortcode={entry.shortcode}
            data-preview-glyph={entry.emoji}
            data-search={
              Enum.join([entry.shortcode, entry.category | entry.aliases ++ entry.keywords], " ")
              |> String.downcase()
            }
            title={":#{entry.shortcode}:"}
            aria-label={"React #{entry.emoji}"}
            class="flex h-9 w-9 cursor-pointer items-center justify-center rounded-control text-[18px] leading-none hover:bg-pine-bg focus-visible:outline-2 focus-visible:outline-pine"
          >
            {entry.emoji}
          </button>
        </div>

        <p
          data-emoji-empty="true"
          class="hidden py-6 text-center text-[12.5px] text-muted"
        >
          No matching emojis
        </p>
      </div>

      <!-- Footer with live preview and + Add emoji -->
      <div class="flex items-center justify-between gap-2 border-t border-border bg-canvas/55 px-2.5 py-2">
        <div
          data-emoji-preview="true"
          class="flex min-w-0 items-center gap-1.5 text-[12px] text-ink-2"
        >
          <span data-emoji-preview-glyph="true" class="text-[15px] leading-none"></span>
          <span data-emoji-preview-name="true" class="truncate font-mono text-[11.5px]">
            Choose an emoji
          </span>
        </div>
        <button
          type="button"
          phx-click="open_custom_emoji_modal"
          data-add-custom-emoji="true"
          class="inline-flex h-7 shrink-0 cursor-pointer items-center gap-1 rounded-control border border-border-strong bg-white px-2 text-[11.5px] font-semibold text-ink hover:bg-canvas"
        >
          <span aria-hidden="true">+</span>
          <span>Add emoji</span>
        </button>
      </div>
    </div>
    """
  end

  attr :open?, :boolean, default: false
  attr :workspace, :map, default: nil
  attr :custom_emojis, :list, default: []
  attr :shortcode, :string, default: ""
  attr :error, :string, default: nil
  attr :notice, :string, default: nil
  attr :upload, :any, default: nil

  def custom_emoji_modal(assigns) do
    ~H"""
    <div
      :if={@open?}
      id="custom-emoji-modal"
      role="dialog"
      aria-modal="true"
      aria-labelledby="custom-emoji-modal-title"
      class="fixed inset-0 z-50 flex items-center justify-center bg-ink/35 p-4 backdrop-blur-[2px]"
    >
      <div class="flex max-h-[calc(100vh-32px)] w-full max-w-[460px] flex-col overflow-hidden rounded-panel border border-border-strong bg-white shadow-[0_20px_50px_rgba(19,32,48,0.22)]">
        <header class="flex h-[52px] shrink-0 items-center justify-between border-b border-border px-5">
          <div>
            <h2 id="custom-emoji-modal-title" class="font-display text-[15px] font-semibold text-ink">
              Add custom emoji
            </h2>
          </div>
          <button
            type="button"
            phx-click="close_custom_emoji_modal"
            aria-label="Close custom emoji dialog"
            class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-control text-muted hover:bg-canvas hover:text-ink"
          >
            <svg
              class="h-4 w-4"
              viewBox="0 0 16 16"
              fill="none"
              stroke="currentColor"
              stroke-width="1.8"
              stroke-linecap="round"
              aria-hidden="true"
            >
              <path d="M4 4l8 8M12 4l-8 8" />
            </svg>
          </button>
        </header>

        <div class="min-h-0 flex-1 space-y-4 overflow-y-auto px-5 py-4">
          <div
            :if={is_binary(@error) and @error != ""}
            id="custom-emoji-error"
            role="alert"
            class="border-l-[3px] border-l-error-fg bg-error-bg/70 px-3.5 py-2 text-[12.5px] font-medium text-error-fg"
          >
            {@error}
          </div>

          <div
            :if={is_binary(@notice) and @notice != ""}
            id="custom-emoji-notice"
            role="status"
            class="border-l-[3px] border-l-pine bg-pine-bg/60 px-3.5 py-2 text-[12.5px] font-medium text-pine-fg"
          >
            {@notice}
          </div>

          <form
            id="custom-emoji-upload-form"
            phx-change="validate_custom_emoji"
            phx-submit="save_custom_emoji"
            class="space-y-3.5"
          >
            <div>
              <label for="custom-emoji-shortcode" class="block text-[12.5px] font-semibold text-ink">
                Shortcode
              </label>
              <div class="mt-1 flex items-center rounded-control border border-input-border bg-white px-2.5 focus-within:border-pine">
                <span class="font-mono text-[13px] text-muted" aria-hidden="true">:</span>
                <input
                  id="custom-emoji-shortcode"
                  type="text"
                  name="custom_emoji[shortcode]"
                  value={@shortcode}
                  placeholder="shipit"
                  maxlength="32"
                  autocomplete="off"
                  required
                  class="h-9 min-w-0 flex-1 border-0 bg-transparent px-1 font-mono text-[13px] text-ink placeholder:text-muted/70 outline-none"
                />
                <span class="font-mono text-[13px] text-muted" aria-hidden="true">:</span>
              </div>
              <p class="mt-1 text-[11.5px] text-muted">
                Lowercase letters, numbers, underscores, or hyphens (up to 32 chars).
              </p>
            </div>

            <div :if={@upload}>
              <label class="block text-[12.5px] font-semibold text-ink">
                Image file
              </label>
              <div class="mt-1 flex flex-col gap-2 rounded-control border border-border-strong bg-canvas/55 p-3">
                <.live_file_input
                  upload={@upload}
                  class="block w-full cursor-pointer text-[12.5px] text-ink-2 file:mr-3 file:cursor-pointer file:rounded-control file:border file:border-border-strong file:bg-white file:px-2.5 file:py-1 file:text-[12px] file:font-semibold file:text-ink hover:file:bg-canvas"
                />
                <p class="text-[11.5px] text-muted">
                  PNG, JPEG, GIF, or WebP · max 512 KB.
                </p>

                <div
                  :for={entry <- @upload.entries}
                  class="flex items-center justify-between gap-2 border-t border-border pt-2"
                >
                  <div class="flex min-w-0 items-center gap-2.5">
                    <.live_img_preview entry={entry} class="h-9 w-9 shrink-0 object-contain" />
                    <div class="min-w-0">
                      <div class="truncate font-mono text-[12px] font-medium text-ink">
                        {entry.client_name}
                      </div>
                      <div class="text-[11px] text-muted">{entry.progress}%</div>
                    </div>
                  </div>
                  <button
                    type="button"
                    phx-click="cancel_custom_emoji_upload"
                    phx-value-ref={entry.ref}
                    aria-label="Remove selected image"
                    class="cursor-pointer rounded-control px-2 py-1 text-[12px] font-medium text-muted hover:bg-white hover:text-error-fg"
                  >
                    Remove
                  </button>
                </div>

                <p
                  :for={err <- upload_errors(@upload)}
                  role="alert"
                  class="border-l-[3px] border-l-error-fg bg-error-bg/70 px-2.5 py-1 text-[12px] font-medium text-error-fg"
                >
                  {upload_error_message(err)}
                </p>
                <p
                  :for={err <- Enum.flat_map(@upload.entries, &upload_errors(@upload, &1))}
                  role="alert"
                  class="border-l-[3px] border-l-error-fg bg-error-bg/70 px-2.5 py-1 text-[12px] font-medium text-error-fg"
                >
                  {upload_error_message(err)}
                </p>
              </div>
            </div>

            <div class="flex items-center justify-end gap-2 pt-1">
              <button
                type="button"
                phx-click="close_custom_emoji_modal"
                class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-medium text-ink hover:bg-canvas"
              >
                Close
              </button>
              <button
                type="submit"
                phx-disable-with="Uploading…"
                class="inline-flex h-8 cursor-pointer items-center rounded-control bg-pine px-3.5 text-[12.5px] font-semibold text-white hover:bg-pine-hover disabled:cursor-wait disabled:opacity-60"
              >
                Add emoji
              </button>
            </div>
          </form>

          <div class="border-t border-border pt-3.5">
            <div class="flex items-center justify-between">
              <h3 class="font-mono text-[11px] font-semibold uppercase tracking-wide text-muted">
                Workspace custom emojis ({length(@custom_emojis)})
              </h3>
            </div>

            <p :if={@custom_emojis == []} class="mt-2 text-[12.5px] text-muted">
              No custom emojis yet for {(@workspace && @workspace.name) || "this workspace"}.
            </p>

            <ul
              :if={@custom_emojis != []}
              id="workspace-custom-emojis-list"
              class="mt-2 divide-y divide-border"
            >
              <li
                :for={ce <- @custom_emojis}
                id={"custom-emoji-row-#{ce.id}"}
                class="flex items-center justify-between gap-2 py-2"
              >
                <div class="flex min-w-0 items-center gap-2.5">
                  <img
                    src={"/custom-emojis/#{ce.id}"}
                    alt={":#{ce.shortcode}:"}
                    class="h-6 w-6 shrink-0 object-contain"
                  />
                  <span class="truncate font-mono text-[12.5px] font-medium text-ink">
                    :{ce.shortcode}:
                  </span>
                  <span class="shrink-0 font-mono text-[11px] text-muted">
                    {Float.round(ce.byte_size / 1024, 1)} KB
                  </span>
                </div>
                <button
                  type="button"
                  phx-click="delete_custom_emoji"
                  phx-value-id={ce.id}
                  aria-label={"Delete :#{ce.shortcode}:"}
                  class="cursor-pointer rounded-control px-2 py-1 text-[11.5px] font-medium text-error-fg hover:bg-error-bg"
                >
                  Delete
                </button>
              </li>
            </ul>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp upload_error_message(:too_large), do: "File exceeds the 512 KB maximum size."

  defp upload_error_message(:not_accepted),
    do: "Only PNG, JPEG, GIF, and WebP images are allowed."

  defp upload_error_message(:too_many_files), do: "Upload one image at a time."
  defp upload_error_message(_), do: "Could not upload image."
end
