# Moving OpenSplit to opensplit.dev

Keep the existing Worker, D1, Durable Objects, auth secret, Firebase project
and Android signing keys. Registered web users sign in again. Guest sessions,
unsynced edits and notification permissions stay with the previous origin.

## Before merging

### Deployment token

Keep the existing production `CLOUDFLARE_ACCOUNT_ID` and
`CLOUDFLARE_API_TOKEN`. GitHub exposes secret names and dates only.
Local Wrangler uses a different login. A successful release demonstrates
the token worked for the existing Worker and D1 at that time.

Under **Workers & Pages → opensplit → Settings → Domains & Routes** keep
`opensplit.eigeninteractive.com` and add **Custom Domain → opensplit.dev**.
Check for conflicting web records first. Cloudflare manages the apex DNS
record and certificate. Preserve all mail and verification records. Wait
for valid HTTPS and a direct 200 from `https://opensplit.dev/api/health`.
The old bundle will be visible on the new host until deployment. Avoid
advertising it or using it for sign-in yet.

With both connections in place, [Cloudflare permits code updates](https://developers.cloudflare.com/workers/authorization/workers/)
without changing zone access. Keep the existing Worker and D1 permissions.
If CI must change a connection, edit the original token under **My Profile →
API Tokens** or **Manage Account → Account API Tokens**. Grant **Zone →
Workers Routes → Write** on the affected zone. Limit any route management
to `opensplit.dev` and `eigeninteractive.com`. CI does not manage DNS,
redirect rules or `opensplit.in`. Update the GitHub secret only if replacing
the token. A Wrangler dry run does not verify the GitHub token.

### Redirect rules

Create [proxied DNS records](https://developers.cloudflare.com/dns/manage-dns-records/how-to/create-dns-records/)
for the redirect-only names if missing. Use **A**, **192.0.2.0**, **Proxied**
(orange cloud), TTL Auto. In the `opensplit.dev` zone add `www`. In the
`opensplit.in` zone add `@` and `www`. Leave the two Worker hosts alone.
Check both zones have active TLS certificates for the names they serve.

In each zone go to **Rules → Overview → Create rule → Redirect Rule**.
Choose [Single Redirect](https://developers.cloudflare.com/rules/url-forwarding/single-redirects/create-dashboard/),
**Custom filter expression → Edit expression**. Save each rule as a draft.
Check for earlier conflicting rules. Use **Dynamic**, **301** and
**Preserve query string** enabled for all three. The target expression is

```text
concat("https://opensplit.dev", http.request.uri.path)
```

**opensplit.dev** · Canonical host and HTTPS

```text
(http.host eq "www.opensplit.dev") or (http.host eq "opensplit.dev" and not ssl)
```

**opensplit.in** · Backup domain

```text
http.host in {"opensplit.in" "www.opensplit.in"}
```

**eigeninteractive.com** · Previous OpenSplit site only

```text
(http.host eq "opensplit.eigeninteractive.com" and not starts_with(http.request.uri.path, "/api/") and http.request.uri.path ne "/app/sw.js")
```

The exceptions keep old Android builds syncing and let cached web apps
receive a final service worker that unregisters itself. All other paths,
including old Android verification URLs, redirect. New Android builds claim
only `opensplit.dev`. Test old invites in a browser as native opening after
a redirect depends on the browser.

### Configuration

- Immediately before merging, set [GitHub production variables](https://github.com/eigeninteractive/opensplit/settings/environments)
  `API_BASE_URL=https://opensplit.dev` and `LINK_HOST=opensplit.dev`.
  Match local `env/app.json`. Wrangler sets `APP_ORIGIN=https://opensplit.dev`
  on deployment. Leave the live value alone until then.
- In the existing Google web client, authorize `https://opensplit.dev` and
  `https://opensplit.dev/api/v1/auth/callback/google`. Keep old entries
  until sign-in works. In [Google Cloud Credentials](https://console.cloud.google.com/apis/credentials?project=opensplit-app)
  open **API Keys → Browser key (auto created by Firebase)** matching
  `WEB_FCM_API_KEY`. If **Application restrictions → Websites** lists allowed
  sites, add `https://opensplit.dev/*`. Keep API restrictions in place.
  This key supports web push, independently of Google sign-in.
- Confirm inbound forwarding for `hello@opensplit.dev` and Resend sending
  access for `no-reply@support.opensplit.dev`. Verify both the old subdomain
  and new domain in Search Console under the same owner.

## Merge and cut over

1. Merge through the [normal release](runbook.md#every-release). Watch the
   Release workflow. It deploys the Worker and checks the primary site before
   Play submission. The other hosts are checked manually.
2. Once **Verify opensplit.dev before Play submission** passes, immediately
   deploy the three drafts, previous host first. Do not wait for Play review.
   Static files can still be served on the old host until its rule is active.
   If deployment fails, leave redirects off until the primary site works.
3. From the repository root check Cloudflare, then publish the existing
   [Firebase redirect sites](../legacy-domains/README.md) and verify all hosts.

   ```sh
   pnpm --dir server exec node scripts/check-domains.ts --redirects
   (cd legacy-domains && firebase deploy --only hosting --project opensplit-app)
   pnpm --dir server exec node scripts/check-domains.ts --firebase
   ```

4. Check a real invite privately, Google and email sign-in, synced groups,
   web notifications and an old Android build syncing an edit. Verify
   [Android App Links](runbook.md#android-app-links) after updating. Reinstall
   the PWA at the new address. Keep redirects indefinitely. Never redirect
   back to the old host after permanent redirects have been cached.

## External listings

- **Search** — use [Change of Address](https://support.google.com/webmasters/answer/9370220)
  for the old OpenSplit subdomain only. Submit the [sitemap](https://opensplit.dev/sitemap.xml)
  in Search Console and Bing Webmaster Tools. Monitor indexing and 404s.
- **Google Auth Platform** — set authorized domain `opensplit.dev`, homepage
  `https://opensplit.dev/`, privacy `https://opensplit.dev/privacy` and terms
  `https://opensplit.dev/terms`. Review **View issues** and resubmit branding
  if required. Remove obsolete origins only after checking all clients.
- **Play, F-Droid and directories** — update listing, privacy, support,
  account deletion (`/delete-account`) and donation links.
- **GitHub and funding** — update repository About, profile links, Sponsors,
  Buy Me a Coffee, Ko-fi, Liberapay and Razorpay. Use `https://opensplit.dev/support`.
  Verify [funding provenance](funding-setup.md).
- **Other links** — check seenuk.com, EigenInteractive, social bios, videos,
  QR codes, signatures and uptime monitors. Keep the old email forwarding.
