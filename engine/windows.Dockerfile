# Builds libmpv-2.dll for Windows: FFmpeg with every sound decoder, and mpv on top. It stays
# LGPL by leaving out FFmpeg's and mpv's GPL parts.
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

RUN git clone --depth 1 -b v1.3.2 https://github.com/madler/zlib && cd zlib \
    && make -f win32/Makefile.gcc -j"$(nproc)" PREFIX=$HOST- libz.a \
    && make -f win32/Makefile.gcc install PREFIX=$HOST- SHARED_MODE=0 \
       BINARY_PATH=$PREFIX/bin INCLUDE_PATH=$PREFIX/include LIBRARY_PATH=$PREFIX/lib \
    && printf 'prefix=/opt/w64\nName: zlib\nDescription: zlib\nVersion: 1.3.2\nLibs: -L/opt/w64/lib -lz\nCflags: -I/opt/w64/include\n' > $PREFIX/lib/pkgconfig/zlib.pc

RUN git clone --depth 1 -b VER-2-15-0 https://github.com/freetype/freetype && cd freetype \
    && meson setup build --cross-file /opt/cross.ini --prefix $PREFIX --buildtype release --default-library static \
       -Dbrotli=disabled -Dbzip2=disabled -Dharfbuzz=disabled -Dpng=disabled -Dzlib=system \
    && ninja -C build install

RUN git clone --depth 1 -b v1.0.18 https://github.com/fribidi/fribidi && cd fribidi \
    && meson setup build --cross-file /opt/cross.ini --prefix $PREFIX --buildtype release --default-library static \
       -Ddocs=false -Dbin=false -Dtests=false \
    && ninja -C build install

RUN git clone --depth 1 -b 15.0.0 https://github.com/harfbuzz/harfbuzz && cd harfbuzz \
    && meson setup build --cross-file /opt/cross.ini --prefix $PREFIX --buildtype release --default-library static \
       -Dtests=disabled -Ddocs=disabled -Dglib=disabled -Dgobject=disabled -Dcairo=disabled \
       -Dicu=disabled -Dfreetype=enabled -Dutilities=disabled \
    && ninja -C build install

RUN git clone --depth 1 -b 0.17.5 https://github.com/libass/libass && cd libass \
    && meson setup build --cross-file /opt/cross.ini --prefix $PREFIX --buildtype release --default-library static \
       -Dfontconfig=disabled -Ddirectwrite=enabled -Dasm=enabled -Dtest=disabled \
    && ninja -C build install

RUN git clone --depth 1 -b 1.5.4 https://github.com/videolan/dav1d && cd dav1d \
    && meson setup build --cross-file /opt/cross.ini --prefix $PREFIX --buildtype release --default-library static \
       -Denable_tools=false -Denable_tests=false \
    && ninja -C build install

RUN git clone --depth 1 --recurse-submodules --shallow-submodules -b v7.387.0 https://github.com/haasn/libplacebo && cd libplacebo \
    && meson setup build --cross-file /opt/cross.ini --prefix $PREFIX --buildtype release --default-library static \
       -Dvulkan=disabled -Dd3d11=disabled -Dopengl=enabled -Dshaderc=disabled -Dglslang=disabled \
       -Ddemos=false -Dtests=false -Dlcms=disabled -Dlibdovi=disabled -Ddovi=disabled -Dxxhash=disabled \
    && ninja -C build install

RUN git clone --depth 1 -b n9.0.2 https://github.com/FFmpeg/FFmpeg && cd FFmpeg \
    && ./configure --prefix=$PREFIX --enable-cross-compile --target-os=mingw32 --arch=x86_64 \
       --cross-prefix=$HOST- --pkg-config=$HOST-pkg-config --extra-cflags=-I$PREFIX/include \
       --extra-ldflags=-L$PREFIX/lib --enable-static --disable-shared --disable-programs \
       --disable-doc --disable-debug --disable-avdevice --disable-encoders --disable-muxers \
       --enable-muxer=spdif --enable-schannel --enable-libdav1d --enable-zlib \
       --enable-d3d11va --enable-dxva2 \
    && make -j"$(nproc)" && make install

# libplacebo is C++, and its pkg-config file doesn't say so.
RUN sed -i '/^Libs.private:/d' $PREFIX/lib/pkgconfig/libplacebo.pc \
    && echo 'Libs.private: -l:libstdc++.a' >> $PREFIX/lib/pkgconfig/libplacebo.pc \
    && git clone --depth 1 -b v0.41.0 https://github.com/mpv-player/mpv && cd mpv \
    && meson setup build --cross-file /opt/cross.ini --prefix $PREFIX --buildtype release \
       -Dlibmpv=true -Dcplayer=false -Dgpl=false -Dlua=disabled -Djavascript=disabled \
       -Dvulkan=disabled -Dshaderc=disabled -Dspirv-cross=disabled -Dd3d11=disabled \
       -Dd3d-hwaccel=enabled -Dwasapi=enabled -Dgl=enabled -Dgl-win32=enabled \
       -Dlibarchive=disabled -Drubberband=disabled -Dmanpage-build=disabled -Dhtml-build=disabled \
    && ninja -C build \
    && $HOST-strip build/libmpv-2.dll

FROM scratch
COPY --from=build /src/mpv/build/libmpv-2.dll /
