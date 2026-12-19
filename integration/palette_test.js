// Run through palette_browser_test.exs. The sandbox owns both browser sessions.
const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const base = "http://localhost:" + process.argv[2]
let preview

// Keep every server frame in order, but hold acknowledgements until both
// gestures have happened. Even on a fast loopback connection the first open
// is still outstanding when the member opens the palette again.
async function delayedReopen(page, shot) {
  let pending
  await page.routeWebSocket("**/live/websocket**", socket => {
    const server = socket.connectToServer()
    server.onMessage(message => {
      if (pending) pending.push(() => socket.send(message))
      else socket.send(message)
    })
  })
  const release = () => {
    const frames = pending
    pending = null
    for (const deliver of frames) deliver()
  }
  await page.goto(base + preview)
  await page.waitForSelector(".phx-connected #search-open")
  const input = page.locator("#palette-term")
  const trigger = page.locator("#search-open")
  const result = page.locator("#palette-hit-company-0")
  const press = key => page.keyboard.press(key)
  for (const mode of [...Array(10).fill("keyboard"), "pointer"]) {
    const invoke = () => mode === "keyboard" ? press("Control+k") : trigger.click()
    await page.locator("#add-company").focus()
    pending = []
    await invoke()
    await page.waitForTimeout(120)
    await press("Escape")
    await page.waitForTimeout(120)
    await invoke()
    await input.fill("Studio")
    assert.equal(await input.getAttribute("aria-activedescendant"), null)
    assert.equal(await input.getAttribute("aria-expanded"), "false")
    await press("Enter")
    await page.waitForTimeout(60)
    assert.ok(pending.length > 0)
    release()
    await result.waitFor()
    assert.equal(await input.getAttribute("aria-activedescendant"), "palette-hit-company-0")
    assert.equal(await input.getAttribute("aria-expanded"), "true")
    await shot("reopened-" + mode)
    await press("Escape")
    await page.locator(mode === "keyboard" ? "#add-company:focus" : "#search-open:focus").waitFor()
    await result.waitFor({state: "detached"})
  }

  // An old request can finish after the dialog has been dismissed. Release
  // its replies only after Escape, then verify the next opening starts fresh.
  await press("Control+k")
  await page.locator("#palette-go-tasks").waitFor()
  pending = []
  await input.fill("Studio")
  await page.waitForTimeout(300)
  await press("Escape")
  release()
  await page.locator("#palette-results:not([data-revision])").waitFor({state: "attached"})
  assert.equal(await page.locator("#search-palette").isVisible(), false)
  assert.equal(await input.getAttribute("aria-activedescendant"), null)
  assert.equal(await input.getAttribute("aria-expanded"), "false")
  await trigger.click()
  await page.locator("#palette-go-tasks").waitFor()
  assert.equal(await input.inputValue(), "")
  assert.equal(await result.count(), 0)

  // A prior result still in the DOM must not be selectable on reopen.
  await input.fill("Studio")
  await result.waitFor()
  pending = []
  await press("Escape")
  await press("Control+k")
  assert.equal(await result.isVisible(), false)
  assert.equal(await input.getAttribute("aria-activedescendant"), null)
  await press("Enter")
  release()
  await page.locator("#palette-go-tasks").waitFor()
  assert.equal(page.url(), base + preview)
  await press("Escape")

  // Typing while a form opens supersedes the pending focus without a reopen.
  await trigger.click()
  await page.locator("#palette-create-companies").waitFor()
  pending = []
  await page.locator("#palette-create-companies").click()
  await input.fill("Studio")
  release()
  await result.waitFor()
  assert.equal(await input.inputValue(), "Studio")
  assert.equal(await input.evaluate(el => document.activeElement === el), true)
  await press("Escape")
  await result.waitFor({state: "detached"})

  // A delayed same-page form activation belongs only to its original opening.
  await trigger.click()
  await page.locator("#palette-create-companies").waitFor()
  pending = []
  await page.locator("#palette-create-companies").click()
  await press("Escape")
  await trigger.click()
  await input.fill("Studio")
  release()
  await page.locator("#company-form").waitFor({state: "attached"})
  await result.waitFor({state: "attached"})
  assert.equal(await input.inputValue(), "Studio")
  assert.equal(await input.evaluate(el => document.activeElement === el), true)
  await press("Escape")
}

async function run(browser) {
  const page = await browser.newPage({viewport: {width: 1440, height: 900}})
  page.setDefaultTimeout(5000)
  const errors = []
  page.on("pageerror", error => errors.push(error.message))
  const signIn = value => page.context().addCookies([{name: "_crm_key", value, url: base}])
  const open = async path => {
    await page.goto(base + path)
    await page.waitForSelector(".phx-connected #search-open")
  }
  const shot = async name => {
    if (process.env.PALETTE_SHOTS) {
      await page.screenshot({path: process.env.PALETTE_SHOTS + "/" + name + ".png"})
    }
  }
  const press = key => page.keyboard.press(key)
  const term = page.locator("#palette-term")
  await signIn(process.env.FULL_SESSION)
  await open("/companies")
  await page.locator("#companies-toolbar-search input").fill("Studio")
  await page.waitForURL("**/companies?view=*")
  await page.locator("#sort-name").click()
  await page.waitForFunction(() => document.querySelector("#directory-sort select[name=dir]").value === "desc")
  await page.locator("#companies a").first().click()
  await page.locator("#company-preview").waitFor()
  preview = page.url().slice(base.length)
  assert.ok(preview.includes(process.argv[3]) && !preview.includes("Studio"))
  await delayedReopen(page, shot)
  await open(preview)
  await page.locator("#add-company").focus()
  await press("Control+k")
  await page.locator("#palette-create-companies:visible").waitFor()
  assert.equal(await term.getAttribute("aria-expanded"), "true")
  assert.equal(await page.locator("#search-options [role=group] > :not([role=option]):not([aria-hidden=true])").count(), 0)
  await shot("desktop")
  await press("Tab")
  await page.locator("#search-close:focus").waitFor()
  await press("Shift+Tab")
  await page.locator("#palette-term:focus").waitFor()
  await term.fill("No such label")
  await page.getByText("No matches", {exact: true}).waitFor()
  assert.equal(await term.getAttribute("aria-expanded"), "false")
  await shot("empty-1440")
  await term.fill("Orchid")
  await page.getByText("Searching…", {exact: true}).waitFor()
  await shot("loading")
  await page.locator("#palette-retry-task").waitFor()
  await shot("failure")
  await page.locator("#palette-retry-task").click()
  await page.locator("#palette-hit-task-0").waitFor()
  await shot("restored")
  await press("ArrowDown")
  assert.equal(await term.getAttribute("aria-activedescendant"), "palette-hit-task-0")
  await press("Enter")
  await page.waitForURL("**/tasks/*")
  await page.goBack()
  await page.waitForSelector(".phx-connected #add-company")
  assert.equal(page.url(), base + preview)
  await page.locator("#company-preview").waitFor()
  await page.locator("#add-company").focus()
  await press("Meta+k")
  await page.locator("#palette-go-tasks").waitFor()
  await press("ArrowUp")
  assert.equal(await term.getAttribute("aria-activedescendant"), "palette-go-settings")
  await press("Escape")
  await page.locator("#add-company:focus").waitFor()
  await page.locator("#search-open").click()
  await page.locator("#palette-create-companies").click()
  const draft = page.locator("#company-form input[name='company[name]']")
  await page.locator("#company-form input:focus").waitFor()
  await draft.fill("Unsaved")
  await page.locator("#search-open").click()
  await page.locator("#palette-create-companies").click()
  await page.locator("#company-form input:focus").waitFor()
  assert.equal(await draft.inputValue(), "Unsaved")
  assert.equal(page.url(), base + preview)
  for (const [section, form] of Object.entries({
    companies: "company", people: "person", tasks: "task", opportunities: "opportunity",
    campaigns: "campaign", workflows: "workflow"
  })) {
    await open(preview)
    await page.locator("#search-open").click()
    await page.locator("#palette-create-" + section).click()
    await page.locator("#" + form + "-form input:focus").waitFor()
    if (section === "companies") {
      assert.equal(page.url(), base + preview)
      continue
    }
    await page.waitForURL(base + "/" + section)
    await page.goBack()
    await page.locator("#company-preview").waitFor()
    assert.equal(page.url(), base + preview)
  }
  await open("/workflows")
  await require("./keyboard_navigation_test")(page)
  await open("/workflows")
  await require("./shortcut_help_test")(page)
  for (const [width, height, query] of [[820, 1024, "orchid"], [390, 844, "ORCHID"], [320, 640, "Orchi"]]) {
    await page.setViewportSize({width, height})
    await open("/workflows")
    await page.locator("#search-open").click()
    await page.locator("#palette-go-settings").waitFor()
    await shot("choices-" + width)
    await term.fill("No such label")
    await page.getByText("No matches", {exact: true}).waitFor()
    await shot("empty-" + width)
    await press("Enter")
    assert.equal(page.url(), base + "/workflows")
    await term.fill(query)
    await page.getByText("Searching…", {exact: true}).waitFor()
    await shot("loading-" + width)
    await page.locator("#palette-retry-task").waitFor()
    await shot("failure-" + width)
    await page.locator("#palette-retry-task").click()
    await page.locator("#palette-hit-task-0").waitFor()
    await shot("results-" + width)
    await page.locator("#palette-hit-company-0").click()
    await page.waitForURL("**/companies/*")
    await page.goBack()
    await page.waitForSelector(".phx-connected #search-open")
    await page.locator("#search-open").click()
    await page.locator("#search-close").click()
    await page.locator("#search-open:focus").waitFor()
    assert.equal(await page.locator("#keybar").evaluate(el => el.scrollWidth <= el.clientWidth), true)
  }
  await signIn(process.env.LIMITED_SESSION)
  await open("/tasks")
  await page.locator("#search-open").click()
  await page.locator("#palette-create-companies").waitFor()
  await page.locator("#palette-go-tasks").waitFor()
  assert.equal(await page.locator("#search-options [role=option]").count(), 2)
  for (const [width, height] of [[1440, 900], [820, 1024], [320, 640]]) {
    await page.setViewportSize({width, height})
    await shot("limited-" + width)
  }
  await term.fill("Orchid")
  await page.getByText("No matches", {exact: true}).waitFor()
  await term.fill("")
  await page.locator("#palette-create-companies").click()
  await page.waitForURL(base + "/companies")
  await page.locator("#company-form input:focus").waitFor()
  await shot("create-only")
  await page.locator("#company-form button[type=button]").click()
  await page.locator("#company-form").waitFor({state: "detached"})
  await page.reload()
  await page.waitForSelector(".phx-connected #search-open")
  assert.equal(await page.locator("#company-form").count(), 0)
  assert.deepEqual(errors, [])
}
chromium.launch().then(async browser => {
  try { await run(browser) } finally { await browser.close() }
}).catch(error => { console.error(error); process.exitCode = 1 })
