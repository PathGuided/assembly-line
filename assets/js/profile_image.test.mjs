import test from "node:test"
import assert from "node:assert/strict"
import {
  ProfileImage,
  MAX_BYTES,
  MAX_DIMENSION,
  PIXEL_BYTES,
  extensionOf,
  formatForName,
  signatureMatches,
  validateFileMeta,
  validateDimensions,
  cropRegion,
  bytesToBase64,
} from "./profile_image.js"

// node --test assets/js/profile_image.test.mjs

const jpegBytes = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0, 0])
const pngBytes = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0])
const webpBytes = new Uint8Array([0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50])

test("extensions and signatures must match the final extension", () => {
  assert.equal(extensionOf("Photo.JPG"), ".jpg")
  assert.equal(extensionOf("a.jpeg"), ".jpeg")
  assert.equal(extensionOf("noext"), "")
  assert.equal(formatForName("x.png").kind, "png")
  assert.equal(formatForName("x.gif"), null)
  assert.equal(signatureMatches(jpegBytes, "jpeg"), true)
  assert.equal(signatureMatches(pngBytes, "png"), true)
  assert.equal(signatureMatches(webpBytes, "webp"), true)
  assert.equal(signatureMatches(pngBytes, "jpeg"), false)
  assert.equal(signatureMatches(webpBytes, "png"), false)
})

test("file metadata: size limits, empty MIME accepted, conflicting MIME rejected", () => {
  assert.equal(validateFileMeta({name: "a.jpg", type: "", size: 100}).ok, true)
  assert.equal(validateFileMeta({name: "a.JPG", type: "IMAGE/JPEG", size: MAX_BYTES}).ok, true)
  assert.equal(validateFileMeta({name: "a.jpg", type: "image/png", size: 100}).ok, false)
  assert.equal(validateFileMeta({name: "a.gif", type: "image/gif", size: 100}).ok, false)
  assert.equal(validateFileMeta({name: "a.png", type: "image/png", size: 0}).ok, false)
  assert.equal(validateFileMeta({name: "a.png", type: "image/png", size: MAX_BYTES + 1}).ok, false)
  assert.equal(validateFileMeta({name: "a.webp", type: "", size: 1}).ok, true)
})

test("dimensions and centered square crop", () => {
  assert.equal(validateDimensions(1, 8192), true)
  assert.equal(validateDimensions(8193, 10), false)
  assert.equal(validateDimensions(0, 10), false)
  assert.deepEqual(cropRegion(301, 200), {x: 50, y: 0, side: 200})
  assert.deepEqual(cropRegion(200, 301), {x: 0, y: 50, side: 200})
  assert.deepEqual(cropRegion(100, 100), {x: 0, y: 0, side: 100})
})

test("base64 of the 96x96 RGBA buffer is exactly 49,152 chars", () => {
  const rgba = new Uint8Array(PIXEL_BYTES).fill(0xff)
  const encoded = bytesToBase64(rgba)
  assert.equal(encoded.length, 49_152)
  assert.match(encoded, /^[A-Za-z0-9+/]+$/)
})

// Minimal fake DOM element for hook lifecycle tests.
function fakeEl(dataset = {}) {
  const listeners = {}
  const children = {
    "[data-profile-image-input]": {addEventListener(n, f) { listeners["input:" + n] = f }, files: []},
    "[data-profile-image-save]": {addEventListener(n, f) { listeners["save:" + n] = f }, hidden: true, disabled: false},
    "[data-profile-image-cancel]": {addEventListener(n, f) { listeners["cancel:" + n] = f }, hidden: true, disabled: false},
    "[data-profile-image-remove]": {addEventListener(n, f) { listeners["remove:" + n] = f }},
    "[data-profile-image-remove-cancel]": {addEventListener(n, f) { listeners["keep:" + n] = f }},
    "[data-profile-image-remove-confirm-btn]": {addEventListener(n, f) { listeners["confirm:" + n] = f }},
    "[data-profile-image-candidate]": {hidden: true},
    "[data-profile-image-error]": {hidden: true, textContent: ""},
    "[data-profile-image-status]": {textContent: ""},
    "[data-profile-image-preview]": {
      width: 0, height: 0,
      getContext: () => ({
        clearRect() {},
        drawImage() {},
        getImageData: () => ({data: new Uint8ClampedArray(PIXEL_BYTES).fill(255)}),
      }),
    },
  }
  return {
    dataset: {profileImageMode: "accounts", profileEditable: "true", ...dataset},
    _listeners: listeners,
    addEventListener(name, fn) { listeners[name] = fn },
    removeEventListener(name) { delete listeners[name] },
    _children: children,
    querySelector(sel) { return children[sel] || null },
    querySelectorAll(sel) { return sel.includes("reload") ? [] : [] },
  }
}

test("remove can be used after the first save without remounting", () => {
  const el = fakeEl()
  const button = el._children["[data-profile-image-remove]"]
  delete el._children["[data-profile-image-remove]"]
  const confirm = el._children["[data-profile-image-remove-confirm]"] = {hidden: true}
  const hook = Object.assign(Object.create(ProfileImage), {el})
  hook.mounted()
  el._children["[data-profile-image-remove]"] = button
  hook.updated()
  el._listeners.click({target: {closest: sel => el.querySelector(sel)}})
  assert.equal(confirm.hidden, false)
  hook.destroyed()
})

test("hook discards stale selection results after cancel/destroy", async () => {
  const el = fakeEl()
  const hook = Object.create(ProfileImage)
  hook.el = el
  let resolveBitmap
  globalThis.createImageBitmap = () =>
    new Promise((resolve) => { resolveBitmap = resolve })
  globalThis.Blob = class { constructor(parts) { this.parts = parts } }
  // Some environments need createImageBitmap fallback path exercised; Blob
  // with arrayBuffer-backed fake file:
  const file = {
    name: "photo.jpg",
    type: "image/jpeg",
    size: jpegBytes.length,
    arrayBuffer: async () => jpegBytes.buffer.slice(0),
  }
  hook.mounted()
  const pending = (async () => {
    el._children["[data-profile-image-input]"].files = [file]
    el._listeners["input:change"]()
    await new Promise((r) => setTimeout(r, 10))
    hook.destroyed()
    resolveBitmap({width: 10, height: 10, close() {}})
    await new Promise((r) => setTimeout(r, 10))
  })()
  await pending
  assert.equal(hook._candidateBase64, null)
  assert.equal(el._children["[data-profile-image-candidate]"].hidden, true)
})

test("hook suppresses duplicate submissions while pending", async () => {
  const el = fakeEl()
  const hook = Object.create(ProfileImage)
  hook.el = el
  const pushed = []
  hook.pushEvent = (event, payload, reply) => {
    pushed.push([event, payload])
    hook._reply = reply
  }
  hook.mounted()
  hook._candidateBase64 = "x".repeat(49_152)
  el._listeners["save:click"]()
  el._listeners["save:click"]()
  assert.equal(pushed.length, 1)
  assert.equal(pushed[0][0], "save_profile_image")
  assert.equal(Object.keys(pushed[0][1]).length, 1)
  hook._reply({ok: true, version: "v1"})
  assert.equal(hook._candidateBase64, null)
  assert.match(el._children["[data-profile-image-status]"].textContent, /Image saved/)
})

test("zero-file picker leaves state intact", async () => {
  const el = fakeEl()
  const hook = Object.create(ProfileImage)
  hook.el = el
  hook.mounted()
  hook._candidateBase64 = "keep-me"
  el._children["[data-profile-image-input]"].files = []
  el._listeners["input:change"]()
  await new Promise((r) => setTimeout(r, 5))
  assert.equal(hook._candidateBase64, "keep-me")
})

test("zero-file picker preserves the uncertain guard and generation", async () => {
  const el = fakeEl()
  const hook = Object.create(ProfileImage)
  hook.el = el
  hook.mounted()
  hook._candidateBase64 = "keep-me"
  hook._uncertain = true
  const generation = hook._generation
  el._children["[data-profile-image-input]"].files = []
  el._listeners["input:change"]()
  await new Promise((r) => setTimeout(r, 5))
  assert.equal(hook._candidateBase64, "keep-me")
  assert.equal(hook._uncertain, true)
  assert.equal(hook._generation, generation)
})

test("selection during pending mutation is ignored", async () => {
  const el = fakeEl()
  const hook = Object.create(ProfileImage)
  hook.el = el
  hook.pushEvent = () => {}
  hook.mounted()
  hook._candidateBase64 = "x".repeat(49_152)
  el._listeners["save:click"]()
  assert.equal(hook._pending, true)
  const generation = hook._generation
  el._children["[data-profile-image-input]"].files = [
    {name: "photo.jpg", type: "image/jpeg", size: jpegBytes.length, arrayBuffer: async () => jpegBytes.buffer.slice(0)},
  ]
  el._listeners["input:change"]()
  await new Promise((r) => setTimeout(r, 5))
  assert.equal(hook._generation, generation)
  assert.equal(hook._candidateBase64, "x".repeat(49_152))
})

test("cancel is visible while preparing and controls disable while disconnected", () => {
  const el = fakeEl()
  const hook = Object.create(ProfileImage)
  hook.el = el
  hook.pushEvent = () => {}
  hook.mounted()
  hook._preparing = true
  hook.updated()
  assert.equal(el._children["[data-profile-image-cancel]"].hidden, false)

  hook._candidateBase64 = "x".repeat(49_152)
  el._listeners["save:click"]()
  assert.equal(hook._pending, true)
  hook.disconnected()
  assert.equal(hook._pending, false)
  assert.equal(hook._uncertain, true)
  assert.equal(el._children["[data-profile-image-input]"].disabled, true)
  assert.equal(el._children["[data-profile-image-save]"].disabled, true)
  hook.reconnected()
  assert.equal(hook._disconnected, false)
  assert.equal(el._children["[data-profile-image-input]"].disabled, false)
  assert.match(el._children["[data-profile-image-error]"].textContent, /uncertain/)
})

test("fallback text resets after removal and stale load callbacks are ignored", () => {
  const listeners = {}
  const textEl = {style: {visibility: "hidden"}, parentElement: {querySelector: () => null}}
  const img = {
    dataset: {version: "v1"},
    complete: false,
    naturalWidth: 0,
    _src: "/profile-images/v1",
    getAttribute(n) { return n === "src" ? this._src : this.dataset.version },
    addEventListener(n, f) { listeners[n] = f },
    classList: {
      classes: new Set(),
      add(c) { this.classes.add(c) },
      remove(c) { this.classes.delete(c) },
    },
    parentElement: {querySelector: () => textEl},
  }
  let includeImg = true
  const el = {
    dataset: {profileImageMode: "avatar"},
    querySelector: () => null,
    querySelectorAll(sel) {
      if (sel.includes("data-profile-image-img")) return includeImg ? [img] : []
      if (sel.includes("fallback-text")) return [textEl]
      return []
    },
  }
  const hook = Object.create(ProfileImage)
  hook.el = el
  hook.mounted()

  // Replacement: a late callback from the old URL must not reveal v2.
  img.dataset.version = "v2"
  img._src = "/profile-images/v2"
  textEl.style.visibility = "hidden"
  listeners.load()
  assert.equal(img.classList.classes.has("hidden"), true)
  assert.equal(textEl.style.visibility, "hidden")

  // Removal: with no <img> left in the wrapper, fallback text becomes visible.
  includeImg = false
  hook.updated()
  assert.equal(textEl.style.visibility, "")
})

test("uncertain outcome disables remove/confirm; cancel closes confirmation and resets input", async () => {
  const el = fakeEl()
  el._children["[data-profile-image-remove-confirm]"] = {hidden: false}
  const hook = Object.create(ProfileImage)
  hook.el = el
  hook.pushEvent = () => {}
  hook.mounted()
  hook._uncertain = true
  hook.updated()
  assert.equal(el._children["[data-profile-image-remove]"].disabled, true)
  assert.equal(el._children["[data-profile-image-remove-confirm-btn]"].disabled, true)

  el._children["[data-profile-image-input]"].value = "C:\\photo.jpg"
  el._listeners["cancel:click"]()
  assert.equal(el._children["[data-profile-image-remove-confirm]"].hidden, true)
  assert.equal(el._children["[data-profile-image-input]"].value, "")
})

test("change listener resets the input value so the same file can be reselected", async () => {
  const el = fakeEl()
  const hook = Object.create(ProfileImage)
  hook.el = el
  hook.mounted()
  el._children["[data-profile-image-input]"].value = "C:\\photo.jpg"
  el._children["[data-profile-image-input]"].files = []
  el._listeners["input:change"]()
  assert.equal(el._children["[data-profile-image-input]"].value, "")
})
