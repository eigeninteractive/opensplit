import { exports as workerExports } from "cloudflare:workers";
import { describe, expect, it } from "vitest";

import { apiBasePath } from "../src/paths";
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

  it("redirects even a signed-in browser and accepts Android tokens across the upgrade", async () => {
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
    for (const path of ["/app/", "/app/join/abc_123?from=%2Fapp", "/app/main.dart.js", "/icons/Icon-192.png"]) {
      const response = await request(previous + path, { headers: { Cookie: cookie } });
      expect(response.status).toBe(301);
      expect(response.headers.get("Location")).toBe(primary + path);
    }
    const sync = await request(`${previous}${apiBasePath}/sync`, {
      method: "POST",
      headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
      body: JSON.stringify({ groups: [], limit: 200 }),
    });
    expect(sync.status).toBe(200);
  });

  it("retires the previous service worker without redirecting its update request", async () => {
    const response = await request(`${previous}/app/sw.js?version=old`);
    expect(response.status).toBe(200);
    expect(response.headers.get("Content-Type")).toContain("javascript");
    expect(response.headers.get("Cache-Control")).toContain("no-store");
    expect(await response.text()).toContain("registration.unregister()");
  });

  it("rejects the previous web origin as an OAuth return address", async () => {
    const response = await request(`${previous}${apiBasePath}/identity/google/redirect`, {
      method: "POST",
      headers: { "Content-Type": "application/json", Origin: previous },
      body: JSON.stringify({ callbackUrl: `${previous}/app/welcome`, allowSignIn: false }),
    });
    expect(response.status).toBe(400);
  });
});
