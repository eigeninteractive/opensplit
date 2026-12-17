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
  it.each(["/app/join/some-token", "/app/g/group/e/entry/edit?from=1", "/app/g/group.1/e/entry.2", "/app/welcome"])("serves the client shell for %s", async (path) => {
    const response = await workerExports.default.fetch(`https://opensplit.test${path}`);

    // 200 rather than 404: go_router reads the path and decides, and it can
    // only do that if the document arrives.
    expect(response.status).toBe(200);
    expect(await response.text()).toContain("Client shell");
  });

  it("does not serve the client shell for POST requests", async () => {
    const response = await workerExports.default.fetch("https://opensplit.test/app/welcome", { method: "POST" });
    expect(response.status).toBe(404);
  });

  it.each(["missing.js?v=1", "main.dart.wasm", "version.json", "assets/NOTICES", "canvaskit/missing", "icons/missing.png"])("returns 404 for missing /app/%s", async (file) => {
    const url = `https://opensplit.test/app/${file}`;
    const response = await workerExports.default.fetch(url);
    expect(response.status).toBe(404);
    expect(await response.text()).not.toContain("Client shell");
    expect((await workerExports.default.fetch(url, { method: "HEAD" })).status).toBe(404);
  });

  it("answers a missing site page with the 404 page, and a 404", async () => {
    const response = await workerExports.default.fetch("https://opensplit.test/nonsense");
    const body = await response.text();

    expect(response.status).toBe(404);
    // The status and the document have to disagree with each other in exactly
    // this way: a real 404 for a crawler, a readable page for a person.
    expect(body).toContain("Not found");
    expect(body).not.toContain("Client shell");
  });

  it("does not answer a missing site page with the landing page", async () => {
    // What `not_found_handling: "single-page-application"` would do, and it
    // would do it to /app/join/xyz as well.
    const response = await workerExports.default.fetch("https://opensplit.test/nonsense");

    expect(await response.text()).not.toContain("Site root");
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
