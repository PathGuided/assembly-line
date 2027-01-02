// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//
// If you have dependencies that try to import CSS, esbuild will generate a separate `app.css` file.
// To load it, simply add a second `<link>` to your `root.html.heex` file.

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
import {DesignCanvas} from "./design_canvas.js"
import DesignSwatches from "./design_swatches.js"
import {DesignPreviewFrame, DesignTools} from "./design_preview_frame.js"
import {JourneyGraph} from "./journey_graph.js"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/factory_harness_ui"
import {MobileDrawer} from "./mobile_drawer.js"
import {WorkspaceFile} from "./workspace_file.mjs"
import {WorkspaceGuard} from "./workspace_guard"
import {PaneResizer} from "./pane_resizer"
import {RunStream} from "./run_stream"
import {ProfileImage} from "./profile_image"
import {Dictation} from "./dictation.mjs"
import {Readback} from "./readback.mjs"
import {DiscardDialog, MarkdownEditor} from "./markdown_editor"
import {ChatComposer} from "./chat_composer"
import {EmojiAutocomplete, EmojiPicker, attachTextareaEmojiAutocomplete} from "./emoji_picker"
import topbar from "../vendor/topbar"

function safeStorage(getStorage) {
  const fallback = {
    getItem: () => null,
    setItem: () => {},
    removeItem: () => {},
    clear: () => {},
    key: () => null,
    get length() {
      return 0
    },
  }

  let storage
  try {
    storage = getStorage()
  } catch (_error) {
    return fallback
  }

  if (!storage) return fallback

  return {
    getItem(key) {
      try {
        return storage.getItem(key)
      } catch (_error) {
        return null
      }
    },
    setItem(key, value) {
      try {
        storage.setItem(key, value)
      } catch (_error) {}
    },
    removeItem(key) {
      try {
        storage.removeItem(key)
      } catch (_error) {}
    },
    clear() {
      try {
        storage.clear()
      } catch (_error) {}
    },
    key(index) {
      try {
        return storage.key(index)
      } catch (_error) {
        return null
      }
    },
    get length() {
      try {
        return storage.length
      } catch (_error) {
        return 0
      }
    },
  }
}

const SearchInput = {
  mounted() {
    this.el.focus()
    this.view = this.el.closest("#search-view")
    this.navigate = event => {
      if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return
      const rows = [...this.view.querySelectorAll('#search-results button[phx-click="open_search_result"]')]
      const current = rows.indexOf(event.target)
      if (event.target !== this.el && current === -1) return
      if (event.key === "ArrowDown" && rows[current + 1]) {
        event.preventDefault()
        rows[current + 1].focus()
      } else if (event.key === "ArrowUp" && current >= 0) {
        event.preventDefault()
        ;(rows[current - 1] || this.el).focus()
      }
    }
    this.view.addEventListener("keydown", this.navigate)
  },
  destroyed() {
    this.view.removeEventListener("keydown", this.navigate)
  },
}

const CopyCheckoutPath = {
  mounted() {
    this.el.onclick = async () => {
      let copied = false
      try {
        await navigator.clipboard.writeText(this.el.dataset.copyText)
        copied = true
      } catch {
        // The checkout inspector supports manual selection when access is denied.
      }
      if (this.el.isConnected) this.pushEvent("copy_checkout_path", {copied})
    }
  },
  destroyed() { this.el.onclick = null },
}

const ProviderUsageCapsule = {
  mounted() {
    this.isOpen = false
    this.dismissed = false

    this.syncDom = () => {
      const trigger = this.el.querySelector("[data-usage-trigger]")
      if (this.isOpen) {
        this.el.dataset.open = "true"
        this.dismissed = false
        delete this.el.dataset.dismissed
      } else {
        delete this.el.dataset.open
        if (this.dismissed) {
          this.el.dataset.dismissed = "true"
        } else {
          delete this.el.dataset.dismissed
        }
      }
      if (trigger) {
        trigger.setAttribute("aria-expanded", this.isOpen ? "true" : "false")
      }
    }

    this.close = ({dismiss = false} = {}) => {
      this.isOpen = false
      if (dismiss) this.dismissed = true
      this.syncDom()
      if (this.el.contains(document.activeElement)) {
        document.activeElement.blur()
      }
    }

    this.onClick = event => {
      const trigger = event.target.closest?.("[data-usage-trigger]")
      if (trigger && this.el.contains(trigger)) {
        event.preventDefault()
        if (this.isOpen) {
          this.close({dismiss: true})
        } else {
          this.isOpen = true
          this.dismissed = false
          this.syncDom()
        }
        return
      }

      const accountsLink = event.target.closest?.("[data-usage-accounts-link]")
      if (accountsLink && this.el.contains(accountsLink)) {
        this.close({dismiss: true})
        return
      }

      if (this.isOpen && !this.el.contains(event.target)) {
        this.close()
      }
    }

    this.onKeydown = event => {
      if (event.key === "Escape" && (this.isOpen || this.el.matches(":hover, :focus-within"))) {
        this.close({dismiss: true})
      }
    }

    this.onPointerLeave = () => {
      this.dismissed = false
      delete this.el.dataset.dismissed
    }

    document.addEventListener("click", this.onClick)
    window.addEventListener("keydown", this.onKeydown)
    this.el.addEventListener("mouseleave", this.onPointerLeave)
    this.el.addEventListener("pointerleave", this.onPointerLeave)
    this.syncDom()
  },

  updated() {
    this.syncDom()
  },

  destroyed() {
    document.removeEventListener("click", this.onClick)
    window.removeEventListener("keydown", this.onKeydown)
    this.el.removeEventListener("mouseleave", this.onPointerLeave)
    this.el.removeEventListener("pointerleave", this.onPointerLeave)
  },
}

const RunComposer = {
  mounted() {
    this.input = () =>
      document.getElementById(this.el.dataset.inputId || "builder-composer-body")

    this.parseCustomEmojis = () => {
      try {
        return JSON.parse(this.el.dataset.customEmojis || "[]")
      } catch (_e) {
        return []
      }
    }

    this.customEmojis = this.parseCustomEmojis()
    this.emojiAc = attachTextareaEmojiAutocomplete({
      containerEl: this.el,
      getInput: () => this.input(),
      getCustomEmojis: () => this.customEmojis,
    })

    this.handleEvent("custom_emojis:updated", ({custom_emojis}) => {
      this.customEmojis = custom_emojis || []
    })

    this.onClick = event => {
      const btn = event.target?.closest?.("[data-run-composer-trigger]")
      if (!btn || !this.el.contains(btn)) return
      event.preventDefault()
      const token = btn.getAttribute("data-run-composer-trigger") || ""
      const field = this.input()
      if (!field) return
      const cur = field.value || ""
      const sep = cur.length > 0 && !/\s$/.test(cur) ? " " : ""
      field.value = cur + sep + token
      field.focus()
      field.setSelectionRange(field.value.length, field.value.length)
      field.dispatchEvent(new Event("input", {bubbles: true}))
    }

    this.onKeydown = event => {
      const field = this.input()
      if (!field || event.target !== field) return
      if (this.emojiAc?.handleKeydown(event)) return
      if (event.key === "Enter" && !event.shiftKey && !event.isComposing) {
        event.preventDefault()
        const form = field.closest("form")
        if (form) form.requestSubmit()
      }
    }

    this.el.addEventListener("click", this.onClick)
    this.el.addEventListener("keydown", this.onKeydown)
  },
  updated() {
    this.customEmojis = this.parseCustomEmojis()
  },
  destroyed() {
    this.el.removeEventListener("click", this.onClick)
    this.el.removeEventListener("keydown", this.onKeydown)
    this.emojiAc?.destroy()
  },
}

const MessageScroller = {
  mounted() {
    this.handleEvent("scroll_to_message", ({id}) => this.scrollToMessage(id))
    this.onGlobalKeydown = event => {
      if (event.defaultPrevented) return
      const mod = event.metaKey || event.ctrlKey
      if (mod && !event.altKey && !event.shiftKey && event.key.toLowerCase() === "k") {
        // Leave Cmd+K alone inside the rich markdown editor (where it inserts links)
        if (event.target && event.target.closest && event.target.closest(".ProseMirror")) return
        event.preventDefault()
        // Use the same guarded navigation as a click while editing a workspace file.
        const search =
          document.getElementById("topbar-search-btn") ||
          document.querySelector('#left-sidebar [phx-click="open_search"]')
        if (search) search.click()
        else this.pushEvent("open_search", {})
        return
      }
      if (mod && !event.altKey && !event.shiftKey && /^[1-9]$/.test(event.key)) {
        const idx = Number(event.key) - 1
        const tiles = document.querySelectorAll("[data-workspace-tile]")
        if (tiles[idx]) {
          event.preventDefault()
          tiles[idx].click()
        }
        return
      }
      if (event.key === "Escape") {
        if (document.getElementById("custom-emoji-modal")) {
          this.pushEvent("close_custom_emoji_modal", {})
        }
        if (document.getElementById("thread-type-filter-bar") || document.getElementById("rail-profile-popover")) {
          this.pushEvent("close_sidebar_popovers", {})
        }
        if (document.querySelector("[data-header-popover-panel]")) {
          this.pushEvent("close_header_popover", {})
        }
        if (document.getElementById("composer-roles-popover") && !document.querySelector("[id^='role-model-popover-']")) {
          this.pushEvent("close_composer_roles", {})
        }
      }
    }
    window.addEventListener("keydown", this.onGlobalKeydown)
  },
  destroyed() {
    if (this.onGlobalKeydown) window.removeEventListener("keydown", this.onGlobalKeydown)
  },
  scrollToMessage(id) {
    if (!id) return
    // Run Thread stream messages are owned by the RunStream hook, which
    // centers within the stream log without moving the surrounding channel.
    if (id.startsWith("thread-message-")) return
    requestAnimationFrame(() => {
      const el = document.getElementById(id)
      if (el) el.scrollIntoView({block: "center"})
    })
  },
}

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {
    ...colocatedHooks,
    DesignCanvas, DesignSwatches, DesignPreviewFrame, DesignTools, JourneyGraph,
    PaneResizer,
    MobileDrawer,
    WorkspaceFile,
    WorkspaceGuard,
    DiscardDialog,
    MarkdownEditor,
    ChatComposer,
    EmojiPicker,
    EmojiAutocomplete,
    RunComposer,
    SearchInput,
    CopyCheckoutPath,
    ProviderUsageCapsule,
    MessageScroller,
    RunStream,
    ProfileImage,
    Dictation,
    Readback,
  },
  localStorage: safeStorage(() => window.localStorage),
  sessionStorage: safeStorage(() => window.sessionStorage),
})

// Show progress bar on live navigation and form submits
topbar.config({barColors: {0: "#29d"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

function hasResearchDraft() {
  const page = document.getElementById("research-page")
  return page && (page.dataset.fileDirty === "true" || page.querySelector("#research-doc-edit-form.phx-change-loading"))
}

window.addEventListener("click", event => {
  if (event.defaultPrevented || event.button !== 0) return
  const action = event.target.closest?.('a[data-phx-link], [phx-click="select_file"], [phx-click="start_linked_thread"]')
  if (!action?.closest("#research-page") || !hasResearchDraft()) return
  if (action.tagName === "A" && (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey)) return
  if (!window.confirm("Discard your unsaved research changes and leave this file?")) {
    event.preventDefault()
    event.stopImmediatePropagation()
  }
}, true)

// Live navigation bypasses beforeunload. Guard both shell clicks and the
// search shortcut, including edits still in flight to the Skills LiveView.
window.addEventListener("click", event => {
  if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey) return
  const link = event.target.closest?.("#skills-page a[data-phx-link]")
  if (!link) return
  const shell = link.closest("#skills-page")
  const editing = shell.querySelector("#skill-editor-form.phx-change-loading")
  if (shell.dataset.fileDirty !== "true" && !editing) return
  if (!window.confirm("Discard unsaved skill changes and leave the editor?")) {
    event.preventDefault()
    event.stopImmediatePropagation()
  }
}, true)

// Global Cmd+K / Ctrl+K shortcut for standalone workspace LiveViews (when MessageScroller isn't mounted)
window.addEventListener("keydown", event => {
  if (event.defaultPrevented) return
  const mod = event.metaKey || event.ctrlKey
  if (mod && !event.altKey && !event.shiftKey && event.key.toLowerCase() === "k") {
    if (event.target && event.target.closest && event.target.closest(".ProseMirror")) return
    const search = document.getElementById("topbar-search-btn")
    if (search) {
      event.preventDefault()
      search.click()
    }
  }
})

// Browser exit warning while the file buffer has changes or the editor holds
// unsent edits (including when hidden by Search or another view).
window.addEventListener("beforeunload", event => {
  const shell = document.getElementById("thread-live-shell")
  const dirty =
    (shell && shell.dataset.fileDirty === "true") ||
    hasResearchDraft() ||
    window.__factoryHarnessMarkdownUnsent === true
  if (dirty) {
    event.preventDefault()
    event.returnValue = ""
    return ""
  }
})

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs()

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", _e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}

