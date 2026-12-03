#!/bin/zsh
set -euo pipefail
TASK_ROOT="${0:A:h:h}"
cd "$TASK_ROOT"
BUILD_CONFIG="${1:-release}"
if [[ "$BUILD_CONFIG" != release && "$BUILD_CONFIG" != debug ]]; then
  print -u2 'Usage: scripts/build.sh [release|debug]'
  exit 2
fi
swift build -c "$BUILD_CONFIG"
BINARY_DIR="$(swift build -c "$BUILD_CONFIG" --show-bin-path)"
APP_DIR="$TASK_ROOT/build/BarNest.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BINARY_DIR/BarNest" "$APP_DIR/Contents/MacOS/BarNest"
cp Resources/Info.plist "$APP_DIR/Contents/Info.plist"
# Reuse a local signing identity so privacy grants survive rebuilds. An ad-hoc
# signature is sufficient to run, but macOS may request permission again.
SIGN_IDENTITY="${BARNEST_SIGN_IDENTITY:--}"
codesign --force --sign "$SIGN_IDENTITY" --identifier local.barnest.mac "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
print "Built: $APP_DIR"
