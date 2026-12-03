#!/bin/zsh
set -euo pipefail
archive=${1:A}
output=${2:A}
staging=$(mktemp -d "${TMPDIR:-/tmp}/barnest-dmg.XXXXXXXX")
trap 'rm -rf "$staging"' EXIT
mkdir "$staging/volume"
/usr/bin/ditto -x -k "$archive" "$staging/volume"
/usr/bin/codesign --verify --deep --strict "$staging/volume/BarNest.app"
ln -s /Applications "$staging/volume/Applications"
/usr/bin/hdiutil create -quiet -format UDZO -fs HFS+ -volname 'BarNest 小栏' -srcfolder "$staging/volume" "$staging/BarNest.dmg"
/usr/bin/hdiutil verify -quiet "$staging/BarNest.dmg"
mv -f "$staging/BarNest.dmg" "$output"
