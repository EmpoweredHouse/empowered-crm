// Pass a connected local Workflows page with create access and a synthetic record
// to this Playwright check. It follows the first workflow link without submitting.
module.exports = async function checkShortcutHelp(page) {
  const button = page.locator("#workflow-add")
  const row = page.locator("#workflows a[href]").first()
  const field = page.locator("#workflow-form input[type=text]")
  const dialog = page.locator("#shortcut-help")
  const dismiss = async () => {
    // Native dialogs restore focus before firing the hook's close listener.
    await dialog.evaluate(el => {
      el.closedForTest = new Promise(resolve => el.addEventListener("close", () => resolve(), {once: true}))
    })
    await page.keyboard.press("Escape")
    await dialog.evaluate(el => el.closedForTest)
  }
  const check = async (control, expected) => {
    if (!await control.evaluate(el => el === document.activeElement)) throw new Error("Unexpected focus")
    const hints = await page.locator("#keybar [data-action]").allTextContents()
    if (hints.length !== 2 || hints.some(text => text !== expected)) throw new Error("Incorrect focused hint")
  }

  // With no focused control, the suggestion is guidance, not an Enter action.
  const checkSuggestion = async () => {
    await page.waitForFunction(() => document.querySelector("#keybar [data-action]").textContent === "Focus “Create” first")
    const scope = await dialog.isVisible() ? dialog : page.locator("#keybar")
    await scope.locator("[data-action]").first().waitFor({state: "visible"})
    const keys = page.locator("#keybar kbd:has(+ [data-action]):visible")
    if (await keys.count()) throw new Error("Unfocused suggestion advertises Enter")
  }
  await button.focus()
  await button.blur()
  await checkSuggestion()
  await page.keyboard.press("Shift+?")
  await dialog.waitFor({state: "visible"})
  await checkSuggestion()
  await dismiss()
  await page.locator("#help-open:focus").waitFor()

  await button.focus()
  await page.keyboard.press("Tab")
  await check(row, "Open focused link")
  await page.locator("#keybar kbd:has(+ [data-action]):visible").first().waitFor()
  await page.keyboard.press("Shift+?")
  await dialog.waitFor({state: "visible"})
  await page.keyboard.press("Shift+Tab")
  await check(dialog.locator("#character-shortcuts"), "Open focused link")
  await page.keyboard.press("Tab")
  await check(dialog.locator("#help-close"), "Open focused link")
  await dismiss()
  await check(row, "Open focused link")
  await page.keyboard.press("Shift+Tab")
  await check(button, "Create")
  await page.keyboard.press("Shift+Tab")
  await check(field, "")
  await page.keyboard.press("Shift+?")
  if (await dialog.isVisible() || await field.inputValue() !== "?") throw new Error("Help intercepted typing")
  await page.keyboard.press("Backspace")
  await page.keyboard.press("Tab")
  await page.keyboard.press("Tab")
  await check(row, "Open focused link")
  const destination = await row.evaluate(el => el.href)
  await page.keyboard.press("Enter")
  await page.waitForURL(destination)
}
