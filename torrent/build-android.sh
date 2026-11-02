#!/usr/bin/env bash
# Builds the torrent helper for Android phones (arm64, older 32-bit arm) and the emulator (x86_64),
# and puts each where the APK picks it up: android/app/src/main/jniLibs/<abi>/libwatcher_torrent.so.
# Android only unpacks files named like libraries, so the program travels under that name.
#
#   ANDROID_NDK_HOME=<sdk>/ndk/28.2.13676358 torrent/build-android.sh
#
# Needs: rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
#        cargo install cargo-ndk
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
libs="$here/../android/app/src/main/jniLibs"
cd "$here"
cargo ndk -t arm64-v8a -t armeabi-v7a -t x86_64 -P 24 build --release
for pair in arm64-v8a:aarch64-linux-android armeabi-v7a:armv7-linux-androideabi x86_64:x86_64-linux-android; do
  abi="${pair%%:*}"
  triple="${pair#*:}"
  mkdir -p "$libs/$abi"
  cp "target/$triple/release/watcher-torrent" "$libs/$abi/libwatcher_torrent.so"
  echo "$abi: $(wc -c < "$libs/$abi/libwatcher_torrent.so") bytes"
done
