# Running OpenSplit: locally and in production

This file is the operational side of the project: how a branch is tested on
your own machine, how the production backend is stood up once, and what every
release after that does.

Commands that change something in a Cloudflare, Google, Resend, GitHub or Play
account are in the production sections. After CI passes, pushes to `main`
deploy the web/backend and changed store listing content; an app version change
also submits to Play production.
A manual **Release** run deploys only when **deploy** is checked.

---

## Local and production are separate by construction

|                         | Local: `pnpm dev`, the test suites, CI          | Production                                                              |
| ----------------------- | ----------------------------------------------- | ----------------------------------------------------------------------- |
| Worker configuration    | the `env.test` block of `server/wrangler.jsonc` | the top level of `server/wrangler.jsonc`                                |
| D1, KV, Durable Objects | files under `server/.wrangler/state`            | your Cloudflare account                                                 |
| Secrets                 | `server/.dev.vars` (gitignored)                 | stored against the Worker; the first deploy, then `wrangler secret put` |
| Google sign-in          | off: no client in `.dev.vars`                   | the Google OAuth web client                                             |
| Sign-in codes           | off by default, mocked in tests                 | emailed by Resend                                                       |
| Push                    | skipped: no FCM credentials                     | sent through FCM                                                        |
| Rate limits             | raised out of the way                           | the real ones                                                           |
| Web client's API        | the page's origin, `http://localhost:8787`      | the page's origin, the domain                                           |
| Android client's API    | `env/local.json`, passed last                   | `env/app.json` (from GitHub variables in CI)                            |

What keeps them apart:

- **`wrangler dev` is local.** It reaches the account only for a binding
  marked `remote: true` (none is) or a command run with `--remote`. Every
  package script that runs the Worker or migrates locally uses `--env test`.
- **The `test` environment keeps the placeholder ids, on purpose.** Even a
  mistaken `wrangler … --env test --remote` names a database that does not
  exist and fails, instead of reaching production.
- **The web client has no backend setting.** It talks to whatever origin
  served it, so a bundle opened at `localhost:8787` cannot reach production.
- **An Android build talks to whatever it was built with.** Given only
  `env/app.json`, a local build is a production client. For local testing,
  always pass `env/local.json` after it.
- **Debug and release Android builds share one app id.** Installing a local
  debug build over the Play build means uninstalling first, which deletes that
  install's local data, and the other way round.

What does touch production, and nothing else does: `wrangler deploy`,
`wrangler secret put`, `wrangler d1 create`, `wrangler kv namespace create`,
anything run with `--remote` (including `pnpm db:migrate:remote`), and
`wrangler tail`, which only reads.

---

## Testing a branch locally

### Once per machine

Install Flutter at the version pinned in [CI](../.github/workflows/ci.yml) and
[pnpm](https://pnpm.io/installation). From the repository root:

```sh
flutter pub get
dart run build_runner build          # Drift, Freezed and Riverpod
cd server
pnpm install                         # also fetches the Node that package.json pins
cp .dev.vars.example .dev.vars       # local secrets; the example's values work as they are
pnpm db:migrate:local
cd ..
cp env/app.example.json env/app.json
cp env/local.example.json env/local.json
```

`env/app.json` holds public build configuration. Use the example for local work,
or `dart run tool/verify_config.dart` to check actual service identifiers.

### Starting from a clean local state

Do this after pulling a branch that changes a migration, or whenever local data
gets in the way:

```sh
cd server
rm -rf .wrangler/state
pnpm db:migrate:local
```

The Durable Objects need no command: each one migrates itself the first time it
is opened.

### The web app

```sh
dart run tool/build_web.dart --config=env/ci.example.json
cd server && pnpm dev                # the Worker, on localhost:8787
```

This uses the same inert build configuration as CI. Use
`dart run tool/build_web.dart --site-only` to preview changes to the public
website at `http://localhost:8787/` or to run the Worker API without building
the Flutter client. The full build is needed for `/app` and the adapter tests.

Open **`http://localhost:8787/app`**, with `localhost` rather than
`127.0.0.1`, because the session cookie and `APP_ORIGIN` in `.dev.vars` are for
`localhost`. This path has no hot reload. After changing Dart code, stop
`pnpm dev`, rebuild, and start it again. The builder replaces `build/web`;
restarting Wrangler refreshes its asset manifest instead of retaining 404s for
the replaced files. If the browser offers an update, use **Restart** to switch
its service worker to the rebuilt release.

- **Signing in.** Continue as a guest. To test real email delivery, set a
  Resend key with sending access to `support.opensplit.dev` in
  `server/.dev.vars` and restart Wrangler. Google sign-in has no credentials
  locally by default.
- **Two people.** Use a second browser profile or a private window, since each
  has its own session and its own local database. An invite link made in one
  opens in the other, because the web mints links under its own origin.
- **Notifications** are not sent locally.

### Android: the emulator, then a phone

Install Android SDK Platform 37 through Android Studio's SDK Manager or run
`sdkmanager 'platforms;android-37.0'`. The Gradle wrapper supplies Gradle 9.3.1.

```sh
cd server && pnpm dev                # in one terminal

flutter run \
  --dart-define-from-file=env/app.json \
  --dart-define-from-file=env/local.json   # last, so its API_BASE_URL wins
```

`env/local.json` points at `http://10.0.2.2:8787`, which is this machine as
the emulator sees it. For a physical phone on the same Wi-Fi, change that to
this machine's LAN address (`ipconfig getifaddr en0` on a Mac), and start the
Worker with `pnpm dev --ip 0.0.0.0` so it accepts connections from the network.
Debug builds allow plain HTTP; release builds never do.

- **Signing in.** Guest and email code work. Google sign-in does not, for the
  same reason as on the web.
- **Invite links.** A link shared from a local Android build is minted under
  the production host (`LINK_HOST`), where the token means nothing. To test
  joining, open the link's `/app/join/<token>` path on the local web app, or
  join from the web and look at the result on the phone.
- **Switching to the Play build** means uninstalling the debug build first (see
  above).

### The automated suites

```sh
cd server && pnpm lint && pnpm typecheck && pnpm test   # Biome over the repo, then the Worker in workerd
cd .. && flutter test                                   # the client
```

The client's integration tests run against a real Worker and skip themselves
without one. Build the full web bundle and start `pnpm dev` before running them:

```sh
flutter test --tags integration --dart-define=REQUIRE_BACKEND=true
```

If the Worker uses a different port, also pass
`--dart-define=API_BASE_URL=http://127.0.0.1:<port>`.

Run the Chrome checks for money logic and browser storage:

```sh
flutter test --platform chrome test/domain \
  test/presentation/sync_refresh_test.dart test/presentation/sync_status_test.dart
cp web/sqlite3.wasm web/drift_worker.js test/browser/
flutter test --platform chrome --wasm --cross-origin-isolation test/browser
```

The first command exercises JavaScript number limits and the sync UI. The
second suite exercises local SQLite in OPFS and browser synchronization.

### Test the installed web app

Build the release bundle with `dart run tool/build_web.dart` and serve it
with the local test Worker on port 8787. Run these commands in a second
terminal from the project root.

```sh
pnpm --dir server exec playwright install --only-shell chromium webkit
node --test server/scripts/browser-smoke.ts
```

These checks use disposable local guest accounts in fresh persistent profiles.
They create a group and profile, then reopen both offline through the installed
service worker. WebKit also exercises the dedicated worker path and retries
after blocked bootstrap and database scripts.

Before a browser storage release, also try an upgrade from the previous
bundle at the same test origin. Keep the original browser profile. On the
first upgrade from a worker older than 4.4.3, existing app tabs should reload
automatically once the browser downloads the release. Check two tabs and
leave the public site open to verify it stays untouched. Later upgrades
should wait for Restart. Verify saved groups, Account and an offline edit after
reload. On an iPhone, check Safari and Chrome with email and Google sign-in,
an invite link, and a private window. When storage is denied, Retry should
remain available. Record the iOS version and the storage Details if needed.
Keep the production origin and its data separate from the test environment.
Never clear site data to troubleshoot a device with unsynced edits.

### Test the exchange-rate schedule

From `server/`, run `pnpm dev --test-scheduled`, then trigger the exchange-rate
cron and read the rates from another terminal:

```sh
curl 'http://localhost:8787/cdn-cgi/handler/scheduled?cron=0+4+*+*+*'
curl 'http://localhost:8787/api/v1/fx?since=2026-01-01'
```

The local job fetches live data from Frankfurter. Add `EXCHANGERATE_API_KEY` to
`server/.dev.vars` to exercise the second provider.

---

## Production setup, once

### 0. Accounts and a login

- A Cloudflare account. The **Workers Free** plan is enough for the Worker,
  D1, KV and the SQLite-backed Durable Objects both classes declare. The one
  unknown is the rate-limit binding (`ratelimits` in `wrangler.jsonc`): its
  documentation does not say which plans include it, so the first deploy is
  where you find out.
- Active Cloudflare zones for `opensplit.dev`, `opensplit.in` and
  `eigeninteractive.com` in the same account. See [domains and redirects](#domains-and-redirects).

```sh
cd server
pnpm install
pnpm exec wrangler login
pnpm exec wrangler whoami            # confirm the right account before continuing
```

### 1. Create the D1 database and the KV namespace

These create real, empty resources in the account:

```sh
pnpm exec wrangler d1 create opensplit                # prints a database_id
pnpm exec wrangler kv namespace create opensplit-cache  # prints an id
```

The names are account-wide, unlike the `DB` and `CACHE` bindings the Worker
sees, so both carry the project's name. Put both ids into the **top level** of
`server/wrangler.jsonc`, replacing the placeholders, and commit them. They are not secrets: an id is useless without a
token for the account. Leave the `env.test` block's placeholders alone; they
are what keeps local runs from reaching these resources.

```sh
API_BASE_URL=https://opensplit.dev LINK_HOST=opensplit.dev pnpm check:deploy-config
```

The release workflow runs the same check and refuses to deploy while either id
is still a placeholder. Wrangler can accept a binding to a nonexistent
database and fail on the first real request.

KV holds only derived, rebuildable things: a blob of exchange rates per month,
and the FCM access token. Losing it costs one cron run.

### 2. Google OAuth

Set up **Google Auth Platform → Branding** before creating the clients. The
Worker handles identity, so leave Firebase Authentication turned off.

In the **Google Cloud Console** for the project behind `FCM_PROJECT_ID`, under
_APIs & Services → Credentials_:

**The Web client**, an OAuth client of type _Web application_. Its id and
secret are the `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` secrets below, and
its id is also `GOOGLE_WEB_CLIENT_ID` in `env/app.json`, so it is in every
build: replace the secret, never the client. Google shows a secret only when it
is made, so a lost one is replaced by _Add secret_ on the client, put in with
`wrangler secret put`, and then the old one disabled. Use the production
Worker's `APP_ORIGIN` for the JavaScript origin and callback.

```
https://opensplit.dev/api/v1/auth/callback/google
https://opensplit.dev                                           (JavaScript origin)
```

The path uses `authBasePath`, derived from `apiBasePath` in `server/src/paths.ts`, and
must match character for character, with no trailing slash. A wrong redirect
URI fails at Google's consent screen with `redirect_uri_mismatch`, before the
request reaches the Worker, so there is no trace of it in our logs.

**The Android client** must exist, bound to the package name
`com.eigeninteractive.opensplit` and to each signing certificate in
`site/.well-known/assetlinks.json`. Its id is never configured: Android mints
an ID token with the _web_ client as its audience, which is the audience this
server verifies. The Android client exists only so Google will issue that token
to this app.

### 3. Resend

Verify `support.opensplit.dev` in Resend. The production `RESEND_API_KEY`
must have sending permission for that subdomain. The sign-in code sender
is `OpenSplit <no-reply@support.opensplit.dev>` in `server/src/email/sender.ts`.
If you rotate the key, update the Worker secret as well.

Incoming support requests go to `hello@opensplit.dev` through Cloudflare
Email Routing. Test forwarding from a separate mailbox and check delivery
of a sign-in code independently.

### 4. Firebase Cloud Messaging

Register a Firebase Android app with package name
`com.eigeninteractive.opensplit` and a Firebase web app. Leave Analytics off.
For the client build configuration in `env/app.json`:

- From the Android app, download `google-services.json` and run
  `dart run tool/verify_config.dart /path/to/google-services.json`. This imports
  the project ID, project number and Android key and app ID. The build reads
  those values from the configuration, so keep the downloaded file out of Git.
- From the web app's SDK configuration, copy `apiKey` and `appId` to
  `WEB_FCM_API_KEY` and `WEB_FCM_APP_ID`.
- From **Project settings → Cloud Messaging → Web Push certificates**, copy
  the public key to `FCM_VAPID_KEY`.

The group's Durable Object calls the FCM v1 HTTP API directly, so what is
needed is a service account with the **Firebase Cloud Messaging API** enabled:
_Firebase console → Project settings → Service accounts → Generate new private
key._ The whole JSON file becomes `FCM_SERVICE_ACCOUNT`, and the `project_id`
inside it becomes `FCM_PROJECT_ID`. A key cannot be downloaded again, so a lost
one is replaced the same way: generate another, put it in, and delete the old
one in _Google Cloud → IAM → Service accounts → Keys_.

### 5. Exchange rates

The daily job runs Frankfurter (no key, the ECB's set) and then
exchangerate-api.com, which covers what the ECB does not: in practice AED,
VND, LKR, NPR, KWD and BHD. Its key is free; sign up at exchangerate-api.com
and keep the key for step 6. It is required like every other secret, so those
six currencies can never quietly go without rates.

### 6. Secrets

`secrets.required` in `server/wrangler.jsonc` names all seven, and every deploy
checks them: it refuses to go out while any is unset, so a forgotten one is a
failed release rather than a quietly broken feature. The values come from the
steps above:

| Secret                                   | Value                                 | If the value is wrong                                                              |
| ---------------------------------------- | ------------------------------------- | ---------------------------------------------------------------------------------- |
| `BETTER_AUTH_SECRET`                     | `openssl rand -base64 32`             | Better Auth refuses to construct. Every request 500s.                              |
| `GOOGLE_CLIENT_ID` / `_SECRET`           | step 2, the web client's pair         | Google sign-in fails. Email codes and guests still work.                           |
| `RESEND_API_KEY`                         | step 3                                | Resend rejects the send, so the code never arrives.                                |
| `FCM_PROJECT_ID` / `FCM_SERVICE_ACCOUNT` | step 4; the account is the whole JSON | Pushes fail and are logged. Deliberate: a notification must never stop an expense. |
| `EXCHANGERATE_API_KEY`                   | step 5                                | The second rate provider fails; those six currencies get no rate that day.         |

The Worker does not exist until its first deploy, and `wrangler secret put`
needs one to exist, so the first deploy carries all seven in a file (step 7).
After that, change one at a time with `wrangler secret put`; see _Rotating a
secret_.

### 7. The first deploy

Check each custom hostname in `server/wrangler.jsonc` for conflicting DNS
records before attaching it. Preserve mail, verification and unrelated records.

The first deploy is by hand. It creates the Worker, its two cron triggers
and custom domains. Creating or changing those domains needs Workers Routes
Write on the affected zones. The secrets go in with it (step 6), from a file
outside the repository that only you can read and that is deleted straight
after.

```sh
dart run tool/build_web.dart                       # with the production env/app.json
cd server
pnpm exec wrangler d1 migrations apply opensplit --remote
umask 077 && secrets="$(mktemp)"
"${EDITOR:-vi}" "$secrets"                         # NAME=value, one line for each secret in step 6
pnpm exec wrangler deploy --env="" --secrets-file "$secrets"
rm "$secrets"
```

`FCM_SERVICE_ACCOUNT` is a whole JSON file, so put it on one line in single
quotes, which keep the private key's `\n` escapes as they are:
`FCM_SERVICE_ACCOUNT='<the output of jq -c . service-account.json>'`.

Then _Verify_ (below).

### 8. GitHub

In _Settings → Environments → `production`_:

**Secrets**

| Secret                                                                             | Where from                                                                                                                                                                                                                           |
| ---------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `CLOUDFLARE_API_TOKEN`                                                             | _My Profile → API Tokens → Create Token_, from the **Edit Cloudflare Workers** template, plus _Account → D1 → Edit_ (the release applies migrations), scoped to the Worker account. See [domain permissions](#domains-and-redirects) |
| `CLOUDFLARE_ACCOUNT_ID`                                                            | _Workers & Pages → Overview_, in the right-hand column                                                                                                                                                                               |
| `ANDROID_UPLOAD_KEYSTORE_BASE64`, `_STORE_PASSWORD`, `_KEY_ALIAS`, `_KEY_PASSWORD` | the upload keystore, base64-encoded, and its passwords and alias                                                                                                                                                                     |

**Variables.** They become `env/app.json` at build time and are all public:

```
API_BASE_URL            https://opensplit.dev
LINK_HOST               opensplit.dev
GOOGLE_WEB_CLIENT_ID    …apps.googleusercontent.com
FCM_PROJECT_ID          FCM_SENDER_ID          FCM_VAPID_KEY
ANDROID_FCM_API_KEY     ANDROID_FCM_APP_ID
WEB_FCM_API_KEY         WEB_FCM_APP_ID
```

plus `PLAY_DEPLOY_SERVICE_ACCOUNT`, `GCP_WORKLOAD_IDENTITY_PROVIDER`, and
`FIREBASE_PROJECT_ID`, which the Play step authenticates against. Production's
track and full rollout status are fixed in the Fastlane production lane;
`PLAY_TRACK` and `PLAY_RELEASE_STATUS` only configure manual testing lanes.
Production update priority comes from the Cider version compared with the
last submitted app release tag: major **5**, minor **2**, patch **0**. CI passes
`PLAY_APP_VERSION` and `PLAY_PREVIOUS_VERSION` to Fastlane, which computes the
priority. Automatic and manual production runs use the same rule; there is
no manual priority input. `PLAY_UPDATE_PRIORITY` only configures testing lanes.
`dart run tool/verify_config.dart` checks the shape of every value.

From here on, a push to `main` deploys the web/backend. A changed app version
also submits an Android release to Play production.

---

## Every release

A push to `main` runs `.github/workflows/release.yml`:

1. CI, the same jobs as on a pull request: app changes require a Cider version
   increase and finalized release notes. On main, the comparison is against
   the previous push; on PRs, it is against the PR base.
2. The resource-id check, before anything slow.
3. The build number and complete web bundle, uploaded as an artifact.
4. When the app version has no `v<version>` release tag, a signed Android bundle
   and release notes from `CHANGELOG.md` (see _Versions_). Android and web share
   the build number on these releases. Changed Play listing text and artwork
   are packaged independently, even without an app version bump.
5. `wrangler d1 migrations apply opensplit --remote`: whatever is pending.
6. `wrangler deploy`: the script and the bundle, together, as one version.
7. Any pending Play upload. An app release goes to production with status
   `completed` and its release notes. Changed listing
   content accompanies the bundle, or uses a listing-only upload if there is
   no app release. Unchanged listing text and artwork are not resubmitted.
   Google review and managed publishing still apply.
8. A `v<version>` tag after an app release submission. This records that Play
   accepted the upload; it does not mean review is complete. Web-only deployments
   do not create app version tags.
9. Fastlane downloads the Play-signed universal APK for the submitted Android
   build number. The workflow verifies its signature and version, then publishes
   the APK, SHA-256 checksum, full Cider notes, and a `version.json` asset with
   the version name and Android version code. GitHub may have the APK while
   Play review is still in progress.

The tag marks the Play submission. If a newer web-only merge supersedes
the version-bump build, or an upload fails, that app version stays pending for
the next successful run. Otherwise an ordinary merge could lose the requested
Android release. Once tagged, subsequent merges skip Android until the next bump.

The APK download runs immediately and retries up to three times, one minute
apart. If APK publishing still fails, re-run
**Publish Android APK on GitHub** from the original Release run. GitHub retains
the original version and build number on a job retry and does not resubmit to
Play. For builds outside GitHub's 30-day retry window, download the signed
universal APK for that build from Play Console. Attach it with its SHA-256
checksum and a `version.json` containing the APK's `versionName` and
`versionCode` so F-Droid can discover the release.

### F-Droid

The F-Droid build uses the same Android package ID as Play and GitHub. It uses
email codes for sign-in, supports the same cloud sync and offline ledger, and
omits push notifications, native Google sign-in, and Play updates and reviews.
F-Droid builds and signs its APK. Switching between F-Droid and Play or GitHub
requires uninstalling one before installing the other. Sync or export any
device-only data before uninstalling.

For a local build, start with a fresh source copy using the same pinned Flutter
SDK as `release.yml`, Android SDK Platform 37 and the NDK pinned by Flutter.
Use the release tag's version name and the Android version code published in
the matching GitHub release's `version.json`.

```sh
source_copy="$(mktemp -d)"
git archive "v$version" | tar -x -C "$source_copy"
(
  cd "$source_copy"
  bash fdroid/prepare.sh
  flutter pub get
  bash fdroid/build.sh "$version_code"
)
```

The build outputs an unsigned `build/app/outputs/flutter-apk/app-release.apk`.
Preparation removes store-specific Flutter plugins before Pub resolves
dependencies. The standard Android build uses the binary provided by the
`sqlite3` Dart package in the shared lockfile. F-Droid compiles SQLite from
the SHA3-256-pinned upstream archive in `fdroid/prepare.sh`. When the Dart
package changes, compare the Android binaries' `SQLITE_SOURCE_ID` with the
pinned source and update the archive URL and digest if needed. F-Droid can
reuse the listing text in `fastlane/metadata/android/`.

**F-Droid distribution checklist**

Use this checklist before merging a change to Google or Play integrations, the
F-Droid build files, or shared build tooling such as Flutter and Android Gradle.

- Use the local build steps above with the PR's commit in place of the release
  tag and a test version code such as `1`.
- Review the resolved Flutter and Android runtime dependencies, including
  transitive dependencies. Keep store-only plugins and SDKs out of the
  F-Droid build and verify that retained dependencies match the shared lockfile.
- Check that the affected feature still works without Google services or that its
  entry point is hidden in the F-Droid app.

To render the [build recipe](../fdroid/fdroiddata.yml.in), use `uvx` to
run F-Droid's formatter with the same YAML serializer version as fdroiddata CI.
In Bash, from the OpenSplit checkout, set `tag` to the GitHub release tag and
run:

```sh
(
  set -euo pipefail
  version_json="$(gh release download "$tag" --pattern version.json --output -)"
  version="$(jq -er '
    .versionName | select(test("^[0-9]+[.][0-9]+[.][0-9]+$"))
  ' <<< "$version_json")"
  version_code="$(jq -er '
    .versionCode | select(type == "number" and . > 0 and . <= 2100000000 and . == floor)
  ' <<< "$version_json")"
  test "$tag" = "v$version"
  git fetch origin tag "$tag"
  commit="$(git rev-parse "$tag^{commit}")"
  app_id=com.eigeninteractive.opensplit
  recipe_dir="$(mktemp -d)"
  trap 'rm -rf "$recipe_dir"' EXIT
  mkdir "$recipe_dir/metadata"
  sed -e "s/@VERSION_NAME@/$version/g" -e "s/@VERSION_CODE@/$version_code/g" \
    -e "s/@COMMIT@/$commit/g" fdroid/fdroiddata.yml.in > "$recipe_dir/metadata/$app_id.yml"
  (
    cd "$recipe_dir"
    uvx --from git+https://gitlab.com/fdroid/fdroidserver.git \
      --with ruamel.yaml==0.18.10 fdroid rewritemeta -W error "$app_id"
  )
  mkdir -p build/fdroid
  mv "$recipe_dir/metadata/$app_id.yml" "build/fdroid/$app_id.yml"
)
```

Copy `build/fdroid/com.eigeninteractive.opensplit.yml` to
`metadata/com.eigeninteractive.opensplit.yml` in
[fdroiddata](https://gitlab.com/fdroid/fdroiddata). After inclusion, F-Droid's
scheduled updater reads `version.json` from the latest GitHub release. It
resolves the corresponding `v<version>` tag, reuses the build recipe with the
new version code, and builds and signs the APK on its own schedule. GitHub
release publication must succeed for F-Droid to discover the version.
Only regenerate the recipe when its metadata or build instructions need to
change, and submit those changes to `fdroiddata`. Only list paths in `rm`
that exist in the release source and need to be excluded from the Android
build scan.

When F-Droid provides its signing certificate, add its SHA-256 fingerprint to
`site/.well-known/assetlinks.json` so shared links can open the F-Droid app.
Once the listing is live, verify the README download link and install the
published APK to check email sign-in, group sync, and shared links. Check that
the next tagged release is discovered and installs as an F-Droid update.

### Store listing changes

Play and F-Droid share the English listing in
`fastlane/metadata/android/en-US/`:

- `fastlane/metadata/android/en-US/title.txt`: at most 30 characters.
- `short_description.txt` in that directory: at most 80 characters.
- `full_description.txt`: at most 4,000 characters.
- `images/phoneScreenshots/`: five captioned screenshots generated from the
  original app captures by `tool/store_graphics.py`.
- `images/featureGraphic.jpg` and `images/icon.png`: the shared banner and
  store icon. The generator resizes `assets/icon/icon.png` for the listing.

Edit the copy files directly. For artwork, edit the generator and run
`dart run tool/store_artifacts.dart`; commit the generated images and manifest.
The website uses the original uncaptioned captures in `site/store/`.
F-Droid imports the listing from the latest release source it knows about.
GitHub Releases takes its release notes from `CHANGELOG.md`.
Store copy and artwork alone need no app version bump. An app icon change also
changes the installed app and therefore does require the normal app release.

On merge, the workflow compares these listing files with the last successful
automatic Release run on main. A failed or superseded upload stays pending
across later merges. Artifact-only manual runs do not advance the baseline.
An app-only release skips listing text, images and screenshots; it still uploads
the AAB and Cider notes. A listing-only upload skips binaries and release notes,
does not change a track's rollout or update priority, and creates no app tag.
If neither changed, the workflow does not authenticate to Play.

`dart run tool/play_metadata.dart --output=build/play-metadata` validates and
packages everything locally. Add `--listing-only` to omit Cider notes. The output
must be new or empty. CI runs the packager's tests and checks committed artwork
provenance before deployment. Fastlane's `android listing` lane handles the
listing-only path; `android production` uses `PLAY_UPDATE_LISTING=true|false`
from the workflow to include or skip listing content alongside the bundle.

The repository is the source of truth for these English listing fields; Play
Console edits to them can be overwritten by a later listing change in code.
The listing is shared across tracks. Manage store presence permission is
required for `opensplit-play-ci@opensplit-app.iam.gserviceaccount.com` under
Play Console → Users and permissions → App permissions → OpenSplit.
Account details, policy declarations, country availability and other Console
settings are not managed by this Fastlane pipeline.

### App release priority and compatibility

The previous version is the nearest release tag on main's first-parent history,
not the previous merge or the newest changelog section. A pending major followed
by a backend-only merge or an unsubmitted patch still gets major priority. A
patch after a successfully submitted major gets priority 0. The existing
`v4.1.0` testing release tag is the baseline for the first new production release.

Every app-changing PR, including cosmetic fixes and app dependency updates,
needs a version bump and finalized notes. Its merge deploys the web/backend
and submits Android from the same commit. Website, backend-only, documentation,
tests and release tooling need no app bump; they skip Android unless a previous
app release is still pending. Store listing changes publish independently as
described above. A backend change that needs a new client must include that
client change and its app version bump.

`tool/check_app_release.dart` runs inside the required **Analyse and test** job.
It treats `lib/`, `assets/`, `android/`, `fdroid/`, `web/`, the generated API
package's `lib/`, and `service_worker/src/` as app inputs. App dependency
manifests and lockfiles, code generation/localization/icon/splash configuration,
and service worker build configuration also count. Dependency manifests are deliberately
conservative: even a dev-dependency-only edit to an app pubspec requires a bump.
Tests, store listing artwork, release scripts/workflows and public site files
are exempt. The check uses Cider to read the versions and changelog, requires
a newer stable version, and validates the released section through the existing
Play note formatter. Published changelog history is not audited.

The current-main check skips superseded commits when merges overlap. A green
upload means Play accepted the submission, not that review has finished or
users have installed it. Additional submissions during review can delay approval.

D1 migrations are applied before the Worker that needs them goes live.
The Durable Objects migrate themselves, lazily, the first time each group is
opened after a deploy. Keep backend/schema changes compatible with installed
clients throughout Play review, rollout and delayed installation. A breaking
API needs an explicit transition plan before merge; an urgent update priority
does not provide compatibility. Normal schema changes use incremental migrations;
an initial schema or testing-era storage reset must not replace production data.

A manual run (_Actions → Release → Run workflow_) with **deploy** unchecked
builds web and Android artifacts without deploying anything. Checking **deploy**
deploys the web/backend and submits Android only if the app version is still
untagged. Changed listing content also publishes, with or without an app release.
Its production update priority is also derived from the version bump.

---

## Dependency updates

Dependabot opens one weekly `routine-dependencies` pull request across the
Flutter app, generated API package, Worker, service worker, GitHub Actions and
Fastlane. Minor and patch updates share the full CI matrix and one merge to
`main`, which deploys the web/backend. A batch that changes app dependency
manifests or lockfiles needs a Cider bump and release, and also submits Android.
Backend-only or release-tool-only updates need no app bump. Grouping does not
enable automatic merging.
The configuration is in [`.github/dependabot.yml`](../.github/dependabot.yml);
see GitHub's [multi-ecosystem grouping documentation](https://docs.github.com/en/code-security/how-tos/secure-your-supply-chain/secure-your-dependencies/configuring-multi-ecosystem-updates).

Major upgrades are excluded from the routine batch and assessed manually.
Read the release notes even for patch updates: authentication changes can
affect sign-ins in progress, and native plugins can raise build requirements.
Drizzle's next 1.0 release candidates are held for an explicit database review;
update the ORM and migration tool together when that review is complete.
Security updates can arrive separately from the weekly batch, so an urgent
fix does not wait for a scheduled maintenance release.
The [upstream workaround review](upstream-workarounds.md) records fixes and
remaining constraints found in the app's source comments.

Before merging a dependency batch, regenerate the files affected by it and
review the diff. For Wrangler, run `pnpm cf-typegen` in `server/`. For Drift,
refresh its generated contracts and run `dart run tool/update_drift_web_assets.dart`
from the root. CI checks these outputs, the API client, the server schemas and
migrations, native tests, Chrome/WASM database tests, and the web bundle.
An Android plugin update also needs an Android release build and device checks
for the behaviour it changes; the PR's web build cannot establish that.

## Versions

The app has a source version and a build number assigned by CI.

- **The version**, `1.2.0`: what people see, and what the changelog is
  organised by. It is `version:` in `pubspec.yaml`, changed only through
  [cider](https://pub.dev/packages/cider), which keeps `CHANGELOG.md` in step.
- **The build number**, `1701`: what Play orders builds by, Android's
  `versionCode`. The release workflow computes it and gives the same number to
  web and Android on app releases. The GitHub release records the Android code
  in `version.json` for F-Droid updates. A web-only deployment advances the web
  build number while Android keeps its last release.

cider is a dev dependency, so `dart run cider` is the version `pubspec.lock`
pins, the same everywhere.

### In every pull request

Every app-changing PR, including cosmetic fixes, gets an entry under _Unreleased_:

```sh
dart run cider log fixed 'Totals no longer round twice.'
# or added, changed, deprecated, removed, security
```

Write it for a user: the lines become the release's notes in Play. Backend-only,
documentation, standalone website, tests and release tooling changes need no app
changelog entry or version bump.

### Cutting a version

Bump and finalize the version in that same app-changing PR:

```sh
dart run cider bump minor      # or patch, or major
dart run cider release         # Unreleased becomes this version's section, dated today
dart run tool/store_artifacts.dart
```

The artwork provenance includes `pubspec.yaml`, so regenerate after every
version bump. The capture uses a fixed date to keep sample dates and relative
labels consistent across runs.

Both files go in the PR. CI compares app inputs with the PR base and requires
a higher stable app version, a released section with nonempty Play-compatible
notes, and no remaining Unreleased entries. If another app PR merges first,
update your branch, bump beyond main's new version, and finalize the combined
notes again. Main requires branches to be up to date before merging.

To run the same check locally after committing your changes:

```sh
dart run tool/check_app_release.dart origin/main
```

The release workflow reads the version with Cider and checks for its release
tag before building Android. Semantic bump size remains a review decision.

Which part to bump: patch for fixes, minor for features, and major for breaking
changes. Fastlane maps the bump relative to the last submitted version to:

| Bump  | Play priority | App behavior when Play permits the flow |
| ----- | ------------- | --------------------------------------- |
| Major | 5             | Request the immediate update flow       |
| Minor | 2             | Offer a dismissible flexible update     |
| Patch | 0             | Keep the dismissible flexible update    |

Users can cancel the immediate flow; this policy does not add a client lockout.
Play reports the highest priority across releases skipped by an installed
client, so someone skipping a major can still see an immediate update when the
latest version is a patch. Priority does not bypass review, force installation,
or replace a compatibility plan for breaking backend changes.
See [Google's update-priority rules](https://developer.android.com/guide/playcore/in-app-updates/kotlin-java#check-priority)
for the behavior across skipped releases.

Merges without a version bump keep the app version name. An app release or
manual artifact build receives its own build number; CI does not create
version-changing commits or push to `main`.

### What a release does with them

**Play's notes.** `tool/release_notes.dart` takes the _Unreleased_ entries,
since they are what this build has that the last version did not. Straight
after a version is cut there are none, and it takes that version's section
instead. It drops the headings and the Markdown, which Play would show
literally, and keeps whole entries up to Play's 500 characters, counting the
rest on a last line. The notes are in `en-US`, the store listing's language,
because Play refuses notes in a language the listing lacks. Add a language to
the listing, and the workflow has to write that language too.

**Play's listing.** First run `dart run tool/store_artifacts.dart` to refresh
screenshots, the feature graphic and their derivatives together. CI runs its
`--check` mode and rejects stale sources or outputs. `tool/play_metadata.dart`
packages the committed title, descriptions, notes and artwork into a fresh
`en-US` supply tree. It checks all inputs before writing, resizes the icon to
512 × 512 and retains the feature graphic and framed screenshots byte-for-byte.
The workflow passes that directory as
`PLAY_METADATA_DIR`; the lane refuses incomplete artwork. See
`docs/brand/README.md` for the source files and generation commands. Run
`bundle exec ruby test/tool/fastlane_test.rb` to exercise the upload configuration
locally without contacting Play.

**Tags.** The first successful submission of each version tags its commit
`v1.2.0`, and retries leave the tag where it was. The compare links at the foot of
`CHANGELOG.md` point at those tags. `v1.0.0` marks the first build that reached
Play.

### The build number

Run number × 100, plus the attempt: release run 17 is build 1701, and its
retry is 1702. Numbering builds in CI rather than in the repository is the
usual arrangement. A number in `pubspec.yaml` has to be raised by a commit,
and two pull requests then race for it. The run number only goes up, and the
attempt gives a retry a new number, which Play insists on even for the same
commit. Play's ceiling, 2,100,000,000, is twenty-one million runs away.

Two other schemes were passed over. The commit count needs the whole history
in every checkout, and a retry would reuse the number. Asking Play for the
highest code so far couples every build to the API being reachable.

**What would break it:** GitHub numbers runs per workflow file. Rename or
recreate `release.yml` and the count starts again at 1, below every code Play
has seen, so every upload is refused. If it ever has to be renamed, add an
offset above the last run number to the formula in the _Number this build_
step.

---

## Verify

```sh
base=https://opensplit.dev
api_base="$base/api/v1"  # current contract base; server/src/paths.ts owns it

curl -s $base/api/health                       # {"ok":true,"service":"opensplit",...}
curl -sI $base/                                # 200, the landing page
curl -sI $base/privacy                         # 200, not a redirect
curl -sI $base/app/ | grep -i cross-origin     # both isolation headers
curl -sI $base/app/g/does-not-exist-yet        # 200 and text/html: the shell
curl -sI $base/app/assets/NOTICES              # text/plain with nosniff
curl -sI -H 'Sec-Fetch-Mode: no-cors' $base/app/missing.js  # 404 for a missing script
curl -sI $base/.well-known/assetlinks.json     # 200 application/json, no redirect
curl -s "$api_base/reference" | head -c 200    # currencies and categories
```

### Review the web content security policy

`site/_headers` blocks framing and embedded objects, restricts base URLs and
form submissions to the same origin, and sends the remaining resource policy
in Report-Only mode. Inspect CSP messages in the browser console using the
release bundle. Violation diagnostics stay in the browser so URLs containing
invite tokens are never sent to a reporting service.

Before enforcing the resource policy, check the public pages and the Flutter
app in Chromium and WebKit. Include the launch and Retry controls, WebAssembly
and SQLite storage, guest and email sign-in, the Google redirect, invite deep
links, web push, and an offline reopen after an existing installation applies
the normal Restart update. The app's inline launch code and Flutter-generated
styles can produce reports. Resolve those before enforcement and keep inline
script permissions narrow. The service worker versions its cached shell,
SQLite worker and license notices with the header configuration so a
header-only change reaches installed browsers at the next update.

### Verify the backend

`/api/health` confirms a Worker is responding. It does not check the
deployed version or D1. A guest sign-in exercises D1 by writing a user and a session:

```sh
token=$(curl -s -X POST $api_base/identity/guest | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
echo "$token"                                  # non-empty: D1 and BETTER_AUTH_SECRET work
```

`D1_ERROR: no such database` instead means the id in `wrangler.jsonc` is wrong.

The exchange rates have no natural first request: the daily job fires at 04:00
UTC, and no command fires a production cron by hand. Ask for one day instead,
which runs the same provider waterfall and KV publish. It needs a session, so
reuse the guest's:

```sh
pnpm exec wrangler tail --format pretty &

curl -s -X POST $api_base/fx/backfill -H "Authorization: Bearer $token" \
  -H 'content-type: application/json' \
  -d "{\"asOf\":\"$(date -u -v-3d +%F)\",\"currency\":\"EUR\"}"   # {"accepted":true}

curl -s "$api_base/fx?since=$(date -u -v-7d +%F)" | head -c 300
```

In the tail, `[fx] stored N months …` means rates reached KV. `[fx] uncovered
after the waterfall AED,VND,LKR,NPR,KWD,BHD` is correct when
`EXCHANGERATE_API_KEY` is unset. The guest is removed by the daily sweep after
ninety days, or now:

```sh
pnpm exec wrangler d1 execute opensplit --remote \
  --command "delete from user where email like '%@anonymous.placeholder.invalid'"
```

---

## Android App Links

Android claims only the app paths on `opensplit.dev`. That host must serve
`/.well-known/assetlinks.json` directly. Check it on a signed install.
Old invites redirect to the same path and can stay in the browser.

```sh
adb shell pm verify-app-links --re-verify com.eigeninteractive.opensplit
adb shell pm get-app-links com.eigeninteractive.opensplit   # must say "verified"
```

Anything else means links open in a browser instead of the app, silently.
`site/.well-known/README.md` explains which certificates belong in that file.

## Play Console

The release service account needs the app-level
[Manage store presence](https://support.google.com/googleplay/android-developer/answer/9844686)
permission as well as access to release on testing tracks, so Fastlane can
update listing text and artwork. For automatic production submissions, also grant
**Release to production, exclude devices, and use Play App Signing** under
**Play Console → Users and permissions → CI service account → App permissions →
OpenSplit**. Use the account named by `PLAY_DEPLOY_SERVICE_ACCOUNT`.

Complete outstanding production setup and country selection before merging the
switch to production. In **Publishing overview**, turn **Managed publishing**
off for approved changes to publish automatically. Review pending changes first:
merging the production workflow can initiate the public launch. First production
releases have no percentage rollout; this workflow also requests 100% for updates.
Review or setup failures stay visible instead of silently saving an unsubmitted
release. Changed listing text and artwork publish from the repository as
described in [Store listing changes](#store-listing-changes).

The `closed` and `internal` Fastlane lanes remain available for manual testing;
their track/status overrides cannot redirect the production lane. Testing uploads
can still change the shared listing text and artwork unless
`PLAY_UPDATE_LISTING=false`. Halting production stops further
distribution but leaves installed copies in place; fixes need a higher build code.

Verify the feature graphic under **Grow users → Store presence → Main store
listing → Graphics** after uploading and publishing. Its presence there is
separate from its visibility on a particular public listing: Google uses it as
the preview-video cover and on selected promotional surfaces. A missing public
banner alone does not establish an upload failure. See
[Google's preview asset guidance](https://support.google.com/googleplay/android-developer/answer/9866151).

Under _App content_, the three URLs, each a real static file answering 200 with
no redirect, and the same constants the app's Settings screen opens
(`lib/config.dart`):

```
https://opensplit.dev/privacy
https://opensplit.dev/terms
https://opensplit.dev/delete-account
```

### Build a signed bundle locally

If Play already has an upload key for the app, use that key. For a new app,
generate an upload key once and store it outside the repository.

```sh
keytool -genkey -v -keystore ~/opensplit-upload.jks \
  -keyalg RSA -keysize 2048 -validity 10000 -alias upload
cp android/key.properties.example android/key.properties
```

Set the keystore path and credentials in `android/key.properties`. Keep
that file and the keystore private. Then verify the configuration and build:

```sh
dart run tool/verify_config.dart
flutter build appbundle --release --dart-define-from-file=env/app.json
```

Gradle requires an upload key for a release bundle. A locally built release
APK can use the debug key for testing on your phone.

---

## Domains and redirects

Keep `opensplit.dev` and `opensplit.eigeninteractive.com` attached to the
same Worker. Only `opensplit.dev` is the web app and Google sign-in origin.
[Changing a custom domain](https://developers.cloudflare.com/workers/authorization/workers/)
requires Workers Routes Write on the affected zone. Routine releases leave
these connections unchanged. CI does not manage DNS or redirect rules.

The following [Single Redirects](https://developers.cloudflare.com/rules/url-forwarding/single-redirects/create-dashboard/)
live in Cloudflare. Each uses **301**, **Preserve query string** and the
dynamic target `concat("https://opensplit.dev", http.request.uri.path)`.
Keep proxied DNS records for `www.opensplit.dev`, `opensplit.in` and
`www.opensplit.in` (A records pointing to `192.0.2.0` suffice).

- **opensplit.dev** — `(http.host eq "www.opensplit.dev") or (http.host eq "opensplit.dev" and not ssl)`
- **opensplit.in** — `http.host in {"opensplit.in" "www.opensplit.in"}`
- **eigeninteractive.com** — `(http.host eq "opensplit.eigeninteractive.com" and not starts_with(http.request.uri.path, "/api/") and http.request.uri.path ne "/app/sw.js")`

The exceptions keep older Android builds syncing and let installed browsers
receive the update that unregisters their old service worker. Older invites
open at the same path on the new site. Retain the old host for cached redirects.

The earlier `opensplit.web.app` and `opensplit-app.web.app` addresses and
their `.firebaseapp.com` equivalents use [Firebase Hosting](../legacy-domains/README.md)
redirects deployed separately. The Firebase project also hosts FCM and
Google OAuth clients. After changing redirect rules, check an example like
`curl -sI 'https://opensplit.web.app/app/join/example?ref=test'` on each
alias. Expect a single 301 to the same path and query on `opensplit.dev`.

---

## Rotating a secret

```sh
pnpm exec wrangler secret put BETTER_AUTH_SECRET --env=""
```

Takes effect within seconds. Rotating `BETTER_AUTH_SECRET` **signs every
session out**, guests included, and a signed-out guest has lost the only key
to their account. Rotate it only after an actual exposure. The others are safe
to rotate at any time.

## Tearing it down

```sh
pnpm exec wrangler delete                                 # the Worker, and every Durable Object with it
pnpm exec wrangler d1 delete opensplit
pnpm exec wrangler kv namespace delete --namespace-id <id>
```

Deleting the Worker deletes the Durable Objects, which are where every group's
ledger lives. There is no undo. To start again with an empty backend rather than
remove it, see `docs/resetting-the-backend.md`.
