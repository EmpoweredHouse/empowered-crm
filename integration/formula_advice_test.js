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
  await page.getByLabel("Multiply monthly rate by contract months").check()
  await button("Preview request").press("Enter")
  await fits("#outbound")
  await button("Confirm and send").press("Enter")
  await fits("#proposal")
  const proposal = page.locator("#proposal")
  assert.equal(await proposal.getByLabel("Expected · EUR").inputValue(), "60000")
  await proposal.locator('[name="proposal[nodes][r2][value]"]').fill("4")
  await proposal.getByLabel("Expected · EUR").fill("80000")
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
