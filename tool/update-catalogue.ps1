# Builds a new catalogue from the latest collected title data and puts it on the service, with
# no app update and no service deploy. Phones and computers take it in by themselves: they
# look for a newer catalogue at start, every few hours while open, and in Settings.
#   powershell -ExecutionPolicy Bypass -File tool\update-catalogue.ps1
#   ... -SkipData        keep the site's title data as it is
#   ... -NoUpload        build only; dist\watcher.db.gz is left for a look first
#   ... -Format 1        the older, larger catalogue (format 2, the default since 1.0.18 went out,
#                        is read only by 1.0.18 and later; older apps keep the catalogue they
#                        have until they update). The daily run (MoviePedia's daily.ps1) uses
#                        the default: switching formats makes every device download it whole.
#   ... -Force           send it even though the VPS's daily build publishes the catalogue
#
# Once the VPS's daily build is installed (MoviePedia's scripts/daily-vps, docs/vps-daily.md), the
# VPS builds and publishes the catalogue every day and this sends nothing unless -Force is given:
# MoviePedia's daily.ps1 no longer runs it then. With -Force, the swap waits for the VPS's
# (they share /opt/moviepedia-collect/daily/publish.lock), and the VPS makes its next patch from
# whatever is being served, so the two never leave a wrong patch.
#
# Skip times aren't fetched here any more: the service finds them per series, the first time
# someone plays one (server/src/segments.js). Those fetched before stay in the catalogue.
#
# Title data comes from MoviePedia's collected files, which are only read, never changed. New
# titles arrive here once MoviePedia's collection has run and its files are on this PC.
param(
  [switch]$SkipData,
  [switch]$NoUpload,
  [ValidateSet(1, 2)][int]$Format = 2,
  [switch]$Force
)
$ErrorActionPreference = 'Stop'

$App = Split-Path -Parent $PSScriptRoot
$Site = Join-Path (Split-Path -Parent $App) 'Watcher'
$Dist = Join-Path $App 'dist'
$Host_ = 'root@72.60.205.15'
$Key = "$HOME\.ssh\mwk_admin_ed25519"
$Ssh = @('-i', $Key, '-o', 'IdentitiesOnly=yes', '-o', 'ServerAliveInterval=30')

# The version last sent to the service, not the last one built: a -NoUpload build in between
# mustn't make this one look sent already. With no record yet, it's sent.
$Sent = "$Dist\watcher.db.sent"
$before = if (Test-Path $Sent) { (Get-Content -Raw $Sent).Trim() } else { '' }

if (-not $SkipData) {
  Write-Host '=== title data (read from MoviePedia, written to the site''s public\data)'
  Push-Location $Site
  try {
    node scripts/build-data.mjs
    if ($LASTEXITCODE) { throw 'Building the title data failed; the catalogue was left as it was.' }
  } finally { Pop-Location }
}

Write-Host "=== catalogue (format $Format)"
$env:CATALOGUE_FORMAT = "$Format"
node "$App\tool\build-db.mjs" $Site $Dist
if ($LASTEXITCODE) { throw 'Building the catalogue failed.' }
$info = Get-Content -Raw "$Dist\watcher.db.json" | ConvertFrom-Json
if ($info.version -eq $before) {
  Write-Host "Nothing new: the catalogue is still $before."
  exit 0
}
Write-Host "New catalogue $($info.version) ($([math]::Round($info.bytes / 1MB)) MB)"
# Devices on the catalogue last sent download only what changed since (about a fifth of the
# whole); others, and any whose patch fails, the whole file.
$Published = "$Dist\watcher.db.published"
node "$App\tool\build-patch.mjs" $Published $Dist
if ($LASTEXITCODE) {
  Write-Host 'No patch this time: devices download the whole catalogue.'
  Remove-Item "$Dist\watcher.db.patch.gz" -ErrorAction SilentlyContinue
}
$Patch = @(Get-Item "$Dist\watcher.db.patch.gz" -ErrorAction SilentlyContinue | ForEach-Object FullName)

if ($NoUpload) {
  Write-Host 'Built only. Run again without -NoUpload, or with -SkipData to send this one.'
  exit 0
}

# The VPS publishes the catalogue itself once its daily build is installed.
if (-not $Force) {
  $daily = '/opt/moviepedia-collect/daily/MoviePedia/scripts/daily-vps/daily.sh'
  $answer = & ssh @Ssh $Host_ "if [ -x $daily ]; then $daily --status; else echo none; fi"
  if ($LASTEXITCODE) { throw 'The VPS could not be asked whether it publishes the catalogue itself; nothing was sent.' }
  if (($answer -join '') -ne 'none' -and (($answer -join '') | ConvertFrom-Json).installed) {
    Write-Host 'The VPS builds and publishes the catalogue every day (MoviePedia docs/vps-daily.md), so this one was not sent.'
    Write-Host 'Built only, in dist. -Force sends it anyway; on the VPS, daily.sh with FORCE=1 rebuilds there.'
    exit 0
  }
}

Write-Host '=== upload'
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
& ssh @Ssh $Host_ "mkdir -p /root/watcher-upload/catalogue-$Stamp"
& scp @Ssh "$Dist\watcher.db.gz" "$Dist\watcher.db.json" @Patch "${Host_}:/root/watcher-upload/catalogue-$Stamp/"
if ($LASTEXITCODE) { throw 'Upload failed; the service still has the old catalogue.' }

# The files go in before the note naming them, each by a rename, so a device never reads of a
# version or a patch that isn't there yet. The catalogue it replaces is kept for going back.
$swap = @"
set -e
up=/root/watcher-upload/catalogue-$Stamp
dir=/opt/watcher/data/catalogue
# Never at the same time as the VPS's own daily publish.
if [ -d /opt/moviepedia-collect/daily ]; then exec 8>/opt/moviepedia-collect/daily/publish.lock; flock -w 3600 8; fi
gzip -t "`$up/watcher.db.gz"
cp -p "`$dir/watcher.db.gz" "`$dir/watcher.db.gz.previous" 2>/dev/null || true
cp -p "`$dir/watcher.db.json" "`$dir/watcher.db.json.previous" 2>/dev/null || true
if [ -f "`$up/watcher.db.patch.gz" ]; then
  gzip -t "`$up/watcher.db.patch.gz"
  install -m 644 "`$up/watcher.db.patch.gz" "`$dir/watcher.db.patch.gz.next"
  mv -f "`$dir/watcher.db.patch.gz.next" "`$dir/watcher.db.patch.gz"
fi
install -m 644 "`$up/watcher.db.gz" "`$dir/watcher.db.gz.next"
install -m 644 "`$up/watcher.db.json" "`$dir/watcher.db.json.next"
mv -f "`$dir/watcher.db.gz.next" "`$dir/watcher.db.gz"
mv -f "`$dir/watcher.db.json.next" "`$dir/watcher.db.json"
[ -f "`$up/watcher.db.patch.gz" ] || rm -f "`$dir/watcher.db.patch.gz"
rm -rf "`$up"
echo "The service now offers catalogue `$(cat "`$dir/watcher.db.json")"
"@
# Some PowerShell sessions put a byte-order mark before piped text; it would break `set -e`.
$swap | & ssh @Ssh $Host_ "tr -d '\r' | sed '1s/^\xEF\xBB\xBF//' | bash -s"
if ($LASTEXITCODE) { throw 'Putting the catalogue in place failed; the service still has the old one.' }
# What devices have from now on, for the next patch.
Copy-Item "$Dist\watcher.db" $Published -Force
[IO.File]::WriteAllText($Sent, $info.version)
Write-Host 'Done. Devices take it in by themselves.'
