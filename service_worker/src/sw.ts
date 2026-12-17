/**
 * The app's one service worker, at /app/sw.js with scope /app/: it serves the
 * client offline and receives web push. Firebase's token registration names
 * this same script (lib/data/push/push_service.dart), so push never installs
 * a second worker that would replace this one.
 *
 * Built by build.ts, which fills in the precache manifest and the Firebase
 * configuration.
 */
import { type FirebaseOptions, initializeApp } from "firebase/app";
import { getMessaging, onBackgroundMessage } from "firebase/messaging/sw";
import { clientsClaim } from "workbox-core";
import { addPlugins, cleanupOutdatedCaches, createHandlerBoundToURL, matchPrecache, type PrecacheEntry, precacheAndRoute } from "workbox-precaching";
import { NavigationRoute, registerRoute } from "workbox-routing";

import { SKIP_WAITING } from "./messages.ts";
import { groupOf, openGroup, showActivity } from "./push.ts";

declare const self: ServiceWorkerGlobalScope & { __WB_MANIFEST: (string | PrecacheEntry)[] };

/** The web app's public Firebase identifiers, or null when push is not configured. */
declare const __FIREBASE_CONFIG__: FirebaseOptions | null;

// Only the old origin needs to check whether a navigation now redirects.
// Register before the precache route so even /app/ reaches the server.
// Keep the installed shell and scripts on the same version, including offline.
if (self.location.origin === "https://opensplit.eigeninteractive.com") {
  addPlugins([
    {
      async requestWillFetch({ request }) {
        const headers = new Headers(request.headers);
        headers.set("X-OpenSplit-Precache", "1");
        return new Request(request, { headers });
      },
    },
  ]);
  registerRoute(
    new NavigationRoute(async ({ request }) => {
      const response = await fetch(request).catch(() => null);
      if (response?.type === "opaqueredirect") return response;
      return (await matchPrecache("/app/")) ?? response ?? Response.error();
    }),
  );
}

// The whole release, installed all-or-nothing: a partial shell is not an
// offline-capable one.
precacheAndRoute(self.__WB_MANIFEST);
cleanupOutdatedCaches();

// Every navigation in scope is a client route, so each answers with the shell
// and go_router takes it from there. Deep links open offline too.
registerRoute(new NavigationRoute(createHandlerBoundToURL("/app/")));

// Routine updates wait for Restart (lib/data/web/release_updates_web.dart).
self.addEventListener("message", (event) => {
  if (event.data?.type === SKIP_WAITING) void self.skipWaiting();
});

/**
 * Older shells can fail before Flutter offers Restart. Cross this boundary
 * once, even for browsers that skip 4.4.3. An empty cache records activation
 * independently of the files Workbox replaces on every release.
 */
const RECOVERED = "opensplit-web-recovery-4.4.3";

self.addEventListener("install", (event) => {
  if (self.registration.active) {
    event.waitUntil(caches.has(RECOVERED).then((done) => (done ? undefined : self.skipWaiting())));
  }
});

self.addEventListener("activate", (event) => {
  event.waitUntil(recoverWindows());
  event.waitUntil(removeLegacyCaches());
});
clientsClaim();

async function recoverWindows() {
  // Snapshot controlled windows before clientsClaim picks up a fresh install.
  const tabs = await self.clients.matchAll({ type: "window" });
  if (await caches.has(RECOVERED)) return;
  await caches.open(RECOVERED);

  // These navigations can only finish once activation completes. Awaiting
  // them inside waitUntil would block the very fetches they need.
  for (const tab of tabs) {
    void tab.navigate(tab.url).catch(() => {
      // A closed or navigating tab will get the new shell on its next load.
    });
  }
}

// Remove the hand-written worker's caches on upgrades from before Workbox.
async function removeLegacyCaches() {
  const keys = (await caches.keys()).filter((key) => key.startsWith("opensplit-shell-"));
  await Promise.all(keys.map((key) => caches.delete(key)));
}

if (__FIREBASE_CONFIG__) {
  // Only pushes that arrive with no visible tab reach here; Firebase forwards
  // the rest to the page, which syncs and redraws.
  onBackgroundMessage(getMessaging(initializeApp(__FIREBASE_CONFIG__)), (payload) => showActivity(self, payload.data));
}

self.addEventListener("notificationclick", (event) => {
  const groupId = groupOf(event.notification);
  if (!groupId) return;
  event.notification.close();
  event.waitUntil(openGroup(self, groupId));
});
