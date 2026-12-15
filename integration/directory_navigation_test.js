const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const base = "http://localhost:" + process.argv[2]

async function check(browser, width, directory, kind) {
  const context = await browser.newContext({viewport: {width, height: 800}})
  const page = await context.newPage()
  page.setDefaultTimeout(9000)
  const errors = []
  page.on("pageerror", e => errors.push(e.message))
  await page.context().addCookies([{name: "_crm_key", value: process.env.FULL_SESSION, url: base}])
  const at = s => page.locator(s)
  const shot = async label => {
    if (process.env.DIRECTORY_SHOTS) {
      await page.screenshot({path: process.env.DIRECTORY_SHOTS + "/" + directory + "-" + label + "-" + width + ".png"})
    }
  }
  await page.goto(base + "/" + directory)
  await at(".phx-connected #" + directory).waitFor()
  assert.ok(await at("#page-header").evaluate(el => getComputedStyle(el).display === "flex"))
  await at("#directory-sort select[name=dir]").selectOption("desc")
  await at("#directory-sort option[value=desc][selected]").waitFor({state:"attached"})
  await at("#directory-filter").click()
  await page.getByLabel("Field",{exact:true}).selectOption(kind === "company" ? "icp" : "job_title")
  const value = page.getByLabel("Value", {exact:true})
  if (kind === "company") await page.getByLabel("ICP", {exact:true}).selectOption("true")
  else await value.fill("Designer")
  await at("#directory-apply").click()
  await at(".dir-chip").waitFor()
  await at("[phx-click='directory:next']").click()
  await at("nav[aria-label='Directory pages']").getByText(/Page 2/).waitFor()
  const rows = at("a[id^='open-" + kind + "-']")
  const origin = rows.nth(15)
  const id = await origin.getAttribute("id")
  const next = await rows.nth(16).getAttribute("id")
  await origin.evaluate(el => el.scrollIntoView({block:"center"}))
  const y = await page.evaluate(() => scrollY)
  assert.ok(y > 0)
  await origin.press("Enter")
  await at("#preview-close:focus").waitFor()
  assert.ok(new URL(page.url()).searchParams.has("focus"), "row preview needs a bound position")
  const observer = await page.context().newPage()
  observer.setDefaultTimeout(9000)
  await observer.goto(page.url())
  await observer.locator(".phx-connected #preview-close:focus").waitFor()
  await page.keyboard.press("Escape")
  await at("#" + id + ":focus").waitFor()
  await origin.click()
  await at("#preview-close:focus").waitFor()
  await at("#directory-next").press("Enter")
  await at("#preview-open[href^='/" + directory + "/" + next.slice(kind.length + 6) + "?']").waitFor()
  await at("#directory-previous").click()
  await at("#preview-open[href^='/" + directory + "/" + id.slice(kind.length + 6) + "?']").waitFor()
  await shot("preview")
  await at("#preview-open").press("Enter")
  await at(".phx-connected #back").waitFor()
  await shot("detail")
  if (kind === "company") {
    await at("#set-icp select").selectOption("false")
    await at("#set-icp button").click()
    await at("#current-icp").getByText("No").waitFor()
  } else {
    await at("#edit-person").click()
    await at("#person-form input[name='person[job_title]']").fill("Director")
    await at("#person-form-submit").click()
    await at("#edit-person").waitFor()
  }
  if (width === 1440) await page.goBack()
  else await at("#back").click()
  await at("#" + next + ":focus").waitFor()
  assert.ok(Math.abs(await page.evaluate(() => scrollY) - y) < 70)
  assert.equal(await at("#" + id + ", #preview-open").count(), 0)
  assert.equal(await at("#directory-sort select[name=dir]").inputValue(), "desc")
  assert.equal(await at(".dir-chip").count(), 1)
  assert.match(await at("nav[aria-label='Directory pages']").innerText(), /Page 2/)
  await shot("returned")
  if (width === 1440) {
    await page.goForward()
    await at(".phx-connected #back").waitFor()
    await page.reload()
    await at(".phx-connected #back").click()
    await at("#" + next + ":focus").waitFor()
  }
  // The other tab either receives a periodic refresh or reconnects with the old URL.
  if (width === 390) await observer.reload()
  await observer.locator(".phx-connected #" + next + ":focus").waitFor({timeout: 40000})
  const recovered = new URL(observer.url())
  assert.ok(recovered.searchParams.has("focus"))
  assert.ok(!recovered.searchParams.has("preview"))
  assert.equal(await observer.locator("#preview-open, #directory-paused").count(), 0)
  await observer.reload()
  await observer.locator(".phx-connected #" + next + ":focus").waitFor()
  assert.equal(await observer.locator("#directory-sort select[name=dir]").inputValue(), "desc")
  assert.equal(await observer.locator(".dir-chip").count(), 1)
  await observer.close()
  assert.deepEqual(errors, [])
  await context.close()
}

chromium.launch().then(async browser => {
  try {
    for (const width of [1440,390]) {
      await check(browser, width, "companies", "company")
      await check(browser, width, "people", "person")
    }
  } finally { await browser.close() }
}).catch(error => { console.error(error); process.exitCode = 1 })
