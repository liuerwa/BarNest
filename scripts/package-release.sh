#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)
output="$PWD/build/releases/$version"
BARNEST_BUILD_DIR="$output" ./scripts/build.sh release
archive="$output/BarNest-$version-macOS-universal.zip"
/usr/bin/ditto -c -k --keepParent "$output/BarNest.app" "$archive"
xcrun swift Tools/sign-release.swift "$archive"
./scripts/make-dmg.sh "$archive" "$output/BarNest.dmg"
(cd "$output" && shasum -a 256 "${archive:t}" BarNest.dmg > SHA256SUMS)
print "Release assets: $output"
