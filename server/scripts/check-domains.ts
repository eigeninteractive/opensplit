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

async function checkClient(host: string) {
  const health = await direct(`${host}/api/health`);
  assert.equal(((await health.json()) as { service: string }).service, "opensplit");
  const file = await direct(host + assetLinks);
  assert.match(file.headers.get("content-type") ?? "", /^application\/json\b/i);
  assert.deepEqual(await file.json(), expected, `Unexpected App Links at ${host}`);
}

async function checkRedirect(origin: string, path: string) {
  const url = origin + path;
  const response = await fetch(url, { method: "HEAD", redirect: "manual", signal: AbortSignal.timeout(8000) });
  assert.equal(response.status, 301, `${url} returned ${response.status}`);
  assert.equal(response.headers.get("location"), primary + path, `Wrong redirect for ${url}`);
}

const aliases = [previous, "https://opensplit.in", "https://www.opensplit.in", "https://www.opensplit.dev"];
// Firebase Hosting is updated manually after the Cloudflare deployment.
if (process.argv.includes("--firebase")) {
  for (const site of ["opensplit", "opensplit-app"]) aliases.push(`https://${site}.web.app`, `https://${site}.firebaseapp.com`);
}

await Promise.all([
  checkClient(primary),
  checkClient(previous),
  direct(`${previous}/app/sw.js`).then(async (script) => {
    assert.match(script.headers.get("content-type") ?? "", /javascript/i);
    assert.ok((await script.text()).includes("registration.unregister()"), "Missing final service worker update");
  }),
  ...aliases.flatMap((host) => [checkRedirect(host, "/"), checkRedirect(host, invite)]),
  direct(primary).then(async (page) => assert.ok((await page.text()).includes(`rel="canonical" href="${primary}/"`), "Missing homepage canonical")),
  direct(primary + invite).then(async (page) => assert.ok((await page.text()).includes('name="robots" content="noindex"'), "Missing invite shell")),
]);
console.log("Verified production health, canonical URL, invite routing, previous service worker update and Android App Links.");
