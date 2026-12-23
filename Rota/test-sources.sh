# Source sets shared by test.sh, the test-*.sh scripts and the benchmarks.
# Sourced (from zsh or bash) with the repository root as the working directory.

# Settings model; nearly everything needs it.
core=(Rota/{Models,AppOverrides,CursorResponse,ScrollResponse,TrackpadDistance,SwipeDirectionClassification,CredentialWorker}.swift)
# Trackpad reports through gesture recognition to posted events.
gestures=("${core[@]}" Rota/{TrackpadReport,EventPoster,MacroPlayback,DoubleTapSwipe,GestureEngine}.swift)
# Installed-app catalog and its live index.
apps=(Rota/{ExplorerApplicationCatalog,ApplicationIndex,ApplicationIndexObservation}.swift)
# Rows of the Actions table, without its views.
actions=("${core[@]}" "${apps[@]}" Rota/{HotkeyOrganizer,HotKeyManager,SyncCrypto,VoiceActions,ActionTableRow}.swift)
# YAML configuration and its storage.
config=("${core[@]}" Rota/{HotKeyManager,AppConfiguration,SyncStorage}.swift)
# Encrypted sync engines on top of the configuration.
sync=("${config[@]}" Rota/{SyncCrypto,SettingsMerge,CloudSync,LocalSync,VoiceActions,ExplorerApplicationCatalog}.swift)
# Shortcut and action pickers.
pickers=("${core[@]}" "${apps[@]}" Rota/{HotKeyManager,ShortcutRecorder,ActionPicker,BindingEditor,UIComponents}.swift)
# The whole HUD: input, layers, launcher, voice and its editors.
hud=("${gestures[@]}" "${apps[@]}"
  Rota/{UIComponents,TemporaryIntention,TemporaryIntentionView,VoiceMicrophoneAdmission,VoiceInputDevice}.swift
  Rota/{NoteDictationSession,VoiceActions,VoiceRecognition,OpenAIRealtime,SyncCrypto,LauncherActions}.swift
  Rota/{GestureCalibration,GestureCalibrationView,AppExplorerSelection,AppExplorer,AppExplorerSettingsView}.swift
  Rota/{HotKeyManager,ShortcutRecorder,ActionPicker,BindingEditor,HotkeyOrganizer,HUDLayerHotkeyEditor}.swift
  Rota/{BrowserBookmarks,BrowserURLDispatcher,ChromeHistory,ExplorerDestinationPicker,WebsiteFavicon}.swift
  Rota/{WindowTiling,ExplorerAppearance,MediaControls,AppOverridesView,SlackChannels,FocusTimer}.swift
  Rota/{TrackpadInputRouting,AppleTrackpadInput,ExplorerPointerLock,AccessibilitySetup,DeviceDiagnosticsCore,HIDManager}.swift)
# The HUD plus the Actions table views.
organizer=("${hud[@]}"
  Rota/{AppConfiguration,SyncStorage,ActionTableRow,ActionCatalogSnapshot,HotkeyOrganizerView}.swift
  Rota/{MacroPack,MacroPackImport,ApplicationCommandEditor}.swift)
# Everything build.sh puts in the app, minus its entry point.
app=()
while IFS= read -r source; do
  [[ $source == RotaApp.swift ]] || app+=("Rota/$source")
done < <(sed -n '/^sources=(/,/^)/s/^  "$script_dir\/\([^"]*\.swift\)"$/\1/p' Rota/build.sh)

# Builds the YAML package and sets yaml_flags, which any set containing
# AppConfiguration.swift needs. ROTA_YAML_DIR points at another checkout's YAML
# directory that is already built, which saves the build in a git worktree.
use_yaml() {
  local dir=${ROTA_YAML_DIR:-YAML} build
  [[ -n ${ROTA_YAML_DIR:-} ]] || swift build --package-path "$dir" -c release --product ConfigurationYAML || return
  build=$(swift build --package-path "$dir" -c release --show-bin-path) || return
  yaml_flags=(-I "$build/Modules" -I "$dir/.build/checkouts/Yams/Sources/CYaml/include" -L "$build" -lConfigurationYAML)
}
