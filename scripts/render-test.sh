#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache

# Tests/Render.swift supplies the entry point, so never launch the real app here.
app_sources=()
for file in Sources/App/*.swift; do
  if [[ "$file" != "Sources/App/main.swift" ]]; then
    app_sources+=("$file")
  fi
done

xcrun swiftc -swift-version 5 -DTEST_RESOURCES -DRENDER_TEST \
  -module-cache-path .build/module-cache \
  Sources/Core/*.swift "${app_sources[@]}" Tests/Render.swift \
  -o .build/render-test
.build/render-test
