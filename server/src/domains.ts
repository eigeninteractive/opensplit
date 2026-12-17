export const primaryOrigin = "https://opensplit.dev";
const primaryHost = new URL(primaryOrigin).hostname;
const previousHost = "opensplit.eigeninteractive.com";
const aliases = new Set(["opensplit.in", "www.opensplit.in", "www.opensplit.dev"]);

// A redirected update script would leave the old offline shell in control.
// Take over even from releases that already ran the 4.4.3 recovery. Reload
// controlled tabs through the normal redirect without touching browser data.
const retireWorker = `
self.addEventListener("install", event => event.waitUntil(self.skipWaiting()));
self.addEventListener("activate", event => event.waitUntil((async () => {
  const tabs = await self.clients.matchAll({ type: "window" });
  await self.registration.unregister();
  for (const tab of tabs) {
    // A navigation may wait for activation, so don't await it here.
    void tab.navigate(tab.url).catch(() => {});
  }
})()));
`;

/** Apply production routing before looking up any static asset. */
export function domainResponse(request: Request, url: URL): Response | null {
  const previous = url.hostname === previousHost;
  if (!previous && !aliases.has(url.hostname) && url.hostname !== primaryHost) return null;

  const path = url.pathname;
  if (previous && url.protocol === "https:") {
    // Installed Android releases still use this API and claim older invites.
    if (path.startsWith("/api/") || path === "/.well-known/assetlinks.json") return null;
    if (path === "/app/sw.js") {
      return new Response(retireWorker, {
        headers: { "Content-Type": "text/javascript; charset=utf-8", "Cache-Control": "no-store", "Cross-Origin-Embedder-Policy": "require-corp" },
      });
    }
  }
  if (url.origin === primaryOrigin) return null;

  // A leading double slash in the path must never replace the destination host.
  const status = request.method === "GET" || request.method === "HEAD" ? 301 : 308;
  return new Response(null, { status, headers: { Location: primaryOrigin + path + url.search } });
}
