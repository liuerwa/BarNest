#!/bin/zsh
set -euo pipefail
TASK_ROOT="${0:A:h:h}"
cd "$TASK_ROOT"
mkdir -p .build/checks
xcrun swiftc -swift-version 5 -parse-as-library Sources/BarNest/Core/*.swift Sources/BarNest/UI/*.swift Tests/LayoutChecks/LayoutChecks.swift -o .build/checks/LayoutChecks
.build/checks/LayoutChecks
