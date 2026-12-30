// Keep editor state mounted while the user decides how to resolve a draft.
export const WorkspaceGuard = {
  mounted() {
    this.controller = new AbortController()
    const {signal} = this.controller
    const guard = event => {
      if (this.el.dataset.editing !== "true" || this.el.contains(event.target)) return
      if (!event.target.closest("a, button, [phx-click], [data-phx-link]")) return
      event.preventDefault()
      event.stopImmediatePropagation()
      this.pushEventTo(this.el, "navigation_blocked", {})
    }
    window.addEventListener("click", guard, {signal, capture: true})

    // Same-document history traversal skips beforeunload. Keep the mounted
    // editor in place and return to its history entry before LiveView patches.
    const index = () => window.navigation?.currentEntry?.index ?? history.state?.position
    const origin = index()
    let returning = false
    window.addEventListener("popstate", event => {
      if (!returning && this.el.dataset.editing !== "true") return
      const offset = origin - index()
      if (!Number.isFinite(offset)) return
      event.stopImmediatePropagation()
      returning = offset !== 0
      if (returning) {
        history.go(offset)
        this.pushEventTo(this.el, "navigation_blocked", {})
      }
    }, {signal, capture: true})
  },
  destroyed() { this.controller.abort() },
}
