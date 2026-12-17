const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const base = "http://localhost:" + process.argv[2]
async function run(browser) {
  async function signedIn(value,width) {
    const page = await browser.newPage({viewport:{width,height:900}})
    await page.context().addCookies([{name:"_crm_key",value,url:base}])
    page.setDefaultTimeout(6000)
    return page
  }
  async function shot(page,name) {
    assert(await page.evaluate(()=>document.documentElement.scrollWidth <= innerWidth))
    if (process.env.VIEW_EVIDENCE) await page.screenshot({path:process.env.VIEW_EVIDENCE+"/"+name+".png",fullPage:true})
  }
  const author = await signedIn(process.env.AUTHOR_SESSION,1440)
  await author.goto(base+"/opportunities")
  await author.locator(".phx-connected #view-editor summary").press("Enter")
  await author.locator('#view-form [value="proposal"]').press("Space")
  await author.locator("#view-form select").selectOption({label:"Orchid Studio"})
  assert(!await author.locator('#view-form [name="shared"]').isChecked())
  await author.locator('#view-form [name="shared"]').check()
  await shot(author,"editor")
  await author.locator("#view-form button").press("Enter")
  await author.locator("#active-view").waitFor()
  await shot(author,"desktop")
  const viewer = await signedIn(process.env.VIEWER_SESSION,390)
  await viewer.goto(base+"/opportunities")
  await viewer.locator(".phx-connected #view-picker summary").click()
  await viewer.locator("#view-picker a").first().click()
  await viewer.locator("#active-view").waitFor()
  assert.equal(await viewer.locator("#view-editor").count(),0)
  assert.equal(await viewer.locator("#opportunities tr").count(),1)
  await shot(viewer,"narrow")
  const editor = author.locator("#view-editor")
  if (!await editor.locator("button").isVisible()) await editor.locator("summary").click()
  await editor.locator('[value="new"]').check()
  await editor.locator("button").click()
  await author.locator("#active-view").getByText(/Revision 2/).waitFor()
  await viewer.locator("#refresh-view").press("Enter")
  await viewer.locator("#active-view").getByText(/Revision 2/).waitFor()
  assert.equal(await viewer.locator("#opportunities tr").count(),2)
  await shot(viewer,"revised")
  const denied = await signedIn(process.env.DENIED_SESSION,390)
  await denied.goto(viewer.url())
  await denied.locator(".phx-connected #view-unavailable").waitFor()
  await denied.getByText("Retry",{exact:true}).click()
  await denied.locator("#view-unavailable").waitFor()
  assert.equal(await denied.locator("#opportunities, #opportunities-empty, #active-view, #page-count").count(),0)
  await shot(denied,"denial-retry")
}
chromium.launch().then(async browser => {
  try { await run(browser) } finally { await browser.close() }
}).catch(error=>{console.error(error);process.exitCode=1})
