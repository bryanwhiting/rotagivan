#!/bin/zsh
# Rehearse what a customer's Mac does with a Rota download, without touching
# /Applications or the running app.
#
#   scripts/test-install.sh                       the DMG at https://rotahud.com/download/latest
#   scripts/test-install.sh release/X-Y/Rota.dmg  a local DMG
#   scripts/test-install.sh --rounds 3 [dmg|url]  repeat (default 3)
#
# Each round: fetch or copy the DMG, mark it quarantined the way a browser
# does, check its SHA-256 against the latest.json beside it (or the live one),
# mount it, check the drag-to-Applications layout, copy Rota.app into a
# throw-away Applications folder, verify the code signature, then ask
# Gatekeeper (spctl) and the notarization ticket (stapler) what a first launch
# would do. The app is never launched: a second copy would fight the installed
# one for the same settings and Accessibility grant.
#
# Exit status: 0 when every round installs cleanly. Gatekeeper's verdict is
# reported, and only fails the run with --require-gatekeeper (use that once
# releases are Developer ID signed and notarized).
set -euo pipefail

rounds=3 require_gatekeeper=0 source=https://rotahud.com/download/latest
while (( $# )); do
  case $1 in
    --rounds) rounds=$2; shift ;;
    --require-gatekeeper) require_gatekeeper=1 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) source=$1 ;;
  esac
  shift
done

step() { print -P -- "%B==> $*%b"; }
ok() { print -- "  ok    $*"; }
bad() { print -- "  FAIL  $*"; failures+=("$*"); }
info() { print -- "  note  $*"; }
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
manifest_value() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))' "$1" "$2"; }

work=$(mktemp -d -t rota-install-test)
mount=""
cleanup() {
  [[ -n $mount ]] && hdiutil detach -quiet -force "$mount" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

failures=()
gatekeeper=unknown
for round in {1..$rounds}; do
  step "Round $round of $rounds"
  dir="$work/round-$round"
  mkdir -p "$dir/Downloads" "$dir/Applications"
  dmg="$dir/Downloads/Rota.dmg"
  manifest="$dir/latest.json"

  if [[ $source == http* ]]; then
    curl -sSfL -o "$dmg" "$source" || { bad "download $source"; continue; }
    curl -sSf -o "$manifest" "${source%/download/*}/latest.json" || rm -f "$manifest"
    ok "downloaded $(stat -f %z "$dmg") bytes from $source"
  else
    [[ -f $source ]] || { bad "no such file: $source"; break; }
    cp "$source" "$dmg"
    [[ -f ${source:h}/latest.json ]] && cp "${source:h}/latest.json" "$manifest"
    ok "copied ${source:t}"
  fi
  # What Safari or Chrome attach to a download; Gatekeeper only checks quarantined files.
  xattr -w com.apple.quarantine "0083;$(printf '%x' "$(date +%s)");Safari;$(uuidgen)" "$dmg"

  if [[ -f $manifest ]]; then
    expected=$(manifest_value "$manifest" sha256)
    if [[ $(sha "$dmg") == "$expected" ]]; then ok "SHA-256 matches latest.json"; else bad "SHA-256 differs from latest.json"; fi
  else
    info "no latest.json to compare the checksum with"
  fi

  mount="$dir/volume"
  mkdir "$mount"
  if ! hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mount" "$dmg"; then
    bad "the disk image does not mount"; mount=""; continue
  fi
  app=("$mount"/*.app(N))
  if (( ${#app} == 1 )); then ok "disk image holds ${app[1]:t}"; else bad "expected one app in the disk image, found ${#app}"; fi
  if [[ -L $mount/Applications && $(readlink "$mount/Applications") == /Applications ]]; then
    ok "Applications shortcut present"
  else
    bad "no Applications shortcut to drag onto"
  fi
  # scripts/make-dmg.sh: the window layout (.DS_Store) and its background.
  if [[ -f $mount/.DS_Store && -f $mount/.background.tiff ]]; then
    ok "drag-to-install window layout present"
  else
    bad "no drag-to-install window layout (.DS_Store and .background.tiff)"
  fi

  if (( ${#app} == 1 )); then
    installed="$dir/Applications/${app[1]:t}"
    # Finder's drag-copy keeps the quarantine attribute; ditto does the same.
    ditto "${app[1]}" "$installed"
    plist="$installed/Contents/Info.plist"
    version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$plist")
    build=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$plist")
    ok "installed copy is $(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$plist") $version ($build)"
    if [[ -f $manifest && ( $version != $(manifest_value "$manifest" version) || $build != $(manifest_value "$manifest" build) ) ]]; then
      bad "the app's version differs from latest.json"
    fi
    binary="$installed/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$plist")"
    if [[ -x $binary ]]; then ok "executable for $(lipo -archs "$binary")"; else bad "missing executable"; fi
    if codesign --verify --deep --strict "$installed" 2>"$dir/codesign.log"; then
      ok "code signature is intact"
    else
      bad "code signature: $(<"$dir/codesign.log")"
    fi
    authority=$(codesign -dvv "$installed" 2>&1 | sed -n 's/^Authority=//p' | head -1)
    team=$(codesign -dvv "$installed" 2>&1 | sed -n 's/^TeamIdentifier=//p')
    runtime=$(codesign -dvv "$installed" 2>&1 | grep -c 'flags=.*runtime' || true)
    info "signed by: ${authority:-nobody}; team: $team; hardened runtime: $( (( runtime )) && echo yes || echo no)"

    if spctl --assess --type execute "$installed" 2>"$dir/spctl.log"; then
      gatekeeper=accepts
      ok "Gatekeeper accepts the app ($(spctl --assess --type execute -vv "$installed" 2>&1 | sed -n 's/^source=//p'))"
    else
      gatekeeper=blocks
      info "Gatekeeper would block the first launch: $(tr '\n' ' ' <"$dir/spctl.log")"
    fi
    if xcrun stapler validate -q "$installed" 2>/dev/null; then ok "notarization ticket is stapled to the app"; else info "no notarization ticket stapled to the app"; fi
  fi
  if xcrun stapler validate -q "$dmg" 2>/dev/null; then ok "notarization ticket is stapled to the disk image"; else info "no notarization ticket stapled to the disk image"; fi

  hdiutil detach -quiet "$mount" && ok "ejected" || bad "could not eject"
  mount=""
done

print
if (( ${#failures} )); then
  print -u2 -- "test-install: ${#failures} problem(s):"
  printf '  %s\n' "${failures[@]}" >&2
  exit 1
fi
case $gatekeeper in
  accepts) print -- "test-install: $rounds clean installs. Gatekeeper opens the app without a warning." ;;
  *)
    print -- "test-install: $rounds clean installs, but Gatekeeper blocks the first launch"
    print -- "(the customer must use Open Anyway). Needs Developer ID + notarization: docs/developer-id.md"
    (( require_gatekeeper )) && exit 1
    ;;
esac
exit 0
