function paint() {
  this.el.querySelectorAll("[data-swatch]").forEach(element => {
    element.style.setProperty("background-color", element.dataset.swatch)
  })
}

export default {
  mounted() {
    paint.call(this)
    this.copy = async event => {
      const button = event.target.closest("[data-copy-from]")
      if (!button) return

      const source = document.getElementById(button.dataset.copyFrom)
      if (!source) return
      const text = typeof source.value === "string" ? source.value : source.textContent || ""
      try {
        await navigator.clipboard.writeText(text)
        button.textContent = "Copied ✓"
      } catch {
        if (typeof source.select === "function") source.select()
        button.textContent = "Select and copy"
      }
      clearTimeout(this.timer)
      this.timer = setTimeout(() => {
        this.el.querySelectorAll("[data-copy-from]").forEach(el => {
          el.textContent = "Copy"
        })
      }, 1800)
    }
    this.el.addEventListener("click", this.copy)
  },
  updated: paint,
  destroyed() {
    clearTimeout(this.timer)
    this.el.removeEventListener("click", this.copy)
  },
}
