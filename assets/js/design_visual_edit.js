// One server edit per gesture. Intermediate ticks update the local readout.
export function scrubIndex(start, delta, length) {
  return Math.max(0, Math.min(length - 1, start + Math.trunc(delta / 8)))
}
export function installScrub(el, signal, commit) {
  let drag, frame
  const paint = () => {
    if (!drag) return
    drag.node.textContent = drag.values[drag.index]
    drag.node.setAttribute("aria-valuenow", drag.index)
  }
  const cancel = () => {
    if (!drag) return
    cancelAnimationFrame(frame)
    drag.index = drag.start
    paint()
    drag = null
  }
  el.addEventListener("pointerdown", e => {
    const node = e.target.closest("[data-scrub]")
    if (!node || !e.isPrimary || e.button !== 0) return
    const values = node.dataset.scrub.split(" ")
    const start = Number(node.dataset.start)
    node.setPointerCapture(e.pointerId)
    drag = {node, start, index:start, x:e.clientX, values}
  }, {signal})
  el.addEventListener("pointermove", e => {
    if (!drag || !e.isPrimary) return
    drag.index = scrubIndex(drag.start, e.clientX - drag.x, drag.values.length)
    cancelAnimationFrame(frame)
    frame = requestAnimationFrame(paint)
  }, {signal})
  el.addEventListener("pointerup", e => {
    if (!drag || !e.isPrimary) return
    const {node, values, start, x} = drag
    const index = scrubIndex(start, e.clientX - x, values.length)
    cancel()
    if (index !== start) commit(node.dataset.group, values[index])
  }, {signal})
  el.addEventListener("pointercancel", cancel, {signal})
  el.addEventListener("keydown", e => {
    if (drag && e.key === "Escape") {
      e.preventDefault()
      e.stopPropagation()
      return cancel()
    }
    const node = e.target.closest("[data-scrub]")
    if (!node || !["ArrowLeft", "ArrowRight"].includes(e.key)) return
    e.preventDefault()
    e.stopPropagation()
    const values = node.dataset.scrub.split(" ")
    const index = scrubIndex(Number(node.dataset.start), e.key === "ArrowLeft" ? -8 : 8, values.length)
    commit(node.dataset.group, values[index])
  }, {signal})
}

// Dismiss transient surfaces first. The canvas owns the remaining mode,
// shortcuts and focus transitions.
export function dismissTool(root) {
  for (const selector of [".dt-lightbox", "[phx-click=tool_close]", "[phx-click=tool_cancel]", ".dt-layers[open] summary"]) {
    const control = root.querySelector(selector)
    if (control) {
      control.click()
      return true
    }
  }
  return false
}
