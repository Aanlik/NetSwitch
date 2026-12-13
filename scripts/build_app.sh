#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
bin="$(swift build -c release --show-bin-path)"
mkdir -p dist
stage="$(mktemp -d "$PWD/dist/.build.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/NetSwitch.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
install -m 755 "$bin/NetSwitch" "$app/Contents/MacOS/NetSwitch"
install -m 644 Resources/Info.plist "$app/Contents/Info.plist"
cp -R Resources/*.lproj "$app/Contents/Resources/"
iconset="$stage/NetSwitch.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Assets/NetSwitch.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size * 2))" "$((size * 2))" Assets/NetSwitch.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/NetSwitch.icns"
xattr -dr com.apple.quarantine "$app"
codesign --force --sign "${CODESIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
if [[ -e dist/NetSwitch.app ]]; then
    mv dist/NetSwitch.app "$stage/previous.app"
fi
if ! mv "$app" dist/NetSwitch.app; then
    if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" dist/NetSwitch.app; fi
    exit 1
fi
printf '\n%s\n' "$PWD/dist/NetSwitch.app"
