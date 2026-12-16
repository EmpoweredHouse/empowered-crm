// Only the failing step is returned. Never print the DOM or the browser session.
const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const base = "http://localhost:" + process.argv[2]
let step = "launch"

async function check(browser, width) {
  const page = await browser.newPage({viewport: {width, height: 900}})
  page.setDefaultTimeout(6000)
  await page.context().addCookies([{name: "_crm_key", value: process.env.FULL_SESSION, url: base}])
  step = width + " load"
  const url = base + "/companies/" + process.argv[3]
  let connection
  await page.routeWebSocket("**/live/websocket**", socket => {
    connection = socket
    socket.connectToServer()
  })
  await page.goto(url)
  const panel = page.locator("#calculations")
  await page.locator(".phx-connected #calculations").waitFor()
  const button = name => panel.getByRole("button", {name})
  step = width + " keyboard"
  await button(/Explain/).focus()
  await page.keyboard.press("Enter")
  await page.locator("#calculations-status:focus").waitFor()
  await panel.getByText("80000 PLN",{exact:true}).first().waitFor()
  step = width + " layout"
  assert(await panel.evaluate(el => el.scrollWidth <= el.clientWidth && el.clientWidth > 0 &&
    el.getBoundingClientRect().right <= innerWidth && getComputedStyle(el.querySelector("button")).paddingLeft !== "0px"))
  step = width + " private copy"
  await button("Show reference").click()
  const copy = page.locator("#calculations-copy:focus")
  const ref = await copy.inputValue()
  assert(ref && await copy.evaluate(el => el.selectionEnd - el.selectionStart === el.value.length))
  await button("Current result").click()
  await page.locator("#calculations-copy").waitFor({state: "detached"})
  await page.locator("#calculations-status:focus").waitFor()
  step = width + " replay"
  const input = panel.locator("input[name=reference]")
  await input.fill(ref)
  await input.press("Enter")
  step = width + " historical"
  await panel.getByText(/Historical snapshot/).waitFor()
  step = width + " cleared input"
  await page.waitForFunction(() => document.querySelector("#calculations-replay input")?.value === "")
  assert.equal(await input.inputValue(),"")
  step = width + " navigation"
  assert.equal(page.url(),url)
  step = width + " storage"
  assert(await page.evaluate(value => !JSON.stringify([localStorage,sessionStorage,history.state]).includes(value),ref))
  step = width + " close"
  await button("Close").click()
  await page.locator("#calculations-title:focus").waitFor()
  assert.equal(await page.locator("#calculations-result").count(),0)
  step = width + " reconnect"
  await button(/Explain/).click()
  await button("Show reference").click()
  await copy.waitFor()
  await connection.close()
  await page.locator("#calculations-copy").waitFor({state: "detached"})
  await page.locator(".phx-connected #calculations").waitFor()
  assert.equal(await page.locator("#calculations-result").count(),0)
  await button(/Explain/).click()
  await page.locator("#calculations-status:focus").waitFor()
  step = width + " shared table"
  const company = process.argv[3], metric = process.argv[4]
  await page.goto(base + "/companies")
  await page.locator(".phx-connected #workspace-menu").click()
  await page.locator("[phx-click='workspace:open']").click()
  const trigger = page.locator(`#explain-${company}-${metric}`)
  await trigger.focus()
  await page.keyboard.press("Enter")
  const table = page.locator("#table-calculations")
  step = width + " table focus"
  await page.locator("#table-calculations-status:focus").waitFor()
  await table.getByText("80000 PLN",{exact:true}).first().waitFor()
  assert.equal(await page.locator("#company-preview").count(),0)
  const fits = el => el.scrollWidth <= el.clientWidth && el.clientWidth > 0 &&
    el.getBoundingClientRect().right <= innerWidth && el.getBoundingClientRect().left >= 0
  step = width + " table layout"
  assert(await table.evaluate(fits))
  await table.getByRole("button",{name:"Show reference"}).click()
  const linked = await page.locator("#table-calculations-copy:focus").inputValue()
  await table.getByRole("button",{name:"Close"}).press("Enter")
  step = width + " table return"
  await page.locator(`#explain-${company}-${metric}:focus`).waitFor()
  step = width + " linked preview"
  await page.locator(`#company-${company} a`).press("Enter")
  const preview = page.locator("#company-preview")
  await preview.getByRole("button",{name:/Explain/}).press("Enter")
  await page.locator(`#preview-${metric}-status:focus`).waitFor()
  await preview.getByText("80000 PLN",{exact:true}).first().waitFor()
  step = width + " preview layout"
  assert(await preview.locator(`#preview-${metric}`).evaluate(fits))
  step = width + " preview refuses table reference"
  const replay = preview.locator("input[name=reference]")
  await replay.fill(linked)
  await replay.press("Enter")
  await preview.getByRole("alert").waitFor()
  assert(!page.url().includes(linked))
  assert.equal(await preview.locator(`#preview-${metric}-result`).count(),0)
  await preview.getByRole("button",{name:"Current result"}).click()
  await preview.getByText("80000 PLN",{exact:true}).first().waitFor()
  await page.locator("#preview-close").press("Enter")
  await preview.waitFor({state:"detached"})
  step = width + " opportunity preview"
  await page.goto(base + "/opportunities")
  const opportunity = "#preview-" + process.argv[5]
  await page.locator(".phx-connected " + opportunity).press("Enter")
  step = width + " opportunity heading"
  await page.locator("#preview-heading:focus").waitFor()
  const details = page.locator("#opportunity-preview")
  await details.getByRole("button",{name:/Explain/}).press("Enter")
  step = width + " opportunity result"
  await page.locator("#opportunity-preview-status:focus").waitFor()
  step = width + " opportunity value"
  await details.getByText("0.5 ratio",{exact:true}).first().waitFor()
  assert(await details.evaluate(fits))
  step = width + " opportunity close"
  await page.locator("#dismiss-preview").press("Enter")
  await details.waitFor({state:"detached"})
  step = width + " opportunity return"
  await page.locator(opportunity + ":focus").waitFor()
  await page.close()
}

chromium.launch().then(async browser => {
  try {
    for (const width of [1440,390]) await check(browser,width)
  } finally {
    await browser.close()
  }
}).catch(() => {
  console.error("Browser check failed at " + step)
  process.exitCode = 1
})
