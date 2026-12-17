import { exports as workerExports } from "cloudflare:workers";
import { describe, expect, it } from "vitest";

import { apiBasePath, authBasePath } from "../src/paths";
import type { IdentityOutcome } from "../src/schemas/identity";
import { randomIp } from "./session";

const primary = "https://opensplit.dev";
const previous = "https://opensplit.eigeninteractive.com";
const request = (url: string, init?: RequestInit) => workerExports.default.fetch(url, { redirect: "manual", ...init });

describe("production domains", () => {
  it.each([previous, "https://opensplit.in", "https://www.opensplit.in", "https://www.opensplit.dev", "http://opensplit.dev"])("redirects %s before serving even an exact static match", async (origin) => {
    for (const path of ["/", "/app/", "/privacy", "/app/join/aB_1-x?x=1&x=2&from=%2Fapp%2Ffoo", "//another.example/test"]) {
      const response = await request(origin + path);
      expect(response.status, path).toBe(301);
      expect(response.headers.get("Location")).toBe(primary + path);
    }
  });

  it("serves both verification files directly, and the landing page only at the primary host", async () => {
    for (const host of [primary, previous]) {
      const file = await request(`${host}/.well-known/assetlinks.json`);
      expect(file.status).toBe(200);
      expect(file.headers.get("Content-Type")).toContain("application/json");
    }
    expect(await (await request(primary)).text()).toContain("Site root");
    expect((await request("https://opensplit.in/api/health")).status).toBe(301);
    expect((await request("https://opensplit.in/api/health", { method: "POST" })).status).toBe(308);
  });

  it("keeps an existing browser session and accepts its Android token across the upgrade", async () => {
    const guest = await request(`${previous}${apiBasePath}/identity/guest`, { method: "POST", headers: { "CF-Connecting-IP": randomIp() } });
    expect(guest.status).toBe(200);
    const { token, account } = (await guest.json()) as IdentityOutcome;
    const cookie = guest.headers
      .getSetCookie()
      .map((entry) => entry.split(";")[0])
      .join("; ");
    expect(cookie).toContain("session_token=");
    for (const host of [primary, previous]) {
      const session = await request(`${host}${apiBasePath}/identity/session`, { headers: { Authorization: `Bearer ${token}` } });
      expect(await session.json()).toMatchObject({ account });
    }
    const headers = { Cookie: cookie };
    const home = await request(`${previous}/app/`, { headers });
    expect(await home.text()).toContain("Client shell");
    expect((await request(`${previous}/privacy`, { headers })).status).toBe(301);
    const sync = await request(`${previous}${apiBasePath}/sync`, { method: "POST", headers: { ...headers, "Content-Type": "application/json" }, body: JSON.stringify({ groups: [], limit: 200 }) });
    expect(sync.status).toBe(200);
    const signedOut = await request(`${previous}/app/`);
    expect(signedOut.headers.get("Cache-Control")).toContain("no-store");
    expect((await request(`${previous}/app/`, { headers: { "X-OpenSplit-Precache": "1" } })).status).toBe(200);
  });

  it("keeps Google state on the old host during recovery and rejects cross-origin callbacks", async () => {
    const start = (origin: string) =>
      request(`${previous}${apiBasePath}/identity/google/redirect`, {
        method: "POST",
        headers: { "Content-Type": "application/json", Origin: previous },
        body: JSON.stringify({ callbackUrl: `${origin}/app/welcome`, allowSignIn: false }),
      });
    expect((await start(primary)).status).toBe(400);
    const result = await start(previous);
    expect(result.status).toBe(200);
    const { url } = (await result.json()) as { url: string };
    expect(new URL(url).searchParams.get("redirect_uri")).toBe(`${previous}${authBasePath}/callback/google`);
  });
});
