import {Socket} from "phoenix"

const REMOTE = Symbol("remote document")
const SEED = Symbol("document seed")
const colors = ["#2864b3", "#8a4caa", "#a34238", "#28785d", "#956203", "#087588"]

function asBuffer(bytes) {
  return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength)
}

export class DocumentCollaboration {
  constructor(hook, vendor) {
    this.hook = hook
    this.vendor = vendor
    this.document = new vendor.Y.Doc()
    this.awareness = new vendor.Awareness(this.document)
    this.topic = hook.el.dataset.syncTopic
    this.socket = new Socket("/socket/document")
    this.channel = this.socket.channel(hook.el.dataset.syncTopic, {ticket: hook.el.dataset.syncTicket})
    this.writable = false
    this.settleTimer = null
    this.diskHash = null
    this.diskMarkdown = null
    this.pendingDisk = null
    this.initialized = false
    this.dirty = false
  }

  open() {
    const {Y, applyAwarenessUpdate, encodeAwarenessUpdate} = this.vendor
    const {channel, document, awareness} = this

    for (const event of ["doc:update", "doc:checkpoint", "doc:sync"]) {
      channel.on(event, bytes => {
        if (bytes instanceof ArrayBuffer) Y.applyUpdate(document, new Uint8Array(bytes), REMOTE)
      })
    }

    channel.on("doc:request", vector => {
      if (this.writable && vector instanceof ArrayBuffer) {
        this.pushBinary("doc:sync", Y.encodeStateAsUpdate(document, new Uint8Array(vector)))
      }
    })
    channel.on("doc:awareness", bytes => {
      if (bytes instanceof ArrayBuffer) applyAwarenessUpdate(awareness, new Uint8Array(bytes), REMOTE)
    })
    channel.on("doc:connected", () => this.requestState())
    channel.on("doc:disk", state => this.applyDisk(state))
    channel.onError(() => this.status("Shared editor reconnecting"))
    document.on("update", (bytes, origin) => {
      if (this.writable && origin !== REMOTE && origin !== SEED) {
        this.dirty = true
        this.pushBinary("doc:update", bytes)
      }
    })
    awareness.on("update", ({added, updated, removed}, origin) => {
      if (origin !== REMOTE) this.pushBinary("doc:awareness", encodeAwarenessUpdate(awareness, [...added, ...updated, ...removed]))
    })

    this.socket.connect()
    return new Promise((resolve, reject) => {
      const timeout = setTimeout(() => reject(new Error("Shared document is unavailable")), 20_000)
      channel.on("doc:ready", state => {
        this.diskHash = state.disk_hash
        this.diskMarkdown = state.markdown
        clearTimeout(timeout)
        if (!this.initialized) {
          this.initialized = true
          resolve(state.markdown)
        } else {
          this.requestState()
          this.flush()
        }
      })
      channel.join()
        .receive("ok", ({name, user_id: id, writable}) => {
          this.writable = writable
          const color = colors[[...id].reduce((n, ch) => n + ch.charCodeAt(0), 0) % colors.length]
          this.user = {name, color}
          if (this.hook.editor) this.hook.editor.setEditable(writable)
        })
        .receive("error", () => {
          clearTimeout(timeout)
          reject(new Error("Shared document access is unavailable"))
        })
    })
  }

  async seed(schema, json, source) {
    const {Y, prosemirrorToYXmlFragment} = this.vendor
    if (this.document.getXmlFragment("default").length) return

    const bytes = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(this.hook.el.dataset.syncTopic + "\n" + source))
    if (this.document.getXmlFragment("default").length) return
    const seed = new Y.Doc()
    seed.clientID = new DataView(bytes).getUint32(0) || 1
    prosemirrorToYXmlFragment(schema.nodeFromJSON(json), seed.getXmlFragment("default"))
    Y.applyUpdate(this.document, Y.encodeStateAsUpdate(seed), SEED)
    seed.destroy()
    // Publish a newly created note even if the initial text stays unchanged.
    if (this.writable && this.hook.el.dataset.publishNewNote === "true") {
      this.pushBinary("doc:checkpoint", Y.encodeStateAsUpdate(this.document), 1024 * 1024)
    }
  }

  renderStatus(editorHost) {
    const status = window.document.createElement("p")
    status.className = "mb-2 text-xs text-muted"
    status.setAttribute("role", "status")
    this.statusElement = status
    editorHost.before(status)
    this.status(this.writable ? "" : "View access")
  }

  status(message) {
    if (this.statusElement) this.statusElement.textContent = message
  }

  scheduleSave() {
    if (!this.writable || this.pendingDisk) return
    clearTimeout(this.settleTimer)
    this.settleTimer = setTimeout(() => this.flush(), 1500)
  }

  flush() {
    if (!this.writable || !this.hook.editor || this.pendingDisk || !this.diskHash) return
    clearTimeout(this.settleTimer)
    this.settleTimer = null

    const markdown = this.hook.currentContent
    const checkpoint = this.vendor.Y.encodeStateAsUpdate(this.document)
    if (this.dirty || markdown !== this.diskMarkdown) {
      this.pushBinary("doc:checkpoint", checkpoint, 1024 * 1024)
      this.channel.push("doc:save", {markdown, disk_hash: this.diskHash})
        .receive("ok", ({disk_hash: hash}) => {
          this.diskHash = hash
          this.diskMarkdown = markdown
          this.dirty = this.hook.currentContent !== markdown
          this.status("")
        })
        .receive("error", state => {
          if (state.reason === "disk_changed") this.applyDisk(state)
          else if (state.reason === "planner_active") this.status("Wait for planning to finish before saving spec.md")
          else this.status("Shared document could not save")
        })
    }
  }

  applyDisk({markdown, disk_hash: hash}) {
    if (!this.hook.editor || typeof markdown !== "string" || hash === this.diskHash) return
    if (this.dirty && this.hook.currentContent !== this.diskMarkdown) {
      this.pendingDisk = {markdown, hash}
      const bytes = this.vendor.Y.encodeStateAsUpdate(this.document)
      this.pushBinary("doc:checkpoint", bytes, 1024 * 1024)
      this.channel.push("doc:conflict", {markdown})
        .receive("ok", ({filename}) => {
          this.diskHash = hash
          this.diskMarkdown = markdown
          this.pendingDisk = null
          this.status(`Disk edits saved to ${filename}. Save to write the shared version.`)
        })
        .receive("error", () => this.status("Markdown changed on disk. Copy your edits before closing."))
      return
    }

    this.diskMarkdown = markdown
    this.diskHash = hash
    const next = this.hook.md.openMarkdown(markdown)
    const {state, view} = this.hook.editor
    const desired = state.schema.nodeFromJSON(this.hook.editorDocFor(next))
    const start = state.doc.content.findDiffStart(desired.content)
    this.hook.model = next

    if (start !== null && this.writable) {
      const end = state.doc.content.findDiffEnd(desired.content)
      const suffix = Math.max(0, start - Math.min(end.a, end.b))
      const from = Math.min(start, end.a, end.b)
      const to = end.a + suffix
      const endOfReplacement = end.b + suffix
      view.dispatch(state.tr.replaceRange(from, to, desired.slice(from, endOfReplacement))
        .setMeta("origin", "planner"))
    }
  }

  requestState() {
    this.pushBinary("doc:request", this.vendor.Y.encodeStateVector(this.document))
    if (this.awareness.getLocalState()) {
      this.pushBinary("doc:awareness", this.vendor.encodeAwarenessUpdate(this.awareness, [this.document.clientID]))
    }
  }

  pushBinary(event, bytes, max = 250 * 1024) {
    if (bytes.byteLength > max) {
      this.status("This document update is too large to share")
      return
    }
    if (this.channel.isJoined()) this.channel.push(event, asBuffer(bytes))
  }

  close() {
    this.flush()
    clearTimeout(this.settleTimer)
    this.awareness.setLocalState(null)
    this.channel.leave()
    this.socket.disconnect()
    this.document.destroy()
  }
}
