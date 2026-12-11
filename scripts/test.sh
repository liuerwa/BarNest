#!/bin/zsh
set -euo pipefail
TASK_ROOT="${0:A:h:h}"
cd "$TASK_ROOT"
mkdir -p .build/checks
xcrun swiftc -swift-version 5 -parse-as-library \
  Sources/BarNest/Core/Preferences.swift \
  Sources/BarNest/Core/LayoutPlanning.swift \
  Sources/BarNest/Core/MenuBarEvents.swift \
  Sources/BarNest/Core/IconCapture.swift \
  Sources/BarNest/Core/StateMetrics.swift \
  Sources/BarNest/Core/MenuBarItem.swift \
  Sources/BarNest/Core/WindowServer.swift \
  Sources/BarNest/Core/AccessibilityCatalog.swift \
  Tests/CoreChecks/CoreChecks.swift -o .build/checks/CoreChecks
.build/checks/CoreChecks
