import {
  EMOJI_CATEGORIES,
  STANDARD_EMOJIS,
  normalizeCustomEmojis,
  searchEmojis,
} from "./emoji_catalog.mjs"
import {emojiInsertText, findActiveTrigger} from "./chat_composer_core.mjs"

function clampDesktopPopover(el) {
  if (!el || window.innerWidth < 640) return
  el.classList.remove("sm:bottom-full", "sm:mb-1.5", "sm:right-0")
  el.classList.add("sm:top-full", "sm:mt-1.5", "sm:left-0")

  const rect = el.getBoundingClientRect()
  if (rect.bottom > window.innerHeight - 12 && rect.top > rect.height + 24) {
    el.classList.remove("sm:top-full", "sm:mt-1.5")
    el.classList.add("sm:bottom-full", "sm:mb-1.5")
  }
  if (rect.right > window.innerWidth - 12) {
    el.classList.remove("sm:left-0")
    el.classList.add("sm:right-0")
  }
}

export const EmojiPicker = {
  mounted() {
    this.activeCategory = "Quick"
    this.searchInput = this.el.querySelector("[data-emoji-search]")
    this.sectionLabel = this.el.querySelector("[data-emoji-section-label]")
    this.emptyNotice = this.el.querySelector("[data-emoji-empty]")
    this.previewGlyph = this.el.querySelector("[data-emoji-preview-glyph]")
    this.previewName = this.el.querySelector("[data-emoji-preview-name]")

    this.applyFilter = () => {
      const q = (this.searchInput?.value || "").trim().replace(/^:/, "").toLowerCase()
      const items = this.el.querySelectorAll("[data-emoji-item]")
      let visibleCount = 0

      for (const item of items) {
        let show = false
        if (q) {
          const hay = item.dataset.search || ""
          show = hay.includes(q)
        } else if (this.activeCategory === "Quick") {
          show = item.dataset.quick === "true" || item.dataset.category === "Custom"
        } else {
          show = item.dataset.category === this.activeCategory
        }

        if (show) {
          item.classList.remove("hidden")
          visibleCount += 1
        } else {
          item.classList.add("hidden")
        }
      }

      if (this.sectionLabel) {
        this.sectionLabel.textContent = q
          ? `Results for "${q}" (${visibleCount})`
          : this.activeCategory
      }

      if (this.emptyNotice) {
        if (visibleCount === 0) this.emptyNotice.classList.remove("hidden")
        else this.emptyNotice.classList.add("hidden")
      }

      const tabs = this.el.querySelectorAll("[data-emoji-tab]")
      for (const tab of tabs) {
        const selected = !q && tab.dataset.emojiTab === this.activeCategory
        tab.setAttribute("aria-selected", selected ? "true" : "false")
        tab.classList.toggle("bg-pine-bg", selected)
        tab.classList.toggle("text-pine-fg", selected)
        tab.classList.toggle("text-muted", !selected)
      }
    }

    this.updatePreview = btn => {
      if (!btn || !this.previewGlyph || !this.previewName) return
      const sc = btn.dataset.shortcode || ""
      this.previewName.textContent = sc ? `:${sc}:` : "Pick an emoji"
      this.previewGlyph.innerHTML = ""
      if (btn.dataset.previewUrl) {
        const img = document.createElement("img")
        img.src = btn.dataset.previewUrl
        img.alt = `:${sc}:`
        img.className = "h-4 w-4 object-contain"
        this.previewGlyph.appendChild(img)
      } else {
        this.previewGlyph.textContent = btn.dataset.previewGlyph || "😀"
      }
    }

    this.onInput = () => this.applyFilter()
    this.onClick = event => {
      const tab = event.target?.closest?.("[data-emoji-tab]")
      if (tab && this.el.contains(tab)) {
        event.preventDefault()
        this.activeCategory = tab.dataset.emojiTab || "Quick"
        if (this.searchInput) this.searchInput.value = ""
        this.applyFilter()
        return
      }
    }

    this.onHover = event => {
      const btn = event.target?.closest?.("[data-emoji-item]")
      if (btn && this.el.contains(btn)) {
        this.updatePreview(btn)
      }
    }

    this.onDocMouseDown = event => {
      if (this.el.contains(event.target)) return
      const trigger = event.target?.closest?.("[phx-click='toggle_reaction_picker']")
      if (trigger) return
      this.pushEvent("close_reaction_picker", {})
    }

    this.onKeydown = event => {
      if (event.key === "Escape") {
        event.preventDefault()
        event.stopPropagation()
        this.pushEvent("close_reaction_picker", {})
      }
    }

    this.searchInput?.addEventListener("input", this.onInput)
    this.el.addEventListener("click", this.onClick)
    this.el.addEventListener("mouseover", this.onHover)
    this.el.addEventListener("focusin", this.onHover)
    document.addEventListener("mousedown", this.onDocMouseDown)
    window.addEventListener("keydown", this.onKeydown)

    this.applyFilter()
    requestAnimationFrame(() => {
      clampDesktopPopover(this.el)
      this.searchInput?.focus()
    })
  },

  updated() {
    this.applyFilter()
    clampDesktopPopover(this.el)
  },

  destroyed() {
    this.searchInput?.removeEventListener("input", this.onInput)
    this.el.removeEventListener("click", this.onClick)
    this.el.removeEventListener("mouseover", this.onHover)
    this.el.removeEventListener("focusin", this.onHover)
    document.removeEventListener("mousedown", this.onDocMouseDown)
    window.removeEventListener("keydown", this.onKeydown)
  },
}

/**
 * Builds an insert-mode searchable Emoji Picker popover for the composer toolbar.
 * Uses only Tailwind utility classes (zero inline style=) and clamps safely on mobile.
 */
export function buildComposerEmojiPicker({customEmojis = [], onSelect, onAddCustom, onClose}) {
  let activeCategory = "Quick"
  let currentCustom = normalizeCustomEmojis(customEmojis)

  const root = document.createElement("div")
  root.id = "composer-emoji-picker"
  root.setAttribute("role", "dialog")
  root.setAttribute("aria-label", "Insert emoji")
  root.className =
    "fixed inset-x-3 bottom-3 z-50 mx-auto flex w-[calc(100vw-24px)] max-w-[336px] flex-col rounded-panel border border-border-strong bg-white shadow-[0_12px_32px_rgba(19,32,48,0.16)] sm:absolute sm:inset-auto sm:bottom-full sm:left-0 sm:mb-2 sm:w-[336px]"

  // Search bar
  const searchWrap = document.createElement("div")
  searchWrap.className = "border-b border-border px-2.5 py-2"
  const searchInner = document.createElement("div")
  searchInner.className =
    "flex items-center gap-1.5 rounded-control border border-input-border bg-canvas/55 px-2.5 py-1.5 focus-within:border-pine focus-within:bg-white"
  const searchInput = document.createElement("input")
  searchInput.type = "search"
  searchInput.placeholder = "Search emoji…"
  searchInput.setAttribute("aria-label", "Search emoji")
  searchInput.autocomplete = "off"
  searchInput.className =
    "w-full border-0 bg-transparent text-[13px] text-ink placeholder:text-muted outline-none"
  searchInner.appendChild(searchInput)
  searchWrap.appendChild(searchInner)
  root.appendChild(searchWrap)

  // Category tabs
  const tabBar = document.createElement("div")
  tabBar.setAttribute("role", "tablist")
  tabBar.setAttribute("aria-label", "Emoji categories")
  tabBar.className = "flex items-center justify-between gap-0.5 border-b border-border px-2 py-1"
  const tabButtons = []
  for (const cat of EMOJI_CATEGORIES) {
    const btn = document.createElement("button")
    btn.type = "button"
    btn.setAttribute("role", "tab")
    btn.dataset.emojiTab = cat.id
    btn.title = cat.label
    btn.setAttribute("aria-label", cat.label)
    btn.textContent = cat.icon
    btn.className =
      "flex h-7 flex-1 cursor-pointer items-center justify-center rounded-control text-[14px] transition-colors"
    btn.addEventListener("click", e => {
      e.preventDefault()
      activeCategory = cat.id
      searchInput.value = ""
      renderGrid()
    })
    tabButtons.push(btn)
    tabBar.appendChild(btn)
  }
  root.appendChild(tabBar)

  // Scrollable grid
  const scrollWrap = document.createElement("div")
  scrollWrap.className = "max-h-[224px] overflow-y-auto px-2 py-2"
  const sectionLabel = document.createElement("div")
  sectionLabel.className =
    "mb-1.5 px-1 font-mono text-[10.5px] font-semibold uppercase tracking-wide text-ink-2"
  const grid = document.createElement("div")
  grid.className = "grid grid-cols-8 gap-0.5"
  const emptyNotice = document.createElement("p")
  emptyNotice.className = "hidden py-6 text-center text-[12.5px] text-muted"
  emptyNotice.textContent = "No matching emojis"
  scrollWrap.appendChild(sectionLabel)
  scrollWrap.appendChild(grid)
  scrollWrap.appendChild(emptyNotice)
  root.appendChild(scrollWrap)

  // Footer
  const footer = document.createElement("div")
  footer.className =
    "flex items-center justify-between gap-2 border-t border-border bg-canvas/55 px-2.5 py-2"
  const preview = document.createElement("div")
  preview.className = "flex min-w-0 items-center gap-1.5 text-[12px] text-ink-2"
  const previewGlyph = document.createElement("span")
  previewGlyph.className = "text-[15px] leading-none"
  previewGlyph.textContent = ""
  const previewName = document.createElement("span")
  previewName.className = "truncate font-mono text-[11.5px]"
  previewName.textContent = "Choose an emoji"
  preview.appendChild(previewGlyph)
  preview.appendChild(previewName)

  const addBtn = document.createElement("button")
  addBtn.type = "button"
  addBtn.className =
    "inline-flex h-7 shrink-0 cursor-pointer items-center gap-1 rounded-control border border-border-strong bg-white px-2 text-[11.5px] font-semibold text-ink hover:bg-canvas"
  addBtn.textContent = "+ Add emoji"
  addBtn.addEventListener("click", e => {
    e.preventDefault()
    onAddCustom?.()
  })

  footer.appendChild(preview)
  footer.appendChild(addBtn)
  root.appendChild(footer)

  function setPreview(item) {
    previewName.textContent = `:${item.shortcode}:`
    previewGlyph.innerHTML = ""
    if (item.kind === "custom") {
      const img = document.createElement("img")
      img.src = item.url
      img.alt = `:${item.shortcode}:`
      img.className = "h-4 w-4 object-contain"
      previewGlyph.appendChild(img)
    } else {
      previewGlyph.textContent = item.emoji
    }
  }

  function renderGrid() {
    const q = searchInput.value.trim().replace(/^:/, "").toLowerCase()
    let items
    if (q) {
      items = searchEmojis(q, currentCustom, 80)
      sectionLabel.textContent = `Results for "${q}" (${items.length})`
    } else if (activeCategory === "Quick") {
      items = [...currentCustom, ...STANDARD_EMOJIS.filter(i => i.quick)]
      sectionLabel.textContent = "Quick"
    } else if (activeCategory === "Custom") {
      items = currentCustom
      sectionLabel.textContent = "Custom"
    } else {
      items = STANDARD_EMOJIS.filter(i => i.category === activeCategory)
      sectionLabel.textContent = activeCategory
    }

    for (const tab of tabButtons) {
      const selected = !q && tab.dataset.emojiTab === activeCategory
      tab.setAttribute("aria-selected", selected ? "true" : "false")
      tab.classList.toggle("bg-pine-bg", selected)
      tab.classList.toggle("text-pine-fg", selected)
      tab.classList.toggle("text-muted", !selected)
    }

    grid.innerHTML = ""
    if (items.length === 0) {
      emptyNotice.classList.remove("hidden")
    } else {
      emptyNotice.classList.add("hidden")
      for (const item of items) {
        const btn = document.createElement("button")
        btn.type = "button"
        btn.title = `:${item.shortcode}:`
        btn.setAttribute(
          "aria-label",
          item.kind === "custom" ? `Insert :${item.shortcode}:` : `Insert ${item.emoji}`
        )
        btn.className =
          "flex h-9 w-9 cursor-pointer items-center justify-center rounded-control text-[18px] leading-none hover:bg-pine-bg focus-visible:outline-2 focus-visible:outline-pine"
        if (item.kind === "custom") {
          const img = document.createElement("img")
          img.src = item.url
          img.alt = `:${item.shortcode}:`
          img.className = "h-5 w-5 object-contain"
          btn.appendChild(img)
        } else {
          btn.textContent = item.emoji
        }
        btn.addEventListener("mouseenter", () => setPreview(item))
        btn.addEventListener("focus", () => setPreview(item))
        btn.addEventListener("click", () => onSelect?.(item))
        grid.appendChild(btn)
      }
    }
  }

  searchInput.addEventListener("input", renderGrid)
  searchInput.addEventListener("keydown", e => {
    // This search field lives inside the message form.
    if (e.key === "Enter") e.preventDefault()
    if (e.key === "Escape") {
      e.preventDefault()
      onClose?.()
    }
  })

  renderGrid()

  return {
    el: root,
    focusSearch() {
      searchInput.focus()
    },
    updateCustomEmojis(nextCustom) {
      currentCustom = normalizeCustomEmojis(nextCustom)
      renderGrid()
    },
  }
}

/**
 * Attaches `:` colon emoji autocomplete to any plain `<textarea>` or `<input>` composer
 * (used by RunComposer and Message Thread reply composer).
 */
export function attachTextareaEmojiAutocomplete({containerEl, getInput, getCustomEmojis}) {
  let menuEl = null
  let activeTrigger = null
  let activeItems = []
  let selectedIndex = 0

  function closeMenu() {
    if (menuEl) {
      menuEl.remove()
      menuEl = null
    }
    activeTrigger = null
    activeItems = []
    selectedIndex = 0
  }

  function insertItem(item) {
    const field = getInput()
    if (!field || !activeTrigger) return
    const val = field.value || ""
    const replacement = emojiInsertText(item)
    const nextVal = val.slice(0, activeTrigger.fromOffset) + replacement + val.slice(activeTrigger.toOffset)
    const nextPos = activeTrigger.fromOffset + replacement.length
    field.value = nextVal
    field.focus()
    if (typeof field.setSelectionRange === "function") {
      field.setSelectionRange(nextPos, nextPos)
    }
    field.dispatchEvent(new Event("input", {bubbles: true}))
    closeMenu()
  }

  function renderMenu() {
    if (!menuEl) {
      menuEl = document.createElement("div")
      menuEl.setAttribute("role", "listbox")
      menuEl.setAttribute("aria-label", "Emoji suggestions")
      menuEl.className =
        "absolute bottom-full left-2 z-50 mb-1.5 w-[280px] max-w-[calc(100vw-24px)] max-h-[240px] overflow-y-auto rounded-panel border border-border-strong bg-white p-1.5 shadow-lg"
      containerEl.appendChild(menuEl)
    }
    menuEl.innerHTML = ""

    const header = document.createElement("div")
    header.className =
      "px-2 pb-1 pt-1 font-mono text-[11px] font-semibold uppercase tracking-wide text-muted"
    header.textContent = "Emojis"
    menuEl.appendChild(header)

    activeItems.forEach((item, idx) => {
      const btn = document.createElement("button")
      btn.type = "button"
      btn.setAttribute("role", "option")
      btn.setAttribute("aria-selected", String(idx === selectedIndex))
      btn.className =
        "flex w-full cursor-pointer items-center justify-between gap-2 rounded-control px-2 py-1.5 text-left text-[13px] " +
        (idx === selectedIndex ? "bg-pine-bg text-ink" : "text-ink-2 hover:bg-surface")

      const left = document.createElement("div")
      left.className = "flex min-w-0 flex-1 items-center gap-2"
      if (item.kind === "custom") {
        const img = document.createElement("img")
        img.src = item.url
        img.alt = `:${item.shortcode}:`
        img.className = "h-4 w-4 shrink-0 object-contain"
        left.appendChild(img)
      } else {
        const glyph = document.createElement("span")
        glyph.className = "w-5 shrink-0 text-center text-[16px] leading-none"
        glyph.textContent = item.emoji
        left.appendChild(glyph)
      }

      const name = document.createElement("span")
      name.className = "truncate font-mono text-[12.5px] font-semibold text-ink"
      name.textContent = `:${item.shortcode}:`
      left.appendChild(name)

      const tag = document.createElement("span")
      tag.className =
        "shrink-0 rounded-badge bg-surface-2 px-1.5 py-0.5 font-mono text-[10px] text-muted"
      tag.textContent = item.category

      btn.appendChild(left)
      btn.appendChild(tag)
      btn.addEventListener("mousedown", e => {
        e.preventDefault()
        insertItem(item)
      })
      menuEl.appendChild(btn)
    })
  }

  function update() {
    const field = getInput()
    if (!field || document.activeElement !== field) {
      closeMenu()
      return
    }
    const pos = typeof field.selectionStart === "number" ? field.selectionStart : (field.value || "").length
    const before = (field.value || "").slice(0, pos)
    const trigger = findActiveTrigger(before)
    if (!trigger || trigger.trigger !== ":") {
      closeMenu()
      return
    }
    const matches = searchEmojis(trigger.query, getCustomEmojis(), 8)
    if (matches.length === 0) {
      closeMenu()
      return
    }
    activeTrigger = trigger
    activeItems = matches
    selectedIndex = 0
    renderMenu()
  }

  function handleKeydown(event) {
    if (!menuEl || activeItems.length === 0) return false
    if (event.key === "ArrowDown") {
      event.preventDefault()
      selectedIndex = (selectedIndex + 1) % activeItems.length
      renderMenu()
      return true
    }
    if (event.key === "ArrowUp") {
      event.preventDefault()
      selectedIndex = (selectedIndex - 1 + activeItems.length) % activeItems.length
      renderMenu()
      return true
    }
    if (event.key === "Enter" || event.key === "Tab") {
      event.preventDefault()
      const picked = activeItems[selectedIndex]
      if (picked) insertItem(picked)
      return true
    }
    if (event.key === "Escape") {
      event.preventDefault()
      closeMenu()
      return true
    }
    return false
  }

  const onInput = () => update()
  const onClick = () => update()
  const onBlur = () => {
    setTimeout(() => {
      const field = getInput()
      if (!field || document.activeElement !== field) closeMenu()
    }, 120)
  }

  containerEl.addEventListener("input", onInput)
  containerEl.addEventListener("click", onClick)
  containerEl.addEventListener("focusout", onBlur)

  return {
    handleKeydown,
    closeMenu,
    destroy() {
      closeMenu()
      containerEl.removeEventListener("input", onInput)
      containerEl.removeEventListener("click", onClick)
      containerEl.removeEventListener("focusout", onBlur)
    },
  }
}

export const EmojiAutocomplete = {
  mounted() {
    this.customEmojis = this.parseCustomEmojis()
    this.ac = attachTextareaEmojiAutocomplete({
      containerEl: this.el,
      getInput: () => document.getElementById(this.el.dataset.inputId),
      getCustomEmojis: () => this.customEmojis,
    })
    this.onKeydown = event => {
      this.ac.handleKeydown(event)
    }
    this.el.addEventListener("keydown", this.onKeydown, true)
    this.handleEvent("custom_emojis:updated", ({custom_emojis}) => {
      this.customEmojis = custom_emojis || []
    })
  },
  updated() {
    this.customEmojis = this.parseCustomEmojis()
  },
  destroyed() {
    this.el.removeEventListener("keydown", this.onKeydown, true)
    this.ac?.destroy()
  },
  parseCustomEmojis() {
    try {
      return JSON.parse(this.el.dataset.customEmojis || "[]")
    } catch (_e) {
      return []
    }
  },
}
