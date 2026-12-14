const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const base = "http://localhost:" + process.argv[2]

async function run(browser, width, path, id, value, expected) {
  const page = await browser.newPage({viewport: {width, height: 900}})
  const errors = []
  page.on("pageerror", e => errors.push(e.message))
  await page.context().addCookies([{name:"_crm_key",value:process.env.VALUE_SESSION,url:base}])
  page.setDefaultTimeout(6000)
  await page.goto(base + "/" + path + "/" + id)
  const panel = page.locator(".phx-connected #record-values")
  await panel.waitFor()
  assert.match(await panel.locator("#value-warning").innerText(),/secrets, private correspondence/)
  const input = panel.locator("[name=custom_value]")
  if (path === "people") await input.selectOption(value)
  else await input.fill(value)
  const button = panel.getByRole("button",{name:"Save value"})
  if (width === 1440) await button.press("Enter")
  else await button.click()
  await panel.locator("[data-current]").filter({hasText:expected}).waitFor()
  await panel.getByRole("button",{name:"History"}).click()
  await panel.locator("[data-history]").filter({hasText:expected}).waitFor()
  await panel.evaluate(el => el.scrollIntoView({block:"center"}))
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth))
  if (process.env.DIRECTORY_SHOTS) await page.screenshot({path:process.env.DIRECTORY_SHOTS + "/" + path + "-" + width + ".png"})
  await panel.getByRole("button",{name:"Clear value"}).click()
  await panel.locator("[data-current]").filter({hasText:"Cleared"}).waitFor()
  assert.deepEqual(errors,[])
  await page.close()
}
chromium.launch().then(async browser => {
  try {
    for (const width of [1440,390]) {
      await run(browser,width,"companies",process.argv[3],"0","0")
      await run(browser,width,"people",process.argv[4],"false","false")
      await run(browser,width,"opportunities",process.argv[5],"20000.000001","EUR 20000.000001")
    }
  } finally { await browser.close() }
}).catch(e => { console.error(e); process.exitCode = 1 })
