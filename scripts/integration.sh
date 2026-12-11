#!/bin/zsh
set -euo pipefail
TASK_ROOT="${0:A:h:h}"
cd "$TASK_ROOT"
# Run fixture.sh in another terminal first. Quit BarNest and other menu bar
# managers. The harness uses isolated preferences and operates only its fixture.
INTEGRATION_DIR="$TASK_ROOT/.build/BarNestIntegration.app"
mkdir -p "$INTEGRATION_DIR/Contents/MacOS"
INTEGRATION_SOURCES=(Sources/BarNest/Core/*.swift Sources/BarNest/UI/*.swift Tests/Integration/Integration.swift)
xcrun swiftc -swift-version 5 -parse-as-library "${INTEGRATION_SOURCES[@]}" -o "$INTEGRATION_DIR/Contents/MacOS/BarNestIntegration"
cat > "$INTEGRATION_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.barnest.integration</string>
<key>CFBundleExecutable</key><string>BarNestIntegration</string>
<key>CFBundleName</key><string>BarNest Integration</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$INTEGRATION_DIR"
"$INTEGRATION_DIR/Contents/MacOS/BarNestIntegration" "$@"
python3 - <<'PY'
import json, sys
r = json.load(open('/tmp/barnest-integration.json'))
sys.exit(0 if r['passed'] else 1)
PY
