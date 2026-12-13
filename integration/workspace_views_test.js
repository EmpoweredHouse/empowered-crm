// Synthetic sessions provided by workspace_views_browser_test.exs.
const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const base = "http://localhost:" + process.argv[2]

async function run(browser) {
  const errors = []
  async function signedIn(value) {
    const page = await browser.newPage()
    page.on("pageerror", e => errors.push(e.message))
    await page.context().addCookies([{name: "_crm_key", value, url: base}])
    page.setDefaultTimeout(5000)
    return page
  }
  const author = await signedIn(process.env.AUTHOR_SESSION)
  const viewer = await signedIn(process.env.VIEWER_SESSION)
  let liveSocket
  await author.routeWebSocket("**/live/websocket**", socket => {
    socket.connectToServer()
    liveSocket = socket
  })
  for (const width of [1440,390]) {
    for (const kind of ["companies","people"]) {
      const shot = async (page, state) => {
        assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth))
        if (process.env.DIRECTORY_SHOTS) {
          await page.screenshot({path: process.env.DIRECTORY_SHOTS + "/shared-" + kind + "-" + state + "-" + width + ".png"})
        }
      }
      for (const page of [author,viewer]) {
        await page.setViewportSize({width,height:900})
        await page.goto(base + "/" + kind)
        await page.locator(".phx-connected #" + kind).waitFor()
      }
      await author.locator("#workspace-menu").press("Enter")
      await author.locator("#workspace-publish").click()
      await author.locator("#workspace-confirm").press("Space")
      await author.locator("#workspace-current").waitFor()
      const current = author.locator("#workspace-current")
      const first = (await current.innerText()).trim()
      assert.equal(await author.locator("#workspace-publish").count(), 0)
      const button = (page, name) => page.getByRole("button", {name, exact:true})
      const changeSort = async dir => {
        await author.locator('#directory-sort select[name="dir"]').selectOption(dir)
        await current.filter({hasText:"Local changes"}).waitFor()
      }
      await changeSort("desc")
      await author.locator("#workspace-publish").press("Enter")
      await author.locator("#workspace-confirm").click()
      await current.filter({hasNotText:first}).waitFor()
      const second = (await current.innerText()).trim()
      assert.notEqual(first,second)
      await author.goto(base + "/" + kind)
      await author.locator(".phx-connected #workspace-menu").click()
      await button(author, "Replace with current view · " + second).press("Enter")
      await author.locator("#workspace-review").filter({hasText:second}).filter({hasText:"descending"}).waitFor()
      await shot(author,"replace")
      await button(author,"Cancel").click()
      await author.locator("#workspace-confirm").waitFor({state:"detached"})
      await button(author,"Withdraw " + second).click()
      await button(author,"Withdraw permanently · " + second).waitFor()
      const previous = liveSocket
      const reconnected = author.waitForEvent("websocket", ws => ws.url().includes("/live/websocket"))
      await previous.close({code: 1012, reason: "Test reconnect"})
      await reconnected
      await author.locator(".phx-connected #workspace-confirm").waitFor()
      await button(author,"Withdraw permanently · " + second).waitFor()
      assert.notEqual(liveSocket,previous)
      await shot(author,"withdraw")
      await button(author,"Withdraw permanently · " + second).press("Space")
      await author.locator("#workspace-confirm").waitFor({state:"detached"})
      await author.locator("#workspace-menu").click()
      await button(author,"Open " + first).press("Enter")
      await current.filter({hasText:first}).waitFor()
      await viewer.locator("#workspace-menu").click()
      const open = viewer.locator('[phx-click="workspace:open"]')
      await button(viewer,"Open " + first).press("Enter")
      await viewer.locator("#workspace-current").filter({hasText:first}).waitFor()
      assert.equal(await viewer.locator('[phx-click="workspace:withdraw"]').count(), 0)
      await shot(viewer,"open")
      await changeSort("desc")
      await button(author,"Update shared view · " + first).click()
      await button(author,"Confirm replacement · " + first).waitFor()
      await shot(author,"confirm")
      await author.locator("#workspace-confirm").click()
      await current.filter({hasText:"revision 2"}).waitFor()
      await viewer.locator("#layout-board").press("Enter")
      await viewer.locator("#directory-paused").waitFor()
      assert.equal(await viewer.locator("#"+kind).count(),0)
      await shot(viewer,"paused")
      await viewer.locator("#workspace-menu").press("Space")
      await open.click()
      await viewer.locator("#workspace-current").filter({hasText:"revision 2"}).waitFor()
      await shot(viewer,"recovered")
      await author.locator('[phx-click="workspace:withdraw"]').press("Enter")
      await author.locator("#workspace-confirm").click()
      await author.locator("#workspace-current").waitFor({state:"detached"})
      await viewer.reload()
      await viewer.locator(".phx-connected #directory-paused").waitFor()
      await viewer.locator("#directory-reset").click()
      await viewer.locator("#"+kind).waitFor()
    }
  }
  assert.deepEqual(errors, [])
}
chromium.launch().then(async browser => {
  try { await run(browser) } finally { await browser.close() }
}).catch(error => { console.error(error); process.exitCode = 1 })
