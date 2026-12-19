const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const base = "http://localhost:" + process.argv[2]
const path = "/tasks?sort=title&dir=asc&status=todo"
const titles = "a[id^=open-task-]"

async function previewFocus(browser, width, failures) {
  const page = await browser.newPage({viewport: {width, height: 844}, hasTouch: width === 390})
  page.setDefaultTimeout(4000)
  await page.context().addCookies([{name: "_crm_key", value: process.env.MEMBER, url: base}])
  const at = sel => page.locator(sel)
  const visit = async layout => {
    await page.goto(base + path + "&layout=" + layout)
    await at(".phx-connected #task-workspace").waitFor()
  }
  const checkFocus = async (control, scenario) => {
    await at("#preview-close").waitFor()
    if (!await control.evaluate(el => el === document.activeElement)) {
      const tag = await page.evaluate(() => document.activeElement.tagName)
      failures.push(width + " " + scenario + " focused " + tag)
    }
  }

  for (const [index, column] of ["Status", "Due", "Assignee"].entries()) {
    for (const navigate of [false, true]) {
      await visit("list")
      if (navigate) await page.keyboard.press("j")
      await at("#tasks tr").filter({has: at(titles)}).nth(1).locator("td").nth(index + 1).click()
      await checkFocus(at("#preview-close"), column + (navigate ? " after J" : ""))
    }
  }

  let pending, moves = 0
  await page.routeWebSocket("**/live/websocket**", socket => {
    const server = socket.connectToServer()
    let ref
    socket.onMessage(message => {
      const [, n, , kind, payload] = JSON.parse(message)
      if (kind === "event" && payload.event === "move_task") moves++
      if (kind === "live_patch" && pending) ref = n
      server.send(message)
    })
    server.onMessage(message => {
      const [, n, , kind] = JSON.parse(message)
      if (ref && n === ref && kind === "phx_reply") {
        ref = null
        pending.resolve(() => socket.send(message))
      } else socket.send(message)
    })
  })

  const delayPreview = async second => {
    pending = Promise.withResolvers()
    await second.click()
    const timeout = setTimeout(() => pending.reject(Error("Preview reply missing")), 4000)
    const release = await pending.promise
    clearTimeout(timeout)
    return release
  }

  for (const layout of ["list", "board"]) {
    for (const choice of ["click", "Tab", "Shift+Tab", "return", "third", "search"]) {
      await visit(layout)
      const second = at(titles).nth(1)
      let expected = at("#preview-close")
      if (choice === "click") {
        pending = null
        await second.click()
      } else {
        const release = await delayPreview(second)
        if (choice === "search") {
          expected = at("#tasks-toolbar-search input")
          await expected.focus()
        } else {
          await page.keyboard.press(choice === "Shift+Tab" ? "Shift+Tab" : "Tab")
          expected = at("[data-task-actions] summary").nth(choice === "Shift+Tab" ? 0 : 1)
          if (choice === "return" || choice === "third") {
            await page.keyboard.press(choice === "return" ? "Shift+Tab" : "Tab")
            expected = choice === "return" ? second : at(titles).nth(2)
          }
        }
        assert.ok(await expected.evaluate(el => el === document.activeElement), layout + " before " + choice)
        // Resolve the same task after the stream reset, even if its position changes.
        if (choice !== "search") {
          const selector = await expected.evaluate(el =>
            el.matches("summary") ? "#" + el.parentElement.id + " summary" : "#" + el.id)
          expected = at(selector)
        }
        release()
      }
      await checkFocus(expected, layout + " " + choice)
    }

    for (const [choice, keys] of Object.entries({
      summary: [], progress: ["Tab"], complete: ["Tab", "Tab"], pointer: ["Tab"],
      reverse: ["Tab", "Tab", "Shift+Tab"], dismiss: ["Tab", "Escape"], newer: ["Tab"],
      detachedFocus: ["Tab", "Tab"]
    })) {
      await visit(layout)
      const second = at(titles).nth(1)
      const id = (await second.getAttribute("id")).slice("open-task-".length)
      const menu = at("#moves-" + id)
      const summary = menu.locator("summary")
      const release = await delayPreview(second)
      if (choice === "pointer") await summary.click()
      else {
        await page.keyboard.press("Tab")
        await page.keyboard.press("Enter")
      }
      for (const key of keys) await page.keyboard.press(key)
      const search = at("#tasks-toolbar-search input")
      if (choice === "newer") await search.focus()
      const complete = at("#complete-" + id)
      const expected = {
        summary, dismiss: summary, newer: search, complete, detachedFocus: complete
      }[choice] || at("#move-" + id + "-in_progress")
      const scenario = layout + " menu " + choice
      assert.ok(await expected.evaluate(el => el === document.activeElement), scenario)
      const open = choice !== "dismiss"
      assert.equal(await menu.evaluate(el => el.open), open)
      // Exercise recovery even when the browser drops focus before the patch.
      if (choice === "detachedFocus") await expected.blur()
      release()
      await checkFocus(expected, scenario)
      if (await menu.evaluate(el => el.open) !== open) failures.push(width + " " + scenario + " toggle")
      assert.equal(moves, 0)
    }
  }
  await page.close()
}

async function check(browser, width, role) {
  const page = await browser.newPage({viewport: {width, height: 844}, hasTouch: width === 390})
  page.setDefaultTimeout(4000)
  await page.context().addCookies([{name: "_crm_key", value: process.env[role], url: base}])
  const at = sel => page.locator(sel)
  const key = name => page.keyboard.press(name)
  const focus = sel => at(sel + ":focus").waitFor()
  const visit = async url => {
    await page.goto(base + url)
    await at(".phx-connected #task-workspace").waitFor()
  }
  const title = index => at(titles).nth(index)
  const failures = []
  await visit(path + "&page_size=2")
  await at("#tasks-next").press("Enter")
  await at("#tasks-previous").waitFor()
  if (!await at("#tasks-previous:focus").count()) failures.push("end pager")
  await key("b")
  await at("#task-board").waitFor()
  assert.deepEqual(Object.fromEntries(new URL(page.url()).searchParams),
    {page: "2", page_size: "2", status: "todo", sort: "title", dir: "asc", layout: "board"})
  await key("b")
  await at("#tasks").waitFor()
  await at("#tasks-previous").press("Enter")
  await at("#tasks-next").waitFor()
  if (!await at("#tasks-next:focus").count()) failures.push("start pager")
  await title(0).press("Enter")
  await focus("#preview-close")
  await title(0).press("Enter")
  await at(".phx-click-loading").waitFor({state: "detached"})
  if (!await at(titles + ":focus, #preview-close:focus").count()) failures.push("repeated Enter")
  await visit(path)
  await key("j")
  if (!await at(titles + ":focus").count()) failures.push("J")
  assert.deepEqual(failures, [])
  await focus(titles)
  const first = "#" + await title(0).getAttribute("id")
  const second = "#" + await title(1).getAttribute("id")
  const third = "#" + await title(2).getAttribute("id")
  await key("j")
  await focus(second)
  await key("k")
  await focus(first)
  await key("Enter")
  await focus("#preview-close")
  await key("Escape")
  await focus(first)
  await key("b")
  await at("#task-board").waitFor()
  assert.equal(new URL(page.url()).searchParams.get("status"), "todo")
  await key("k")
  await focus(third)
  if (role === "READER") {
    assert.equal(await at("#add-task, [data-task-actions]").count(), 0)
    await key("n")
    await key("x")
    await focus(third)
    assert.equal(await at("#task_title").count(), 0)
    await page.close()
    return
  }
  await at(first).press("Enter")
  await focus("#preview-close")
  const menu = at("[data-task-actions] summary").first()
  await menu.click()
  await key("Escape")
  assert.equal(await menu.evaluate(el => !el.parentElement.open && document.activeElement === el), true)
  await key("Escape")
  await focus(first)
  await key("g")
  await key("x")
  await focus(first)
  await page.evaluate(() => {
    for (const flags of [{repeat: true}, {isComposing: true}, {ctrlKey: true}, {shiftKey: true}, {altKey: true}]) {
      const event = new KeyboardEvent("keydown", {key: "x", bubbles: true, cancelable: true, ...flags})
      if (!document.activeElement.dispatchEvent(event)) throw Error("Guarded move intercepted")
    }
  })
  await at("#help-open").click()
  await at("#character-shortcuts").uncheck()
  await key("Escape")
  await at("#shortcut-help").waitFor({state: "hidden"})
  await at(first).press("j")
  await focus(first)
  await key("Control+k")
  await focus("#palette-term")
  await key("Escape")
  await at("#search-palette").waitFor({state: "hidden"})
  await at("#help-open").click()
  await at("#character-shortcuts").check()
  await key("Escape")
  await at("#shortcut-help").waitFor({state: "hidden"})
  await key("n")
  await focus("#task_title")
  await page.keyboard.type("xjknb")
  await at("#task-form-submit").focus()
  await key("n")
  await focus("#task_title")
  assert.equal(await at("#task_title").inputValue(), "xjknb")
  await at("#task-form-submit").press("Escape")
  await focus("#add-task")
  await at(second).press("x")
  await at(second).waitFor({state: "detached"})
  await focus(third)
  await key("x")
  await at(third).waitFor({state: "detached"})
  await focus(first)
  await key("x")
  await at(first).waitFor({state: "detached"})
  await focus("#tasks-toolbar-search input")
  await visit("/tasks?status=done")
  for (const link of [first, second, third]) {
    await at(link).press("x")
    await at(link).waitFor({state: "detached"})
  }
  // Hold a move reply while the member starts a search, then lose the next reply.
  const held = Promise.withResolvers()
  let delayed = false, dropped = false
  await page.routeWebSocket("**/live/websocket**", socket => {
    const server = socket.connectToServer()
    let ref
    socket.onMessage(message => {
      const [, n, , kind, body] = JSON.parse(message)
      if (kind === "event" && body.event === "move_task") ref = n
      server.send(message)
    })
    server.onMessage(message => {
      const [, n, , kind] = JSON.parse(message)
      if (ref && n === ref && kind === "phx_reply" && message.includes("Status changed")) {
        if (!delayed) {
          delayed = true
          held.resolve(() => socket.send(message))
          return
        }
        if (!dropped) {
          dropped = true
          socket.close({code: 4000, reason: "Dropped accepted reply"})
          server.close()
          return
        }
      }
      socket.send(message)
    })
  })
  await visit("/tasks")
  await at(first).press("x")
  await at("#tasks-toolbar-search input").focus()
  const release = await held.promise
  release()
  await at("#flash-info").filter({hasText: "Status changed"}).waitFor()
  await focus("#tasks-toolbar-search input")
  await Promise.all([page.waitForEvent("websocket"), at(first).press("x")])
  await at(".phx-connected [data-retry]").waitFor()
  assert.ok(dropped)
  await at(first).press("x")
  await focus("[data-retry]")
  await key("Enter")
  await at("#flash-info").filter({hasText: "Earlier status change confirmed"}).waitFor()
  await page.close()
}

chromium.launch().then(async browser => {
  try {
    const failures = []
    for (const width of [1280, 390]) await previewFocus(browser, width, failures)
    assert.deepEqual(failures, [])
    for (const width of [1280, 390]) {
      for (const role of ["MEMBER", "READER"]) await check(browser, width, role)
    }
  } finally { await browser.close() }
})
