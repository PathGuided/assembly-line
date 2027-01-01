import test from "node:test"
import assert from "node:assert/strict"
import {createReadback} from "./readback.mjs"

const SUMMARY_DESCRIPTION = "Plays up to two sentences in English."
const STATUS_UNAVAILABLE = "Voice unavailable in this browser."
const STATUS_PREPARING = "Preparing audio"
const STATUS_PLAYING = "Playing summary"
const STATUS_FAILED = "Couldn’t play summary. Check browser audio and try again."

function deferred() {
  let resolve
  let reject
  const promise = new Promise((res, rej) => {
    resolve = res
    reject = rej
  })
  return {promise, resolve, reject}
}

async function flush() {
  await new Promise(resolve => setImmediate(resolve))
}

function makeClock(start = 0) {
  let now = start
  let nextId = 1
  const timers = new Map()
  return {
    now: () => now,
    setTimeout(callback, ms) {
      const id = nextId++
      timers.set(id, {callback, due: now + ms})
      return id
    },
    clearTimeout(id) {
      timers.delete(id)
    },
    async runDue() {
      while (true) {
        let next = null
        for (const [id, timer] of timers) {
          if (timer.due <= now && (next === null || timer.due < next.timer.due)) {
            next = {id, timer}
          }
        }
        if (!next) break
        timers.delete(next.id)
        next.timer.callback()
        await flush()
      }
    },
    async advance(ms) {
      now += ms
      await this.runDue()
      await flush()
    },
    async runDueAtNext() {
      await this.runDue()
      await flush()
    },
    jumpTo(time) {
      now = time
    },
    jumpBy(ms) {
      now += ms
    },
    pending() {
      return timers.size
    },
  }
}

class FakeElement {
  constructor(tag, doc) {
    this.tagName = tag.toUpperCase()
    this.ownerDocument = doc || null
    this.attrs = new Map()
    this.children = []
    this.parentNode = null
    this.listeners = new Map()
    this.style = {}
    this.className = ""
    this._textContent = ""
    this.innerHTML = ""
    this.disabled = false
    this.isConnected = true
  }

  get textContent() {
    if (this.children.length > 0) {
      return this.children.map(child => child.textContent).join("")
    }
    return this._textContent
  }

  set textContent(value) {
    this.children = []
    this._textContent = String(value)
  }

  get id() {
    return this.attrs.get("id") || ""
  }

  set id(value) {
    this.attrs.set("id", String(value))
  }

  getAttribute(name) {
    return this.attrs.has(name) ? this.attrs.get(name) : null
  }

  setAttribute(name, value) {
    this.attrs.set(name, String(value))
  }

  removeAttribute(name) {
    this.attrs.delete(name)
  }

  appendChild(child) {
    child.parentNode = this
    this.children.push(child)
    return child
  }

  removeChild(child) {
    const index = this.children.indexOf(child)
    if (index >= 0) this.children.splice(index, 1)
    child.parentNode = null
    return child
  }

  remove() {
    if (this.parentNode) this.parentNode.removeChild(this)
  }

  addEventListener(type, handler) {
    if (!this.listeners.has(type)) this.listeners.set(type, [])
    this.listeners.get(type).push(handler)
  }

  removeEventListener(type, handler) {
    const list = this.listeners.get(type) || []
    const index = list.indexOf(handler)
    if (index >= 0) list.splice(index, 1)
  }

  click(isTrusted = true) {
    if (this.disabled) return
    for (const handler of [...(this.listeners.get("click") || [])]) {
      handler({type: "click", isTrusted, target: this, preventDefault() {}})
    }
  }
}

function makeEnvironment() {
  const windowListeners = new Map()
  const win = {
    addEventListener(type, handler) {
      if (!windowListeners.has(type)) windowListeners.set(type, [])
      windowListeners.get(type).push(handler)
    },
    removeEventListener(type, handler) {
      const list = windowListeners.get(type) || []
      const index = list.indexOf(handler)
      if (index >= 0) list.splice(index, 1)
    },
    dispatch(type, event = {}) {
      for (const handler of [...(windowListeners.get(type) || [])]) handler(event)
    },
    listenerCount(type) {
      return (windowListeners.get(type) || []).length
    },
  }
  const doc = {
    defaultView: win,
    createElement(tag) {
      return new FakeElement(tag, doc)
    },
  }
  return {win, doc}
}

function findButton(el) {
  return el.children.find(child => child.tagName === "BUTTON") || null
}

function findStatus(el) {
  return el.children.find(child => child.getAttribute("role") === "status") || null
}

function findDescription(el) {
  return el.children.find(child => child.textContent === SUMMARY_DESCRIPTION) || null
}

function createAudioHarness() {
  const contexts = []
  const env = {
    contexts,
    resumeHandler: null,
    startError: null,
    bufferError: null,
    createBufferSourceError: null,
  }

  class FakeSource {
    constructor(context) {
      this.context = context
      this.buffer = null
      this.destination = null
      this.connected = false
      this.disconnected = false
      this.startCalls = 0
      this.stopCalls = 0
      this.started = false
      this.stopped = false
      this.onended = null
      this.onerror = null
      context.sources.push(this)
    }

    connect(destination) {
      this.connected = true
      this.destination = destination
    }

    disconnect() {
      this.disconnected = true
      this.connected = false
    }

    start(...args) {
      this.startCalls += 1
      this.startArgs = args
      if (env.startError) throw env.startError
      this.started = true
    }

    stop() {
      this.stopCalls += 1
      this.stopped = true
    }
  }

  class FakeAudioContext {
    constructor() {
      this.state = "suspended"
      this.destination = {name: "destination"}
      this.resumeCalls = 0
      this.closeCalls = 0
      this.buffers = []
      this.sources = []
      this.onstatechange = null
      contexts.push(this)
    }

    resume() {
      this.resumeCalls += 1
      if (env.resumeHandler) return env.resumeHandler(this)
      this.state = "running"
      return Promise.resolve()
    }

    createBuffer(channels, length, sampleRate) {
      if (env.bufferError) throw env.bufferError
      const data = new Float32Array(length)
      const buffer = {
        channels,
        length,
        sampleRate,
        data,
        getChannelData(index) {
          return index === 0 ? data : null
        },
      }
      this.buffers.push(buffer)
      return buffer
    }

    createBufferSource() {
      if (env.createBufferSourceError) throw env.createBufferSourceError
      return new FakeSource(this)
    }

    close() {
      this.closeCalls += 1
      this.state = "closed"
      return Promise.resolve()
    }
  }

  env.Ctor = FakeAudioContext
  env.allSources = () => contexts.flatMap(context => context.sources)
  env.lastContext = () => contexts[contexts.length - 1]
  env.lastSource = () => {
    const sources = env.allSources()
    return sources[sources.length - 1]
  }
  return env
}

function createModuleHarness() {
  const env = {
    loadCalls: 0,
    sayCalls: [],
    loadHandler: null,
    sayHandler: null,
    module: null,
  }

  const module = {
    sampleRate: 24000,
    say: function (...args) {
      env.sayCalls.push({text: args[0], argCount: args.length})
      if (env.sayHandler) return env.sayHandler(args[0], args.length)
      return Promise.resolve(Int16Array.of(100, -100))
    },
  }
  env.module = module
  env.loadModule = () => {
    env.loadCalls += 1
    if (env.loadHandler) return env.loadHandler(env.loadCalls)
    return Promise.resolve(env.module)
  }
  return env
}

function makeTab(options = {}) {
  const clock = options.clock || makeClock()
  const audio = options.audio || createAudioHarness()
  const moduleEnv = options.module || createModuleHarness()
  const {win, doc} = makeEnvironment()
  const support = {value: options.supported !== false}
  const hook = createReadback({
    loadModule: moduleEnv.loadModule,
    now: clock.now,
    setTimeout: (fn, ms) => clock.setTimeout(fn, ms),
    clearTimeout: id => clock.clearTimeout(id),
    isSupported: () => support.value,
    getAudioContextCtor: () => audio.Ctor,
    createElement: (node, tag) => doc.createElement(tag),
    getWindow: () => win,
  })

  const tab = {clock, audio, module: moduleEnv, win, doc, hook, support, rows: []}
  tab.mount = function mount(rowOptions = {}) {
    const el = new FakeElement("div", doc)
    el.id = rowOptions.id || "readback-17"
    if (rowOptions.summary !== null) {
      el.setAttribute("data-summary", rowOptions.summary ?? "First answer.")
    }
    if (rowOptions.connected === false) el.isConnected = false
    const self = {el}
    if (rowOptions.mount !== false) hook.mounted.call(self)
    const row = {
      clock,
      audio,
      module: moduleEnv,
      win,
      doc,
      el,
      self,
      hook,
      support,
      button: () => findButton(el),
      status: () => findStatus(el),
      description: () => findDescription(el),
      update(nextSummary, nextId) {
        if (nextSummary === null) el.removeAttribute("data-summary")
        else if (nextSummary !== undefined) el.setAttribute("data-summary", nextSummary)
        if (nextId !== undefined) el.id = nextId
        hook.updated.call(self)
      },
      disconnect() {
        hook.disconnected.call(self)
      },
      reconnect() {
        hook.reconnected.call(self)
      },
      destroy() {
        hook.destroyed.call(self)
      },
    }
    tab.rows.push(row)
    return row
  }
  return tab
}

function setup(options = {}) {
  return makeTab(options).mount(options)
}

async function settleActivation(api, samples = Int16Array.of(-32768, 0, 32767)) {
  api.module.sayHandler = () => Promise.resolve(samples)
  api.button().click()
  await flush()
}

function primePlaying(api, samples = Int16Array.of(-32768, 0, 32767)) {
  api.module.sayHandler = () => Promise.resolve(samples)
  api.button().click()
  return flush().then(() => flush())
}

test("controls are absent before mount and created on mount without voice traffic", async () => {
  const api = setup({mount: false, summary: "First answer."})
  assert.equal(api.el.children.length, 0)
  assert.equal(api.button(), null)
  assert.equal(api.status(), null)

  api.hook.mounted.call(api.self)
  await flush()

  const button = api.button()
  assert.ok(button)
  assert.equal(button.tagName, "BUTTON")
  assert.equal(button.getAttribute("type"), "button")
  assert.equal(button.getAttribute("aria-label"), "Play summary")
  assert.equal(button.getAttribute("title"), "Play summary")
  assert.equal(button.textContent, "Play summary")
  assert.equal(button.disabled, false)
  assert.match(button.className, /focus-visible:outline/)
  assert.match(button.className, /h-6/)
  assert.match(button.className, /w-6/)

  const description = api.description()
  assert.ok(description)
  assert.equal(button.getAttribute("aria-describedby"), description.id)
  assert.equal(description.className, "sr-only")

  const status = api.status()
  assert.ok(status)
  assert.equal(status.getAttribute("aria-live"), "polite")
  assert.equal(status.getAttribute("role"), "status")
  assert.equal(status.textContent, "")

  assert.equal(api.module.loadCalls, 0)
  assert.equal(api.audio.contexts.length, 0)
})

test("unsupported browser shows unavailable without importing or creating audio", async () => {
  const api = setup({supported: false})
  const button = api.button()
  assert.equal(button.textContent, "Play summary")
  assert.equal(button.disabled, true)
  assert.equal(api.status().textContent, STATUS_UNAVAILABLE)
  assert.equal(api.module.loadCalls, 0)
  assert.equal(api.audio.contexts.length, 0)

  button.click()
  await flush()
  assert.equal(api.module.loadCalls, 0)
  assert.equal(api.audio.contexts.length, 0)
  assert.equal(api.status().textContent, STATUS_UNAVAILABLE)
})

test("invalid saved-summary wrapper mounts no controls", async () => {
  for (const summary of [null, "", "   ", "0", "123.", "bad\u0000text", "x".repeat(281)]) {
    const api = setup({summary})
    assert.equal(api.el.children.length, 0, `expected no controls for ${JSON.stringify(summary)}`)
    assert.equal(api.module.loadCalls, 0)
    assert.equal(api.audio.contexts.length, 0)
  }
})

test("default support detection requires all four browser APIs", async () => {
  const saved = {
    AudioContext: globalThis.AudioContext,
    webkitAudioContext: globalThis.webkitAudioContext,
    Worker: globalThis.Worker,
    WebAssembly: globalThis.WebAssembly,
    DecompressionStream: globalThis.DecompressionStream,
  }
  try {
    globalThis.AudioContext = class {}
    globalThis.Worker = class {}
    globalThis.WebAssembly = {}
    globalThis.DecompressionStream = class {}
    const {win, doc} = makeEnvironment()
    const el = new FakeElement("div", doc)
    el.id = "readback-1"
    el.setAttribute("data-summary", "First answer.")
    const hook = createReadback({
      loadModule: () => Promise.resolve({sampleRate: 24000, say: async () => Int16Array.of(1)}),
      now: () => 0,
      setTimeout: () => 1,
      clearTimeout: () => {},
      getWindow: () => win,
      getAudioContextCtor: () => class {},
    })
    hook.mounted.call({el})
    assert.equal(findButton(el).disabled, false)

    for (const missing of [
      "AudioContext",
      "Worker",
      "WebAssembly",
      "DecompressionStream",
    ]) {
      const value = globalThis[missing]
      globalThis[missing] = undefined
      const el2 = new FakeElement("div", doc)
      el2.id = `readback-${missing}`
      el2.setAttribute("data-summary", "First answer.")
      const hook2 = createReadback({
        loadModule: () => {
          throw new Error("must not load")
        },
        now: () => 0,
        setTimeout: () => 1,
        clearTimeout: () => {},
        getWindow: () => win,
        getAudioContextCtor: () => class {},
      })
      hook2.mounted.call({el: el2})
      assert.equal(findButton(el2).disabled, true, `expected unsupported without ${missing}`)
      assert.equal(findStatus(el2).textContent, STATUS_UNAVAILABLE)
      globalThis[missing] = value
    }
  } finally {
    for (const [key, value] of Object.entries(saved)) {
      if (value === undefined) delete globalThis[key]
      else globalThis[key] = value
    }
  }
})

test("valid activation prepares, submits exactly, plays scaled mono PCM and ends idle", async () => {
  const api = setup({summary: "First answer."})
  const samples = Int16Array.of(-32768, 0, 32767)
  api.module.sayHandler = () => {
    assert.equal(api.audio.contexts.length, 1)
    return Promise.resolve(samples)
  }

  api.button().click()

  // Preparing is immediate; audio resume starts in the gesture.
  assert.equal(api.button().textContent, "Stop")
  assert.equal(api.status().textContent, "")
  assert.equal(api.audio.contexts.length, 1)
  const context = api.audio.lastContext()
  assert.equal(context.resumeCalls, 1)
  assert.equal(api.module.loadCalls, 1)

  await flush()
  await flush()

  assert.equal(api.module.sayCalls.length, 1)
  assert.equal(api.module.sayCalls[0].text, "First answer.")
  assert.equal(api.module.sayCalls[0].argCount, 1)
  assert.equal(api.button().textContent, "Stop")
  assert.equal(api.status().textContent, STATUS_PLAYING)

  const source = api.audio.lastSource()
  assert.equal(source.startCalls, 1)
  assert.deepEqual(source.startArgs, [])
  assert.equal(source.connected, true)
  assert.equal(source.buffer.channels, 1)
  assert.equal(source.buffer.sampleRate, 24000)
  assert.equal(source.buffer.length, 3)
  assert.deepEqual(Array.from(source.buffer.data), [-1, 0, 0.999969482421875])

  const buttonBefore = api.button()
  source.onended()
  await flush()

  assert.equal(api.button(), buttonBefore)
  assert.equal(api.button().textContent, "Play summary")
  assert.equal(api.status().textContent, "")
  assert.equal(source.disconnected, true)
  assert.equal(context.closeCalls, 1)
  assert.equal(api.clock.pending(), 0)

  // Replay starts again at sample zero with a fresh source.
  await primePlaying(api, Int16Array.of(32767))
  assert.equal(api.module.loadCalls, 1)
  assert.equal(api.module.sayCalls.length, 2)
  assert.equal(api.audio.contexts.length, 2)
  const replaySource = api.audio.lastSource()
  assert.equal(replaySource.startCalls, 1)
  assert.equal(replaySource.buffer.data[0], 32767 / 32768)
  assert.equal(replaySource.buffer.sampleRate, 24000)
  replaySource.onended()
})

test("preparing status is empty before 300 ms and announced at or after 300 ms while pending", async () => {
  const api = setup()
  api.audio.resumeHandler = () => new Promise(() => {})
  api.button().click()
  assert.equal(api.button().textContent, "Stop")
  assert.equal(api.status().textContent, "")

  await api.clock.advance(299)
  assert.equal(api.status().textContent, "")

  await api.clock.advance(1)
  assert.equal(api.status().textContent, STATUS_PREPARING)

  // A late timer delivery still announces only while pending.
  const api2 = setup()
  api2.audio.resumeHandler = () => new Promise(() => {})
  api2.button().click()
  api2.clock.jumpTo(1000)
  await api2.clock.runDueAtNext()
  assert.equal(api2.status().textContent, STATUS_PREPARING)
})

test("no late preparation announcement after playback starts", async () => {
  const api = setup()
  api.module.sayHandler = () => Promise.resolve(Int16Array.of(1, 2))
  api.button().click()
  await flush()
  await flush()
  assert.equal(api.status().textContent, STATUS_PLAYING)
  await api.clock.advance(500)
  assert.equal(api.status().textContent, STATUS_PLAYING)
})

test("deadline is enforced at 10,000 ms for submission at equality", async () => {
  const api = setup()
  const importGate = deferred()
  api.module.loadHandler = () => importGate.promise
  api.button().click()
  await flush()

  api.clock.jumpTo(9999)
  importGate.resolve(api.module.module)
  await flush()
  await flush()
  assert.equal(api.module.sayCalls.length, 1)
  assert.equal(api.module.sayCalls[0].text, "First answer.")

  const api2 = setup()
  const importGate2 = deferred()
  api2.module.loadHandler = () => importGate2.promise
  api2.button().click()
  await flush()
  api2.clock.jumpTo(10000)
  importGate2.resolve(api2.module.module)
  await flush()
  await flush()
  assert.equal(api2.module.sayCalls.length, 0)
  assert.equal(api2.button().textContent, "Retry")
  assert.equal(api2.status().textContent, STATUS_FAILED)
  assert.equal(api2.audio.lastContext().closeCalls, 1)
  assert.equal(api2.clock.pending(), 0)
})

test("deadline is enforced at 10,000 ms for audio start at equality", async () => {
  const api = setup()
  const samplesGate = deferred()
  api.module.sayHandler = () => samplesGate.promise
  api.button().click()
  await flush()
  await flush()
  assert.equal(api.module.sayCalls.length, 1)

  api.clock.jumpTo(10000)
  samplesGate.resolve(Int16Array.of(1, 2))
  await flush()
  await flush()
  assert.equal(api.audio.allSources().length, 0)
  assert.equal(api.button().textContent, "Retry")
  assert.equal(api.status().textContent, STATUS_FAILED)
  assert.equal(api.audio.lastContext().closeCalls, 1)

  const api2 = setup()
  const samplesGate2 = deferred()
  api2.module.sayHandler = () => samplesGate2.promise
  api2.button().click()
  await flush()
  await flush()
  api2.clock.jumpTo(9999)
  samplesGate2.resolve(Int16Array.of(1, 2))
  await flush()
  await flush()
  assert.equal(api2.status().textContent, STATUS_PLAYING)
  assert.equal(api2.audio.allSources().length, 1)
})

test("preparing the audio buffer cannot push playback past the deadline", async () => {
  const api = setup()
  const gate = deferred()
  api.module.sayHandler = () => gate.promise
  api.button().click()
  await flush()
  const context = api.audio.lastContext()
  const allocate = context.createBuffer.bind(context)
  context.createBuffer = (...args) => {
    api.clock.jumpBy(1)
    return allocate(...args)
  }
  api.clock.jumpTo(9999)
  gate.resolve(Int16Array.of(1, 2))
  await flush()
  assert.equal(api.audio.allSources().some(source => source.started || source.connected), false)
  assert.equal(context.closeCalls, 1)
  assert.equal(api.clock.pending(), 0)
})

test("initial pageshow does not stop an already active selection", async () => {
  const api = setup()
  await primePlaying(api)
  api.win.dispatch("pageshow", {persisted: false})
  assert.equal(api.audio.lastSource().stopCalls, 0)
  api.button().click()
  assert.equal(api.audio.lastSource().stopCalls, 1)
})

test("scripted clicks cannot load a voice or start audio", async () => {
  const api = setup()
  api.button().click(false)
  await flush()
  assert.equal(api.module.loadCalls, 0)
  assert.equal(api.audio.contexts.length, 0)
})

test("a server-counted summary with combining characters works without Segmenter", async () => {
  const segmenter = Intl.Segmenter
  try {
    Intl.Segmenter = undefined
    const summary = "e\u0301".repeat(279) + "."
    const api = setup({mount: false, summary})
    api.el.setAttribute("data-summary-graphemes", "280")
    api.hook.mounted.call(api.self)
    await primePlaying(api)
    assert.equal(api.module.sayCalls[0].text, summary)
  } finally {
    Intl.Segmenter = segmenter
  }
})

test("playback extending past the preparation deadline keeps playing and ends idle", async () => {
  const api = setup()
  const samplesGate = deferred()
  api.module.sayHandler = () => samplesGate.promise
  api.button().click()
  await flush()
  await flush()
  api.clock.jumpTo(9999)
  samplesGate.resolve(Int16Array.of(1, 2))
  await flush()
  await flush()
  assert.equal(api.status().textContent, STATUS_PLAYING)
  const source = api.audio.lastSource()

  await api.clock.advance(2000)
  assert.equal(api.button().textContent, "Stop")
  assert.equal(api.status().textContent, STATUS_PLAYING)
  assert.equal(source.stopCalls, 0)

  source.onended()
  await flush()
  assert.equal(api.button().textContent, "Play summary")
  assert.equal(api.status().textContent, "")
})

test("timeout at 10,000 ms fails and releases before late readiness or completion", async () => {
  const api = setup()
  const importGate = deferred()
  api.module.loadHandler = () => importGate.promise
  api.button().click()
  await flush()
  await api.clock.advance(10000)
  assert.equal(api.button().textContent, "Retry")
  assert.equal(api.status().textContent, STATUS_FAILED)
  assert.equal(api.audio.lastContext().closeCalls, 1)
  assert.equal(api.clock.pending(), 0)

  importGate.resolve(api.module.module)
  await flush()
  await flush()
  assert.equal(api.module.sayCalls.length, 0)
  assert.equal(api.button().textContent, "Retry")
  assert.equal(api.status().textContent, STATUS_FAILED)
})

test("Stop during preparation releases immediately and never queues a play", async () => {
  const api = setup()
  const importGate = deferred()
  api.module.loadHandler = () => importGate.promise
  api.button().click()
  assert.equal(api.button().textContent, "Stop")

  api.button().click()
  assert.equal(api.button().textContent, "Play summary")
  assert.equal(api.status().textContent, "")
  assert.equal(api.audio.lastContext().closeCalls, 1)
  assert.equal(api.clock.pending(), 0)

  importGate.resolve(api.module.module)
  await api.clock.advance(10000)
  assert.equal(api.module.sayCalls.length, 0)
  assert.equal(api.button().textContent, "Play summary")
  assert.equal(api.status().textContent, "")
})

test("Stop during playing stops source and releases; late end events are stale", async () => {
  const api = setup()
  await primePlaying(api)
  const source = api.audio.lastSource()
  const context = api.audio.lastContext()
  const staleEnded = source.onended
  assert.equal(api.status().textContent, STATUS_PLAYING)

  api.button().click()
  assert.equal(api.button().textContent, "Play summary")
  assert.equal(api.status().textContent, "")
  assert.equal(source.stopCalls, 1)
  assert.equal(source.disconnected, true)
  assert.equal(context.closeCalls, 1)

  // Start a new attempt, then fire the stale end callback.
  await primePlaying(api)
  const newer = api.audio.lastSource()
  assert.equal(api.button().textContent, "Stop")
  staleEnded()
  await flush()
  assert.equal(api.button().textContent, "Stop")
  assert.equal(api.status().textContent, STATUS_PLAYING)
  assert.equal(newer.stopCalls, 0)
  assert.equal(newer.disconnected, false)
})

test("replacement cancels the previous owner and ignores its late results", async () => {
  const tab = makeTab()
  const a = tab.mount({id: "readback-1", summary: "Alpha answer."})
  const b = tab.mount({id: "readback-2", summary: "Beta answer."})
  const aGate = deferred()
  a.module.sayHandler = () => aGate.promise
  a.button().click()
  await flush()
  await flush()
  assert.equal(a.module.sayCalls.length, 1)
  const aContext = a.audio.lastContext()
  assert.equal(a.status().textContent, "")

  b.module.sayHandler = () => Promise.resolve(Int16Array.of(1, 2))
  b.button().click()
  assert.equal(a.button().textContent, "Play summary")
  assert.equal(a.status().textContent, "")
  assert.equal(aContext.closeCalls, 1)
  await flush()
  await flush()

  // Late A samples must not start sound or touch B's state.
  aGate.resolve(Int16Array.of(5, 6))
  await flush()
  await flush()
  assert.equal(a.audio.allSources().filter(source => source.startCalls > 0).length, 1)
  assert.equal(b.button().textContent, "Stop")
  assert.equal(b.status().textContent, STATUS_PLAYING)
  assert.equal(b.module.sayCalls.length, 2)
  assert.equal(b.module.sayCalls[1].text, "Beta answer.")
  assert.equal(a.audio.allSources().length, 1)
  b.audio.lastSource().onended()
})

test("shared import: only a valid connected selection reaches synthesis at 9,999 ms", async () => {
  const shared = deferred()
  const tab = makeTab()
  const moduleEnv = tab.module
  moduleEnv.loadHandler = () => shared.promise
  const a = tab.mount({id: "readback-1", summary: "Alpha answer."})
  const b = tab.mount({id: "readback-2", summary: "Beta answer."})

  a.button().click()
  await flush()
  assert.equal(moduleEnv.loadCalls, 1)
  a.button().click() // Stop A
  b.button().click() // B waits on the same pending import
  await flush()
  assert.equal(moduleEnv.loadCalls, 1)

  tab.clock.jumpTo(9999)
  shared.resolve(moduleEnv.module)
  await flush()
  await flush()
  assert.equal(moduleEnv.sayCalls.length, 1)
  assert.equal(moduleEnv.sayCalls[0].text, "Beta answer.")
  assert.equal(a.button().textContent, "Play summary")
  assert.equal(b.button().textContent, "Stop")

  // Fresh runtime resolving at exactly 10,000 ms: neither reaches say.
  const tab2 = makeTab()
  const mod2 = tab2.module
  const shared2 = deferred()
  mod2.loadHandler = () => shared2.promise
  const a2 = tab2.mount({id: "readback-1", summary: "Alpha answer."})
  const b2 = tab2.mount({id: "readback-2", summary: "Beta answer."})
  a2.button().click()
  await flush()
  a2.button().click()
  b2.button().click()
  await flush()
  tab2.clock.jumpTo(10000)
  shared2.resolve(mod2.module)
  await flush()
  await flush()
  assert.equal(mod2.sayCalls.length, 0)
  assert.equal(a2.button().textContent, "Play summary")
  assert.equal(b2.button().textContent, "Retry")
  assert.equal(b2.status().textContent, STATUS_FAILED)
  assert.equal(tab2.audio.allSources().length, 0)
})

test("already-submitted work finishing late never plays or silences the newer selection", async () => {
  const tab = makeTab()
  const a = tab.mount({id: "readback-1", summary: "Alpha answer."})
  const b = tab.mount({id: "readback-2", summary: "Beta answer."})

  const first = deferred()
  const second = deferred()
  let call = 0
  a.module.sayHandler = () => {
    call += 1
    return call === 1 ? first.promise : second.promise
  }
  a.button().click()
  await flush()
  await flush()
  assert.equal(a.module.sayCalls.length, 1)

  a.button().click() // stop first
  a.button().click() // submit again on A
  await flush()
  await flush()
  assert.equal(a.module.sayCalls.length, 2)
  assert.equal(a.button().textContent, "Stop")

  const bSamples = deferred()
  b.module.sayHandler = () => bSamples.promise
  b.button().click()
  await flush()
  await flush()
  assert.equal(b.module.sayCalls.length, 3)
  assert.equal(b.module.sayCalls[2].text, "Beta answer.")

  first.resolve(Int16Array.of(1, 2, 3))
  second.resolve(Int16Array.of(4, 5, 6))
  await flush()
  await flush()
  assert.equal(a.audio.allSources().length, 0)
  assert.equal(a.button().textContent, "Play summary")
  assert.equal(b.button().textContent, "Stop")

  bSamples.resolve(Int16Array.of(7, 8, 9))
  await flush()
  await flush()
  assert.equal(b.status().textContent, STATUS_PLAYING)
  const bSource = b.audio.lastSource()
  assert.equal(bSource.buffer.length, 3)

  bSource.onended()
  await flush()
  assert.equal(a.status().textContent, "")
  assert.equal(b.status().textContent, "")
  assert.equal(a.button().textContent, "Play summary")
  assert.equal(b.button().textContent, "Play summary")
  assert.equal(bSource.disconnected, true)
  assert.equal(b.audio.lastContext().closeCalls, 1)
  assert.equal(a.audio.contexts.every(c => c.closeCalls === 1), true)
})

test("unchanged ID and summary patch preserves playback and the same focused button", async () => {
  const api = setup()
  await primePlaying(api)
  const button = api.button()
  const source = api.audio.lastSource()
  const context = api.audio.lastContext()
  button.focus = () => {}
  const callbacksBefore = [...(button.listeners.get("click") || [])]

  api.update("First answer.", "readback-17")
  await flush()

  assert.equal(api.button(), button)
  assert.equal(button.textContent, "Stop")
  assert.equal(api.status().textContent, STATUS_PLAYING)
  assert.equal(source.stopCalls, 0)
  assert.equal(context.closeCalls, 0)
  assert.deepEqual(button.listeners.get("click"), callbacksBefore)
})

test("changing summary under the same ID stops playback and becomes fresh idle", async () => {
  const api = setup()
  await primePlaying(api)
  const oldSource = api.audio.lastSource()
  const oldContext = api.audio.lastContext()
  const button = api.button()

  api.update("Hold release.")
  await flush()

  assert.equal(api.button(), button)
  assert.equal(oldSource.stopCalls, 1)
  assert.equal(oldContext.closeCalls, 1)
  assert.equal(api.button().textContent, "Play summary")
  assert.equal(api.status().textContent, "")

  api.module.sayCalls.length = 0
  await primePlaying(api, Int16Array.of(11, 12))
  assert.equal(api.module.sayCalls.length, 1)
  assert.equal(api.module.sayCalls[0].text, "Hold release.")
  assert.equal(api.button().textContent, "Stop")
  api.audio.lastSource().onended()
})

test("beforeUpdate cancels when the incoming summary changes", async () => {
  const api = setup()
  await primePlaying(api)
  const oldSource = api.audio.lastSource()
  const next = new FakeElement("div", api.doc)
  next.id = "readback-17"
  next.setAttribute("data-summary", "Hold release.")
  api.hook.beforeUpdate.call(api.self, next)
  await flush()
  assert.equal(oldSource.stopCalls, 1)
  assert.equal(api.button().textContent, "Play summary")
  assert.equal(api.status().textContent, "")
})

test("losing eligibility removes controls and ignores late completion", async () => {
  const api = setup()
  const gate = deferred()
  api.module.sayHandler = () => gate.promise
  api.button().click()
  await flush()
  await flush()
  assert.equal(api.module.sayCalls.length, 1)

  api.update(null)
  await flush()
  assert.equal(api.el.children.length, 0)
  assert.equal(api.audio.lastContext().closeCalls, 1)

  gate.resolve(Int16Array.of(1, 2))
  await flush()
  await flush()
  assert.equal(api.audio.allSources().length, 0)
  assert.equal(api.el.children.length, 0)
})

test("destroyed releases playback, removes listeners and controls, and ignores stale callbacks", async () => {
  const api = setup()
  await primePlaying(api)
  const source = api.audio.lastSource()
  const context = api.audio.lastContext()
  const staleEnded = source.onended

  api.destroy()
  assert.equal(source.stopCalls, 1)
  assert.equal(source.disconnected, true)
  assert.equal(context.closeCalls, 1)
  assert.equal(api.el.children.length, 0)
  assert.equal(api.win.listenerCount("pagehide"), 0)
  assert.equal(api.win.listenerCount("pageshow"), 0)

  staleEnded()
  await flush()
  assert.equal(api.el.children.length, 0)
})

test("disconnect and pagehide cancel, disable, clear status and never replay", async () => {
  const api = setup()
  await primePlaying(api)
  const firstContext = api.audio.lastContext()
  const firstSource = api.audio.lastSource()
  assert.equal(api.button().disabled, false)

  api.disconnect()
  assert.equal(firstSource.stopCalls, 1)
  assert.equal(firstContext.closeCalls, 1)
  assert.equal(api.button().textContent, "Play summary")
  assert.equal(api.button().disabled, true)
  assert.equal(api.status().textContent, "")

  api.button().click()
  await flush()
  assert.equal(api.audio.contexts.length, 1)
  assert.equal(api.module.loadCalls, 1)

  api.reconnect()
  assert.equal(api.button().textContent, "Play summary")
  assert.equal(api.button().disabled, false)
  assert.equal(api.status().textContent, "")
  assert.equal(api.audio.contexts.length, 1)
  assert.equal(api.module.loadCalls, 1)

  // pagehide while playing cancels and disables; pageshow restores idle.
  await primePlaying(api)
  const secondSource = api.audio.lastSource()
  const secondContext = api.audio.lastContext()
  api.win.dispatch("pagehide", {persisted: true})
  assert.equal(secondSource.stopCalls, 1)
  assert.equal(secondContext.closeCalls, 1)
  assert.equal(api.button().textContent, "Play summary")
  assert.equal(api.button().disabled, true)
  assert.equal(api.status().textContent, "")

  api.clock.jumpTo(api.clock.now() + 20000)
  api.button().click()
  await flush()
  assert.equal(api.audio.contexts.length, 2)

  api.support.value = false
  api.win.dispatch("pageshow", {persisted: true})
  assert.equal(api.button().textContent, "Play summary")
  assert.equal(api.button().disabled, true)
  assert.equal(api.status().textContent, STATUS_UNAVAILABLE)
  assert.equal(api.audio.contexts.length, 2)
})

test("activation validation is a no-op before import or audio and leaves another owner alone", async () => {
  const tab = makeTab()
  const a = tab.mount({id: "readback-1", summary: "Alpha answer."})
  await primePlaying(a)
  const aSource = a.audio.lastSource()
  const aContext = a.audio.lastContext()
  const aSays = a.module.sayCalls.length

  const cases = [
    {summary: null},
    {summary: ""},
    {summary: " \t"},
    {summary: "0"},
    {summary: "no\u0000pe"},
    {summary: "e\u0301".repeat(281)},
    {summary: "Valid answer.", connected: false},
  ]

  const loadsBefore = tab.module.loadCalls
  const contextsBefore = tab.audio.contexts.length
  for (const [index, options] of cases.entries()) {
    const b = tab.mount({id: `readback-x-${index}`, ...options})
    const button = b.button()
    if (button) button.click()
    await flush()
    assert.equal(tab.module.loadCalls, loadsBefore)
    assert.equal(tab.audio.contexts.length, contextsBefore)
    assert.equal(a.button().textContent, "Stop")
    assert.equal(a.status().textContent, STATUS_PLAYING)
    assert.equal(aSource.stopCalls, 0)
    assert.equal(aContext.closeCalls, 0)
    assert.equal(a.module.sayCalls.length, aSays)
  }

  // LiveView disconnected hook activation is also prevented.
  const c = tab.mount({id: "readback-3", summary: "Gamma answer."})
  c.disconnect()
  c.button().click()
  await flush()
  assert.equal(tab.module.loadCalls, loadsBefore)
  assert.equal(tab.audio.contexts.length, contextsBefore)
  assert.equal(a.button().textContent, "Stop")
})

test("missing audio permission fails locally to retry and clears on retry", async () => {
  const api = setup()
  api.audio.resumeHandler = () => Promise.reject(new Error("denied"))
  api.button().click()
  await flush()
  await flush()
  assert.equal(api.module.sayCalls.length, 0)
  assert.equal(api.button().textContent, "Retry")
  assert.equal(api.status().textContent, STATUS_FAILED)
  assert.equal(api.audio.lastContext().closeCalls, 1)
  assert.equal(api.clock.pending(), 0)

  // Retry with permission lifted succeeds.
  api.audio.resumeHandler = context => {
    context.state = "running"
    return Promise.resolve()
  }
  await primePlaying(api)
  assert.equal(api.button().textContent, "Stop")
  assert.equal(api.status().textContent, STATUS_PLAYING)
  assert.equal(api.module.loadCalls, 1)
  api.audio.lastSource().onended()
})

test("audio resume that stays suspended fails silently", async () => {
  const api = setup()
  api.audio.resumeHandler = context => {
    context.state = "suspended"
    return Promise.resolve()
  }
  api.button().click()
  await flush()
  await flush()
  assert.equal(api.module.sayCalls.length, 0)
  assert.equal(api.button().textContent, "Retry")
  assert.equal(api.status().textContent, STATUS_FAILED)
  assert.equal(api.audio.lastContext().closeCalls, 1)
})

test("failed module import is retryable and rejected promises are not cached", async () => {
  const api = setup()
  api.module.loadHandler = call => {
    if (call === 1) return Promise.reject(new Error("network"))
    if (call === 2) return Promise.reject(new Error("network"))
    return Promise.resolve(api.module.module)
  }
  api.button().click()
  await flush()
  await flush()
  assert.equal(api.module.loadCalls, 1)
  assert.equal(api.button().textContent, "Retry")
  assert.equal(api.status().textContent, STATUS_FAILED)
  assert.equal(api.module.sayCalls.length, 0)
  assert.equal(api.audio.lastContext().closeCalls, 1)

  api.button().click()
  await flush()
  await flush()
  assert.equal(api.module.loadCalls, 2)
  assert.equal(api.button().textContent, "Retry")
  assert.equal(api.status().textContent, STATUS_FAILED)

  await primePlaying(api)
  assert.equal(api.module.loadCalls, 3)
  assert.equal(api.module.sayCalls.length, 1)
  assert.equal(api.module.sayCalls[0].text, "First answer.")
  assert.equal(api.status().textContent, STATUS_PLAYING)
  api.audio.lastSource().onended()
})

test("invalid module sampleRate fails and is retried rather than cached", async () => {
  const api = setup()
  api.module.loadHandler = call =>
    Promise.resolve(
      call === 1 ? {sampleRate: 16000, say: api.module.module.say} : api.module.module,
    )
  api.button().click()
  await flush()
  await flush()
  assert.equal(api.module.sayCalls.length, 0)
  assert.equal(api.button().textContent, "Retry")
  assert.equal(api.status().textContent, STATUS_FAILED)

  await primePlaying(api)
  assert.equal(api.button().textContent, "Stop")
  assert.equal(api.module.sayCalls.length, 1)
  api.audio.lastSource().onended()
})

test("synthesis rejection (blocked worker) yields retry state and retries fresh", async () => {
  const api = setup()
  api.module.sayHandler = () => Promise.reject(new Error("worker blocked"))
  api.button().click()
  await flush()
  await flush()
  assert.equal(api.module.sayCalls.length, 1)
  assert.equal(api.button().textContent, "Retry")
  assert.equal(api.status().textContent, STATUS_FAILED)
  assert.equal(api.audio.lastContext().closeCalls, 1)
  assert.equal(api.audio.allSources().length, 0)

  // Continued failure stays failed without automatic retry.
  await api.clock.advance(20000)
  assert.equal(api.module.sayCalls.length, 1)
  assert.equal(api.button().textContent, "Retry")

  api.module.sayHandler = () => Promise.resolve(Int16Array.of(3, 4))
  api.button().click()
  await flush()
  await flush()
  assert.equal(api.button().textContent, "Stop")
  assert.equal(api.module.sayCalls.length, 2)
  api.audio.lastSource().onended()
})

test("empty or wrong PCM and audio setup/start failures fail and release", async () => {
  const badSamples = [
    Int16Array.of(),
    Int8Array.of(1, 2),
    Uint8Array.of(1, 2),
    Float32Array.of(0.1, 0.2),
    null,
    [1, 2],
  ]
  for (const samples of badSamples) {
    const api = setup()
    api.module.sayHandler = () => Promise.resolve(samples)
    api.button().click()
    await flush()
    await flush()
    assert.equal(api.button().textContent, "Retry")
    assert.equal(api.status().textContent, STATUS_FAILED)
    assert.equal(api.audio.allSources().length, 0)
    assert.equal(api.audio.lastContext().closeCalls, 1)
  }

  const bufferFail = setup()
  bufferFail.audio.bufferError = new Error("bad buffer")
  await settleActivation(bufferFail)
  await flush()
  assert.equal(bufferFail.button().textContent, "Retry")
  assert.equal(bufferFail.audio.lastContext().closeCalls, 1)

  const startFail = setup()
  startFail.audio.startError = new Error("start failed")
  await settleActivation(startFail)
  await flush()
  assert.equal(startFail.button().textContent, "Retry")
  assert.equal(startFail.status().textContent, STATUS_FAILED)
  assert.equal(startFail.audio.lastSource().disconnected, true)
  assert.equal(startFail.audio.lastContext().closeCalls, 1)
})

test("playback error fails locally and ignores later end events", async () => {
  const api = setup()
  await primePlaying(api)
  const source = api.audio.lastSource()
  const context = api.audio.lastContext()
  const staleEnded = source.onended

  source.onerror()
  await flush()
  assert.equal(api.button().textContent, "Retry")
  assert.equal(api.status().textContent, STATUS_FAILED)
  assert.equal(source.stopCalls, 1)
  assert.equal(source.disconnected, true)
  assert.equal(context.closeCalls, 1)

  staleEnded()
  await flush()
  assert.equal(api.button().textContent, "Retry")
  assert.equal(api.status().textContent, STATUS_FAILED)
})

test("context statechange to closed during playback fails locally", async () => {
  const api = setup()
  await primePlaying(api)
  const context = api.audio.lastContext()
  context.state = "closed"
  context.onstatechange()
  await flush()
  assert.equal(api.button().textContent, "Retry")
  assert.equal(api.status().textContent, STATUS_FAILED)
})

test("failed replacement leaves previous selection stopped and unrelated rows intact", async () => {
  const tab = makeTab()
  const a = tab.mount({id: "readback-1", summary: "Alpha answer."})
  const b = tab.mount({id: "readback-2", summary: "Beta answer."})
  const c = tab.mount({id: "readback-3", summary: "Gamma answer."})
  const cButton = c.button()
  await primePlaying(a)
  const aSource = a.audio.lastSource()
  const aContext = a.audio.lastContext()

  b.module.sayHandler = () => Promise.reject(new Error("no voice"))
  b.button().click()
  await flush()
  await flush()

  assert.equal(aSource.stopCalls, 1)
  assert.equal(aContext.closeCalls, 1)
  assert.equal(a.button().textContent, "Play summary")
  assert.equal(a.status().textContent, "")
  assert.equal(b.button().textContent, "Retry")
  assert.equal(b.status().textContent, STATUS_FAILED)
  assert.equal(c.button(), cButton)
  assert.equal(c.button().textContent, "Play summary")
  assert.equal(c.button().disabled, false)
  assert.equal(c.status().textContent, "")
})

test("support removed before activation becomes unsupported before any work", async () => {
  const api = setup()
  api.support.value = false
  api.button().click()
  await flush()
  assert.equal(api.module.loadCalls, 0)
  assert.equal(api.audio.contexts.length, 0)
  assert.equal(api.button().textContent, "Play summary")
  assert.equal(api.button().disabled, true)
  assert.equal(api.status().textContent, STATUS_UNAVAILABLE)
})
