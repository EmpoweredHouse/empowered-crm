const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const [port, renewal, other] = process.argv.slice(2)
const base = "http://localhost:" + port
let step = "launch"

async function check(browser, width) {
  const page = await browser.newPage({viewport: {width, height: 844}})
  page.setDefaultTimeout(6000)
  await page.context().addCookies([{name: "_crm_key", value: process.env.MEMBER_SESSION, url: base}])
  step = width + " open"
  const url = base + "/opportunities?sort=name&dir=desc"
  await page.goto(url)
  const open = async id => {
    await page.locator(".phx-connected #preview-" + id).click()
    await page.locator("#preview-heading:focus").waitFor()
  }
  await open(renewal)
  const form = page.locator("#follow-up-form")
  const title = "Confirm renewal " + width
  const enter = async () => {
    await form.locator("[name=title]").fill(title)
    await form.locator("[name=assignee]").selectOption("me")
    await form.locator("[name=due]").fill("2026-12-25")
  }
  step = width + " form"
  assert.equal(await form.locator("[name=assignee]").inputValue(), "")
  assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth))
  await enter()
  // Keep the original encrypted token as if the tab missed the accepted reply.
  const key = await form.getAttribute("data-record-submission")
  const submission = await form.locator("[name=submission]").inputValue()
  await form.locator("button").click()
  const row = page.locator("#follow-up li").filter({hasText: title})
  await row.waitFor()
  assert.match(await row.textContent(), /member-tim/)
  assert.match(await row.textContent(), /2026-12-25/)
  assert.equal(await form.locator("[name=title]").inputValue(), "")
  step = width + " recover"
  await page.evaluate(({key, submission}) => {
    const name = "crm:submission:" + key + ":" + location.pathname
    if (sessionStorage.getItem(name)) throw Error("not cleared")
    sessionStorage.setItem(name, submission)
  }, {key, submission})
  await page.reload()
  await open(other)
  assert.equal(await row.count(), 0)
  await form.getByText("Add follow-up").waitFor()
  await page.locator("#dismiss-preview").click()
  await page.locator("#preview-" + other + ":focus").waitFor()
  await open(renewal)
  await form.getByText("Retry submission").waitFor()
  assert.equal(await form.locator("[name=title]").inputValue(), "")
  await enter()
  await form.locator("button").click()
  await form.getByText("Add follow-up").waitFor()
  assert.equal(await row.count(), 1)
  assert.equal(page.url(), url)
  await page.close()
}

chromium.launch().then(async browser => {
  try {
    await check(browser, 1280)
    await check(browser, 390)
  } finally {
    await browser.close()
  }
}).catch(() => {
  console.error("Browser check failed at " + step)
  process.exitCode = 1
})
