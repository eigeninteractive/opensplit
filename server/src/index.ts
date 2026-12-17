import { app } from "./app";
import { domainRedirect, previousOrigin } from "./domains";
import { housekeeping, refreshRates } from "./scheduled";

export { Fx } from "./do/fx/index";
export { Group } from "./do/group";

/**
 * The Worker entrypoint, kept apart from `app.ts` because the Durable Object
 * classes import `cloudflare:workers`, which `scripts/write-openapi.ts` cannot
 * load under Node.
 */
export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    const redirect = domainRedirect(request, url);
    if (redirect) return redirect;

    if (url.pathname.startsWith("/api/")) {
      // OAuth state and session cookies stay on the initiating host. Never
      // derive a trusted origin from an arbitrary Host or Forwarded header.
      const bindings = url.origin === previousOrigin ? { ...env, APP_ORIGIN: previousOrigin } : env;
      return app.fetch(request, bindings, ctx);
    }

    const asset = await env.ASSETS.fetch(request);
    if (asset.status !== 404) return asset;
    return app.fetch(request, env, ctx);
  },

  // `waitUntil`, or the runtime cancels the work when the handler returns.
  async scheduled(controller, env, ctx): Promise<void> {
    switch (controller.cron) {
      case "0 4 * * *":
        ctx.waitUntil(refreshRates(env));
        break;
      case "0 5 * * *":
        ctx.waitUntil(housekeeping(env));
        break;
    }
  },
} satisfies ExportedHandler<Env>;
