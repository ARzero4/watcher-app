#!/bin/bash
# Builds libmpv.so and libmediakitandroidhelper.so for one Android ABI, inside
# engine/android.Dockerfile (the sources are in /src, the NDK in /opt/ndk). Everything but the
# system's own libraries (libc, libm, libdl, liblog, libandroid, libEGL, libGLESv2, OpenSL ES,
# libmediandk) is built static and linked into libmpv.so, with LLVM's C++ library.
#   build.sh <arm64-v8a|armeabi-v7a|x86_64> [step ...]     (no steps: all of them, in order)
# Output: /out/lib/<abi>/*.so (stripped), /out/symbols/<abi>/*.so, /out/licences, versions.
set -euo pipefail

ABI=$1
shift
# Android 7.0, as the app (Flutter's own minimum).
API=24
NDK=/opt/ndk
TC=$NDK/toolchains/llvm/prebuilt/linux-x86_64
EXTRA=
case "$ABI" in
  arm64-v8a)
    TARGET=aarch64-linux-android$API FF_ARCH=aarch64 FF_CPU=armv8-a
    FAMILY=aarch64 CPU=aarch64 OSSL=android-arm64 ;;
  armeabi-v7a)
    # NEON is on every ARMv7 phone Android 7 runs on.
    TARGET=armv7a-linux-androideabi$API FF_ARCH=arm FF_CPU=armv7-a
    FAMILY=arm CPU=armv7a OSSL=android-arm EXTRA="-mfpu=neon" ;;
  x86_64)
    TARGET=x86_64-linux-android$API FF_ARCH=x86_64 FF_CPU=x86-64
    FAMILY=x86_64 CPU=x86_64 OSSL=android-x86_64 ;;
  *) echo "Unknown ABI $ABI"; exit 1 ;;
esac

HERE=$(cd "$(dirname "$0")" && pwd)
PREFIX=/opt/android/$ABI
OUT=/out
JOBS=$(nproc)
CC="$TC/bin/$TARGET-clang"
CXX="$TC/bin/$TARGET-clang++"
export PATH="$TC/bin:$PATH"
export AR=llvm-ar RANLIB=llvm-ranlib NM=llvm-nm STRIP=llvm-strip
# Every library is compiled for link-time optimisation (ThinLTO), so the final link into
# libmpv.so sees all of it at once and drops what nothing calls; FFmpeg asks for it through its
# own --enable-lto, as its configure looks inside compiled test files.
LTO=-flto=thin
BASE_CFLAGS="-O2 -fPIC -fdata-sections -ffunction-sections $EXTRA -I$PREFIX/include"
export CFLAGS="$BASE_CFLAGS $LTO"
export CXXFLAGS="$CFLAGS"
export LDFLAGS="-L$PREFIX/lib -Wl,-z,max-page-size=16384 $LTO"
# Built for size rather than speed: the libraries whose work isn't per frame or per sample (text
# shaping, fonts, the renderer's setup, TLS beside its assembly, XML, mpv's own). dav1d and libass
# stay as they are; FFmpeg is built for size by its own --enable-small.
SMALL_CFLAGS="${CFLAGS/-O2/-Os}"
# Only our own prefix is searched, and each library's own dependencies come along (--static).
export PKG_CONFIG_LIBDIR=$PREFIX/lib/pkgconfig
unset PKG_CONFIG_PATH
mkdir -p "$PREFIX/lib/pkgconfig" "$PREFIX/bin"
printf '#!/bin/sh\nexec pkg-config --static "$@"\n' > "$PREFIX/bin/pkg-config"
chmod +x "$PREFIX/bin/pkg-config"

CROSS=$PREFIX/cross.ini
cat > "$CROSS" <<EOF
[binaries]
c = '$CC'
cpp = '$CXX'
ar = '$TC/bin/llvm-ar'
strip = '$TC/bin/llvm-strip'
nasm = 'nasm'
pkg-config = '$PREFIX/bin/pkg-config'

[properties]
pkg_config_libdir = '$PREFIX/lib/pkgconfig'

[built-in options]
c_args = [$(printf "'%s', " $CFLAGS)]
cpp_args = [$(printf "'%s', " $CXXFLAGS)]
c_link_args = [$(printf "'%s', " $LDFLAGS)]
cpp_link_args = [$(printf "'%s', " $LDFLAGS)]

[host_machine]
system = 'android'
cpu_family = '$FAMILY'
cpu = '$CPU'
endian = 'little'
EOF
MESON=(meson setup "build-$ABI" --cross-file "$CROSS" --prefix "$PREFIX" --libdir lib
  --buildtype release --default-library static -Db_staticpic=true)
SMALL=(-Dc_args="$SMALL_CFLAGS" -Dcpp_args="$SMALL_CFLAGS")
# The final links: what nothing calls dropped, identical functions kept once, and the table of
# addresses to fix up at load packed (Android's own format, which 6.0 and later read), about a
# megabyte of the arm64 library otherwise.
LINK_SMALL="-Wl,--gc-sections -Wl,--icf=safe -Wl,-O1 -Wl,--pack-dyn-relocs=android"

zlib() {
  cd /src/zlib
  CC=$CC CFLAGS="$CFLAGS" ./configure --static --prefix="$PREFIX"
  make -j"$JOBS" install
  make distclean >/dev/null 2>&1 || true
}

freetype() {
  cd /src/freetype
  "${MESON[@]}" "${SMALL[@]}" -Dbrotli=disabled -Dbzip2=disabled -Dharfbuzz=disabled \
    -Dpng=disabled -Dzlib=system
  ninja -C "build-$ABI" install
}

fribidi() {
  cd /src/fribidi
  "${MESON[@]}" "${SMALL[@]}" -Ddocs=false -Dbin=false -Dtests=false
  ninja -C "build-$ABI" install
}

harfbuzz() {
  cd /src/harfbuzz
  "${MESON[@]}" "${SMALL[@]}" -Dtests=disabled -Ddocs=disabled -Dglib=disabled \
    -Dgobject=disabled -Dcairo=disabled -Dicu=disabled -Dfreetype=enabled -Dutilities=disabled
  ninja -C "build-$ABI" install
}

# Android has no fontconfig: subtitles use the font media_kit hands over (sub-fonts-dir).
# Assembly only on arm64: libass has none for 32-bit ARM, and Meson won't drive NASM for an
# Android x86_64 target ("does not support position-independent executable"), which is only
# emulators and Chromebooks.
libass() {
  cd /src/libass
  local asm=disabled
  [ "$ABI" = arm64-v8a ] && asm=enabled
  "${MESON[@]}" -Dfontconfig=disabled -Ddirectwrite=disabled -Dcoretext=disabled \
    -Dasm=$asm -Dtest=disabled -Drequire-system-font-provider=false
  ninja -C "build-$ABI" install
}

dav1d() {
  cd /src/dav1d
  "${MESON[@]}" -Denable_tools=false -Denable_tests=false
  ninja -C "build-$ABI" install
}

# GLES through mpv's own EGL context; no Vulkan, as on the other engines.
libplacebo() {
  cd /src/libplacebo
  "${MESON[@]}" "${SMALL[@]}" -Dvulkan=disabled -Dd3d11=disabled -Dopengl=enabled \
    -Dshaderc=disabled -Dglslang=disabled -Ddemos=false -Dtests=false -Dlcms=disabled \
    -Dlibdovi=disabled -Ddovi=disabled -Dxxhash=disabled
  ninja -C "build-$ABI" install
  # libplacebo is C++, and its pkg-config file doesn't say so: LLVM's C++ library, linked in.
  sed -i '/^Libs.private:/d' "$PREFIX/lib/pkgconfig/libplacebo.pc"
  echo 'Libs.private: -l:libc++_static.a -l:libc++abi.a' >> "$PREFIX/lib/pkgconfig/libplacebo.pc"
}

# FFmpeg's HTTPS. The same cut-down OpenSSL 3.5 as Windows', but keeping DTLS and SRTP, which
# FFmpeg's configure asks for, and further cut to what a TLS 1.2/1.3 client needs: no TLS 1.0
# or 1.1 (OpenSSL 3 refuses them at its default security level anyway), QUIC, OCSP, DSA, DES,
# MD4, CMAC or SipHash. FFmpeg (and so mpv's tls-verify, off by default) decides whether
# certificates are checked; this build doesn't change that. mbedTLS would be smaller, but
# FFmpeg takes it only with --enable-version3, which makes the whole engine LGPL v3.
openssl() {
  cd /src/openssl
  CFLAGS="$SMALL_CFLAGS" ANDROID_NDK_ROOT=$NDK CC=clang ./Configure "$OSSL" \
    -D__ANDROID_API__=$API --prefix="$PREFIX" --libdir=lib no-shared no-module no-engine no-legacy no-apps no-docs no-tests \
    no-autoload-config no-srp no-ct no-cms no-ts no-cmp no-http no-ocb no-ui-console \
    no-camellia no-aria no-sm2 no-sm3 no-sm4 no-whirlpool no-idea no-seed no-rc2 no-rc4 \
    no-mdc2 no-cast no-bf no-gost no-siv no-ec2m no-scrypt no-argon2 no-blake2 no-rmd160 \
    no-slh-dsa no-ml-dsa no-tls1 no-tls1_1 no-dtls1 no-quic no-ocsp no-dsa no-des no-md4 \
    no-cmac no-siphash $EXTRA -fPIC
  make -j"$JOBS" build_libs
  make install_dev
  make distclean >/dev/null 2>&1 || true
}

# For FFmpeg's DASH demuxer (a DASH stream played directly, not through the app's fast lane), as
# media_kit's Android engine has it. Only the XML parser: no network, compression or iconv.
libxml2() {
  cd /src/libxml2
  cmake -B "build-$ABI" -G Ninja -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
    -DANDROID_ABI="$ABI" -DANDROID_PLATFORM=$API -DCMAKE_BUILD_TYPE=MinSizeRel \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DCMAKE_C_FLAGS="$EXTRA $LTO" -DBUILD_SHARED_LIBS=OFF -DLIBXML2_WITH_PROGRAMS=OFF \
    -DLIBXML2_WITH_TESTS=OFF -DLIBXML2_WITH_PYTHON=OFF -DLIBXML2_WITH_ICONV=OFF \
    -DLIBXML2_WITH_ICU=OFF -DLIBXML2_WITH_LZMA=OFF -DLIBXML2_WITH_ZLIB=OFF \
    -DLIBXML2_WITH_HTTP=OFF -DLIBXML2_WITH_MODULES=OFF -DLIBXML2_WITH_DOCS=OFF
  ninja -C "build-$ABI" install
}

# What FFmpeg reads, chosen rather than all of it: every codec and container a film, episode or
# its subtitles come in, the protocols the app and mpv open, and the filters mpv and the app use
# (lib/player/engine.dart, prefs.dart, seek_preview.dart; mpv's deinterlacing; the conversions
# FFmpeg puts in by itself). No encoders, muxers but S/PDIF, devices or anything GPL or non-free.
# MediaCodec through JNI and the NDK. integration_test/engine_test.dart plays one file of each.
VIDEO_DECODERS="h264 hevc libdav1d vp8 vp9 mpeg1video mpeg2video mpegvideo mpeg4 msmpeg4v1
  msmpeg4v2 msmpeg4v3 h263 h263i h263p flv vc1 vc1image wmv1 wmv2 wmv3 wmv3image mjpeg mjpegb
  theora vp3 vp6 vp6a vp6f rv10 rv20 rv30 rv40 png rawvideo yuv4 wrapped_avframe
  h264_mediacodec hevc_mediacodec av1_mediacodec vp8_mediacodec vp9_mediacodec
  mpeg2_mediacodec mpeg4_mediacodec"
AUDIO_DECODERS="aac aac_latm ac3 eac3 dca truehd mlp mp1 mp1float mp2 mp2float mp3 mp3float
  opus vorbis flac alac pcm_* wmav1 wmav2 wmapro wmalossless wmavoice cook ra_144 ra_288 sipr
  atrac3 nellymoser adpcm_ms adpcm_ima_wav adpcm_ima_qt adpcm_swf s302m"
SUBTITLE_DECODERS="ass ssa srt subrip text webvtt movtext pgssub dvbsub dvdsub xsub ccaption
  microdvd mpl2 jacosub pjs realtext sami stl subviewer subviewer1 vplayer"
DEMUXERS="mov matroska mpegts hls dash avi flv live_flv ogg wav w64 aiff caf mp3 aac ac3 eac3
  dts dtshd truehd mlp flac loas mpegps mpegvideo m4v h264 hevc av1 obu ivf asf rm
  yuv4mpegpipe spdif concat srt ass webvtt subviewer subviewer1 microdvd sami mpl2 jacosub
  realtext pjs vplayer stl lrc vobsub sup"
PARSERS="aac aac_latm ac3 av1 cook dca dvbsub dvdsub dvd_nav flac h263 h264 hevc mjpeg mlp
  mpeg4video mpegaudio mpegvideo opus png rv34 sipr vc1 vorbis vp3 vp8 vp9"
# Those decoding and MediaCodec use; the ones only writing files need (which bring in FFmpeg's
# whole H.264 and HEVC syntax readers and writers) are left out.
BSFS="av1_frame_split extract_extradata h264_mp4toannexb hevc_mp4toannexb mpeg4_unpack_bframes
  null vp9_superframe_split"
PROTOCOLS="android_content async cache concat concatf crypto data fd file http httpproxy https
  pipe subfile tcp tls"
# FFmpeg's buffer, abuffer and their sinks are always in.
FILTERS="aformat format noformat aresample scale anull null acopy copy ebur128 equalizer bass
  treble highpass lowpass lowshelf highshelf bandpass bandreject acompressor alimiter dynaudnorm
  loudnorm volume pan asplit split atempo adelay crop pad rotate transpose hflip vflip yadif
  bwdif setpts asetpts setsar setdar fps trim atrim hwdownload hwupload"

# Each list as --enable-<kind>=a,b,c.
enable_list() {
  local kind=$1
  set -f
  set -- $2
  set +f
  local IFS=,
  echo "--enable-$kind=$*"
}

# FFmpeg 8 and later check HTTPS certificates by default, and OpenSSL can't find Android's own
# (a folder of single certificates named by an older hash): ffmpeg-android-cacerts.patch reads
# them once, when no ca_file is given, so every https film doesn't fail to open.
ffmpeg() {
  cd /src/FFmpeg
  grep -q android_use_system_cas libavformat/tls_openssl.c ||
    git apply "$HERE/ffmpeg-android-cacerts.patch"
  mkdir -p "/src/FFmpeg/build-$ABI" && cd "/src/FFmpeg/build-$ABI"
  local asm=()
  [ "$ABI" = armeabi-v7a ] && asm=(--enable-neon --enable-thumb)
  ../configure --prefix="$PREFIX" --target-os=android --arch="$FF_ARCH" --cpu="$FF_CPU" \
    --enable-cross-compile --cc="$CC" --cxx="$CXX" --ar=llvm-ar --nm=llvm-nm \
    --ranlib=llvm-ranlib --strip=llvm-strip --pkg-config="$PREFIX/bin/pkg-config" \
    --extra-cflags="$BASE_CFLAGS" --extra-ldflags="$LDFLAGS" "${asm[@]}" --enable-lto=thin \
    --enable-static --disable-shared --enable-pic --disable-programs --disable-doc \
    --disable-debug --disable-avdevice --disable-encoders --disable-muxers --enable-muxer=spdif \
    --disable-decoders --disable-demuxers --disable-parsers --disable-bsfs \
    --disable-protocols --disable-filters --disable-hwaccels \
    "$(enable_list decoder "$VIDEO_DECODERS $AUDIO_DECODERS $SUBTITLE_DECODERS")" \
    "$(enable_list demuxer "$DEMUXERS")" "$(enable_list parser "$PARSERS")" \
    "$(enable_list bsf "$BSFS")" "$(enable_list protocol "$PROTOCOLS")" \
    "$(enable_list filter "$FILTERS")" \
    --disable-autodetect --enable-jni --enable-mediacodec --enable-zlib --enable-openssl \
    --enable-libdav1d --enable-libxml2 --disable-vulkan --enable-small
  grep -q '^#define CONFIG_GPL 0' config.h
  grep -q '^#define CONFIG_NONFREE 0' config.h
  grep -q '^#define CONFIG_MEDIACODEC 1' config.h
  grep -q '^#define CONFIG_JNI 1' config.h
  grep -q '^#define CONFIG_OPENSSL 1' config.h
  # Every component asked for is in: a misspelt or missing one fails the build here.
  local kind name missing=0
  set -f
  for kind in decoder demuxer parser bsf protocol filter; do
    case $kind in
      decoder) set -- $VIDEO_DECODERS $AUDIO_DECODERS $SUBTITLE_DECODERS ;;
      demuxer) set -- $DEMUXERS ;; parser) set -- $PARSERS ;; bsf) set -- $BSFS ;;
      protocol) set -- $PROTOCOLS ;; filter) set -- $FILTERS ;;
    esac
    for name; do
      [ "$name" = "pcm_*" ] && name=pcm_s16le
      grep -q "^#define CONFIG_${name^^}_${kind^^} 1" config_components.h ||
        { echo "FFmpeg: $kind $name is off"; missing=1; }
    done
  done
  set +f
  [ $missing = 0 ]
  grep -c '_DECODER 1$\|_DEMUXER 1$\|_PARSER 1$\|_BSF 1$\|_PROTOCOL 1$\|_FILTER 1$' \
    config_components.h
  make -j"$JOBS"
  make install
}

# mpv as libmpv only, drawing through EGL on Android's surface (gpu-context=android), MediaCodec
# frames straight to the screen (vo=mediacodec_embed) or as GL textures (AImageReader), sound
# through OpenSL ES (media_kit's choice) or AudioTrack. No libcurl: on Android the app reads the
# web through FFmpeg (lib/player/engine.dart).
# media_kit's Dart code needs mpv_lavc_set_java_vm (media_kit's own patch to mpv adds it): FFmpeg
# is inside libmpv, so av_jni_set_java_vm can't be found on its own.
mpv() {
  cd /src/mpv
  if ! grep -q mpv_lavc_set_java_vm player/client.c; then
    cat >> player/client.c <<'EOF'

// For media_kit on Android: FFmpeg is linked into libmpv, so its av_jni_set_java_vm isn't
// visible; media_kit's Dart code calls this instead, to give MediaCodec the app's JavaVM.
#include <libavcodec/jni.h>
MPV_EXPORT int mpv_lavc_set_java_vm(void *vm);
int mpv_lavc_set_java_vm(void *vm)
{
    return av_jni_set_java_vm(vm, NULL);
}
EOF
  fi
  meson setup "build-$ABI" --cross-file "$CROSS" --prefix "$PREFIX" --libdir lib \
    --buildtype release --default-library shared --prefer-static -Dc_args="$SMALL_CFLAGS" \
    -Dc_link_args="$LDFLAGS $LINK_SMALL -Wl,--exclude-libs,ALL -static-libstdc++" \
    -Dlibmpv=true -Dcplayer=false -Dgpl=false -Dtests=false -Dfuzzers=false \
    -Dlua=disabled -Djavascript=disabled -Dlibcurl=disabled -Diconv=disabled \
    -Dvulkan=disabled -Dshaderc=disabled -Dspirv-cross=disabled \
    -Dgl=enabled -Degl=disabled -Degl-android=enabled -Dandroid-media-ndk=enabled \
    -Dopensles=enabled -Daudiotrack=enabled -Daaudio=disabled \
    -Dx11=disabled -Dwayland=disabled -Ddrm=disabled -Dgbm=disabled -Dvaapi=disabled \
    -Dvdpau=disabled -Dpulse=disabled -Dalsa=disabled -Dpipewire=disabled -Djack=disabled \
    -Dopenal=disabled -Dsdl2-audio=disabled -Dsdl2-video=disabled -Dsdl2-gamepad=disabled \
    -Dlcms2=disabled -Dlibbluray=disabled -Ddvdnav=disabled -Dcdda=disabled \
    -Duchardet=disabled -Dzimg=disabled -Djpeg=disabled -Dsixel=disabled -Dcaca=disabled \
    -Dvapoursynth=disabled -Dlibarchive=disabled -Drubberband=disabled \
    -Dmanpage-build=disabled -Dhtml-build=disabled
  grep -q '#define HAVE_GPL 0' "build-$ABI/config.h"
  for f in EGL_ANDROID ANDROID_MEDIA_NDK OPENSLES AUDIOTRACK; do
    grep -q "#define HAVE_$f 1" "build-$ABI/config.h" || { echo "mpv: $f is off"; exit 1; }
  done
  ninja -C "build-$ABI"
  ninja -C "build-$ABI" install
}

# media_kit's JNI helper: one C++ file, as its own CMake project builds it, but for size (it runs
# once, at start) and without the parts of LLVM's C++ library it doesn't call.
helper() {
  mkdir -p "$PREFIX/lib"
  "$CXX" -Os -fPIC -shared -std=c++17 $EXTRA -static-libstdc++ $LTO -ffunction-sections \
    -fdata-sections $LINK_SMALL \
    -Wl,-z,max-page-size=16384 -Wl,-soname,libmediakitandroidhelper.so \
    /src/media-kit-android-helper/app/src/main/cpp/native-lib.cpp \
    -llog -landroid -o "$PREFIX/lib/libmediakitandroidhelper.so"
}

package() {
  mkdir -p "$OUT/lib/$ABI" "$OUT/symbols/$ABI" "$OUT/licences"
  for so in libmpv.so libmediakitandroidhelper.so; do
    cp -L "$PREFIX/lib/$so" "$OUT/symbols/$ABI/$so"
    llvm-strip --strip-all -o "$OUT/lib/$ABI/$so" "$PREFIX/lib/$so"
  done
  # Only system libraries may be needed, and the JavaVM entry point must be there.
  llvm-readelf -d "$OUT/lib/$ABI/libmpv.so" | grep -E 'NEEDED|SONAME' | tee "$OUT/needed-$ABI.txt"
  if grep NEEDED "$OUT/needed-$ABI.txt" | grep -vE '\[lib(c|m|dl|log|android|EGL|GLESv2|GLESv3|OpenSLES|mediandk|z)\.so\]'; then
    echo "libmpv.so needs a library Android doesn't have"; exit 1
  fi
  llvm-nm -D --defined-only "$OUT/lib/$ABI/libmpv.so" | grep -q ' T mpv_lavc_set_java_vm$'
  llvm-nm -D --defined-only "$OUT/lib/$ABI/libmpv.so" | grep -q ' T mpv_create$'
  llvm-readelf -l "$OUT/lib/$ABI/libmpv.so" | grep LOAD | tee "$OUT/load-$ABI.txt"
  cp /src/mpv/LICENSE.LGPL "$OUT/licences/mpv-LGPL.txt"
  cp /src/FFmpeg/COPYING.LGPLv2.1 "$OUT/licences/FFmpeg-LGPL.txt"
  cp /src/libass/COPYING "$OUT/licences/libass.txt"
  cp /src/libplacebo/LICENSE "$OUT/licences/libplacebo.txt"
  cp /src/dav1d/COPYING "$OUT/licences/dav1d.txt"
  cp /src/harfbuzz/COPYING "$OUT/licences/harfbuzz.txt"
  cp /src/fribidi/COPYING "$OUT/licences/fribidi.txt"
  cp /src/freetype/LICENSE.TXT "$OUT/licences/freetype.txt"
  cp /src/zlib/LICENSE "$OUT/licences/zlib.txt"
  cp /src/openssl/LICENSE.txt "$OUT/licences/openssl.txt"
  cp /src/libxml2/Copyright "$OUT/licences/libxml2.txt"
  cp /src/media-kit-android-helper/LICENSE "$OUT/licences/media-kit-android-helper.txt"
  {
    echo "NDK $(grep Pkg.Revision "$NDK/source.properties" | cut -d= -f2 | tr -d ' '), API $API"
    for d in zlib freetype fribidi harfbuzz libass dav1d libplacebo openssl libxml2 FFmpeg mpv media-kit-android-helper; do
      echo "$d $(git -C "/src/$d" describe --tags --always 2>/dev/null) $(git -C "/src/$d" rev-parse HEAD)"
    done
  } > "$OUT/versions.txt"
}

steps=("$@")
[ ${#steps[@]} -eq 0 ] && steps=(zlib freetype fribidi harfbuzz libass dav1d libplacebo openssl libxml2 ffmpeg mpv helper
  package)
for s in "${steps[@]}"; do
  echo "=== $ABI: $s"
  "$s"
done
