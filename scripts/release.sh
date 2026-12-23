#!/bin/zsh
# Build, package and publish a Rota release to rotahud.com.
#
#   scripts/release.sh               build, package, upload, verify
#   scripts/release.sh --skip-build  package the existing Rota/build/Rota.app
#   scripts/release.sh --no-publish  package only (no upload)
#   scripts/release.sh --check release/<version>-<build>
#                                    check a finished package: files, sizes, SHA-256
#   scripts/release.sh --publish-only release/<version>-<build>
#                                    upload that package as it is, then verify; safe to repeat
#   scripts/release.sh --verify [release/<version>-<build>]
#                                    download what is live and check it (against the package, if given)
#   scripts/release.sh --allow-dirty permit a build made from uncommitted inputs
#   scripts/release.sh --allow-untagged publish a commit without its v<version> tag
#
# Output: release/<version>-<build>/Rota-<version>-<build>.{dmg,zip} and
# latest.json; the folder only appears once it is complete. Uploads go to
# the private R2 bucket served by the rotagivan-website Worker
# (/download/latest, /latest.json, /releases/*).
# latest.json is uploaded last so it never points at a missing file.
#
# Signing:
#   Without DEVELOPER_ID the app keeps build.sh's signature: the Apple
#   Development identity from Rota/.signing/apple-development (Xcode issues it
#   for any Apple ID; it cannot be notarized), else the persistent self-signed
#   "Rotagivan Development" identity. Gatekeeper blocks such downloads on first
#   launch (System Settings -> Privacy & Security -> Open Anyway is needed once).
#   DEVELOPER_ID="Developer ID Application: Name (TEAMID)" re-signs a copy with
#   hardened runtime + secure timestamp. Add notary credentials to also
#   notarize and staple: NOTARY_PROFILE=<keychain profile> (created with
#   `xcrun notarytool store-credentials`), or an App Store Connect API key as
#   NOTARY_KEY=<AuthKey.p8 path> NOTARY_KEY_ID=… NOTARY_ISSUER=… (what CI uses).
#   scripts/developer-id-setup.sh sets all of this up; see docs/developer-id.md.
#
# Credentials: Cloudflare values come from the environment or ~/.env through
# website/scripts/cloudflare.mjs; they are never printed.
set -euo pipefail

repo=${0:A:h:h}
skip_build=0 publish=1 allow_dirty=0 allow_untagged=0 action=package package=
while (( $# )); do
  arg=$1
  case $arg in
    --check|--publish-only) (( $# >= 2 )) || { echo "$arg needs a package folder" >&2; exit 2; }; action=${arg#--}; package=${2:A}; shift ;;
    --verify) action=verify; if [[ ${2:-} == [^-]* ]]; then package=${2:A}; shift; fi ;;
    --allow-untagged) allow_untagged=1 ;;
    --skip-build) skip_build=1 ;;
    --no-publish) publish=0 ;;
    --allow-dirty) allow_dirty=1 ;;
    -h|--help) sed -n '2,38p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
  shift
done

base_url=${RELEASE_BASE_URL:-https://rotahud.com}
bucket=${RELEASE_BUCKET:-rotagivan-releases}
app="$repo/Rota/build/Rota.app"
step() { print -P "%B==> $*%b"; }
die() { echo "release: $*" >&2; exit 1; }
plist_value() { /usr/libexec/PlistBuddy -c "Print :$1" "$app/Contents/Info.plist" 2>/dev/null || true; }

scratch=$(mktemp -d -t rota-release)
cleanup() { local code=$?; (( ZSH_SUBSHELL )) || rm -rf "$scratch"; exit $code; }
trap cleanup EXIT ZERR   # zsh 5.9 skips EXIT when set -e stops inside a function
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
size() { stat -f %z "$1"; }
field() { # manifest dotted.key
  python3 -I -c 'import json,sys
v=json.load(open(sys.argv[1]))
for k in sys.argv[2].split("."): v=(v or {}).get(k)
print("" if v is None else str(v).lower() if isinstance(v, bool) else v)' "$1" "$2"
}
# The Worker re-encodes latest.json, so manifests are compared as data.
same_json() { python3 -I -c 'import json,sys
a,b=(json.load(open(p)) for p in sys.argv[1:]); sys.exit(a != b)' "$1" "$2" 2>/dev/null; }
# fetch <url> <file>: 0 downloaded, 1 not there (404), 2 could not tell.
# Dropped connections and server errors are retried.
fetch() {
  local code
  code=$(curl -sSL --retry 4 --retry-all-errors --retry-delay "${ROTA_RETRY_DELAY:-2}" --connect-timeout 15 --speed-limit 1000 --speed-time 30 \
    -H 'Cache-Control: no-cache' -o "$2" -w '%{http_code}' "$1") || return 2
  [[ $code == 200 ]] && return 0
  rm -f "$2"
  [[ $code == 404 ]] && return 1
  return 2
}
# compare <version build> <version build>: prints newer, older or same.
compare() { python3 -I -c 'import sys
k=lambda s: [[int(n) for n in p.split(".")] for p in s.split()]
a,b=k(sys.argv[1]),k(sys.argv[2]); print("newer" if a>b else "older" if a<b else "same")' "$1" "$2"; }

check_package() { # folder
  local dir=$1 m="$1/latest.json" name kind file key
  [[ -f $m ]] || die "$dir is not a finished package (no latest.json)"
  name="Rota-$(field "$m" version)-$(field "$m" build)"
  for kind in dmg zip; do
    file="$dir/$name.$kind"; key=; [[ $kind == zip ]] && key=zip.
    [[ -f $file ]] || die "missing $file"
    [[ $(size "$file") == "$(field "$m" ${key}size)" && $(sha "$file") == "$(field "$m" ${key}sha256)" ]] \
      || die "${file:t} does not match its latest.json; package it again"
    [[ $(field "$m" ${key}url) == "${base_url%/}/releases/$name.$kind" ]] || die "latest.json has an unexpected URL for ${file:t}"
  done
}

# Fetch what customers get and check every byte of it.
verify_live() { # [package folder]
  local dir=${1:-} live="$scratch/live.json" file="$scratch/download" name kind key n attempts=${ROTA_VERIFY_ATTEMPTS:-12}
  for (( n = 1; ; n++ )); do
    if fetch "$base_url/latest.json" "$live" && { [[ -z $dir ]] || same_json "$live" "$dir/latest.json"; }; then break; fi
    (( n < attempts )) || die "$base_url/latest.json is not the expected release (after $n tries)"
    sleep "${ROTA_RETRY_DELAY:-5}"
  done
  name="Rota-$(field "$live" version)-$(field "$live" build)"
  for kind in dmg zip; do
    key=; [[ $kind == zip ]] && key=zip.
    fetch "$(field "$live" ${key}url)" "$file" || die "cannot download $(field "$live" ${key}url)"
    [[ $(sha "$file") == "$(field "$live" ${key}sha256)" ]] || die "the live $name.$kind does not match latest.json"
  done
  # The website's button must lead to the same disk image.
  fetch "$base_url/download/latest" "$file" || die "cannot download $base_url/download/latest"
  [[ $(sha "$file") == "$(field "$live" sha256)" ]] || die "$base_url/download/latest is not $name.dmg"
  rm -f "$file"
  echo "Live: $name (dmg, zip and download page match latest.json)"
}

publish_package() { # folder
  local dir=$1 m="$1/latest.json" live="$scratch/published.json" name version build commit tag state order
  check_package "$dir"
  version=$(field "$m" version) build=$(field "$m" build) commit=$(field "$m" commit)
  name="Rota-$version-$build" tag="v$version"
  [[ $(field "$m" signing) != developer-id || $(field "$m" notarized) == true ]] \
    || die "refusing to publish a Developer ID build that is not notarized (set up the notary key: scripts/developer-id-setup.sh notary)"
  if (( ! allow_untagged )); then
    [[ -n $commit && $(git -C "$repo" rev-parse -q --verify "refs/tags/$tag^{commit}" || true) == "$commit" ]] \
      || die "$name was built from ${commit:0:9}, which is not tag $tag; release with scripts/tag-release.sh (or pass --allow-untagged)"
  fi

  # Never move customers backwards, and never change a version they may have.
  state=0; fetch "$base_url/latest.json" "$live" || state=$?
  (( state != 2 )) || die "cannot reach $base_url/latest.json, so nothing was uploaded"
  if (( state == 0 )); then
    if same_json "$live" "$m"; then
      echo "$name is already published."
      verify_live "$dir"
      return 0
    fi
    order=$(compare "$version $build" "$(field "$live" version) $(field "$live" build)")
    [[ $order != older ]] || die "$(field "$live" version) ($(field "$live" build)) is already published and is newer than $version ($build)"
    [[ $order != same ]] || die "$version ($build) is already published from a different package; release a new version instead"
  fi
  step "Uploading $name to R2 bucket $bucket"
  [[ -d $repo/website/node_modules ]] || (cd "$repo/website" && npm ci)
  put "releases/$name.dmg" "$dir/$name.dmg" application/x-apple-diskimage "public, max-age=31536000, immutable"
  put "releases/$name.zip" "$dir/$name.zip" application/zip "public, max-age=31536000, immutable"
  put "releases/$name.json" "$m" application/json "public, max-age=31536000, immutable"
  put "latest.json" "$m" application/json "public, max-age=60, must-revalidate"

  step "Verifying the live download"
  verify_live "$dir"
  step "Published $name: sha256 $(field "$m" sha256)"
}

wrangler() { (cd "$repo/website" && node scripts/cloudflare.mjs "$@"); }
put() { # key file content-type cache-control; skips a file that already arrived
  local tmp="$scratch/existing" try
  if [[ $1 == releases/* ]] && fetch "$base_url/$1" "$tmp" && cmp -s "$tmp" "$2"; then
    echo "already there $1"; return 0
  fi
  for try in 1 2 3; do
    if wrangler r2 object put "$bucket/$1" --file "$2" --content-type "$3" --cache-control "$4" --remote >/dev/null; then
      echo "uploaded $1"; return 0
    fi
    (( try < 3 )) && { echo "upload of $1 failed; trying again" >&2; sleep "${ROTA_RETRY_DELAY:-5}"; }
  done
  die "could not upload $1. Customers still get the previous release; run this again to continue."
}

case $action in
  check) check_package "$package"; echo "Package ok: $package"; exit 0 ;;
  verify) verify_live "$package"; exit 0 ;;
  publish-only) publish_package "$package"; exit 0 ;;
esac

if (( ! skip_build )); then
  step "Building with Rota/build.sh"
  "$repo/Rota/build.sh"
fi
[[ -d $app ]] || die "missing $app (run without --skip-build)"

version=$(plist_value CFBundleShortVersionString)
build=$(plist_value CFBundleVersion)
minimum_os=$(plist_value LSMinimumSystemVersion)
commit=$(plist_value RotaGitCommit)
dirty=$(plist_value RotaGitDirty)
[[ $version =~ '^[0-9]+\.[0-9]+\.[0-9]+$' && $build =~ '^[0-9]+(\.[0-9]+){0,2}$' ]] || die "invalid version/build: '$version' '$build'"
if [[ $dirty != false ]] && (( ! allow_dirty )); then
  print -u2 -- "$(python3 -I -c 'import json,sys; print("Uncommitted:", ", ".join(json.load(open(sys.argv[1])).get("changedInputs", [])))' \
    "$app/Contents/Resources/BuildProvenance.json" 2>/dev/null || true)"
  die "the app was built from uncommitted inputs (RotaGitDirty=$dirty). Commit first or pass --allow-dirty."
fi
architectures=($(lipo -archs "$app/Contents/MacOS/Rota"))
name="Rota-$version-$build"
final="$repo/release/$version-$build"
# Assembled aside and renamed at the end, so a folder at $final is complete.
out="$repo/release/.partial-$version-$build"
step "Packaging $name (${architectures[*]})"
rm -rf "$out"
mkdir -p "$out/stage"
staged="$out/stage/Rota.app"
ditto "$app" "$staged"

# Once scripts/developer-id-setup.sh has set up Developer ID on this Mac, local
# releases use it (and its notary profile) without extra environment.
if [[ -z ${DEVELOPER_ID:-} && -f $repo/Rota/.signing/developer-id ]]; then
  DEVELOPER_ID=$(<"$repo/Rota/.signing/developer-id")
fi
if [[ -n ${DEVELOPER_ID:-} && -z ${NOTARY_PROFILE:-} && -z ${NOTARY_KEY:-} ]] \
  && xcrun notarytool history --keychain-profile rota-notary >/dev/null 2>&1; then
  NOTARY_PROFILE=rota-notary
fi

signing=development notarized=false
notary_auth=()
if [[ -n ${NOTARY_PROFILE:-} ]]; then
  notary_auth=(--keychain-profile "$NOTARY_PROFILE")
elif [[ -n ${NOTARY_KEY:-} ]]; then
  [[ -f $NOTARY_KEY ]] || die "NOTARY_KEY is not a file: $NOTARY_KEY"
  notary_auth=(--key "$NOTARY_KEY" --key-id "${NOTARY_KEY_ID:?set NOTARY_KEY_ID}" --issuer "${NOTARY_ISSUER:?set NOTARY_ISSUER}")
fi
if (( ${#notary_auth} )) && [[ -z ${DEVELOPER_ID:-} ]]; then
  die "notary credentials are set but DEVELOPER_ID is not; Apple only notarizes Developer ID signed code"
fi
notarize() {
  local log="$out/notary-${1:t}.log" id
  xcrun notarytool submit "$1" "${notary_auth[@]}" --wait --timeout 30m | tee "$log"
  if ! grep -q "status: Accepted" "$log"; then
    # Apple's log names each rejected file and why (unsigned code, no hardened runtime, ...).
    id=$(sed -n 's/^ *id: //p' "$log" | head -1)
    [[ -n $id ]] && xcrun notarytool log "$id" "${notary_auth[@]}" >&2 || true
    die "notarization of ${1:t} was not accepted (see $log)"
  fi
}
if [[ -n ${DEVELOPER_ID:-} ]]; then
  step "Signing with Developer ID"
  security find-identity -v -p codesigning | grep -Fq "$DEVELOPER_ID" || die "Developer ID identity not found in Keychain: $DEVELOPER_ID"
  codesign --force --timestamp --options runtime --sign "$DEVELOPER_ID" "$staged/Contents/Resources/librota_search.dylib"
  codesign --force --timestamp --options runtime --identifier local.rota.mcp --sign "$DEVELOPER_ID" "$staged/Contents/MacOS/rota-mcp"
  codesign --force --timestamp --options runtime --entitlements "$repo/Rota/Release.entitlements" \
    --sign "$DEVELOPER_ID" "$staged"
  signing=developer-id
  if (( ${#notary_auth} )); then
    step "Notarizing the app"
    ditto -c -k --keepParent "$staged" "$out/notarize-app.zip"
    notarize "$out/notarize-app.zip"
    xcrun stapler staple "$staged"
    rm -f "$out/notarize-app.zip"
    spctl --assess --type execute -vv "$staged"
  fi
fi
codesign --verify --deep --strict "$staged"
# How the published copy is signed, and by which team ("" when self-signed):
# the in-app updater compares both with the running copy before replacing it.
signature=$(codesign -dvv "$staged" 2>&1)
[[ $signing == development && $signature == *$'\n'"Authority=Apple Development: "* ]] && signing=apple-development
team=$(print -r -- "$signature" | sed -n 's/^TeamIdentifier=//p')
[[ $team == "not set" ]] && team=

zip="$out/$name.zip"
dmg="$out/$name.dmg"
ditto -c -k --sequesterRsrc --keepParent "$staged" "$zip"
# The drag-to-install window: Rota, an arrow, and Applications.
"$repo/scripts/make-dmg.sh" "$staged" "$dmg" "Rota $version"
if [[ $signing == developer-id ]]; then
  codesign --force --timestamp --sign "$DEVELOPER_ID" "$dmg"
  if (( ${#notary_auth} )); then
    step "Notarizing the disk image"
    notarize "$dmg"
    xcrun stapler staple "$dmg"
    spctl --assess --type open --context context:primary-signature -v "$dmg"
    notarized=true
  fi
fi
rm -rf "$out/stage"

# Release notes: RELEASE_NOTES_FILE, else the body of the annotated v* tag on
# the built commit (scripts/tag-release.sh writes one line per note).
notes=""
if [[ -n ${RELEASE_NOTES_FILE:-} ]]; then
  notes=$(<"$RELEASE_NOTES_FILE")
elif [[ -n $commit ]]; then
  release_tag=$(git -C "$repo" tag --points-at "$commit" --list 'v[0-9]*' | head -1)
  [[ -n $release_tag ]] && notes=$(git -C "$repo" tag -l --format='%(contents:body)' "$release_tag")
fi

dmg_sha=$(sha "$dmg") zip_sha=$(sha "$zip")
DMG_SHA=$dmg_sha ZIP_SHA=$zip_sha DMG_SIZE=$(size "$dmg") ZIP_SIZE=$(size "$zip") \
VERSION=$version BUILD=$build MINIMUM_OS=$minimum_os COMMIT=$commit NAME=$name BASE=$base_url \
ARCHS="${architectures[*]}" SIGNING=$signing TEAM=$team NOTARIZED=$notarized NOTES=$notes \
python3 - "$out/latest.json" <<'PY'
import datetime, json, os, sys
e = os.environ
base = e["BASE"].rstrip("/")
manifest = {
    "version": e["VERSION"],
    "build": e["BUILD"],
    "url": f"{base}/releases/{e['NAME']}.dmg",
    "sha256": e["DMG_SHA"],
    "size": int(e["DMG_SIZE"]),
    "minimumOS": e["MINIMUM_OS"] or None,
    "architectures": e["ARCHS"].split(),
    "zip": {"url": f"{base}/releases/{e['NAME']}.zip", "sha256": e["ZIP_SHA"], "size": int(e["ZIP_SIZE"])},
    "commit": e["COMMIT"] or None,
    "signing": e["SIGNING"],
    "team": e["TEAM"] or None,
    "notarized": e["NOTARIZED"] == "true",
    "notes": [line.strip().lstrip("-*• ").strip() for line in e.get("NOTES", "").splitlines()
              if line.strip().lstrip("-*• ").strip() and not line.startswith("-----BEGIN")][:40],
    "publishedAt": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
}
with open(sys.argv[1], "w") as f:
    json.dump(manifest, f, indent=2)
    f.write("\n")
PY
cat "$out/latest.json"

if [[ $signing == development || $signing == apple-development ]]; then
  echo "note: signed with a $signing identity, not Developer ID; Gatekeeper will block the first launch of downloaded copies." >&2
elif [[ $notarized == false ]]; then
  echo "note: Developer ID signed but not notarized (no notary credentials); Gatekeeper will still block downloaded copies." >&2
fi
check_package "$out"
rm -rf "$final"
mv "$out" "$final"
(( publish )) || { step "Packaged (not published): $final"; exit 0; }
publish_package "$final"
