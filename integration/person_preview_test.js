// Run from person_preview_browser_test.exs with the sandbox session.
const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const base = "http://localhost:" + process.argv[2]

async function check(browser, width) {
  const page = await browser.newPage({viewport: {width, height: 900}})
  page.setDefaultTimeout(5000)
  const errors = []
  page.on("pageerror", e => errors.push(e.message))
  await page.context().addCookies([{name: "_crm_key", value: process.env.FULL_SESSION, url: base}])
  await page.goto(base + "/people")
  const at = selector => page.locator(selector)
  await at(".phx-connected #people").waitFor()
  const link = name => at("[id^='open-person-']").filter({hasText: name})
  const panel = at("#person-preview")
  const shot = async name => {
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth))
    if (process.env.PERSON_SHOTS) {
      await page.screenshot({path: process.env.PERSON_SHOTS + "/" + name + "-" + width + ".png"})
    }
  }
  for (const layout of ["table", "board", "calendar"]) {
    if (layout !== "table") {
      await at("#layout-" + layout).click()
      await at("#directory-" + layout).waitFor()
    }
    await link("Mira").press("Enter")
    await at("#preview-close:focus").waitFor()
    assert.match(await panel.innerText(), /Renewal/)
    assert.doesNotMatch(await panel.innerText(), /Pilot/)
    await shot(layout)
    await page.keyboard.press("Escape")
    await link("Mira").and(at(":focus")).waitFor()
    await link("Mira").click()
    await at("#preview-close:focus").waitFor()
    await link("Sam").click()
    await panel.getByText("Pilot").waitFor()
    assert.doesNotMatch(await panel.innerText(), /Renewal/)
    await at("#preview-close").click()
    await link("Sam").and(at(":focus")).waitFor()
  }
  await link("Mira").click()
  await at("#preview-close:focus").waitFor()
  await page.reload()
  await at(".phx-connected #preview-close:focus").waitFor()
  await page.keyboard.press("Escape")
  await at("#people-toolbar-search input:focus").waitFor()
  await page.context().addCookies([{name: "_crm_key", value: process.env.LIMITED_SESSION, url: base}])
  await page.goto(base + "/people")
  await at(".phx-connected #people").waitFor()
  await link("Mira").click()
  await at("#preview-close:focus").waitFor()
  await at("#person-retry").click()
  await at("#person-retry:not(.phx-click-loading)").waitFor()
  assert.doesNotMatch(await panel.innerText(), /member-alex|Renewal|Point of contact|Unassigned/)
  await shot("limited")
  const limitedPreview = new URL(page.url())
  assert.ok(limitedPreview.searchParams.has("focus"))
  const person = limitedPreview.searchParams.get("preview")
  assert.ok(person)
  await page.context().addCookies([{name: "_crm_key", value: process.env.FULL_SESSION, url: base}])
  await page.reload()
  await at(".phx-connected #directory-paused").waitFor()
  assert.equal(await panel.count(), 0)
  await page.goto(base + "/people?preview=" + encodeURIComponent(person))
  await at(".phx-connected #preview-close:focus").waitFor()
  assert.equal(await at("#directory-previous, #directory-next").count(), 0)
  assert.match(await panel.innerText(), /Renewal/)
  await shot("restored")
  assert.deepEqual(errors, [])
  await page.close()
}
chromium.launch().then(async browser => {
  try {
    for (const width of [1440,390]) await check(browser,width)
  } finally { await browser.close() }
}).catch(error => { console.error(error); process.exitCode = 1 })
