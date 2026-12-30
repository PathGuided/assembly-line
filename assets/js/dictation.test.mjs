import assert from "node:assert/strict"
import {test} from "node:test"
import {Dictation} from "./dictation.mjs"

function mountDictation(t, start = true) {
  const browser = new EventTarget()
  const form = new EventTarget()
  const editor = new EventTarget()
  const button = {
    addEventListener(_, callback) { this.listener = callback },
    removeEventListener() { this.listener = null },
  }
  const status = {}
  let recognition

  browser.webkitSpeechRecognition = class {
    constructor() {
      recognition = this
    }
    start() {}
    stop() {
      this.stopped = true
    }
    abort() {
      this.aborted = true
    }
  }

  button.setAttribute = () => {}
  const previousWindow = Object.getOwnPropertyDescriptor(globalThis, "window")
  Object.defineProperty(globalThis, "window", {value: browser, configurable: true})
  form.ownerDocument = Object.assign(new EventTarget(), {
    documentElement: {lang: "en"},
    getElementById: () => editor,
    querySelectorAll: () => [],
  })
  Object.assign(editor, {
    getClientRects: () => [{}],
    form,
    ownerDocument: form.ownerDocument,
    isConnected: true,
    value: "Start here",
  })
  const hook = {
    ...Dictation,
    el: {
      isConnected: true,
      dataset: {editor: "composer"},
      closest: () => form,
      querySelector: selector => selector === "button" ? button : status,
    },
  }
  t.after(() => {
    try {
      hook.destroyed()
    } finally {
      if (previousWindow) Object.defineProperty(globalThis, "window", previousWindow)
      else delete globalThis.window
    }
  })
  hook.mounted()
  const click = (isTrusted = true) => button.listener({isTrusted})
  if (start) click()

  return {browser, editor, form, get recognition() { return recognition }, click}
}

function result(transcript, isFinal = true) {
  return Object.assign([{transcript}], {isFinal})
}

test("appends only new final phrases and retains the last result after Stop", t => {
  const {editor, recognition, click} = mountDictation(t)
  const drafts = []
  editor.addEventListener("input", event => {
    assert.equal(event.bubbles, true)
    drafts.push(editor.value)
  })

  const first = result(" first phrase ")
  recognition.onresult({results: [first, result("unfinished", false)], resultIndex: 0})
  click()
  assert.equal(recognition.stopped, true)
  recognition.onresult({results: [first, result("last phrase")], resultIndex: 1})
  recognition.onend()

  assert.deepEqual(drafts, ["Start here first phrase", "Start here first phrase last phrase"])
})

test("navigation aborts the microphone and discards a late result", t => {
  const {browser, editor, recognition} = mountDictation(t)
  const navigate = new Event("phx:page-loading-start")
  navigate.detail = {kind: "patch"}
  browser.dispatchEvent(navigate)
  recognition.onresult({results: [result("late speech")], resultIndex: 0})

  assert.equal(recognition.aborted, true)
  assert.equal(editor.value, "Start here")
})

test("Send waits for the final phrase and requires a new submission", t => {
  const {form, editor, recognition, click} = mountDictation(t)
  const submit = () => form.dispatchEvent(new Event("submit", {cancelable: true}))
  click()
  assert.equal(submit(), false)
  assert.equal(recognition.aborted, undefined)
  recognition.onresult({results: [result("last instruction")], resultIndex: 0})
  recognition.onend()
  assert.equal(editor.value, "Start here last instruction")
  assert.equal(submit(), true)
})

test("a send request stops listening without submitting a partial draft", t => {
  const {form, recognition} = mountDictation(t)
  assert.equal(form.dispatchEvent(new Event("submit", {cancelable: true})), false)
  assert.equal(recognition.stopped, true)
})

test("only user activation starts dictation and hidden tabs cancel it", t => {
  const control = mountDictation(t, false)
  control.click(false)
  assert.equal(control.recognition, undefined)
  control.click()
  control.form.ownerDocument.hidden = true
  control.form.ownerDocument.dispatchEvent(new Event("visibilitychange"))
  assert.equal(control.recognition.aborted, true)
})

test("a composer hidden by a panel cannot receive a late result", t => {
  const {editor, recognition} = mountDictation(t)
  editor.getClientRects = () => []
  recognition.onresult({results: [result("hidden speech")], resultIndex: 0})
  assert.equal(recognition.aborted, true)
  assert.equal(editor.value, "Start here")
})

test("a stalled recognizer releases the draft and ignores late results", t => {
  t.mock.timers.enable({apis: ["setTimeout"]})
  const {editor, form, recognition, click} = mountDictation(t)
  click()
  t.mock.timers.tick(5000)
  assert.equal(recognition.aborted, true)
  recognition.onresult({results: [result("late")], resultIndex: 0})
  assert.equal(editor.value, "Start here")
  assert.equal(form.dispatchEvent(new Event("submit", {cancelable: true})), true)
})

test("opening a modal over the composer stops recording before the next phrase", t => {
  const {editor, form, recognition} = mountDictation(t)
  form.ownerDocument.querySelectorAll = () => [{getClientRects: () => [{}], contains: () => false}]
  form.ownerDocument.dispatchEvent(new Event("phx:update"))
  assert.equal(recognition.aborted, true)
  recognition.onresult({results: [result("covered")], resultIndex: 0})
  assert.equal(editor.value, "Start here")
})
