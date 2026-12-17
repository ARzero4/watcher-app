#!/bin/bash
# Puts our own engine and the torrent helper into a built Watcher.app.
#   macos/bundle-engine.sh build/macos/Build/Products/Release/watcher.app
#
# Why after the build rather than instead of media_kit_libs_macos_video:
# media_kit_video's macOS plugin links against "Mpv.framework" when it is compiled, and it only
# compiles its real video code (rather than an empty stub) when a media_kit_libs_* package is
# present. So the media_kit package stays in pubspec and supplies Mpv.framework at build time,
# and this script then swaps the library inside that framework for ours (engine/out/macos,
# built by engine/macos/build.sh) and removes the FFmpeg/libass/... frameworks that only
# media_kit's own copy needed. Ours has all of those linked in.
#
# This runs after `flutter build macos` instead of as an Xcode build phase because CocoaPods'
# "[CP] Embed Pods Frameworks" phase is added at the end of the target and would copy media_kit's
# library back over ours. Signing happens afterwards (tool/package-macos.sh), because every
# change here breaks the existing signatures.
set -euo pipefail

APP="${1:?usage: bundle-engine.sh path/to/watcher.app}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENGINE="${WATCHER_ENGINE:-$ROOT/engine/out/macos/libmpv.2.dylib}"
TORRENT="${WATCHER_TORRENT:-$ROOT/torrent/target/universal/watcher-torrent}"
FW="$APP/Contents/Frameworks"

[ -d "$FW/Mpv.framework" ] || { echo "No Mpv.framework in $FW; did media_kit_libs_video build?"; exit 1; }

# Follows framework symlinks (Mpv.framework/Mpv -> Versions/Current/Mpv) to the real file.
real() { python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$1"; }

# The @rpath frameworks a binary needs, and theirs, and so on.
rpath_frameworks() {
  local seen=" " queue=("$1") bin dep name
  while [ ${#queue[@]} -gt 0 ]; do
    bin="${queue[0]}"; queue=("${queue[@]:1}")
    while read -r dep _; do
      case "$dep" in
        @rpath/*.framework/*)
          name="${dep#@rpath/}"; name="${name%%.framework/*}"
          if [ "$name" != "Mpv" ] && [[ "$seen" != *" $name "* ]] && [ -d "$FW/$name.framework" ]; then
            seen="$seen$name "
            queue+=("$(real "$FW/$name.framework/$name")")
          fi ;;
      esac
    done < <(otool -L "$bin" | tail -n +2)
  done
  echo "$seen"
}

if [ -f "$ENGINE" ]; then
  mpv_bin="$(real "$FW/Mpv.framework/Mpv")"
  mpv_id="$(otool -D "$mpv_bin" | sed -n 2p)"
  old_deps="$(rpath_frameworks "$mpv_bin")"
  cp "$ENGINE" "$mpv_bin"
  chmod u+w "$mpv_bin"
  # Keep the name media_kit_video was linked against, so it finds ours in the same place.
  install_name_tool -id "$mpv_id" "$mpv_bin"
  # The app's own program links media_kit's frameworks too (CocoaPods adds every pod framework to
  # it), so those it names stay; only the ones nothing but media_kit's libmpv needed go. Ours has
  # all of them built in, and macOS's two-level names keep each library on its own copies.
  app_deps=" "
  for exe in "$APP/Contents/MacOS/"*; do
    file "$exe" | grep -q 'Mach-O' || continue
    while read -r dep _; do
      case "$dep" in
        @rpath/*.framework/*) name="${dep#@rpath/}"; app_deps="$app_deps${name%%.framework/*} " ;;
      esac
    done < <(otool -L "$exe" | tail -n +2)
  done
  for name in $old_deps; do
    if [[ "$app_deps" == *" $name "* ]]; then
      echo "Keeping media_kit's $name.framework (the app's program links it)"
    else
      echo "Removing media_kit's $name.framework (our engine has it built in)"
      rm -rf "$FW/$name.framework"
    fi
  done
  echo "Engine: $ENGINE -> $mpv_bin ($mpv_id)"
  # Nothing left in the bundle may point at a framework we just removed.
  missing=0
  while IFS= read -r -d '' bin; do
    file "$bin" | grep -q 'Mach-O' || continue
    while read -r dep _; do
      case "$dep" in
        @rpath/*.framework/*)
          name="${dep#@rpath/}"; name="${name%%.framework/*}"
          [ -d "$FW/$name.framework" ] || { echo "MISSING $dep (needed by $bin)"; missing=1; } ;;
      esac
    done < <(otool -L "$bin" | tail -n +2)
  done < <(find "$APP/Contents/MacOS" "$FW" -type f -print0)
  [ $missing -eq 0 ] || exit 1
else
  if [ "${WATCHER_REQUIRE_ENGINE:-0}" = "1" ]; then
    echo "Missing $ENGINE; run engine/macos/build.sh"; exit 1
  fi
  echo "Warning: $ENGINE not found, keeping media_kit's own libmpv."
fi

if [ -f "$TORRENT" ]; then
  # lib/player/torrents.dart looks beside the executable: Watcher.app/Contents/MacOS.
  cp "$TORRENT" "$APP/Contents/MacOS/watcher-torrent"
  chmod 755 "$APP/Contents/MacOS/watcher-torrent"
  echo "Torrent helper: $TORRENT"
else
  if [ "${WATCHER_REQUIRE_ENGINE:-0}" = "1" ]; then
    echo "Missing $TORRENT; build it with cargo for both Mac CPUs and lipo them"; exit 1
  fi
  echo "Warning: $TORRENT not found, the app will run without torrents."
fi
