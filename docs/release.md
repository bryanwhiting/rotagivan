# Building, releasing and installing

The copy of Rota you use every day is a **release**: built from a tagged
commit, published to rotahud.com, and installed and updated by the app's own
updater, exactly like a customer's copy. Builds of the working tree are for
trying a change before it ships, and run from the build folder.

| | Released copy | Development copy |
| --- | --- | --- |
| Where | `/Applications/Rota.app` | `Rota/build/Rota.app` |
| Comes from | `scripts/tag-release.sh`, a download, or the in-app updater | `zsh Rota/build.sh` |
| Run with | Finder / login item | `scripts/dev.sh` |
| Checks for updates | daily, and *Check for Updates…* | never |

Both share the bundle identifier `local.rota`, so settings and Keychain items
are shared. Accessibility and Input Monitoring grants are shared while both are
signed by the same identity (see Signing below).

## Day to day

```sh
scripts/install-hooks.sh        # once per clone: pre-push gate
scripts/dev.sh                  # build, quit the installed Rota, run the build; Ctrl-C reopens the installed one
zsh Rota/test.sh                # full suite (needs this Mac, Accessibility granted)
```

The **pre-push hook** (`scripts/githooks/pre-push`) refuses a push whose
commits touch `Rota/` or `YAML/` unless `Rota/build.sh` succeeds, and runs the
website and SyncBackend checks when those directories changed.
`ROTA_SKIP_HOOKS=1 git push` skips it once.

## Shipping a change

```sh
scripts/tag-release.sh --notes "Faster HUD" --notes "Fix sync after sleep"   # 1.1.250 -> 1.1.251, build + 1
scripts/tag-release.sh 1.2.0        # explicit version
scripts/tag-release.sh --dry-run    # the same, but nothing leaves this Mac
scripts/tag-release.sh --resume     # finish a release that stopped partway
scripts/tag-release.sh --status     # what is tagged, published and installed
```

One command takes a clean `main` to the new version running on this Mac:

1. **Preflight** (seconds; alone with `--preflight`): tools, GitHub login, on
   `main` and not behind, app sources committed, version free and newer, the
   previous release really published, signing identity in the Keychain, notary
   and Cloudflare credentials, disk space. Every problem is listed at once, and
   nothing has been changed yet.
2. **Tests**: `scripts/test-release.sh` and `zsh Rota/test.sh`. A pass is
   remembered in `release/tests-passed` for those exact sources and toolchain,
   so a dry run or a failed release does not make you wait for them again
   (`--rerun-tests` repeats them, `--skip-tests` skips them).
3. **Version**: bumps `CFBundleShortVersionString` / `CFBundleVersion` in
   `Rota/Info.plist`, commits `Release X.Y.Z (N)` and makes the annotated tag
   `vX.Y.Z`, whose body is the release notes (`--notes`/`--notes-file`,
   otherwise the commit subjects since the previous release).
4. **Build, publish, verify**, either in CI or on this Mac (below). Local
   releases are built and packaged before anything is pushed, and the package
   that was checked is the one uploaded, byte for byte.
5. **Install**: `scripts/install-release.sh` asks the running Rota to update
   itself, and installs the published zip directly (same checks) if the app
   reports a problem or does not finish within three minutes.
6. **Summary**: tag, live download, GitHub release, installed copy and the time
   each step took. It exits with an error unless all of them hold.

### When something fails

- **Before the package is ready** the release commit and tag are removed; fix
  the problem and run the same command again.
- **After that** (push, upload, GitHub or install) they are kept. Run
  `scripts/tag-release.sh --resume`: each step first looks at what is already
  done, so nothing is rebuilt or uploaded twice. If the local package is gone
  it is fetched from rotahud.com when published, or rebuilt from the tag in a
  temporary worktree. A failed CI release has only its failed jobs rerun.
- **If someone pushed to `main` meanwhile**, the release commit and tag are
  removed; pull and release again.

Until `latest.json` is uploaded, last, customers keep getting the previous
release. A new release refuses to start while the last one is unfinished, and
two cannot run at once.

### Dry run

`--dry-run` runs the preflight and tests, then builds, signs and packages the
bumped version in a temporary worktree and rehearses the customer install. The
package is left in `release/dry-run`; nothing is committed, tagged, pushed,
uploaded or installed. It works from any branch, carrying on past preflight
problems that do not prevent a build, but still exits with an error if a real
release would stop.

`scripts/install-release.sh --check` compares the installed, running and
published copies without changing anything, and exits 1 unless they match.

### Where releases are built

- **On this Mac** while there is no Developer ID in GitHub's secrets. The
  development signing key ("Rotagivan Development") was created
  non-extractable, so it cannot be copied to a CI runner. `tag-release.sh`
  builds with `scripts/release.sh --no-publish`, rehearses a customer install
  of the package with `scripts/test-install.sh`, pushes, uploads that package
  with `scripts/release.sh --publish-only`, and creates the GitHub release with
  `scripts/github-release.sh`.
- **In CI** once `scripts/developer-id-setup.sh secrets` has stored the
  Developer ID identity and notary key (docs/developer-id.md).
  `tag-release.sh` pushes the tag and follows `.github/workflows/release.yml`,
  which imports the identity into a throw-away keychain, builds with
  `ROTA_SIGN_IDENTITY`, re-signs with the hardened runtime and a secure
  timestamp, notarizes and staples the app and disk image, and requires
  Gatekeeper to accept a quarantined copy (`test-install.sh
  --require-gatekeeper`). A second job publishes that package and creates the
  GitHub release, so rerunning a failed publish never rebuilds. Without the secrets the workflow's gate job notes that the
  tag was published from the Mac and skips the build.

`scripts/release.sh` writes `release/<version>-<build>/` (DMG, zip,
`latest.json`) and uploads to the `rotagivan-releases` R2 bucket, `latest.json`
last so it never points at a missing file, then downloads the live DMG, zip and
download page and checks them against it (alone: `scripts/release.sh
--verify`). It refuses to publish a Developer ID build that is not notarized, a
commit that is not the version's tag, a version older than the live one, or
different files under a version that is already live.

### The manifest

`https://rotahud.com/latest.json`:

```json
{
  "version": "1.1.250", "build": "252",
  "url": "https://rotahud.com/releases/Rota-1.1.250-252.dmg", "sha256": "…", "size": 7644590,
  "zip": { "url": "https://rotahud.com/releases/Rota-1.1.250-252.zip", "sha256": "…", "size": 5757873 },
  "minimumOS": "13.0", "architectures": ["arm64"], "commit": "…",
  "signing": "development", "team": null, "notarized": false,
  "notes": ["One line per change"],
  "publishedAt": "2026-12-08T21:00:00+00:00"
}
```

Each release's manifest is also kept at `releases/Rota-<version>-<build>.json`;
`/releases.json` lists them all for the changelog page.

## Signing

`Rota/build.sh` never signs ad hoc. It uses, in order:

1. `ROTA_SIGN_IDENTITY` (CI sets it to the Developer ID identity);
2. the Developer ID named in `Rota/.signing/developer-id`, written by
   `scripts/developer-id-setup.sh import`;
3. the Apple Development identity named in `Rota/.signing/apple-development`,
   written by `scripts/apple-development-setup.sh use` (Xcode issues it for any
   Apple ID; releases signed with it are built on this Mac and not notarized);
4. the persistent self-signed "Rotagivan Development" identity pinned by
   `Rota/.signing/certificate.pem`, with a designated requirement pinned to
   that certificate.

An Apple-issued identity gets a team-pinned designated requirement
(`anchor apple generic` + the Developer ID or WWDR OIDs + `subject.OU =
TEAMID`). Local builds, releases and the updater then agree on one signer,
privacy grants survive renewing the certificate, and the Keychain trusts the
team rather than one build (docs/developer-id.md compares the two).

## How the updater works

Rota checks `latest.json` about 20 s after launch and then daily, and on
*Check for Updates…*. A newer release prompts with its notes. When the
installed copy sits in a writable folder such as `/Applications`, **Install and
Relaunch** downloads the zip, checks its SHA-256 against `latest.json`,
confirms the bundle identifier and version, verifies the new bundle against
the running copy's own designated requirement, then hands the swap to a small
shell script and quits. The script waits for the process to exit, copies the
new bundle beside the old one, swaps the two by renaming, reopens Rota and
deletes its staging folder. If any of that fails the old copy stays, reopens
and says why.

A dropped download continues from where it stopped, up to four times over about
half a minute, and a damaged one is fetched once more. Free space is checked
first. When it still fails, the alert gives the reason in plain words with
**Try Again** and **Open Download Page**. Files the app downloads carry no
quarantine flag, and the matching signature keeps the TCC grants.

`scripts/install-release.sh` triggers the same path with a distributed
notification (`local.rota.checkForUpdates`, `install: "1"`), so the
developer's own updates go through the code customers run.

Copies running from `Rota/build/` never check automatically and are never
replaced in place.

While releases are self-signed, each updated build asks once for the login
Keychain password when it first opens its encrypted settings (macOS binds the
key to each build's code hash; see docs/developer-id.md). Choose **Always
Allow**. Releases signed with an Apple Development or Developer ID certificate
do not ask. Until that prompt is answered the app is not running, so a nudge from
`install-release.sh` goes unanswered and the script installs directly after
20 seconds. Problems are also kept in the `update.lastError` default, which
the script reports instead of waiting. The updater logs to
`log show --predicate 'subsystem == "local.rota" && category == "update"'`.

A move to a new signer (self-signed to Apple Development or Developer ID, or a
new team) cannot go in place: the new signer does not satisfy the running
copy's requirement, and macOS asks for Accessibility again. When `latest.json`'s
`signing` or `team` differs from the running copy, the prompt explains this and
offers the download instead, and `install-release.sh` installs directly.

## Hostnames

`rotahud.com` is the site, the download host and the API (`SITE_URL` in
website/wrangler.jsonc). `www.rotahud.com` and `rota.silvermine.dev` (the
hostname built into apps before the domain existed) are custom domains on the
same Worker: pages there answer with a 301 to rotahud.com, while
`/latest.json`, `/download/latest*`, `/releases/*` and `/api/*` keep working
so installed apps and the Stripe webhook never break. `/latest.json` rewrites
its download URLs to whichever host was asked, because the app only accepts
downloads from the manifest's own host.

`.github/workflows/website.yml` deploys the site whenever `main` changes under
`website/`. SyncBackend stays a manual `npm run deploy` (it owns the database
migrations).

## Installing on a new Mac

https://rotahud.com/download/ (`/download/latest` always redirects to the
newest DMG). Until releases are notarized, the first launch of a downloaded
copy needs *Open Anyway* in System Settings → Privacy & Security. Grant
Accessibility and Input Monitoring once.
