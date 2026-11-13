# Publishes the apps in dist\final as the update every installed Watcher picks up by itself.
# Run it from PowerShell after building, with a line on what changed:
#   powershell -ExecutionPolicy Bypass -File tool\publish-update.ps1 -Notes "Faster streams."
# The version is pubspec.yaml's, which must be higher than the one people have, or nothing
# updates. The files go to /opt/watcher/data/releases on the VPS; the service hands them only
# to signed-in devices. latest.json is written last, so no app ever sees half an upload.
param([string]$Notes = '')
$ErrorActionPreference = 'Stop'

$Host_ = 'root@72.60.205.15'
$Key = "$HOME\.ssh\mwk_admin_ed25519"
$Ssh = @('-i', $Key, '-o', 'IdentitiesOnly=yes', '-o', 'ServerAliveInterval=30', '-o', 'ServerAliveCountMax=10')
$Root = Split-Path -Parent $PSScriptRoot
$Final = Join-Path $Root 'dist\final'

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
$Files = [ordered]@{}
foreach ($kind in $Kinds.Keys) {
  $path = Join-Path $Final $Kinds[$kind]
  if (-not (Test-Path $path)) {
    Write-Host "Not in dist\final, so not published: $($Kinds[$kind])"
    continue
  }
  $Files[$kind] = [ordered]@{
    name   = $Kinds[$kind]
    sha256 = (Get-FileHash $path -Algorithm SHA256).Hash.ToLower()
    size   = (Get-Item $path).Length
  }
}
if ($Files.Count -eq 0) { throw "No packages for $Version in dist\final. Build them first." }

# The version must be higher than the one already out: the same or lower would never reach an
# installed app, and would replace the files people are part-way through downloading.
$Published = (& ssh @Ssh $Host_ 'cat /opt/watcher/data/releases/latest.json 2>/dev/null || true') -join "`n"
if ($LASTEXITCODE) { throw 'Could not reach the VPS' }
if ($Published.Trim()) {
  $Out = ($Published | ConvertFrom-Json).version
  if ($Out -notmatch '^\d+\.\d+\.\d+$') { throw "The published latest.json has no x.y.z version ('$Out'); check it on the VPS first." }
  if ([version]$Version -le [version]$Out) {
    throw "Watcher $Out is already published, so $Version wouldn't reach anyone. Raise the version in pubspec.yaml."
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
} finally {
  Remove-Item -Recurse -Force $Work -ErrorAction SilentlyContinue
}
