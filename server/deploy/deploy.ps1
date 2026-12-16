# Deploys watcher-api to the VPS from this PC. Run it in PowerShell:
#   powershell -ExecutionPolicy Bypass -File server\deploy\deploy.ps1
#   ... -Catalogue   also send this PC's catalogue (dist\watcher.db.*) when it differs from the
#                    served one, even though the VPS's daily build publishes the catalogue
#   ... -AllowSmaller  publish that catalogue even when it fails the guard against the one served
#                    (publish-catalogue.sh's catalogue_check)
#   ... -PublicIp 203.0.113.7  the server's public IP, for deploy.sh to include in
#                    WATCHER_OWN_ADDRESSES when it writes that line (only when api.env has none);
#                    needed where the public IP isn't on the server's own interfaces (Oracle Cloud)
#
# deploy.sh runs on the VPS on its own (setsid), not over this connection, so a dropped connection
# or Ctrl+C here never stops it half-way: this follows its log (/opt/watcher/deploy.log), again
# after a drop, until it ends, and reads how it ended from /opt/watcher/deploy.status.
#
# Once the VPS's daily build is installed (MoviePedia's scripts/daily-vps, daily.sh --status),
# the VPS publishes a newer catalogue every day than this PC has, so a deploy leaves the
# catalogue alone unless -Catalogue is given. Without that build, the catalogue goes when it
# differs, as before. Either way deploy.sh swaps it in under the VPS's publish.lock.
param([switch]$Catalogue, [switch]$AllowSmaller, [string]$PublicIp = '')
$ErrorActionPreference = 'Stop'

# An address, nothing else: it goes into a shell line on the server.
if ($PublicIp) {
  $parsed = $null
  if (-not [System.Net.IPAddress]::TryParse($PublicIp, [ref]$parsed)) {
    throw "-PublicIp: '$PublicIp' isn't an IP address."
  }
  $PublicIp = $parsed.ToString()
}

$Host_ = 'root@vps'
$Key = "$HOME\.ssh\mwk_admin_ed25519"
$TunnelKey = "$HOME\.ssh\watcher_tunnel_ed25519"
$Server = Split-Path -Parent $PSScriptRoot
$App = Split-Path -Parent $Server
$Art = Join-Path (Split-Path -Parent $App) 'Watcher\public\art'
$Work = Join-Path $env:TEMP "watcher-deploy-$(Get-Random)"
# Keep-alives carry the connection through quiet steps, such as certbot's dry run.
$Ssh = @('-i', $Key, '-o', 'IdentitiesOnly=yes', '-o', 'ServerAliveInterval=30', '-o', 'ServerAliveCountMax=10')

foreach ($needed in @($Key, $Art)) {
  if (-not (Test-Path $needed)) { throw "Missing: $needed" }
}
$Daily = '/opt/moviepedia-collect/daily/MoviePedia/scripts/daily-vps/daily.sh'

New-Item -ItemType Directory -Path $Work | Out-Null
try {
  if (-not (Test-Path $TunnelKey)) {
    cmd /c "ssh-keygen -q -t ed25519 -C watcher-tunnel -N `"`" -f `"$TunnelKey`""
    Write-Host 'Made the Watcher tunnel key'
  }
  Copy-Item "$TunnelKey.pub" "$Work\tunnel.pub"
  # hand-names.json here is what the tests leave; the service's own is in data/ on the VPS.
  tar -czf "$Work\service.tgz" -C $Server --exclude=node_modules --exclude=test --exclude=data --exclude=api.env --exclude=hand-names.json --exclude=.env .
  $Send = @("$Work\service.tgz", "$Work\tunnel.pub")

  # What's being deployed, for the image's tag and the version the service reports: the app's
  # release (pubspec.yaml) and this commit, marked dirty when server\ has changes not committed.
  $Release = ''
  $Match = Select-String -LiteralPath (Join-Path $App 'pubspec.yaml') -Pattern '^version:\s*([0-9]+\.[0-9]+\.[0-9]+)' | Select-Object -First 1
  if ($Match) { $Release = $Match.Matches[0].Groups[1].Value }
  $Commit = (& git -C $App rev-parse --short HEAD 2>$null | Out-String).Trim()
  $Dirty = (& git -C $App status --porcelain -- server 2>$null | Out-String).Trim()
  if ($Commit -notmatch '^[0-9a-f]{4,40}$') { $Commit = '' }
  $Tag = if ($Commit) { $Commit + $(if ($Dirty) { '-dirty' } else { '' }) } else { 'latest' }
  $Build = (@($Release, $(if ($Commit) { $Commit + $(if ($Dirty) { '.dirty' } else { '' }) })) | Where-Object { $_ }) -join '+'
  if (-not $Build) { $Build = 'unknown' }
  if ($Tag -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$' -or $Build -notmatch '^[A-Za-z0-9][A-Za-z0-9_.+-]{0,63}$') { throw "Unexpected build name: $Build ($Tag)" }
  Write-Host "Deploying $Build (image watcher-api:$Tag)."

  # The site's posters (about 95 MB) and the catalogue (about 55 MB) go only when they differ
  # from what the service has, so a code-only deploy uploads well under 1 MB. The posters are
  # compared by every file's name and size, here and on the VPS; the catalogue by its
  # watcher.db.json, and only when the VPS doesn't publish it itself (or with -Catalogue).
  $Names = [string[]](Get-ChildItem $Art -Recurse -File |
    ForEach-Object { '{0}|{1}' -f $_.FullName.Substring($Art.Length + 1).Replace('\', '/'), $_.Length })
  [Array]::Sort($Names, [StringComparer]::Ordinal)
  $ArtSha = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash(
    [Text.Encoding]::UTF8.GetBytes((($Names -join "`n") + "`n")))).Replace('-', '').ToLower()
  # One look at the service, which also empties anything a stopped deploy left in the upload
  # folder: the posters' fingerprint, the served catalogue's note, and whether the VPS's daily
  # build publishes the catalogue ("none" when it isn't there at all).
  # A deploy still running there (one this lost the connection to) is left to finish.
  $There = & ssh @Ssh $Host_ "if [ -s /opt/watcher/deploy.pid ] && kill -0 `$(cat /opt/watcher/deploy.pid) 2>/dev/null; then exit 3; fi; rm -rf /root/watcher-upload && mkdir -p /root/watcher-upload && cd /opt/watcher/data && { find art -type f -printf '%P|%s\n' 2>/dev/null | LC_ALL=C sort | sha256sum | cut -c1-64; echo ===; cat catalogue/watcher.db.json 2>/dev/null; echo; echo ===; if [ -x $Daily ]; then $Daily --status; else echo none; fi; }"
  if ($LASTEXITCODE -eq 3) { throw 'A deploy is still running on the VPS (see /opt/watcher/deploy.log); nothing was sent.' }
  if ($LASTEXITCODE) { throw 'Could not reach the service' }
  $Split = ($There -join "`n") -split "`n?===`n?", 3
  if ($Split.Count -lt 3) { throw 'The service gave an answer this script does not understand; nothing was sent.' }
  # An answer that can't be read counts as the VPS publishing, so an older catalogue never goes
  # over a newer one by mistake.
  $VpsPublishes = $true
  if ($Split[2].Trim() -eq 'none') {
    $VpsPublishes = $false
  } else {
    try { $VpsPublishes = [bool]($Split[2].Trim() | ConvertFrom-Json).installed } catch { Write-Host 'Could not read whether the VPS publishes the catalogue; taken as yes.' }
  }
  if ($Split[0].Trim() -ne $ArtSha) {
    tar -czf "$Work\art.tgz" -C (Split-Path -Parent $Art) art
    $Send += @("$Work\art.tgz")
    Write-Host 'Posters changed: sending them.'
  } else {
    Write-Host 'Posters unchanged.'
  }
  $SentCatalogue = $false
  if ($VpsPublishes -and -not $Catalogue) {
    Write-Host 'Catalogue not sent: the VPS publishes it every day, so its own is newer (-Catalogue sends this one anyway).'
  } elseif (-not ((Test-Path "$App\dist\watcher.db.gz") -and (Test-Path "$App\dist\watcher.db.json"))) {
    if ($Catalogue) { throw "Missing: $App\dist\watcher.db.gz or watcher.db.json" }
    Write-Host 'Catalogue not sent: there is none in dist.'
  } elseif ($Split[1].Trim() -ne (Get-Content -Raw "$App\dist\watcher.db.json").Trim()) {
    $SentCatalogue = $true
    Copy-Item "$App\dist\watcher.db.gz", "$App\dist\watcher.db.json", "$App\tool\publish-catalogue.sh" $Work
    # publish-catalogue.sh: the swap every publish makes (deploy.sh runs it).
    $Send += @("$Work\watcher.db.gz", "$Work\watcher.db.json", "$Work\publish-catalogue.sh")
    # Format 3 (tool/build-db.mjs) has a .zst beside the .gz, which format 3 apps download; and
    # the change from the catalogue before goes as .patch.gz, or .patch.zst for format 3, when
    # watcher.db.json names one (tool/build-patch.mjs). Only those this catalogue's note goes with
    # are sent: deploy.sh removes the served ones not sent, so a format 3 app is never given an
    # older .zst or patch than the note names.
    $Info = Get-Content -Raw "$App\dist\watcher.db.json" | ConvertFrom-Json
    $Format = 1
    if ($Info.format) { $Format = [int]$Info.format }
    $Extra = @()
    if ($Format -ge 3) {
      $Extra += 'watcher.db.zst'
      if ($Info.patch) { $Extra += 'watcher.db.patch.zst' }
    } elseif ($Info.patch) {
      $Extra += 'watcher.db.patch.gz'
    }
    foreach ($Name in $Extra) {
      if (-not (Test-Path "$App\dist\$Name")) { throw "Missing: $App\dist\$Name, which watcher.db.json goes with" }
      Copy-Item "$App\dist\$Name" $Work
      $Send += @("$Work\$Name")
    }
    Write-Host "Catalogue changed: sending it (format $Format$(if ($Extra.Count) { ', with ' + ($Extra -join ', ') }))."
  } else {
    Write-Host 'Catalogue unchanged.'
  }

  Write-Host 'Uploading...'
  & scp @Ssh @Send "${Host_}:/root/watcher-upload/"
  if ($LASTEXITCODE) { throw 'Upload failed' }

  # deploy.sh, started on its own on the VPS: its output goes to deploy.log, its exit code to
  # deploy.status once it ends, and its process id to deploy.pid.
  $Allow = if ($AllowSmaller) { '1' } else { '' }
  $Start = @"
set -e
mkdir -p /opt/watcher
cd /opt/watcher
umask 077
tar -xzOf /root/watcher-upload/service.tgz ./deploy/deploy.sh | tr -d '\r' > deploy-run.sh
rm -f deploy.status deploy.status.next
export WATCHER_IMAGE_TAG='$Tag' WATCHER_BUILD='$Build' ALLOW_SMALLER='$Allow' WATCHER_PUBLIC_IP='$PublicIp'
setsid nohup bash -c 'bash /opt/watcher/deploy-run.sh; echo `$? > /opt/watcher/deploy.status.next; mv -f /opt/watcher/deploy.status.next /opt/watcher/deploy.status; rm -f /opt/watcher/deploy.pid' > deploy.log 2>&1 < /dev/null &
echo `$! > deploy.pid
echo `$!
"@
  $RemotePid = (($Start -replace "`r", '') | & ssh @Ssh $Host_ "tr -d '\r' | sed '1s/^\xEF\xBB\xBF//' | bash -s" | Out-String).Trim()
  if ($LASTEXITCODE -or $RemotePid -notmatch '^\d+$') { throw 'Could not start the deploy on the VPS; the previous version still runs.' }

  # Its log, line by line as it comes, until it ends; after a dropped connection, from the next line.
  $Seen = 0
  $Status = ''
  $Drops = 0
  while (-not $Status) {
    $Follow = "tail -n +$($Seen + 1) --pid=$RemotePid -f /opt/watcher/deploy.log 2>/dev/null; echo @@deploy-status `$(cat /opt/watcher/deploy.status 2>/dev/null || echo none)"
    & ssh @Ssh $Host_ $Follow | ForEach-Object {
      if ($_ -match '^@@deploy-status (.*)$') { $Status = $Matches[1].Trim() } else { $Seen++; Write-Host $_ }
    }
    if ($Status) { break }
    $Drops++
    if ($Drops -gt 30) { throw 'Lost the connection to the VPS for good. The deploy carries on there: see /opt/watcher/deploy.log and deploy.status.' }
    Write-Host '(The connection dropped. The deploy carries on on the VPS; following its log again.)'
    Start-Sleep -Seconds 10
  }
  if ($Status -eq 'none') { throw 'The deploy stopped on the VPS without finishing (it was killed). Everything printed above did happen; nothing after the last line ran.' }
  if ($Status -ne '0') { throw 'Deployment stopped. Everything printed above did happen; nothing after the last line ran.' }
  # The catalogue devices have from now on, for tool/update-catalogue.ps1's next patch, and the
  # version last sent, so update-catalogue.ps1 doesn't count it as new.
  if ($SentCatalogue) {
    Copy-Item "$App\dist\watcher.db" "$App\dist\watcher.db.published" -Force -ErrorAction SilentlyContinue
    [IO.File]::WriteAllText("$App\dist\watcher.db.sent", "$($Info.version)")
  }

  # The dashboard reads the service token from its own .env. Only when that doesn't hold the
  # current one are its settings written to a private file, so the token never appears on screen.
  $Token = & ssh @Ssh $Host_ "grep '^WATCHER_DASHBOARD_SERVICE_TOKEN=' /opt/watcher/api.env"
  $Dashboard = Join-Path (Split-Path -Parent (Split-Path -Parent $App)) 'VPS Dashboard\vps-dashboard\.env'
  $Out = "$HOME\.ssh\watcher-dashboard.env"
  if (-not $Token) {
    Write-Host 'Could not read the dashboard token from the VPS.'
  } elseif ((Test-Path -LiteralPath $Dashboard) -and @(Get-Content -LiteralPath $Dashboard) -ccontains $Token) {
    Remove-Item -LiteralPath $Out -ErrorAction SilentlyContinue
    Write-Host 'The dashboard .env already has the current token.'
  } else {
    @(
      'WATCHER_API_URL=http://127.0.0.1:58101'
      $Token
      'WATCHER_TUNNEL_USER=watcher-tunnel'
      "WATCHER_TUNNEL_KEY=$TunnelKey"
    ) | Set-Content -Encoding ascii $Out
    Write-Host ''
    Write-Host "Dashboard settings saved to $Out"
    Write-Host 'Copy those four lines into the dashboard .env. Do not paste them into a chat.'
  }
} finally {
  Remove-Item -Recurse -Force $Work -ErrorAction SilentlyContinue
}
