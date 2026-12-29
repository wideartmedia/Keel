#!/bin/bash
# Autor: Sebastian Jętczak
# Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.
#
# Usage: scripts/build_dmg.sh              builds dist/Keel-<version>-macOS.dmg
#        scripts/build_dmg.sh --app FOLDER builds only the app into FOLDER
set -euo pipefail
cd "$(dirname "$0")/.."

work=$(mktemp -d "${TMPDIR:-/tmp}/keelbuild.XXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/Keel.app"

# Każdy klucz użyty w kodzie musi istnieć w każdym języku.
keys() { grep -oE '^"[^"]+" =' "resources/$1.lproj/Localizable.strings" | grep -v '"privacy.text"' | sort; }
for language in pl de es; do
    diff <(keys en) <(keys "$language") || { echo "Incomplete translation: $language" >&2; exit 1; }
done
for key in $(grep -ohE '(tr|Message)\("[A-Za-z0-9.]+"' src/App/*.swift | sed -E 's/.*"(.*)"/\1/' | sort -u); do
    grep -q "^\"$key\" =" resources/en.lproj/Localizable.strings || { echo "Missing text: $key" >&2; exit 1; }
done

echo "Compiling"
build="${KEEL_BUILD:-$work/build}"
if ! swift build -c release --product Keel --scratch-path "$build" > "$work/log" 2>&1; then
    grep -E 'error:' "$work/log" >&2 || tail -5 "$work/log" >&2
    exit 1
fi

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$build/release/Keel" "$app/Contents/MacOS/Keel"
strip -Sx "$app/Contents/MacOS/Keel"
cp scripts/Info.plist "$app/Contents/Info.plist"
cp PRIVACY_POLICY.md LICENSE "$app/Contents/Resources/"
cp -R resources/*.lproj "$app/Contents/Resources/"
[ -f THIRD_PARTY_NOTICES.txt ] && cp THIRD_PARTY_NOTICES.txt "$app/Contents/Resources/"
[ -f docs/assets/AppIcon.icns ] && cp docs/assets/AppIcon.icns "$app/Contents/Resources/"
codesign --force --sign - --options runtime --entitlements scripts/Keel.entitlements "$app" 2>/dev/null
codesign --verify --strict "$app"

if [ "${1:-}" = "--app" ]; then
    mkdir -p "$2"
    rm -rf "$2/Keel.app"
    ditto "$app" "$2/Keel.app"
    exit 0
fi

echo "Disk image"
version=$(plutil -extract CFBundleShortVersionString raw scripts/Info.plist)
mkdir -p "$work/image/.background"
ditto "$app" "$work/image/Keel.app"
ln -s /Applications "$work/image/Applications"
cp docs/assets/dmg-background.png "$work/image/.background/background.png"
hdiutil create -quiet -volname Keel -fs HFS+ -format UDRW -srcfolder "$work/image" "$work/raw.dmg"
volume=$(hdiutil attach -nobrowse -noautoopen "$work/raw.dmg" 2>/dev/null | grep -o '/Volumes/.*')
trap 'hdiutil detach -quiet "$volume" 2>/dev/null; rm -rf "$work"' EXIT
# Układ okna wskazuje tło przez ścieżkę woluminu, więc musi on mieć właściwą nazwę.
[ "$volume" = "/Volumes/Keel" ] || { echo "Eject the mounted Keel image first" >&2; exit 1; }
swift scripts/dmg_layout.swift "$volume" "$volume/.background/background.png"
rm -rf "$volume/.fseventsd"
hdiutil detach -quiet "$volume"
trap 'rm -rf "$work"' EXIT
mkdir -p dist
rm -f dist/Keel-*-macOS.dmg
hdiutil convert -quiet "$work/raw.dmg" -format UDZO -imagekey zlib-level=9 -o "dist/Keel-$version-macOS.dmg"
hdiutil verify -quiet "dist/Keel-$version-macOS.dmg"
echo "Done: dist/Keel-$version-macOS.dmg"
