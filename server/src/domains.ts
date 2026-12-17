export const primaryOrigin = "https://opensplit.dev";
export const previousOrigin = "https://opensplit.eigeninteractive.com";

// A redirected update script would leave the old offline shell in control.
// Take over even from releases that already ran the 4.4.3 recovery. Reload
// controlled tabs through the normal redirect without touching browser data.
export const retireWorker = `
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
