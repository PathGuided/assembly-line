// Resizable workspace sidebars. Width limits live in CSS on the sidebar
// elements; this module only reads the resolved limits from computed style.

const SIDES = {
  left: {
    sidebarId: "left-sidebar",
    separatorId: "left-sidebar-separator",
    variable: "--left-sidebar-width",
    storageKey: "factory-harness-ui:left-sidebar-width",
  },
  right: {
    sidebarId: "right-sidebar",
    separatorId: "right-sidebar-separator",
    variable: "--right-sidebar-width",
    storageKey: "factory-harness-ui:right-sidebar-width",
  },
}

const ARROW_STEP = 16
const RESIZE_KEYS = ["ArrowLeft", "ArrowRight", "Home", "End"]

let activeDrag = null

function rootElement() {
  return document.documentElement
}

function isValidSavedWidth(value) {
  if (typeof value !== "string") return false
  if (!/^[1-9][0-9]*$/.test(value)) return false
  return Number.isSafeInteger(Number(value))
}

function readSavedWidth(key) {
  try {
    return window.localStorage.getItem(key)
  } catch (_error) {
    return null
  }
}

function writeSavedWidth(key, value) {
  try {
    window.localStorage.setItem(key, value)
    return true
  } catch (_error) {
    return false
  }
}

function restoreSavedWidths() {
  const root = rootElement()
  if (!root) return

  for (const config of Object.values(SIDES)) {
    const saved = readSavedWidth(config.storageKey)

    if (isValidSavedWidth(saved)) {
      root.style.setProperty(config.variable, `${saved}px`)
    } else {
      root.style.removeProperty(config.variable)
    }
  }
}

function previousProperty(side) {
  const value = rootElement().style.getPropertyValue(SIDES[side].variable)
  return value ? value.trim() : null
}

function restoreProperty(side, previous) {
  const root = rootElement()
  if (previous === null) {
    root.style.removeProperty(SIDES[side].variable)
  } else {
    root.style.setProperty(SIDES[side].variable, previous)
  }
}

function applyWidth(side, width) {
  rootElement().style.setProperty(SIDES[side].variable, `${Math.round(width)}px`)
}

function sidebarFor(side) {
  return document.getElementById(SIDES[side].sidebarId)
}

function separatorFor(side) {
  return document.getElementById(SIDES[side].separatorId)
}

function renderedWidth(sidebar) {
  return Math.round(sidebar.getBoundingClientRect().width)
}

function readLimits(sidebar) {
  const style = window.getComputedStyle(sidebar)
  const rawMin = Number.parseFloat(style.minWidth)
  const rawMax = Number.parseFloat(style.maxWidth)
  const min = Number.isFinite(rawMin) ? Math.round(rawMin) : 0
  const max = Number.isFinite(rawMax) ? Math.round(rawMax) : Number.MAX_SAFE_INTEGER

  return max < min ? {min, max: min} : {min, max}
}

function clampWidth(width, min, max) {
  return Math.min(Math.max(width, min), max)
}

function refreshSeparator(side) {
  const separator = separatorFor(side)
  const sidebar = sidebarFor(side)
  if (!separator || !sidebar) return

  const width = renderedWidth(sidebar)
  const {min, max} = readLimits(sidebar)

  separator.setAttribute("aria-valuenow", String(width))
  separator.setAttribute("aria-valuemin", String(min))
  separator.setAttribute("aria-valuemax", String(max))
}

function refreshAllSeparators() {
  refreshSeparator("left")
  refreshSeparator("right")
}

function sideForElement(element) {
  const controls = element.getAttribute("aria-controls")
  if (controls === SIDES.left.sidebarId) return "left"
  if (controls === SIDES.right.sidebarId) return "right"

  if (element.id === SIDES.left.separatorId) return "left"
  if (element.id === SIDES.right.separatorId) return "right"

  const dataSide = element.dataset ? element.dataset.side : null
  return dataSide && SIDES[dataSide] ? dataSide : null
}

function finishInteraction(side, startWidth, previous, newWidth) {
  if (newWidth !== startWidth) {
    applyWidth(side, newWidth)
    writeSavedWidth(SIDES[side].storageKey, String(newWidth))
  } else {
    restoreProperty(side, previous)
  }

  refreshAllSeparators()
}

function cleanupDrag(drag) {
  if (activeDrag === drag) activeDrag = null

  window.removeEventListener("pointermove", onPointerMove)
  window.removeEventListener("pointerup", onPointerUp)
  window.removeEventListener("pointercancel", onPointerCancel)
  drag.separator.removeEventListener("lostpointercapture", onLostPointerCapture)
  drag.separator.classList.remove("is-dragging")
  rootElement().classList.remove("pane-resizing")

  try {
    if (
      drag.separator.hasPointerCapture &&
      drag.separator.hasPointerCapture(drag.pointerId)
    ) {
      drag.separator.releasePointerCapture(drag.pointerId)
    }
  } catch (_error) {
    // The separator may already be detached from the document.
  }
}

function cancelDrag() {
  const drag = activeDrag
  if (!drag) return

  const {side, previous} = drag
  cleanupDrag(drag)
  restoreProperty(side, previous)
  refreshAllSeparators()
}

function finishDrag() {
  const drag = activeDrag
  if (!drag) return

  const sidebar = sidebarFor(drag.side)
  const {side, startWidth, previous} = drag
  const newWidth = sidebar ? renderedWidth(sidebar) : startWidth

  cleanupDrag(drag)
  finishInteraction(side, startWidth, previous, newWidth)
}

function onPointerMove(event) {
  if (!activeDrag || event.pointerId !== activeDrag.pointerId) return

  if (!activeDrag.separator.isConnected) {
    cancelDrag()
    return
  }

  const sidebar = sidebarFor(activeDrag.side)
  if (!sidebar) {
    cancelDrag()
    return
  }

  const delta = event.clientX - activeDrag.startX
  const rawWidth =
    activeDrag.side === "left"
      ? activeDrag.startWidth + delta
      : activeDrag.startWidth - delta
  const {min, max} = readLimits(sidebar)
  const width = clampWidth(Math.round(rawWidth), min, max)

  applyWidth(activeDrag.side, width)
  refreshAllSeparators()
}

function onPointerUp(event) {
  if (!activeDrag || event.pointerId !== activeDrag.pointerId) return
  if (event.button !== 0) return

  if (!activeDrag.separator.isConnected || !sidebarFor(activeDrag.side)) {
    cancelDrag()
    return
  }

  finishDrag()
}

function onPointerCancel(event) {
  if (!activeDrag || event.pointerId !== activeDrag.pointerId) return
  cancelDrag()
}

function onLostPointerCapture(event) {
  if (!activeDrag) return
  if (activeDrag.separator !== event.target) return
  if (event.pointerId !== activeDrag.pointerId) return
  cancelDrag()
}

function startDrag(separator, side, event) {
  const sidebar = sidebarFor(side)
  if (!sidebar) return

  activeDrag = {
    separator,
    side,
    pointerId: event.pointerId,
    startX: event.clientX,
    startWidth: renderedWidth(sidebar),
    previous: previousProperty(side),
  }

  rootElement().classList.add("pane-resizing")
  separator.classList.add("is-dragging")

  try {
    separator.setPointerCapture(event.pointerId)
  } catch (_error) {
    // Synthetic pointers may not support capture; window listeners still work.
  }

  window.addEventListener("pointermove", onPointerMove)
  window.addEventListener("pointerup", onPointerUp)
  window.addEventListener("pointercancel", onPointerCancel)
  separator.addEventListener("lostpointercapture", onLostPointerCapture)

  refreshAllSeparators()
}

function performKeyResize(side, key) {
  const sidebar = sidebarFor(side)
  if (!sidebar) return

  const startWidth = renderedWidth(sidebar)
  const {min, max} = readLimits(sidebar)
  let target

  if (key === "Home") {
    target = min
  } else if (key === "End") {
    target = max
  } else {
    const boundaryDelta = key === "ArrowLeft" ? -ARROW_STEP : ARROW_STEP
    const widthDelta = side === "left" ? boundaryDelta : -boundaryDelta
    target = startWidth + widthDelta
  }

  target = clampWidth(Math.round(target), min, max)

  const previous = previousProperty(side)
  applyWidth(side, target)
  const newWidth = renderedWidth(sidebar)
  finishInteraction(side, startWidth, previous, newWidth)
}

export const PaneResizer = {
  mounted() {
    this.side = sideForElement(this.el)
    if (!this.side) return

    this.handlePointerDown = (event) => {
      if (event.button !== 0 || event.isPrimary === false) return
      if (activeDrag) return
      if (!sidebarFor(this.side)) return

      startDrag(this.el, this.side, event)
    }

    this.handleKeydown = (event) => {
      if (event.shiftKey || event.ctrlKey || event.altKey || event.metaKey) return
      if (!RESIZE_KEYS.includes(event.key)) return

      event.preventDefault()
      if (activeDrag) return

      performKeyResize(this.side, event.key)
    }

    this.el.addEventListener("pointerdown", this.handlePointerDown)
    this.el.addEventListener("keydown", this.handleKeydown)

    refreshSeparator(this.side)
  },

  updated() {
    if (this.side) refreshSeparator(this.side)
  },

  destroyed() {
    if (this.handlePointerDown) {
      this.el.removeEventListener("pointerdown", this.handlePointerDown)
    }
    if (this.handleKeydown) {
      this.el.removeEventListener("keydown", this.handleKeydown)
    }
    if (activeDrag && activeDrag.separator === this.el) {
      cancelDrag()
    }
  },
}

restoreSavedWidths()

window.addEventListener("resize", () => {
  refreshAllSeparators()
})
