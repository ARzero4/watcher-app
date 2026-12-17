#!/bin/bash
# Joins the two Mac engines (engine/out/macos/arm64 and x86_64, built by engine/macos/build.sh on
# each CPU) into one universal engine/out/macos/libmpv.2.dylib, and checks it links to nothing
# outside the system and itself.
#
# Kept apart from build.sh, whose hash is the engines' cache key in the release workflow: a change
# here doesn't rebuild them (about 30 Mac minutes).
#
# otool -L on a universal file lists each CPU's half under a header line of its own
# ("... (architecture arm64):"); build.sh's own check read the second one as a library.
set -euo pipefail

OUT_ROOT="$(cd "$(dirname "$0")/../out" && pwd)/macos"
lib="$OUT_ROOT/libmpv.2.dylib"

lipo -create "$OUT_ROOT/arm64/libmpv.2.dylib" "$OUT_ROOT/x86_64/libmpv.2.dylib" -output "$lib"
cp -R "$OUT_ROOT/arm64/include" "$OUT_ROOT/" 2>/dev/null || true
cp -R "$OUT_ROOT/arm64/licences" "$OUT_ROOT/" 2>/dev/null || true

echo "== $lib"
lipo -info "$lib"
bad=0
for arch in arm64 x86_64; do
  while read -r dep _; do
    case "$dep" in
      *:) ;;
      /usr/lib/*|/System/Library/*|@rpath/libmpv.2.dylib) echo "   ok  ($arch) $dep" ;;
      *) echo "   BAD ($arch) $dep"; bad=1 ;;
    esac
  done < <(otool -arch "$arch" -L "$lib" | tail -n +2)
done
exit $bad
