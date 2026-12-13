// Run through private_views_browser_test.exs with a disposable sandbox session.
const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const base = "http://localhost:" + process.argv[2]

async function run(browser) {
  const page = await browser.newPage()
  const errors = []
  page.on("pageerror", e => errors.push(e.message))
  page.setDefaultTimeout(5000)
  await page.context().addCookies([{name: "_crm_key", value: process.env.FULL_SESSION, url: base}])
  const at = selector => page.locator(selector)
  const shot = async name => {
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), name)
    if (process.env.DIRECTORY_SHOTS) {
      await page.screenshot({path: process.env.DIRECTORY_SHOTS + "/" + name + ".png"})
    }
  }
  for (const width of [1440,390]) {
    await page.setViewportSize({width,height:900})
    for (const kind of ["companies","people"]) {
      await page.goto(base + "/" + kind)
      if (process.argv[3] === "recovery") {
        await at(".phx-connected #directory-default").waitFor()
        assert.equal(await at("#"+kind+", #views-new, [data-view-id]").count(), 0)
        await shot(kind+"-paused-"+width)
        const activate = async keyboard => {
          if (keyboard) await at("#directory-default").press("Enter")
          else await at("#directory-default").click()
          await at("#views-off").waitFor()
          await at("#"+kind+" tr").first().waitFor()
          assert.equal(await at("#views-new, [data-view-id]").count(), 0)
        }
        await activate(true)
        await shot(kind+"-temporary-"+width)
        await at("#directory-retry").press("Space")
        await at("#directory-default").waitFor()
        assert.equal(await at("#"+kind).count(), 0)
        await activate(false)
        await page.reload()
        await at(".phx-connected #directory-default").waitFor()
        continue
      }
      await at(".phx-connected #"+kind).waitFor()
      if (kind === "companies") {
        await at("#directory-fields").click()
        await at("#column-domain").click()
        await at("#sort-domain").waitFor({state:"detached"})
        await page.keyboard.press("Escape")
      } else {
        await at("#people-filter select").selectOption({label:"Orchid Studio"})
        await at(".dir-chip").waitFor()
      }
      await at("#views-new").press("Enter")
      await at("#view-save input:focus").fill("Shortlist")
      await shot(kind+"-warning-"+width)
      await at("#view-save input").press("Enter")
      await at("[data-view-id][aria-pressed=true]").waitFor()
      await page.reload()
      await at(".phx-connected [data-view-id][aria-pressed=true]").waitFor()
      if (kind === "companies") assert.equal(await at("#sort-domain").count(),0)
      else assert.equal(await at("#people tr").count(),1)
      await shot(kind+"-saved-"+width)
      await at("[phx-click='views:all']").click()
      await at("[data-view-id][aria-pressed=false]").waitFor()
      await at("[data-view-id]").press("Enter")
      await at("[data-view-id][aria-pressed=true]").waitFor()
      if(kind === "people") {
        await page.context().addCookies([{name:"_crm_key",value:process.env.LIMITED_SESSION,url:base}])
        await page.reload()
        await at(".phx-connected #view-repair").waitFor()
        assert.equal(await at("#people").count(),0)
        await shot("repair-"+width)
        await at("#view-cancel").press("Enter")
        await at("#view-repair").waitFor({state:"detached"})
        await page.context().addCookies([{name:"_crm_key",value:process.env.FULL_SESSION,url:base}])
        await page.reload()
        await at(".phx-connected #people").waitFor()
        assert.equal(await at("#people tr").count(),1)
      }
      await at("#views-delete").click()
      await at("#view-delete-confirm").click()
      await at("[data-view-id]").waitFor({state:"detached"})
    }
  }
  assert.deepEqual(errors, [])
}
chromium.launch().then(async browser => {
  try { await run(browser) } finally { await browser.close() }
}).catch(error => { console.error(error); process.exitCode = 1 })
