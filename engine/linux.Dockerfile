# Builds libmpv.so.2 for x86_64 Linux: the same LGPL engine as libmpv-2.dll (see
# windows.Dockerfile), with FFmpeg, libass, libplacebo and their own dependencies linked inside
# it and kept private. It links to the system only for what every Linux desktop has: glibc,
# libstdc++, EGL, fontconfig, PulseAudio, ALSA and GnuTLS.
#   docker build -f engine/linux.Dockerfile --output engine/out/linux engine
FROM ubuntu:24.04 AS build

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates git curl make cmake meson ninja-build nasm pkg-config gcc g++ \
    autoconf automake libtool python3 python3-jinja2 python3-markupsafe \
    libegl-dev libfontconfig-dev libpulse-dev libasound2-dev libgnutls28-dev

ENV PREFIX=/opt/mpv
# Our own libraries come first, so FFmpeg and mpv link the static copies built here.
ENV PKG_CONFIG_PATH=/opt/mpv/lib/pkgconfig PKG_CONFIG=/usr/local/bin/watcher-pkg-config \
    CFLAGS="-O2 -fPIC" CXXFLAGS="-O2 -fPIC"
COPY linux-pkg-config /usr/local/bin/watcher-pkg-config
RUN chmod +x /usr/local/bin/watcher-pkg-config
ENV MESON_STATIC="--prefix /opt/mpv --libdir lib --buildtype release --default-library static -Db_staticpic=true"

WORKDIR /src

RUN git clone --depth 1 -b v1.3.2 https://github.com/madler/zlib && cd zlib \
    && ./configure --static --prefix=$PREFIX && make -j"$(nproc)" install

RUN git clone --depth 1 -b VER-2-15-0 https://github.com/freetype/freetype && cd freetype \
    && meson setup build $MESON_STATIC \
       -Dbrotli=disabled -Dbzip2=disabled -Dharfbuzz=disabled -Dpng=disabled -Dzlib=system \
    && ninja -C build install

RUN git clone --depth 1 -b v1.0.18 https://github.com/fribidi/fribidi && cd fribidi \
    && meson setup build $MESON_STATIC -Ddocs=false -Dbin=false -Dtests=false \
    && ninja -C build install

RUN git clone --depth 1 -b 15.0.0 https://github.com/harfbuzz/harfbuzz && cd harfbuzz \
    && meson setup build $MESON_STATIC \
       -Dtests=disabled -Ddocs=disabled -Dglib=disabled -Dgobject=disabled -Dcairo=disabled \
       -Dicu=disabled -Dfreetype=enabled -Dutilities=disabled \
    && ninja -C build install

# Fonts come from the system's fontconfig, as Linux has no DirectWrite.
RUN git clone --depth 1 -b 0.17.5 https://github.com/libass/libass && cd libass \
    && meson setup build $MESON_STATIC \
       -Dfontconfig=enabled -Ddirectwrite=disabled -Dcoretext=disabled -Dasm=enabled -Dtest=disabled \
    && ninja -C build install

RUN git clone --depth 1 -b 1.5.4 https://github.com/videolan/dav1d && cd dav1d \
    && meson setup build $MESON_STATIC -Denable_tools=false -Denable_tests=false \
    && ninja -C build install

RUN git clone --depth 1 --recurse-submodules --shallow-submodules -b v7.387.0 https://github.com/haasn/libplacebo && cd libplacebo \
    && meson setup build $MESON_STATIC \
       -Dvulkan=disabled -Dd3d11=disabled -Dopengl=enabled -Dshaderc=disabled -Dglslang=disabled \
       -Ddemos=false -Dtests=false -Dlcms=disabled -Dlibdovi=disabled -Ddovi=disabled -Dxxhash=disabled \
    && ninja -C build install

# Nothing is picked up from the build machine by chance: only what's named here.
RUN git clone --depth 1 -b n9.0.2 https://github.com/FFmpeg/FFmpeg && cd FFmpeg \
    && ./configure --prefix=$PREFIX --pkg-config=$PKG_CONFIG --extra-cflags="-I$PREFIX/include" \
       --extra-ldflags="-L$PREFIX/lib" --enable-static --disable-shared --enable-pic \
       --disable-programs --disable-doc --disable-debug --disable-avdevice --disable-encoders \
       --disable-muxers --enable-muxer=spdif --disable-autodetect --enable-iconv --enable-zlib \
       --enable-gnutls --enable-libdav1d \
    && grep -q '^#define CONFIG_GPL 0' config.h && grep -q '^#define CONFIG_NONFREE 0' config.h \
    && make -j"$(nproc)" && make install

# libplacebo is C++, and its pkg-config file doesn't say so. --exclude-libs keeps every static
# library's symbols inside libmpv, so they can't clash with the system's copies in the same app.
RUN if grep -q '^Libs.private:' $PREFIX/lib/pkgconfig/libplacebo.pc; \
       then sed -i 's/^Libs.private:.*/& -lstdc++/' $PREFIX/lib/pkgconfig/libplacebo.pc; \
       else echo 'Libs.private: -lstdc++' >> $PREFIX/lib/pkgconfig/libplacebo.pc; fi \
    && git clone --depth 1 -b v0.41.0 https://github.com/mpv-player/mpv && cd mpv \
    && meson setup build --prefix $PREFIX --libdir lib --buildtype release --default-library shared \
       -Dc_link_args='-Wl,--exclude-libs,ALL -Wl,-O1 -Wl,--as-needed' \
       -Dlibmpv=true -Dcplayer=false -Dgpl=false -Dlua=disabled -Djavascript=disabled \
       -Dvulkan=disabled -Dshaderc=disabled -Dspirv-cross=disabled \
       -Dgl=enabled -Degl=enabled -Dx11=disabled -Dwayland=disabled -Ddrm=disabled -Dgbm=disabled \
       -Dvaapi=disabled -Dvdpau=disabled -Dpulse=enabled -Dalsa=enabled -Dpipewire=disabled \
       -Djack=disabled -Dopenal=disabled -Dsdl2-audio=disabled -Dsdl2-video=disabled \
       -Dsdl2-gamepad=disabled -Dlcms2=disabled -Dlibbluray=disabled -Ddvdnav=disabled \
       -Dcdda=disabled -Duchardet=disabled -Dzimg=disabled -Djpeg=disabled -Dsixel=disabled \
       -Dcaca=disabled -Dvapoursynth=disabled -Dlibarchive=disabled -Drubberband=disabled \
       -Dmanpage-build=disabled -Dhtml-build=disabled \
    && grep -q '#define HAVE_GPL 0' build/config.h \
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
    && readelf -d /out/libmpv.so.2 | grep -E 'NEEDED|SONAME' > /out/libmpv.needed.txt \
    && cat /out/libmpv.needed.txt

FROM scratch
COPY --from=build /out/ /
