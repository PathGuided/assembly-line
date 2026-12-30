const ink = {pine: "#08755e", terracotta: "#bb3e19", steel: "#225ab1"}
export function point(event, bounds) {
  const unit = v => Math.max(0, Math.min(1000, Math.round(v * 1000)))
  return {x: unit((event.clientX - bounds.left) / bounds.width),
    y: unit((event.clientY - bounds.top) / bounds.height)}
}

function draw(svg, mark) {
  const color = ink[mark.color]
  function shape(tag, attrs) {
    const el = document.createElementNS("http://www.w3.org/2000/svg", tag)
    const base = {stroke: color, "stroke-width": 3, "vector-effect": "non-scaling-stroke", fill: "none"}
    for (const [name, value] of Object.entries({...base, ...attrs})) el.setAttribute(name, value)
    svg.append(el)
    return el
  }
  const {tool, x, y, x1, y1, x2, y2} = mark
  if (tool === "rect") shape("rect", {x, y, width: mark.w, height: mark.h})
  if (tool === "note") {
    shape("circle", {cx: x, cy: y, r: 7, fill: color})
    shape("text", {x, y: Math.max(y - 12, 30), fill: color, "font-size": 28, stroke: "white",
      "paint-order": "stroke", "text-anchor": x > 600 ? "end" : "start"}).textContent = mark.text
  }
  if (tool === "freehand") shape("polyline", {points: mark.points.map(p => p.x + "," + p.y).join(" ")})
  if (tool === "arrow") {
    shape("line", {x1, y1, x2, y2})
    const angle = Math.atan2(y2-y1, x2-x1)
    for (const a of [angle-.55,angle+.55]) {
      shape("line", {x1:x2, y1:y2, x2:x2-22*Math.cos(a), y2:y2-22*Math.sin(a)})
    }
  }
}

export function initSketch(svg, controls, signal) {
  let marks = [], start, mark
  function render() {
    svg.replaceChildren()
    marks.forEach(m => draw(svg, m))
    if (mark) draw(svg, mark)
  }
  function update(e) {
    const {x,y} = point(e, svg.getBoundingClientRect())
    const {tool} = mark
    if (tool === "rect") Object.assign(mark, {x: Math.min(start.x,x), y: Math.min(start.y,y),
      w:Math.abs(start.x-x), h:Math.abs(start.y-y)})
    if (tool === "arrow") Object.assign(mark, {x1:start.x, y1:start.y, x2:x, y2:y})
    if (tool === "freehand") {
      if (mark.points.length >= 48) mark.points = mark.points.filter((_,i) => i%2 === 0)
      mark.points.push({x,y})
    }
    render()
  }
  svg.addEventListener("pointerdown", e => {
    if (!e.isPrimary || marks.length >= 24 || !controls()) return
    const tool = controls().querySelector("[data-draw-tool]")?.value
    const color = controls().querySelector("[data-draw-color]")?.value
    const note = controls().querySelector("[data-draw-note]")?.value.trim()
    if (!tool || !ink[color] || (tool === "note" && !note)) return
    svg.setPointerCapture(e.pointerId)
    start = point(e, svg.getBoundingClientRect())
    mark = {tool,color}
    if (tool === "note") Object.assign(mark, start, {text:note})
    if (tool === "freehand") mark.points = []
    update(e)
  }, {signal})
  svg.addEventListener("pointermove", e => { if (mark && e.isPrimary) update(e) }, {signal})
  svg.addEventListener("pointerup", e => {
    if (!mark || !e.isPrimary) return
    update(e)
    if (mark.tool === "note" || mark.tool === "freehand" || mark.w*mark.h > 0 ||
      mark.x1 !== mark.x2 || mark.y1 !== mark.y2) marks.push(mark)
    mark = null
    render()
  }, {signal})
  svg.addEventListener("pointercancel", () => { mark = null; render() }, {signal})
  return {
    marks: () => marks,
    clear() { marks = []; mark = null; render() },
    undo() { marks.pop(); render() }
  }
}
