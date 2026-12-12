#!/usr/bin/env bash
# Builds Watcher for x86_64 Linux and packs it as dist/linux/Watcher-x86_64.AppImage, all inside
# Docker, so it works the same from Windows (Git Bash), macOS or Linux. See docs/linux.md.
#
#   tool/package-linux.sh                    release: dist/linux/Watcher-x86_64.AppImage and
#                                            dist/linux/bundle/ (the same files, unpacked)
#   tool/package-linux.sh --preview <dir>    a self-test build (no sign-in, saves pictures to
#                                            /shots), as <dir>/Watcher-preview-x86_64.AppImage
#
# It builds what's missing first: engine/out/linux (our libmpv), dist/linux/torrent (the torrent
# helper) and the watcher-linux-build image. Delete those to rebuild them. The torrent helper is
# also rebuilt when it's older than torrent/src or torrent/Cargo.lock; an engine older than its
# build files in engine/ is only warned about (it takes an hour: delete engine/out/linux to rebuild).
#
# Version: WATCHER_VERSION (x.y.z; the release workflow sets it from the tag), otherwise the
# x.y.z of `version:` in pubspec.yaml. Build number: WATCHER_BUILD_NUMBER, otherwise the +n
# there, otherwise 1. The app gets both, plus --dart-define=WATCHER_VERSION for its update check.
#
# A release's code is obfuscated, and its symbols are kept in dist/symbols/<version>/linux, never
# packed. They turn a stack trace from that release (from the "*** *** ***" line down) back into
# names: flutter symbolize -i trace.txt -d dist/symbols/<version>/linux/app.linux-x64.symbols,
# or, where that can't read the snapshot's layout, each frame's "virt" address through
# llvm-symbolizer --obj=<that file> 0x<virt> (addr2line -f -e <that file> works too).
set -euo pipefail

if [ -z "${WATCHER_IN_DOCKER:-}" ]; then
  root=$(cd "$(dirname "$0")/.." && pwd)
  cd "$root"
  # tr: pubspec.yaml may have Windows line endings.
  pubspec_version=$(tr -d '\r' < pubspec.yaml | sed -nE 's/^version:[[:space:]]*([^[:space:]#]+).*/\1/p' | head -n 1)
  version=${WATCHER_VERSION:-${pubspec_version%%+*}}
  build_number=${WATCHER_BUILD_NUMBER:-}
  if [ -z "$build_number" ] && [ "$pubspec_version" != "${pubspec_version#*+}" ]; then
    build_number=${pubspec_version#*+}
  fi
  build_number=${build_number:-1}
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    { echo "Version must look like 1.2.3, got '$version' (WATCHER_VERSION or pubspec.yaml)"; exit 1; }
  [[ "$build_number" =~ ^[0-9]+$ ]] ||
    { echo "Build number must be a whole number, got '$build_number'"; exit 1; }
  echo "Packaging Watcher $version (build $build_number)"
  # Git Bash would rewrite the container's paths; Docker wants the Windows form of ours.
  export MSYS_NO_PATHCONV=1
  host() { if pwd -W >/dev/null 2>&1; then (cd "$1" && pwd -W); else (cd "$1" && pwd); fi; }
  out=dist/linux
  mode=release
  if [ "${1:-}" = "--preview" ]; then
    mode=preview
    out=${2:?a folder for the preview AppImage}
  fi
  mkdir -p "$out" dist/linux
  # Only this build's symbols: older ones of the same version would match none of it.
  symbols=dist/symbols/$version/linux
  if [ "$mode" = release ]; then rm -rf "$symbols"; fi
  mkdir -p "$symbols"
  # Files of $2... newer than $1 (the first found), or nothing.
  newer_than() { local built=$1; shift; find "$@" -type f -newer "$built" -print 2>/dev/null | head -n 1; }
  if [ -f engine/out/linux/libmpv.so.2 ]; then
    stale=$(newer_than engine/out/linux/libmpv.so.2 engine/linux.Dockerfile engine/ffmpeg-films.sh \
      engine/linux-pkg-config engine/static-pkg-config)
    [ -z "$stale" ] || echo "WARNING: engine/out/linux/libmpv.so.2 is older than $stale; delete engine/out/linux to rebuild it"
  else
    docker build -f engine/linux.Dockerfile --output engine/out/linux engine
  fi
  stale=
  if [ -f dist/linux/torrent/watcher-torrent ]; then
    stale=$(newer_than dist/linux/torrent/watcher-torrent torrent/src torrent/Cargo.lock torrent/Cargo.toml torrent/build.rs)
    [ -z "$stale" ] || echo "The torrent helper is older than $stale: building it again"
  fi
  if [ ! -f dist/linux/torrent/watcher-torrent ] || [ -n "$stale" ]; then
    docker build -f tool/linux-torrent.Dockerfile --output dist/linux/torrent torrent
    # Docker may give it the time of a cached layer; it's as new as its sources now.
    touch dist/linux/torrent/watcher-torrent
  fi
  docker build -q -t watcher-linux-build -f tool/linux-build.Dockerfile tool >/dev/null
  exec docker run --rm -e WATCHER_IN_DOCKER=1 -e WATCHER_MODE="$mode" \
    -e WATCHER_VERSION="$version" -e WATCHER_BUILD_NUMBER="$build_number" \
    -v "$(host "$root"):/src:ro" -v "$(host "$out"):/out" -v "$(host "$symbols"):/symbols" \
    -v watcher-linux-pub:/root/.pub-cache \
    watcher-linux-build bash /src/tool/package-linux.sh
fi

# ---- Inside watcher-linux-build ----
mode=${WATCHER_MODE:-release}
version=${WATCHER_VERSION:?the host side passes WATCHER_VERSION}
versioned=(--build-name "$version" --build-number "${WATCHER_BUILD_NUMBER:-1}"
  "--dart-define=WATCHER_VERSION=$version")
if [ "$mode" = preview ]; then
  name=Watcher-preview
  bash /src/tool/linux-build.sh /tmp/bundle "${versioned[@]}" \
    --dart-define=WATCHER_PREVIEW=true --dart-define=WATCHER_SHOTS=/shots
else
  name=Watcher
  bash /src/tool/linux-build.sh /tmp/bundle "${versioned[@]}" --obfuscate --split-debug-info=/symbols
fi

# Libraries a desktop always has (or that must match the system, like GL, glibc, GTK and the
# sound and TLS stacks) stay out; anything else the app needs goes inside.
system='^(ld-linux.*|linux-vdso|libc|libm|libdl|libpthread|librt|libresolv|libutil|libanl|libmvec|libnsl|libstdc\+\+|libgcc_s|libGL.*|libEGL.*|libOpenGL|libGLES.*|libdrm.*|libgbm|libwayland-.*|libX.*|libxcb.*|libxkbcommon.*|libgtk-3|libgdk-3|libgdk_pixbuf-2\.0|libglib-2\.0|libgobject-2\.0|libgio-2\.0|libgmodule-2\.0|libgthread-2\.0|libpango.*|libcairo.*|libatk.*|libatspi|libharfbuzz.*|libfontconfig|libfreetype|libfribidi|libpixman-1|libpng16|libz|libexpat|libffi|libmount|libblkid|libselinux|libpcre2-.*|libdbus-1|libsystemd|libuuid|libthai|libdatrie|libgraphite2|libbrotli.*|libbz2|libepoxy|libjpeg|libtiff|libwebp.*|libsharpyuv|libdeflate|libLerc|libjbig|liblzma|libzstd|liblz4|libcap|libgcrypt|libgpg-error|libudev|libasound|libpulse.*|libsndfile|libgnutls|libnettle|libhogweed|libgmp|libp11-kit|libtasn1|libidn2|libunistring|libcloudproviders|libtinysparql.*|libtracker.*|libcolord.*|libxml2|libicu.*|libavahi.*|libcups|libkrb5.*|libk5crypto|libcom_err|libgssapi.*|libkeyutils|libsqlite3)\.so'

app=/tmp/$name.AppDir
rm -rf "$app"
cp -a /tmp/bundle "$app"
elves() {
  find "$app" -type f \( -name '*.so*' -o -name watcher -o -name watcher-torrent \) |
    while read -r f; do file -b "$f" | grep -q ELF && echo "$f"; done
}
# Each file's own direct dependencies only: what a system library needs is the system's business.
links() {
  elves | while read -r f; do
    needed=" $(readelf -d "$f" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p' | tr '\n' ' ') "
    LD_LIBRARY_PATH="$app/lib" ldd "$f" | awk -v n="$needed" 'index(n, " " $1 " ") || /not found/'
  done
}
bundled=()
for _ in 1 2 3 4; do
  while read -r lib path; do
    base=$(basename "$lib")
    if [[ "$base" =~ $system ]] || [ -e "$app/lib/$base" ]; then continue; fi
    cp -L "$path" "$app/lib/$base"
    bundled+=("$base")
  done < <(links | awk '/=> \//{print $1, $3}' | sort -u)
done
missing=$(links | grep 'not found' | sort -u || true)
[ -z "$missing" ] || { echo "Unresolved libraries: $missing"; exit 1; }
echo "Bundled from the system: ${bundled[*]:-none}"

# Every library in lib/ looks beside itself first, so nothing from the build machine's paths
# and no other copy of libmpv on the user's system is picked up.
for so in "$app"/lib/*.so*; do patchelf --set-rpath '$ORIGIN' "$so"; done

cat > "$app/AppRun" <<'EOF'
#!/bin/sh
here="$(dirname "$(readlink -f "$0")")"
exec "$here/watcher" "$@"
EOF
chmod +x "$app/AppRun" "$app/watcher"
[ ! -f "$app/watcher-torrent" ] || chmod +x "$app/watcher-torrent"
cat > "$app/watcher.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Watcher
Comment=Films and series
Exec=watcher
Icon=watcher
Categories=AudioVideo;Video;Player;
StartupWMClass=dev.abhiman.watcher
Terminal=false
X-AppImage-Version=$version
EOF
# The same picture as the Windows icon: the largest PNG inside app_icon.ico.
python3 -I - /src/windows/runner/resources/app_icon.ico "$app/watcher.png" <<'EOF'
import struct, sys
data = open(sys.argv[1], 'rb').read()
count = struct.unpack('<HHH', data[:6])[2]
best = None
for i in range(count):
    w, h, _, _, _, _, size, at = struct.unpack('<BBBBHHII', data[6 + 16 * i:22 + 16 * i])
    if data[at:at + 4] == b'\x89PNG' and (best is None or (w or 256) > best[0]):
        best = (w or 256, data[at:at + size])
open(sys.argv[2], 'wb').write(best[1])
EOF
cp "$app/watcher.png" "$app/.DirIcon"

# zstd (the only compressor appimagetool's mksquashfs and the runtime have) at level 19 in 1 MB
# blocks, rather than its default level in 128 KB blocks: about 2 MB smaller, and unpacking the
# whole AppImage took no longer (about 0.2 s either way).
VERSION=$version ARCH=x86_64 appimagetool --no-appstream --runtime-file /opt/appimage/runtime-x86_64 \
  --mksquashfs-opt -b --mksquashfs-opt 1M --mksquashfs-opt -Xcompression-level --mksquashfs-opt 19 \
  "$app" "/out/$name-x86_64.AppImage"
if [ "$mode" = release ]; then
  rm -rf /out/bundle
  cp -a /tmp/bundle /out/bundle
  for so in /out/bundle/lib/*.so*; do patchelf --set-rpath '$ORIGIN' "$so"; done
fi
ls -l "/out/$name-x86_64.AppImage" "$app/lib/libmpv.so.2"
echo "Version $version"
