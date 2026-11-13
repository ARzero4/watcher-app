# Builds the Android release into dist\final, ready for tool\publish-update.ps1:
#   Watcher-<version>-android.apk         every phone: first installs from a share link, and apps
#                                         from before there were the others
#   Watcher-<version>-android-arm64.apk   arm64: nearly every phone and TV of the last eight years
#   Watcher-<version>-android-arm.apk     32-bit ARM systems (older and cheaper TV boxes)
#   Watcher-<version>-android-x64.apk     x86_64 (Chromebooks, emulators)
# One build makes all four (android/app/build.gradle.kts). Each of the last three carries only
# its own processor's libraries, about a third of the first. All have the same versionCode and
# the release key, so an installed app moves to its own one at its next update
# (lib/shell/update_check.dart asks Android which processor it runs on).
#
# The app's code is obfuscated, and its symbols are kept in dist\symbols\<version>\android, never
# shipped or published. They turn a stack trace from this release (adb logcat, from the
# "*** *** ***" line down) back into names:
#   flutter symbolize -i trace.txt -d dist\symbols\<version>\android\app.android-arm64.symbols
# (app.android-arm.symbols for a 32-bit ARM system, app.android-x64.symbols for x86_64; the
# "arch:" line of the trace says which.) Where that stops at "Cannot locate isolate instructions
# section", the NDK's symbolizer takes each frame's "virt" address instead:
#   llvm-symbolizer --obj=dist\symbols\<version>\android\app.android-arm64.symbols 0x2a0040
# Keep them for as long as anyone runs that version (docs/android.md).
#
#   powershell -ExecutionPolicy Bypass -File tool\package-android.ps1
#   ... -Test   a throwaway build, into dist\android-test rather than dist\final, signed with the
#               debug key when there's no release key (never give it to anyone)
param([switch]$Test)
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot

$Version = (Select-String -Path (Join-Path $Root 'pubspec.yaml') -Pattern '^version:\s*(\d+\.\d+\.\d+)').Matches[0].Groups[1].Value
if (-not $Version) { throw 'No x.y.z version in pubspec.yaml' }

# The ABIs built, by the names Flutter gives their APKs and the names they're published under.
$Abis = [ordered]@{
  'arm64-v8a'   = 'android-arm64'
  'armeabi-v7a' = 'android-arm'
  'x86_64'      = 'android-x64'
}

# The torrent helper for each, built by torrent/build-android.sh (see docs/android.md).
foreach ($abi in $Abis.Keys) {
  $helper = Join-Path $Root "android\app\src\main\jniLibs\$abi\libwatcher_torrent.so"
  if (-not (Test-Path $helper)) { throw "No torrent helper for $abi ($helper). Build it first: bash torrent/build-android.sh" }
}

$Out = if ($Test) { Join-Path $Root 'dist\android-test' } else { Join-Path $Root 'dist\final' }
$Symbols = if ($Test) { Join-Path $Out 'symbols' } else { Join-Path $Root "dist\symbols\$Version\android" }
New-Item -ItemType Directory -Force $Out | Out-Null
# Only this build's symbols: a stale file from an earlier build of the same version would match
# none of these APKs.
if (Test-Path $Symbols) { Remove-Item -Recurse -Force $Symbols }
New-Item -ItemType Directory -Force $Symbols | Out-Null

$Apks = Join-Path $Root 'build\app\outputs\flutter-apk'
$Started = Get-Date
$Flags = @('build', 'apk', '--release', '--split-per-abi', '--obfuscate', "--split-debug-info=$Symbols",
  "--dart-define=WATCHER_VERSION=$Version")
if ($Test) { $Flags += '-PallowDebugSigning=true' }
Write-Host "Building Watcher $Version for Android"
Push-Location $Root
try {
  & flutter @Flags
  if ($LASTEXITCODE) { throw 'flutter build apk failed' }
} finally {
  Pop-Location
}

Add-Type -AssemblyName System.IO.Compression.FileSystem
# The ABIs an APK has libraries for, from its lib/<abi>/ folders.
function Get-Abis([string]$apk) {
  $zip = [IO.Compression.ZipFile]::OpenRead($apk)
  try {
    @($zip.Entries | ForEach-Object { if ($_.FullName -match '^lib/([^/]+)/') { $Matches[1] } } |
      Sort-Object -Unique)
  } finally { $zip.Dispose() }
}
function Get-Libs([string]$apk, [string]$abi) {
  $zip = [IO.Compression.ZipFile]::OpenRead($apk)
  try {
    @($zip.Entries | Where-Object { $_.FullName -like "lib/$abi/*" } | ForEach-Object { $_.Name })
  } finally { $zip.Dispose() }
}

# Each APK, checked to be from this build and to carry the libraries it should, then copied.
$Made = [ordered]@{ 'app-release.apk' = "Watcher-$Version-android.apk" }
foreach ($abi in $Abis.Keys) { $Made["app-$abi-release.apk"] = "Watcher-$Version-$($Abis[$abi]).apk" }
foreach ($built in $Made.Keys) {
  $from = Join-Path $Apks $built
  if (-not (Test-Path $from) -or (Get-Item $from).LastWriteTime -lt $Started) {
    throw "flutter build apk made no $built"
  }
  $wanted = if ($built -eq 'app-release.apk') { @($Abis.Keys) } else { @($built -replace '^app-|-release\.apk$', '') }
  $has = Get-Abis $from
  if (Compare-Object ($wanted | Sort-Object) $has) {
    throw "$built has libraries for $($has -join ', '); it should have $($wanted -join ', ')"
  }
  foreach ($abi in $wanted) {
    $libs = Get-Libs $from $abi
    foreach ($needed in 'libflutter.so', 'libapp.so', 'libmpv.so', 'libwatcher_torrent.so') {
      if ($libs -notcontains $needed) { throw "$built has no lib/$abi/$needed" }
    }
  }
  $to = Join-Path $Out $Made[$built]
  Copy-Item -Force $from $to
  Write-Host ("Made {0} ({1:N1} MB)" -f $to, ((Get-Item $to).Length / 1MB))
}
Write-Host "Symbols for a stack trace from this release: $Symbols"
if ($Test) { Write-Host 'A test build: not in dist\final, so nothing publishes it.' }
