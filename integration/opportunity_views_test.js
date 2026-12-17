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
  // Drop only the acknowledgement, after the server has processed the command.
  const mode = process.env.REJOIN
  const outage = mode !== "normal"
  let route
  async function projection(status) {
    const response = await fetch(base+"/projection/"+status, {method:"POST"})
    assert.equal(response.status,200)
    return Number(await response.text())
  }
  let acceptedRevision
  let dropSave = false
  await author.routeWebSocket("**/live/websocket**", socket => {
    route = socket
    const server = socket.connectToServer()
    let pending
    socket.onMessage(data => {
      const [,ref,,,payload] = JSON.parse(data)
      if (dropSave && payload?.event === "save-view") {
        pending = ref
        dropSave = false
      }
      server.send(data)
    })
    server.onMessage(async data => {
      const [,ref,,type] = JSON.parse(data)
      if (pending && type === "live_patch") return
      if (pending && type === "phx_reply" && ref === pending) {
        if (outage) acceptedRevision = await projection("stale")
        socket.close({code:4000})
        return
      }
      socket.send(data)
    })
  })
  async function replaced(selector) {
    await author.waitForFunction(selector =>
      window.liveSocket.socket.conn !== window.oldSocket && window.liveSocket.isConnected() &&
      document.querySelector(".phx-connected " + selector), selector)
    assert(await author.evaluate(() => window.originalDocument === document))
  }
  async function interrupt() {
    await author.evaluate(() => { window.oldSocket = window.liveSocket.socket.conn })
    await route.close({code:4000})
  }
  async function replayDuringOutage(session, url, expectedPending) {
    const page = await signedIn(session,390)
    let connection
    await page.routeWebSocket("**/live/websocket**", socket => {
      connection = socket
      socket.connectToServer()
    })
    await page.goto(url)
    await page.locator(".phx-connected #view-unavailable").waitFor()
    const token = await author.locator("#view-form [name=recovery]").inputValue()
    await page.locator("#view-form").evaluate((form,value) => {
      window.originalDocument = document
      window.oldSocket = window.liveSocket.socket.conn
      const input = document.createElement("input")
      Object.assign(input,{type:"hidden",name:"recovery",value})
      form.append(input)
    },token)
    await connection.close({code:4000})
    await page.waitForFunction(() => window.liveSocket.socket.conn !== window.oldSocket &&
      window.liveSocket.isConnected() && document.querySelector(".phx-connected #view-unavailable"))
    assert(await page.evaluate(() => window.originalDocument === document))
    assert.equal(await page.locator("#view-form input").count(),expectedPending ? 1 : 0)
    return page
  }
  async function loseReply(revision) {
    const form = author.locator("#view-form")
    dropSave = true
    await author.evaluate(() => {
      window.oldSocket = window.liveSocket.socket.conn
      window.draft = [...new FormData(document.querySelector("#view-form"))]
    })
    await form.locator("button").click()
    if (outage) {
      for (let i=0; i<(mode === "unavailable" ? 1 : 3); i++) {
        if (i) await interrupt()
        await replaced("#view-unavailable input[type=hidden][name=recovery]")
        assert.equal(acceptedRevision,revision)
        assert(await form.evaluate((el,first) => {
          const field = el.elements[0]
          if (first) window.recovery = field.value
          return el.hidden && el.elements.length === 1 && field.value &&
            field.value === window.recovery &&
            window.draft.every(([,value]) => value.length < 5 || !el.outerHTML.includes(value))
        },i === 0))
      }
      await shot(author,"unavailable-"+revision)
      let readOnly
      if (mode === "repeated" && revision === 2) {
        await (await replayDuringOutage(process.env.VIEWER_SESSION,author.url(),false)).close()
        await (await replayDuringOutage(process.env.AUTHOR_SESSION,base+"/opportunities",false)).close()
        readOnly = await replayDuringOutage(process.env.READ_ONLY_SESSION,author.url(),true)
      }
      assert.equal(await projection("running"),revision)
      if (readOnly) {
        await readOnly.locator("#view-unavailable button").click()
        await readOnly.locator("#active-view").waitFor()
        assert.equal(await readOnly.locator("#view-form, #view-editor").count(),0)
        await readOnly.close()
      }
      if (mode === "direct") await interrupt()
      else await author.locator("#view-unavailable button").click()
    }
    await replaced("#view-form button:enabled")
    assert(await form.evaluate(el => JSON.stringify([...new FormData(el)]) === JSON.stringify(window.draft)))
    if (!await form.isVisible()) await author.locator("#view-editor summary").click()
  }
  await author.goto(base+"/opportunities")
  await author.evaluate(() => { window.originalDocument = document })
  await author.locator(".phx-connected #view-editor summary").press("Enter")
  await author.locator('#view-form [value="proposal"]').press("Space")
  await author.locator("#view-form select").selectOption({label:"Orchid Studio"})
  assert(!await author.locator('#view-form [name="shared"]').isChecked())
  await author.locator('#view-form [name="shared"]').check()
  await shot(author,"editor")
  await loseReply(1)
  await author.locator("#view-form button").press("Enter")
  await author.locator("#active-view").waitFor()
  assert.equal(await author.locator("#view-picker a").count(),1)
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
  await loseReply(2)
  await editor.locator("button").click()
  await author.locator("#active-view").getByText(/Revision 2/).waitFor()
  await author.waitForFunction(() => document.querySelector("#view-form [name=editor]").value !== window.draft[0][1])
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
  if (!await editor.locator("button").isVisible()) await editor.locator("summary").click()
  await editor.locator('[name="shared"]').uncheck()
  await editor.locator("button").click()
  await author.locator("#active-view").getByText(/Revision 3/).waitFor()
}
chromium.launch().then(async browser => {
  try { await run(browser) } finally { await browser.close() }
}).catch(error=>{console.error(error);process.exitCode=1})
