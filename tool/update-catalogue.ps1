# Builds a new catalogue from the latest collected title data and puts it on the service, with
# no app update and no service deploy. Phones and computers take it in by themselves: they
# look for a newer catalogue at start, every few hours while open, and in Settings.
#   powershell -ExecutionPolicy Bypass -File tool\update-catalogue.ps1
#   ... -SkipData        keep the site's title data as it is (only new skip times)
#   ... -SkipTimes       don't ask IntroDB for skip times this time
#   ... -TimesMinutes 60 how long to spend fetching skip times (they carry on next run)
#   ... -NoUpload        build only; dist\watcher.db.gz is left for a look first
#
# Title data comes from MoviePedia's collected files, which are only read, never changed. New
# titles arrive here once MoviePedia's collection has run and its files are on this PC.
param(
  [switch]$SkipData,
  [switch]$SkipTimes,
  [int]$TimesMinutes = 60,
  [switch]$NoUpload
)
$ErrorActionPreference = 'Stop'

$App = Split-Path -Parent $PSScriptRoot
$Site = Join-Path (Split-Path -Parent $App) 'Watcher'
$Dist = Join-Path $App 'dist'
$Host_ = 'root@72.60.205.15'
$Key = "$HOME\.ssh\mwk_admin_ed25519"
$Ssh = @('-i', $Key, '-o', 'IdentitiesOnly=yes', '-o', 'ServerAliveInterval=30')

$before = if (Test-Path "$Dist\watcher.db.json") { (Get-Content -Raw "$Dist\watcher.db.json" | ConvertFrom-Json).version } else { '' }

if (-not $SkipData) {
  Write-Host '=== title data (read from MoviePedia, written to the site''s public\data)'
  Push-Location $Site
  try {
    node scripts/build-data.mjs
    if ($LASTEXITCODE) { throw 'Building the title data failed; the catalogue was left as it was.' }
  } finally { Pop-Location }
}

if (-not $SkipTimes) {
  Write-Host "=== skip times (up to $TimesMinutes minutes; the rest next time)"
  # About 1.6 requests a second.
  node "$App\tool\build-segments.mjs" $Site --most ($TimesMinutes * 95)
  if ($LASTEXITCODE) { Write-Host 'Fetching skip times stopped early; what came in is kept.' }
}

Write-Host '=== catalogue'
node "$App\tool\build-db.mjs" $Site $Dist
if ($LASTEXITCODE) { throw 'Building the catalogue failed.' }
$info = Get-Content -Raw "$Dist\watcher.db.json" | ConvertFrom-Json
if ($info.version -eq $before) {
  Write-Host "Nothing new: the catalogue is still $before."
  exit 0
}
Write-Host "New catalogue $($info.version) ($([math]::Round($info.bytes / 1MB)) MB)"

if ($NoUpload) {
  Write-Host 'Built only. Run again without -NoUpload, or with -SkipData -SkipTimes to send this one.'
  exit 0
}

Write-Host '=== upload'
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
& ssh @Ssh $Host_ "mkdir -p /root/watcher-upload/catalogue-$Stamp"
& scp @Ssh "$Dist\watcher.db.gz" "$Dist\watcher.db.json" "${Host_}:/root/watcher-upload/catalogue-$Stamp/"
if ($LASTEXITCODE) { throw 'Upload failed; the service still has the old catalogue.' }

# The file goes in before the note naming its version, each by a rename, so a device never
# reads a version whose file isn't there yet. The one it replaces is kept for going back.
$swap = @"
set -e
up=/root/watcher-upload/catalogue-$Stamp
dir=/opt/watcher/data/catalogue
gzip -t "`$up/watcher.db.gz"
cp -p "`$dir/watcher.db.gz" "`$dir/watcher.db.gz.previous" 2>/dev/null || true
cp -p "`$dir/watcher.db.json" "`$dir/watcher.db.json.previous" 2>/dev/null || true
install -m 644 "`$up/watcher.db.gz" "`$dir/watcher.db.gz.next"
install -m 644 "`$up/watcher.db.json" "`$dir/watcher.db.json.next"
mv -f "`$dir/watcher.db.gz.next" "`$dir/watcher.db.gz"
mv -f "`$dir/watcher.db.json.next" "`$dir/watcher.db.json"
rm -rf "`$up"
echo "The service now offers catalogue `$(cat "`$dir/watcher.db.json")"
"@
$swap | & ssh @Ssh $Host_ "tr -d '\r' | bash -s"
if ($LASTEXITCODE) { throw 'Putting the catalogue in place failed; the service still has the old one.' }
Write-Host 'Done. Devices take it in by themselves.'
