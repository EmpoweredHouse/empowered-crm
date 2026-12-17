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

chromium.launch().then(async browser => {
  try {
    await check(browser, 1440, "America/Los_Angeles")
    await check(browser, 390, "Asia/Tokyo")
  } finally { await browser.close() }
}).catch(error => { console.error(error); process.exitCode = 1 })
