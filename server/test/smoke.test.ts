import { env, exports as workerExports } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import { apiBasePath } from "../src/paths";
import { apiUrl } from "./session";

/** Phase 0's exit criterion, as a test: the Worker answers, the bindings resolve, and the routing model behaves the way the configuration claims. */
describe("the Worker is wired up", () => {
  it("answers a health check", async () => {
    const response = await workerExports.default.fetch("https://opensplit.test/api/health");

    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({
      ok: true,
      service: "opensplit",
    });
  });

  it("publishes relative contract paths under the same base as the router", async () => {
    const response = await workerExports.default.fetch("https://opensplit.test/api/openapi.json");
    expect(response.status).toBe(200);
    const document = (await response.json()) as { servers: { url: string }[]; paths: Record<string, unknown> };
    expect(document.servers).toEqual([{ url: apiBasePath }]);
    expect(Object.keys(document.paths)).toContain("/groups/{groupId}");
    expect(Object.keys(document.paths).every((path) => !path.startsWith("/api/"))).toBe(true);
    const health = await workerExports.default.fetch(`https://opensplit.test${document.servers[0]?.url}/health`);
    expect(health.status).toBe(200);
    expect(await health.json()).toMatchObject({ ok: true, service: "opensplit" });
  });

  it("answers an unknown API path with the error envelope, not HTML", async () => {
    const response = await workerExports.default.fetch(apiUrl("/nope"));

    expect(response.status).toBe(404);
    expect(await response.json()).toMatchObject({
      error: { code: "not_found" },
    });
  });

  /**
   * Public and authenticated routes share the contract router. A wildcard
   * authentication check would claim an unknown operation and answer
   * 401 — telling an unauthenticated caller nothing useful and contradicting
   * the health check sitting beside it.
   */
  it("does not let the authenticated routes claim paths they do not own", async () => {
    for (const path of ["/nope", "/groups-ish", "/bootstrapped"]) {
      const response = await workerExports.default.fetch(apiUrl(path));
      expect(response.status, path).toBe(404);
    }

    const health = await workerExports.default.fetch("https://opensplit.test/api/health");
    expect(health.status).toBe(200);
  });

  /** These run against `test/fixtures/assets`, not the real bundle — see vitest.config.ts. */
  it.each(["/app/join/some-token", "/app/g/group/e/entry/edit?from=1", "/app/profile/john.doe", "/app/assets/manage", "/app/welcome"])("serves the client shell for navigation to %s", async (path) => {
    const response = await workerExports.default.fetch(`https://opensplit.test${path}`, { headers: { "Sec-Fetch-Mode": "navigate" } });

    // 200 rather than 404: go_router reads the path and decides, and it can
    // only do that if the document arrives.
    expect(response.status).toBe(200);
    expect(await response.text()).toContain("Client shell");
  });

  it("does not serve the client shell for POST requests", async () => {
    const response = await workerExports.default.fetch("https://opensplit.test/app/welcome", { method: "POST" });
    expect(response.status).toBe(404);
  });

  it("keeps the shell fallback when a client omits Fetch Metadata", async () => {
    const response = await workerExports.default.fetch("https://opensplit.test/app/profile/john.doe");
    expect(response.status).toBe(200);
    expect(await response.text()).toContain("Client shell");
  });

  it.each(["no-cors", "cors", "same-origin"])("returns 404 for unmatched %s requests regardless of path", async (mode) => {
    const headers = { "Sec-Fetch-Mode": mode };
    const response = await workerExports.default.fetch("https://opensplit.test/app/missing.js?v=1", { headers });
    expect(response.status).toBe(404);
    expect(await response.text()).not.toContain("Client shell");
    expect((await workerExports.default.fetch("https://opensplit.test/app/assets/manage", { method: "HEAD", headers })).status).toBe(404);
  });

  it.each(["/nonsense", "/application", "/app-old/join/token", "/privacy/missing"])("keeps %s outside the app fallback", async (path) => {
    const response = await workerExports.default.fetch(`https://opensplit.test${path}`);
    const body = await response.text();

    expect(response.status).toBe(404);
    expect(body).toContain("Not found");
    expect(body).not.toContain("Client shell");
    expect(body).not.toContain("Site root");
  });
});

describe("the Durable Object bindings resolve", () => {
  it("reaches a group object by name", async () => {
    const stub = env.GROUP.getByName("group-under-test");

    expect(await stub.ping()).toBe("group");
  });

  it("reaches the singleton rate writer", async () => {
    const stub = env.FX.getByName("global");

    expect(await stub.ping()).toBe("fx");
  });
});
