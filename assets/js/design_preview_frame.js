import {frameMessage} from "./design_element_chips.js"
import {initSketch} from "./design_sketch.js"
import {installScrub, dismissTool} from "./design_visual_edit.js"

const frames = new WeakMap()
const activeFrame = tools => {
  const frame = document.querySelector('.ds-preview[data-tools="' + CSS.escape(tools.id) + '"]')
  return frames.get(frame)
}

function layout(box) {
  const iframe = box.querySelector("iframe")
  if (!iframe || !box.clientWidth || !box.clientHeight) return
  const width = Number(box.dataset.width) || 1440
  const scale = Math.min(1, box.clientWidth / width)
  iframe.style.setProperty("width", width + "px")
  iframe.style.setProperty("height", Math.ceil(box.clientHeight / scale) + "px")
  iframe.style.setProperty("transform", "scale(" + scale + ")")
  const left = (box.clientWidth - scale * width) / 2
  iframe.style.setProperty("left", left + "px")
  const svg = box.querySelector(".ds-sketch")
  svg?.style.setProperty("width", width * scale + "px")
  svg?.style.setProperty("left", left + "px")
}

export const DesignPreviewFrame = {
  mounted() {
    const box = this.el
    frames.set(box, this)
    this.abort = new AbortController()
    const {signal} = this.abort
    this.controls = () => document.getElementById(box.dataset.tools)
    this.iframe = () => box.querySelector("iframe")
    this.mode = () => box.dataset.play === "true" ? "play" : this.controls()?.dataset.mode || "view"
    this.post = (kind, path) => {
      // An opaque sandbox requires '*' on SEND. Only public preview metadata
      // and element paths cross this boundary. Received messages are pinned.
      this.iframe()?.contentWindow?.postMessage({kind, path, mode: this.mode(),
        pulse: box.dataset.pulse === "true", digest: box.dataset.digest,
        version: 1, generation: this.generation}, "*")
    }
    this.load = () => {
      this.generation = crypto.randomUUID().replaceAll("-", "")
      this.post("init")
      const path = this.controls()?.dataset.selection
      if (this.mode() === "edit" && path) this.post("focus", JSON.parse(path))
      layout(box)
    }
    this.sync = () => {
      const svg = box.querySelector(".ds-sketch")
      if (this.svg !== svg) {
        this.svg = svg
        this.sketch = svg && initSketch(svg, this.controls, signal)
      }
      if (svg) svg.classList.toggle("is-drawing", this.mode() === "sketch")
      const key = this.iframe()?.src + ":" + box.dataset.digest + ":" + box.dataset.width
      if (key !== this.key) {
        this.key = key
        this.sketch?.clear()
        this.load()
      } else {
        this.post("mode")
        layout(box)
      }
    }
    box.addEventListener("load", e => { if (e.target === this.iframe()) this.load() }, {capture:true, signal})
    window.addEventListener("message", e => {
      const tools = this.controls()
      if (!tools) return
      const msg = frameMessage(e, this.iframe()?.contentWindow, box.dataset.digest, this.generation)
      if (!msg) return
      if (msg.kind === "escape") {
        if (!dismissTool(tools)) this.pushEventTo(box, "design_escape", {})
        return
      }
      if (this.mode() === "play" && msg.kind === "play")
        return this.pushEventTo(box, "design_flow", {screen: msg.payload.screen})
      if (this.mode() === "play" && msg.kind === "surface")
        return this.pushEventTo(box, "design_surface_flow", {
          surface: msg.payload.surface,
          seam: msg.payload.seam || "",
        })
      if (["pick","edit"].includes(this.mode()) && ["select","copy"].includes(msg.kind))
        this.pushEventTo(tools, "tool_target", {kind: msg.kind, digest: msg.digest, data: msg.payload})
    }, {signal})
    this.resize = new ResizeObserver(() => layout(box))
    this.resize.observe(box)
    this.sync()
  },
  updated() { this.sync() },
  destroyed() {
    frames.delete(this.el)
    this.abort.abort()
    this.resize.disconnect()
  }
}

function syncTools() {
  activeFrame(this.el)?.sync()
  this.el.querySelectorAll("[data-ve-swatch]").forEach(node => {
    const color = node.dataset.veSwatch
    if (CSS.supports("color", color)) node.style.setProperty("--ve-swatch", color)
  })
}

export const DesignTools = {
  mounted() {
    this.abort = new AbortController()
    const {signal} = this.abort
    const frame = () => activeFrame(this.el)
    document.addEventListener("keydown", e => {
      if (e.key === "Escape" && !e.defaultPrevented && dismissTool(this.el)) {
        e.preventDefault()
        e.stopPropagation()
      }
    }, {signal})
    installScrub(this.el, signal, (group, value) =>
      this.pushEventTo(this.el, "tool_class", {token: group + "-" + value}))
    this.el.addEventListener("click", e => {
      const node = e.target.closest("[data-tool-action]")
      if (!node) return
      const action = node.dataset.toolAction
      const current = frame()
      if (!current) return
      if (action === "select") current.post("select", JSON.parse(node.dataset.layer))
      if (action === "parent") current.post("parent")
      if (action === "clear") current.sketch?.clear()
      if (action === "undo") current.sketch?.undo()
      if (action === "attach") this.pushEventTo(this.el, "tool_sketch",
        {marks: current.sketch?.marks() || [], digest: current.el.dataset.digest})
    }, {signal})
    this.el.addEventListener("pointerover", e => {
      const layer = e.target.closest("[data-layer]")
      if (layer) frame()?.post("hover", JSON.parse(layer.dataset.layer))
    }, {signal})
    this.el.addEventListener("pointerout", e => {
      if (e.target.closest("[data-layer]")) frame()?.post("hover", null)
    }, {signal})
    syncTools.call(this)
  },
  updated: syncTools,
  destroyed() { this.abort.abort() }
}
