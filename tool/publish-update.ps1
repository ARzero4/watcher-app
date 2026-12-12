# Publishes the apps in dist\final as the update every installed Watcher picks up by itself.
# Run it from PowerShell after building, with a line on what changed:
#   powershell -ExecutionPolicy Bypass -File tool\publish-update.ps1 -Notes "Faster streams."
# The version is pubspec.yaml's, which must be higher than the one people have, or nothing
# updates. The files go to /opt/watcher/data/releases on the VPS; the service hands them only
# to signed-in devices. latest.json is written last, so no app ever sees half an upload.
#   ... -Skip macos,linux   publish without these kinds even though the update out now has them
#                           (without -Skip, a kind the published latest.json has must be here)
#
# Before anything is uploaded, the packages are checked: the Windows installer and the portable
# zip's watcher.exe must carry Watcher's signature (by its certificate's thumbprint, $Thumbprint),
# the installer must say this version, and each APK must be signed with Watcher's Android key
# (apksigner's SHA-256, $ApkCert; skipped with a warning when the Android SDK's build-tools aren't
# on this PC). Once it's out, dist\published-version.txt records this version and the one before
# (tool\tidy-pc.ps1 keeps both one's symbols).
param([string]$Notes = '', [string[]]$Skip = @())
$ErrorActionPreference = 'Stop'

$Host_ = 'root@72.60.205.15'
$Key = "$HOME\.ssh\mwk_admin_ed25519"
$Ssh = @('-i', $Key, '-o', 'IdentitiesOnly=yes', '-o', 'ServerAliveInterval=30', '-o', 'ServerAliveCountMax=10')
$Root = Split-Path -Parent $PSScriptRoot
$Final = Join-Path $Root 'dist\final'
$Thumbprint = 'DFCA036506AE80C80A4332B4FCF0C97F00DA36D6'
$ApkCert = '79eea5ba757acbfc451b65bc04df64aea80494ac10ab45777c6030b20be0dea3'

$Version = (Select-String -Path (Join-Path $Root 'pubspec.yaml') -Pattern '^version:\s*(\d+\.\d+\.\d+)').Matches[0].Groups[1].Value
if (-not $Version) { throw 'No x.y.z version in pubspec.yaml' }

# Android: the APK for every phone (first installs from a share link, and apps from before there
# were others), and one per kind of processor, a third the size, which an app fetches for itself
# when it's there (update_check.dart's androidAbiKind). tool\package-android.ps1 builds all four.
# The service must know their names too (server/src/viewer.js, PACKAGE).
$Kinds = [ordered]@{
  'android'       = "Watcher-$Version-android.apk"
  'android-arm64' = "Watcher-$Version-android-arm64.apk"
  'android-arm'   = "Watcher-$Version-android-arm.apk"
  'android-x64'   = "Watcher-$Version-android-x64.apk"
  'windows-setup' = "Watcher-$Version-windows-setup.exe"
  'windows-zip'   = "Watcher-$Version-windows-portable.zip"
  'linux'         = "Watcher-$Version-linux-x86_64.AppImage"
  'macos'         = "Watcher-$Version-macos.dmg"
}
$Skip = @($Skip | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
foreach ($kind in $Skip) {
  if (-not $Kinds.Contains($kind)) { throw "-Skip $kind is not a kind of package; the kinds are $($Kinds.Keys -join ', ')." }
}

# The update out now: its version, which this must be higher than, and its kinds, which this must
# have too (unless -Skip), so a platform's devices are never left without the update by mistake.
$Published = (& ssh @Ssh $Host_ 'cat /opt/watcher/data/releases/latest.json 2>/dev/null || true') -join "`n"
if ($LASTEXITCODE) { throw 'Could not reach the VPS' }
$Out = ''
$OutKinds = @()
if ($Published.Trim()) {
  $OutJson = $Published | ConvertFrom-Json
  $Out = $OutJson.version
  if ($Out -notmatch '^\d+\.\d+\.\d+$') { throw "The published latest.json has no x.y.z version ('$Out'); check it on the VPS first." }
  # The version must be higher than the one already out: the same or lower would never reach an
  # installed app, and would replace the files people are part-way through downloading.
  if ([version]$Version -le [version]$Out) {
    throw "Watcher $Out is already published, so $Version wouldn't reach anyone. Raise the version in pubspec.yaml."
  }
  if ($OutJson.files) { $OutKinds = @($OutJson.files.PSObject.Properties | ForEach-Object { $_.Name }) }
}

$Files = [ordered]@{}
$Missing = @()
foreach ($kind in $Kinds.Keys) {
  $path = Join-Path $Final $Kinds[$kind]
  if ($Skip -contains $kind) {
    Write-Host "Skipped (-Skip), so not published: $($Kinds[$kind])"
    continue
  }
  if (-not (Test-Path $path)) {
    # Mac is never shipped while the update out has none: it's skipped unless that has one.
    if ($OutKinds -contains $kind) { $Missing += $Kinds[$kind] }
    else { Write-Host "Not in dist\final, so not published: $($Kinds[$kind])" }
    continue
  }
  $Files[$kind] = [ordered]@{
    name   = $Kinds[$kind]
    sha256 = (Get-FileHash $path -Algorithm SHA256).Hash.ToLower()
    size   = (Get-Item $path).Length
  }
}
if ($Missing.Count) {
  throw ("Not publishing: Watcher $Out has these and dist\final doesn't:`n  " + ($Missing -join "`n  ") +
    "`nBuild them, or leave them out on purpose with -Skip <kinds>.")
}
if ($Files.Count -eq 0) { throw "No packages for $Version in dist\final. Build them first." }

# --- The packages' signatures and version, before anything goes.
# A signature by Watcher's own certificate. It's self-signed, so Windows reports its chain as ending
# in an untrusted root (UnknownError) unless the certificate is trusted on this PC; with the
# thumbprint pinned, that's the one acceptable failure. A changed file is HashMismatch, never this.
function Assert-Signed([string]$Path, [string]$What) {
  $sig = Get-AuthenticodeSignature -LiteralPath $Path
  $cert = $sig.SignerCertificate
  if (-not $cert -or $cert.Thumbprint -ne $Thumbprint) {
    throw "Not publishing: $What is not signed with Watcher's certificate ($($sig.Status): $($sig.StatusMessage))."
  }
  $selfSigned = $cert.Subject -eq $cert.Issuer
  if ($sig.Status -ne 'Valid' -and -not ($sig.Status -eq 'UnknownError' -and $selfSigned -and $sig.StatusMessage -match 'not trusted')) {
    throw "Not publishing: $What's signature is $($sig.Status): $($sig.StatusMessage)"
  }
  Write-Host "Signed by Watcher's certificate: $What"
}
if ($Files.Contains('windows-setup')) {
  $setup = Join-Path $Final $Files['windows-setup'].name
  Assert-Signed $setup $Files['windows-setup'].name
  $product = "$((Get-Item -LiteralPath $setup).VersionInfo.ProductVersion)".Trim()
  $same = $false
  if ($product -match '^\d+(\.\d+){1,3}$') {
    $same = ([version]$product -eq [version]$Version) -or ([version]$product -eq [version]"$Version.0")
  }
  if (-not $same) {
    throw "Not publishing: $($Files['windows-setup'].name) says it is version '$product', not $Version."
  }
}
if ($Files.Contains('windows-zip')) {
  Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
  $zipPath = Join-Path $Final $Files['windows-zip'].name
  $check = Join-Path $env:TEMP "watcher-publish-check-$(Get-Random)"
  New-Item -ItemType Directory -Path $check | Out-Null
  try {
    $zip = [IO.Compression.ZipFile]::OpenRead($zipPath)
    try {
      $entry = $zip.Entries | Where-Object { $_.FullName -replace '\\', '/' -eq 'Watcher/watcher.exe' } | Select-Object -First 1
      if (-not $entry) { throw "Not publishing: $($Files['windows-zip'].name) has no Watcher/watcher.exe." }
      [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, (Join-Path $check 'watcher.exe'))
    } finally { $zip.Dispose() }
    Assert-Signed (Join-Path $check 'watcher.exe') "watcher.exe in $($Files['windows-zip'].name)"
  } finally {
    Remove-Item -Recurse -Force $check -ErrorAction SilentlyContinue
  }
}
$Apks = @($Files.Keys | Where-Object { $_ -like 'android*' })
if ($Apks.Count) {
  $apksigner = Get-ChildItem "$env:LOCALAPPDATA\Android\Sdk\build-tools\*\apksigner.bat" -ErrorAction SilentlyContinue |
    Sort-Object { try { [version]$_.Directory.Name } catch { [version]'0.0' } } -Descending | Select-Object -First 1
  if (-not $apksigner) {
    Write-Warning "apksigner not found under $env:LOCALAPPDATA\Android\Sdk\build-tools, so the APKs' signatures were NOT checked."
  } else {
    foreach ($kind in $Apks) {
      $apk = Join-Path $Final $Files[$kind].name
      # Its warnings go to stderr, which mustn't stop this script.
      $ErrorActionPreference = 'Continue'
      try { $said = (& $apksigner.FullName verify --print-certs $apk 2>&1 | Out-String) } finally { $ErrorActionPreference = 'Stop' }
      if ($LASTEXITCODE) { throw "Not publishing: apksigner rejects $($Files[$kind].name):`n$said" }
      $digests = @([regex]::Matches($said, 'certificate SHA-256 digest:\s*([0-9a-fA-F]{64})') | ForEach-Object { $_.Groups[1].Value.ToLower() } | Sort-Object -Unique)
      if ($digests.Count -ne 1 -or $digests[0] -ne $ApkCert) {
        throw "Not publishing: $($Files[$kind].name) is signed with $($digests -join ', '), not Watcher's key ($ApkCert)."
      }
      Write-Host "Signed with Watcher's Android key: $($Files[$kind].name)"
    }
  }
}

$Work = Join-Path $env:TEMP "watcher-publish-$(Get-Random)"
New-Item -ItemType Directory -Path $Work | Out-Null
try {
  $Json = [ordered]@{ version = $Version; notes = $Notes; files = $Files } | ConvertTo-Json -Depth 4
  [IO.File]::WriteAllText("$Work\latest.json", $Json, (New-Object Text.UTF8Encoding $false))

  Write-Host "Uploading Watcher $Version ($($Files.Count) packages)..."
  & ssh @Ssh $Host_ 'mkdir -p /opt/watcher/data/releases/incoming'
  if ($LASTEXITCODE) { throw 'Could not reach the VPS' }
  $Upload = @($Files.Values | ForEach-Object { Join-Path $Final $_.name }) + "$Work\latest.json"
  & scp @Ssh @Upload "${Host_}:/opt/watcher/data/releases/incoming/"
  if ($LASTEXITCODE) { throw 'Upload failed; the update people get is unchanged.' }

  # On the VPS: check every file arrived whole, move them in, then latest.json, and keep only
  # this version and the one before.
  $Names = ($Files.Values | ForEach-Object { $_.name }) -join ' '
  $Sums = ($Files.Values | ForEach-Object { "$($_.sha256)  $($_.name)" }) -join "`n"
  $Script = @"
set -e
cd /opt/watcher/data/releases/incoming
printf '%s\n' '$($Sums -replace "'", '')' | sha256sum -c --quiet
chmod 644 $Names latest.json
mv -f $Names ..
mv -f latest.json ../latest.json.new
cd ..
mv -f latest.json.new latest.json
rmdir incoming 2>/dev/null || true
ls -1t Watcher-* | awk -F- '{print `$2}' | awk '!seen[`$0]++' | tail -n +3 | while read old; do rm -f Watcher-`$old-*; done
echo "Published: `$(ls -1 Watcher-$Version-* | tr '\n' ' ')"
"@
  $Script = $Script -replace "`r", ''
  # PowerShell ends what it pipes with a Windows line break; the VPS takes those out first.
  $Script | & ssh @Ssh $Host_ "tr -d '\r' | sed '1s/^\xEF\xBB\xBF//' | bash -s"
  if ($LASTEXITCODE) { throw 'Publishing stopped on the VPS; the update people get is unchanged unless "Published" was printed.' }
  Write-Host "Watcher $Version is out. Installed apps pick it up within a few hours, or at their next start."
  # What's out now and the one before, for tool\tidy-pc.ps1 (which keeps both one's symbols).
  [IO.File]::WriteAllText((Join-Path $Root 'dist\published-version.txt'), "$Version`n$Out`n")
} finally {
  Remove-Item -Recurse -Force $Work -ErrorAction SilentlyContinue
}
