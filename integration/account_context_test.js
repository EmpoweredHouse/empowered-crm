const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const base = "http://localhost:" + process.argv[2]
const url = base + "/companies/" + process.argv[3]

async function run(browser, width) {
  const page = await browser.newPage({viewport: {width,height:900}})
  const errors = []
  page.on("pageerror", e => errors.push(e.message))
  await page.context().addCookies([{name:"_crm_key",value:process.env.ACCOUNT_SESSION,url:base}])
  page.setDefaultTimeout(6000)
  const ready = async () => {
    await page.goto(url)
    await page.locator(".phx-connected #account-warning").waitFor()
    assert.match(await page.locator("#account-warning").innerText(),/personal details, secrets and private correspondence/)
  }
  const input = field => page.locator("#account-" + field + "_" + field)
  const save = async (field, keyboard) => {
    const button = page.locator("#save-account-" + field)
    const token = page.locator("#account-" + field + " input[type=hidden]")
    const old = await token.inputValue()
    if (keyboard) await button.press("Enter")
    else await button.click()
    await page.waitForFunction(([field, old]) => document.querySelector("#account-" + field + " input[type=hidden]").value !== old, [field,old])
  }
  let liveSocket
  await page.routeWebSocket("**/live/websocket**", socket => {
    socket.connectToServer()
    liveSocket = socket
  })
  await ready()
  await input("brief").fill("Confirm the May renewal " + width)
  await input("tags").fill(" Retail \nRETAIL\nLocal")
  await input("rating").selectOption("4")
  await save("rating",true)
  await save("tags",false)
  assert.equal(await input("brief").inputValue(),"Confirm the May renewal " + width)
  const previous = await page.locator("#account-brief input[type=hidden]").inputValue()
  const reconnect = page.waitForEvent("websocket", ws => ws.url().includes("/live/websocket"))
  await liveSocket.close({code:1012, reason:"Test reconnect"})
  await reconnect
  await page.locator(".phx-connected #account-warning").waitFor()
  assert.equal(await page.locator("#account-brief input[type=hidden]").inputValue(), previous)
  assert.equal(await input("brief").inputValue(),"Confirm the May renewal " + width)
  await save("brief",true)
  await ready()
  assert.equal(await input("tags").inputValue(),"Retail\nLocal")
  assert.equal(await input("rating").inputValue(),"4")
  assert.equal(await input("brief").inputValue(),"Confirm the May renewal " + width)
  await page.locator("#account-context").evaluate(el => el.scrollIntoView({block:"center"}))
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth))
  if (process.env.DIRECTORY_SHOTS) await page.screenshot({path:process.env.DIRECTORY_SHOTS + "/account-" + width + ".png"})
  await save("clear",false)
  await ready()
  assert.equal(await input("rating").inputValue(),"")
  assert.deepEqual(errors,[])
  await page.close()
}
chromium.launch().then(async browser => {
  try { for (const width of [1440,390]) await run(browser,width) }
  finally { await browser.close() }
}).catch(e => { console.error(e); process.exitCode = 1 })
