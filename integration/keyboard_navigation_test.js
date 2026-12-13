// Pass a connected local Workflows page with all workspace grants.
// This check navigates but never submits a form.
const assert = require("node:assert/strict")

module.exports = async function checkKeyboardNavigation(page) {
  const press = key => page.keyboard.press(key)
  const chord = async key => { await press("g"); await press(key) }
  const help = page.locator("#shortcut-help")
  const opener = page.locator("#help-open")
  const toggle = help.locator("#character-shortcuts")
  const focus = page.locator("#workflow-add")
  const field = page.locator("#workflow-form input[type=text]")
  const open = async () => {
    await opener.click()
    await help.waitFor({state: "visible"})
  }
  const close = async () => {
    await help.evaluate(dialog => {
      dialog.closedForTest = new Promise(resolve => dialog.addEventListener("close", () => resolve(), {once: true}))
    })
    await press("Escape")
    await help.evaluate(dialog => dialog.closedForTest)
  }
  await open()
  assert.equal(await toggle.count(), 1)
  await press("Shift+Tab")
  assert.equal(await toggle.evaluate(el => el === document.activeElement), true)
  await press("Space")
  await press("Tab")
  assert.equal(await help.locator("#help-close:focus").count(), 1)
  await close()
  await page.reload()
  await page.waitForSelector(".phx-connected #keybar")
  assert.equal(await opener.getAttribute("aria-keyshortcuts"), null)
  await press("Shift+?")
  assert.equal(await help.isVisible(), false)
  await chord("c")
  await press("/")
  assert.equal(await page.locator("#search-palette").isVisible(), false)
  await press("Control+k")
  await page.locator("#palette-term:focus").waitFor()
  await press("Escape")
  await open()
  assert.equal(await toggle.isChecked(), false)
  await toggle.check()
  await close()
  await opener.locator("kbd").waitFor({state: "visible"})

  await field.fill("")
  await field.focus()
  await page.keyboard.type("gc/?")
  assert.equal(await field.inputValue(), "gc/?")
  await field.fill("")
  await focus.focus()

  // Dispatch both halves together to also check that rejected keys keep native defaults.
  await page.evaluate(() => {
    const key = (key, options = {}, target = document.activeElement) =>
      target.dispatchEvent(new KeyboardEvent("keydown", {key, bubbles: true, cancelable: true, ...options}))
    const native = (...args) => { if (!key(...args)) throw Error("Unexpected shortcut interception") }
    for (const flags of [
      {isComposing: true}, {keyCode: 229}, {ctrlKey: true}, {metaKey: true},
      {altKey: true}, {shiftKey: true}, {repeat: true}
    ]) {
      native("g", flags)
      native("k", {ctrlKey: true, ...flags, ...(flags.ctrlKey ? {metaKey: true} : {})})
      native("p")
      key("g")
      native("c", flags)
      native("p")
    }
    for (const invalid of ["x", "Escape", "g"]) {
      key("g")
      native(invalid)
      native("p")
    }
    for (const event of ["blur", "phx:before-navigate", "phx:navigate"]) {
      key("g")
      window.dispatchEvent(new Event(event))
      native("p")
    }
    key("g")
    document.dispatchEvent(new CompositionEvent("compositionstart"))
    document.dispatchEvent(new CompositionEvent("compositionend"))
    native("p")
    // A patch can remove the editor without the browser sending compositionend.
    const editor = document.createElement("input")
    document.getElementById("workspace-page").prepend(editor)
    editor.focus()
    editor.dispatchEvent(new CompositionEvent("compositionstart", {bubbles: true}))
    native("g")
    native("?")
    editor.remove()
    if (key("g")) throw Error("Removed editor left shortcuts disabled")
    native("Escape")
    document.getElementById("workflow-add").focus()

    for (const html of [
      "<textarea></textarea>", "<select></select>", "<div contenteditable><span></span></div>",
      "<div role='textbox'><span></span></div>", "<div role='combobox'></div>",
      "<dialog open></dialog>", "<div role='alertdialog'></div>"
    ]) {
      const fixture = document.createElement("div")
      fixture.innerHTML = html
      document.body.append(fixture)
      const target = fixture.querySelector("span") || fixture.firstChild
      native("g", {}, target)
      native("p")
      native("?", {}, target)
      native("k", {ctrlKey: true}, target)
      fixture.remove()
    }
    key("g")
    document.activeElement.addEventListener("keydown", event => event.preventDefault(), {once: true})
    key("c")
    native("p")
    const search = document.querySelector("button#search-open[aria-haspopup=dialog]")
    search.disabled = true
    native("/")
    search.disabled = false
    search.hidden = true
    native("/")
    search.hidden = false
    key("g")
    const link = document.querySelector("#nav-people")
    link.removeAttribute("data-go-to")
    native("p")
    link.dataset.goTo = "p"
  })
  for (const shiftKey of [false, true]) {
    const intercepted = await page.evaluate(shiftKey =>
      !document.activeElement.dispatchEvent(new KeyboardEvent("keydown", {
        key: "/", shiftKey, bubbles: true, cancelable: true
      })), shiftKey)
    assert.equal(intercepted, true)
    await page.locator("#palette-term:focus").waitFor()
    await press("Escape")
    await page.locator("#workflow-add:focus").waitFor()
  }
  await press("g")
  await page.locator("[data-go-pending]").waitFor({state: "visible"})
  await page.locator("[data-go-pending]").waitFor({state: "hidden", timeout: 3000})
  await press("p")
  await press("g")
  await field.focus()
  await focus.focus()
  await press("p")
  await press("Shift+?")
  await help.waitFor({state: "visible"})
  await chord("p")
  await close()
  await page.locator("#workflow-add:focus").waitFor()
  assert.equal(new URL(page.url()).pathname, "/workflows")

  for (const [key, path] of Object.entries({
    c: "companies", p: "people", o: "opportunities", t: "tasks", n: "notes",
    d: "dashboards", w: "workflows", m: "campaigns", s: "settings/accounts"
  })) {
    await chord(key)
    await page.waitForURL(new URL("/" + path, page.url()).href)
    await page.waitForSelector(".phx-connected #keybar")
    await page.locator("#workspace-page:focus").waitFor()
    assert.equal(await page.locator("#crm-nav [aria-current=page]").getAttribute("data-go-to"), key)
  }

  // Reject the preference write, then navigate using the same pointer paths as the sidebar.
  await page.evaluate(() => {
    const save = Storage.prototype.setItem
    Storage.prototype.setItem = function(key, value) {
      if (key === "crm:character-shortcuts") throw new DOMException("Storage blocked")
      return save.call(this, key, value)
    }
  })
  await open()
  await toggle.uncheck()
  await close()
  await page.locator("#nav-workflows").click()
  await page.waitForURL(new URL("/workflows", page.url()).href)
  await page.waitForSelector(".phx-connected #keybar")
  assert.equal(await opener.getAttribute("aria-keyshortcuts"), null)
  await page.reload()
  await page.waitForSelector(".phx-connected #keybar")
  assert.equal(await opener.getAttribute("aria-keyshortcuts"), "?")
}
