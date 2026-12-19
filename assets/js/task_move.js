// Keep only one opaque intent per tab and route. Recovery never sends it.
export const TaskMove = {
  mounted() {
    this.key = "crm:move:" + location.pathname
    this.restore = () => { this.el.hidden = !sessionStorage.getItem(this.key) }
    this.restore()
    const listener = new AbortController()
    this.cleanup = () => listener.abort()
    document.addEventListener("keydown", event => {
      const menu = event.target.closest("[data-task-actions][open]")
      if (event.key === "Escape" && menu) {
        if (menu.closest("#task-workspace")) event.preventDefault()
        menu.open = false
        menu.querySelector("summary").focus()
      }
    }, {signal: listener.signal})
    document.addEventListener("click", event => {
      const button = event.target.closest('[phx-click="move_task"]')
      if (!button) return
      const submission = button.getAttribute("phx-value-submission")
      const status = button.getAttribute("phx-value-status")
      if (sessionStorage.getItem(this.key)) {
        event.preventDefault()
        event.stopImmediatePropagation()
        this.restore()
        this.el.querySelector("[data-retry]").focus()
        return
      }
      sessionStorage.setItem(this.key, JSON.stringify({submission, status}))
      const menu = button.closest("details")
      // Closing details hides the focused button. Give the workspace a stable
      // focus target before the move, so a late reply cannot override a new one.
      if (menu.closest("#task-workspace")) {
        if (button === document.activeElement) menu.querySelector("summary").focus()
      } else this.focusAfterMove = menu.id
      menu.open = false
    }, {capture: true, signal: listener.signal})
    this.el.querySelector("[data-retry]").onclick = () => {
      const pending = sessionStorage.getItem(this.key)
      if (pending) this.pushEvent("move_task", JSON.parse(pending))
    }
    this.el.querySelector("[data-dismiss]").onclick = () => {
      sessionStorage.removeItem(this.key)
      this.restore()
    }
    this.handleEvent("task-move-result", ({submission}) => {
      const pending = sessionStorage.getItem(this.key)
      if (pending && JSON.parse(pending).submission === submission) sessionStorage.removeItem(this.key)
      this.restore()
      const menu = document.getElementById(this.focusAfterMove)
      menu?.querySelector("summary")?.focus({preventScroll: true})
      this.focusAfterMove = null
    })
  },
  reconnected() { this.restore() },
  destroyed() { this.cleanup() },
}

export const TaskBoard = {
  mounted() {
    let card
    const reset = () => {
      this.el.querySelectorAll("[data-over]").forEach(el => delete el.dataset.over)
      card?.removeAttribute("aria-grabbed")
      card = null
    }
    const action = column => column && card?.querySelector('[phx-value-status="' + column.dataset.column + '"]')
    this.el.ondragstart = event => {
      card = event.target.closest('article[draggable="true"]')
      if (!card) return
      event.dataTransfer.effectAllowed = "move"
      event.dataTransfer.setData("text/plain", "Task")
      card.setAttribute("aria-grabbed", "true")
    }
    this.el.ondragover = event => {
      const target = event.target.closest("[data-column]")
      this.el.querySelectorAll("[data-over]").forEach(el => delete el.dataset.over)
      if (!action(target)) return
      event.preventDefault()
      target.dataset.over = ""
    }
    this.el.ondrop = event => {
      event.preventDefault()
      action(event.target.closest("[data-column]"))?.click()
      reset()
    }
    this.el.ondragend = reset
  },
}
