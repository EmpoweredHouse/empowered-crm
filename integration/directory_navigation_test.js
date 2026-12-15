const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const base = "http://localhost:" + process.argv[2]

async function prepareFilter(page, kind) {
  const at = s => page.locator(s)
  await at("#directory-filter").click()
  await page.getByLabel("Field",{exact:true}).selectOption(kind === "company" ? "icp" : "job_title")
  const value = page.getByLabel("Value", {exact:true})
  if (kind === "company") await page.getByLabel("ICP", {exact:true}).selectOption("true")
  else await value.fill("Designer")
}

async function checkRapidSwitch(context, directory, kind) {
  const page = await context.newPage()
  page.setDefaultTimeout(5000)
  const errors = []
  page.on("pageerror", e => errors.push(e.message))
  // Deliver replies in order, only after both physical actions have happened.
  let held
  await page.routeWebSocket("**/live/websocket*", socket => {
    const server = socket.connectToServer()
    server.onMessage(message => held ? held.push(() => socket.send(message)) : socket.send(message))
  })
  const overlap = async actions => {
    held = []
    await actions()
    const replies = held
    held = null
    replies.forEach(send => send())
  }
  const rows = page.locator("a[id^='open-" + kind + "-']")
  const close = page.locator("#preview-close")
  await page.goto(base + "/" + directory)
  await page.locator(".phx-connected #" + directory).waitFor()
  const ids = await rows.evaluateAll(links => links.map(a => new URL(a.href).searchParams.get("preview")))
  const list = page.url()
  const checkPreview = async index => {
    await page.waitForURL(url => url.searchParams.get("preview") === ids[index])
    await page.locator(".phx-connected [data-selected='" + ids[index] + "'] #preview-open[href^='/" +
      directory + "/" + ids[index] + "?']").waitFor()
    await page.locator("#" + kind + "-preview").waitFor()
    assert.deepEqual(errors, [])
  }
  const preview = async index => {
    await checkPreview(index)
    await page.locator("#preview-close:focus").waitFor()
  }
  const open = async index => {
    await rows.nth(index).click()
    await preview(index)
  }
  await open(6)
  const first = page.url()
  await page.goBack()
  await page.waitForURL(list)
  await page.locator(".phx-connected #" + directory).waitFor()
  await page.locator("[phx-hook=DirectoryFocus]:not([data-selected])").waitFor()
  assert.equal(await page.locator("#preview-open").count(), 0)
  await page.goForward()
  await checkPreview(6)
  assert.equal(page.url(), first)
  await page.reload()
  await checkPreview(6)
  for (const enter of [false, true]) {
    await open(7)
    await overlap(async () => {
      await page.goBack()
      if (enter) await rows.nth(5).press("Enter")
      else await rows.nth(5).click()
    })
    await checkPreview(5)
    await open(6)
  }
  for (const [direction, step] of [["previous", -1], ["next", 1]]) {
    const neighbor = page.locator("#directory-" + direction)
    await overlap(async () => {
      await rows.nth(9).click()
      await neighbor.click()
    })
    await checkPreview(9 + step)
    await open(6)
    await neighbor.focus()
    await page.keyboard.press("Enter")
    // Real key cadence, with no refocusing between activations.
    await page.waitForTimeout(150)
    await page.keyboard.press("Enter")
    await checkPreview(6 + 2 * step)
    await open(6)
  }
  await rows.first().press("Enter")
  await preview(0)
  await overlap(async () => {
    await page.keyboard.press("Escape")
    await rows.nth(1).press("Enter")
  })
  await preview(1)
  await overlap(async () => {
    await close.click()
    await rows.nth(2).click()
  })
  await preview(2)
  await overlap(async () => {
    await close.click()
    await rows.nth(4).click()
    await rows.nth(3).locator("xpath=ancestor::td").click({position: {x: 4, y: 8}})
  })
  await preview(3)
  // Back supersedes both the pending close and the queued row.
  await overlap(async () => {
    await page.keyboard.press("Escape")
    await rows.nth(5).press("Enter")
    await page.goBack()
  })
  await preview(2)
  await page.goForward()
  await preview(3)
  await page.reload()
  await preview(3)
  await rows.nth(6).click()
  await preview(6)
  // Simulate a refreshed list dropping the queued target before the close settles.
  await overlap(async () => {
    await close.click()
    await rows.nth(9).click()
    await rows.nth(9).evaluate(link => {
      const id = link.id
      document.addEventListener("phx:update", () => document.getElementById(id)?.remove(), {once: true})
    })
  })
  await page.waitForURL(url => !url.searchParams.has("preview"))
  await page.locator("#open-" + kind + "-" + ids[6] + ":focus").waitFor()
  assert.equal(await page.locator("#preview-open").count(), 0)
  assert.equal(await page.locator(".phx-error, .phx-client-error, .phx-server-error").count(), 0)
  // Search supersedes a queued choice even when the row survives the search.
  await open(6)
  await overlap(async () => {
    await close.click()
    await rows.nth(4).click()
    await page.getByLabel("Search directory").fill("Twin")
  })
  await page.getByLabel("Clear search").waitFor()
  assert.equal(new URL(page.url()).searchParams.has("preview"), false)
  assert.equal(await page.locator("#preview-open").count(), 0)
  await open(7)
  // Applying a filter also supersedes an unfinished row lookup and its queued step.
  await prepareFilter(page, kind)
  await overlap(async () => {
    await rows.nth(8).click()
    await page.locator("#directory-next").click()
    await page.locator("#directory-apply").click()
  })
  await page.getByLabel("Remove filter group").waitFor()
  assert.equal(new URL(page.url()).searchParams.has("preview"), false)
  assert.equal(await page.locator("#preview-open").count(), 0)
  await open(6)
  await page.goto(list)
  await page.locator(".phx-connected #" + directory).waitFor()
  await checkBoundaries(page, kind, ids, rows, preview, checkPreview, overlap)
  await page.close()
}

async function checkBoundaries(page, kind, ids, rows, preview, checkPreview, overlap) {
  // Read both pages independently of the neighbor links under test.
  const split = ids.length
  await page.locator("[phx-click='directory:next']").click()
  await page.locator("nav[aria-label='Directory pages']").getByText(/Page 2/).waitFor()
  ids.push(...await rows.evaluateAll(links => links.map(a => new URL(a.href).searchParams.get("preview"))))
  assert.equal(ids.length, 47)
  const enter = () => page.keyboard.press("Enter")
  const row = index => "#open-" + kind + "-" + ids[index]
  const start = async (index, direction) => {
    await page.locator(row(index)).press("Enter")
    await preview(index)
    await page.locator("#directory-" + direction).focus()
  }
  const escape = async index => {
    await page.keyboard.press("Escape")
    await page.locator(row(index) + ":focus").waitFor()
  }
  const twice = async () => {
    await enter()
    await enter()
  }

  for (const queued of [false, true]) {
    // Visit the last result on page two, cross to page one, then return.
    for (const [direction, step, end, reverse, edge] of [
      ["next", 1, ids.length - 1, "previous", split],
      ["previous", -1, 0, "next", split - 1]
    ]) {
      await start(end - step, direction)
      if (queued) await overlap(twice)
      else await enter()
      await checkPreview(end)
      assert.equal(await page.locator("#directory-" + direction).count(), 0)
      const boundary = page.locator("#" + kind + "-preview nav:focus")
      await boundary.waitFor()
      assert.equal(await boundary.getAttribute("aria-description"), end === 0 ? "First record" : "Last record")
      const url = page.url()
      await enter()
      await checkPreview(end)
      assert.equal(page.url(), url)
      if (queued) {
        await escape(end)
      } else {
        await page.keyboard.press("Tab")
        await page.locator("#directory-" + reverse + ":focus").waitFor()
        await enter()
        await checkPreview(end - step)
        await escape(end - step)
      }

      // At a page break the same direction still works on the second Enter.
      await start(edge + step, reverse)
      if (queued) {
        await overlap(twice)
      } else {
        await enter()
        await checkPreview(edge)
        await enter()
      }
      await checkPreview(edge - step)
      await page.locator("#directory-" + reverse + ":focus").waitFor()
      await escape(edge - step)
    }
  }
}

async function checkRowLinks(page, kind) {
  const context = page.context()
  const at = s => page.locator(s)
  const rows = at("a[id^='open-" + kind + "-']")
  const choice = at("#companies [role=checkbox]").first()
  if (kind === "company") {
    await at("#company-group select").selectOption("owner")
    await at("#companies th").first().waitFor()
    await choice.click()
    await at("#company-select-page[aria-checked=mixed]").waitFor()
  }
  await rows.first().locator("xpath=ancestor::td").click({position: {x: 4, y: 8}})
  await at("#preview-close:focus").waitFor()
  assert.equal(new URL(page.url()).searchParams.get("preview"),
    new URL(await rows.first().getAttribute("href"), base).searchParams.get("preview"))
  const before = page.url()
  const preview = await at("#preview-open").getAttribute("href")
  for (const options of [{modifiers: [process.platform === "darwin" ? "Meta" : "Control"]}, {button: "middle"}]) {
    const other = rows.nth(1)
    const target = new URL(await other.getAttribute("href"), base)
    const [popup] = await Promise.all([context.waitForEvent("page"), other.click(options)])
    await popup.locator(".phx-connected #preview-open").waitFor()
    assert.equal(new URL(popup.url()).searchParams.get("preview"), target.searchParams.get("preview"))
    await popup.close()
    assert.equal(page.url(), before)
    assert.equal(await at("#preview-open").getAttribute("href"), preview)
    assert.equal(await at("#preview-close:focus").count(), 1)
    if (kind === "company") {
      assert.equal(await at("#company-group select").inputValue(), "owner")
      assert.equal(await choice.getAttribute("aria-checked"), "true")
    }
  }
  await page.keyboard.press("Escape")
  await at("#" + await rows.first().getAttribute("id") + ":focus").waitFor()
  if (kind === "company") {
    await at("#company-group select").selectOption("")
    await at("#companies th").first().waitFor({state: "detached"})
  }
}

async function check(browser, width, directory, kind) {
  const context = await browser.newContext({viewport: {width, height: 800}})
  const page = await context.newPage()
  page.setDefaultTimeout(9000)
  const errors = []
  page.on("pageerror", e => errors.push(e.message))
  await page.context().addCookies([{name: "_crm_key", value: process.env.FULL_SESSION, url: base}])
  const at = s => page.locator(s)
  const shot = async label => {
    if (process.env.DIRECTORY_SHOTS) {
      await page.screenshot({path: process.env.DIRECTORY_SHOTS + "/" + directory + "-" + label + "-" + width + ".png"})
    }
  }
  await page.goto(base + "/" + directory)
  await at(".phx-connected #" + directory).waitFor()
  assert.ok(await at("#page-header").evaluate(el => getComputedStyle(el).display === "flex"))
  await checkRapidSwitch(context, directory, kind)
  await checkRowLinks(page, kind)
  await at("#directory-sort select[name=dir]").selectOption("desc")
  await at("#directory-sort option[value=desc][selected]").waitFor({state:"attached"})
  await prepareFilter(page, kind)
  await at("#directory-apply").click()
  await at(".dir-chip").waitFor()
  await at("[phx-click='directory:next']").click()
  await at("nav[aria-label='Directory pages']").getByText(/Page 2/).waitFor()
  const rows = at("a[id^='open-" + kind + "-']")
  const origin = rows.nth(15)
  const id = await origin.getAttribute("id")
  const next = await rows.nth(16).getAttribute("id")
  await origin.evaluate(el => el.scrollIntoView({block:"center"}))
  const y = await page.evaluate(() => scrollY)
  assert.ok(y > 0)
  await origin.press("Enter")
  await at("#preview-close:focus").waitFor()
  assert.ok(new URL(page.url()).searchParams.has("focus"), "row preview needs a bound position")
  const observer = await page.context().newPage()
  observer.setDefaultTimeout(9000)
  await observer.goto(page.url())
  await observer.locator(".phx-connected #preview-close:focus").waitFor()
  await page.keyboard.press("Escape")
  await at("#" + id + ":focus").waitFor()
  await origin.click()
  await at("#preview-close:focus").waitFor()
  await at("#directory-next").press("Enter")
  await at("#preview-open[href^='/" + directory + "/" + next.slice(kind.length + 6) + "?']").waitFor()
  await at("#directory-previous").click()
  await at("#preview-open[href^='/" + directory + "/" + id.slice(kind.length + 6) + "?']").waitFor()
  await shot("preview")
  await at("#preview-open").press("Enter")
  await at(".phx-connected #back").waitFor()
  await shot("detail")
  if (kind === "company") {
    await at("#set-icp select").selectOption("false")
    await at("#set-icp button").click()
    await at("#current-icp").getByText("No").waitFor()
  } else {
    await at("#edit-person").click()
    await at("#person-form input[name='person[job_title]']").fill("Director")
    await at("#person-form-submit").click()
    await at("#edit-person").waitFor()
  }
  if (width === 1440) await page.goBack()
  else await at("#back").click()
  await at("#" + next + ":focus").waitFor()
  assert.ok(Math.abs(await page.evaluate(() => scrollY) - y) < 70)
  assert.equal(await at("#" + id + ", #preview-open").count(), 0)
  assert.equal(await at("#directory-sort select[name=dir]").inputValue(), "desc")
  assert.equal(await at(".dir-chip").count(), 1)
  assert.match(await at("nav[aria-label='Directory pages']").innerText(), /Page 2/)
  await shot("returned")
  if (width === 1440) {
    await page.goForward()
    await at(".phx-connected #back").waitFor()
    await page.reload()
    await at(".phx-connected #back").click()
    await at("#" + next + ":focus").waitFor()
  }
  // The other tab either receives a periodic refresh or reconnects with the old URL.
  if (width === 390) await observer.reload()
  await observer.locator(".phx-connected #" + next + ":focus").waitFor({timeout: 40000})
  const recovered = new URL(observer.url())
  assert.ok(recovered.searchParams.has("focus"))
  assert.ok(!recovered.searchParams.has("preview"))
  assert.equal(await observer.locator("#preview-open, #directory-paused").count(), 0)
  await observer.reload()
  await observer.locator(".phx-connected #" + next + ":focus").waitFor()
  assert.equal(await observer.locator("#directory-sort select[name=dir]").inputValue(), "desc")
  assert.equal(await observer.locator(".dir-chip").count(), 1)
  await observer.close()
  assert.deepEqual(errors, [])
  await context.close()
}

chromium.launch().then(async browser => {
  try {
    for (const width of [1440,390]) {
      await check(browser, width, "companies", "company")
      await check(browser, width, "people", "person")
    }
  } finally { await browser.close() }
}).catch(error => { console.error(error); process.exitCode = 1 })
