#!/bin/zsh
set -euo pipefail
script_dir=${0:A:h}
manifest=("${@:A}")
cd "$script_dir/.."
source Rota/test-sources.sh
python3 "$script_dir/Tests/test_build_provenance.py"
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/rota-provenance.XXXXXX")
trap 'rm -rf "$test_dir"' EXIT
xcrun swiftc -j 4 -module-cache-path "$test_dir/modules" \
  "${core[@]}" "$script_dir/Tests/AppVersionTests.swift" -framework Security -o "$test_dir/AppVersionTests"
"$test_dir/AppVersionTests" "${manifest[@]}"
