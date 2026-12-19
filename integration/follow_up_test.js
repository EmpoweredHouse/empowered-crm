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
  const task = form.locator("[name=title]")
  const assignee = form.locator("[name=assignee]")
  const due = form.locator("[name=due]")
  const token = form.locator("[name=submission]")
  const submit = form.locator("button")
  const alert = page.locator("#follow-up [role=alert]")
  const enter = async () => {
    await task.fill(title)
    await assignee.selectOption("me")
    await due.fill("2026-12-25")
  }
  step = width + " form"
  assert.equal(await assignee.inputValue(), "")
  assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth))
  const original = await token.inputValue()
  const checkDraft = async (expectedTitle, expectedDue) => {
    assert.equal(await task.inputValue(), expectedTitle)
    assert.equal(await assignee.inputValue(), "me")
    assert.equal(await due.inputValue(), expectedDue)
    assert.equal(await token.inputValue(), original)
  }

  step = width + " refused create"
  await enter()
  await task.fill("Refuse " + width)
  await submit.click()
  await alert.filter({hasText: "Creation refused."}).waitFor()
  await checkDraft("Refuse " + width, "2026-12-25")

  step = width + " invalid date"
  await task.fill(title)
  await due.evaluate(input => { input.value = "10000-12-25" })
  await submit.click()
  await alert.filter({hasText: "Enter a date"}).waitFor()
  await checkDraft(title, "10000-12-25")
  assert.equal(await page.evaluate(title => JSON.stringify(sessionStorage).includes(title) ||
    JSON.stringify(localStorage).includes(title), title), false)
  await due.fill("2026-12-25")
  // Keep the original encrypted token as if the tab missed the accepted reply.
  const key = await form.getAttribute("data-record-submission")
  await submit.click()
  const row = page.locator("#follow-up li").filter({hasText: title})
  await row.waitFor()
  assert.match(await row.textContent(), /member-tim/)
  assert.match(await row.textContent(), /2026-12-25/)
  assert.equal(await task.inputValue(), "")
  assert.equal(await assignee.inputValue(), "")
  assert.equal(await due.inputValue(), "")
  assert.notEqual(await token.inputValue(), original)
  step = width + " recover"
  await page.evaluate(({key, submission}) => {
    const name = "crm:submission:" + key + ":" + location.pathname
    if (sessionStorage.getItem(name)) throw Error("not cleared")
    sessionStorage.setItem(name, submission)
  }, {key, submission: original})
  await page.reload()
  await open(other)
  assert.equal(await row.count(), 0)
  await form.getByText("Add follow-up").waitFor()
  await page.locator("#dismiss-preview").click()
  await page.locator("#preview-" + other + ":focus").waitFor()
  await open(renewal)
  await form.getByText("Retry submission").waitFor()
  assert.equal(await task.inputValue(), "")
  await enter()
  await submit.click()
  await form.getByText("Add follow-up").waitFor()
  assert.equal(await row.count(), 1)
  assert.equal(page.url(), url)
  step = width + " untitled link"
  const untitled = page.locator("#follow-up").getByRole("link", {name: "Untitled task", exact: true})
  const previous = await untitled.count()
  await enter()
  await task.fill("   ")
  await submit.click()
  await untitled.nth(previous).waitFor()
  assert.match(await untitled.first().getAttribute("href"), /^\/tasks\/.+/)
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
