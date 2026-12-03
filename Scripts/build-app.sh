#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

swift build --configuration release
bin_dir="$(swift build --configuration release --show-bin-path)"
mkdir -p "$root/dist"
staging="$(mktemp -d "$root/dist/.judesk.XXXXXX")"
trap 'rm -rf "$staging"' EXIT

bundle="$staging/Judesk.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
install -m 755 "$bin_dir/Judesk" "$bundle/Contents/MacOS/Judesk"
install -m 644 Scripts/Info.plist "$bundle/Contents/Info.plist"

iconset="$staging/Judesk.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
    retina_size=$((size * 2))
    sips -z "$size" "$size" Assets/Judesk.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$retina_size" "$retina_size" Assets/Judesk.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$bundle/Contents/Resources/Judesk.icns"

codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"

if [[ -d "$root/dist/Judesk.app" ]]; then
    mv "$root/dist/Judesk.app" "$staging/previous.app"
fi
if ! mv "$bundle" "$root/dist/Judesk.app"; then
    if [[ -d "$staging/previous.app" ]]; then
        mv "$staging/previous.app" "$root/dist/Judesk.app"
    fi
    exit 1
fi

printf '%s\n' "$root/dist/Judesk.app"
