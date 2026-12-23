#!/bin/zsh
set -euo pipefail
script_dir=${0:A:h}
cd "$script_dir/.."
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/rota-typing.XXXXXX")
# Native UI/FSEvents need the logged-in macOS session. No installed app is changed.
rustc --edition 2021 -O --test "$script_dir/RustSearch/search.rs" -o "$test_dir/rust-tests"
"$test_dir/rust-tests" --nocapture
bundle="$test_dir/TypingTest.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
rustc --edition 2021 -O --crate-type cdylib "$script_dir/RustSearch/search.rs" -o "$bundle/Contents/Resources/librota_search.dylib"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>TypingTest</string><key>CFBundleIdentifier</key><string>local.rota.typing-test</string></dict></plist>
PLIST
xcrun swiftc -O -module-cache-path "$test_dir/modules" Rota/ExplorerApplicationCatalog.swift Rota/Tests/TypingSearchTests.swift -framework AppKit -o "$test_dir/bridge-tests"
"$test_dir/bridge-tests" "$bundle/Contents/Resources/librota_search.dylib"
source Rota/test-sources.sh
xcrun swiftc -j 4 -module-cache-path "$test_dir/modules" "${hud[@]}" Rota/Tests/TypingLauncherUISmoke.swift -framework AppKit -framework SwiftUI -framework AVFoundation -framework CoreGraphics -framework IOKit -framework Carbon -framework CoreServices -framework Security -o "$bundle/Contents/MacOS/TypingTest"
"$bundle/Contents/MacOS/TypingTest" "$test_dir/search.png"
print "Search screenshot and test binaries: $test_dir"
