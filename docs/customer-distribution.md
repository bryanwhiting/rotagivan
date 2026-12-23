# Customer distribution

The development install and the customer install are separate workflows.

## Customer experience

1. Explore the website and browser demo; view published pricing and terms.
2. Purchase/activate only once an actual licensing and payment model is chosen, or download if a free release is chosen.
3. Download a release signed by the publisher with Apple Developer ID, notarized by Apple, and stapled before distribution.
4. Move Rota into Applications and open it. Grant Accessibility and any applicable Input Monitoring permissions through macOS. Microphone permission and provider configuration are needed only for optional voice features.
5. Configure a first action, test it, then build up profiles, gestures, and macros.

Customers do not install Xcode, compile source, create a signing identity, or trust a development certificate. Signing and notarization do not grant privacy permissions automatically.

## Publisher release path

The current `Rota/build.sh` / `launch.sh` intentionally use a persistent local development identity and certificate pin. Preserve that path for local updates. Do not replace or weaken it to ship a download.

A future distribution workflow should:

- Use an Apple Developer Program account and its Developer ID Application certificate/private key in an authorized signing environment. The new local Rotagivan Development identity does not qualify.
- Build into a separate release directory, for explicitly tested architectures and macOS deployment targets. Verify the actual Mach-O deployment target and minimum framework/API availability, not just Info.plist. The bundle currently declares macOS 13+, but that alone is not a verified support promise.
- Sign the distribution copy with Developer ID, secure timestamp, and hardened runtime. Review necessary entitlements, nested code, privacy usage descriptions, and the release designated requirement. Keep the development certificate-pinned copy unchanged.
- Package the signed app, submit it using `xcrun notarytool`, inspect the accepted result, staple the ticket to the app/disk image, and validate the staple and Gatekeeper assessment before hosting it.
- Test a quarantined download on clean supported Macs: first launch, permissions, enabled gestures, optional voice, normal quit, update, and settings migration. Test both hardware architectures only if both are advertised.
- Host a versioned downloadable artifact over HTTPS with a checksum, release notes, exact supported platforms, and clear support instructions. Add a verified download URL to the site only after these gates pass.
- Implement and verify any paid licensing/activation and update mechanisms separately. A pricing page alone does not implement billing or entitlements. In-app updates already work (release.md).

## Current release pipeline

Releases are cut with `scripts/tag-release.sh` and built on the developer's Mac,
or by GitHub Actions once Developer ID is set up (see [release.md](release.md)).
Either way `scripts/release.sh` does the work: it builds with `Rota/build.sh`, then packages
`Rota-<version>-<build>.dmg` and `.zip`. The disk image opens to the
familiar install window: Rota, an arrow, and the Applications folder
(`scripts/make-dmg.sh`; the layout is written by a pinned `dmgbuild`, run
through `uv` or Python 3.10+, and the background is drawn by
`scripts/dmg-background.swift`). It uploads
them to the private `rotagivan-releases` R2 bucket and publishes
`latest.json`. The `rotagivan-website` Worker serves:

- `https://rotahud.com/download/latest`: 302 to the newest DMG (`/download/latest.zip` for the zip)
- `https://rotahud.com/latest.json`: `{version, build, url, sha256, size, minimumOS, architectures, zip, commit, signing, notarized, publishedAt}`
- `https://rotahud.com/releases/<file>`: immutable versioned files

The app's `UpdateChecker` reads `latest.json` about once a day and, when a
newer version/build exists, installs it in place (zip download, SHA-256,
bundle identity and the running copy's own code-signing requirement) or, if
the bundle cannot be replaced, offers the download.

**Gatekeeper status:** this Mac has no Developer ID Application identity, so
releases are signed with an Apple Development certificate and are not
notarized. Downloaded copies are quarantined, and on first launch macOS
reports that it cannot verify the app. The user must click **Open Anyway** in
System Settings → Privacy & Security once. The download page explains this
step and hides it automatically when `latest.json` says `notarized: true`.

To ship a normal "download and open" app, follow
[developer-id.md](developer-id.md): `scripts/developer-id-setup.sh` creates the
Developer ID certificate request, imports the certificate, saves the notary
credentials and sets the CI secrets. `scripts/release.sh` then re-signs a
*copy* of the app with hardened runtime, a secure timestamp and
`Rota/Release.entitlements` (microphone and Apple Events), notarizes and
staples the app and the DMG, and checks both with `spctl`. Local `build.sh`
builds keep the development identity.

`scripts/test-install.sh` rehearses a customer install of any DMG (quarantine,
checksum, mount, copy, signature, Gatekeeper verdict) without launching the
app or touching `/Applications`.

## Official references

- [Apple: Signing Mac software with Developer ID](https://developer.apple.com/developer-id/)
- [Apple: Creating distribution-signed code for macOS](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac/)
- [Apple: Notarizing macOS software before distribution](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
- [Cloudflare: Astro on Workers](https://developers.cloudflare.com/workers/framework-guides/web-apps/astro/)
