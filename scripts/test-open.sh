#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .build/checks
stage=$(mktemp -d "$PWD/.build/checks/reopen.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/ReopenFixture.app"
mkdir -p "$app/Contents/MacOS"
xcrun swiftc -parse-as-library Tests/LayoutChecks/ReopenFixture.swift -o "$app/Contents/MacOS/ReopenFixture"
xcrun swiftc -parse-as-library Sources/BarNest/Core/{PanelApplication,MenuBarItem,Preferences,StateMetrics,WindowServer,AccessibilityCatalog}.swift Tests/LayoutChecks/OpenChecks.swift -o "$stage/OpenChecks"
for agent in false true; do
    cat > "$app/Contents/Info.plist" <<PLIST
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.barnest.reopen-fixture</string>
<key>CFBundleExecutable</key><string>ReopenFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><$agent/>
</dict></plist>
PLIST
    codesign --force --sign - "$app"
    "$stage/OpenChecks" "$app/Contents/MacOS/ReopenFixture"
done
