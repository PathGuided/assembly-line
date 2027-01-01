import test from "node:test"
import assert from "node:assert/strict"
import {frameMessage} from "./design_element_chips.js"
import {point} from "./design_sketch.js"
import {installScrub, dismissTool} from "./design_visual_edit.js"

// node --test --test-name-pattern="preview" assets/js/design_tools.test.mjs
test("preview messages are bound to one window, opaque origin, version, digest and generation", () => {
  const source = {}
  const digest = "a".repeat(64)
  const generation = "b".repeat(32)
  const data = {version: 1, digest, generation, kind: "play", payload: {screen: "home"}}
  const event = {data, source, origin: "null"}
  const read = e => frameMessage(e, source, digest, generation)
  assert.equal(read(event),data)
  assert.equal(read({...event, source:{}}),null)
  assert.equal(read({...event, origin:"https://example.org"}),null)
  for (const change of [{version: 2}, {digest: "c".repeat(64)}, {generation:"old"},
    {payload:{screen:"../secret"}}, {padding:"a".repeat(33000)}, {kind:"tool_apply"}]) {
    assert.equal(read({...event, data: {...data,...change}}),null)
  }

  const surfaceData = {version: 1, digest, generation, kind: "surface", payload: {surface: "SCRN-003", seam: "cross_repo_seam"}}
  assert.equal(read({...event, data: surfaceData}), surfaceData)
  for (const badPayload of [{surface: "../secret"}, {surface: "javascript:alert(1)"}, {surface: "SCRN-003", seam: "bad-seam!"}, {surface: "SCRN-003", seam: "unknown"}, {surface: "SCRN-" + "1".repeat(28)}]) {
    assert.equal(read({...event, data: {...surfaceData, payload: badPayload}}), null)
  }
})

// node --test --test-name-pattern="sketch" assets/js/design_tools.test.mjs
test("sketch normalizes a scaled and centered frame and bounds captured pointer events", () => {
  const bounds = {top:20, left:100, width:300, height:500}
  assert.deepEqual(point({clientX:250,clientY:120},bounds), {x:500,y:200})
  assert.deepEqual(point({clientX:0,clientY:800},bounds), {x:0,y:1000})
})

// node --test --test-name-pattern="scrub" assets/js/design_tools.test.mjs
test("scrub coalesces ticks into one commit on release and Escape cancels the edit", t => {
  const handlers = {}, commits = []
  const node = {dataset: {scrub:"0 1 2 3 4",group:"p",start:"1"}, setPointerCapture(){},setAttribute(){}}
  const el = {addEventListener(name,fn) { handlers[name] = fn }}
  globalThis.requestAnimationFrame = fn => fn()
  globalThis.cancelAnimationFrame = () => {}
  t.after(() => { delete globalThis.requestAnimationFrame; delete globalThis.cancelAnimationFrame })
  installScrub(el,new AbortController().signal,(...args) => commits.push(args))
  const event = clientX => ({clientX,button:0,isPrimary:true,target:{closest:()=>node}})
  handlers.pointerdown(event(100))
  for (let x = 101; x < 117; x++) handlers.pointermove(event(x))
  assert.deepEqual(commits,[])
  handlers.pointerup(event(116))
  assert.deepEqual(commits,[["p","3"]])
  handlers.pointerdown(event(100))
  handlers.pointermove(event(108))
  handlers.keydown({key:"Escape",preventDefault(){},stopPropagation(){}})
  handlers.pointerup(event(108))
  assert.deepEqual(commits,[["p","3"]])
})

// node --test --test-name-pattern="Escape closes" assets/js/design_tools.test.mjs
test("Escape closes a lightbox before the library and lets the canvas handle the remaining mode", () => {
  const active = new Set(["[phx-click=tool_close]",".dt-lightbox"])
  const root = {querySelector: selector => active.has(selector) && {click: () => active.delete(selector)}}
  assert.equal(dismissTool(root),true)
  assert.deepEqual([...active],["[phx-click=tool_close]"])
  assert.equal(dismissTool(root),true)
  assert.equal(dismissTool(root),false)
})
