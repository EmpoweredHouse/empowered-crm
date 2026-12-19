const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const [, , port, id, scenario] = process.argv
const base = "http://localhost:" + port

async function check(browser) {
  const page = await browser.newPage()
  page.setDefaultTimeout(7500)
  await page.context().addCookies([{name: "_crm_key", value: process.env.FULL_SESSION, url: base}])
  const at = selector => page.locator(selector)
  const assigned = name => at(".phx-connected #task-assignee").filter({hasText: name}).waitFor()
  let withhold
  const withheld = new Promise(resolve => { withhold = resolve })
  if (scenario !== "race") {
    let dropNext = true
    await page.routeWebSocket("**/live/websocket**", socket => {
      const server = socket.connectToServer()
      let ref
      socket.onMessage(message => {
        const [, seq, , kind, body] = JSON.parse(message)
        if (kind === "event" && body.event === "assign") ref = seq
        server.send(message)
      })
      server.onMessage(message => {
        const [, seq, , kind] = JSON.parse(message)
        if (dropNext && ref && ref === seq && kind === "phx_reply" && message.includes("Assignee changed")) {
          dropNext = false
          withhold(() => {
            socket.close({code: 4000, reason: "Dropped accepted reply"})
            server.close()
          })
        } else socket.send(message)
      })
    })
  }
  await page.goto(base + "/tasks/" + id)
  await assigned("ana")
  await at("#edit-task").click()
  await at("#task_title").fill("Unsaved draft")
  const draft = at("#task-form input[name='task[submission]']")
  const originalDraft = await draft.inputValue()
  const self = at("#assign-me")
  const action = scenario === "clear" ? at("#assign-none") : self
  const original = await action.getAttribute("phx-value-submission")
  await action.click()
  if (scenario !== "race") {
    const disconnect = await Promise.race([
      withheld,
      page.waitForTimeout(7500).then(() => { throw Error("No accepted assignment reply") })
    ])
    const ben = await browser.newPage()
    await ben.context().addCookies([{name: "_crm_key", value: process.env.BEN_SESSION, url: base}])
    await ben.goto(base + "/tasks/" + id)
    await ben.locator(".phx-connected #assign-me").click()
    await ben.locator("#task-assignee").filter({hasText: "ben"}).waitFor()
    await ben.close()
    disconnect()
  }
  await assigned("ben")
  if (scenario === "race") {
    await self.click()
    await assigned("tim")
  } else {
    assert.equal(await self.count(), 0)
    const retry = at("#retry-assignment")
    assert.ok(await retry.getAttribute("phx-value-submission") === original)
    if (scenario === "clear") {
      await page.evaluate(() => window.liveSocket.disconnect())
      await page.evaluate(() => window.liveSocket.connect())
      await at(".phx-connected #retry-assignment").waitFor()
      assert.ok(await retry.getAttribute("phx-value-submission") === original)
    }
    if (scenario === "retry" || scenario === "clear") {
      await retry.click()
      await at("#flash-info").filter({hasText: "Earlier assignment confirmed"}).waitFor()
      await assigned("ben")
      await self.waitFor()
    } else {
      await at("#dismiss-assignment").click()
      await self.dblclick()
      await assigned("tim")
      await at("#assign-none").dblclick()
      await assigned("Nobody")
    }
  }
  assert.equal(await at("#task_title").inputValue(), "Unsaved draft")
  assert.ok(await draft.inputValue() === originalDraft)
}

chromium.launch().then(async browser => {
  try { await check(browser) } finally { await browser.close() }
}).catch(error => { console.error(error); process.exitCode = 1 })
