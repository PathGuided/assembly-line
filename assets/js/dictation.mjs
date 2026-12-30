let activeDictation

function recognitionError(error) {
  switch (error) {
    case "not-allowed":
    case "service-not-allowed":
      return "Allow microphone access in browser settings to dictate."
    case "audio-capture":
      return "Connect a microphone to dictate."
    case "no-speech":
      return "No speech detected. Try again."
    case "aborted":
      return ""
    default:
      return "Dictation unavailable. Check your browser and try again."
  }
}

function available(editor, form) {
  if (!editor?.isConnected || editor.form !== form || editor.disabled || editor.readOnly ||
      form.ownerDocument.hidden || !editor.getClientRects().length) return false

  for (const modal of form.ownerDocument.querySelectorAll('[aria-modal="true"]')) {
    if (!modal.contains(editor) && modal.getClientRects().length) return false
  }
  return true
}

export const Dictation = {
  mounted() {
    this.form = this.el.closest("form")
    this.button = this.el.querySelector("button")
    this.status = this.el.querySelector('[role="status"]')
    this.Recognition = window.SpeechRecognition || window.webkitSpeechRecognition
    this.onClick = event => {
      if (event.isTrusted) this.toggle()
    }
    this.onSubmit = event => {
      if (!this.recognition) return
      event.preventDefault()
      event.stopImmediatePropagation()
      this.sendRequested = true
      this.finish()
    }
    this.onVisibility = () => {
      if (this.form.ownerDocument.hidden) this.cancel()
    }
    this.onLeave = () => this.cancel()
    this.onNavigate = ({detail}) => {
      if (detail.kind === "patch" || detail.kind === "redirect") this.cancel()
    }
    this.button.addEventListener("click", this.onClick)
    this.form.addEventListener("submit", this.onSubmit, true)
    this.form.ownerDocument.addEventListener("visibilitychange", this.onVisibility)
    window.addEventListener("pagehide", this.onLeave)
    window.addEventListener("phx:page-loading-start", this.onNavigate)
    this.syncAvailability()
    this.el.hidden = false
  },

  disconnected() {
    this.cancel()
    this.offline = true
    this.syncAvailability()
  },

  reconnected() {
    this.offline = false
    this.syncAvailability()
  },

  destroyed() {
    this.cancel()
    this.button.removeEventListener("click", this.onClick)
    this.form.removeEventListener("submit", this.onSubmit, true)
    this.form.ownerDocument.removeEventListener("visibilitychange", this.onVisibility)
    window.removeEventListener("pagehide", this.onLeave)
    window.removeEventListener("phx:page-loading-start", this.onNavigate)
  },

  syncAvailability() {
    const reason = !this.Recognition
      ? "Dictation is unavailable in this browser."
      : this.offline ? "Reconnect to use dictation." : ""
    this.button.setAttribute("aria-disabled", String(Boolean(reason)))
    this.button.setAttribute("aria-label", reason || "Dictate draft")
    this.button.title = reason || "Start dictation"
  },

  finish() {
    if (this.stopping) return
    const recognition = this.recognition
    this.stopping = true
    this.status.textContent = "Finishing dictation…"
    this.stopTimer = setTimeout(() => {
      if (this.recognition === recognition) this.cancel("Dictation timed out. Review your draft before sending.")
    }, 5000)
    try {
      // Stop allows final results to arrive. Never submit on the user's behalf.
      recognition.stop()
    } catch {
      this.cancel(recognitionError())
    }
  },

  toggle() {
    if (!this.Recognition || this.offline) return
    if (this.recognition) return this.finish()

    const editor = this.form.ownerDocument.getElementById(this.el.dataset.editor)
    if (!available(editor, this.form)) return

    activeDictation?.cancel()
    try {
      const recognition = new this.Recognition()
      recognition.continuous = true
      recognition.interimResults = false
      recognition.lang = editor.ownerDocument.documentElement.lang || "en-US"

      recognition.onstart = () => {
        if (this.recognition === recognition && !this.stopping) {
          this.status.textContent = "Listening…"
        }
      }
      recognition.onresult = ({results, resultIndex}) => {
        if (this.recognition !== recognition) return
        if (!this.el.isConnected || !available(editor, this.form)) return this.cancel()

        const phrases = []
        for (let index = resultIndex; index < results.length; index++) {
          const result = results[index]
          if (result.isFinal) {
            const transcript = result[0].transcript.trim()
            if (transcript) phrases.push(transcript)
          }
        }
        if (!phrases.length) return

        const separator = editor.value && !/\s$/.test(editor.value) ? " " : ""
        editor.value += separator + phrases.join(" ")
        editor.scrollTop = editor.scrollHeight
        editor.dispatchEvent(new Event("input", {bubbles: true}))
      }
      recognition.onerror = ({error}) => {
        if (this.recognition === recognition) this.cancel(recognitionError(error))
      }
      recognition.onend = () => {
        if (this.recognition === recognition) {
          this.reset(this.sendRequested ? "Review your draft and send again." : "")
        }
      }

      this.recognition = recognition
      activeDictation = this
      this.button.setAttribute("aria-pressed", "true")
      this.button.title = "Stop dictation"
      this.status.textContent = "Starting microphone…"
      this.checkEditor = () => {
        if (this.recognition === recognition && !available(editor, this.form)) this.cancel()
      }
      this.form.ownerDocument.addEventListener("phx:update", this.checkEditor)
      if (typeof ResizeObserver === "function") {
        this.observer = new ResizeObserver(this.checkEditor)
        this.observer.observe(editor)
      }
      recognition.start()
    } catch {
      this.cancel(recognitionError())
    }
  },

  cancel(message) {
    const recognition = this.recognition
    this.reset(message)
    try {
      recognition?.abort()
    } catch {
      // The browser may have already closed the recording session.
    }
  },

  reset(message = "") {
    clearTimeout(this.stopTimer)
    if (this.checkEditor) {
      this.form.ownerDocument.removeEventListener("phx:update", this.checkEditor)
      this.checkEditor = null
    }
    this.observer?.disconnect()
    this.observer = null
    this.sendRequested = false
    this.recognition = null
    this.stopping = false
    if (activeDictation === this) activeDictation = null
    this.button.setAttribute("aria-pressed", "false")
    this.syncAvailability()
    this.status.textContent = message
  },
}
