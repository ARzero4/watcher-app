# Puts every title's poster on the service once, so the apps get posters from Watcher and never
# from TMDB. The service fetches them itself (server/src/fill-pictures.js), a few at a time,
# skipping those it has, so running this again only fetches what's missing (new titles).
#   powershell -ExecutionPolicy Bypass -File tool\fill-pictures.ps1           start or carry on
#   powershell -ExecutionPolicy Bypass -File tool\fill-pictures.ps1 -Status   how far it got
# Needs the service deployed with fill-pictures.js (server\deploy\deploy.ps1). About 65,000
# posters at 342 px take roughly 2.5 GB on the VPS and an hour or two.
param([switch]$Status)
$ErrorActionPreference = 'Stop'

$App = Split-Path -Parent $PSScriptRoot
$Host_ = 'root@72.60.205.15'
$Ssh = @('-i', "$HOME\.ssh\mwk_admin_ed25519", '-o', 'IdentitiesOnly=yes', '-o', 'ServerAliveInterval=30')

$report = @'
cat /opt/watcher/data/posters/fill-status.json 2>/dev/null || echo 'Not started yet.'
printf 'posters kept: '; find /opt/watcher/data/posters/w342 -name '*.jpg' 2>/dev/null | wc -l
printf 'space they take: '; du -sh /opt/watcher/data/posters 2>/dev/null | cut -f1
printf 'free on the VPS: '; df -h /opt/watcher | awk 'NR==2 {print $4}'
docker exec watcher-api sh -c 'ps | grep -v grep | grep -q fill-pictures' && echo 'The job is running.' || echo 'The job is not running.'
'@
if ($Status) {
  $report | & ssh @Ssh $Host_ "tr -d '\r' | sed '1s/^\xEF\xBB\xBF//' | bash -s"
  exit $LASTEXITCODE
}

# Every title's poster in the catalogue the service has. Posters the site holds itself
# (/art/...) are already there.
$Db = if (Test-Path "$App\dist\watcher.db.published") { "$App\dist\watcher.db.published" } else { "$App\dist\watcher.db" }
$List = Join-Path $env:TEMP 'watcher-wanted.txt'
node --no-warnings "$App\tool\poster-list.mjs" $Db $List
if ($LASTEXITCODE) { throw 'Could not read the catalogue.' }

& scp @Ssh $List "${Host_}:/root/watcher-wanted.txt"
if ($LASTEXITCODE) { throw 'Upload failed.' }

$start = @'
set -e
free=$(df -BG /opt/watcher | awk 'NR==2 {gsub("G","",$4); print $4}')
if [ "$free" -lt 4 ]; then echo "Only ${free} GB free on the VPS; the posters need about 3. Nothing was started."; exit 1; fi
if docker exec watcher-api sh -c 'ps | grep -v grep | grep -q fill-pictures'; then
  echo 'The job is already running.'; rm -f /root/watcher-wanted.txt; exit 0
fi
install -d -o 10001 -g 10001 -m 700 /opt/watcher/data/posters
install -o 10001 -g 10001 -m 600 /root/watcher-wanted.txt /opt/watcher/data/posters/wanted.txt
rm -f /root/watcher-wanted.txt
docker exec -d watcher-api node src/fill-pictures.js /data/posters/wanted.txt
sleep 20
echo 'Started. After 20 seconds:'
cat /opt/watcher/data/posters/fill-status.json 2>/dev/null || echo 'No progress yet.'
'@
$start | & ssh @Ssh $Host_ "tr -d '\r' | sed '1s/^\xEF\xBB\xBF//' | bash -s"
if ($LASTEXITCODE) { throw 'Starting the job failed.' }
Write-Host ''
Write-Host 'It carries on by itself on the VPS. See how far it got with -Status. A deploy restarts the'
Write-Host 'service and stops the job; run this again afterwards and it carries on where it was.'
