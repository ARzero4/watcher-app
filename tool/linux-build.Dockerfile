# Ubuntu 24.04 with Flutter and everything Watcher's Linux build needs, plus what's needed to
# package the AppImage. tool/package-linux.sh builds and uses it.
#   docker build -t watcher-linux-build -f tool/linux-build.Dockerfile tool
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl git unzip xz-utils zip file patchelf python3 binutils \
    clang cmake ninja-build pkg-config make libgtk-3-dev liblzma-dev libstdc++-12-dev \
    libsecret-1-dev libepoxy-dev libfontconfig-dev libpulse-dev libasound2-dev libgnutls28-dev \
    && rm -rf /var/lib/apt/lists/*

ARG FLUTTER_VERSION=3.47.9
RUN curl -fsSL "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz" \
    | tar -xJ -C /opt \
    && git config --global --add safe.directory /opt/flutter
ENV PATH=/opt/flutter/bin:$PATH
RUN flutter --disable-analytics && dart --disable-analytics \
    && flutter config --no-cli-animations --enable-linux-desktop \
    && flutter precache --linux && flutter --version

# appimagetool and the static AppImage runtime (no libfuse2 needed to run the result). Unpacked,
# so building needs no FUSE inside the container.
RUN mkdir -p /opt/appimage && cd /opt/appimage \
    && curl -fsSLo appimagetool.AppImage https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage \
    && curl -fsSLo runtime-x86_64 https://github.com/AppImage/type2-runtime/releases/download/continuous/runtime-x86_64 \
    && sha256sum appimagetool.AppImage runtime-x86_64 | tee versions.txt \
    && chmod +x appimagetool.AppImage && ./appimagetool.AppImage --appimage-extract >/dev/null \
    && mv squashfs-root tool && rm appimagetool.AppImage \
    && ln -s /opt/appimage/tool/AppRun /usr/local/bin/appimagetool
