#!/bin/bash
# Makes dist/macos/Watcher.dmg from a finished `flutter build macos --release`.
#   tool/package-macos.sh [path/to/Watcher.app]
#
# 1. copies the app to dist/macos/stage, so the build folder stays as Flutter left it
# 2. puts our engine and the torrent helper in it (macos/bundle-engine.sh), and the licence texts
# 3. signs every nested binary, then the app, inside out
# 4. builds a compressed disk image with a shortcut to /Applications
#
# WATCHER_MAC_ARCH=arm64 makes an Apple silicon only app instead (Watcher-arm64.dmg): the
# universal build thinned to arm64 (ditto --arch), with the arm64 engine and torrent helper.
# Universal (the default) runs on Intel Macs too, and is about twice the size.
#
# Signing identity: MAC_SIGN_IDENTITY (the certificate's name or SHA-1, already in an unlocked
# keychain, as the release workflow sets up). Without it the app is signed ad hoc ("-"), which
# Apple silicon needs at the very least. No hardened runtime and no notarisation: both only
# matter with a paid Apple Developer ID.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILT="${1:-$ROOT/build/macos/Build/Products/Release/Watcher.app}"
OUT="$ROOT/dist/macos"
STAGE="$OUT/stage"
APP="$STAGE/Watcher.app"
IDENTITY="${MAC_SIGN_IDENTITY:--}"
ENTITLEMENTS="$ROOT/macos/Runner/Release.entitlements"
ARCH="${WATCHER_MAC_ARCH:-universal}"
case "$ARCH" in
  universal) DMG="$OUT/Watcher.dmg" ;;
  arm64)
    DMG="$OUT/Watcher-arm64.dmg"
    export WATCHER_ENGINE="${WATCHER_ENGINE:-$ROOT/engine/out/macos/arm64/libmpv.2.dylib}"
    export WATCHER_TORRENT="${WATCHER_TORRENT:-$ROOT/torrent/target/aarch64-apple-darwin/release/watcher-torrent}" ;;
  *) echo "WATCHER_MAC_ARCH must be universal or arm64, not $ARCH"; exit 1 ;;
esac

[ -d "$BUILT" ] || { echo "No app at $BUILT; run flutter build macos --release first"; exit 1; }

rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
# ditto keeps the framework symlinks and extended attributes intact; for arm64 it also keeps only
# that half of every universal binary.
if [ "$ARCH" = "arm64" ]; then
  ditto --arch arm64 "$BUILT" "$APP"
else
  ditto "$BUILT" "$APP"
fi
bash "$ROOT/macos/bundle-engine.sh" "$APP"
# The licence texts (engine, fonts, torrent helper's crates), also inside the app's assets, where
# anyone can open them: Watcher.app/Contents/Resources/licences. Before signing, which seals them.
[ -f "$ROOT/assets/licences/ffmpeg.txt" ] || { echo "No licence texts in $ROOT/assets/licences"; exit 1; }
rm -rf "$APP/Contents/Resources/licences"
mkdir -p "$APP/Contents/Resources/licences"
cp "$ROOT"/assets/licences/*.txt "$APP/Contents/Resources/licences/"

sign() { codesign --force --timestamp=none --sign "$IDENTITY" "$@"; }

if [ "$IDENTITY" = "-" ]; then echo "Signing ad hoc"; else echo "Signing with the Watcher certificate"; fi
# Inside out: loose dylibs, then frameworks, then helper programs, then the app itself.
find "$APP/Contents/Frameworks" -maxdepth 1 -type f -name '*.dylib' -print0 |
  while IFS= read -r -d '' lib; do sign "$lib"; done
find "$APP/Contents/Frameworks" -maxdepth 1 -type d -name '*.framework' -print0 |
  while IFS= read -r -d '' fw; do sign "$fw"; done
for helper in "$APP/Contents/MacOS/"*; do
  [ "$(basename "$helper")" = "Watcher" ] || sign "$helper"
done
sign --entitlements "$ENTITLEMENTS" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign --display --verbose=2 "$APP" 2>&1 | grep -E '^(Identifier|Authority|Signature)=' || true

ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Watcher" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"
rm -rf "$STAGE"
# The disk image itself is signed too, so a damaged download is caught when it is opened.
codesign --force --timestamp=none --sign "$IDENTITY" "$DMG" || true
echo "Made $DMG ($ARCH)"
