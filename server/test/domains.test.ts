import { exports as workerExports } from "cloudflare:workers";
import { describe, expect, it } from "vitest";

import { apiBasePath } from "../src/paths";
import type { IdentityOutcome } from "../src/schemas/identity";
import { randomIp } from "./session";

const primary = "https://opensplit.dev";
const previous = "https://opensplit.eigeninteractive.com";
const request = (url: string, init?: RequestInit) => workerExports.default.fetch(url, { redirect: "manual", ...init });

describe("production domains", () => {
  it("serves the normal service worker on opensplit.dev", async () => {
    const script = await request(`${primary}/app/sw.js`);
    expect(script.status).toBe(200);
    expect(await script.text()).toContain("primary service worker");
  });

  it("accepts Android tokens across the upgrade", async () => {
    const guest = await request(`${previous}${apiBasePath}/identity/guest`, { method: "POST", headers: { "CF-Connecting-IP": randomIp() } });
    expect(guest.status).toBe(200);
    const { token, account } = (await guest.json()) as IdentityOutcome;
    for (const host of [primary, previous]) {
      const session = await request(`${host}${apiBasePath}/identity/session`, { headers: { Authorization: `Bearer ${token}` } });
      expect(await session.json()).toMatchObject({ account });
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
