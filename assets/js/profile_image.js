// ProfileImage hook: one local source file -> square 96x96 RGBA crop.
// The browser never sends the source file, filename or metadata; Save sends
// only standard Base64 of the raw 96x96 RGBA buffer (49,152 chars).
// The same hook also reveals loaded avatar images over their fallback.

export const MAX_BYTES = 5_242_880
export const MAX_DIMENSION = 8192
export const OUTPUT_SIZE = 96
export const PIXEL_BYTES = OUTPUT_SIZE * OUTPUT_SIZE * 4

const FORMATS = {
  ".jpg": {mime: "image/jpeg", kind: "jpeg"},
  ".jpeg": {mime: "image/jpeg", kind: "jpeg"},
  ".png": {mime: "image/png", kind: "png"},
  ".webp": {mime: "image/webp", kind: "webp"},
}

export function extensionOf(name) {
  if (!name || typeof name !== "string") return ""
  const lower = name.toLowerCase()
  const dot = lower.lastIndexOf(".")
  return dot < 0 ? "" : lower.slice(dot)
}

export function formatForName(name) {
  return FORMATS[extensionOf(name)] || null
}

export function signatureMatches(bytes, kind) {
  if (!bytes || bytes.length === 0) return false
  const b = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes)
  if (kind === "jpeg") return b.length >= 2 && b[0] === 0xff && b[1] === 0xd8
  if (kind === "png") {
    const sig = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
    return b.length >= sig.length && sig.every((v, i) => b[i] === v)
  }
  if (kind === "webp") {
    return (
      b.length >= 12 &&
      b[0] === 0x52 && b[1] === 0x49 && b[2] === 0x46 && b[3] === 0x46 &&
      b[8] === 0x57 && b[9] === 0x45 && b[10] === 0x42 && b[11] === 0x50
    )
  }
  return false
}

// Validates metadata that does not require reading the file.
// Returns {ok:true, format} or {ok:false, code, message}.
export function validateFileMeta(file) {
  const format = formatForName(file && file.name)
  if (!format) {
    return {
      ok: false,
      code: "unsupported_format",
      message: "Use a JPG, PNG, or WebP image.",
    }
  }
  const mime = ((file && file.type) || "").toLowerCase()
  if (mime !== "" && mime !== format.mime) {
    return {
      ok: false,
      code: "unsupported_format",
      message: "Use a JPG, PNG, or WebP image matching its file extension.",
    }
  }
  const size = file && file.size
  if (!Number.isInteger(size) || size < 1 || size > MAX_BYTES) {
    return {
      ok: false,
      code: "invalid_size",
      message: "Choose one image between 1 byte and 5,242,880 bytes (5 MB).",
    }
  }
  return {ok: true, format}
}

export function cropRegion(width, height) {
  const side = Math.min(width, height)
  return {
    x: Math.floor((width - side) / 2),
    y: Math.floor((height - side) / 2),
    side,
  }
}

export function validateDimensions(width, height) {
  return (
    Number.isInteger(width) && Number.isInteger(height) &&
    width >= 1 && width <= MAX_DIMENSION &&
    height >= 1 && height <= MAX_DIMENSION
  )
}

export function bytesToBase64(bytes) {
  let binary = ""
  const chunk = 0x8000
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk))
  }
  return btoa(binary)
}

// Decode with orientation applied, first frame. createImageBitmap is
// preferred; fall back to an HTMLImageElement backed by an object URL.
export async function decodeImage(file, blob) {
  const source = blob || file
  if (typeof createImageBitmap === "function") {
    try {
      return await createImageBitmap(source, {imageOrientation: "from-image"})
    } catch (_e) {
      return await createImageBitmap(source)
    }
  }
  if (typeof Image === "undefined" || typeof URL === "undefined") {
    throw new Error("unsupported")
  }
  const url = URL.createObjectURL(source)
  try {
    const img = new Image()
    await new Promise((resolve, reject) => {
      img.onload = resolve
      img.onerror = reject
      img.src = url
    })
    return img
  } finally {
    URL.revokeObjectURL(url)
  }
}

// Crops `bitmap` to the centered square scaled to 96x96 on `canvas` and
// returns the raw RGBA bytes that Save would send.
export function renderCrop(bitmap, canvas) {
  const width = bitmap.naturalWidth || bitmap.width
  const height = bitmap.naturalHeight || bitmap.height
  const {x, y, side} = cropRegion(width, height)
  const ctx = canvas.getContext("2d")
  canvas.width = OUTPUT_SIZE
  canvas.height = OUTPUT_SIZE
  ctx.clearRect(0, 0, OUTPUT_SIZE, OUTPUT_SIZE)
  ctx.drawImage(bitmap, x, y, side, side, 0, 0, OUTPUT_SIZE, OUTPUT_SIZE)
  const data = ctx.getImageData(0, 0, OUTPUT_SIZE, OUTPUT_SIZE).data
  return new Uint8ClampedArray(data)
}

function q(el, selector) {
  return el && el.querySelector ? el.querySelector(selector) : null
}

function setStatus(hook, text) {
  const status = q(hook.el, "[data-profile-image-status]")
  if (status) status.textContent = text || ""
}

function setError(hook, text) {
  const error = q(hook.el, "[data-profile-image-error]")
  if (!error) return
  if (text) {
    error.textContent = text
    error.hidden = false
  } else {
    error.textContent = ""
    error.hidden = true
  }
}

function editable(hook) {
  return !hook.el.dataset || hook.el.dataset.profileEditable !== "false"
}

function viewerUnknown(hook) {
  return hook.el.dataset && hook.el.dataset.profileViewerError === "true"
}

function refreshButtons(hook) {
  const save = q(hook.el, "[data-profile-image-save]")
  const cancel = q(hook.el, "[data-profile-image-cancel]")
  const candidate = q(hook.el, "[data-profile-image-candidate]")
  const input = q(hook.el, "[data-profile-image-input]")
  const remove = q(hook.el, "[data-profile-image-remove]")
  const confirmBtn = q(hook.el, "[data-profile-image-remove-confirm-btn]")
  const hasCandidate = !!hook._candidateBase64
  if (candidate) candidate.hidden = !hasCandidate
  if (input) input.disabled = !!hook._pending || !!hook._disconnected || !editable(hook)
  if (save) {
    save.hidden = !hasCandidate
    save.disabled =
      !hasCandidate || hook._pending || hook._disconnected || !editable(hook) || viewerUnknown(hook) || hook._uncertain
  }
  if (cancel) {
    cancel.hidden = !hasCandidate && !hook._pending && !hook._preparing
    cancel.disabled = hook._pending || hook._disconnected
  }
  if (remove)
    remove.disabled = !!hook._pending || !!hook._disconnected || !!hook._uncertain || !editable(hook)
  if (confirmBtn)
    confirmBtn.disabled = !!hook._pending || !!hook._disconnected || !!hook._uncertain || !editable(hook)
}

function clearCandidate(hook, announce) {
  hook._generation = (hook._generation || 0) + 1
  hook._candidateBase64 = null
  hook._preparing = false
  setError(hook, null)
  if (!hook._pending) setStatus(hook, announce || "")
  refreshButtons(hook)
}

function bindFallbackImage(hook, img) {
  if (!img || img.dataset.profileBound) return
  img.dataset.profileBound = "1"
  const boundVersion = img.dataset.version
  const boundSrc = img.getAttribute("src")
  const isCurrent = () =>
    !hook._destroyed && img.dataset.version === boundVersion && img.getAttribute("src") === boundSrc
  const show = () => {
    // Ignore late callbacks after replacement/removal/teardown: the bound
    // version/src captured here must still be the element's current ones.
    if (!isCurrent()) return
    img.classList.remove("hidden")
    const root = img.parentElement
    const text = root && root.querySelector("[data-profile-image-fallback-text]")
    if (text) text.style.visibility = "hidden"
  }
  const hide = () => {
    if (!isCurrent()) return
    img.classList.add("hidden")
    const root = img.parentElement
    const text = root && root.querySelector("[data-profile-image-fallback-text]")
    if (text) text.style.visibility = ""
  }
  img.addEventListener("load", show)
  img.addEventListener("error", hide)
  if (img.complete && img.naturalWidth > 0) show()
}

function bindFallbackImages(hook) {
  if (!hook.el.querySelectorAll) return
  hook.el.querySelectorAll("[data-profile-image-img], [data-profile-saved-image]").forEach((img) => {
    // Reset pinned state when the server swapped the version.
    if (img.dataset.profileBoundVersion !== img.dataset.version) {
      img.dataset.profileBoundVersion = img.dataset.version
      delete img.dataset.profileBound
      img.classList.add("hidden")
      const root = img.parentElement
      const text = root && root.querySelector("[data-profile-image-fallback-text]")
      if (text) text.style.visibility = ""
    }
    bindFallbackImage(hook, img)
  })
  hook.el.querySelectorAll("[data-profile-image-fallback-text]").forEach((text) => {
    const root = text.parentElement
    if (!root || !root.querySelector) return
    const img = root.querySelector("[data-profile-image-img], [data-profile-saved-image]")
    if (!img) text.style.visibility = ""
  })
}

async function handleSelection(hook, files) {
  if (!files || files.length === 0) return // picker canceled: leave all state intact
  if (hook._pending || hook._disconnected) return
  const generation = (hook._generation = (hook._generation || 0) + 1)
  if (!editable(hook)) {
    setError(hook, "Profile editing is unavailable. Reload the page to create a browser identity.")
    return
  }
  if (files.length > 1) {
    clearCandidate(hook)
    setError(hook, "Choose one image file.")
    return
  }
  const file = files[0]
  const meta = validateFileMeta(file)
  if (!meta.ok) {
    clearCandidate(hook)
    if (meta.code === "invalid_size") {
      setError(hook, "Choose one image between 1 byte and 5,242,880 bytes (5 MB).")
    } else {
      setError(hook, "Use a JPG, PNG, or WebP image (up to 5,242,880 bytes and 8,192 pixels on either side).")
    }
    return
  }

  setError(hook, null)
  hook._preparing = true
  setStatus(hook, "Preparing image…")
  hook._candidateBase64 = null
  refreshButtons(hook)

  let bytes
  try {
    bytes = new Uint8Array(await file.arrayBuffer())
  } catch (_e) {
    if (generation !== hook._generation || hook._destroyed) return
    clearCandidate(hook)
    setError(hook, "That image could not be read. Choose a JPG, PNG, or WebP image up to 5 MB and 8,192 pixels on either side, or try a supported browser.")
    return
  }
  if (generation !== hook._generation || hook._destroyed) return

  if (!signatureMatches(bytes, meta.format.kind)) {
    clearCandidate(hook)
    setError(hook, "Use a JPG, PNG, or WebP image matching its file extension (up to 5,242,880 bytes and 8,192 pixels on either side).")
    return
  }

  let bitmap
  try {
    bitmap = await decodeImage(file, new Blob([bytes], {type: meta.format.mime}))
  } catch (_e) {
    if (generation !== hook._generation || hook._destroyed) return
    clearCandidate(hook)
    setError(hook, "That image could not be decoded. Choose a JPG, PNG, or WebP image up to 5,242,880 bytes and 8,192 pixels on either side, or try a supported browser.")
    return
  }
  if (generation !== hook._generation || hook._destroyed) return

  const width = bitmap.naturalWidth || bitmap.width
  const height = bitmap.naturalHeight || bitmap.height
  if (!validateDimensions(width, height)) {
    clearCandidate(hook)
    setError(hook, "Image dimensions must be between 1 and 8,192 pixels on either side.")
    return
  }

  const canvas = q(hook.el, "[data-profile-image-preview]")
  if (!canvas) {
    clearCandidate(hook)
    setError(hook, "Image preview is unavailable in this browser. Try a supported browser; messaging still works.")
    return
  }
  let rgba
  try {
    rgba = renderCrop(bitmap, canvas)
  } catch (_e) {
    if (generation !== hook._generation || hook._destroyed) return
    clearCandidate(hook)
    setError(hook, "Image preview failed. Try a supported browser; messaging still works.")
    return
  }
  if (generation !== hook._generation || hook._destroyed) return
  if (bitmap.close) bitmap.close()

  let encoded
  try {
    encoded = bytesToBase64(rgba)
  } catch (_e) {
    if (generation !== hook._generation || hook._destroyed) return
    clearCandidate(hook)
    setError(hook, "Image preparation failed. Try a supported browser; messaging still works.")
    return
  }
  if (generation !== hook._generation || hook._destroyed) return
  hook._preparing = false
  hook._candidateBase64 = encoded
  const candidate = q(hook.el, "[data-profile-image-candidate]")
  if (candidate) candidate.hidden = false
  setStatus(hook, "Preview ready. Save to use this crop.")
  refreshButtons(hook)
}

function submitMutation(hook, eventName, payload, kind) {
  if (hook._pending) return
  if (hook._disconnected) {
    setError(hook, "Connection lost. Editing is paused; reload before trying again.")
    return
  }
  const generation = (hook._generation = (hook._generation || 0) + 1)
  hook._pending = true
  setError(hook, null)
  setStatus(hook, kind === "save" ? "Saving…" : "Removing…")
  refreshButtons(hook)

  const reply = (response) => {
    if (hook._destroyed || generation !== hook._generation) return
    hook._pending = false
    if (response && response.ok === true) {
      const label = kind === "save" ? "Image saved" : "Image removed"
      hook._candidateBase64 = null
      hook._uncertain = false
      const confirm = q(hook.el, "[data-profile-image-remove-confirm]")
      if (confirm) confirm.hidden = true
      setStatus(hook, label)
      refreshButtons(hook)
      return
    }
    const code = response && response.code
    if (code === "invalid_image") {
      hook._candidateBase64 = null
      setError(hook, "That image could not be saved. Choose a new image and try again.")
      setStatus(hook, "")
    } else if (code === "forbidden") {
      hook._candidateBase64 = null
      setError(hook, "Editing is unavailable here. Reopen Accounts & credentials and reload the page, then try again.")
      setStatus(hook, "")
    } else if (code === "unavailable") {
      // Keep a valid preview for manual retry.
      setError(hook, "Your image could not be saved right now. Your preview is kept — try again, or reload if this keeps happening.")
      setStatus(hook, "")
    } else {
      hook._uncertain = true
      setError(hook, "The outcome of that request is uncertain. Reload the page to see your current profile image before trying again.")
      setStatus(hook, "")
    }
    refreshButtons(hook)
  }

  try {
    const pushed = hook.pushEvent(eventName, payload, reply)
    if (pushed && typeof pushed.catch === "function") {
      pushed.catch(() => reply(undefined))
    }
  } catch (_e) {
    reply(undefined)
  }
}

export const ProfileImage = {
  mounted() {
    this._generation = 0
    this._candidateBase64 = null
    this._pending = false
    this._destroyed = false
    this._uncertain = false
    this._preparing = false
    this._disconnected = false

    const mode = this.el.dataset && this.el.dataset.profileImageMode
    if (mode !== "accounts") {
      bindFallbackImages(this)
      return
    }

    if (!editable(this)) {
      setStatus(this, "Profile editing unavailable")
    }

    const input = q(this.el, "[data-profile-image-input]")
    if (input) {
      input.addEventListener("change", () => {
        const files = input.files ? Array.from(input.files) : []
        // Reset so re-selecting the same file after cancel/rejection fires change again.
        input.value = ""
        handleSelection(this, files)
      })
    }
    const save = q(this.el, "[data-profile-image-save]")
    if (save) {
      save.addEventListener("click", () => {
        if (!this._candidateBase64 || this._pending || this._uncertain) return
        submitMutation(this, "save_profile_image", {profile_pixels: this._candidateBase64}, "save")
      })
    }
    const cancel = q(this.el, "[data-profile-image-cancel]")
    if (cancel) {
      cancel.addEventListener("click", () => {
        if (this._pending) return
        const confirm = q(this.el, "[data-profile-image-remove-confirm]")
        if (confirm) confirm.hidden = true
        const input = q(this.el, "[data-profile-image-input]")
        if (input) input.value = ""
        clearCandidate(this, "")
      })
    }
    // LiveView can add these controls after the first save or a read error.
    this._onPickerClick = (event) => {
      if (event.target.closest("[data-profile-image-remove]")) {
        if (this._pending || this._uncertain || this._disconnected) return
        const confirm = q(this.el, "[data-profile-image-remove-confirm]")
        if (confirm) confirm.hidden = false
      } else if (event.target.closest("[data-profile-image-reload]")) {
        window.location.reload()
      }
    }
    this.el.addEventListener("click", this._onPickerClick)
    const keep = q(this.el, "[data-profile-image-remove-cancel]")
    if (keep) {
      keep.addEventListener("click", () => {
        const confirm = q(this.el, "[data-profile-image-remove-confirm]")
        if (confirm) confirm.hidden = true
      })
    }
    const confirmBtn = q(this.el, "[data-profile-image-remove-confirm-btn]")
    if (confirmBtn) {
      confirmBtn.addEventListener("click", () => {
        if (this._pending || this._uncertain || this._disconnected) return
        submitMutation(this, "remove_profile_image", {}, "remove")
      })
    }
    bindFallbackImages(this)
    refreshButtons(this)
  },

  updated() {
    if (this._destroyed) return
    // A background committed change refreshes the saved display; it never
    // replaces a local candidate (candidate state lives on this instance).
    bindFallbackImages(this)
    if (this.el.dataset && this.el.dataset.profileImageMode === "accounts") {
      refreshButtons(this)
    }
  },

  disconnected() {
    this._disconnected = true
    if (this._pending) {
      // Never replay an in-flight mutation after reconnect; its outcome is
      // uncertain until committed state is reloaded.
      this._pending = false
      this._uncertain = true
      this._generation = (this._generation || 0) + 1
    }
    if (this.el.dataset && this.el.dataset.profileImageMode === "accounts") {
      setError(
        this,
        "Connection lost. Editing is paused; reconnecting reloads your committed profile image. Reload the page before trying again if a change was in flight."
      )
      refreshButtons(this)
    }
  },

  reconnected() {
    this._disconnected = false
    bindFallbackImages(this)
    if (this.el.dataset && this.el.dataset.profileImageMode === "accounts") {
      if (this._uncertain) {
        setError(
          this,
          "The outcome of your last request is uncertain. Reload the page to see your current profile image before trying again."
        )
      }
      refreshButtons(this)
    }
  },

  destroyed() {
    if (this._onPickerClick) this.el.removeEventListener("click", this._onPickerClick)
    this._destroyed = true
    this._generation = (this._generation || 0) + 1
    this._candidateBase64 = null
    this._pending = false
    this._preparing = false
  },
}

export default ProfileImage
