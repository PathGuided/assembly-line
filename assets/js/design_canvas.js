const cards = el => Array.from(el.querySelectorAll("[data-card]"))
const arrows = ["ArrowLeft", "ArrowUp", "ArrowRight", "ArrowDown"]

// Draw in grid-local coordinates so scrolling never moves a link off its card.
function draw(grid) {
  if (!grid) return
  const nodes = new Map(cards(grid).map(c => [c.dataset.card,c]))
  for (const edge of grid.querySelectorAll("[data-from][data-to]")) {
    const a = nodes.get(edge.dataset.from), b = nodes.get(edge.dataset.to)
    if (!a || !b) continue
    const dx = Math.sign(b.offsetLeft - a.offsetLeft)
    const dy = dx ? 0 : Math.sign(b.offsetTop - a.offsetTop)
    const x = a.offsetLeft + (1 + dx) * a.offsetWidth / 2
    const y = a.offsetTop + (1 + dy) * a.offsetHeight / 2
    const endX = b.offsetLeft + (1 - dx) * b.offsetWidth / 2
    const endY = b.offsetTop + (1 - dy) * b.offsetHeight / 2
    edge.setAttribute("d", "M" + x + " " + y + "L" + endX + " " + endY)
  }
}

export const DesignCanvas = {
  mounted() {
    if (this.el.dataset.compact === "true") return
    this.abort = new AbortController()
    const {signal} = this.abort
    const emit = (name, params = {}) => this.pushEventTo(this.el, name, params)
    const editable = this.el.dataset.editable === "true"
    if (editable) window.addEventListener("focus", () => this.pushEvent("studio_observe", {}), {signal})
    const reorder = (from, to) => emit("order", {from, to})
    this.el.addEventListener("click", e => {
      const card = e.target.closest("[data-card]")
      if (editable && card && e.shiftKey && !e.target.matches("input")) {
        e.stopImmediatePropagation()
        e.preventDefault()
        emit("select", {id: card.dataset.card})
      }
    }, {signal, capture:true})
    this.el.addEventListener("dragstart", e => {
      this.drag = e.target.closest("[data-card]")?.dataset.card
      if (this.drag) e.dataTransfer.setData("text/plain", this.drag)
    }, {signal})
    this.el.addEventListener("dragover", e => { if (this.drag) e.preventDefault() }, {signal})
    this.el.addEventListener("drop", e => {
      const target = e.target.closest("[data-card]")
      if (editable && this.drag && target) {
        e.preventDefault()
        reorder(this.drag, target.dataset.card)
      }
    }, {signal})
    this.el.addEventListener("dragend", () => {this.drag = null}, {signal})
    window.addEventListener("keydown", e => {
      if (e.defaultPrevented || e.metaKey || e.ctrlKey || e.target.closest("input,textarea,select,[contenteditable=true]")) return
      const modal = document.querySelector('[role="dialog"]')
      if (modal && !this.el.contains(modal)) return
      if (e.key === "Escape") emit("design_escape")
      else if (e.key === "?") emit("shortcuts")
      else if (arrows.includes(e.key) && !modal) {
        if (this.el.dataset.focus) {
          if (this.el.dataset.mode !== "view" || !["ArrowLeft","ArrowRight"].includes(e.key)) return
          emit("step", {step: e.key === "ArrowLeft" ? "previous" : "next"})
        } else {
          const all = cards(this.el)
          const card = e.target.closest("[data-card]")
          if (!card) return
          const cols = all.filter(c => c.offsetTop === all[0].offsetTop).length
          const to = all[all.indexOf(card) + [-1,-cols,1,cols][arrows.indexOf(e.key)]]
          if (!to) return
          if (editable && e.altKey) reorder(card.dataset.card, to.dataset.card)
          else to.querySelector(".studio-open")?.focus()
        }
      } else return
      e.preventDefault()
    }, {signal})
    this.resize = new ResizeObserver(() => draw(this.grid))
    this.updated()
  },
  updated() {
    if (!this.resize) return
    const grid = this.el.querySelector(".studio-grid")
    if (grid !== this.grid) {
      this.resize.disconnect()
      this.grid = grid
      if (grid) this.resize.observe(grid)
    }
    draw(grid)
  },
  destroyed() {
    this.abort?.abort()
    this.resize?.disconnect()
  }
}
