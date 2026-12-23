#!/bin/zsh
# Cut a release: one command from a clean main to the new version running on
# this Mac.
#
#   scripts/tag-release.sh --notes "Faster HUD" --notes "Fix sync"
#                                    next patch version (1.1.250 -> 1.1.251), build + 1
#                                    (no --notes: commit subjects since the last release)
#   scripts/tag-release.sh 1.2.0     explicit version, build + 1
#   scripts/tag-release.sh --dry-run test, build, sign, package and rehearse the install of
#                                    what would be released; commit, push, upload and install nothing
#   scripts/tag-release.sh --preflight  only the checks before a release (seconds)
#   scripts/tag-release.sh --resume  finish a release that stopped partway
#   scripts/tag-release.sh --status  what is tagged, published and installed
#
#   --notes-file notes.txt    one note per line
#   --skip-tests              skip the test suite
#   --rerun-tests             run it even if it already passed on these exact sources
#   --no-install              publish only; leave /Applications/Rota.app alone
#   --local | --ci            force where it is built (default: CI once Developer ID is set up)
#
# Steps: preflight; tests; bump the version in Rota/Info.plist, commit
# "Release X (N)" and tag vX (its body holds the notes); then
#   - local (the signing key cannot leave this Mac): build and package, push,
#     publish that package, rehearse the customer install, GitHub release;
#   - CI (when the DEVELOPER_ID_* secrets exist, see docs/developer-id.md):
#     push, and follow .github/workflows/release.yml doing the same.
# Finally scripts/install-release.sh updates this Mac's /Applications/Rota.app
# through the app's own updater.
#
# Every step after the tag looks at what is already done, so --resume repeats
# nothing. A failure before the package is ready removes the commit and tag.
set -euo pipefail
zmodload zsh/datetime

repo=${0:A:h:h}
plist=$repo/Rota/Info.plist
base_url=${RELEASE_BASE_URL:-https://rotahud.com}
die() { print -u2 -- "tag-release: $*"; exit 1; }

requested= action=release run_tests=1 rerun_tests=0 install=1 where=auto notes_file=
notes=()
while (( $# )); do
  case $1 in
    --dry-run|--preflight|--resume|--status)
      [[ $action == release ]] || die "use one of --dry-run, --preflight, --resume and --status"
      action=${1#--} ;;
    --skip-tests) run_tests=0 ;;
    --rerun-tests) rerun_tests=1 ;;
    --no-install) install=0 ;;
    --local) where=local ;;
    --ci) where=ci ;;
    --notes) (( $# >= 2 )) || die "--notes needs text"; notes+=("$2"); shift ;;
    --notes-file) (( $# >= 2 )) || die "--notes-file needs a path"; notes_file=$2; shift ;;
    -h|--help) sed -n '2,32p' "$0"; exit 0 ;;
    *) [[ $1 =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || die "unknown argument: $1"; requested=$1 ;;
  esac
  shift
done
[[ -z $notes_file || -f $notes_file ]] || die "no such notes file: $notes_file"
[[ -z $notes_file ]] || notes+=(${(f)"$(<"$notes_file")"})
cd "$repo"

scratch=$(mktemp -d -t rota-tag-release)
worktree= lock= phase=none
version= next_build= tag= timings=
main_checkout=${$(git rev-parse --path-format=absolute --git-common-dir):h}

# --- Steps and their times ---------------------------------------------------

step_name= step_started=0 script_started=$EPOCHREALTIME
duration() { local s=${$(( $1 + 0.5 ))%.*}; (( s >= 60 )) && print -- "$((s / 60))m $((s % 60))s" || print -- "${s}s"; }
end_step() { # result
  [[ -n $step_name ]] || return 0
  print -r -- "$step_name"$'\t'"$(( EPOCHREALTIME - step_started ))"$'\t'"$1" >> "${timings:-$scratch/timings}"
  step_name=
}
step() { end_step ok; step_name=$1 step_started=$EPOCHREALTIME; print -P -- "%B==> ${1//\%/%%}%b"; }
print_times() {
  local file=${timings:-$scratch/timings} name seconds result total=0
  [[ -s $file ]] || return 0
  print -- "Time"
  while IFS=$'\t' read -r name seconds result; do
    total=$(( total + seconds ))
    printf '  %-42s %8s%s\n' "$name" "$(duration $seconds)" "$([[ $result == ok ]] || print -- "  $result")"
  done < "$file"
  printf '  %-42s %8s\n' "Total" "$(duration $total)"
}

undo() {
  git tag -d "$tag" >/dev/null 2>&1 || true
  # Only the version bump is undone; other uncommitted files are never touched.
  if [[ $(git rev-parse HEAD) != "$start" ]]; then git reset --quiet --soft "$start"; fi
  git restore --quiet --staged --worktree --source="$start" -- Rota/Info.plist || true
  print -u2 -- "tag-release: nothing was pushed or published; the local release commit and tag were removed."
}
on_exit() {
  local code=$?
  if (( ZSH_SUBSHELL )); then exit $code; fi
  if (( exiting )); then return; fi
  exiting=1; trap '' INT TERM; set +e
  if (( code )); then
    end_step FAILED
    case $phase in
      tagging) undo ;;
      resumable)
        print -u2 -- "tag-release: $tag is not finished. Fix the problem above, then: scripts/tag-release.sh --resume"
        (( install )) || print -u2 -- "             (add --no-install again)" ;;
    esac
    [[ $action == release || $action == dry-run || $action == resume ]] && print_times >&2
  fi
  [[ -n $worktree ]] && git worktree remove --force "$worktree" 2>/dev/null
  [[ -n $lock ]] && rm -rf "$lock"
  rm -rf "$scratch"
  exit $code
}
# zsh 5.9 skips the EXIT trap when set -e stops the script inside a function,
# so ZERR runs the same cleanup.
exiting=0
trap on_exit EXIT ZERR
trap 'exit 130' INT
trap 'exit 143' TERM

take_lock() {
  local folder=$(git rev-parse --path-format=absolute --git-common-dir)/rota-release.lock pid
  if ! mkdir "$folder" 2>/dev/null; then
    pid=$(cat "$folder/pid" 2>/dev/null || true)
    if [[ -z $pid ]] || kill -0 "$pid" 2>/dev/null; then
      die "another release is running (process ${pid:-unknown}; if that is wrong, delete $folder)"
    fi
    print -- "note: taking over from a release that was cut off (process $pid)."
  fi
  print -- $$ > "$folder/pid"
  lock=$folder
}

# --- What is true right now --------------------------------------------------

plist_value() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }
json() { python3 -I -c 'import json,sys
v=json.load(open(sys.argv[1]))
for k in sys.argv[2].split("."): v=(v or {}).get(k)
print("" if v is None else v)' "$1" "$2"; }
newer() { python3 -I -c 'import sys
k=lambda s: [[int(n) for n in p.split(".")] for p in s.split()]
sys.exit(not k(sys.argv[1]) > k(sys.argv[2]))' "$1" "$2"; }
live=$scratch/live.json
fetch_live() { rm -f "$live"; curl -sSf --retry 3 --retry-all-errors --connect-timeout 10 --max-time 60 -H 'Cache-Control: no-cache' -o "$live" "$base_url/latest.json"; }
is_live() { fetch_live && [[ $(json "$live" commit) == "$commit" && $(json "$live" version) == "$version" ]]; }
remote_tag() { git ls-remote --exit-code --tags origin "refs/tags/$1" 2>/dev/null; }
tag_pushed() { [[ $(remote_tag "$tag" | cut -f1) == "$(git rev-parse "refs/tags/$tag")" ]]; }
have_package() { [[ -f $package/latest.json && $(json "$package/latest.json" commit) == "$commit" ]] && zsh "$repo/scripts/release.sh" --check "$package" >/dev/null 2>&1; }

choose_where() {
  secrets=$(gh secret list --json name -q '.[].name' 2>/dev/null || true)
  [[ $where == auto ]] || return 0
  if print -r -- "$secrets" | grep -qx DEVELOPER_ID_P12; then where=ci; else where=local; fi
}

summary() { # exit status 1 when something is not finished
  local ok=0 out
  print; print -P -- "%BRota $version ($next_build)%b"
  if tag_pushed; then print -- "  Tag        $tag at ${commit:0:9}, pushed"
  else print -- "  Tag        $tag at ${commit:0:9}, NOT PUSHED"; ok=1; fi
  if is_live; then print -- "  Published  yes: $base_url/download/latest ($(json "$live" signing), notarized: $(json "$live" notarized), $(json "$live" publishedAt))"
  elif [[ -s $live ]]; then print -- "  Published  NO: $base_url has $(json "$live" version) ($(json "$live" build))"; ok=1
  else print -- "  Published  UNKNOWN: cannot reach $base_url"; ok=1; fi
  if out=$(gh release view "$tag" --json url,isDraft -q 'if .isDraft then "" else .url end' 2>/dev/null) && [[ -n $out ]]; then print -- "  GitHub     $out"
  else print -- "  GitHub     NO RELEASE"; ok=1; fi
  if (( ! install )); then print -- "  Installed  not updated (--no-install)"
  elif out=$(zsh "$repo/scripts/install-release.sh" --check 2>&1); then print -- "  Installed  yes, and running from /Applications/Rota.app"
  else print -- "  Installed  NO: $(print -r -- "$out" | tail -1)"; ok=1; fi
  print_times
  return $ok
}

# --- Preflight ---------------------------------------------------------------

problems=() blockers=()
ok() { print -- "  ok    $*"; }
note() { print -- "  note  $*"; }
problem() { print -- "  FAIL  $*"; problems+=("$*"); }      # stops a release, but not a dry run
blocker() { problem "$*"; blockers+=("$*"); }              # nothing can be built

# Which identity Rota/build.sh will sign with, and whether the Keychain has it.
# The names live in the ignored Rota/.signing; a linked worktree uses the main checkout's.
signing=$repo/Rota/.signing
[[ -d $signing ]] || signing=$main_checkout/Rota/.signing
check_signing() {
  local kind=development name= available
  available=$(security find-identity -v -p codesigning 2>/dev/null || true)
  if [[ -n ${ROTA_SIGN_IDENTITY:-} ]]; then kind=developer-id name=$ROTA_SIGN_IDENTITY
  elif [[ -f $signing/developer-id ]]; then kind=developer-id name=$(<"$signing/developer-id")
  elif [[ -f $signing/apple-development ]]; then kind=apple-development name=$(<"$signing/apple-development")
  elif [[ -f $signing/certificate.pem ]]; then
    name=$(openssl x509 -in "$signing/certificate.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')
  fi
  if [[ -z $name ]]; then blocker "no signing identity is set up in Rota/.signing (docs/developer-id.md)"; return; fi
  if ! print -r -- "$available" | grep -qF -- "$name"; then
    blocker "the $kind signing identity is not valid in the Keychain (missing, expired or untrusted; see docs/developer-id.md)"; return
  fi
  ok "signing identity ($kind) is in the Keychain"
  if [[ $kind == developer-id && -z ${NOTARY_KEY:-} ]] \
    && ! xcrun notarytool history --keychain-profile "${NOTARY_PROFILE:-rota-notary}" >/dev/null 2>&1; then
    problem "no working notary credentials, so this Developer ID build could not be published (scripts/developer-id-setup.sh notary)"
  fi
  if [[ -s $live && $(json "$live" signing) != "$kind" ]]; then
    note "the published release is signed as $(json "$live" signing), this one as $kind: everyone must install it by hand once"
  fi
}

check_disk() { # folder
  local free=$(( $(df -k "$1" | awk 'NR == 2 { print $4 }') / 1048576 ))
  if (( free < ${ROTA_MIN_FREE_GB:-3} )); then blocker "only $free GB free for $1; a release needs ${ROTA_MIN_FREE_GB:-3} GB"
  else ok "$free GB free for ${1/#$HOME/~}"; fi
}

preflight() {
  local tool branch dirty secret current=$(plist_value CFBundleShortVersionString) build=$(plist_value CFBundleVersion)
  step "Preflight"
  [[ $current =~ '^[0-9]+\.[0-9]+\.[0-9]+$' && $build =~ '^[0-9]+$' ]] || die "unexpected version/build in Info.plist: $current / $build"
  if [[ -n $requested ]]; then version=$requested
  else local parts=(${(s:.:)current}); version="${parts[1]}.${parts[2]}.$((parts[3] + 1))"; fi
  next_build=$((build + 1)) tag="v$version"

  local missing=()
  for tool in git gh curl python3 node npm; do command -v $tool >/dev/null || missing+=($tool); done
  if [[ $where != ci ]]; then
    for tool in rustc swiftc; do { command -v $tool || xcrun -f $tool; } >/dev/null 2>&1 || missing+=($tool); done
    command -v uvx >/dev/null || python3 -c 'import sys; sys.exit(sys.version_info < (3, 10))' || missing+=("uv, or Python 3.10+")
  fi
  if (( ${#missing} )); then blocker "missing tools: ${(j:, :)missing}"; else ok "build tools"; fi

  branch=$(git rev-parse --abbrev-ref HEAD)
  [[ $branch == main ]] && ok "on main" || problem "releases are cut from main (this is $branch)"
  # What goes into the app must be committed. Work elsewhere, such as website/,
  # is not part of the release and is left alone.
  dirty=$(git status --porcelain -- Rota YAML scripts)
  if [[ -n $dirty ]]; then
    problem "uncommitted changes in Rota/, YAML/ or scripts/; commit them first:"
    print -r -- "$dirty" | sed 's/^/          /' | head -10
  else ok "app sources are committed"; fi
  dirty=$(git status --porcelain | wc -l | tr -d ' ')
  [[ $dirty == 0 || -n $(git status --porcelain -- Rota YAML scripts) ]] || note "$dirty uncommitted change(s) outside the app are not part of this release"

  if git fetch --quiet origin main --tags; then
    git merge-base --is-ancestor origin/main HEAD && ok "up to date with origin/main" || problem "main is behind origin/main; pull first"
    if git rev-parse -q --verify "refs/tags/$tag" >/dev/null || remote_tag "$tag" >/dev/null; then problem "tag $tag already exists"; fi
  else problem "cannot fetch from origin"; fi

  if fetch_live; then
    local live_id="$(json "$live" version) $(json "$live" build)"
    if [[ $live_id == "$current $build" ]]; then ok "the last release, $current ($build), is published"
    elif newer "$current $build" "$live_id"; then problem "the last release, $current ($build), never reached $base_url; run scripts/tag-release.sh --resume first"
    else problem "$base_url already has ${live_id/ / (}), newer than this checkout; pull first"; fi
  else problem "cannot reach $base_url/latest.json"; fi
  newer "$version $next_build" "$current $build" || problem "$version is not newer than $current"

  if gh auth status >/dev/null 2>&1; then ok "GitHub CLI is logged in"; else problem "the GitHub CLI is not logged in (gh auth login)"; fi
  choose_where
  if [[ $where == ci ]]; then
    missing=()
    for secret in DEVELOPER_ID_P12 DEVELOPER_ID_P12_PASSWORD DEVELOPER_ID_NAME NOTARY_KEY_P8 NOTARY_KEY_ID NOTARY_ISSUER_ID CLOUDFLARE_API_TOKEN CLOUDFLARE_ACCOUNT_ID; do
      print -r -- "$secrets" | grep -qx $secret || missing+=($secret)
    done
    if (( ${#missing} )); then problem "GitHub is missing secrets: ${(j:, :)missing} (scripts/developer-id-setup.sh secrets, scripts/ci-secrets.sh)"
    else ok "CI has its signing, notary and Cloudflare secrets"; fi
  else
    check_signing
    check_disk "$repo"
    [[ $(df "$repo" | awk 'NR == 2 { print $1 }') == "$(df "$scratch" | awk 'NR == 2 { print $1 }')" ]] || check_disk "$scratch"
    if [[ ! -d website/node_modules ]] && ! npm ci --prefix website >/dev/null 2>&1; then
      problem "website tooling did not install (npm ci --prefix website)"
    elif (cd website && node scripts/cloudflare.mjs r2 object get "${RELEASE_BUCKET:-rotagivan-releases}/latest.json" --file "$scratch/r2.json" --remote) >/dev/null 2>&1; then
      ok "Cloudflare credentials can read the release bucket"
    else problem "Cloudflare refused the release bucket; check CLOUDFLARE_API_TOKEN and CLOUDFLARE_ACCOUNT_ID (environment or ~/.env)"; fi
  fi
  if (( install )) && [[ ! -w /Applications ]]; then problem "/Applications is not writable; use --no-install"; fi
}

# --- Tests -------------------------------------------------------------------

# Identifies the sources, scripts and toolchain a passing run vouches for. The
# version numbers are left out: a release only bumps those.
test_key() {
  { git ls-tree -r HEAD -- Rota YAML scripts | grep -v $'\tRota/Info.plist$'
    git show HEAD:Rota/Info.plist | tr -d '\n\t' | sed -E 's#<key>CFBundle(ShortVersionString|Version)</key> *<string>[^<]*</string>##g'
    xcrun swiftc --version 2>/dev/null; sw_vers -buildVersion; } | shasum -a 256 | cut -c1-24
}
tests() {
  local key stamp clean=0
  (( run_tests )) || { note "tests skipped (--skip-tests)"; return 0; }
  key=$(test_key) stamp=$repo/release/tests-passed/$key
  [[ -z $(git status --porcelain -- Rota YAML scripts) ]] && clean=1
  if (( clean && ! rerun_tests )) && [[ -f $stamp ]]; then
    ok "the tests already passed on these exact sources ($(<"$stamp")); --rerun-tests repeats them"
    return 0
  fi
  step "Tests"
  if [[ -f $repo/scripts/test-release.sh ]]; then zsh "$repo/scripts/test-release.sh"; fi
  zsh "$repo/Rota/test.sh"
  if (( clean )) && [[ -z $(git status --porcelain -- Rota YAML scripts) && $(test_key) == "$key" ]]; then
    mkdir -p "${stamp:h}"; rm -f "${stamp:h}"/*(Nm+30); date '+%Y-%m-%d %H:%M' > "$stamp"
  fi
}

# --- Building ----------------------------------------------------------------

collect_notes() {
  local note kept=() previous
  if (( ! ${#notes} )); then
    previous=$(git describe --tags --abbrev=0 --match 'v[0-9]*' HEAD 2>/dev/null || true)
    notes=(${(f)"$(git log --no-merges --format=%s ${previous:+$previous..}HEAD | grep -v '^Release [0-9]' | head -20)"})
  fi
  for note in "${notes[@]}"; do [[ $note == *[^[:space:]]* ]] && kept+=("$note"); done
  notes=("${kept[@]}")
  (( ${#notes} )) || notes=("Maintenance release.")
}
bump() { # Info.plist
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" -c "Set :CFBundleVersion $next_build" "$1"
}

# Package a commit in a throw-away worktree, leaving this checkout alone.
package_in_worktree() { # commit destination [bump]
  local file
  worktree=$scratch/rota
  git worktree add --quiet --detach "$worktree" "$1"
  mkdir -p "$worktree/Rota/.signing"
  # Identity names and the public certificate; the keys stay in the Keychain.
  for file in developer-id apple-development certificate.pem; do
    if [[ -f $signing/$file ]]; then cp "$signing/$file" "$worktree/Rota/.signing/"; fi
  done
  if [[ ${3:-} == bump ]]; then
    bump "$worktree/Rota/Info.plist"
    git -C "$worktree" commit --quiet --no-verify -m "Release $version ($next_build) (dry run)" -- Rota/Info.plist
    print -l -- "${notes[@]}" > "$scratch/notes"
    export RELEASE_NOTES_FILE=$scratch/notes
  fi
  zsh "$worktree/scripts/release.sh" --no-publish
  rm -rf "$2"; mkdir -p "${2:h}"
  mv "$worktree/release/$version-$next_build" "$2"
  git worktree remove --force "$worktree"; worktree=
}

dry_run() {
  local out=$repo/release/dry-run
  tests
  if [[ $where == ci ]]; then
    print -- "This release would be built in CI. To rehearse that build without publishing: gh workflow run release.yml"
  else
    step "Build, sign and package"
    package_in_worktree HEAD "$out" bump
    step "Rehearse the customer install"
    zsh "$repo/scripts/test-install.sh" --rounds 1 "$out"/Rota-*.dmg
  fi
  end_step ok
  print; print -P -- "%BDry run: Rota $version ($next_build)%b"
  print -l -- "  - "${^notes}
  [[ $where == ci ]] || print -- "  Package    $out"
  print_times
  print -- "Nothing was committed, pushed, published or installed."
}

# --- Publishing: each step checks what is already done -----------------------

finish_local() {
  if is_live && ! have_package; then
    step "Fetch the published package"
    rm -rf "$package"; mkdir -p "$package"
    curl -sSfL --retry 4 --retry-all-errors -o "$package/Rota-$version-$next_build.dmg" "$(json "$live" url)"
    curl -sSfL --retry 4 --retry-all-errors -o "$package/Rota-$version-$next_build.zip" "$(json "$live" zip.url)"
    cp "$live" "$package/latest.json"
  fi
  if ! have_package; then
    step "Build, sign and package"
    if [[ $(git rev-parse HEAD) == "$commit" && -z $(git status --porcelain -- Rota YAML scripts) ]]; then
      zsh "$repo/scripts/release.sh" --no-publish
    else
      package_in_worktree "$commit" "$package"
    fi
    have_package || die "the package in $package was not built from $tag"
    zsh "$repo/scripts/test-install.sh" --rounds 1 "$package"/Rota-*.dmg
  fi
  push
  step "Publish and verify"
  zsh "$repo/scripts/release.sh" --publish-only "$package"
  step "GitHub release"
  zsh "$repo/scripts/github-release.sh" "$tag" "$package"
}

finish_ci() {
  local run= state=
  push
  step "Release workflow in CI"
  for _ in {1..30}; do
    run=$(gh run list --workflow release.yml --branch "$tag" --limit 1 --json databaseId,status,conclusion \
      -q '.[0] | select(.) | "\(.databaseId) \(.status) \(.conclusion)"' 2>/dev/null || true)
    [[ -n $run ]] && break
    sleep "${ROTA_RETRY_DELAY:-2}"
  done
  [[ -n $run ]] || die "no Release run appeared for $tag; see the repository's Actions page"
  state=${run#* } run=${run%% *}
  if [[ $state == completed\ * && $state != "completed success" ]]; then
    print -- "Running the failed jobs of run $run again."
    gh run rerun "$run" --failed
    sleep "${ROTA_RETRY_DELAY:-10}"
  fi
  [[ $state == "completed success" ]] || gh run watch "$run" --exit-status --interval 15 \
    || die "the Release workflow failed: gh run view $run --log-failed"
  zsh "$repo/scripts/release.sh" --verify
  is_live || die "the workflow finished but $base_url does not have $version"
}

push() {
  phase=resumable
  tag_pushed && { ok "$tag is already pushed"; return 0; }
  step "Push"
  git fetch --quiet origin main
  if ! git merge-base --is-ancestor origin/main "$commit" && ! git merge-base --is-ancestor "$commit" origin/main; then
    # The release commit can never be pushed now, so start over from the new main.
    if [[ $(git rev-parse HEAD) == "$commit" ]]; then start=$(git rev-parse "$commit^") phase=tagging
    else phase=none; print -u2 -- "tag-release: delete the local tag $tag and its commit before releasing again."; fi
    die "origin/main moved while this release was being built; pull and release again"
  fi
  # The pre-push hook would rebuild what was just built (local) or what CI builds.
  # Exactly the release commit and its tag, or neither.
  if git merge-base --is-ancestor "$commit" origin/main; then
    ROTA_SKIP_HOOKS=1 git push --quiet origin "$tag"
  else
    ROTA_SKIP_HOOKS=1 git push --quiet --atomic origin "${commit}:refs/heads/main" "refs/tags/$tag"
  fi
  print -- "Pushed main and $tag."
}

finish() {
  if [[ $where == ci ]]; then finish_ci; else finish_local; fi
  if (( install )); then
    step "Update this Mac"
    zsh "$repo/scripts/install-release.sh"
  fi
  end_step ok
  summary || die "some of the release is not in place (see above)"
}

use_existing_tag() { # version, or the one in Info.plist
  version=${1:-$(plist_value CFBundleShortVersionString)} tag="v$version"
  git rev-parse -q --verify "refs/tags/$tag" >/dev/null || die "there is no $tag to ${action}"
  commit=$(git rev-parse "refs/tags/$tag^{commit}")
  git show "${commit}:Rota/Info.plist" > "$scratch/Info.plist"
  [[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$scratch/Info.plist") == "$version" ]] || die "$tag does not hold version $version"
  next_build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$scratch/Info.plist")
  package=$repo/release/$version-$next_build
  timings=$repo/release/timings/$version-$next_build.tsv
}

case $action in
  status)
    use_existing_tag "$requested"
    summary || exit 1
    ;;
  resume)
    take_lock
    git fetch --quiet origin main --tags || die "cannot fetch from origin"
    use_existing_tag "$requested"
    mkdir -p "${timings:h}"
    if fetch_live && newer "$(json "$live" version) $(json "$live" build)" "$version $next_build"; then
      die "$(json "$live" version) is already published, so $tag is superseded; there is nothing to resume"
    fi
    choose_where
    phase=resumable
    print -- "Resuming $tag (built $([[ $where == ci ]] && print 'in CI' || print 'on this Mac'))"
    finish
    ;;
  *)
    [[ $action == release ]] && take_lock
    preflight
    collect_notes
    if (( ${#problems} )); then
      print -u2 -- "Not ready to release $version ($next_build): ${#problems} problem(s) above."
      if [[ $action != dry-run ]] || (( ${#blockers} )); then exit 1; fi
      print -- "Continuing the dry run anyway."
    else
      print -- "Ready to release $version ($next_build), built $([[ $where == ci ]] && print 'in CI' || print 'on this Mac'):"
      print -l -- "  - "${^notes}
    fi
    case $action in
      preflight) ;;
      dry-run)
        dry_run
        (( ! ${#problems} )) || die "a real release would stop at the ${#problems} preflight problem(s) above"
        ;;
      release)
        tests
        start=$(git rev-parse HEAD)
        phase=tagging
        bump "$plist"
        git commit --quiet -m "Release $version ($next_build)" -- "$plist"
        git tag -a "$tag" -m "Rota $version ($next_build)

$(print -l -- "- "${^notes})"
        end_step ok
        mkdir -p "$repo/release/timings"
        mv "$scratch/timings" "$repo/release/timings/$version-$next_build.tsv"
        use_existing_tag "$version"
        finish
        ;;
    esac
    ;;
esac
