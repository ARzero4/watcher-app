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

## Decisions only you can make

These steps are blocked until you decide.

1. **Commit and push WatcherApp** to the private repo (F35, the biggest risk). Nothing is under version control or copied off this PC.
2. ~~**Offline use**~~ **Decided 2 Nov: downloads are permanent.** A signed-in device that can't reach the service opens anyway, with no time limit, and downloaded films play (F6, done). Still open: on Android, uninstalling the app deletes its downloads, because they sit in the app's own storage (see batch 8).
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
| A15, A16, A17, A18 | Screenshots, backup rules, Back in the filter sheet, stale docs. | As listed in the round 2 notes. | S |
| — | Downloads must be permanent, but on Android they are deleted when the app is uninstalled. | Offer saving to the phone's shared Movies/Watcher folder through MediaStore, played through a file descriptor. | M |
| U1.3, U1.4, U1.6 | Developer verification, AGP 10 removing opt-outs, an implicit target SDK. | Register the package. Test the two flags on AGP 9.5. Pin `targetSdk = 36`. | S–M |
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
