const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const base = "http://localhost:" + process.argv[2]

async function check(browser, width, timezoneId) {
  const page = await browser.newPage({viewport: {width, height: 900}, timezoneId})
  page.setDefaultTimeout(7500)
  await page.context().addCookies([{name: "_crm_key", value: process.env.FULL_SESSION, url: base}])
  const at = selector => page.locator(selector)
  const shot = async name => {
    await at("#flash-info .alert").click()
    await at("#flash-info").waitFor({state: "hidden"})
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth))
    if (process.env.TASK_SHOTS) {
      await page.screenshot({path: process.env.TASK_SHOTS + "/" + name + "-" + width + ".png", fullPage: true})
    }
  }
  await page.goto(base + "/tasks")
  await at(".phx-connected #add-task").click()
  const title = "Friday follow-up " + width
  await at("#task_title").fill(title)
  await at("#task_due").fill("2026-12-18")
  const submission = at("#task-form input[type=hidden]")
  const key = await submission.inputValue()
  await page.evaluate(() => window.liveSocket.disconnect())
  await page.evaluate(() => window.liveSocket.connect())
  await at(".phx-connected #task_title").waitFor()
  assert.equal(await submission.inputValue(), key)
  assert.equal(await at("#task_due").inputValue(), "2026-12-18")
  await at("#task-form-submit").click()
  await page.getByText(title, {exact: true}).waitFor()
  assert.match(await at("#tasks").innerText(), /Unconfirmed date/)
  assert.match(await at("#tasks").innerText(), /2026-12-18T13:30:00.123456Z/)
  await shot("list")
  await page.goto(base + "/tasks/" + process.argv[3])
  await at(".phx-connected #edit-task").click()
  assert.equal(await at("#task_due").inputValue(), "2026-12-18T13:30:00.123456Z")
  await at("#task_title").fill("Confirm delivery " + width)
  await at("#task-form-submit").click()
  await at("#edit-task").waitFor()
  await page.getByText("2026-12-18T13:30:00.123456Z", {exact: true}).first().waitFor()
  await shot("saved")
  await page.close()
}

async function loseReply(browser, event) {
  const context = await browser.newContext()
  const page = await context.newPage()
  page.setDefaultTimeout(10000)
  await page.context().addCookies([{name: "_crm_key", value: process.env.FULL_SESSION, url: base}])
  const at = selector => page.locator(selector)
  const linked = event === "add_task"
  const edit = event === "save"
  const path = linked ? "/companies/" + process.argv[4] : edit ? "/tasks/" + process.argv[3] : "/tasks"
  const submit = at(linked ? "#add-task-submit" : "#task-form-submit")
  const token = at(linked ? "#add-task input[name=submission]" : "#task-form input[type=hidden]")
  let dropped = false
  let connections = 0
  await page.routeWebSocket("**/live/websocket**", socket => {
    connections++
    const server = socket.connectToServer()
    let ref
    socket.onMessage(message => {
      const [, id, , kind, body] = JSON.parse(message)
      if (kind === "event" && body.event === event) ref = id
      server.send(message)
    })
    server.onMessage(message => {
      const [, id, , kind, body] = JSON.parse(message)
      if (!dropped && ref && ref === id && kind === "phx_reply" && body.status === "ok" &&
          message.includes(edit ? "Task changed" : "Task created")) {
        dropped = true
        socket.close({code: 4000, reason: "Dropped accepted reply"})
        server.close()
      } else {
        socket.send(message)
      }
    })
  })
  await page.goto(base + path)
  await at(".phx-connected " + (linked ? "#tab-tasks" : edit ? "#edit-task" : "#add-task")).click()
  const original = "Friday " + event
  await at("#task_title").fill(original)
  await at("#task_due").fill("2026-12-18")
  const key = await token.inputValue()
  await Promise.all([page.waitForEvent("websocket"), submit.click()])
  assert.ok(dropped && connections > 1)
  await at(".phx-connected #task_title:not([readonly])").waitFor()
  assert.equal(await token.inputValue(), key)
  await at("#task_title").fill("Saturday " + event)
  await at("#task_due").fill("2026-12-19")
  await submit.click()
  await at(linked ? "#task-unlinked" : edit ? "#flash-error" : "#task-recovery")
    .filter({hasText: "Later changes were not saved"}).waitFor()
  if (process.env.TASK_SHOTS) {
    await page.screenshot({path: process.env.TASK_SHOTS + "/retry-" + event + ".png", fullPage: true})
  }
  if (edit) {
    const observer = await context.newPage()
    await observer.goto(base + path)
    await observer.locator(".phx-connected #edit-task").click()
    assert.equal(await observer.locator("#task_title").inputValue(), original)
    assert.equal(await observer.locator("#task_due").inputValue(), "2026-12-18")
    await observer.close()
    assert.notEqual(await token.inputValue(), key)
    assert.equal(await at("#task_due").inputValue(), "2026-12-19")
    await submit.click()
    await at("#edit-task").waitFor()
    await page.reload()
    await page.getByText("Saturday " + event, {exact: true}).first().waitFor()
  } else {
    assert.equal(await submit.count(), 0)
    if (linked) {
      await at("#retry-task-link").click()
      await at("#add-task-submit").waitFor()
    } else {
      await at("#task-recovery a").click()
      await at("#edit-task").waitFor()
    }
    await page.goto(base + "/tasks")
    await at(".phx-connected #tasks").waitFor()
    assert.equal(await page.getByText(original, {exact: true}).count(), 1)
    assert.doesNotMatch(await at("#tasks").innerText(), new RegExp("Saturday " + event))
  }
  await context.close()
}

chromium.launch().then(async browser => {
  try {
    await check(browser, 1440, "America/Los_Angeles")
    await check(browser, 390, "Asia/Tokyo")
    for (const event of ["add", "save", "add_task"]) await loseReply(browser, event)
  } finally { await browser.close() }
}).catch(error => { console.error(error); process.exitCode = 1 })
