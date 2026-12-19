const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const [port, id] = process.argv.slice(2)
const base = "http://localhost:" + port

const lostFocus = []

async function check(browser, width) {
  const page = await browser.newPage({viewport: {width, height: 844}})
  page.setDefaultTimeout(8000)
  await page.context().addCookies([{name: "_crm_key", value: process.env.FULL_SESSION, url: base}])
  const at = sel => page.locator(sel)
  const opener = "#open-task-" + id
  const focused = sel => at(sel + ":focus").waitFor()
  let dropped = false
  await page.routeWebSocket("**/live/websocket**", socket => {
    const server = socket.connectToServer()
    let ref
    socket.onMessage(message => {
      const [, index, , kind, body] = JSON.parse(message)
      if (kind === "event" && body.event === "add") ref = index
      server.send(message)
    })
    server.onMessage(message => {
      const [, index, , kind] = JSON.parse(message)
      if (!dropped && ref && ref === index && kind === "phx_reply" && message.includes("Task created")) {
        dropped = true
        socket.close({code: 4000, reason: "Dropped accepted reply"})
        server.close()
      } else socket.send(message)
    })
  })

  for (const layout of ["list", "board"]) {
    const params = new URLSearchParams({layout, q: "Review", sort: "title", dir: "asc", page: 2, page_size: 1, status: "todo"})
    await page.goto(base + "/tasks?" + params)
    await at(".phx-connected " + opener).waitFor()
    if (layout === "list") await at(opener).press("Enter")
    else await at(opener).click()
    await focused("#preview-close")
    await at("#task-preview #timeline li").first().waitFor()
    assert.ok(await at("#task-preview").evaluate(panel => panel.scrollHeight <= panel.clientHeight))
    assert.equal(await at("#moves-" + id).count(), 1)
    assert.equal(await at("#preview-open").getAttribute("href"), "/tasks/" + id)
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth))
    if (process.env.TASK_SHOTS) await page.screenshot({path: process.env.TASK_SHOTS + "/preview-" + layout + "-" + width + ".png", fullPage: true})
    if (layout === "list") await page.keyboard.press("Enter")
    else await at("#preview-close").click()
    await focused(opener)
    assert.deepEqual(Object.fromEntries(new URL(page.url()).searchParams), Object.fromEntries(params))
  }
  for (const control of ["#sort-title", "#tasks-next", "#tasks-unassigned", "#tasks-toolbar-search input"]) {
    await page.goto(base + "/tasks?page_size=1&preview=" + id)
    await focused(".phx-connected #preview-close")
    if (control.endsWith("input")) await at(control).fill("Review")
    else await at(control).press("Enter")
    await at("#task-preview").waitFor({state: "detached"})
    assert.ok(!new URL(page.url()).searchParams.has("preview"))
    if (!await at(control).evaluate(el => el === document.activeElement)) {
      lostFocus.push(width + " " + control)
    }
  }
  await page.goto(base + "/tasks?q=absent&preview=" + id)
  await focused(".phx-connected #preview-close")
  await at("#preview-close").click()
  await focused("#tasks-toolbar-search input")
  if (width === 390) {
    await page.goto(base + "/tasks?status=todo&q=Review")
    await at(".phx-connected " + opener).click()
    await focused("#preview-close")
    await at("#moves-" + id + " summary").click()
    await at("#complete-" + id).click()
    await at(opener).waitFor({state: "detached"})
    await at("#task-preview").filter({hasText: "Done"}).waitFor()
    await at("#preview-close").click()
    await focused("[id^=open-task-]")
  }
  await at("#add-task").click()
  assert.equal(await at("#task_assignee").inputValue(), "me")
  await at("#task_assignee").selectOption("unassigned")
  await at("#task_title").fill("Quick " + width)
  const token = at("#task-form input[type=hidden]")
  const key = await token.inputValue()
  await Promise.all([page.waitForEvent("websocket"), at("#task-form-submit").click()])
  await at(".phx-connected #task_title:not([readonly])").waitFor()
  assert.ok(dropped)
  assert.equal(await token.inputValue(), key)
  assert.equal(await at("#task_assignee").inputValue(), "unassigned")
  assert.equal(await at("#task_title").inputValue(), "Quick " + width)
  if (width === 390) await at("#task_assignee").selectOption("me")
  await at("#task-form-submit").click()
  if (width === 390) await at("#task-recovery").filter({hasText: "Later changes were not saved"}).waitFor()
  else await at("#flash-info").filter({hasText: "Earlier creation confirmed"}).waitFor()
  await page.close()
}

chromium.launch().then(async browser => {
  try {
    for (const width of [1280, 390]) await check(browser, width)
    assert.deepEqual(lostFocus, [])
  } finally {
    await browser.close()
  }
})
