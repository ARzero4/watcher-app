# Builds libmpv-2.dll for Windows: FFmpeg with the decoders, demuxers and filters films need
# (ffmpeg-films.sh, the same choice as Android's), libcurl for mpv's network backend, and mpv on
# top. Every library is built with each function in a section of its own, and the final link
# drops what nothing calls (windows-cross.ini, windows-cross.cmake). It stays LGPL by leaving out
# FFmpeg's and mpv's GPL parts; curl, nghttp2, ngtcp2 and nghttp3 are under MIT-style licences,
# OpenSSL under the Apache License 2.0 (FFmpeg's configure, too, allows OpenSSL 3 in an LGPL
# build).
#   docker build -f engine/windows.Dockerfile --output engine/out/windows engine
FROM ubuntu:24.04 AS build

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates git curl make cmake meson ninja-build nasm pkg-config gcc \
    autoconf automake libtool python3 python3-jinja2 python3-markupsafe mingw-w64 \
    && update-alternatives --set x86_64-w64-mingw32-gcc /usr/bin/x86_64-w64-mingw32-gcc-posix \
    && update-alternatives --set x86_64-w64-mingw32-g++ /usr/bin/x86_64-w64-mingw32-g++-posix

ENV PREFIX=/opt/w64 HOST=x86_64-w64-mingw32 PKG_CONFIG_LIBDIR=/opt/w64/lib/pkgconfig
COPY windows-cross.ini /opt/cross.ini
COPY static-pkg-config /usr/local/bin/x86_64-w64-mingw32-pkg-config
RUN chmod +x /usr/local/bin/x86_64-w64-mingw32-pkg-config

WORKDIR /src

RUN git clone --depth 1 -b v1.4 https://github.com/madler/zlib && cd zlib \
    && make -f win32/Makefile.gcc -j"$(nproc)" PREFIX=$HOST- LOC="-ffunction-sections" libz.a \
    && make -f win32/Makefile.gcc install PREFIX=$HOST- SHARED_MODE=0 \
       BINARY_PATH=$PREFIX/bin INCLUDE_PATH=$PREFIX/include LIBRARY_PATH=$PREFIX/lib \
    && printf 'prefix=/opt/w64\nName: zlib\nDescription: zlib\nVersion: 1.4\nLibs: -L/opt/w64/lib -lz\nCflags: -I/opt/w64/include\n' > $PREFIX/lib/pkgconfig/zlib.pc

# FreeType, FriBidi, HarfBuzz and libplacebo are built for size, as on Android: fonts, text
# shaping and the renderer's setup aren't per-frame work.
RUN git clone --depth 1 -b VER-2-15-0 https://github.com/freetype/freetype && cd freetype \
    && meson setup build --cross-file /opt/cross.ini --prefix $PREFIX --buildtype release -Doptimization=s --default-library static \
       -Dbrotli=disabled -Dbzip2=disabled -Dharfbuzz=disabled -Dpng=disabled -Dzlib=system \
    && ninja -C build install

RUN git clone --depth 1 -b v1.0.18 https://github.com/fribidi/fribidi && cd fribidi \
    && meson setup build --cross-file /opt/cross.ini --prefix $PREFIX --buildtype release -Doptimization=s --default-library static \
       -Ddocs=false -Dbin=false -Dtests=false \
    && ninja -C build install

RUN git clone --depth 1 -b 15.2.0 https://github.com/harfbuzz/harfbuzz && cd harfbuzz \
    && meson setup build --cross-file /opt/cross.ini --prefix $PREFIX --buildtype release -Doptimization=s --default-library static \
       -Dtests=disabled -Ddocs=disabled -Dglib=disabled -Dgobject=disabled -Dcairo=disabled \
       -Dicu=disabled -Dfreetype=enabled -Dutilities=disabled \
    && ninja -C build install

RUN git clone --depth 1 -b 0.17.5 https://github.com/libass/libass && cd libass \
    && meson setup build --cross-file /opt/cross.ini --prefix $PREFIX --buildtype release --default-library static \
       -Dfontconfig=disabled -Ddirectwrite=enabled -Dasm=enabled -Dtest=disabled \
    && ninja -C build install

RUN git clone --depth 1 -b 1.5.5 https://github.com/videolan/dav1d && cd dav1d \
    && meson setup build --cross-file /opt/cross.ini --prefix $PREFIX --buildtype release --default-library static \
       -Denable_tools=false -Denable_tests=false \
    && ninja -C build install

RUN git clone --depth 1 --recurse-submodules --shallow-submodules -b v7.387.0 https://github.com/haasn/libplacebo && cd libplacebo \
    && meson setup build --cross-file /opt/cross.ini --prefix $PREFIX --buildtype release -Doptimization=s --default-library static \
       -Dvulkan=disabled -Dd3d11=disabled -Dopengl=enabled -Dshaderc=disabled -Dglslang=disabled \
       -Ddemos=false -Dtests=false -Dlcms=disabled -Dlibdovi=disabled -Ddovi=disabled -Dxxhash=disabled \
    && ninja -C build install

# FFmpeg n9.0.3 (release/9.0's point release: subtitle decoder over-reads, HTTP, HLS/DASH and
# decoder fixes, among them HLS byte-range segments after the first, a DXVA2 data race with
# frame threading and an AAC null dereference). Pinned to the tag's commit, so a rebuild gets
# the same source. Only the decoders, demuxers, parsers, protocols and filters films need
# (ffmpeg-films.sh); D3D11 and DXVA2 decoding stay as they were. Not --enable-small, which
# builds FFmpeg for size and so decodes slower on the processor.
ARG FFMPEG_COMMIT=76c070aa057b590b75343e848f8b98b03c496572
COPY ffmpeg-films.sh /opt/ffmpeg-films.sh
RUN git init -q FFmpeg && cd FFmpeg \
    && git fetch -q --depth 1 https://github.com/FFmpeg/FFmpeg $FFMPEG_COMMIT && git checkout -q FETCH_HEAD \
    && ./configure --prefix=$PREFIX --enable-cross-compile --target-os=mingw32 --arch=x86_64 \
       --cross-prefix=$HOST- --pkg-config=$HOST-pkg-config \
       --extra-cflags="-I$PREFIX/include -ffunction-sections" \
       --extra-ldflags=-L$PREFIX/lib --enable-static --disable-shared --disable-programs \
       --disable-doc --disable-debug --disable-avdevice --disable-encoders --disable-muxers \
       --enable-muxer=spdif $(sh /opt/ffmpeg-films.sh args) \
       --enable-schannel --enable-libdav1d --enable-zlib --enable-d3d11va --enable-dxva2 \
    && sh /opt/ffmpeg-films.sh check \
    && grep -q '^#define CONFIG_GPL 0' config.h && grep -q '^#define CONFIG_NONFREE 0' config.h \
    && grep -q '^#define CONFIG_H264_D3D11VA_HWACCEL 1' config_components.h \
    && grep -q '^#define CONFIG_HEVC_DXVA2_HWACCEL 1' config_components.h \
    && grep -q '^#define CONFIG_AV1_D3D11VA2_HWACCEL 1' config_components.h \
    && make -j"$(nproc)" && make install

# libcurl, for mpv's own network backend: HTTP/2 through nghttp2, HTTP/3 (QUIC) through ngtcp2
# and nghttp3, connections kept and reused, retries. Only what mpv opens (HTTP, HTTPS, FTP) is
# built in. curl's QUIC can't use Schannel, and curl allows one TLS library when HTTP/3 is on,
# so its TLS is OpenSSL 3.5 (the long-term support line). Certificates still come from Windows'
# own store: mpv asks curl for the native CA store, which loads Windows' ROOT and CA stores
# into OpenSSL. FFmpeg's own HTTPS keeps Schannel. HTTP/3 is used only when mpv's
# --curl-http-version is 3 (QUIC first, falling back to HTTP/2 or 1.1 over TCP).
COPY windows-cross.cmake /opt/cross.cmake
RUN git clone --depth 1 -b v1.71.0 https://github.com/nghttp2/nghttp2 && cd nghttp2 \
    && cmake -B build -G Ninja -DCMAKE_TOOLCHAIN_FILE=/opt/cross.cmake -DCMAKE_INSTALL_PREFIX=$PREFIX \
       -DCMAKE_BUILD_TYPE=Release -DENABLE_LIB_ONLY=ON -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON \
       -DENABLE_DOC=OFF -DBUILD_TESTING=OFF -DENABLE_FAILMALLOC=OFF \
    && ninja -C build install

# Only the libraries; no engines, loadable modules or legacy algorithms, and no openssl.cnf is
# read at start. Ciphers and protocols HTTPS and QUIC don't use are left out, to keep the DLL
# smaller (engine/macos/build.sh leaves out the same), and, as on Android, what a TLS 1.2/1.3
# client doesn't need: TLS 1.0 and 1.1 (OpenSSL 3 refuses them at its default security level
# anyway), OCSP, DSA, DES and MD4 (for curl's NTLM, which is off). QUIC stays, for HTTP/3.
RUN git clone --depth 1 -b openssl-3.5.10 https://github.com/openssl/openssl && cd openssl \
    && ./Configure mingw64 --cross-compile-prefix=$HOST- --prefix=$PREFIX --libdir=lib \
       no-shared no-module no-engine no-legacy no-apps no-docs no-tests no-autoload-config \
       no-dtls no-srp no-srtp no-ct no-cms no-ts no-cmp no-http no-ocb no-ui-console \
       no-camellia no-aria no-sm2 no-sm3 no-sm4 no-whirlpool no-idea no-seed no-rc2 no-rc4 \
       no-mdc2 no-cast no-bf no-gost no-siv no-ec2m no-scrypt no-argon2 no-blake2 no-rmd160 \
       no-slh-dsa no-ml-dsa no-tls1 no-tls1_1 no-ocsp no-dsa no-des no-md4 \
       -ffunction-sections \
    && make -j"$(nproc)" build_libs && make install_dev

RUN git clone --depth 1 --recurse-submodules --shallow-submodules -b v1.19.0 https://github.com/ngtcp2/nghttp3 && cd nghttp3 \
    && cmake -B build -G Ninja -DCMAKE_TOOLCHAIN_FILE=/opt/cross.cmake -DCMAKE_INSTALL_PREFIX=$PREFIX \
       -DCMAKE_BUILD_TYPE=Release -DENABLE_LIB_ONLY=ON -DENABLE_SHARED_LIB=OFF -DENABLE_STATIC_LIB=ON \
       -DBUILD_TESTING=OFF \
    && ninja -C build install

# ngtcp2's crypto library for OpenSSL 3.5's own QUIC interface ("ossl").
RUN git clone --depth 1 -b v1.26.0 https://github.com/ngtcp2/ngtcp2 && cd ngtcp2 \
    && cmake -B build -G Ninja -DCMAKE_TOOLCHAIN_FILE=/opt/cross.cmake -DCMAKE_INSTALL_PREFIX=$PREFIX \
       -DCMAKE_BUILD_TYPE=Release -DENABLE_LIB_ONLY=ON -DENABLE_SHARED_LIB=OFF -DENABLE_STATIC_LIB=ON \
       -DBUILD_TESTING=OFF -DENABLE_OPENSSL=ON -DENABLE_GNUTLS=OFF \
       -DOPENSSL_ROOT_DIR=$PREFIX -DOPENSSL_USE_STATIC_LIBS=ON \
    && ninja -C build install \
    && test -f $PREFIX/lib/pkgconfig/libngtcp2_crypto_ossl.pc

RUN git clone --depth 1 -b curl-8_23_0 https://github.com/curl/curl && cd curl \
    && cmake -B build -G Ninja -DCMAKE_TOOLCHAIN_FILE=/opt/cross.cmake -DCMAKE_INSTALL_PREFIX=$PREFIX \
       -DCMAKE_BUILD_TYPE=Release \
       -DCMAKE_C_FLAGS="-DNGHTTP2_STATICLIB -DNGTCP2_STATICLIB -DNGHTTP3_STATICLIB -ffunction-sections" \
       -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON -DBUILD_CURL_EXE=OFF -DBUILD_TESTING=OFF \
       -DBUILD_EXAMPLES=OFF -DBUILD_LIBCURL_DOCS=OFF -DBUILD_MISC_DOCS=OFF -DENABLE_CURL_MANUAL=OFF \
       -DCURL_USE_PKGCONFIG=ON -DCURL_USE_SCHANNEL=OFF -DCURL_USE_OPENSSL=ON \
       -DOPENSSL_ROOT_DIR=$PREFIX -DOPENSSL_USE_STATIC_LIBS=ON -DCURL_DISABLE_OPENSSL_AUTO_LOAD_CONFIG=ON \
       -DUSE_NGHTTP2=ON -DUSE_NGTCP2=ON \
       -DCURL_ZLIB=ON -DCURL_BROTLI=OFF -DCURL_ZSTD=OFF -DUSE_LIBIDN2=OFF -DCURL_USE_LIBPSL=OFF \
       -DCURL_USE_LIBSSH2=OFF -DCURL_CA_BUNDLE=none -DCURL_CA_PATH=none -DCURL_CA_NATIVE=ON \
       -DCURL_DISABLE_CA_SEARCH=ON \
       -DCURL_DISABLE_LDAP=ON -DCURL_DISABLE_LDAPS=ON -DCURL_DISABLE_DICT=ON -DCURL_DISABLE_GOPHER=ON \
       -DCURL_DISABLE_IMAP=ON -DCURL_DISABLE_MQTT=ON -DCURL_DISABLE_POP3=ON -DCURL_DISABLE_RTSP=ON \
       -DCURL_DISABLE_SMTP=ON -DCURL_DISABLE_TELNET=ON -DCURL_DISABLE_TFTP=ON -DCURL_DISABLE_IPFS=ON \
       -DCURL_DISABLE_WEBSOCKETS=ON -DCURL_DISABLE_FILE=ON -DCURL_DISABLE_NTLM=ON \
    && ninja -C build install \
    && grep -q '#define USE_NGTCP2 1' build/lib/curl_config.h && grep -q '#define USE_OPENSSL 1' build/lib/curl_config.h \
    && grep -q 'CURL_STATICLIB' $PREFIX/lib/pkgconfig/libcurl.pc && grep '^Requires\|^Libs' $PREFIX/lib/pkgconfig/libcurl.pc

# libplacebo is C++, and its pkg-config file doesn't say so.
RUN sed -i '/^Libs.private:/d' $PREFIX/lib/pkgconfig/libplacebo.pc \
    && echo 'Libs.private: -l:libstdc++.a' >> $PREFIX/lib/pkgconfig/libplacebo.pc \
    && git clone --depth 1 -b v0.42.0 https://github.com/mpv-player/mpv && cd mpv \
    # mpv 0.42 builds its D3D11 video filter with hardware decoding, but its helpers only with the
    # D3D11 or ANGLE outputs, which this build leaves out; the link then fails. Build them too.
    && sed -i "s/^if features\['d3d11'\] or features\['egl-angle-win32'\] or (features\['vulkan'\] and win32)$/& or (win32 and get_option('d3d-hwaccel').allowed())/" meson.build \
    && grep -q "or (win32 and get_option('d3d-hwaccel').allowed())" meson.build \
    && meson setup build --cross-file /opt/cross.ini --prefix $PREFIX --buildtype release \
       -Dlibmpv=true -Dcplayer=false -Dgpl=false -Dlua=disabled -Djavascript=disabled -Dlibcurl=enabled \
       -Dvulkan=disabled -Dshaderc=disabled -Dspirv-cross=disabled -Dd3d11=disabled \
       -Dd3d-hwaccel=enabled -Dwasapi=enabled -Dgl=enabled -Dgl-win32=enabled \
       -Dlibarchive=disabled -Drubberband=disabled -Dmanpage-build=disabled -Dhtml-build=disabled \
    && grep -q '#define HAVE_GPL 0' build/config.h && grep -q '#define HAVE_LIBCURL 1' build/config.h \
    && ninja -C build \
    && $HOST-strip build/libmpv-2.dll

# The library and the licences of what's inside it.
RUN mkdir -p /out/licences && cp /src/mpv/build/libmpv-2.dll /out/ \
    && cp /src/mpv/LICENSE.LGPL /out/licences/mpv-LGPL.txt \
    && cp /src/FFmpeg/COPYING.LGPLv2.1 /out/licences/FFmpeg-LGPL.txt \
    && cp /src/libass/COPYING /out/licences/libass.txt \
    && cp /src/libplacebo/LICENSE /out/licences/libplacebo.txt \
    && cp /src/dav1d/COPYING /out/licences/dav1d.txt \
    && cp /src/harfbuzz/COPYING /out/licences/harfbuzz.txt \
    && cp /src/fribidi/COPYING /out/licences/fribidi.txt \
    && cp /src/freetype/LICENSE.TXT /out/licences/freetype.txt \
    && cp /src/zlib/LICENSE /out/licences/zlib.txt \
    && cp /src/curl/COPYING /out/licences/curl.txt \
    && cp /src/nghttp2/COPYING /out/licences/nghttp2.txt \
    && cp /src/ngtcp2/COPYING /out/licences/ngtcp2.txt \
    && cp /src/nghttp3/COPYING /out/licences/nghttp3.txt \
    && cp /src/openssl/LICENSE.txt /out/licences/openssl.txt

FROM scratch
COPY --from=build /out/ /
