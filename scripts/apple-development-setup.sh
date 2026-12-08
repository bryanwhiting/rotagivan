#!/bin/zsh
# Sign Rota with an Apple-issued certificate using any Apple ID, no paid
# membership: Xcode signs you in and issues an "Apple Development" certificate.
# Builds signed with it carry your team ID, so macOS keeps Accessibility and
# the settings Keychain key across every update instead of asking again for
# each build. Apple does not notarize these builds; for downloads that open
# without a warning, see scripts/developer-id-setup.sh (paid membership).
# Walk-through: docs/developer-id.md.
#
#   scripts/apple-development-setup.sh status
#       What is in place and what is missing.
#   scripts/apple-development-setup.sh xcode [path/to/Xcode_16.4.xip]
#       Install Xcode from the archive downloaded from developer.apple.com
#       (opens that download when there is none in ~/Downloads). The archive
#       is deleted after a successful install unless --keep-archive is given.
#   scripts/apple-development-setup.sh certificate
#       Open Xcode, wait while you sign in and create the certificate
#       (Settings > Accounts > Manage Certificates > + > Apple Development),
#       then use it.
#   scripts/apple-development-setup.sh use ["Apple Development: Name (ID)"]
#       Sign builds with that identity (writes Rota/.signing/apple-development).
set -euo pipefail

repo=${0:A:h:h}
choice=$repo/Rota/.signing/apple-development
xcode_version=${ROTA_XCODE_VERSION:-16.4}   # the newest Xcode for macOS 15.3–15.5
xcode_app=/Applications/Xcode.app

die() { print -u2 -- "apple-development-setup: $*"; exit 1; }
step() { print -P -- "%B==> $*%b"; }
have() { print -- "  yes   $*"; }
missing() { print -- "  no    $*"; }

identities() { # one "Apple Development: …" name per line
  security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | sort -u
}
team_of() { # the certificate's OU: the team, not the person ID in the name
  local hash; hash=$(security find-identity -v -p codesigning | grep -F "\"$1\"" | head -1 | awk '{print $2}')
  security find-certificate -a -Z -c "$1" -p | awk -v h="$hash" '
      /^SHA-1 hash:/ { keep = ($3 == h) } keep && /BEGIN CERTIFICATE/,/END CERTIFICATE/ { print }' \
    | /usr/bin/openssl x509 -noout -subject -nameopt multiline | sed -n 's/^ *organizationalUnitName *= *//p'
}
free_gb() { df -g "$1" | awk 'NR == 2 { print $4 }'; }

status() {
  step "Apple Development signing"
  if [[ -d $xcode_app ]]; then
    have "Xcode $(defaults read "$xcode_app/Contents/Info" CFBundleShortVersionString) in /Applications"
  else
    missing "Xcode (run: xcode)"
  fi
  local name names; names=$(identities)
  if [[ -n $names ]]; then
    for name in ${(f)names}; do have "Keychain identity: $name (team $(team_of "$name"))"; done
  else
    missing "Apple Development identity in the login Keychain (run: certificate)"
  fi
  if [[ -f $choice ]]; then have "local builds sign with: $(<"$choice")"; else missing "Rota/.signing/apple-development (run: use)"; fi
  [[ -f $repo/Rota/.signing/developer-id ]] && print -- "  note  Rota/.signing/developer-id is set and takes precedence."
  return 0
}

install_xcode() {
  local keep=0 xip=
  for arg in "$@"; do
    case $arg in --keep-archive) keep=1 ;; *) xip=$arg ;; esac
  done
  [[ -d $xcode_app ]] && die "$xcode_app already exists ($(defaults read "$xcode_app/Contents/Info" CFBundleShortVersionString))."
  [[ -n $xip ]] || xip=$HOME/Downloads/Xcode_$xcode_version.xip
  if [[ ! -f $xip ]]; then
    open "https://developer.apple.com/services-account/download?path=/Developer_Tools/Xcode_$xcode_version/Xcode_$xcode_version.xip"
    die "download Xcode_$xcode_version.xip (sign in with your Apple ID; the download page just opened), then run this again"
  fi
  xip=${xip:A}
  step "Checking ${xip:t}"
  pkgutil --check-signature "$xip" | grep -q "Status: signed Apple Software" || die "${xip:t} is not signed by Apple"
  # The expanded app is about three times the archive; keep some room to spare.
  local need=$(( $(stat -f %z "$xip") * 3 / 1024 / 1024 / 1024 + 4 )) free
  free=$(free_gb "$HOME")
  (( free >= need )) || die "Xcode needs about $need GB free and there are $free GB. Clearing re-downloadable caches helps: npm cache clean --force, brew cleanup."
  local staging=$HOME/Library/Caches/rota-xcode-install
  rm -rf "$staging"; mkdir -p "$staging"
  step "Expanding (this takes several minutes)"
  (cd "$staging" && xip --expand "$xip")
  [[ -d $staging/Xcode.app ]] || die "the archive did not contain Xcode.app"
  mv "$staging/Xcode.app" "$xcode_app"
  rm -rf "$staging"
  codesign --verify "$xcode_app" 2>/dev/null || print -u2 -- "warning: $xcode_app did not verify; delete it and try again"
  (( keep )) || { rm -f "$xip"; print -- "Deleted ${xip:t} (pass --keep-archive to keep it)."; }
  step "Installed Xcode $(defaults read "$xcode_app/Contents/Info" CFBundleShortVersionString)"
  print -- "Next: scripts/apple-development-setup.sh certificate"
}

use_identity() {
  local name=${1:-} names; names=$(identities)
  local -a list; list=(${(f)names})
  if [[ -z $name ]]; then
    (( ${#list} )) || die "no Apple Development identity in the Keychain (run: certificate)"
    (( ${#list} == 1 )) || die "several identities; name one:"$'\n'"$names"
    name=$list[1]
  fi
  print -- "$names" | grep -qxF -- "$name" || die "not a valid Apple Development identity in the Keychain: $name"
  local team; team=$(team_of "$name")
  [[ $team =~ '^[A-Z0-9]{10}$' ]] || die "could not read the team of $name"
  mkdir -p "${choice:h}"
  print -r -- "$name" > "$choice"
  step "Builds now sign with $name (team $team)"
  print -- "The first build or release signed with it is a new signer for macOS: allow"
  print -- "Accessibility and Input Monitoring once more, and choose Always Allow when macOS"
  print -- "asks about Rota's Keychain item. Later builds of the same team keep both."
}

certificate() {
  if [[ -n $(identities) ]]; then use_identity; return; fi
  [[ -d $xcode_app ]] || die "install Xcode first (run: xcode)"
  open -a "$xcode_app"
  print -- "In Xcode:"
  print -- "  1. Accept the license and install the components if asked (macOS alone is enough)."
  print -- "  2. Xcode > Settings > Accounts > + > Apple ID, and sign in."
  print -- "  3. Select your team (\"Personal Team\" for a free account) > Manage Certificates…"
  print -- "     > + > Apple Development > Done."
  step "Waiting for the certificate (Ctrl-C to stop)"
  local i
  for i in {1..600}; do
    [[ -n $(identities) ]] && { use_identity; return; }
    sleep 2
  done
  die "no Apple Development certificate appeared after 20 minutes"
}

case ${1:-status} in
  status) status ;;
  xcode) shift; install_xcode "$@" ;;
  certificate) certificate ;;
  use) shift; use_identity "$@" ;;
  *) die "usage: ${0:t} status | xcode [archive] [--keep-archive] | certificate | use [identity]" ;;
esac
