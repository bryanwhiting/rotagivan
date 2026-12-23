#!/bin/zsh
set -euo pipefail

script_dir=${0:A:h}
build_dir="$script_dir/build"
app_dir="$build_dir/Rota.app"
certificate="$script_dir/.signing/certificate.pem"
# Signing identity, never ad hoc:
#   1. ROTA_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" (CI sets this), else
#   2. the Developer ID named in Rota/.signing/developer-id (scripts/developer-id-setup.sh
#      import writes it), else
#   3. the Apple Development identity named in Rota/.signing/apple-development
#      (scripts/apple-development-setup.sh use writes it; Xcode issues it for any Apple ID), else
#   4. the persistent self-signed "Rotagivan Development" identity pinned by certificate.pem.
# Apple-issued identities carry a team-pinned designated requirement, so local
# builds, releases and the in-app updater agree on one signer, macOS privacy
# grants survive a certificate renewal, and the Keychain trusts every build of
# the team instead of one build's code hash.
developer_id=${ROTA_SIGN_IDENTITY:-}
[[ -z $developer_id && -f "$script_dir/.signing/developer-id" ]] && developer_id=$(<"$script_dir/.signing/developer-id")
apple_development=
[[ -z $developer_id && -f "$script_dir/.signing/apple-development" ]] && apple_development=$(<"$script_dir/.signing/apple-development")
if [[ -n $apple_development ]]; then
  [[ $apple_development =~ '^Apple Development: .+ \([A-Z0-9]{10}\)$' ]] || {
    echo "Not an Apple Development identity name: $apple_development" >&2; exit 1; }
  signing_identity=$(security find-identity -v -p codesigning | grep -F "\"$apple_development\"" | head -1 | awk '{print $2}')
  [[ "$signing_identity" =~ '^[0-9A-F]{40}$' ]] || {
    echo "The Apple Development identity \"$apple_development\" is not in the Keychain. Run scripts/apple-development-setup.sh status." >&2; exit 1; }
  # The name's parenthetical identifies the person; the team is the certificate's OU.
  team_id=$(security find-certificate -a -Z -c "$apple_development" -p | awk -v h="$signing_identity" '
      /^SHA-1 hash:/ { keep = ($3 == h) } keep && /BEGIN CERTIFICATE/,/END CERTIFICATE/ { print }' \
    | openssl x509 -noout -subject -nameopt multiline | sed -n 's/^ *organizationalUnitName *= *//p')
  [[ $team_id =~ '^[A-Z0-9]{10}$' ]] || { echo "Could not read the team ID of \"$apple_development\"." >&2; exit 1; }
  designated="designated => identifier \"local.rota\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.1] and certificate leaf[subject.OU] = \"$team_id\""
  echo "Signing with $apple_development (team $team_id)"
elif [[ -n $developer_id ]]; then
  [[ $developer_id =~ '^Developer ID Application: .+ \(([A-Z0-9]{10})\)$' ]] || {
    echo "Not a Developer ID Application identity name: $developer_id" >&2; exit 1; }
  team_id=$match[1]
  signing_identity=$(security find-identity -v -p codesigning | grep -F "\"$developer_id\"" | head -1 | awk '{print $2}')
  [[ "$signing_identity" =~ '^[0-9A-F]{40}$' ]] || {
    echo "The Developer ID identity \"$developer_id\" is not in the Keychain. Run scripts/developer-id-setup.sh status." >&2; exit 1; }
  designated="designated => identifier \"local.rota\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"$team_id\""
  echo "Signing with $developer_id"
else
  [[ -f "$certificate" ]] || { echo "Stable signing is required. Run setup-signing.sh after approving local signing setup." >&2; exit 1; }
  signing_identity=$(openssl x509 -in "$certificate" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')
  [[ "$signing_identity" =~ '^[0-9A-Fa-f]{40}$' ]] || { echo "Invalid signing certificate fingerprint." >&2; exit 1; }
  security find-identity -v -p codesigning | grep -Fq "$signing_identity" || {
    echo "The saved signing identity is unavailable or untrusted. Restore it in Keychain; do not fall back to ad-hoc signing." >&2
    exit 1
  }
  designated="designated => identifier \"local.rota\" and certificate leaf = H\"$signing_identity\""
fi

sources=(
  "$script_dir/UIComponents.swift"
  "$script_dir/Models.swift"
  "$script_dir/HotkeyOrganizer.swift"
  "$script_dir/ActionTableRow.swift"
  "$script_dir/ActionCatalogSnapshot.swift"
  "$script_dir/HotkeyOrganizerView.swift"
  "$script_dir/MacroPack.swift"
  "$script_dir/MacroPackImport.swift"
  "$script_dir/ApplicationCommandEditor.swift"
  "$script_dir/AppOverrides.swift"
  "$script_dir/AppOverridesView.swift"
  "$script_dir/AppConfiguration.swift"
  "$script_dir/ConfigurationSettingsView.swift"
  "$script_dir/CredentialWorker.swift"
  "$script_dir/SyncCrypto.swift"
  "$script_dir/SyncStorage.swift"
  "$script_dir/EncryptedSettingsCore.swift"
  "$script_dir/EncryptedPreferences.swift"
  "$script_dir/SettingsPersistence.swift"
  "$script_dir/SettingsMerge.swift"
  "$script_dir/CloudSync.swift"
  "$script_dir/LocalSync.swift"
  "$script_dir/SettingsSync.swift"
  "$script_dir/AgentAccess.swift"
  "$script_dir/SyncSettingsView.swift"
  "$script_dir/CursorResponse.swift"
  "$script_dir/ScrollResponse.swift"
  "$script_dir/ScrollCurveEditor.swift"
  "$script_dir/MotionCurveEditor.swift"
  "$script_dir/TrackpadReport.swift"
  "$script_dir/TrackpadInputRouting.swift"
  "$script_dir/DeviceDiagnosticsCore.swift"
  "$script_dir/DeviceDiagnostics.swift"
  "$script_dir/ExplorerPointerLock.swift"
  "$script_dir/AppleTrackpadInput.swift"
  "$script_dir/TrackpadDistance.swift"
  "$script_dir/TrackpadDistanceControl.swift"
  "$script_dir/EventPoster.swift"
  "$script_dir/MacroPlayback.swift"
  "$script_dir/AppExplorerSelection.swift"
  "$script_dir/ExplorerApplicationCatalog.swift"
  "$script_dir/ApplicationIndex.swift"
  "$script_dir/ApplicationIndexObservation.swift"
  "$script_dir/BrowserBookmarks.swift"
  "$script_dir/BrowserURLDispatcher.swift"
  "$script_dir/ChromeHistory.swift"
  "$script_dir/ExplorerDestinationPicker.swift"
  "$script_dir/WebsiteFavicon.swift"
  "$script_dir/WindowTiling.swift"
  "$script_dir/ExplorerAppearance.swift"
  "$script_dir/MediaControls.swift"
  "$script_dir/ActionPicker.swift"
  "$script_dir/BindingEditor.swift"
  "$script_dir/HUDLayerHotkeyEditor.swift"
  "$script_dir/VoiceActions.swift"
  "$script_dir/TemporaryIntention.swift"
  "$script_dir/VoiceMicrophoneAdmission.swift"
  "$script_dir/VoiceInputDevice.swift"
  "$script_dir/LocalIntentionSpeech.swift"
  "$script_dir/NoteDictationSession.swift"
  "$script_dir/TemporaryIntentionView.swift"
  "$script_dir/VoiceRecognition.swift"
  "$script_dir/OpenAIRealtime.swift"
  "$script_dir/LauncherActions.swift"
  "$script_dir/LocalUsageCore.swift"
  "$script_dir/LocalUsageTracker.swift"
  "$script_dir/LocalUsageView.swift"
  "$script_dir/AppExplorer.swift"
  "$script_dir/FocusTimer.swift"
  "$script_dir/AppExplorerSettingsView.swift"
  "$script_dir/GestureEngine.swift"
  "$script_dir/DoubleTapSwipe.swift"
  "$script_dir/SwipeDirectionClassification.swift"
  "$script_dir/LayerActionAssignmentsEditor.swift"
  "$script_dir/GestureCalibration.swift"
  "$script_dir/GestureCalibrationView.swift"
  "$script_dir/HIDManager.swift"
  "$script_dir/SlackChannels.swift"
  "$script_dir/HotKeyManager.swift"
  "$script_dir/CalibrationSettingsView.swift"
  "$script_dir/AccessibilitySetup.swift"
  "$script_dir/OnboardingView.swift"
  "$script_dir/UpdateChecker.swift"
  "$script_dir/UpdateButton.swift"
  "$script_dir/Uninstaller.swift"
  "$script_dir/MCPProtocol.swift"
  "$script_dir/MCPSettingsTools.swift"
  "$script_dir/MCPBridge.swift"
  "$script_dir/MCPSettingsView.swift"
  "$script_dir/ContentView.swift"
  "$script_dir/ShortcutRecorder.swift"
  "$script_dir/RotaApp.swift"
)

mkdir -p "$app_dir/Contents/MacOS"
mkdir -p "$app_dir/Contents/Resources"
yaml_dir="$script_dir/../YAML"
python3 "$script_dir/build-provenance.py" --repo "$script_dir/.." \
  --template "$script_dir/Info.plist" --output "$app_dir/Contents/Info.plist" \
  --manifest "$app_dir/Contents/Resources/BuildProvenance.json" -- \
  "${sources[@]}" "$script_dir/MCPHelperMain.swift" "$script_dir/build.sh" "$script_dir/build-provenance.py" \
  "$script_dir/DrawIcon.swift" "$script_dir/DefaultConfiguration.yaml" \
  "$script_dir/MacroPacks" "$script_dir/RustSearch/search.rs" "$yaml_dir/Package.swift" "$yaml_dir/Package.resolved" \
  "$yaml_dir/Sources" "$yaml_dir/LibYAML-LICENSE.txt"
swift build --package-path "$yaml_dir" -c release --product ConfigurationYAML
yaml_build=$(swift build --package-path "$yaml_dir" -c release --show-bin-path)
install -m 644 "$script_dir/DefaultConfiguration.yaml" "$app_dir/Contents/Resources/DefaultConfiguration.yaml"
rm -rf "$app_dir/Contents/Resources/MacroPacks" && cp -R "$script_dir/MacroPacks" "$app_dir/Contents/Resources/MacroPacks"
install -m 644 "$yaml_dir/.build/checkouts/Yams/LICENSE" "$app_dir/Contents/Resources/Yams-LICENSE.txt"
install -m 644 "$yaml_dir/LibYAML-LICENSE.txt" "$app_dir/Contents/Resources/LibYAML-LICENSE.txt"
xcrun swift "$script_dir/DrawIcon.swift" "$build_dir/Rota.iconset"
iconutil -c icns "$build_dir/Rota.iconset" -o "$app_dir/Contents/Resources/Rota.icns"
rustc --edition 2021 -O --crate-type cdylib "$script_dir/RustSearch/search.rs" -o "$app_dir/Contents/Resources/librota_search.dylib"
codesign --force --timestamp=none --sign "$signing_identity" "$app_dir/Contents/Resources/librota_search.dylib"
xcrun swiftc -O -parse-as-library \
  -I "$yaml_build/Modules" -I "$yaml_build" -L "$yaml_build" -lConfigurationYAML \
  -lsqlite3 \
  -I "$yaml_dir/.build/checkouts/Yams/Sources/CYaml/include" \
  -framework AppKit \
  -framework CoreServices \
  -framework AVFoundation \
  -framework Speech \
  -framework SwiftUI \
  -framework Carbon \
  -framework IOKit \
  -framework ServiceManagement \
  -framework Security \
  "${sources[@]}" \
  -o "$app_dir/Contents/MacOS/Rota"
# Stdio MCP helper that agents launch; it forwards tool calls to the running app.
xcrun swiftc -O -parse-as-library "$script_dir/MCPProtocol.swift" "$script_dir/MCPHelperMain.swift" \
  -o "$app_dir/Contents/MacOS/rota-mcp"
codesign --force --timestamp=none --sign "$signing_identity" --identifier "local.rota.mcp" "$app_dir/Contents/MacOS/rota-mcp"
python3 "$script_dir/build-provenance.py" --repo "$script_dir/.." \
  --manifest "$app_dir/Contents/Resources/BuildProvenance.json" --verify
codesign --force --timestamp=none --sign "$signing_identity" --requirements "=$designated" "$app_dir"
codesign --verify --deep --strict "$app_dir"
codesign -dr - "$app_dir"
echo "$app_dir"
