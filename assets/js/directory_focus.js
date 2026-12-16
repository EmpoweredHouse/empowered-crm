// The server chooses the row. The browser only remembers a scroll offset for
// the opaque return reference, including when a full page is reloaded.
const scrollKey = url => "crm:directory:" + new URL(url, location.origin).searchParams.get("focus")
const rowLink = (kind, id) => document.getElementById("open-" + kind + "-" + id)

export default {
  mounted() {
    const name = "a[id^='open-" + this.el.dataset.kind + "-']"
    const bindRow = (row, replace = false) => {
      this.opener = true
      this.scroll = window.scrollY
      const {id, href} = row
      const binding = {}
      this.binding = binding
      this.pushEvent("directory:bind", {query: new URL(href).search.slice(1)}, reply => {
        if (this.binding !== binding) return
        const current = document.getElementById(id)
        if (!reply?.to || !this.el.contains(current) || current.href !== href ||
            !this.el.closest(".phx-connected")) return this.cancel()
        binding.to = reply.to
        this.js().patch(reply.to, {replace})
      })
    }
    // Keep only the latest activation, never a detached node or an old href.
    this.cancel = () => {
      this.patch = this.queued = this.binding = undefined
    }
    this.start = ({detail}) => {
      if (detail.kind === "redirect" || detail.kind === "error") this.cancel()
      if (detail.kind !== "patch") return
      if (this.binding?.to !== detail.to) this.queued = undefined
      this.patch = detail
      this.binding = undefined
    }
    this.finish = ({detail}) => {
      if (detail !== this.patch) return
      const queued = this.queued
      this.cancel()
      if (!queued || !this.el.isConnected || !this.el.closest(".phx-connected")) return
      const url = new URL(detail.to, location.href)
      const selected = url.searchParams.get("preview")
      const current = new URL(location.href)
      if (url.pathname !== current.pathname || url.search !== current.search ||
          selected !== (this.el.dataset.selected || null)) return
      const link = document.getElementById(queued)
      if (!this.el.contains(link)) return
      // An immediate switch via Close is a single history step. Keep the
      // previous preview behind it, without replacing a settled list or Back.
      if (link.matches(name)) bindRow(link, !selected && !detail.pop)
      else link.click()
    }
    // Back and Forward skip page-loading. Their matching server event runs
    // after the DOM patch, including when the selection did not change.
    this.navigate = ({detail}) => {
      if (!detail.pop) {
        if (this.binding || this.patch?.pop) this.cancel()
        return
      }
      this.cancel()
      if (detail.patch) this.patch = {to: detail.href, pop: true}
    }
    this.handleEvent("directory:opened", ({query}) => {
      const detail = this.patch
      if (detail?.pop && location.search.slice(1) === (query || "")) {
        queueMicrotask(() => this.finish({detail}))
      }
    })
    this.supersede = event => {
      if (event.target.closest("[phx-hook=Directory], [phx-change='directory:search'], [phx-click^='directory:']")) {
        this.binding = this.queued = undefined
      }
    }
    window.addEventListener("phx:page-loading-start", this.start)
    window.addEventListener("phx:page-loading-stop", this.finish)
    window.addEventListener("phx:navigate", this.navigate)
    for (const type of ["input", "submit", "click"]) document.addEventListener(type, this.supersede, true)
    const separateTab = event =>
      (event.metaKey || event.ctrlKey || event.shiftKey || event.button === 1) &&
      event.target.closest("td[phx-click] " + name)
    this.keepFocus = event => {
      if (separateTab(event)) event.preventDefault()
    }
    this.remember = event => {
      // Leave navigation to the anchor without also running the cell's LiveView patch.
      if (separateTab(event)) return event.stopPropagation()
      if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
      const {return: back} = this.el.dataset
      const cell = event.target.closest("td[phx-click]")
      const row = event.target.closest(name) ||
        (cell && !event.target.closest("a, button, input") &&
          cell.closest("tr")?.querySelector(name))
      const activation = row || event.target.closest("#preview-close, #directory-previous, #directory-next")
      if (activation && (this.patch || this.binding)) {
        event.preventDefault()
        event.stopPropagation()
        this.queued = activation.id
        return
      }
      if (back && event.target.closest("#preview-open")) {
        const y = this.scroll ?? window.scrollY
        try { sessionStorage.setItem(scrollKey(back), String(y)) } catch {}
        // Replace only this preview. Back from palette and unrelated records
        // still visits the preview that opened them.
        history.replaceState({...history.state, directoryY: y}, "", back)
      } else if (event.target.closest("#directory-previous, #directory-next")) {
        this.opener = true
      } else if (row) {
        event.preventDefault()
        event.stopPropagation()
        bindRow(row)
      }
    }
    this.escape = event => {
      if (event.key === "Escape" && !event.isComposing && !event.defaultPrevented &&
          event.target.closest("#person-preview, #company-preview")) {
        event.preventDefault()
        this.el.querySelector("#preview-close")?.click()
      }
    }
    this.el.addEventListener("mousedown", this.keepFocus, true)
    this.el.addEventListener("click", this.remember, true)
    this.el.addEventListener("keydown", this.escape)
    this.updated()
  },
  beforeUpdate() {
    this.neighbor = this.el.querySelector("#directory-next:focus, #directory-previous:focus")?.id
  },
  updated() {
    const {selected, kind, focus} = this.el.dataset
    // A removed link leaves focus on body. Keep Enter inert at the end of
    // the list, and let Tab reach the remaining direction.
    if (selected && this.neighbor && document.activeElement === document.body) {
      const target = this.el.querySelector("#" + this.neighbor) || this.el.querySelector("#preview-navigation")
      target?.focus()
    }
    const previous = this.selected
    if (selected === previous && focus === this.focus) return
    this.selected = selected
    this.focus = focus
    const active = document.activeElement
    // LiveView restores history scroll on its first animation frame.
    requestAnimationFrame(() => requestAnimationFrame(() => {
      if (active.closest("[phx-hook=Directory], [phx-change='directory:search']") || this.patch || this.binding || !this.el.isConnected || selected !== this.selected || focus !== this.focus ||
          (document.activeElement !== active && document.activeElement !== document.body)) return
      if (selected) {
        if (!active.isConnected || !active.matches("#directory-next, #directory-previous, #preview-navigation")) {
          this.el.querySelector("#preview-close")?.focus()
        }
        if (matchMedia("(max-width: 767px)").matches) {
          this.el.querySelector("aside")?.scrollIntoView({block: "start"})
        }
      } else if (focus || previous) {
        const row = focus ? rowLink(kind, focus) : this.opener && rowLink(kind, previous)
        const fallback = focus ? document.querySelector("#page-header h1") :
          document.querySelector("#directory-retry, #people-toolbar-search input, #companies-toolbar-search input")
        const target = row || fallback || this.el
        let y = this.scroll
        if (focus) {
          y = history.state?.directoryY
          try { y ??= sessionStorage.getItem(scrollKey(location.href)) } catch {}
        }
        if (row && y != null && Number.isFinite(Number(y))) window.scrollTo(0, Number(y))
        target.focus({preventScroll: true})
        const rect = target.getBoundingClientRect()
        if (rect.top < 0 || rect.bottom > innerHeight - 48 || rect.left < 0 || rect.right > innerWidth) {
          target.scrollIntoView({block: "nearest", inline: "nearest"})
        }
        this.opener = this.scroll = undefined
      }
    }))
  },
  disconnected() {
    this.cancel()
  },
  destroyed() {
    this.cancel()
    window.removeEventListener("phx:page-loading-start", this.start)
    window.removeEventListener("phx:page-loading-stop", this.finish)
    window.removeEventListener("phx:navigate", this.navigate)
    for (const type of ["input", "submit", "click"]) document.removeEventListener(type, this.supersede, true)
    this.el.removeEventListener("mousedown", this.keepFocus, true)
    this.el.removeEventListener("click", this.remember, true)
    this.el.removeEventListener("keydown", this.escape)
  },
}
