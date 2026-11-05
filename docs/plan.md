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
- **U1.2 (S):** add a runner switch to turn Impeller off, for black video or crashes, and test each OS.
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
- Flutter 3.47.9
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
