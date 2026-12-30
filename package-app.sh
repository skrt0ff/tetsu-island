#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release -j 2
bin="$(swift build -c release --show-bin-path)/TetsuIsland"
test -x "$bin"
mkdir -p Build
stage="$(mktemp -d "$PWD/Build/.staged.XXXXXX")"
app="$stage/Tetsu Island.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/TetsuIsland"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
cp THIRD_PARTY_NOTICES.md "$app/Contents/Resources/THIRD_PARTY_NOTICES.md"
plutil -lint "$app/Contents/Info.plist" Resources/TetsuIsland.entitlements
codesign --force --sign - --entitlements Resources/TetsuIsland.entitlements "$app"
codesign --verify --strict --verbose=2 "$app"
dest="$PWD/Build/Tetsu Island.app"
if [[ -e "$dest" ]]; then
  backup="$PWD/Build/.previous.$(date +%Y%m%d-%H%M%S).app-backup"
  mv "$dest" "$backup"
fi
mv "$app" "$dest"
rmdir "$stage"
printf 'Built and signed: %s\n' "$dest"
