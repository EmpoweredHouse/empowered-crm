// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//
// If you have dependencies that try to import CSS, esbuild will generate a separate `app.css` file.
// To load it, simply add a second `<link>` to your `root.html.heex` file.

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/crm"
import {hooks as designHooks} from "phoenix-colocated/ehos_design"
import {TaskMove, TaskBoard} from "./task_move"
import DirectoryFocus from "./directory_focus"
import Directory from "./directory"
import Palette from "./palette"
import ShortcutHelp from "./shortcut_help"
import topbar from "../vendor/topbar"

// Only the opaque submission travels across a reload. LiveView recovers the fields.
// Save before dispatch so a dropped reply cannot turn a retry into a new submission.
const submissionKey = operation => `crm:submission:${operation}:${location.pathname}`
window.addEventListener("submit", ({target}) => {
  if (target.matches("form[data-record-submission]")) {
    sessionStorage.setItem(submissionKey(target.dataset.recordSubmission), target.elements.submission.value)
  }
}, true)
window.addEventListener("phx:record-submission", ({detail: {operation, previous, pending}}) => {
  const key = submissionKey(operation)
  if (sessionStorage.getItem(key) !== previous) return
  if (pending) sessionStorage.setItem(key, pending)
  else sessionStorage.removeItem(key)
})

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  // The transport also calls params without an element to build its URL.
  params: el => ({
    _csrf_token: csrfToken,
    ...(el && {
      task_submission: sessionStorage.getItem(submissionKey("task")),
      note_submission: sessionStorage.getItem(submissionKey("note")),
      active_submission: el.querySelector("[data-record-submission]")?.dataset.recordSubmission,
    }),
  }),
  hooks: {...colocatedHooks, ...designHooks, ShortcutHelp, Palette, Directory, DirectoryFocus, TaskMove, TaskBoard},
})

// Show progress bar on live navigation and form submits
topbar.config({barColors: {0: "#29d"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs()

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", _e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}
