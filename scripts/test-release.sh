#!/bin/zsh
# Rehearse scripts/tag-release.sh and scripts/release.sh end to end against a
# throw-away repository, "origin", GitHub CLI, bucket and web server. The app
# build, signing tools and installer are stand-ins, so nothing outside the
# temporary folder is read or changed. Takes about a minute.
#
#   scripts/test-release.sh [-v]     -v prints each command's output
set -euo pipefail

source_repo=${0:A:h:h}
verbose=0; [[ ${1:-} == -v ]] && verbose=1
root=$(mktemp -d -t rota-release-test)
server=
cleanup() { local code=$?; (( ZSH_SUBSHELL )) && exit $code; [[ -z $server ]] || kill $server 2>/dev/null; rm -rf "$root"; exit $code; }
trap cleanup EXIT ZERR   # zsh 5.9 skips EXIT when set -e stops inside a function
fail() { print -u2 -- "test-release: FAILED: $*"; [[ -f $root/log ]] && tail -40 "$root/log" >&2; exit 1; }
unset DEVELOPER_ID NOTARY_PROFILE NOTARY_KEY ROTA_SIGN_IDENTITY RELEASE_NOTES_FILE ${(k)parameters[(I)GIT_*]}

repo=$root/repo state=$root/state bucket=$root/bucket bin=$root/bin
mkdir -p "$repo"/{scripts,Rota/.signing,YAML,website/scripts,website/node_modules} "$state" "$bucket/releases" "$bin"
cp "$source_repo"/scripts/{tag-release,release,github-release}.sh "$repo/scripts/"
export STATE=$state BUCKET=$bucket HOME=$root/home GIT_CONFIG_GLOBAL=$root/gitconfig
mkdir -p "$HOME"
git config --global user.name Test; git config --global user.email test@example.invalid; git config --global init.defaultBranch main

# --- Stand-ins ---------------------------------------------------------------
# A step fails while $STATE/fail-<step> exists, and logs one line per run to $STATE/<step>.
write() { print -r -- "#!/bin/zsh
$2" > "$1"; chmod +x "$1"; }
write "$repo/Rota/test.sh" 'print run >> $STATE/tests; [[ ! -e $STATE/fail-tests ]]'
write "$repo/Rota/build.sh" '
set -e; here=${0:A:h}; app=$here/build/Rota.app
print run >> $STATE/builds; [[ ! -e $STATE/fail-build ]]
[[ ! -e $STATE/during-build ]] || zsh $STATE/during-build
mkdir -p $app/Contents/MacOS; cp $here/Info.plist $app/Contents/Info.plist; date +%s%N > $app/Contents/MacOS/Rota
/usr/libexec/PlistBuddy -c "Add :RotaGitCommit string $(git -C $here rev-parse HEAD)" \
  -c "Add :RotaGitDirty bool $([[ -z $(git -C $here status --porcelain) ]] && print false || print true)" $app/Contents/Info.plist'
write "$repo/scripts/make-dmg.sh" 'tar -cf "$2" -C "$1" .'
write "$repo/scripts/test-install.sh" 'print run >> $STATE/rehearsals; [[ -f ${@[-1]} ]]'
write "$repo/scripts/install-release.sh" '
if [[ ${1:-} == --check ]]; then cmp -s $STATE/installed $BUCKET/latest.json || { print "An update is available"; exit 1; }
else [[ ! -e $STATE/fail-install ]] && cp $BUCKET/latest.json $STATE/installed; fi'
cat > "$repo/website/scripts/cloudflare.mjs" <<'JS'
import { copyFileSync, existsSync, appendFileSync, mkdirSync } from "node:fs";
const [, , , , verb, target, , file] = process.argv; // r2 object <verb> <bucket/key> --file <file>
const key = target.split("/").slice(1).join("/"), at = `${process.env.BUCKET}/${key}`;
if (existsSync(`${process.env.STATE}/fail-${verb}`) && (verb === "get" || key.endsWith(".zip"))) process.exit(1);
if (verb === "get") copyFileSync(at, file);
else { copyFileSync(file, at); appendFileSync(`${process.env.STATE}/puts`, key + "\n"); }
JS
write "$bin/gh" '
case "$1 $2" in
  "auth status") exit 0 ;;
  "secret list") cat $STATE/secrets 2>/dev/null; exit 0 ;;
  "run list") print "7 $(cat $STATE/run 2>/dev/null || print "in_progress ")" ;;
  "run rerun") print rerun >> $STATE/reruns; rm -f $STATE/run $STATE/fail-ci ;;
  "run watch") # what release.yml does
    if [[ -e $STATE/fail-ci ]]; then print "completed failure" > $STATE/run; exit 1; fi
    set -e; zsh scripts/release.sh; tag=$(git describe --tags --exact-match); version=${tag#v}
    zsh scripts/github-release.sh $tag release/$version-*(N[1]); print "completed success" > $STATE/run ;;
  "release view") [[ -f $STATE/github-$3 ]] || exit 1
    [[ $* == *assets* ]] && cat $STATE/github-$3 || print https://github.invalid/$3 ;;
  "release create") [[ ! -e $STATE/fail-github ]] || exit 1
    for f in "$@"; do [[ -f $f ]] && print -r -- "${f:t} $(stat -f %z $f)"; done > $STATE/github-$3; true ;;
  "release upload") print upload >> $STATE/github-uploads ;;
  "release edit") ;;
  *) print -u2 "unexpected: gh $*"; exit 1 ;;
esac'
write "$bin/codesign" 'exit 0'
write "$bin/lipo" 'print arm64'
write "$bin/security" 'print "1) ABC \"Apple Development: Test (ABCDE12345)\""'
write "$bin/xcrun" '[[ $1 == notarytool ]] && exit 1; print "stand-in $*"'
export PATH=$bin:$PATH
print -n "Apple Development: Test (ABCDE12345)" > "$repo/Rota/.signing/apple-development"
cat > "$repo/Rota/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
	<key>CFBundleShortVersionString</key><string>1.0.0</string>
	<key>CFBundleVersion</key><string>10</string>
	<key>LSMinimumSystemVersion</key><string>13.0</string>
</dict></plist>
P
print 'Rota/build/\nRota/.signing/\nrelease/\nnode_modules/' > "$repo/.gitignore"
print 'let package = 1' > "$repo/YAML/Package.swift"

# The site: serves the bucket, re-encodes latest.json and redirects like the Worker.
cat > "$root/server.py" <<'PY'
import http.server, json, os, sys
bucket = os.environ["BUCKET"]
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def do_GET(self):
        path = self.path
        if path == "/download/latest":
            self.send_response(302); self.send_header("Location", json.load(open(bucket + "/latest.json"))["url"]); self.end_headers(); return
        try: data = open(bucket + path, "rb").read()
        except OSError: self.send_error(404); return
        if path == "/latest.json": data = json.dumps(json.loads(data), ensure_ascii=False, indent=1).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
open(sys.argv[1], "w").write(str(server.server_port)); server.serve_forever()
PY
python3 "$root/server.py" "$root/port" & server=$!
for _ in {1..50}; do [[ -s $root/port ]] && break; sleep 0.1; done
export RELEASE_BASE_URL=http://127.0.0.1:$(<"$root/port") ROTA_RETRY_DELAY=0 ROTA_VERIFY_ATTEMPTS=2 ROTA_MIN_FREE_GB=0

cd "$repo"
git init -q; git add -A; git commit -qm "First"; git tag -a v1.0.0 -m "Rota 1.0.0"
git init -q --bare "$root/origin.git"; git remote add origin "$root/origin.git"; git push -q origin main v1.0.0
print -r -- "{\"version\":\"1.0.0\",\"build\":\"10\",\"commit\":\"$(git rev-parse HEAD)\",\"signing\":\"apple-development\",\"url\":\"$RELEASE_BASE_URL/releases/old.dmg\"}" > "$bucket/latest.json"

# --- Helpers -----------------------------------------------------------------
release() { print -r -- "\$ tag-release $*" > "$root/log"; local code=0
  zsh scripts/tag-release.sh "$@" >> "$root/log" 2>&1 || code=$?; (( verbose )) && cat "$root/log"; return $code; }
passes() { release "$@" || fail "expected success: tag-release $*"; }
stops() { if release "$@"; then fail "expected a failure: tag-release $*"; fi; }
says() { grep -qF -- "$1" "$root/log" || fail "missing output: $1"; }
count() { [[ -f $state/$1 ]] && wc -l < "$state/$1" | tr -d ' ' || print 0; }
is() { [[ $1 == "$2" ]] || fail "$3: expected $2, got $1"; }
live() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$bucket/latest.json"; }
world() { git rev-parse HEAD; git tag; git ls-remote origin; git status --porcelain; cat "$bucket/latest.json" "$state/installed" 2>/dev/null || true; }
change() { print "let package = $RANDOM$RANDOM" > YAML/Package.swift; git commit -qam "${1:-Change}"; }
passed() { print -- "  ok    $*"; }

# --- Scenarios ---------------------------------------------------------------
change "Faster HUD"; before=$(world)
passes --preflight; is "$(world)" "$before" "preflight changes nothing"; is "$(count builds)" 0 "preflight builds nothing"
passes --dry-run
says "Dry run: Rota 1.0.1 (11)"; says "Faster HUD"
is "$(world)" "$before" "dry run changes nothing"; is "$(count puts)" 0 "dry run uploads nothing"
is "$(git worktree list | wc -l | tr -d ' ')" 1 "dry run removes its worktree"
[[ -f release/dry-run/Rota-1.0.1-11.dmg ]] || fail "dry run kept no package"
passed "dry run tests, builds and packages, and changes nothing"

touch Rota/new.swift; stops; says "uncommitted changes in Rota/"; rm Rota/new.swift
touch "$state/fail-get"; stops; says "Cloudflare refused"; rm "$state/fail-get"
ROTA_MIN_FREE_GB=999999 stops; says "GB free"
mv Rota/.signing "$root/signing"; stops; says "no signing identity"; mv "$root/signing" Rota/.signing
stops 0.9.0; says "not newer"
git checkout -qb side; stops; says "releases are cut from main"; git checkout -q main; git branch -qD side
is "$(world)" "$before" "a failed preflight changes nothing"; is "$(count tests)" 1 "a failed preflight runs no tests"
passed "preflight stops on dirty files, credentials, disk, signing, version and branch"

touch "$state/fail-build"; stops; rm "$state/fail-build"
is "$(world)" "$before" "a failed build is undone"; is "$(count tests)" 1 "tests that passed are not repeated"
passed "a failed build removes the commit and tag; tests are reused"

touch "$state/fail-put"; builds=$(count builds); stops; says "--resume"; rm "$state/fail-put"
is "$(live)" 1.0.0 "customers keep the old release after a failed upload"
stops; says "never reached"
passes --resume
is "$(live)" 1.0.1 "resume publishes"; is "$(count builds)" $((builds + 1)) "resume does not rebuild"
is "$(grep -c '[.]dmg' "$state/puts")" 1 "resume does not upload the disk image again"
says "Published  yes"; says "Installed  yes"; says "Total"
passed "an interrupted upload resumes without rebuilding"

before=$(world); puts=$(count puts)
passes --resume; is "$(world)" "$before" "resuming a finished release changes nothing"; is "$(count puts)" "$puts" "and uploads nothing"
passes --status; says "1.0.1 (11)"
passed "resuming a finished release changes nothing"

change; write "$root/origin.git/hooks/pre-receive" 'exit 1'; builds=$(count builds)
stops; says "--resume"; is "$(live)" 1.0.1 "nothing is published before the push"
rm "$root/origin.git/hooks/pre-receive"; passes --resume
is "$(live)" 1.0.2 "resume after a failed push"; is "$(count builds)" $((builds + 1)) "a failed push keeps the build"
is "$(git rev-parse HEAD)" "$(git ls-remote origin refs/heads/main | cut -f1)" "main is pushed"
passed "a failed push resumes without rebuilding"

change; touch "$state/fail-github"; stops --no-install; rm "$state/fail-github"
is "$(live)" 1.0.3 "published before the GitHub release"
rm -rf release/1.0.3-13; builds=$(count builds)
passes --resume --no-install; is "$(count builds)" "$builds" "a published package is fetched, not rebuilt"; says "not updated (--no-install)"
passes --resume; says "Installed  yes"
passed "GitHub and install failures resume from the published package"

change; write "$root/origin.git/hooks/pre-receive" 'exit 1'; stops; rm "$root/origin.git/hooks/pre-receive"
tagged=$(git rev-parse 'v1.0.4^{commit}'); rm -rf release/1.0.4-14; change "Later work"
passes --resume
is "$(git ls-remote origin refs/heads/main | cut -f1)" "$tagged" "only the release commit is pushed"
is "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["commit"])' "$bucket/latest.json")" "$tagged" "built from the tag"
passed "a resume after more commits still releases the tagged one"

git push -q origin main; before=$(git rev-parse HEAD)
write "$state/during-build" "rm -rf $root/other; git clone -q $root/origin.git $root/other; cd $root/other; git commit -q --allow-empty -m Other; git push -q origin main"
stops; says "origin/main moved"; rm "$state/during-build"
is "$(git rev-parse HEAD)" "$before" "the unpushable release commit is removed"
git rev-parse -q --verify refs/tags/v1.0.5 >/dev/null && fail "the unpushable tag is removed"
stops; says "behind origin/main"; git pull -q --rebase origin main
passed "a release overtaken by another push is undone"

folder=$(git rev-parse --path-format=absolute --git-common-dir)/rota-release.lock
mkdir "$folder"; print $$ > "$folder/pid"; stops; says "another release is running"
print 999999 > "$folder/pid"; passes; is "$(live)" 1.0.5 "a stale lock is taken over"
[[ ! -e $folder ]] || fail "the lock is released"
passed "one release at a time; a stale lock does not block"

publish() { print > "$root/log"; if zsh scripts/release.sh --publish-only "$1" >> "$root/log" 2>&1; then fail "expected a refusal: $1"; fi; }
puts=$(count puts)
publish release/1.0.4-14; says "is newer than"
publish release/dry-run; says "is not tag"
print x >> release/1.0.5-15/Rota-1.0.5-15.zip; publish release/1.0.5-15; says "does not match its latest.json"
is "$(count puts)" "$puts" "a refused publish uploads nothing"
print x >> "$bucket/releases/Rota-1.0.5-15.zip"
if zsh scripts/release.sh --verify > "$root/log" 2>&1; then fail "a damaged live file must fail verification"; fi; says "does not match latest.json"
passed "publishing refuses older, untagged and damaged packages; verification catches a bad live file"
# In CI: the tag is pushed first; resuming reruns the failed jobs.
print DEVELOPER_ID_P12 > "$state/secrets"; change; before=$(world)
stops; says "GitHub is missing secrets: DEVELOPER_ID_P12_PASSWORD"; is "$(world)" "$before" "incomplete CI secrets stop the release"
print -l DEVELOPER_ID_{P12,P12_PASSWORD,NAME} NOTARY_{KEY_P8,KEY_ID,ISSUER_ID} CLOUDFLARE_{API_TOKEN,ACCOUNT_ID} > "$state/secrets"
touch "$state/fail-ci"; stops; says "--resume"; is "$(live)" 1.0.5 "a failed workflow publishes nothing"
passes --resume; is "$(live)" 1.0.6 "the rerun publishes"; is "$(count reruns)" 1 "one rerun"
passes --resume; is "$(count reruns)" 1 "a finished workflow is not rerun"
passed "a failed CI release resumes by rerunning it"

# install-release.sh's bundle swap, on scratch folders.
eval "$(sed -n '/^swap_bundle() {/,/^}/p' "$source_repo/scripts/install-release.sh")"
apps=$root/apps; mkdir -p "$apps/Rota.app" "$root/new.app"; print old > "$apps/Rota.app/marker"; print new > "$root/new.app/marker"
if swap_bundle "$root/missing.app" "$apps/Rota.app" 2>/dev/null; then fail "a missing app cannot be installed"; fi
is "$(<"$apps/Rota.app/marker")" old "a failed copy keeps the installed app"
swap_bundle "$root/new.app" "$apps/Rota.app"
is "$(<"$apps/Rota.app/marker") $(ls "$apps")" "new Rota.app" "the swap leaves only the new app"
passed "installing swaps the app whole, or keeps the old one"
print -- "test-release: all scenarios passed."
