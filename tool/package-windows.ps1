# Packages a finished `flutter build windows --release` into
#   dist\windows\Watcher-windows.zip         portable: the whole Release folder, in a Watcher folder
#   dist\windows\Watcher-windows-setup.exe   per-user installer (installer\watcher.iss), if Inno
#                                            Setup 6 is installed
# It never builds anything itself, and it leaves the Release folder untouched: everything is
# copied to dist\windows\stage first, and signing happens on the copies.
#
#   powershell -ExecutionPolicy Bypass -File tool\package-windows.ps1
#   ... -Release <folder> -Version 1.2.3 -SignThumbprint <SHA-1 of a cert in Cert:\CurrentUser\My>
#
# Signing: pass -SignThumbprint (or set WATCHER_SIGN_THUMBPRINT). The release workflow imports
# the pfx from its secrets into the current user's store and passes the thumbprint, so no
# password ever appears on a command line.
param(
  [string]$Release = '',
  [string]$Version = '',
  [string]$SignThumbprint = $env:WATCHER_SIGN_THUMBPRINT,
  [string]$TimestampUrl = 'http://timestamp.digicert.com',
  [switch]$NoInstaller
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $Release) { $Release = Join-Path $root 'build\windows\x64\runner\Release' }
$Release = (Resolve-Path $Release).Path
if (-not (Test-Path (Join-Path $Release 'watcher.exe'))) { throw "No watcher.exe in $Release" }

# A build folder older than the sources would ship an old Watcher under a new version: the Dart
# code (data\app.so) must be newer than everything in lib, and watcher.exe newer than the
# Windows runner's sources. (A Release folder from elsewhere, such as the release workflow's
# downloaded build, has file times of its own and isn't weighed this way.)
function Get-Newest([string[]]$folders, [string]$filter) {
  Get-ChildItem -Recurse -File -Path $folders -Filter $filter -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
}
$fromHere = $Release.StartsWith((Join-Path $root 'build') + '\', [StringComparison]::OrdinalIgnoreCase)
foreach ($check in @(
    @{ Built = 'data\app.so'; Sources = @('lib'); Filter = '*.dart' },
    @{ Built = 'watcher.exe'; Sources = @('windows\runner'); Filter = '*' }
  )) {
  if (-not $fromHere) { break }
  $built = Join-Path $Release $check.Built
  if (-not (Test-Path $built)) { throw "No $($check.Built) in $Release" }
  $newest = Get-Newest ($check.Sources | ForEach-Object { Join-Path $root $_ }) $check.Filter
  if ($newest -and $newest.LastWriteTime -gt (Get-Item $built).LastWriteTime) {
    throw ("$($check.Built) in $Release is older than $($newest.FullName.Substring($root.Length + 1)); " +
      'build again with flutter build windows --release')
  }
}

if (-not $Version) {
  $line = Select-String -Path (Join-Path $root 'pubspec.yaml') -Pattern '^version:\s*([0-9]+\.[0-9]+\.[0-9]+)' | Select-Object -First 1
  if (-not $line) { throw 'No version in pubspec.yaml' }
  $Version = $line.Matches[0].Groups[1].Value
}
if ($Version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+$') { throw "Version must look like 1.2.3, got $Version" }

# Use the same build number as the Flutter runner and Android packages.
$versionLine = Select-String -Path (Join-Path $root 'pubspec.yaml') -Pattern '^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$'
if (-not $versionLine -or $versionLine.Matches[0].Groups[1].Value -ne $Version) {
  throw 'The package version must match x.y.z+build in pubspec.yaml'
}
$buildNumber = $versionLine.Matches[0].Groups[2].Value
$runnerVersion = (Get-Item -LiteralPath (Join-Path $Release 'watcher.exe')).VersionInfo
if ($runnerVersion.ProductVersion -ne "$Version+$buildNumber") {
  throw "watcher.exe ProductVersion is '$($runnerVersion.ProductVersion)', expected '$Version+$buildNumber'; rebuild before packaging."
}

$out = Join-Path $root 'dist\windows'
$stage = Join-Path $out 'stage'
$app = Join-Path $stage 'Watcher'
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory -Force $app | Out-Null
Copy-Item -Recurse -Force (Join-Path $Release '*') $app

# Our own engine and the torrent helper must be there (windows\CMakeLists.txt copies them in only
# when they exist), and be the current ones: the engine exactly engine\out\windows's (compared
# before signing changes it), the helper built after its sources last changed.
foreach ($needed in 'libmpv-2.dll', 'watcher-torrent.exe') {
  if (-not (Test-Path (Join-Path $app $needed))) {
    throw "$needed is missing from $Release; build it (engine\windows.Dockerfile, or cargo build --release in torrent\) and build again with flutter build windows --release"
  }
}
$engine = Join-Path $root 'engine\out\windows\libmpv-2.dll'
if (-not (Test-Path $engine)) { throw "No $engine to compare the packaged libmpv-2.dll with" }
if ((Get-FileHash (Join-Path $app 'libmpv-2.dll') -Algorithm SHA256).Hash -ne (Get-FileHash $engine -Algorithm SHA256).Hash) {
  throw "libmpv-2.dll in $Release is not engine\out\windows\libmpv-2.dll; build again with flutter build windows --release"
}
if ($fromHere) {
  # The copy in the Release folder, and cargo's own, which CMake copies it from.
  $helper = @(Get-Item (Join-Path $Release 'watcher-torrent.exe')) +
    @(Get-Item (Join-Path $root 'torrent\target\release\watcher-torrent.exe') -ErrorAction SilentlyContinue) |
    Sort-Object LastWriteTime | Select-Object -First 1
  $newest = @(Get-ChildItem -Recurse -File (Join-Path $root 'torrent\src')) + @(Get-Item (Join-Path $root 'torrent\Cargo.lock')) |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
  if ($newest.LastWriteTime -gt $helper.LastWriteTime) {
    throw ("watcher-torrent.exe in $Release is older than $($newest.FullName.Substring($root.Length + 1)); " +
      'run cargo build --release in torrent\, then flutter build windows --release')
  }
}

# media_kit's ANGLE package brings these, and nothing loads them (windows\CMakeLists.txt leaves
# them out; this catches a Release folder from an older build): a 2022 developer build of the
# Vulkan loader, SwiftShader, and zlib 1.2.12 built against the debug runtime; and its 2022
# d3dcompiler_47.dll, which Windows 10 and 11 have in System32 (Flutter ships none either).
# Also what the gamepads package left before it was dropped: its plugin and the SDL controller
# list it read.
foreach ($stray in 'vulkan-1.dll', 'vk_swiftshader.dll', 'zlib.dll', 'd3dcompiler_47.dll',
    'gamepads_windows_plugin.dll', 'data\flutter_assets\assets\licences\sdl-gamecontrollerdb.txt') {
  $file = Join-Path $app $stray
  if (Test-Path $file) { Remove-Item -Force $file; Write-Host "Left out $stray" }
}

# The licence texts, also inside the app's assets, in a folder anyone can open.
$licences = Join-Path $root 'assets\licences'
if (-not (Test-Path (Join-Path $licences 'ffmpeg.txt'))) { throw "No licence texts in $licences" }
New-Item -ItemType Directory -Force (Join-Path $app 'licences') | Out-Null
Copy-Item -Force (Join-Path $licences '*') (Join-Path $app 'licences')

# The DLLs each .exe and .dll imports, read from its PE import tables (normal and delay-loaded).
function Get-Imports([string]$path) {
  $b = [IO.File]::ReadAllBytes($path)
  if ($b.Length -lt 64 -or $b[0] -ne 0x4D -or $b[1] -ne 0x5A) { return @() }
  $pe = [BitConverter]::ToInt32($b, 0x3C)
  if ([BitConverter]::ToUInt32($b, $pe) -ne 0x4550) { return @() }
  $sections = [BitConverter]::ToUInt16($b, $pe + 6)
  $opt = $pe + 24
  $plus = [BitConverter]::ToUInt16($b, $opt) -eq 0x20B
  $dirs = $opt + $(if ($plus) { 112 } else { 96 })
  $base = if ($plus) { [BitConverter]::ToUInt64($b, $opt + 24) } else { [BitConverter]::ToUInt32($b, $opt + 28) }
  $table = $opt + [BitConverter]::ToUInt16($b, $pe + 20)
  $at = {
    param([uint64]$rva)
    for ($i = 0; $i -lt $sections; $i++) {
      $s = $table + 40 * $i
      $va = [BitConverter]::ToUInt32($b, $s + 12)
      $size = [Math]::Max([BitConverter]::ToUInt32($b, $s + 8), [BitConverter]::ToUInt32($b, $s + 16))
      if ($rva -ge $va -and $rva -lt $va + $size) { return [int]($rva - $va + [BitConverter]::ToUInt32($b, $s + 20)) }
    }
    -1
  }
  $name = { param([int]$o) $e = $o; while ($b[$e]) { $e++ }; [Text.Encoding]::ASCII.GetString($b, $o, $e - $o) }
  # Directory 1 is the import table (20-byte entries, name at +12); 13 the delay-load table
  # (32-byte entries, name at +4, an address rather than an offset in old-style entries).
  foreach ($d in @(@(1, 20, 12), @(13, 32, 4))) {
    $rva = [BitConverter]::ToUInt32($b, $dirs + 8 * $d[0])
    if (-not $rva) { continue }
    for ($o = & $at $rva; $o -ge 0; $o += $d[1]) {
      [uint64]$n = [BitConverter]::ToUInt32($b, $o + $d[2])
      if (-not $n) { break }
      if ($d[0] -eq 13 -and -not ([BitConverter]::ToUInt32($b, $o) -band 1)) { $n -= $base }
      $p = & $at $n
      if ($p -lt 0) { throw "Can't read the imports of $path" }
      & $name $p
    }
  }
}

# Every DLL a file imports must be in the folder, or be part of Windows. The Visual C++ runtime
# counts as missing even when this PC has it, as a friend's PC may not; debug runtimes may never
# ship. dartjni.dll (the jni package, for Android) imports a Java VM, but nothing on Windows
# loads it.
$system32 = [Environment]::GetFolderPath('System')
$redistributable = '^(msvcp|vcruntime|concrt|vccorlib|vcomp|vcamp|mfc|msvcr)\d'
$debugRuntime = '^((msvcp|vcruntime|concrt|vccorlib|vcomp|mfc|msvcr)\d+[\d_]*d|ucrtbased)\.dll$'
$present = @{}
Get-ChildItem $app -Recurse -File | ForEach-Object { $present[$_.Name.ToLowerInvariant()] = $true }
$problems = @()
foreach ($file in Get-ChildItem $app -Recurse -File -Include *.exe, *.dll) {
  if ($file.Name -match $debugRuntime) { $problems += "$($file.Name) is a debug runtime" }
  foreach ($dll in Get-Imports $file.FullName | Sort-Object -Unique) {
    $lower = $dll.ToLowerInvariant()
    if ($lower -match $debugRuntime) { $problems += "$($file.Name) needs the debug runtime $dll"; continue }
    if ($present[$lower] -or $lower -match '^(api|ext)-ms-win-') { continue }
    if ($lower -notmatch $redistributable -and (Test-Path (Join-Path $system32 $dll))) { continue }
    if ($file.Name -eq 'dartjni.dll' -and $lower -eq 'jvm.dll') { continue }
    $problems += "$($file.Name) needs $dll, which isn't in the package"
  }
}
if ($problems.Count) {
  throw ("Not packaging:`n  " + ($problems -join "`n  ") +
    "`nRebuild with flutter build windows --release (windows\CMakeLists.txt copies the Visual C++ runtime).")
}
Write-Host 'Every imported DLL is in the package or part of Windows'

function Find-SignTool {
  $kits = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin'
  $found = Get-ChildItem $kits -Recurse -Filter signtool.exe -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -match '\\x64\\' } | Sort-Object FullName -Descending | Select-Object -First 1
  if (-not $found) { throw 'signtool.exe not found; install the Windows SDK' }
  $found.FullName
}

$signtool = $null
# A timestamp keeps signatures valid after the certificate expires. -TimestampUrl '' skips it
# (for offline test runs only).
$stamp = if ($TimestampUrl) { "/tr $TimestampUrl /td sha256" } else { '' }
function Sign([string[]]$files) {
  $stampArgs = if ($TimestampUrl) { @('/tr', $TimestampUrl, '/td', 'sha256') } else { @() }
  & $signtool sign /sha1 $SignThumbprint /s My /fd sha256 @stampArgs /d Watcher $files
  if ($LASTEXITCODE -ne 0) { throw "signtool failed on $files" }
}

if ($SignThumbprint) {
  $signtool = Find-SignTool
  Write-Host 'Signing watcher.exe, watcher-torrent.exe and libmpv-2.dll'
  Sign (@('watcher.exe', 'watcher-torrent.exe', 'libmpv-2.dll') |
    ForEach-Object { Join-Path $app $_ } | Where-Object { Test-Path $_ })
} else {
  Write-Host 'Not signing (no -SignThumbprint)'
}

$zip = Join-Path $out 'Watcher-windows.zip'
if (Test-Path $zip) { Remove-Item -Force $zip }
# Deflate at its maximum (level 9) through Windows' own tar (libarchive), as .NET Framework's
# "Optimal" is zlib's default level 6 (about 150 KB larger). Entry names use forward slashes.
$tar = Join-Path $env:SystemRoot 'System32\tar.exe'
$zipped = $false
if (Test-Path $tar) {
  Push-Location $stage
  try { & $tar -a -cf $zip --options zip:compression-level=9 Watcher; $zipped = $LASTEXITCODE -eq 0 }
  finally { Pop-Location }
  if (-not $zipped -and (Test-Path $zip)) { Remove-Item -Force $zip }
}
if (-not $zipped) {
  # Entry by entry, because Windows PowerShell's ZipFile.CreateFromDirectory writes backslashes
  # into entry names, which other unzip tools turn into odd file names.
  Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
  $archive = [IO.Compression.ZipFile]::Open($zip, [IO.Compression.ZipArchiveMode]::Create)
  try {
    foreach ($file in Get-ChildItem $app -Recurse -File) {
      $name = 'Watcher/' + $file.FullName.Substring($app.Length + 1).Replace('\', '/')
      [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $file.FullName, $name,
        [IO.Compression.CompressionLevel]::Optimal) | Out-Null
    }
  } finally { $archive.Dispose() }
}
Write-Host ("Made {0} ({1:N1} MB)" -f $zip, ((Get-Item $zip).Length / 1MB))

if (-not $NoInstaller) {
  $iscc = @(
    (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe'),
    (Join-Path $env:ProgramFiles 'Inno Setup 6\ISCC.exe'),
    (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe')
  ) | Where-Object { Test-Path $_ } | Select-Object -First 1
  if (-not $iscc) {
    $cmd = Get-Command iscc.exe -ErrorAction SilentlyContinue
    if ($cmd) { $iscc = $cmd.Source }
  }
  if (-not $iscc) {
    Write-Warning 'Inno Setup 6 is not installed, so no installer was made (winget install JRSoftware.InnoSetup).'
  } else {
    $setup = Join-Path $out 'Watcher-windows-setup.exe'
    if (Test-Path $setup) { Remove-Item -Force $setup }
    $isccArgs = @("/DSourceDir=$app", "/DAppVersion=$Version", "/DBuildNumber=$buildNumber", "/DOutputDir=$out")
    if ($SignThumbprint) {
      # $q and $f are Inno Setup's own placeholders for a quote and the file to sign.
      $isccArgs += '/DSign'
      $isccArgs += "/Swatchersign=`$q$signtool`$q sign /sha1 $SignThumbprint /s My /fd sha256 $stamp /d Watcher `$f"
    }
    & $iscc /Q @isccArgs (Join-Path $root 'installer\watcher.iss')
    if ($LASTEXITCODE -ne 0) { throw 'Inno Setup failed' }
    Write-Host ("Made {0} ({1:N1} MB)" -f $setup, ((Get-Item $setup).Length / 1MB))
  }
}

Remove-Item -Recurse -Force $stage
