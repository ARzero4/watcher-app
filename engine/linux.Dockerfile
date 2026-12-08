# Builds libmpv.so.2 for x86_64 Linux: the same LGPL engine as libmpv-2.dll (see
# windows.Dockerfile), with FFmpeg, libass, libplacebo, libcurl and their own dependencies linked
# inside it and kept private. It links to the system only for what every Linux desktop has: glibc,
# libstdc++, EGL, fontconfig, PulseAudio, ALSA and GnuTLS (with its Nettle). FFmpeg has only what
# films need (ffmpeg-films.sh, as on Windows and Android), and every library is built with each
# function in a section of its own, so the final link drops what nothing calls.
#   docker build -f engine/linux.Dockerfile --output engine/out/linux engine
FROM ubuntu:24.04 AS build

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates git curl make cmake meson ninja-build nasm pkg-config gcc g++ \
    autoconf automake libtool python3 python3-jinja2 python3-markupsafe \
    libegl-dev libfontconfig-dev libpulse-dev libasound2-dev libgnutls28-dev

ENV PREFIX=/opt/mpv
# Our own libraries come first, so FFmpeg and mpv link the static copies built here.
ENV PKG_CONFIG_PATH=/opt/mpv/lib/pkgconfig PKG_CONFIG=/usr/local/bin/watcher-pkg-config \
    CFLAGS="-O2 -fPIC -ffunction-sections -fdata-sections" \
    CXXFLAGS="-O2 -fPIC -ffunction-sections -fdata-sections"
COPY linux-pkg-config /usr/local/bin/watcher-pkg-config
RUN chmod +x /usr/local/bin/watcher-pkg-config
ENV MESON_STATIC="--prefix /opt/mpv --libdir lib --buildtype release --default-library static -Db_staticpic=true"
# FreeType, FriBidi, HarfBuzz and libplacebo are built for size, as on Android and Windows: fonts,
# text shaping and the renderer's setup aren't per-frame work.
ENV SMALL="-Os -fPIC -ffunction-sections -fdata-sections"

WORKDIR /src

RUN git clone --depth 1 -b v1.4 https://github.com/madler/zlib && cd zlib \
    && ./configure --static --prefix=$PREFIX && make -j"$(nproc)" install

RUN git clone --depth 1 -b VER-2-15-0 https://github.com/freetype/freetype && cd freetype \
    && CFLAGS="$SMALL" CXXFLAGS="$SMALL" meson setup build $MESON_STATIC \
       -Dbrotli=disabled -Dbzip2=disabled -Dharfbuzz=disabled -Dpng=disabled -Dzlib=system \
    && ninja -C build install

RUN git clone --depth 1 -b v1.0.18 https://github.com/fribidi/fribidi && cd fribidi \
    && CFLAGS="$SMALL" CXXFLAGS="$SMALL" meson setup build $MESON_STATIC -Ddocs=false -Dbin=false -Dtests=false \
    && ninja -C build install

RUN git clone --depth 1 -b 15.2.0 https://github.com/harfbuzz/harfbuzz && cd harfbuzz \
    && CFLAGS="$SMALL" CXXFLAGS="$SMALL" meson setup build $MESON_STATIC \
       -Dtests=disabled -Ddocs=disabled -Dglib=disabled -Dgobject=disabled -Dcairo=disabled \
       -Dicu=disabled -Dfreetype=enabled -Dutilities=disabled \
    && ninja -C build install

# Fonts come from the system's fontconfig, as Linux has no DirectWrite.
RUN git clone --depth 1 -b 0.17.5 https://github.com/libass/libass && cd libass \
    && meson setup build $MESON_STATIC \
       -Dfontconfig=enabled -Ddirectwrite=disabled -Dcoretext=disabled -Dasm=enabled -Dtest=disabled \
    && ninja -C build install

RUN git clone --depth 1 -b 1.5.5 https://github.com/videolan/dav1d && cd dav1d \
    && meson setup build $MESON_STATIC -Denable_tools=false -Denable_tests=false \
    && ninja -C build install

RUN git clone --depth 1 --recurse-submodules --shallow-submodules -b v7.387.0 https://github.com/haasn/libplacebo && cd libplacebo \
    && CFLAGS="$SMALL" CXXFLAGS="$SMALL" meson setup build $MESON_STATIC \
       -Dvulkan=disabled -Dd3d11=disabled -Dopengl=enabled -Dshaderc=disabled -Dglslang=disabled \
       -Ddemos=false -Dtests=false -Dlcms=disabled -Dlibdovi=disabled -Ddovi=disabled -Dxxhash=disabled \
    && ninja -C build install

# FFmpeg n9.0.3, at the commit windows.Dockerfile names. Nothing is picked up from the build machine by chance: only what's named here.
# Only the decoders, demuxers, parsers, protocols and filters films need (ffmpeg-films.sh).
ARG FFMPEG_COMMIT=76c070aa057b590b75343e848f8b98b03c496572
COPY ffmpeg-films.sh /opt/ffmpeg-films.sh
RUN git init -q FFmpeg && cd FFmpeg \
    && git fetch -q --depth 1 https://github.com/FFmpeg/FFmpeg $FFMPEG_COMMIT && git checkout -q FETCH_HEAD \
    && ./configure --prefix=$PREFIX --pkg-config=$PKG_CONFIG --extra-cflags="-I$PREFIX/include -ffunction-sections -fdata-sections" \
       --extra-ldflags="-L$PREFIX/lib" --enable-static --disable-shared --enable-pic \
       --disable-programs --disable-doc --disable-debug --disable-avdevice --disable-encoders \
       --disable-muxers --enable-muxer=spdif --disable-autodetect --enable-iconv --enable-zlib \
       --enable-gnutls --enable-libdav1d $(sh /opt/ffmpeg-films.sh args) \
    && sh /opt/ffmpeg-films.sh check \
    && grep -q '^#define CONFIG_GPL 0' config.h && grep -q '^#define CONFIG_NONFREE 0' config.h \
    && make -j"$(nproc)" && make install

# libcurl, for mpv's own network backend: HTTP/2 through nghttp2, HTTP/3 (QUIC) through ngtcp2
# and nghttp3, connections kept and reused, retries. TLS (QUIC's too) through the system's
# GnuTLS and its certificate store, as FFmpeg's; curl also uses GnuTLS's Nettle. Only what mpv
# opens (HTTP, HTTPS, FTP) is built in. HTTP/3 is used only when mpv's --curl-http-version is 3
# (QUIC first, falling back to HTTP/2 or 1.1 over TCP).
RUN apt-get install -y --no-install-recommends nettle-dev \
    && git clone --depth 1 -b v1.71.0 https://github.com/nghttp2/nghttp2 && cd nghttp2 \
    && cmake -B build -G Ninja -DCMAKE_INSTALL_PREFIX=$PREFIX -DCMAKE_INSTALL_LIBDIR=lib \
       -DCMAKE_BUILD_TYPE=Release -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
       -DENABLE_LIB_ONLY=ON -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON \
       -DENABLE_DOC=OFF -DBUILD_TESTING=OFF -DENABLE_FAILMALLOC=OFF \
    && ninja -C build install

RUN git clone --depth 1 --recurse-submodules --shallow-submodules -b v1.19.0 https://github.com/ngtcp2/nghttp3 && cd nghttp3 \
    && cmake -B build -G Ninja -DCMAKE_INSTALL_PREFIX=$PREFIX -DCMAKE_INSTALL_LIBDIR=lib \
       -DCMAKE_BUILD_TYPE=Release -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
       -DENABLE_LIB_ONLY=ON -DENABLE_SHARED_LIB=OFF -DENABLE_STATIC_LIB=ON -DBUILD_TESTING=OFF \
    && ninja -C build install

# ngtcp2's crypto library for GnuTLS.
RUN git clone --depth 1 -b v1.26.0 https://github.com/ngtcp2/ngtcp2 && cd ngtcp2 \
    && cmake -B build -G Ninja -DCMAKE_INSTALL_PREFIX=$PREFIX -DCMAKE_INSTALL_LIBDIR=lib \
       -DCMAKE_BUILD_TYPE=Release -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
       -DENABLE_LIB_ONLY=ON -DENABLE_SHARED_LIB=OFF -DENABLE_STATIC_LIB=ON -DBUILD_TESTING=OFF \
       -DENABLE_OPENSSL=OFF -DENABLE_GNUTLS=ON \
    && ninja -C build install \
    && test -f $PREFIX/lib/pkgconfig/libngtcp2_crypto_gnutls.pc

RUN git clone --depth 1 -b curl-8_23_0 https://github.com/curl/curl && cd curl \
    && cmake -B build -G Ninja -DCMAKE_INSTALL_PREFIX=$PREFIX -DCMAKE_INSTALL_LIBDIR=lib \
       -DCMAKE_BUILD_TYPE=Release -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DCMAKE_PREFIX_PATH=$PREFIX \
       -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON -DBUILD_CURL_EXE=OFF -DBUILD_TESTING=OFF \
       -DBUILD_EXAMPLES=OFF -DBUILD_LIBCURL_DOCS=OFF -DBUILD_MISC_DOCS=OFF -DENABLE_CURL_MANUAL=OFF \
       -DCURL_USE_PKGCONFIG=ON -DCURL_USE_GNUTLS=ON -DCURL_USE_OPENSSL=OFF -DUSE_NGHTTP2=ON -DUSE_NGTCP2=ON \
       -DCURL_ZLIB=ON -DCURL_BROTLI=OFF -DCURL_ZSTD=OFF -DUSE_LIBIDN2=OFF -DCURL_USE_LIBPSL=OFF \
       -DCURL_USE_LIBSSH2=OFF -DCURL_USE_GSSAPI=OFF -DCURL_CA_BUNDLE=none -DCURL_CA_PATH=none \
       -DCURL_CA_NATIVE=ON \
       -DCURL_DISABLE_LDAP=ON -DCURL_DISABLE_LDAPS=ON -DCURL_DISABLE_DICT=ON -DCURL_DISABLE_GOPHER=ON \
       -DCURL_DISABLE_IMAP=ON -DCURL_DISABLE_MQTT=ON -DCURL_DISABLE_POP3=ON -DCURL_DISABLE_RTSP=ON \
       -DCURL_DISABLE_SMTP=ON -DCURL_DISABLE_TELNET=ON -DCURL_DISABLE_TFTP=ON -DCURL_DISABLE_IPFS=ON \
       -DCURL_DISABLE_WEBSOCKETS=ON -DCURL_DISABLE_FILE=ON -DCURL_DISABLE_NTLM=ON \
    && ninja -C build install \
    && grep -q '#define USE_NGTCP2 1' build/lib/curl_config.h \
    # GnuTLS and Nettle are the system's shared libraries, so libcurl asks for them by name only;
    # left in Requires, pkg-config --static would ask for every library GnuTLS itself uses (and
    # ngtcp2's GnuTLS crypto library asks for GnuTLS that way, so it's named here too).
    && sed -i -e 's/^Requires:.*/Requires: libnghttp2, libnghttp3, libngtcp2, zlib/' -e '/^Requires.private:/d' \
       -e 's/^Libs:.*/Libs: -L${libdir} -lcurl -lngtcp2_crypto_gnutls -lngtcp2 -lgnutls -lhogweed -lnettle/' \
       -e '/^Libs.private:/d' $PREFIX/lib/pkgconfig/libcurl.pc \
    && grep '^Requires\|^Libs\|^Cflags' $PREFIX/lib/pkgconfig/libcurl.pc

# libplacebo is C++, and its pkg-config file doesn't say so. --exclude-libs keeps every static
# library's symbols inside libmpv, so they can't clash with the system's copies in the same app;
# --gc-sections drops what nothing calls.
RUN if grep -q '^Libs.private:' $PREFIX/lib/pkgconfig/libplacebo.pc; \
       then sed -i 's/^Libs.private:.*/& -lstdc++/' $PREFIX/lib/pkgconfig/libplacebo.pc; \
       else echo 'Libs.private: -lstdc++' >> $PREFIX/lib/pkgconfig/libplacebo.pc; fi \
    && git clone --depth 1 -b v0.42.0 https://github.com/mpv-player/mpv && cd mpv \
    && meson setup build --prefix $PREFIX --libdir lib --buildtype release --default-library shared \
       -Dc_link_args='-Wl,--exclude-libs,ALL -Wl,-O1 -Wl,--as-needed -Wl,--gc-sections' \
       -Dlibmpv=true -Dcplayer=false -Dgpl=false -Dlua=disabled -Djavascript=disabled -Dlibcurl=enabled \
       -Dvulkan=disabled -Dshaderc=disabled -Dspirv-cross=disabled \
       -Dgl=enabled -Degl=enabled -Dx11=disabled -Dwayland=disabled -Ddrm=disabled -Dgbm=disabled \
       -Dvaapi=disabled -Dvdpau=disabled -Dpulse=enabled -Dalsa=enabled -Dpipewire=disabled \
       -Djack=disabled -Dopenal=disabled -Dsdl2-audio=disabled -Dsdl2-video=disabled \
       -Dsdl2-gamepad=disabled -Dlcms2=disabled -Dlibbluray=disabled -Ddvdnav=disabled \
       -Dcdda=disabled -Duchardet=disabled -Dzimg=disabled -Djpeg=disabled -Dsixel=disabled \
       -Dcaca=disabled -Dvapoursynth=disabled -Dlibarchive=disabled -Drubberband=disabled \
       -Dmanpage-build=disabled -Dhtml-build=disabled \
    && grep -q '#define HAVE_GPL 0' build/config.h && grep -q '#define HAVE_LIBCURL 1' build/config.h \
    && ninja -C build && ninja -C build install

# The library, its headers (media_kit's Linux plugin is compiled against them) and the
# licences that come with it.
RUN mkdir -p /out/include/mpv /out/licences \
    && cp -L $PREFIX/lib/libmpv.so.2 /out/libmpv.so.2 && strip --strip-unneeded /out/libmpv.so.2 \
    && cp $PREFIX/include/mpv/*.h /out/include/mpv/ \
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
    && readelf -d /out/libmpv.so.2 | grep -E 'NEEDED|SONAME' > /out/libmpv.needed.txt \
    && cat /out/libmpv.needed.txt

FROM scratch
COPY --from=build /out/ /
