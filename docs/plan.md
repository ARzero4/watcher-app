# Watcher: improvement plan

Written 2 Nov 2026 from two read-only audits of the whole project.

**Round 1** looked at 14 areas: 340 agents, 164 distinct findings. Each was checked by two or three reviewers trying to prove it wrong: 135 confirmed, 41 split, 8 refuted.

**Round 2** came at the code from six other angles:
- user journeys
- async races and timing
- bad or hostile input
- security, attacker by attacker
- the new Android code and deploy scripts
- upgrades

It found 113 new items. Each of the most serious was confirmed against the code before going into this plan.

**IDs:**
- `F…` are round 1.
- Round 2: `J` journeys, `C` concurrency, `N` input and failures, `S` security, `A` Android and deploy, `U` upgrades.
- Both full reports are kept with the session notes. Each item here carries enough to act on.

Effort: **S** = under 2 hours, **M** = up to 2 days, **L** = more.

## Already done (2 Nov)

- **The logo:** the two eyes from the wordmark, now the icon on Windows, Linux, Mac and Android (F44).
- **The service runs the torrent-approval version.** The VPS folders are no longer writable by every account (3,982 files and folders fixed).
- **Deploys** now back up first and keep the previous image as `watcher-api:previous`.
- **nginx:** a deploy stops before touching nginx if its config already fails.
- **The token copy is gone:** the leftover `watcher-dashboard.env` is deleted, and deploys no longer write it.
- **`server/deploy/status.sh`** gives a read-only health report before and after a deploy.
- **The dashboard is safe from CVE-2025-55182:** Next 16.2.12 and React 19.2.4 are newer than the fixed releases.

## Done since (2 Nov, later)

An audit against the code found most of batch 1 and much of batch 7 already in. These were done after it:

- **Batch 1:**
  - J12, N22, J16: the catalogue download is shared by every caller; a locked file at the swap leaves the old copy; a full disk says so and deletes half-made files.
  - N23, J14, F10: settings, downloads and the window place are written beside the old copy and swapped in. Player settings save only what was chosen, so defaults can change later.
- **Batch 2:**
  - N9, N10: any failure in a stream check answers, and odd `fileIdx` or header values are ignored.
  - J4: the downloaded copy stays first. J15: "Downloaded" for a finished download.
  - C3, C5: the next episode keeps fullscreen, fullscreen toggles one at a time, and held keys don't repeat toggles.
  - C9: the engine ignores calls once closed. F56: typing in the menu isn't taken as shortcuts.
  - Phones open a film fullscreen and sideways, and each film starts on the best fit for the screen.
- **Batch 3:**
  - C2, C12: a stopped job opens nothing new, a resumed one waits for the old one to settle, and two taps add one download.
  - N16–N19, F68: the size probe no longer reads the whole film; a part must come back as the part asked for; an unknown total means one whole fetch; web pages and errors are refused.
  - N20, F69, F72: a finished film isn't failed by its pieces folder, and each download has its own pieces folder (removing one now deletes it).
- **Batch 4:**
  - A10: a helper that exits is forgotten, and its output is read to the end.
  - F7, F108: ranges are answered as asked, and a request the player drops stops waiting.
  - S13, S15: the token goes on the helper's input, and its folder is the app's own cache, kept to this account.
- **Batch 6, S14:** the Linux vault folder is closed to other users.
- **Batch 9:**
  - F140: one Watcher at a time on Windows.
  - F144: the window opens where it was left.
- **Batch 10:**
  - J7, C6: lists rank by the latest country.
  - C11: failed poster requests are read off, and posters are saved whole.
- **Player switching:** 8-second ordinary and 12-second standby/torrent deadlines now cover lane
  opening; standby timeouts restore the previous copy and invalidate stale opens.

**Still open, without a phone, VPS or decision:**
- J2: store the stream with progress.
- F20, F125, J13: a catalogue format number.
- N12–N14: playlist limits.
- F70, F77, F78: downloads.
- F3: close finished torrents. N21: torrent file names.
- F58, F59: subtitles. U2.1: Dolby Vision detection.
- F129: TLS checks. S1, app part.
- F121, F17, F133, and the batch 9 and 10 remainder.

## Bug audit (3 Nov)

A read-through of the whole codebase in four parts found 41 bugs. One more report was a false alarm: the new copy after a Windows update does wait for the old one, in `windows/runner/main.cpp`. They're fixed in this order, worst first; each batch ends with tests and a build.

**Batch A: streaming (`fast_lane.dart`, `watch_page.dart`, `net_speed.dart`, `torrents.dart`)**
1. Parts fetched ahead for an Auto switch stay pinned forever when the switch doesn't happen, so memory grows over a film (out of memory on phones). Unpin and drop them on failure, and before each new try.
2. A reader still flushing when its source closes calls `read()` on the closed source and waits forever, holding 30–100 MB. `read()` refuses on a closed source.
3. `wrap()` closes every other source after its own await, so a slow, stale call can kill the stream now playing. Only the caller that wins (`run == loads`) closes the previous source.
4. `errorCheck` isn't tied to the load it was armed for, so an old error can skip a new, good copy. Tie it to `loads` and cancel it in `load()`.
5. A wait time left over from before a reconnect makes Auto step down for no reason. Reset `waitingSince` in `load()`.
6. The speed test reads up to 24–36 MB a run (about 1 GB an hour on mobile data with Auto). Stop at a total across connections.
7. mpv's `cache-speed` now measures the local proxy, which inflates the saved speed. Count only network bytes.
8. A torrent helper that fails to start leaves an endless spinner. Catch it and don't keep the failure.
9. The subtitle chosen on one copy is re-picked by track number on another, and can throw. Match by language and clear embedded picks on a switch.
10. `drops` never resets, so four separate drops in a long film skip a good copy. Reset it after a stretch of good playback.
11. C or V with no subtitles wipes the saved subtitle language. Do nothing when there are none.
12. `adapt()` can run after the page is gone and throw. Check `mounted` first.

**Batch B: sync, downloads, updates, catalogue**
1. Sync traffic: progress saved every 5 s pushes a GET and a PUT every 5 s while anything plays. Push progress at most once a minute, plus on pause, finish and leaving the player.
2. Torrent season packs: every episode shares one magnet, so "already in Downloads" skips episodes 2 to N. Key downloads by URL, `fileIdx` and episode.
3. HLS/DASH downloads change extension after the clash check, so two can write one file, or overwrite a kept file. Choose the extension when the download is added.
4. Remove deletes files before the stopped job closes them; on Windows they stay behind. Wait for the job to settle first.
5. An update whose `.part` is complete but wasn't renamed is stuck (416) until a newer version. Check it and rename or delete it.
6. Update and catalogue downloads have no read timeout, so a stalled phone connection hangs them until restart. Add an idle timeout.
7. Catalogue switch gaps: queries during the swap hit a closed database, the old file can be reopened mid-swap, and a stale load can overwrite new rows. Adopt before reopening, and drop stale loads.
8. A leftover catalogue `.part` from an older version can be resumed or used as the new one. Tie the part to its version.
9. The download sound language is read once, and a resumed HLS/DASH can mix two tracks. Save the chosen track with the download.
10. "Keep the files" on a show also keeps unfinished episodes' partial files. Delete those anyway.
11. DASH `r="-1"` drops segments, so saved films come out truncated. Work out the repeat count.

**Batch C: app and native**
1. Android back in the player goes to the previous page (Home, Downloads), not the film page; the on-screen arrow does go to the film page. Make them match.
2. Android self-update: the install status is lost if Watcher was closed, refusals never reach the app ("installing…" forever), and a failed copy leaks the session. Handle the status in `onCreate` as well, send failures to Dart, and abandon the session on errors.
3. Browse shelves stay on the old catalogue after Settings → Catalogue updates it. Clear their cache when the catalogue changes.
4. The shell never removes its catalogue listener or disposes its controllers. Add `dispose`.
5. Leaving the player while fullscreen is still opening leaves the window fullscreen and on top. Check the shared fullscreen state on close.
6. The Android download service can keep running, holding its locks, if downloads end while it's starting. Always stop it when inactive.
7. On a narrow Mac window the phone header sits under the window buttons. Pad it past them.
8. The catalogue's "Updated" message is lost because the page rebuilds. Keep it in app state.

**Batch D: server, torrent helper, scripts (then one deploy)**
1. A share link's download limit can be bypassed with a Range header. Resumes need a token given with a counted download, and nothing is served past the limit.
2. Parallel sign-ins can beat the wait between wrong passwords. Count the attempt before the password check.
3. A failed `docker compose up` stops the deploy without rolling back. Roll back on that failure too.
4. Share codes appear in the container's request log. Log `/v1/get/<code>` instead.
5. An empty file answers 500. Answer it properly, and send `Content-Range` with 416.
6. Malformed subtitle files answer 500 (and can throw in the app). Skip lines that don't parse.
7. The torrent helper's site check can be fooled with `?` or `#` in the URL. Parse the URL properly.
8. Torrents opened during a session are never stopped, so earlier films keep downloading and uploading. Stop the previous torrent on a new open.
9. The restore script's undo note forgets the `.db-wal` file. The server crashes on an aborted upload or an odd method from loopback. Name both files in the note, and catch both errors.

## 1.0.6: second audit, phone decoding, skip buttons (3 Nov)

A second read-through in four parts, merged with the phone playback work and two new buttons. Each part is fixed by one person at a time in its own files; the release is built once all are in.

**Phone decoding (done, needs a phone to confirm)**
- The phone tells Watcher which codecs, sizes and ten-bit colour its chip decodes (`decoders.dart`, `MainActivity.kt` `decoders`). Copies it can't decode drop down "Best for you" and Auto never moves to them.
- mpv on Android: the chip's decoder straight to the graphics (`hwdec=mediacodec,mediacodec-copy`), mpv's `fast` profile, and frames dropped to keep the picture with the sound.
- Frames dropping for 10 s: what the player was decoding is noted as too heavy for 3 days, and Auto moves to a plainly lighter copy.
- More connections on a phone (10 at once, test with 6).
- Also done: "Forget copies that stuttered" and "Direct to screen (weak phones)" in the player's More menu (the second is off by default, starts from the next film, and leaves out brightness and contrast); "May stutter on this phone" in the Quality list; Auto stays at or below the screen's height on a phone.

**Skip intro and Next episode buttons (new)**
- Where the times come from, first found wins:
  1. The film file's own chapters (mpv `chapter-list`): titles like Intro, Opening, OP, Recap, Credits, Ending, ED, Outro.
  2. The catalogue's own `segments` table, so nothing is looked up while a film plays. `tool/build-segments.mjs` fills a cache (`tool/cache/segments.json`) from IntroDB (free to read, no key, by each show's IMDb id): each show is asked about once, by its first episode, and only shows IntroDB knows get every episode asked for. One request at a time with a pause; it carries on where it stopped. Shows it didn't know are asked again after a month, known ones every two weeks. `build-db.mjs` puts the cache in `watcher.db`, and new times make a new catalogue version, so devices take them in with a catalogue update.
- **Skip intro** (and Skip recap) shows from the segment's start, bottom right, above the controls. The button fills left to right in a lighter tone over 8 seconds, then goes; it stays while the controls are shown. A tap jumps to the segment's end. Can be turned off in the player's settings.
- **Next episode** shows when the credits start (or 30 s before the end when nothing is known), same button and fill, 10 seconds. A tap goes to the next episode; when the fill runs out it hides, and the existing up-next countdown still runs at the very end. Only when there is a next episode.
- Both answer the keyboard (S, N) and a TV remote's select when shown.

**Catalogue updates without duplicate data (new)**
- `tool/update-catalogue.ps1` builds and swaps in a new catalogue with no app update or deploy, and uploads nothing when nothing changed. Devices check at start, every 6 hours, on return and in Settings; a `format` number keeps older apps safe.
- Skip times: only new episodes are asked about; an episode with no times is asked again after a month, known times after six months, a show IntroDB doesn't know after two months. The catalogue version counts only the times, so a run that finds nothing new makes no new catalogue.
- Next: devices download only what changed. Today a new catalogue is about 55 MB whole. Build a patch from the previous version (for example zstd's `--patch-from`, or a table of changed rows), keep the last few versions on the service, and fall back to the whole file when a device is too far behind.
- New titles depend on MoviePedia's collection, which today runs only by hand and fetches every title each time. A prompt for the MoviePedia session asks it to check and make it collect only new and changed titles.

**Service and torrent helper**
1. Add-on fetches can be steered to private addresses by a name that resolves differently the second time (DNS rebinding). Connect through a lookup that checks every address.
2. One counted share download can be stretched into a day of full downloads (two range parsers, and any request in the first 60 s). One strict parser; one follow-on request per download.
3. nginx's error log can hold share codes and add-on addresses. Log only critical errors for this site.
4. Moving an add-on to a huge position freezes the service. Clamp it.
5. An error in the hourly tidy-up crashes the service. Catch and log it.
6. `share-link.ps1` puts the service token on curl's command line. Pass it on stdin.
7. Torrent helper: the approved-site check is skipped by redirects. Check every hop and refuse plain http.
8. Torrent helper on Android: a .torrent with no length is read whole before the 16 MB check. Stop at 16 MB.
9. Torrent helper: no limit on a request line, no read timeout, token compared in variable time. Limit, time out, compare in constant time.
10. Signing out and resetting a password leave session tokens working for up to 10 minutes. End them at once.
11. Torrent downloads and torrent playback delete each other, and episodes from one season pack save each other's file. The helper keys films by torrent and file (`/film/{id}/{file}`); `open(..., keep: true)` for downloads isn't deleted by playback; `close()` when a download ends.
- Also: HEAD and If-Range on share downloads; 502 for add-on subtitle failures; refuse publishing a version that isn't higher; restore.sh integrity check.

**Data, downloads and updates**
1. A ranged download that ends short is marked done with zeros inside. Carry on from where it stopped; check every part before finishing.
2. The Windows update check accepts a tampered setup (thumbprint only). Require a valid signature too.
3. The portable update checks only `watcher.exe`. Check every exe and dll in it.
4. An update name from the service can reach outside the updates folder and delete settings. Accept only a plain file name.
5. Linux: an old sign-in token can be read from the keyring after a newer one went to the file. Read the file first.
6. A full disk or a missing download folder is shown as "The host stopped answering" after a minute of retries. Say what happened, don't retry.
7. A single-file DASH track is held in memory whole (GBs). Save it to a file in ranges.
8. HLS and DASH pieces from a different plan are joined on resume. Note the plan; start over if it changed.
9. HLS pieces resolve against the address before a redirect. Use the final one.
10. A web page in place of an HLS or DASH piece is saved as video. Refuse it.
11. Android: queued downloads start on mobile data at launch, before Wi-Fi is known. Wait for the first answer.
12. The Download button spins forever when adding fails. Reset it and say why.
13. Sign-in hangs with a dead button if saving the token fails. Say why.
14. A region changed on one device can be undone by the other. Date it like the list.
15. The updater can start a new download over an install already tapped. Read the state again after the check.
16. A damaged downloads.json or watcher.json stops the app opening. Skip the bad item.
17. One old file that can't be deleted blocks updates. Skip it.
18. Folder names like `..`, `CON` or ending in a dot on Windows. Clean them.
19. Searching "null" matches every title with no year.
- Also: clear old update files; hash on a background isolate; renew the session for file fetches; unique download ids; replace a failed copy when re-added; faster "started" lookups; keep the catalogue part when unpacking fails; retry a failed library load.

**Player**
1. The speed test every 3 minutes while a film plays shares the line with the film and lowers the saved speed, so Auto stays low (and costs about 240 MB an hour on mobile data). While the fast lane is bringing a film in, use what it brings; keep the higher reading; a failed test waits like a good one.
2. An error from the old copy during a switch can mark the new copy broken. Arm the check only once the new copy is opened.
3. A host dropped once (Wi-Fi to mobile) is never tried again for that film. Try again after a while.
4. Mirrors are looked for again on every reconnect, and the same mirror can be added twice. Once per film, no repeats.
5. Fast lane parts are allocated when queued (up to about 120 MB on a phone). Allocate when fetched.
6. A switch fetches only the last 4 MB ahead; a bigger MP4 index still makes it wait. Fetch the index's real size.
7. `hwdec` on Android emulators: keep software decoding there.

**Shell, screens and native**
1. Android Back on Home closes the app's engine and kills running downloads; the notification freezes and locks stay held. Send the app to the back instead; stop the service when the task is removed.
2. Downloads waiting for Wi-Fi never resume in the background (the service stops when nothing is active). Keep it while anything is queued, with "Waiting for Wi-Fi".
3. Linux allows two copies at once, which corrupts lists and downloads. One copy, like Windows.
4. Linux fullscreen doesn't work on Wayland. Use real fullscreen there.
5. Back and forward keys stop working after using a text box. Listen for them app-wide.
6. Moving shelves leave an empty band when the window grows. Add cards to fill the width.
7. The saved window place is wrong across monitors with different scaling. Save physical pixels and the monitor.
8. "Try again" on Browse never retries (the failed load is kept).
9. Pictures can hang forever, and two first loads of one picture at different sizes break each other. Time out, share one download, unique part files.
10. Uninstalling while Watcher is open leaves files behind. The installer waits for Watcher to close.
11. Any Android app can send Watcher a fake install status. Check a per-session token.
12. On a cold start, an install failure message is lost before the app is ready. Keep it until asked.
13. Screen readers hear labels twice.
14. The fullscreen player sits inside the phone's safe area, off-centre past the camera cutout.
15. The phone filter sheet and the country sheet are covered by the keyboard.
16. Android Back with phone search open leaves the page instead of closing search.
17. Holding Alt+Left skips several pages.
18. Tablets can get stuck in portrait at startup. Decide after the first frame.
19. Error messages are cut off in Settings. Allow a few lines.
20. On Linux (X11, outside GNOME) the window can't be resized by its edges. Add edge handles.
- Also: moving shelves stop drawing when off-screen or with reduced motion; a size cap on the picture cache; no Android backup of the sign-in token; pause a shelf while a card in it has focus; series show "Resume"; save before the desktop window closes; hide the phone bar above the keyboard; the header rebuilds only when the download count changes; 48 px tap targets on phone chips.

## Sign in and join, redesigned (4 Nov, built in 1.0.10)

**Status: built, all tests pass (app 186, service 82); pictured at phone and computer size with the real fonts (`test/access_pictures_test.dart`, run with ACCESS_PICTURES set). Needs a deploy before 1.0.10 is published, for the code check; an app on an older service lets the code through to be checked at sign-up, as before.**

**Today:** one form for three jobs. Sign in, Join and Reset differ only by a heading and an extra box; the invite code is a plain text box with no shape, checked only when the whole form is sent; "I have an invite code" is a small underlined link under the button; every error is one line above the button, whichever field it's about.

**Sign in is the main screen:** it's what Watcher opens on whenever no one is signed in, and Join and Reset are reached from it (and lead back to it), never the other way round.

**What each screen is for:**
- **Sign in** is for a friend coming back: two boxes and a button, nothing to read.
- **Join** is for someone holding an invite, once: it should feel like being let in. The code first, checked straight away, then the account.
- **Reset** is a code from the person who invited you, then a new password: the same two steps as Join.

**Look:** Watcher's own: black, the warm white (Print), Big Shoulders for the one big line, Libre Franklin for the rest. No posters (they need a sign-in to fetch), no gradients, no cards. The one bold thing is the invite code.

**Sign in (phone, and the same column on a computer):**
```
 watcher

 Welcome back.                    <- Big Shoulders, 56 px

 Username
 [                              ]
 Password                      (eye)
 [                              ]
 Forgot your password?

 [            Sign in           ]
 ────────────────────────────────
 New here?  [ I have an invite  ]  <- an outlined button, not a link
```

**Join, step 1 of 2: the invite:**
```
 watcher

 You're invited.                  <- Big Shoulders, 56 px
 Enter the code from the person who invited you.

 [ K7QM ]-[ 2HXP ]-[ 9RTA ]-[ W4NC ]  <- four boxes, four characters each,
                                        in Big Shoulders at 32 px
 Checking…  /  ✓ Valid for 12 more days  /  That code has been used.

 [           Continue           ]
 Back to sign in
```
- Typing moves box to box by itself, and Backspace moves back; pasting the whole code into any box fills all four, with or without dashes or spaces, in any case.
- Only the code's own letters are taken (no I, L, O, 0 or 1, which the codes never use), so a misread character can't be typed.
- The code is checked with the service as soon as the 16th character is in (a new `POST /v1/invites/check`: says valid and for how long, or why not, and uses nothing up). Continue opens once it's valid.
- On a phone, the keyboard is the plain letters-and-numbers one, capitals, no suggestions.

**Join, step 2 of 2: the account:**
```
 ← The invite: K7QM-…-W4NC  ✓

 Choose your account.             <- Big Shoulders
 Username
 [ ravi                         ]
 3 to 24: small letters, numbers, - and _      <- checked as you type
 Password                      (eye)
 [                              ]
 ━━━━━━━━━━──────  7 of at least 10           <- a line that fills, then ✓
 Your account works on one PC and one phone.

 [        Create account        ]
```
- Each rule is shown where it applies and turns to a tick when met; Create account opens when all are met.
- A taken username, or a code used meanwhile, is said under its own box, not above the button.

**Reset:** step 1 is the same four boxes for the reset code ("Enter the reset code from the person who invited you", checked with the same endpoint), then step 2 is the username and the new password with its line.

**Steps:** a thin line at the top with two marks (Invite, Account), the current one filled, like the changelog's timeline. Back goes to the step before, not out of Join.

**On a computer:** the same column, centred, a little wider (480 px), with the big line larger (72 px). Enter moves on at each step.

**Also:**
- The screen after signing in (getting the catalogue) takes the same big line and the progress line.
- Errors from the service keep their exact words; only where they show changes.
- Screen readers: each code box is "Invite code, part 1 of 4"; the checks are read out as they change.

**Work:**
- App (about 1 day): `lib/access/access_screen.dart` split into the sign-in view, the two-step flow (shared by Join and Reset), a code field (`code_field.dart`), and `Api.checkCode`. Widget tests for the code field (typing, moving on, Backspace, pasting with and without dashes, refusing other letters) and the steps.
- Service (about 1 hour, goes out with a normal deploy, no change to the VPS itself): `POST /v1/codes/check` (built under this name, for invite and reset codes) and the same for reset codes; public, limited per address like sign-up (10 an hour), answers only valid, expired, used or unknown, and how many days are left. Tests.
- Pictures of every step at 360, 412 (with large text) and 1280 wide. Watcher must be closed on this PC for the test build to run, as only one Watcher opens at a time.

## Audio and subtitle changes keep the film loaded (4 Nov, done)

**Why it happened:** giving the player another track from the film's own file (an audio track, or a subtitle track in the file) makes mpv do a "refresh seek": it clears the film it has queued ahead and reads the file again from about a second before where it is, so the new track's data is there. Over a network that fetched everything again from the host (up to 512 MB on a phone, 1 GB on a computer); the film could pause to load, and Auto saw a slower connection. mpv can't avoid it, as it only reads the tracks chosen. Subtitles from the add-ons are files of their own and never caused it.

**What's done:**
1. **Read again from this device:** the fast lane keeps every whole part it fetches in a file on the device (4 MB slots, up to 512 MB on a phone, 1 GB on a computer, the least recently used slot reused), and any part it has there comes from the file, not the host. A re-read after a track change takes a moment and no data. The file goes when the film closes; files left by a crash go at the next start. (`_DiskParts` in `fast_lane.dart`; a test proves a film read again doesn't ask the host.)
2. **Subtitles off and on without touching the player:** off only stops drawing them, and turning the same subtitles back on gives the player nothing new; choosing the track the player already has changes nothing.
3. **Subtitle language chosen as the file opens:** the player is told the subtitle language (`slang`) as it is the sound language, so a track in the file in it is taken as the file opens, not switched to after.
4. **Add-on subtitles before the film's own** in the language list (your own files first, the film's file last).
- Still a re-read: choosing another audio track, or another subtitle track in the file, mid-film. With 1, it now comes from the device.

## Quality starts on Auto (4 Nov, done)

- **Auto every film:** each film starts with Auto chosen. A copy picked by hand is for that film only; before, it turned Auto off and saved that, so every later film started without Auto.
- **Quiet:** nothing about quality ever pops up over the film. Auto moves without a message (it said "Auto: 720p, as…" each time), and with a copy chosen by hand nothing is said either (it used to say when that copy stopped loading or the phone couldn't keep up). The Quality list shows what's playing, and marks copies that may stutter or pause to load.
- **One rule:** the copy a film starts on is the one Auto would choose (`autoStart` in `watch_page.dart`, using Auto's `bestFor`): the sharpest the connection's speed carries, in the sound language wanted, from the same release as the episode before when there is one, that the device decodes. The old ranking (`bestScore`) now only orders the copies to fall back on, and decides alone when the speed or sizes aren't known yet (the first film on a new device).

## 1.0.10 (4 Nov): Play starts sooner

**Status: items 1 and 2 built, all tests pass; item 3 happens at the next catalogue update.**

After 1.0.9 is out. The longest wait after pressing Play is usually the stream list: the VPS asks every add-on, and some search for up to 10 seconds. That can happen before Play is pressed, from the VPS only, with no film data fetched early.

1. **Streams asked for ahead (app, about half a day).**
   - A title page open for 2 seconds asks the VPS for its streams in the background (a film; for a series, the episode Resume or Play would start), and keeps the answer for 10 minutes. Play uses it at once instead of asking again.
   - In the last 3 minutes of an episode, the next episode's streams are asked for the same way, so Next episode starts as quickly.
   - Only the stream list, from the VPS. No film data, no host checks, nothing from add-on hosts until Play is pressed. A title page left open longer than 10 minutes asks again when Play is pressed.
   - The VPS already keeps add-on answers for a while, so a list asked for ahead and then played costs the add-ons nothing extra.
2. **Picture timings (app, about an hour):** in a dev build, each poster's time waiting, on the wire and decoding, counted and shown in Settings' About when held down, to choose phases 2–4 of "Poster speed" from numbers from a real phone.
3. **Skip times already found reach every device (no code):** the 15,864 episodes' times fetched before (in `tool/cache/segments.json`) go into the catalogue at the next `tool\update-catalogue.ps1`; devices on the last catalogue get them in a patch. With 1.0.9's per-series asking, the rest fill in as shows are played.

**Waiting on you:** whether the "only the VPS" rule covers films too (today streams come from add-on hosts and torrent peers, trailers from YouTube); a yes or no to posters just ahead of the scroll; the VPS check for "Poster speed" phases 2–3.

## 1.0.9 (4 Nov): the release plan

**Why a new version.** 1.0.8 is already published, but it was packaged three times today and the one sent out may be an early build: the 17:05 one saved 3,000 posters ahead, kept pictures with no limit and had no per-series skip times. A version only reaches devices when it's higher than the one they have, so the final code goes out as 1.0.9, which every device takes whichever 1.0.8 it got.

**What's in it:**
1. Everything in the final 1.0.8: pictures only from Watcher's VPS; one poster size for cards and lists (the VPS's pack); only posters shown are saved, up to 300 MB, oldest out first; skip times per series, asked of the VPS when an episode plays.
2. Poster speed, phase 1 (app only, no VPS change):
   - **On screen first:** pictures wait in one queue, newest asked first; one whose card has left the screen before its turn goes to the back (it still loads when the card comes back). 8 at once.
   - **Connections ready:** at start, 4 light requests to the VPS open 4 connections with their TLS done, so the first screen's posters don't each pay for it.
   - **Decoded posters kept in memory:** up to 2,000 pictures rather than 1,000 (same 100 MB), so scrolling back doesn't re-read and re-decode them.
3. Wording: the VPS's poster job said "The add-on answered 502" for TMDB's errors; it says TMDB.
4. **Skip intro on the first episode played:** the app sends the episode playing with its ask, and the VPS fetches that one from IntroDB at once (6 s at most) before the rest of the series in the background, so the first episode gets its buttons too. While the series is still being found, the app asks again after 20 s (it was 90 s, and 2 minutes for the next episode). Seen on a phone: shows had only Next episode at the end, which is offered 30 s before the end when nothing is known; the catalogue on devices has times for only about 1,000 episodes, and 1.0.8 as published may not have had the per-series asking at all.

**Not in it (need a yes, or the VPS check first):** fetching the next few cards ahead of the scroll (phase 1, item 4); nginx sending poster files, TLS resumption, WebP, fewer requests (phases 2–4); see "Poster speed" and `docs/vps-check-poster-speed.md`.

**Steps:**
1. Build and test: analyze, the app's tests, the service's tests.
2. Package 1.0.9: Android, Windows (signed), Linux. Docker Desktop must be running for Linux.
3. Wait for the poster job to finish (`toolill-pictures.ps1 -Status` says done), as a deploy restarts the service and stops it.
4. Deploy (`server\deploy\deploy.ps1`): only the wording change; the site's posters and the catalogue are unchanged, so it sends well under 1 MB.
5. Run `toolill-pictures.ps1` once more: it fetches only those that failed (17 so far).
6. Publish 1.0.9 (`tool\publish-update.ps1 -Notes …`). Devices update by themselves.
7. Check on a phone: Home and a Movies page show posters at once; a series episode shows Skip intro where IntroDB knows it (the first play of a series may take a minute, the next episode has it).

**If something's wrong after publishing:** the VPS keeps the files of the version before; a 1.0.10 with a fix is the way forward, as devices never go back a version. The service rolls back by itself if a deploy fails its health check.

## Poster speed (4 Nov plan, not built)

Rule: devices fetch everything from Watcher's VPS and nowhere else (no TMDB, no CDN, no third party). Measured from this PC: about 55 ms there and back to the VPS, about 0.19 s for a request on a new connection (TLS included), about 0.06 s on one already open. A poster the server holds is about 30 KB. Most of the slowness seen so far is posters the server doesn't hold yet (307 of 65,292) and 1.0.7 asking for a size the pack won't have; phase 0 removes that. The rest is how many requests, in what order, and how big.

**Phase 0, no code (now):** run `toolill-pictures.ps1` until done, then publish 1.0.8 (cards ask for the pack's size).

**Phase 1, app (about 1 day):**
1. **What's on screen first.** Pictures wait in one queue, newest first, so the row you're looking at loads before the ones you scrolled past; one that's left the screen before its turn is dropped from the queue (it still loads if it comes back). Today every request goes out in the order asked, so a fast scroll queues a backlog ahead of what's visible.
2. **Connections ready before they're needed:** one light request to the service at start opens the connection and its TLS, so the first screen's posters don't each pay for that; 8 connections rather than 6.
3. **Posters stay decoded in memory:** Flutter keeps 100 MB / 1,000 decoded pictures by default; scrolling back re-reads and re-decodes from disk. 2,000 pictures within the same memory, as cards are small.
4. **Just ahead of the scroll** (needs your yes, as it fetches before showing): the next 6 cards of the shelf being scrolled, so they're there when they arrive. Not thousands ahead.
5. **Measure on a phone:** in the dev build, each picture's time waiting, on the wire and decoding, so the next step is chosen from numbers.

**Phase 2, VPS (about half a day; check `docs/vps-check-poster-speed.md` first):**
1. **nginx sends the posters, not Node.** The service still checks the sign-in, then hands the file to nginx (`X-Accel-Redirect` to an internal location on `/opt/watcher/data/posters`), which sends it with the kernel's `sendfile`. Less work per poster, and Node is free for everything else.
2. **TLS sessions resumed:** `ssl_session_cache shared:WatcherTLS:10m; ssl_session_timeout 1d;` so a phone reconnecting skips most of the handshake.
3. **`open_file_cache`** for the poster folder, so nginx doesn't look up the same files again and again.

**Phase 3, smaller files (about 1 day, VPS too):** the pack stored as WebP rather than JPEG, about 40% smaller at the same look (roughly 18 KB rather than 30 KB a poster), converted once as each is fetched. Needs an image library in the container (sharp) or `cwebp` on the VPS. The apps already decode WebP. 2.5 GB becomes about 1.5 GB.

**Phase 4, fewer requests (pick one, about 1–2 days):**
- **A) Many posters in one request:** `/v1/pictures?w=342&names=a,b,c…` (up to 24), answered as one stream, saved one by one on the device. One round trip for a screenful instead of a dozen. Works with the app's current HTTP client.
- **B) HTTP/2 on Android (Cronet, bundled in the app):** every picture on one connection, many at once, which nginx already speaks. Adds about 8 MB to the APK; desktop stays on HTTP/1.1.
- A is smaller and covers every platform; B helps every request, not just posters.

**Order:** 0 → 1 (1–3, 5) → 2 → measure → 3 → 4. Each phase ends with timings from a real phone, before and after.

## 1.0.8 (4 Nov): every poster on Watcher's server

1.0.7 sent every poster request to the service, which fetched each from TMDB on first ask. Only the site's 3,960 anime posters were ever ours; the other 65,292 titles had a TMDB name and no copy anywhere, so posters went blank. Now:
- **The pack:** `toolill-pictures.ps1` has the service fetch every title's poster once, at 342 px, into its own store (`server/src/fill-pictures.js`, a few at a time, skipping those it has, stopping if TMDB doesn't answer the server). `-Status` shows how far it got. About 2.5 GB. Run it again after new titles arrive: it fetches only what's missing.
- **Serving:** a poster asked for at 342 px or smaller comes from the pack; larger ones (the big poster on Home and title pages, backdrops, stills) are fetched once on demand and kept. Nothing on the service is ever pruned.
- **On devices:** every card and list asks for the 342 px poster, so one saved copy serves them all. Only posters shown are saved, nothing ahead; they're kept up to 300 MB, the oldest saved deleted first (checked at each start and after every 200 new ones). On Android they moved out of the cache folder Android can empty.
- **Deploys:** the site's posters are compared by every file's name and size on the PC and the VPS, so they're sent only when they changed, and replaced whole when they are.

- **Skip times per series, only when played:** no more fetching in bulk (`update-catalogue.ps1` no longer runs `build-segments.mjs`; times fetched before stay in the catalogue). When an episode plays, the app looks in the catalogue, then its own kept times (`skips.json`), then asks the service (`POST /v1/segments` with the series' IMDb id and its episodes). The service answers from what it keeps; the first ask for a series has it fetch every episode of that series from IntroDB, one request at a time with a pause, in the background (`server/src/segments.js`), and keep them for everyone. A series it knows is looked at again after two weeks for new episodes, one IntroDB doesn't know after a month. The app keeps the series' answer, asks once more 90 s later while the service is still finding them, and again after a week.

**Order:** deploy, then `toolill-pictures.ps1` (and `-Status` until it says done), then publish 1.0.8.

## 1.0.7 (4 Nov): own pictures, and phone fixes

**Pictures from Watcher only (done, needs a deploy and the new app).** Devices never contact TMDB. Every TMDB picture (posters, backdrops, episode stills, logos) comes from the service's `/v1/picture/w{size}/{name}`, which fetches it from TMDB the first time anyone asks, keeps it (up to 1.5 GB, oldest out first), and serves its own copy after that. Each device then keeps its own copy (up to 300 MB), named as before, so pictures already saved stay in use. TMDB is touched only by the service, once per new picture. Signed-in only; only TMDB's sizes and plain file names; nginx gives pictures their own limit (100 a second, bursts of 400) so a screen of posters isn't refused. A picture that doesn't arrive is asked for again three times (after 10, 20 and 30 s) instead of staying blank. Title data was already local.

**Reported on the phone (done):**
1. "Next episode" and "Skip intro": the label sat at the top of a fixed 44 px box. Centred, and the height follows the text.
2. The player's top and bottom shades stopped short of the screen edges in landscape (their safe area wrapped the shade, not the buttons), leaving a bright strip by the camera cutout. The shade reaches the edges; only the buttons keep clear.
3. Search with the Movies, Series or Anime chip said "69,362 movies." for every chip: it counted every title. It counts the chip's kind, and "N of M" with filters is out of that kind too.

**Found in a sweep of the phone screens (done):**
4. Shelf captions were cut in half with large text: shelf heights now grow with the text size.
5. The upright player cut off the film's length ("0:29 /"): on narrow screens the time sits above the seek bar.
6. With a chip on, the filtered line said "N of 69,362" and repeated the chip ("Movies, Horror."); it counts the chip's kind, doesn't repeat it, and says "5,669 anime. Newest first." rather than "5,669 of 5,669". "1,095 found." ends with a full stop; the empty search uses curly quotes.
7. Subtitles: on a short screen (a phone, or held sideways) the language list pushed Version, Timing and Style out of sight. There, Subtitles opens with a Language row that leads to its own page; the search box shows only with 6 or more languages; "No subtitles were found for this stream" when there are none; "No language matches that" only after typing.
8. Audio said "one sound track" for a stream with none: "This stream has no sound."
9. Up next: "1 seconds"; the episode title at 64 px wrapped to a lone "2" on a phone (now sized to the screen); its veil covered Back and the controls (now under them).
10. The add-on address box's hint sat at its top; the filter sheet's labels sat above their dropdowns. Both centred.
11. Settings: the "About Watcher" heading was indented 4 px more than the rest.
12. Episodes show how far each was watched, as Continue watching does.
13. Subtitles are English by default: an English track inside the file first (it's in sync), else the add-ons' English. A language chosen carries on as before, Old settings with no language read as English.
14. A switch beside the Subtitles heading turns subtitles off and on, keeping the language, so the language list has no Off. Choosing a language turns them on; turning them on brings back the last language, or the first one offered when it isn't there. The main menu's Subtitles row still says Off when they're off.

15. **The catalogue takes over without a restart**: once downloaded, at the next page opened or when Watcher goes to the background, never mid-page or while a film plays.
16. **Catalogue patches**: a device on the catalogue sent last downloads only what changed (12 MB rather than 55 in the first real test), applied to a copy in the background, all or nothing, and checked to name the new version; otherwise the whole file. `tool/build-patch.mjs`, run by `update-catalogue.ps1`; the deploy sends the patch too.
17. **Playback**: Wi-Fi out of power saving while a film plays (Android's low-latency lock); after a pause to load, 3 seconds come in before it goes on (fewer stop-starts); Stream details shows how fast the film is arriving, the fast lane's connections and how much is fetched ahead.

**Release order (1.0.7):**
1. `server\deploy\deploy.ps1`: the service's `/v1/picture` and nginx's own limit for pictures. It must go first: the new app asks the service for every TMDB picture, and an older service would show none. The deploy puts the old nginx site back if the new one fails its check.
2. `tool\publish-update.ps1 -Notes "…"`: the apps. Each command on its own, after the one before has finished.
3. `tool\update-catalogue.ps1` whenever there are new skip times or titles; no app update needed.

**Still open:**
- Checked only on a real phone: the time line above the seek bar in the upright player (the test pictures caught it with a menu open), the switch's tap size, and the landscape cutout.
- Direct to screen's real-phone check.
- From the streaming research, still to build: the fast lane off the screen's thread (about 2 days, needs a phone to prove), start before Play and the next episode ahead, torrent pieces by deadline, HTTP/3 on Android, Wi-Fi and mobile data together.
- The service's picture store: 1.5 GB, oldest out. Raise it if the VPS disk has room.


## Phone UI (3 Nov)

**Status: built (not packaged), all tests pass; needs a phone check.** Added on request: an adjustable Display size (Settings, Smaller / Recommended / Larger / Largest; recommended 85% for phones under 380 px wide, 90% for other phones, 100% elsewhere). Volume boost tops out at 200%, the player's existing limit, not 400%.

A review of every phone screen in three ways: pictures at 360×780, 412×915 and 412×915 with large text, a trace of every phone flow through the code, and two reports from use. Pictures are in the session scratchpad (`phone-shots`). Fixed in the order below; each batch ends with tests and fresh pictures at the three sizes.

### Batch P1: search and the chips (the two reported bugs and what they come from)

On a phone, search becomes a place of its own: `/all` is always the search page, and the chips are filters on it.
1. **Movies, Series and Anime chips open search with that filter on.** Movies → `/all?type=movie`, Series → `/all?type=series`, Anime → `/all?type=anime`, showing the same shelves the Movies page shows today, with the keyboard down. Typing adds `&q=`, filters add as now. On the search page the three chips sit under the box: tapping the lit one removes it, another swaps it (replacing, so history doesn't pile up). Back goes Home. Old `/movies?…` addresses on a phone go to the matching `/all?type=…` (Home's shelf headings use them). `BrowsePage` treats `/all` with one `type` as that kind (opening shelves, columns, programmes). (`header.dart` `_chips`, `browse_page.dart`, `filters.dart`)
2. **The Search tab is lit whenever search is open**, empty or not; Home is lit only on Home. Whether search is open comes from the address, not a private flag, so the bar and the tab can't disagree. (`header.dart:468`)
3. Closing search on `/all` goes back where it came from, not to an "All" page with no tab lit.
4. Coming back to results doesn't bring the keyboard up; only the Search tab with an empty box focuses it.
5. Filter button beside the search box, so search and filters combine; a clear (×) in the box; the keyboard's Search key closes the keyboard; scrolling results closes it too.
6. The Search tab always searches everything (keeping a chip if one is on), and comes back to the last search rather than an empty one.
7. New results and new filters start at the top, not at the old scroll position.
8. Results: titles that start with or equal the words come before cast-name matches and matches inside words ("Cloverfield" for "love"). (`filters.dart`)
9. Results show one small "519 found" line, not a "Results for …" heading under a box that already says it.

### Batch P2: space at the top and between things

The screen is small; nothing gets a row of its own unless it says something.
1. **Title pages:** the picture starts at the very top, under the status bar, with a see-through bar holding only a Back arrow in a small dark circle; the bar turns solid once the picture scrolls away. No wordmark, no 24 px grey band (the poster's glow showing through the page's top padding). Saves about 100 px. (`title_page.dart:157`, `header.dart:309-319`, `main.dart` safe area)
2. **Home:** the featured picture also starts at the top, with the wordmark and chips over a soft gradient; Play and My list right under the title; the overview cut to 2–3 lines with "More". Today Play is below the fold at 360 px and with large text.
3. **Other pages (My list, Downloads, Settings, Add-ons, search):** the page name sits in the bar ("Downloads"), the big heading goes, and tab pages have no Back arrow (Back already goes Home). Downloads' settings become an icon in that bar. Saves 80–100 px a page.
4. The wordmark only on Home.
5. Gaps on phone: 24–32 px between sections and shelves (now 64), 12 px under shelf headings (now 32), 12–16 px between a picture and its title (now 24), no 96 px padding above the tab bar, no empty list footer, no empty intro line in Settings (91 px of nothing).
6. The kind pages' big "Movies" heading under the lit Movies chip goes; the count and "Full list" become one small line.
7. The bars reach the screen edges: the tab bar's colour under the gesture bar (now a 48 px black strip), the top bar's under the status bar.
8. Narrow computer window: the window buttons sit at the end of the bar's own row, not on a staggered row above it with 152 px kept empty.

### Batch P3: where you land and what's lit

1. A title page lights the tab it was opened from (My list, Downloads, Search…); Settings' icon is filled on Add-ons too.
2. Tapping the lit tab scrolls to the top; on Search it focuses the box.
3. Back from the player returns to where Play was pressed (Downloads, Home's featured title), not to a title page never opened.
4. Back from a refined list (a genre shelf, Full list) returns to that list, not Home.
5. The season chosen stays after watching an episode (or opens on the season being watched).
6. The downloads notification opens Downloads.

### Batch P4: phone patterns instead of computer ones

1. Season picker, Sort, Decade and Country: bottom sheets, not dropdowns; Country in the filter sheet doesn't pop the keyboard up; Back closes the open list first, not the whole sheet.
2. Episodes: the season picker and "Download season" (saying what it saves) under the "Episodes" heading as asked earlier, "1. Pilot" on one line.
3. The overview on title pages cut to about 3 lines with "More".
4. Downloads: tap a row to play; remove with a swipe or an edit mode; "Downloading" and "Downloaded" as separate groups; Pause all / Resume all only when they'd do something.
5. Moving shelves stop while a finger is on them, not only on mouse hover.
6. Filter sheet grows with large text instead of leaving the page dimmed above it; chips 48 px tall.
7. The 1 px grey line where the title page's blurred backdrop ends goes.

### Batch P5: words

- Downloads empty: one full stop, says Download is on the title page, and a button to find something.
- Settings: "Version 1.0.6" once; no "…." when the catalogue version is unknown; "Boost 4×, 3 at once" said plainly.
- Player: no "0:00 /" while loading; quality "Auto (1080p)"; sound "Stereo" rather than "aac, stereo"; Close as a real button.
- Add-ons: the Add button as tall as the box beside it. Sign in: a full-width button.

### Batch P6: volume past 100%

1. When the volume is already at 100% and the viewer asks for more (mouse wheel up, the Up arrow key, the volume-up gesture or slider on a phone, the phone's volume-up button with the phone's own volume at its top), Watcher turns on volume boost by itself and raises it a step at a time (125%, 150%, 175%, 200%, the boost's top), showing "Volume 125%" in the same place the volume shows now. (`watch_page.dart` `setVolume`, `onWheel`, the Up key; `engine.dart` `applyVolume`)
2. Turning the volume down takes the boost down first, back to 100%, and only then lowers the volume.
3. Boost turned on this way lasts for this film; the next film starts at 100%, so a quiet film's boost never blasts a loud one. Boost set by hand in the player's settings stays as it does now.
4. On a phone, the volume-up button is caught only while the player is open and the phone's volume is already at its top; otherwise it works as normal. Boosted sound is limited the way the existing boost is (no clipping beyond what the boost already allows).

### Checked only on a real phone

The pictures are drawn on Windows, so a phone's own sizes for tap targets, picture-in-picture, rotation and the Wi-Fi setting don't show; nor does whether the three chips fit at 360 px with large text (the lit one must scroll into view). Each batch gets an APK to try.

## Streaming speed

The goal: a film starts at once and never stops to load when the line is fast enough. These are ranked by how much they help for the work they take.

**Done (2 Nov, night):**
- **P1 Fast lane** (`lib/player/fast_lane.dart`):
  - Web files go through a small server on 127.0.0.1 that fetches 4 MB parts from the host, 4 at once, as a boosted download does, so a host that caps each connection still fills the line.
  - Parts are handed over as their bytes arrive. A jump (a seek, or the player reading the file's index at its end) starts at the exact byte, at once, even with every connection busy.
  - A dropped part carries on from the byte it reached. A host that refuses several connections gets fewer. A host that won't give parts of a file plays directly.
  - Proven on a host capped at 1 MB/s per connection: about 4 MB/s, and the film plays with sound and picture.
- **P2 Read-ahead on disk:** the player keeps up to 1 GB ahead (512 MB on a phone) in a temporary file instead of 128 MB in memory, so it keeps pulling at full speed instead of only as fast as the film plays. A build that can't use a file keeps 256 MB (128 MB on a phone) in memory.
- **P3 Speed and Auto quality:**
  - "Speed: 42 Mbps" is shown beside both quality lists, from a short test against the hosts on offer, the player and running downloads.
  - Auto moves to a lighter copy when the film keeps pausing to load, and to a sharper one when the speed has room.

**Next, highest gain first:**
1. **P4 Start before Play** (about 1 day). Find and check the streams while the film's page is open, open a connection to the best host, and fetch its first parts, so Play starts at once. The same applies to the next episode in the last minutes of one.
2. **P5 Several hosts at once** (about 2 days). The same file is often offered by more than one add-on (the quality list already joins them). The fast lane fetches parts from all of them, adding their speeds. When one host fails mid-film, the others carry on with no pause and no reload.
3. **P6 Keep Wi-Fi awake on phones** (about half a day). While a film plays, take Android's high-performance Wi-Fi lock and a wake lock, so power saving doesn't slow the phone's Wi-Fi mid-film.
4. **P7 Fast lane that tunes itself** (about 1 day):
   - Add connections while the total speed keeps rising, up to 8, and stop when it doesn't.
   - Use smaller first parts after a jump and larger ones later.
   - Show the lane in the player's Info panel: connections, speed, how far ahead it is.
5. **P8 Fast lane for HLS and DASH** (about 2 days). The player fetches those one segment at a time; fetch the next few segments ahead in parallel.
6. **P9 Pausing to load, done better** (about half a day). After a stall, wait until a few seconds are loaded before playing again (`cache-pause-wait`), so one slow moment isn't many short stops. Open known containers with a smaller probe, so the first picture comes sooner.
7. **P10 Torrents** (about 2 days, in the Rust helper):
   - Start the helper and its DHT when the app opens, not at Play.
   - Keep the session between films.
   - Ask for pieces near the playing point first, with a window ahead.
   - Allow more peers, and map a port by UPnP so more peers can connect.
8. **P11 Decoding** (about 1 day, test on each system): use zero-copy hardware decoding where it's safe (Windows d3d11va, Android mediacodec) instead of the copying kind, so high-bitrate 4K doesn't drop frames on weak machines.
9. **P12 Service** (one deploy): watcher-api asks the add-ons in parallel, sends the first answers without waiting for the slowest, and caches answers for a few minutes, so the stream list arrives sooner.
10. **P13 Settings** (about half a day): in Settings, Playback, connections per stream (1 to 8), the read-ahead size, and the fast lane on or off, for a host that misbehaves.

**Done (3 Nov): Auto when the film is stuck.** Before, Auto only ever stepped down to a smaller copy, fetched part of it before switching (which a stuck line never finished), left torrents alone, and asked the add-ons once. Now, after about 12 seconds stuck, it moves at once: to the same picture from another host when the line has room (the host was slow), otherwise to the sharpest lighter copy the line carries. It doesn't go back to a host that got stuck, works from torrents too, and when nothing else is left asks the add-ons again. While a film plays on Auto, the add-ons are asked for new copies every 15 minutes, and copies that failed their first check are checked again. With a copy chosen by hand, it says the copy stopped loading instead of moving.

**Research (3 Nov): pulling more of the line**, best value first:
1. **Fast lane off the drawing thread.** Every byte of the film passes through the app's main thread twice (from the host, then to the player), the same thread that draws the screen. On a phone that caps the speed and can make the picture stutter. Move it to a background isolate, or into the Rust helper, which already has a fast HTTP client (about 2 days).
2. **Wi-Fi at full power while a film plays** (P6). Downloads already hold Android's high-performance Wi-Fi lock; playback doesn't, so power saving can slow Wi-Fi mid-film (half a day).
3. **Start before Play, and the next episode ahead** (P4). Media3's experience: preload only the next item, and share the speed reading so the preload doesn't starve the film playing.
4. **Torrents by deadline.** Ask for the pieces just ahead of the playing point from several peers at once, and the first pieces first, rather than plain in-order fetching (P10).
5. **Fewer, longer pauses** (P9): `cache-pause-wait`, so one slow moment isn't many short stops.
6. **HTTP/3 on Android (Cronet)**, for hosts behind Cloudflare and others that offer it; it copes better with lossy mobile links. Adds about 8 MB, or uses Play Services' copy. Measure first.
7. **Wi-Fi and mobile data together**, as an opt-in setting: Android lets an app hold the mobile network while on Wi-Fi and send some connections over it, so parts come over both. Uses the person's mobile data, and some phones drop it (about 2 days).
- Not worth it: much bigger socket buffers (on phones they cause long delays rather than speed), or more than about 10–12 connections (extra connections help mainly at the start; beyond that, losses grow).
- First, measure: put the lane's connections, speed and how far ahead it is in the player's Info panel (P7's last part), and compare with a speed test on the same phone. Often the host, not the app, is the limit.

**Can't be helped from the app:** a host slower than the film's bitrate even with several connections, and a line slower than the lightest copy. Auto and the "May pause to load" note cover those.

## Decisions only you can make

These steps are blocked until you decide.

1. **Commit and push WatcherApp** to the private repo (F35, the biggest risk). Nothing is under version control or copied off this PC.
2. ~~**Offline use**~~ **Decided 2 Nov: downloads are permanent.** A signed-in device that can't reach the service opens anyway, with no time limit, and downloaded films play (F6, done). They last until the app is removed: deleting the app deletes its films. Android already works that way, and the Windows uninstaller now runs `watcher.exe --uninstall`, which deletes the films Watcher downloaded and its own data.
3. **Where off-site backups go:** this PC each night, or a cloud bucket (F24).
4. **Intel Macs:** does any friend use one? If not, drop Intel Mac builds (U1.8).
5. **Android developer verification:** register a free "limited distribution" account before Google's 2027 rollout reaches India (U1.3). Without it, friends' phones will refuse new installs.
6. **Signing:** the signing certificate stays on this PC with its password kept elsewhere, and is used only for signing. Friends trust it as a "trusted publisher", not as a root certificate (S10).

## Batch 0: today (your hands, about 30 minutes)

- **F35, F134:** first commit and push. Ignore the built Android helper `.so` files and add the missing `.gitattributes` line first.
- **F24, step 1:** copy `/opt/watcher/api.env` into your password manager. Without its secret, backups can't be fully restored.
- **S10:** don't run `tool/make-signing-cert.ps1` until batch 6 fixes it. Today it saves the password next to the certificate.

## Batch 1: crashes, data loss and lockouts in the app (about 3–4 days)

Every file here is free to edit now that the Android agent has finished.

| ID | Problem | Fix | Effort |
|---|---|---|---|
| F123, J9, N24 | 61% of series pages crash because episode data uses 0 for "none". 0 is also handled inconsistently elsewhere: Play can open "episode 0", and 158k episodes would show the year "0". | Read 0 as empty in `Catalogue.seasons` for number, year, runtime, name and still. Use one `isNumbered` helper everywhere. Or emit null in `build-db`. | S |
| F2 stage 1, C8, J6 | PC and phone overwrite each other's list and progress. Two PUTs can arrive out of order. Another person signing in on the same PC inherits the previous person's data. | Fetch before sending and when the app comes back to the front. Keep a marker for removed items instead of deleting them. Send one PUT at a time. Store the owner's username and start fresh for a different account. | M |
| F147 | Finishing an episode loses the series' place. | Keep a "watched" marker, and point Continue at the next episode. | M |
| F55, F57, F54, U2.6 | A stream switch restarts at 0:00 and saves that. A network drop counts as the end. A stream that can't seek overwrites the resume point. | Carry the start time with each open. Ignore near-zero saves after a switch. Count only the last 3 minutes as the end. Turn on FFmpeg's reconnect options: `reconnect_on_network_error`, `reconnect_streamed`, `reconnect_delay_max=30` and `seg_max_retry=5`. | S–M |
| J1 | Turning subtitles off doesn't stick. Choosing an embedded or own subtitle breaks subtitle choice in every later film. | Save `''` for Off, the real language for an embedded track, and never `'own'`. | S |
| F94, F175, F21, F176 | Requests fail after sleep and during every renewal. A wrong clock breaks renewal. No time limits. | Keep the old session while renewing, allow one renewal at a time, retry once, renew on wake, and time renewal from the session's length. Add connect and stall timeouts. | S |
| F6 | Offline, or with the VPS down, downloaded films are locked out. | **Done 2 Nov:** a stored sign-in opens offline with no time limit, shows a notice, and reconnects by itself. | — |
| F96, J12, N22 | Sync never starts sending on a new device. A first catalogue download still running is treated as current, so Home opens with no catalogue. A locked catalogue file crashes start-up invisibly on every launch. | Start the listener first. Return the in-flight download. Wrap the swap in a try/catch and keep the old copy. | S |
| F10, N23, J14 | Settings and download lists are rewritten in place. A full disk or locked file throws from timers. Saving one setting freezes every default for good. | Write to a temporary file and rename it, inside a try/catch. Always continue the queue. Save only changed keys. | S |
| F20, F125, J13 | The catalogue version comes from one file. There is no format number, so old apps break on a new format, and a new app runs once against the old catalogue. | Version from the whole database. Add a format number. Wait for the update when the local copy is too old. | S–M |
| J16, F77 | A full disk while unpacking the catalogue says "check your connection" and fails forever. | Report the storage problem, delete partial files, and check free space first. | S |

**Tests to add:**
- every series page opens (or a sample of 500)
- PC and phone sync merge, including removals
- the resume rules
- the renewal race with a fake clock
- the offline start

## Batch 2: player correctness (about 3 days)

| ID | Problem | Fix | Effort |
|---|---|---|---|
| J2, J3, J4, J15 | Resume ignores the chosen stream. When every stream fails, there's no way to pick another. The picker never offers the downloaded copy. A failed lookup says "Nothing can play this". "Saving" is shown for finished downloads. | Store the stream and binge group with progress. Open the picker from the failure screen. List the downloaded copy first. Say "Couldn't reach Watcher" for lookup failures. Show "Downloaded" with a Play button. | M |
| N9, N10 | A header with a non-ASCII value, an odd URL, or a huge `fileIdx` leaves the player loading forever. | Catch everything in `checkStream`. Read `fileIdx` as `num`. | S |
| C3, A4, C5 | The next episode drops fullscreen and PiP, and shows the full controls inside PiP. Toggling twice quickly corrupts the window size. | Seed from global state. Skip restoring the window when moving to the next episode. Run one toggle at a time and ignore key repeat. | S |
| C9 | `setState` runs after dispose, and calls reach a disposed player. | Check `mounted` after every await. Give the engine a disposed flag. | S |
| F56, F82, F83 | Shortcuts eat typing. Leaving the player reopens it on Back. No Alt+Left/Right. | As in round 1. | S |
| F58, F59 | Picture-based subtitles don't show, and an own subtitle file fails on Linux and Mac. | As in round 1. | M |
| F60–F63 | Wrong stream order penalties, downmixed sound is quiet, a late error overrides your choice, and HLS buffering restarts too soon. | As in round 1. | S |
| U2.1 | Dolby Vision profile 5 plays green and purple, and nothing detects it. | Detect `colormatrix=dolbyvision` and move to the next stream. Rank DV-only streams lower. | S |

## Batch 3: downloads (about 3–4 days)

| ID | Problem | Fix | Effort |
|---|---|---|---|
| C1, N15 | One failed key request ruins an encrypted HLS download for hours and uses 5× the data. | Cache only successful keys, check the key is 16 bytes, and fail fast. | S |
| C2, C12 | Pause, Remove and the Wi-Fi hold can't stop a job that is still opening. Remove can leave a full-size file. Pause then Resume can corrupt the film. Two taps make two downloads. | Check `stopped` after every await. A stopped job refuses new clients. One job per item until the old one settles. Truncate only new files. Reserve the URL before the first await. | M |
| N16, N17, N18, N19, F68 | Error pages, ranges the host ignored, a probe that downloads the whole film, and unknown sizes can all be "finished". | Require 206 with a matching `Content-Range`. Close the probe after the headers. An unknown total means no ranges. Truncate before a whole-file retry. Check the first bytes. | S |
| N12, C7, N13, N14 | Playlist fetches have no limits. A hostile playlist freezes the app. Parse errors say "host stopped answering". | Timeouts, an 8 MB cap, tolerant UTF-8, and a cap on the number of pieces. Plan in an isolate. Real messages, full ISO durations, and detection of nested master playlists. | S–M |
| N20, F69, F72 | A finished film is marked failed when its pieces folder can't be deleted. Overwrite and leftover-file bugs. | Mark it done before cleanup. Use unique working folders. | S |
| F70, F77, F78 | Whole tracks held in memory, a full disk reported wrongly, and the speed limit ignored for torrents. | As in round 1. | M |

**Tests:** a key that fails once, then succeeds; Pause while opening; a host that ignores ranges; a 206 with an unknown total; a hostile MPD.

## Batch 4: torrent helper (about 2 days)

- **C4, A10 (S):** the helper exits on any `accept()` error, and the app never notices. Log and continue in Rust. Reset `Torrents._started` when the helper exits.
- **F108, F7 (M):** an abandoned request freezes torrents, and ranges are answered wrongly. Fix both together.
- **F3, F34, F78 (M):**
  - close torrents when done
  - set the network and session options explicitly
  - pass the speed limit to the helper
- **N21 (S):** a Windows-illegal file name inside a torrent breaks opening it. Map the names, and don't fail on files that weren't selected.
- **S13, S15 (S):** on Linux the cache is in shared `/tmp`, and the token is passed on the command line. Use a private 0700 folder and pass the token on stdin.
- **A14 (M):** a torrent download needs twice the film's size on phones. Write straight to the target.
- **U1.10 (S):** add `cargo deny` to CI. The one advisory is unreachable; record it as ignored, with the reason.

## Batch 5: one service deploy (about 3–4 days of code, then one deploy)

This needs your go-ahead for the deploy. Run it with the tested prompt and `status.sh` before and after.

**Add-on safety and input:**

| ID | Problem | Fix | Effort |
|---|---|---|---|
| N1 | One malformed manifest field breaks stream lookups for everyone, and the add-ons page, so a friend can't remove it. | Validate and normalise the manifest arrays. Wrap each add-on's check in a try/catch. | S |
| N2, N7, N8 | Unbounded names, the subtitle cap is bypassed, and http links do nothing. | Clip the name, strip control and bidi characters, store only the fields used, normalise subtitle languages, cap the totals, and fix link handling. | S |
| N4, N5, N6 | DNS lookups have no timeout and block catalogue downloads. Unread response bodies keep sockets open. A BOM makes JSON fail. | Put a deadline on lookups and raise `UV_THREADPOOL_SIZE`. Cancel bodies. Strip the BOM. | S |
| S1 (service part) | Add-on stream URLs and headers reach friends' home networks. | Drop `http:` streams. Allow only `User-Agent`, `Referer` and `Origin` headers, with visible-ASCII values. Filter tracker hosts. (The app part is batch 6.) | S |
| S2, N3 | One friend's own add-on decides the matched title for everyone, for 24 hours. | Shared cache from shared add-ons only. Validate the IDs. | S |
| S3, F25, F155, F156 | Own add-ons can disguise pirated torrents and flood the review list. Trust survives removing the add-on. | Record who offered each torrent. Only shared add-ons create review entries. Show the torrent's real file list before approval. Own add-ons give subtitles and links only until approved. Delete trust with the add-on. | M |
| F28 | Admin add-on edits can be undone by a lookup running at the same time. | Update only the checked fields. | S |
| — | The trust option is missing for add-ons that offer torrents without saying so. | Also count add-ons whose torrents have appeared for review. | S |

**Accounts:**

| ID | Problem | Fix | Effort |
|---|---|---|---|
| S4 | Spaces in a username get around the per-name limit, and 10 tries lock a friend out. | Normalise the name as `checkUsername` does, count failures only, and use backoff. | S |
| S9 | Any program on the VPS can fake `X-Real-IP`. | Trust it only from nginx (a shared header or the peer address). | S |
| C14, F22 | Sign-in and reset act on stale state after the password hash is computed. A reset changes the password even when the device is then refused. | Re-check inside `BEGIN IMMEDIATE`. Check the device first. | S |
| J5 | A lost sign-up reply burns the invite. | On `BAD_INVITE` for the same username and password, sign in instead. | S |
| F18, S12 | One lost renewal reply signs the device out. A copied renewal token keeps working for 90 days, and reuse is never noticed. | Accept the previous token for 2 more minutes. Reuse after that revokes the device and is logged for the admin. | M |
| F100, F101 | Synced data isn't checked, and PCs send names that often contain real names. | Validate sync data on the server. Stop sending the PC name. | S |
| J8 | Anime without an IMDb id plays season 1 for later seasons. | Search for season names, or refuse with a reason. | M |

**Operations:**

| ID | Problem | Fix | Effort |
|---|---|---|---|
| S8 | The data folder belongs to uid 1000, which is your `ubuntu` login account. | Run the container as a dedicated uid, such as 10001, and change the data folder's owner. `deploy.sh` refuses if that uid exists on the host. | S |
| F23 | The certificate renewal will probably fail in late January 2027. | Let `/.well-known/acme-challenge/` through on port 80, add a reload hook, and run `certbot renew --dry-run`. | S |
| F24 | Backups are never taken off the VPS or test-restored. | Pull an encrypted copy each night to where you choose. Add a restore script and run it once. | M |
| A19–A23 | Deploy script gaps. | Back up the nginx site and restore it on failure. Roll back automatically on a failed health check. Replace `src/` instead of overlaying it. Add the tunnel key instead of replacing it. Back up even when the container is down. | S |
| F32, F33, F27, F160, F159 | No pinned Node image, no migrations, monitoring, logs or app versions. | Pin Node with `--pull`. Add schema versions. A real health check, an outside uptime monitor and a backup alert. A request log with IDs. Each device's app version in the dashboard. | M |
| — | Small items. | A `WATCHER_HOST` setting so local runs stay on loopback (default stays `0.0.0.0` for Docker). Case-insensitive host deletion. | S |

## Batch 6: security on your PC, the dashboard and CI (about 2 days)

- **S5 (S):** the dashboard's `/api/watcher` route trusts headers only, so any program on the PC gets full admin. Require a per-launch secret in an httpOnly SameSite=Strict cookie, or the dashboard's own login.
- **S6 (S):** pin the VPS host key in `watcher-tunnel.cjs` and `src/lib/vps.ts`.
- **S7, S11 (S):** the tunnel key can listen on the VPS's ports, and it has no passphrase.
  - Add `Match User watcher-tunnel` with `AllowTcpForwarding local` and `PermitListen none`. This is a VPS sshd change, so it needs your go-ahead.
  - Give the key a passphrase, kept in ssh-agent.
  - Turn on BitLocker.
- **S10 (M):** fix `make-signing-cert.ps1`:
  - no password file, and delete the `.base64` once the GitHub secrets are set
  - sign in a separate job with no third-party actions
  - friends trust it as TrustedPublisher only
  - correct the docs
- **F37, F131, S16 (S):**
  - pin every action to a commit SHA and move to current major versions
  - no shared Flutter cache between the check and release workflows
- **S17, A6 (S):** a release APK without the release key must fail to build. Today it silently uses the debug key.
- **S14 (S):** create the Linux vault folder 0700 before any file goes in.
- **S1, app part (M):** refuse private, loopback and link-local destinations after DNS and after each redirect, for stream checks, downloads and playlists. Send add-on headers only to the stream's own host.
- **F129, F109 (closer look):** HTTPS checks in the player, and how the approved-site check parses addresses.

## Batch 7: release blockers (about 2–3 days, before the first tag)

- **F116 (S):** ship the VC++ runtime DLLs, and make packaging fail without them.
- **U1.1 (S):** remove the 2022 Vulkan test build, SwiftShader and the debug-runtime zlib from the package, then check that video still plays.
- **U1.2 (S):** macOS ships with Impeller off (`FLTEnableImpeller=false`, Skia) for bundled-libmpv black-video reports; verify the packaged app on a Mac before publishing. Renderer testing on the other OSes remains.
- **F36, F120, F181, F182, F121, F183 (M):**
  - licence texts on every platform
  - a source bundle for the LGPL engine
  - an About page in the app
  - the font (OFL) and Rust crate licence notices
  - the same LGPL engine check on Windows and Mac as on Linux
- **F17 (S):** Mac keychain option (`usesDataProtectionKeychain: false`), and a message if saving the token fails.
- **F50, F118 (S):** turn on the update notice. The service tells apps that are too old to update.
- **F39, F40 (S):** the AppImage version, and its minimum Ubuntu.
- **F43, F139 (S):** CI runs `flutter analyze`, the helper tests and stricter lints, and releases wait for them.
- **F127 (S):** credits for TMDB, IMDb and the anime databases.
- **F133 (S):** split the APK by phone type (about 19 MB each).
- **(S):** make the zip the main Windows download.
- **(S):** list every platform in `.metadata` again.

## Batch 8: Android (about 4–5 days, needs a real phone)

| ID | Problem | Fix | Effort |
|---|---|---|---|
| A2, U1.7 | From Android 12, queued downloads can't start in the background. The 6-hour budget runs out silently. | Keep the service running with "Waiting for Wi-Fi" while anything is queued, or use a user-initiated data transfer job on Android 14+. Show "Open Watcher to continue" when the budget runs out. | M–L |
| A1, J10 | Back on Home, or swiping the app away, leaves the service, its locks and a stale notification. | `moveTaskToBack` instead of closing the app, `onTaskRemoved`, a watchdog, and a timeout on the Wi-Fi lock. | M |
| A3, C13, F9 | Wi-Fi-only uses the transport type, so a phone's hotspot counts as Wi-Fi. Downloads start before the first network report. | Check that the network is not metered. Start downloads held. | S |
| A5, U3.1 | No audio focus, no pause when headphones disconnect, no media session, no PiP buttons. | Request audio focus, handle "becoming noisy", add a MediaSession, and add PiP actions. | M |
| A7, A8, A9 | Tablets locked upright. The phone control row overflows. Brightness is read on the wrong scale on Xiaomi phones. | Decide the orientation after the first frame. A phone layout for the time and volume. Use the real maximum brightness. | S |
| A11, A12 | Service crash paths. The notification permission prompt has no context, and the notification has no actions. | A minimal `startForeground` before stopping. Ask from the Download button. Add Pause and Cancel actions. | S |
| A13, U2.5 | The desktop-sized 192 MB buffer. | 48 MB ahead and 16 MB behind on phones, plus a hysteresis setting. | S |
| A15, A16, A17, A18 | Screenshots, backup rules, Back in the filter sheet, stale docs. | As listed in the round 2 notes. | S || U1.3, U1.4, U1.6 | Developer verification, AGP 10 removing opt-outs, an implicit target SDK. | Register the package. Test the two flags on AGP 9.5. Pin `targetSdk = 36`. | S–M |
| F128 | Android uses media_kit's 2023 engine. | Ship with it and document the gap. Build our own engine later. | L |

## Batch 9: desktop polish (about 2–3 days)

- **F140:** a single copy of Watcher at a time.
- **F142:** an error screen instead of an invisible window.
- **F144:** remember the window's size and position.
- **F146:** keep the catalogue in local app data, and clean up on uninstall.
- **F145, F141:** resizing from the top edge; real fullscreen on Linux; fullscreen on Windows 10 with the taskbar at the top or left; Escape on Mac.
- **F143:** media keys, the Windows media controls and MPRIS.
- **A24:** on touchscreen PCs, no fake brightness swipe, keep the shortcuts menu row, and fix the first hover.
- **F119:** a note in the friends' guide about Smart App Control.

## Batch 10: quick UI and performance wins (about 2 days)

- **Filters, retries, resume and caches:**
  - F12: the "In progress" filter.
  - F13: allow retries after a failure.
  - F91: resume a film directly, and open series on the current season.
  - F14, F15, F90, F92: poster cache cleanup, filter menu lag, rebuilds on scroll, wordmark redraws.
- **F87, F93:** large system fonts cut off captions, and fonts lack some accented letters.
- **J7, C6:** rank by the latest country, even while the catalogue is loading.
- **C10, C11:**
  - the add-ons page ignores stale replies and blocks buttons while busy
  - failed poster requests are drained
  - download planning closes its connection
- **F114:** pass the first peer search on to the torrent.
- **F126:** clean up 110 blank posters and the curated film with no page, with checks in the build.

## Batch 11: before retiring the website

- **F16:** export lists from the website and import them in the app. Ask friends first.
- **F161:** tell iPhone-only friends what happens to them.
- **F48:** move the catalogue build out of the website repo, and split deploys into code, catalogue and art.
- **F53:** a runbook.
- **F162, F163:** Upstash and Vercel cleanup, and the sound extension.

## Batch 12: features, ranked by value for the group

1. **F45, better search:** match every word, ignore punctuation, recognise years, then actors and original titles.
2. **F5, F164, U3.3, Up next:**
   - an end-credits prompt and curated Up next
   - look up the next episode's streams early
   - ask "Still watching?" after 3 episodes in a row
   - resume 5 seconds early
3. **U3.2:** remember sound and subtitle language per series, not for the whole app.
4. **U2.2, U2.3, U2.4, sound:**
   - a real Night mode (a compressor) and a Voices boost that raises the centre channel
   - choose the output device, for the receiver
   - a sound delay setting, for Bluetooth
5. **F150:** watch together, in sync.
6. **F149, F151:** "More like this", and where to watch legally.
7. **F19:** an account page (sign out, change password).
8. **U3.4:** shared skip-intro markers, after F5.
9. **U3.5:** report a problem with a title or stream to the admin.
10. **F152, U2.8, U2.7:** subtitle sync, two subtitle languages at once, debanding.
11. **F153, U3.7:** an Android TV build with refresh-rate matching.

## Upgrade schedule

| When | What |
|---|---|
| Now | U1.1 (bundle clean-up) and U1.2 (Impeller switch), both in batch 7 |
| Next engine rebuild | **U1.5:** FFmpeg n9.0.3, or a pinned release/9.0 commit. It has 45 fixes, including HLS byte ranges, DXVA2 decoding and AAC decoding. |
| Before AGP 10 (late 2026) | **U1.4:** AGP 9.5, Kotlin 2.4.21 and Gradle 9.8.2, then turn on the two flags |
| Before 2027 | **U1.3:** Android developer verification |
| Before targetSdk 37 | **U1.6:** declare `ACCESS_LOCAL_NETWORK` for the helper's local peers |
| Fall 2027 | **U1.8:** the Intel Mac decision |
| Later | **U1.9:** Mac engine TLS 1.3 through OpenSSL. **F128:** our own Android engine. **F4:** VA-API on Linux, when a friend needs it. **F130:** media_kit's next release |

Already current, nothing to do:
- mpv, libplacebo, harfbuzz, fribidi, libass, dav1d, FreeType and zlib in the engine
- librqbit 9.1
- Flutter 3.50.2 (from 8 Dec)
- no advisories in the Dart packages
- all Android libraries 16 KB aligned

## Suggested order

1. **Batch 0, today.**
2. **Batches 1 and 2:** about a week. The app stops losing data and crashing.
3. **Batches 3 and 4:** downloads and torrents become trustworthy.
4. **Batch 5:** one deploy with your go-ahead. **Batch 6** runs alongside it.
5. **Batch 7:** the first release to friends (Windows and Linux, plus Mac once it has been tested).
6. **Batch 8**, with a real phone: the Android release.
7. **Batches 9 and 10:** polish.
8. **Batch 11**, then retire the website.
9. **Batch 12:** features.

Each batch ends the same way:
- run `flutter analyze`, the app tests, `node --test` and `cargo test`, adding tests that each fix makes possible
- rebuild the Windows release
- update this file

## 1.0.13 (packaged 9 Nov, after 1.0.12 was published)

Also in it: the Download button says "Already in Downloads" once a film, episode, season or
series is downloading or downloaded, and opens Downloads (save_best.dart `SaveButton.saves`).
Needs the service's `POST /v1/password` deployed before it's published. Changelog lines for it:

- Smoother playback: the work of bringing a film in now runs beside the picture instead of on
  the same thread, so drawing the screen and loading the film no longer hold each other up.
- Sign out and Change password, in Settings. A new password signs your other devices out.
- Each series remembers its own sound and subtitle language, so an anime in Japanese doesn't
  change what a Hindi film plays in.
- After three episodes in a row with no tap or key, Watcher asks "Still watching?" before
  starting the next.
- IMDb ratings of new films keep up as votes come in, instead of staying at their first day's.
- Search finds names however they're spelt in English: "bulbul" finds Bulbbul, "dhum" finds
  Dhoom, and one typo in a longer word is forgiven.
- Search knows about 3,000 popular titles' common misspellings and short names ("ddlj", "k3g",
  "avengers 4", "kabi kushi kabi gam"), and more letters written two ways (z/j, q/k, x/ks).
- The search box keeps the cursor while the page scrolls, and searches once typing pauses.
- The header no longer shifts between pages: Back keeps its place, the Filter button its width.
- Franchises on Movies: Marvel, the YRF Spy films, Fast & Furious and 800 more, each a folder
  of its films in order, that can be saved to My list on its own.
- Films start sooner: a copy opens without waiting on a slow check, the host is asked once
  instead of twice, and hosts that just failed are tried last for a day.

## Planned: one stream tester (asked 8 Nov)

Today each copy gets a one-byte check (lib/player/streams.dart:368), the lane sends another
(fast_lane.dart:234), downloads and the service have their own (downloads.dart:666,
addons.js:206), each with different rules (a 403 is "unknown" in the player, "gone" in
downloads). Nothing measures a copy's own speed: one app-wide number comes from the first two
hosts (net_speed.dart:113). HLS and DASH are never followed to their segments, torrents are
tried one at a time after opening, results are forgotten between episodes, and playback waits
for up to two checks in a row before starting.

Build, in order, keeping today's behaviour at each step:
1. One first-byte request (`rangeHead`) used by the player, the lane and downloads.
2. A verdict per copy (answers, seeks, size, bitrate needed, speed, time to first byte, audio
   languages) and one `rate()` giving good, tight, slow or dead, replacing the scattered
   0.8/0.85/0.6/one-third pass marks.
3. Results remembered per host (fading over a day) and per copy (10 minutes), so the next
   episode starts with what's known.
4. Real speed tests: timed reads from the middle of a file, counting the wait for the first
   byte; HLS/DASH read the manifest and time a segment or two, and read the audio languages.
5. Torrent verdicts from the helper's health readings; later, counting peers without opening.
6. Testing on its own thread, the current copy and the next 2–3 at once, one test per host,
   within a data budget. Playback never waits: only a copy already known dead is skipped.
7. While playing: when the buffer falls behind what the film needs, warm the best good copy and
   switch to it.
8. Downloads pick copies from the same verdicts; the service's seek check becomes a hint.

Tests: tables for `rate()` and the manifest readers, a fake clock and client for the queue,
local test servers (capped speed, no ranges, 403, an HTML page, slow first byte, slow HLS
segments), and the torrent watch readings.

## Planned: search box and header fixes (asked 8 Nov)

Why the search box loses focus: the header is built as a plain bar when the page is at the top
and wrapped in a blur when scrolled (header.dart:161-164, phone 438-441). Each switch builds a
new search box with its own focus. It switches on the first letter typed on a scrolled page
(main.dart:353 resets `raised`), on any scroll while typing (main.dart:383-386), when going Back
(reset, then the scroll is restored), and when the phone's Search tab scrolls to the top.

Why the nav bar moves between pages:
- The Back arrow is put in front of the wordmark on every page but Home (header.dart:90-93), so
  above 1400px every nav link jumps about 48px; below, the wordmark and search do.
- The search box and the Filter count badge change width (header.dart:788-801).
- The phone bar is a different bar per page: 56px on Home, 104px on Search, see-through on a
  title page, a gradient on some and solid on others (header.dart:331-433).
- The header's height is guessed (134px), then corrected after the first frame
  (header.dart:73-76, main.dart:565-604), so pages start low and jump up.
- A phone turned sideways and Android TV get the computer's header, chosen by width alone
  (main.dart:511); TV gets phone scaling and touch-size links, so the header takes about a
  quarter of the screen, with no overscan margin.
- On desktop the window buttons are drawn twice in the player (main.dart:312, watch_page.dart:2082).

Other layout bugs found: focused rows scroll under the header on TV and keyboard; the Back
button sits at a different place on each screen; gaps under the header differ (24 vs 32px);
Settings, Add-ons and Downloads have different widths; Add-ons pushes the page down as it loads.

Other search bugs: a rebuilt box resets the cursor and drops a trailing space (header.dart:931);
every key changes the route and searches the whole catalogue on the screen's thread, with no
pause; the first letter typed from Home can let a waiting catalogue take over, showing
"Loading the catalogue…" under the results heading.

Fix, in order:
1. One header tree whatever the scroll: always the blur wrapper, with only its strength
   changing; set `raised` only when it changes. Keep the search box's focus and text in the
   shell, so no rebuild can lose them.
2. Fixed slots: a 48px Back slot always kept (empty on Home), a fixed-width search box, the
   Filter count as a corner badge, fixed heights per layout instead of the guess.
3. One phone bar template, always 56px, with the chips in the same place on Home and Search.
4. Layout by device: phone layout whenever the shorter side is under 600; a TV layout with an
   overscan margin and normal-size links.
5. Window buttons drawn once; the player hides them with its controls.
6. A shared page frame (margin, top gap, width, loading placeholder) for every page, and
   focused items scrolled clear of the header.
7. Search: a 150ms pause before searching, cursor kept, no catalogue swap while typing.

Tests: each page at phone, phone-sideways, laptop, big screen and TV sizes has the same header
position; no jump between the first frame and settled; focus kept through scrolling, Back,
resizing and a catalogue swap.

## Planned: franchise folders on Movies (asked 8 Nov)

TMDB's collection (id and name) is already collected for every film; 870 collections have 3+
films in the catalogue (James Bond 26, Fast & Furious 11, Saw 10, Star Wars 9, Harry Potter 8,
Mission: Impossible 8 …). It's dropped on the way to Watcher (Watcher/scripts/build-data.mjs).
Universes spanning several collections come from a short curated file: MCU, DCEU, YRF Spy
Universe, Cop Universe, The Conjuring, MonsterVerse, Wizarding World, Star Wars.

1. Collector (VPS redeploy): fetch each collection once for its poster, backdrop and overview,
   about 3,700 requests the first time, then only new ones. Until then, a folder uses its most
   popular film's poster.
2. Watcher's build-data: `scripts/franchises.json` (curated universes) plus every film
   collection with 3+ films; writes the folders, in release order, and each country's order.
3. build-db: a `franchises` page (no new table, so patches keep working and older apps ignore
   it), and the file counted in the catalogue version.
4. App: a "Franchises" shelf above Action on Movies, one card per folder (poster, name,
   "11 films"); a folder page with its backdrop, overview, Add to my list and its films.
5. My List: a folder saved as `franchise:<id>` in the same list, so it syncs with no service
   change and older apps keep it without showing it; shown as its own section above titles.
6. Tests: the shelf and its order, an old catalogue with no folders, the patch, the list sync.

## Done on 8 Nov, and what's left of these plans

Done: search box focus, pause before searching, no catalogue swap while typing; the header's
Back slot and Filter width; header height remembered per layout; window buttons once in the
player; franchise folders (shelf, folder page, all folders, My list); one host probe for the
player, lane and downloads; host memory; the lane told what the check found; a quick start;
speed tests from the middle of the file, per host; one set of pass marks (`fitOf`).

Done on 9 Nov (the rest of the stream tester, lib/player/tester.dart): HLS and DASH lists read,
one or two segments from the middle timed (speed and wait for the first byte, 4 MB at most a
test) and their sound languages read onto the copy; torrent verdicts from the helper's readings,
so a torrent no one shares isn't opened again for ten minutes; verdicts kept per copy for ten
minutes and fed to the host memory; tests on a short-lived thread of their own, the copy playing
and the next three, one test per host, 24 MB a film at most, starting 5s after the film does
(playback never waits: a copy known dead is passed over, one known to answer opens at once);
the switch when a film falls behind (KeepingUp, keepUp in watch_page.dart); downloads ordering
copies by the same verdicts (gone left out, too slow and troubled hosts after the rest), and
downloads' answers counted in the host memory; the service's seek check now only orders copies
(can't skip ahead, then not on their host, last), which the app follows (`hostLacks`). The
service change needs a deploy to take effect; until then the app works as before.

Done on 9 Nov (layout): the phone's bar is 56px on every page, the search chips moved into the
search page; phone pages decided by `phoneLayout` (a narrow window, or a phone or small tablet
sideways; never a TV); a TV layout (one-row header with search as an icon, 5% overscan margin,
computer sizes, no touch targets); focused items scrolled clear of the header and the bottom bar
(main.dart `keepClear`); Settings and Add-ons share `PageColumn` (720 wide), and Add-ons keeps
room while it loads. Torrents are now looked at before opening (helper `/peek`: joins with no
files wanted, counts peers, leaves; a torrent already playing or downloading is only read);
nobody heard of after 10 s counts as nobody sharing. Folder posters: the collector fetches each
TMDB collection once (MoviePedia `tmdb-collections.js`), build-data and build-db carry poster,
backdrop and overview, and the app shows them; needs the collector redeployed on the VPS.

Left: the VPS steps (collector redeploy for folder posters; service deploy for Change password
and the seek-check order); macOS Now Playing, with the Mac build.

## Planned: remotes, headphones and other controls (asked 9 Nov)

Today the player hears keys only while its own window has focus (watch_page.dart `onKey`):
arrows, Space, Enter/Select for Skip intro and Next, media Play/Pause, Fast forward, Rewind and
Next track. Nothing is registered with the system, so headphone buttons, the lock screen, a car,
a smartwatch, Windows' media overlay and Linux's media keys don't reach Watcher, and an Android
TV remote only half works (no TV launcher entry, no remote-friendly focus outside the player).

1. One "media session" per platform, fed by the player (title, episode, poster, position,
   playing or paused), and turning the system's commands into the player's own:
   - Android: a MediaSession (androidx.media) in MainActivity, over the existing channel. Gives
     headphone and Bluetooth buttons (one press play/pause, two next episode, three back 10s),
     lock-screen and notification controls, Android Auto/watch controls, and keeps working in
     picture-in-picture and with the screen off.
   - Windows: System Media Transport Controls from the runner (C++), so headset buttons, the
     keyboard's media keys and the volume overlay's controls work even when Watcher isn't in
     front.
   - Linux: MPRIS over D-Bus (pure Dart), for media keys and desktop media widgets.
   - macOS: Now Playing and remote commands, with the Mac build.
2. Headphones out: pause when wired or Bluetooth headphones disconnect (Android's "becoming
   noisy"; Windows and Linux when the default output device changes), never resume by itself.
3. Android TV:
   - Listed in the TV launcher (leanback launcher entry and banner; touchscreen not required).
   - A TV layout: the computer's pages at a TV's size, a 5% overscan margin, one-row header
     with search as an icon, visible focus everywhere, and focused rows kept clear of the header.
   - Remote in the browse pages: D-pad moves between posters and rows, OK opens, Back goes
     back, long OK on a poster adds to My list, Menu opens Filter.
   - Remote in the player: OK shows the controls or plays/pauses, Left/Right seek (held: faster),
     Up opens the menu row, Down shows the timeline; the remote's own keys too: Play/Pause,
     Rewind/Fast forward, Next/Previous, Channel up/down (next/previous episode), Captions
     (subtitles on/off), Audio track (next language), Info (what's playing), number keys.
   - Volume stays the TV's: Up/Down don't change Watcher's volume on a TV.
4. Game controllers (TV boxes, computers): A = OK, B = Back, X = play/pause, shoulder buttons
   skip, Start = menu. Flutter maps most of these already; check and fill in.
5. More:
   - Keyboard: the same keys in the browse pages (/ to search, Esc to clear it, Tab order
     that follows rows).
   - Phones: double-tap left/right edge to skip 10s (if not already), a swipe on the right for
     volume and left for brightness (check what exists first).
   - Settings: a "Controls" page listing every key and button per device.

Tests: key maps per device (TV, phone, computer) as tables; the session's commands reaching the
player (fake channel); headphones out pausing; D-pad focus order on Home and Movies at TV size;
nothing on a TV changes Watcher's own volume.

Done on 9 Nov: all of the above but macOS (with the Mac build) and phone swipes (already there).
Android: MediaControls.kt (MediaSession, "becoming noisy"), TV launcher entry and banner, `isTv`.
Windows: windows/runner/media_controls.cpp (SMTC, output device changes; the runner is C++20 for
C++/WinRT). Linux: MPRIS in lib/player/system_media.dart. Every text box lets Up and Down leave it
(`ArrowsLeave`), the sign-in buttons take focus (`KeyTap`), the player's menu takes focus when it
opens, posters add to My list on a held OK or a long press (`Tap.onHold`).

## 1.0.14 (packaged 9 Nov, after 1.0.13 was published)

- Watcher works with a TV remote and on Android TV, where it now appears in the TV's apps. Every
  page, button and menu is reached with the arrows and OK, and Back goes back.
- Headphone and Bluetooth buttons, the lock screen and the keyboard's media keys play, pause and
  skip, even when Watcher isn't in front. Taking headphones out pauses the film.
- In the player, a remote's Channel, Captions, Audio and Info buttons work, and a game
  controller's buttons too. On a TV, the volume stays the TV's.
- Hold OK on a poster, or press and hold it, to add it to My list.
- Settings has a Controls page listing every key and button.
- Press / to search from anywhere, and the Menu key for filters.
- Before opening a torrent, Watcher checks whether anyone is sharing it.
- The phone's top bar is the same height on every page, and a phone turned sideways keeps the
  phone's layout.
- Franchise folders get their own posters and descriptions.

- Watcher now tests the copies beside the film, never holding it up: how fast each one comes,
  including streams that arrive in pieces, and which sound languages they have.
- On Auto, if the film starts falling behind, Watcher moves to a copy it found faster, at the same
  moment, and says so. Not in the first half minute, and not more than once every few minutes.
- A copy or torrent that just failed isn't tried again for a few minutes, and one that just
  worked opens without a wait.
- Downloads suggest copies from hosts that are working well, and leave out ones known to be gone.
- Copies that can't skip ahead, or that weren't found on their host, are still offered, after
  the others.

## Planned for 10 Nov: better filters, and a list or posters view for results (asked 9 Nov)

Today the filter panel (filter_sheet.dart, data/filters.dart) has Type, Genre, Decade, Format,
Country and Your viewing, plus six sorts. Results are one view only: the index rows (title, type,
director or cast, year, length, a small picture) in browse_page.dart `IndexSliver`/`IndexRow`.

Filters, better:
1. What's chosen shows above the results as chips, each with an x, and "Clear all"; the panel's
   own button says how many results ("Show 1,240 titles") instead of just closing.
2. Each option keeps its count, and options that would give nothing are dimmed, not hidden,
   so choices don't jump about as others are picked.
3. Years as a range (from, to) with the decades as quick picks; length as Under 90 minutes,
   90 to 120, Over 2 hours (films), and episodes or seasons for series.
4. New filters from what the catalogue already has: original language (`language`), network
   for series (`networks`), and "Not seen yet" / "In my list" under Your viewing. A rating
   filter (6+, 7+, 8+) needs ratings in the catalogue first: the app has none today. They'd come
   from MoviePedia's collected data as a catalogue page (no new table, so patches keep working),
   once IMDb's licence terms are checked for showing them in Watcher.
5. Leave out: a long-press or a second tap on an option excludes it ("not Horror"), shown struck
   through.
6. Genre and Country get a search box once they're long, and the most used ones first.
7. Sorts: Recently added (`at`), and Highest rated once ratings are in; Most popular in my
   country stays first.
8. The last filters on Movies, Series and Anime are remembered on this device; a phone's chips
   and the panel agree.
9. Keyboard and remote: the panel opens on its first group, the arrows move through options,
   OK picks, Back closes; Menu opens it (done).

A list or posters, for search results and every full list:
1. A two-way switch beside the results' heading: List (today's rows) and Posters (a grid).
   Remembered per device, and in the address (`view=posters`) so Back keeps it.
2. Posters show the same facts, bigger: poster, title, year, type (on All), length or seasons,
   director or the first actors, the rating once there are ratings, and the watched line where
   there's one. Hover or
   focus shows the one-line overview.
3. Sizes: about 5 to 7 columns on a computer, 4 on a tablet, 2 or 3 on a phone, at TV size large
   enough to read across the room; the grid loads pages as it scrolls, as the list does.
4. Folders (Franchises) and My list use the same switch.
5. Remote and keyboard: the arrows move by row and column, held OK adds to My list (done for
   posters), the focused card stays clear of the header (done).

Tests: each filter's results, the chips and Clear all, exclusions, remembered filters, the
address round trip; the grid's columns at each size, the same facts in both views, the switch
kept through Back, D-pad movement across the grid.

## Planned for 10 Nov: options in My list, and a poster's own options (asked 9 Nov)

Today My list (my_list_page.dart) is folders, then titles, in the order they were added, with
nothing to do there but open one. Holding a poster (long press on a phone, held OK on a remote,
`Tap.onHold`) adds it to My list or takes it off at once, with only a note to say which; a tap
by mistake on a phone changes the list.

A poster's own options, instead of adding straight away:
1. A long press on a phone, held OK on a remote, or a right click on a computer shows a small
   row of icons floating over the poster, each with its name under it: Play (or Resume),
   My list (add or remove, ticked when it's in), Download, Details, Trailer (when there is
   one), and Mark as watched. The poster dims a little behind them.
2. Tapping outside, Back, or scrolling closes it; the arrows move between the icons and OK picks
   one. Nothing happens to the list until My list is picked.
3. The same row on every poster: shelves, the moving shelf on Home, results in the posters view,
   folders (where Play becomes Open and Download goes), Continue watching (with Remove from
   Continue watching).
4. A phone feels the long press (a short vibration), and a screen reader offers the same
   options by name.

Options in My list:
1. Sort: Recently added (today's), Title A to Z, Year, Not started first, Recently watched.
2. Filter chips: All, Movies, Series, Anime, Folders, Not started, In progress, Finished.
3. The List or Posters switch (from the results plan), remembered for My list on its own.
4. Edit: a Select button (or a long press on a row) picks several; then Remove from my list,
   Mark as watched, Download. Undo for a few seconds after removing.
5. Each row or poster keeps the progress line, and a series says where you are ("Season 2,
   episode 4").
6. Moving one to the top, by hand, if the sort is Recently added (keyboard: Alt+Up; phone: drag
   in Edit).
7. Empty: what My list is for, and a way to Home, as today.

Tests: the floating row opens on long press, held OK and right click, and adds to My list only
when picked; its icons per kind of card; My list's sorts, filters, Select and Remove with Undo,
and that all of it syncs as the list does today.

## Done on 9 Nov, from the plans for 10 Nov

Filters (lib/browse/chosen_filters.dart, filter_sheet.dart, data/filters.dart, data/filter_memory.dart):
chips with an x and Clear all above results (the heading now gives only the count), counts kept
and empty options dimmed, years as From and To with decade picks, length for films and seasons
for series, language, network and Not seen yet (marked watched counts as seen), leaving out
("not Horror", `genre=-horror`), a search box in long groups, filters remembered per kind, and
the panel worked by remote. Ratings since: the site's build writes ratings.json (TMDB's score
and vote count, an anime's own score with -1 votes), build-db carries it as the `ratings` page
and the day each title first came in as `added` (kept in tool/cache/first-seen.json; the first
build dated all 79,249 titles 9 Nov). The app has a Rating filter (6, 7, 8 and up; 50 votes at
least), Highest rated and Recently added, and shows the score on posters and title pages.

Rows or posters (lib/browse/results_view.dart, data/view_choice.dart): a List | Posters switch on
results, the full lists, My list and folders, each remembered on the device.

Poster options (lib/home/poster_options.dart): a long press, held OK or right click on any
poster or row shows Play or Resume, My list, Download, Details, Trailer, Mark as watched (and
Remove in Continue watching, Open for a folder); nothing changes until one is picked. Watched is a
synced mark (`#seen/<slug>`), set by hand or by a film played to its end.

My list (my_list_page.dart): sort, filter chips, the switch, Select to remove (with Undo), mark as
watched, download or move to the top; a series in progress says where you are.

## 1.0.15 (packaged 10 Nov, after 1.0.14 was published)

- Filter opens ready: Watcher reads the catalogue a few seconds after it starts, instead of
  when Filter or search is first opened.
- While Watcher starts or gets its catalogue, the screen shows just the logo.
- Hold a poster (or press OK and hold on a remote, or right click on a computer) for its options:
  Play or Resume, My list, Download, Details, Trailer, Mark as watched. Nothing changes until one
  is picked.
- Search results, the full lists, My list and folders can show as a list or as posters, with the
  same details; each remembers its choice on this device.
- My list can be sorted, narrowed (Movies, Series, Not started, In progress, Finished and more),
  and edited several at a time: remove (with Undo), mark as watched, download, move to the top.
- A series in progress says where you are, such as "Season 2, episode 4".
- The filters you've chosen show above the results, each with an x to take it off, and Clear all.
- Filter options keep their place and their counts; ones that would give nothing are dimmed
  instead of hidden.
- Pick an option twice, or hold it, to leave it out ("not Horror"), shown struck through.
- Years as a range, from and to, with the decades as quick picks; a film's length (under 90
  minutes, 90 to 120, over 2 hours) and a series' seasons.
- New filters: original language, network for series, and Not seen yet under Your viewing.
- Long lists of options (genres, countries, languages, networks) have a search box, and the most
  used come first.
- Movies, Series and Anime remember their last filters on this device, and bring them back when
  Filter is opened there; a phone's chips share them.
- With a keyboard or remote, Filter opens on its first option: the arrows move, OK picks, Back
  closes.
- A Rating filter, and Highest rated and Recently added to sort by. Posters and title pages show
  each title's score.

## 1.0.16 (packaged 10 Nov, after 1.0.15 was published): this and everything below it

- A poster's options are now round buttons floating in a half circle beside it, on whichever side
  has room, each with a soft glow. The moving shelf on Home stops while they're open.

## Planned: only the best streams, at the connection's full speed, and more UI (asked 10 Nov)

Where things stand: the fast lane (fast_lane.dart) reads a web file in 4 MB parts, 4 at once
(up to 12 for a host that caps each connection), and only about 48 MB ahead of the player; it
stops when the film is paused. HLS and DASH don't go through it at all: ffmpeg fetches their
segments one at a time. The player keeps up to 1 GB ahead on disk (engine.dart). Copies are
tested 5 s after the film starts, 4 at most (tester.dart); Auto picks from the add-ons' order
and those tests. Torrents run with the helper's defaults, without DHT (still waiting on a yes or
no).

### A. Only the best streams

1. Test before Play, not after: when a title page opens (streams_ahead.dart already finds the
   copies then), test the best 6 straight away, so Play starts on a copy known to be good.
   Episodes: the next episode's copies are tested near the end of this one, as they're found.
2. One score per copy: picture (resolution, HDR this screen can show, a codec this device
   decodes in hardware), sound (language wanted, channels), size against length (bitrate),
   measured speed and time to first byte, the host's record, and the release (a camera copy or
   telesync ranks last). The Quality list and Auto both sort by it.
3. Hide the poor ones: the Quality list shows the copies that would play well, "Best for you"
   first, and folds the rest under "Show N more" (dead, too slow, camera copies, the same file
   from another add-on). Downloads offer the same.
4. Known-good memory: a copy that played a film through is remembered for a week; the next time
   that title (or the next episode from the same pack) opens, it's tried first.
5. A slow start is never waited out: if the first copy hasn't started in 4 s and another tested
   one is faster, it switches before the film begins (today the stall wait is 20 s).
6. Torrents: count peers before showing them (done in 1.0.14), hide those nobody shares, and
   order by peers and speed; with DHT (if you say yes), many more peers.

### B. The connection's full speed

1. More at once, sooner: start every web file at 8 connections (12 on a computer) instead of 4,
   in 8 MB parts once the first parts show the host is fast; open the first two parts and the
   file's index (an MP4's moov) together so the picture appears sooner.
2. Read far ahead: keep fetching while the film plays until the player's store is full (1 GB on
   a computer, 512 MB on a phone), not only 48 MB ahead; and keep going while paused, so a
   pause fills the store. A setting, "Load ahead while paused", on by default on Wi-Fi.
3. HLS and DASH through the lane: segments fetched several at once and a few ahead, from the
   start of the variant the player chose; the lane hands them to the player as a local playlist.
   Most add-on streams are HLS, so this is the biggest gain.
4. Mirrors as one: where the same file is on two or three hosts (found today, used only as a
   fallback), read different parts from each at once.
5. Connection set-up: keep connections to a host open between parts (and between episodes),
   look up the host's address once, and ask for HTTP/2 where the host offers it.
6. Phones on mobile data: full speed only on Wi-Fi unless chosen in Settings ("Use full speed on
   mobile data"), with how much a film has used shown in the player's stream page.
7. The player's own settings: a bigger first fill before starting on a slow connection
   (cache-pause-initial), and seeking within what's already fetched without asking the host again.

### C. UI

1. Player: a small health line in the controls (speed against what the film needs, and how
   many minutes are loaded ahead), and the loaded part drawn on the timeline.
2. Seek previews: a still from near the point under the finger or pointer on the timeline,
   from the part already fetched (no extra requests).
3. Title page: the play button says what it will play ("Play, 1080p, Hindi") once tests are in,
   and a "Choose" link opens the short list from A.3.
4. Loading: shapes the size of what's coming (poster and row placeholders) instead of the
   spinner, so pages don't jump as they fill.
5. Home: "Because you watched X" shelves from your own history, on the device; "New on
   Watcher" from Recently added.
6. Search: suggestions as you type (titles, people, genres) and your recent searches.
7. Downloads: smart episodes (the next two of a series you're watching download by themselves
   on Wi-Fi, and watched ones are removed after a week, if you turn it on).

Tests: the score on a table of copies (resolution, codec, language, speed, camera copy); the lane
against a local server that caps each connection (full speed reached with more connections),
fetching while paused up to the limit, an HLS playlist served locally through the lane, two
mirrors read together; the phone's mobile-data rule; placeholders keeping each page's height.

Order: B.3 (HLS through the lane) and A.1 (test before Play) first, as they change the most;
then B.1, B.2, A.2, A.3, B.4; then the UI.
- Home has "Because you watched" (titles like the last one you watched) and "New on Watcher".
- The search box offers your recent searches, and on a computer or TV the titles and genres your
  words match as you type.
- Lists show grey placeholder rows while the catalogue loads, instead of a line of text.
- Smart downloads, in Download settings: the next episodes of a series you're watching download
  by themselves, and ones you finished more than a week ago are removed.
- Opening a title page tests its best copies straight away (a couple of megabytes each, less on
  mobile data), so Play starts on one known to be good. The next episode's copies are tested
  near the end of the one playing.
- Each copy gets one score from its picture, its sound language, how squeezed it is, how fast it
  came in its test, how long its host takes to answer, and whether it's a cinema recording. Auto
  and the Quality list go by it.
- The Quality list shows the copies that would play well, "Best for you" first. The rest (not
  answering, too slow here, cinema recordings, the same file from another add-on) are under
  "Show N more". Download offers do the same.
- A copy that played a film most of the way through is tried first for a week, and for the next
  episode from the same pack.
- A copy that hasn't started after 4 seconds is left for a faster tested one, before the film
  begins, instead of waiting 20 seconds.
- Torrents nobody shares aren't listed, and torrents go in order of how many share them and how
  fast they came.
- HLS streams (most add-on streams) now come through the fast lane: their segments are fetched
  several at once and a few ahead, instead of one after another. On a host that caps each
  connection, that's several times faster.
- Every film starts on 8 connections (12 on a computer) instead of 4, and a fast host is asked
  for two parts at a time. A film's start, the part after it and an MP4's index are asked for
  together, so the picture appears sooner.
- Load ahead while paused (Settings, on by default): a paused film keeps loading into its store
  on this device, up to half of it, so the film plays on without stopping. On a phone, on Wi-Fi.
- On a phone's mobile data, films load as before (4 connections, not far ahead) unless "Use full
  speed on mobile data" is on in Settings. The Quality page shows how much data the film has used.
- The same file on two or three hosts is checked against all of them at once, so they're read
  together sooner.
- Connections to a host stay open between parts, and between episodes, instead of a new one for
  each part.
- On a connection slower than the copy needs, the film waits for a few more seconds to load
  before it starts. Skipping back or ahead within what's loaded doesn't ask the host again.
- Fixed: after a skip, the lane went on fetching the rest of the film for the reader the player
  had let go.
- The Play button says what it will play once the copies are tested ("Play, 1080p, Hindi").
- The player shows how much is loaded ahead and how fast it's coming, over the timeline.
- On a computer, resting the pointer on the loaded part of the timeline shows a still from there.

Done on 10 Nov from "only the best streams, at the connection's full speed, and more UI": all of
A (best_copies.dart, streams_ahead.dart; no HDR screen detection yet, every screen counts as
SDR; Auto's moves during a film still go by speed alone), B but DASH through the lane (HLS is,
lane_hls.dart; HTTP/2 isn't possible in dart:io), and all of C (for_you.dart,
recent_searches.dart, PlaceholderRows, smart_downloads.dart, the health line, seek_preview.dart).
Not yet tried on a real film: HLS through the lane (seeking, another sound track, an encrypted
stream), a seek on a big web file, and the timeline stills.

## Planned: fullscreen, maximized and windowed bugs (asked 10 Nov)

From a read of window_bar.dart, watch_page.dart, main.dart, header.dart, tokens.dart, host.dart
and the Windows runner (window_manager 0.5.1 and screen_retriever 0.2.2 read too). Checked and
confirmed in the code: 1, 2, 3, 18.

Fullscreen and picture in picture (most serious first):
1. In fullscreen the player's top bar still moves the window, and a double-click there maximizes
   it (watch_page.dart:2578 WindowDrag): taskbar shows, the app still thinks it's fullscreen,
   leaving it restores a half-maximized window. Fix: WindowDrag does nothing in fullscreen, and in
   the player a double-click there toggles fullscreen.
2. Double-clicking the small always-on-top window (desktop PiP) sends it fullscreen and breaks
   PiP; leaving PiP from there leaves `fullscreen` stuck true (no window buttons, f does nothing).
   Fix: in PiP a double-click and f go back to the full window.
3. The session ending mid-film (sign-in needed again) leaves the window fullscreen, on top, with
   no buttons, over the sign-in screen (dispose skips leaving fullscreen while the address is
   still /watch). Fix: the shell leaves fullscreen and resets orientation when it closes.
4. PiP on a second monitor with other scaling lands off screen and comes back the wrong size
   (positions in logical units, monitor under the pointer). Fix: place PiP and save/restore the
   window in screen pixels through the runner's frame/monitor/place channel.
5. PiP from a maximized window stays maximized (can't be resized; dragging restores it huge).
   Fix: unmaximize first, maximize again after.
6. PiP can be toggled twice at once (no busy guard), restoring a tiny window. Fix: a guard.
7. The next episode drops desktop PiP back to the big window, and on Android draws the full
   controls inside the system's small window. Fix: carry PiP across episodes as fullscreen is.
8. A 1-pixel gap at the right or bottom in fullscreen at 125/150/175% and similar (rounding of
   logical to physical size). Fix: the runner sets the fullscreen bounds in pixels.
9. A window closed maximized probably opens un-maximized on Windows (ShowWindow(SW_SHOWNORMAL)
   after the posted maximize). Fix: show with SW_SHOW when zoomed, or maximize after first frame.
10. Linux never remembers the window's size or place (window_manager emits resize/move there,
    not resized/moved). Fix: listen to both, the 600 ms wait already covers it.
11. Leaving fullscreen or PiP after the monitor changed (Win+Shift+Arrow, undocked) restores to
    the wrong size or off screen. Fix: as 4, with `place`, which checks the monitor exists.
12. macOS and Linux: the system's own fullscreen (green button, shortcuts) isn't followed. Fix:
    onWindowEnterFullScreen / onWindowLeaveFullScreen set `fullscreen`.
13. Linux and macOS: PiP straight from fullscreen saves the fullscreen size (the change isn't
    finished when bounds are read). Fix: wait for the leave event.
14. macOS: the player's Back arrow sits under the traffic lights. Fix: macButtonsWidth inset.
15. A triple click toggles fullscreen twice. Fix: reset the last click after a double.

Layout at the sizes a window can be dragged to:
16. The player's bottom row overflows at the smallest window (about 40 px too wide for a series,
    worse at Display size Larger or on a phone with the volume open). Fix: drop the aspect and
    sound buttons under about 420 px (they're in the menu), or let the row scroll.
17. The two-row header's tools may overflow between about 721 and 850 px (country picker,
    search, Filter, icons, window buttons). Fix: Country moves to Settings only below about 900.
18. A TV that reports 640 x 360 (720p) gets the phone layout (phoneLayout doesn't exclude TVs).
    Fix: `!onTv &&` in phoneLayout, and TV checked first in the header.
19. The phone bar and the two-row header share one remembered height, so widening past 720 lays
    the page out under the header for a frame. Fix: key heights by layout.
20. A player opened for a title that's gone shows "not found" with no Back and no window buttons
    on a computer. Fix: show it with the header.
21. Cosmetic: a long title runs under the window buttons in the player; the maximize button
    shows the wrong icon for a frame; entering fullscreen from maximized animates twice.

Android:
22. Leaving the player from split screen or PiP can lock a tablet upright for the session
    (orientation measured from the small window). Fix: use the device's smallest width.

Small: no F11 / Alt+Enter for fullscreen; Esc in desktop PiP leaves the film instead of going
back to the full window; Esc while a fullscreen change runs is dropped; window buttons and drag
strip are under an open dialog's barrier; the sign-in screen's drag strip blocks clicks and the
wheel under it; a PiP enlarged past 600 x 400 is saved as the next start size; a resize closed
within 600 ms isn't saved; Win+Arrow snaps aren't saved; macOS doesn't remember the window;
Wayland ignores PiP placement and always-on-top (say so in the PiP button's tip there).

Tests: the fullscreen and PiP state machine with a fake window (every path in and out, double
clicks, next episode, session end), the bottom row and header at 344, 721, 850 px and each
Display size, phoneLayout on a 640 x 360 TV, and the remembered window on Linux events.

## Planned: streaming, from the sources to the picture (asked 10 Nov)

From a read of the whole path (service add-ons, app streams, tests, fast lane / HLS lane /
torrent helper, mpv, downloads) and the research report in the Watcher folder,
reports/Fast video streaming for Watcher.md. Confirmed in the code: 1.1 (subtitles wait),
3.5 (gzip asked for), 5.1 (MP4 above MKV), 6.1 (DHT and listening off). Values are starting
points from mature players (ExoPlayer, hls.js, Shaka, dash.js, aria2, libtorrent), to be
measured on Watcher.

### 1. The service (the biggest wait before anything starts)
1. Streams don't wait for subtitle add-ons or the slowest add-on: answer once the first add-on
   with streams has answered plus about 3 s; subtitles come in a second call (addons.js:36,
   881-892, ANSWER_MS 10 s).
2. Failures and timeouts cached for 2 to 5 minutes, so one dead add-on doesn't cost 10 s on
   every title (only successes are cached today, :713).
3. The seek check uses only what's already known, and checks the rest after (today up to
   2.5 s more, :944).
4. Stream answers kept at most about 10 minutes (signed links expire); a host looked up once
   per request, not twice.

### 2. Opening a copy (time to the first picture)
1. One opening request: the lane asks for the first 4 MB on its own pooled connection, and that
   answer is the check (alive, sends parts, size). No separate check and probe on throwaway
   clients; the tester's verdict passed in as known.
2. Priority at open, resume and seek: only the part the player waits for and the next, until 1
   to 2 MB have arrived, then wider; one warm connection kept free for urgent reads.
3. Prefetch where the film resumes, and the end of an MKV (its index), as an MP4's is.
4. Keep the final address after redirects for the next parts (debrid links redirect every part
   today), back to the original on 403/404.
5. Overlap: streams asked for while the engine starts, the lane's thread started when a title
   page opens, the title page asks ahead after 0.5 s, not 2.
6. Nothing else tested while a copy opens: not the opening copy itself, other tests after the
   first picture, at most about 6 checks at once.
7. mpv: hr-seek=default (not exact on every seek), network-timeout 15 to 20 s for direct
   streams.

### 3. Speed while playing
1. Mirrors weighted by measured speed: the parts near the playhead go to the fastest host, slow
   hosts get far-ahead parts only.
2. A stall watchdog: about 3 s with no progress on the part the player waits for, and the rest
   of that range is asked for in parallel on another connection or mirror; connections far
   below the median speed are cut.
3. After a seek, fetches at the old place stop and the queue refills at the new one.
4. Connections grow while the speed rises by 10 to 15 %, up to 8 a host (4 on debrid hosts,
   which ban for many), fewer on 429/503 and tried again after a minute; 2 to 8 MB parts on a
   computer, 1 to 2 MB on a phone (memory).
5. No compression asked for on range requests (autoUncompress off everywhere).
6. One cache, not two: mpv's own store in memory when the lane already keeps parts on disk
   (every byte is written twice today), and mpv's disk store, if used, kept within its limit
   (it only grows).
7. Desktop engine to mpv 0.42 (our own build, now 0.41): its HTTP backend has connection reuse,
   retries, HTTP/2 and HTTP/3 for copies played directly.
8. Phones: Cronet (HTTP/2 and 3, QUIC) for the lane on Android if it works from the lane's
   thread; a test build first.

### 4. HLS and DASH
1. The lane offers the player one variant (chosen by speed and screen) and its sound track,
   not every list, so mpv starts in about a second instead of probing each rendition.
2. First segments fetched before the player asks; 30 to 60 s kept ready, 2 to 4 at once a host;
   the lane retries failed segments (ffmpeg's own retry is off by default).
3. Quality inside a stream: the lane steps a variant up or down (speed averaged fast and slow,
   up only at 0.7 of the speed with 10 s loaded, never down with 25 s loaded, 8 s apart).
4. DASH through the lane by turning it into an HLS list of the same fMP4 segments (ffmpeg's
   DASH reader opens a connection per segment, reads one Period and no sidx).

### 5. Choosing copies
1. The browser-playability flag out of the order (streams.dart:234): today any MP4 sorts above a
   1080p or 4K MKV.
2. The connection's speed kept per network (each Wi-Fi, mobile), fading with age, and lowered
   when the lane runs flat out; today it only goes up and follows you to a slow network.
3. A speed test that hit its byte limit counts as "at least this", never as slow; its first
   300 ms left out; its size from what the copy needs.
4. Race the top 2 to 3 copies 250 ms apart with a small read when Play is pressed and nothing is
   tested yet; the first good one plays.
5. Changing host stays rare: never with 25 s or more loaded, at least a minute or two on a copy,
   a 1.3 times margin, longer waits after each move away (2, 5, 15 minutes).
6. An expired link (403/410 mid-film) asked for again and matched to the same file, rather than
   skipped.
7. A computer without hardware decoding for 4K AV1/HEVC ranks those copies lower.

### 6. Torrents
1. Peers: a default list of good trackers added to every magnet; DHT and a listening port (with
   UPnP) when you say yes (still waiting on that); magnets with only dht: sources then get their
   metadata.
2. Time limits in the helper (no metadata in 30 to 45 s, no peers in about 30 s), and a
   magnet's metadata fetched once, not again after the peer check.
3. Streaming order (librqbit patches): the first and last 2 MB first; a read-ahead sized by the
   film's bitrate (30 to 60 s, not a fixed 32 MB, which is seconds of a 4K film); the pieces
   just past the playhead asked of the fastest peers, and of another if slow;
   max_request_window about 32; the fix for losing pieces on pause (rqbit #735).
4. Start once the start and end are in and it arrives at 1.2 to 1.5 times the bitrate.
5. Faster code on phones (opt-level 3 for hashing and TLS); the right Content-Type per file.

### 7. Every kind of input
Web files (direct or through the lane); debrid links (a few connections, deep read-ahead,
re-asked when expired); HLS and DASH (through the lane, as 4); torrents (helper, as 6); YouTube
trailers (opened in YouTube or the browser, as yt-dlp keeps breaking); archives (stored RAR/ZIP
through mpv's archive://; compressed ones need downloading first); Usenet (an add-on's own
streaming server, played as a web file); live streams (direct, no prefetch, nothing kept past
the live edge); local files and downloads (direct; content:// on Android through fd://);
external links and DRM (shown as "open in browser", or not offered). An add-on's proxyHeaders
always sent; notWebReady never means converting.

### 8. Downloads
One kept-open connection per job for HLS/DASH segments (a new TLS connection per segment
today); web files from a shared queue of 8 to 16 MB parts, so no slow part holds up the end;
writes gathered to about 1 MB.

### 9. Health and phones
1. Track the time to the first picture, stalls (count and share of watch time), loaded ahead,
   and speed against what the copy needs; feed each film's results into the host memory.
2. A small traffic light in the controls, by the health line.
3. Android: metered or not, and the downlink estimate, from the system rather than only
   "Wi-Fi"; the Wi-Fi low-latency lock only while a film plays; 1 GB TV boxes keep media
   buffers small (15 to 25 MB); mediacodec-copy where 10-bit matters (plain mediacodec cuts it
   to 8-bit).
4. Timeline stills read only what's fetched, without fetching ahead around every point.

Order: 1 (service) and 5.1 (MKV order) first, as they're small and the biggest wins; then 2.1,
2.2, 3.2, 3.3, 4.1-4.2, 5.2, 6.1-6.2; then the rest. Each measured before and after with the
local test hosts (capped connections, slow first byte, mirrors, HLS) and on real films.

## Done on 10 Nov: the service part of streaming (1.1 to 1.4)

Needs a service deploy (server/deploy/deploy.ps1) before it takes effect; the app works with the
old service and the new one either way. Changelog lines:
- The list of copies comes sooner: it no longer waits for subtitle add-ons, or for a slow add-on
  once another has found copies (about 3 seconds after the first).
- Subtitles from add-ons arrive on their own, a moment after the list, and go on by themselves
  if the film is already playing.
- An add-on that's down is skipped for a few minutes for that title, instead of costing up to
  10 seconds each time.
- The check for copies that can't skip ahead no longer holds up the list; it runs after, and
  sorts them last from the next look on.
- Stream lists are kept for at most 10 minutes, so expired links aren't handed out.
- 3.7: the desktop engine is mpv 0.42 on Windows and Linux, with its curl network backend
  (HTTP/2, kept connections, retries); the Mac recipe is on 0.42 without curl for now.

## Done on 10 Nov: fullscreen, maximized and windowed fixes (1 to 22 and the small ones)

Changelog lines:
- In fullscreen the player's top bar no longer moves the window; a double click there goes in
  and out of fullscreen, as on the picture.
- In the small picture-in-picture window, a double click, f or Esc goes back to the full window,
  and the next episode stays in it, on Android too.
- Signing in again mid-film brings back the whole window, with its buttons.
- Picture in picture lands in the corner of the screen the window is on, at the right size on
  any scaling, also from a maximized window, and comes back maximized.
- Fullscreen covers the screen with no gap at 125%, 150% or 175% scaling, and no longer
  animates twice from a maximized window.
- A window closed maximized opens maximized. Linux and macOS remember the window too, and
  Windows remembers a window snapped with Win and an arrow, or closed straight after a resize.
- Leaving fullscreen or picture in picture after the monitors changed puts the window on a
  screen that's there.
- macOS and Linux follow the system's own fullscreen; Back sits clear of a Mac's buttons.
- Three quick clicks no longer go fullscreen and straight back.
- The player's buttons fit at every window size and display size; the ones also in the menu
  give way first.
- The header no longer crowds between 721 and 900 px: Country is in Settings there.
- A 720p TV gets the TV's pages, not a phone's.
- A tablet is no longer held upright after leaving a film from split screen or the small window.
- A film that's gone shows "not found" with the header and the window's buttons.
- F11 and Alt+Enter go fullscreen; Esc pressed while it changes isn't lost.
- The window's buttons stay in reach over a dialog, and the sign-in page's top edge no longer
  blocks clicks or the wheel.
- On Wayland, the picture-in-picture button says the system keeps the window where it is.

## Done on 10 Nov: torrents (6.1 to 6.5)

Changelog lines:
- Every torrent and magnet gets a built-in list of 14 public trackers, so magnets with few
  trackers, or only DHT, still find peers and their description. DHT and a listening port stay
  off, one switch in the helper (OPEN_TO_NETWORK) when you decide.
- The helper gives up on a torrent's description after 40 s and on starting it after 15 s, keeps
  descriptions for 30 minutes so a peek and the open after it fetch one once, and lets go of a
  torrent the app stopped waiting for.
- Streaming (our copy of librqbit 9.1.0 in torrent/vendor): the pieces at the playhead first,
  then the film's first and last 2 MB, then 45 s of the film ahead (32 to 256 MB by its bitrate,
  64 MB when its length isn't known); a slow peer loses a piece at the playhead after twice
  another peer's piece time; 32 requests a peer for a film that plays; pieces kept on pause.
- /health says whether both ends are here and whether the film can start (1.3 times its
  bitrate); TorrentWatch.untilReady waits for that, at most 20 s. Needs a call in watch_page.
- Films are served as their own type (MKV, WebM, MP4...); phones build hashing and TLS for
  speed (the android profile).

## Done on 10 Nov: opening, choosing copies, every kind of input, health (2.5-2.7, 3.6, 5, 7, 9.1-9.3)

Changelog lines:
- Play starts sooner: the list is asked for while the player starts, a title page asks ahead
  after half a second (not 2), and the fast lane's thread starts with it.
- Nothing is speed-tested while a film opens; tests wait for the first picture, and at most 6
  copies are checked at once. A copy already known to answer opens without another check.
- When nothing is known yet, Play asks the best 2 or 3 copies a quarter second apart and plays
  the first to answer well (2 on metered data).
- An MP4 no longer sorts above a sharper MKV just because a browser could play it.
- The speed is kept per network (each Wi-Fi, mobile data), fades as it ages, and goes down
  when the fast lane runs flat out. A test that hit its byte limit at once counts as "at least
  this", its first 300 ms are left out, and each test reads what the copy needs.
- Moving to another copy stays rare: never with 25 s loaded, at least 90 s on a copy, a copy
  1.3 times as fast, and waits of 2, 5, then 15 minutes after each move.
- A link that expires mid-film (403/410) is asked for again and the same file plays on.
- A computer that decoded 4K HEVC or AV1 without its graphics ranks those copies lower.
- Every kind of input is told apart: web files, HLS/DASH, torrents, live streams (played
  directly, from the live edge), files on this device, stored RAR/ZIP (through mpv's
  archive://, when the engine has it), YouTube and web links (Open in browser), and protected
  (DRM) or Usenet streams, which aren't offered. An add-on's proxyHeaders are always sent.
- The player's settings: one store (in memory when the fast lane already keeps parts on disk;
  on disk only for a direct copy that fits), sized per device (512 MB on a computer, 96 MB on
  a phone, 64 MB on a TV, 24 MB on a 1 GB box), a 20 s timeout (30 on phones), retries on 429
  and 5xx but never on 403/404, near-keyframe skips, ten-bit copies decoded with
  mediacodec-copy on phones.
- A small light by the health line: green, amber, red. The time to the first picture and the
  stops to load go into each host's record, and rank its copies next time.
- Android tells the app whether the network is metered and its speed estimate.
- Downloads keep their connections open: an HLS or DASH download reuses a few connections for
  every piece instead of opening one (and a TLS handshake) per piece. Measured on a local host
  with 60 ms per new connection, 150 pieces: 151 connections and 3.1 to 9.8 s before, 4
  connections and 0.6 to 1.1 s now.
- A web file comes in parts of 8 to 16 MB, taken in turn by its connections (boost); when none
  are left, an idle connection takes the back half of the slowest part, so one slow connection
  no longer holds up the end. 48 MB with one connection at 1 MB/s (others 6 MB/s): 12.0 s
  before, 3.1 s now; with its first 12 MB slow: 12.0 s before, 4.8 s now.
- Downloads ask for nothing compressed, write in about 1 MB at a time, keep the film open from
  one part to the next, and join finished parts in the saved list. The list keeps its format,
  so a download started before carries on after the update (tested), and the other way round.
- Films start sooner through the fast lane: its first request for the film is also the check
  (is the copy there, does it send parts, how big), on a connection kept open for the host, so
  there's no separate check first. On a host that takes 300 ms to answer: first picture data
  after about 0.38 s, was 0.69 s.
- While a film opens, resumes or after a skip, the lane fetches only the part you're waiting on
  and the next until the first 1.5 MB are in. Where a film resumes, and an MKV's index (as an
  MP4's), are fetched with its start.
- A host that redirects every part (debrid links) is asked directly after the first part, and
  goes back to the original link if that address expires: 1 redirect for a film, was one per
  part.
- Mirrors are used by speed: the parts you need soonest come from the fastest host, a slow one
  only gets parts far ahead. Fast and slow mirror together: 96 MB in about 5 s, was 24 s.
- A part that goes quiet for 3 seconds is asked of another connection (or mirror), and one far
  slower than the others is replaced: 48 MB with a 25 s stall in about 5 s, was 21 s.
- After a skip, what was being fetched at the old place stops.
- Connections per host start at 4 and grow while each helps by a tenth or more, up to 8 (3
  plus one kept free on debrid hosts); fewer after a 429/503, tried again a minute later. A
  host refusing more than 4: 64 MB in about 10 s with 2 refusals, was 20 s with 28. Parts are
  2 MB on phones (memory), 4 MB on computers.
- Nothing compressed is asked for, by the lane or the copy checks.
- HLS: the player is offered one picture (for your connection and screen) and one sound track
  (in your language), so it opens without trying every one: first picture segment after about
  2.2 s, was 4.8 s (7.5 s directly), on a stream with 4 pictures and 5 sound tracks. Segments
  are fetched 30 to 60 s ahead, up to 4 at once a host, and a failed one is tried again.
- HLS: the lane steps to a sharper or softer picture as the speed allows, where the pictures
  line up (MPEG-TS with the same streams, no keys).
- DASH now goes through the lane too, turned into the same kind of list: 8 segments of picture
  and sound in 0.48 s, was 1.43 s directly. Streams of several parts (Periods) and ones kept as
  one file (sidx) play whole. Protected or live DASH still plays directly.
- Timeline stills read only what's already loaded: nothing is fetched around the points you
  hover (was 172 MB in one test).
- Not done: Cronet (HTTP/2 and 3) for the lane on Android (3.8). It needs the cronet_http
  package, a different client API than the lane's, and testing on a phone that its native
  library runs on the lane's own thread; left for a test build.

## Done on 10 Nov: what was left (Cronet, HTTP/3, the Mac's curl, HDR, files from other apps, Data Saver), and more asked for
- Android: the fast lane's requests go through Cronet (Play Services' copy, nothing added to
  the app) on its own thread, with HTTP/2 and HTTP/3 where a host offers them; a host answering
  in HTTP/1.1 goes back to dart:io, and so does everything on a device without Play Services.
  Proven on an emulator (HTTP/3 to a Cloudflare host, and the fallback), not yet on a phone.
  Off with --dart-define=laneCronet=false; no Settings switch yet.
- Windows and Linux engines: curl with HTTP/3 (ngtcp2, nghttp3; OpenSSL 3.5 on Windows, still
  trusting the Windows store; GnuTLS on Linux). A copy played straight from an https host tries
  HTTP/3 first, then HTTP/2 or 1.1. Windows libmpv about 5 MB bigger.
- macOS engine script: curl with OpenSSL, HTTP/2 and HTTP/3, and its licences. Not run yet.
- HDR: Android and Windows say whether the screen shows HDR; on one that doesn't (or hasn't
  said), HDR copies rank lower. Linux and macOS count as not HDR. No HDR passthrough
  (media_kit's texture is ordinary colour).
- Android: video files open from file managers and other apps (fd://, the file kept open by the
  app); the place is kept on the device by name and size. Watcher is now one activity
  (singleTask), so Back from such a film goes to Home.
- Android Data Saver: no asking ahead, 32 MB ahead at most, 720p aimed for, smaller tests, no
  smart downloads or updates by themselves; a line in Settings says so.
- Search results show as posters until rows are chosen.
- Closing on Windows: the window goes at once and a film stops; the account is still sent what
  changed, and anything still shutting down after 3 s is cut short. Opening Watcher while one is
  closing waits for it instead of doing nothing.
- Test: the timeline stills test's points moved past where the lane's own reading ahead gets.

Changelog lines:
- Closing Watcher is instant.
- Search results show as posters (rows are a click away, and remembered).
- On Android, films stream over HTTP/2 and HTTP/3 where the host offers them, which holds up
  better on weak mobile connections.
- On computers, films played straight from a host can use HTTP/3.
- You can open video files from your file manager or other apps with Watcher on Android, and it
  remembers where you left off.
- Android's Data Saver is respected: films load only a little ahead, smaller copies come first,
  and nothing downloads on its own.
- On screens that don't show HDR, Watcher picks ordinary copies over HDR ones, so colours don't
  look washed out.

## 1.0.17 (packaged 11 Nov, after 1.0.16 was published): this and everything below it

- Skip intro, Skip recap and Next episode grow with the window (1.5 times at 1920 by 1080, twice
  at 2560 by 1440), so they're easy to see on a big monitor.
- Picture in picture is now a mini player: the film shrinks into a corner of Watcher and keeps
  playing while you browse, search and open other pages. Drag it to any corner; tap it to go
  back to full. The old whole-window small mode is in the player's menu as "Small window on top
  of other apps". Not on TVs.
- C turns subtitles on in English (or the language you last chose), not just the first on offer.
- Skip intro and Next episode no longer start their time over when the controls show or hide, or
  the menu opens.
- Subtitles list English first, then your own files, then the rest A to Z.
- The Quality page's heading shows the speed only, and "Quality" stays on one line.
- Copies are looked for in Hindi first, then English; anime in Japanese first, then Hindi, then
  English. The same order picks the sound track inside a film, in downloads of HLS and DASH, and
  the language on the Play button. A sound track picked while a series plays still comes first
  for that series. (Fixes the Hindi preference never matching once a track had been picked.)
- Windows: in fullscreen, the taskbar no longer stays over the film after the Start menu (the
  window is marked fullscreen for the taskbar).
- Phones (Android): Downloads' settings have Change folder, with Android's own folder picker:
  the phone's storage or an SD card. Download (and folders in it) works at once from Android 11;
  anywhere else Watcher first explains, then Android asks for storage access ("All files access"
  from Android 11, the storage permission before). A cloud's folder is refused with why. "Use
  Watcher's storage" goes back. New downloads go to the folder, ones already saved stay put, and
  finished films show in gallery and file apps. Not on TVs. (Built as plain paths with storage
  access, rather than the folder-provider file descriptors first planned: the downloads keep
  writing parts in place, with nothing moved after.) Untested on a real phone.
- Torrents also find peers through the DHT, as a read-only node (BEP 43): it asks, and is never
  asked, so only answers arrive and Windows has nothing to ask about. No listening port, no
  router port, no local discovery, nothing kept. On 11 Nov it found 16 to 19 peers for a thin
  torrent where trackers alone found 14 (24 before it was read-only).
- A torrent peer that drops is tried again within 2 minutes, not after up to an hour, so a long
  film or download keeps its peers.
- A torrent download that goes quiet says "Waiting for peers, N connected" and waits, rather
  than failing with "The host stopped answering" after a few minutes.
- Deep dive, 11 Nov (six read-only reviews, then fixes). Done so far:
  - Service: the 3-second wait for slower add-ons starts only once an add-on has sent something
    playable (links or unreviewed torrents no longer cut the others short), and asking afresh
    keeps that wait instead of waiting up to 10 s for every add-on. Needs a service deploy.
  - Copies tested before Play aren't tested once Play has taken the list, so they don't share
    the connection with the opening film; a phone learns what it decodes at start.
  - A host that doesn't answer at all in the lane's time is skipped at once, not handed to the
    player for another 20-30 s. The quick read at Play records its speed, so a slow start can
    move to a faster copy. A first byte over 3 s weighs more in choosing a copy.
  - OK on a remote during "Next episode starts in" or "Still watching?" plays the next episode
    (it restarted the finished one); Back stays.
  - A new device's first session syncs with the account (it never did until the next start);
    signing out waits a few seconds for the last changes; signing in clears "offline".
  - "Try again" on a failed catalogue load works; a search with a typo no longer freezes the
    page; folder shelves and My list don't decode the catalogue's folders on every redraw.
  - Volume swipes and pinch-zoom save the player's settings once they settle, not at every step.
  - A slow network no longer holds the app on its logo at start: after 4 s it opens (offline
    until the renewal answers). Settings' catalogue check waits for an open film to close.
  - Fast lane: after a seek each part near the player has its own connection (16 MB in 2.0 s,
    was 3.4 s); narrowing only for a fresh reader; pairing parts on Android too (+20% simulated
    with a slow first byte); a stalled connection is cut at once and frees its slot; what a host
    took (connections, speed) carries to the next film from it for 10 minutes (debrid stays 3).
  - HLS/DASH: quality steps up while mpv reads ahead (it never did: stuck on the lowest picture);
    resuming fetches mpv's first two segments ahead and nothing twice (2.9 s, was 4.2 s);
    segments aren't thrown away on a pause; DASH reads only the played tracks' indexes; subtitle
    lists don't hold up the start; lists that can't step start at half the speed. mpv: curl
    connect timeout 10 s, the right cache-unlink option, 120 s network timeout for torrents.
  - Torrents: librqbit's own request window (12.4 MB/s from a peer 150 ms away, was 3.1); a
    stolen piece fetches only its missing chunks and only by a peer that would finish sooner,
    and the old holder stops asking for it; the start gate judges speed over 5 s; a peek counts
    seeders and keeps the torrent 2 minutes for Play; 4 s connect timeout; /open takes the
    resume point (first byte there at once, was 1.8 s); the timeline preview leaves torrents.
  - Downloads: a resolver link is resolved once, not per part (28.5 MB/s, was 20.9); debrid
    hosts at most 3 connections across all downloads; 429/503 waits (Retry-After) instead of
    failing; a failing part goes to another connection; failed downloads try again after 1, 5
    and 15 min; Content-Range total and If-Range checked, and only flushed bytes counted;
    a peerless torrent gives its slot up after 10 min; HLS/DASH pieces 6-12 at once (boost 1:
    4.7 s, was 20.1 s) and a DASH single-file track in parts (4.0 s, was 14.2 s); smart downloads
    run while others download and resume a failed episode rather than starting it over; the
    phone's wake lock is taken again after 6 h, and Android 15's time limit pauses downloads
    with a reason.

## Done on 11 Nov: the bigger changes the deep dive found (in 1.0.17)
- Fast lane: the part the player waits for after a seek or open comes over several connections
  at once, nearest first (first 2 MB in 0.14 s, was 0.69 s, at 3 MB/s a connection); not on
  hosts that cap the total; debrid stays at 3.
- Torrents: a peer takes on the piece the player needs between chunks of the one it's on, so a
  seek doesn't wait for that piece (first byte after a seek 3.1 s, was 4.3 s, 4 MiB pieces).
- HLS: live streams go through the lane, one picture from the live edge (start 0.35 s, was
  1.1-1.8 s); the lane unlocks AES-128 itself (pointycastle), so those streams step quality.
- Downloads: HLS and DASH pieces are joined as they arrive (the wait after the last piece
  ~15 ms, was 1.3-1.9 s; disk about one copy of the film, was two).

## Planned next
- Android: read ahead over several dart:io connections beside Cronet on HTTP/2 or 3 hosts that
  limit each connection. Left out of 1.0.17: a guess that can only be measured on a phone.
- Torrents: the remaining wait on a seek is the peer's queue of requests already sent (~1 s at
  2 MB/s); cancelling them would waste some data. A decision, not built.

## Planned: films start within 1-2 s of Play, and the deep dive of 12 Nov
Six read-only reviews (player, streaming, downloads and Android, torrent helper, app and service,
upgrades) and a timing of the path from Play to the first picture. Top items checked against the
code before going in here. Order is the order to build in.

### Start within 1-2 s
Today, measured and estimated: about 1.7-2.5 s when the title page was open long enough and the
copy was tested; 3-6 s on a quick Play; more on a resume; torrents 4-5 s warm, 6-10 s cold, magnets
10-40 s. Opening a copy the lane had already warmed took 48 ms, against 1.3 s cold (measured with
the fake host at about 50 Mbit and 120 ms). The aim: 0.6-1.2 s for a tested HTTP copy, under 2 s
for a quick Play, about 2 s for a warmed torrent.
- S10. Measure what's felt first: from the Play press to the first frame drawn (not to the length
  being known), shown in Info. Needed to prove the rest. S.
- S1. Warm the start copy on the title page: once the copies are tested, Lane.open the one Play
  would start (with the resume point), and for HLS/DASH wrapHls; discard it when the page closes or
  after 3 min. The player already reuses a warmed copy. Not on metered networks or Data Saver;
  debrid at most its 3 connections. Saves 1.0-1.3 s (measured). M.
- S2. Resume on a keyframe: hr-seek=no for the opening seek, back to default once started. Saves
  0.3-3 s on resumes; starts a few seconds before the saved place. S.
- S3. Don't wait for engine.start() (about 40 settings, and Android's video surface) before ranking
  and opening the lane: do them side by side, the HDR check too. Saves 0.1-0.5 s. S.
- S4. Shorter wait for the list: the service's grace for slower add-ons 3 s to 1 s once a playable
  copy is in; the title page asks after 200 ms, not 500, and on a poster's focus or hover after a
  short pause. Saves 1-2.5 s on a quick Play. S (needs a service deploy).
- S5. Race at Play through the lane's own connections (Lane.open the top two or three, discard the
  losers), so the winner's connection and first part are used, not fetched again. 0.2-0.6 s. M.
- S6. Faster opening of HLS, .ts and .avi: demuxer-lavf-analyzeduration=1, probesize 1 MB, falling
  back to the defaults when a track is missing. 0.2-0.8 s on those; MP4 and MKV already skip it. S.
- S7. Torrents: the start gate takes the ends plus 10-15 s of film, or a 1 s speed reading, not 3 s
  of steady speed; the app reads it every 250 ms, not every second. Saves 2-3 s. S.
- S8. Torrents: the peek of the top torrent on the title page fetches both ends and the resume
  span and keeps its peers while the page is open (Wi-Fi only). Saves 1-3 s. M.
- S9. cache-pause-wait 6 s to 3 s on slow lines. Saves about 3 s there; more pauses later. S.
- Limits: a Play pressed before the list has come can't beat the slowest useful add-on (1-3 s)
  plus the file. A line slower than the film must buffer. A cold torrent, a magnet still looking
  for its description, or few seeders won't reach 2 s.

### Bugs, most serious first
Torrent helper
- B1. The helper deadlocks with 8 film connections open (one download at Boost 8, or two at 4):
  each /film read holds one of librqbit's 8 blocking permits, and writing pieces needs one too.
  Set runtime_worker_threads to 64 and cap /film streams below it. Confirmed. S.
- B2. A film keeps downloading (and uploading) after the player closes or moves to another kind
  of copy, until the next torrent opens. Add /stop and call it from the player. M.
- B3. Pausing a torrent download, or Wi-Fi going with "Only on Wi-Fi", doesn't stop the torrent. M.
- B4. A passing /open failure (slow description, timeout) fails a torrent download for good. S.
- B5. Downloading and watching at once: each download connection counts as a playhead and takes
  urgent pieces. Mark download reads as background. M.
- B6. Two torrents with the same file name share one path (no sub_folder by hash). S.
- Smaller: speed judged on the whole torrent when two files are wanted; approved sites fixed when
  the helper starts; stale addresses after a helper restart; a second peek reads "nobody"; a
  piece asked twice; magnets with dn= refused; trackers told port 4240.

Streaming
- B7. A DASH track with no index becomes one segment the size of the film, and the lane sets
  aside that much memory (1-3 GB): a phone runs out. Play such tracks directly. S.
- B8. An HLS segment answering 403/404 is retried in a tight loop (an expired CDN token hammers
  the host). Back off, and don't restart a failed segment until the player asks. S.
- B9. A segment of a stepped-to picture that fails reaches mpv as an error; fall back to the
  offered picture and stop stepping to the broken one. S.
- B10. The speed reading compares bytes with a count of parts, so the line's speed is never
  lowered while playing through the lane (Auto keeps picking too heavy a copy). Confirmed. S.
- B11. Auto's step up reads demuxer-cache-duration directly (0 on some copies, so it never steps
  up); use readAhead. Confirmed. S.
- B12. A speed of 0 keeps the last good reading, so a rescue picks a copy only a little lighter. S.
- B13. A timed-out request isn't aborted and holds its connection; getUrl has no timeout. S.
- B14. A 403 (expired link) is taken as "too many connections" and remembered for 10 minutes. S.
- B15. A part is asked again 3 s after starting even before its first byte could come (slow hosts
  take 12 s to seek). Wait for the first byte. S.
- Smaller: the debrid cap is per film, not per account; HLS stops stepping up with a full buffer;
  the HLS picture chosen by the screen's height, not its short side; AES segments can double
  memory; parts waiting for a slow SD card pile up; stepping switched off by a short first
  sample; warming counted in the speed; a wrong size skips the test; the resume part guessed
  from the catalogue's running time.

Player
- B16. With the menu opened by mouse, the keyboard goes to the menu: Space opens a row, arrows
  don't seek, F/M/C do nothing until it closes. Move focus in only when opened by a key. S.
- B17. Space (or Play) during "Next episode starts in" restarts the finished episode; route it to
  the next episode, as Enter does. Same in the mini player. S.
- B18. Pausing once on a copy that can't skip ahead saves the pause point over the real resume
  point (40:00 becomes 1:00). S.
- B19. Dragging the timeline or volume with a mouse hides the controls after 2 s, ending the
  drag. S.
- B20. C pressed before any subtitles arrived does nothing when they come before the film starts
  or are inside the file; check again on start and when the tracks come. S.
- B21. Timeline stills show only while paused (the 180 ms timer restarts with each position). S.
- B22. Tapping the copy already playing in Quality reloads it. S.
- B23. Seeking back during "Next episode starts in" doesn't cancel it; Android's Back there leaves
  the player rather than staying. S.
- B24. The sleep timer stays shown after it fires and is lost at the next episode. S.
- Smaller: subtitles picked before the file's tracks are known; the next episode resets a swiped
  brightness on Android; a subtitle landing during a copy switch may not show; "Still watching?"
  missing in the mini player; setState after dispose in onStarted; Cmd/Ctrl+letter also acts on
  the letter; the system media position stale after a seek.

Downloads and Android
- B25. Auto-retry doesn't run in the background (the service stops while a retry waits; Android
  12+ won't start it again from the background). Count waiting retries as waiting. S.
- B26. Retries are forgotten on restart, while the message still says "Trying again in 5 min". S.
- B27. Android 15's six-hour pause undoes itself (retries and smart downloads restart). S.
- B28. Waiting for Wi-Fi uses up the six hours. Stop the service while nothing moves. M.
- B29. A download paused during its last step is finished but marked paused, and Resume downloads
  it all again over the finished file. S.
- B30. Possible crash: the service stopped before startForeground when Android refuses it. S.
- Smaller: "Keep the file" on a phone leaves a film no app can reach; SD card folders before
  Android 11 can't work; an odd negative speed after a restart; DASH one-file tracks sit at 0%;
  the pause reason lost on restart; the gallery scan goes by the current folder and includes the
  .sound file; HLS resume from zero on hosts with tokens in the path; If-Range on load-balanced
  hosts; a finished .tmp piece stuck on 416; an encrypted range piece takes the whole file;
  Downloads subfolders going to the root; the best HLS picture not checked against the phone's
  decoders; an encrypted init segment saved encrypted; some phone settings restart the app
  (configChanges); the update copied on the main thread; malformed playlists give the wrong
  message; a metered hotspot counts as Wi-Fi.

App and service
- B31. Anyone who knows a friend's username can keep them from signing in (the per-name count is
  checked before the password). Key it by name and address, or let a right password through.
  Confirmed. S.
- B32. A lost renewal reply signs the device out after 2 minutes and alerts the admin; any
  non-5xx answer to /v1/renew (a proxy's 403, a deploy's 404) throws the sign-in away. S.
- B33. A refused renewal mid-session doesn't go back to sign-in for up to 8 minutes. S.
- B34. A bad new catalogue file can leave every page broken with no way back; check it before use
  and drop it if it won't open at start. M.
- B35. Switching accounts on a device while the first one's changes are unsent loses them. M.
- B36. Every progress save (every 5 s) makes the open page redo search, filters and shelves and
  writes the store on the screen's thread: stutter while browsing beside the mini player. M.
- Smaller: one long series stalls skip times for everyone (and repeats every 14 days); fresh=1 has
  no limit of its own; a pending search pulls you off a title just opened; reopening Watcher just
  after closing can do nothing; a failed refresh hides an add-on's good cached answer; the sign-in
  gate redraws for each catalogue chunk; a self-update quits without the closing save; a broken
  saved poster stays blank; sync is last-writer-wins.

### Upgrades
- U1. Node base image 24.22.2 to 24.22.3 (16 CVEs, HTTP/TLS). With the next service deploy. S.
- U2. media_kit fixes merged but not released: #1440 (Linux frame stalls), #1446 (leaks). Take
  them by git ref if anyone uses Linux. S.
- U3. FFmpeg: pin release/9.0 at the next engine rebuild (HLS byte-range, a DXVA2 race on Windows,
  an AAC crash). S.
- U4. Cargo minor updates (21, newer root certificates) at the next helper build. S.
- U5. Android's engine is media_kit's 2023 build (FFmpeg 6.0, old mbedTLS): build our own (F128).
  L.
- Later: Flutter 3.50 with window_manager 0.7 (wait for 3.50.1); mpv's D3D11 path for HDR on
  Windows (L).
- Features worth having: subtitles saved with downloads (M); refresh-rate matching on Android TV
  (S-M); a sound delay setting (S); two subtitle languages at once (S); night mode or voice boost
  (S); Android TV's Continue watching row (S-M); downloads that finish in the background on
  Android 14+ (M).

## Planned: phones (asked 12 Nov)
Phones take almost a minute to start a film. Cause found in the code (not yet seen on a phone):
on Android the lane's requests go through Cronet (new in 1.0.17, tested only on an emulator),
while the copy tests before Play go through dart:io. Where Cronet hangs rather than failing (QUIC
let through but stalled, as on some mobile networks), the lane's first request for a copy waits
its full 10 s, the player takes the host for dead ("The host isn't answering") and moves to the
next copy, and the same happens again: five or six copies, about a minute. The fallback to
dart:io only ran on an error, never on silence. Fixed (see "Waiting for the next release").
- P1. Check on a phone: Info's network line says "cronet stalled" or "cronet off: no answer from
  any host" where this was the cause. If a phone still takes long with that fixed, its logcat
  (watcher-lane lines) from Play to the first frame, with S10's timer.
- P2, P3 (a Cronet switch; testing through the lane's network): not needed now that Cronet is
  off by default and every device uses dart:io for both.
- P4. No fullscreen button on phones (it turns the phone upright, and that path has bugs), and
  double-tap and F do nothing there. A phone turns sideways the moment a film plays (first open,
  the next episode, back from the mini player, back from the system's small window), whatever
  its rotation lock says, and upright again when the player closes or shrinks to the mini
  player. Tablets and TVs keep the button and turn freely. Today the first open already turns
  sideways; the button and the next episode's "as the screen was" go. S.
- P5. The player's menu on a phone only as wide as it needs: today it takes the whole screen's
  width, which sideways is most of the screen. 360 at most (the screen's width when narrower),
  at the right edge, still rising from the bottom. S.

## Planned: subtitle syncer (asked 12 Nov)
Each subtitle offered is compared with when people actually speak in the film, the best one
chosen, and its times moved to match. Most subtitles are off by a fixed delay (another cut,
another release), some run at another frame rate (23.976 against 25: drifts by 4%), and some have
a cut in the middle (an extra scene, ad breaks).
- Speech from the film:
  - What has already played is listened to for free: an mpv audio filter (lavfi astats or a
    voice band filter) gives the loudness of speech every 10 ms, read through af-metadata.
  - To sync before or soon after the start, a second engine with no picture and no sound out
    decodes the sound of a few stretches across the film (six of 90 s, about 6% of the film's
    bytes through the lane, Wi-Fi only on phones), to 16 kHz mono.
  - No speech recogniser and no voice model: dialogue is found as spikes in the sound. The
    sound is narrowed to the voice band (about 300-3400 Hz), its loudness taken every 10 ms,
    and a stretch counts as speech where it rises clearly above the film's own background
    level for that minute (so music and effects under it don't count). Plain Dart.
- From each subtitle: where it says someone speaks (its cues).
- The comparison: slide the subtitle's timeline over the speech timeline and score the overlap
  for every delay at once (FFT cross-correlation, as ffsubsync does), at the usual frame-rate
  ratios too. For a cut in the middle, split into pieces and align each (alass's method; alass
  itself is GPL, so our own version). Every offered subtitle in the viewer's language is scored,
  and the best-scoring one wins, not the add-on's first.
- Applied: a fixed delay through mpv's sub-delay; a frame rate or cuts by rewriting the cue
  times before the subtitle is added. Shown as "Subtitles synced, moved 2.3 s later" with Undo,
  and in the subtitle menu a Sync now row and the ± delay by hand (also missing today).
- Kept per film and subtitle on the device, so it's done once. Shared through the service later
  (needs the VPS go-ahead).
- Size: M-L.

## Planned: C shows subtitles at once (asked 12 Nov)
Why it's slow now: the first C of a film starts the work. A subtitle from an add-on is downloaded
from the service then (a second or more on a slow line). A track inside the file makes mpv read the
film again from where it is (a refresh seek over the network). After either, a line shows only at
the next spoken line.
- Keep the likely subtitle ready, hidden: once the film plays and the list is known, the one C
  would pick (subtitlesToTurnOn: the last language, then English, then the first) is put in the
  player straight away, not drawn (chosen stays null; the drawing is already gated on it). C then
  only starts drawing: no download, no re-read, and the line being spoken shows at once, as the
  player already has it.
- Add-on subtitles: download the likely one as soon as the list arrives (one small file, about
  50-150 KB; not under Data Saver until C), and add it with mpv's sub-add as a track, so C is a
  switch of tracks from a file on this device.
- Track inside the file: select it as the copy opens (before the first picture, when it costs no
  re-read), drawn only after C. Moving to another copy re-picks it there, as restoreSubtitles does.
- Off then on keeps working as now (only the drawing changes).
- Always, as a hidden track costs almost nothing. Under Data Saver an add-on's file is fetched
  only on C, which then says "Loading subtitles".
- Tests: C after the list arrives draws on the next frame (no fetch); the film isn't re-read on C
  (no seek sent); a copy switch keeps the hidden track ready.
- Effort: about half a day. Untested parts: a real slow line, TV remote's subtitle key.

## Planned: a smaller phone app, and a lighter, faster app (asked 12 Nov)
Nothing a viewer can do or see changes. Measured on a release build with our own engine:
the universal APK carries three sets of libraries (arm64, 32-bit ARM, x86_64); one phone uses
one. For an arm64 phone: engine (libmpv) 10.9 MB in the APK (23.1 unpacked), Flutter 5.5
(11.8), torrent helper 4.2 (10.3), the app's code 3.8 (9.4), SQLite 0.9, the rest about 1.6:
about 27 MB of the APK. Libraries are kept compressed in the APK (smaller download) and
unpacked on install, so Settings shows the APK plus about 57 MB. Data on top: the catalogue
file is 180 MB (64 MB of it each title's details as JSON) and the picture cache up to 300 MB.

### Size, biggest first
- Z1. One APK per kind of phone: arm64 (nearly every phone and TV from the last eight years),
  32-bit ARM (older and cheaper TV boxes run a 32-bit system on a 64-bit chip), x86_64
  (Chromebooks, emulators). Self-update asks Android which the device runs
  (Build.SUPPORTED_ABIS) and fetches that one ('android-arm64' etc. in publish-update.ps1 and
  update_check.dart), falling back to the universal one, which stays for first installs where
  unsure. Same signing and version: a phone moves from universal to its own on its next update.
  Download about 72 MB to about 27 MB. S-M.
- Z2. The engine with only what films need (engine/android): FFmpeg's decoders, demuxers,
  parsers, protocols and filters chosen rather than all of them (encoders and muxers are
  already out). Kept: every video codec a film or episode comes in (H.264, HEVC, AV1 with
  dav1d, VP8/9, MPEG-1/2/4 and the DivX/Xvid family, VC-1/WMV, H.263, MJPEG), every audio
  codec (AAC, AC-3, E-AC-3, DTS, TrueHD, MP3, MP2, Opus, Vorbis, FLAC, ALAC, PCM, WMA), every
  subtitle format (SRT, ASS, WebVTT, mov_text, PGS, DVB, VobSub), the containers (MP4/MOV,
  MKV/WebM, TS, HLS, DASH, AVI, FLV, Ogg, WAV, the audio-only ones and subtitle files), http,
  https, tls, tcp, crypto, file, data, and the filters mpv and the app use (ebur128, equalizer,
  acompressor, alimiter, aresample, aformat, scale, format, deinterlacing, crop/pad/rotate). TLS
  through mbedTLS (as media_kit's engine had) rather than OpenSSL, with the same certificate
  check against Android's store; or OpenSSL built without its legacy and unused parts if
  mbedTLS can't do something FFmpeg needs. Link-time trimming (LTO, unused sections) across
  the lot. A test plays one file of each codec and container above (generated in the build)
  on the emulator before the switch. libmpv about 10.9 MB to about 5-6 MB in the APK (23 to
  about 12 unpacked). M.
- Z3. The torrent helper: TLS through ring alone (aws-lc is large and only a second provider),
  tokio with only the parts used rather than "full", one codegen unit and full LTO, the hashing
  and TLS crates still at full speed. About 4.2 MB to about 2.5 MB. S-M.
- Z4. The app's code: release builds with --split-debug-info (symbols kept beside each
  release for crash reports) and --obfuscate; Cronet removed entirely (off by default now, and
  with it the jni and http packages); cupertino_icons dropped (unused, 258 KB). About 0.8 MB.
  S.
- Z5. Data kept on the phone:
  - The catalogue's details stored compressed per title (unpacked when a title page opens),
    and the facts the library filters read put in columns of their own (see O8): 180 MB to
    about 120 MB, and faster to open. M (catalogue build and reader; the service builds it).
  - The picture cache on phones and TVs 300 MB to 150 MB (computers keep 300); pictures fetched
    again when needed, as now when the cache trims.
- Result for an arm64 phone: download about 72 (universal) / 27 MB to about 16 MB; installed
  app about 84 MB to about 50 MB; data about 120 MB rather than 180 for the catalogue.
- Not changed: libraries stay compressed in the APK (a smaller download, which matters for
  self-updates); Flutter's own engine (5.5 MB) can't be made smaller.

### Faster and lighter (from a read-only review; costs estimated from the code unless measured)
Biggest felt gains first:
- O1. Home's moving shelves redraw and re-blur their trails at the screen's full rate (30-72
  times a second each, a full-width blur): draw the trail 15-20 times a second, and blur it
  small (a tenth of the size) once per draw, shown as a plain image. The largest battery and
  heat saving while browsing, most on TVs and phones (no layer cache there). S then M.
- O2. Home's glow behind the shelves is blurred again every frame: blurred once into a small
  image. M.
- O3. Timeline stills are taken at the film's full size and made into JPEGs in Dart (0.5-2 s of
  CPU and 30-60 MB per still on a 4K film): the preview player scales to 320 wide and hands over
  raw pixels. S-M.
- O4. The downloads list is written and synced on the screen's thread every 5 s while anything
  downloads: written off it, and only when it changed. S.
- O5. The device volume is followed by starting a program every second on Linux and macOS
  (osascript, pactl): follow its events instead, or ask every 3-5 s while the controls are
  hidden. S-M.
- O6. Start: what runs before the first frame runs one step after another; run the
  independent ones together, and read the Windows device ID without starting reg.exe. 30-100
  ms on computers, more on TV boxes. S.
- O7. Home's shelves are read from the catalogue in its first frame (25-60 ms on a phone): read
  while the start screen waits for the sign-in check. S.
- O8. The library reads all 64 MB of title details at every start to build its filters (225 ms
  on this PC, 1-2.5 s of CPU on a TV box): those facts kept in columns by the catalogue build.
  M (goes with Z5).
Then the small ones:
- O9. The player's reads of mpv while playing (about 12 a second, on the screen's thread):
  skip the health reads while the controls are hidden, follow the sound track by observing
  rather than asking each second, and in time make these reads on a thread of their own. S, M.
- O10. The fast lane copies each part it hands mpv in pieces (a copy per write): hand whole
  parts, or slices of 64 KB. S, measured first.
- O11. The lane's timers tick twice a second while nothing plays: only while it has films. S.
- O12. The lane works out what to fetch next on every 64 KB read: only when the part changes.
  S.
- O13. The Android download notification is rebuilt every second: only when what it says
  changes, or every 3-5 s in the background. S.
- O14. A downloaded film playing still holds the Wi-Fi low-latency lock: only for network
  copies. S.
- O15. The torrent helper hashes pieces at a size-first setting on computers: the speed setting
  phones already use (1.5-2x faster hashing). S.
- O16. Downloads sync each connection's file every 3 s (up to 2.7 syncs a second at Boost 8):
  once per download every 10 s. M.
- O17. Downloads wait on their speed limiter for every 64 KB even with no limit set: not then.
  S. Moving download bytes off the screen's thread: L, later.
- O18. mpv holds 512 MB ahead in memory on computers for copies the lane already keeps on disk:
  64 MB ahead there, with the lane's own store raised to match (about 500 MB less memory on a
  computer, 80 MB on a phone); the health line and Auto then count the lane's store too. M-L.
- O19. The torrent helper stays running after any torrent was looked at: it ends after 10 idle
  minutes and starts again when needed. M.
- Cheap extras: the featured poster decoded at its shown size, not 780x1170; a smaller picture
  memory on low-memory TV boxes; My list's titles not looked up again on every redraw; "Because
  you watched" picks its top few without sorting the whole catalogue; the torrent health check
  not polled while paused, on one connection.
- O18 not done: cutting mpv's own store for lane copies would lower read-ahead on mobile data,
  with Load ahead off and under Data Saver (the lane reads far ahead only at full speed), make
  "loaded ahead" an estimate from bytes on films of varying bitrate, and make skips within the
  last minutes reopen the stream instead of being instant. It needs a lane figure of bytes held
  ahead without gaps and a read-ahead of its own in every mode first; a choice for later.
- O21. The player's controls sometimes stayed up with nothing moving (asked 12 Nov), fixed:
  a press whose release never came (one that began dragging the window by the top bar, which
  Windows takes over) kept the pressed count at 1, so the controls never hid (from B19's
  "stay up while dragging"); now each press is kept by its pointer, and a plain mouse move from
  that device clears it. Windows reports a mouse move when the cursor is hidden as the controls
  go, which brought them back: only a move of 2 px or more counts. And the hide timer gave up
  when it fired while paused or with the menu open, so after a pause ended by a key, the remote
  or the system's controls they stayed until the mouse moved: it now looks again a moment later.
- O20. Subtitles fetched the moment a film starts (asked 12 Nov): the subtitle the film would
  show (the one in use, or the one C turns on) and the second language's, downloaded as soon as
  the list comes, while the copy is still opening, rather than after the film is under way or
  on C. One fetch per subtitle, kept for the film: C, restoring the language at the start, a
  copy switch, the second language and the syncer all use it. Not under Data Saver unless
  subtitles are on. S.
- Order: Z1 and Z4 first (small work, most of the size), then O1-O7, then Z2 and Z3 (engine and
  helper rebuilds), then O9-O17, then Z5 with O8, O18, O19. Home's drawing measured before and
  after O1-O2 on a TV box and a 120 Hz phone (flutter run --profile, DevTools).

## Planned: skip times for shows IntroDB doesn't know, and a fresher catalogue (asked 25 Nov)
Skip times come only from IntroDB (server/src/segments.js), crowd-sourced and thin on Indian
shows (Panchayat has none); a series found with none isn't asked again for six months.
- K1. Intros and credits found on the device by comparing episodes' sound: while an episode
  plays, a small fingerprint of its first 12 and last 8 minutes is kept (the meter already in
  the sound's filters, with FFmpeg's aspectralstats beside it for the shape of the sound, ten
  readings a second). When the next episode of the season plays, its opening is matched against
  the last one's: the longest stretch of 15 s to 3 min that lines up is the intro, and the
  credits likewise at the end. Nothing extra downloaded. From the third episode on, the skip
  buttons show. M-L.
- K2. Times found that way, and K3's, go to the service (a new POST beside /v1/segments, per
  series, season and episode, with how they were found); the service keeps those two devices
  agree on, or one strong match, and serves them after IntroDB's. Every device then has them
  from the first episode. M, needs a deploy.
- K3. Marked by hand: "Intro starts here" and "Intro ends here" (and the credits) in the
  player's menu, two taps, sent the same way. Seeds a season at once. S-M.
- K4. A series IntroDB had nothing for is asked again after two weeks while it's still airing,
  not six months. S, needs a deploy.
Catalogue (Dhindora's season 2 came 10 days late):
- C1. Fixed: the daily build made the old catalogue format; update-catalogue.ps1 now makes
  format 2 by default (1.0.18 is out), so the daily run keeps it.
- C2. The daily update runs on this PC (Task Scheduler, only while signed in): 14-23 Nov it
  didn't run, so nothing new reached the apps. Build and publish the catalogue on the VPS right
  after the collector's 03:30 UTC run instead, so it doesn't depend on this PC. M, needs the
  collector's VPS setup changed (go-ahead).
- C3. Airing series are looked at again once a week; a season that has just started (Dhindora
  season 2: no running times, pictures or first episode's name yet) fills in a week later. Look
  daily at series with an episode out in the last 14 days or due in the next 7. S-M, collector
  (MoviePedia) and its VPS deploy.

## The deep dive of 7 Dec (asked 7 Dec; every bug built 7 Dec, upgrades and features to do)

Six read-only reviews: player and subtitles, streaming, app pages, downloads/Android/TV, the
service/helper/VPS pipeline, and upgrades. Found by reading the code; the first group was checked
again by hand. All of E, P, S, A, D and V and U1 were built on 7 Dec (see "Waiting for the next
release"), except the parts listed there as left. U2-U6 and the features are still to do.

### First: things that hurt today

- **E1. A service deploy puts back an older catalogue.** `server/deploy/deploy.ps1` sends the
  PC's `dist/watcher.db.*` whenever it differs from the served one (almost always, now the VPS
  publishes daily), and `deploy.sh` copies it over the newer one without the lock or a swap.
  Don't run deploy.ps1 until fixed. Fix: skip the catalogue when the VPS publisher is installed;
  otherwise take `publish.lock` and install-then-`mv`.
- **E2. Many sign-ins at once can crash the service.** Each scrypt check takes 32 MB, also for
  unknown names; 16 at once fill the 512 MB container. Fix: at most 2–4 scrypt checks at a time,
  a strict nginx zone for sign-in/join/reset/renew, and IPv6 limits per /64, not per address.
- **E3. Finding intros by sound downloads the episode's first 10 minutes again and upsets the
  film.** The hidden player reads 0–600 s through the lane at full speed (hundreds of MB to over
  1 GB), the lane takes it for a seek and drops the film's parts: stalls about 10.5 min in.
  On failure (or a copy whose sound is a separate file) it starts again every second for the
  rest of the episode. Fix: skip when intro and credits are known; read only parts already held;
  never as the lane's reader; one try per copy; pass `audio-files`.
- **E4. "Start from the beginning" doesn't restart a series.** It clears `slug`, but episodes
  are saved under `slug/S:E`, and it leaves a stray marker that counts the series as seen.
- **E5. The lane retries final 401/403/404/410 answers**: about 100 requests in tens of seconds
  for an expired link. Fix: fail the copy at once so the renew path takes over.
- **E6. The torrent helper's DHT still answers other nodes** (ping, find_node, get_peers) and
  stores announces; only its own questions are marked read-only. Breaks the "DHT read-only"
  rule. Fix: drop every incoming query, with a test.
- **E7. Debrid limits are bypassed.** A resolver link that lands on a debrid host is judged by
  its first address, so the lane uses 8+ connections there; checks, tests and speed tests run
  beside the film outside the account count; the rescue path skips the ceiling. Fix: decide
  debrid from where the link landed, one account budget in the lane, never test the copy playing.
- **E8. TV: OK does nothing in a dropdown** (Season, Sort, Country). Only Enter is handled; the
  remote sends Select.
- **E9. The next episode's warm-up is thrown away.** Closing the old player calls
  `Lane.shared.release()`, which drops every copy, the warmed one too (also the title page's
  warm-up when Play is pressed with a film in the mini player). Fix: release only its own copy.
- **E10. A forced or picture subtitle chosen at start stays** when the add-ons' full subtitles
  arrive later, so almost nothing shows. Fix: choose again when they arrive, if the first pick
  was a stand-in.

### Player and subtitles

- P1. A copy switch rewinds and loses seeks: the old copy plays on while the new one opens at
  the frozen time. Read the place just before opening; exact seeks for switches.
- P2. Add-on subtitles also show under "In the file" (media_kit lists `sub-add` tracks), so
  turning subtitles on can pick one there, which can't be synced. Leave out external tracks.
- P3. The second subtitle language often never shows when the add-ons answer after the start.
- P4. The sleep timer and swiped brightness carry into the next film after closing from the mini
  player; the sleep timer doesn't stop "Next episode starts in".
- P5. TV re-syncs the display twice between episodes (frame rate cleared, then set again).
- P6. Reopening after the quick look says "The connection dropped" and counts a drop; it can
  also reopen a copy that's still opening.
- P7. Subtitle sync work isn't tied to its copy: it goes on after a switch or close, and can
  apply the old copy's delay. It also ignores the sound delay, and the second subtitle doesn't
  follow the delay (`secondary-sub-delay`). A stepped sync is lost on a switch but its delay stays.
- P8. M and the volume change the device's own volume and mute, and closing Watcher leaves it
  muted. Keep mute in mpv, or put it back on close.
- P9. Hand-marked times are ignored when the catalogue has any times; merge them, hand first.
- P10. A pending Auto warm-up can switch again just after another switch.
- P11. Dragging the timeline seeks on every move; seek on release (preview while dragging).
- P12. Smaller: mpv can keep drawing a subtitle while the menu says Off; sound settings re-set
  the language options mid-film; the system's media position is up to 10 s stale and its rate
  fixed at 1; C and restore prefer different subtitles; add-ons are asked again every 15 minutes
  under Auto even when nothing is wrong; the syncer's search is heavy on phones (coarse to fine).

### Streaming and speed tests

- S1. Tests during playback (the copy playing, the next episode's copies) are kept as real
  speeds, so a good host is marked slow for a day. Mark them as floors.
- S2. With every copy tested at once, the slower half get real "slow" verdicts; treat all as
  floors unless far below the line's speed, or retest the leaders alone.
- S3. Opening the Quality tab runs speed tests every 4 s that can lower the line's speed.
- S4. HLS/DASH copies are judged by their sharpest picture (a 4K rendition on a 20 Mbps line is
  "slow"); judge by the picture the lane would choose.
- S5. HLS ignores Data Saver's 720p cap; a phone hotspot runs the lane as on Wi-Fi and loads
  ahead while paused; the playback test budget ignores mobile data.
- S6. No Retry-After in the lane (429/503 retried within a second).
- S7. Opening has no overall deadline; a host that trickles its list keeps the spinner up.
- S8. The race at Play takes a worse copy that answers 250 ms sooner; give #1 about 1 s.
- S9. Smaller: a disk-store slot leaks after a write failure; a switch warm-up can miss the
  resume point; a title page's warmed copy is kept while another film plays; DASH durations with
  years or months aren't read; the HLS tick runs while paused.

### App pages

- A1. "You stopped at 0:00 of 0:01" after an episode ends; show "Up next: S1 E2" instead.
- A2. My list: "Title, A to Z" doesn't sort (empty key), and bulk actions also hit items
  ticked under another chip. Mark as watched has no Undo.
- A3. Browse rebuilds every frame while the catalogue loads.
- A4. A catalogue swap that can't happen (file held) reloads everything at every navigation.
- A5. A catalogue update can start while a downloaded one waits, so a half-written file can be
  put in place.
- A6. Home's moving shelves never end (asked 7 Dec): when a shelf runs out it repeats its titles
  or pulls in more. TV and keyboard: focus could land on hidden cards; a shelf that ran out kept
  drawing its colour trail 15 times a second.
- A7. Poster options (and the shelf and dropdown positions) are placed off on phones, by the
  display scale.
- A8. Windows/Linux: the window buttons cover the filter panel's Close.
- A9. Snackbars cover the phone's tab bar (Undo too).
- A10. Sync: a failed send is never retried, and the offline note never shows for a mid-session
  drop.
- A11. First start can be stuck on "A newer catalogue needs the latest Watcher" with no Update
  button; odd server data leaves the download screen with no Try again.
- A12. Smaller: "Not seen yet" ignores "Mark as not watched"; the first download's progress
  callback is never removed; the Rating line is missing if the title opened before the
  catalogue loaded; repeated work on redraws; the poster's hover story never shows on results;
  "Because you watched" can be seeded from a removed title; TV sheets ignore the edge margin;
  dropdowns don't tell screen readers which option is chosen.

### Downloads, Android and TV

- D1. Phone player menu in fullscreen sits under the camera cutout (no side padding).
- D2. TV Continue watching row keeps a signed-out person's titles.
- D3. A failed download's 3 retries are used up while offline; retry when the network comes
  back, and show "Waiting for connection".
- D4. After a reinstall, a re-download into a Download/ folder can fail at 100% on a file
  Watcher no longer owns; pick a fresh name and retry.
- D5. Smaller: the Wi-Fi lock does nothing on Android 14+; TV overscan misses the player bars and
  menu; DASH SegmentList byte ranges and HLS with several EXT-X-MAP give broken files; smart
  downloads can start from the background; "Allow installs" can throw on some TVs; updates still
  ask for a tap though the text says they don't.
- D6. Audio focus is still missing: Watcher doesn't pause for a call or another app's sound.

### Service, torrent helper and the daily run

- V1. Android helper: a restarted app gets 403 from the still-running helper (old token); a
  failed start is remembered for the session; an orphaned helper can wipe a running one's
  folder; `set_var("HOME")` while threads run; a stale port can leak the token; a request at
  the idle cut-off just fails.
- V2. The catalogue version hashes only some tables, so changes to details, episodes, credits,
  posters or shelves alone are never sent. Hash everything.
- V3. `FORCE=1` also turns off the 95% guard; split it. The guard only counts titles; check
  episodes, details and shelves too.
- V4. State files (`row-map.json`, `first-seen.json`) are written in place and the backup can be
  overwritten by a broken one. Write then rename, keep dated backups.
- V5. A dead collector looks healthy; "published" can be written when nothing was. Warn when the
  newest change file is over 30 h old.
- V6. A catalogue download can mix two files during a swap (stat, then open).
- V7. One "matched" skip report is served to everyone; skip-time writes can overwrite each other.
- V8. Smaller: a partial pull loses search-index refreshes; the torrent description cache can
  reach 512 MB; a failed catalog build or code push leaves things half done.

### Upgrades: security and platform

- U1. `cargo update -p serde_json -p url` (three RustSec advisories). Tiny.
- U2. One engine rebuild: FFmpeg n9.0.3 (subtitle decoder over-reads, HTTP, HLS/DASH and
  decoder fixes), OpenSSL 3.5.10, zlib 1.4, HarfBuzz 15.2.0, dav1d 1.5.5.
- U3. Flutter 3.50.2 (fixes a Windows GPU-thread crash) with AGP 9.5.3, Kotlin 2.4.21,
  Gradle 9.9.3 and media_kit's latest commit; 3.50 won't build with today's AGP 9.1.0.
- U4. Then window_manager 0.7 / screen_retriever 0.4 on their own (Snap Layouts fix, but risky
  for the fullscreen fixes); sqlite3 3.9.3, dbus 0.8.1.
- U5. Before targeting Android 17: the local network permission for the torrent helper's LAN
  peers. Register for Android developer verification before the 2027 rollout.
- U6. Service: alerts for the daily run (failure and a dead-man's switch), off-VPS backups of
  the service database, housekeeping of old rows.

### Upgrades: features

Ranked by value for the group against effort:

1. Ask for a title: friends request a missing film or season, you approve, they're told when
   it's in. S–M.
2. New-episode alerts and a "Coming soon" calendar for series in My list or started. M.
3. "More like this" on the title page (reuses For you's ranking). S.
4. Skip intro by itself (setting), and intro/credits marks on the timeline. S.
5. Player touches: tap the clock for time left or "ends at 23:41"; hold for 2×; double taps
   that add up; sleep timer "End of this episode"; zoom kept through a binge. S each.
6. Watched ticks on episodes and an "Up next" label. S.
7. Play on another of my devices, with the phone as the remote. M–L.
8. Watch together, in sync (F150). L.
9. Thumbs up/down that feed For you; year in review from watch history. S–M.
10. Downloads: free-space check before starting, Pause all on the notification, "Downloaded"
    notification. S each.
11. Lane: keep what it learns about hosts across restarts; let fMP4 HLS change quality; refresh
    signed HLS links on 401/403. S, L, M.
12. Upscaling shaders for anime and low-resolution copies (desktop first). S–M.
13. Later: profiles on shared TVs, TV home channel and voice search, background audio on
    phones, Trakt sync, casting, Discord status.

### Order

1. E1–E10 and U1 (about 3–4 days; E1, E2 and E6 need a service or helper deploy).
2. The player, streaming and app-page bugs above (about 5–6 days).
3. Downloads/Android/TV and the daily-run fixes (about 3–4 days).
4. Engine rebuild (U2), then Flutter 3.50 (U3), each tested on its own.
5. Features, in the order above, as you choose.

## Planned: controls that behave as people expect (asked 7 Dec)

Two read-only reviews after the volume fix (app volume first, then the device's). Not built.

### Player

- C1. Subtitles move up above the controls while they show (pausing to read a line hides it).
- C2. Controls stay up while the pointer rests on the bars or timeline; about 3 s to hide (TV 4-5 s).
- C3. Holding Left/Right or a TV long press builds a target that speeds up (10, 30, 60 s), shows
  "+2:30 → 41:10" with the timeline, and seeks once on release (or every ~300 ms), not a pile of
  seeks from a stale place.
- C4. Speed goes back to 1× for each new title (kept through a binge of one series); rotate and
  flips reset per title like fit and zoom.
- C5. A film's hand-picked sound track is kept and used again after a copy switch or resume.
- C6. Subtitles on/off kept per series (and per film), not one switch for everything.
- C7. Play on another device: a "Remote for <device>" row to reopen the remote; Play on again
  doesn't send the TV back; the local player stops saving its stale place after handing off.
- C8. Esc never closes the film on desktop (only the menu, fullscreen, the small window);
  Backspace or the back arrow leaves. TV Back hides the controls first, then leaves.
- C9. Endings: the next-episode countdown starts at the credits when known; a film's end shows
  Watch again / Back to the title instead of a still frame.
- C10. "Finished" uses the credits' start, else max(3 min, 5%) for films, not a fixed 3 minutes.
- C11. Phones follow the picture's shape (an upright video plays upright) or auto-rotate, with
  a rotate button.
- C12. Phone swipes ignore the screen edges (the notification shade no longer changes brightness).
- C13. Watch together: "Speed follows the room" instead of a speed that silently snaps back;
  double-click for fullscreen no longer sends pause and play to everyone; hold-for-2× says why.
- C14. Subtitle delay belongs to the subtitle file, reset when the version changes.
- C15. One aspect list (the A key and the button agree) and one zoom range.
- C16. Notes for B (loop), N with no next episode, hold-2× at 2×; speed shows "Normal" like the
  menu; the < > keys only use the menu's speeds.
- C17. Picking an episode from the menu keeps the release (binge), as Next does.
- C18. One menu rule: after a single choice, go back to the parent page.
- C19. The sleep timer keeps running when leaving the player for another film (or says it's off).
- C20. The shortcuts list matches the keys (W/E, Enter, F11, Alt+Enter, Info, Esc).

### The rest of the app

- C21. TV focus: a title page focuses Play; Back focuses the card that was opened; Search
  focuses the box and keeps the last search, as on phones.
- C22. Continue watching cards resume playing (options keep Details), with "S2 E4 · 18 min
  left", an × to remove, and See all.
- C23. Back returns to the page before (Coming soon, a franchise folder, the previous title,
  Requests, Year in review) instead of skipping to the section.
- C24. Undo for poster options' Mark as watched, Remove from Continue watching and My list;
  un-marking Watched brings the place back; the labels name the action ("Remove from my list").
- C25. Search box: arrows move through suggestions while the box keeps focus, Enter opens one,
  Escape closes then clears, an × on desktop too.
- C26. Remembered filters apply when the page opens, with a "Filters from last time · Clear"
  chip (or never); a second tap on a chip turns it off (hold or right-click excludes).
- C27. New-episode alerts: follow = My list or played in the last 60 days; a bell on the title
  page and a Settings switch; a thumbs down stops them; the dot on the phone's My list tab.
- C28. Downloading several films from My list asks for quality once.
- C29. Episodes: hold for watched / not watched, "Mark all before this", "Mark season watched".
- C30. Home's hero: see "Home hero" below (Interstellar stays: it's the owner's favourite).
- C31. Desktop asks before quitting or restarting to update while downloads run or a film is
  in the small window; "Update when Watcher closes".
- C32. Trailers on a TV with nothing to play them say so (or the button hides).
- C33. Shelves keep their sideways place on Back; Back on Home first scrolls to the top, the
  second leaves; My list keeps its sort and Show choice and Undo restores the old place.
- C34. "Start from the beginning" plays from 0 without deleting the saved place first.
- C35. Search finds "Rocky 2" for "Rocky II" and "&" for "and"; "the/a/and" don't match cast.
- C36. Coming soon and new-episode notifications open the episode; the request note's button
  opens the title once this device's catalogue has it; removing a download with nothing saved
  asks nothing and offers Undo; desktop/TV text says "Select", not "Tap".

- C37. Still poster rows (asked 7 Dec): "Because you watched", "New on Watcher" (Home) and
  "More like this" (title page) are still rows (CardShelf) among Home's moving shelves. They
  become moving shelves too, with the same never-ending, remote and hold-to-stop behaviour;
  Continue watching stays still, as an ordered list of what to resume (its cards gain C22's
  details).

### Home hero (asked 7 Dec)

Interstellar is there on purpose (the owner's favourite) and stays the default. Ideas:

- H1. Each person's own hero: "Show on my Home" in a title's options sets their favourite,
  synced with the account; Interstellar for anyone who hasn't picked one.
- H2. A few favourites (up to 5) that take turns each day or each visit, if the person pins more
  than one; with one pinned, it stays.
- H3. The hero knows where you are: "Resume at 1:12:30" with a thin progress line, "Watch
  again" once finished, the next episode for a series ("Play S2 E4"), and the My list state.
- H4. A living hero: after a few seconds the backdrop drifts slowly (or the muted trailer plays
  behind it, where one exists and the line allows), stopping on focus, hover-away, Data
  Saver, mobile data and "reduce motion"; still on phones by default.
- H5. Its facts in one line: year, length, rating, genres; the title's logo art instead of the
  text title where the catalogue has one.
- H6. A setting "Home hero": My favourites (default) · A pick for me each day (from For you,
  skipping watched) · Something new (from New on Watcher).
- H7. TV: Play is focused when Home opens, so OK plays the favourite at once; phones get a
  shorter hero so the first shelf shows without scrolling.

### Directors and cast (asked 7 Dec)

Today each title's row carries two names only (a film's director, a series' two leads); the
title page shows Director and Starring from its details but they can't be tapped, and lists
can't be sorted or filtered by them.

- P1. A people index in the catalogue: the daily build adds a `people` table (name, folded
  name, role: director / writer / creator / cast with billing order, slug), from each title's
  details: all directors, writers and creators and the top 10 billed cast. Compressed with the
  rest; old apps ignore it. Same names folded for accents ("Penélope" = "Penelope").
- P2. A person page (/person/<name>): everything of theirs in Watcher, as director, writer or
  cast, with role chips, Movies/Series, and the usual sorts (newest, oldest, highest rated,
  most popular); how many you've watched; a Play button for the next unwatched.
- P3. Names on the title page become links: Director(s), Writers, Created by, and a cast row
  (top 10, character names where known), each opening the person page; "More from Christopher
  Nolan" as a shelf on the title page.
- P4. Search finds people: typing a name shows a People row first ("Christopher Nolan · 12
  titles"), then titles; "nolan" alone works.
- P5. Sort by director and by lead actor: "Director, A to Z" (by surname, films grouped
  together under each director) for Movies, "Lead actor, A to Z" for Series and anything with
  cast, in Browse, My list and person pages.
- P6. Filter by people: a People box in the Filter panel with suggestions as you type; several
  names (all of them / any of them), e.g. Nolan and Michael Caine; shown as chips.
- P7. Follow a person: a bell on their page; new titles of theirs entering Watcher show in
  Coming soon and (phones) as a notification, like new episodes.
- P8. A Home shelf "From directors you like", from thumbs up and finished films.
- P9. Search by anyone credited (asked 7 Dec): titles are found through any person in the people
  table (directors, writers, creators, composers, top 20 cast), ranked below title matches, with
  "with / directed by / written by <name>" under each; a title word and a name can mix.
- P10. More info for each film (asked 7 Dec): the people table also gets composer,
  cinematographer, editor and producers, and cast grows to 20; each title's details gain tagline,
  original title and language, spoken languages, production companies, release date (India
  first), age certificate, budget and box office, keywords and collection, where the collected
  data has them. The title page shows them in "More info"; keywords are tappable.

### Downloading a whole series (asked 7 Dec)

- W1. Queuing a season or a whole series listed each episode only after its copy was looked up,
  one by one (about 20 minutes for 100s of episodes), and a series started by mistake couldn't
  be removed until all were listed. Now every episode is listed at once as Waiting; copies are
  looked up only when an episode is next to start; a series is one group in Downloads (count,
  progress, expand) with Pause all / Resume / Remove all, which works at any moment and stops
  any adding still under way. Smart downloads and season downloads use the same path.

### Hindi dub names for South Indian films (asked 7 Dec)

Telugu, Tamil, Malayalam and Kannada films are often known in the north by their Hindi dub's
name (Arya 2 as "Arya Ek Deewana", and many YouTube-era dubs with names that share nothing
with the original). Today search knows only the original title plus a short hand-made list
(tool/search-aka.json, the "search:aka" page), so those names find nothing.

- N1. Collect the dub names on the VPS, in the daily run: IMDb's own dataset file of other
  titles (title.akas: region IN with language hi, and "dubbed" or alternative entries; from the
  licensed dataset files the collector already uses, never IMDb's pages) and TMDB's alternative
  titles and Hindi translations (the collector's TMDB calls, not this PC), for every title whose
  original language is te, ta, ml or kn (and bn, mr if useful). Both Latin and Devanagari forms
  kept.
- N2. Merge them into the search names: the build's "search:aka" page gets them beside the
  hand-made list (which stays and wins), deduplicated, folded like titles; names equal to the
  original or another film's own title are dropped so they can't steal its place.
- N3. Search: a match through a dub name shows the film with "Hindi: Arya Ek Deewana" under its
  title, so it's clear why it came up; Devanagari typing works (and a typed Hindi name in Latin
  letters matches its Devanagari form through a simple transliteration fold).
- N4. Title page: "Also known as" lists the Hindi dub name(s) under the original title.
- N5. Fill gaps by hand: on the VPS Dashboard, a request asking for a name that isn't found can
  be linked to an existing title ("this is Arya 2"), which adds that name to the search names
  and marks the request added. No separate "Add a name" box (asked 7 Dec).
- N6. A Hindi-dubbed filter is not part of this: whether a copy has Hindi sound comes from the
  copies, not the catalogue (Hindi audio is already preferred where a copy has it).

### Small upgrades

- "Resumed at 42:10 · Start over" for a few seconds; chapters on the timeline with PgUp/PgDn
  and a list; wheel over the timeline seeks; right-click opens the menu; hold the mouse for 2×;
  a touch lock on phones; a still while swiping to seek; previous episode key and button;
  keys for subtitle size and sound delay; open films fullscreen (desktop option); the remote
  gains Skip intro and language choices; Escape/Backspace as Back on desktop pages; "Delete
  watched downloads"; moving downloads when the folder changes; update size shown on mobile
  data; "Did you mean…" on an empty search; a thumbs down hides the title from Home shelves.

## Noted, paused (9 Dec, after 1.0.21; to pick up when the owner says resume)

Paused again on 12 Dec, before the 1.0.22 release. All five audit-fix groups (UI, native,
server, player, data) are done and uncommitted. Next, in order: one full test pass (fix
test/title_page_test.dart:659 `action` param, list_toolbar_test.dart:418 info, downloads_test
"saved list claims only what is on disk"); deploy.ps1 plus seed.ps1 -CodeOnly as a pair;
rebuild the torrent helpers (Windows exe, Android .so, Linux); package 1.0.22 (move 1.0.21 to
dist\old, drop dist\old\1.0.20), sign and check, commit, push, publish-update.ps1.

State at the pause on 11 Dec (nothing committed since 1.0.21, 59fcd21):
- Done, uncommitted: declutter of Browse/search/My list (no chips; progress bars)/franchise,
  Downloads/Settings/Add-ons/Requests, title page/player Options; person page toolbar; Home on
  wide windows; held poster; Continue watching page; Home film setting (One film, default
  Interstellar / pick each day / random); header on the window edge.
- Stopped partway (resume them, check the half-done edits first): the stream-start fix and the
  player's loading circle (lib/player/fast_lane.dart, tester.dart, watch_page.dart,
  test/lane_start_test.dart; notes in scratchpad slow_start\); the page-speed fixes A-H
  (lib/home, lib/data/hidden.dart, library.dart, main.dart, wordmark...; notes in slow_pages\).
- Then: a full test pass (a "Show on my Home ... Undo" test fails now) and the full codebase
  audit.
- Debloat (11 Dec, approved "proceed to all"; uncommitted): cut Play on another device and the
  phone remote (service: POST /v1/live/command and /v1/live/status, no device list on /v1/live);
  Year in review; Coming soon and following people (series Notify and new-episode notifications
  kept; the dot by My list went with the page); controllers on computers (gamepads package,
  gameinput_guard.cpp, SDL db licence), vibration and the maker-drawn buttons (Android/TV pads
  and B = Back kept); filters down to Type, Genre, Years, Rating, Language, Your viewing (no
  leave-out, no remembered filters) and sorts to 5 (Oldest, Director and Lead actor A to Z gone,
  old addresses sort by Most popular); title page icons to My list, Download, Trailer, Watched,
  On Home and Notify (series only; I like this, Not for me there, and "From directors you like"
  gone; a thumbs up synced from older copies counts for nothing); the Requests page (Ask for it
  on an empty search, a missing season and the note at start stay; service table and routes
  kept); smart downloads and the speed limit; room reactions (POST /v1/rooms/react); frame-step
  and A-B loop keys, the Chapters menu page (marks and PgUp/PgDn stay) and the second subtitle
  language; the TV's My list row (deleted once on the TV) and system/voice search. Intro finding
  by sound now also skips an episode whose print is kept already. Tidy deletes
  people-followed.json, coming.json and filters.json; ui.json drops the controller keys; player
  prefs drop subLang2; downloads drop limit and smart as the list is next saved. Not cut: the
  picture's Shape (aspect ratio, A key), as no subtitle Shape option existed. A service deploy
  isn't needed for the new app (old routes just stay unused until it is).


- Home on wide windows: headings and poster rows don't share a left edge (headings ~400 px in,
  rows ~230 px with a faded half card); the edge blur sits too far in: it belongs at the very
  last edge of the window; some consecutive shelves move the same way (they should alternate);
  Coming soon's posters have no captions (title, release date); ~150 px of black between a
  shelf's captions and the next heading; the gap under captions changes with one- or two-line
  titles; cards cut on both sides make wide windows look off-centre.
- Person page: Play, role chips, type choice and Sort stacked under the name ("clubbed");
  make it a summary line plus one toolbar row like My list. A fix was started and stopped
  partway (lib/browse/person_page.dart may hold half of it: check before going on).
- A sweep of the whole app for controls clubbed together (started, stopped before reporting).
- Later (asked 11 Dec): once everything in progress is fixed, read the whole codebase as an audit
  and fix every bug found, once and for all.
- In progress 11 Dec: film starts back to 1-2 s (a refusal means "fewer at once", not a
  whole-host rest; shorter race head start; earlier warm-up; fewer checks before the picture);
  the loading circle showing while a film plays (root cause, then fixed).

## Planned: the UI deep dive of 9 Dec, after 1.0.20 (asked 9 Dec; nothing below is built yet)

Two visual reviews: every page and overlay rendered with real fonts and data, then looked at,
at 1366x768, 1920x1080, 2560x1440 and TV 960x540 (computers), and at phone and tablet sizes
(phones; its findings are added below as section 7). Done since 1.0.20 and waiting for the next
release: all shelves but Continue watching move on every device and every shelf has a trail
(Continue watching's still); Show on my Home in the poster menu, as an "On Home" mark in My list
(its own chip beside Not started, Watching, Watched) rather than a separate list; notes up to
720 px wide, and on phones the action on its own line under the words; the full source pass
dropped (titles are checked only as they're about to be shown).

### 1. Real bugs first
- "More from <director>" overflows past 7 titles on windows over 1100 px wide; cards 8+ can't be
  reached (person_page.dart:553 into CardShelf). Scroll when there are more than 7.
- The filter sheet's People box draws as an error box once a catalogue has people (no Material
  ancestor, person_page.dart:714).
- The still trail paints after its row is gone (conveyor.dart:1013): a mounted check.
- Poster captions take the director's last word: "Jr., 2024", "D., 2026" (catalogue.dart:125).
  Use the surname rule from people.dart, skipping initials and suffixes.
- The player's and the remote sheet's notes are still raw full-width bars; send them through the
  one note style.

### 2. Title page: the same hero as Home
- Full-width backdrop from the window's top, behind the header, fading into the page, with
  Home's shade; title, facts and Play over its lower left. No backdrop: the poster blurred behind
  a darker shade, never an empty frame. TV: no black frame, buttons on one row.
- The ⋯ list becomes a row of round icon buttons (44 px, 12 apart) under Play: My list,
  Download, Trailer, Watched, Show on my Home, I like this, Not for me, Notify, Play on another
  device; a short label under each (always on TV; on hover or focus on computers), filled when
  on. Same actions as now. Phones keep one row of the most used and ⋯ for the rest.
- Below the hero: the overview on the left (at most 720 wide), facts on the right with the
  credits merged in; no glow line; episodes rows tighter, the season choice beside the
  "Episodes" heading; an unreleased title shows its date and Notify.

### 3. My list, Year in review and search on computers
- My list: a heading line with a summary ("23 titles · 6 watching · 4 new episodes") and Coming
  soon at the right; one 44 px toolbar: kind chips | state chips (Not started, Watching, Watched,
  On Home), then Sort, List/Posters and Select at the right. Select mode keeps the grid with
  checkboxes on the posters and a bar of actions at the bottom. List mode: real columns (title,
  director or star, genre, progress, year, length, added) with thumbnails; length never wraps.
- Year in review: a hero from the most-watched title's backdrop with four big numbers across
  its foot; then two columns: most watched posters and 12 month bars on the left, genre bars
  and the longest binge on the right. From data Watcher already keeps.
- Search: the count and List/Posters on one line; chips to narrow by kind with counts; the
  People row; then the titles with a still trail behind each row of posters; a proper empty
  state. Grid captions in one order everywhere ("Nolan, 2014"), never cut mid-word.

### 4. One layout system on computers
- One rule for page columns: grids and shelves use the full width; single-column pages (My list's
  list mode, Settings, Downloads, Controls, Requests, Coming soon, Licences) centre at 960 with
  their text left-aligned. Settings on computers: sections on the left (240), the rows on the
  right (640); a section with one row is folded into its neighbour; on/off settings are switches.
- Dialogs as on computers: [Cancel] [Sign out] side by side at the right; a themed Licences page;
  sign-in in two columns on computers (art left, a 420 form right).
- Shelves start on the same left edge as their headings; gaps between shelves 72 on short
  windows; poster hover grows slightly with a soft ring; the held poster stays lit above the
  dimming; the 5-option arc never covers a heading on TV; the first arrow key lands on the page,
  not the window's Maximise.
- Small things: curly quotes everywhere, one control height on the Add-ons page, the player
  Options popover without a second Close, one casing for summaries.

### 5. Stars in empty black
A few small glowing stars, far apart (about one per 90,000 px², at least 140 px apart), drawn
only where nothing else is: below a page's content, in the margins beside a centred column and in
empty states, never behind text. Seeded, so a page's stars don't move between visits; a slow
twinkle at most, still with reduced motion or Data Saver; half as many on TV; none on phones.

### 6. Notes
Already done: up to 720 px wide on computers so a sentence stays on one line; on phones the
action (Update, Undo) on its own line under the words. Every note through the one style.

### 7. Phones and tablets
- Chip rows never run off the screen: My list's chips (cut mid-chip at every width), the
  header's type chips at the largest display size, the person page's mixed row (one row per
  group), the title page's action row (My list as a round icon); a fade at the end while more
  is off screen, and the chosen chip scrolled into view.
- Segmented choices (Mobile data, Next episodes, speed limit, player) drawn the height of their
  touch area, one-line labels, a list when tight; the filter sheet's Show button beside Clear.
- Notes: the stacked action at the right, stacking only when one line won't fit; the update and
  offline notes in the same style ([Not now] [Update] on their own line on phones); the player's
  "isn't available" note above the tab bar.
- Title page hero as Home's on phones and tablets; landscape heroes capped at 60% of the height;
  icons-only tabs or a side rail in landscape; "No source right now" quiet, not a white Play.
- Forms: one field height (the password box isn't taller), one button style, the button kept
  above the keyboard; Settings sheets and margins consistent; Controls on a phone explains the
  player's touch gestures; Downloads rows at large text; the player's Options full width in
  portrait; Year in review in 2 columns on phones, 4 on tablets.

### Order
1. Section 1 bugs and the waiting items (half a day), released on their own if you like.
2. Title page hero and icon row (2), stars (5) — about a day.
3. My list, Year in review, search (3), and the layout system (4) — about 1.5 days.
4. Phones and tablets (7) — about a day.
Each page checked again with the screenshot sweep at every size before it's called done.

## Planned: the deep dive of 9 Dec, after 1.0.19 (asked 9 Dec; nothing below is built unless marked)

Seven read-only reviews (Home, pages, player and streaming, data/Android/Windows, service, input
devices, unnecessary options), plus friends' reports. Full findings with file:line are in the
session's scratchpad (deepdive2/*.md). Marked "done" = already built since 1.0.19, waiting for
the next release.

### 1. Hotfix first (1.0.20, small and urgent)
- Done: touch lock can be undone (tap then the labelled Unlock, hold 1 s, or Back); "Start over"
  note centred at the bottom; invite codes paste from a message or a link; the phone player's
  "Turn the picture" button removed; notifications asked only after a bell, a follow or a first
  download, with one line saying why; on-demand source checks (app side).
- Done, needs a service deploy: the source check no longer stalls on a busy add-on host (a host
  busy 6 times in a row is benched for the run; 30 s per request, 8 min per title; a watchdog
  stops a run that makes no progress for 10 min).
- Fast lane: division by zero when a mirror's first bytes take over ~2.5 s (the copy stops
  playing); 429/503 retried tens of times a second (rest a host after a refusal); a film that
  freezes after a host's Retry-After rest (wake the pump when the rest ends).
- A torrent opened for a stale load keeps downloading after the player closes.
- Watch together: a pause or seek during opening or a copy switch is lost; a room's older state
  can replace a newer one; two live loops after signing out and in.
- Windows: a `watcher://join/--uninstall` link starts a second Watcher beside the first (both
  write the same files). Check `--uninstall` as a whole argument only.
- Smart downloads delete episodes marked "not watched" a week later.
- Unaired episodes get Play, Download and "Up next"; a person page's Play can start an
  unreleased film.
- Service: titles stay hidden after the admin adds Watcher's own copy (filter the pushed list
  against the served catalogue: own copy, not out yet, no longer in it); the on-demand queue's
  guard judged per batch with a time window, a second look before "no source", and "unknown"
  when no add-on was asked.

### 2. Poster options: at most 4
| Card | Menu |
| --- | --- |
| Out, with a source | Play/Resume · My list · Details · Not for me (Home shelves only) |
| Series not started | Details · My list · Not for me |
| Not out yet | Release date · Notify me (series) · My list |
| No source | My list · Details |
| Continue watching | Resume/Play next · Details · Remove from Continue watching · Mark as watched (films) |
| Folder | Open · My list |
Moved to a "⋯" menu on the title page: Download (with its quality picker), Trailer, Mark as
watched (series: the episode list does it), Show on my Home, I like this / Not for me, the
new-episodes bell, Play on another device. The arc spans about ±50°, labels are measured (no
fixed 118 px), it shrinks to fit short screens, and holding OK no longer picks the first option.
A test checks label boxes never overlap at the most options and at large text.

### 3. Fewer options everywhere (the options sweep; each needs a yes)
- Player › More: 11 rows to 3. Remove Go to, Loop, frame steps, Save a screenshot, Forget copies
  that stuttered, Skip by; move Open in fullscreen, the intro switches and Direct to screen to
  Settings; Keyboard shortcuts joins the Controls page.
- Sound: one "Sound style" (Normal / Clearer voices / Night / Music) replaces the 5-band EQ, its
  presets and two switches; the Sound tab's volume −/+ goes.
- Picture: remove Rotate and both Flips (half-working); Fit and Aspect ratio become one list;
  only Brightness of the four colour sliders.
- Quality: "Resolution" and "Quality" become one page.
- Subtitles: auto-sync always on; drop "I heard the line / I saw the subtitle"; Second language
  moves into Subtitle style; "Add your own file" hidden on TV.
- Player bar: one "Audio & subtitles" button; remove Aspect and Previous episode; no Mini player
  button on Android phones (picture-in-picture is automatic). The loading line shows only when
  something is wrong.
- Downloads: remove Boost and Downloads at once; Speed limit in an Advanced section; one tap
  downloads "Best for you" (a link to choose); no Earlier/Later arrows or per-series Pause all.
- One "Mobile data" choice replaces Only on Wi-Fi, Full speed on mobile data and Load ahead
  while paused (hidden on TV).
- Desktop header: remove the Add-ons tab, All tab and Country dropdown (they move to Settings);
  Filter only on list pages.
- Filters: 7 groups shown, Length, Seasons, Format, Country and Network behind "More filters";
  drop the Shortest/Longest sorts.
- Settings: remove the Catalogue row and the Version-tap diagnostic; Year in review becomes a Home
  card in December and January; the Controls page shows only this device's inputs.
- Skip times by hand only for marker accounts; "Small window on top" merges into Mini player.
- Saved settings mapped, not lost (eq/voiceBoost/nightMode → soundStyle, wifiOnly/mobileFull →
  mobileData, the four List/Posters memories → one, shortest/longest → Most popular).

### 4. Home and hero
- PC: the hero runs the full width at the top, the backdrop behind the header, fading into the
  shelves; title, facts and buttons over its lower left, lined up with the shelves' edge.
- Hero text always readable: the poster glow darkened and toned down, a shade behind the text
  with a contrast minimum, text colours never taken from the poster.
- Phone: the hero no longer overlapped (exact cause from the screenshot comparison).
- Back arrow: a clear ~24 px gap from the logo when there's room; inline with the same gap when
  the margin is narrow.
- Notes: compact (at most ~480 px, bottom centre) on desktop and TV; content width with margins
  on phones; the action inside.
- Shelves: no flipping direction or jumping when personal shelves load; a moving shelf takes in
  hidden/not-for-me changes; no ticker on an empty shelf; the blurred trail drawn once, not 15
  times a second (and paused behind the mini player); the hero doesn't swap under you; TV focus
  kept when a card is removed; up-next cards can be removed; screen readers hear on/off states.

### 5. Title page
- Every name is a link to the person's page (title page, hero line, credits), only for people
  with at least one title in Watcher. Needs the format 3 catalogue on devices (comes with the
  next catalogue build, once the source check runs again).
- More info: short facts (language, runtime, certificate) shown on the page itself; More info
  only when it has real content (cast and crew, studios, budget, releases), hidden otherwise.
- Keyword chips search by keyword, not text; no debug layout error on phone-width pages.

### 6. Phones (1.0.19 regressions)
From the side-by-side screenshots of 1.0.18 and 1.0.19 at two phone sizes (in progress): headings
sized for phones, header height, control heights, hero overlap, sheets and the player's menus.
Every fix checked against the screenshots again.

### 7. Game controllers, remotes and keyboards
- Controllers on Windows and Linux (Flutter gives the app nothing from them today) through the
  `gamepads` package: buttons and sticks act as the keys the app already handles, with a
  deadzone and key repeat; nothing while the window is in the background.
- One map: D-pad/left stick move; A OK (hold = options); B Back everywhere; X play/pause; Y
  options / subtitles; LB/RB sections / skip; LT/RT page / episode; Start filters / player menu;
  View search; right stick scroll or volume.
- Vibration: a light tick on each move, a firmer bump at an edge, a pulse on OK, ticks on seek
  steps; during a film only deliberate actions; "Controller vibration" in Settings (on).
- Remote traps: player menu sliders (Up/Down leave them), the person page's filter box, the mini
  player reachable, finished phone downloads removable without a swipe, mouse side buttons in the
  player.
- The Controls page shows only what works on this device, with controller buttons drawn by
  maker (Xbox, PlayStation, Nintendo).

### 8. Sign-in page (kept as minimal as now: wordmark, one line, two boxes, one button)
- Password managers fill and save (autofill hints); the last username remembered after signing
  out; Caps Lock warning on desktop; Enter moves from username to password, then signs in.
- On phones the boxes stay above the keyboard; a "Paste code" button when a code is copied;
  `watcher://invite/CODE` opens with the code filled in.
- Clear messages: "Try again in 2 minutes" after too many tries, offline said as such, a full
  device limit says which device to unlink.
- TV and controller: a visible focus ring, B goes back, the TV keyboard works.
- The background quieter, checked for contrast, still with reduced motion.

### 9. Other bugs found (medium, in the same release)
- Pages: person search mixes people ("tom hanks" finding Tom Cruise); heavy work on the screen's
  thread (Coming soon, My list sorts, filter counts, director sorts, searching twice); air dates
  counted a day early in India; search captions leaking onto My list rows; Escape closing a
  dropdown also leaves fullscreen; Ctrl+F while typing.
- Player: interleaved opens on a quick skip; room links join silently (ask "Join room CODE?");
  5xx counted as dead copies; title-page tests going on after Play; debrid connections not
  counted (HLS, speed tests, the opening request); signed-URL renewal for live HLS; Try again
  hit by old checks; auto-skip jumping to the end; volume up/down not retracing each other and
  hardware keys in the reverse order.
- Device: catalogue updates on mobile data and in the background (whole file after any patch
  failure); a 4-hour wake lock while paused in the background; "New from <person>" notification
  opening nothing; the catalogue deleted on a non-damage error; tidy racing a patch on macOS.
- Service: sign-in failures limited per account across addresses; add-ons can't reach the VPS
  itself or other ports; the source check in its own container with its own memory; format 3
  files kept in step on a PC deploy; tidy for the new temp files.

### Order
1. Hotfix (section 1), then a service deploy, the full source pass, and the catalogue build
   (brings people links and More info). About 1 day.
2. Poster options, Home/hero, title page, phones, notes, back arrow (2, 4, 5, 6). About 2–3 days.
3. Fewer options (3) after your yes on each line. About 2 days.
4. Controllers, remotes, sign-in page (7, 8). About 2 days.
5. The rest of section 9. About 2 days.
Each part tested at phone, laptop, 4K and TV sizes with the new layout sweep (overlaps, cut-off
text, small targets), which becomes a permanent test.

## Waiting for the next release
- 8 Dec, titles are checked for a source as the app is about to show them (POST /v1/sources/check,
  server/src/sources.js; lib/data/source_checks.dart), not by a daily check of every title once its
  first full pass is done (daily.sh then checks nothing; --check-sources by hand). Deploy the
  service and the VPS tools before this app goes out.
- 8 Dec, Android: notifications are no longer asked for at the start. A short sheet says why
  right after the first series bell, person followed or download (Allow, then Android's own
  question; Not now), once per device; Settings shows "Notifications are off" with a way to
  Android's page for them. Not on a TV (lib/android/notify_ask.dart).
- 8 Dec, titles with no source reach the apps in seconds, not with the next catalogue: the service
  serves GET /v1/hidden (the source check's latest no-source titles, read from availability.json
  within 30 s of a run, plus the admin's "Hide (no source)", less "Show anyway"; VPS Dashboard,
  Watcher > Hidden titles) and says so down /v1/live. The apps treat them as `unplayable` titles.
  Deploy the service before this app goes out (new table: migration 9).
- 8 Dec, a smaller catalogue (format 3): each person stored once (persons, credits) and the file
  sent zstd-compressed, 335 MB to 194 on a device and 163 MB to 111 to download; the app asks for
  it with ?format=3 and unpacks zstd in Dart (archive). The VPS builds formats 2 and 3 (format 3 in
  catalogue/format3/) until the cut-over, CATALOGUE_FORMATS=3 (MoviePedia docs/vps-daily.md).
  Deploy the service and the VPS tools before this app goes out.
- 8 Dec, smaller computer packages: the Windows and Linux engines' FFmpeg keeps only what films
  need, Android's Z2 list (engine/ffmpeg-films.sh; D3D11/DXVA2 decoding and HTTP/3 kept), unused
  code dropped at the link, OpenSSL without TLS 1.0/1.1, OCSP, DSA, DES and MD4. libmpv-2.dll
  41.4 to 27.4 MB, libmpv.so.2 35.3 to 20.8 MB (7 Dec's kept as engine/out/*-prev2); both played
  all 42 samples and HTTPS over HTTP/1.1, 2 and 3. No more d3dcompiler_47.dll (Windows 10/11 have
  it), a level-9 portable zip, and a zstd-19 AppImage. Setup 31.8 to 26.4 MB, zip 41.0 to 33.6,
  AppImage 29.3 to 21.8, Release folder 91.7 to 72.9.
- 8 Dec: the app clears what it no longer needs a minute after each start (lib/data/tidy.dart):
  catalogue and update leftovers, unfinished parts no download owns, Watcher's day-old temp files,
  the fast lane's and torrent helper's leftovers, 60-day-old intro prints, and per-title settings of
  titles gone from the catalogue and history; one log line says what was freed. VPS:
  MoviePedia scripts/daily-vps/tidy.sh and server/deploy/tidy.sh; this PC: tool/tidy-pc.ps1.
- 8 Dec: titles with no source are hidden. The VPS's daily run checks each released title once
  against the shared add-ons (server/src/availability.js, in the service's container, with a
  guard that keeps yesterday's marks when an add-on looks down); the catalogue's `unplayable` page
  lists those with none, and goes in the daily patch (no new format). The app leaves them out of
  Home, Browse, search, person and franchise pages, More like this, For you and new-episode
  alerts, and counts only what's shown; My list, Continue watching, downloads and history keep
  them, with Play saying "No source right now". Titles not out yet show the day they come out,
  the bell and My list in place of Play (title page, poster options, Coming soon's new "Not out
  yet"). Needs a service deploy, `seed.ps1 -CodeOnly`, then `daily.sh --check-sources` and
  `daily.sh` on the VPS (docs in MoviePedia/docs/vps-daily.md).
- 8 Dec: the source check asks add-ons likeliest first, skipping those that can't give a source.
- 8 Dec: moved from Flutter's own Material to the material_ui package (1.13.0), as Flutter 3.50
  asks; no more deprecation ignores. Old looks kept: 54% dimming behind dialogs, sheets and
  drawers, the Add-ons address box's height, notes' text wrapping when the action drops below,
  and Android page slides drawn live (main.dart, addons_page.dart, note.dart).
- Built 8 Dec, from a friend's review of the Windows app on a smaller laptop (nothing committed):
  - Shelf headings are bigger and bold: 30 on a wide window, down to 24 in a narrow one, 22 on a
    phone, 28 on a TV (headingStyle, tokens.dart). The title page's Episodes heading matches.
  - Home's hero: picture and words 52 to 48 with a 48 gap, on the page's edges. The title in type
    stops at 96 (less for long names), the title's logo at 120 high.
  - The header shares the page's edges: the wordmark starts where the page does, the Back arrow
    hangs in the margin, and Settings ends at the right edge. The window's buttons keep the top
    right corner above the header's controls (24 of room on one row, 32 on two); none in
    fullscreen. The header is 16 taller on Windows and Linux.
  - Chips, dropdowns, buttons and the List/Posters switch are one height (controlHeight: 44, 48
    on a TV) on My list, Browse, search, Downloads and person pages.
  - The Controls page draws keys as keys: [Alt] + [←], [→]. Screen readers read the words.
  - A mouse wheel's notch glides in 110 ms, the same distance, and notches add up. Fine steps,
    touchpads and less motion as before (smooth_wheel.dart; pages and the filter panel).
  - Lag: Home drew the whole page again at every frame, as its shelves never stop (about 230
    parts a frame); now each shelf's band, the hero's picture and the glow have their own
    layers (18 parts idle, 30 while scrolling). The filters work out each genre's, country's and
    network's slug once, share their value lists, keep the counts while nothing changes, and
    filter the list already sorted. Over 80,000 titles in a debug test: opening the panel
    700 to 300 ms, opening it again 140 to 0 ms, a pick about 100 to 85 ms.
- Built 7 Dec, after the deep dive (nothing committed or deployed; analysis clean; app, service
  and pipeline tests pass, apart from lane timing tests that fail only while the PC is busy):
  - Features: player touches (auto-skip intros with Undo, intro/credit marks, tap the clock,
    hold for 2×, double taps that add up, sleep timer "end of this episode" with a fade, zoom
    through a binge, "Enhance picture" with Anime4K and deband, smooth copy switches); lane
    (host memory per network, signed HLS links renewed, HLS/DASH warmed on the title page, disk
    store sized from free space, parallel HLS tests, fMP4 quality steps behind FastLane.fmp4Steps,
    off until tried with a real CMAF stream, debrid-aware checks before Play); pages (More like
    this, watched ticks and Up next, thumbs, Coming soon with air dates, Year in review,
    accessibility, F11 and Ctrl+F, TV recent searches); downloads and Android (free-space check,
    Pause all/Resume, Downloaded notice, lock-screen controls, new-episode notifications, VPN on
    Wi-Fi, sound with the screen off, TV My list row, TV global and voice search); Ask for a
    title (service, VPS Dashboard queue, app); Play on another device with the phone as remote;
    Watch together (SSE rooms, drift correction, reactions).
  - Volume: the app's own volume first (0-200% in 5% steps, a vertical two-layer bar like
    VLC), the device's only past the ends; the old boost settings dropped.
  - Controls (C1-C37), Home hero (H1-H7, Interstellar the default favourite, up to 5 pinned),
    directors and cast (P1-P10: the `people` table in the catalogue, person pages, credited
    search, sorts, People filter, follow, More info), Hindi dub names (N1-N5, the `search:dub`
    page, hand links from the dashboard written to /opt/watcher/data/hand-names.json), whole
    series queued at once with Remove all.
  - Catalogue: episode air dates (6th field), extra details keys, `people` (about 155 MB to
    download whole once, then patches), `search:dub`; the collector fetches TMDB alternative
    titles/translations and budget/revenue and refreshes IMDb's title.akas file.
  - Rollout, in order: service deploy (deploy.ps1; nginx changes for /64 keys, the auth zone and
    /v1/live); collector redeploy (MoviePedia: sh scripts/collector/deploy.sh); daily code
    (seed.ps1 -CodeOnly), then FORCE_BUILD=1 daily.sh; VPS Dashboard restart; the app release
    (rebuild the Android torrent .so and the Windows watcher-torrent.exe first).
  - Left: room codes as links (needs a link scheme); the hero's muted trailer.
    Room links built (8 Dec): watcher://join/<CODE> joins the room (after sign-in if needed;
    room_link.dart): Android intent filter through placeFrom, Windows HKCU registration (runner
    and installer) with the link handed to the open window by WM_COPYDATA, Linux .desktop %u and
    the instance socket, macOS CFBundleURLTypes (untested); the site's /join/<CODE> page opens it.
    Still to do: player_menu's Copy the code to give roomShareText (link and code).
  - U2 engine rebuild (7 Dec): FFmpeg n9.0.3 (76c070a), OpenSSL 3.5.10, zlib 1.4, HarfBuzz
    15.2.0, dav1d 1.5.5 in the Windows, Android and Linux engines (engine/out; 12 Nov's kept as
    *-prev); Windows and Linux played all 42 samples with HTTPS over HTTP/1.1, 2 and 3; Android
    built for three ABIs; the on-device engine test and the Mac build are still to do.
  - U3 (8 Dec): Flutter 3.50.2 (Dart 3.14.2) in the shared SDK, AGP 9.5.3, Kotlin 2.4.21,
    Gradle 9.9.3, media_kit pinned to 16ea556 (has #1435; iOS 15 / macOS 12 minimums), sqlite3
    3.9.3, xml 7.2.0, dbus 0.8.1; Linux Dockerfile and GitHub workflows on 3.50.2. 3.50
    deprecates `package:flutter/material.dart`; each import has an ignore line for now. Moving to
    `material_ui` is its own step (`dart fix --apply --code=migrate_design_widgets`, then check
    dialog backdrops, 32% instead of 54%). Release builds a little smaller (APK arm64 -164 KB,
    Windows -322 KB), new engines inside. Lane timing tests (lane_hls, lane_speed,
    net_speed_live) to rerun on an idle PC; Mac build unchecked.
  - U4 deferred: window_manager 0.7 / screen_retriever 0.4 tried and reverted. The old API only
    works through a deprecated bridge (window_bar.dart needs a rewrite), the native layer leaves
    0 px top border where flutter_window.cpp's kTopBorder assumes 1 (fullscreen 1 px off), it
    adds a 1.8 MB DLL, and Snap Layouts wouldn't show on Watcher's own buttons anyway.
- Built 7 Dec, the deep dive's bugs (E1-E10, P1-P12, S1-S9, A1-A12, D1-D6, V1-V8, U1; nothing
  committed or deployed). Tests and analysis pass. Highlights:
  - Service: deploy.ps1 no longer sends the catalogue when the VPS publishes it (-Catalogue
    sends it, under publish.lock with a swap); at most 2 scrypt checks at once; renew limited;
    IPv6 limits per /64 (also in nginx, api.abhiman.dev.conf, with a stricter zone for the
    sign-in routes; not tried on a real nginx); downloads stream from the opened file; one
    person's report no longer sets skip times for all; tidy prunes old rows. Needs a deploy.
  - Daily run: the version hashes the whole built catalogue (one patch on the first build);
    FORCE_BUILD and ALLOW_SMALLER; a guard on details, episodes, shelves and size; state files
    written then renamed, with dated backups; warnings for a stale collector and low disk;
    "published" only after a real swap; code.bad; --health; optional alert and heartbeat URLs
    (daily/alert.env). Roll out with MoviePedia/scripts/daily-vps/seed.ps1 -CodeOnly.
  - Torrent helper: the DHT answers no one and stores nothing (test); the in-app helper hands
    back its token and generation, a Starting state, no set_var(HOME), a token per helper, one
    retry at the idle cut-off; description cache capped at 64 MB; serde_json and url updated.
    The Android .so must be rebuilt (torrent/build-android.sh) and the Windows
    watcher-torrent.exe should be, before packaging; an old .so turns torrents off.
  - Player: intros found only from what's held, once per copy, skipped when times are known;
    the forced subtitle upgraded; exact switches; external tracks out of "In the file"; second
    language; sleep timer and brightness cleared; quiet quick-look reopen; sync tied to its copy,
    the sound delay and secondary-sub-delay; mute kept in mpv; hand marks first; seek on release;
    the menu clear of the cutout; TV overscan on the bars; Data Saver for HLS; hotspots metered.
    Playing speed sent to Android's and Windows' media controls.
  - Streaming: final 4xx fail at once; debrid decided by where links land, one account budget,
    the playing copy never tested; per-copy release keeps warm-ups; tests beside a film stored
    as floors; Retry-After; 12 s open deadlines; 1 s head start for the top copy; S9's list.
  - Pages: start over for series; Up next; My list sort, bulk actions and Undo; TV OK in
    dropdowns; Home's shelves never end (they go round again or borrow titles), reach every card
    by remote, and stop drawing when still; display-scaled positions; window buttons clear of
    Close; snackbars above the tab bar; sync retries and the offline note; the stuck first start
    offers Update; catalogue swap and update fixes; A12's list.
  - Downloads/Android/TV: TV row cleared on sign-out; waiting for a connection rather than
    failing; a fresh name after a reinstall; DASH byte ranges; HLS map changes refused; no
    background starts; one-tap updates on Android 12+; audio focus (pause for calls); Cancel
    first on TV.
  - Left: first-byte checks before Play (checkAll) still outside the debrid count; HLS tests
    one segment at a time; the loading circle shows over the old copy during a switch; titles
    only cleared from Continue watching still count as seen; Android 7 doesn't duck; the quick
    IntroDB ask can run beside the background one; the PC's scripts/daily.ps1 backup copy.
    - Built 8 Dec (nothing committed): checks before Play go through the fast lane
      (FastLane.check), counted with the films' connections on a debrid account and waiting
      for room; a resolver's first link is checked alone until it's known where its links land.
      During a switch the circle shows only once the old copy is gone or has stopped moving.
      Clearing a place now marks it as cleared on every device (its date ends in .5), and For
      you offers such titles again. Skip times: an ask for the same episode already under way
      is shared, in the app (SkipStore.ask) and the service (segments.js, needs a deploy).
      Already done on 7 Dec: parallel HLS tests, Android 7 ducking, and daily.ps1 (it no
      longer copies row-map.json; build-static.mjs keeps the dated backups).
- Phones with Android's three on-screen buttons (asked 7 Dec, from a screenshot): the choice
  sheets that rise from the bottom (the title page's Season, Browse's filters on a phone) kept
  clear of the keyboard but not of the buttons' bar, so the last choice sat under the buttons
  (a sheet's safe area covers only its top). They now keep clear of both (lib/browse/
  dropdown.dart); the app's other sheets already did.
- Quality lists (the player's Quality and Download's choice of copy) are again highest bitrate
  first, as before 1.0.18, which had changed them to the order of each copy's score; "Best for
  you" stays on the best-scoring copy wherever it lands (best_copies.dart's inBitrateOrder).
- Subtitles turned on at the start no longer pick a track inside the file that has no text to
  draw (a picture subtitle, as on Blu-ray copies) or only a few lines (forced, signs and songs):
  those showed nothing until subtitles were turned off and on. A full text track comes first,
  then an add-on's, then those; a picture subtitle chosen is drawn by mpv itself, so it shows.
- The catalogue's daily build makes the smaller format (2).
- Built 25 Nov (K1-K4, C2, C3; nothing deployed or committed):
  - K1: intros and credits found by sound (intro_finder.dart, a 32-band fingerprint every 0.1 s,
    every offset tried; 10 minutes fingerprinted in about 1 s, matched in 0.2 s; found within
    2 s on test episodes). After 10.5 minutes of an episode its first 10 are fingerprinted, at
    the end its last 7, from what the lane or file holds; not torrents, live or where data costs.
    Kept per series (intro_prints.dart), matched against the season's others.
  - K3: Skip times in the player's menu: Intro starts now, Intro ends now, Credits start now.
  - K2: POST /v1/segments/report (migration 6, segment_reports): served where IntroDB has
    nothing, when two people agree within 3 s, one strong match (0.8), or a hand mark from an
    account in WATCHER_SKIP_MARKERS (api.env). K4: a series with none asked again after 14 days
    while airing (was 30). Needs a service deploy.
  - C2: the daily pipeline on the VPS (MoviePedia/scripts/daily-vps, WatcherApp/tool/
    vps-catalogue.sh, runbook MoviePedia/docs/vps-daily.md): 03:45 UTC after the collector,
    retry 15:45, low priority, 5 GB cap, the served catalogue kept if a build fails; the PC no
    longer publishes Watcher's catalogue once it's installed. MoviePedia's catalog step moved
    to node:sqlite (13.6 GB peak to 1.2 GB).
  - C3: series airing now (an episode in the last 14 days or due in 7) looked at daily, and
    their IMDb episode rows (names, running times) sent again when they change.

## 1.0.18 (packaged 13 Nov, after 1.0.17 was published): this and everything below it
- Built on 12 Nov, third round: the smaller phone app and the lighter, faster app (Z1-Z5,
  O1-O17, O19-O21; O18 not done, see the plan). Nothing committed.
  - Size, for an arm64 phone: its own APK 20.8 MB (was 61.5 universal; universal now 60.7 with
    the new engine). libmpv 6.4 MB in the APK (13.4 unpacked; was 10.9 / 23.1), chosen FFmpeg
    parts, OpenSSL slimmed (mbedTLS would need FFmpeg's LGPL v3 switch: not done), checked
    with 42 sample files on the emulator. Torrent helper 3.4 MB (7.7 unpacked; was 4.4 / 10.4):
    TLS through ring; aws-lc kept, as it does the piece hashing. Cronet and cupertino_icons
    removed. Release builds obfuscated, symbols kept in dist/symbols/<version>
    (tool/package-android.ps1 makes all four APKs; self-update fetches the phone's own).
  - Catalogue format 2 (columns for the library's facts, details and episodes compressed): 169
    to 88 MB on the device, the library's read 850 to 484 ms. Built only with
    update-catalogue.ps1 -Format 2, after this release is out (older apps can't read it).
    Pictures kept: 150 MB on phones and TVs.
  - Service: the update list takes the three per-phone APKs (server/src/viewer.js); needs a
    deploy before they're offered.
  - Checks: 547 Dart tests (lane speed tests pass alone; they miss their bar in a full run while
    the running Watcher loads the PC); service 94/94; helper 26 and librqbit 62; the engine's
    format test; Windows release, Android debug and per-ABI release builds.
- Built on 12 Nov, second round (for the next release; nothing committed):
  - The loading circle: shown once a film plays only when it should be moving and its time
    hasn't for 0.6 s (WatchPageState.checkStall), and the waits and health line go by the same.
    media_kit's "buffering" follows mpv's core-idle, which is also on while a track or copy
    starts, after a seek, and in moments the picture goes on, so the circle often sat over a
    playing film (asked 12 Nov). Before the film starts, media_kit's still says it's loading.
  - Sound: a sound delay (-1 to +1 s, for the device), Clearer voices (the speech band lifted)
    and Night mode (loud parts pressed down, a limiter); after the syncer's meter in the chain.
  - A second subtitle language under the first, smaller (mpv's secondary subtitle; a track in
    the file in it, or the first an add-on offers).
  - Syncer: Sync to the voices early on hears four minutes ahead (a fifth, two, three and four
    fifths in; a hidden second player decodes each minute to a 16 kHz file, its loudness taken
    as the meter's; not on metered networks or torrents). A delay that changes part way (a cut
    with a scene more, breaks) is found stretch by stretch and written into the subtitle's times.
  - Downloads: the subtitle in the viewer's language (and English) saved beside each film, used
    offline and by the syncer. Android 14+: downloads run as a user-initiated data transfer job,
    with no daily limit, carrying on by themselves when Wi-Fi comes back.
  - Android TV: the screen switches to the film's frame rate (as the TV's setting allows),
    given back on closing; titles in progress in the TV's Continue watching row, opening on tap.
  - Engines: FFmpeg pinned to release/9.0 (d838f9f) for Windows, Linux and the Mac script;
    Android on our own engine (engine/android.Dockerfile: mpv 0.42, FFmpeg release/9.0,
    OpenSSL 3.5 checking certificates against Android's store, ebur128 and the other filters
    media_kit's lacked, so syncing by ear works there now). APK about 11 MB bigger per ABI.
    media_kit and media_kit_video from main (c533e44) for #1440 and #1446. Linux: one Watcher at
    a time (a lock and a socket), a second launch bringing it forward or opening once the
    closing one has gone, as on Windows.
  - Checks: 544 Dart tests pass; the engines' smoke tests (Windows, Linux, Android 15
    emulator incl. HTTPS and mediacodec-copy); Windows release, Linux and Android builds.
  - Not tried on a real phone or TV. Desktop engines have no libxml2, so FFmpeg's own DASH
    reader is off there (the lane makes DASH into HLS; only live DASH played directly is
    affected).
- Built on 12 Nov, from "films start within 1-2 s", the deep dive, phones, C at once and the
  subtitle syncer (all for the next release; nothing deployed or committed):
  - Start: Info's "Started in" (Play to the first frame drawn, with the list, opening and length
    times; also logged as watcher-start for adb logcat). The copy Play would start on gets ready
    on the title page (its start, end and resume stretch, through the lane; not on metered
    networks; let go after 3 min). A resume lands on the keyframe before the saved place. The
    engine's setup runs beside asking and ranking. Play's race goes through the lane's own
    connections, the winner's kept. HLS, DASH, .ts and .avi open on a 1 s look at their tracks
    (again with the full one if a track was missed). A slow line waits 3 s to start, not 6.
    Torrents: ready on 12 s of film or 1.3x speed over 1 s, read every 250 ms; the top torrent
    peeked warm (ends and resume span, peers kept) from the title page on Wi-Fi. Service: 1 s
    grace for slower add-ons; the title page asks after 200 ms; a poster rested on 400 ms asks
    for the list only (tests and getting ready wait for its page).
  - Torrent helper: B1 (64 disk-read places, film connections capped at 40), B2 (/stop, called
    8 s after the player closes, at once on moving to another kind of copy), B3 (/pause from
    downloads paused, held or waiting for Wi-Fi), B4 (passing /open failures retried), B5
    (download reads in the background), B6 (a folder per torrent), and the smaller list;
    cargo updates (U4).
  - Streaming: B7-B15 and the smaller list (lane agent; 109 lane tests); B10-B12, the HLS
    picture by the screen's short side, and the resume part by the saved length, in the player.
    A wrong size from an add-on no longer fails the speed test.
  - Player: B16 (the menu takes the keyboard only when opened by a key), B17 (Play during the
    countdown is the next episode, Space and media keys too), B18, B19, B21, B22, B23 (seeking
    back cancels the countdown; Android Back stays), B24 (the sleep timer carries to the next
    episode and clears when it fires), and the smaller list: Ctrl/Cmd/Alt+letter left to the
    system, brightness kept for the next episode, "Still watching?" in the mini player, a
    subtitle landing during a copy switch, the system's position after a seek, onStarted after
    dispose.
  - C at once: the subtitle C would turn on is put in the player hidden (an add-on's file
    fetched ahead, not under Data Saver; a track in the file chosen as it opens), so C only
    starts drawing. A C pressed before any came goes on once they do (B20).
  - Phones: no fullscreen button; always sideways in the player, upright again on closing or the
    mini player. The menu at most 360 wide at the right edge, taller when sideways.
  - Subtitle syncer: FFmpeg's ebur128 meter in the sound's filters (sound untouched; checked on
    the Windows engine, readings every 0.1 s as JSON, 0.3 s ahead of the playhead, corrected).
    Speech is loudness well above the film's background. After 3 min heard (then each minute,
    to 15 min) the subtitle in use and up to 5 others in its language are compared at every
    delay to +-60 s and at the usual frame-rate ratios; the best sure fit is applied (sub-delay,
    times rewritten for another frame rate, another subtitle only when clearly better), with
    "Subtitles synced to the voices: moved 2.3 s later". Timing menu: Sync to the voices, Undo
    sync, Sync by itself on/off. Not done: a cut in the middle (one delay for the whole film),
    sampling stretches ahead of what's played, and checking the 0.3 s lead on Android.
  - Downloads and Android: B25-B29 and the smaller list (downloads agent). B30 isn't a crash:
    Android clears the "must call startForeground" flag before it refuses. B28 only on Android
    15+: downloads waiting for Wi-Fi there carry on when Watcher is opened.
  - App and service: B31 (sign-in count by name and address), B32 (a replaced renewal token
    keeps working a day, until the new session is used; only the service's own refusal signs
    out), B33, B34 (a new catalogue checked before use; a broken one dropped at start), B35
    (unsent changes kept per account), B36 (repeat progress saves don't redraw pages; the store
    written off the screen's thread; progress bars on cards catch up at the next real change),
    and the smaller list (sync with If-Match, fresh=1 limit, skip times by turns, reopening on
    Windows, broken saved posters, update's closing save, search not pulling off a title).
    Node 24.22.3 (U1). Service migration #5 (adds devices.renewal_dropped). Needs a deploy.
  - Checks: 531 Dart tests pass; server 94/94; helper 25 and vendored librqbit 62 pass; Windows
    release and Android debug build. Nothing tried on a phone yet.
- Cronet is off on Android by default: the lane uses dart:io there as on computers, the same
  path the copy tests use. Built with --dart-define=laneCronet=true it comes back, with the
  4 s fallback below.
- Every copy is tested at once. The first-byte check of each copy in the player: all at once
  (was six at a time). The speed tests before Play: every copy (was the best six, three on
  mobile data), all hosts at once and two at a time on one host (one on a debrid host), each
  reading its share of 24 MB (6 MB on mobile data), from 512 KB to 2 MB (256 KB to 1 MB).
  Tests side by side share the line, so a copy that came near the fastest is kept as "at least
  this fast", never folded away as too slow, and its speed isn't given to the host; a copy
  well under the fastest was held back by its own host, and its speed stands. Torrents: the
  first six looked at side by side (was two, one after the other, 10 s each).
- Known: lane_speed_test's capped-connection case fails on this PC (10.2-10.7 MB/s against a
  bar of 11.6), alone too; nothing changed today touches it. To look at.
- Phones: Cronet that gives no answer within 4 s for a host it hasn't answered for before
  hands the request to dart:io at once and leaves that host on dart:io; when no host has
  ever answered over Cronet and two have stalled, Cronet is off for the session. Before, a
  stalled Cronet waited out the lane's 10 s for each copy, which the player took for a dead
  host, so a phone could try copy after copy for about a minute.
- While the player's menu is open, Skip intro, Skip recap and Next episode sit just left of it,
  level with its foot, rather than hiding (shrunk if the window is narrow). Phones still hide
  them, as the menu covers the bottom there.
- C (and the remote's subtitle key) says what it did: "Subtitles on, English" or "Subtitles
  off". A line shows only while someone speaks, so a press in a quiet moment looked like nothing
  and the next press turned them off. A subtitle that finishes downloading after Off or another
  choice no longer replaces it; one that fails to load turns off, so the next press tries again;
  a press before any subtitles arrived turns them on once they do.
- The line over the timeline ("40 s loaded, coming in 3× as fast as it plays") is read every
  second, and shows whatever the film is doing. It was read only by Auto's check every 5 s,
  which skipped a paused film, one stopped to load, and every torrent, and it redrew only as
  the film moved, so it often never showed, or showed the copy before's numbers.
  When mpv's own figure for what's loaded is missing (its manual warns it often is, even with
  plenty loaded), it's worked out from the end of what's loaded less where the picture is;
  Auto's check uses the same, so it no longer reads 0 s ahead on those copies.
- Skip intro, Skip recap and Next episode stay for the whole part (they went after 8 and 10 s).
  The fill shows how far through the part the film is, following its place: it stands still
  when paused and keeps step after a skip within the part. Used, a button stays gone until the
  viewer goes back before its part.
- The keys reach the player even when the keyboard's focus was lost (after Alt+Tab, the Start
  menu, a notification or the switch to fullscreen, Flutter takes it away and gives it back
  only in some cases): the key takes the focus back and works at once. The arrows also seek
  when the volume slider holds the focus (Windows' accessibility tools give it that), rather
  than changing the volume. Fixes the arrows, C and Space "often" doing nothing.

## Planned: stream start, second pass (12 Dec, after 1.0.22)

Findings:
- The 403 from pixeldrain is "max_concurrent_downloads" (too many connections from this IP),
  not "link expired"; the lane treats every 403 as the host's final word and drops the copy.
- pixeldrain measured here: 0.6–3.6 s to first byte, 0.1–6.4 MB/s, very uneven, slow on files
  it hasn't served lately; free use is 5–6 GB a day per IP, then 1 MiB/s.
- Nothing compares a copy's bitrate (size / runtime) with what its host delivers: picks use line
  speed (26 MB/s), a 4K remux gets a bonus, the race takes the first copy alive.
- Opening a film fetches ~5 parallel 4 MB parts at once; on a host that caps the IP, the bytes
  mpv waits on get a fifth of the speed.
- Host records are kept under hubcloud's name, not where the link lands (pixeldrain, R2).
- The "start" figure leaves out the list and the race, and stops at "length known", not the
  first frame.

Plan, in order:
1. Read 403 bodies: max_concurrent_downloads -> fewer connections, as a 429; captcha, limits,
   hotlink, Drive downloadQuotaExceeded -> next copy at once.
2. Measure the real wait (Play pressed to first frame), per step, in health.
3. Pick by host speed: a copy's bitrate must fit 1/1.3 of its landed host's speed; no 4K bonus;
   the race passes a copy only if its first 1 MB arrives fast enough for its bitrate.
4. Open in order on capped or slow hosts: 1 MB first request, header, then Cues, then the resume
   part; the rest waits for the first frame.
5. Host records by landed host.
6. Lists ready sooner: Continue watching lists asked for when Home loads; posters at once on
   hover; the server waits for an add-on the viewer plays from.
7. Lighter title-page warm-up: header, Cues and 4 MB at the resume point, kept if partial.
8. After start: Auto goes up only on arriving speed; down at once after 2 stalls in 90 s.
9. Debrid: one racer per account.

## Decided 12 Dec, for 1.0.23 (held until all are in)
- Every source tested together at Play (up to each host's connection limit).
- Debloat cuts: audio row in Subtitles, zoom slider, My list sort by people, "mini player on top"
  switch, Direct to screen (automatic), tap-to-join links (room and invite), subtitle
  pre-listening, touch lock. Subtitle timing becomes - / + buttons with an editable step.
- Stars on phones too, reworked everywhere: pure white, three sizes, all twinkle, rare glint, gentle
  depth on scroll (about a third of the scroll speed), no shooting stars, new positions each time a
  page opens; one shared clock, still when hidden, playing, on battery saver or reduced motion.
- Watch together redesign (code-only, equal members, speed nudges, 10 s wait for loaders, Behind +
  Catch up, member states chip), built before 1.0.23 ships.

## Decided 13 Dec, for 1.0.24

- Nothing played on a slower Wi-Fi after 1.0.23: Play read up to 64 copies at once (half a
  megabyte each) while a torrent peek ran. Now, with no copy known good, Play starts on the light
  copies (720p, else the next size up, else the sharpest below: Weighing.lightStart), racing at
  most 6 of them, 3 at a time; the warm-up before Play readies that copy, and no torrent peek
  runs while one is offered. Auto then climbs one size at a time while the film plays
  (nextHeight in adapt): 720p, 1080p, 4K. Worked until 1.0.18 (one copy at a time).
- Big screens (1280 and wider) and TVs: the header's wordmark, links and icons centred together;
  Home's shelves in the page's centred 1600 column like every other page. Headings stay left
  within the column.
- Home's hero and a title page's hero on computers and TVs: title, facts and buttons in the
  middle of the picture's left half, halfway down, their lines on one left edge (heroWordsAt),
  never inside the page margin. Centring the text in the middle of the picture was tried and
  turned down (13 Dec). Phones keep their hero as it was.
- Continue watching stays as it is (asked 13 Dec).

## Decided 15 Dec, for 1.0.25

- While a film plays, Auto moves straight to the sharpest copy the speed carries (adapt, most:
  sharpest), not a size at a time as 1.0.24 did. The start stays on 720p (lightStart).
- Copies are no longer all checked once the picture shows ("Checking 56 more…"): only the copy
  opening, and once it plays, the sharper copies the speed carries (upCopies), sharpest first,
  3 at a time, re-asked every 5 s as the speed changes; testAhead reads only those too. Others
  stay unchecked and can still be chosen in the Quality list (it hides only those being checked).

## Decided 15 Dec: back to 1.0.18's stream finding (for 1.0.26)

What made 1.0.18 start fast, now brought back:
- The race at Play: the top 3 (2 where data costs), a quarter second apart (Happy Eyeballs); a
  web file only opened through the lane, its host's answer alone, no half-megabyte read; the
  first that answers well plays at once (tester.dart's race). Gone: racing up to 64 (later 6),
  the 1.3x speed bar at Play, per-host race limits, and waiting on better-ranked copies
  (raceLead).
- The start copy: the sharpest the measured speed carries (autoStart); 720p first only while the
  speed isn't known. The title page's warm-up readies that same copy (Weighing.speedStart).
- The server's list wait: 1 s after the first add-on with something to play, for every add-on
  (LONG_GRACE_MS = GRACE_MS; was up to 3 s for add-ons the viewer relies on).
Also in 1.0.26: the circle cleared once a new copy's time moves; mid-film switches only to a
copy proven first (a web file's stretch fetched ahead, a torrent the helper found shared and
fast enough), back to the working copy after 8 s (15 for a torrent) if one still fails, and a
copy that failed isn't tried again; no copy ever leaves the Quality list; the next episode's
list asked ahead without testing its copies (tests start when a page opens, or at Play).

## Planned: faster stream finding, next (15 Dec; nothing below is built yet)

1. Race on the title page, not at Play: the page already asks for the list and tests the copies
   200 ms after it opens; run the quick race there too, so Play opens the winner at once.
2. The list from the server at once from its cache, refreshed behind (stale while revalidate),
   for titles asked within the last hour; Play never waits on the add-ons for a title just seen.
3. Connect early: on a page opening, open the TLS connection to the hosts of the top two copies
   (and the debrid service), so the race's first answer saves a round trip or two.
4. Remember per add-on and per host how often its copies started first time, and rank by it
   (the host record has speed; add "started first time").
5. One number to compare versions: time from Play to the first picture, kept on this device for
   the last 50 films with what was raced, so a change that slows starts shows at once.
6. HLS/DASH copies: open them with the lane's quick start (first segments in parallel) in the
   race too, rather than a separate quick read.

Found while testing 1.0.26 (16 Dec, lane_start_test):
- The race opens only the best-ranked web file through the lane; the others get a 64 KB read of
  their own (on a debrid account counted by roomFor). All three through the lane held the
  winner's first picture back to 3.5 s.
- No speed hint ([need]) at the race's open for a known plain host (it opened in order, slowly);
  one for an address whose landing isn't known yet, which keeps a debrid account within three.
- The race never takes two copies from one source (raceTop): when the best share a debrid
  account, the next from elsewhere fill in (from the first 12).
- Nothing is checked while a copy opens: a check of the copy opening took the connections its
  start needed.

## Decided 16 Dec, for 1.0.27 (from reports/Fast reliable source picking.md)

- The server answers after 1 s; a slower add-on goes on asking and a repeat ask joins it
  (asksUnderWay). The app asks again each second for 5 s and adds what's new (askMore).
- Start headroom: a film starts on a copy needing at most 60% of the measured speed, 50% past
  25 Mbps (remux peaks); Auto moves up as it plays, proven first.
- A short clip in the film's place (an add-on's "link expired / not cached" video) is skipped:
  a file under a tenth of the size listed (over 200 MB), or a length under half the running time
  and under 5 minutes (placeholder, onStarted).
- 8 s to the first picture when other copies wait (20 s for the last one).
- A struggling film moves down without the proof an up-move needs (moveWhenReady's down).
- No loading circle while the film's time moves (filmMoving).
- Audio has its own button beside Subtitles.
- Start log on each device (starts.json, the last 100, hosts only): timings, the copy, what was
  passed over and why.
- The next episode's list asked 10 minutes before the end.

## Planned next, from the report (not built)

- Deadlines by stage: 3 s with no first byte, then the next copy; a 20 s total before showing the
  list with the failures marked, and a visible Skip during a start.
- Rank by what this device decodes: Dolby Vision profile 5 without gpu-next, AV1 on boxes with
  no AV1 decoder, TrueHD-only sound, 4K on low-RAM boxes, lower.
- Sustained speed for pricing heavy copies: at least 2 s and 4 MB, the lower of two moving
  averages; in the first minute, a lighter copy if the buffer grows slower than real time.
- A failed host demoted for the session and left out for 5 minutes.
- Tune all of the above from the start log.

## Decided 16 Dec, for 1.0.28

- A switch between copies mid-film never shows black: where two engines fit (not a TV, a box
  short of memory, or a phone drawing straight to the screen), the copy taking over opens in a
  second engine, silent and unseen, waits 2 s ahead of the film with its picture ready, and
  takes over as the film reaches it (twoPlayers, playsOn, swapTo); one that doesn't play within
  12 s is closed and the film goes on (stayOn). Elsewhere the last picture is held still over
  the switch (frozen). Checked in a preview build with two archive.org copies (WATCHER_SWITCH).
- The search box: its suggestions are part of its own taps (TextFieldTapRegion), so a click on a
  recent search no longer takes the cursor away first on a computer; a press anywhere in the
  box puts the cursor in it.
- Subtitles start off with every film; one chosen in a film is kept across its copy switches.
- A copy chosen by hand is tried whatever was held against it this film.
- The Quality menu's "Picture size of this copy" is gone.

## Decided 17 Dec, for 1.0.29 (from the device start log and a four-part player audit)

- The start log on the owner's PC showed nearly every web copy left as "It wouldn't play" 1.5 s
  in: engine.open set demuxer-lavf-probesize=0 (mpv wants >= 32) and audio-files='' (opens a
  file named ""), and the error listener took any error as the copy failing. Now: FFmpeg's 5 MB
  probe, the audio list cleared everywhere, harmless messages ignored (harmlessError), and a copy
  fails on an error only if its length isn't known by the grace.
- Start pick (autoStart, speedStart): not dead, uncached, cams or Dolby Vision only; no sharper
  than the screen. Torrents +80 in the score, uncached +250. A read under 512 KB gives no speed.
  startSpeed is smooth past 25 Mbps (half of what's above it).
- Lane: the host's 10 s start after the wait for debrid room; hosts not known yet open in
  parallel; a check older than a minute isn't reused as a known size (it let dead links win).
- A failed switch stays on the copy playing (skipStream → stayOn), and stayOn puts back what
  that copy had (lane address, torrent watch stopped, subtitles); no slow-start move mid-film;
  the standby engine draws no subtitles of its own; HiddenPicture follows the engine; no second
  engine where pictures draw straight to the screen; a paused swap isn't moved 2 s on; the old
  engine is muted before the new one is heard.
- A copy left at the start stops fetching before the next opens; add-on headers go with the
  Media so a reopen in the same engine keeps them.
- Home/UI: New on Watcher only titles out; shelves move under the mini player, stars and lists
  too (filmsInFront); shelves start a step past the window's edge; posters over their title
  card; the hero fades to nothing at its foot; the header's links anchored in the middle;
  filters an icon in the search box.

## Planned next (from the audit, not built)

- Torrents: the stall and slow-start guards before helper.open; ~15 s to open when web copies
  remain; remember a dead magnet; torrentWorks proving the stretch the film will reach.
- Lane: a dead host mid-film answered with an error rather than dropped 206s; 403 after a
  redirect retried from the host's own address; keepOnly sparing switch warms; stopOpening for
  race losers; the race's lane open reused by load.
- Picking: per-host speed only from tests run alone; GoodCopies by how long the copy itself
  played; the landed host as the race's key.
