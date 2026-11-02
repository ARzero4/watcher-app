#!/usr/bin/env bash
# Inside watcher-linux-build (see tool/package-linux.sh): builds the Linux bundle from the
# project, mounted read-only at /src, in a copy of its own so nothing in the project changes.
#   linux-build.sh <bundle folder> [more flutter build arguments]
set -euo pipefail
bundle=$1
shift

rm -rf /work && mkdir -p /work
tar -C /src -cf - \
  --exclude=./.git --exclude=./build --exclude=./.dart_tool --exclude=./dist --exclude=./screens \
  --exclude=./server --exclude=./torrent/target --exclude=./engine/out/windows \
  --exclude=./linux/flutter/ephemeral --exclude=./android --exclude=./macos --exclude=./windows \
  --exclude=./.flutter-plugins-dependencies . | tar -C /work -xf -
if [ -f /src/dist/linux/torrent/watcher-torrent ]; then
  mkdir -p /work/dist/linux/torrent
  cp /src/dist/linux/torrent/watcher-torrent /work/dist/linux/torrent/
fi

cd /work
flutter pub get --enforce-lockfile
flutter build linux --release "$@"
# The engine must be ours, and the plugin must look for it beside itself.
readelf -d build/linux/x64/release/bundle/lib/libmedia_kit_video_plugin.so | grep -E 'NEEDED.*mpv|RUNPATH'
rm -rf "$bundle"
cp -a build/linux/x64/release/bundle "$bundle"
