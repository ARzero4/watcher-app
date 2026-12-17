#!/bin/bash
# Builds the same LGPL libmpv as engine/windows.Dockerfile, for macOS: FFmpeg with every sound
# decoder, libcurl for mpv's network backend, and mpv on top, leaving out FFmpeg's and mpv's GPL
# parts. Every library is built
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

ZLIB=v1.4
FREETYPE=VER-2-15-0
FRIBIDI=v1.0.18
HARFBUZZ=15.2.0
LIBASS=0.17.5
DAV1D=1.5.5
LIBPLACEBO=v7.387.0
# FFmpeg n9.0.3, by the tag's commit.
FFMPEG=76c070aa057b590b75343e848f8b98b03c496572
OPENSSL=openssl-3.5.10
NGHTTP2=v1.71.0
NGHTTP3=v1.19.0
NGTCP2=v1.26.0
CURL=curl-8_23_0
MPV=v0.42.0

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
  cp -R "$OUT_ROOT/arm64/licences" "$OUT_ROOT/" 2>/dev/null || true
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

fetch() { # fetch <dir> <tag or commit> <url> [extra git args]
  local dir="$1" tag="$2" url="$3"; shift 3
  rm -rf "${SRC:?}/${dir:?}"
  if [[ "$tag" =~ ^[0-9a-f]{40}$ ]]; then
    # A commit on a branch that has no tag for it: just that commit.
    git init --quiet "$SRC/$dir"
    git -C "$SRC/$dir" fetch --quiet --depth 1 "$url" "$tag"
    git -C "$SRC/$dir" checkout --quiet FETCH_HEAD
  else
    git clone --quiet --depth 1 -b "$tag" "$@" "$url" "$SRC/$dir"
  fi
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

# libcurl, for mpv's own network backend, as on Windows and Linux: HTTP/2 through nghttp2,
# HTTP/3 (QUIC) through ngtcp2 and nghttp3, connections kept and reused, retries. curl dropped
# Secure Transport, so its TLS is OpenSSL 3.5 (as on Windows), and certificates are checked by
# Apple's own SecTrust with the system's trust settings, not a CA file. Only what mpv opens
# (HTTP, HTTPS, FTP) is built in. HTTP/3 is used only when mpv's --curl-http-version is 3.
CMAKE=(cmake -B build -G Ninja -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_INSTALL_LIBDIR=lib
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET"
  -DCMAKE_PREFIX_PATH="$PREFIX" -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local")

# Only the libraries; no engines, loadable modules or legacy algorithms, and no openssl.cnf is
# read at start. Ciphers and protocols HTTPS and QUIC don't use are left out, as on Windows.
# OpenSSL's Configure would use CFLAGS from the environment in place of its own optimisation
# flags, so it runs without them (it needs nothing from our prefix).
fetch openssl "$OPENSSL" https://github.com/openssl/openssl
env -u CFLAGS -u CXXFLAGS -u OBJCFLAGS -u LDFLAGS ./Configure --prefix="$PREFIX" --libdir=lib \
  no-shared no-module no-engine no-legacy no-apps no-docs no-tests no-autoload-config \
  no-dtls no-srp no-srtp no-ct no-cms no-ts no-cmp no-http no-ocb no-ui-console \
  no-camellia no-aria no-sm2 no-sm3 no-sm4 no-whirlpool no-idea no-seed no-rc2 no-rc4 \
  no-mdc2 no-cast no-bf no-gost no-siv no-ec2m no-scrypt no-argon2 no-blake2 no-rmd160 \
  no-slh-dsa no-ml-dsa \
  -mmacosx-version-min="$MACOSX_DEPLOYMENT_TARGET"
make -j"$JOBS" build_libs
make install_dev

fetch nghttp2 "$NGHTTP2" https://github.com/nghttp2/nghttp2
"${CMAKE[@]}" -DENABLE_LIB_ONLY=ON -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON \
  -DENABLE_DOC=OFF -DBUILD_TESTING=OFF -DENABLE_FAILMALLOC=OFF
ninja -C build install

fetch nghttp3 "$NGHTTP3" https://github.com/ngtcp2/nghttp3 --recurse-submodules --shallow-submodules
"${CMAKE[@]}" -DENABLE_LIB_ONLY=ON -DENABLE_SHARED_LIB=OFF -DENABLE_STATIC_LIB=ON -DBUILD_TESTING=OFF
ninja -C build install

# ngtcp2's crypto library for OpenSSL 3.5's own QUIC interface ("ossl").
fetch ngtcp2 "$NGTCP2" https://github.com/ngtcp2/ngtcp2
"${CMAKE[@]}" -DENABLE_LIB_ONLY=ON -DENABLE_SHARED_LIB=OFF -DENABLE_STATIC_LIB=ON -DBUILD_TESTING=OFF \
  -DENABLE_OPENSSL=ON -DENABLE_GNUTLS=OFF -DOPENSSL_ROOT_DIR="$PREFIX" -DOPENSSL_USE_STATIC_LIBS=ON
ninja -C build install
test -f "$PREFIX/lib/pkgconfig/libngtcp2_crypto_ossl.pc"

fetch curl "$CURL" https://github.com/curl/curl
"${CMAKE[@]}" -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON -DBUILD_CURL_EXE=OFF -DBUILD_TESTING=OFF \
  -DBUILD_EXAMPLES=OFF -DBUILD_LIBCURL_DOCS=OFF -DBUILD_MISC_DOCS=OFF -DENABLE_CURL_MANUAL=OFF \
  -DCURL_USE_PKGCONFIG=ON -DCURL_USE_OPENSSL=ON -DOPENSSL_ROOT_DIR="$PREFIX" -DOPENSSL_USE_STATIC_LIBS=ON \
  -DCURL_DISABLE_OPENSSL_AUTO_LOAD_CONFIG=ON -DUSE_APPLE_SECTRUST=ON -DUSE_NGHTTP2=ON -DUSE_NGTCP2=ON \
  -DCURL_ZLIB=ON -DCURL_BROTLI=OFF -DCURL_ZSTD=OFF -DUSE_LIBIDN2=OFF -DCURL_USE_LIBPSL=OFF \
  -DCURL_USE_LIBSSH2=OFF -DCURL_USE_GSSAPI=OFF -DCURL_CA_BUNDLE=none -DCURL_CA_PATH=none \
  -DCURL_DISABLE_CA_SEARCH=ON \
  -DCURL_DISABLE_LDAP=ON -DCURL_DISABLE_LDAPS=ON -DCURL_DISABLE_DICT=ON -DCURL_DISABLE_GOPHER=ON \
  -DCURL_DISABLE_IMAP=ON -DCURL_DISABLE_MQTT=ON -DCURL_DISABLE_POP3=ON -DCURL_DISABLE_RTSP=ON \
  -DCURL_DISABLE_SMTP=ON -DCURL_DISABLE_TELNET=ON -DCURL_DISABLE_TFTP=ON -DCURL_DISABLE_IPFS=ON \
  -DCURL_DISABLE_WEBSOCKETS=ON -DCURL_DISABLE_FILE=ON
ninja -C build install
grep -q '#define USE_NGTCP2 1' build/lib/curl_config.h
grep -q '#define USE_APPLE_SECTRUST 1' build/lib/curl_config.h
grep '^Requires\|^Libs' "$PREFIX/lib/pkgconfig/libcurl.pc"

# mpv: libmpv only, no GPL parts. Swift on: since 0.40 mpv's Cocoa parts (the clipboard, the app
# bridge) include its Swift header, so a Cocoa build without Swift fails. mpv's own window
# (macos-cocoa-cb) stays off, as media_kit draws through the render API. gl-cocoa is what the
# render API and VideoToolbox interop need.
fetch mpv "$MPV" https://github.com/mpv-player/mpv
# mpv 0.42's view.swift names MetalLayer, which is only compiled with Vulkan (MoltenVK), so a
# Swift build without Vulkan fails. The check is only for a Vulkan window: kept behind mpv's own
# HAVE_VULKAN, as its other optional parts are. Fails loudly if a new mpv moves the line.
python3 - <<'PY'
import pathlib
p = pathlib.Path('video/out/mac/view.swift')
t = p.read_text()
a = '''        if let metalLayer = layer as? MetalLayer {
            return !metalLayer.isOpaque
        }
'''
assert t.count(a) == 1, 'view.swift changed: check the MetalLayer patch in engine/macos/build.sh'
p.write_text(t.replace(a, '#if HAVE_VULKAN\n' + a + '#endif\n'))
PY
meson setup build --prefix "$PREFIX" --buildtype release --libdir lib \
  -Dlibmpv=true -Dcplayer=false -Dgpl=false -Dlua=disabled -Djavascript=disabled -Dlibcurl=enabled \
  -Dvulkan=disabled -Dshaderc=disabled -Dspirv-cross=disabled \
  -Dcocoa=enabled -Dgl=enabled -Dgl-cocoa=enabled -Dvideotoolbox-gl=enabled -Dvideotoolbox-pl=disabled \
  -Dswift-build=enabled -Dmacos-cocoa-cb=disabled -Dmacos-media-player=disabled -Dmacos-touchbar=disabled \
  -Dcoreaudio=enabled -Daudiounit=disabled -Davfoundation=disabled \
  -Dlibarchive=disabled -Drubberband=disabled -Djpeg=disabled -Dlcms2=disabled -Duchardet=disabled \
  -Dzimg=disabled -Dlibbluray=disabled -Ddvdnav=disabled -Dcdda=disabled -Dsdl2-audio=disabled \
  -Dsdl2-video=disabled -Dsdl2-gamepad=disabled -Dmanpage-build=disabled -Dhtml-build=disabled \
  -Dpdf-build=disabled
grep -q '#define HAVE_GPL 0' build/config.h
grep -q '#define HAVE_LIBCURL 1' build/config.h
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

# The licences of what's inside it, as engine/out/windows and engine/out/linux have.
rm -rf "$OUT/licences" && mkdir -p "$OUT/licences"
cp "$SRC/mpv/LICENSE.LGPL" "$OUT/licences/mpv-LGPL.txt"
cp "$SRC/FFmpeg/COPYING.LGPLv2.1" "$OUT/licences/FFmpeg-LGPL.txt"
cp "$SRC/libass/COPYING" "$OUT/licences/libass.txt"
cp "$SRC/libplacebo/LICENSE" "$OUT/licences/libplacebo.txt"
cp "$SRC/dav1d/COPYING" "$OUT/licences/dav1d.txt"
cp "$SRC/harfbuzz/COPYING" "$OUT/licences/harfbuzz.txt"
cp "$SRC/fribidi/COPYING" "$OUT/licences/fribidi.txt"
cp "$SRC/freetype/LICENSE.TXT" "$OUT/licences/freetype.txt"
cp "$SRC/zlib/LICENSE" "$OUT/licences/zlib.txt"
cp "$SRC/curl/COPYING" "$OUT/licences/curl.txt"
cp "$SRC/nghttp2/COPYING" "$OUT/licences/nghttp2.txt"
cp "$SRC/ngtcp2/COPYING" "$OUT/licences/ngtcp2.txt"
cp "$SRC/nghttp3/COPYING" "$OUT/licences/nghttp3.txt"
cp "$SRC/openssl/LICENSE.txt" "$OUT/licences/openssl.txt"
echo "Built $OUT/libmpv.2.dylib"
