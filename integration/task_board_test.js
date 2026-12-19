const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const [port, id, company, person, deal] = process.argv.slice(2)
const base = "http://localhost:" + port
const detail = "/tasks/" + id
const board = "/tasks?layout=board"
const done = "#complete-" + id
const reopen = "#move-" + id + "-in_progress"
const menu = "#moves-" + id + " summary"

async function visit(page, path) {
  await page.goto(base + path)
  await page.locator(".phx-connected").first().waitFor()
}
async function move(page, selector) {
  await page.locator(menu).click()
  await page.locator(selector).click()
  await page.locator(selector).waitFor({state: "detached"})
}
async function check(browser, width) {
  async function signedIn(subject) {
    const page = await browser.newPage({viewport: {width, height: width === 390 ? 844 : 960}, hasTouch: width === 390})
    page.setDefaultTimeout(7500)
    await page.context().addCookies([{name: "_crm_key", value: process.env[subject], url: base}])
    page.on("pageerror", e => console.error(e.message))
    return page
  }
  const a = await signedIn("ANNA"), b = await signedIn("BEN")
  const shot = async name => {
    assert.ok(await b.evaluate(() => document.documentElement.scrollWidth <= innerWidth))
    if (process.env.TASK_SHOTS) await b.screenshot({path: process.env.TASK_SHOTS + "/" + name + "-" + width + ".png", fullPage: width > 400})
  }
  await visit(b, "/tasks?view=mine&page_size=1")
  await b.locator("#tasks-next").click()
  await b.getByText("Schedule kickoff", {exact: true}).waitFor()
  await b.locator("#tasks-layout-board").click()
  await b.locator("#column-todo article").waitFor()
  assert.match(await b.locator("#heading-in_progress").innerText(), /1/)
  assert.match(await b.locator("#tasks-mine").innerText(), /My Tasks 2/)
  await b.locator("#tasks-previous").click()
  await b.locator("#column-in_progress article").waitFor()
  await b.locator("#tasks-layout-list").click()
  await b.locator("#task-" + id).waitFor()
  await visit(b, board)
  await shot("board")
  await visit(a, board)
  await a.locator("#task-board").evaluate(el => el.scrollIntoView({block: "center"}))
  await a.locator("#card-" + id).dragTo(a.locator("#column-done"))
  await a.locator("#column-done #card-" + id).waitFor()
  await move(b, done)
  await b.locator("#flash-error").filter({hasText: "status has changed"}).waitFor()
  await b.locator("#column-done #card-" + id).waitFor()
  await b.locator(menu).focus()
  await b.keyboard.press("Enter")
  await b.keyboard.press("Tab")
  assert.equal(await b.locator(reopen).evaluate(el => el === document.activeElement), true)
  await b.keyboard.press("Enter")
  await b.locator("#column-in_progress #card-" + id + " [data-deadline=overdue]").waitFor()

  for (const draft of [false, true]) {
    await visit(b, detail)
    await visit(a, detail)
    let key
    if (draft) {
      await b.locator("#edit-task").click()
      await b.locator("#task_title").fill("Unsaved terms")
      key = await b.locator("#task-form input[type=hidden]").inputValue()
    }
    await b.evaluate(() => window.liveSocket.disconnect())
    await move(a, done)
    await b.evaluate(() => window.liveSocket.connect())
    await b.locator(".phx-connected #task-status").filter({hasText: "Done"}).waitFor()
    if (draft) {
      await b.locator("#task_title").waitFor()
      assert.equal(await b.locator("#task_title").inputValue(), "Unsaved terms")
      assert.equal(await b.locator("#task-form input[type=hidden]").inputValue(), key)
    }
    assert.equal(await b.locator("#flash-error:visible,#flash-info:visible").count(), 0)
    await shot(draft ? "draft" : "reconnected")
    await move(b, reopen)
    await b.getByText("Overdue", {exact: true}).first().waitFor()
  }
  for (const path of ["/companies/" + company, "/people/" + person, "/opportunities/" + deal]) {
    await visit(a, path)
    await a.locator("#tab-tasks").click()
    if (width === 390) {
      await a.locator(menu).tap()
      await a.locator(done).tap()
      await a.locator(done).waitFor({state: "detached"})
    } else await move(a, done)
    await visit(b, path)
    await b.locator("#tab-tasks").click()
    await move(b, reopen)
    await b.locator("#record-task-" + id).filter({hasText: "In progress"}).filter({hasText: "Overdue"}).waitFor()
  }

  let dropped = false
  await a.routeWebSocket("**/live/websocket**", socket => {
    const server = socket.connectToServer()
    let ref
    socket.onMessage(message => {
      const [, n, , kind, body] = JSON.parse(message)
      if (kind === "event" && body.event === "move_task") ref = n
      server.send(message)
    })
    server.onMessage(message => {
      const [, n, , kind] = JSON.parse(message)
      if (!dropped && ref && ref === n && kind === "phx_reply" && message.includes("Status changed")) {
        dropped = true
        socket.close({code: 4000, reason: "Dropped accepted reply"})
        server.close()
      } else socket.send(message)
    })
  })
  await visit(a, "/tasks?status=in_progress")
  await a.locator(menu).click()
  await Promise.all([a.waitForEvent("websocket"), a.locator(done).click()])
  await a.locator(".phx-connected [data-retry]").waitFor()
  assert.ok(dropped)
  await visit(b, "/tasks")
  await move(b, reopen)
  await a.locator("[data-retry]").click()
  await a.locator("#flash-info").filter({hasText: "Earlier status change confirmed"}).waitFor()
  await a.locator("#task-" + id).waitFor()
  await a.close()
  await b.close()
}
chromium.launch().then(async browser => {
  try {
    for (const width of [1440,390]) await check(browser, width)
  } finally { await browser.close() }
}).catch(error => { console.error(error); process.exitCode = 1 })
