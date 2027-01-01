// Interactive pan/zoom & keyboard controller for the Screen Connection Map.
// Strict CSP: zero innerHTML, zero eval, dynamic transforms via SVG/CSSOM only.

export function clampScale(scale) {
  const value = Number(scale)
  if (!Number.isFinite(value)) return 1
  return Math.min(2.25, Math.max(0.45, Math.round(value * 100) / 100))
}

export function computeFitTransform(viewportW, viewportH, canvasW, canvasH, padding = 24) {
  if (!viewportW || !viewportH || !canvasW || !canvasH) {
    return {scale: 1, x: 0, y: 0}
  }
  const availW = Math.max(viewportW - padding * 2, 120)
  const availH = Math.max(viewportH - padding * 2, 120)
  const raw = Math.min(availW / canvasW, availH / canvasH, 1)
  const scale = clampScale(raw)
  const x = Math.round((viewportW - canvasW * scale) / 2)
  const y = Math.round(Math.max(padding, (viewportH - canvasH * scale) / 2))
  return {scale, x, y}
}

export const JourneyGraph = {
  mounted() {
    this.scale = 1
    this.tx = 0
    this.ty = 0
    this.dragging = false
    this.dragStart = null

    this.stage = this.el.querySelector("[data-journey-map-stage]")
    this.viewport = this.el.querySelector("[data-journey-map-viewport]")
    this.zoomLabel = this.el.querySelector("[data-journey-map-zoom]")

    this.canvasSize = this.currentCanvasSize()
    this.fit()

    this.onClick = event => {
      const btn = event.target.closest("[data-map-zoom]")
      if (!btn) return
      const action = btn.dataset.mapZoom
      if (action === "in") this.zoomBy(0.15)
      else if (action === "out") this.zoomBy(-0.15)
      else if (action === "reset") {
        this.scale = 1
        this.tx = 0
        this.ty = 0
        this.applyTransform()
      } else if (action === "fit") {
        this.fit()
      }
    }

    this.onPointerDown = event => {
      if (event.button !== 0) return
      if (event.target.closest("[data-map-node], [data-map-edge], button, a, input, select")) return
      this.dragging = true
      this.dragStart = {x: event.clientX - this.tx, y: event.clientY - this.ty}
      this.viewport?.setPointerCapture?.(event.pointerId)
    }

    this.onPointerMove = event => {
      if (!this.dragging || !this.dragStart) return
      this.tx = Math.round(event.clientX - this.dragStart.x)
      this.ty = Math.round(event.clientY - this.dragStart.y)
      this.applyTransform()
    }

    this.onPointerUp = () => {
      this.dragging = false
      this.dragStart = null
    }

    this.onWheel = event => {
      if (!event.ctrlKey && !event.metaKey) return
      event.preventDefault()
      const delta = event.deltaY < 0 ? 0.1 : -0.1
      this.zoomBy(delta)
    }

    this.onKeyDown = event => {
      if (event.target.closest("input, textarea, select")) return
      if (event.key === "Enter" || event.key === " ") {
        const node = event.target.closest("[data-map-node]")
        if (node) {
          event.preventDefault()
          this.pushEvent("select_map_surface", {surface_id: node.dataset.mapNode})
          return
        }
        const edge = event.target.closest("[data-map-edge]")
        if (edge) {
          event.preventDefault()
          this.pushEvent("select_map_edge", {edge_key: edge.dataset.mapEdge})
          return
        }
      }
      if (event.key === "Escape") {
        this.pushEvent("clear_map_selection", {})
      } else if (event.key === "=" || event.key === "+") {
        event.preventDefault()
        this.zoomBy(0.15)
      } else if (event.key === "-") {
        event.preventDefault()
        this.zoomBy(-0.15)
      } else if (event.key === "0") {
        event.preventDefault()
        this.fit()
      }
    }

    this.el.addEventListener("click", this.onClick)
    this.viewport?.addEventListener("pointerdown", this.onPointerDown)
    window.addEventListener("pointermove", this.onPointerMove)
    window.addEventListener("pointerup", this.onPointerUp)
    this.viewport?.addEventListener("wheel", this.onWheel, {passive: false})
    this.el.addEventListener("keydown", this.onKeyDown)
  },

  updated() {
    this.stage = this.el.querySelector("[data-journey-map-stage]")
    this.viewport = this.el.querySelector("[data-journey-map-viewport]")
    this.zoomLabel = this.el.querySelector("[data-journey-map-zoom]")
    const size = this.currentCanvasSize()
    if (size !== this.canvasSize) this.fit()
    else this.applyTransform()
    this.canvasSize = size
  },

  currentCanvasSize() {
    return this.stage ? [this.stage.dataset.canvasWidth, this.stage.dataset.canvasHeight].join("x") : null
  },

  destroyed() {
    this.el.removeEventListener("click", this.onClick)
    this.viewport?.removeEventListener("pointerdown", this.onPointerDown)
    window.removeEventListener("pointermove", this.onPointerMove)
    window.removeEventListener("pointerup", this.onPointerUp)
    this.viewport?.removeEventListener("wheel", this.onWheel)
    this.el.removeEventListener("keydown", this.onKeyDown)
  },

  zoomBy(delta) {
    this.scale = clampScale(this.scale + delta)
    this.applyTransform()
  },

  fit() {
    if (!this.viewport || !this.stage) return
    const rect = this.viewport.getBoundingClientRect()
    const cw = Number(this.stage.dataset.canvasWidth || 0)
    const ch = Number(this.stage.dataset.canvasHeight || 0)
    if (!rect.width || !rect.height || !cw || !ch) return
    const next = computeFitTransform(rect.width, rect.height, cw, ch)
    this.scale = next.scale
    this.tx = next.x
    this.ty = next.y
    this.applyTransform()
  },

  applyTransform() {
    if (this.stage) {
      this.stage.style.setProperty(
        "transform",
        `translate(${this.tx}px, ${this.ty}px) scale(${this.scale})`
      )
    }
    if (this.zoomLabel) {
      this.zoomLabel.textContent = `${Math.round(this.scale * 100)}%`
    }
  },
}
