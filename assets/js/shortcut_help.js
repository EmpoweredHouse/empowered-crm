const editing = "input, textarea, select, [role=textbox], [role=searchbox], [role=combobox], [role=listbox]"
const overlays = [
  "dialog[open]", "[role=dialog]:not([hidden])", "[role=alertdialog]:not([hidden])",
  "[role=combobox][aria-expanded=true]", "#nav-open[aria-expanded=true]"
].join(", ")

function inField(target) {
  return target.isContentEditable || target.closest?.(editing)
}

function helpKey(event) {
  // Shift may produce "?" and Safari can end composition just before keydown.
  return event.key === "?" && !event.defaultPrevented && !event.repeat &&
    !event.ctrlKey && !event.altKey && !event.metaKey &&
    !event.isComposing && event.keyCode !== 229 && !inField(event.target)
}

function available(control) {
  return control?.isConnected && !control.closest(":disabled, [aria-disabled=true], [inert], [hidden], [aria-hidden=true]") &&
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

export default {
  mounted() {
    const page = document.getElementById("workspace-page")
    const trigger = this.el.querySelector("#help-open")
    const key = trigger.querySelector("[data-help-key]")
    const dialog = this.el.querySelector("#shortcut-help")
    const close = this.el.querySelector("#help-close")
    const hints = this.el.querySelectorAll("[data-action]")
    let opener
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
      const hideKey = Boolean(blocked || inField(focus))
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
      dialog.showModal()
    }

    trigger.addEventListener("click", event => open(trigger, event), options)
    document.addEventListener("keydown", event => {
      if (helpKey(event)) open(document.activeElement, event)
    }, options)
    // Close is the sole tab stop. A native modal can still tab into browser chrome.
    dialog.addEventListener("keydown", event => {
      if (event.key === "Tab") event.preventDefault()
    }, options)
    close.addEventListener("click", () => dialog.close(), options)
    dialog.addEventListener("close", () => {
      if (dialog.open) return
      if (opener?.isConnected) opener.focus({preventScroll: true})
      if (document.activeElement !== opener || opener === document.body) trigger.focus({preventScroll: true})
      opener = null
      this.schedule()
    }, options)

    // A patch may replace a focused node without firing blur, or change a
    // suggestion while the layout itself stays mounted.
    this.observer = new MutationObserver(this.schedule)
    this.observer.observe(page, {
      subtree: true, childList: true, characterData: true, attributes: true,
      attributeFilter: ["disabled", "hidden", "inert", "aria-disabled", "aria-hidden", "aria-label", "aria-expanded", "class", "style", "open"]
    })
    this.observer.observe(document.getElementById("nav-open"), {attributeFilter: ["aria-expanded"]})
    // Focus changes need to precede the next keystroke, even in a throttled tab.
    document.addEventListener("focusin", refresh, options)
    document.addEventListener("focusout", this.schedule, options)
    window.addEventListener("resize", this.schedule, options)
    refresh()
  },
  updated() { this.schedule() },
  reconnected() { this.schedule() },
  destroyed() {
    this.events.abort()
    this.observer.disconnect()
    cancelAnimationFrame(this.frame)
  }
}
