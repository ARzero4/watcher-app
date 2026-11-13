#!/usr/bin/env bash
# Builds the torrent helper for Android phones (arm64, older 32-bit arm) and the emulator (x86_64),
# as the library the app loads (src/lib.rs, watcher_torrent_start), and puts each where the APK
# picks it up: android/app/src/main/jniLibs/<abi>/libwatcher_torrent.so. Built with the "android"
# profile (Cargo.toml): release, with hashing and TLS built for speed.
#
#   ANDROID_NDK_HOME=<sdk>/ndk/28.2.13676358 torrent/build-android.sh
#
# Needs: rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
#        cargo install cargo-ndk
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
libs="$here/../android/app/src/main/jniLibs"
cd "$here"
cargo ndk -t arm64-v8a -t armeabi-v7a -t x86_64 -P 24 build --profile android --lib
for pair in arm64-v8a:aarch64-linux-android armeabi-v7a:armv7-linux-androideabi x86_64:x86_64-linux-android; do
  abi="${pair%%:*}"
  triple="${pair#*:}"
  mkdir -p "$libs/$abi"
  cp "target/$triple/android/libwatcher_torrent.so" "$libs/$abi/libwatcher_torrent.so"
  echo "$abi: $(wc -c < "$libs/$abi/libwatcher_torrent.so") bytes"
done
