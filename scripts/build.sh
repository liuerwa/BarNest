#!/bin/zsh
set -euo pipefail
TASK_ROOT="${0:A:h:h}"
cd "$TASK_ROOT"
BUILD_CONFIG="${1:-release}"
if [[ "$BUILD_CONFIG" != release && "$BUILD_CONFIG" != debug ]]; then
  print -u2 'Usage: scripts/build.sh [release|debug]'
  exit 2
fi
# Compile directly: no package downloads, Xcode project, or SwiftPM manifest
# loader is required. Package.swift remains available for standard IDE setups.
BINARY_DIR="$TASK_ROOT/.build/$BUILD_CONFIG"
mkdir -p "$BINARY_DIR"
SWIFT_FLAGS=(-swift-version 5 -module-name BarNest)
if [[ "$BUILD_CONFIG" == release ]]; then
  SWIFT_FLAGS+=(-O)
else
  SWIFT_FLAGS+=(-Onone -g)
fi
SWIFT_SOURCES=(Sources/BarNest/**/*.swift)
if [[ "$BUILD_CONFIG" == release ]]; then
  for arch in arm64 x86_64; do
    xcrun swiftc "${SWIFT_FLAGS[@]}" -target "$arch-apple-macos14.0" "${SWIFT_SOURCES[@]}" -o "$BINARY_DIR/BarNest-$arch"
  done
  xcrun lipo -create "$BINARY_DIR/BarNest-arm64" "$BINARY_DIR/BarNest-x86_64" -output "$BINARY_DIR/BarNest"
else
  xcrun swiftc "${SWIFT_FLAGS[@]}" -target "$(uname -m)-apple-macos14.0" "${SWIFT_SOURCES[@]}" -o "$BINARY_DIR/BarNest"
fi
APP_DIR="${BARNEST_BUILD_DIR:-$TASK_ROOT/build}/BarNest.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BINARY_DIR/BarNest" "$APP_DIR/Contents/MacOS/BarNest.new"
mv -f "$APP_DIR/Contents/MacOS/BarNest.new" "$APP_DIR/Contents/MacOS/BarNest"
cp Resources/Info.plist "$APP_DIR/Contents/Info.plist"
ICON_DIR="$TASK_ROOT/.build/AppIcon.iconset"
if [[ ! -f "$TASK_ROOT/.build/AppIcon.icns" || scripts/make-icon.swift -nt "$TASK_ROOT/.build/AppIcon.icns" ]]; then
  xcrun swift scripts/make-icon.swift "$ICON_DIR"
  iconutil -c icns "$ICON_DIR" -o "$TASK_ROOT/.build/AppIcon.icns"
fi
cp "$TASK_ROOT/.build/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
cp Resources/UpdatePublicKey LICENSE THIRD_PARTY_NOTICES.md "$APP_DIR/Contents/Resources/"
# Reuse a local signing identity so privacy grants survive rebuilds. An ad-hoc
# signature is sufficient to run, but macOS may request permission again.
SIGN_IDENTITY="${BARNEST_SIGN_IDENTITY:--}"
codesign --force --sign "$SIGN_IDENTITY" --identifier local.barnest.mac "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
print "Built: $APP_DIR"
