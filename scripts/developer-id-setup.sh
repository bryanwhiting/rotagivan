#!/bin/zsh
# One-time setup for Apple Developer ID signing and notarization, so downloads
# open without the "Apple could not verify" warning. Walk-through:
# docs/developer-id.md. Needs a paid Apple Developer Program membership.
#
#   scripts/developer-id-setup.sh status
#       What is in place and what is missing.
#   scripts/developer-id-setup.sh csr
#       Create a private key and a certificate signing request to upload at
#       developer.apple.com (Certificates > + > Developer ID Application).
#   scripts/developer-id-setup.sh import ~/Downloads/developerID_application.cer
#       Pair Apple's certificate with the key and add the identity to the
#       login Keychain.
#   scripts/developer-id-setup.sh notary ~/Downloads/AuthKey_XXXX.p8 <key id> <issuer id>
#       Save an App Store Connect API key as the notarytool profile
#       "rota-notary" (Apple checks it on the spot).
#   scripts/developer-id-setup.sh secrets
#       Store the identity and the notary key as GitHub Actions secrets, so
#       tagged releases are signed and notarized in CI.
#
# The private key and the API key stay in ~/.rota-developer-id (mode 700),
# outside the repository. Nothing secret is printed. After `secrets` you may
# move that folder to a password manager: the Keychain and GitHub hold copies.
set -euo pipefail
umask 077

repo=${0:A:h:h}
home=${ROTA_DEVELOPER_ID_HOME:-$HOME/.rota-developer-id}
key=$home/developer-id.key
csr=$home/developer-id.csr
cert=$home/developer-id.pem
chain=$home/developer-id-g2-ca.pem
p12=$home/developer-id.p12
p12_password=$home/developer-id.p12.password
notary_key=$home/notary-key.p8
notary_meta=$home/notary-key.env
profile=rota-notary
intermediate_url=https://www.apple.com/certificateauthority/DeveloperIDG2CA.cer
openssl=/usr/bin/openssl

die() { print -u2 -- "developer-id-setup: $*"; exit 1; }
step() { print -P -- "%B==> $*%b"; }
have() { print -- "  yes   $*"; }
missing() { print -- "  no    $*"; }

identity_name() { # "Developer ID Application: Name (TEAMID)", or nothing
  security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1
}

status() {
  step "Developer ID setup"
  local name; name=$(identity_name)
  if [[ -n $name ]]; then have "Keychain identity: $name"; else missing "Developer ID Application identity in the login Keychain (run: csr, then import)"; fi
  if [[ -f $repo/Rota/.signing/developer-id ]]; then have "local builds sign with: $(<"$repo/Rota/.signing/developer-id")"; else missing "Rota/.signing/developer-id (written by: import)"; fi
  if xcrun notarytool history --keychain-profile $profile >/dev/null 2>&1; then
    have "notarytool profile \"$profile\""
  else
    missing "notarytool profile \"$profile\" (run: notary)"
  fi
  [[ -f $key ]] && have "private key in $home" || missing "private key in $home (run: csr)"
  if command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
    local set; set=$(cd "$repo" && gh secret list --json name -q '.[].name' 2>/dev/null || true)
    local s
    for s in DEVELOPER_ID_P12 DEVELOPER_ID_P12_PASSWORD DEVELOPER_ID_NAME NOTARY_KEY_P8 NOTARY_KEY_ID NOTARY_ISSUER_ID; do
      if print -- "$set" | grep -qx "$s"; then have "GitHub secret $s"; else missing "GitHub secret $s (run: secrets)"; fi
    done
  else
    missing "GitHub CLI login (gh auth login), needed for: secrets"
  fi
  if [[ -n $name ]] && xcrun notarytool history --keychain-profile $profile >/dev/null 2>&1; then
    print
    print -- "Ready. scripts/tag-release.sh now publishes Developer ID signed, notarized releases"
    print -- "(from this Mac, or from CI once 'secrets' has run)."
  fi
}

make_csr() {
  mkdir -p "$home"
  [[ -f $key ]] && die "$key already exists. Delete $home to start over (this abandons any certificate issued for that key)."
  step "Creating a private key and a signing request"
  # Apple replaces the subject with your account's name and team; only the key matters.
  $openssl req -new -newkey rsa:2048 -nodes -keyout "$key" -out "$csr" -subj "/CN=Rota Developer ID" 2>/dev/null
  chmod 600 "$key"
  print -- "Request: $csr"
  print
  print -- "Next, signed in as the Account Holder of your Apple Developer team:"
  print -- "  1. Open https://developer.apple.com/account/resources/certificates/add"
  print -- "  2. Choose \"Developer ID Application\", then \"G2 Sub-CA\"."
  print -- "  3. Upload the request file above and download developerID_application.cer."
  print -- "  4. Run: scripts/developer-id-setup.sh import ~/Downloads/developerID_application.cer"
  open -R "$csr" 2>/dev/null || true
  open "https://developer.apple.com/account/resources/certificates/add" 2>/dev/null || true
}

import_certificate() {
  local downloaded=${1:-}
  [[ -f $downloaded ]] || die "usage: developer-id-setup.sh import <developerID_application.cer>"
  [[ -f $key ]] || die "no private key in $home; run csr first and upload that request"
  step "Checking the certificate"
  $openssl x509 -inform DER -in "$downloaded" -out "$cert" 2>/dev/null || $openssl x509 -in "$downloaded" -out "$cert" 2>/dev/null \
    || die "$downloaded is not a certificate"
  local subject; subject=$($openssl x509 -in "$cert" -noout -subject)
  [[ $subject == *"Developer ID Application"* ]] \
    || die "that is not a Developer ID Application certificate ($subject). Mac App Distribution and Apple Development certificates cannot sign downloads."
  [[ $($openssl x509 -in "$cert" -noout -pubkey | $openssl sha256) == $($openssl rsa -in "$key" -pubout 2>/dev/null | $openssl sha256) ]] \
    || die "the certificate was issued for a different key than $key"
  step "Fetching Apple's Developer ID intermediate certificate"
  curl -sSf -o "$home/DeveloperIDG2CA.cer" "$intermediate_url"
  $openssl x509 -inform DER -in "$home/DeveloperIDG2CA.cer" -out "$chain"
  $openssl verify -partial_chain -CAfile "$chain" "$cert" >/dev/null 2>&1 \
    || print -u2 -- "note: the certificate does not chain to the G2 intermediate (was it issued under the older Sub-CA?); continuing."
  step "Adding the identity to the login Keychain"
  $openssl rand -base64 30 > "$p12_password"
  $openssl pkcs12 -export -inkey "$key" -in "$cert" -certfile "$chain" -name "Rota Developer ID" \
    -out "$p12" -passout "file:$p12_password"
  local keychain; keychain=$(security default-keychain -d user | tr -d '"' | xargs)
  security import "$home/DeveloperIDG2CA.cer" -k "$keychain" >/dev/null 2>&1 || true
  security import "$p12" -k "$keychain" -f pkcs12 -P "$(<"$p12_password")" -T /usr/bin/codesign -T /usr/bin/security >/dev/null
  local name; name=$(identity_name)
  [[ -n $name ]] || die "the identity was imported but macOS does not list it as valid for code signing. Open Keychain Access and check the certificate's trust chain."
  print -- "Identity: $name"
  # Rota/build.sh and scripts/release.sh sign with this identity from now on
  # (Rota/.signing is not committed), so development builds and releases share one signer.
  mkdir -p "$repo/Rota/.signing"
  print -rn -- "$name" > "$repo/Rota/.signing/developer-id"
  print -- "Local builds now sign with it (Rota/.signing/developer-id)."
  print -- "Next: create an App Store Connect API key (Team Keys, access: Developer), then"
  print -- "      scripts/developer-id-setup.sh notary ~/Downloads/AuthKey_<key id>.p8 <key id> <issuer id>"
  open "https://appstoreconnect.apple.com/access/integrations/api" 2>/dev/null || true
}

store_notary() {
  local file=${1:-} key_id=${2:-} issuer=${3:-}
  [[ -f $file && -n $key_id && -n $issuer ]] || die "usage: developer-id-setup.sh notary <AuthKey_XXXX.p8> <key id> <issuer id>
Create the key at https://appstoreconnect.apple.com/access/integrations/api (Team Keys > +, access: Developer).
The key id is in the file name; the issuer id is shown above the key list."
  grep -q "PRIVATE KEY" "$file" || die "$file is not an App Store Connect API key (.p8)"
  mkdir -p "$home"
  step "Saving the notary credentials (Apple validates them now)"
  xcrun notarytool store-credentials $profile --key "$file" --key-id "$key_id" --issuer "$issuer"
  cp "$file" "$notary_key"
  chmod 600 "$notary_key"
  print -r -- "NOTARY_KEY_ID=$key_id" > "$notary_meta"
  print -r -- "NOTARY_ISSUER_ID=$issuer" >> "$notary_meta"
  print -- "Saved as notarytool profile \"$profile\"."
  status
}

set_secrets() {
  command -v gh >/dev/null || die "install the GitHub CLI (brew install gh) and run gh auth login"
  gh auth status >/dev/null 2>&1 || die "run gh auth login first"
  [[ -f $p12 && -f $p12_password ]] || die "no exported identity in $home; run csr and import first"
  [[ -f $notary_key && -f $notary_meta ]] || die "no notary key in $home; run notary first"
  local name; name=$(identity_name)
  [[ -n $name ]] || die "no Developer ID Application identity in the Keychain"
  local key_id issuer
  key_id=$(sed -n 's/^NOTARY_KEY_ID=//p' "$notary_meta")
  issuer=$(sed -n 's/^NOTARY_ISSUER_ID=//p' "$notary_meta")
  cd "$repo"
  step "Setting secrets on $(gh repo view --json nameWithOwner -q .nameWithOwner)"
  base64 -i "$p12" | gh secret set DEVELOPER_ID_P12
  gh secret set DEVELOPER_ID_P12_PASSWORD < "$p12_password"
  print -rn -- "$name" | gh secret set DEVELOPER_ID_NAME
  gh secret set NOTARY_KEY_P8 < "$notary_key"
  print -rn -- "$key_id" | gh secret set NOTARY_KEY_ID
  print -rn -- "$issuer" | gh secret set NOTARY_ISSUER_ID
  print -- "Done. scripts/tag-release.sh now builds, notarizes and publishes releases in CI."
}

case ${1:-status} in
  status) status ;;
  csr) make_csr ;;
  import) import_certificate "${2:-}" ;;
  notary) store_notary "${2:-}" "${3:-}" "${4:-}" ;;
  secrets) set_secrets ;;
  -h|--help|help) sed -n '2,24p' "$0" ;;
  *) die "unknown command: $1 (try --help)" ;;
esac
