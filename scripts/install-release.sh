#!/bin/zsh
# Put the newest published release (https://rotahud.com/latest.json) into
# /Applications/Rota.app on this Mac: the copy you run day to day is always a
# release, never a build of your working tree (that is scripts/dev.sh).
#
#   scripts/install-release.sh           update through Rota's own updater, else install directly
#   scripts/install-release.sh --direct  skip the in-app updater
#   scripts/install-release.sh --check   report installed vs published, change nothing
#
# When a running Rota (1.1.250 or later) is installed, the script asks it to
# update itself (DistributedNotification local.rota.checkForUpdates) and waits:
# that exercises the same download, checksum and signature checks every user
# gets. Otherwise, or if that does not finish in time, it does the same checks
# itself: download the zip, SHA-256 against latest.json, bundle identifier and
# version, a valid signature, then quit Rota, swap the bundle (the old one is
# kept until the copy succeeds) and reopen it.
#
# Accessibility and Input Monitoring grants carry over when the new copy is
# signed like the installed one. When the signer changes (the one-time move to
# an Apple Development or Developer ID certificate) the app's updater would
# refuse the release, so the script installs it directly and says so: macOS
# will ask for those grants again.
set -euo pipefail

manifest_url=${ROTA_MANIFEST_URL:-https://rotahud.com/latest.json}
installed=/Applications/Rota.app
pattern='(^|/)Rota[.]app/Contents/MacOS/Rota([[:space:]]|$)'
mode=auto
for arg in "$@"; do
  case $arg in
    --direct) mode=direct ;;
    --check) mode=check ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) print -u2 -- "install-release: unknown argument: $arg"; exit 2 ;;
  esac
done

step() { print -P -- "%B==> $*%b"; }
die() { print -u2 -- "install-release: $*"; exit 1; }
plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null || true; }
# newer A B: exit 0 when version/build A is newer than B ("1.1.250 252").
newer() { python3 -I -c '
import sys
def key(s):
    v, _, b = s.partition(" ")
    n = lambda t: [int("".join(c for c in p if c.isdigit()) or 0) for p in t.split(".")]
    return (n(v), n(b or "0"))
sys.exit(0 if key(sys.argv[1]) > key(sys.argv[2]) else 1)' "$1" "$2"; }
running_installed() { /usr/bin/pgrep -f "^$installed/Contents/MacOS/Rota" >/dev/null; }

work=$(mktemp -d -t rota-install-release)
trap 'rm -rf "$work"' EXIT
curl -sSf -H 'Cache-Control: no-cache' -o "$work/latest.json" "$manifest_url" || die "cannot fetch $manifest_url"
field() { python3 -I -c 'import json,sys; m=json.load(open(sys.argv[1])); v=m
for k in sys.argv[2].split("."): v=(v or {}).get(k)
print("" if v is None else v)' "$work/latest.json" "$1"; }
version=$(field version) build=$(field build) zip_url=$(field zip.url) zip_sha=$(field zip.sha256) signing=$(field signing) team=$(field team)
[[ -n $version && -n $build && -n $zip_url && ${#zip_sha} == 64 ]] || die "latest.json has no installable zip"
[[ $zip_url == https://* ]] || die "refusing a non-HTTPS download: $zip_url"

have_version=$(plist "$installed" CFBundleShortVersionString) have_build=$(plist "$installed" CFBundleVersion)
print -- "Published: Rota $version ($build), signing: ${signing:-unknown}"
if [[ -n $have_version ]]; then print -- "Installed: Rota $have_version ($have_build) at $installed"; else print -- "Installed: none at $installed"; fi
if [[ -n $have_version ]] && ! newer "$version $build" "$have_version $have_build"; then
  print -- "Already up to date."
  if [[ $mode != check ]] && ! running_installed; then /usr/bin/open "$installed"; print -- "Opened $installed"; fi
  exit 0
fi
[[ $mode == check ]] && { print -- "An update is available (not installed: --check)."; exit 0; }

wait_for_install() { # seconds
  local deadline=$((SECONDS + $1))
  while (( SECONDS < deadline )); do
    if [[ $(plist "$installed" CFBundleShortVersionString) == "$version" && $(plist "$installed" CFBundleVersion) == "$build" ]] && running_installed; then
      return 0
    fi
    /bin/sleep 1
  done
  return 1
}

# How the installed copy is signed, in latest.json's terms ("development" is the
# self-signed identity). The app only installs releases signed like itself.
installed_signature=$(/usr/bin/codesign -dvv "$installed" 2>&1 || true)
case $installed_signature in
  *$'\n'"Authority=Developer ID Application: "*) have_signing=developer-id ;;
  *$'\n'"Authority=Apple Development: "*) have_signing=apple-development ;;
  *) have_signing=development ;;
esac
have_team=$(print -r -- "$installed_signature" | sed -n 's/^TeamIdentifier=//p')
[[ $have_team == "not set" ]] && have_team=
if [[ $mode == auto && -n $have_version && ( ${signing:-development} != "$have_signing" || $team != "$have_team" ) ]]; then
  print -- "This release changes Rota's signer ($have_signing${have_team:+, team $have_team} -> ${signing:-development}${team:+, team $team}); installing directly."
  mode=direct
fi

# 1. Ask the running app to update itself (Rota 1.1.250 and later listen for this).
if [[ $mode == auto && -n $have_version ]] && running_installed && newer "$have_version 999999" "1.1.249 999999"; then
  step "Asking the running Rota to install $version ($build) with its updater"
  last_check() { /usr/bin/defaults read local.rota update.lastCheck 2>/dev/null || true; }
  checked_before=$(last_check)
  /usr/bin/osascript -l JavaScript -e 'ObjC.import("Foundation");
    $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
      "local.rota.checkForUpdates", $(), $({ install: "1" }), true)' >/dev/null
  # Every check records update.lastCheck once it has fetched latest.json. No
  # change within 20 s means the app is not listening (for example, it is
  # waiting at a Keychain prompt), so do not wait out the full install timeout.
  responded=0
  for _ in {1..20}; do [[ $(last_check) != "$checked_before" ]] && { responded=1; break; }; /bin/sleep 1; done
  if (( responded )) && wait_for_install 180; then
    print -- "Rota's in-app updater installed and reopened $version ($build)."
    mode=done
  elif (( responded )); then
    print -- "The app checked but did not finish updating within 3 minutes (an alert may be waiting in Rota); installing directly."
  else
    print -- "The running Rota did not respond (it may be waiting at a prompt); installing directly."
  fi
fi

# 2. Direct install, with the same checks the app makes.
if [[ $mode != done ]]; then
  step "Downloading $zip_url"
  curl -sSfL -o "$work/Rota.zip" "$zip_url"
  [[ $(shasum -a 256 "$work/Rota.zip" | cut -d' ' -f1) == "${(L)zip_sha}" ]] || die "the download does not match the published SHA-256"
  /usr/bin/ditto -x -k "$work/Rota.zip" "$work/unpacked"
  apps=("$work"/unpacked/*.app(N))
  (( ${#apps} == 1 )) || die "the archive does not contain exactly one app"
  new=$apps[1]
  [[ $(plist "$new" CFBundleIdentifier) == local.rota ]] || die "the download is not Rota (local.rota)"
  [[ $(plist "$new" CFBundleShortVersionString) == "$version" && $(plist "$new" CFBundleVersion) == "$build" ]] \
    || die "the download is $(plist "$new" CFBundleShortVersionString) ($(plist "$new" CFBundleVersion)), not $version ($build)"
  /usr/bin/codesign --verify --deep --strict -R '=identifier "local.rota"' "$new" || die "the download's signature is invalid"
  if [[ -d $installed ]]; then
    current_requirement=$(/usr/bin/codesign -d -r- "$installed" 2>/dev/null | sed -n 's/^designated => //p')
    if [[ -n $current_requirement ]] && ! /usr/bin/codesign --verify -R "=$current_requirement" "$new" 2>/dev/null; then
      print -- "note: this release is signed by a different identity than the installed copy (signing: ${signing:-unknown})."
      print -- "      macOS will ask you to allow Accessibility and Input Monitoring for Rota once more."
      signer_changed=1
    fi
  fi
  [[ -w ${installed:h} ]] || die "${installed:h} is not writable"

  if /usr/bin/pgrep -f "$pattern" >/dev/null; then
    step "Quitting Rota (settings are saved as they change)"
    /usr/bin/osascript -e 'tell application id "local.rota" to quit' >/dev/null 2>&1 || true
    for _ in {1..80}; do /usr/bin/pgrep -f "$pattern" >/dev/null || break; /bin/sleep 0.25; done
    if /usr/bin/pgrep -f "$pattern" >/dev/null; then
      /usr/bin/pkill -TERM -f "$pattern" || true
      for _ in {1..20}; do /usr/bin/pgrep -f "$pattern" >/dev/null || break; /bin/sleep 0.25; done
    fi
    /usr/bin/pgrep -f "$pattern" >/dev/null && die "Rota is still running; quit it and retry. Nothing was changed."
  fi
  step "Installing Rota $version ($build)"
  previous=""
  if [[ -d $installed ]]; then previous="$installed.previous.$$"; /bin/mv "$installed" "$previous"; fi
  if /usr/bin/ditto "$new" "$installed"; then
    [[ -n $previous ]] && /bin/rm -rf "$previous"
  else
    /bin/rm -rf "$installed"; [[ -n $previous ]] && /bin/mv "$previous" "$installed"
    die "copying the new app failed; the previous copy was restored"
  fi
  /usr/bin/open "$installed"
  for _ in {1..40}; do running_installed && break; /bin/sleep 0.25; done
  if [[ -n ${signer_changed:-} ]]; then
    /usr/bin/open 'x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility'
    print -- "Turn on /Applications/Rota.app in Accessibility (and Input Monitoring if asked)."
  fi
fi

step "Installed"
print -- "Bundle:  $installed: $(plist "$installed" CFBundleShortVersionString) ($(plist "$installed" CFBundleVersion)), commit $(plist "$installed" RotaGitCommit | cut -c1-9)"
print -- "Running: $(/usr/bin/pgrep -fl "^$installed/Contents/MacOS/Rota" | head -1 || echo 'not running')"
/usr/bin/codesign -dvv "$installed" 2>&1 | grep -E '^(Authority|TeamIdentifier)=' | head -2 | sed 's/^/Signed:  /'
if [[ $signing == development ]]; then
  print -- "note: a development-signed update cannot read Rota's Keychain key silently (macOS ties it to each"
  print -- "      build's code hash). When macOS asks about \"local.rota.settings.v1\", enter your login password"
  print -- "      and choose Always Allow. Releases signed with an Apple certificate do not ask (docs/developer-id.md)."
elif [[ -n ${signer_changed:-} ]]; then
  print -- "note: macOS asks once about \"local.rota.settings.v1\" for the new signer: enter your login password and"
  print -- "      choose Always Allow. Later releases from team ${team:-?} read it without asking."
fi
