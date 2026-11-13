# Watcher on Android

The same Flutter app as the desktop, built for phones and tablets (app id `dev.abhiman.watcher`,
minimum Android 7.0 / API 24, target API 36). Everything Android-only is behind
`Platform.isAndroid` (or the touch switch), so desktop builds behave exactly as before.

## Build

Needs: Flutter, the Android SDK (platform 36, NDK 28.2.13676358, licences accepted), Java 17.
For the torrent helper also: Rust with `aarch64-linux-android armv7-linux-androideabi
x86_64-linux-android` targets and `cargo install cargo-ndk`.

```sh
# 1. The torrent helper, once per change to torrent/ (writes android/app/src/main/jniLibs/*)
ANDROID_NDK_HOME=$LOCALAPPDATA/Android/Sdk/ndk/28.2.13676358 bash torrent/build-android.sh

# 2. The app
flutter build apk --debug
flutter build apk --release     # signed with the release key, see below

# A release to publish: four APKs into dist\final (PowerShell), the code obfuscated
powershell -ExecutionPolicy Bypass -File tool/package-android.ps1

# A self-test build: skips sign-in and saves pictures of itself (in Git Bash, prefix
# MSYS_NO_PATHCONV=1 or the path is rewritten into a Windows one)
flutter build apk --debug --target-platform android-x64 --dart-define=WATCHER_PREVIEW=true \
  --dart-define=WATCHER_SHOTS=/data/user/0/dev.abhiman.watcher/files/shots
```

APKs land in `build/app/outputs/flutter-apk/`.

`tool/package-android.ps1` runs `flutter build apk --release --split-per-abi --obfuscate
--split-debug-info=dist\symbols\<version>\android` and copies the four APKs into `dist\final`
for `tool\publish-update.ps1`: `Watcher-<version>-android.apk` for every phone (first installs
from a share link), and `-android-arm64.apk`, `-android-arm.apk` (32-bit ARM, older TV boxes) and
`-android-x64.apk` (Chromebooks, emulators), each with only its own processor's libraries, about
a third of the size. One Gradle build makes all four (`android/app/build.gradle.kts` adds the
universal APK to Flutter's split), every one with the same versionCode
(`force-version-code-ignoring-abi` in `android/gradle.properties`, rather than Flutter's 1000 more
per processor), so a phone moves from the universal APK to its own and back at the same version.
The app asks Android which processor it runs on first (`Build.SUPPORTED_ABIS[0]`) and its
self-update fetches that APK when the release has one, else the universal one. `-Test` builds a
throwaway copy into `dist\android-test` instead, signed with the debug key if there's no release
key.

The symbols in `dist\symbols\<version>\android` are never shipped; keep them while anyone runs
that version. A stack trace from a release (adb logcat, from the `*** *** ***` line down: its
`arch:` and `build_id` lines, then frames as `#00 abs ... virt 00000000002a0040 ...`) reads back
into names with
`flutter symbolize -i trace.txt -d dist\symbols\<version>\android\app.android-arm64.symbols`
(`app.android-arm.symbols` or `app.android-x64.symbols` as `arch:` says; the `build_id` matches
the one in the file). Flutter 3.47's symbolizer can stop at "Cannot locate isolate instructions
section", as it predates the snapshot's newer layout; the NDK's own symbolizer reads the same file,
given each frame's `virt` address (checked on a 1.0.17 build):
`llvm-symbolizer --obj=dist\symbols\<version>\android\app.android-arm64.symbols 0x2a0040`
(in `<ndk>\toolchains\llvm\prebuilt\windows-x86_64\bin`), giving the function and its file and
line.

## Release signing

The key is kept outside the project: `C:\Users\admin\.android-watcher\watcher-release.jks`, with
its path and passwords in `C:\Users\admin\.android-watcher\keystore.properties` (never print or
copy it). `android/key.properties` only points at that file and is git-ignored; nothing about it
goes into the APK. Without `android/key.properties` (or if it names no `storeFile`), a release
build stops with "No release key" when the APK or app bundle is packaged; debug builds and
`flutter run` are unaffected. A release APK signed with the debug key can't update, or be updated
by, the real one, and Android gives it a different device id (see below), so it must never reach a
friend. For a throwaway test build only, `flutter build apk --release -PallowDebugSigning=true`
signs it with the debug key and Gradle prints a warning. Losing the key means phones can't update
the app in place, so back up the `.android-watcher` folder.

## What differs from the desktop

| Area | Android |
| --- | --- |
| Device lock | `ThisDevice` hashes `Settings.Secure.ANDROID_ID` (per app, per phone, until a factory reset), platform `android`, label = phone model. Kotlin: `MainActivity`, method `deviceId`. Dart: `lib/access/android_device.dart`. |
| Sign-in token | `flutter_secure_storage` (Android keystore). |
| Window | No window buttons, no window dragging, no `window_manager` calls. |
| Fullscreen | Immersive mode and landscape; back to upright on exit. Phones (shortest side < 600 dp) stay upright elsewhere; tablets turn freely. |
| Picture in picture | Android's own. The PiP button enters it; leaving the app while a film plays enters it automatically (Android 12+ auto-enter, older via `onUserLeaveHint`). In PiP only the picture and subtitles show. Closing the small window pauses the film. |
| Outside players | None (not offered). |
| Touch | See "Touch" below. |
| Downloads | Saved to the app's own storage (`Android/data/dev.abhiman.watcher/files/Watcher`), no folder picker. A foreground service (`DownloadService`, type `dataSync`) keeps the app running in the background with a progress notification, holding a partial wake lock and a Wi-Fi lock while it runs. "Only on Wi-Fi" (on by default) holds the queue off Wi-Fi/Ethernet; connection changes come from a `ConnectivityManager` callback. No plugins were added for any of this. |
| Torrents | The Rust helper is cross-compiled per ABI and shipped as `jniLibs/<abi>/libwatcher_torrent.so`; `useLegacyPackaging` unpacks it into the app's native library folder, and `torrents.dart` loads it into the app as a library (it ends itself after 10 idle minutes and is started again when needed). On Android the helper fetches `.torrent` files itself, checked against Android's on-disk CA store, because librqbit's HTTPS client needs a Java runtime to check certificates. |
| Links | Open through an `ACTION_VIEW` intent. |
| Back | Closes an open menu, sheet or dialog first, then goes back in the app's own history; only Home leaves the app. |
| Safe areas | Every screen, including the player and the filter sheet, keeps clear of the status bar, notches and the gesture bar. |

## Touch

One switch, `touchDevice` in `lib/design/tap.dart`: on for Android and iOS, and on a desktop
while its touch screen is in use (the mouse turns it off again).

- No hover styling under touch (underlines, lifts, brighter borders), and nothing waits for a
  pointer to rest (a shelf doesn't pause).
- Phones get 48-point targets (`MinTarget`): small buttons, nav links, menu rows and dropdown
  rows grow their pressable area without moving what's drawn.
- Player: a tap shows or hides the controls; double tap the left or right third to skip by the
  "Skip by" setting (the middle plays or pauses); swipe across to seek (the whole width is 90
  seconds); swipe up or down on the right for volume and on the left for screen brightness
  (restored when the player closes). The volume slider opens with a tap on the speaker, and
  holding the speaker mutes. The seek bar shows the time while dragged. Keyboard-shortcut entries
  are hidden.
- When the system asks for less motion (Remove animations), shelves stop sliding by themselves but
  can still be swiped.

## The engine

Android plays through Watcher's own libmpv (mpv 0.42, FFmpeg release/9.0, OpenSSL 3.5), built
in Docker before the app: `docker build -f engine/android.Dockerfile --output engine/out/android
engine` (about 15 minutes). Gradle copies its jars over media_kit's and stops with that command
if they're missing. `-P watcherEngine=media_kit` builds with media_kit's 2023 engine instead
(FFmpeg 6.0; no ebur128, so no subtitle syncing by ear). HTTPS certificates are checked against
Android's own store (engine/android/ffmpeg-android-cacerts.patch).

FFmpeg keeps only what films need (the lists are in engine/android/build.sh, and the build stops
if one is missing): every video, sound and subtitle codec and container a film or episode comes
in, http/https/tls and the local protocols, and the filters mpv and the app use. Everything is
linked with ThinLTO, unused code dropped and identical code folded, relocations packed, and the
libraries whose work isn't per frame built for size (dav1d, libass and FFmpeg's decoders keep
their speed settings). OpenSSL stays (cut to a TLS 1.2/1.3 client): mbedTLS would be about a
megabyte smaller, but FFmpeg takes it only with --enable-version3, making the engine LGPL v3.
The build before the cut is kept in engine/out/android-prev.

The smoke test: `flutter test integration_test/engine_test.dart -d <device>`. With
`--dart-define=samples=http://10.0.2.2:8765` and `python engine/android/serve-samples.py`
running, it also plays one small film of each format kept (made by engine/android/samples.sh in
the engine build, into engine/out/android/samples; FFmpeg's own decoders, over http with byte
ranges). Not covered there, as nothing can write them: VC-1/WMV3 and picture subtitles (PGS,
DVB, VobSub), whose decoders the build checks are in.

## Things found while testing

- **Device ID differs per signing key.** Since Android 8, `ANDROID_ID` is scoped to the app's
  signing key, so a debug build and the release build on the same phone report different IDs, and
  the account would see two phones. Use only release builds on a real account's phone.
- **No picture on the emulator.** media_kit forces software rendering on emulators and mpv's GL
  context then fails (`eglCreateContext: EGL_BAD_ATTRIBUTE`), so the emulator plays sound and time
  but shows black. Real phones use the GPU path. Untested on a real phone.
- **Android's libmpv** reads `audio-files=""` as one file named "", so `Engine.open` clears the
  list with `change-list audio-files clr` on Android instead (desktop is unchanged).
- **The torrent helper needs `HOME`.** librqbit keeps its DHT state under the home folder, and an
  Android app has none, so `torrents.dart` passes the app's support folder as `HOME`.
- **Shelves froze on Android.** A shelf's first tick could come before the page transition above
  it was laid out; reading its position then threw inside the ticker, which never ticks again.
  `Conveyor.onScreen` now waits until everything above it has a size.
- HTTPS trackers can't be used by the helper on Android (librqbit's client needs the Java
  runtime for certificates); HTTP and UDP trackers and DHT work.
- The Android 17 preview emulator image (`android-37.2 ps16k`) restarts its system server
  (surfaceflinger aborts on `hasReadColorBufferDma`) under every GPU mode; testing used Android 15
  (`system-images;android-35;google_apis;x86_64`, AVD `Watcher_Test35`).
- No Watcher app icon exists yet on any platform (all use Flutter's default); the launch screen is
  plain black so the default icon isn't shown there.

## Self-test on the emulator

A self-test build reads the desktop's `WATCHER_*` environment settings from the launch intent
instead, for example:

```sh
adb shell am start -n dev.abhiman.watcher/.MainActivity --es WATCHER_TOUR "home=/;title=/title/<slug>"
adb shell am start -n dev.abhiman.watcher/.MainActivity --es WATCHER_ACCESS 1   # the sign-in screen
```

Release builds ignore these. Pictures are saved in the `WATCHER_SHOTS` folder at the phone's own
screen size unless `WATCHER_WIDTH`/`WATCHER_HEIGHT` are given (read them with
`adb exec-out run-as dev.abhiman.watcher cat files/shots/<name>.png`); `adb exec-out screencap -p`
works too. The build also logs `watcher-device`, `watcher-torrent` and `watcher-player` lines to
logcat. A tour exits the app when it ends, and it must stay in the foreground: saving a picture
while the app is in the background crashes Flutter's raster thread, so test background behaviour
with a `WATCHER_PREVIEW`-only build.
