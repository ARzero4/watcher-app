# Makes a private download link for friends who don't have Watcher yet, and prints it. The link
# opens a page of the newest apps (Windows, Android, Linux, and Mac once there is one), good for
# a number of downloads and days, and nothing lists or links to it. Run from PowerShell:
#   powershell -ExecutionPolicy Bypass -File tool\share-link.ps1                  15 downloads, 30 days
#   powershell -ExecutionPolicy Bypass -File tool\share-link.ps1 -Downloads 5 -Days 7 -Label "Ravi"
#   powershell -ExecutionPolicy Bypass -File tool\share-link.ps1 -List            every link and its count
#   powershell -ExecutionPolicy Bypass -File tool\share-link.ps1 -Off <id>        turns a link off
# It asks the service on the VPS over SSH; the service token never leaves the VPS or shows here.
param(
  [int]$Downloads = 15,
  [int]$Days = 30,
  [string]$Label = 'friends',
  [switch]$List,
  [string]$Off = ''
)
$ErrorActionPreference = 'Stop'

$Host_ = 'root@72.60.205.15'
$Key = "$HOME\.ssh\mwk_admin_ed25519"
$Ssh = @('-i', $Key, '-o', 'IdentitiesOnly=yes')

# Only plain characters go into the request, so nothing typed can change it.
$Label = ($Label -replace '[^\w .,-]', '').Trim()
if ($Off -and $Off -notmatch '^[0-9a-f-]{36}$') { throw 'That isn''t a link id; -List shows them.' }

$call = if ($List) {
  "GET /share-links"
} elseif ($Off) {
  "DELETE /share-links/$Off"
} else {
  "POST /share-links {`"label`":`"$Label`",`"maxDownloads`":$Downloads,`"days`":$Days}"
}
$method, $path, $body = $call -split ' ', 3

$script = @"
set -e
token=`$(grep '^WATCHER_DASHBOARD_SERVICE_TOKEN=' /opt/watcher/api.env | cut -d= -f2-)
# The token reaches curl on its input, as status.sh sends it: printf is part of bash, so it never
# shows on a command line, which anyone on the VPS can read while it runs.
printf 'x-watcher-dashboard-token: %s\n' "`$token" |
  curl -sS -X $method 'http://127.0.0.1:58101/admin/v1$path' \
  -H @- \
  -H "idempotency-key: `$(cat /proc/sys/kernel/random/uuid)" \
  -H 'content-type: application/json' $(if ($body) { "-d '$body'" })
"@ -replace "`r", ''

# PowerShell ends what it pipes with a Windows line break; the VPS takes those out first.
$answer = ($script | & ssh @Ssh $Host_ "tr -d '\r' | sed '1s/^\xEF\xBB\xBF//' | bash -s") -join "`n"
if ($LASTEXITCODE) { throw 'Couldn''t reach the service on the VPS.' }
$data = $answer | ConvertFrom-Json
if ($data.error) { throw $data.error.message }

function Show($link) {
  $state = if ($link.revokedAt) { 'off' } elseif ($link.open) { 'open' } else { 'used up or ended' }
  '{0}  {1}/{2} downloads  until {3}  {4}  "{5}"' -f $link.id, $link.downloads, $link.maxDownloads, (Get-Date $link.expiresAt -Format 'yyyy-MM-dd'), $state, $link.label
}

if ($List) {
  if (-not $data.items) { 'No links yet.' } else { $data.items | ForEach-Object { Show $_ } }
} elseif ($Off) {
  'Turned off:'
  Show $data
} else {
  ''
  "Share this link privately (it works $Downloads times, for $Days days):"
  ''
  "  $($data.url)"
  ''
  "Its id, to turn it off later: $($data.link.id)"
}
