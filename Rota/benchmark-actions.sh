#!/bin/zsh
set -euo pipefail
script_dir=${0:A:h}
cd "$script_dir/.."
benchmark_dir=$(mktemp -d /private/tmp/rota-action-benchmark.XXXXXX)
source Rota/test-sources.sh
# Compile without the app, input managers, real settings, or live providers.
xcrun swiftc -O -j 4 "${actions[@]}" Rota/ActionCatalogSnapshot.swift \
  Rota/Tests/ActionCatalogBenchmark.swift \
  -framework AppKit -framework Carbon -framework Security -o "$benchmark_dir/ActionCatalogBenchmark"
"$benchmark_dir/ActionCatalogBenchmark"
