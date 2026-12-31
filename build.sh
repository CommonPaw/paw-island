#!/bin/bash
# Builds Paw Island.app (release) into build/, or into the directory given as the first argument.
set -euo pipefail
OUT="${1:-build}"
[[ "$OUT" = /* ]] || [ -z "${1:-}" ] || OUT="$PWD/$OUT"
cd "$(dirname "$0")"

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/PawIsland"

# Put together and signed outside the project: under Documents, Finder and file providers keep tagging
# the folder, and codesign refuses such tags.
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Paw Island.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PawIsland"
strip -x "$APP/Contents/MacOS/PawIsland"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp Helper/mrhelper.pl "$APP/Contents/Resources/"
cp Vendor/SwiftTerm/LICENSE "$APP/Contents/Resources/SwiftTerm-LICENSE.txt"
# Loaded by /usr/bin/perl, which is arm64e on Apple silicon.
clang -arch arm64e -arch arm64 -dynamiclib -fobjc-arc -O2 -Wall -Wno-unused-parameter \
  -framework Foundation -framework ImageIO -framework CoreGraphics \
  -o "$APP/Contents/Resources/mrhelper.dylib" Helper/mrhelper.m

# A real identity keeps permissions across rebuilds; ad-hoc otherwise.
IDENTITY="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -1)"
sign() { xattr -cr "$APP"; codesign --force --sign "$1" "$APP/Contents/Resources/mrhelper.dylib" && codesign --force --sign "$1" "$APP"; }
if [ -z "$IDENTITY" ] || ! sign "$IDENTITY" 2>/dev/null; then
  echo "note: signing ad-hoc"
  sign -
fi
codesign --verify --deep --strict "$APP"
mkdir -p "$OUT"
rm -rf "$OUT/Paw Island.app"
ditto "$APP" "$OUT/Paw Island.app"
echo "built $OUT/Paw Island.app"
