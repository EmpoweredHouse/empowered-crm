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
