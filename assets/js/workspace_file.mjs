import * as cm from "../vendor/codemirror.mjs"

export function language(path) {
  const filename = path.split("/").pop().toLowerCase()
  const suffix = filename.split(".").pop()
  const stream = mode => cm.StreamLanguage.define(mode)
  switch (suffix) {
    case "js": case "mjs": case "cjs": case "jsx": return cm.javascript({jsx: true})
    case "ts": case "mts": case "cts": case "tsx": return cm.javascript({typescript: true, jsx: suffix === "tsx"})
    case "json": case "jsonc": case "jsonl": return cm.json()
    case "yml": case "yaml": return cm.yaml()
    case "toml": return stream(cm.toml)
    case "css": case "scss": return cm.css()
    case "htm": case "html": case "heex": case "eex": case "vue": case "svelte": return cm.html()
    case "xml": case "svg": return cm.xml()
    case "ex": case "exs": return cm.elixir()
    case "erl": case "hrl": return stream(cm.erlang)
    case "md": case "markdown": case "mdown": return cm.markdown()
    case "rs": return cm.rust()
    case "go": return cm.go()
    case "py": case "pyi": return cm.python()
    case "rb": case "gemfile": case "rakefile": return stream(cm.ruby)
    case "sh": case "zsh": case "bash": return stream(cm.shell)
    case "dockerfile": return stream(cm.dockerFile)
    case "java": return cm.java()
    case "php": return cm.php()
    case "sql": return cm.sql()
    case "c": case "cc": case "cpp": case "cxx": case "h": case "hpp": return cm.cpp()
    case "cs": return stream(cm.csharp)
    case "kt": case "kts": return stream(cm.kotlin)
    case "scala": return stream(cm.scala)
    case "swift": return stream(cm.swift)
    case "m": case "mm": return stream(cm.objectiveC)
    case "dart": return stream(cm.dart)
    case "lua": return stream(cm.lua)
    case "diff": case "patch": return stream(cm.diff)
    default: return []
  }
}

// CodeMirror measures a line break as one character. Preserve the original
// separators on untouched lines, including in mixed LF and CRLF files.
export function lineEndings(source) {
  let breaks = source.match(/\r\n?|\n/g) || []
  const original = breaks
  const preferred = breaks[0] || "\n"
  const mixed = breaks.some(value => value !== preferred)
  let initialDoc
  return {
    update({changes, startState, state}) {
      if (!mixed) return
      // CodeMirror tracks normalized text in its undo history. Restore the
      // original separators too when an edit returns to that document.
      initialDoc ??= startState.doc
      if (state.doc.eq(initialDoc)) {
        breaks = original
        return
      }
      let copied = 0
      const result = []
      changes.iterChanges((from, to, _start, _end, inserted) => {
        const first = startState.doc.lineAt(from).number - 1
        const after = startState.doc.lineAt(to).number - 1
        for (; copied < first; copied++) result.push(breaks[copied])
        for (let i = 0; i < inserted.lines - 1; i++) {
          result.push(first + i < after ? breaks[first + i] : preferred)
        }
        copied = after
      })
      breaks = result.concat(breaks.slice(copied))
    },
    serialize(doc) {
      if (!mixed) return doc.sliceString(0, doc.length, preferred)
      let index = 0
      return doc.toString().replace(/\n/g, () => breaks[index++] || preferred)
    },
  }
}

const theme = cm.EditorView.theme({
  "&": {height: "100%", color: "var(--color-ink-2)", fontSize: "13px"},
  "&.cm-focused": {outline: "none"},
  ".cm-scroller": {fontFamily: "var(--font-mono)", lineHeight: "1.65", overflow: "auto"},
  ".cm-content": {padding: "12px 0", caretColor: "var(--color-pine)"},
  ".cm-line": {padding: "0 12px"},
  ".cm-gutters": {color: "var(--color-muted)", backgroundColor: "var(--color-canvas)", borderRight: "1px solid var(--color-border)"},
  ".cm-lineNumbers .cm-gutterElement": {padding: "0 10px"},
  ".cm-activeLineGutter, .cm-activeLine, .cm-reference": {backgroundColor: "var(--color-pine-bg)"},
  ".cm-reference": {boxShadow: "inset 2px 0 var(--color-pine)"},
})

// The template is inert. Strip navigation and executable elements before
// handing the result to a separate, scriptless, opaque-origin iframe.
function previewDocument(source) {
  const template = document.createElement("template")
  template.innerHTML = source
  template.content.querySelectorAll("script,meta,base,link,iframe,object,embed,frame,template,animate,set,foreignObject").forEach(el => el.remove())
  for (const el of template.content.querySelectorAll("*")) {
    for (const name of el.getAttributeNames()) {
      if (/^(xlink:)?href$/i.test(name) && el.getAttribute(name).startsWith("#")) continue
      if (/^(on|href$|xlink:href$|action$|formaction$|ping$|target$)/i.test(name)) el.removeAttribute(name)
    }
  }
  const policy = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; base-uri 'none'; form-action 'none'"
  return '<!doctype html><meta http-equiv="Content-Security-Policy" content="' + policy + '">' + template.innerHTML
}

function mountImage(el, signal) {
  const image = el.querySelector("[data-image]")
  if (!image) return
  const label = el.querySelector("[data-dimensions]")
  const buttons = el.querySelectorAll("[data-zoom]")
  const actual = el.querySelector('[data-zoom="actual"]')
  const update = () => {
    if (!image.naturalWidth) return
    label.textContent = image.naturalWidth + " × " + image.naturalHeight + " px"
    const percent = Math.round(image.width / image.naturalWidth * 100)
    actual.textContent = percent + "%"
    actual.setAttribute("aria-label", "Zoom to actual size. Current zoom " + percent + "%")
  }
  const observer = new ResizeObserver(update)
  observer.observe(image)
  signal.addEventListener("abort", () => observer.disconnect(), {once: true})
  const failed = () => {
    label.textContent = "Image could not be decoded."
    buttons.forEach(button => { button.disabled = true })
    image.hidden = true
  }
  image.addEventListener("error", failed, {signal})
  if (image.complete && !image.naturalWidth) failed()
  for (const button of buttons) {
    button.addEventListener("click", () => {
      const mode = button.dataset.zoom
      const width = mode === "actual" ? image.naturalWidth : image.width * (mode === "in" ? 1.25 : 0.8)
      image.style.maxWidth = mode === "fit" ? "100%" : "none"
      image.style.width = mode === "fit" ? "" : Math.min(32768, Math.max(1, width)) + "px"
    }, {signal})
  }
}

function offerDraftDownload(name, draft) {
  // Background tabs may suppress native prompts during a reconnect.
  if (document.hidden) {
    document.addEventListener("visibilitychange", () => offerDraftDownload(name, draft), {once: true})
    return
  }
  if (!window.confirm(`The editor closed with unsaved changes to ${name}. Download a copy of your draft?`)) return
  const link = document.createElement("a")
  link.download = name + ".draft.txt"
  link.href = URL.createObjectURL(new Blob([draft], {type: "text/plain;charset=utf-8"}))
  link.click()
  setTimeout(() => URL.revokeObjectURL(link.href), 30_000)
}

export const WorkspaceFile = {
  mounted() {
    this.controller = new AbortController()
    const {signal} = this.controller
    const {el} = this
    if (el.dataset.kind !== "text") return mountImage(el, signal)

    const source = JSON.parse(el.dataset.content)
    const editing = el.dataset.editing === "true"
    const line = el.querySelector("[data-go]")
    const total = el.querySelector("[data-total]")
    const rendered = el.querySelector("[data-rendered]")
    const parent = el.querySelector("[data-source]")
    const mobilePreview = el.querySelector("[data-draft-preview]")
    const endings = lineEndings(source)
    const target = Number(el.dataset.target)
    const version = Number(el.dataset.version)
    const payload = () => ({content: endings.serialize(this.view.state.doc), version})
    const flush = () => {
      if (!this.pending) return
      clearTimeout(this.pending)
      this.pending = null
      this.pushEventTo(target, "file_draft", payload())
    }
    const access = new cm.Compartment()
    const editable = enabled => [cm.EditorState.readOnly.of(!enabled), cm.EditorView.editable.of(enabled)]
    const save = async () => {
      if (!editing || this.saving) return
      const button = document.getElementById("file-save")
      if (!button?.getClientRects().length || !parent.getClientRects().length) return
      const reviewed = button.dataset.reviewed
      if (reviewed && !window.confirm("Replace the version on disk with your draft?")) return
      flush()
      // A successful save replaces this hook. Lock the editor until the reply
      // so keystrokes after the submitted snapshot cannot be silently lost.
      this.saving = true
      this.view.dispatch({effects: access.reconfigure(editable(false))})
      try {
        await this.pushEventTo(target, "file_save", {...payload(), reviewed})
      } finally {
        this.saving = false
        if (!signal.aborted) this.view.dispatch({effects: access.reconfigure(editable(true))})
      }
    }
    const status = state => {
      line.max = state.doc.lines
      if (document.activeElement !== line) line.value = state.doc.lineAt(state.selection.main.head).number
      total.textContent = "of " + state.doc.lines
    }
    const change = update => {
      if (update.selectionSet || update.docChanged) status(update.state)
      if (!editing || !update.docChanged) return
      endings.update(update)
      clearTimeout(this.pending)
      this.pending = setTimeout(flush, 150)
    }

    const first = Number(el.dataset.line)
    const last = Number(el.dataset.last) || first
    const reference = cm.Decoration.line({class: "cm-reference"})
    this.view = new cm.EditorView({
      parent, doc: source,
      extensions: [
        theme, cm.lineNumbers(), cm.highlightActiveLineGutter(), cm.highlightActiveLine(), language(el.dataset.path),
        access.of(editable(editing)),
        cm.EditorView.contentAttributes.of({tabindex: "0", "aria-label": el.dataset.path, spellcheck: "false"}),
        cm.syntaxHighlighting(cm.defaultHighlightStyle), cm.bracketMatching(),
        cm.EditorView.updateListener.of(change), cm.keymap.of(cm.searchKeymap),
        editing
          ? [cm.history(), cm.keymap.of([...cm.defaultKeymap, ...cm.historyKeymap])]
          : cm.placeholder("This file is empty."),
        !editing && first ? cm.EditorView.decorations.of(view => {
          const doc = view.state.doc
          const from = Math.max(first, doc.lineAt(view.viewport.from).number)
          const to = Math.min(last, doc.lineAt(view.viewport.to).number)
          const marks = []
          for (let n = from; n <= to; n++) marks.push(reference.range(doc.line(n).from))
          return cm.Decoration.set(marks)
        }) : [],
      ],
    })
    if (editing && mobilePreview) {
      // LiveView leaves the editor subtree untouched. Read the current document
      // only when switching to the narrow layout, keeping undo history intact.
      const narrow = matchMedia("(width < 48rem)")
      const syncPreview = () => {
        if (narrow.matches) mobilePreview.textContent = this.view.state.doc.toString()
      }
      narrow.addEventListener("change", syncPreview, {signal})
      syncPreview()
    }
    const show = mode => {
      const preview = mode === "preview"
      parent.hidden = preview
      el.querySelector("[data-navigation]").hidden = preview
      for (const button of el.querySelectorAll("[data-mode]")) {
        button.setAttribute("aria-pressed", String(button.dataset.mode === mode))
      }
      if (rendered) {
        rendered.hidden = !preview
        if (preview && el.dataset.preview === "sandbox" && !rendered.srcdoc) {
          rendered.srcdoc = previewDocument(source)
        }
      }
      if (!preview) this.view.requestMeasure()
    }
    const go = (number, focus) => {
      const doc = this.view.state.doc
      const n = Math.min(doc.lines, Math.max(1, Math.trunc(number) || 1))
      const anchor = doc.line(n).from
      this.view.dispatch({selection: {anchor}, effects: cm.EditorView.scrollIntoView(anchor, {y: "center"})})
      line.value = n
      if (focus) this.view.focus()
    }

    status(this.view.state)
    show(el.dataset.preview === "markdown" && !first ? "preview" : "source")
    if (first || editing) go(first, editing)
    el.addEventListener("click", event => {
      const mode = event.target.closest("[data-mode]")
      if (mode) show(mode.dataset.mode)
      if (event.target.closest("[data-jump]")) go(line.valueAsNumber, true)
    }, {signal})
    el.addEventListener("keydown", event => {
      if (event.target === line && event.key === "Enter") {
        event.preventDefault()
        go(line.valueAsNumber, true)
      }
      if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === "g" && !parent.hidden) {
        event.preventDefault()
        line.focus()
        line.select()
      }
    }, {signal, capture: true})

    if (!editing) return
    const browser = el.closest(".workspace-browser")
    this.recoverDraft = () => {
      // Save and Discard replace the reader inside the same browser. A
      // LiveView remount can remove the entire browser without beforeunload.
      if (browser?.isConnected) return
      const draft = payload().content
      if (draft === source) return
      const name = el.dataset.path.split("/").pop()
      offerDraftDownload(name, draft)
    }
    document.addEventListener("click", event => {
      if (!el.contains(event.target)) flush()
      if (event.target.closest("#file-save")) save()
    }, {signal, capture: true})
    document.addEventListener("keydown", event => {
      if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === "s" && el.getClientRects().length) {
        event.preventDefault()
        save()
      }
    }, {signal, capture: true})
    el.addEventListener("focusout", flush, {signal})
    window.addEventListener("beforeunload", event => {
      if (endings.serialize(this.view.state.doc) !== source || this.pending) {
        event.preventDefault()
        event.returnValue = ""
      }
    }, {signal})
  },

  destroyed() {
    this.controller.abort()
    clearTimeout(this.pending)
    this.recoverDraft?.()
    this.view?.destroy()
  },
}
