// Run Thread terminal stream interactions.
// Mount-local only: filters, disclosure, follow/scroll, copy and decision draft
// preservation never dispatch run commands or persist state.

const EXCLUDE_COPY =
  "button, input, textarea, select, option, .sr-only, [data-rs-sr], [data-rs-hint], [data-rs-copy-row]";
const ROW_LIKE =
  "[data-rs-row], [data-rs-tree-summary], [data-rs-tree-title], [data-rs-tree-child], [data-rs-file-row], [data-rs-finding], [data-rs-empty], [data-rs-decision-option], tr";

function isEditableTarget(target) {
  if (!target) return false
  const tag = (target.tagName || "").toUpperCase()
  if (tag === "TEXTAREA" || tag === "SELECT") return true
  if (tag === "INPUT") {
    const type = (target.type || "text").toLowerCase()
    return !["radio", "checkbox", "button", "submit", "reset", "range", "color", "file", "hidden"].includes(type)
  }
  return target.isContentEditable === true
}

function hasHiddenAncestor(el, stop) {
  let node = el
  while (node && node !== stop) {
    if (node.hidden) return true
    node = node.parentElement
  }
  return false
}

function collectText(node, opts = {}) {
  if (!node) return ""
  if (node.nodeType === Node.TEXT_NODE) {
    const raw = node.nodeValue || ""
    if (opts.preserve) return raw
    if (raw.trim() === "") return node.parentElement?.closest("[data-rs-markdown]") ? " " : ""
    const text = raw.replace(/\s+/g, " ")
    return node.previousSibling?.nodeName === "BR" ? text.trimStart() : text
  }
  if (node.nodeType !== Node.ELEMENT_NODE) return ""

  const el = node
  if (el.tagName === "BR") return "\n"
  if (opts.skipSelector && el.matches(opts.skipSelector)) return ""

  if (el.matches("[data-rs-tree]")) {
    const summary = el.querySelector(":scope > summary")
    const children = el.querySelector(":scope > [data-rs-tree-children]")
    let text = summary ? collectText(summary, opts).replace(/[ \t]+/g, " ").replace(/\s*\n\s*/g, " ").trim() : ""
    if ((el.open || opts.includeClosedChildren) && children) {
      const childRows = Array.from(children.querySelectorAll(":scope > [data-rs-tree-child]"))
      const childText = childRows
        .map(row => collectText(row, opts).replace(/[ \t]+/g, " ").replace(/\s*\n\s*/g, " ").trim())
        .filter(Boolean)
        .join("\n")
      if (childText) text += "\n" + childText
    }
    return text
  }

  const preserve =
    opts.preserve ||
    el.matches("[data-rs-literal], [data-rs-diagnostic], [data-rs-markdown] pre, [data-rs-markdown] code")

  if (preserve) {
    const isCode = el.matches("[data-rs-markdown] pre, [data-rs-markdown] code, pre, code")
    const dropFormattingWhitespace =
      !isCode &&
      (opts.dropFormattingWhitespace || el.matches("[data-rs-literal], [data-rs-diagnostic]"))
    let raw = ""

    for (const child of el.childNodes) {
      if (
        dropFormattingWhitespace &&
        child.nodeType === Node.TEXT_NODE &&
        (child.nodeValue || "").trim() === ""
      ) {
        continue
      }

      raw += collectText(child, {
        ...opts,
        preserve: true,
        dropFormattingWhitespace: isCode ? false : dropFormattingWhitespace
      })
    }

    return isCode ? raw : raw.trim()
  }

  const rowLike = el.matches(ROW_LIKE) || el.parentElement?.matches("[data-rs-decision-option]")
  let out = ""

  for (const child of el.childNodes) {
    const piece = collectText(child, {...opts, preserve: false})
    if (!piece) continue

    const childEl = child.nodeType === Node.ELEMENT_NODE ? child : null
    const blockChild =
      childEl &&
      !rowLike &&
      childEl.matches(
        "p, div, li, pre, blockquote, h4, h5, h6, ul, ol, table, thead, tbody, tr, hr, form, fieldset, [data-rs-decision-option], [data-rs-copy-source], [data-rs-result-bar], [data-rs-result-reason], [data-rs-findings], [data-rs-files]"
      )

    if (out !== "") {
      if (rowLike) {
        const endsSpace = /\s$/.test(out)
        const startsSpace = /^\s/.test(piece)
        if (!endsSpace && !startsSpace) out += " "
      } else if (blockChild) {
        if (!/\n$/.test(out)) out = out.replace(/[ \t]+$/, "") + "\n"
      }
    }

    out += piece
  }

  if (!rowLike && el.matches("div, p, li, h4, h5, h6, summary, blockquote, pre")) {
    if (out !== "" && !/\s$/.test(out)) out += " "
  }
  return out
}

function normalizeEntryText(text) {
  return (text || "")
    .replace(/\r\n/g, "\n")
    .split("\n")
    .map(line => line.replace(/[ \t]+$/, ""))
    .join("\n")
    .replace(/\n{3,}/g, "\n\n")
    .trim()
}

function searchTextForEntry(entry) {
  // Exclude controls, field values, disclosure hints and hidden metadata.
  let text = collectText(entry, {
    skipSelector: EXCLUDE_COPY,
    preserve: false,
    includeClosedChildren: true
  })
  text = text.replace(/\s+/g, " ").trim()
  return text
}

function copyTextForEntry(entry) {
  const text = collectText(entry, {skipSelector: EXCLUDE_COPY, preserve: false})
  return normalizeEntryText(text)
}

function treeElements(root) {
  return Array.from(root.querySelectorAll("[data-rs-tree]"))
}

export const RunStream = {
  mounted() {
    this.runId = this.el.getAttribute("data-run-id")
    this.log = this.el.querySelector("[data-rs-log]")
    this.list = this.el.querySelector("[data-rs-list]")
    this.searchInput = this.el.querySelector("[data-rs-search]")
    this.bulkBtn = this.el.querySelector("[data-rs-bulk]")
    this.bulkLabel = this.el.querySelector("[data-rs-bulk-label]")
    this.thinkingBtn = this.el.querySelector("[data-rs-thinking]")
    this.followBtn = this.el.querySelector("[data-rs-follow]")
    this.jumpDock = this.el.querySelector("[data-rs-jump-dock]")
    this.jumpBtn = this.el.querySelector("[data-rs-jump]")
    this.noMatch = this.el.querySelector("[data-rs-no-match]")
    this.clearFilterBtn = this.el.querySelector("[data-rs-clear-filter]")
    this.copyLogBtn = this.el.querySelector("[data-rs-copy-log]")
    this.announcer = this.el.querySelector("[data-rs-announcer]")

    this.scope = "all"
    this.query = ""
    this.following = true
    this.lastScrollTop = this.log ? this.log.scrollTop : 0
    this.expectedScrollTop = null
    this.treeOpen = new Map()
    this.bulkExpanded = false
    this.showThinking = !this.thinkingBtn || this.thinkingBtn.getAttribute("aria-pressed") !== "false"
    this.decisionDraft = null
    this.lastDecisionKey = null
    this.copyTimers = new Map()
    this.originalLabels = new WeakMap()
    this.preAnchor = null
    this.preScrollTop = 0
    this.preFocus = null
    this.suppressSameId = null
    this.isDestroyed = false
    this.listeners = []

    this.onScopeClick = e => {
      const btn = e.target.closest ? e.target.closest("[data-rs-scope-btn]") : null
      if (!btn || !this.el.contains(btn)) return
      this.setScope(btn.getAttribute("data-rs-scope-btn") || "all")
    }
    this.onSearchInput = e => {
      if (e.target === this.searchInput) this.setQuery(e.target.value)
    }
    this.onBulkClick = e => {
      if (e.target.closest && e.target.closest("[data-rs-bulk]") === this.bulkBtn) this.toggleBulk()
    }
    this.onThinkingClick = e => {
      if (e.target.closest && e.target.closest("[data-rs-thinking]") === this.thinkingBtn) {
        this.toggleThinking()
      }
    }
    this.onFollowClick = e => {
      if (e.target.closest && e.target.closest("[data-rs-follow]") === this.followBtn) {
        this.toggleFollow()
      }
    }
    this.onJumpClick = e => {
      if (e.target.closest && e.target.closest("[data-rs-jump]") === this.jumpBtn) {
        this.resumeFollow()
      }
    }
    this.onCopyLogClick = e => {
      if (e.target.closest && e.target.closest("[data-rs-copy-log]") === this.copyLogBtn) {
        this.copyLog()
      }
    }
    this.onClearFilterClick = e => {
      const btn = e.target.closest ? e.target.closest("[data-rs-clear-filter]") : null
      if (btn && this.el.contains(btn)) this.clearFilter()
    }
    this.onRowCopyClick = e => {
      const btn = e.target.closest ? e.target.closest("[data-rs-copy-row]") : null
      if (!btn || !this.el.contains(btn)) return
      const entry = btn.closest("[data-rs-entry]")
      this.copyRow(entry, btn)
    }
    this.onTreeToggle = e => {
      const target = e.target
      if (!target || !target.matches || !target.matches("[data-rs-tree]")) return
      if (!this.el.contains(target)) return
      const key = target.getAttribute("data-tree-key")
      if (key !== null) this.treeOpen.set(key, target.open)
      this.updateBulkUi()
    }
    this.onKeydown = e => this.handleKeydown(e)
    this.onScroll = () => this.handleScroll()
    this.onDecisionInput = e => this.captureDecisionDraftFromEvent(e)
    this.onSubmitCapture = e => {
      const form = e.target && e.target.closest ? e.target.closest("[data-rs-decision-form]") : null
      if (!form) return
      const key = this.decisionKeyFor(form)
      if (this.submittingDecisionKey === key) {
        e.preventDefault()
        e.stopImmediatePropagation()
        return
      }
      this.submittingDecisionKey = key
    }
    this.onPhxUpdate = () => {
      this.submittingDecisionKey = null
    }

    this.addListener(this.el, "click", this.onScopeClick)
    this.addListener(this.el, "click", this.onBulkClick)
    this.addListener(this.el, "click", this.onThinkingClick)
    this.addListener(this.el, "click", this.onFollowClick)
    this.addListener(this.el, "click", this.onJumpClick)
    this.addListener(this.el, "click", this.onCopyLogClick)
    this.addListener(this.el, "click", this.onClearFilterClick)
    this.addListener(this.el, "click", this.onRowCopyClick)
    if (this.searchInput) this.addListener(this.searchInput, "input", this.onSearchInput)
    this.addListener(this.el, "toggle", this.onTreeToggle, true)
    this.addListener(this.el, "keydown", this.onKeydown)
    if (this.log) this.addListener(this.log, "scroll", this.onScroll, {passive: true})
    this.addListener(this.el, "input", this.onDecisionInput)
    this.addListener(this.el, "change", this.onDecisionInput)
    this.addListener(this.el, "submit", this.onSubmitCapture, true)
    this.addListener(window, "phx:update", this.onPhxUpdate)

    this.handleEvent("scroll_to_message", payload => this.onScrollToMessageEvent(payload))
    this.handleEvent("run_stream_reconnected", () => this.reconnected())

    this.syncTrees()
    this.restoreDecisionDraft()
    this.updateLocalTimes()
    this.applyFilter({preserveScroll: false})
    this.updateScrollUi()

    // Entry hash is consumed once on mount only. A lingering fragment is never
    // re-consumed on later patches.
    const hashTarget = this.hashTarget()
    if (hashTarget) {
      this.navigateToTarget(hashTarget, true)
    } else {
      this.initialScroll()
    }
  },

  beforeUpdate() {
    this.captureFocus()
    this.captureDecisionDraftFromDom()
    if (this.log) {
      this.preAnchor = this.captureAnchor()
      this.preScrollTop = this.log.scrollTop
    }
  },

  updated() {
    if (this.isDestroyed) return
    if (this.el.getAttribute("data-run-id") !== this.runId) {
      this.resetForRunSwitch()
      return
    }

    this.submittingDecisionKey = null
    this.refreshElementRefs()
    if (this.searchInput && this.searchInput.value !== this.query) {
      this.searchInput.value = this.query
    }
    this.syncTrees()
    this.restoreDecisionDraft()
    this.updateLocalTimes()
    this.applyFilter({preserveScroll: false})
    this.restoreFocus()
    this.afterRenderScroll()
  },

  reconnected() {
    if (this.isDestroyed) return
    this.updateLocalTimes()
    this.applyFilter({preserveScroll: false})
    this.updateScrollUi()
  },

  destroyed() {
    this.isDestroyed = true
    for (const timer of this.copyTimers.values()) clearTimeout(timer)
    this.copyTimers.clear()
    for (const {target, type, handler, options} of this.listeners) {
      try {
        target.removeEventListener(type, handler, options)
      } catch (_error) {}
    }
    this.listeners = []
    this.treeOpen = new Map()
    this.decisionDraft = null
    this.preAnchor = null
    this.preFocus = null
    this.suppressSameId = null
  },

  addListener(target, type, handler, options) {
    if (!target) return
    target.addEventListener(type, handler, options)
    this.listeners.push({target, type, handler, options})
  },

  refreshElementRefs() {
    this.log = this.el.querySelector("[data-rs-log]")
    this.list = this.el.querySelector("[data-rs-list]")
    this.searchInput = this.el.querySelector("[data-rs-search]")
    this.bulkBtn = this.el.querySelector("[data-rs-bulk]")
    this.bulkLabel = this.el.querySelector("[data-rs-bulk-label]")
    this.thinkingBtn = this.el.querySelector("[data-rs-thinking]")
    this.followBtn = this.el.querySelector("[data-rs-follow]")
    this.jumpDock = this.el.querySelector("[data-rs-jump-dock]")
    this.jumpBtn = this.el.querySelector("[data-rs-jump]")
    this.noMatch = this.el.querySelector("[data-rs-no-match]")
    this.clearFilterBtn = this.el.querySelector("[data-rs-clear-filter]")
    this.copyLogBtn = this.el.querySelector("[data-rs-copy-log]")
    this.announcer = this.el.querySelector("[data-rs-announcer]")
  },

  resetForRunSwitch() {
    // Remount-like reset: drop every local interaction and reinitialize against
    // the new run's DOM.
    for (const timer of this.copyTimers.values()) clearTimeout(timer)
    this.copyTimers.clear()
    this.originalLabels = new WeakMap()
    this.submittingDecisionKey = null
    if (this.announcer) this.announcer.textContent = ""
    this.runId = this.el.getAttribute("data-run-id")
    this.scope = "all"
    this.query = ""
    this.following = true
    this.treeOpen = new Map()
    this.bulkExpanded = false
    this.decisionDraft = null
    this.lastDecisionKey = null
    this.preAnchor = null
    this.preFocus = null
    this.suppressSameId = null
    this.expectedScrollTop = null
    this.refreshElementRefs()
    this.showThinking = !this.thinkingBtn || this.thinkingBtn.getAttribute("aria-pressed") !== "false"
    if (this.searchInput) this.searchInput.value = ""
    this.lastScrollTop = this.log ? this.log.scrollTop : 0
    this.syncTrees()
    this.restoreDecisionDraft()
    this.updateLocalTimes()
    this.applyFilter({preserveScroll: false})
    this.updateScrollUi()
    const hashTarget = this.hashTarget()
    if (hashTarget) {
      this.navigateToTarget(hashTarget, true)
    } else {
      this.initialScroll()
    }
  },

  // --- Filters and visibility ---

  setScope(scope) {
    this.scope = scope
    this.withPreservedScroll(() => {
      this.applyFilter({preserveScroll: false})
    })
  },

  setQuery(value) {
    this.query = value || ""
    this.withPreservedScroll(() => {
      this.applyFilter({preserveScroll: false})
    })
  },

  clearFilter() {
    this.scope = "all"
    this.query = ""
    if (this.searchInput) this.searchInput.value = ""
    this.withPreservedScroll(() => {
      this.applyFilter({preserveScroll: false})
    })
  },

  withPreservedScroll(fn) {
    if (!this.log) {
      fn()
      return
    }
    if (this.following) {
      fn()
      this.scrollToTail()
    } else {
      const anchor = this.captureAnchor()
      const previous = this.log.scrollTop
      fn()
      if (!this.restoreAnchor(anchor)) this.setScrollTop(previous)
      this.updateScrollUi()
    }
  },

  applyFilter() {
    if (!this.el) return
    const query = (this.query || "").trim().toLowerCase()
    const activeFilter = this.scope !== "all" || query !== ""
    const entries = Array.from(this.el.querySelectorAll("[data-rs-entry]"))

    for (const entry of entries) {
      const scopes = (entry.getAttribute("data-rs-scope") || "").split(/\s+/).filter(Boolean)
      const isThinking = entry.hasAttribute("data-rs-thinking-entry")
      const thinkingMatch = !isThinking || this.showThinking
      const scopeMatch = this.scope === "all" || scopes.includes(this.scope)
      const searchMatch = query === "" || searchTextForEntry(entry).toLowerCase().includes(query)
      const exempt = entry.getAttribute("data-rs-exempt") === "true"
      const visible = (thinkingMatch && scopeMatch && searchMatch) || exempt
      entry.hidden = !visible
    }

    for (const message of Array.from(this.el.querySelectorAll("[data-rs-message]"))) {
      const visibleEntry = Array.from(message.querySelectorAll("[data-rs-entry]")).some(e => !e.hidden)
      message.hidden = !visibleEntry
    }

    const messages = Array.from(this.el.querySelectorAll("[data-rs-message]"))
    const hasMessages = messages.length > 0
    const matchingNonExempt = entries.filter(
      e => !e.hidden && e.getAttribute("data-rs-exempt") !== "true"
    ).length

    if (this.noMatch) {
      const showNoMatch = hasMessages && activeFilter && matchingNonExempt === 0
      this.noMatch.hidden = !showNoMatch
    }

    this.updateErrorCount(entries)
    this.updateScopeButtons()
    this.updateThinkingUi()
    this.updateBulkUi()
  },

  toggleThinking() {
    if (!this.thinkingBtn || this.thinkingBtn.disabled) return
    this.showThinking = !this.showThinking
    this.withPreservedScroll(() => {
      this.applyFilter({preserveScroll: false})
    })
  },

  updateThinkingUi() {
    if (!this.thinkingBtn) return
    const thinkingEntries = Array.from(this.el.querySelectorAll("[data-rs-thinking-entry]"))
    const disabled = thinkingEntries.length === 0
    this.thinkingBtn.disabled = disabled
    this.thinkingBtn.setAttribute("aria-disabled", disabled ? "true" : "false")
    this.thinkingBtn.setAttribute("aria-pressed", !disabled && this.showThinking ? "true" : "false")
  },

  updateErrorCount(entries) {
    const countEl = this.el.querySelector("[data-rs-error-count]")
    if (!countEl) return
    const count = entries.filter(entry => {
      const scopes = (entry.getAttribute("data-rs-scope") || "").split(/\s+/)
      return scopes.includes("errors")
    }).length
    countEl.textContent = String(count)
    countEl.hidden = count === 0
  },

  updateScopeButtons() {
    for (const btn of Array.from(this.el.querySelectorAll("[data-rs-scope-btn]"))) {
      const key = btn.getAttribute("data-rs-scope-btn")
      const selected = key === this.scope
      btn.setAttribute("aria-pressed", selected ? "true" : "false")
    }
  },

  // --- Disclosure trees ---

  syncTrees() {
    const trees = treeElements(this.el)
    for (const tree of trees) {
      const key = tree.getAttribute("data-tree-key")
      if (key === null) continue
      if (!this.treeOpen.has(key)) this.treeOpen.set(key, this.bulkExpanded)
      const open = this.treeOpen.get(key) === true
      if (tree.open !== open) tree.open = open
    }
    this.updateBulkUi()
  },

  toggleBulk() {
    const trees = treeElements(this.el)
    if (trees.length === 0) return
    this.bulkExpanded = !trees.every(tree => tree.open)
    for (const tree of trees) {
      const key = tree.getAttribute("data-tree-key")
      if (key !== null) {
        this.treeOpen.set(key, this.bulkExpanded)
        tree.open = this.bulkExpanded
      }
    }
    this.updateBulkUi()
  },

  updateBulkUi() {
    if (!this.bulkBtn) return
    const trees = treeElements(this.el)
    const disabled = trees.length === 0
    this.bulkBtn.disabled = disabled
    this.bulkBtn.setAttribute("aria-disabled", disabled ? "true" : "false")
    const expanded = !disabled && trees.every(tree => tree.open)
    if (this.bulkLabel) this.bulkLabel.textContent = expanded ? "Collapse" : "Tools"
    this.bulkBtn.setAttribute("aria-pressed", expanded ? "true" : "false")
    this.bulkBtn.setAttribute(
      "aria-label",
      expanded ? "Collapse all tool trees" : "Expand all tool trees"
    )
  },

  // --- Decision drafts ---

  activeDecisionForm() {
    return this.el.querySelector("[data-rs-decision-form]")
  },

  decisionKeyFor(form) {
    if (!form) return null
    return form.getAttribute("data-rs-decision-key") || form.id || "decision"
  },

  captureDecisionDraftFromDom() {
    const form = this.activeDecisionForm()
    if (!form) return
    const key = this.decisionKeyFor(form)
    const choice = form.querySelector('input[name="decision[choice]"]:checked')
    const noteInput = form.querySelector('[name="decision[text]"]')
    this.decisionDraft = {
      key,
      choice: choice ? choice.value : null,
      note: noteInput ? noteInput.value : ""
    }
  },

  captureDecisionDraftFromEvent(e) {
    const form = e.target && e.target.closest ? e.target.closest("[data-rs-decision-form]") : null
    if (!form) return
    const key = this.decisionKeyFor(form)
    const choice = form.querySelector('input[name="decision[choice]"]:checked')
    const noteInput = form.querySelector('[name="decision[text]"]')
    this.decisionDraft = {
      key,
      choice: e.target.name === "decision[choice]" ? e.target.value : choice ? choice.value : null,
      note: noteInput ? noteInput.value : ""
    }
  },

  restoreDecisionDraft() {
    const form = this.activeDecisionForm()
    if (!form) return
    const key = this.decisionKeyFor(form)
    if (this.decisionDraft && this.decisionDraft.key === key) {
      if (this.decisionDraft.choice != null) {
        const radio = Array.from(form.querySelectorAll('input[name="decision[choice]"]')).find(
          input => input.value === this.decisionDraft.choice
        )
        if (radio) radio.checked = true
      }
      const noteInput = form.querySelector('[name="decision[text]"]')
      if (noteInput && noteInput.value !== this.decisionDraft.note) {
        noteInput.value = this.decisionDraft.note || ""
      }
    } else {
      // Never carry edits to another request.
      const choice = form.querySelector('input[name="decision[choice]"]:checked')
      const noteInput = form.querySelector('[name="decision[text]"]')
      this.decisionDraft = {
        key,
        choice: choice ? choice.value : null,
        note: noteInput ? noteInput.value : ""
      }
    }
  },

  // --- Local times ---

  updateLocalTimes() {
    const formatter = this.timeFormatter()
    for (const el of Array.from(this.el.querySelectorAll("[data-rs-time]"))) {
      const iso = el.getAttribute("data-iso")
      if (!iso) continue
      const date = new Date(iso)
      if (Number.isNaN(date.getTime())) continue
      try {
        el.textContent = formatter.format(date).toLowerCase()
      } catch (_error) {}
    }
  },

  timeFormatter() {
    if (!this._timeFormatter) {
      try {
        this._timeFormatter = new Intl.DateTimeFormat(undefined, {
          hour: "numeric",
          minute: "2-digit"
        })
      } catch (_error) {
        this._timeFormatter = {
          format: date => {
            const hours = date.getHours()
            const minutes = String(date.getMinutes()).padStart(2, "0")
            return `${hours}:${minutes}`
          }
        }
      }
    }
    return this._timeFormatter
  },

  // --- Follow and scroll ---

  maxScroll() {
    if (!this.log) return 0
    return Math.max(0, this.log.scrollHeight - this.log.clientHeight)
  },

  remaining() {
    if (!this.log) return 0
    return this.log.scrollHeight - this.log.scrollTop - this.log.clientHeight
  },

  setScrollTop(value) {
    if (!this.log) return
    const target = Math.max(0, Math.min(this.maxScroll(), value))
    this.expectedScrollTop = target
    this.log.scrollTop = target
    this.lastScrollTop = this.log.scrollTop
    // If the value did not change no scroll event will fire.
    if (Math.abs(this.log.scrollTop - target) < 0.5) {
      requestAnimationFrame(() => {
        if (this.isDestroyed) return
        if (this.expectedScrollTop !== null) {
          this.lastScrollTop = this.log ? this.log.scrollTop : this.lastScrollTop
          this.expectedScrollTop = null
        }
      })
    }
  },

  scrollToTail() {
    this.setScrollTop(this.maxScroll())
    this.updateScrollUi()
  },

  setFollowing(value) {
    const next = value === true
    this.following = next
    this.updateScrollUi()
  },

  updateScrollUi() {
    if (this.followBtn) {
      this.followBtn.setAttribute("aria-pressed", this.following ? "true" : "false")
    }
    if (this.jumpDock) {
      const showJump = !this.following && this.remaining() > 24
      this.jumpDock.hidden = !showJump
    }
  },

  toggleFollow() {
    if (this.following) {
      this.setFollowing(false)
    } else {
      this.resumeFollow()
    }
  },

  resumeFollow() {
    this.setFollowing(true)
    this.scrollToTail()
  },

  handleScroll() {
    if (!this.log || this.isDestroyed) return
    const top = this.log.scrollTop
    if (this.expectedScrollTop !== null && Math.abs(top - this.expectedScrollTop) < 1) {
      this.expectedScrollTop = null
      this.lastScrollTop = top
      this.updateScrollUi()
      return
    }

    const previous = this.lastScrollTop
    const rem = this.remaining()

    if (rem <= 24) {
      this.following = true
    } else if (top < previous - 2) {
      this.following = false
    }

    this.lastScrollTop = top
    this.updateScrollUi()
  },

  captureAnchor() {
    if (!this.log) return null
    const logRect = this.log.getBoundingClientRect()
    const entries = Array.from(this.el.querySelectorAll("[data-rs-entry]"))
    for (const entry of entries) {
      if (hasHiddenAncestor(entry, this.log)) continue
      const rect = entry.getBoundingClientRect()
      if (rect.bottom <= logRect.top + 1) continue
      const message = entry.closest("[data-rs-message]")
      const messageId = message ? message.id : null
      let index = 0
      if (message) {
        const siblings = Array.from(message.querySelectorAll("[data-rs-entry]"))
        index = siblings.indexOf(entry)
      }
      const treeKey = entry.getAttribute("data-tree-key")
      return {
        messageId,
        index,
        treeKey,
        offset: rect.top - logRect.top
      }
    }
    return null
  },

  restoreAnchor(anchor) {
    if (!this.log || !anchor) return false
    let target = null
    if (anchor.messageId) {
      const message = this.el.querySelector(`#${CSS.escape(anchor.messageId)}`)
      if (message) {
        const entries = Array.from(message.querySelectorAll("[data-rs-entry]"))
        if (anchor.treeKey) {
          target = entries.find(e => e.getAttribute("data-tree-key") === anchor.treeKey) || null
        }
        if (!target) target = entries[anchor.index] || null
      }
    }
    if (!target || hasHiddenAncestor(target, this.log)) return false
    const logRect = this.log.getBoundingClientRect()
    const rect = target.getBoundingClientRect()
    const delta = rect.top - logRect.top
    this.setScrollTop(this.log.scrollTop + (delta - anchor.offset))
    return true
  },

  initialScroll() {
    const form = this.activeDecisionForm()
    const key = this.decisionKeyFor(form)
    if (form) {
      if (this.decisionWouldBeOffscreenAtTail(form)) {
        this.revealDecision(form)
        this.lastDecisionKey = key
        return
      }
      this.lastDecisionKey = key
    } else {
      this.lastDecisionKey = null
    }
    this.scrollToTail()
  },

  afterRenderScroll() {
    if (!this.log) return
    if (this.pendingNavigation) {
      const pending = this.pendingNavigation
      this.pendingNavigation = null
      if (this.navigateToTarget(pending.target, pending.fromHash)) return
    }

    const form = this.activeDecisionForm()
    const key = this.decisionKeyFor(form)
    const decisionChanged = key !== null && key !== this.lastDecisionKey

    if (!form) {
      this.lastDecisionKey = null
    }

    if (this.following) {
      if (form && decisionChanged && this.decisionWouldBeOffscreenAtTail(form)) {
        this.revealDecision(form)
        this.lastDecisionKey = key
        return
      }
      if (form) this.lastDecisionKey = key
      this.scrollToTail()
      return
    }

    if (form) {
      this.lastDecisionKey = key
    } else {
      this.lastDecisionKey = null
    }

    // Paused: preserve the reader's visible anchor and offset when possible,
    // otherwise clamp the prior position.
    const restored = this.restoreAnchor(this.preAnchor)
    if (!restored) this.setScrollTop(this.preScrollTop)
    this.updateScrollUi()
  },

  decisionWouldBeOffscreenAtTail(form) {
    if (!this.log) return false
    const logRect = this.log.getBoundingClientRect()
    const formRect = form.getBoundingClientRect()
    const formTop = formRect.top - logRect.top + this.log.scrollTop
    const formBottom = formTop + formRect.height
    const tailTop = this.maxScroll()
    const tailBottom = tailTop + this.log.clientHeight
    return formTop < tailTop - 1 || formBottom > tailBottom + 1
  },

  // The Jump dock takes space from the log. Measure with it hidden first,
  // then allow for its height when the destination is away from the tail.
  scrollToEntry(target, center) {
    if (!this.log) return
    this.following = false
    if (this.jumpDock) this.jumpDock.hidden = true
    const desired = () => {
      const rect = target.getBoundingClientRect()
      const top = rect.top - this.log.getBoundingClientRect().top + this.log.scrollTop
      const spare = this.log.clientHeight - rect.height
      return center ? top - spare / 2 : top - Math.max(0, spare)
    }
    if (this.jumpDock && this.maxScroll() - Math.max(0, desired()) > 24) {
      this.jumpDock.hidden = false
    }
    this.setScrollTop(desired())
    this.updateScrollUi()
  },

  revealDecision(form) {
    this.scrollToEntry(form, false)
  },

  // --- Explicit navigation ---

  hashTarget() {
    if (typeof window === "undefined") return null
    const hash = window.location.hash || ""
    const match = /^#(thread-message-[^\s]+)$/.exec(hash)
    if (!match) return null
    return this.targetInStream(match[1])
  },

  targetInStream(id) {
    if (!id || !/^thread-message-/.test(id)) return null
    // A DOM id identical to the URL fragment would also trigger LiveView scrollIntoView.
    const el = document.getElementById("stream-" + id)
    if (!el || !this.el.contains(el)) return null
    return el
  },

  onScrollToMessageEvent(payload) {
    if (this.isDestroyed) return
    const id = payload && typeof payload.id === "string" ? payload.id : null
    if (!id || !/^thread-message-/.test(id)) return
    const now = performance.now()
    if (
      this.suppressSameId &&
      this.suppressSameId.id === id &&
      now < this.suppressSameId.until
    ) {
      this.suppressSameId = null
      return
    }
    const target = this.targetInStream(id)
    if (!target) return
    // LiveView delivers this event after the patch that rendered the target.
    this.navigateToTarget(target, false)
  },

  navigateToTarget(target, fromHash) {
    if (!target || !this.el.contains(target)) return false
    if (!this.log) return false
    // Clear filters, turn Follow off, center once bounded by available scroll.
    this.scope = "all"
    this.query = ""
    if (this.searchInput) this.searchInput.value = ""
    this.following = false
    this.applyFilter({preserveScroll: false})

    this.scrollToEntry(target, true)

    if (fromHash) {
      this.suppressSameId = {id: target.id.slice("stream-".length), until: performance.now() + 250}
    }
    return true
  },

  // --- Keyboard ---

  handleKeydown(e) {
    if (isEditableTarget(e.target)) return
    if (e.ctrlKey && !e.metaKey && !e.altKey && (e.key === "o" || e.key === "O")) {
      if (this.bulkBtn && !this.bulkBtn.disabled) {
        e.preventDefault()
        this.toggleBulk()
      }
      return
    }
    if (e.ctrlKey && !e.metaKey && !e.altKey && (e.key === "t" || e.key === "T")) {
      if (this.thinkingBtn && !this.thinkingBtn.disabled) {
        e.preventDefault()
        this.toggleThinking()
      }
      return
    }
    if (e.ctrlKey || e.metaKey || e.altKey) return
    if (e.key === "/") {
      if (!this.searchInput) return
      e.preventDefault()
      this.searchInput.focus()
      this.searchInput.select()
    }
  },

  // --- Focus preservation ---

  captureFocus() {
    const active = document.activeElement
    if (!active || !this.el.contains(active)) {
      this.preFocus = null
      return
    }
    const tree = active.closest ? active.closest("[data-rs-tree]") : null
    const copyRow = active.closest ? active.closest("[data-rs-copy-row]") : null

    if (active === this.log) {
      this.preFocus = {log: true}
    } else if (active === this.searchInput) {
      this.preFocus = {search: true}
    } else if (active === this.bulkBtn) {
      this.preFocus = {bulk: true}
    } else if (active === this.thinkingBtn) {
      this.preFocus = {thinking: true}
    } else if (active === this.followBtn) {
      this.preFocus = {follow: true}
    } else if (active === this.copyLogBtn) {
      this.preFocus = {copyLog: true}
    } else if (active === this.clearFilterBtn) {
      this.preFocus = {clearFilter: true}
    } else if (active.getAttribute && active.getAttribute("data-rs-scope-btn")) {
      this.preFocus = {scope: active.getAttribute("data-rs-scope-btn")}
    } else if (tree && active.matches("summary")) {
      this.preFocus = {treeKey: tree.getAttribute("data-tree-key")}
    } else if (copyRow) {
      const entry = copyRow.closest("[data-rs-entry]")
      this.preFocus = {copyRow: entry ? this.entryLocator(entry) : null}
    } else if (active.id) {
      this.preFocus = {id: active.id, name: active.getAttribute("name")}
    } else if (active.getAttribute && active.getAttribute("name") === "decision[choice]") {
      this.preFocus = {decisionChoice: active.value}
    } else if (active.getAttribute && active.getAttribute("name") === "decision[text]") {
      this.preFocus = {decisionText: true}
    } else {
      this.preFocus = null
    }
  },

  entryLocator(entry) {
    if (!entry) return null
    const message = entry.closest("[data-rs-message]")
    const messageId = message ? message.id : null
    let index = 0
    if (message) {
      const siblings = Array.from(message.querySelectorAll("[data-rs-entry]"))
      index = siblings.indexOf(entry)
    }
    return {
      messageId,
      index,
      treeKey: entry.getAttribute("data-tree-key")
    }
  },

  findLocatedEntry(locator) {
    if (!locator) return null
    let entries = []
    if (locator.messageId) {
      const message = this.el.querySelector(`#${CSS.escape(locator.messageId)}`)
      if (message) entries = Array.from(message.querySelectorAll("[data-rs-entry]"))
    } else {
      entries = Array.from(this.el.querySelectorAll("[data-rs-entry]"))
    }
    if (locator.treeKey) {
      const byTree = entries.find(e => e.getAttribute("data-tree-key") === locator.treeKey)
      if (byTree) return byTree
    }
    return entries[locator.index] || null
  },

  restoreFocus() {
    const focus = this.preFocus
    if (!focus) return
    const current = document.activeElement
    if (current && this.el.contains(current) && current !== document.body) return

    let target = null
    if (focus.log) target = this.log
    else if (focus.search) target = this.searchInput
    else if (focus.bulk) target = this.bulkBtn
    else if (focus.thinking) target = this.thinkingBtn
    else if (focus.follow) target = this.followBtn
    else if (focus.copyLog) target = this.copyLogBtn
    else if (focus.clearFilter) target = this.clearFilterBtn
    else if (focus.scope) {
      target = this.el.querySelector(`[data-rs-scope-btn="${CSS.escape(focus.scope)}"]`)
    } else if (focus.treeKey != null) {
      const tree = Array.from(this.el.querySelectorAll("[data-rs-tree]")).find(
        t => t.getAttribute("data-tree-key") === focus.treeKey
      )
      target = tree ? tree.querySelector(":scope > summary") : null
    } else if (focus.copyRow) {
      const entry = this.findLocatedEntry(focus.copyRow)
      target = entry ? entry.querySelector("[data-rs-copy-row]") : null
    } else if (focus.id) {
      target = document.getElementById(focus.id)
    } else if (focus.decisionChoice) {
      const form = this.activeDecisionForm()
      if (form) {
        target = Array.from(form.querySelectorAll('input[name="decision[choice]"]')).find(
          input => input.value === focus.decisionChoice
        ) || null
      }
    } else if (focus.decisionText) {
      const form = this.activeDecisionForm()
      if (form) target = form.querySelector('[name="decision[text]"]')
    }
    if (target && this.el.contains(target) && !target.disabled) {
      try {
        target.focus({preventScroll: true})
      } catch (_error) {
        try {
          target.focus()
        } catch (_error) {}
      }
    }
  },

  // --- Copy ---

  announce(message) {
    if (this.announcer) this.announcer.textContent = message
  },

  originalLabel(control) {
    if (!this.originalLabels.has(control)) {
      this.originalLabels.set(control, control.textContent.trim())
    }
    return this.originalLabels.get(control)
  },

  showCopied(control) {
    if (!control) return
    const original = this.originalLabel(control)
    const existing = this.copyTimers.get(control)
    if (existing) clearTimeout(existing)
    control.textContent = "Copied"
    const timer = setTimeout(() => {
      if (this.isDestroyed) return
      control.textContent = original
      this.copyTimers.delete(control)
    }, 1400)
    this.copyTimers.set(control, timer)
  },

  copyText(text, control) {
    const trimmed = text || ""
    if (
      trimmed === "" ||
      typeof navigator === "undefined" ||
      !navigator.clipboard ||
      typeof navigator.clipboard.writeText !== "function"
    ) {
      this.announce("Could not copy. Select and copy the text manually.")
      return
    }
    let promise
    try {
      promise = navigator.clipboard.writeText(trimmed)
    } catch (_error) {
      this.announce("Could not copy. Select and copy the text manually.")
      return
    }
    if (!promise || typeof promise.then !== "function") {
      this.announce("Could not copy. Select and copy the text manually.")
      return
    }
    promise.then(
      () => {
        if (this.isDestroyed) return
        this.announce("")
        this.showCopied(control)
      },
      () => {
        if (this.isDestroyed) return
        this.announce("Could not copy. Select and copy the text manually.")
      }
    )
  },

  copyRow(entry, control) {
    if (!entry) return
    const source = entry.querySelector("[data-rs-copy-source]")
    if (!source) {
      this.announce("Could not copy. Select and copy the text manually.")
      return
    }
    const text = copyTextForEntry(source)
    this.copyText(text, control)
  },

  copyLog() {
    if (!this.log) return
    const entries = Array.from(this.el.querySelectorAll("[data-rs-entry]"))
    const visibleEntries = entries.filter(entry => {
      if (hasHiddenAncestor(entry, this.log)) return false
      const message = entry.closest("[data-rs-message]")
      if (message && message.hidden) return false
      return true
    })
    const parts = []
    for (const entry of visibleEntries) {
      const text = copyTextForEntry(entry)
      if (text !== "") parts.push(text)
    }
    this.copyText(parts.join("\n\n"), this.copyLogBtn)
  }
}
