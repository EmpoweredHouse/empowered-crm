const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const base = "http://localhost:" + process.argv[2]

async function exercise(browser, width) {
  const page = await browser.newPage({viewport: {width, height: 850}})
  page.setDefaultTimeout(7500)
  await page.context().addCookies([{name: "_crm_key", value: process.env.FULL_SESSION, url: base}])
  await page.goto(base + "/settings/accounts?section=metrics")
  await page.locator(".phx-connected #metric-panel").waitFor()
  const button = name => page.getByRole("button", {name})
  const fits = async selector => {
    await page.locator(selector).waitFor()
    assert.ok(await page.locator(selector).evaluate(node =>
      node.scrollWidth <= node.clientWidth + 1 && node.getBoundingClientRect().right <= innerWidth
    ), selector + " overflows at " + width)
  }
  await button(/Bookings/).press("Enter")
  await fits("#ask-advice")
  await page.getByLabel("Describe the rule").selectOption("Calculate monthly revenue")
  await page.getByLabel("Coverage period").selectOption("over the agreed number of months")
  await button("Preview request").press("Enter")
  await fits("#outbound")
  const body = JSON.parse(await page.locator("#outbound").textContent())
  assert.equal(JSON.parse(body.messages[0].content).description, "Calculate monthly revenue over the agreed number of months")
  await button("Confirm and send").press("Enter")
  await fits("#proposal")
  const proposal = page.locator("#proposal")
  const expected = proposal.getByLabel("Expected · EUR")
  const check = () => button("Check total").press("Enter")
  const alert = proposal.getByRole("alert")
  const hidden = async () => assert.equal(/60,?000/.test(await page.locator("#metric-panel").innerHTML()), false)
  await hidden()
  await check()
  await alert.getByText(/Enter/).waitFor()
  await hidden()
  await expected.fill("60001")
  await check()
  await alert.getByText(/EUR 60,001.*EUR 60,000/).waitFor()
  await fits("#proposal")
  assert.equal(await expected.inputValue(), "60001")
  await proposal.locator('[name="proposal[nodes][r2][value]"]').fill("4")
  await check()
  await alert.getByText(/EUR 60,001.*EUR 80,000/).waitFor()
  await expected.fill("80000")
  await check()
  await button("Copy to draft").press("Enter")
  await page.getByText(/Copied to the unsaved draft/).waitFor()
  await button("Run tests").press("Enter")
  await page.locator("#formula-results").getByText("EUR 80,000").first().waitFor()
  await page.close()
}

async function main() {
  const browser = await chromium.launch()
  try {
    for (const width of [1280, 390]) await exercise(browser, width)
  } finally {
    await browser.close()
  }
}

main().catch(error => { console.error(error); process.exitCode = 1 })
