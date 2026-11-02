# Releases

Watcher's source lives in the private repository `ARzero4/watcher-app`. Finished apps are
published to the public repository `ARzero4/watcher-releases`, which holds nothing but releases.
Friends download from there, and the app checks there once a day for a newer version.

Pushing a tag such as `v1.2.0` runs `.github/workflows/release.yml`, which:

1. checks that the tag matches `version:` in `pubspec.yaml`
2. builds the playback engine (our own LGPL libmpv) for Windows, Linux and macOS, or reuses
   the cached one if its recipe hasn't changed
3. builds the torrent helper and the app for each system, with the version built in
4. packages and signs them:

   | File | What it is |
   | --- | --- |
   | `Watcher-windows-setup.exe` | Windows installer, installs for the current user, no admin needed |
   | `Watcher-windows.zip` | Windows portable copy: unzip anywhere and run `watcher.exe` |
   | `Watcher-x86_64.AppImage` | Linux |
   | `Watcher.dmg` | macOS 12 or later, Apple silicon and Intel in one app |
   | `watcher-signing.cer` | the public half of Watcher's signing certificate |
   | `SHA256SUMS.txt` | checksums of all of the above |

5. creates the release `v1.2.0` in `ARzero4/watcher-releases` with those files.

`.github/workflows/check.yml` runs the app's tests (against a local copy of the service, never
the live one) and the service's tests on every push.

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

To try the whole build without publishing anything, open **Actions > Release > Run workflow**
and leave **publish** unticked. The packages are kept as artifacts of that run for 90 days.

If a tag was pushed by mistake before the release was published, delete it with
`git push --delete origin v1.2.0` and `git tag -d v1.2.0`. A release that was already published
can be deleted from its page in `watcher-releases`.

Builds take time: the first run of each engine takes roughly an hour, later runs reuse the cache
(it is keyed by the recipe files, so changing a version in `engine/` rebuilds that engine). On
a private repository, GitHub counts each macOS minute as ten minutes of the monthly allowance,
so the first Mac engine build uses a large share of a free account's minutes.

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

On the Windows PC, from the project folder:

```powershell
powershell -ExecutionPolicy Bypass -File tool\make-signing-cert.ps1
```

It creates `%USERPROFILE%\.watcher-signing\` (outside the project, never committed) containing
the certificate `CN=Watcher (ARzero4)`, valid for five years. The password is written only to
`password.txt` there; it is never shown. Then add four more secrets to `watcher-app`. The `gh`
commands read the files directly, so nothing passes through the clipboard or the screen:

```powershell
$s = "$env:USERPROFILE\.watcher-signing"
Get-Content -Raw "$s\watcher-signing.pfx.base64" | gh secret set WINDOWS_CERT_PFX --repo ARzero4/watcher-app
Get-Content -Raw "$s\password.txt"               | gh secret set WINDOWS_CERT_PASSWORD --repo ARzero4/watcher-app
Get-Content -Raw "$s\watcher-signing.pfx.base64" | gh secret set MAC_CERT_P12 --repo ARzero4/watcher-app
Get-Content -Raw "$s\password.txt"               | gh secret set MAC_CERT_PASSWORD --repo ARzero4/watcher-app
```

The same certificate signs both systems. Copy the whole `.watcher-signing` folder somewhere safe,
such as a password manager or an encrypted USB stick. If it is lost, a new certificate can be
made with `-Force`, but every friend would have to trust the new one.

Without these secrets the workflow still works: Windows builds come out unsigned and Mac builds
are signed "ad hoc", with a warning in the run.

### Summary of secrets in `ARzero4/watcher-app`

| Secret | Value |
| --- | --- |
| `RELEASES_TOKEN` | fine-grained token, Contents read/write on `watcher-releases` only |
| `WINDOWS_CERT_PFX` | contents of `watcher-signing.pfx.base64` |
| `WINDOWS_CERT_PASSWORD` | contents of `password.txt` |
| `MAC_CERT_P12` | contents of `watcher-signing.pfx.base64` (same as Windows) |
| `MAC_CERT_PASSWORD` | contents of `password.txt` (same as Windows) |

## What signing does and doesn't do

The apps are **self-signed**: signed with Watcher's own certificate rather than one bought from
a certificate authority (Windows) or from Apple's paid developer programme (Mac).

- **Windows.** Once a friend trusts `watcher-signing.cer`, Windows shows "Watcher (ARzero4)" as
  the publisher, and any tampering with the signed files breaks the signature. `watcher.exe`,
  `watcher-torrent.exe`, `libmpv-2.dll`, the installer and its uninstaller are signed, with a
  timestamp so the signatures stay valid after the certificate expires. **SmartScreen may still
  warn** ("Windows protected your PC"), because SmartScreen goes by a file's download reputation,
  not by certificates a user has trusted. The warning tends to fade as more people run the same
  release, but there is no guarantee.
- **Mac.** Gatekeeper only accepts apps signed with an Apple Developer ID and notarised by
  Apple, which needs the paid programme, so friends will see a warning the first time either
  way. The self-signed certificate still helps: the app keeps the same identity from one version
  to the next, so macOS remembers what it was allowed to do (and its saved keychain entries) after
  an update. There is no notarisation and the hardened runtime is off.

## Instructions for friends

Send these along with the link to `https://github.com/ARzero4/watcher-releases/releases/latest`.

### Windows

**Once, before the first install: trust Watcher's certificate.** Download `watcher-signing.cer`
from the release page. Check with Abhiman that its fingerprint matches before trusting it: in
PowerShell, `(Get-PfxCertificate "$HOME\Downloads\watcher-signing.cer").Thumbprint`. Then
paste these two lines into PowerShell (no admin needed; it only affects your own account):

```powershell
Import-Certificate -FilePath "$HOME\Downloads\watcher-signing.cer" -CertStoreLocation Cert:\CurrentUser\TrustedPublisher
Import-Certificate -FilePath "$HOME\Downloads\watcher-signing.cer" -CertStoreLocation Cert:\CurrentUser\Root
```

Windows asks to confirm the second one with a security warning; choose **Yes**.

Without PowerShell: double-click `watcher-signing.cer` > **Install Certificate** > **Current
User** > **Place all certificates in the following store** > **Browse** > **Trusted Root
Certification Authorities** > Finish. Do it a second time choosing **Trusted Publishers**.

This certificate can only vouch for programs, not websites, and only programs signed with
Watcher's private key, which never leaves Abhiman's hands. To undo it later, run `certmgr.msc`
and delete "Watcher (ARzero4)" from both folders.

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

`lib/shell/update_check.dart` asks
`https://api.github.com/repos/ARzero4/watcher-releases/releases/latest` at most once a day and
compares the release's tag with the version built into the app (the workflow passes it with
`--dart-define=WATCHER_VERSION=...`; a test keeps the fallback equal to `pubspec.yaml`). If the
release is newer, the app shows "A new version is ready", which opens that release's page. It
never downloads or installs anything by itself. Drafts and pre-releases are ignored by GitHub's
"latest" answer, so publishing a pre-release by hand in `watcher-releases` is a safe way to
share a test build.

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
