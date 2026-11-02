# A plain Ubuntu 24.04 desktop without any build tools or -dev packages, for trying the AppImage:
# a virtual screen (Xvfb) drawn in software by Mesa, a small window manager (Openbox) so the
# window buttons and dragging have something to talk to, and xdotool to press them inside it.
# No keyring and no D-Bus, as on many machines. Sound goes to ALSA's null device.
#   docker build -t watcher-linux-run -f tool/linux-run.Dockerfile tool
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    libgtk-3-0t64 libpulse0 libasound2t64 libgnutls30t64 libfontconfig1 fonts-dejavu-core \
    libegl1 libgl1 libgles2 libgl1-mesa-dri libegl-mesa0 \
    xvfb xauth x11-utils xdotool openbox ca-certificates file \
    && rm -rf /var/lib/apt/lists/* \
    && printf 'pcm.!default { type null }\n' > /etc/asound.conf \
    && useradd -m viewer

USER viewer
WORKDIR /home/viewer
