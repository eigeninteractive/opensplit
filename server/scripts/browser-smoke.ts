/// <reference lib="dom" />

import assert from "node:assert/strict";
import { createServer } from "node:http";
import { test } from "node:test";
import { chromium, type Page, webkit } from "playwright";

import { retireWorker } from "../src/domains.ts";

const origin = `http://127.0.0.1:${process.env.PORT ?? 8787}`;

// Flutter paints into a canvas. Enable its accessibility tree to exercise
// the actual controls without tying the test to a device's pixel coordinates.
async function open(page: Page, path: string) {
  const response = await page.goto(`${origin}/app/${path}`);
  const policy = (await response?.headerValue("content-security-policy")) ?? "";
  for (const directive of ["frame-ancestors 'none'", "base-uri 'self'", "object-src 'none'", "form-action 'self'"]) assert.ok(policy.includes(directive), directive);
  assert.match((await response?.headerValue("content-security-policy-report-only")) ?? "", /default-src 'self'/);
  await enableAccessibility(page);
}

async function enableAccessibility(page: Page) {
  await page.locator("#splash").waitFor({ state: "detached" });
  assert.equal(await page.evaluate(() => window.crossOriginIsolated), true);
  await page.locator("flt-semantics-placeholder").evaluate((element) => (element as HTMLElement).click());
}

for (const engine of [webkit, chromium]) {
  test(`${engine.name()} recovers old tabs once and leaves the next update waiting`, { timeout: 60000 }, async (t) => {
    // Change the worker at the same URL as a deployment would. The old page
    // has no Flutter or update listener, so only the new worker can reload it.
    const response = await fetch(`${origin}/app/sw.js`);
    assert.ok(response.ok);
    const release = await response.text();
    let worker = "self.addEventListener('activate', e => e.waitUntil(self.clients.claim()))";
    const server = createServer((request, res) => {
      if (request.url === "/app/sw.js") {
        res.writeHead(200, { "Content-Type": "text/javascript", "Cache-Control": "no-store" });
        res.end(worker);
      } else {
        res.writeHead(200, { "Content-Type": "text/html" });
        res.end(worker === release ? "<title>Recovered</title>" : "<title>Original</title>");
      }
    });
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    t.after(() => server.close());
    const address = server.address();
    assert.ok(address && typeof address !== "string");
    const base = `http://127.0.0.1:${address.port}`;
    const context = await engine.launchPersistentContext("");
    t.after(() => context.close());
    const site = await context.newPage();
    await site.goto(base);
    await site.evaluate(async () => {
      localStorage.setItem("saved", "kept");
      await navigator.serviceWorker.register("/app/sw.js");
    });
    const tabs = [await context.newPage(), await context.newPage()];
    for (const [i, tab] of tabs.entries()) {
      await tab.goto(`${base}/app/?tab=${i}`);
      await tab.waitForFunction(() => navigator.serviceWorker.controller !== null);
    }
    const update = () =>
      site.evaluate(async () => {
        const registration = await navigator.serviceWorker.getRegistration("/app/");
        if (!registration) throw new Error("Missing app registration");
        await registration.update();
      });
    worker = release;
    await update();
    for (const [i, tab] of tabs.entries()) {
      await tab.waitForFunction(() => document.title === "Recovered");
      assert.equal(tab.url(), `${base}/app/?tab=${i}`);
      assert.equal(await tab.evaluate(() => localStorage.getItem("saved")), "kept");
    }
    assert.equal(await site.title(), "Original");

    worker = `${release}\n// routine update`;
    await update();
    await site.waitForFunction(async () => !!(await navigator.serviceWorker.getRegistration("/app/"))?.waiting);
    for (const tab of tabs) assert.equal(await tab.title(), "Recovered");
  });

  test(`${engine.name()} follows the old site's redirect even with a precached app`, { timeout: 60000 }, async (t) => {
    const release = await (await fetch(`${origin}/app/sw.js`)).text();
    let moved = false;
    const server = createServer((request, res) => {
      if (request.url === "/app/sw.js") {
        res.writeHead(200, { "Content-Type": "text/javascript", "Cache-Control": "no-store" });
        res.end(moved ? retireWorker : release);
      } else if (moved) {
        // Simulate the zone's Single Redirect after the cutover.
        res.writeHead(301, { Location: origin + request.url });
        res.end();
      } else {
        res.writeHead(200, { "Content-Type": "text/html" });
        res.end("<title>Previous session</title>");
      }
    });
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    t.after(() => server.close());
    const address = server.address();
    assert.ok(address && typeof address !== "string");
    const oldSite = `http://127.0.0.1:${address.port}`;
    const context = await engine.launchPersistentContext("");
    t.after(() => context.close());
    const page = await context.newPage();
    await page.goto(oldSite);
    await page.evaluate(async () => {
      const registration = await navigator.serviceWorker.register("/app/sw.js");
      const worker = registration.installing ?? registration.waiting ?? registration.active;
      if (!worker) throw new Error("Missing service worker");
      if (worker.state === "activated") return;
      await new Promise<void>((resolve, reject) => {
        worker.addEventListener("statechange", () => {
          if (worker.state === "activated") resolve();
          if (worker.state === "redundant") reject(new Error("Precache failed"));
        });
      });
    });
    const invite = "/app/join/abc_123?from=%2Fapp";
    await page.goto(oldSite + invite);
    await page.waitForFunction(() => navigator.serviceWorker.controller?.state === "activated");
    assert.equal(await page.title(), "Previous session");
    // Drive the update from outside the worker scope so the test survives
    // the controlled tab navigating to the new origin during activation.
    const site = await context.newPage();
    await site.goto(oldSite);
    moved = true;
    await site.evaluate(async () => {
      const registration = await navigator.serviceWorker.getRegistration("/app/");
      if (!registration) throw new Error("Missing old registration");
      await registration.update();
    });
    await page.waitForURL(origin + invite, { waitUntil: "commit" });
    await site.waitForFunction(async () => !(await navigator.serviceWorker.getRegistration("/app/")));
    await site.goto(`${oldSite}/app/`, { waitUntil: "commit" });
    assert.equal(site.url(), `${origin}/app/`);
  });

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
    const guestResponse = page.waitForResponse((response) => new URL(response.url()).pathname.endsWith("/identity/guest"));
    await page.getByRole("button", { name: "Continue as guest" }).click();
    const guest = await guestResponse;
    assert.equal(guest.status(), 200);
    assert.equal((await guest.json()).token, null);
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

test("the bundled license notices are served as plain text", async () => {
  const response = await fetch(`${origin}/app/assets/NOTICES`);
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("content-type"), "text/plain; charset=utf-8");
  assert.equal(response.headers.get("x-content-type-options"), "nosniff");
});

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
