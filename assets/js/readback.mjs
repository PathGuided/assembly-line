// "Play summary" control for completed Planner replies.
//
// One preparing or playing selection is allowed per tab. The server owns the
// wrapper and its data-summary text; this hook owns only the button, accessible
// description and polite status inside that wrapper. No message-derived text
// crosses the network, and no playback state is persisted.

export const VOICE_MODULE_URL = "/voice/kanti-1.0.0/index.js"

const SAMPLE_RATE = 24000
const MAX_GRAPHEMES = 280
const PREPARE_ANNOUNCE_MS = 300
const PREPARE_DEADLINE_MS = 10000

const BUTTON_PLAY = "Play summary"
const BUTTON_STOP = "Stop"
const BUTTON_RETRY = "Retry"

const DESCRIPTION = "Plays up to two sentences in English."
const STATUS_UNAVAILABLE = "Voice unavailable in this browser."
const STATUS_PREPARING = "Preparing audio"
const STATUS_PLAYING = "Playing summary"
const STATUS_FAILED = "Couldn’t play summary. Check browser audio and try again."

const BUTTON_CLASS_IDLE =
  "inline-flex h-6 w-6 cursor-pointer items-center justify-center rounded-[6px] text-muted/70 transition-colors hover:bg-surface hover:text-pine focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-pine disabled:cursor-not-allowed disabled:opacity-40"
const BUTTON_CLASS_ACTIVE =
  "inline-flex h-6 w-6 cursor-pointer items-center justify-center rounded-[6px] bg-pine-bg text-pine-fg transition-colors hover:bg-pine-bg/80 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-pine disabled:cursor-not-allowed disabled:opacity-40"
const STATUS_CLASS = "ml-1.5 align-middle text-[11.5px] font-normal text-muted empty:hidden"

const ICON_SPEAKER =
  '<svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2.5 6.2h2.7L8.5 3.5v9l-3.3-2.7H2.5Z"/><path d="M11 5.6a3.4 3.4 0 0 1 0 4.8M12.9 3.8a6 6 0 0 1 0 8.4"/></svg>'
const ICON_STOP =
  '<svg class="h-3 w-3 shrink-0" viewBox="0 0 16 16" fill="currentColor" aria-hidden="true"><rect x="4" y="4" width="8" height="8" rx="1.5"/></svg>'
const ICON_RETRY =
  '<svg class="h-3.5 w-3.5 shrink-0" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M13 8a5 5 0 1 1-1.3-3.4M13 3.2v2.4h-2.4"/></svg>'

function defaultLoadModule() {
  return import("/voice/kanti-1.0.0/index.js")
}

function defaultSupported() {
  const g = globalThis
  const hasAudio =
    typeof g.AudioContext === "function" || typeof g.webkitAudioContext === "function"
  const hasWorker = typeof g.Worker === "function"
  const hasWasm = typeof g.WebAssembly !== "undefined" && g.WebAssembly !== null
  const hasDecompression = typeof g.DecompressionStream === "function"
  return hasAudio && hasWorker && hasWasm && hasDecompression
}

function defaultNow() {
  if (typeof globalThis.performance?.now === "function") return globalThis.performance.now()
  return Date.now()
}

function defaultCreateElement(el, tag) {
  const doc = (el && el.ownerDocument) || globalThis.document
  if (!doc || typeof doc.createElement !== "function") return null
  return doc.createElement(tag)
}

function defaultGetWindow(el) {
  const doc = (el && el.ownerDocument) || globalThis.document
  return (doc && doc.defaultView) || globalThis.window || null
}

function readElementId(el) {
  if (!el) return null
  if (typeof el.id === "string" && el.id !== "") return el.id
  if (typeof el.getAttribute === "function") {
    const attr = el.getAttribute("id")
    if (typeof attr === "string") return attr
  }
  return null
}

function readSummary(el) {
  if (!el) return null
  if (typeof el.getAttribute === "function") {
    const attr = el.getAttribute("data-summary")
    if (attr !== null && attr !== undefined) return attr
  }
  if (el.dataset && typeof el.dataset.summary === "string") return el.dataset.summary
  return null
}

let graphemeSegmenter

function graphemeCount(text, el) {
  if (typeof Intl !== "undefined" && typeof Intl.Segmenter === "function") {
    try {
      graphemeSegmenter ??= new Intl.Segmenter(undefined, {granularity: "grapheme"})
      let count = 0
      for (const _part of graphemeSegmenter.segment(text)) {
        count += 1
        if (count > MAX_GRAPHEMES) return count
      }
      return count
    } catch (_error) {
      // Use the count supplied alongside the rendered summary below.
    }
  }
  const measured = Number(el?.getAttribute?.("data-summary-graphemes"))
  if (Number.isInteger(measured) && measured > 0) return measured
  let count = 0
  for (const _part of text) {
    count += 1
    if (count > MAX_GRAPHEMES) return count
  }
  return count
}

function validSummary(el, summary = readSummary(el)) {
  if (typeof summary !== "string") return false
  if (summary.includes("\0")) return false
  if (summary.trim() === "") return false
  if (!/[A-Za-z]/.test(summary)) return false
  if (graphemeCount(summary, el) > MAX_GRAPHEMES) return false
  return true
}

function validModule(module) {
  return (
    module !== null &&
    (typeof module === "object" || typeof module === "function") &&
    typeof module.say === "function" &&
    module.sampleRate === SAMPLE_RATE
  )
}

function validSamples(samples) {
  if (samples === null || samples === undefined) return false
  if (Object.prototype.toString.call(samples) !== "[object Int16Array]") return false
  try {
    return samples.length > 0
  } catch (_error) {
    return false
  }
}

export function createReadback(overrides = {}) {
  const runtime = {
    loadModule: overrides.loadModule || defaultLoadModule,
    now: overrides.now || defaultNow,
    setTimeout:
      overrides.setTimeout || ((callback, ms) => globalThis.setTimeout(callback, ms)),
    clearTimeout: overrides.clearTimeout || (id => globalThis.clearTimeout(id)),
    isSupported: overrides.isSupported || defaultSupported,
    getAudioContextCtor:
      overrides.getAudioContextCtor ||
      (() => globalThis.AudioContext || globalThis.webkitAudioContext),
    createElement: overrides.createElement || defaultCreateElement,
    getWindow: overrides.getWindow || defaultGetWindow,
  }

  // Per-tab ownership and resolved module cache. A rejected import promise is
  // never retained; a resolved module and its internal worker may stay warm.
  let activeAttempt = null
  let cachedModule = null
  let pendingImport = null
  let attemptSerial = 0

  function loadVoiceModule() {
    if (cachedModule) return Promise.resolve(cachedModule)
    if (pendingImport) return pendingImport

    let raw
    try {
      raw = runtime.loadModule()
    } catch (error) {
      return Promise.reject(error)
    }

    const promise = Promise.resolve(raw).then(
      module => {
        if (!validModule(module)) {
          if (pendingImport === promise) pendingImport = null
          throw new Error("Invalid voice module.")
        }
        cachedModule = module
        if (pendingImport === promise) pendingImport = null
        return module
      },
      error => {
        if (pendingImport === promise) pendingImport = null
        throw error
      },
    )
    pendingImport = promise
    return promise
  }

  function isConnected(self, rb) {
    if (!rb || !rb.mounted || rb.destroyed) return false
    if (rb.liveDisconnected || rb.away) return false
    const el = self && self.el
    if (!el) return false
    if (el.isConnected === false) return false
    return true
  }

  function ownerMatches(self, rb, attempt) {
    if (!attempt || attempt.released) return false
    if (!isConnected(self, rb)) return false
    const el = self && self.el
    if (!el) return false
    if (attempt.ownerId !== readElementId(el)) return false
    if (attempt.summary !== readSummary(el)) return false
    return true
  }

  function isCurrentAttempt(attempt) {
    return attempt !== null && attempt !== undefined && !attempt.released && activeAttempt === attempt
  }

  function elapsedOf(attempt) {
    return runtime.now() - attempt.startedAt
  }

  function setText(element, text) {
    if (element && element.textContent !== text) element.textContent = text
  }

  function setButton(controls, label, disabled, mode = "idle") {
    const {button, iconEl, labelEl} = controls
    if (!button) return
    setText(labelEl, label)
    if (typeof button.setAttribute === "function") {
      button.setAttribute("aria-label", label)
      button.setAttribute("title", label)
    }
    const active = mode === "playing" || mode === "preparing"
    button.className = active ? BUTTON_CLASS_ACTIVE : BUTTON_CLASS_IDLE
    if (iconEl) {
      const svg = mode === "stop" || active ? ICON_STOP : mode === "retry" ? ICON_RETRY : ICON_SPEAKER
      if (iconEl.innerHTML !== svg) iconEl.innerHTML = svg
    }
    if (button.disabled !== disabled) button.disabled = disabled
  }

  function setStatus(statusEl, text) {
    setText(statusEl, text)
  }

  function ifConnected(self, rb) {
    return isConnected(self, rb)
  }

  function render(self, rb) {
    if (!rb || !rb.controls) return
    const {statusEl} = rb.controls

    if (!ifConnected(self, rb)) {
      setButton(rb.controls, BUTTON_PLAY, true, "idle")
      setStatus(statusEl, "")
      return
    }

    switch (rb.state) {
      case "unsupported":
        setButton(rb.controls, BUTTON_PLAY, true, "idle")
        setStatus(statusEl, STATUS_UNAVAILABLE)
        break

      case "preparing": {
        const elapsed = rb.attempt ? elapsedOf(rb.attempt) : 0
        setButton(rb.controls, BUTTON_STOP, false, "preparing")
        setStatus(statusEl, elapsed >= PREPARE_ANNOUNCE_MS ? STATUS_PREPARING : "")
        break
      }

      case "playing":
        setButton(rb.controls, BUTTON_STOP, false, "playing")
        setStatus(statusEl, STATUS_PLAYING)
        break

      case "failed":
        setButton(rb.controls, BUTTON_RETRY, false, "retry")
        setStatus(statusEl, STATUS_FAILED)
        break

      case "idle":
      default:
        setButton(rb.controls, BUTTON_PLAY, false, "idle")
        setStatus(statusEl, "")
        break
    }
  }

  function createControls(self, rb) {
    if (rb.controls) return rb.controls
    const el = self.el
    const button = runtime.createElement(el, "button")
    const iconEl = runtime.createElement(el, "span")
    const labelEl = runtime.createElement(el, "span")
    const statusEl = runtime.createElement(el, "span")
    const description = runtime.createElement(el, "span")
    if (!button || !iconEl || !labelEl || !statusEl || !description) return null

    const baseId = readElementId(el) || "readback"
    description.id = `${baseId}-description`
    description.className = "sr-only"
    setText(description, DESCRIPTION)

    iconEl.className = "inline-flex items-center justify-center"
    if (typeof iconEl.setAttribute === "function") {
      iconEl.setAttribute("aria-hidden", "true")
    }
    iconEl.innerHTML = ICON_SPEAKER

    labelEl.className = "sr-only"
    setText(labelEl, BUTTON_PLAY)

    if (typeof button.setAttribute === "function") {
      button.setAttribute("type", "button")
      button.setAttribute("aria-label", BUTTON_PLAY)
      button.setAttribute("title", BUTTON_PLAY)
      button.setAttribute("aria-describedby", description.id)
    }
    button.className = BUTTON_CLASS_IDLE
    button.disabled = false

    if (typeof button.appendChild === "function") {
      button.appendChild(iconEl)
      button.appendChild(labelEl)
    }

    if (typeof statusEl.setAttribute === "function") {
      statusEl.setAttribute("role", "status")
      statusEl.setAttribute("aria-live", "polite")
      statusEl.setAttribute("aria-atomic", "true")
    }
    statusEl.className = STATUS_CLASS
    setText(statusEl, "")

    const onClick = event => {
      if (event.isTrusted) handleButtonClick(self)
    }
    if (typeof button.addEventListener === "function") {
      button.addEventListener("click", onClick)
    }

    if (typeof el.appendChild === "function") {
      el.appendChild(button)
      el.appendChild(statusEl)
      el.appendChild(description)
    }

    rb.controls = {button, iconEl, labelEl, statusEl, description, onClick}
    return rb.controls
  }

  function removeControls(self, rb) {
    const controls = rb && rb.controls
    if (!controls) return
    const {button, statusEl, description, onClick} = controls
    if (button && typeof button.removeEventListener === "function") {
      try {
        button.removeEventListener("click", onClick)
      } catch (_error) {}
    }
    for (const node of [button, statusEl, description]) {
      if (!node) continue
      try {
        if (typeof node.remove === "function") {
          node.remove()
        } else if (node.parentNode && typeof node.parentNode.removeChild === "function") {
          node.parentNode.removeChild(node)
        }
      } catch (_error) {}
    }
    rb.controls = null
  }

  function clearPreparationTimers(attempt) {
    if (attempt.timer300 !== null && attempt.timer300 !== undefined) {
      runtime.clearTimeout(attempt.timer300)
      attempt.timer300 = null
    }
    if (attempt.deadlineTimer !== null && attempt.deadlineTimer !== undefined) {
      runtime.clearTimeout(attempt.deadlineTimer)
      attempt.deadlineTimer = null
    }
  }

  function releaseAttempt(attempt) {
    if (!attempt || attempt.released) return
    attempt.released = true
    clearPreparationTimers(attempt)

    const source = attempt.source
    attempt.source = null
    if (source) {
      try {
        source.onended = null
      } catch (_error) {}
      try {
        source.onerror = null
      } catch (_error) {}
      if (attempt.sourceStarted) {
        try {
          source.stop()
        } catch (_error) {}
      }
      try {
        source.disconnect()
      } catch (_error) {}
      try {
        source.buffer = null
      } catch (_error) {}
    }
    attempt.sourceStarted = false

    const context = attempt.context
    attempt.context = null
    if (context) {
      try {
        context.onstatechange = null
      } catch (_error) {}
      try {
        if (typeof context.close === "function" && context.state !== "closed") {
          const closing = context.close()
          if (closing && typeof closing.catch === "function") closing.catch(() => {})
        }
      } catch (_error) {}
    }

    attempt.buffer = null
    attempt.samples = null
    attempt.module = null
    attempt.audioReady = false
    attempt.moduleReady = false
  }

  function cancelOwnedAttempt(self, rb, nextState) {
    if (rb) {
      const attempt = rb.attempt
      if (attempt) {
        if (activeAttempt === attempt) activeAttempt = null
        releaseAttempt(attempt)
        rb.attempt = null
      }
    }
    if (activeAttempt && activeAttempt.owner === self) {
      const attempt = activeAttempt
      activeAttempt = null
      releaseAttempt(attempt)
    }
    if (rb) rb.state = nextState
  }

  function freshSupportedState() {
    return runtime.isSupported() ? "idle" : "unsupported"
  }

  function syncOwnerAfterInvalid(self, rb) {
    const summary = readSummary(self.el)
    rb.ownerId = readElementId(self.el)
    rb.summary = summary
    rb.supported = runtime.isSupported()
    if (!validSummary(self.el, summary)) {
      removeControls(self, rb)
      rb.state = rb.supported ? "idle" : "unsupported"
      return
    }
    if (!rb.controls) createControls(self, rb)
    rb.state = rb.supported ? "idle" : "unsupported"
    render(self, rb)
  }

  function cancelAndResetOwner(attempt) {
    if (!isCurrentAttempt(attempt)) return
    const self = attempt.owner
    const rb = self && self.__readback
    activeAttempt = null
    releaseAttempt(attempt)
    if (rb && rb.attempt === attempt) {
      rb.attempt = null
      syncOwnerAfterInvalid(self, rb)
    }
  }

  function cancelPreviousOwner() {
    const previous = activeAttempt
    if (!previous) return
    const owner = previous.owner
    const ownerRb = owner && owner.__readback
    activeAttempt = null
    releaseAttempt(previous)
    if (ownerRb && ownerRb.attempt === previous) {
      ownerRb.attempt = null
      ownerRb.state = runtime.isSupported() ? "idle" : "unsupported"
      render(owner, ownerRb)
    }
  }

  function failAttempt(attempt) {
    if (!isCurrentAttempt(attempt)) return
    const self = attempt.owner
    const rb = self && self.__readback
    activeAttempt = null
    releaseAttempt(attempt)
    if (!rb || rb.attempt !== attempt) return
    rb.attempt = null

    if (!isConnected(self, rb) || !ownerMatchesSummary(self, attempt)) {
      if (!isConnected(self, rb)) {
        rb.state = "idle"
        render(self, rb)
      } else {
        syncOwnerAfterInvalid(self, rb)
      }
      return
    }

    rb.state = "failed"
    render(self, rb)
  }

  function ownerMatchesSummary(self, attempt) {
    if (!attempt) return false
    return (
      attempt.ownerId === readElementId(self.el) && attempt.summary === readSummary(self.el)
    )
  }

  function finishNaturally(self, rb, attempt) {
    if (!isCurrentAttempt(attempt)) return
    activeAttempt = null
    attempt.sourceStarted = false
    releaseAttempt(attempt)
    if (!rb || rb.attempt !== attempt) return
    rb.attempt = null
    rb.state = rb.supported ? "idle" : "unsupported"
    render(self, rb)
  }

  function maybeSubmit(self, rb, attempt) {
    if (!isCurrentAttempt(attempt) || attempt.state !== "preparing") return
    if (!attempt.audioReady || !attempt.moduleReady || attempt.submitted) return
    if (!ownerMatches(self, rb, attempt)) {
      cancelAndResetOwner(attempt)
      return
    }
    if (elapsedOf(attempt) >= PREPARE_DEADLINE_MS) {
      failAttempt(attempt)
      return
    }
    const module = attempt.module
    if (!validModule(module)) {
      failAttempt(attempt)
      return
    }

    attempt.submitted = true
    let result
    try {
      result = module.say(attempt.summary)
    } catch (_error) {
      failAttempt(attempt)
      return
    }

    Promise.resolve(result).then(
      samples => {
        if (!isCurrentAttempt(attempt) || attempt.state !== "preparing") return
        if (!ownerMatches(self, rb, attempt)) {
          cancelAndResetOwner(attempt)
          return
        }
        if (elapsedOf(attempt) >= PREPARE_DEADLINE_MS) {
          failAttempt(attempt)
          return
        }
        if (!validSamples(samples)) {
          failAttempt(attempt)
          return
        }
        playSamples(self, rb, attempt, samples)
      },
      () => {
        if (!isCurrentAttempt(attempt) || attempt.state !== "preparing") return
        if (!ownerMatches(self, rb, attempt)) {
          cancelAndResetOwner(attempt)
          return
        }
        failAttempt(attempt)
      },
    )
  }

  function playSamples(self, rb, attempt, samples) {
    if (!isCurrentAttempt(attempt) || attempt.state !== "preparing") return
    if (attempt.startAttempted) return
    if (!ownerMatches(self, rb, attempt)) {
      cancelAndResetOwner(attempt)
      return
    }
    if (elapsedOf(attempt) >= PREPARE_DEADLINE_MS) {
      failAttempt(attempt)
      return
    }
    const context = attempt.context
    if (!context) {
      failAttempt(attempt)
      return
    }
    if (context.state !== undefined && context.state !== "running") {
      failAttempt(attempt)
      return
    }

    attempt.startAttempted = true
    let buffer
    let source
    try {
      buffer = context.createBuffer(1, samples.length, SAMPLE_RATE)
      const channel = buffer.getChannelData(0)
      if (!channel || channel.length < samples.length) {
        failAttempt(attempt)
        return
      }
      for (let i = 0; i < samples.length; i += 1) {
        channel[i] = samples[i] / 32768
      }
      source = context.createBufferSource()
      source.buffer = buffer
      source.connect(context.destination)
    } catch (_error) {
      if (source) attempt.source = source
      failAttempt(attempt)
      return
    }

    attempt.buffer = buffer
    attempt.source = source

    const onEnded = () => {
      if (!isCurrentAttempt(attempt)) return
      if (attempt.state !== "playing") return
      finishNaturally(self, rb, attempt)
    }
    const onError = () => {
      if (!isCurrentAttempt(attempt)) return
      if (attempt.state !== "playing" && attempt.state !== "preparing") return
      failAttempt(attempt)
    }
    try {
      source.onended = onEnded
      source.onerror = onError
    } catch (_error) {}

    // Buffer conversion is synchronous. A timer cannot interrupt it at the deadline.
    if (!isCurrentAttempt(attempt)) return
    if (!ownerMatches(self, rb, attempt)) {
      cancelAndResetOwner(attempt)
      return
    }
    if ((context.state !== undefined && context.state !== "running") ||
        elapsedOf(attempt) >= PREPARE_DEADLINE_MS) {
      failAttempt(attempt)
      return
    }
    try {
      source.start()
    } catch (_error) {
      failAttempt(attempt)
      return
    }

    if (!isCurrentAttempt(attempt)) return
    attempt.sourceStarted = true
    attempt.state = "playing"
    clearPreparationTimers(attempt)
    rb.state = "playing"
    render(self, rb)
  }

  function scheduleTimers(self, rb, attempt) {
    const checkAnnounce = () => {
      attempt.timer300 = null
      if (!isCurrentAttempt(attempt) || attempt.state !== "preparing") return
      if (!ownerMatches(self, rb, attempt)) {
        cancelAndResetOwner(attempt)
        return
      }
      const elapsed = elapsedOf(attempt)
      if (elapsed >= PREPARE_DEADLINE_MS) {
        failAttempt(attempt)
        return
      }
      if (elapsed >= PREPARE_ANNOUNCE_MS) {
        render(self, rb)
        return
      }
      attempt.timer300 = runtime.setTimeout(
        checkAnnounce,
        Math.max(1, PREPARE_ANNOUNCE_MS - elapsed),
      )
    }

    const checkDeadline = () => {
      attempt.deadlineTimer = null
      if (!isCurrentAttempt(attempt) || attempt.state !== "preparing") return
      if (!ownerMatches(self, rb, attempt)) {
        cancelAndResetOwner(attempt)
        return
      }
      const elapsed = elapsedOf(attempt)
      if (elapsed >= PREPARE_DEADLINE_MS) {
        failAttempt(attempt)
        return
      }
      attempt.deadlineTimer = runtime.setTimeout(
        checkDeadline,
        Math.max(1, PREPARE_DEADLINE_MS - elapsed),
      )
    }

    attempt.timer300 = runtime.setTimeout(checkAnnounce, PREPARE_ANNOUNCE_MS)
    attempt.deadlineTimer = runtime.setTimeout(checkDeadline, PREPARE_DEADLINE_MS)
  }

  function beginModule(self, rb, attempt) {
    let loading
    try {
      loading = loadVoiceModule()
    } catch (error) {
      loading = Promise.reject(error)
    }

    Promise.resolve(loading).then(
      module => {
        if (!isCurrentAttempt(attempt) || attempt.state !== "preparing") return
        if (!ownerMatches(self, rb, attempt)) {
          cancelAndResetOwner(attempt)
          return
        }
        if (!validModule(module)) {
          failAttempt(attempt)
          return
        }
        attempt.module = module
        attempt.moduleReady = true
        maybeSubmit(self, rb, attempt)
      },
      () => {
        if (!isCurrentAttempt(attempt) || attempt.state !== "preparing") return
        if (!ownerMatches(self, rb, attempt)) {
          cancelAndResetOwner(attempt)
          return
        }
        failAttempt(attempt)
      },
    )
  }

  function beginAudio(self, rb, attempt) {
    const AudioContextCtor = runtime.getAudioContextCtor()
    if (typeof AudioContextCtor !== "function") {
      failAttempt(attempt)
      return
    }

    let context
    try {
      context = new AudioContextCtor()
    } catch (_error) {
      failAttempt(attempt)
      return
    }
    if (!context || typeof context.resume !== "function") {
      failAttempt(attempt)
      return
    }
    attempt.context = context

    try {
      context.onstatechange = () => {
        if (!isCurrentAttempt(attempt)) return
        if (context.state === "closed") {
          if (!ownerMatches(self, rb, attempt)) {
            cancelAndResetOwner(attempt)
            return
          }
          failAttempt(attempt)
        }
      }
    } catch (_error) {}

    let resuming
    try {
      resuming = context.resume()
    } catch (_error) {
      failAttempt(attempt)
      return
    }

    Promise.resolve(resuming).then(
      () => {
        if (!isCurrentAttempt(attempt) || attempt.state !== "preparing") return
        if (!ownerMatches(self, rb, attempt)) {
          cancelAndResetOwner(attempt)
          return
        }
        if (context.state !== undefined && context.state !== "running") {
          failAttempt(attempt)
          return
        }
        if (elapsedOf(attempt) >= PREPARE_DEADLINE_MS) {
          failAttempt(attempt)
          return
        }
        attempt.audioReady = true
        maybeSubmit(self, rb, attempt)
      },
      () => {
        if (!isCurrentAttempt(attempt) || attempt.state !== "preparing") return
        if (!ownerMatches(self, rb, attempt)) {
          cancelAndResetOwner(attempt)
          return
        }
        failAttempt(attempt)
      },
    )
  }

  function activate(self, rb) {
    if (rb.state !== "idle" && rb.state !== "failed") return
    if (!isConnected(self, rb)) return

    const summary = readSummary(self.el)
    if (!validSummary(self.el, summary)) return
    const ownerId = readElementId(self.el)
    if (ownerId === null) return

    if (!runtime.isSupported()) {
      rb.supported = false
      rb.state = "unsupported"
      render(self, rb)
      return
    }

    cancelPreviousOwner()

    rb.supported = true
    rb.ownerId = ownerId
    rb.summary = summary
    if (!rb.controls) createControls(self, rb)
    if (!rb.controls) return

    const attempt = {
      id: (attemptSerial += 1),
      owner: self,
      ownerId,
      summary,
      startedAt: runtime.now(),
      state: "preparing",
      released: false,
      submitted: false,
      startAttempted: false,
      audioReady: false,
      moduleReady: false,
      module: null,
      context: null,
      source: null,
      sourceStarted: false,
      buffer: null,
      samples: null,
      timer300: null,
      deadlineTimer: null,
    }

    activeAttempt = attempt
    rb.attempt = attempt
    rb.state = "preparing"
    render(self, rb)

    scheduleTimers(self, rb, attempt)
    beginModule(self, rb, attempt)
    beginAudio(self, rb, attempt)
  }

  function stopFromControl(self, rb) {
    const attempt = rb.attempt
    if (!attempt || attempt.released || !isCurrentAttempt(attempt)) {
      cancelOwnedAttempt(self, rb, "idle")
      if (isConnected(self, rb) && runtime.isSupported() && validSummary(self.el)) {
        rb.state = "failed"
      } else if (isConnected(self, rb)) {
        rb.supported = runtime.isSupported()
        rb.state = rb.supported ? "idle" : "unsupported"
      }
      render(self, rb)
      return
    }
    activeAttempt = null
    releaseAttempt(attempt)
    rb.attempt = null
    rb.state = "idle"
    render(self, rb)
  }

  function handleButtonClick(self) {
    const rb = self && self.__readback
    if (!rb || rb.destroyed || !isConnected(self, rb)) return

    if (rb.state === "unsupported") return
    if (rb.state === "preparing" || rb.state === "playing") {
      stopFromControl(self, rb)
      return
    }
    if (rb.state === "idle" || rb.state === "failed") {
      activate(self, rb)
    }
  }

  function restoreConnectedState(self, rb) {
    cancelOwnedAttempt(self, rb, "idle")
    rb.supported = runtime.isSupported()
    rb.ownerId = readElementId(self.el)
    rb.summary = readSummary(self.el)
    if (!validSummary(self.el, rb.summary)) {
      removeControls(self, rb)
      rb.state = rb.supported ? "idle" : "unsupported"
      return
    }
    if (!rb.controls) createControls(self, rb)
    rb.state = rb.supported ? "idle" : "unsupported"
    render(self, rb)
  }

  function attachWindowListeners(self, rb) {
    const win = runtime.getWindow(self.el)
    if (!win || typeof win.addEventListener !== "function") return
    const onPageHide = () => {
      if (!self.__readback || self.__readback.destroyed) return
      rb.away = true
      rb.state = freshSupportedState()
      cancelOwnedAttempt(self, rb, rb.state)
      render(self, rb)
    }
    const onPageShow = () => {
      if (!self.__readback || self.__readback.destroyed || !rb.away) return
      rb.away = false
      if (rb.liveDisconnected) {
        render(self, rb)
        return
      }
      restoreConnectedState(self, rb)
    }
    win.addEventListener("pagehide", onPageHide)
    win.addEventListener("pageshow", onPageShow)
    rb.windowListeners = [
      {target: win, type: "pagehide", handler: onPageHide},
      {target: win, type: "pageshow", handler: onPageShow},
    ]
  }

  function removeWindowListeners(rb) {
    const listeners = rb && rb.windowListeners
    if (!listeners) return
    for (const {target, type, handler} of listeners) {
      try {
        if (target && typeof target.removeEventListener === "function") {
          target.removeEventListener(type, handler)
        }
      } catch (_error) {}
    }
    rb.windowListeners = []
  }

  const hook = {
    mounted() {
      const self = this
      const el = self.el
      const rb = {
        mounted: true,
        destroyed: false,
        liveDisconnected: false,
        away: false,
        supported: runtime.isSupported(),
        ownerId: readElementId(el),
        summary: readSummary(el),
        controls: null,
        state: "idle",
        attempt: null,
        windowListeners: [],
      }
      self.__readback = rb

      if (validSummary(self.el, rb.summary)) {
        createControls(self, rb)
        rb.state = rb.supported ? "idle" : "unsupported"
        render(self, rb)
      } else {
        rb.state = rb.supported ? "idle" : "unsupported"
      }

      attachWindowListeners(self, rb)
    },

    beforeUpdate(toEl) {
      const rb = this.__readback
      if (!rb || rb.destroyed || !toEl) return
      const nextId = readElementId(toEl)
      const nextSummary = readSummary(toEl)
      if (nextId !== rb.ownerId || nextSummary !== rb.summary) {
        cancelOwnedAttempt(this, rb, "idle")
        rb.state = freshSupportedState()
        render(this, rb)
      }
    },

    updated() {
      const self = this
      const rb = self.__readback
      if (!rb || rb.destroyed) return
      const nextId = readElementId(self.el)
      const nextSummary = readSummary(self.el)
      if (nextId === rb.ownerId && nextSummary === rb.summary) return

      const idChanged = nextId !== rb.ownerId
      cancelOwnedAttempt(self, rb, "idle")
      rb.ownerId = nextId
      rb.summary = nextSummary
      rb.supported = runtime.isSupported()

      if (!validSummary(self.el, nextSummary)) {
        removeControls(self, rb)
        rb.state = rb.supported ? "idle" : "unsupported"
        return
      }
      if (idChanged) removeControls(self, rb)
      if (!rb.controls) createControls(self, rb)
      rb.state = rb.supported ? "idle" : "unsupported"
      render(self, rb)
    },

    disconnected() {
      const self = this
      const rb = self.__readback
      if (!rb || rb.destroyed) return
      rb.liveDisconnected = true
      const nextState = freshSupportedState()
      cancelOwnedAttempt(self, rb, nextState)
      rb.state = nextState
      render(self, rb)
    },

    reconnected() {
      const self = this
      const rb = self.__readback
      if (!rb || rb.destroyed) return
      rb.liveDisconnected = false
      if (rb.away) {
        render(self, rb)
        return
      }
      restoreConnectedState(self, rb)
    },

    destroyed() {
      const self = this
      const rb = self.__readback
      if (!rb) return
      rb.destroyed = true
      rb.mounted = false
      cancelOwnedAttempt(self, rb, "idle")
      removeWindowListeners(rb)
      removeControls(self, rb)
    },
  }

  return hook
}

export const Readback = createReadback()
