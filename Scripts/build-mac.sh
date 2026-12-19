#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dest="${1:-$PWD/.build/One Public.app}"
case "$dest" in /*) ;; *) dest="$PWD/$dest";; esac
cache="${ONE_PUBLIC_CACHE:-${TMPDIR:-/tmp}/one-public-build-$UID}"
mkdir -p "$cache" "$(dirname "$dest")"
stage=$(mktemp -d "$cache/job.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
export COPYFILE_DISABLE=1
app="$stage/One Public.app"
res="$app/Contents/Resources"
mkdir -p "$res/Source/Apple" "$app/Contents/MacOS"
cp Apple/Mac/Info.plist "$app/Contents/"
cp Apple/Assets/Ridge.png "$res/"
for folder in Mac Shared Assets; do
    mkdir -p "$res/Source/Apple/$folder"
    for src in "Apple/$folder/"*.{swift,png,plist,entitlements}; do
        if [ -f "$src" ]; then cp "$src" "$res/Source/Apple/$folder/"; fi
    done
done
mkdir -p "$res/Source/Scripts"
cp Scripts/build-mac.sh "$res/Source/Scripts/"
icons="$stage/One.iconset"; mkdir -p "$icons"
for n in 16 32 128 256 512; do
    sips -z "$n" "$n" Apple/Assets/One.png --out "$icons/icon_${n}x${n}.png" >/dev/null
    sips -z "$((n*2))" "$((n*2))" Apple/Assets/One.png --out "$icons/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil --convert icns -o "$res/One.icns" "$icons"
# One signed application for Intel and Apple silicon.
for arch in arm64 x86_64; do
    xcrun swiftc -swift-version 5 -parse-as-library -target "$arch-apple-macosx15.0" \
        -module-cache-path "$cache/modules" -j 4 -O -whole-module-optimization -module-name OnePublic \
        -file-prefix-map "$PWD"=. Apple/Shared/*.swift Apple/Mac/*.swift -o "$stage/$arch"
done
xcrun lipo -create "$stage/arm64" "$stage/x86_64" -output "$app/Contents/MacOS/OnePublic"
identity="${ONE_PUBLIC_SIGN_ID:--}"
codesign --force --options runtime --timestamp=none --entitlements Apple/Mac/One.entitlements --sign "$identity" "$app"
codesign --verify --strict "$app"
if [ -e "$dest" ]; then
    echo "Build destination must be new: $dest" >&2
    exit 1
fi
mv "$app" "$dest"
echo "$dest"
