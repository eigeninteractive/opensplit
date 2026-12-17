# The old addresses

`opensplit.web.app` and `opensplit-app.web.app`, and the `.firebaseapp.com`
twin of each, are Firebase Hosting sites in the `opensplit-app` project, where
earlier builds were served. They stay, as permanent (301) redirects to
`https://opensplit.dev`, keeping the path and the query
string: an old link to `/app/join/…` lands on the same page at the new
address.

Every request is redirected, so `public/` is empty on purpose. Firebase
requires the directory; redirects are applied before any file would be
looked up. The root has its own rule because the catch-all regex does not
match an empty path.

Deploy by hand after the [Cloudflare cutover](../docs/domain-migration.md).
CI does not deploy these sites.

```sh
cd legacy-domains
pnpm dlx firebase-tools@15.26.0 deploy --only hosting --project opensplit-app
```

`--project` and not only `.firebaserc`: a `firebase use` run anywhere in this
repository is remembered per machine and outranks `.firebaserc`, so a stale
alias would otherwise decide where this goes.

Use the Hosting emulator for a basic check before deployment.

```sh
pnpm dlx firebase-tools@15.26.0 emulators:exec --only hosting --project opensplit-app \
  'curl -sI "http://127.0.0.1:5000/app/join/abc?x=1"'
```

Android App Links: builds that claimed `opensplit.web.app` can no longer
verify it, because Android does not follow redirects for
`/.well-known/assetlinks.json`. Their links open in the browser instead and
arrive at `opensplit.dev` by the redirect. Current builds claim the new
domain and the previous EigenInteractive subdomain.

Check encoded query values on the live sites too. The 15.26.0 emulator
double-encodes `%2F` in a query value that deployed Hosting preserves.
