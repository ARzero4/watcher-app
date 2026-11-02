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

if (-not $Version) {
  $line = Select-String -Path (Join-Path $root 'pubspec.yaml') -Pattern '^version:\s*([0-9]+\.[0-9]+\.[0-9]+)' | Select-Object -First 1
  if (-not $line) { throw 'No version in pubspec.yaml' }
  $Version = $line.Matches[0].Groups[1].Value
}
if ($Version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+$') { throw "Version must look like 1.2.3, got $Version" }

$out = Join-Path $root 'dist\windows'
$stage = Join-Path $out 'stage'
$app = Join-Path $stage 'Watcher'
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory -Force $app | Out-Null
Copy-Item -Recurse -Force (Join-Path $Release '*') $app

foreach ($needed in 'libmpv-2.dll', 'watcher-torrent.exe') {
  if (-not (Test-Path (Join-Path $app $needed))) { Write-Warning "$needed is missing from $Release" }
}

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
    $isccArgs = @("/DSourceDir=$app", "/DAppVersion=$Version", "/DOutputDir=$out")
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
