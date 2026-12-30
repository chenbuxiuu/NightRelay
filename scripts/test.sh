#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache

xcrun swiftc -swift-version 5 -DTEST_RESOURCES \
  -module-cache-path .build/module-cache \
  Sources/Core/*.swift Sources/Bridge/Receiver.swift \
  Tests/Scenarios.swift Tests/Integration.swift Tests/LanguageTests.swift Tests/ProviderTests.swift \
  -o .build/offline-tests
.build/offline-tests
