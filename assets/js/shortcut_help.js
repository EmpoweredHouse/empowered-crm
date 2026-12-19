const editing = "input, textarea, select, [role=textbox], [role=searchbox], [role=combobox], [role=listbox]"
const overlays = [
  "dialog[open]", "[role=dialog]:not([hidden])", "[role=alertdialog]:not([hidden])",
  "[role=combobox][aria-expanded=true]", "#nav-open[aria-expanded=true]"
].join(", ")

function inField(target) {
  return target.isContentEditable || target.closest?.(editing)
}

const preference = "crm:character-shortcuts"
const chordMs = 1200
// Survive LiveView remounts even when this browser refuses storage writes.
let focusDestination
let enabled = true
try {
  enabled = localStorage.getItem(preference) !== "off"
} catch { /* Storage is optional. */ }

function characterKey(event) {
  // Shift may produce "?" or "/" and Safari can end composition just before keydown.
  return enabled &&
    !event.ctrlKey && !event.altKey && !event.metaKey && (!event.shiftKey || event.key === "?" || event.key === "/")
}

function destinations() {
  // The drawer can be collapsed on a phone. Its links still carry the member's grants.
  return Array.from(document.querySelectorAll("#crm-nav a[data-go-to][href]"))
}

function renderDestinations(section, links) {
  const template = section.querySelector("template")
  section.querySelector("ul").replaceChildren(...links.map(link => {
    const item = template.content.firstElementChild.cloneNode(true)
    item.querySelector("span").textContent = link.querySelector("[data-destination]").textContent.trim()
    item.querySelector("kbd").textContent = link.dataset.goTo.toUpperCase()
    return item
  }))
}

function searchTrigger() {
  const button = document.querySelector("button#search-open[aria-haspopup=dialog]")
  return available(button) ? button : null
}

function enabledControl(control) {
  return control?.isConnected && !control.closest(":disabled, [aria-disabled=true], [inert], [hidden], [aria-hidden=true]")
}

function available(control) {
  return enabledControl(control) &&
    control.getClientRects().length && getComputedStyle(control).visibility === "visible"
}

// Only the layout's static action controls have safe labels. A row link, favorite
// destination or arbitrary button can contain a person's name or a record value.
function actionHint(page, targets, focus) {
  if (focus === document.body) {
    for (const selector of targets) {
      const control = page.querySelector(selector)
      if (available(control)) return `Focus “${label(control)}” first`
    }
    return ""
  }

  if (inField(focus) || !available(focus)) return ""
  if (page.contains(focus) && targets.some(selector => focus.matches(selector))) return label(focus)
  if (focus.matches("a[href]")) return "Open focused link"
  if (focus.matches("button")) return "Activate focused button"
  return ""
}

function label(control) {
  return control.getAttribute("aria-label") || control.innerText.trim()
}

function taskShortcut(event, letter) {
  const workspace = document.getElementById("task-workspace")
  if (!workspace) return
  const focus = document.activeElement
  const menu = workspace.querySelector("[data-task-actions][open]")
  if (menu) {
    if (letter === "escape") {
      event.preventDefault()
      menu.open = false
      menu.querySelector("summary").focus()
    }
    return
  }

  const links = [...workspace.querySelectorAll("a[id^=open-task-]")].filter(available)
  const row = focus.closest("tr, article")
  const current = row?.querySelector("a[id^=open-task-]")
  const index = links.indexOf(current)
  let target
  switch (letter) {
    case "j":
    case "k": {
      const start = index < 0 ? (letter === "j" ? 0 : links.length - 1) : index + (letter === "j" ? 1 : -1)
      target = links[start]
      if (!target) return
      event.preventDefault()
      target.focus()
      return
    }
    case "x": {
      if (index < 0) return
      const actions = row.querySelector("[data-task-actions]")
      if (!available(actions)) return
      // Closed details hide the buttons. Only Done has a single destination.
      const buttons = actions.querySelectorAll('button[phx-click="move_task"]')
      target = current.hasAttribute("data-done")
        ? buttons.length === 1 && buttons[0]
        : actions.querySelector("button[id^=complete-]")
      if (!enabledControl(target)) return
      event.preventDefault()
      target.click()
      return
    }
    case "b":
      target = document.querySelector("a[id^=tasks-layout-]:not([aria-current])")
      break
    case "n": {
      target = document.getElementById("add-task")
      if (!available(target) || target.classList.contains("phx-click-loading")) return
      const title = document.querySelector("#task-form #task_title")
      if (title) {
        if (available(title)) {
          event.preventDefault()
          title.focus()
        }
        return
      }
      break
    }
    case "escape":
      target = document.getElementById("task-cancel") || workspace.querySelector("#preview-close")
      break
    default: return
  }
  if (!available(target)) return
  event.preventDefault()
  target.focus()
  target.click()
}

export default {
  mounted() {
    const page = document.getElementById("workspace-page")
    // A live redirect replaces the entire workspace before the new hook mounts.
    if (location.href === focusDestination) page.focus({preventScroll: true})
    focusDestination = null
    const trigger = this.el.querySelector("#help-open")
    const key = trigger.querySelector("[data-help-key]")
    const dialog = this.el.querySelector("#shortcut-help")
    const close = this.el.querySelector("#help-close")
    const hints = this.el.querySelectorAll("[data-action]")
    const toggle = dialog.querySelector("#character-shortcuts")
    const section = dialog.querySelector("[data-destinations]")
    const goHint = this.el.querySelector("[data-go-hint]")
    const pending = this.el.querySelector("[data-go-pending]")
    const searchHints = this.el.querySelectorAll("[data-search-hint]")
    let opener, timer, deadline
    // Removing an editor during IME input can skip compositionend.
    let compositionTarget
    this.reset = () => {
      if (!deadline) return
      clearTimeout(timer)
      deadline = 0
      pending.hidden = true
      goHint.hidden = !enabled || !destinations().length || key.hidden
    }
    this.events = new AbortController()
    const options = {signal: this.events.signal}

    const refresh = () => {
      cancelAnimationFrame(this.frame)
      this.frame = null
      // A pointer click opens page guidance. Keyboard help keeps the exact
      // action that had focus before the native dialog took it.
      const source = opener === trigger ? document.body : opener
      const focus = (dialog.open ? source : document.activeElement) || document.body
      const blocked = !dialog.open && document.querySelector(overlays)
      const hideKey = !enabled || compositionTarget?.isConnected || Boolean(blocked || inField(focus))
      if (hideKey && deadline) this.reset()
      toggle.checked = enabled
      dialog.querySelector("[data-character-help]").hidden = !enabled
      if (hideKey) trigger.removeAttribute("aria-keyshortcuts")
      else trigger.setAttribute("aria-keyshortcuts", "?")
      const links = destinations()
      for (const link of links) {
        const hint = link.querySelector("kbd")
        if (hint && hint.hidden !== !enabled) hint.hidden = !enabled
      }
      goHint.hidden = hideKey || Boolean(deadline) || !links.length
      section.hidden = !enabled || !links.length
      if (dialog.open && !section.hidden) renderDestinations(section, links)
      const search = searchTrigger()
      for (const hint of searchHints) hint.hidden = hideKey || !search
      if (key.hidden !== hideKey) key.hidden = hideKey
      const text = blocked || focus === trigger ? "" : actionHint(page, JSON.parse(this.el.dataset.targets), focus)
      for (const hint of hints) {
        if (hint.textContent !== text) hint.textContent = text
        hint.parentElement.querySelector("kbd").classList.toggle("hidden", focus === document.body)
        hint.parentElement.hidden = !text
      }
    }
    this.schedule = () => {
      if (this.frame == null) this.frame = requestAnimationFrame(refresh)
    }
    const open = (source, event) => {
      if (document.querySelector(overlays)) return
      event.preventDefault()
      opener = source
      this.reset()
      dialog.showModal()
      refresh()
    }

    trigger.addEventListener("click", event => open(trigger, event), options)
    toggle.addEventListener("change", () => {
      enabled = toggle.checked
      try {
        localStorage.setItem(preference, enabled ? "on" : "off")
      } catch { /* Keep the choice in memory for this tab. */ }
      this.reset()
      refresh()
    }, options)
    window.addEventListener("storage", event => {
      if (event.key !== preference && event.key !== null) return
      enabled = event.newValue !== "off"
      this.reset()
      refresh()
    }, options)

    document.addEventListener("keydown", event => {
      const waiting = deadline > performance.now()
      if (deadline) this.reset()
      if (compositionTarget?.isConnected || event.defaultPrevented || event.repeat ||
          event.isComposing || event.keyCode === 229 || inField(event.target) ||
          inField(document.activeElement) || document.querySelector(overlays)) return

      if (event.key.toLowerCase() === "k" && event.ctrlKey !== event.metaKey && !event.altKey && !event.shiftKey) {
        const search = searchTrigger()
        if (!search) return
        event.preventDefault()
        search.click()
        return
      }
      if (event.key === "Escape" && !event.ctrlKey && !event.altKey && !event.metaKey && !event.shiftKey) {
        taskShortcut(event, "escape")
        return
      }
      if (!characterKey(event)) return

      const letter = event.key.toLowerCase()
      if (waiting) {
        const link = destinations().find(link => link.dataset.goTo === letter)
        if (!link) return
        event.preventDefault()
        focusDestination = link.href
        this.js().navigate(link.href)
      } else if (letter === "g" && destinations().length) {
        event.preventDefault()
        deadline = performance.now() + chordMs
        timer = setTimeout(this.reset, chordMs)
        pending.hidden = false
        goHint.hidden = true
      } else if (event.key === "?") {
        open(document.activeElement, event)
      } else if (event.key === "/") {
        const search = searchTrigger()
        if (!search) return
        event.preventDefault()
        search.click()
      } else taskShortcut(event, letter)
    }, options)
    document.addEventListener("compositionstart", event => {
      compositionTarget = event.target
      this.reset()
      refresh()
    }, options)
    document.addEventListener("compositionend", () => {
      compositionTarget = null
      refresh()
    }, options)
    window.addEventListener("blur", () => {
      compositionTarget = null
      this.reset()
      this.schedule()
    }, options)
    for (const name of ["phx:page-loading-start", "phx:before-navigate", "phx:navigate", "pagehide"]) {
      window.addEventListener(name, this.reset, options)
    }
    dialog.addEventListener("keydown", event => {
      if (event.key !== "Tab") return
      if (event.shiftKey && event.target === close) {
        event.preventDefault()
        toggle.focus()
      } else if (!event.shiftKey && event.target === toggle) {
        event.preventDefault()
        close.focus()
      }
    }, options)
    close.addEventListener("click", () => dialog.close(), options)
    dialog.addEventListener("close", () => {
      if (dialog.open) return
      // A delayed close event must not steal focus from a newly focused field.
      if (document.activeElement === document.body || dialog.contains(document.activeElement)) {
        if (opener?.isConnected) opener.focus({preventScroll: true})
        if (document.activeElement !== opener || opener === document.body) trigger.focus({preventScroll: true})
      }
      opener = null
      this.schedule()
    }, options)

    // A patch may replace a focused node without firing blur, or change a
    // suggestion while the layout itself stays mounted.
    this.observer = new MutationObserver(() => {
      if (deadline && document.querySelector(overlays)) this.reset()
      this.schedule()
    })
    this.observer.observe(page, {
      subtree: true, childList: true, characterData: true, attributes: true,
      attributeFilter: ["disabled", "hidden", "inert", "aria-disabled", "aria-hidden", "aria-label", "aria-expanded", "class", "style", "open"]
    })
    this.observer.observe(document.getElementById("nav-open"), {attributeFilter: ["aria-expanded"]})
    this.observer.observe(document.getElementById("crm-nav"), {
      subtree: true, childList: true, attributeFilter: ["data-go-to", "href"]
    })
    // Focus changes need to precede the next keystroke, even in a throttled tab.
    document.addEventListener("focusin", () => {
      this.reset()
      refresh()
    }, options)
    document.addEventListener("focusout", event => {
      if (event.target === compositionTarget) compositionTarget = null
      this.reset()
      this.schedule()
    }, options)
    window.addEventListener("resize", this.schedule, options)
    refresh()
  },
  updated() { this.schedule() },
  disconnected() { this.reset() },
  reconnected() { this.schedule() },
  destroyed() {
    this.reset()
    this.events.abort()
    this.observer.disconnect()
    cancelAnimationFrame(this.frame)
  }
}
