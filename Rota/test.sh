#!/bin/zsh
# Regression suite: compiles in parallel, then runs the tests.
#
#   zsh Rota/test.sh              every test
#   zsh Rota/test.sh Sync HUD     tests whose name contains "sync" or "hud"
#   zsh Rota/test.sh --list       names only
#
# Each source file is compiled once, and a test links the object files of the
# sources it lists. Exits non-zero if anything fails to compile, fails, crashes
# or hangs. ROTA_TEST_JOBS caps the parallelism (default: every core).
set -uo pipefail
cd "${0:A:h}/.." || exit
source Rota/test-sources.sh || exit

names=()
typeset -A sources_of args_of is_serial
# parallel NAME SOURCES... [-- ARGUMENTS...]
# Adds Rota/Tests/NAME.swift. SOURCES are sets from test-sources.sh, files from
# Rota/ without .swift, or linker flags (-framework X is only needed for
# frameworks no source imports). OUT in ARGUMENTS is the test's own folder.
parallel() {
  local name=$1 word; shift
  local -a words
  while (( $# )) && [[ $1 != -- ]]; do
    word=$1; shift
    [[ $word == */* || $word == -* ]] || word="Rota/$word.swift"
    # Sets overlap; list each source once.
    [[ $word == *.swift ]] && (( ${words[(Ie)$word]} )) || words+=("$word")
  done
  (( $# )) && shift
  names+=("$name"); sources_of[$name]="$words"; args_of[$name]="$*"
}
# The same, but run one at a time: for tests that show windows, take keyboard
# focus or depend on real-time delays.
serial() { parallel "$@"; is_serial[$1]=1; }

# Settings and pointer
parallel HUDLauncherTests                $core
parallel CursorResponseTests             $core
parallel CursorGainTests                 $core
parallel CursorTelemetryTests            $core
parallel ScrollResponseTests             $core
parallel ConfigurationProfileTests       $core
parallel PointerProfileTests             $core
parallel TapCalibrationSettingsTests     $core
parallel HUDMapTests                     $core
parallel ExplorerTileLayerTests          $core
parallel ExplorerTransferTests           $core
parallel WindowGroupTests                $core
parallel ReservedGroupTests              $core
parallel UnifiedBindingScopeTests        $core
parallel SwipeDirectionTests             $core
parallel TrackpadDistanceTests           TrackpadDistance
serial   LiveCursorPreviewTests          $core MotionCurveEditor UIComponents -- OUT
parallel ProfileStorageTests             $pickers
parallel ProfileActivationTests          $pickers
parallel ShortcutRecorderTests           $pickers

# Setup, updates, uninstall
serial   AccessibilitySetupTests         AccessibilitySetup UIComponents -- OUT
parallel UpdateCheckerTests              $core UpdateChecker
parallel UninstallerTests                $core UpdateChecker UIComponents Uninstaller

# Actions, macros and MCP
parallel HotkeyOrganizerTests            $core HotkeyOrganizer
parallel MacroAuditTests                 $core HotkeyOrganizer
parallel ActionCatalogSnapshotTests      $actions ActionCatalogSnapshot
parallel MCPTests                        $actions MCPProtocol MCPSettingsTools MCPBridge
parallel LocalAPITests                   $actions MCPProtocol MCPSettingsTools MCPBridge UIComponents MCPSettingsView -- OUT/../rota-mcp
parallel MacroPackTests                  $config MacroPack
serial   MacroPlaybackTests              $core EventPoster MacroPlayback
serial   ClickTests                      $core EventPoster MacroPlayback
serial   ParagraphSelectionTests         $core EventPoster MacroPlayback
serial   ActionTableTests                $organizer -- OUT
serial   HotkeyGestureAssignmentTests    $organizer -- OUT
serial   ApplicationCommandUISmoke       $organizer -- OUT
parallel ApplicationCommandTests         $hud
serial   ActionPickerTests               $hud -- OUT
serial   SharedApplicationPickerTests    $hud -- OUT
serial   WebsiteActionTests              $hud -- OUT
serial   ActionBindingRuntimeTests       $hud

# Trackpad and gestures
parallel ReportTests                     TrackpadReport
parallel TrackpadInputRoutingTests       TrackpadInputRouting
parallel DeviceDiagnosticsTests          TrackpadReport TrackpadInputRouting DeviceDiagnosticsCore
parallel ExplorerPointerLockTests        TrackpadInputRouting ExplorerPointerLock
parallel AppleTrackpadInputTests         TrackpadReport TrackpadDistance AppleTrackpadInput
parallel GestureCalibrationTests         $core TrackpadReport GestureCalibration
parallel AppOverrideTests                $core TrackpadReport DoubleTapSwipe
serial   DoubleTapSwipeTests             $gestures
serial   TwoFingerTapSwipeTests          $gestures
serial   NativeTrackpadGestureTests      $gestures
serial   TapActionTests                  $gestures
serial   MacroActionTests                $gestures
serial   StationaryTapTests              $gestures
serial   ScrollResponseIntegrationTests  $gestures
serial   CursorJumpGuardTests            $gestures
serial   PointerLayerIsolationTests      $gestures
serial   CalibrationIntegrationTests     $hud
serial   AppleTapSwipeTests              $hud

# HUD and launcher
parallel AppExplorerTests                $core TrackpadReport AppExplorerSelection
parallel ExplorerCapacityTests           $core TrackpadReport AppExplorerSelection
parallel ExplorerApplicationCatalogTests $core ExplorerApplicationCatalog
parallel VoiceApplicationIndexTests      $apps
serial   ApplicationIndexObservationTests $apps
parallel BrowserBookmarkTests            $core BrowserBookmarks
serial   BrowserURLDispatcherTests       $hud
parallel ChromeHistoryTests              $hud
parallel SlackChannelTests               $hud
serial   FocusTimerTests                 $hud
parallel FaviconTests                    $core UIComponents WebsiteFavicon
parallel WindowTilingTests               $core WindowTiling
parallel StarburstTests                  $core UIComponents WindowTiling ExplorerAppearance
parallel ExplorerCursorCenteringTests    $core WindowTiling
parallel ExplorerLayerMediaTests         $core WindowTiling MediaControls
parallel HUDTemplateTests                $hud
serial   ExplorerAppletUISmoke           $hud -- OUT
serial   HUDBindingUISmoke               $hud -- OUT

# Voice
parallel TemporaryIntentionTests         TemporaryIntention
parallel VoiceMicrophoneAdmissionTests   VoiceMicrophoneAdmission
parallel VoiceInputDeviceTests           VoiceInputDevice UIComponents
parallel LocalIntentionSpeechTests       VoiceMicrophoneAdmission TemporaryIntention UIComponents VoiceInputDevice LocalIntentionSpeech
parallel VoiceTransportTests             $core ExplorerApplicationCatalog VoiceActions TemporaryIntention SyncCrypto UIComponents -- OUT
serial   VoiceTests                      $hud -- OUT
serial   NoteDictationTests              $hud
serial   VoiceHUDUISmoke                 $hud -- OUT

# Configuration and sync
parallel ConfigurationTests              $config
parallel SyncStorageTests                $config
parallel SyncCryptoTests                 $core SyncCrypto VoiceActions ExplorerApplicationCatalog
parallel SettingsPersistenceTests        $core SyncCrypto VoiceActions ExplorerApplicationCatalog EncryptedSettingsCore EncryptedPreferences SettingsPersistence
parallel SettingsMergeTests              $sync
parallel LocalSyncTests                  $sync
serial   SettingsSyncTests               $hud $sync SettingsSync SyncSettingsView EncryptedSettingsCore EncryptedPreferences -- OUT

# Settings windows, built from the app's own source list
serial   ReleaseSettingsTests            $app -- OUT
serial   BuiltInHUDUISmoke               $app -- OUT
serial   TemporaryIntentionUISmoke       $app -- OUT
serial   HUDWorkspaceUISmoke             $app -- OUT
serial   HUDLayoutPreviewUISmoke         $app -- OUT
serial   HUDSettingsUISmoke              $app -- OUT
serial   OnboardingUISmoke               $app -- OUT

if [[ ${1:-} == --list ]]; then print -l -- $names; exit 0; fi
if (( $# )); then
  selected=()
  for name in $names; do
    for filter in "$@"; do
      [[ ${(L)name} == *"${(L)filter}"* ]] && { selected+=($name); break; }
    done
  done
  (( ${#selected} )) || { print -u2 -- "No test matches: $*. See zsh Rota/test.sh --list"; exit 2; }
  names=($selected)
fi

zmodload zsh/datetime zsh/parameter
started=$EPOCHREALTIME
jobs=${ROTA_TEST_JOBS:-$(sysctl -n hw.ncpu)}
hang_limit=180 # seconds before a test is killed as hung
test_dir=$(mktemp -d "${${TMPDIR:-/private/tmp}%/}/rota-tests.XXXXXX") || exit
objects="$test_dir/objects"
mkdir "$objects" || exit

# Tests create throwaway UserDefaults suites, which land in ~/Library/Preferences
# and survive a failed precondition. Sweep them whenever the run ends so they do
# not accumulate (tens of thousands were found) and slow cfprefsd for every app.
cleanup_test_preferences() {
  local uuid='[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}'
  # The (givan)? alternatives still sweep suites left behind by runs before the rename.
  ls "$HOME/Library/Preferences" 2>/dev/null | grep -E "^(Rota(givan)?\.[A-Za-z]+\.${uuid}\.plist|Rota(givan)?SettingsTests\.${uuid}\.plist|local\.rota(givan)?\.(activation-test|external-shortcut-test|shortcut-atlas-fixture|tests\.[a-z-]+)\.${uuid}(\.settings)?\.plist|local\.rota(givan)?\.typing-test\.plist|rota(givan)?-[0-9]+-[a-zA-Z-]+\.plist|rota(givan)?-actions-organizer-smoke\.plist|mcp-tests-.*\.plist)$" \
    | while IFS= read -r name; do rm -f "$HOME/Library/Preferences/$name"; done
}
# Object files go when the run ends. Logs, screenshots and the binaries of
# failed tests stay in $test_dir.
trap 'rm -rf "${test_dir:?}/objects"; cleanup_test_preferences' EXIT
# Compilers and tests all have $test_dir in their command line.
trap 'kill ${${(v)jobstates#*:*:}%%=*} 2>/dev/null; pkill -f "${test_dir:?}/"; exit 130' INT TERM

elapsed() { printf '%.1fs' $(( EPOCHREALTIME - started )); }
errors_in() { grep -A6 'error:' "$1" || tail -20 "$1"; }
# pool FUNCTION ITEMS... runs FUNCTION ITEM in the background, $jobs at a time.
pool() {
  local function=$1 item; shift
  for item in "$@"; do
    while (( ${#jobstates} >= jobs )); do sleep 0.02; done
    $function $item &
  done
  wait
}

# --- Compile -----------------------------------------------------------------
shared=()
for name in $names; do shared+=(${(M)${=sources_of[$name]}:#*.swift}); done
shared=(${(u)shared})
yaml_flags=()
if (( ${shared[(Ie)Rota/AppConfiguration.swift]} )); then
  use_yaml > "$test_dir/yaml.log" 2>&1 || { cat "$test_dir/yaml.log"; print "FAILED: the YAML package did not build"; exit 1; }
fi
swiftc=$(xcrun -f swiftc) && export SDKROOT=$(xcrun --show-sdk-path) || exit
target=$($swiftc -print-target-info | sed -n 's/^ *"triple": "\(.*\)",*$/\1/p' | head -1)
# Symbol names include the module's, so the shared objects and every test that
# links them are compiled as one module.
swift_flags=(-target $target -module-name RotaTests -parse-as-library $yaml_flags)

print "Compiling ${#shared} sources for ${#names} tests in $test_dir"
{
  print '{'
  for file in $shared; do print "  \"$file\": {\"object\": \"$objects/${file:t:r}.o\"},"; done
  print '  "": {}\n}'
} > "$objects/map.json"
$swiftc -c -j $jobs $swift_flags -output-file-map "$objects/map.json" $shared > "$test_dir/sources.log" 2>&1 || {
  errors_in "$test_dir/sources.log"; print "FAILED: the app sources did not compile"; exit 1
}
print "Sources compiled at $(elapsed)"

compile() {
  local name=$1 word dir="$test_dir/$1"
  local -a files link
  for word in ${=sources_of[$name]}; do
    if [[ $word == *.swift ]]; then files+=($word); link+=("$objects/${word:t:r}.o"); else link+=($word); fi
  done
  mkdir "$dir"
  # The swiftc driver would recompile every source, so ask its frontend for the
  # one new file and hand the driver only the linking.
  $swiftc -frontend -c -primary-file "Rota/Tests/$name.swift" $files -sdk "$SDKROOT" $swift_flags \
      -o "$objects/test-$name.o" > "$dir/compile.log" 2>&1 \
    && $swiftc -target $target "$objects/test-$name.o" $link $yaml_flags -o "$dir/$name" >> "$dir/compile.log" 2>&1
}
# LocalAPITests drives the real command-line helper.
if (( ${names[(Ie)LocalAPITests]} )); then
  $swiftc -target $target -parse-as-library Rota/MCPProtocol.swift Rota/MCPHelperMain.swift -o "$test_dir/rota-mcp" > "$test_dir/rota-mcp.log" 2>&1 ||
    { errors_in "$test_dir/rota-mcp.log"; print "FAILED: rota-mcp did not compile"; exit 1; }
fi
pool compile $names
print "Tests compiled at $(elapsed)\n"

# --- Run ---------------------------------------------------------------------
# A test passed only if its folder has a "passed" file.
run() {
  local name=$1 dir="$test_dir/$1" begin=$EPOCHREALTIME code result
  if [[ ! -x "$dir/$name" ]]; then
    result="did not compile"
  else
    perl -e 'alarm shift; exec @ARGV' $hang_limit "$dir/$name" ${${=args_of[$name]}/#OUT/$dir} > "$dir/output.log" 2>&1
    code=$?
    if (( code == 0 )); then touch "$dir/passed"; rm "${dir:?}/${name:?}"
    elif (( code == 142 )); then result="hung for ${hang_limit}s"
    elif (( code > 128 )); then result="crashed with SIG${signals[code - 127]}"
    else result="exited with $code"
    fi
  fi
  [[ -z $result ]] || print -r -- "$result" > "$dir/failure"
  printf '%-4s %6.1fs  %s\n' ${${result:+FAIL}:-ok} $(( EPOCHREALTIME - begin )) "$name${result:+: $result}"
}
run_serially() { local name; for name in "$@"; do run $name; done; }
one_by_one=() together=()
for name in $names; do
  if (( ${+is_serial[$name]} )); then one_by_one+=($name); else together+=($name); fi
done
run_serially $one_by_one &
pool run $together

# --- Report ------------------------------------------------------------------
failed=()
for name in $names; do [[ -e "$test_dir/$name/passed" ]] || failed+=($name); done
if (( ! ${#failed} )); then
  print "\nAll ${#names} tests passed in $(elapsed). Logs and screenshots: $test_dir"; exit 0
fi
for name in $failed; do
  dir="$test_dir/$name"
  print "\n--- $name $(cat "$dir/failure" 2>/dev/null || print 'did not finish')"
  if [[ -e "$dir/output.log" ]]; then tail -20 "$dir/output.log"; print "Full output: $dir/output.log"
  else errors_in "$dir/compile.log"; fi
done
print "\n${#failed} of ${#names} tests FAILED in $(elapsed): $failed"
exit 1
