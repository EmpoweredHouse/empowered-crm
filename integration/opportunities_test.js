const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const base = "http://localhost:" + process.argv[2]
const url = base + "/opportunities?q=Pilot"
const id = process.argv[3]
let step = "launch"

async function check(browser, width, height) {
  const phone = width === 390
  const page = await browser.newPage({viewport: {width, height}, hasTouch: phone})
  page.setDefaultTimeout(6000)
  const session = value => page.context().addCookies([{name: "_crm_key", value, url: base}])
  await session(process.env.FULL_SESSION)
  step = width + " load"
  await page.goto(url)
  const preview = page.locator("#preview-" + id)
  await page.locator(".phx-connected #opportunities").waitFor()
  await preview.waitFor()
  await page.evaluate(() => document.fonts.ready)
  step = width + " layout"
  const table = page.getByRole("table").filter({has: preview})
  await table.getByRole("columnheader", {name: "Actions", exact: true}).waitFor()
  const fits = () => page.evaluate(() => document.documentElement.scrollWidth === innerWidth)
  assert(await fits())
  assert.equal(await table.getByRole("row").count(), 2)
  const capture = async name => {
    if (process.env.DIRECTORY_SHOTS) {
      await page.screenshot({path: process.env.DIRECTORY_SHOTS + "/opportunities-" + name + ".png"})
    }
  }
  await capture(width)

  if (phone) {
    step = "touch scroll to preview"
    await swipeToActions(page, table, preview)
    assert(await fits())
    await capture("actions")
    await preview.tap()
  } else {
    step = "pointer preview"
    await preview.click()
  }

  step = width + " preview and return"
  await page.locator("#preview-heading:focus").waitFor()
  assert.equal(await page.locator("#preview-heading").innerText(), "Pilot renewal")
  await page.locator("#dismiss-preview").press("Enter")
  await page.locator("#preview-" + id + ":focus").waitFor()
  assert.equal(page.url(), url)

  step = width + " keyboard navigation"
  await page.locator("#sort-name").focus()
  for (const column of ["amount", "stage", "close", "company"]) {
    await page.keyboard.press("Tab")
    await page.locator("#sort-" + column + ":focus").waitFor()
  }
  await page.keyboard.press("Tab")
  await page.locator("#preview-" + id + ":focus").waitFor()
  step = width + " keyboard viewport"
  await page.waitForFunction(insideTable, await preview.elementHandle())
  await capture("keyboard-" + width)
  assert(await fits())
  await page.keyboard.press("Enter")
  await page.locator("#preview-heading:focus").waitFor()
  await capture("preview-" + width)

  step = width + " denied list and retry"
  await session(process.env.LIMITED_SESSION)
  await page.reload()
  await page.locator(".phx-connected #opportunities-empty").waitFor()
  assert.equal(await page.getByText("Pilot renewal", {exact: true}).count(), 0)
  await capture("denied-" + width)
  await session(process.env.FULL_SESSION)
  await page.reload()
  await page.locator(".phx-connected #preview-" + id).waitFor()
  assert.equal(page.url(), url)
  assert(await fits())
  await page.close()
}

function insideTable(element) {
  const box = element.getBoundingClientRect()
  const bounds = element.closest("table").parentElement.getBoundingClientRect()
  return box.left >= bounds.left && box.right <= bounds.right &&
    box.top >= 0 && box.bottom <= innerHeight
}

async function swipeToActions(page, table, preview) {
  const client = await page.context().newCDPSession(page)
  const {x, y, width, height} = await table.locator("..").boundingBox()
  assert(!(await preview.evaluate(insideTable)))
  const touch = (type, offset) => client.send("Input.dispatchTouchEvent", {
    type, touchPoints: type === "touchEnd" ? [] : [{x: x + offset, y: y + height / 2}]
  })
  for (let swipe = 0; swipe < 2; swipe++) {
    await touch("touchStart", width - 20)
    for (let offset = width - 40; offset > 10; offset -= 20) await touch("touchMove", offset)
    await touch("touchEnd")
  }
  await page.waitForFunction(insideTable, await preview.elementHandle())
  assert(await table.evaluate(t => t.parentElement.scrollLeft > 0 && window.scrollX === 0))
}

chromium.launch().then(async browser => {
  try {
    await check(browser, 1440, 900)
    await check(browser, 390, 844)
  } finally {
    await browser.close()
  }
}).catch(() => {
  console.error("Browser check failed at " + step)
  process.exitCode = 1
})
