# Device audit, 18 December 2026: PC, phone and TV

Why: Home's shelves skip on the owner's phone but are smooth on the PC. Five read-only audits
(phone shelves, layout and input, the player, lifecycle and system features, speed and memory)
looked for bugs that show on one kind of device and not another. Main findings were checked
against the code; nothing here has been measured on a phone yet.

Already fixed (uncommitted): holding for 2x no longer marks a phone as too weak for a quality,
and Clearer voices no longer builds a wrong mix for 7.1(wide) sound.

## Phase 1: the phone's shelves (first; about 2 days)

The PC hides these because a desktop GPU at 165 Hz has room to spare. Impeller keeps no raster
cache, so everything on screen is redrawn every frame while the shelves move.

1. **A finger on a shelf freezes it.** Any touch, even scrolling the page, stops the shelf; it
   waits 2 s after the finger lifts, then jumps back to full speed (conveyor.dart touched,
   _handRest). Fix: a vertical page scroll doesn't hold it; the 2 s rest only after a sideways
   drag or a tap; speed eases back in over about 0.4 s.
2. **The top bar's blur runs every frame once scrolled** (header.dart Frosted, BackdropFilter
   sigma 12). Fix: a solid bar on Android phones and TVs.
3. **Too many full-screen layers at 90–120 Hz**: the shelves' trails overlap 2–3 deep, the
   phone-only glow, the hero, edge fades. Fixes: ask Android for 60 Hz while Home's shelves move
   (MainActivity already sets display modes for TV); shorter trail bands on phones; the glow
   decoded small.
4. **A hitch every few seconds** as a card comes in: the trail is redrawn with two offscreen
   passes, often twice (card, then its poster). Fix: one pass, at most every 300 ms, posters
   fetched a card ahead, no fade on shelf cards.
5. **Disk writes on the drawing thread**: the source checks file is saved (encode plus fsync)
   every 5 s while shelves bring in titles (source_checks.dart, safe_write.dart); the same in
   hidden, ui_memory (twice per page change), recent searches, new episodes. Fix: encode and
   write off the drawing thread, saved less often and on hide. Helps every device.
6. **Shelf motion rebuilds accessibility data every frame** when any accessibility service is on
   (password managers count). Fix: move the shelf with a small render object that only repaints.
7. Smaller: rounded clip and fade layer on every poster; mini player and stars drawing under
   the shelves.

Verify on the phone with a profile build (flutter run --profile, DevTools frame chart): raster
time per frame under budget, no periodic spikes, and the touch freeze gone.

## Phase 2: things that break (about 3 days)

- **New-episode alerts never come once Watcher is closed** (EpisodeJob.kt returns when the app
  isn't running). Fix: the daily job starts a background Dart entry point of its own.
- **PC downloads give up when the laptop sleeps or Wi-Fi drops**: retries are used up offline.
  Fix: follow the connection on desktop too.
- **Settings choice lists cut off** on phones with large text and short laptop windows (no
  scrolling, sheet capped). Fix: scrollable, taller sheet.
- **Picture subtitles (Blu-ray, DVD) show nothing** on phones drawing straight to the screen.
  Fix: offer a text subtitle instead, or open in the normal mode.
- **Copy switch stalls on TVs and 1 GB boxes**: the still held over the switch is a 4K JPEG
  encoded in Dart. Fix: raw frame at screen size, never waited on.
- **Phone in picture-in-picture keeps playing behind the lock screen.** Fix: pause on lock
  unless Keep playing sound is on.
- **Back on the start or sign-in screen closes the app** (and stops downloads). Fix: back to
  the background instead.
- **Closing a player while a copy opens can throw.** Fix: check before opening, catch all.

## Phase 3: things that degrade (about 4 days)

Player: the loudness meter polled 10x a second for every film (only when a subtitle can be
synced); timers and automatic copy switches running while hidden; Wi-Fi to mobile data stalls
up to 20 s (close old connections on a network change); the fast lane's memory not cut on TV and
low-memory boxes; player store sized by bitrate; volume boost rebuilding the sound chain per
step; two engines at once on phones that can't decode two 4K streams.

Layout and input: TV shelves sized to the full screen inside the overscan margin (the right card
cut off); touchscreen laptops keep mouse-sized targets; Android tablets with a mouse never get
hover; rotating a tablet loses the scroll place; player overlays at fixed offsets overlap the
title in phone landscape.

Speed and memory: search scans the catalogue on the drawing thread; picture downloads for cards
already gone; image cache tiers and no response to low memory; full-hero blurs and ShaderMasks
on title, franchise, grid and filter pages; the downloads page rebuilt every second.

Sign-in: a failed secure-storage write after the token rotates logs the device out. Fix: a
short grace for the previous token on the server, a file fallback on Android.

## Phase 4: polish (as time allows)

Edge swipes near the system back gesture, frame step before the pause lands, brightness swipe
throttling, picture-in-picture on TVs, opening/credits fingerprinting on TVs, torrent swarms
checked at once on phones, zoom cropping mpv-drawn subtitles, Windows data in roaming AppData,
updater quoting for user names with curly quotes, long install paths, Android picture cache size,
"Not now" for notifications remembered forever, Windows end-of-session save.

## A standing rule

Every change is checked for phones and TVs as well as the PC: per-frame GPU cost (blur,
ShaderMask, saveLayer, overdraw), disk and JSON work off the drawing thread, touch and remote
paths as well as the mouse. A low-power device tier (Android phone, TV, 2 GB RAM or less) gates
the heavy effects.
