# Watcher on Linux

Everything for Linux is built in Docker, so the same commands work from Windows (Git Bash),
macOS or Linux. The result is one file, `dist/linux/Watcher-x86_64.AppImage`, for x86_64.

## Building

From the project root, with Docker running:

```sh
bash tool/package-linux.sh
```

It builds whatever is missing, in this order, then the app:

| Step | Command it runs (also usable on its own) | Output |
| --- | --- | --- |
| Engine (libmpv) | `docker build -f engine/linux.Dockerfile --output engine/out/linux engine` | `engine/out/linux/` |
| Torrent helper | `docker build -f tool/linux-torrent.Dockerfile --output dist/linux/torrent torrent` | `dist/linux/torrent/watcher-torrent` |
| Build image | `docker build -t watcher-linux-build -f tool/linux-build.Dockerfile tool` | image `watcher-linux-build` |
| App and AppImage | `tool/linux-build.sh` and the rest of `package-linux.sh`, inside that image | `dist/linux/Watcher-x86_64.AppImage`, `dist/linux/bundle/` |

To rebuild the engine or the helper, delete `engine/out/linux/` or `dist/linux/torrent/` first.
The project is mounted read-only and copied inside the container, so the build never touches
`.dart_tool`, `build/` or `pubspec.lock` on the host (`flutter pub get --enforce-lockfile`).
Dart packages are cached in the Docker volume `watcher-linux-pub`.

Timings on this PC (16 threads): engine about 10 minutes the first time, helper 2 minutes,
build image 5 minutes, then about 3 minutes per app build.

### The engine

`engine/linux.Dockerfile` builds the same LGPL engine as Windows, at the same versions: zlib
1.3.2, FreeType 2.15.0, FriBidi 1.0.18, HarfBuzz 15.0.0, libass 0.17.5, dav1d 1.5.4, libplacebo
7.387.0, FFmpeg n9.0.2 (`--disable-encoders --disable-muxers --enable-muxer=spdif`, no
`--enable-gpl`; the build checks `CONFIG_GPL 0` and `CONFIG_NONFREE 0`) and mpv 0.41.0
(`-Dgpl=false -Dlibmpv=true -Dcplayer=false`; checks `HAVE_GPL 0`). FFmpeg reports
"License: LGPL version 2.1 or later".

Those libraries are linked into `libmpv.so.2` (about 33 MB) with `--exclude-libs,ALL`, so their
symbols stay private and can't clash with the system's FreeType or HarfBuzz that GTK loads. It
links to the system only for: glibc, libstdc++, EGL, fontconfig (libass finds fonts through it,
as Linux has no DirectWrite), PulseAudio, ALSA and GnuTLS (https). `engine/linux-pkg-config`
asks pkg-config for static flags for our own libraries and shared ones for those. The list is
written to `engine/out/linux/libmpv.needed.txt`; licences go to `engine/out/linux/licences/`
and ship in the app under `data/licences/`.

Linux differences from Windows: no hardware decoding (no VA-API or VDPAU; `hwdec` falls back to
software), sound through PulseAudio (which PipeWire also serves) or ALSA, and TLS through GnuTLS
instead of Schannel.

### Making sure our engine is the one used

media_kit's Linux video plugin is compiled against libmpv found through pkg-config, and the Dart
side opens `libmpv.so` by name, which could pick up a system copy. So:

- `linux/CMakeLists.txt` writes a pkg-config file and a one-line linker script
  (`INPUT(.../engine/out/linux/libmpv.so.2)`) into the build folder and puts them first on
  `PKG_CONFIG_PATH`; the plugin is given the runpath `$ORIGIN` so it loads `lib/libmpv.so.2`
  from the bundle; and our `libmpv.so.2`, its licences and the torrent helper are installed into
  the bundle.
- `linux/runner/main.cc` sets `LIBMPV_LIBRARY_PATH` to the bundle's `lib/libmpv.so.2` before
  Flutter starts, which media_kit reads before trying any name, so both sides use the same copy.

If `engine/out/linux/libmpv.so.2` is missing, CMake warns and falls back to the system's libmpv.

### The AppImage

`tool/package-linux.sh` copies the Flutter bundle into an AppDir, adds the libraries the bundle
needs directly that a desktop may not have (today only `libsecret-1.so.0`), sets every library in
`lib/` to look beside itself (`patchelf --set-rpath '$ORIGIN'`), adds `AppRun`, a `.desktop` file
and the icon (the PNG inside `windows/runner/resources/app_icon.ico`, currently Flutter's default
picture), and packs it with appimagetool and the static type2 runtime, so it runs without
libfuse2. appimagetool and the runtime come from their `continuous` releases; their SHA-256 are
printed when the build image is made.

Left to the system on purpose: glibc, libstdc++, GTK 3 and its stack, GL/EGL, X11/Wayland,
fontconfig, PulseAudio, ALSA and GnuTLS (a bundled GnuTLS would look for certificates in
Ubuntu's place and fail on other distributions).

**Needs:** x86_64, glibc 2.39 or newer (built on Ubuntu 24.04: Ubuntu 24.04+, Debian 13,
Fedora 40+ and similar), GTK 3, libpulse0 or PipeWire's Pulse layer, libasound2, libgnutls30,
EGL. FUSE isn't needed if the AppImage is run with `--appimage-extract-and-run`.

## Staying signed in without a keyring

flutter_secure_storage keeps the renewal token in the Secret Service keyring through libsecret.
Many Linux machines don't run one, and then every start would mean signing in again. On Linux,
`SecureVault` (in `lib/access/access_client.dart`) falls back to `FileVault`
(`lib/access/file_vault.dart`) whenever the keyring call fails:

- the token is saved to `renewal.vault` in the app support folder
  (`~/.local/share/dev.abhiman.watcher/`), with permissions 600;
- it's sealed with AES-256-GCM (pointycastle), under a key made with HMAC-SHA256 from
  `/etc/machine-id` and a fresh random salt for each save, with a random nonce;
- a file copied to another machine, or damaged, reads as nothing (sign in again);
- when the keyring works again, saving there removes the file copy; signing out clears both.

The key comes from the machine ID, which any local user can read, so the protection against
another account on the same machine is the file's permissions; what it stops is the token
working when copied off the machine. Windows and macOS are unchanged.

## What was tested (2 November 2026)

- `flutter test test/file_vault_test.dart`: 7 tests on Windows, 8 on Linux (in
  `watcher-linux-build`; the extra one checks the file is mode 600). All pass, including
  `SecureVault` falling back when the keyring plugin fails.
- The full app suite (`node --no-deprecation tool/test-with-server.mjs ...`) and `node --test`
  in `server/` still pass.
- `bash tool/linux-selftest.sh <out> <media> [image cache]` runs both AppImages in a plain
  Ubuntu 24.04 container (`tool/linux-run.Dockerfile`: no build tools, no keyring, no D-Bus,
  `--network none`, Xvfb with Mesa software GL, Openbox, ALSA null output):
  - the self-test build pictured Home, the Inception title page, Downloads and the player at
    1280x720, from the app's own self-capture;
  - local AC-3 5.1 and E-AC-3 5.1 files decoded through our engine (`audio-codec-name` ac3 and
    eac3, source 5.1(side), mixed to stereo for the output; `current-ao` alsa), and a longer
    AC-3 film was pictured mid-play;
  - the release build started on the sign-in screen (the keyring failed with "libsecret_error:
    ... dbus-launch", and the app carried on to sign-in rather than stopping), and through
    xdotool on the virtual screen was dragged by its top strip (moved by 140,84), maximized to
    1920x1080, restored, minimized (unmapped), shown again and closed with its own close
    button, exiting with code 0;
  - `ldd` showed the video plugin loading `libmpv.so.2` from inside the AppImage.

Not tested: a real desktop session (GNOME, KDE, Wayland), a real sound device, GPU rendering,
hardware decoding (not built), signing in against the live service (never contacted), the
torrent helper downloading anything (it was built and packaged, not run), and other
distributions than Ubuntu 24.04.
