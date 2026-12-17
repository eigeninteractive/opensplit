# Moving OpenSplit to opensplit.dev

Use [opensplit.dev](https://opensplit.dev/) for the product,
[the web app](https://opensplit.dev/app/) for direct access and
[the support page](https://opensplit.dev/support) for funding. The move uses
the existing `opensplit` Worker, database, group objects, auth secret, Firebase
project, signing keys and Android package. Changing those can break existing
sessions or invite tokens.

## Before merging

Merging to main deploys the backend and web app and submits a pending Android
version to Play production. Coordinate these changes in one release window.

1. Verify the new domain in Search Console with DNS. Also verify the **specific**
   old property `https://opensplit.eigeninteractive.com/` under the same owner.
   Keep its ownership proof valid after redirects begin, preferably via DNS.
   Leave the parent EigenInteractive site alone. Record top URLs, clicks and
   indexed pages for comparison.
2. In Google Auth Platform, add `opensplit.dev` to authorized domains. Keep
   the same web client ID. Add JavaScript origin `https://opensplit.dev` and
   [exact redirect URI](https://developers.google.com/identity/protocols/oauth2/web-server)
   `https://opensplit.dev/api/v1/auth/callback/google`. Check any HTTP referrer
   restrictions on the Firebase web API key for the new host. The Worker
   uses one production `APP_ORIGIN=https://opensplit.dev` for all requests.
   Anyone mid-sign-in during the move may need to start again there.
3. In the same Cloudflare account, confirm all three zones are active. Review
   existing DNS and redirect rules, especially the records already answering
   for `opensplit.in`. Preserve unrelated records and remove only confirmed
   conflicts. Give the release token access to all three zones. Under Workers
   & Pages → opensplit → Settings → Domains & Routes, ensure all five
   [custom domains](https://developers.cloudflare.com/workers/configuration/routing/custom-domains/)
   from [Wrangler](../server/wrangler.jsonc) are attached to this Worker and
   have valid TLS. Keep the existing subdomain attached. Do this just before
   release and avoid advertising the new hosts while the previous bundle
   still serves all hosts alike. A temporary maintenance rule on the four new
   hosts can prevent separate browser sessions during provisioning.
4. In [GitHub's production environment](https://github.com/eigeninteractive/opensplit/settings/environments)
   set `API_BASE_URL=https://opensplit.dev` and `LINK_HOST=opensplit.dev`.
   Match these in each maintainer's ignored `env/app.json`. The release checks
   both variables against the Worker origin before deploying.
5. Keep a signed-in browser profile, a guest profile, a test group invite
   and an older signed Android install for acceptance. Redirects take effect
   for everyone at deployment. There is no guest recovery window. Only
   previously linked accounts can sign back in and retrieve synced groups.
   Guest sessions and local edits do not transfer to the new domain.
6. Check that Cloudflare forwards `hello@opensplit.dev` to a monitored inbox.
   Confirm `support.opensplit.dev` is verified in Resend and the production
   key can send from that subdomain. Keep the previous sender authorized
   until the new release is working.

## Cutover

1. Merge through the [normal release workflow](runbook.md#every-release).
   Remove any temporary maintenance rule before the release health check.
   Confirm `https://opensplit.dev/` serves the new canonical HTML and
   `/api/health` and `/app/` respond. Check the Cloudflare hosts below.
2. Deploy [both Firebase Hosting sites](../legacy-domains/README.md) once
   the new origin works. From the repository root run the following.

   ```sh
   cd legacy-domains
   pnpm dlx firebase-tools@15.26.0 deploy --only hosting --project opensplit-app
   ```

3. Run the checks below again including Firebase. Existing cached Firebase
   redirects can still visit the previous hostname. Keep that route working
   indefinitely. Do not add a blanket Cloudflare forwarding rule over it.

| Request                                                                 | Expected result                                                                |
| ----------------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| `opensplit.in`, `www.opensplit.in`, `www.opensplit.dev`, Firebase sites | Public links go straight to the same path and query on `https://opensplit.dev` |
| `opensplit.eigeninteractive.com`                                        | Same redirect for all web visits, including existing sessions                  |
| Previous host at `/api/*`                                               | API access for installed Android clients, including authenticated writes       |
| Previous host at `/.well-known/assetlinks.json`                         | Direct JSON for verified Android links, just like the primary host             |
| Previous host at `/app/sw.js`                                           | Final update unregisters the old service worker and reloads controlled tabs    |

The redirect uses 301 for GET and HEAD. Cloudflare uses 308 for other methods
on redirecting paths. The Worker runs before assets so static files follow the
same host policy. Watch [Worker usage and 429 responses](https://developers.cloudflare.com/workers/static-assets/billing-and-limitations/)
because static requests now count toward the Worker request allowance.

## Acceptance checks

The release checks Cloudflare before submitting to Play. Run the same
read-only probes from the repository root after updating Firebase. They use
a synthetic invite and compare the live App Links files to this checkout.

```sh
pnpm --dir server exec node scripts/check-domains.ts --firebase
```

Expect a direct 301 to the primary host with the path and query intact,
including `/app/join/Test-123_4?from=%2Fapp&ref=1`. Both Android files must
return 200 and JSON directly. Never paste a real token into public preview tools.

- Check a valid single-use invitation and a reusable link privately. Verify
  the right group preview, guest and Google sign-in return paths, and joining.
  Revoked or expired tokens stay invalid. Check a missing public URL returns 404.
- Verify [both Android hosts](runbook.md#android-app-links) on a Play-signed
  install. Check an old build still syncs an edit, then upgrade in place and
  open both old and new invites. Older builds may open new links in a browser.
- Check that the old app redirects both browser profiles, including an
  installed offline shell once it checks for updates online. Verify that an
  old invite opens the same path and query on the new site.
- Sign in again on `opensplit.dev` with the same linked account and compare
  synced balances. Re-enable notifications and install the new PWA there.
  Check email sign-in, the wordmark in the email, the Google callback and
  offline reload on a phone.

## Update external listings

| Where                                 | What to change                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| ------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Google Search Console                 | After redirects work, use [Change of Address](https://support.google.com/webmasters/answer/9370220) from the old OpenSplit subdomain to `opensplit.dev`. Submit [the new sitemap](https://opensplit.dev/sitemap.xml), inspect the five public URLs and monitor indexing, redirect errors and 404s. Keep redirects [at least a year](https://developers.google.com/search/docs/crawling-indexing/site-move-with-url-changes) and preferably indefinitely for shared links.        |
| Bing Webmaster Tools                  | Verify the new domain, submit the sitemap and inspect the homepage.                                                                                                                                                                                                                                                                                                                                                                                                              |
| Google Auth Platform and Play Console | Update homepage, listing website, privacy policy, terms and account deletion links wherever shown. Use `/`, `/privacy`, `/terms` and `/delete-account`. Complete any requested branding review. Check store experiments and translated listings.                                                                                                                                                                                                                                 |
| GitHub                                | Change the [repository](https://github.com/eigeninteractive/opensplit) About website, social preview if it shows an old address, pinned links, organization and personal profile READMEs, and [Sponsors](https://github.com/sponsors/eigeninteractive) profile, tiers and welcome text. Keep the repository and account names.                                                                                                                                                   |
| Funding                               | Check [Buy Me a Coffee](https://buymeacoffee.com/seenuklabs), [Ko-fi](https://ko-fi.com/seenuklabs), [Liberapay](https://liberapay.com/seenuklabs/) and [Razorpay](https://rzp.io/rzp/opensplit) page descriptions, website fields, checkout return links and receipts. Use `/support` for OpenSplit contributions. Keep existing payment handles and the distinction between OpenSplit and wider EigenInteractive work. Verify [funding manifest provenance](funding-setup.md). |
| F-Droid and directories               | Update the upstream fdroiddata listing or pending submission, website and Donate fields. Check any app catalogs, launch posts, community bookmarks and grant applications.                                                                                                                                                                                                                                                                                                       |
| Personal and company channels         | Update seenuk.com, EigenInteractive project pages, GitHub profile links, LinkedIn, X, video descriptions, QR codes, pinned posts, documentation, email signatures and any uptime monitors.                                                                                                                                                                                                                                                                                       |
| Email                                 | Keep the old contact address working for previous listings and correspondence. Check delivery of a sign-in code from `no-reply@support.opensplit.dev` after deployment.                                                                                                                                                                                                                                                                                                          |

### Google Auth Platform branding

Once the new pages are public, set the homepage to `https://opensplit.dev/`,
privacy policy to `https://opensplit.dev/privacy` and terms of service to
`https://opensplit.dev/terms`. Keep `opensplit.dev` authorized.
Once sign-in works there, remove the old OpenSplit origin and callback
from the web client. Check all clients before removing any unused authorized
domains, including EigenInteractive, Firebase or Supabase entries.
Redirect-only aliases do not need OAuth.

Review **View issues**, confirm domain ownership with a project owner or
editor, and follow [Google's brand verification steps](https://developers.google.com/identity/verification/authentication-verification).
Publish the approved branding. Keep a monitored developer contact for Google.

If a problem appears after the first permanent redirects, keep both origins
reachable. Fix routing or OAuth in place. A redirect back to the previous host
can loop with cached 301s. Restoring only the old Worker can also strand new
sessions. Verify sign-in and sync on the primary site, API access from old
Android builds and invites from both hosts after recovery.
