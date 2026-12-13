// Keep focus in the inline editor on open, then restore its trigger on close.
export default {
  mounted() {
    this.onKey = event => {
      if (event.key === "Escape" && this.el.dataset.panel && !event.isComposing) {
        event.preventDefault()
        event.stopPropagation()
        this.pushEvent("directory:cancel", {})
      }
    }
    this.el.addEventListener("keydown", this.onKey)
  },
  beforeUpdate() {
    this.trigger = this.el.querySelector("[aria-expanded=true]")
    this.previous = this.el.dataset.panel
    this.focused = this.el.contains(document.activeElement)
  },
  updated() {
    if (this.el.dataset.panel !== this.previous) {
      if (this.el.dataset.panel) {
        this.el.querySelector("#directory-panel :is(input, select, button:enabled)")?.focus()
      } else if (this.focused) {
        this.trigger?.focus()
      }
    }
    if (this.focused && document.activeElement === document.body) {
      this.el.querySelector("#directory-retry, #directory-editor select, input")?.focus()
    }
  },
  destroyed() {
    this.el.removeEventListener("keydown", this.onKey)
  },
}
