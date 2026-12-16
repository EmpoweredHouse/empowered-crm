// The server owns every destination. Both Enter and pointer activate its rendered option.
export default {
  mounted() {
    this.events = new AbortController()
    const options = {signal: this.events.signal}
    const trigger = document.getElementById("search-open")
    const dialog = this.el.querySelector("dialog")
    const input = this.el.querySelector("input")
    const close = this.el.querySelector("#search-close")
    const results = this.el.querySelector("#palette-results")
    let opener, revision = 0, selected, composing = false
    const choices = () => results.hidden ? [] : Array.from(results.querySelectorAll("[role=option]"))
    const select = (choice, scroll = false) => {
      selected?.setAttribute("aria-selected", "false")
      selected = choice
      if (!choice) return input.removeAttribute("aria-activedescendant")
      choice.setAttribute("aria-selected", "true")
      input.setAttribute("aria-activedescendant", choice.id)
      if (scroll) choice.scrollIntoView({block: "nearest"})
    }
    const hide = () => {
      select(null)
      input.setAttribute("aria-expanded", "false")
      results.hidden = true
    }
    this.refresh = () => {
      if (composing || !dialog.open || results.dataset.revision !== String(revision)) return hide()
      results.hidden = false
      const first = choices()[0]
      input.setAttribute("aria-expanded", String(Boolean(first)))
      select(first, true)
    }
    const dismiss = (restore = true) => {
      if (!dialog.open) return
      hide()
      input.value = ""
      composing = false
      dialog.close()
      if (restore) {
        this.pushEvent("palette:close", {})
        const target = opener?.isConnected && opener !== document.body ? opener : trigger
        target.focus({preventScroll: true})
        if (document.activeElement !== target) trigger.focus({preventScroll: true})
      }
      opener = null
    }
    const open = event => {
      if (dialog.open) return
      opener = event.detail ? event.currentTarget : document.activeElement
      // LiveView suppresses phx-click on a locked trigger. Send all three
      // lifecycle events through this hook and never reuse an old revision.
      hide()
      this.pushEvent("palette:open", {revision: ++revision})
      dialog.showModal()
      input.focus()
    }
    trigger.addEventListener("click", open, options)
    document.getElementById("workspace-search")?.addEventListener("click", open, options)
    dialog.addEventListener("cancel", event => {
      event.preventDefault()
      dismiss()
    }, options)
    close.addEventListener("click", () => dismiss(), options)
    dialog.addEventListener("click", event => {
      if (event.target !== dialog) return
      const {top, left, bottom, right} = dialog.getBoundingClientRect()
      if (event.clientX < left || event.clientX > right || event.clientY < top || event.clientY > bottom) dismiss()
    }, options)
    const search = () => {
      if (!dialog.open) return
      hide()
      this.pushEvent("palette:input", {term: input.value, revision: ++revision})
    }
    input.addEventListener("compositionstart", () => { composing = true; hide() }, options)
    input.addEventListener("compositionend", () => {
      composing = false
      if (dialog.open) search()
    }, options)
    input.addEventListener("input", () => { if (!composing) search() }, options)
    results.addEventListener("pointermove", event => {
      const choice = event.target.closest("[role=option]")
      if (choice && choice !== selected) select(choice)
    }, options)
    results.addEventListener("mousedown", event => event.preventDefault(), options)
    dialog.addEventListener("keydown", event => {
      if (composing || event.isComposing || event.keyCode === 229 || event.defaultPrevented) return
      if (event.key === "Tab") {
        event.preventDefault()
        const next = event.target === input ? close : input
        next.focus()
        return
      }
      if (event.target !== input || event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return
      if (event.key === "Enter") {
        event.preventDefault()
        if (!event.repeat && !results.hidden && selected?.isConnected) selected.click()
      } else if (["ArrowDown", "ArrowUp"].includes(event.key)) {
        event.preventDefault()
        const items = choices()
        const delta = event.key === "ArrowUp" ? -1 : 1
        if (items.length) select(items[(items.indexOf(selected) + delta + items.length) % items.length], true)
      }
    }, options)
    this.handleEvent("palette-focus", ({form, revision: origin}) => {
      // A new page starts at zero. Same-page replies belong to one open dialog.
      if (origin !== revision || composing || (origin !== 0 && !dialog.open)) return
      if (dialog.open) {
        dismiss(false)
        this.pushEvent("palette:close", {})
      }
      document.getElementById(form)?.querySelector("input:not([type=hidden]):not(:disabled)")?.focus()
    })
    this.reset = () => dismiss(false)
    window.addEventListener("pagehide", this.reset, options)
  },
  updated() { this.refresh() },
  disconnected() { this.reset() },
  destroyed() {
    this.events.abort()
    this.reset()
  }
}
