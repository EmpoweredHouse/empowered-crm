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
  const interrupt = scenario.startsWith("interrupt-")
  const editing = !interrupt && scenario !== "unsent"
  let interrupted = false
  let attempts = 0
  let confirmations = 0
  let withhold
  const withheld = new Promise(resolve => { withhold = resolve })
  if (scenario !== "race") {
    let dropNext = scenario !== "unsent"
    await page.routeWebSocket("**/live/websocket**", socket => {
      const server = socket.connectToServer()
      const disconnect = () => {
        socket.close({code: 4000, reason: "Simulated interruption"})
        server.close()
      }
      let ref, recovery
      socket.onMessage(message => {
        const [, seq, , kind, body] = JSON.parse(message)
        if (kind === "event" && body.event === "assign") {
          ref = seq
          attempts++
          if (scenario === "unsent" && attempts === 1) return disconnect()
        }
        if (kind === "event" && body.event === "recover_assignment") recovery = seq
        server.send(message)
      })
      server.onMessage(message => {
        const [, seq, , kind] = JSON.parse(message)
        if (kind !== "phx_reply") return socket.send(message)
        if (interrupt && !interrupted && recovery && seq === recovery) {
          interrupted = true
          return disconnect()
        }
        if (!ref || ref !== seq) return socket.send(message)
        if (dropNext && message.includes("Assignee changed")) {
          dropNext = false
          withhold(disconnect)
        } else if (editing && confirmations < 2 && message.includes("Earlier assignment confirmed")) {
          confirmations++
          disconnect()
        } else socket.send(message)
      })
    })
  }
  await page.goto(base + "/tasks/" + id)
  await assigned("ana")
  if (editing) {
    await at("#edit-task").click()
    await at("#task_title").fill("Unsaved draft")
    await at("#task_body").fill("Unsaved details")
    await at("#task_due").fill("2027-01-03")
  }
  const draft = at("#task-form input[name='task[submission]']")
  const originalDraft = editing && await draft.inputValue()
  const self = at("#assign-me")
  const action = scenario.endsWith("clear") ? at("#assign-none") : self
  const original = await action.getAttribute("phx-value-submission")
  const loaded = await page.evaluate(() => performance.timeOrigin)
  await action.click()
  if (scenario === "unsent") {
    await at("#retry-assignment").waitFor()
    await page.goto(base + "/tasks")
    await page.goto(base + "/tasks/" + id)
    await at("#dismiss-assignment").waitFor()
    await assigned("ana")
    assert.equal(attempts, 1)
    assert.ok(await at("#retry-assignment").getAttribute("phx-value-submission") === original)
    await at("#retry-assignment").click()
    await assigned("tim")
    assert.equal(attempts, 2)
    return
  }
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
    await at("#dismiss-assignment").waitFor()
    if (interrupt) assert.ok(interrupted)
    assert.equal(attempts, 1)
    assert.equal(await at("#assign-me, #assign-none").count(), 0)
    const retry = at("#retry-assignment")
    assert.ok(await retry.getAttribute("phx-value-submission") === original)
    if (scenario === "clear") {
      await page.evaluate(() => window.liveSocket.disconnect())
      await page.evaluate(() => window.liveSocket.connect())
      await at(".phx-connected #retry-assignment").waitFor()
      assert.ok(await retry.getAttribute("phx-value-submission") === original)
    }
    if (interrupt || scenario === "retry" || scenario === "clear") {
      if (editing) {
        for (let n = 1; n <= 2; n++) {
          const previous = await retry.elementHandle()
          await retry.click()
          await previous.waitForElementState("hidden")
          await at("#dismiss-assignment").waitFor()
          assert.equal(confirmations, n)
          assert.ok(await retry.getAttribute("phx-value-submission") === original)
        }
      }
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
  assert.equal(await page.evaluate(() => performance.timeOrigin), loaded)
  if (interrupt) return
  assert.equal(await at("#task_title").inputValue(), "Unsaved draft")
  assert.equal(await at("#task_body").inputValue(), "Unsaved details")
  assert.equal(await at("#task_due").inputValue(), "2027-01-03")
  assert.ok(await draft.inputValue() === originalDraft)
}

chromium.launch().then(async browser => {
  try { await check(browser) } finally { await browser.close() }
}).catch(error => { console.error(error); process.exitCode = 1 })
