const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const base = "http://localhost:" + process.argv[2]

async function check(browser, width) {
  const page = await browser.newPage({viewport: {width, height: 900}, hasTouch: width < 500})
  page.setDefaultTimeout(7500)
  await page.context().addCookies([{name: "_crm_key", value: process.env.FULL_SESSION, url: base}])
  await page.goto(base + "/tasks?page_size=1")
  const at = selector => page.locator(selector)
  await at(".phx-connected #tasks-mine").focus()
  await page.keyboard.press("Enter")
  await at("#tasks-mine[aria-current=page]").waitFor()
  assert.match(await at("#tasks-mine").innerText(), /My Tasks 2/)
  assert.match(await at("#tasks-overdue").innerText(), /Overdue 1/)
  await at("#tasks-next").click()
  await page.getByText("Plan the handoff", {exact: true}).waitFor()
  assert.match(await at("#tasks").innerText(), /No due date/)
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth))
  if (process.env.TASK_SHOTS) {
    await page.screenshot({path: process.env.TASK_SHOTS + "/mine-" + width + ".png", fullPage: true})
  }
  await at("#tasks-overdue").click()
  await page.getByText("Confirm delivery", {exact: true}).waitFor()
  await at("#tasks-toolbar-search input").fill("no match")
  await at("#tasks-empty").waitFor()
  await at("#tasks-toolbar-search input").fill("")
  await at("#tasks-next").waitFor({state: "hidden"})
  await page.getByText("Confirm delivery", {exact: true}).waitFor()
  await page.close()
}

chromium.launch().then(async browser => {
  try {
    for (const width of [1440,390]) await check(browser,width)
  } finally { await browser.close() }
}).catch(error => { console.error(error); process.exitCode = 1 })
