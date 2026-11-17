# Developer ID signing and notarization

Until this is set up, macOS tells anyone who downloads Rota that "Apple could
not verify" the app, and they have to click **Open Anyway** in System
Settings. Two things remove that warning, and both need a paid Apple Developer
Program membership:

- a **Developer ID Application** certificate, which signs the app as coming
  from an identified developer;
- **notarization**: Apple scans each release and issues a ticket that is
  stapled to the app and the disk image.

A self-signed certificate such as "Rotagivan Development" can never pass
Gatekeeper on someone else's Mac, whatever the signing options.

Everything except the Apple account steps is scripted in
`scripts/developer-id-setup.sh`. `scripts/developer-id-setup.sh status` shows
what is done and what is left.

## 1. Join the Apple Developer Program

Enroll at <https://developer.apple.com/programs/enroll/> (99 USD a year).
Individual enrollment is usually approved within a day or two; an
organization needs a D-U-N-S number and takes longer. The name on the
membership is the name macOS shows as the developer.

Only the **Account Holder** can create Developer ID certificates.

## 2. Create the certificate

```sh
scripts/developer-id-setup.sh csr
```

This creates a private key and a signing request in `~/.rota-developer-id`
and reveals the request in Finder. Then:

1. Open <https://developer.apple.com/account/resources/certificates/add>.
2. Choose **Developer ID Application**, then **G2 Sub-CA**.
3. Upload `developer-id.csr` and download `developerID_application.cer`.

```sh
scripts/developer-id-setup.sh import ~/Downloads/developerID_application.cer
```

The script checks that the certificate is a Developer ID Application
certificate issued for that key, adds Apple's intermediate certificate, and
puts the identity in the login Keychain. It prints the identity name,
`Developer ID Application: Your Name (TEAMID)`.

## 3. Create the notary key

1. Open <https://appstoreconnect.apple.com/access/integrations/api>, **Team
   Keys**, and add a key with **Developer** access.
2. Download `AuthKey_<key id>.p8` (Apple offers the download once) and copy
   the **Issuer ID** shown above the list.

```sh
scripts/developer-id-setup.sh notary ~/Downloads/AuthKey_XXXXXXXXXX.p8 XXXXXXXXXX <issuer id>
```

Apple validates the key on the spot. It is saved as the `notarytool` profile
`rota-notary`.

## 4. Publish a signed release

From this Mac:

```sh
DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=rota-notary scripts/release.sh
```

Or from CI, which is how tagged releases are built:

```sh
scripts/developer-id-setup.sh secrets   # once
scripts/tag-release.sh
```

`secrets` stores `DEVELOPER_ID_P12`, `DEVELOPER_ID_P12_PASSWORD`,
`DEVELOPER_ID_NAME`, `NOTARY_KEY_P8`, `NOTARY_KEY_ID` and `NOTARY_ISSUER_ID`
on the GitHub repository. The Release workflow uses them when they exist and
keeps the development signature when they do not.

Either way `scripts/release.sh` re-signs a copy of the build with the hardened
runtime, a secure timestamp and `Rota/Release.entitlements`, notarizes and
staples the app and the disk image, and sets `"notarized": true` in
`latest.json`. The download page hides its Open Anyway step when it sees that.

## 5. Check it

```sh
scripts/test-install.sh --require-gatekeeper            # the live download
scripts/test-install.sh --require-gatekeeper release/<version>-<build>/Rota-<version>-<build>.dmg
```

This downloads or copies the disk image, quarantines it as a browser would,
checks the checksum, mounts it, copies the app into a throw-away folder and
asks Gatekeeper for its verdict. It never launches the app. With
`--require-gatekeeper` it fails unless Gatekeeper accepts the app.

Then open the download once by hand on a Mac that has never run Rota: the
first-launch dialog should name you as the developer and offer **Open**.

## What changes for people who already installed Rota

A Developer ID build has a different code-signing requirement than the
development builds, so:

- the in-app updater will not install it over a development-signed copy
  (it only accepts updates signed like the running copy). Those users
  download it once from the site;
- macOS treats it as a new app for privacy permissions, so Accessibility and
  Input Monitoring are granted once more. Settings and the sync login carry
  over.

After that first Developer ID install, in-app updates work as before.

Before the first public Developer ID release, run the hardened-runtime build
yourself and try Voice mode (microphone), Chrome tabs (Apple Events) and
search (the bundled Rust library): those are the features the hardened runtime
can affect.

## Keeping the keys

`~/.rota-developer-id` holds the certificate's private key, a `.p12` copy with
its password, and the notary key. It is outside the repository and readable
only by you. Once `secrets` has run, the Keychain and GitHub hold what the
builds need, so you can move the folder into a password manager. The
certificate is valid for five years; if the key leaks, revoke the certificate
at developer.apple.com and repeat steps 2 and 4.
