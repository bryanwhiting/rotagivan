#!/bin/bash
set -euo pipefail
script_dir="$(cd "$(dirname "$0")" && pwd)"
cd "$script_dir/.."
source Rota/test-sources.sh
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/rota-usage.XXXXXX")"
trap 'rm -f "$test_dir/usage-tests" "$test_dir/instrumentation-tests"; rmdir "$test_dir"' EXIT
xcrun swiftc "$script_dir/LocalUsageCore.swift" "$script_dir/Tests/LocalUsageTests.swift" -o "$test_dir/usage-tests"
"$test_dir/usage-tests"
xcrun swiftc "${core[@]}" "$script_dir/EventPoster.swift" "$script_dir/MacroPlayback.swift" \
  "$script_dir/Tests/ActionUsageInstrumentationTests.swift" -framework AppKit -framework Security -o "$test_dir/instrumentation-tests"
"$test_dir/instrumentation-tests"
