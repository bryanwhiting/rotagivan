#!/bin/zsh
# Cut a release: one command from a clean main to the new version running on
# this Mac.
#
#   scripts/tag-release.sh                      next patch version (1.1.250 -> 1.1.251), build + 1
#   scripts/tag-release.sh 1.2.0                explicit version, build + 1
#   scripts/tag-release.sh --notes "Faster HUD" --notes "Fix sync"
#                                               release notes (default: commit subjects since the last release)
#   scripts/tag-release.sh --notes-file notes.txt
#   scripts/tag-release.sh --skip-tests         skip zsh Rota/test.sh (it needs this Mac with Accessibility)
#   scripts/tag-release.sh --no-install         publish only; leave /Applications/Rota.app alone
#   scripts/tag-release.sh --local | --ci       force where it is built (default: CI once Developer ID is set up)
#
# Steps: tests; bump CFBundleShortVersionString/CFBundleVersion in Rota/Info.plist;
# commit "Release X (N)"; annotated tag vX whose body holds the notes; then
#   - CI (when the DEVELOPER_ID_* secrets exist, see docs/developer-id.md): push,
#     and follow .github/workflows/release.yml as it builds with Developer ID,
#     notarizes, publishes to rotahud.com and creates the GitHub release;
#   - local (until then; the development signing key cannot leave this Mac):
#     build and package first, push only if that worked, publish with
#     scripts/release.sh, rehearse the customer install, create the GitHub release.
# Finally scripts/install-release.sh updates this Mac's /Applications/Rota.app
# through the app's own updater.
set -euo pipefail

repo=${0:A:h:h}
plist=$repo/Rota/Info.plist
die() { print -u2 -- "tag-release: $*"; exit 1; }
step() { print -P -- "%B==> $*%b"; }

requested= skip_tests=0 install=1 where=auto notes_file=
notes=()
while (( $# )); do
  case $1 in
    --skip-tests) skip_tests=1 ;;
    --no-install) install=0 ;;
    --local) where=local ;;
    --ci) where=ci ;;
    --notes) (( $# >= 2 )) || die "--notes needs text"; notes+=("$2"); shift ;;
    --notes-file) (( $# >= 2 )) || die "--notes-file needs a path"; notes_file=$2; shift ;;
    -h|--help) sed -n '2,23p' "$0"; exit 0 ;;
    [0-9]*.[0-9]*.[0-9]*) requested=$1 ;;
    *) die "unknown argument: $1" ;;
  esac
  shift
done
[[ -z $notes_file || -f $notes_file ]] || die "no such notes file: $notes_file"

cd "$repo"
command -v gh >/dev/null && gh auth status >/dev/null 2>&1 || die "the GitHub CLI must be installed and logged in (gh auth login)"
branch=$(git rev-parse --abbrev-ref HEAD)
[[ $branch == main ]] || die "release from main (currently on $branch)"
# What goes into the app must be committed (scripts/release.sh also refuses a
# build whose inputs are dirty). Uncommitted work elsewhere, such as website/,
# is not part of the release and is left alone.
[[ -z $(git status --porcelain -- Rota YAML scripts) ]] \
  || die "Rota/, YAML/ or scripts/ have uncommitted changes; commit or stash them first"
if [[ -n $(git status --porcelain) ]]; then
  print -- "note: uncommitted changes outside the app are not part of this release:"
  git status --porcelain | sed 's/^/  /' | head -10
fi
step "Fetching origin"
git fetch --quiet origin main --tags
git merge-base --is-ancestor origin/main HEAD || die "main is behind origin/main; pull first"

if [[ $where == auto ]]; then
  if gh secret list --json name -q '.[].name' 2>/dev/null | grep -qx DEVELOPER_ID_P12; then where=ci; else where=local; fi
elif [[ $where == ci ]]; then
  gh secret list --json name -q '.[].name' | grep -qx DEVELOPER_ID_P12 \
    || die "--ci needs the Developer ID secrets on GitHub (scripts/developer-id-setup.sh secrets)"
fi

current=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$plist")
build=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$plist")
[[ $current =~ '^[0-9]+\.[0-9]+\.[0-9]+$' && $build =~ '^[0-9]+$' ]] || die "unexpected version/build in Info.plist: $current / $build"
if [[ -n $requested ]]; then
  version=$requested
else
  parts=(${(s:.:)current})
  version="${parts[1]}.${parts[2]}.$((parts[3] + 1))"
fi
next_build=$((build + 1))
tag="v$version"
git rev-parse -q --verify "refs/tags/$tag" >/dev/null && die "tag $tag already exists"
git ls-remote --exit-code --tags origin "refs/tags/$tag" >/dev/null 2>&1 && die "tag $tag already exists on origin"

# Notes: given, or the commit subjects since the previous release tag.
if [[ -n $notes_file ]]; then
  notes+=(${(f)"$(<"$notes_file")"})
elif (( ! ${#notes} )); then
  previous=$(git describe --tags --abbrev=0 --match 'v[0-9]*' HEAD 2>/dev/null || true)
  notes=(${(f)"$(git log --no-merges --format=%s ${previous:+$previous..}HEAD | grep -v '^Release [0-9]' | head -20)"})
fi
kept=()
for note in "${notes[@]}"; do
  if [[ $note == *[^[:space:]]* ]]; then kept+=("$note"); fi
done
notes=("${kept[@]}")
(( ${#notes} )) || notes=("Maintenance release.")

if (( ! skip_tests )); then
  step "Running the test suite (zsh Rota/test.sh)"
  zsh "$repo/Rota/test.sh"
fi

start=$(git rev-parse HEAD)
pushed=0
undo() {
  (( pushed )) && return
  print -u2 -- "tag-release: failed before anything was pushed; removing the local release commit and tag."
  git tag -d "$tag" >/dev/null 2>&1 || true
  # Only the version bump is undone; other uncommitted files are never touched.
  if [[ $(git rev-parse HEAD) != "$start" ]]; then git reset --quiet --soft "$start"; fi
  git restore --quiet --staged --worktree -- Rota/Info.plist 2>/dev/null || true
}
trap 'undo; exit 1' ZERR INT TERM

step "Releasing Rota $version (build $next_build), was $current ($build), built $([[ $where == ci ]] && print 'in CI' || print 'on this Mac')"
print -l -- "  - "${^notes}
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $next_build" "$plist"
git add "$plist"
git commit --quiet -m "Release $version ($next_build)" -- "$plist"
git tag -a "$tag" -F - <<EOF
Rota $version ($next_build)

$(print -l -- "- "${^notes})
EOF

push() {
  # The pre-push hook would rebuild what was just built (local) or what CI builds.
  ROTA_SKIP_HOOKS=1 git push --quiet origin main "$tag"
  pushed=1
  trap - ZERR INT TERM
  print -- "Pushed main and $tag."
}

if [[ $where == local ]]; then
  step "Building and packaging (nothing is pushed or published unless this succeeds)"
  zsh "$repo/scripts/release.sh" --no-publish
  push
  step "Publishing to rotahud.com"
  zsh "$repo/scripts/release.sh" --skip-build
  out="$repo/release/$version-$next_build"
  step "Rehearsing a customer install of the live download"
  zsh "$repo/scripts/test-install.sh" --rounds 1
  step "GitHub release"
  gh release create "$tag" --verify-tag --title "Rota $version" \
    --notes "$(print -l -- "- "${^notes}; print; print "Download: https://rotahud.com/download/latest")" \
    "$out"/Rota-*.dmg "$out"/Rota-*.zip "$out"/latest.json
else
  push
  step "Following the Release workflow"
  run=""
  for _ in {1..30}; do
    run=$(gh run list --workflow release.yml --branch "$tag" --limit 1 --json databaseId -q '.[0].databaseId' 2>/dev/null || true)
    [[ -n $run ]] && break
    sleep 2
  done
  [[ -n $run ]] || die "no Release run appeared for $tag; see https://github.com/bryanwhiting/rotagivan/actions"
  gh run watch "$run" --exit-status --interval 15 || die "the Release workflow failed: gh run view $run --log-failed"
fi

if (( install )); then
  step "Updating this Mac"
  zsh "$repo/scripts/install-release.sh"
fi
step "Released Rota $version ($next_build)"
