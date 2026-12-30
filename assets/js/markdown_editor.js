import {DocumentCollaboration} from "./document_collaboration.js"

// Formatted Markdown document editor hook for the right sidebar Document tab.
//
// The heavy Tiptap/marked browser bundle is committed at
// assets/vendor/tiptap.mjs; this module loads it dynamically so a bundle or
// editor startup failure can fall back to read-only source without breaking
// the rest of the LiveView.

function readDatasetContent(el) {
  try {
    const parsed = JSON.parse(el.dataset.content ?? '""')
    return typeof parsed === "string" ? parsed : ""
  } catch (_error) {
    return el.dataset.content || ""
  }
}

function makeButton(label, text, onClick) {
  const button = document.createElement("button")
  button.type = "button"
  button.className =
    "inline-flex h-8 min-w-8 shrink-0 items-center justify-center rounded-control border border-transparent px-2 text-[12.5px] font-semibold text-ink-2 hover:border-border hover:bg-surface focus-visible:outline focus-visible:outline-2 focus-visible:outline-pine"
  button.setAttribute("aria-label", label)
  button.title = label
  button.textContent = text
  button.addEventListener("click", onClick)
  return button
}

function blockedLinkLabel(source) {
  if (!source) return ""
  if (source.startsWith("[")) {
    let depth = 0
    for (let i = 0; i < source.length; i += 1) {
      const ch = source[i]
      if (ch === "\\") {
        i += 1
        continue
      }
      if (ch === "[") depth += 1
      else if (ch === "]") {
        depth -= 1
        if (depth === 0) return source.slice(1, i)
      }
    }
  }
  if (source.startsWith("<") && source.endsWith(">")) return source.slice(1, -1)
  return source
}

function sanitizePastedBlockedLinks(node) {
  if (!node || typeof node !== "object") return [node]
  if (node.type === "sourceToken" && node.attrs && node.attrs.reason === "blocked link") {
    const text = blockedLinkLabel(node.attrs.source || "")
    return text ? [{type: "text", text}] : []
  }
  if (Array.isArray(node.content)) {
    node.content = node.content.flatMap(sanitizePastedBlockedLinks)
  }
  return [node]
}

export const MarkdownEditor = {
  mounted() {
    this.ready = false
    this.failed = false
    this.editor = null
    this.model = null
    this.md = null
    this.vendor = null
    this.collaboration = null
    this.destroyedHook = false
    this.toolbar = null
    this.editTimer = null
    this.escapePressed = false
    this.sentFirstEdit = false
    this.revision = Number.parseInt(this.el.dataset.revision, 10) || 0
    this.currentContent = readDatasetContent(this.el)
    this.lastSentContent = this.currentContent
    this.serverConfirmedContent = this.currentContent
    this.tableControls = []
    this.toggleControls = {}
    this.blockSelect = null
    this.linkForm = null
    this.linkInput = null
    this.linkError = null
    this.linkButton = null
    this.linkClickHandler = null

    // Flush grouped edits before any click or submit reaches the server
    // (Save, tabs, Close, Discard, Search, and other controls).
    this.handleDocumentClick = event => {
      if (this.failed || !this.ready) return
      const target = event.target && event.target.closest ? event.target.closest("[data-markdown-save]") : null
      if (target && !this.el.contains(target)) {
        event.preventDefault()
        event.stopPropagation()
        this.flushPending()
        if (this.collaboration) return
        try {
          this.pushEvent("save_file", {
            file: {content: this.currentContent, revision: this.revision},
          })
        } catch (_error) {}
        return
      }
      this.flushPending()
    }
    this.handleDocumentSubmit = () => {
      if (!this.failed) this.flushPending()
    }
    document.addEventListener("click", this.handleDocumentClick, true)
    document.addEventListener("submit", this.handleDocumentSubmit, true)
    this.handleDocumentKeyDown = event => {
      if (this.failed || !this.ready) return
      const mod = event.metaKey || event.ctrlKey
      if (mod && !event.altKey && event.key.toLowerCase() === "s") {
        event.preventDefault()
        event.stopPropagation()
        this.escapePressed = false
        this.flushPending()
        if (this.collaboration) return
        try {
          this.pushEvent("save_file", {
            file: {content: this.currentContent, revision: this.revision},
          })
        } catch (_error) {}
      }
    }
    document.addEventListener("keydown", this.handleDocumentKeyDown, true)

    this.init()
  },

  async init() {
    try {
      const [vendor, md] = await Promise.all([
        import("../vendor/tiptap.mjs"),
        import("./markdown_document.mjs"),
      ])
      this.vendor = vendor
      this.md = md
      this.ready = true
      // Read the latest dataset in case a revision arrived during import.
      let source = readDatasetContent(this.el)
      const revision = Number.parseInt(this.el.dataset.revision, 10) || 0
      this.revision = revision
      if (this.el.dataset.syncTopic) {
        this.collaboration = new DocumentCollaboration(this, vendor)
        const markdown = await this.collaboration.open()
        if (this.destroyedHook) return
        if (typeof markdown === "string") source = markdown
        const model = md.openMarkdown(source)
        const schema = vendor.getSchema(this.buildExtensions(this.el.dataset.placeholder || ""))
        await this.collaboration.seed(schema, this.editorDocFor(model), source)
        if (this.destroyedHook) return
      }
      this.loadSource(source, revision)
    } catch (error) {
      console.warn("Markdown editor could not start", error)
      this.showFallback()
    }
  },

  updated() {
    const revision = Number.parseInt(this.el.dataset.revision, 10)
    if (this.collaboration) {
      if (this.el.dataset.syncTopic !== this.collaboration.topic) {
        this.collaboration.close()
        this.collaboration = null
        this.init()
      }
      return
    }
    if (this.ready && this.el.dataset.syncTopic) {
      this.destroyEditor()
      this.init()
      return
    }
    if (this.failed) {
      if (Number.isFinite(revision) && revision !== this.revision) {
        this.revision = revision
        this.currentContent = readDatasetContent(this.el)
        this.lastSentContent = this.currentContent
        this.serverConfirmedContent = this.currentContent
        const pre = this.el.querySelector("#markdown-document-fallback pre")
        if (pre) pre.textContent = this.currentContent
      }
      return
    }
    if (!this.ready) return
    if (Number.isFinite(revision) && revision !== this.revision) {
      this.revision = revision
      this.loadSource(readDatasetContent(this.el), revision)
      return
    }
    // Same revision: never touch the editor, cursor or undo history. Only note
    // the server-confirmed buffer content for the browser exit warning.
    this.serverConfirmedContent = readDatasetContent(this.el)
    if (this.currentContent === this.serverConfirmedContent) this.sentFirstEdit = false
    this.updateUnsentFlag()
  },

  destroyed() {
    this.destroyedHook = true
    if (this.collaboration) this.collaboration.close()
    try {
      if (!this.failed) this.flushPending()
    } catch (_error) {}
    this.clearTimer()
    document.removeEventListener("click", this.handleDocumentClick, true)
    document.removeEventListener("submit", this.handleDocumentSubmit, true)
    document.removeEventListener("keydown", this.handleDocumentKeyDown, true)
    this.destroyEditor()
    window.__factoryHarnessMarkdownUnsent = false
  },

  clearTimer() {
    if (this.editTimer !== null) {
      window.clearTimeout(this.editTimer)
      this.editTimer = null
    }
  },

  destroyEditor() {
    if (this.editor) {
      try {
        if (this.linkClickHandler && this.editor.view && this.editor.view.dom) {
          this.editor.view.dom.removeEventListener("click", this.linkClickHandler)
        }
        this.editor.destroy()
      } catch (_error) {}
    }
    this.editor = null
    this.linkClickHandler = null
    this.toolbar = null
    this.tableControls = []
    this.toggleControls = {}
    this.blockSelect = null
    this.linkForm = null
    this.linkInput = null
    this.linkError = null
    this.linkButton = null
  },

  showFallback() {
    this.failed = true
    this.ready = false
    this.clearTimer()
    this.destroyEditor()

    this.el.classList.remove("markdown")
    this.el.innerHTML = ""
    const wrap = document.createElement("div")
    wrap.id = "markdown-document-fallback"
    const message = document.createElement("p")
    message.className = "text-[13.5px] font-medium text-caution-fg"
    message.textContent = "The document editor could not load. Use Edit Markdown."
    const pre = document.createElement("pre")
    pre.className =
      "mt-3 whitespace-pre-wrap font-mono text-[13px] leading-[1.55] text-ink"
    pre.textContent = this.currentContent
    wrap.append(message, pre)
    this.el.append(wrap)
    this.updateUnsentFlag()
  },

  updateUnsentFlag() {
    window.__factoryHarnessMarkdownUnsent = Boolean(
      this.currentContent !== this.lastSentContent ||
        this.currentContent !== this.serverConfirmedContent ||
        this.editTimer !== null
    )
  },

  loadSource(source, revision) {
    if (!this.ready || !this.vendor || !this.md) return
    this.clearTimer()
    this.destroyEditor()
    this.failed = false
    this.escapePressed = false
    this.revision = revision
    this.currentContent = source
    this.lastSentContent = source
    this.serverConfirmedContent = source
    this.sentFirstEdit = false
    this.el.classList.add("markdown")
    this.el.classList.remove("markdown-editor-failed")
    this.el.innerHTML = ""

    try {
      this.model = this.md.openMarkdown(source)
      const editorHost = document.createElement("div")
      editorHost.className = "markdown-editor-content"

      const toolbar = this.buildToolbar()
      this.el.append(toolbar, editorHost)

      const placeholder = this.el.dataset.placeholder || "Start writing…"
      const filename = this.el.dataset.filename || "document"
      const doc = this.editorDocFor(this.model)
      const vendor = this.vendor

      const collaboration = this.collaboration
      const extensions = this.buildExtensions(placeholder)
      if (collaboration) {
        extensions.push(vendor.Collaboration.configure({document: collaboration.document}))
        extensions.push(vendor.CollaborationCaret.configure({provider: collaboration, user: collaboration.user}))
        collaboration.renderStatus(editorHost)
      }

      this.editor = new vendor.Editor({
        element: editorHost,
        content: collaboration ? undefined : doc,
        editable: collaboration ? collaboration.writable : this.el.dataset.writable !== "false",
        autofocus: false,
        extensions,
        editorProps: {
          attributes: {
            class: "markdown-document-content",
            role: "textbox",
            "aria-multiline": "true",
            "aria-label": `${filename} Markdown document`,
            spellcheck: "true",
          },
          handleKeyDown: (_view, event) => this.handleKeyDown(event),
          handlePaste: (_view, event) => this.handlePaste(event),
        },
        onUpdate: () => this.handleEditorUpdate(),
        onTransaction: () => this.updateToolbar(),
        onSelectionUpdate: () => this.updateToolbar(),
      })

      this.linkClickHandler = event => this.handleLinkClick(event)
      this.editor.view.dom.addEventListener("click", this.linkClickHandler)
      this.updateToolbar()
      this.updateUnsentFlag()
      if (collaboration) {
        this.handleEditorUpdate()
        collaboration.requestState()
      }
    } catch (error) {
      console.warn("Markdown editor could not start", error)
      this.showFallback()
    }
  },

  editorDocFor(model) {
    if (model && model.doc && model.doc.type === "doc") {
      if (Array.isArray(model.doc.content) && model.doc.content.length > 0) {
        return model.doc
      }
      return {type: "doc", content: [{type: "paragraph"}]}
    }
    return {type: "doc", content: [{type: "paragraph"}]}
  },

  buildExtensions(placeholder) {
    const {StarterKit, Table, TableRow, TableCell, TableHeader, TaskList, TaskItem, Placeholder, Node, mergeAttributes} =
      this.vendor
    const linkPolicy = href => this.md.linkPolicy(href)

    const SourceBlock = Node.create({
      name: "sourceBlock",
      group: "block",
      atom: true,
      selectable: true,
      draggable: false,
      addAttributes() {
        return {
          source: {
            default: "",
            parseHTML: element => element.getAttribute("data-source") ?? element.textContent ?? "",
            renderHTML: attributes => ({"data-source": attributes.source}),
          },
          reason: {
            default: "source",
            parseHTML: element => element.getAttribute("data-reason") || "source",
            renderHTML: attributes => ({"data-reason": attributes.reason}),
          },
        }
      },
      parseHTML() {
        return [{tag: "pre[data-source-block]"}]
      },
      renderHTML({node, HTMLAttributes}) {
        const reason = node.attrs.reason || "source"
        return [
          "pre",
          mergeAttributes(
            {
              "data-source-block": "true",
              class: "markdown-source-block",
              role: "group",
              "aria-label": `Protected Markdown: ${reason}`,
            },
            HTMLAttributes
          ),
          node.attrs.source || "",
        ]
      },
    })

    const SourceToken = Node.create({
      name: "sourceToken",
      inline: true,
      group: "inline",
      atom: true,
      selectable: true,
      draggable: false,
      addAttributes() {
        return {
          source: {
            default: "",
            parseHTML: element => element.getAttribute("data-source") ?? element.textContent ?? "",
            renderHTML: attributes => ({"data-source": attributes.source}),
          },
          reason: {
            default: "inline source",
            parseHTML: element => element.getAttribute("data-reason") || "inline source",
            renderHTML: attributes => ({"data-reason": attributes.reason}),
          },
        }
      },
      parseHTML() {
        return [{tag: "code[data-source-token]"}]
      },
      renderHTML({node, HTMLAttributes}) {
        const reason = node.attrs.reason || "inline source"
        return [
          "code",
          mergeAttributes(
            {
              "data-source-token": "true",
              class: "markdown-source-token",
              title: reason,
              "aria-label": `Protected Markdown: ${reason}`,
            },
            HTMLAttributes
          ),
          node.attrs.source || "",
        ]
      },
    })

    return [
      StarterKit.configure({
        underline: false,
        trailingNode: false,
        ...(this.collaboration ? {undoRedo: false} : {}),
        heading: {levels: [1, 2, 3, 4, 5, 6]},
        link: {
          openOnClick: false,
          enableClickSelection: false,
          autolink: true,
          linkOnPaste: true,
          isAllowedUri: href => linkPolicy(href) !== "blocked",
          shouldAutoLink: href => linkPolicy(href) !== "blocked",
          HTMLAttributes: {target: "_blank", rel: "noopener noreferrer", class: null},
        },
      }),
      Table.configure({resizable: false}),
      TableRow,
      TableHeader,
      TableCell,
      TaskList,
      TaskItem.configure({nested: true}),
      Placeholder.configure({placeholder, showOnlyCurrent: false}),
      SourceBlock,
      SourceToken,
    ]
  },

  buildToolbar() {
    const toolbar = document.createElement("div")
    toolbar.className =
      "markdown-toolbar sticky top-0 z-10 -mx-6 -mt-5 mb-4 flex flex-wrap items-center gap-1 border-b border-border bg-white/95 px-2 py-1.5 backdrop-blur"
    toolbar.setAttribute("role", "toolbar")
    toolbar.setAttribute("aria-label", "Formatting")

    // Block type selector.
    const blockSelect = document.createElement("select")
    blockSelect.className =
      "h-8 shrink-0 rounded-control border border-border bg-white px-1.5 text-[12.5px] font-medium text-ink-2 focus-visible:outline focus-visible:outline-2 focus-visible:outline-pine"
    blockSelect.setAttribute("aria-label", "Block type")
    const blockOptions = [
      ["paragraph", "Paragraph"],
      ["1", "Heading 1"],
      ["2", "Heading 2"],
      ["3", "Heading 3"],
      ["4", "Heading 4"],
      ["5", "Heading 5"],
      ["6", "Heading 6"],
    ]
    for (const [value, label] of blockOptions) {
      const option = document.createElement("option")
      option.value = value
      option.textContent = label
      blockSelect.append(option)
    }
    blockSelect.addEventListener("change", () => {
      if (!this.editor) return
      if (blockSelect.value === "paragraph") {
        this.editor.chain().focus().setParagraph().run()
      } else {
        this.editor
          .chain()
          .focus()
          .setHeading({level: Number.parseInt(blockSelect.value, 10)})
          .run()
      }
      this.updateToolbar()
    })
    this.blockSelect = blockSelect
    toolbar.append(blockSelect)

    const addToggle = (key, label, text, active, command) => {
      const button = makeButton(label, text, () => {
        if (!this.editor) return
        command(this.editor)
        this.updateToolbar()
      })
      button.setAttribute("aria-pressed", "false")
      button.dataset.control = key
      this.toggleControls[key] = {button, active}
      toolbar.append(button)
    }

    addToggle("bold", "Bold", "B", editor => editor.isActive("bold"), editor =>
      editor.chain().focus().toggleBold().run()
    )
    addToggle("italic", "Italic", "I", editor => editor.isActive("italic"), editor =>
      editor.chain().focus().toggleItalic().run()
    )
    addToggle(
      "strike",
      "Strikethrough",
      "S",
      editor => editor.isActive("strike"),
      editor => editor.chain().focus().toggleStrike().run()
    )
    addToggle(
      "code",
      "Inline code",
      "‹›",
      editor => editor.isActive("code"),
      editor => editor.chain().focus().toggleCode().run()
    )

    // Link control with inline address form and inline policy error.
    const linkButton = makeButton("Link", "Link", () => {
      if (!this.linkForm) return
      if (this.linkForm.hidden) {
        const attrs = this.editor ? this.editor.getAttributes("link") : {}
        this.linkInput.value = attrs.href || ""
        this.linkError.textContent = ""
        this.linkForm.hidden = false
        this.linkButton.setAttribute("aria-expanded", "true")
        this.linkInput.focus()
      } else {
        this.hideLinkForm()
      }
    })
    linkButton.setAttribute("aria-pressed", "false")
    linkButton.setAttribute("aria-expanded", "false")
    this.linkButton = linkButton
    this.toggleControls.link = {
      button: linkButton,
      active: editor => editor.isActive("link"),
    }
    toolbar.append(linkButton)

    const linkForm = document.createElement("form")
    linkForm.hidden = true
    linkForm.className =
      "order-last flex w-full flex-wrap items-center gap-1.5 border-t border-border pt-1.5"
    linkForm.setAttribute("aria-label", "Link address")
    const linkInput = document.createElement("input")
    linkInput.type = "text"
    linkInput.className =
      "h-8 min-w-0 flex-1 rounded-control border border-input-border bg-white px-2 font-mono text-[12px] text-ink focus:border-pine focus:outline-none"
    linkInput.setAttribute("aria-label", "Link address")
    linkInput.placeholder = "https://example.com or docs/plan.md"
    const linkApply = document.createElement("button")
    linkApply.type = "submit"
    linkApply.className =
      "h-8 shrink-0 rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface"
    linkApply.textContent = "Apply"
    linkApply.setAttribute("aria-label", "Apply link")
    const linkRemove = document.createElement("button")
    linkRemove.type = "button"
    linkRemove.className =
      "h-8 shrink-0 rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-surface"
    linkRemove.textContent = "Remove"
    linkRemove.setAttribute("aria-label", "Remove link")
    linkRemove.addEventListener("click", () => {
      this.linkInput.value = ""
      this.applyLink()
    })
    const linkError = document.createElement("p")
    linkError.className = "w-full text-[12px] font-medium text-error-fg"
    linkError.setAttribute("role", "alert")
    linkError.setAttribute("aria-live", "polite")
    linkForm.addEventListener("submit", event => {
      event.preventDefault()
      event.stopPropagation()
      this.applyLink()
    })
    linkInput.addEventListener("keydown", event => {
      if (event.key === "Escape") {
        event.preventDefault()
        event.stopPropagation()
        this.hideLinkForm()
        if (this.editor) this.editor.commands.focus()
      }
    })
    linkForm.append(linkInput, linkApply, linkRemove, linkError)
    this.linkForm = linkForm
    this.linkInput = linkInput
    this.linkError = linkError
    toolbar.append(linkForm)

    addToggle(
      "bulletList",
      "Bullet list",
      "•",
      editor => editor.isActive("bulletList"),
      editor => editor.chain().focus().toggleBulletList().run()
    )
    addToggle(
      "orderedList",
      "Numbered list",
      "1.",
      editor => editor.isActive("orderedList"),
      editor => editor.chain().focus().toggleOrderedList().run()
    )
    addToggle(
      "taskList",
      "Task list",
      "☑",
      editor => editor.isActive("taskList"),
      editor => editor.chain().focus().toggleTaskList().run()
    )
    addToggle(
      "blockquote",
      "Quote",
      "❝",
      editor => editor.isActive("blockquote"),
      editor => editor.chain().focus().toggleBlockquote().run()
    )
    addToggle(
      "codeBlock",
      "Code block",
      "{}",
      editor => editor.isActive("codeBlock"),
      editor => editor.chain().focus().toggleCodeBlock().run()
    )

    toolbar.append(
      makeButton("Horizontal rule", "—", () => {
        if (!this.editor) return
        this.editor.chain().focus().setHorizontalRule().run()
      })
    )
    toolbar.append(
      makeButton("Table", "▦", () => {
        if (!this.editor) return
        this.editor.chain().focus().insertTable({rows: 3, cols: 3, withHeaderRow: true}).run()
        this.updateToolbar()
      })
    )

    const tableControls = [
      ["Insert row above", "+↑", "addRowBefore"],
      ["Insert row below", "+↓", "addRowAfter"],
      ["Delete row", "−↕", "deleteRow"],
      ["Insert column left", "+←", "addColumnBefore"],
      ["Insert column right", "+→", "addColumnAfter"],
      ["Delete column", "−↔", "deleteColumn"],
    ]
    for (const [label, text, command] of tableControls) {
      const button = makeButton(label, text, () => {
        if (!this.editor) return
        const chain = this.editor.chain().focus()
        if (typeof chain[command] === "function") {
          chain[command]().run()
          this.updateToolbar()
        }
      })
      button.hidden = true
      button.dataset.tableControl = command
      this.tableControls.push(button)
      toolbar.append(button)
    }

    toolbar.append(
      makeButton("Undo", "↶", () => {
        if (!this.editor) return
        this.editor.chain().focus().undo().run()
        this.updateToolbar()
      })
    )
    toolbar.append(
      makeButton("Redo", "↷", () => {
        if (!this.editor) return
        this.editor.chain().focus().redo().run()
        this.updateToolbar()
      })
    )

    // Keep the editor selection when clicking toolbar buttons with the mouse.
    toolbar.addEventListener("mousedown", event => {
      if (event.target.closest("button")) event.preventDefault()
    })

    this.toolbar = toolbar
    return toolbar
  },

  hideLinkForm() {
    if (!this.linkForm) return
    this.linkForm.hidden = true
    if (this.linkButton) {
      this.linkButton.setAttribute("aria-expanded", "false")
    }
  },

  applyLink() {
    if (!this.editor || !this.linkInput) return
    const value = this.linkInput.value
    this.linkError.textContent = ""
    if (value === "") {
      this.editor.chain().focus().extendMarkRange("link").unsetLink().run()
      this.hideLinkForm()
      this.updateToolbar()
      return
    }
    if (this.md.linkPolicy(value) === "blocked") {
      this.linkError.textContent = "That link address is not allowed."
      this.linkInput.focus()
      return
    }
    const chain = this.editor.chain().focus()
    if (this.editor.isActive("link")) chain.extendMarkRange("link")
    chain.setLink({href: value}).run()
    this.hideLinkForm()
    this.updateToolbar()
  },

  updateToolbar() {
    if (!this.editor || !this.toolbar) return
    for (const {button, active} of Object.values(this.toggleControls)) {
      const value = Boolean(active(this.editor))
      button.setAttribute("aria-pressed", String(value))
      button.classList.toggle("bg-surface", value)
      button.classList.toggle("border-border-strong", value)
    }
    if (this.blockSelect) {
      if (this.editor.isActive("heading")) {
        const level = this.editor.getAttributes("heading").level || 1
        this.blockSelect.value = String(level)
      } else {
        this.blockSelect.value = "paragraph"
      }
    }
    const inTable = this.editor.isActive("table")
    for (const button of this.tableControls) {
      button.hidden = !inTable
    }
  },

  leaveEditor(backward) {
    const selector =
      'a[href],button,input,select,textarea,[tabindex]:not([tabindex="-1"])'
    const candidates = Array.from(document.querySelectorAll(selector)).filter(
      el =>
        !el.disabled &&
        el.tabIndex >= 0 &&
        !this.el.contains(el) &&
        el.getClientRects().length > 0
    )
    let target = null
    if (backward) {
      target = candidates
        .reverse()
        .find(el => this.el.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_PRECEDING)
    } else {
      target = candidates.find(
        el => this.el.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING
      )
    }
    if (target) {
      target.focus()
    } else if (this.editor && this.editor.view && this.editor.view.dom) {
      this.editor.view.dom.blur()
    }
    return true
  },

  handleKeyDown(event) {
    if (!this.editor) return false
    const mod = event.metaKey || event.ctrlKey

    if (mod && !event.altKey && event.key.toLowerCase() === "s") {
      event.preventDefault()
      this.escapePressed = false
      this.flushPending()
      this.pushEvent("save_file", {
        file: {content: this.currentContent, revision: this.revision},
      })
      return true
    }

    if (!mod && !event.altKey && event.key === "`") {
      const {state} = this.editor
      const {$from, empty} = state.selection
      if (
        empty &&
        $from.parent.type.name === "paragraph" &&
        $from.parent.textContent === "``" &&
        $from.parentOffset === $from.parent.content.size
      ) {
        event.preventDefault()
        this.escapePressed = false
        const start = $from.start()
        this.editor
          .chain()
          .focus()
          .deleteRange({from: start, to: $from.pos})
          .setCodeBlock()
          .run()
        return true
      }
    }

    // Fallback for fences added by paste or IME, and typed language info.
    if (!mod && !event.altKey && (event.key === " " || event.key === "Enter")) {
      const {state} = this.editor
      const {$from, empty} = state.selection
      if (empty && $from.parent.type.name === "paragraph") {
        const text = $from.parent.textContent
        const fence = text.match(/^```([^\s`]*)$/)
        if (fence && $from.parentOffset === $from.parent.content.size) {
          event.preventDefault()
          this.escapePressed = false
          const language = fence[1]
          const start = $from.start()
          const chain = this.editor
            .chain()
            .focus()
            .deleteRange({from: start, to: $from.pos})
          if (language) {
            chain.setCodeBlock({language}).run()
          } else {
            chain.setCodeBlock().run()
          }
          return true
        }
      }
    }

    if (event.key === "Escape") {
      this.escapePressed = true
      if (this.linkForm && !this.linkForm.hidden) {
        event.preventDefault()
        this.hideLinkForm()
        this.editor.commands.focus()
        return true
      }
      return false
    }

    if (event.key !== "Tab") {
      this.escapePressed = false
      return false
    }

    // After Escape, the next Tab or Shift+Tab always leaves the editor.
    if (this.escapePressed) {
      this.escapePressed = false
      event.preventDefault()
      this.leaveEditor(event.shiftKey)
      return true
    }

    const {state} = this.editor
    const {$from} = state.selection
    let nodeNames = []
    for (let depth = $from.depth; depth > 0; depth -= 1) {
      nodeNames.push($from.node(depth).type.name)
    }

    if (nodeNames.includes("table")) {
      if (event.shiftKey) {
        if (this.editor.can().goToPreviousCell()) {
          event.preventDefault()
          this.editor.chain().focus().goToPreviousCell().run()
          return true
        }
        event.preventDefault()
        this.leaveEditor(true)
        return true
      }
      if (this.editor.can().goToNextCell()) {
        event.preventDefault()
        this.editor.chain().focus().goToNextCell().run()
        return true
      }
      event.preventDefault()
      this.leaveEditor(false)
      return true
    }

    const listType = nodeNames.find(name => name === "taskItem" || name === "listItem")
    if (listType) {
      try {
        if (event.shiftKey) {
          if (this.editor.can().liftListItem(listType)) {
            event.preventDefault()
            this.editor.chain().focus().liftListItem(listType).run()
            return true
          }
          event.preventDefault()
          this.leaveEditor(true)
          return true
        }
        if (this.editor.can().sinkListItem(listType)) {
          event.preventDefault()
          this.editor.chain().focus().sinkListItem(listType).run()
          return true
        }
        event.preventDefault()
        this.leaveEditor(false)
        return true
      } catch (_error) {
        event.preventDefault()
        this.leaveEditor(event.shiftKey)
        return true
      }
    }

    // Paragraphs, headings, quotes, code blocks and everything else leave the editor.
    event.preventDefault()
    this.leaveEditor(event.shiftKey)
    return true
  },

  handlePaste(event) {
    if (!this.editor || !event.clipboardData) return false
    const {$from} = this.editor.state.selection

    if ($from.parent.type.name === "codeBlock") {
      const text = event.clipboardData.getData("text/plain")
      event.preventDefault()
      if (text) {
        this.editor.view.dispatch(this.editor.state.tr.insertText(text))
      }
      return true
    }

    const html = event.clipboardData.getData("text/html")
    if (html) {
      event.preventDefault()
      const parsed = new DOMParser().parseFromString(html, "text/html")
      parsed
        .querySelectorAll(
          "script,style,iframe,object,embed,img,svg,canvas,video,audio,source,link,meta,base,form,input,button,textarea,select,option"
        )
        .forEach(element => element.remove())
      parsed.querySelectorAll("a[href]").forEach(anchor => {
        const href = anchor.getAttribute("href") || ""
        if (this.md.linkPolicy(href) === "blocked") {
          anchor.replaceWith(...Array.from(anchor.childNodes))
        }
      })
      const clean = parsed.body.innerHTML
      if (clean) {
        this.editor.commands.insertContent(clean)
      } else {
        const text = event.clipboardData.getData("text/plain")
        if (text) this.editor.commands.insertContent(text)
      }
      return true
    }

    const text = event.clipboardData.getData("text/plain")
    if (!text) return false
    event.preventDefault()

    let parsed = null
    try {
      parsed = this.md.openMarkdown(text)
    } catch (_error) {
      parsed = null
    }
    const rawBlocks = parsed && parsed.doc && Array.isArray(parsed.doc.content) ? parsed.doc.content : []
    const blocks = rawBlocks.flatMap(sanitizePastedBlockedLinks)

    if (blocks.length === 1 && blocks[0].type === "paragraph") {
      const inline = blocks[0].content || []
      if (inline.length > 0) this.editor.commands.insertContent(inline)
      return true
    }
    if (blocks.length > 0) {
      this.editor.commands.insertContent(blocks)
      return true
    }
    this.editor.commands.insertContent(text)
    return true
  },

  handleLinkClick(event) {
    if (!this.editor) return
    const anchor = event.target && event.target.closest ? event.target.closest("a[href]") : null
    if (!anchor || !this.editor.view.dom.contains(anchor)) return
    const href = anchor.getAttribute("href") || ""
    const policy = this.md.linkPolicy(href)
    const mod = event.metaKey || event.ctrlKey

    if (mod) {
      event.preventDefault()
      if (policy === "open") {
        window.open(href, "_blank", "noopener")
      }
      return
    }

    // A plain click places the cursor and never navigates.
    event.preventDefault()
    const pos = this.editor.view.posAtCoords({left: event.clientX, top: event.clientY})
    if (pos) {
      this.editor.chain().focus().setTextSelection(pos.pos).run()
    } else {
      this.editor.commands.focus()
    }
  },

  handleEditorUpdate() {
    if (!this.editor || !this.model) return
    let next
    try {
      next = this.model.serialize(this.editor.getJSON())
    } catch (error) {
      console.warn("Markdown serialization failed", error)
      return
    }
    if (next !== this.currentContent) {
      const wasClean =
        this.currentContent === this.lastSentContent &&
        this.currentContent === this.serverConfirmedContent
      this.currentContent = next
      if (wasClean) this.sentFirstEdit = false
      if (this.collaboration) this.collaboration.scheduleSave()
      else this.scheduleSend()
    }
    this.updateToolbar()
  },

  scheduleSend() {
    this.updateUnsentFlag()
    if (!this.sentFirstEdit) {
      this.sentFirstEdit = true
      this.flushPending()
      return
    }
    if (this.editTimer === null) {
      this.editTimer = window.setTimeout(() => {
        this.editTimer = null
        this.flushPending()
      }, 250)
    }
  },

  flushPending() {
    if (!this.ready || this.failed) return
    if (this.collaboration) return this.collaboration.flush()
    this.clearTimer()
    if (this.currentContent !== this.lastSentContent) {
      const content = this.currentContent
      try {
        this.pushEvent("editor_change", {
          file: {content, revision: this.revision},
        })
        this.lastSentContent = content
      } catch (_error) {}
    }
    this.updateUnsentFlag()
  },
}

// Page-level discard confirmation dialog: initial focus on Keep editing,
// focus trap, Escape cancels, and focus returns to the editor on cancel.
export const DiscardDialog = {
  mounted() {
    this.onKeyDown = event => {
      if (event.key === "Escape") {
        event.preventDefault()
        event.stopPropagation()
        window.__factoryHarnessDiscardCancelled = true
        this.pushEvent("cancel_discard", {})
        return
      }
      if (event.key !== "Tab") return
      const focusables = Array.from(this.el.querySelectorAll("button")).filter(
        button => !button.disabled && button.offsetParent !== null
      )
      if (focusables.length === 0) return
      const first = focusables[0]
      const last = focusables[focusables.length - 1]
      if (event.shiftKey) {
        if (document.activeElement === first || !this.el.contains(document.activeElement)) {
          event.preventDefault()
          last.focus()
        }
      } else if (document.activeElement === last || !this.el.contains(document.activeElement)) {
        event.preventDefault()
        first.focus()
      }
    }
    document.addEventListener("keydown", this.onKeyDown, true)
    this.cancelButton = this.el.querySelector("#discard-cancel")
    if (this.cancelButton) {
      this.onCancelClick = () => {
        window.__factoryHarnessDiscardCancelled = true
      }
      this.cancelButton.addEventListener("click", this.onCancelClick)
      this.cancelButton.focus()
    }
  },

  destroyed() {
    document.removeEventListener("keydown", this.onKeyDown, true)
    if (this.cancelButton && this.onCancelClick) {
      this.cancelButton.removeEventListener("click", this.onCancelClick)
    }
    if (window.__factoryHarnessDiscardCancelled) {
      window.__factoryHarnessDiscardCancelled = false
      window.requestAnimationFrame(() => {
        const editor = document.querySelector("#markdown-document-editor .ProseMirror")
        const textarea = document.querySelector("#spec-file-editor-textarea")
        const target = editor || textarea
        if (target) target.focus()
      })
    }
  },
}
