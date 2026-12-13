/// <reference lib="dom" />

import assert from "node:assert/strict";
import { test } from "node:test";
import { chromium, type Page, webkit } from "playwright";

const origin = `http://127.0.0.1:${process.env.PORT ?? 8787}`;

// Flutter paints into a canvas. Enable its accessibility tree to exercise
// the actual controls without tying the test to a device's pixel coordinates.
async function open(page: Page, path: string) {
  await page.goto(`${origin}/app/${path}`);
  await enableAccessibility(page);
}

async function enableAccessibility(page: Page) {
  await page.locator("#splash").waitFor({ state: "detached" });
  assert.equal(await page.evaluate(() => window.crossOriginIsolated), true);
  await page.locator("flt-semantics-placeholder").evaluate((element) => (element as HTMLElement).click());
}

for (const engine of [webkit, chromium]) {
  test(`${engine.name()} opens and reopens a saved group through the installed worker`, { timeout: 90000 }, async (t) => {
    // A fresh persistent profile allows WebKit to grant file storage.
    const context = await engine.launchPersistentContext("", { viewport: { width: 390, height: 844 } });
    t.after(() => context.close());
    if (engine === webkit) {
      // Cover the dedicated worker path required on older iPhones.
      await context.addInitScript(() => Reflect.deleteProperty(window, "SharedWorker"));
    }
    const page = await context.newPage();
    const errors: string[] = [];
    page.on("pageerror", (error) => errors.push(error.message));
    await open(page, "");
    await page.getByRole("button", { name: "Continue as guest" }).click();
    await page.getByRole("button", { name: "New group" }).click();
    // Flutter gives the DOM input focus before it attaches the editor.
    // Both fields start with autocorrect off until Flutter configures them.
    const editing = page.locator('input:focus[autocorrect="on"]');
    const group = page.getByRole("textbox", { name: /Group name/ });
    const name = page.getByRole("textbox", { name: "Your name" });
    await name.waitFor();
    await group.and(editing).waitFor();
    await page.keyboard.type("Sunday breakfast");
    await name.focus();
    await name.and(editing).waitFor();
    await page.keyboard.type("Asha");
    await page.getByRole("button", { name: "Create group" }).click();
    await page.getByRole("button", { name: "Create group" }).waitFor({ state: "detached" });
    await page.waitForFunction(() => navigator.serviceWorker.controller !== null);

    // With the API offline both the shell and the data must come from disk.
    await context.setOffline(true);
    await open(page, "account");
    await page.getByText("Asha", { exact: false }).first().waitFor();
    await open(page, "");
    await page.getByRole("button", { name: /Sunday breakfast/ }).waitFor();
    assert.deepEqual(errors, []);
  });
}

test("WebKit can retry a failed launch and a blocked storage worker", { timeout: 90000 }, async (t) => {
  const context = await webkit.launchPersistentContext("", { serviceWorkers: "block", viewport: { width: 390, height: 844 } });
  t.after(() => context.close());
  const page = await context.newPage();
  await page.route("**/flutter_bootstrap.js", (route) => route.abort(), { times: 1 });
  await page.goto(`${origin}/app/`);
  await page.getByRole("button", { name: "Retry" }).click();
  await enableAccessibility(page);
  await page.route("**/drift_worker.js", (route) => route.abort());
  await page.getByRole("button", { name: "Continue as guest" }).click();
  await page.getByRole("button", { name: "Retry" }).waitFor();
  assert.match(await page.locator("body").ariaSnapshot(), /regular browser window/);
  assert.equal(await page.getByRole("button", { name: "New group" }).count(), 0);
  await page.getByRole("button", { name: "Details" }).click();
  await page.getByRole("button", { name: "Close" }).waitFor();
  await page.getByText("Storage details").waitFor();
  await page.getByRole("button", { name: "Close" }).click();
  await page.unroute("**/drift_worker.js");
  await page.getByRole("button", { name: "Retry" }).click();
  await page.getByRole("button", { name: "New group" }).waitFor();
});
