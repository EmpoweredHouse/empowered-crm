const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const [port, width, renewal, spaces, absent, normal] = process.argv.slice(2)
const base = "http://localhost:" + port
let step = "launch"

chromium.launch().then(async browser => {
  try {
    const page = await browser.newPage({viewport: {width: Number(width), height: 844}})
    page.setDefaultTimeout(6000)
    await page.context().addCookies([{name: "_crm_key", value: process.env.MEMBER_SESSION, url: base}])
    const cases = [
      ["whitespace", spaces, "Untitled task"],
      ["absent", absent, "Untitled task"],
      ["normal", normal, "Confirm renewal"]
    ]
    for (const [title, id, name] of cases) {
      for (const action of ["click", "Enter"]) {
        step = "open renewal"
        await page.goto(base + "/opportunities")
        await page.locator(".phx-connected #preview-" + renewal).click()
        const row = page.locator("#follow-up-" + id)
        await row.waitFor()
        const link = row.getByRole("link", {name, exact: true})
        const box = await row.locator("a").boundingBox()
        const named = await link.count()
        step = title + " named links " + named + " width " + box?.width
        assert.equal(named, 1)
        assert(box?.width > 0 && box.height > 0)
        step = title + " " + action + " to task"
        if (action === "click") await link.click()
        else await link.press("Enter")
        await page.waitForURL(base + "/tasks/" + id)
        await page.locator(".phx-connected #task-status").waitFor()
      }
    }
  } finally {
    await browser.close()
  }
}).catch(() => {
  console.error("Browser check failed at " + step)
  process.exitCode = 1
})
