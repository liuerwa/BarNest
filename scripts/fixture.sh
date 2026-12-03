#!/bin/zsh
set -euo pipefail
TASK_ROOT="${0:A:h:h}"
cd "$TASK_ROOT"
FIXTURE_DIR="$TASK_ROOT/.build/BarNestFixture.app"
mkdir -p "$FIXTURE_DIR/Contents/MacOS"
xcrun swiftc -swift-version 5 -parse-as-library Tests/IntegrationFixture/Fixture.swift -o "$FIXTURE_DIR/Contents/MacOS/BarNestFixture"
cat > "$FIXTURE_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.barnest.fixture</string>
<key>CFBundleExecutable</key><string>BarNestFixture</string>
<key>CFBundleName</key><string>BarNest Test Fixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$FIXTURE_DIR"
exec "$FIXTURE_DIR/Contents/MacOS/BarNestFixture"
