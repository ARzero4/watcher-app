#!/bin/bash
# Builds the same LGPL libmpv as engine/windows.Dockerfile, for macOS: FFmpeg with every sound
# decoder and mpv on top, leaving out FFmpeg's and mpv's GPL parts. Every library is built
# static and linked into one libmpv dylib, so the only things it needs at run time are Apple's
# own system libraries and frameworks.
#
# Usage, on a Mac with Xcode command line tools and Homebrew:
#   engine/macos/build.sh            builds for this Mac's CPU into engine/out/macos/<arch>/
#   engine/macos/build.sh merge      joins engine/out/macos/arm64 and x86_64 into one universal
#                                    engine/out/macos/libmpv.2.dylib with lipo
#   engine/macos/build.sh check      lists what engine/out/macos/libmpv.2.dylib links to
#
# CI builds arm64 on a macos-15 runner and x86_64 on a macos-15-intel runner, then merges.
# Building natively on each CPU avoids cross-compiling FFmpeg, dav1d and libplacebo.
#
# Keep these versions in step with engine/windows.Dockerfile. CI caches the result by a hash
# of this file, so changing a version here rebuilds the engine.
set -euo pipefail

ZLIB=v1.3.2
FREETYPE=VER-2-15-0
FRIBIDI=v1.0.18
HARFBUZZ=15.0.0
LIBASS=0.17.5
DAV1D=1.5.4
LIBPLACEBO=v7.387.0
FFMPEG=n9.0.2
MPV=v0.41.0

# Flutter 3.47's macOS template targets macOS 12, so the engine does too.
export MACOSX_DEPLOYMENT_TARGET=12.0

HERE="$(cd "$(dirname "$0")" && pwd)"
OUT_ROOT="$HERE/../out/macos"

# Which libraries a dylib may link to: Apple's own, nothing from Homebrew or a build folder.
check() {
  local lib="$1" bad=0
  echo "== $lib"
  lipo -info "$lib"
  otool -D "$lib" | tail -n +2
  while read -r dep _; do
    case "$dep" in
      /usr/lib/*|/System/Library/*|@rpath/libmpv.2.dylib) echo "   ok  $dep" ;;
      *) echo "   BAD $dep"; bad=1 ;;
    esac
  done < <(otool -L "$lib" | tail -n +2)
  return $bad
}

if [ "${1:-}" = "merge" ]; then
  mkdir -p "$OUT_ROOT"
  lipo -create "$OUT_ROOT/arm64/libmpv.2.dylib" "$OUT_ROOT/x86_64/libmpv.2.dylib" \
       -output "$OUT_ROOT/libmpv.2.dylib"
  cp -R "$OUT_ROOT/arm64/include" "$OUT_ROOT/" 2>/dev/null || true
  check "$OUT_ROOT/libmpv.2.dylib"
  exit 0
fi
if [ "${1:-}" = "check" ]; then
  check "$OUT_ROOT/libmpv.2.dylib"
  exit $?
fi

ARCH="$(uname -m)"
JOBS="$(sysctl -n hw.ncpu)"
WORK="${WATCHER_ENGINE_WORK:-$HOME/watcher-engine-build}/$ARCH"
PREFIX="$WORK/prefix"
SRC="$WORK/src"
OUT="$OUT_ROOT/$ARCH"
mkdir -p "$PREFIX/lib/pkgconfig" "$PREFIX/bin" "$SRC" "$OUT"

for tool in meson ninja nasm pkg-config cmake; do
  command -v "$tool" >/dev/null || { echo "Missing $tool: brew install meson ninja nasm pkgconf cmake"; exit 1; }
done

# libplacebo generates its OpenGL loader with Jinja; keep it in a private Python environment
# so Homebrew's own Python stays untouched.
if [ ! -x "$WORK/venv/bin/python3" ]; then
  python3 -m venv "$WORK/venv"
  "$WORK/venv/bin/pip" install --quiet jinja2 markupsafe
fi
export PATH="$WORK/venv/bin:$PATH"

# Everything links statically into one dylib, so builds need each library's own dependencies,
# and only our own prefix is searched, so nothing from Homebrew sneaks in.
REAL_PKG_CONFIG="$(command -v pkg-config)"
printf '#!/bin/sh\nexec "%s" --static "$@"\n' "$REAL_PKG_CONFIG" > "$PREFIX/bin/pkg-config"
chmod +x "$PREFIX/bin/pkg-config"
export PATH="$PREFIX/bin:$PATH"
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"
unset PKG_CONFIG_PATH
# Meson, configure and make all read these from the environment.
export CFLAGS="-I$PREFIX/include -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
export CXXFLAGS="$CFLAGS" OBJCFLAGS="$CFLAGS"
export LDFLAGS="-L$PREFIX/lib -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"

MESON=(meson setup build --prefix "$PREFIX" --buildtype release --default-library static --libdir lib)

fetch() { # fetch <dir> <tag> <url> [extra git args]
  local dir="$1" tag="$2" url="$3"; shift 3
  rm -rf "${SRC:?}/${dir:?}"
  git clone --quiet --depth 1 -b "$tag" "$@" "$url" "$SRC/$dir"
  cd "$SRC/$dir"
}

fetch zlib "$ZLIB" https://github.com/madler/zlib
./configure --prefix="$PREFIX" --static
make -j"$JOBS" install

fetch freetype "$FREETYPE" https://github.com/freetype/freetype
"${MESON[@]}" -Dbrotli=disabled -Dbzip2=disabled -Dharfbuzz=disabled -Dpng=disabled -Dzlib=system
ninja -C build install

fetch fribidi "$FRIBIDI" https://github.com/fribidi/fribidi
"${MESON[@]}" -Ddocs=false -Dbin=false -Dtests=false
ninja -C build install

fetch harfbuzz "$HARFBUZZ" https://github.com/harfbuzz/harfbuzz
"${MESON[@]}" -Dtests=disabled -Ddocs=disabled -Dglib=disabled -Dgobject=disabled -Dcairo=disabled \
  -Dicu=disabled -Dfreetype=enabled -Dutilities=disabled -Dcoretext=disabled
ninja -C build install

fetch libass "$LIBASS" https://github.com/libass/libass
"${MESON[@]}" -Dfontconfig=disabled -Ddirectwrite=disabled -Dcoretext=enabled -Dasm=enabled -Dtest=disabled
ninja -C build install

fetch dav1d "$DAV1D" https://github.com/videolan/dav1d
"${MESON[@]}" -Denable_tools=false -Denable_tests=false
ninja -C build install

fetch libplacebo "$LIBPLACEBO" https://github.com/haasn/libplacebo --recurse-submodules --shallow-submodules
"${MESON[@]}" -Dvulkan=disabled -Dd3d11=disabled -Dopengl=enabled -Dshaderc=disabled -Dglslang=disabled \
  -Ddemos=false -Dtests=false -Dlcms=disabled -Dlibdovi=disabled -Ddovi=disabled -Dxxhash=disabled
ninja -C build install
# libplacebo is C++, and its pkg-config file doesn't say so. On macOS the C++ library is
# Apple's own libc++, linked dynamically from /usr/lib.
sed -i '' '/^Libs.private:/d' "$PREFIX/lib/pkgconfig/libplacebo.pc"
echo 'Libs.private: -lc++' >> "$PREFIX/lib/pkgconfig/libplacebo.pc"

# FFmpeg: TLS through Apple's Secure Transport (as schannel on Windows), hardware decoding
# through VideoToolbox. Homebrew libraries FFmpeg would otherwise find on its own are turned off.
fetch FFmpeg "$FFMPEG" https://github.com/FFmpeg/FFmpeg
./configure --prefix="$PREFIX" --pkg-config="$PREFIX/bin/pkg-config" \
  --extra-cflags="$CFLAGS" --extra-ldflags="$LDFLAGS" \
  --enable-static --disable-shared --disable-programs --disable-doc --disable-debug \
  --disable-avdevice --disable-encoders --disable-muxers --enable-muxer=spdif \
  --enable-securetransport --enable-libdav1d --enable-zlib --enable-iconv \
  --enable-videotoolbox --enable-audiotoolbox \
  --disable-lzma --disable-bzlib --disable-sdl2 --disable-xlib --disable-libxcb \
  --disable-appkit --disable-avfoundation --disable-coreimage --disable-metal --disable-vulkan
make -j"$JOBS"
make install

# mpv: libmpv only, no GPL parts, no Swift (the Swift code is for mpv's own window, which
# media_kit doesn't use). gl-cocoa is what the render API and VideoToolbox interop need.
fetch mpv "$MPV" https://github.com/mpv-player/mpv
meson setup build --prefix "$PREFIX" --buildtype release --libdir lib \
  -Dlibmpv=true -Dcplayer=false -Dgpl=false -Dlua=disabled -Djavascript=disabled \
  -Dvulkan=disabled -Dshaderc=disabled -Dspirv-cross=disabled \
  -Dcocoa=enabled -Dgl=enabled -Dgl-cocoa=enabled -Dvideotoolbox-gl=enabled -Dvideotoolbox-pl=disabled \
  -Dswift-build=disabled -Dmacos-cocoa-cb=disabled -Dmacos-media-player=disabled -Dmacos-touchbar=disabled \
  -Dcoreaudio=enabled -Daudiounit=disabled -Davfoundation=disabled \
  -Dlibarchive=disabled -Drubberband=disabled -Djpeg=disabled -Dlcms2=disabled -Duchardet=disabled \
  -Dzimg=disabled -Dlibbluray=disabled -Ddvdnav=disabled -Dcdda=disabled -Dsdl2-audio=disabled \
  -Dsdl2-video=disabled -Dsdl2-gamepad=disabled -Dmanpage-build=disabled -Dhtml-build=disabled \
  -Dpdf-build=disabled
ninja -C build

# The dylib names itself by @rpath, so whatever app bundles it decides where it lives.
# macos/bundle-engine.sh renames it again to match the Mpv.framework media_kit expects.
lib="$(find build -maxdepth 1 -name 'libmpv.2*.dylib' | head -n 1)"
cp -L "$lib" "$OUT/libmpv.2.dylib"
chmod u+w "$OUT/libmpv.2.dylib"
strip -x "$OUT/libmpv.2.dylib"
install_name_tool -id @rpath/libmpv.2.dylib "$OUT/libmpv.2.dylib"
# Editing a dylib breaks the signature the linker gave it, and Apple silicon refuses to load
# unsigned code, so sign it again ad hoc. The app's packaging signs it properly later.
codesign --force --sign - "$OUT/libmpv.2.dylib"
rm -rf "$OUT/include" && mkdir -p "$OUT/include/mpv"
cp include/mpv/client.h include/mpv/render.h include/mpv/render_gl.h include/mpv/stream_cb.h "$OUT/include/mpv/"
# Every library is static, so nothing besides Apple's should be listed; fail loudly otherwise.
check "$OUT/libmpv.2.dylib"
echo "Built $OUT/libmpv.2.dylib"
