// The same panel is a non-modal sidebar at the lg breakpoint.
export const MobileDrawer = {
  mounted() {
    this.mobile = matchMedia("(width < 64rem)")
    this.syncDrawer = () => {
      const open = this.mobile.matches && this.el.dataset.mobileOpen === "true"
      if (!open) return this.releaseDrawer()
      if (this.background) return

      this.background = []
      for (let node = this.el; node && !node.hasAttribute("data-phx-main"); node = node.parentElement) {
        for (const sibling of node.parentElement.children) {
          if (sibling === node || sibling.inert) continue
          sibling.inert = true
          this.background.push(sibling)
        }
      }
      this.el.setAttribute("role", "dialog")
      this.el.setAttribute("aria-modal", "true")
      this.el.querySelector("#close-drawer-btn").focus()
    }
    this.mobile.addEventListener("change", this.syncDrawer)
    this.el.onkeydown = event => {
      if (this.background && event.key === "Escape") {
        event.preventDefault()
        this.el.querySelector("#close-drawer-btn").click()
      }
    }
    this.syncDrawer()
  },

  updated() { this.syncDrawer() },

  releaseDrawer() {
    if (!this.background) return
    for (const sibling of this.background) sibling.inert = false
    this.background = null
    this.el.removeAttribute("role")
    this.el.removeAttribute("aria-modal")
    if (this.mobile.matches) document.getElementById("mobile-drawer-toggle-btn")?.focus()
  },

  destroyed() {
    this.mobile.removeEventListener("change", this.syncDrawer)
    this.releaseDrawer()
  },
}
