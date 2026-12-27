# Releases

## Updates (how friends get a new version)

Since 1.0.1, Watcher updates itself from Watcher's own service; nothing goes through GitHub.

1. Raise `version:` in `pubspec.yaml`, both parts (`1.0.1+2` to `1.0.2+3`), and the same
   x.y.z as `appVersion` in `lib/shell/update_check.dart`; a test checks they match. Android
   needs the number after `+` to rise.
2. Build the packages into `dist\final`: Android with `tool\package-android.ps1`, which makes
   `Watcher-<version>-android.apk` (every kind of phone) and one per kind, `-android-arm64.apk`,
   `-android-arm.apk` and `-android-x64.apk` (each phone updates to its own); and
   `-windows-setup.exe`, `-windows-portable.zip` and `-linux-x86_64.AppImage`. Builds are made
   with `--obfuscate`; keep `dist\symbols\<version>` for reading crashes. The Windows
   files must be signed with Watcher's certificate, or the apps refuse them.
3. Run, with a line on what changed:

   ```powershell
   powershell -ExecutionPolicy Bypass -File tool\publish-update.ps1 -Notes "Faster streams."
   ```

   It uploads them to `/opt/watcher/data/releases` on the VPS, checks each arrived whole,
   switches `latest.json` over last, and keeps only this version and the one before.

The service hands `GET /v1/update` (what's newest) and `GET /v1/update/file?name=` (only the
files `latest.json` lists) to signed-in devices. Each app asks at start, every 6 hours and when
it comes back to the foreground, downloads its own package in the background (a phone only on
Wi-Fi, unless the viewer taps Update), checks its size and SHA-256, and then:

| System | Install |
| --- | --- |
| Android | Android's own installer. It asks once to allow installs from Watcher, then to confirm; from Android 12 an app that installed itself updates without asking. The APK must be signed with Watcher's release key. |
| Windows, installed | The setup runs silently once Watcher closes, keeping the folder and choices, then Watcher opens again. It must be signed by Watcher's certificate (`windowsSigner`). |
| Windows, unzipped | The zip is unpacked, its `watcher.exe` must be signed by Watcher's certificate, and the files are copied over the old ones once Watcher closes. |
| Linux | The new AppImage replaces the old file and opens. A copy that isn't an AppImage can't update. |
| macOS | The disk image opens for the viewer to drag Watcher across. |

The first time, friends still install 1.0.1 by hand, as 1.0.0 can't update itself.

## Share links (how a friend gets Watcher the first time)

```powershell
powershell -ExecutionPolicy Bypass -File tool\share-link.ps1                   # 15 downloads, 30 days
powershell -ExecutionPolicy Bypass -File tool\share-link.ps1 -Downloads 5 -Days 7 -Label "Ravi"
powershell -ExecutionPolicy Bypass -File tool\share-link.ps1 -List             # every link and its count
powershell -ExecutionPolicy Bypass -File tool\share-link.ps1 -Off <id>         # turn one off
```

The link, `https://api.abhiman.dev/v1/get/<code>`, opens a page of whatever was last published
with `publish-update.ps1`: Windows (installer and portable), Android, Linux, and Mac once there
is a Mac package. The code is 32 random characters that nothing lists or links to, and the
service keeps only its hash. The page and files ask not to be indexed, cached or referred, and
one address can open links at most 60 times an hour. Each download started counts; carrying on
an interrupted one doesn't. A used-up link says so; a wrong, ended or turned-off one answers as
if it never existed. Friends still need an invite code to make an account.

## GitHub releases (not used now)

Watcher's source lives in the private repository `ARzero4/watcher-app`. The workflow below can
publish finished apps to the public repository `ARzero4/watcher-releases`; Watcher is shared
privately instead, so it isn't used.

Pushing a tag such as `v1.2.0` runs `.github/workflows/release.yml`, which:

1. runs the Check workflow (below) and checks that the tag matches `version:` in `pubspec.yaml`;
   no app is built unless both pass
2. builds the playback engine (our own LGPL libmpv) for Windows, Linux and macOS, or reuses
   the cached one if its recipe hasn't changed
3. builds the torrent helper and the app for each system, with the version built in
4. packages and signs them, in separate jobs (see "How the signing key is kept safe"):

   | File | What it is |
   | --- | --- |
   | `Watcher-windows-setup.exe` | Windows installer, installs for the current user, no admin needed |
   | `Watcher-windows.zip` | Windows portable copy: unzip anywhere and run `watcher.exe` |
   | `Watcher-x86_64.AppImage` | Linux |
   | `Watcher.dmg` | macOS 12 or later, Apple silicon and Intel in one app |
   | `watcher-signing.cer` | the public half of Watcher's signing certificate |
   | `SHA256SUMS.txt` | checksums of all of the above |

5. creates the release `v1.2.0` in `ARzero4/watcher-releases` with those files.

`.github/workflows/check.yml` runs on every push and pull request, and as the first step of
every release:

- `flutter analyze`, then the app's tests against a local copy of the service (never the live one)
- the service's tests (`node --test`, Node 24)
- the torrent helper's `cargo test --release`, and `cargo deny check advisories` against the
  RustSec database. RUSTSEC-2026-0293 (ringbuf 0.4.8) is ignored because the affected code isn't
  reachable from the helper; the reason is written next to the ignore in `check.yml`.

### How the signing key is kept safe

- **Build jobs never see a secret.** The jobs that build the apps run third-party actions
  (Flutter and Rust setup) and upload the apps unsigned.
- **Signing jobs run nothing third-party.** `sign-windows` and `sign-macos` use only GitHub's own
  `actions/checkout`, `actions/download-artifact` and `actions/upload-artifact`, plus our scripts.
  When their certificate secrets load successfully, they sign (Windows: `signtool` by thumbprint
  from the user certificate store, key non-exportable; Mac: `codesign` from a temporary keychain)
  and check the signatures. If a certificate is absent or cannot be loaded, the workflow warns and
  packages unsigned; unsigned Windows builds cannot be installed by Watcher's self-updater. Signing
  on a Mac needs a Mac, so `sign-macos` is a second macOS job rather than steps in the build job.
- **No shared caches.** Release builds download the Flutter SDK fresh and build Rust code from
  scratch, so nothing the Check workflow caches can end up in a signed app. (The engine caches
  are written only by the release workflow's own engine jobs.)
- **Pinned actions.** Every `uses:` names a full commit SHA, with the version in a comment. To
  update one, look up the new tag's commit with `gh api repos/<owner>/<repo>/git/ref/tags/<tag>`
  (for an annotated tag, follow it with `gh api repos/<owner>/<repo>/git/tags/<sha>`) and change
  both the SHA and the comment.
- `RELEASES_TOKEN` is used only by the `publish` job, which also runs only GitHub's own actions.

## Cutting a release

1. Set the new version in `pubspec.yaml`, for example `version: 1.2.0+1`. Only the `1.2.0`
   part matters; the build number is set by the workflow.
2. Commit, then tag and push:

   ```sh
   git commit -am "Release 1.2.0"
   git tag v1.2.0
   git push origin main v1.2.0
   ```

3. Watch the run under **Actions** in `watcher-app`. When it finishes, the release is at
   `https://github.com/ARzero4/watcher-releases/releases`.

To build without publishing anything, open **Actions > Release > Run workflow**, leave **publish**
unticked, and choose **macos-linux** to skip the already-built Windows package (or **macos** to
skip both Windows and Linux). The packages are kept as artifacts of that run for 90 days.

If a tag was pushed by mistake before the release was published, delete it with
`git push --delete origin v1.2.0` and `git tag -d v1.2.0`. A release that was already published
can be deleted from its page in `watcher-releases`.

Builds take time: the first run of each engine takes roughly an hour, later runs reuse the cache
(it is keyed by the recipe files, so changing a version in `engine/` rebuilds that engine). On
a private repository, GitHub counts each macOS minute as ten minutes of the monthly allowance,
so the first Mac engine build uses a large share of a free account's minutes. The apps themselves
are built without caches (see below), which adds a few minutes per system to every release.

## One-time setup

Do these once, in this order.

### 1. The public releases repository

Create `ARzero4/watcher-releases` on GitHub as a **public** repository and tick **Add a README**
(releases need at least one commit to attach their tags to). Nothing else goes in it.

### 2. The token that lets the build publish there

GitHub **Settings > Developer settings > Personal access tokens > Fine-grained tokens >
Generate new token**:

- Resource owner: `ARzero4`
- Expiration: up to a year (set a reminder to renew it)
- Repository access: **Only select repositories**, `ARzero4/watcher-releases`
- Repository permissions: **Contents: Read and write** (Metadata: Read-only is added
  automatically). Nothing else.

In `ARzero4/watcher-app`, **Settings > Secrets and variables > Actions > New repository
secret**, name it `RELEASES_TOKEN` and paste the token. (A classic token with only the
`public_repo` scope also works, but it can write to all your public repositories.)

### 3. The signing certificate

Needs the GitHub CLI, signed in (`gh auth login`) as an admin of `ARzero4/watcher-app`. On the
Windows PC, from the project folder:

```powershell
powershell -ExecutionPolicy Bypass -File tool\make-signing-cert.ps1
```

It makes the certificate `CN=Watcher (ARzero4)`, valid for five years, and:

- sends the private key (as a password-protected pfx) and its random password straight into the
  four secrets below, through `gh`'s standard input. The password is never written to disk or
  shown, and no pfx or password file is kept.
- keeps the key in your own Windows certificate store (`Cert:\CurrentUser\My`), marked
  non-exportable, so you can sign local test builds with
  `tool\package-windows.ps1 -SignThumbprint <thumbprint>`.
- writes only the public certificate, to `%USERPROFILE%\.watcher-signing\watcher-signing.cer`,
  and prints its thumbprint. Send friends that thumbprint through a different channel than the
  download (a chat message, say), so they can check the certificate they download.

The same certificate signs both systems. There is deliberately no backup: GitHub never shows a
secret again and the store copy can't be exported. If the secrets are lost, or the certificate
expires, run the script again with `-Force`. It replaces the secrets and the store copy, and
friends then check and import the new certificate.

Where the key lives, honestly: in your Windows certificate store (encrypted by Windows for your
account; "non-exportable" is enforced by Windows, so a program running as you can still sign
with it, and one running as administrator could extract it), and in GitHub's encrypted Actions
secrets, from which GitHub's build machines load it during the signing jobs of each release.
Anyone who can push to `watcher-app` can write a workflow that uses it, so keep write access to
yourself and your GitHub account behind two-factor sign-in.

Without these secrets the workflow still works: Windows builds come out unsigned and Mac builds
are signed "ad hoc", with a warning in the run.

### Summary of secrets in `ARzero4/watcher-app`

| Secret | Value |
| --- | --- |
| `RELEASES_TOKEN` | fine-grained token, Contents read/write on `watcher-releases` only |
| `WINDOWS_CERT_PFX` | the certificate and key as a base64 pfx, set by `make-signing-cert.ps1` |
| `WINDOWS_CERT_PASSWORD` | the pfx password, set by `make-signing-cert.ps1` |
| `MAC_CERT_P12` | the same pfx as `WINDOWS_CERT_PFX` |
| `MAC_CERT_PASSWORD` | the same password as `WINDOWS_CERT_PASSWORD` |

## What signing does and doesn't do

The apps are **self-signed**: signed with Watcher's own certificate rather than one bought from
a certificate authority (Windows) or from Apple's paid developer programme (Mac).

- **Windows.** `watcher.exe`, `watcher-torrent.exe`, `libmpv-2.dll`, the installer and its
  uninstaller are signed, with a timestamp so the signatures stay valid after the certificate
  expires. Anyone can see in a file's Properties > Digital Signatures that it was signed by
  "Watcher (ARzero4)" with the certificate whose thumbprint Abhiman sent, and any change to a
  signed file makes Windows report the signature as invalid. That check is the real benefit.
  Because the certificate is self-signed and friends don't add it as a root authority (see
  below), Windows never treats the signature as fully verified: some dialogs still say the
  publisher couldn't be verified. **SmartScreen still warns** ("Windows protected your PC"),
  because it goes by a file's download reputation, not by certificates a user has trusted; no
  step a friend takes removes that. The warning tends to fade as more people run the same
  release, but there is no guarantee.
- **Mac.** Gatekeeper only accepts apps signed with an Apple Developer ID and notarised by
  Apple, which needs the paid programme, so friends will see a warning the first time either
  way. The self-signed certificate still helps: the app keeps the same identity from one version
  to the next, so macOS remembers what it was allowed to do (and its saved keychain entries) after
  an update. There is no notarisation and the hardened runtime is off.

## Instructions for friends

Send these along with the link to `https://github.com/ARzero4/watcher-releases/releases/latest`.

### Windows

**Once, before the first install: check Watcher's certificate and add it to your Trusted
Publishers.** Download `watcher-signing.cer` from the release page. Check that its fingerprint
matches the one Abhiman sent you (in a message, not on the release page): in PowerShell,
`(Get-PfxCertificate "$HOME\Downloads\watcher-signing.cer").Thumbprint`. If it doesn't match,
stop and ask. Then paste this line into PowerShell (no admin needed; it only affects your own
account):

```powershell
Import-Certificate -FilePath "$HOME\Downloads\watcher-signing.cer" -CertStoreLocation Cert:\CurrentUser\TrustedPublisher
```

Without PowerShell: double-click `watcher-signing.cer` > **Install Certificate** > **Current
User** > **Place all certificates in the following store** > **Browse** > **Trusted
Publishers** > Finish.

What this does and doesn't do:

- It adds Watcher to your account's list of publishers you have chosen to trust. It does **not**
  make Watcher's certificate a root authority, which is deliberate: a root authority can vouch
  for other certificates, and Watcher's key is stored with GitHub to sign releases, so the less
  your PC lets it vouch for, the better. Don't add it to "Trusted Root Certification
  Authorities".
- On its own it changes little that you will see. Windows only treats a signature as fully
  verified when the certificate leads back to a root authority it trusts, so some windows may
  still say the publisher couldn't be verified, and **SmartScreen still warns** the first time
  ("Windows protected your PC"), because SmartScreen goes by how often a download has been seen,
  not by certificates you trust.
- What protects you is the check: before running a new version, right-click the installer or
  `watcher.exe` > **Properties** > **Digital Signatures**. The signer should be "Watcher
  (ARzero4)", and **Details** > **View Certificate** > **Details** > **Thumbprint** should be
  the fingerprint you were sent. If a file was changed after it was signed, Windows says the
  signature is not valid.

Watcher's private key is kept in Abhiman's Windows certificate store and in the project's
encrypted GitHub secrets, which GitHub's build machines use to sign each release. To undo the
import later, run `certmgr.msc` and delete "Watcher (ARzero4)" from **Trusted Publishers**.

**Install.** Run `Watcher-windows-setup.exe`. If a blue "Windows protected your PC" box
appears, click **More info** > **Run anyway**. Watcher installs for your account only, appears
in the Start menu, and can be removed from Settings > Apps. Or use `Watcher-windows.zip`: unzip
it anywhere and run `watcher.exe` in the `Watcher` folder.

### Mac

1. Open `Watcher.dmg` and drag **Watcher** onto **Applications**.
2. Open Watcher from Applications. macOS says it can't check it for malicious software. Click
   **Done** (or **Cancel**).
3. Open **System Settings > Privacy & Security**, scroll down to "Watcher was blocked..." and
   click **Open Anyway**, then confirm with your password. On macOS 14 or older you can instead
   right-click (or Control-click) Watcher in Applications, choose **Open**, then **Open** again.

That's needed only once per version. If macOS instead says Watcher "is damaged", run this in
Terminal and open it again: `xattr -dr com.apple.quarantine /Applications/Watcher.app`

There's no certificate to install on a Mac; trusting it would not change Gatekeeper's warning.

### Linux

Download `Watcher-x86_64.AppImage`, make it executable (`chmod +x Watcher-x86_64.AppImage`, or
Properties > Permissions > Allow executing) and run it.

## How the app learns about updates

Installed apps ask the authenticated Watcher service for `GET /v1/update` at launch, every six
hours, and when the app returns to the foreground. The answer is
`/opt/watcher/data/releases/latest.json`, promoted by `tool\publish-update.ps1`; GitHub releases
do not feed this updater. A device sees an update only when the published version is newer than
its own and the feed contains a package for its platform. Phone downloads wait for Wi-Fi unless
the viewer chooses Update; the app verifies the package size and SHA-256 before offering install.

If Settings says the installed version is newest, check `latest.json` first: publishing the same
version again will not update existing devices. Raise both `version:` in `pubspec.yaml` and
`appVersion` in `lib/shell/update_check.dart`, build the packages, then run the publish command
above. Check and download failures, and a newer release missing a platform package, are shown in
Settings so they can be distinguished from a feed that simply has no newer version.

## macOS video smoke test

The macOS bundle uses Skia (`FLTEnableImpeller` is `false`) as a compatibility fallback for
audio-only/black-video reports with the bundled libmpv renderer. After packaging on a Mac, install
the DMG and verify both picture and sound with a known local video, then switch to another stream
and confirm playback starts and the “Switching…” indicator clears. A Windows build host cannot
validate the macOS renderer; repeat this smoke test on the packaged Mac app before publishing it.

## Notes for maintainers

- The Mac app replaces the library inside media_kit's `Mpv.framework` with ours after
  `flutter build macos` (`macos/bundle-engine.sh`, called by `tool/package-macos.sh`), because
  media_kit_video has to be compiled against media_kit's framework. A plain
  `flutter run -d macos` therefore uses media_kit's own libmpv, not ours.
- The Mac app runs without the App Sandbox: it starts the torrent helper, hands videos to VLC or
  IINA, reads the hardware id with `ioreg` and keeps writing to download folders chosen earlier,
  all of which the sandbox would block or complicate. It is not distributed through the App
  Store, so nothing requires the sandbox. The entitlements for network, local server and chosen
  files are still declared in case it is ever turned on.
- FFmpeg and mpv are LGPL. Each release should say so and point to the exact upstream versions
  and the build recipes in `engine/` (the recipes are in the private repository, so consider
  copying `engine/` into `watcher-releases` or attaching it to releases).
- The app icon is drawn in `brand/watcher.svg`: the wordmark's two eyes, with no letters. Android's
  adaptive icon uses `brand/watcher-foreground.svg` and `brand/watcher-monochrome.svg`. After
  changing any of them, run `powershell -ExecutionPolicy Bypass -File tool\make-icons.ps1`. It
  rewrites the Windows `.ico` (which the Linux AppImage also takes its icon from), the Mac icon
  set, the Android launcher icons and `brand/watcher.png`.

## Catalogue updates (no app update needed)

The catalogue (titles, episodes, skip times) is a file of its own, `watcher.db`, separate from the app. To put new title data out:

```powershell
powershell -ExecutionPolicy Bypass -File tool\update-catalogue.ps1
```

It rebuilds the site's title data from MoviePedia's collected files (read only), fetches more skip times for up to an hour, builds `dist\watcher.db.gz`, and swaps it in on the service with no deploy. If nothing changed it stops before uploading. Devices look for a newer catalogue at start, every 6 hours while open, when coming back to the app, and in Settings. A new one takes over at the next page opened or when Watcher goes to the background (never while a film plays), or at once from Settings.

Each upload also builds a patch from the catalogue sent last time (`tool/build-patch.mjs`, kept as `dist\watcher.db.published`): a device on that one downloads only what changed, about 12 MB instead of 55, applies it to a copy and checks it names the new version. A device further behind, or any patch that fails, downloads the whole file. The tables that reorder with popularity (titles, shelves, rankings) go whole; details, episodes and skip times only by changed row.

`format` in `watcher.db.json` is the catalogue's shape. Added tables or fields keep it; a change older apps would misread raises it in `tool/build-db.mjs`, and those apps keep their catalogue until updated.

To go back to the previous catalogue, on the VPS (each publish keeps the set it replaced, `.gz`, `.zst`, patch and note, as `.previous`; tool/publish-catalogue.sh): `cd /opt/watcher/data/catalogue && rm -f watcher.db.zst watcher.db.patch.gz watcher.db.patch.zst && for f in watcher.db.gz watcher.db.zst watcher.db.patch.gz watcher.db.patch.zst; do [ -f $f.previous ] && mv $f.previous $f; done; mv watcher.db.json.previous watcher.db.json` (the note last), under `/opt/moviepedia-collect/daily/publish.lock` when the daily build is installed.
