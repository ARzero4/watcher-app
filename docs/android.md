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

# A self-test build: skips sign-in and saves pictures of itself (in Git Bash, prefix
# MSYS_NO_PATHCONV=1 or the path is rewritten into a Windows one)
flutter build apk --debug --target-platform android-x64 --dart-define=WATCHER_PREVIEW=true \
  --dart-define=WATCHER_SHOTS=/data/user/0/dev.abhiman.watcher/files/shots
```

APKs land in `build/app/outputs/flutter-apk/`.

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
| Torrents | The Rust helper is cross-compiled per ABI and shipped as `jniLibs/<abi>/libwatcher_torrent.so`; `useLegacyPackaging` unpacks it into the app's native library folder, where `torrents.dart` starts it. On Android the helper fetches `.torrent` files itself, checked against Android's on-disk CA store, because librqbit's HTTPS client needs a Java runtime to check certificates. |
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
