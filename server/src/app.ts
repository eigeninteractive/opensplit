import { createRoute, OpenAPIHono, z } from "@hono/zod-openapi";
import { APIError } from "better-auth/api";
import type { ContentfulStatusCode } from "hono/utils/http-status";

import { accountRoutes } from "./api/account";
import { inviteRoutes } from "./api/invites";
import { ledgerRoutes } from "./api/ledger";
import { referenceRoutes } from "./api/reference";
import { unavailableApi } from "./api/routing";
import { type AppEnv, services } from "./context";
import { previousOrigin, retireWorker } from "./domains";
import { identityRoutes } from "./identity/routes";
import { joinToken, withLinkPreview } from "./link-preview";
import { openApiDocument } from "./openapi";
import { apiBasePath, authBasePath } from "./paths";
import { apiError, jsonResponse } from "./schemas/common";
import { AccountSchema } from "./schemas/identity";
import { EntrySnapshotSchema, GroupEventPayloadSchema, GroupLinkSchema, GroupSchema, LinkEventPayloadSchema, MemberEventPayloadSchema, PushDataSchema } from "./schemas/ledger";

const healthRoute = createRoute({
  method: "get",
  operationId: "health",
  path: "/health",
  tags: ["meta"],
  summary: "Whether the Worker is answering",
  responses: {
    200: jsonResponse(z.object({ ok: z.literal(true), service: z.literal("opensplit"), now: z.iso.datetime() }).openapi("Health"), "It is"),
  },
});

/** A validation failure is an ordinary refusal, in the same envelope. Child apps inherit this hook. */
const app = new OpenAPIHono<AppEnv>({
  defaultHook: (result, c) => {
    if (!result.success) return c.json(apiError("malformed", result.error.issues[0]?.message ?? "Invalid."), 400);
  },
});

// Emit this router's relative paths with the shared OpenAPI server URL. The
// parent router owns the mount and the operational endpoints, not the contract.
const api = new OpenAPIHono<AppEnv>();

/**
 * Components that some field holds as nullable, registered before any route
 * uses them. The generator builds a component from its first use, so one first
 * met through `.nullable()` would itself be emitted nullable, everywhere.
 */
for (const schema of [GroupSchema, GroupLinkSchema, AccountSchema, EntrySnapshotSchema, MemberEventPayloadSchema, GroupEventPayloadSchema, LinkEventPayloadSchema]) {
  api.openAPIRegistry.register(schema.meta()?.id as string, schema);
}

// Identity, ledger and link responses are private by default. Public
// reference routes set their own policy, including on conditional responses.
app.use("/api/*", async (c, next) => {
  await next();
  if (!c.res.headers.has("Cache-Control")) c.header("Cache-Control", "no-store");
});

// Only the current contract reaches account and ledger services.
app.use(`${apiBasePath}/*`, services);

// Better Auth's own handler, only for the redirect Google sends the browser back to.
app.on(["GET", "POST"], [`${authBasePath}/callback/*`, `${authBasePath}/error`], async (c) => {
  const result = await c.var.auth.handler(c.req.raw);
  const response = new Response(result.body, result);
  response.headers.delete("set-auth-token");
  response.headers.delete("access-control-expose-headers");
  return response;
});

const health = () => ({ ok: true as const, service: "opensplit" as const, now: new Date().toISOString() });
api.openapi(healthRoute, (c) => c.json(health(), 200));
// Deployment probes remain stable across app contract versions.
app.get("/api/health", (c) => c.json(health(), 200));
identityRoutes(api);
ledgerRoutes(api);
inviteRoutes(api);
accountRoutes(api);
referenceRoutes(api);

api.openAPIRegistry.registerComponent("securitySchemes", "bearer", { type: "http", scheme: "bearer", description: "The session token from `set-auth-token`, on Android." });
api.openAPIRegistry.registerComponent("securitySchemes", "cookie", { type: "apiKey", in: "cookie", name: "better-auth.session_token", description: "The HttpOnly session cookie, on the web." });
// Sent over FCM rather than HTTP, so no route references it.
api.openAPIRegistry.register("PushData", PushDataSchema);
app.route(apiBasePath, api);
app.get("/api/openapi.json", (c) => c.json(api.getOpenAPIDocument(openApiDocument)));

app.all("/api/*", (c) => unavailableApi(c));

// Both domains use this path. Only the old installation should unregister.
app.get("/app/sw.js", async (c) => {
  if (new URL(c.req.url).origin !== previousOrigin) return c.env.ASSETS.fetch(c.req.raw);
  return c.body(retireWorker, 200, {
    "Content-Type": "text/javascript; charset=utf-8",
    "Cache-Control": "no-store",
    "Cross-Origin-Embedder-Policy": "require-corp",
  });
});

// Cloudflare has already tried static assets. Let Flutter handle navigations
// and clients without Fetch Metadata, including invite preview crawlers.
app.get("/app/*", async (c) => {
  const mode = c.req.header("Sec-Fetch-Mode");
  if (mode && mode !== "navigate") return c.notFound();

  const token = c.req.method === "GET" ? joinToken(c.req.path) : null;
  // An invite can expire or be revoked without the static shell changing.
  // Its preview must not reuse the shell's conditional response or ETag.
  const shell = await c.env.ASSETS.fetch(new Request(new URL("/app/", c.req.url), { headers: token ? undefined : c.req.raw.headers }));
  if (!token) return shell;
  const document = new Response(shell.body, shell);
  document.headers.delete("ETag");
  document.headers.set("Cache-Control", "private, no-store");
  return withLinkPreview(c, token, document);
});

app.notFound(async (c) => {
  const notFound = await c.env.ASSETS.fetch(new Request(new URL("/404.html", c.req.url)));
  if (notFound.status === 200) return new Response(notFound.body, { status: 404, headers: notFound.headers });
  return c.text("Not found", 404);
});

app.onError((error, c) => {
  // Better Auth refusing something (a wrong or expired code, say) is a refusal, not a crash.
  if (error instanceof APIError && error.statusCode < 500) {
    return c.json(apiError("auth_failed", error.body?.message ?? error.message), error.statusCode as ContentfulStatusCode);
  }
  console.error("unhandled", error);
  // Transient: a crash says nothing about whether the same request would succeed, and a write
  // told "permanent" is set aside on the device until somebody retries it by hand.
  return c.json(apiError("internal", "Something went wrong.", "transient"), 500);
});

export { api, app };
