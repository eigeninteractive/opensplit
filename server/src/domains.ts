import { getSessionCookie } from "better-auth/cookies";

export const primaryOrigin = "https://opensplit.dev";
export const previousOrigin = "https://opensplit.eigeninteractive.com";
const primaryHost = new URL(primaryOrigin).hostname;
const previousHost = new URL(previousOrigin).hostname;
const aliases = new Set(["opensplit.in", "www.opensplit.in", "www.opensplit.dev"]);

/**
 * Existing Android builds send authenticated writes to the previous API.
 * Browsers with a session also need the original origin to sync pending
 * writes and give a guest a recovery method. Cookie presence only selects
 * the shell. Better Auth still authenticates every protected operation.
 */
function needsPreviousOrigin(request: Request, url: URL): boolean {
  const path = url.pathname;
  if (path.startsWith("/api/") || path === "/.well-known/assetlinks.json") return true;

  // An installed worker must update in place, including its offline shell.
  if (path === "/app/sw.js") return true;
  const app = path === "/app" || path.startsWith("/app/");
  const icon = path.startsWith("/icons/") || path === "/favicon.png" || path === "/favicon.svg";
  if (!app && !icon) return false;
  return request.headers.has("X-OpenSplit-Precache") || Boolean(getSessionCookie(request));
}

/** Decide before asset lookup, including for the landing page and policy pages. */
export function domainRedirect(request: Request, url: URL): Response | null {
  const previous = url.hostname === previousHost;
  if (!previous && !aliases.has(url.hostname) && url.hostname !== primaryHost) return null;

  const keep = previous && needsPreviousOrigin(request, url);
  const destination = keep ? previousOrigin : primaryOrigin;
  if (url.origin === destination) return null;

  // A leading double slash in the path must never replace the destination host.
  const headers = new Headers({ Location: destination + url.pathname + url.search });
  if (previous && url.pathname.startsWith("/app")) {
    headers.set("Cache-Control", "private, no-store");
    headers.set("Vary", "Cookie");
  }
  const status = request.method === "GET" || request.method === "HEAD" ? 301 : 308;
  return new Response(null, { status, headers });
}
