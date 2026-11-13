# Builds libmpv.so for Android (arm64-v8a, armeabi-v7a, x86_64): the same LGPL engine as the
# Windows and Linux ones (FFmpeg release/9.0, libass, libplacebo, dav1d), with MediaCodec
# decoding, FFmpeg's HTTPS through OpenSSL 3.5, and FFmpeg's decoders, demuxers and filters chosen
# for films (engine/android/build.sh lists them), all linked with link-time optimisation. It
# is packed as media_kit_libs_android_video packs its own: one .jar per ABI holding
# lib/<abi>/libmpv.so and lib/<abi>/libmediakitandroidhelper.so (media_kit's small JNI helper,
# built here from its source), which android/build.gradle.kts swaps in for media_kit's 2023 jars.
#   docker build -f engine/android.Dockerfile --output engine/out/android engine
# The three ABIs build side by side; engine/android/build.sh holds the steps. samples/ holds a
# small film in each format kept, for integration_test/engine_test.dart (engine/android/samples.sh).
FROM ubuntu:24.04 AS base

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates git curl unzip zip make cmake meson ninja-build nasm pkg-config perl gcc \
    libc6-dev python3 python3-jinja2 python3-markupsafe file

# NDK r28c (28.2.13676358, as the app's own Gradle build uses), checked against the SHA-1 in
# Google's repository list. It links 16 KB page aligned by default, which Android 15+ wants.
ARG NDK=android-ndk-r28c
ARG NDK_SHA1=a7b54a5de87fecd125a17d54f73c446199e72a64
RUN curl -fsSLo /tmp/ndk.zip https://dl.google.com/android/repository/$NDK-linux.zip \
    && echo "$NDK_SHA1  /tmp/ndk.zip" | sha1sum -c - \
    && unzip -q /tmp/ndk.zip -d /opt && mv /opt/$NDK /opt/ndk && rm /tmp/ndk.zip

WORKDIR /src

# The same versions as windows.Dockerfile and linux.Dockerfile. zlib is our own static copy, as
# on Linux, so nothing depends on which zlib a phone has.
RUN git clone --depth 1 -b v1.3.2 https://github.com/madler/zlib \
    && git clone --depth 1 -b VER-2-15-0 https://github.com/freetype/freetype \
    && git clone --depth 1 -b v1.0.18 https://github.com/fribidi/fribidi \
    && git clone --depth 1 -b 15.0.0 https://github.com/harfbuzz/harfbuzz \
    && git clone --depth 1 -b 0.17.5 https://github.com/libass/libass \
    && git clone --depth 1 -b 1.5.4 https://github.com/videolan/dav1d \
    && git clone --depth 1 --recurse-submodules --shallow-submodules -b v7.387.0 https://github.com/haasn/libplacebo \
    && git clone --depth 1 -b openssl-3.5.9 https://github.com/openssl/openssl \
    && git clone --depth 1 -b v0.42.0 https://github.com/mpv-player/mpv \
    && git clone --depth 1 -b v2.15.4 https://gitlab.gnome.org/GNOME/libxml2.git libxml2

# FFmpeg's release/9.0 branch at the commit windows.Dockerfile names.
ARG FFMPEG_COMMIT=d838f9f9aeb0e09b4d068e2af20a46a12640696f
RUN git init -q FFmpeg && cd FFmpeg \
    && git fetch -q --depth 1 https://github.com/FFmpeg/FFmpeg $FFMPEG_COMMIT && git checkout -q FETCH_HEAD

# media_kit's JNI helper (MIT), at the commit media_kit's own Android build uses. media_kit's
# Dart code finds the app's JavaVM through it and hands it to FFmpeg for MediaCodec.
ARG HELPER_COMMIT=42054e5d479f39ccbb0ae604862e2bcaf59b74c2
RUN git init -q media-kit-android-helper && cd media-kit-android-helper \
    && git fetch -q --depth 1 https://github.com/media-kit/media-kit-android-helper $HELPER_COMMIT \
    && git checkout -q FETCH_HEAD

COPY android/build.sh android/ffmpeg-android-cacerts.patch /opt/watcher/

FROM base AS arm64-v8a
RUN bash /opt/watcher/build.sh arm64-v8a

FROM base AS armeabi-v7a
RUN bash /opt/watcher/build.sh armeabi-v7a

FROM base AS x86_64
RUN bash /opt/watcher/build.sh x86_64

# Test films, made with Ubuntu's own ffmpeg, which has the encoders ours leaves out.
FROM ubuntu:24.04 AS samples
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg
COPY android/samples.sh /opt/watcher/samples.sh
RUN bash /opt/watcher/samples.sh /samples

# One jar per ABI, as media_kit ships them, with fixed dates so the same source gives the same
# bytes. Unstripped copies stay beside them for reading crash stacks.
FROM base AS pack
COPY --from=arm64-v8a /out/ /out/
COPY --from=armeabi-v7a /out/ /out/
COPY --from=x86_64 /out/ /out/
RUN mkdir -p /pkg && cd /out \
    && find lib -exec touch -h -d '2026-01-01 00:00:00' {} + \
    && for abi in arm64-v8a armeabi-v7a x86_64; do \
         zip -X -q -r /pkg/watcher-$abi.jar lib/$abi/libmpv.so lib/$abi/libmediakitandroidhelper.so; \
       done \
    && mv /out/symbols /out/licences /out/versions.txt /pkg/ \
    && cd /pkg && sha256sum *.jar | tee sha256.txt && ls -l

FROM scratch
COPY --from=pack /pkg/ /
COPY --from=samples /samples/ /samples/
