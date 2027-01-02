import {
  chipDisplayText,
  emojiInsertText,
  findActiveTrigger,
  filterCatalogForTrigger,
  flattenGroups,
  serializeEditorDocument,
  toolbarTriggerText,
} from "./chat_composer_core.mjs"
import {buildComposerEmojiPicker} from "./emoji_picker.js"

function chipClasses(entity) {
  switch (entity) {
    case "model":
      return "inline-flex items-center gap-1 rounded-[5px] border border-ink/20 bg-ink px-1.5 py-0.5 font-mono text-[12px] font-medium text-white align-baseline mx-0.5"
    case "repo":
      return "inline-flex items-center gap-1 rounded-[5px] border border-border-strong bg-surface-2 px-1.5 py-0.5 font-mono text-[12px] font-medium text-ink align-baseline mx-0.5"
    case "person":
      return "inline-flex items-center gap-1 rounded-[5px] border border-border-strong bg-white px-1.5 py-0.5 text-[12px] font-semibold text-ink align-baseline mx-0.5"
    case "thread":
      return "inline-flex items-center gap-1 rounded-[5px] border border-pine-border bg-pine-bg px-1.5 py-0.5 font-mono text-[12px] font-medium text-pine-fg align-baseline mx-0.5"
    case "skill":
      return "inline-flex items-center gap-1 rounded-[5px] border border-caution-border bg-caution-bg px-1.5 py-0.5 font-mono text-[12px] font-medium text-caution-fg align-baseline mx-0.5"
    default:
      return "inline-flex items-center rounded-[5px] bg-surface px-1.5 py-0.5 font-mono text-[12px] text-ink mx-0.5"
  }
}

function entityBadgeLabel(entity) {
  switch (entity) {
    case "model": return "Model"
    case "repo": return "Repo"
    case "person": return "Person"
    case "thread": return "Channel"
    case "skill": return "Skill"
    case "emoji": return "Emoji"
    default: return ""
  }
}

function parseCatalog(el) {
  try {
    return JSON.parse(el.dataset.catalog || "{}")
  } catch (_e) {
    return {}
  }
}

function draftDocument(value) {
  return {
    type: "doc",
    content: value.split("\n").map(line => ({
      type: "paragraph",
      content: line ? [{type: "text", text: line}] : [],
    })),
  }
}

export const ChatComposer = {
  mounted() {
    this.editor = null
    this.catalog = parseCatalog(this.el)
    this.menuEl = null
    this.emojiPicker = null
    this.activeTrigger = null
    this.activeGroups = []
    this.selectedIndex = 0
    this.destroyedHook = false
    this.textarea = document.getElementById(this.el.dataset.textareaId || "thread-composer")
    this.entitiesInput = document.getElementById(this.el.dataset.entitiesId || "thread-composer-entities")
    this.form = this.textarea ? this.textarea.closest("form") : null
    this.onInput = () => {
      if (!this.editor || this.syncing) return
      const {body} = serializeEditorDocument(this.editor.getJSON())
      const value = this.textarea.value
      if (value === body) return

      if (value.startsWith(body)) {
        // Dictation appends to the textarea. Keep existing atomic chips intact.
        const {state, view} = this.editor
        view.dispatch(state.tr.insertText(value.slice(body.length), state.doc.content.size - 1))
      } else {
        this.editor.commands.setContent(draftDocument(value))
      }
    }
    this.textarea?.addEventListener("input", this.onInput)
    this.onTriggerClick = event => {
      const emojiBtn =
        event.target && event.target.closest
          ? event.target.closest("[data-composer-emoji-trigger]")
          : null
      if (emojiBtn) {
        event.preventDefault()
        this.toggleEmojiPicker(emojiBtn)
        return
      }

      const btn = event.target && event.target.closest ? event.target.closest("[data-composer-trigger]") : null
      if (!btn) return
      const token = btn.getAttribute("data-composer-trigger")
      if (!token) return
      event.preventDefault()
      this.closeEmojiPicker()
      if (this.editor) {
        const {doc, selection: {from}} = this.editor.state
        const before = doc.textBetween(Math.max(0, from - 1), from, "\n", "\ufffc")
        this.editor.chain().focus().insertContent(toolbarTriggerText(before, token)).run()
      } else if (this.textarea) {
        const cur = this.textarea.value || ""
        this.textarea.value = cur + toolbarTriggerText(cur.slice(-1), token)
        this.textarea.focus()
        this.textarea.dispatchEvent(new Event("input", {bubbles: true}))
      }
    }
    this.onDocMouseDown = event => {
      if (!this.emojiPicker) return
      if (this.emojiPicker.el.contains(event.target)) return
      if (event.target?.closest?.("[data-composer-emoji-trigger]")) return
      this.closeEmojiPicker()
    }
    this.onWindowKeydown = event => {
      if (event.key === "Escape" && this.emojiPicker) {
        event.preventDefault()
        this.closeEmojiPicker()
      }
    }
    this.composerRoot = this.el.closest("[data-composer-root]") || this.form?.parentElement
    this.composerRoot?.addEventListener("click", this.onTriggerClick)
    document.addEventListener("mousedown", this.onDocMouseDown)
    window.addEventListener("keydown", this.onWindowKeydown)

    this.handleEvent("composer:clear", ({thread_id}) => {
      if (String(thread_id) !== this.el.dataset.threadId) return
      this.editor?.commands.clearContent(false)
      if (this.textarea) this.textarea.value = ""
      if (this.entitiesInput) this.entitiesInput.value = "[]"
      this.closeMenu()
      this.closeEmojiPicker()
    })

    this.handleEvent("custom_emojis:updated", ({custom_emojis}) => {
      this.catalog = {...this.catalog, custom_emojis: custom_emojis || []}
      this.emojiPicker?.updateCustomEmojis(this.catalog.custom_emojis)
    })

    this.initEditor()
  },

  updated() {
    const parsed = parseCatalog(this.el)
    this.catalog = {
      ...parsed,
      custom_emojis: parsed.custom_emojis || this.catalog.custom_emojis || [],
    }
    this.emojiPicker?.updateCustomEmojis(this.catalog.custom_emojis)
  },

  destroyed() {
    this.destroyedHook = true
    this.textarea?.removeEventListener("input", this.onInput)
    this.composerRoot?.removeEventListener("click", this.onTriggerClick)
    document.removeEventListener("mousedown", this.onDocMouseDown)
    window.removeEventListener("keydown", this.onWindowKeydown)
    this.closeMenu()
    this.closeEmojiPicker()
    if (this.editor) {
      this.editor.destroy()
      this.editor = null
    }
  },

  toggleEmojiPicker(triggerBtn) {
    if (this.emojiPicker) {
      this.closeEmojiPicker()
      return
    }
    this.closeMenu()
    this.emojiPicker = buildComposerEmojiPicker({
      customEmojis: this.catalog.custom_emojis || [],
      onSelect: item => {
        this.insertEmojiAtCursor(item)
        this.closeEmojiPicker()
      },
      onAddCustom: () => {
        this.closeEmojiPicker()
        this.pushEvent("open_custom_emoji_modal", {})
      },
      onClose: () => this.closeEmojiPicker(),
    })
    this.el.appendChild(this.emojiPicker.el)
    if (triggerBtn) triggerBtn.setAttribute("aria-expanded", "true")
    requestAnimationFrame(() => this.emojiPicker?.focusSearch())
  },

  closeEmojiPicker() {
    if (this.emojiPicker) {
      this.emojiPicker.el.remove()
      this.emojiPicker = null
    }
    const triggerBtn = this.composerRoot?.querySelector("[data-composer-emoji-trigger]")
    if (triggerBtn) triggerBtn.setAttribute("aria-expanded", "false")
  },

  insertEmojiAtCursor(item) {
    if (!item) return
    if (this.editor) {
      const {doc, selection: {from}} = this.editor.state
      const before = doc.textBetween(Math.max(0, from - 1), from, "\n", "\ufffc")
      const text = emojiInsertText(item, before)
      this.editor.chain().focus().insertContent(text).run()
      this.syncHiddenInputs()
    } else if (this.textarea) {
      const start = this.textarea.selectionStart ?? this.textarea.value.length
      const end = this.textarea.selectionEnd ?? this.textarea.value.length
      const val = this.textarea.value || ""
      const text = emojiInsertText(item, val.slice(0, start))
      this.textarea.value = val.slice(0, start) + text + val.slice(end)
      const nextPos = start + text.length
      this.textarea.focus()
      this.textarea.setSelectionRange(nextPos, nextPos)
      this.textarea.dispatchEvent(new Event("input", {bubbles: true}))
    }
  },

  async initEditor() {
    if (!this.textarea) return
    try {
      const vendor = await import("../vendor/tiptap.mjs")
      if (this.destroyedHook) return

      const EntityChip = vendor.Node.create({
        name: "entityChip",
        group: "inline",
        inline: true,
        atom: true,
        selectable: false,
        addAttributes() {
          return {
            entity: {default: "model"},
            id: {default: ""},
            alias: {default: ""},
            label: {default: ""},
          }
        },
        parseHTML() {
          return [{tag: "span[data-entity-chip]"}]
        },
        renderHTML({HTMLAttributes}) {
          const text = chipDisplayText(HTMLAttributes)
          const badge = entityBadgeLabel(HTMLAttributes.entity)
          return [
            "span",
            vendor.mergeAttributes(
              {"data-entity-chip": HTMLAttributes.entity, class: chipClasses(HTMLAttributes.entity), contenteditable: "false"},
              HTMLAttributes
            ),
            text,
            badge ? ["span", {class: "opacity-75 text-[10px] uppercase tracking-wide"}, badge] : "",
          ]
        },
      })

      const host = this.el.querySelector("[data-tiptap-mount]")
      if (!host) return

      this.editor = new vendor.Editor({
        element: host,
        extensions: [
          vendor.StarterKit.configure({
            heading: false,
            blockquote: false,
            codeBlock: false,
            horizontalRule: false,
            bulletList: false,
            orderedList: false,
          }),
          vendor.Placeholder.configure({
            placeholder: this.textarea.placeholder || "Message channel… (@ for models/repos/people, # for channels, / for skills, : for emojis)",
          }),
          EntityChip,
        ],
        content: draftDocument(this.textarea.value),
        editorProps: {
          attributes: {
            class: "min-h-[48px] max-h-[200px] overflow-y-auto px-3 pb-2 pt-1 text-[14.5px] leading-[1.5] text-ink outline-none",
            role: "textbox",
            "aria-multiline": "true",
            "aria-label": "Channel message composer",
          },
          handleKeyDown: (_view, event) => this.handleKeyDown(event),
        },
        onUpdate: () => {
          this.syncHiddenInputs()
          this.updateTriggerMenu()
        },
        onSelectionUpdate: () => {
          this.updateTriggerMenu()
        },
      })

      // Hide fallback textarea visually once TipTap mounts successfully
      this.textarea.classList.add("sr-only")
      this.textarea.setAttribute("tabindex", "-1")
    } catch (_err) {
      // Fallback gracefully to the native textarea if TipTap fails to load
    }
  },

  syncHiddenInputs() {
    if (!this.editor || !this.textarea) return
    const {body, entities} = serializeEditorDocument(this.editor.getJSON())
    const encoded = JSON.stringify(entities)
    if (this.textarea.value === body && this.entitiesInput?.value === encoded) return
    this.textarea.value = body
    if (this.entitiesInput) this.entitiesInput.value = encoded
    this.syncing = true
    try {
      this.textarea.dispatchEvent(new Event("input", {bubbles: true}))
    } finally {
      this.syncing = false
    }
  },

  handleKeyDown(event) {
    if (this.menuEl && this.activeGroups.length > 0) {
      const flat = flattenGroups(this.activeGroups)
      if (event.key === "ArrowDown") {
        event.preventDefault()
        this.selectedIndex = (this.selectedIndex + 1) % flat.length
        this.renderMenu()
        return true
      }
      if (event.key === "ArrowUp") {
        event.preventDefault()
        this.selectedIndex = (this.selectedIndex - 1 + flat.length) % flat.length
        this.renderMenu()
        return true
      }
      if (event.key === "Enter" || event.key === "Tab") {
        event.preventDefault()
        const picked = flat[this.selectedIndex]
        if (picked) this.insertChip(picked)
        return true
      }
      if (event.key === "Escape") {
        event.preventDefault()
        this.closeMenu()
        return true
      }
    }

    if (event.key === "Enter" && !event.shiftKey && !event.isComposing) {
      event.preventDefault()
      this.syncHiddenInputs()
      if (this.form) {
        this.form.dispatchEvent(new Event("submit", {bubbles: true, cancelable: true}))
      }
      return true
    }

    return false
  },

  updateTriggerMenu() {
    if (!this.editor) return
    const {from} = this.editor.state.selection
    const textBefore = this.editor.state.doc.textBetween(Math.max(0, from - 64), from, "\n", "\ufffc")
    const trigger = findActiveTrigger(textBefore)
    if (!trigger) {
      this.closeMenu()
      return
    }
    const groups = filterCatalogForTrigger(this.catalog, trigger.trigger, trigger.query)
    if (groups.length === 0) {
      this.closeMenu()
      return
    }
    const replaceFrom = from - (trigger.toOffset - trigger.fromOffset)
    this.activeTrigger = {...trigger, replaceFrom, replaceTo: from}
    this.activeGroups = groups
    this.selectedIndex = 0
    this.renderMenu()
  },

  insertChip(item) {
    if (!this.editor || !this.activeTrigger) return
    const {replaceFrom, replaceTo} = this.activeTrigger

    if (item.entity === "emoji") {
      this.editor
        .chain()
        .focus()
        .deleteRange({from: replaceFrom, to: replaceTo})
        .insertContent(emojiInsertText(item))
        .run()
      this.closeMenu()
      this.syncHiddenInputs()
      return
    }

    this.editor
      .chain()
      .focus()
      .deleteRange({from: replaceFrom, to: replaceTo})
      .insertContent([
        {
          type: "entityChip",
          attrs: {
            entity: item.entity,
            id: item.id,
            alias: item.alias,
            label: item.label,
          },
        },
        {type: "text", text: " "},
      ])
      .run()
    this.closeMenu()
    this.syncHiddenInputs()
  },

  renderMenu() {
    if (!this.menuEl) {
      this.menuEl = document.createElement("div")
      this.menuEl.setAttribute("role", "listbox")
      this.menuEl.className =
        "absolute bottom-full left-0 z-50 mb-1.5 w-[340px] max-w-full max-h-[280px] overflow-y-auto rounded-panel border border-border-strong bg-white p-1.5 shadow-lg"
      this.el.appendChild(this.menuEl)
    }

    this.menuEl.innerHTML = ""
    let idx = 0
    for (const group of this.activeGroups) {
      const header = document.createElement("div")
      header.className = "px-2 pb-1 pt-1.5 font-mono text-[11px] font-semibold uppercase tracking-wide text-muted"
      header.textContent = group.title
      this.menuEl.appendChild(header)

      for (const item of group.items) {
        const currentIdx = idx
        const btn = document.createElement("button")
        btn.type = "button"
        btn.setAttribute("role", "option")
        btn.setAttribute("aria-selected", String(currentIdx === this.selectedIndex))
        btn.className =
          "flex w-full cursor-pointer items-center justify-between gap-2 rounded-control px-2 py-1.5 text-left text-[13px] " +
          (currentIdx === this.selectedIndex ? "bg-pine-bg text-ink" : "text-ink-2 hover:bg-surface")

        if (item.entity === "emoji") {
          const left = document.createElement("div")
          left.className = "flex min-w-0 flex-1 items-center gap-2.5"
          if (item.kind === "custom" && item.url) {
            const img = document.createElement("img")
            img.src = item.url
            img.alt = item.label
            img.className = "h-5 w-5 shrink-0 object-contain"
            left.appendChild(img)
          } else {
            const glyph = document.createElement("span")
            glyph.className = "w-6 shrink-0 text-center text-[18px] leading-none"
            glyph.textContent = item.emoji || ""
            left.appendChild(glyph)
          }

          const title = document.createElement("div")
          title.className = "truncate font-mono text-[13px] font-semibold text-ink"
          title.textContent = item.label
          left.appendChild(title)

          const tag = document.createElement("span")
          tag.className = "shrink-0 rounded-badge bg-surface-2 px-1.5 py-0.5 font-mono text-[10.5px] text-ink-2"
          tag.textContent = item.sublabel || "Emoji"

          btn.appendChild(left)
          btn.appendChild(tag)
        } else {
          const left = document.createElement("div")
          left.className = "min-w-0 flex-1"
          const title = document.createElement("div")
          title.className = "truncate font-semibold text-ink"
          title.textContent = `${chipDisplayText(item)} · ${item.label}`
          const sub = document.createElement("div")
          sub.className = "truncate font-mono text-[11px] text-muted"
          sub.textContent = item.sublabel || ""
          left.appendChild(title)
          if (item.sublabel) left.appendChild(sub)

          const tag = document.createElement("span")
          tag.className = "shrink-0 rounded-badge bg-surface-2 px-1.5 py-0.5 font-mono text-[10.5px] text-muted"
          tag.textContent = entityBadgeLabel(item.entity)

          btn.appendChild(left)
          btn.appendChild(tag)
        }

        btn.addEventListener("mousedown", e => {
          e.preventDefault()
          this.insertChip(item)
        })
        this.menuEl.appendChild(btn)
        idx += 1
      }
    }
  },

  closeMenu() {
    if (this.menuEl) {
      this.menuEl.remove()
      this.menuEl = null
    }
    this.activeTrigger = null
    this.activeGroups = []
    this.selectedIndex = 0
  },
}
