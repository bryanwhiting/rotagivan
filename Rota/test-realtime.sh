#!/bin/zsh
set -euo pipefail
script_dir=${0:A:h}
cd "$script_dir/.."
test_dir=$(mktemp -d /tmp/rota-realtime.XXXXXX)
rustc --edition 2021 -O --crate-type cdylib "$script_dir/RustSearch/search.rs" -o "$test_dir/librota_search.dylib"
source Rota/test-sources.sh
xcrun swiftc -j 4 -module-cache-path "$test_dir/modules" "${hud[@]}" Rota/Tests/RealtimeLauncherTests.swift -framework AppKit -framework SwiftUI -framework AVFoundation -framework CoreGraphics -framework IOKit -framework Carbon -framework CoreServices -framework Security -o "$test_dir/mock-tests"
"$test_dir/mock-tests" "$test_dir/librota_search.dylib"
if [[ "${1:-}" == "--ui" ]]; then
    bundle="$test_dir/RealtimeTest.app"
    mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
    cp "$test_dir/librota_search.dylib" "$bundle/Contents/Resources/"
    cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>RealtimeTest</string><key>CFBundleIdentifier</key><string>local.rota.realtime-test</string></dict></plist>
PLIST
    xcrun swiftc -j 4 -module-cache-path "$test_dir/modules" "${hud[@]}" Rota/Tests/RealtimeLauncherUISmoke.swift -framework AppKit -framework SwiftUI -framework AVFoundation -framework CoreGraphics -framework IOKit -framework Carbon -framework CoreServices -framework Security -o "$bundle/Contents/MacOS/RealtimeTest"
    "$bundle/Contents/MacOS/RealtimeTest" "$test_dir/realtime.png"
fi
print "Mock tests only: no microphone, credential reads, API requests, or actual action execution. Evidence: $test_dir"
