// Classic script inside the opaque preview. Commands never contain code,
// selectors or markup. The parent controls digest and generation.
;(() => {
  const {parentOrigin, frameDigest, bridgeVersion} = document.currentScript.dataset
  if (parent === window || bridgeVersion !== "1" || !/^https?:\/\/[^/]+$/.test(parentOrigin) ||
      !/^[a-f0-9]{64}$/.test(frameDigest)) return

  let generation, mode, selected, highlighted, editing
  const post = (kind, payload = {}) => {
    const data = {kind, payload, generation, digest: frameDigest, version: 1}
    if (generation && JSON.stringify(data).length <= 32768) parent.postMessage(data, parentOrigin)
  }
  const children = node => Array.from(node.children).filter(child => !child.matches("script,style"))
  function pathFor(element) {
    const path = []
    for (let n = element; n && n !== document.body; n = n.parentElement) {
      if (!n.parentElement || path.length >= 32) return null
      const index = children(n.parentElement).indexOf(n)
      if (index < 0) return null
      path.unshift(index)
    }
    return path.length ? path : null
  }
  function resolve(path) {
    if (!Array.isArray(path) || !path.length || path.length > 32 || !path.every(Number.isInteger)) return null
    return path.reduce((node, position) => node && children(node)[position], document.body)
  }
  function describe(node) {
    if (!node || !document.body?.contains(node)) return null
    const body_path = pathFor(node)
    if (!body_path) return null
    const r = node.getBoundingClientRect()
    const bp = value => Math.min(10000, Math.max(0, Math.round(value * 10000)))
    return {tag: node.localName, body_path, dom_id: node.id.slice(0, 32),
      classes: Array.from(node.classList).filter(s => s.length <= 32).slice(0, 32),
      text_prefix: (node.textContent || "").trim().slice(0, 120),
      box: [bp(r.x / innerWidth), bp(r.y / innerHeight), bp(r.width / innerWidth), bp(r.height / innerHeight)]}
  }
  const hotspot = "[data-pg-link-screen],[data-pg-link-target],[data-pg-link-surface],a[href$='.html']"
  const css = document.createElement("style")
  css.textContent = '[data-ds-hover]{outline:2px solid #078e7c!important;outline-offset:-2px!important}' +
    '[data-ds-selected]{outline:3px solid #286cdd!important;outline-offset:-3px!important}' +
    'html[data-ds-pulse] :is(' + hotspot + '){outline:3px dashed #b54e14!important;cursor:pointer}' +
    '@media(prefers-reduced-motion:no-preference){html[data-ds-pulse] :is(' + hotspot +
    '){animation:ds-pulse 1.5s ease-in-out infinite}@keyframes ds-pulse{50%{outline-offset:4px}}}'
  ;(document.head || document.documentElement).append(css)
  function highlight(node) {
    highlighted?.removeAttribute("data-ds-hover")
    highlighted = node
    node?.setAttribute("data-ds-hover", "")
  }
  function select(node, notify = true) {
    const target = describe(node)
    if (!target) return
    selected?.removeAttribute("data-ds-selected")
    selected = node
    selected.setAttribute("data-ds-selected", "")
    if (notify) post("select", {target})
  }
  function finishInline(save) {
    if (!editing) return
    const {node, original, target, previous} = editing
    editing = null
    const text = node.textContent
    node.textContent = original
    if (previous === null) node.removeAttribute("contenteditable")
    else node.setAttribute("contenteditable", previous)
    if (save && original !== text) post("copy", {target, original, text})
  }
  window.addEventListener("message", event => {
    const data = event.data
    if (event.source !== parent || event.origin !== parentOrigin || data?.digest !== frameDigest ||
        data.version !== 1 || typeof data.generation !== "string" || !/^[a-f0-9]{32}$/.test(data.generation)) return
    try { if (JSON.stringify(data).length > 4096) return } catch { return }
    if (data.kind === "init") generation = data.generation
    if (generation !== data.generation) return
    if (data.kind === "init" || data.kind === "mode") {
      if (data.mode !== mode) {
        finishInline(false)
        highlight(null)
        selected?.removeAttribute("data-ds-selected")
        selected = null
      }
      mode = data.mode
      document.documentElement.toggleAttribute("data-ds-pulse", mode === "play" && data.pulse === true)
    } else if (mode === "edit" || mode === "pick") {
      if (data.kind === "hover") highlight(resolve(data.path))
      if (data.kind === "select") select(resolve(data.path))
      if (data.kind === "focus") select(resolve(data.path), false)
      if (data.kind === "parent") select(selected?.parentElement)
    }
  })
  document.addEventListener("pointerover", event => {
    if (mode === "pick" || mode === "edit") highlight(event.target)
  }, true)
  document.addEventListener("pointerleave", () => highlight(null))
  document.addEventListener("click", event => {
    if (!["pick", "edit", "play"].includes(mode) || editing?.node === event.target) return
    event.preventDefault()
    event.stopImmediatePropagation()
    if (mode !== "play") return select(event.target)
    const node = event.target.closest(hotspot)
    if (!node) return
    const surface = node.dataset.pgLinkSurface?.trim()
    if (surface && /^SCRN-[0-9]{3,27}$/.test(surface)) {
      const kind = node.dataset.pgSeam?.trim().toLowerCase()
      const seam = ["cross_repo_seam", "external_seam", "branch_or_exit"].includes(kind) ? kind : "in_app"
      return post("surface", {surface, seam})
    }
    const screen = node.dataset.pgLinkScreen ?? node.dataset.pgLinkTarget ?? node.getAttribute("href")?.replace(/^\.\//, "")
    if (/^[A-Za-z0-9._-]{1,160}$/.test(screen) && !screen.includes("..")) post("play", {screen})
  }, true)
  document.addEventListener("dblclick", event => {
    const node = event.target
    if (mode !== "edit" || editing || !event.isTrusted || node.childElementCount ||
        !(node instanceof HTMLElement) || !node.textContent || node.textContent.length > 4096) return
    const target = describe(node)
    if (!target) return
    event.preventDefault()
    event.stopImmediatePropagation()
    editing = {node, target, original: node.textContent, previous: node.getAttribute("contenteditable")}
    node.setAttribute("contenteditable", "plaintext-only")
    node.focus()
    node.addEventListener("blur", () => finishInline(true), {once: true})
    window.getSelection()?.selectAllChildren(node)
  }, true)
  document.addEventListener("keydown", event => {
    if (editing && ["Escape", "Enter"].includes(event.key)) {
      event.preventDefault()
      event.stopImmediatePropagation()
      finishInline(event.key === "Enter")
    } else if (event.key === "Escape") post("escape")
  }, true)
})()
