import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

// Read-only probes. Never send an actual invite token to deployment logs.
const primary = "https://opensplit.dev";
const previous = "https://opensplit.eigeninteractive.com";
const invite = "/app/join/Test-123_4?from=%2Fapp&ref=1";
const assetLinks = "/.well-known/assetlinks.json";
const expected = JSON.parse(await readFile(new URL(`../../site${assetLinks}`, import.meta.url), "utf8"));

async function direct(url: string) {
  const response = await fetch(url, { redirect: "manual", signal: AbortSignal.timeout(8000) });
  assert.equal(response.status, 200, `${url} returned ${response.status}`);
  return response;
}

async function checkHealth(host: string) {
  const health = await direct(`${host}/api/health`);
  assert.equal(((await health.json()) as { service: string }).service, "opensplit");
}

async function checkAppLinks() {
  const file = await direct(primary + assetLinks);
  assert.match(file.headers.get("content-type") ?? "", /^application\/json\b/i);
  assert.deepEqual(await file.json(), expected, "Unexpected App Links at opensplit.dev");
}

async function checkRedirect(origin: string, path: string) {
  const url = origin + path;
  const response = await fetch(url, { method: "HEAD", redirect: "manual", signal: AbortSignal.timeout(8000) });
  assert.equal(response.status, 301, `${url} returned ${response.status}`);
  assert.equal(response.headers.get("location"), primary + path, `Wrong redirect for ${url}`);
}

// Routine releases depend only on the primary site. Check the separately
// managed zone rules and Hosting sites explicitly during the move.
await Promise.all([
  checkHealth(primary),
  checkAppLinks(),
  direct(primary).then(async (page) => assert.ok((await page.text()).includes(`rel="canonical" href="${primary}/"`), "Missing homepage canonical")),
  direct(primary + invite).then(async (page) => assert.ok((await page.text()).includes('name="robots" content="noindex"'), "Missing invite shell")),
]);
console.log("Verified opensplit.dev health, homepage, invite shell and Android App Links.");

const firebase = process.argv.includes("--firebase");
if (firebase || process.argv.includes("--redirects")) {
  const aliases = [previous, "https://opensplit.in", "https://www.opensplit.in", "https://www.opensplit.dev"];
  if (firebase) {
    for (const site of ["opensplit", "opensplit-app"]) aliases.push(`https://${site}.web.app`, `https://${site}.firebaseapp.com`);
  }
  await Promise.all([
    checkHealth(previous),
    direct(`${previous}/app/sw.js`).then(async (script) => {
      assert.match(script.headers.get("content-type") ?? "", /javascript/i);
      assert.ok((await script.text()).includes("registration.unregister()"), "Missing final service worker update");
    }),
    checkRedirect(previous, assetLinks),
    ...aliases.flatMap((host) => [checkRedirect(host, "/"), checkRedirect(host, invite)]),
  ]);
  console.log("Verified previous API, service worker update and redirects from", aliases.join(", "));
}
